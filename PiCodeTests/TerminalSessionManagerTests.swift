//
//  TerminalSessionManagerTests.swift
//  PiCodeTests
//
//  Verifies Task 9 PTY terminal session lifecycle, POSIX exit code decoding,
//  OSC 7 directory normalization, key migration continuity, dismantle-without-kill,
//  Control-backtick shortcut isolation, and zero-orphan login-shell teardown.
//

import AppKit
import Darwin
import SwiftTerm
import SwiftUI
import XCTest
@testable import Pie

@MainActor
final class TerminalSessionManagerTests: XCTestCase {

    // MARK: - 1. Launch configuration & environment

    func testLaunchConfigurationResolvesShellAndEnvironment() {
        let tmpDir = URL(fileURLWithPath: NSTemporaryDirectory()).path
        let config = TerminalLaunchConfiguration.loginShell(
            workingDirectory: tmpDir,
            processEnvironment: [
                "SHELL": "/bin/zsh",
                "HOME": NSHomeDirectory(),
                "PICODE_OPEN_SESSION": "should-be-stripped",
                "XCTestConfigurationFilePath": "should-be-stripped"
            ]
        )

        XCTAssertEqual(config.executable, "/bin/zsh")
        XCTAssertEqual(config.arguments, ["-l"])
        XCTAssertEqual(config.workingDirectory, tmpDir)
        XCTAssertTrue(config.environment.contains("TERM=xterm-256color"))
        XCTAssertTrue(config.environment.contains("COLORTERM=truecolor"))
        XCTAssertTrue(config.environment.contains("SHELL=/bin/zsh"))
        XCTAssertFalse(config.environment.contains { $0.hasPrefix("PICODE_") })
        XCTAssertFalse(config.environment.contains { $0.hasPrefix("XCTest") })
    }

    func testLaunchConfigurationFallsBackToZshAndHomeDirectory() {
        let missingShell = TerminalLaunchConfiguration.resolveShellExecutable(
            environment: ["SHELL": "/nonexistent/picode-missing-shell"]
        )
        XCTAssertEqual(missingShell, "/bin/zsh")

        let emptyShell = TerminalLaunchConfiguration.resolveShellExecutable(
            environment: [:]
        )
        XCTAssertEqual(emptyShell, "/bin/zsh")

        let fallbackDir = TerminalLaunchConfiguration.resolveWorkingDirectory(
            "/nonexistent/picode-missing-dir-\(UUID().uuidString)"
        )
        XCTAssertEqual(fallbackDir, NSHomeDirectory())
    }

    // MARK: - 2. POSIX waitpid exit status decoding & OSC 7 directory normalization

    func testDecodeExitCodeHandlesWaitpidStatus() {
        XCTAssertEqual(ManagedPTYSession.decodeExitCode(rawWaitStatus: 0), 0)
        XCTAssertEqual(ManagedPTYSession.decodeExitCode(rawWaitStatus: 1 << 8), 1)
        XCTAssertEqual(ManagedPTYSession.decodeExitCode(rawWaitStatus: 42 << 8), 42)
        XCTAssertEqual(ManagedPTYSession.decodeExitCode(rawWaitStatus: 127 << 8), 127)
        XCTAssertEqual(ManagedPTYSession.decodeExitCode(rawWaitStatus: SIGKILL), 128 + SIGKILL)
        XCTAssertEqual(ManagedPTYSession.decodeExitCode(rawWaitStatus: SIGTERM), 128 + SIGTERM)
        XCTAssertNil(ManagedPTYSession.decodeExitCode(rawWaitStatus: nil))
    }

    func testNormalizeReportedDirectoryParsesFileURLs() throws {
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("picode pty dir \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let encodedPath = tempRoot.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? tempRoot.path
        let osc7URL = "file://localhost\(encodedPath)"
        XCTAssertEqual(ManagedPTYSession.normalizeReportedDirectory(osc7URL), tempRoot.path)
        XCTAssertEqual(ManagedPTYSession.normalizeReportedDirectory(tempRoot.path), tempRoot.path)
        XCTAssertNil(ManagedPTYSession.normalizeReportedDirectory("/nonexistent/picode-dir"))
        XCTAssertNil(ManagedPTYSession.normalizeReportedDirectory(nil))
    }

    // MARK: - 3. Control-backtick shortcut vs PTY passthrough keys

    func testToggleShortcutMatchesControlBacktickOnly() {
        func keyEvent(
            chars: String,
            unmodified: String,
            modifiers: NSEvent.ModifierFlags,
            keyCode: UInt16
        ) -> NSEvent {
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: chars,
                charactersIgnoringModifiers: unmodified,
                isARepeat: false,
                keyCode: keyCode
            )!
        }

        // Control + ` (US layout)
        XCTAssertTrue(PiTerminalView.isToggleTerminalShortcut(
            keyEvent(chars: "\u{00}", unmodified: "`", modifiers: [.control], keyCode: 50)
        ))
        // Control + physical grave key under CJK IME (produces "·" on keyCode 50)
        XCTAssertTrue(PiTerminalView.isToggleTerminalShortcut(
            keyEvent(chars: "·", unmodified: "·", modifiers: [.control], keyCode: 50)
        ))

        // PTY passthrough keys MUST NOT match toggle shortcut:
        // Ctrl+C
        XCTAssertFalse(PiTerminalView.isToggleTerminalShortcut(
            keyEvent(chars: "\u{03}", unmodified: "c", modifiers: [.control], keyCode: 8)
        ))
        // Ctrl+D
        XCTAssertFalse(PiTerminalView.isToggleTerminalShortcut(
            keyEvent(chars: "\u{04}", unmodified: "d", modifiers: [.control], keyCode: 2)
        ))
        // Ctrl+R
        XCTAssertFalse(PiTerminalView.isToggleTerminalShortcut(
            keyEvent(chars: "\u{12}", unmodified: "r", modifiers: [.control], keyCode: 15)
        ))
        // Up / Down arrows
        XCTAssertFalse(PiTerminalView.isToggleTerminalShortcut(
            keyEvent(chars: "\u{F700}", unmodified: "\u{F700}", modifiers: [.numericPad, .function], keyCode: 126)
        ))
        XCTAssertFalse(PiTerminalView.isToggleTerminalShortcut(
            keyEvent(chars: "\u{F701}", unmodified: "\u{F701}", modifiers: [.numericPad, .function], keyCode: 125)
        ))
        // Cmd+` (macOS window cycling) & Ctrl+Shift+` (~)
        XCTAssertFalse(PiTerminalView.isToggleTerminalShortcut(
            keyEvent(chars: "`", unmodified: "`", modifiers: [.command], keyCode: 50)
        ))
        XCTAssertFalse(PiTerminalView.isToggleTerminalShortcut(
            keyEvent(chars: "~", unmodified: "`", modifiers: [.control, .shift], keyCode: 50)
        ))
        // Plain `
        XCTAssertFalse(PiTerminalView.isToggleTerminalShortcut(
            keyEvent(chars: "`", unmodified: "`", modifiers: [], keyCode: 50)
        ))
    }

    // MARK: - 4. Real PTY exit code, migration, detach-without-kill, and zero-orphan cleanup

    func testNaturalExitReportsDecodedExitCode() async {
        let manager = TerminalSessionManager { cwd in
            TerminalLaunchConfiguration(
                executable: "/bin/sh",
                arguments: ["-c", "exit 42"],
                environment: TerminalLaunchConfiguration.buildEnvironment(shellExecutable: "/bin/sh"),
                workingDirectory: cwd
            )
        }
        defer { manager.stopAll() }

        let session = manager.session(for: "exit-test", workingDirectory: NSTemporaryDirectory())

        let deadline = Date().addingTimeInterval(3.0)
        while !session.hasExited && Date() < deadline {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }

        XCTAssertTrue(session.hasExited, "Expected /bin/sh -c 'exit 42' to notify termination")
        XCTAssertFalse(session.isRunning)
        XCTAssertEqual(session.exitCode, 42)
    }

    func testKeyMigrationDismantleAndStopAllLeaveZeroOrphanLoginShells() async {
        let manager = TerminalSessionManager { cwd in
            TerminalLaunchConfiguration.loginShell(workingDirectory: cwd)
        }
        defer { manager.stopAll() }

        let ephemeralKey = "new:/tmp:abc12345"
        let persistedKey = "session:/tmp/example.jsonl"

        let session = manager.session(for: ephemeralKey, workingDirectory: NSTemporaryDirectory())
        let originalPID = session.launchedPID
        XCTAssertGreaterThan(originalPID, 0, "Expected login shell to launch with valid PID")
        XCTAssertTrue(session.isRunning)

        // Idempotent reuse
        let sameSession = manager.session(for: ephemeralKey, workingDirectory: NSTemporaryDirectory())
        XCTAssertTrue(sameSession === session)

        // Mount into container and dismantle (simulating hiding panel or switching sessions)
        let container = PTYTerminalContainerView(frame: NSRect(x: 0, y: 0, width: 640, height: 220))
        let coordinator = PTYTerminalView.Coordinator()
        container.attach(
            session: session,
            coordinator: coordinator,
            colorScheme: .dark,
            onToggleTerminal: {},
            requestFocus: false
        )
        XCTAssertTrue(session.terminalView.superview === container)

        PTYTerminalView.dismantleNSView(container, coordinator: coordinator)
        XCTAssertNil(session.terminalView.superview, "dismantleNSView must detach the terminal view")
        XCTAssertTrue(session.isRunning, "dismantleNSView must NEVER terminate the PTY process")
        XCTAssertEqual(Darwin.kill(originalPID, 0), 0, "Login shell PID must remain alive after dismantle")

        // Migrate ephemeral key -> persisted key (simulating first-turn persistence / fork)
        manager.migrate(from: ephemeralKey, to: persistedKey)
        XCTAssertNil(manager.existingSession(for: ephemeralKey))
        let migrated = manager.existingSession(for: persistedKey)
        XCTAssertTrue(migrated === session)
        XCTAssertEqual(migrated?.key, persistedKey)
        XCTAssertEqual(migrated?.launchedPID, originalPID)

        // Explicit stopAll() (simulating applicationWillTerminate) must kill interactive zsh -l cleanly
        manager.stopAll()
        XCTAssertTrue(manager.activeSessionKeys.isEmpty)
        XCTAssertNotEqual(
            Darwin.kill(originalPID, 0),
            0,
            "Interactive login shell PID \(originalPID) must not survive stopAll()"
        )
    }

    func testRestartReplacesSessionAndAppDelegateWillTerminateStopsAll() async {
        let suiteName = "picode.terminal.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let state = AppState(preferences: PreferencesStore(defaults: defaults))
        let delegate = PiCodeAppDelegate()
        delegate.attach(state: state)
        delegate.onWillTerminate = { [weak state] in
            state?.terminalSessions.stopAll()
        }

        let key = "session:/tmp/restart-test.jsonl"
        let first = state.terminalSessions.session(for: key, workingDirectory: NSTemporaryDirectory())
        let firstPID = first.launchedPID
        XCTAssertGreaterThan(firstPID, 0)

        let second = state.terminalSessions.restart(key: key, workingDirectory: NSTemporaryDirectory())
        let secondPID = second.launchedPID
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertGreaterThan(secondPID, 0)
        XCTAssertNotEqual(firstPID, secondPID)

        // Wait briefly for first shell to finish exiting on SIGHUP
        let deadline = Date().addingTimeInterval(2.0)
        while Darwin.kill(firstPID, 0) == 0 && Date() < deadline {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertNotEqual(Darwin.kill(firstPID, 0), 0, "Old shell must exit after restart")
        XCTAssertEqual(Darwin.kill(secondPID, 0), 0, "Replacement shell must be running")

        // Simulate app quit via PiCodeAppDelegate.applicationWillTerminate
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        XCTAssertTrue(state.terminalSessions.activeSessionKeys.isEmpty)
        XCTAssertNotEqual(Darwin.kill(secondPID, 0), 0, "applicationWillTerminate must leave zero orphan shells")
    }

    func testCloseAndDeleteSessionTerminateOnlyTargetPTY() async throws {
        let suiteName = "picode.terminal.delete.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let state = AppState(preferences: PreferencesStore(defaults: defaults))
        defer { state.terminalSessions.stopAll() }

        let tempFile = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("picode-delete-pty-\(UUID().uuidString).jsonl")
        try Data("{}".utf8).write(to: tempFile)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let deletedKey = AppState.key(forSessionPath: tempFile.path)
        let closedKey = "session:/tmp/closed-session.jsonl"
        let keptKey = "session:/tmp/kept-session.jsonl"

        let deletedPTY = state.terminalSessions.session(for: deletedKey, workingDirectory: NSTemporaryDirectory())
        let closedPTY = state.terminalSessions.session(for: closedKey, workingDirectory: NSTemporaryDirectory())
        let keptPTY = state.terminalSessions.session(for: keptKey, workingDirectory: NSTemporaryDirectory())

        let deletedPID = deletedPTY.launchedPID
        let closedPID = closedPTY.launchedPID
        let keptPID = keptPTY.launchedPID
        XCTAssertGreaterThan(deletedPID, 0)
        XCTAssertGreaterThan(closedPID, 0)
        XCTAssertGreaterThan(keptPID, 0)

        state.closeSession(key: closedKey)
        XCTAssertNil(state.terminalSessions.existingSession(for: closedKey))
        XCTAssertNotNil(state.terminalSessions.existingSession(for: keptKey))

        let sessionRef = SessionRef(
            id: tempFile.path,
            sessionId: nil,
            filePath: tempFile.path,
            name: "Delete Test",
            cwd: NSTemporaryDirectory(),
            createdAt: Date(),
            updatedAt: Date(),
            messageCount: 0,
            firstUserMessage: nil,
            parentSession: nil
        )
        state.delete(session: sessionRef)

        XCTAssertNil(state.terminalSessions.existingSession(for: deletedKey))
        XCTAssertNotNil(state.terminalSessions.existingSession(for: keptKey))

        let deadline = Date().addingTimeInterval(2.0)
        while (Darwin.kill(deletedPID, 0) == 0 || Darwin.kill(closedPID, 0) == 0) && Date() < deadline {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertNotEqual(Darwin.kill(deletedPID, 0), 0, "Deleted session PTY must terminate")
        XCTAssertNotEqual(Darwin.kill(closedPID, 0), 0, "Closed session PTY must terminate")
        XCTAssertEqual(Darwin.kill(keptPID, 0), 0, "Unrelated session PTY must stay alive")
    }

    // MARK: - 5. OSC 12 / OSC 112 dynamic cursor color & theme appearance isolation

    private static func srgbHex(_ color: NSColor?) -> UInt32? {
        guard let srgb = color?.usingColorSpace(.sRGB) else { return nil }
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        srgb.getRed(&r, green: &g, blue: &b, alpha: &a)
        let r8 = UInt32((max(0, min(1, r)) * 255.0).rounded())
        let g8 = UInt32((max(0, min(1, g)) * 255.0).rounded())
        let b8 = UInt32((max(0, min(1, b)) * 255.0).rounded())
        return (r8 << 16) | (g8 << 8) | b8
    }

    func testOSC12UpdatesCaretColorAndContrastingTextColorAndOSC112RestoresTheme() {
        let view = PiTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 240))
        view.applyTheme(colorScheme: .light, force: true)
        XCTAssertEqual(Self.srgbHex(view.caretColor), 0x1A1A1A)
        XCTAssertEqual(Self.srgbHex(view.caretTextColor), 0xFFFFFF)

        // Simulate a dark TUI theme (e.g. pi `vesper`) running inside a light Pie window.
        view.feed(text: "\u{1b}]12;#eaeaea\u{1b}\\")
        XCTAssertEqual(Self.srgbHex(view.caretColor), 0xEAEAEA)
        XCTAssertEqual(Self.srgbHex(view.caretTextColor), 0x171717)

        // Switching Pie's appearance while an OSC 12 override is active preserves the TUI cursor.
        view.applyTheme(colorScheme: .dark)
        XCTAssertEqual(Self.srgbHex(view.caretColor), 0xEAEAEA)
        XCTAssertEqual(Self.srgbHex(view.caretTextColor), 0x171717)

        // BEL-terminated rgb: spec (e.g. a light TUI theme requesting a dark cursor in dark Pie).
        view.feed(text: "\u{1b}]12;rgb:28/2c/34\u{07}")
        XCTAssertEqual(Self.srgbHex(view.caretColor), 0x282C34)
        XCTAssertEqual(Self.srgbHex(view.caretTextColor), 0xFFFFFF)

        // OSC 112 resets cursor color back to Pie's active theme (.dark -> #E5E5E5 / #171717).
        view.feed(text: "\u{1b}]112\u{1b}\\")
        XCTAssertEqual(Self.srgbHex(view.caretColor), 0xE5E5E5)
        XCTAssertEqual(Self.srgbHex(view.caretTextColor), 0x171717)

        // Switching back to light after reset tracks Pie's light theme again.
        view.applyTheme(colorScheme: .light)
        XCTAssertEqual(Self.srgbHex(view.caretColor), 0x1A1A1A)
        XCTAssertEqual(Self.srgbHex(view.caretTextColor), 0xFFFFFF)
    }

    func testOSC12QueryReportsCurrentCursorColor() {
        final class RecordingDelegate: NSObject, TerminalViewDelegate {
            var sent: [String] = []
            func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
            func setTerminalTitle(source: TerminalView, title: String) {}
            func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
            func send(source: TerminalView, data: ArraySlice<UInt8>) {
                sent.append(String(decoding: data, as: UTF8.self))
            }
            func scrolled(source: TerminalView, position: Double) {}
            func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
        }

        let view = PiTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 240))
        let delegate = RecordingDelegate()
        view.terminalDelegate = delegate
        view.applyTheme(colorScheme: .light, force: true)

        view.feed(text: "\u{1b}]12;?\u{07}")
        XCTAssertEqual(delegate.sent.last, "\u{1b}]12;rgb:1a1a/1a1a/1a1a\u{1b}\\")

        view.feed(text: "\u{1b}]12;#eaeaea\u{1b}\\")
        view.feed(text: "\u{1b}]12;?\u{07}")
        XCTAssertEqual(delegate.sent.last, "\u{1b}]12;rgb:eaea/eaea/eaea\u{1b}\\")

        view.feed(text: "\u{1b}]112\u{1b}\\")
        view.feed(text: "\u{1b}]12;?\u{07}")
        XCTAssertEqual(delegate.sent.last, "\u{1b}]12;rgb:1a1a/1a1a/1a1a\u{1b}\\")
    }

    func testContainerPinsAppearanceToMatchSwiftUIColorScheme() {
        let manager = TerminalSessionManager { cwd in
            TerminalLaunchConfiguration(
                executable: "/bin/sh",
                arguments: ["-c", "sleep 2"],
                environment: TerminalLaunchConfiguration.buildEnvironment(shellExecutable: "/bin/sh"),
                workingDirectory: cwd
            )
        }
        defer { manager.stopAll() }

        let session = manager.session(for: "appearance-test", workingDirectory: NSTemporaryDirectory())
        let container = PTYTerminalContainerView(frame: NSRect(x: 0, y: 0, width: 640, height: 220))
        let coordinator = PTYTerminalView.Coordinator()
        defer { PTYTerminalView.dismantleNSView(container, coordinator: coordinator) }

        container.attach(
            session: session,
            coordinator: coordinator,
            colorScheme: .dark,
            onToggleTerminal: {},
            requestFocus: false
        )
        XCTAssertEqual(container.appearance?.name, .darkAqua)
        XCTAssertEqual(Self.srgbHex(session.terminalView.caretColor), 0xE5E5E5)

        container.attach(
            session: session,
            coordinator: coordinator,
            colorScheme: .light,
            onToggleTerminal: {},
            requestFocus: false
        )
        XCTAssertEqual(container.appearance?.name, .aqua)
        XCTAssertEqual(Self.srgbHex(session.terminalView.caretColor), 0x1A1A1A)
    }
}
