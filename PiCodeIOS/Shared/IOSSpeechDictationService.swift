//
//  IOSSpeechDictationService.swift
//  PiCodeIOS
//
//  Native iOS / iPadOS voice dictation powered by Apple `Speech`
//  (`SFSpeechRecognizer`) and `AVFoundation` (`AVAudioSession` + `AVAudioEngine`)
//  with zero third-party dependencies, automatic punctuation, on-device offline
//  preference, live RMS audio levels, and smart CJK/ASCII draft merging.
//

@preconcurrency import AVFoundation
import Foundation
import Observation
@preconcurrency import Speech
import Synchronization

enum IOSSpeechDictationState: Equatable, Sendable {
    case idle
    case requestingPermission(targetID: String)
    case listening(targetID: String, onDevice: Bool)
    case error(message: String, canOpenSettings: Bool)

    var activeTargetID: String? {
        switch self {
        case .requestingPermission(let id), .listening(let id, _):
            return id
        case .idle, .error:
            return nil
        }
    }

    var isListening: Bool {
        if case .listening = self { return true }
        return false
    }

    var isOnDeviceListening: Bool {
        if case .listening(_, let onDevice) = self { return onDevice }
        return false
    }
}

enum IOSSpeechLocaleOption: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto = "auto"
    case zhCN = "zh-CN"
    case enUS = "en-US"
    case zhTW = "zh-TW"
    case jaJP = "ja-JP"
    case koKR = "ko-KR"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return IOSL10n.string("Match app / system language")
        case .zhCN: return "中文（简体）"
        case .enUS: return "English (US)"
        case .zhTW: return "中文（繁體）"
        case .jaJP: return "日本語"
        case .koKR: return "한국어"
        }
    }

    static func resolveLocale(option: IOSSpeechLocaleOption, appLocale: Locale) -> Locale {
        switch option {
        case .auto:
            let id = appLocale.identifier.lowercased()
            if id.hasPrefix("zh") {
                return Locale(identifier: "zh-CN")
            }
            if id.hasPrefix("en") {
                return Locale(identifier: "en-US")
            }
            return appLocale
        default:
            return Locale(identifier: option.rawValue)
        }
    }
}

enum IOSSpeechTextMerger {
    /// Merges live or finalized dictated text onto an existing draft prefix with
    /// smart ASCII/CJK boundary spacing (parity with desktop `SpeechDictationTextMerger`).
    static func merge(prefix: String, spoken: String) -> String {
        let cleaned = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return prefix }
        guard !prefix.isEmpty else { return cleaned }

        var result = prefix
        if let left = prefix.unicodeScalars.last,
           let right = cleaned.unicodeScalars.first,
           needsSpaceBetween(left: left, right: right) {
            result.append(" ")
        }
        result.append(cleaned)
        return result
    }

    static func needsSpaceBetween(left: UnicodeScalar, right: UnicodeScalar) -> Bool {
        if CharacterSet.whitespacesAndNewlines.contains(left)
            || CharacterSet.whitespacesAndNewlines.contains(right) {
            return false
        }
        let noSpaceAfterLeft = CharacterSet(charactersIn: "([{\"“‘/\\@#")
        let noSpaceBeforeRight = CharacterSet(charactersIn: ".,!?;:)]}\"”’、。，！？；：")
        if noSpaceAfterLeft.contains(left) || noSpaceBeforeRight.contains(right) {
            return false
        }
        if isCJK(left) && isCJK(right) {
            return false
        }
        return isASCIIWordOrTerminalPunct(left) && isASCIIWord(right)
    }

    private static func isASCIIWord(_ s: UnicodeScalar) -> Bool {
        (s.value >= 0x30 && s.value <= 0x39)
            || (s.value >= 0x41 && s.value <= 0x5A)
            || (s.value >= 0x61 && s.value <= 0x7A)
    }

    private static func isASCIIWordOrTerminalPunct(_ s: UnicodeScalar) -> Bool {
        isASCIIWord(s) || s == "." || s == "," || s == "!" || s == "?" || s == ";" || s == ":"
    }

    private static func isCJK(_ s: UnicodeScalar) -> Bool {
        switch s.value {
        case 0x3040...0x30FF,
             0x3400...0x4DBF,
             0x4E00...0x9FFF,
             0xAC00...0xD7AF,
             0xF900...0xFAFF,
             0xFF00...0xFFEF:
            return true
        default:
            return false
        }
    }
}

private struct IOSSpeechCallbackEvent: Sendable {
    let generation: UInt64
    let transcript: String?
    let isFinal: Bool
    let errorMessage: String?
}

/// Thread-safe audio tap forwarder isolated off `@MainActor` so CoreAudio's
/// background render queue never touches actor-isolated state or races
/// `append(_:)` against `endAudio()`.
private nonisolated final class IOSSpeechAudioTapBox: @unchecked Sendable {
    private struct Holder: @unchecked Sendable {
        var request: SFSpeechAudioBufferRecognitionRequest?
    }

    private let state: Mutex<Holder>
    private let onLevel: @Sendable (Float) -> Void
    private let lastReportTime = Mutex<CFAbsoluteTime>(0)

    init(
        request: SFSpeechAudioBufferRecognitionRequest,
        onLevel: @escaping @Sendable (Float) -> Void
    ) {
        self.state = Mutex(Holder(request: request))
        self.onLevel = onLevel
    }

    func installTap(on inputNode: AVAudioInputNode, format: AVAudioFormat) {
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            self?.handlePCMBuffer(buffer)
        }
    }

    func startRecognitionTask(
        recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        generation: UInt64,
        onEvent: @escaping @Sendable (IOSSpeechCallbackEvent) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            let event = IOSSpeechCallbackEvent(
                generation: generation,
                transcript: result?.bestTranscription.formattedString,
                isFinal: result?.isFinal ?? false,
                errorMessage: error?.localizedDescription
            )
            onEvent(event)
        }
    }

    func handlePCMBuffer(_ buffer: AVAudioPCMBuffer) {
        let appended = state.withLock { holder -> Bool in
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

        onLevel(Self.normalizedRMS(of: buffer))
    }

    func endAudioAndInvalidate() {
        state.withLock { holder in
            holder.request?.endAudio()
            holder.request = nil
        }
    }

    static func normalizedRMS(of buffer: AVAudioPCMBuffer) -> Float {
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return 0 }
        let step = max(1, frameCount / 128)
        var sum: Float = 0
        var count = 0
        var idx = 0

        if let data = buffer.floatChannelData {
            let samples = data[0]
            while idx < frameCount {
                let s = samples[idx]
                sum += s * s
                count += 1
                idx += step
            }
        } else if let data = buffer.int16ChannelData {
            let samples = data[0]
            while idx < frameCount {
                let s = Float(samples[idx]) / Float(Int16.max)
                sum += s * s
                count += 1
                idx += step
            }
        } else {
            return 0
        }

        guard count > 0 else { return 0 }
        let rms = sqrt(sum / Float(count))
        // Convert to perceptual 0...1 range suitable for speech volume bars.
        let boosted = min(1.0, max(0.0, (rms - 0.008) * 6.5))
        return boosted
    }
}

@Observable
@MainActor
final class IOSSpeechDictationController {
    private(set) var state: IOSSpeechDictationState = .idle
    private(set) var audioLevel: Float = 0
    private(set) var lastError: String?
    private(set) var lastErrorCanOpenSettings = false

    private var audioEngine: AVAudioEngine?
    private var tapBox: IOSSpeechAudioTapBox?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var activePrefix = ""
    private var onTextUpdate: ((String) -> Void)?
    private var generation: UInt64 = 0
    private var interruptionObserver: NSObjectProtocol?

    init() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.state.isListening else { return }
                self.stop()
            }
        }
    }

    func isListening(for targetID: String) -> Bool {
        if case .listening(let id, _) = state { return id == targetID }
        return false
    }

    func isRequesting(for targetID: String) -> Bool {
        if case .requestingPermission(let id) = state { return id == targetID }
        return false
    }

    func clearError() {
        lastError = nil
        lastErrorCanOpenSettings = false
        if case .error = state {
            state = .idle
        }
    }

    func toggle(
        targetID: String,
        currentText: String,
        localeOption: IOSSpeechLocaleOption,
        appLocale: Locale,
        preferOnDevice: Bool,
        onTextUpdate: @escaping (String) -> Void
    ) {
        if state.activeTargetID == targetID {
            stop()
            return
        }
        start(
            targetID: targetID,
            currentText: currentText,
            localeOption: localeOption,
            appLocale: appLocale,
            preferOnDevice: preferOnDevice,
            onTextUpdate: onTextUpdate
        )
    }

    func start(
        targetID: String,
        currentText: String,
        localeOption: IOSSpeechLocaleOption,
        appLocale: Locale,
        preferOnDevice: Bool,
        onTextUpdate: @escaping (String) -> Void
    ) {
        stopInternal(resetState: false)
        clearError()

        generation &+= 1
        let activeGen = generation
        state = .requestingPermission(targetID: targetID)
        activePrefix = currentText
        self.onTextUpdate = onTextUpdate

        Task { @MainActor [weak self] in
            guard let self, self.generation == activeGen else { return }

            // 1. Speech Recognition authorization.
            let speechStatus = await Self.requestSpeechAuthorization()
            guard self.generation == activeGen else { return }
            switch speechStatus {
            case .authorized:
                break
            case .denied:
                self.fail(
                    IOSL10n.string("Speech Recognition permission was denied. Enable Pie in iOS Settings."),
                    canOpenSettings: true
                )
                return
            case .restricted:
                self.fail(
                    IOSL10n.string("Speech Recognition is restricted on this device."),
                    canOpenSettings: false
                )
                return
            case .notDetermined:
                self.fail(
                    IOSL10n.string("Speech Recognition permission is required for voice input."),
                    canOpenSettings: true
                )
                return
            @unknown default:
                self.fail(
                    IOSL10n.string("Speech Recognition is currently unavailable."),
                    canOpenSettings: false
                )
                return
            }

            // 2. Microphone authorization.
            let micGranted = await Self.requestMicrophoneAuthorization()
            guard self.generation == activeGen else { return }
            guard micGranted else {
                self.fail(
                    IOSL10n.string("Microphone access is required for voice input. Enable Pie in iOS Settings."),
                    canOpenSettings: true
                )
                return
            }

            // 3. Resolve recognizer & start audio engine.
            let locale = IOSSpeechLocaleOption.resolveLocale(option: localeOption, appLocale: appLocale)
            guard let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(),
                  recognizer.isAvailable else {
                self.fail(
                    IOSL10n.string("Speech recognition is not available for this language right now."),
                    canOpenSettings: false
                )
                return
            }

            do {
                let onDevice = try self.beginCapture(
                    recognizer: recognizer,
                    preferOnDevice: preferOnDevice,
                    generation: activeGen
                )
                self.state = .listening(targetID: targetID, onDevice: onDevice)
            } catch {
                self.stopInternal(resetState: false)
                self.fail(error.localizedDescription, canOpenSettings: false)
            }
        }
    }

    func stop() {
        stopInternal(resetState: true)
    }

    // MARK: - Capture Engine

    private func beginCapture(
        recognizer: SFSpeechRecognizer,
        preferOnDevice: Bool,
        generation activeGen: UInt64
    ) throws -> Bool {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: [.duckOthers])
        try session.setActive(true, options: .notifyOthersOnDeactivation)

        let engine = AVAudioEngine()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.taskHint = .dictation

        let useOnDevice = preferOnDevice && recognizer.supportsOnDeviceRecognition
        if useOnDevice {
            request.requiresOnDeviceRecognition = true
        }

        let box = IOSSpeechAudioTapBox(request: request) { [weak self] level in
            Task { @MainActor [weak self] in
                guard let self, self.generation == activeGen, self.state.isListening else { return }
                self.audioLevel = level
            }
        }

        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw NSError(
                domain: "IOSSpeechDictation",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: IOSL10n.string("Microphone audio format is unavailable.")]
            )
        }

        box.installTap(on: inputNode, format: format)

        engine.prepare()
        try engine.start()

        self.audioEngine = engine
        self.tapBox = box

        self.recognitionTask = box.startRecognitionTask(
            recognizer: recognizer,
            request: request,
            generation: activeGen
        ) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleRecognitionEvent(event)
            }
        }

        return useOnDevice
    }

    private func handleRecognitionEvent(_ event: IOSSpeechCallbackEvent) {
        guard event.generation == generation else { return }

        if let transcript = event.transcript, !transcript.isEmpty {
            let merged = IOSSpeechTextMerger.merge(prefix: activePrefix, spoken: transcript)
            onTextUpdate?(merged)
        }

        if event.isFinal {
            stopInternal(resetState: true)
            return
        }

        if let errorMessage = event.errorMessage {
            // Suppress benign cancellation errors emitted right after user taps Stop.
            if state.isListening {
                stopInternal(resetState: false)
                fail(errorMessage, canOpenSettings: false)
            }
        }
    }

    private func stopInternal(resetState: Bool) {
        generation &+= 1

        tapBox?.endAudioAndInvalidate()
        tapBox = nil

        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            if engine.isRunning {
                engine.stop()
            }
            audioEngine = nil
        }

        recognitionTask?.cancel()
        recognitionTask = nil

        onTextUpdate = nil
        audioLevel = 0

        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)

        if resetState {
            state = .idle
        }
    }

    private func fail(_ message: String, canOpenSettings: Bool) {
        audioLevel = 0
        lastError = message
        lastErrorCanOpenSettings = canOpenSettings
        state = .error(message: message, canOpenSettings: canOpenSettings)
    }

    // MARK: - Permission Requests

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
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            return true
        case .denied:
            return false
        case .undetermined:
            return await AVAudioApplication.requestRecordPermission()
        @unknown default:
            return false
        }
    }
}
