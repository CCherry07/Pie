//
//  TerminalSessionManager.swift
//  PiCode
//
//  Independent lifecycle manager for per-session interactive PTY shells backed
//  by SwiftTerm (`LocalProcessTerminalView`).
//
//  PTY shells intentionally outlive view dismissal (`dismantleNSView`), session
//  switching, `AppState.pruneControllers(limit:)`, and `PiSessionController.restart()`
//  so running dev servers, watchers, and interactive shells are never interrupted.
//  Processes are terminated only on explicit user Restart/Kill, session deletion
//  or close, or app termination (`stopAll()`).
//

import AppKit
import Darwin
import Foundation
import Observation
import SwiftTerm
import SwiftUI

// MARK: - Launch configuration

/// Resolved shell launch parameters for a managed PTY session.
struct TerminalLaunchConfiguration: Sendable, Equatable {
    var executable: String
    var arguments: [String]
    var environment: [String]
    var workingDirectory: String

    /// Resolves the user's preferred login shell (`$SHELL`, falling back to `/bin/zsh`)
    /// with `-l` and `TERM=xterm-256color` rooted at `workingDirectory`.
    static func loginShell(
        workingDirectory: String,
        processEnvironment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) -> TerminalLaunchConfiguration {
        let shell = resolveShellExecutable(environment: processEnvironment, fileManager: fileManager)
        let directory = resolveWorkingDirectory(workingDirectory, fileManager: fileManager)
        let environment = buildEnvironment(
            shellExecutable: shell,
            base: processEnvironment
        )
        return TerminalLaunchConfiguration(
            executable: shell,
            arguments: ["-l"],
            environment: environment,
            workingDirectory: directory
        )
    }

    static func resolveShellExecutable(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) -> String {
        if let raw = environment["SHELL"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty,
           fileManager.isExecutableFile(atPath: raw) {
            return raw
        }
        return "/bin/zsh"
    }

    static func resolveWorkingDirectory(
        _ candidate: String,
        fileManager: FileManager = .default
    ) -> String {
        let expanded = (candidate as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        if !expanded.isEmpty,
           fileManager.fileExists(atPath: expanded, isDirectory: &isDirectory),
           isDirectory.boolValue {
            return expanded
        }
        return NSHomeDirectory()
    }

    static func buildEnvironment(
        shellExecutable: String,
        base: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String] {
        var env = base
        // Strip app-internal and test-harness variables so interactive shells
        // start with a clean user environment.
        for key in Array(env.keys) {
            if key.hasPrefix("PICODE_") || key.hasPrefix("XCTest") {
                env.removeValue(forKey: key)
            }
        }
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "PiCode"
        env["SHELL"] = shellExecutable
        if env["LANG"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
            env["LANG"] = "en_US.UTF-8"
        }
        if env["HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
            env["HOME"] = NSHomeDirectory()
        }
        return env.keys.sorted().map { "\($0)=\(env[$0] ?? "")" }
    }
}

// MARK: - SwiftTerm host view

/// `LocalProcessTerminalView` subclass configured with PiCode's dark/light
/// terminal palette and global `⌃\`` shortcut detection helpers.
final class PiTerminalView: LocalProcessTerminalView {
    /// Physical ANSI keycode for the backtick / grave accent key (`kVK_ANSI_Grave`).
    private static let ansiGraveKeyCode: UInt16 = 50

    var onAppearanceChanged: (() -> Void)?
    var onOpenLink: ((URL) -> Void)?
    var onDetectedLocalURLs: (([URL]) -> Void)?
    var shouldSniffLocalURLs: (() -> Bool)?
    private var appliedColorScheme: ColorScheme?
    private var oscCursorColorOverride: SwiftTerm.Color?
    private var sniffTailBytes: [UInt8] = []
    private var sniffTailDirty = false
    private var sniffTask: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        installCursorColorOSCHandlers()
    }

    override init(frame: CGRect, font: NSFont? = nil, options: TerminalOptions) {
        super.init(frame: frame, font: font, options: options)
        installCursorColorOSCHandlers()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        installCursorColorOSCHandlers()
    }

    func cancelPendingSniff() {
        sniffTask?.cancel()
        sniffTask = nil
        sniffTailBytes.removeAll(keepingCapacity: false)
        sniffTailDirty = false
    }

    isolated deinit {
        sniffTask?.cancel()
    }

    /// Work around SwiftTerm 1.21.0's `TerminalDelegate` signature mismatch:
    /// `Terminal` dispatches OSC 12 / OSC 112 to 2-arg `setCursorColor(source:color:)`,
    /// which hits the no-op protocol extension default because `TerminalView` only
    /// implements 3-arg `setCursorColor(source:color:textColor:)`.
    private func installCursorColorOSCHandlers() {
        let terminal = getTerminal()
        terminal.registerOscHandler(code: 12) { [weak self] data in
            let payload = Array(data)
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleOSC12CursorColor(payload[...])
                }
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.handleOSC12CursorColor(payload[...])
                }
            }
        }
        terminal.registerOscHandler(code: 112) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleOSC112ResetCursorColor()
                }
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.handleOSC112ResetCursorColor()
                }
            }
        }
    }

    private func handleOSC12CursorColor(_ data: ArraySlice<UInt8>) {
        guard let raw = String(bytes: data, encoding: .utf8) else { return }
        let firstParam = raw
            .split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
            .first
            .map(String.init) ?? ""
        let spec = firstParam.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spec.isEmpty else { return }

        let terminal = getTerminal()
        if spec == "?" {
            let reported = oscCursorColorOverride
                ?? Self.themeCaretSwiftTermColor(for: appliedColorScheme ?? .dark)
            terminal.sendResponse(text: "\u{1b}]12;\(reported.formatted())\u{1b}\\")
            return
        }

        guard let parsed = Self.parseOSCCursorColor(spec) else { return }
        oscCursorColorOverride = parsed
        terminal.cursorColor = parsed
        let textColor = Self.contrastingCaretTextSwiftTermColor(for: parsed)
        setCursorColor(source: terminal, color: parsed, textColor: textColor)
    }

    private func handleOSC112ResetCursorColor() {
        oscCursorColorOverride = nil
        let terminal = getTerminal()
        terminal.cursorColor = nil
        applyThemeCaretColors(for: appliedColorScheme ?? .dark)
    }

    static func parseOSCCursorColor(_ spec: String) -> SwiftTerm.Color? {
        let trimmed = spec.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsed = SwiftTerm.Color.parse(trimmed) {
            return parsed
        }
        switch trimmed.lowercased() {
        case "black": return swiftTermColor(rgb: 0x000000)
        case "white": return swiftTermColor(rgb: 0xFFFFFF)
        case "gray", "grey": return swiftTermColor(rgb: 0x808080)
        case "red": return swiftTermColor(rgb: 0xFF0000)
        case "green": return swiftTermColor(rgb: 0x00FF00)
        case "blue": return swiftTermColor(rgb: 0x0000FF)
        case "yellow": return swiftTermColor(rgb: 0xFFFF00)
        case "cyan": return swiftTermColor(rgb: 0x00FFFF)
        case "magenta": return swiftTermColor(rgb: 0xFF00FF)
        default: return nil
        }
    }

    /// Picks a high-contrast text color for glyphs under a block cursor based on
    /// WCAG relative luminance so text remains legible when OSC 12 sets a light
    /// cursor in a light Pie window (or a dark cursor in a dark Pie window).
    static func contrastingCaretTextSwiftTermColor(for cursorColor: SwiftTerm.Color) -> SwiftTerm.Color {
        func linearize(_ channel: UInt16) -> Double {
            let srgb = Double(channel) / 65535.0
            return srgb <= 0.04045 ? srgb / 12.92 : pow((srgb + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linearize(cursorColor.red)
            + 0.7152 * linearize(cursorColor.green)
            + 0.0722 * linearize(cursorColor.blue)
        return luminance >= 0.25
            ? swiftTermColor(rgb: 0x171717)
            : swiftTermColor(rgb: 0xFFFFFF)
    }

    private static func themeCaretRGB(for colorScheme: ColorScheme) -> (caret: UInt32, text: UInt32) {
        switch colorScheme {
        case .dark:
            return (caret: 0xE5E5E5, text: 0x171717)
        case .light:
            return (caret: 0x1A1A1A, text: 0xFFFFFF)
        @unknown default:
            return (caret: 0xE5E5E5, text: 0x171717)
        }
    }

    private static func themeCaretSwiftTermColor(for colorScheme: ColorScheme) -> SwiftTerm.Color {
        swiftTermColor(rgb: themeCaretRGB(for: colorScheme).caret)
    }

    private func applyThemeCaretColors(for colorScheme: ColorScheme) {
        let colors = Self.themeCaretRGB(for: colorScheme)
        setCursorColor(
            source: getTerminal(),
            color: Self.swiftTermColor(rgb: colors.caret),
            textColor: Self.swiftTermColor(rgb: colors.text)
        )
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChanged?()
    }

    override func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        if let url = URL(string: link),
           let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https",
           let onOpenLink {
            onOpenLink(url)
            return
        }
        super.requestOpenLink(source: source, link: link, params: params)
    }

    override func dataReceived(slice: ArraySlice<UInt8>) {
        super.dataReceived(slice: slice)
        guard onDetectedLocalURLs != nil, !slice.isEmpty else { return }
        if let shouldSniff = shouldSniffLocalURLs, !shouldSniff() {
            if !sniffTailBytes.isEmpty { sniffTailBytes.removeAll(keepingCapacity: false) }
            return
        }
        // Append raw UTF-8 bytes into a bounded 4 KB sliding tail without decoding on every chunk.
        let maxTailBytes = 4_096
        if slice.count >= maxTailBytes {
            sniffTailBytes.replaceSubrange(sniffTailBytes.startIndex..<sniffTailBytes.endIndex, with: slice.suffix(maxTailBytes))
        } else {
            sniffTailBytes.append(contentsOf: slice)
            if sniffTailBytes.count > maxTailBytes {
                sniffTailBytes.removeFirst(sniffTailBytes.count - maxTailBytes)
            }
        }
        // Only schedule regex scanning when a chunk actually contains `:` (required by http:// or host:port).
        if slice.contains(0x3A) {
            sniffTailDirty = true
        }
        guard sniffTailDirty, sniffTask == nil else { return }
        sniffTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let self else { return }
            self.sniffTask = nil
            guard self.sniffTailDirty else { return }
            self.sniffTailDirty = false
            let bytesSnapshot = self.sniffTailBytes
            let detected = await Task.detached(priority: .utility) { () -> [URL] in
                let text = String(decoding: bytesSnapshot, as: UTF8.self)
                return LocalDevURLDetector.extractURLs(from: text)
            }.value
            if !detected.isEmpty {
                self.onDetectedLocalURLs?(detected)
            }
        }
    }

    /// Matches `⌃\`` (Control + Backtick) without Command, Option, or Shift.
    /// Checking both `charactersIgnoringModifiers` and physical ANSI grave keycode
    /// keeps the toggle working under non-ASCII / CJK input sources too.
    static func isToggleTerminalShortcut(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        let modifiers = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        guard modifiers == [.control] else { return false }
        return event.charactersIgnoringModifiers == "`" || event.keyCode == ansiGraveKeyCode
    }

    static func backgroundNSColor(for colorScheme: ColorScheme) -> NSColor {
        switch colorScheme {
        case .dark:
            // Matches `AppTheme.background` (#171717) verbatim in dark mode.
            return NSColor(rgb: 0x171717)
        case .light:
            // High-contrast light canvas matching `AppTheme.background`.
            return NSColor(rgb: 0xFFFFFF)
        @unknown default:
            return NSColor(rgb: 0x171717)
        }
    }

    static func effectiveColorScheme(for appearance: NSAppearance) -> ColorScheme {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
    }

    func applyTheme(colorScheme: ColorScheme, force: Bool = false) {
        guard force || appliedColorScheme != colorScheme else { return }
        appliedColorScheme = colorScheme

        let background = Self.backgroundNSColor(for: colorScheme)
        let foreground: NSColor
        let selectionBackground: NSColor
        let selectionForeground: NSColor
        let ansiPalette: [SwiftTerm.Color]

        switch colorScheme {
        case .dark:
            foreground = NSColor(rgb: 0xE5E5E5)
            selectionBackground = NSColor(rgb: 0x3A4F6B)
            selectionForeground = NSColor(rgb: 0xFFFFFF)
            ansiPalette = Self.darkANSIPalette
        case .light:
            foreground = NSColor(rgb: 0x1A1A1A)
            selectionBackground = NSColor(rgb: 0xB8D4F5)
            selectionForeground = NSColor(rgb: 0x111111)
            ansiPalette = Self.lightANSIPalette
        @unknown default:
            foreground = NSColor(rgb: 0xE5E5E5)
            selectionBackground = NSColor(rgb: 0x3A4F6B)
            selectionForeground = NSColor(rgb: 0xFFFFFF)
            ansiPalette = Self.darkANSIPalette
        }

        nativeBackgroundColor = background
        nativeForegroundColor = foreground
        if let override = oscCursorColorOverride {
            setCursorColor(
                source: getTerminal(),
                color: override,
                textColor: Self.contrastingCaretTextSwiftTermColor(for: override)
            )
        } else {
            applyThemeCaretColors(for: colorScheme)
        }
        selectedTextBackgroundColor = selectionBackground
        selectedTextForegroundColor = selectionForeground
        installColors(ansiPalette)
    }

    /// Context-menu callback for selected terminal text: `target == nil` opens
    /// Quick Annotation; `.sidecar` / `.main` routes directly.
    var onSelectionContextAction: ((AnnotationRouteTarget?, String) -> Void)?

    override func menu(for event: NSEvent) -> NSMenu? {
        let baseMenu = super.menu(for: event) ?? NSMenu()
        guard selectionActive,
              let text = getSelection(),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              onSelectionContextAction != nil else {
            return baseMenu
        }

        let menu = (baseMenu.copy() as? NSMenu) ?? baseMenu
        if !menu.items.isEmpty {
            menu.addItem(.separator())
        }

        let annotateItem = NSMenuItem(
            title: L10n.string("Annotate Selection…"),
            action: #selector(handleAnnotateSelectionMenuItem),
            keyEquivalent: ""
        )
        annotateItem.target = self
        menu.addItem(annotateItem)

        let sidecarItem = NSMenuItem(
            title: L10n.string("Ask Sidecar"),
            action: #selector(handleAskSidecarMenuItem),
            keyEquivalent: ""
        )
        sidecarItem.target = self
        menu.addItem(sidecarItem)

        let mainItem = NSMenuItem(
            title: L10n.string("Quote in Main Chat"),
            action: #selector(handleQuoteInMainMenuItem),
            keyEquivalent: ""
        )
        mainItem.target = self
        menu.addItem(mainItem)

        return menu
    }

    @objc private func handleAnnotateSelectionMenuItem() {
        guard let text = getSelection(), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        onSelectionContextAction?(nil, text)
    }

    @objc private func handleAskSidecarMenuItem() {
        guard let text = getSelection(), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        onSelectionContextAction?(.sidecar, text)
    }

    @objc private func handleQuoteInMainMenuItem() {
        guard let text = getSelection(), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        onSelectionContextAction?(.main, text)
    }

    private static func swiftTermColor(rgb: UInt32) -> SwiftTerm.Color {
        let r = UInt16((rgb >> 16) & 0xff)
        let g = UInt16((rgb >> 8) & 0xff)
        let b = UInt16(rgb & 0xff)
        return SwiftTerm.Color(red: r * 257, green: g * 257, blue: b * 257)
    }

    private static let darkANSIPalette: [SwiftTerm.Color] = [
        swiftTermColor(rgb: 0x1F1F1F), // 0 black
        swiftTermColor(rgb: 0xE06C75), // 1 red
        swiftTermColor(rgb: 0x7EC699), // 2 green
        swiftTermColor(rgb: 0xE5C07B), // 3 yellow
        swiftTermColor(rgb: 0x61AFEF), // 4 blue
        swiftTermColor(rgb: 0xC678DD), // 5 magenta
        swiftTermColor(rgb: 0x56B6C2), // 6 cyan
        swiftTermColor(rgb: 0xD4D4D4), // 7 white
        swiftTermColor(rgb: 0x6E6E6E), // 8 bright black
        swiftTermColor(rgb: 0xF28B94), // 9 bright red
        swiftTermColor(rgb: 0x98D8B1), // 10 bright green
        swiftTermColor(rgb: 0xF0D196), // 11 bright yellow
        swiftTermColor(rgb: 0x7CC2FA), // 12 bright blue
        swiftTermColor(rgb: 0xD99BE8), // 13 bright magenta
        swiftTermColor(rgb: 0x76D0DC), // 14 bright cyan
        swiftTermColor(rgb: 0xFFFFFF)  // 15 bright white
    ]

    private static let lightANSIPalette: [SwiftTerm.Color] = [
        swiftTermColor(rgb: 0x1A1A1A), // 0 black
        swiftTermColor(rgb: 0xC72E36), // 1 red
        swiftTermColor(rgb: 0x1F7A3E), // 2 green
        swiftTermColor(rgb: 0x9A6700), // 3 yellow
        swiftTermColor(rgb: 0x0969DA), // 4 blue
        swiftTermColor(rgb: 0x8250DF), // 5 magenta
        swiftTermColor(rgb: 0x0E7C86), // 6 cyan
        swiftTermColor(rgb: 0x57606A), // 7 white
        swiftTermColor(rgb: 0x6E7781), // 8 bright black
        swiftTermColor(rgb: 0xCF222E), // 9 bright red
        swiftTermColor(rgb: 0x1A7F37), // 10 bright green
        swiftTermColor(rgb: 0xBF8700), // 11 bright yellow
        swiftTermColor(rgb: 0x218BFF), // 12 bright blue
        swiftTermColor(rgb: 0xA475F9), // 13 bright magenta
        swiftTermColor(rgb: 0x1B9AAA), // 14 bright cyan
        swiftTermColor(rgb: 0x24292F)  // 15 bright white
    ]
}

// MARK: - Managed PTY session

/// A single session-scoped interactive PTY shell instance.
@Observable
@MainActor
final class ManagedPTYSession: Identifiable {
    let id = UUID()
    private(set) var key: String
    let workingDirectory: String
    let shellExecutable: String
    let terminalView: PiTerminalView

    private(set) var title: String = ""
    private(set) var currentDirectory: String?
    private(set) var exitCode: Int32?
    private(set) var isRunning: Bool = false
    private(set) var hasExited: Bool = false

    /// Weak view-level delegate forwarded while `PTYTerminalView` is mounted.
    /// `ManagedPTYSession` retains its own `processBridge` so process exit,
    /// title, and directory updates are still captured while the panel is hidden
    /// or another session is active.
    @ObservationIgnored weak var viewDelegate: (any LocalProcessTerminalViewDelegate)?
    @ObservationIgnored private var processBridge: ProcessDelegateBridge?
    @ObservationIgnored private var didStop = false
    @ObservationIgnored private(set) var launchedPID: pid_t = 0
    @ObservationIgnored private var lastRawReportedDirectory: String?
    @ObservationIgnored private var directoryVerifyTask: Task<Void, Never>?
    @ObservationIgnored private let startedAt: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()

    init(key: String, configuration: TerminalLaunchConfiguration) {
        self.key = key
        self.workingDirectory = configuration.workingDirectory
        self.shellExecutable = configuration.executable

        let initialFrame = NSRect(x: 0, y: 0, width: 800, height: 200)
        let view = PiTerminalView(frame: initialFrame)
        view.font = Typography.monospacedNSFont(size: Typography.baseSize - 2, weight: .regular)
        view.allowMouseReporting = true
        view.optionAsMetaKey = true
        view.useBrightColors = true
        let initialScheme = PiTerminalView.effectiveColorScheme(
            for: NSApp?.effectiveAppearance ?? NSAppearance(named: .darkAqua) ?? NSAppearance.currentDrawing()
        )
        view.applyTheme(colorScheme: initialScheme, force: true)
        self.terminalView = view

        let bridge = ProcessDelegateBridge(session: self)
        self.processBridge = bridge
        view.processDelegate = bridge

        start(configuration: configuration)
    }

    func updateKey(_ newKey: String) {
        key = newKey
    }

    /// Sends a shell command line into the running PTY. If the shell just booted
    /// milliseconds ago, defers briefly so login shell initialization completes
    /// before executing the command.
    func sendCommand(_ command: String) {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, isRunning else { return }
        let payload = trimmed + "\n"
        let age = CFAbsoluteTimeGetCurrent() - startedAt
        if age >= 0.35 {
            terminalView.send(txt: payload)
        } else {
            let delayNs = UInt64(max(0.05, 0.35 - age) * 1_000_000_000)
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: delayNs)
                guard let self, self.isRunning, !self.didStop else { return }
                self.terminalView.send(txt: payload)
            }
        }
    }

    private func start(configuration: TerminalLaunchConfiguration) {
        terminalView.startProcess(
            executable: configuration.executable,
            args: configuration.arguments,
            environment: configuration.environment,
            execName: nil,
            currentDirectory: configuration.workingDirectory
        )
        launchedPID = terminalView.process.shellPid
        isRunning = terminalView.process.running
        hasExited = !isRunning
        exitCode = nil
    }

    /// Terminates the underlying PTY process group cleanly.
    ///
    /// Interactive login shells (`zsh -l`, `bash -l`) ignore `SIGTERM` by POSIX
    /// convention, so we signal the whole process group (`-pid`, created by
    /// `forkpty`'s `setsid()`) with `SIGHUP` + `SIGTERM` before invoking
    /// `LocalProcessTerminalView.terminate()`. Returns the child PID when it is
    /// still an unreaped child so `stopAll()` can synchronously reap/escalate on
    /// app exit with zero orphan shells.
    @discardableResult
    func stopProcess(waitForExit: Bool = false) -> pid_t? {
        guard !didStop else { return nil }
        didStop = true

        let pid = launchedPID > 0 ? launchedPID : terminalView.process.shellPid
        let shouldTerminateProcess = terminalView.process.running || (!hasExited && pid > 0)

        directoryVerifyTask?.cancel()
        directoryVerifyTask = nil
        terminalView.cancelPendingSniff()
        terminalView.processDelegate = nil
        terminalView.onAppearanceChanged = nil
        terminalView.onOpenLink = nil
        terminalView.onDetectedLocalURLs = nil
        terminalView.shouldSniffLocalURLs = nil
        terminalView.onSelectionContextAction = nil
        viewDelegate = nil
        processBridge = nil
        isRunning = false

        guard shouldTerminateProcess, pid > 0 else {
            return nil
        }

        // Verify `pid` is still our live unreaped child before signaling so we
        // can never send signals to an already-reaped or recycled PID.
        var status: Int32 = 0
        guard Darwin.waitpid(pid, &status, WNOHANG) == 0 else {
            return nil
        }

        // Signal the entire PTY process group (shell + foreground dev servers).
        Darwin.kill(-pid, SIGHUP)
        Darwin.kill(pid, SIGHUP)
        Darwin.kill(-pid, SIGTERM)
        terminalView.terminate()

        if waitForExit {
            return pid
        }

        // Non-blocking reap & SIGKILL fallback for interactive Restart/Delete.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.25) {
            Self.reapOrEscalate(pid: pid)
        }
        return nil
    }

    isolated deinit {
        stopProcess()
    }

    /// Decodes the raw POSIX `waitpid` status that SwiftTerm 1.21.0 passes to
    /// `processTerminated(source:exitCode:)` into a standard Unix exit code.
    nonisolated static func decodeExitCode(rawWaitStatus: Int32?) -> Int32? {
        guard let rawWaitStatus else { return nil }
        let signal = rawWaitStatus & 0x7f
        if signal == 0 {
            // WIFEXITED -> WEXITSTATUS
            return (rawWaitStatus >> 8) & 0xff
        }
        if signal != 0x7f {
            // WIFSIGNALED -> Unix 128 + WTERMSIG convention
            return 128 + signal
        }
        return rawWaitStatus
    }

    /// Normalizes OSC 7 reported directories (`file://host/path` or plain path).
    nonisolated static func normalizeReportedDirectory(
        _ raw: String?,
        fileManager: FileManager = .default
    ) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        let candidate: String
        if trimmed.hasPrefix("file://"), let url = URL(string: trimmed) {
            candidate = url.path
        } else {
            candidate = trimmed
        }
        var isDirectory: ObjCBool = false
        guard !candidate.isEmpty,
              fileManager.fileExists(atPath: candidate, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return nil
        }
        return candidate
    }

    private nonisolated static func reapOrEscalate(pid: pid_t) {
        var status: Int32 = 0
        if Darwin.waitpid(pid, &status, WNOHANG) == 0 {
            Darwin.kill(-pid, SIGKILL)
            Darwin.kill(pid, SIGKILL)
            for _ in 0..<5 {
                if Darwin.waitpid(pid, &status, WNOHANG) != 0 { break }
                usleep(10_000)
            }
        }
    }

    fileprivate func handleSizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {
        viewDelegate?.sizeChanged(source: source, newCols: newCols, newRows: newRows)
    }

    fileprivate func handleTitleChanged(source: LocalProcessTerminalView, title: String) {
        if self.title != title {
            self.title = title
        }
        viewDelegate?.setTerminalTitle(source: source, title: title)
    }

    fileprivate func handleCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        if directory != lastRawReportedDirectory {
            lastRawReportedDirectory = directory
            let raw = directory
            directoryVerifyTask?.cancel()
            directoryVerifyTask = Task { [weak self] in
                let normalized = await Task.detached(priority: .utility) {
                    Self.normalizeReportedDirectory(raw)
                }.value
                guard !Task.isCancelled, let self else { return }
                if let normalized, self.currentDirectory != normalized {
                    self.currentDirectory = normalized
                }
            }
        }
        viewDelegate?.hostCurrentDirectoryUpdate(source: source, directory: directory)
    }

    fileprivate func handleProcessTerminated(source: TerminalView, rawExitCode: Int32?) {
        guard !didStop else { return }
        let decoded = Self.decodeExitCode(rawWaitStatus: rawExitCode)
        isRunning = false
        hasExited = true
        exitCode = decoded
        viewDelegate?.processTerminated(source: source, exitCode: decoded)
    }

    /// Swift 6 concurrency bridge for SwiftTerm's non-`@MainActor`
    /// `LocalProcessTerminalViewDelegate` protocol.
    private final class ProcessDelegateBridge: @unchecked Sendable, LocalProcessTerminalViewDelegate {
        weak var session: ManagedPTYSession?

        init(session: ManagedPTYSession) {
            self.session = session
        }

        nonisolated func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    session?.handleSizeChanged(source: source, newCols: newCols, newRows: newRows)
                }
            } else {
                Task { @MainActor [weak session] in
                    guard let session else { return }
                    session.handleSizeChanged(source: session.terminalView, newCols: newCols, newRows: newRows)
                }
            }
        }

        nonisolated func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    session?.handleTitleChanged(source: source, title: title)
                }
            } else {
                Task { @MainActor [weak session] in
                    guard let session else { return }
                    session.handleTitleChanged(source: session.terminalView, title: title)
                }
            }
        }

        nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    session?.handleCurrentDirectoryUpdate(source: source, directory: directory)
                }
            } else {
                Task { @MainActor [weak session] in
                    guard let session else { return }
                    session.handleCurrentDirectoryUpdate(source: session.terminalView, directory: directory)
                }
            }
        }

        nonisolated func processTerminated(source: TerminalView, exitCode: Int32?) {
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    session?.handleProcessTerminated(source: source, rawExitCode: exitCode)
                }
            } else {
                Task { @MainActor [weak session] in
                    guard let session else { return }
                    session.handleProcessTerminated(source: session.terminalView, rawExitCode: exitCode)
                }
            }
        }
    }
}

// MARK: - Terminal session manager

/// Owns all active PTY shell sessions keyed by `AppState` controller key.
@Observable
@MainActor
final class TerminalSessionManager {
    private var sessions: [String: ManagedPTYSession] = [:]

    @ObservationIgnored private let configurationProvider: (String) -> TerminalLaunchConfiguration

    init(
        configurationProvider: @escaping (String) -> TerminalLaunchConfiguration = { workingDirectory in
            TerminalLaunchConfiguration.loginShell(workingDirectory: workingDirectory)
        }
    ) {
        self.configurationProvider = configurationProvider
    }

    /// Pure lookup without side effects, safe to read inside SwiftUI `body`.
    func existingSession(for key: String) -> ManagedPTYSession? {
        sessions[key]
    }

    var activeSessionKeys: Set<String> {
        Set(sessions.keys)
    }

    @ObservationIgnored var onOpenWebURL: ((URL) -> Void)?
    @ObservationIgnored var onDetectedLocalURLs: ((String, [URL]) -> Void)?

    /// Lazily returns the existing PTY session for `key`, or spawns a fresh
    /// login shell rooted at `workingDirectory` if none exists yet.
    @discardableResult
    func session(for key: String, workingDirectory: String) -> ManagedPTYSession {
        if let existing = sessions[key] {
            return existing
        }
        let created = ManagedPTYSession(
            key: key,
            configuration: configurationProvider(workingDirectory)
        )
        wireBrowserHooks(for: created)
        sessions[key] = created
        return created
    }

    /// Stops any existing PTY for `key` and spawns a fresh shell at `workingDirectory`.
    @discardableResult
    func restart(key: String, workingDirectory: String) -> ManagedPTYSession {
        if let existing = sessions.removeValue(forKey: key) {
            existing.stopProcess()
        }
        let replacement = ManagedPTYSession(
            key: key,
            configuration: configurationProvider(workingDirectory)
        )
        wireBrowserHooks(for: replacement)
        sessions[key] = replacement
        return replacement
    }

    /// Optional preference probe so PTY views skip URL sniffing when disabled.
    var shouldDetectLocalURLs: (() -> Bool)?

    private func wireBrowserHooks(for session: ManagedPTYSession) {
        session.terminalView.onOpenLink = { [weak self] url in
            self?.onOpenWebURL?(url)
        }
        session.terminalView.shouldSniffLocalURLs = { [weak self] in
            self?.shouldDetectLocalURLs?() ?? true
        }
        session.terminalView.onDetectedLocalURLs = { [weak self, weak session] urls in
            guard let self, let session else { return }
            self.onDetectedLocalURLs?(session.key, urls)
        }
    }

    /// Terminates and removes the PTY session for `key` (called only on explicit
    /// session deletion or close).
    func terminate(key: String) {
        guard let existing = sessions.removeValue(forKey: key) else { return }
        existing.stopProcess()
    }

    /// Re-keys a live PTY when an ephemeral chat persists to disk or branches,
    /// preserving the running shell without spawning a duplicate or leaking the old one.
    func migrate(from oldKey: String, to newKey: String) {
        guard oldKey != newKey else { return }
        guard let existing = sessions.removeValue(forKey: oldKey) else { return }
        if let displaced = sessions.removeValue(forKey: newKey) {
            displaced.stopProcess()
        }
        existing.updateKey(newKey)
        sessions[newKey] = existing
    }

    /// Terminates every running PTY process group and waits briefly to reap
    /// children (escalating stubborn processes to `SIGKILL`) so zero orphan
    /// shells survive application exit.
    func stopAll() {
        guard !sessions.isEmpty else { return }
        let active = Array(sessions.values)
        sessions.removeAll()

        var pendingPIDs: [pid_t] = []
        pendingPIDs.reserveCapacity(active.count)
        for session in active {
            if let pid = session.stopProcess(waitForExit: true) {
                pendingPIDs.append(pid)
            }
        }
        guard !pendingPIDs.isEmpty else { return }

        // Give shells up to 200ms (polled every 10ms) to exit cleanly on SIGHUP/SIGTERM.
        for _ in 0..<20 {
            pendingPIDs.removeAll { pid in
                var status: Int32 = 0
                return Darwin.waitpid(pid, &status, WNOHANG) != 0
            }
            if pendingPIDs.isEmpty { return }
            usleep(10_000)
        }

        // Escalate any stubborn process groups to SIGKILL and reap.
        for pid in pendingPIDs {
            var status: Int32 = 0
            if Darwin.waitpid(pid, &status, WNOHANG) == 0 {
                Darwin.kill(-pid, SIGKILL)
                Darwin.kill(pid, SIGKILL)
            }
        }
        for _ in 0..<5 {
            pendingPIDs.removeAll { pid in
                var status: Int32 = 0
                return Darwin.waitpid(pid, &status, WNOHANG) != 0
            }
            if pendingPIDs.isEmpty { break }
            usleep(10_000)
        }
    }
}
