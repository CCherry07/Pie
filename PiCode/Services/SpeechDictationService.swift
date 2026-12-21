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

/// Thread-safe audio tap forwarder isolated away from `@MainActor` so CoreAudio's
/// realtime IO thread never touches actor-isolated state directly.
private final class SpeechAudioTapBox: @unchecked Sendable {
    private let request: SFSpeechAudioBufferRecognitionRequest
    private let onLevel: @Sendable (Float) -> Void
    private let lastReportTime = Mutex<CFAbsoluteTime>(0)

    init(
        request: SFSpeechAudioBufferRecognitionRequest,
        onLevel: @escaping @Sendable (Float) -> Void
    ) {
        self.request = request
        self.onLevel = onLevel
    }

    func handleBuffer(_ buffer: AVAudioPCMBuffer) {
        request.append(buffer)

        let now = CFAbsoluteTimeGetCurrent()
        let shouldEmit = lastReportTime.withLock { last -> Bool in
            guard now - last >= 0.065 else { return false }
            last = now
            return true
        }
        guard shouldEmit else { return }

        let level = Self.normalizedRMS(of: buffer)
        onLevel(level)
    }

    private static func normalizedRMS(of buffer: AVAudioPCMBuffer) -> Float {
        guard let channelData = buffer.floatChannelData else { return 0 }
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return 0 }
        let samples = channelData[0]
        var sum: Float = 0
        let strideStep = max(1, frameCount / 128)
        var count = 0
        var idx = 0
        while idx < frameCount {
            let s = samples[idx]
            sum += s * s
            count += 1
            idx += strideStep
        }
        guard count > 0 else { return 0 }
        let rms = sqrt(sum / Float(count))
        // Map typical voice RMS (~0.01...0.25) smoothly into [0, 1].
        return min(1, max(0, (rms - 0.006) * 5.2))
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

    private(set) var state: SpeechDictationState = .idle
    private(set) var audioLevel: Float = 0

    @ObservationIgnored private var audioEngine: AVAudioEngine?
    @ObservationIgnored private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var recognitionTask: SFSpeechRecognitionTask?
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
        guard let recognizer = SFSpeechRecognizer(locale: resolved) else {
            return SpeechDictationCapability(
                localeIdentifier: resolved.identifier,
                isAvailable: false,
                supportsOnDevice: false
            )
        }
        return SpeechDictationCapability(
            localeIdentifier: resolved.identifier,
            isAvailable: recognizer.isAvailable,
            supportsOnDevice: recognizer.supportsOnDeviceRecognition
        )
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
        teardownCapture(resetState: false)
        generation &+= 1
        let currentGen = generation

        let slices = SpeechDictationTextMerger.slice(
            text: initialText,
            utf16Offset: insertionUTF16Offset
        )
        activePrefix = slices.prefix
        activeSuffix = slices.suffix
        activeUpdateHandler = onUpdate
        activeErrorHandler = onError
        audioLevel = 0
        state = .requestingPermission(targetID: targetID)

        let resolvedLocale = SpeechDictationLocaleOption.resolveLocale(
            identifier: localeIdentifier,
            appLocale: appLocale
        )

        Task { @MainActor [weak self] in
            guard let self, self.generation == currentGen else { return }

            let speechStatus = await Self.requestSpeechAuthorization()
            guard self.generation == currentGen else { return }
            guard speechStatus == .authorized else {
                let message = Self.speechDeniedMessage(for: speechStatus)
                self.fail(message: message)
                return
            }

            let micGranted = await Self.requestMicrophoneAuthorization()
            guard self.generation == currentGen else { return }
            guard micGranted else {
                self.fail(
                    message: L10n.string(
                        "Microphone access is required for dictation. Enable Pie under System Settings → Privacy & Security → Microphone."
                    )
                )
                return
            }

            self.beginRecognitionSession(
                targetID: targetID,
                locale: resolvedLocale,
                preferOnDevice: preferOnDevice,
                generation: currentGen
            )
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

    // MARK: - Internal Recognition Setup

    private func beginRecognitionSession(
        targetID: String,
        locale: Locale,
        preferOnDevice: Bool,
        generation expectedGen: UInt64
    ) {
        guard let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer() else {
            fail(message: L10n.string("Speech recognition is not available for this language on this Mac."))
            return
        }
        guard recognizer.isAvailable else {
            fail(message: L10n.string("Apple Speech Recognition is currently unavailable."))
            return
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
            fail(message: L10n.string("No active microphone input device was found."))
            return
        }

        let tapBox = SpeechAudioTapBox(request: request) { [weak self] level in
            Task { @MainActor [weak self] in
                guard let self, self.generation == expectedGen, self.state.isListening else { return }
                self.audioLevel = level
            }
        }
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { buffer, _ in
            tapBox.handleBuffer(buffer)
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            fail(message: L10n.string("Could not start audio input: \(error.localizedDescription)"))
            return
        }

        self.audioEngine = engine
        self.recognitionRequest = request
        self.state = .listening(targetID: targetID, onDevice: useOnDevice)

        self.recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let transcript = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let errorMessage = error?.localizedDescription
            Task { @MainActor [weak self] in
                guard let self, self.generation == expectedGen else { return }
                if let transcript {
                    let merged = SpeechDictationTextMerger.merge(
                        prefix: self.activePrefix,
                        spoken: transcript,
                        suffix: self.activeSuffix
                    )
                    self.activeUpdateHandler?(merged)
                }
                if isFinal {
                    self.teardownCapture(resetState: true)
                } else if let errorMessage {
                    // Stopping cleanly after cancellation shouldn't look like a crash.
                    if self.state.isListening {
                        self.fail(message: errorMessage)
                    } else {
                        self.teardownCapture(resetState: true)
                    }
                }
            }
        }
    }

    private func fail(message: String) {
        let errHandler = activeErrorHandler
        teardownCapture(resetState: false)
        state = .error(message)
        errHandler?(message)
    }

    private func teardownCapture(resetState: Bool) {
        if let engine = audioEngine {
            if engine.isRunning {
                engine.stop()
            }
            engine.inputNode.removeTap(onBus: 0)
        }
        audioEngine = nil

        recognitionRequest?.endAudio()
        recognitionRequest = nil

        recognitionTask?.cancel()
        recognitionTask = nil

        audioLevel = 0
        activePrefix = ""
        activeSuffix = ""
        activeUpdateHandler = nil
        activeErrorHandler = nil

        if resetState {
            state = .idle
        }
    }

    // MARK: - Authorization Bridges

    private static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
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

    private static func requestMicrophoneAuthorization() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    continuation.resume(returning: granted)
                }
            }
        case .denied, .restricted:
            return false
        @unknown default:
            return false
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
