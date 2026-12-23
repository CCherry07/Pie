//
//  SpeechDictationService.swift
//  PiCode
//
//  Native macOS voice dictation powered by Apple's `Speech` (`SFSpeechRecognizer`)
//  and `AVFoundation` (`AVAudioEngine`) frameworks — zero third-party dependencies.
//  Prefers on-device offline recognition when supported for the selected locale,
//  streams live partial text into the active input surface, and provides a scoped
//  responder stack so `⇧⌘D` always targets the frontmost text surface.
//

import AVFoundation
import Foundation
import Observation
import Speech
import Synchronization

/// Immutable, `Sendable` snapshot forwarded from Apple Speech's callback thread
/// back to `@MainActor`.
struct SpeechRecognitionCallbackEvent: Sendable {
    let transcript: String?
    let isFinal: Bool
    let errorMessage: String?
}

/// Thread-safe audio tap forwarder isolated away from `@MainActor` so CoreAudio /
/// `AVAudioEngine`'s background tap queue never touches actor-isolated state directly
/// and never races `append(_:)` against `endAudio()`.
final class SpeechAudioTapBox: @unchecked Sendable {
    private struct RequestHolder: @unchecked Sendable {
        var request: SFSpeechAudioBufferRecognitionRequest?
    }

    private let requestState: Mutex<RequestHolder>
    private let onLevel: @Sendable (Float) -> Void
    private let lastReportTime = Mutex<CFAbsoluteTime>(0)

    init(
        request: SFSpeechAudioBufferRecognitionRequest,
        onLevel: @escaping @Sendable (Float) -> Void
    ) {
        self.requestState = Mutex(RequestHolder(request: request))
        self.onLevel = onLevel
    }

    func handleBuffer(_ readOnlyBuffer: AVReadOnlyAudioPCMBuffer) {
        let pcmBuffer = AVAudioPCMBuffer(copying: readOnlyBuffer)
        handlePCMBuffer(pcmBuffer)
    }

    func handlePCMBuffer(_ buffer: AVAudioPCMBuffer) {
        let appended = requestState.withLock { holder -> Bool in
            guard let request = holder.request else { return false }
            request.append(buffer)
            return true
        }
        guard appended else { return }

        let now = CFAbsoluteTimeGetCurrent()
        let shouldEmit = lastReportTime.withLock { last -> Bool in
            guard now - last >= 0.05 else { return false }
            last = now
            return true
        }
        guard shouldEmit else { return }

        let level = Self.normalizedRMS(of: buffer)
        onLevel(level)
    }

    func endAudioAndInvalidate() {
        requestState.withLock { holder in
            holder.request?.endAudio()
            holder.request = nil
        }
    }

    static func normalizedRMS(of buffer: AVAudioPCMBuffer) -> Float {
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return 0 }
        let strideStep = max(1, frameCount / 128)
        var sum: Float = 0
        var count = 0
        var idx = 0

        if let channelData = buffer.floatChannelData {
            let samples = channelData[0]
            while idx < frameCount {
                let s = samples[idx]
                sum += s * s
                count += 1
                idx += strideStep
            }
        } else if let channelData = buffer.int16ChannelData {
            let samples = channelData[0]
            let scale = 1.0 / Float(Int16.max)
            while idx < frameCount {
                let s = Float(samples[idx]) * scale
                sum += s * s
                count += 1
                idx += strideStep
            }
        } else if let channelData = buffer.int32ChannelData {
            let samples = channelData[0]
            let scale = 1.0 / Float(Int32.max)
            while idx < frameCount {
                let s = Float(samples[idx]) * scale
                sum += s * s
                count += 1
                idx += strideStep
            }
        } else {
            return 0
        }

        guard count > 0 else { return 0 }
        let rms = sqrt(sum / Float(count))
        // Map typical voice RMS (~0.008...0.22) with a perceptual curve into [0, 1].
        let linear = min(1, max(0, (rms - 0.004) * 5.6))
        return pow(linear, 0.72)
    }
}

/// Non-isolated bridges for Apple `Speech` and `AVFoundation` Objective-C / Swift
/// callbacks. Keeping these outside `@MainActor` prevents Swift 6 from synthesizing
/// `@MainActor` executor assertions (`_dispatch_assert_queue_fail`) on closures
/// that Apple invokes on `com.apple.root.default-qos` or audio tap queues.
private enum SpeechAudioBridge {
    static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        let current = SFSpeechRecognizer.authorizationStatus()
        if current != .notDetermined {
            return current
        }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    static func requestMicrophoneAuthorization() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    static func installTap(
        on inputNode: AVAudioInputNode,
        bufferSize: AVAudioFrameCount,
        tapBox: SpeechAudioTapBox
    ) throws {
        try inputNode.installAudioTap(onBus: 0, bufferSize: bufferSize, format: nil) { buffer, _ in
            tapBox.handleBuffer(buffer)
        }
    }

    static func startRecognitionTask(
        recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        onEvent: @escaping @Sendable (SpeechRecognitionCallbackEvent) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            let event = SpeechRecognitionCallbackEvent(
                transcript: result?.bestTranscription.formattedString,
                isFinal: result?.isFinal ?? false,
                errorMessage: error?.localizedDescription
            )
            onEvent(event)
        }
    }
}

private enum SpeechAudioStartError: Sendable {
    case recognizerUnavailableForLocale
    case serviceUnavailable
    case noMicrophoneInput
    case audioInputFailed(String)
}

private enum SpeechAudioStartOutcome: Sendable {
    case started(onDevice: Bool)
    case cancelled
    case failed(SpeechAudioStartError)
}

/// Serializes all blocking CoreAudio (`AVAudioEngine`) and Apple Speech (`SFSpeechRecognizer`)
/// startup/teardown work on a dedicated background queue so `@MainActor` UI stays responsive.
private final class SpeechAudioPipeline: @unchecked Sendable {
    private struct ControlState: @unchecked Sendable {
        var generation: UInt64 = 0
        var tapBox: SpeechAudioTapBox?
    }

    private let audioQueue = DispatchQueue(
        label: "xyz.hieunguyen.PiCode.speech-audio",
        qos: .userInitiated
    )
    private let control = Mutex(ControlState())

    // Accessed exclusively on `audioQueue`.
    private var cachedRecognizers: [String: SFSpeechRecognizer] = [:]
    private var audioEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?

    func advanceGeneration(_ nextGeneration: UInt64, scheduleTeardown: Bool) {
        let oldTapBox = control.withLock { state -> SpeechAudioTapBox? in
            state.generation = nextGeneration
            let previous = state.tapBox
            state.tapBox = nil
            return previous
        }
        oldTapBox?.endAudioAndInvalidate()

        if scheduleTeardown {
            audioQueue.async { [weak self] in
                self?.teardownOnAudioQueue()
            }
        }
    }

    func startSession(
        generation expectedGen: UInt64,
        locale: Locale,
        preferOnDevice: Bool,
        onLevel: @escaping @Sendable (Float) -> Void,
        onEvent: @escaping @Sendable (SpeechRecognitionCallbackEvent) -> Void
    ) async -> SpeechAudioStartOutcome {
        await withCheckedContinuation { continuation in
            audioQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: .cancelled)
                    return
                }
                let outcome = self.startSessionOnAudioQueue(
                    expectedGen: expectedGen,
                    locale: locale,
                    preferOnDevice: preferOnDevice,
                    onLevel: onLevel,
                    onEvent: onEvent
                )
                continuation.resume(returning: outcome)
            }
        }
    }

    private func isCurrentGeneration(_ expectedGen: UInt64) -> Bool {
        control.withLock { $0.generation == expectedGen }
    }

    private func cachedOrNewRecognizer(for locale: Locale) -> SFSpeechRecognizer? {
        let key = locale.identifier
        if let existing = cachedRecognizers[key], existing.isAvailable {
            return existing
        }
        if let fresh = SFSpeechRecognizer(locale: locale) {
            cachedRecognizers[key] = fresh
            return fresh
        }
        return SFSpeechRecognizer()
    }

    private func startSessionOnAudioQueue(
        expectedGen: UInt64,
        locale: Locale,
        preferOnDevice: Bool,
        onLevel: @escaping @Sendable (Float) -> Void,
        onEvent: @escaping @Sendable (SpeechRecognitionCallbackEvent) -> Void
    ) -> SpeechAudioStartOutcome {
        guard isCurrentGeneration(expectedGen) else { return .cancelled }
        teardownOnAudioQueue()

        guard let recognizer = cachedOrNewRecognizer(for: locale) else {
            return .failed(.recognizerUnavailableForLocale)
        }
        guard recognizer.isAvailable else {
            return .failed(.serviceUnavailable)
        }

        let useOnDevice = preferOnDevice && recognizer.supportsOnDeviceRecognition
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.addsPunctuation = true
        request.requiresOnDeviceRecognition = useOnDevice

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let recordingFormat = inputNode.outputFormat(forBus: 0)
        guard recordingFormat.sampleRate > 0, recordingFormat.channelCount > 0 else {
            return .failed(.noMicrophoneInput)
        }

        let tapBox = SpeechAudioTapBox(request: request, onLevel: onLevel)
        do {
            try SpeechAudioBridge.installTap(
                on: inputNode,
                bufferSize: 1024,
                tapBox: tapBox
            )
        } catch {
            tapBox.endAudioAndInvalidate()
            return .failed(.audioInputFailed(error.localizedDescription))
        }

        let registered = control.withLock { state -> Bool in
            guard state.generation == expectedGen else { return false }
            state.tapBox = tapBox
            return true
        }
        guard registered else {
            inputNode.removeTap(onBus: 0)
            tapBox.endAudioAndInvalidate()
            return .cancelled
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            clearTapBoxIfMatching(tapBox)
            tapBox.endAudioAndInvalidate()
            return .failed(.audioInputFailed(error.localizedDescription))
        }

        guard isCurrentGeneration(expectedGen) else {
            if engine.isRunning {
                engine.stop()
            }
            inputNode.removeTap(onBus: 0)
            clearTapBoxIfMatching(tapBox)
            tapBox.endAudioAndInvalidate()
            return .cancelled
        }

        let task = SpeechAudioBridge.startRecognitionTask(
            recognizer: recognizer,
            request: request,
            onEvent: onEvent
        )

        self.audioEngine = engine
        self.recognitionRequest = request
        self.recognitionTask = task
        return .started(onDevice: useOnDevice)
    }

    private func clearTapBoxIfMatching(_ target: SpeechAudioTapBox) {
        control.withLock { state in
            if state.tapBox === target {
                state.tapBox = nil
            }
        }
    }

    private func teardownOnAudioQueue() {
        if let engine = audioEngine {
            if engine.isRunning {
                engine.stop()
            }
            engine.inputNode.removeTap(onBus: 0)
        }
        audioEngine = nil

        let tapBox = control.withLock { state -> SpeechAudioTapBox? in
            let current = state.tapBox
            state.tapBox = nil
            return current
        }
        if let tapBox {
            tapBox.endAudioAndInvalidate()
        } else {
            recognitionRequest?.endAudio()
        }
        recognitionRequest = nil

        recognitionTask?.cancel()
        recognitionTask = nil
    }
}

/// Shared `@MainActor` coordinator managing one active Apple Speech dictation
/// session across Composer, Quick Annotation, Diff Comments, and Commit/PR sheets.
@Observable
@MainActor
final class SpeechDictationController {
    struct ShortcutTarget {
        let id: String
        let toggle: @MainActor () -> Void
    }

    static let waveformBarCount = 6

    private(set) var state: SpeechDictationState = .idle
    private(set) var audioLevel: Float = 0
    private(set) var audioSamples: [Float] = Array(repeating: 0, count: 6)
    private(set) var listeningStartedAt: Date?

    @ObservationIgnored private let audioPipeline = SpeechAudioPipeline()
    @ObservationIgnored private var capabilityCache: [String: SpeechDictationCapability] = [:]
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var activePrefix: String = ""
    @ObservationIgnored private var activeSuffix: String = ""
    @ObservationIgnored private var activeUpdateHandler: (@MainActor (String) -> Void)?
    @ObservationIgnored private var activeErrorHandler: (@MainActor (String) -> Void)?
    @ObservationIgnored private var shortcutStack: [ShortcutTarget] = []

    var activeTargetID: String? { state.activeTargetID }
    var isListening: Bool { state.isListening }

    func isListening(for targetID: String) -> Bool {
        if case .listening(let id, _) = state { return id == targetID }
        return false
    }

    func isRequesting(for targetID: String) -> Bool {
        if case .requestingPermission(let id) = state { return id == targetID }
        return false
    }

    func isActive(for targetID: String) -> Bool {
        state.activeTargetID == targetID
    }

    func capability(localeIdentifier: String, appLocale: Locale) -> SpeechDictationCapability {
        let resolved = SpeechDictationLocaleOption.resolveLocale(
            identifier: localeIdentifier,
            appLocale: appLocale
        )
        if let cached = capabilityCache[resolved.identifier] {
            return cached
        }
        guard let recognizer = SFSpeechRecognizer(locale: resolved) else {
            let result = SpeechDictationCapability(
                localeIdentifier: resolved.identifier,
                isAvailable: false,
                supportsOnDevice: false
            )
            capabilityCache[resolved.identifier] = result
            return result
        }
        let result = SpeechDictationCapability(
            localeIdentifier: resolved.identifier,
            isAvailable: recognizer.isAvailable,
            supportsOnDevice: recognizer.supportsOnDeviceRecognition
        )
        capabilityCache[resolved.identifier] = result
        return result
    }

    // MARK: - Shortcut Responder Stack (⇧⌘D)

    func registerShortcutTarget(id: String, toggle: @escaping @MainActor () -> Void) {
        shortcutStack.removeAll { $0.id == id }
        shortcutStack.append(ShortcutTarget(id: id, toggle: toggle))
    }

    func unregisterShortcutTarget(id: String) {
        shortcutStack.removeAll { $0.id == id }
        stopIfActive(targetID: id)
    }

    @discardableResult
    func triggerActiveShortcut() -> Bool {
        if let activeID = state.activeTargetID {
            stop()
            _ = activeID
            return true
        }
        guard let top = shortcutStack.last else { return false }
        top.toggle()
        return true
    }

    // MARK: - Start / Stop

    func toggle(
        targetID: String,
        initialText: String,
        insertionUTF16Offset: Int? = nil,
        preferOnDevice: Bool,
        localeIdentifier: String,
        appLocale: Locale,
        onUpdate: @escaping @MainActor (String) -> Void,
        onError: (@MainActor (String) -> Void)? = nil
    ) {
        if state.activeTargetID == targetID {
            stop()
            return
        }
        start(
            targetID: targetID,
            initialText: initialText,
            insertionUTF16Offset: insertionUTF16Offset,
            preferOnDevice: preferOnDevice,
            localeIdentifier: localeIdentifier,
            appLocale: appLocale,
            onUpdate: onUpdate,
            onError: onError
        )
    }

    func start(
        targetID: String,
        initialText: String,
        insertionUTF16Offset: Int? = nil,
        preferOnDevice: Bool,
        localeIdentifier: String,
        appLocale: Locale,
        onUpdate: @escaping @MainActor (String) -> Void,
        onError: (@MainActor (String) -> Void)? = nil
    ) {
        generation &+= 1
        let currentGen = generation
        audioPipeline.advanceGeneration(currentGen, scheduleTeardown: false)

        let slices = SpeechDictationTextMerger.slice(
            text: initialText,
            utf16Offset: insertionUTF16Offset
        )
        activePrefix = slices.prefix
        activeSuffix = slices.suffix
        activeUpdateHandler = onUpdate
        activeErrorHandler = onError
        audioLevel = 0
        audioSamples = Array(repeating: 0, count: Self.waveformBarCount)
        listeningStartedAt = nil
        state = .requestingPermission(targetID: targetID)

        let resolvedLocale = SpeechDictationLocaleOption.resolveLocale(
            identifier: localeIdentifier,
            appLocale: appLocale
        )

        Task { @MainActor [weak self] in
            guard let self, self.generation == currentGen else { return }

            let speechStatus = await SpeechAudioBridge.requestSpeechAuthorization()
            guard self.generation == currentGen else { return }
            guard speechStatus == .authorized else {
                let message = Self.speechDeniedMessage(for: speechStatus)
                self.fail(message: message)
                return
            }

            let micGranted = await SpeechAudioBridge.requestMicrophoneAuthorization()
            guard self.generation == currentGen else { return }
            guard micGranted else {
                self.fail(
                    message: L10n.string(
                        "Microphone access is required for dictation. Enable Pie under System Settings → Privacy & Security → Microphone."
                    )
                )
                return
            }

            let outcome = await self.audioPipeline.startSession(
                generation: currentGen,
                locale: resolvedLocale,
                preferOnDevice: preferOnDevice,
                onLevel: { [weak self] level in
                    Task { @MainActor [weak self] in
                        guard let self, self.generation == currentGen, self.state.isListening else { return }
                        self.recordAudioLevel(level)
                    }
                },
                onEvent: { [weak self] event in
                    Task { @MainActor [weak self] in
                        self?.handleRecognitionEvent(event, expectedGeneration: currentGen)
                    }
                }
            )
            guard self.generation == currentGen else { return }

            switch outcome {
            case .started(let useOnDevice):
                self.listeningStartedAt = Date()
                self.audioSamples = Array(repeating: 0, count: Self.waveformBarCount)
                self.state = .listening(targetID: targetID, onDevice: useOnDevice)
            case .cancelled:
                break
            case .failed(let error):
                self.fail(message: Self.startErrorMessage(for: error))
            }
        }
    }

    func stop() {
        generation &+= 1
        teardownCapture(resetState: true)
    }

    func stopIfActive(targetID: String) {
        guard state.activeTargetID == targetID else { return }
        stop()
    }

    func handleRecognitionEvent(
        _ event: SpeechRecognitionCallbackEvent,
        expectedGeneration: UInt64
    ) {
        guard generation == expectedGeneration else { return }
        if let transcript = event.transcript,
           !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let merged = SpeechDictationTextMerger.merge(
                prefix: activePrefix,
                spoken: transcript,
                suffix: activeSuffix
            )
            activeUpdateHandler?(merged)
        }
        if event.isFinal {
            generation &+= 1
            teardownCapture(resetState: true)
        } else if let errorMessage = event.errorMessage {
            // Stopping cleanly after cancellation shouldn't look like a crash.
            if state.isListening {
                fail(message: errorMessage)
            } else {
                generation &+= 1
                teardownCapture(resetState: true)
            }
        }
    }

    func recordAudioLevel(_ level: Float) {
        let clamped = min(1, max(0, level))
        let alpha: Float = clamped > audioLevel ? 0.65 : 0.35
        let smoothed = audioLevel + (clamped - audioLevel) * alpha
        audioLevel = smoothed

        var next = audioSamples
        if next.count == Self.waveformBarCount {
            next.removeFirst()
        } else {
            next = Array(repeating: 0, count: max(0, Self.waveformBarCount - 1))
        }
        next.append(smoothed)
        audioSamples = next
    }

    private func fail(message: String) {
        let errHandler = activeErrorHandler
        generation &+= 1
        teardownCapture(resetState: false)
        state = .error(message)
        errHandler?(message)
    }

    private func teardownCapture(resetState: Bool) {
        audioPipeline.advanceGeneration(generation, scheduleTeardown: true)

        audioLevel = 0
        audioSamples = Array(repeating: 0, count: Self.waveformBarCount)
        listeningStartedAt = nil
        activePrefix = ""
        activeSuffix = ""
        activeUpdateHandler = nil
        activeErrorHandler = nil

        if resetState {
            state = .idle
        }
    }

    // MARK: - Authorization & Startup Messaging

    private static func startErrorMessage(for error: SpeechAudioStartError) -> String {
        switch error {
        case .recognizerUnavailableForLocale:
            return L10n.string("Speech recognition is not available for this language on this Mac.")
        case .serviceUnavailable:
            return L10n.string("Apple Speech Recognition is currently unavailable.")
        case .noMicrophoneInput:
            return L10n.string("No active microphone input device was found.")
        case .audioInputFailed(let description):
            return L10n.string("Could not start audio input: \(description)")
        }
    }

    private static func speechDeniedMessage(for status: SFSpeechRecognizerAuthorizationStatus) -> String {
        switch status {
        case .denied:
            return L10n.string(
                "Speech Recognition permission was denied. Enable Pie under System Settings → Privacy & Security → Speech Recognition."
            )
        case .restricted:
            return L10n.string("Speech Recognition is restricted on this Mac.")
        default:
            return L10n.string("Speech Recognition permission is required for dictation.")
        }
    }
}
