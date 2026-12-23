//
//  ComposerTests.swift
//  PiCodeTests
//
//  Automated verification for Composer key/IME arbitration, UTF-16 trigger
//  scanning, TextKit 2 ephemeral token highlighting, caret-anchored completion
//  panel positioning, smart paste folding, and plain-text paste bypass.
//

import AppKit
import PieCore
import SwiftUI
import XCTest
@testable import Pie

@MainActor
final class ComposerTests: XCTestCase {

    // MARK: - 1. Key arbitration matrix

    func testSlashAndAtTriggerEmitAndPanelSizing() throws {
        let scrollView = ComposerSTTextView.scrollableTextView()
        let textView = scrollView.documentView as! ComposerSTTextView
        textView.allowsUndo = true
        textView.isEditable = true
        textView.isSelectable = true
        textView.font = .systemFont(ofSize: ComposerTextView.fontSize)

        var textBinding = ""
        var emittedContexts: [ComposerCaretContext] = []
        let representable = ComposerTextView(
            text: Binding(get: { textBinding }, set: { textBinding = $0 }),
            placeholder: "Do anything",
            focusTick: 0,
            sendKey: .returnKey,
            suggestionsActive: false,
            isEnabled: true,
            onSend: {},
            onFollowUp: {},
            onEscape: {},
            onMoveSuggestion: { _ in },
            onAcceptSuggestion: {},
            onCaretContextChange: { emittedContexts.append($0) }
        )
        let coordinator = representable.makeCoordinator()
        coordinator.textView = textView
        textView.textDelegate = coordinator

        let window = KeyTestWindow(
            contentRect: NSRect(x: 100, y: 100, width: 480, height: 180),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = scrollView
        scrollView.frame = NSRect(x: 0, y: 0, width: 480, height: 180)
        scrollView.layoutSubtreeIfNeeded()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(textView)

        textView.text = ""
        textView.textSelection = NSRange(location: 0, length: 0)
        emittedContexts.removeAll()
        textView.insertText("/", replacementRange: .notFound)
        let slashContext = try XCTUnwrap(emittedContexts.last)
        XCTAssertEqual(slashContext.text, "/")
        XCTAssertEqual(slashContext.utf16Offset, 1)
        XCTAssertEqual(
            ComposerTriggerScanner.activeTrigger(in: slashContext.text, caretUTF16Offset: slashContext.utf16Offset),
            .command(query: "", replaceRange: NSRange(location: 0, length: 1))
        )
        XCTAssertNotEqual(slashContext.caretScreenRect, .zero)

        textView.text = ""
        textView.textSelection = NSRange(location: 0, length: 0)
        emittedContexts.removeAll()
        textView.insertText("@", replacementRange: .notFound)
        let atContext = try XCTUnwrap(emittedContexts.last)
        XCTAssertEqual(atContext.text, "@")
        XCTAssertEqual(atContext.utf16Offset, 1)
        XCTAssertEqual(
            ComposerTriggerScanner.activeTrigger(in: atContext.text, caretUTF16Offset: atContext.utf16Offset),
            .file(query: "", replaceRange: NSRange(location: 0, length: 1))
        )
        XCTAssertNotEqual(atContext.caretScreenRect, .zero)

        // Completion panel must have a non-zero frame on first show, resize, and re-show.
        let panelCtrl = ComposerCompletionPanelController()
        let singleSuggestion = [
            ComposerSuggestion(command: PiCommand(json: .object([
                "name": .string("features"),
                "description": .string("Choose optional capabilities"),
                "source": .string("extension"),
            ])))
        ]
        let manySuggestions = (0..<100).map { index in
            ComposerSuggestion(command: PiCommand(json: .object([
                "name": .string(index < 15 ? "cmd-\(index)" : "skill:s-\(index)"),
                "description": .string("Item \(index)"),
                "source": .string(index < 15 ? "extension" : "skill"),
            ])))
        }

        panelCtrl.update(
            suggestions: singleSuggestion,
            selectedIndex: 0,
            caretScreenRect: slashContext.caretScreenRect,
            parentWindow: window,
            onSelect: { _ in },
            onHover: { _ in }
        )
        let child = try XCTUnwrap(window.childWindows?.first)
        XCTAssertTrue(panelCtrl.isVisible)
        XCTAssertEqual(child.frame.width, ComposerCompletionPanelController.preferredWidth, accuracy: 0.5)
        XCTAssertGreaterThan(child.frame.height, 20)
        XCTAssertLessThan(child.frame.height, ComposerCompletionPanelController.maxHeight)

        let singleHeight = child.frame.height
        panelCtrl.update(
            suggestions: manySuggestions,
            selectedIndex: 0,
            caretScreenRect: slashContext.caretScreenRect,
            parentWindow: window,
            onSelect: { _ in },
            onHover: { _ in }
        )
        XCTAssertEqual(child.frame.width, ComposerCompletionPanelController.preferredWidth, accuracy: 0.5)
        XCTAssertEqual(child.frame.height, ComposerCompletionPanelController.maxHeight, accuracy: 0.5)
        XCTAssertGreaterThan(child.frame.height, singleHeight)

        panelCtrl.hide()
        XCTAssertFalse(panelCtrl.isVisible)

        panelCtrl.update(
            suggestions: singleSuggestion,
            selectedIndex: 0,
            caretScreenRect: atContext.caretScreenRect,
            parentWindow: window,
            onSelect: { _ in },
            onHover: { _ in }
        )
        let reshownChild = try XCTUnwrap(window.childWindows?.first)
        XCTAssertEqual(reshownChild.frame.width, ComposerCompletionPanelController.preferredWidth, accuracy: 0.5)
        XCTAssertEqual(reshownChild.frame.height, singleHeight, accuracy: 0.5)
        panelCtrl.hide()
    }

    func testProjectFileTreeSearchEmptyQueryAndRelativeMatching() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-search-root-marker-\(UUID().uuidString)")
        let nestedDir = tmpDir.appendingPathComponent("Sources/Sub")
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let readme = tmpDir.appendingPathComponent("README.md")
        let nested = nestedDir.appendingPathComponent("App.swift")
        try "hello".write(to: readme, atomically: true, encoding: .utf8)
        try "struct App {}".write(to: nested, atomically: true, encoding: .utf8)

        // Empty query (bare `@`) must return files, with top-level entries first (BFS).
        let emptyMatches = ProjectFileTree.search(root: tmpDir.path, query: "", limit: 10)
        XCTAssertEqual(emptyMatches.map(\.name), ["README.md", "App.swift"])

        // Limit is respected.
        XCTAssertEqual(ProjectFileTree.search(root: tmpDir.path, query: "", limit: 1).map(\.name), ["README.md"])

        // Query matching parent root directory name must NOT match every file.
        XCTAssertTrue(ProjectFileTree.search(root: tmpDir.path, query: "root-marker", limit: 10).isEmpty)

        // Relative path and filename queries work case-insensitively.
        XCTAssertEqual(ProjectFileTree.search(root: tmpDir.path, query: "sources/sub", limit: 10).map(\.name), ["App.swift"])
        XCTAssertEqual(ProjectFileTree.search(root: tmpDir.path, query: "read", limit: 10).map(\.name), ["README.md"])
        XCTAssertTrue(ProjectFileTree.search(root: "", query: "a", limit: 10).isEmpty)
    }

    func testKeyArbitrationMatrix() {
        let modes: [PreferencesStore.SendKey] = [.returnKey, .commandReturn]

        for mode in modes {
            let plainReturnExpected: ComposerKeyAction = (mode == .returnKey) ? .send : .insertNewline
            let cmdReturnExpected: ComposerKeyAction = (mode == .returnKey) ? .insertNewline : .send

            // Suggestions closed, no active IME composition.
            XCTAssertEqual(
                ComposerKeyArbitrator.resolve(
                    key: ComposerKeyEvent(key: .returnKey),
                    hasMarkedText: false,
                    suggestionsActive: false,
                    sendKey: mode
                ),
                plainReturnExpected,
                "Plain Return in \(mode)"
            )
            XCTAssertEqual(
                ComposerKeyArbitrator.resolve(
                    key: ComposerKeyEvent(key: .returnKey, modifiers: [.shift]),
                    hasMarkedText: false,
                    suggestionsActive: false,
                    sendKey: mode
                ),
                .insertNewline,
                "Shift+Return in \(mode)"
            )
            XCTAssertEqual(
                ComposerKeyArbitrator.resolve(
                    key: ComposerKeyEvent(key: .returnKey, modifiers: [.option]),
                    hasMarkedText: false,
                    suggestionsActive: false,
                    sendKey: mode
                ),
                .followUp,
                "Option+Return in \(mode)"
            )
            XCTAssertEqual(
                ComposerKeyArbitrator.resolve(
                    key: ComposerKeyEvent(key: .returnKey, modifiers: [.option, .shift]),
                    hasMarkedText: false,
                    suggestionsActive: false,
                    sendKey: mode
                ),
                .followUp,
                "Option+Shift+Return in \(mode)"
            )
            XCTAssertEqual(
                ComposerKeyArbitrator.resolve(
                    key: ComposerKeyEvent(key: .returnKey, modifiers: [.command]),
                    hasMarkedText: false,
                    suggestionsActive: false,
                    sendKey: mode
                ),
                cmdReturnExpected,
                "Command+Return in \(mode)"
            )
            XCTAssertEqual(
                ComposerKeyArbitrator.resolve(
                    key: ComposerKeyEvent(key: .escape),
                    hasMarkedText: false,
                    suggestionsActive: false,
                    sendKey: mode
                ),
                .escape,
                "Escape in \(mode)"
            )
            for key: ComposerKeyEvent.Key in [.tab, .upArrow, .downArrow, .other] {
                XCTAssertEqual(
                    ComposerKeyArbitrator.resolve(
                        key: ComposerKeyEvent(key: key),
                        hasMarkedText: false,
                        suggestionsActive: false,
                        sendKey: mode
                    ),
                    .passThrough,
                    "\(key) with suggestions closed in \(mode)"
                )
            }

            // Suggestions open, no active IME composition.
            for modifiers: ComposerKeyEvent.Modifiers in [[], [.shift], [.option], [.command]] {
                XCTAssertEqual(
                    ComposerKeyArbitrator.resolve(
                        key: ComposerKeyEvent(key: .returnKey, modifiers: modifiers),
                        hasMarkedText: false,
                        suggestionsActive: true,
                        sendKey: mode
                    ),
                    .acceptSuggestion,
                    "Return (\(modifiers)) accepts suggestion in \(mode)"
                )
            }
            XCTAssertEqual(
                ComposerKeyArbitrator.resolve(
                    key: ComposerKeyEvent(key: .tab),
                    hasMarkedText: false,
                    suggestionsActive: true,
                    sendKey: mode
                ),
                .acceptSuggestion,
                "Tab accepts suggestion in \(mode)"
            )
            XCTAssertEqual(
                ComposerKeyArbitrator.resolve(
                    key: ComposerKeyEvent(key: .upArrow),
                    hasMarkedText: false,
                    suggestionsActive: true,
                    sendKey: mode
                ),
                .moveSuggestion(-1),
                "UpArrow moves selection up in \(mode)"
            )
            XCTAssertEqual(
                ComposerKeyArbitrator.resolve(
                    key: ComposerKeyEvent(key: .downArrow),
                    hasMarkedText: false,
                    suggestionsActive: true,
                    sendKey: mode
                ),
                .moveSuggestion(1),
                "DownArrow moves selection down in \(mode)"
            )
            XCTAssertEqual(
                ComposerKeyArbitrator.resolve(
                    key: ComposerKeyEvent(key: .escape),
                    hasMarkedText: false,
                    suggestionsActive: true,
                    sendKey: mode
                ),
                .dismissSuggestions,
                "Escape dismisses suggestions in \(mode)"
            )
            XCTAssertEqual(
                ComposerKeyArbitrator.resolve(
                    key: ComposerKeyEvent(key: .other),
                    hasMarkedText: false,
                    suggestionsActive: true,
                    sendKey: mode
                ),
                .passThrough,
                "Other key passes through while suggestions active in \(mode)"
            )
        }
    }

    // MARK: - 2. IME marked text preemption (Review Focus #3)

    func testIMEMarkedTextPreemptsSendAndSuggestion() {
        let keys: [ComposerKeyEvent.Key] = [.returnKey, .tab, .upArrow, .downArrow, .escape, .other]
        let modifierSets: [ComposerKeyEvent.Modifiers] = [[], [.shift], [.option], [.command]]
        let modes: [PreferencesStore.SendKey] = [.returnKey, .commandReturn]

        for mode in modes {
            for suggestionsActive in [false, true] {
                for key in keys {
                    for modifiers in modifierSets {
                        let action = ComposerKeyArbitrator.resolve(
                            key: ComposerKeyEvent(key: key, modifiers: modifiers),
                            hasMarkedText: true,
                            suggestionsActive: suggestionsActive,
                            sendKey: mode
                        )
                        XCTAssertEqual(
                            action,
                            .passThrough,
                            "IME marked text must pass through for \(key)/\(modifiers) (suggestions=\(suggestionsActive), mode=\(mode))"
                        )
                    }
                }
            }
        }

        // Real STTextView runtime verification: active marked text blocks doCommand interception.
        let (_, textView, window) = makeHostedTextView()
        defer { window.close() }

        var firedActions: [ComposerKeyAction] = []
        textView.isSuggestionsActive = true
        textView.onKeyAction = { firedActions.append($0) }
        let selectors: [Selector] = [
            #selector(NSResponder.insertNewline(_:)),
            #selector(NSResponder.insertTab(_:)),
            #selector(NSResponder.moveUp(_:)),
            #selector(NSResponder.moveDown(_:)),
            #selector(NSResponder.cancelOperation(_:)),
        ]
        for selector in selectors {
            textView.setMarkedText(
                "nihao",
                selectedRange: NSRange(location: 5, length: 0),
                replacementRange: .notFound
            )
            XCTAssertTrue(textView.hasMarkedText(), "Expected marked text before \(selector)")
            textView.doCommand(by: selector)
            textView.unmarkText()
        }

        XCTAssertTrue(firedActions.isEmpty, "Active IME composition must not emit key actions, got \(firedActions)")
    }

    // MARK: - 3. Mid-text multiline @ trigger & non-mutating highlight plugin (Review Focus #4 & #5)

    func testTriggerScannerMidTextAndHighlightNonMutation() {
        // Multiline mid-text @ trigger ignores earlier @old.swift and trailing text.
        let multiline = "@old.swift\nCheck @new and keep trailing"
        let caretAfterNew = ("@old.swift\nCheck @new" as NSString).length
        let expectedAtStart = ("@old.swift\nCheck " as NSString).length
        XCTAssertEqual(
            ComposerTriggerScanner.activeTrigger(in: multiline, caretUTF16Offset: caretAfterNew),
            .file(query: "new", replaceRange: NSRange(location: expectedAtStart, length: 4))
        )

        // UTF-16 offset safety with CJK and emoji.
        let unicodeText = "你好 😀 @src"
        let unicodeAtStart = ("你好 😀 " as NSString).length
        XCTAssertEqual(
            ComposerTriggerScanner.activeTrigger(in: unicodeText, caretUTF16Offset: (unicodeText as NSString).length),
            .file(query: "src", replaceRange: NSRange(location: unicodeAtStart, length: 4))
        )

        // Leading slash command vs mid-line slash vs email.
        XCTAssertEqual(
            ComposerTriggerScanner.activeTrigger(in: "/rev", caretUTF16Offset: 4),
            .command(query: "rev", replaceRange: NSRange(location: 0, length: 4))
        )
        XCTAssertNil(ComposerTriggerScanner.activeTrigger(in: "/rev next", caretUTF16Offset: 9))
        XCTAssertNil(ComposerTriggerScanner.activeTrigger(in: "contact foo@bar.com", caretUTF16Offset: 19))

        // Trailing whitespace/newline at caret and caret immediately before `@` must return nil (never crash).
        XCTAssertNil(ComposerTriggerScanner.activeTrigger(in: "hello ", caretUTF16Offset: 6))
        XCTAssertNil(ComposerTriggerScanner.activeTrigger(in: "hello\n", caretUTF16Offset: 6))
        XCTAssertNil(ComposerTriggerScanner.activeTrigger(in: " ", caretUTF16Offset: 1))
        XCTAssertNil(ComposerTriggerScanner.activeTrigger(in: "\n", caretUTF16Offset: 1))
        XCTAssertNil(ComposerTriggerScanner.activeTrigger(in: "@README.md ", caretUTF16Offset: 11))
        XCTAssertNil(ComposerTriggerScanner.activeTrigger(in: "hello @world", caretUTF16Offset: 6))
        XCTAssertNil(ComposerTriggerScanner.activeTrigger(in: "first\n ", caretUTF16Offset: 7))

        // highlightTokens exact matching and exclusions.
        let tokenSample = "/review @README.md contact foo@bar.com /notcmd @\n@Sources/App.swift"
        let matches = ComposerTriggerScanner.highlightTokens(in: tokenSample)
        let nsSample = tokenSample as NSString
        XCTAssertEqual(matches.count, 3)
        XCTAssertEqual(matches[0].kind, .command)
        XCTAssertEqual(nsSample.substring(with: matches[0].utf16Range), "/review")
        XCTAssertEqual(matches[1].kind, .fileMention)
        XCTAssertEqual(nsSample.substring(with: matches[1].utf16Range), "@README.md")
        XCTAssertEqual(matches[2].kind, .fileMention)
        XCTAssertEqual(nsSample.substring(with: matches[2].utf16Range), "@Sources/App.swift")

        // Real STTextView runtime verification with ComposerTokenHighlightPlugin.
        let (_, textView, window) = makeHostedTextView()
        defer { window.close() }

        let plugin = ComposerTokenHighlightPlugin()
        textView.addPlugin(plugin)
        textView.undoManager?.removeAllActions()

        let sample = "/review @README.md contact foo@bar.com"
        textView.insertText(sample, replacementRange: NSRange(location: 0, length: 0))

        XCTAssertEqual(textView.text, sample)
        XCTAssertEqual(textView.textContentStorage.attributedString?.string, sample)

        // textContentStorage must stay free of plugin token attributes (no backgroundColor,
        // and uniform foregroundColor across the whole string).
        let storageString = textView.textContentStorage.attributedString
        if let storageString {
            let fullRange = NSRange(location: 0, length: storageString.length)
            var backgroundRuns = 0
            storageString.enumerateAttribute(.backgroundColor, in: fullRange) { value, _, _ in
                if value != nil { backgroundRuns += 1 }
            }
            XCTAssertEqual(backgroundRuns, 0, "Plugin must not write backgroundColor into textContentStorage")

            var foregroundValues: [NSColor?] = []
            storageString.enumerateAttribute(.foregroundColor, in: fullRange) { value, _, _ in
                foregroundValues.append(value as? NSColor)
            }
            XCTAssertLessThanOrEqual(
                foregroundValues.count,
                1,
                "Plugin must not split textContentStorage foregroundColor into token runs"
            )
        } else {
            XCTFail("Expected textContentStorage.attributedString to be available")
        }

        // Ephemeral rendering attributes must be applied on textLayoutManager for tokens only.
        let tcm = textView.textContentManager
        let tlm = textView.textLayoutManager
        var backgroundRanges: [NSRange] = []
        tlm.enumerateRenderingAttributes(from: tcm.documentRange.location, reverse: false) { _, attributes, range in
            if attributes[.backgroundColor] != nil {
                backgroundRanges.append(NSRange(range, in: tcm))
            }
            return true
        }
        let highlightedSubstrings = backgroundRanges.map { (sample as NSString).substring(with: $0) }
        XCTAssertEqual(highlightedSubstrings, ["/review", "@README.md"])

        // Copied pasteboard representation must remain plain text with no highlight background.
        let tempPasteboard = NSPasteboard(name: NSPasteboard.Name("picode.composer.tests.\(UUID().uuidString)"))
        defer { tempPasteboard.releaseGlobally() }
        textView.textSelection = NSRange(location: 0, length: (sample as NSString).length)
        XCTAssertTrue(textView.writeSelection(to: tempPasteboard, types: [.rtf, .string]))
        XCTAssertEqual(tempPasteboard.string(forType: .string), sample)
        if let rtfData = tempPasteboard.data(forType: .rtf),
           let copiedAttributed = NSAttributedString(rtf: rtfData, documentAttributes: nil) {
            var copiedBackgroundRuns = 0
            copiedAttributed.enumerateAttribute(
                .backgroundColor,
                in: NSRange(location: 0, length: copiedAttributed.length)
            ) { value, _, _ in
                if value != nil { copiedBackgroundRuns += 1 }
            }
            XCTAssertEqual(copiedBackgroundRuns, 0, "Copied RTF must not carry token highlight backgrounds")
        }

        // Single undo reverts inserted text cleanly with zero stray attribute-only steps.
        textView.undoManager?.undo()
        XCTAssertEqual(textView.text ?? "", "", "One undo step should revert the inserted text completely")
        textView.undoManager?.redo()
        XCTAssertEqual(textView.text ?? "", sample, "One redo step should restore the inserted text")
    }

    // MARK: - 4. Completion panel positioning (flip above/below & horizontal clamp)

    func testCompletionPanelPositioningFlipAndClamp() {
        let windowFrame = NSRect(x: 100, y: 100, width: 800, height: 600)
        let screenFrame = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let panelSize = CGSize(width: 380, height: 200)
        let gap = ComposerCompletionPanelController.caretGap

        // Sufficient space above: opens above caret.
        let lowCaret = NSRect(x: 240, y: 150, width: 2, height: 18)
        let aboveFrame = ComposerCompletionPanelController.panelFrame(
            relativeTo: lowCaret,
            windowFrame: windowFrame,
            visibleScreenFrame: screenFrame,
            panelSize: panelSize
        )
        XCTAssertEqual(aboveFrame.origin.y, lowCaret.maxY + gap, accuracy: 0.5)
        XCTAssertEqual(aboveFrame.origin.x, lowCaret.minX, accuracy: 0.5)
        XCTAssertEqual(aboveFrame.size, panelSize)

        // Insufficient space above: flips below caret.
        let highCaret = NSRect(x: 240, y: 620, width: 2, height: 18)
        let belowFrame = ComposerCompletionPanelController.panelFrame(
            relativeTo: highCaret,
            windowFrame: windowFrame,
            visibleScreenFrame: screenFrame,
            panelSize: panelSize
        )
        XCTAssertEqual(belowFrame.origin.y, highCaret.minY - gap - panelSize.height, accuracy: 0.5)
        XCTAssertEqual(belowFrame.origin.x, highCaret.minX, accuracy: 0.5)

        // Right edge overflow: clamps inside windowFrame.maxX.
        let rightCaret = NSRect(x: 780, y: 150, width: 2, height: 18)
        let clampedRight = ComposerCompletionPanelController.panelFrame(
            relativeTo: rightCaret,
            windowFrame: windowFrame,
            visibleScreenFrame: screenFrame,
            panelSize: panelSize
        )
        XCTAssertEqual(clampedRight.maxX, windowFrame.maxX, accuracy: 0.5)

        // Left edge overflow: clamps inside windowFrame.minX.
        let leftCaret = NSRect(x: 40, y: 150, width: 2, height: 18)
        let clampedLeft = ComposerCompletionPanelController.panelFrame(
            relativeTo: leftCaret,
            windowFrame: windowFrame,
            visibleScreenFrame: screenFrame,
            panelSize: panelSize
        )
        XCTAssertEqual(clampedLeft.minX, windowFrame.minX, accuracy: 0.5)
    }

    // MARK: - 4b. Completion panel visibility sync, auto-hide & closure release

    func testCompletionPanelVisibilitySyncAutoHideAndClosureRelease() {
        let window = KeyTestWindow(
            contentRect: NSRect(x: 200, y: 200, width: 480, height: 240),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.orderFront(nil)

        let controller = ComposerCompletionPanelController()
        var didHideCount = 0
        controller.onDidHide = { didHideCount += 1 }

        let suggestion = ComposerSuggestion(
            command: PiCommand(json: .object([
                "name": .string("review"),
                "description": .string("Review changes"),
                "source": .string("prompt"),
            ]))
        )
        let caretRect = NSRect(x: 240, y: 240, width: 2, height: 18)

        final class ClosureOwner {}
        weak var weakSelectOwner: ClosureOwner?
        weak var weakHoverOwner: ClosureOwner?

        autoreleasepool {
            let selectOwner = ClosureOwner()
            let hoverOwner = ClosureOwner()
            weakSelectOwner = selectOwner
            weakHoverOwner = hoverOwner

            controller.update(
                suggestions: [suggestion],
                selectedIndex: 0,
                caretScreenRect: caretRect,
                parentWindow: window,
                onSelect: { _ in _ = selectOwner },
                onHover: { _ in _ = hoverOwner }
            )

            XCTAssertTrue(controller.isVisible, "Expected completion panel to report visible after update")
            XCTAssertNotNil(weakSelectOwner)
            XCTAssertNotNil(weakHoverOwner)
        }

        // Simulate AppKit hidesOnDeactivate ordering out the child panel before
        // NSWindow.didResignKeyNotification fires. Wrap in autoreleasepool so
        // AppKit's temporary orderOut retain doesn't mask closure leaks in XCTest.
        autoreleasepool {
            window.childWindows?.forEach { $0.orderOut(nil) }
        }
        XCTAssertTrue(controller.isVisible, "Controller must keep isVisible synced with its explicit presentation flag")

        autoreleasepool {
            NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        XCTAssertFalse(controller.isVisible)
        XCTAssertEqual(didHideCount, 1, "onDidHide must fire even if panel.orderOut ran before didResignKeyNotification")
        XCTAssertNil(weakSelectOwner, "hide() must release onSelect closure retained by hostingView/measureView")
        XCTAssertNil(weakHoverOwner, "hide() must release onHover closure retained by hostingView/measureView")

        // Verify resize auto-hide also fires onDidHide and allows subsequent updates.
        controller.update(
            suggestions: [suggestion],
            selectedIndex: 0,
            caretScreenRect: caretRect,
            parentWindow: window,
            onSelect: { _ in },
            onHover: { _ in }
        )
        XCTAssertTrue(controller.isVisible)

        NotificationCenter.default.post(name: NSWindow.didResizeNotification, object: window)
        XCTAssertFalse(controller.isVisible)
        XCTAssertEqual(didHideCount, 2)

        controller.update(
            suggestions: [suggestion],
            selectedIndex: 0,
            caretScreenRect: caretRect,
            parentWindow: window,
            onSelect: { _ in },
            onHover: { _ in }
        )
        XCTAssertTrue(controller.isVisible, "Panel must be showable again after transient resize/resign-key auto-hide")
        controller.hide()
        XCTAssertFalse(controller.isVisible)
    }

    // MARK: - 5. Smart paste folding & plain-text bypass (Review Focus #5)

    func testPasteHandlerFoldingAndPlainTextBypass() throws {
        XCTAssertEqual(ComposerPasteHandler.foldLineThreshold, 20)
        XCTAssertEqual(ComposerPasteHandler.foldCharThreshold, 2000)

        // Exact line thresholds (both without and with trailing newline).
        let lines20 = (1...20).map { "line \($0)" }.joined(separator: "\n")
        let lines20Trailing = lines20 + "\n"
        let lines21 = (1...21).map { "line \($0)" }.joined(separator: "\n")
        let lines21Trailing = lines21 + "\n"
        let lines25 = (1...25).map { "line \($0)" }.joined(separator: "\n")

        XCTAssertEqual(
            ComposerPasteHandler.classify(fileURLs: [], imageData: nil, plainText: lines20, forcePlainText: false),
            .fallbackToDefault
        )
        XCTAssertEqual(
            ComposerPasteHandler.classify(fileURLs: [], imageData: nil, plainText: lines20Trailing, forcePlainText: false),
            .fallbackToDefault
        )
        XCTAssertEqual(
            ComposerPasteHandler.classify(fileURLs: [], imageData: nil, plainText: lines21, forcePlainText: false),
            .foldTextSnippet(text: lines21, lineCount: 21, charCount: lines21.count)
        )
        XCTAssertEqual(
            ComposerPasteHandler.classify(fileURLs: [], imageData: nil, plainText: lines21Trailing, forcePlainText: false),
            .foldTextSnippet(text: lines21Trailing, lineCount: 21, charCount: lines21Trailing.count)
        )

        // Exact character thresholds.
        let chars2000 = String(repeating: "a", count: 2000)
        let chars2001 = String(repeating: "a", count: 2001)
        XCTAssertEqual(
            ComposerPasteHandler.classify(fileURLs: [], imageData: nil, plainText: chars2000, forcePlainText: false),
            .fallbackToDefault
        )
        XCTAssertEqual(
            ComposerPasteHandler.classify(fileURLs: [], imageData: nil, plainText: chars2001, forcePlainText: false),
            .foldTextSnippet(text: chars2001, lineCount: 1, charCount: 2001)
        )

        // Option+Shift+Command+V (forcePlainText == true) bypasses folding and attachments.
        let sampleURL = URL(fileURLWithPath: "/tmp/example.txt")
        let pngData = try makeSolidImageData(type: .png)
        let tiffData = try makeSolidImageData(type: .tiff)

        XCTAssertEqual(
            ComposerPasteHandler.classify(
                fileURLs: [sampleURL],
                imageData: pngData,
                plainText: lines25,
                forcePlainText: true
            ),
            .insertPlainText(lines25)
        )

        // File URLs take precedence over plain text.
        XCTAssertEqual(
            ComposerPasteHandler.classify(
                fileURLs: [sampleURL],
                imageData: nil,
                plainText: sampleURL.path,
                forcePlainText: false
            ),
            .attachFiles([sampleURL])
        )

        // PNG image data attaches directly as image/png.
        XCTAssertEqual(
            ComposerPasteHandler.classify(
                fileURLs: [],
                imageData: pngData,
                plainText: nil,
                forcePlainText: false
            ),
            .attachImage(pngData, mimeType: "image/png", fileName: "pasted-image-1.png")
        )

        // TIFF image data is converted to PNG with PNG signature.
        let tiffDecision = ComposerPasteHandler.classify(
            fileURLs: [],
            imageData: tiffData,
            plainText: nil,
            forcePlainText: false
        )
        guard case .attachImage(let converted, let mimeType, let fileName) = tiffDecision else {
            return XCTFail("Expected .attachImage for TIFF input, got \(tiffDecision)")
        }
        XCTAssertEqual(mimeType, "image/png")
        XCTAssertEqual(fileName, "pasted-image-1.png")
        XCTAssertEqual(Array(converted.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

        // Pasteboard extraction honors file URLs, images, text, and forcePlainText.
        let pb = NSPasteboard(name: NSPasteboard.Name("picode.paste.tests.\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }

        pb.clearContents()
        pb.setData(pngData, forType: .png)
        pb.setString("image fallback", forType: .string)
        let normalPayload = ComposerSTTextView.makePastePayload(from: pb, forcePlainText: false)
        XCTAssertEqual(normalPayload.imageData, pngData)
        XCTAssertEqual(normalPayload.plainText, "image fallback")
        XCTAssertFalse(normalPayload.forcePlainText)

        let plainPayload = ComposerSTTextView.makePastePayload(from: pb, forcePlainText: true)
        XCTAssertNil(plainPayload.imageData)
        XCTAssertEqual(plainPayload.plainText, "image fallback")
        XCTAssertTrue(plainPayload.forcePlainText)

        pb.clearContents()
        pb.writeObjects([sampleURL as NSURL])
        let filePayload = ComposerSTTextView.makePastePayload(from: pb, forcePlainText: false)
        XCTAssertEqual(filePayload.fileURLs, [sampleURL])
        XCTAssertNil(filePayload.imageData)

        // Attachment.pastedSnippet metadata & fenced promptSnippet output.
        let snippet = Attachment.pastedSnippet(text: lines25, index: 2)
        XCTAssertEqual(snippet.kind, .text)
        XCTAssertTrue(snippet.isPastedSnippet)
        XCTAssertEqual(snippet.lineCount, 25)
        XCTAssertNil(snippet.path)
        XCTAssertEqual(snippet.byteSize, lines25.utf8.count)
        XCTAssertEqual(snippet.promptSnippet, "Pasted text (25 lines)\n```\n\(lines25)\n```")

        let fencedBody = "here is markdown:\n```swift\nlet x = 1\n```"
        let fencedSnippet = Attachment.pastedSnippet(text: fencedBody, index: 3)
        XCTAssertEqual(fencedSnippet.promptSnippet, "Pasted text (4 lines)\n````\n\(fencedBody)\n````")

        let singleLine = Attachment.pastedSnippet(text: "hello", index: 4)
        XCTAssertEqual(singleLine.promptSnippet, "Pasted text (1 line)\n```\nhello\n```")

        let fileAttachment = Attachment(
            kind: .text,
            fileName: "README.md",
            mimeType: "text/markdown",
            byteSize: 5,
            path: "/repo/README.md",
            imageData: nil,
            textContent: "hello",
            error: nil
        )
        XCTAssertFalse(fileAttachment.isPastedSnippet)
        XCTAssertEqual(fileAttachment.promptSnippet, "@/repo/README.md\n```\nhello\n```")
    }

    func testCompletionPanelGlassModeFollowsReduceTransparency() {
        XCTAssertTrue(ComposerCompletionPanelController.usesGlassEffect(reduceTransparency: false))
        XCTAssertFalse(ComposerCompletionPanelController.usesGlassEffect(reduceTransparency: true))
        XCTAssertEqual(
            ComposerCompletionPanelController.backdropKind(reduceTransparency: false),
            .glass
        )
        XCTAssertEqual(
            ComposerCompletionPanelController.backdropKind(reduceTransparency: true),
            .solidFallback
        )
    }

    // MARK: - 6. Slash command grouping & section building

    func testSlashCommandGroupingOrderFilteringAndSections() throws {
        // Deliberately pass mixed order across sources, including cross-source name collision (`alpha`),
        // built-in/extension/session/unknown sources, and `sourceInfo` metadata.
        let commands = [
            PiCommand(json: .object([
                "name": .string("skill:bits-env"),
                "description": .string("Manage BOE/PPE test environments"),
                "source": .string("skill"),
                "sourceInfo": .object([
                    "path": .string("/Users/test/.agents/skills/bits-env/SKILL.md"),
                    "source": .string("local"),
                    "scope": .string("user"),
                ]),
            ])),
            PiCommand(json: .object([
                "name": .string("alpha"),
                "description": .string("Alpha prompt template"),
                "source": .string("prompt"),
            ])),
            PiCommand(json: .object([
                "name": .string("mcp"),
                "description": .string("Manage MCP servers"),
                "source": .string("extension"),
                "sourceInfo": .object([
                    "path": .string("builtin:pi-plugin-mcp"),
                    "source": .string("builtin"),
                    "scope": .string("temporary"),
                ]),
            ])),
            PiCommand(json: .object([
                "name": .string("skill:argos"),
                "description": .string("Manages Argos monitoring and bits alerts"),
                "source": .string("skill"),
            ])),
            PiCommand(json: .object([
                "name": .string("alpha"),
                "description": .string("Alpha extension command"),
                "source": .string("extension"),
            ])),
            PiCommand(json: .object([
                "name": .string("compact"),
                "description": .string("Compact session history"),
                "source": .string("session"),
            ])),
            PiCommand(json: .object([
                "name": .string("skill:legacy-unknown"),
                "description": .string("Fallback skill without explicit source"),
                "source": .string("other"),
            ])),
            PiCommand(json: .object([
                "name": .string("custom"),
                "description": .string(""),
                "source": .string("other"),
            ])),
        ]

        // `sourceInfo` fallback populates `location` and `path`, and cross-source IDs never collide.
        XCTAssertEqual(commands[0].location, "user")
        XCTAssertEqual(commands[0].path, "/Users/test/.agents/skills/bits-env/SKILL.md")
        XCTAssertNotEqual(commands[1].id, commands[4].id)

        // Empty query groups into canonical order: Commands → Prompt Templates → Skills,
        // preserving relative order within each group.
        let allSuggestions = ComposerSuggestion.commandSuggestions(from: commands, query: "")
        XCTAssertEqual(
            allSuggestions.map(\.title),
            ["/mcp", "/alpha", "/compact", "/custom", "/alpha", "/skill:bits-env", "/skill:argos", "/skill:legacy-unknown"]
        )
        XCTAssertEqual(
            allSuggestions.map(\.group),
            [.commands, .commands, .commands, .commands, .prompts, .skills, .skills, .skills]
        )
        XCTAssertEqual(Set(allSuggestions.map(\.id)).count, allSuggestions.count)
        XCTAssertEqual(allSuggestions[0].systemImage, "terminal")
        XCTAssertEqual(allSuggestions[0].displayPrefix, "/")
        XCTAssertEqual(allSuggestions[0].displayName, "mcp")
        XCTAssertEqual(allSuggestions[4].systemImage, "doc.text")
        XCTAssertEqual(allSuggestions[5].systemImage, "sparkles")
        XCTAssertEqual(allSuggestions[5].displayPrefix, "/skill:")
        XCTAssertEqual(allSuggestions[5].displayName, "bits-env")
        XCTAssertNil(allSuggestions[3].subtitle, "Commands with empty descriptions should omit redundant subtitle")

        let sections = ComposerSuggestionSection.build(from: allSuggestions)
        XCTAssertEqual(sections.map(\.group), [.commands, .prompts, .skills])
        XCTAssertEqual(sections.map { $0.entries.count }, [4, 1, 3])
        XCTAssertEqual(
            sections.flatMap { $0.entries.map(\.flatIndex) },
            Array(0..<allSuggestions.count),
            "Flat indices across sections must stay contiguous for keyboard/hover selection"
        )

        // Query filtering omits empty groups and ranks bare-name prefix matches ahead of description-only matches.
        let bitsMatches = ComposerSuggestion.commandSuggestions(from: commands, query: "bits")
        XCTAssertEqual(bitsMatches.map(\.title), ["/skill:bits-env", "/skill:argos"])
        XCTAssertEqual(ComposerSuggestionSection.build(from: bitsMatches).map(\.group), [.skills])

        // Bare skill name prefix (`arg`) matches `/skill:argos`.
        let argMatches = ComposerSuggestion.commandSuggestions(from: commands, query: "arg")
        XCTAssertEqual(argMatches.map(\.title), ["/skill:argos"])

        // File suggestions remain ungrouped (`group == nil`) in a single section.
        let fileNodes = [
            FileNode(path: "/repo/README.md", name: "README.md", isDirectory: false, byteSize: 120, children: nil),
            FileNode(path: "/repo/Sources/App.swift", name: "App.swift", isDirectory: false, byteSize: 640, children: nil),
        ]
        let fileSuggestions = fileNodes.compactMap { ComposerSuggestion(node: $0, root: "/repo") }
        let fileSections = ComposerSuggestionSection.build(from: fileSuggestions)
        XCTAssertEqual(fileSections.count, 1)
        XCTAssertNil(fileSections[0].group)
        XCTAssertEqual(fileSections[0].entries.map(\.flatIndex), [0, 1])

        // Panel height grows when the same number of rows is split across multiple groups (headers + divider).
        let window = KeyTestWindow(
            contentRect: NSRect(x: 100, y: 100, width: 480, height: 320),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.makeKeyAndOrderFront(nil)

        let panelCtrl = ComposerCompletionPanelController()
        let caretRect = NSRect(x: 140, y: 140, width: 2, height: 18)

        let singleGroupTwoRows = [
            ComposerSuggestion(command: PiCommand(json: .object([
                "name": .string("mcp"),
                "description": .string("Manage MCP servers"),
                "source": .string("extension"),
            ]))),
            ComposerSuggestion(command: PiCommand(json: .object([
                "name": .string("tasks"),
                "description": .string("Background tasks"),
                "source": .string("extension"),
            ]))),
        ]
        let twoGroupsTwoRows = [
            ComposerSuggestion(command: PiCommand(json: .object([
                "name": .string("mcp"),
                "description": .string("Manage MCP servers"),
                "source": .string("extension"),
            ]))),
            ComposerSuggestion(command: PiCommand(json: .object([
                "name": .string("skill:argos"),
                "description": .string("Argos monitoring"),
                "source": .string("skill"),
            ]))),
        ]

        panelCtrl.update(
            suggestions: singleGroupTwoRows,
            selectedIndex: 0,
            caretScreenRect: caretRect,
            parentWindow: window,
            onSelect: { _ in },
            onHover: { _ in }
        )
        let singleGroupHeight = try XCTUnwrap(window.childWindows?.first).frame.height

        panelCtrl.update(
            suggestions: twoGroupsTwoRows,
            selectedIndex: 0,
            caretScreenRect: caretRect,
            parentWindow: window,
            onSelect: { _ in },
            onHover: { _ in }
        )
        let twoGroupHeight = try XCTUnwrap(window.childWindows?.first).frame.height
        XCTAssertGreaterThan(
            twoGroupHeight,
            singleGroupHeight,
            "Multi-group suggestion list should include additional height for the second header and divider"
        )

        // Hover selection must not trigger scrollTo or re-measure height, while keyboard navigation does scroll.
        let passesBeforeSelection = panelCtrl.measurementPassCount
        let scrollsBeforeHover = panelCtrl.scrollRequestCount
        panelCtrl.select(index: 1, scrollIntoView: false)
        XCTAssertEqual(panelCtrl.selectedIndex, 1)
        XCTAssertEqual(panelCtrl.selectedSuggestion?.title, "/skill:argos")
        XCTAssertEqual(panelCtrl.scrollRequestCount, scrollsBeforeHover, "Mouse hover must not invoke scrollTo")
        XCTAssertEqual(panelCtrl.measurementPassCount, passesBeforeSelection, "Hover selection must not re-measure layout")

        panelCtrl.select(index: 0, scrollIntoView: true)
        XCTAssertEqual(panelCtrl.selectedIndex, 0)
        XCTAssertEqual(panelCtrl.scrollRequestCount, scrollsBeforeHover + 1, "Keyboard navigation must request scrollIntoView")

        // Calling update() with the same suggestions and only a different selectedIndex reuses cached height.
        panelCtrl.update(
            suggestions: twoGroupsTwoRows,
            selectedIndex: 1,
            caretScreenRect: caretRect,
            parentWindow: window,
            onSelect: { _ in },
            onHover: { _ in }
        )
        XCTAssertEqual(panelCtrl.measurementPassCount, passesBeforeSelection, "Selection-only update must hit height cache")

        // Large lists short-circuit offscreen measurement and clamp directly to maxHeight.
        let largeList = (0..<60).map { i in
            ComposerSuggestion(command: PiCommand(json: .object([
                "name": .string("skill:item-\(i)"),
                "description": .string("Skill \(i)"),
                "source": .string("skill"),
            ])))
        }
        panelCtrl.update(
            suggestions: largeList,
            selectedIndex: 0,
            caretScreenRect: caretRect,
            parentWindow: window,
            onSelect: { _ in },
            onHover: { _ in }
        )
        XCTAssertEqual(panelCtrl.measurementPassCount, passesBeforeSelection, "Large lists must skip offscreen SwiftUI measurement")
        XCTAssertEqual(try XCTUnwrap(window.childWindows?.first).frame.height, ComposerCompletionPanelController.maxHeight, accuracy: 0.5)

        panelCtrl.hide()
    }

    // MARK: - Helpers

    private final class KeyTestWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var isKeyWindow: Bool { true }
    }

    func testClickingBlankAreaInComposerScrollViewFocusesEditorAtEnd() throws {
        let (scrollView, textView, window) = makeHostedTextView()
        XCTAssertTrue(scrollView is ComposerScrollView)

        textView.text = "Hello"
        textView.textSelection = NSRange(location: 0, length: 0)
        window.makeFirstResponder(nil)
        XCTAssertFalse(window.firstResponder === textView)

        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: NSPoint(x: 420, y: 10),
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1.0
        ))

        // Clicking empty clipView space below the 1-line document routes through ComposerScrollView.
        scrollView.contentView.mouseDown(with: event)
        XCTAssertTrue(window.firstResponder === textView)
        XCTAssertEqual(textView.selectedRange(), NSRange(location: 5, length: 0))

        // Disabled composer does not steal focus on blank-area click.
        textView.isEditable = false
        window.makeFirstResponder(nil)
        scrollView.mouseDown(with: event)
        XCTAssertFalse(window.firstResponder === textView)
    }

    // MARK: - 7. macOS 27 Model Picker Layout & Context Budget Segmented Bar

    func testModelPickerLayoutHeightsAdaptToLevelsAndReasoningStops() {
        let singleHarnessNoReasoning = ComposerModelPickerLayout.height(
            for: .root,
            harnessCount: 1,
            providerCount: 3,
            reasoningCount: 0,
            modelCount: 10,
            modelGroupCount: 3
        )
        let singleHarnessWithSlider = ComposerModelPickerLayout.height(
            for: .root,
            harnessCount: 1,
            providerCount: 3,
            reasoningCount: 5,
            modelCount: 10,
            modelGroupCount: 3
        )
        let multiHarnessWithSlider = ComposerModelPickerLayout.height(
            for: .root,
            harnessCount: 2,
            providerCount: 3,
            reasoningCount: 5,
            modelCount: 10,
            modelGroupCount: 3
        )
        XCTAssertGreaterThan(singleHarnessWithSlider, singleHarnessNoReasoning)
        XCTAssertGreaterThan(multiHarnessWithSlider, singleHarnessWithSlider)
        XCTAssertLessThanOrEqual(multiHarnessWithSlider, ComposerModelPickerLayout.maximumHeight)

        let singleProviderModels = ComposerModelPickerLayout.height(
            for: .model,
            harnessCount: 1,
            providerCount: 1,
            reasoningCount: 4,
            modelCount: 3,
            modelGroupCount: 1
        )
        let multiProviderModels = ComposerModelPickerLayout.height(
            for: .model,
            harnessCount: 1,
            providerCount: 3,
            reasoningCount: 4,
            modelCount: 3,
            modelGroupCount: 3
        )
        XCTAssertGreaterThan(
            multiProviderModels,
            singleProviderModels,
            "Multi-provider model list should allocate vertical room for provider headers"
        )

        let hugeModelList = ComposerModelPickerLayout.height(
            for: .model,
            harnessCount: 1,
            providerCount: 5,
            reasoningCount: 4,
            modelCount: 100,
            modelGroupCount: 5
        )
        XCTAssertEqual(hugeModelList, ComposerModelPickerLayout.maximumHeight)
    }

    func testContextBudgetBarLayoutPartitionsUsedFreeAndTrailingReserve() {
        let window = 922_000
        let segments: [ContextBudgetSegment] = [
            ContextBudgetSegment(kind: .systemPrompt, tokens: 15_000, percent: 1.7),
            ContextBudgetSegment(kind: .tools, tokens: 4_200, percent: 0.5),
            ContextBudgetSegment(kind: .skills, tokens: 12_000, percent: 1.3),
            ContextBudgetSegment(kind: .messages, tokens: 111_000, percent: 12.0),
            ContextBudgetSegment(kind: .reserve, tokens: 16_000, percent: 1.8),
            ContextBudgetSegment(kind: .freeSpace, tokens: 763_800, percent: 82.8),
        ]
        let snapshot = ContextBudgetSnapshot(
            usedTokens: 142_200,
            contextWindow: window,
            percent: 15.5,
            hasCategoryBreakdown: true,
            undeclaredMcpToolCount: 0,
            segments: segments,
            gridCells: [],
            sessionSummary: nil
        )

        let totalWidth: CGFloat = 292
        let layout = ContextBudgetBarLayout.compute(snapshot: snapshot, totalWidth: totalWidth, barHeight: 11)
        XCTAssertEqual(layout.usedSlices.map(\.kind), [.systemPrompt, .tools, .skills, .messages])
        // Every non-zero used category (even tiny 0.5% Tools) stays visibly legible (>= 4pt).
        for slice in layout.usedSlices {
            XCTAssertGreaterThanOrEqual(slice.width, 4.0)
        }
        // Trailing reserve cap stays separate from used slices with free track in between.
        XCTAssertGreaterThanOrEqual(layout.reserveWidth, 4.0)
        XCTAssertGreaterThan(layout.freeWidth, 180.0)
        let usedGapTotal = CGFloat(layout.usedSlices.count - 1) * layout.gap
        let totalOccupiedAndFree = layout.usedSlices.reduce(0) { $0 + $1.width }
            + layout.reserveWidth
            + layout.freeWidth
            + usedGapTotal
        XCTAssertEqual(totalOccupiedAndFree, totalWidth, accuracy: 0.5)

        // Full / oversubscribed window fills cleanly without overflowing totalWidth.
        let fullSnapshot = ContextBudgetSnapshot(
            usedTokens: 116_000,
            contextWindow: 100_000,
            percent: 100,
            hasCategoryBreakdown: true,
            undeclaredMcpToolCount: 0,
            segments: [
                ContextBudgetSegment(kind: .systemPrompt, tokens: 4_000, percent: 4.0),
                ContextBudgetSegment(kind: .messages, tokens: 100_000, percent: 90.0),
                ContextBudgetSegment(kind: .reserve, tokens: 12_000, percent: 12.0),
                ContextBudgetSegment(kind: .freeSpace, tokens: 0, percent: 0),
            ],
            gridCells: [],
            sessionSummary: nil
        )
        let fullLayout = ContextBudgetBarLayout.compute(snapshot: fullSnapshot, totalWidth: totalWidth, barHeight: 11)
        XCTAssertEqual(fullLayout.freeWidth, 0, accuracy: 0.5)
        XCTAssertGreaterThan(fullLayout.reserveWidth, 0)
        let fullGapTotal = CGFloat(fullLayout.usedSlices.count) * fullLayout.gap
        let fullRendered = fullLayout.usedSlices.reduce(0) { $0 + $1.width } + fullLayout.reserveWidth + fullGapTotal
        XCTAssertEqual(fullRendered, totalWidth, accuracy: 0.5)

        // Empty session leaves the entire bar as free track.
        let emptySnapshot = ContextBudgetSnapshot(
            usedTokens: 0,
            contextWindow: 200_000,
            percent: 0,
            hasCategoryBreakdown: false,
            undeclaredMcpToolCount: 0,
            segments: [ContextBudgetSegment(kind: .freeSpace, tokens: 200_000, percent: 100)],
            gridCells: [],
            sessionSummary: nil
        )
        let emptyLayout = ContextBudgetBarLayout.compute(snapshot: emptySnapshot, totalWidth: totalWidth, barHeight: 11)
        XCTAssertTrue(emptyLayout.usedSlices.isEmpty)
        XCTAssertEqual(emptyLayout.reserveWidth, 0)
        XCTAssertEqual(emptyLayout.freeWidth, totalWidth, accuracy: 0.5)
    }

    func testModelPickerAndContextBudgetViewsFitCleanly() throws {
        let suiteName = "app.picode.composertests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.removePersistentDomain(forName: suiteName)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-composer-ui-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let preferences = PreferencesStore(defaults: defaults)
        preferences.language = .simplifiedChinese
        let drafts = DraftStore(fileURL: tempDir.appendingPathComponent("drafts.json"))
        let catalog = SessionCatalogDatabase(url: tempDir.appendingPathComponent("sessions.db"))
        let state = AppState(preferences: preferences, drafts: drafts, catalog: catalog)
        let installation = HarnessInstallation(
            harnessID: .pi,
            executableURL: URL(fileURLWithPath: "/usr/local/bin/pi"),
            version: "0.42.0",
            origin: "test"
        )
        state.harnesses.installPreviewInstallations([.pi: installation])

        let activeModel = PiModel(json: .object([
            "provider": .string("Magpie"),
            "id": .string("gpt-6.2-sol-7.5x-ark"),
            "name": .string("gpt-6.2-sol 7.5x · Ark Agent Plan"),
            "reasoning": .bool(true),
            "input": .array([.string("text"), .string("image")]),
            "contextWindow": .number(922_000),
        ]))
        let secondModel = PiModel(json: .object([
            "provider": .string("anthropic"),
            "id": .string("claude-sonnet-4-5"),
            "name": .string("Claude Sonnet 4.5"),
            "reasoning": .bool(true),
            "input": .array([.string("text"), .string("image")]),
            "contextWindow": .number(200_000),
        ]))
        let controller = PiSessionController(
            projectPath: tempDir.path,
            sessionFile: nil,
            isSidecar: false,
            installation: installation,
            preferences: preferences,
            drafts: drafts,
            harness: .descriptor(for: .pi)
        )
        controller.configureForPreview(
            sessionName: "Preview",
            sessionId: "composer-preview",
            connection: .connected,
            model: activeModel,
            availableModels: [activeModel, secondModel].compactMap { $0 },
            thinkingLevel: "xhigh",
            thinkingLevels: ["low", "medium", "high", "xhigh", "max"]
        )

        let snapshot = ContextBudgetSnapshot(
            usedTokens: 143_000,
            contextWindow: 922_000,
            percent: 15.5,
            hasCategoryBreakdown: true,
            undeclaredMcpToolCount: 0,
            segments: [
                ContextBudgetSegment(kind: .systemPrompt, tokens: 15_000, percent: 1.7),
                ContextBudgetSegment(kind: .tools, tokens: 4_200, percent: 0.5),
                ContextBudgetSegment(kind: .skills, tokens: 12_000, percent: 1.3),
                ContextBudgetSegment(kind: .messages, tokens: 111_000, percent: 12.0),
                ContextBudgetSegment(kind: .reserve, tokens: 16_000, percent: 1.8),
                ContextBudgetSegment(kind: .freeSpace, tokens: 763_000, percent: 82.8),
            ],
            gridCells: [],
            sessionSummary: ContextBudgetSessionSummary(
                tokens: PiUsage(json: .object([
                    "input": .number(882_000),
                    "cacheRead": .number(8_918_000),
                    "output": .number(59_000),
                ])),
                cost: 3.62
            )
        )

        let zhLocale = Locale(identifier: "zh-Hans")

        func render<V: View>(
            _ view: V,
            size: CGSize,
            appearance: NSAppearance.Name
        ) -> CGSize {
            let host = NSHostingView(rootView: view.environment(\.locale, zhLocale))
            host.appearance = NSAppearance(named: appearance)
            let window = KeyTestWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: appearance)
            window.contentView = host
            host.frame = NSRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            let fit = host.fittingSize
            window.close()
            return fit
        }

        let pickerFitLight = render(
            ComposerModelPicker(controller: controller, state: state, onDismiss: {}),
            size: CGSize(width: ComposerModelPickerLayout.width, height: 100),
            appearance: .aqua
        )
        let pickerFitDark = render(
            ComposerModelPicker(controller: controller, state: state, onDismiss: {}),
            size: CGSize(width: ComposerModelPickerLayout.width, height: 100),
            appearance: .darkAqua
        )
        XCTAssertEqual(pickerFitLight.width, ComposerModelPickerLayout.width, accuracy: 1.0)
        XCTAssertEqual(pickerFitDark.width, ComposerModelPickerLayout.width, accuracy: 1.0)
        XCTAssertGreaterThan(pickerFitLight.height, 180)
        XCTAssertLessThanOrEqual(pickerFitLight.height, ComposerModelPickerLayout.maximumHeight)

        let contextFitLight = render(
            ComposerContextBudgetPopover(
                snapshot: snapshot,
                modelName: activeModel?.displayName,
                spendBudgetStatus: nil,
                onOpenContext: {},
                onOpenBudgetSettings: {}
            ),
            size: CGSize(width: 344, height: 100),
            appearance: .aqua
        )
        let contextFitDark = render(
            ComposerContextBudgetPopover(
                snapshot: snapshot,
                modelName: activeModel?.displayName,
                spendBudgetStatus: nil,
                onOpenContext: {},
                onOpenBudgetSettings: {}
            ),
            size: CGSize(width: 344, height: 100),
            appearance: .darkAqua
        )
        XCTAssertEqual(contextFitLight.width, 344, accuracy: 1.0)
        XCTAssertEqual(contextFitDark.width, 344, accuracy: 1.0)
        XCTAssertGreaterThan(contextFitLight.height, 220)

        let regularChipFit = render(
            ComposerContextBudgetChip(
                snapshot: snapshot,
                modelName: activeModel?.displayName,
                onOpenContext: {}
            )
            .environment(\.composerLayoutTier, .regular),
            size: CGSize(width: 160, height: 28),
            appearance: .aqua
        )
        let compactChipFit = render(
            ComposerContextBudgetChip(
                snapshot: snapshot,
                modelName: activeModel?.displayName,
                onOpenContext: {}
            )
            .environment(\.composerLayoutTier, .compact),
            size: CGSize(width: 120, height: 28),
            appearance: .aqua
        )
        XCTAssertGreaterThan(regularChipFit.width, compactChipFit.width)
        XCTAssertLessThanOrEqual(regularChipFit.height, ComposerMetrics.controlRowHeight)
        XCTAssertLessThanOrEqual(compactChipFit.height, ComposerMetrics.controlRowHeight)
    }

    func testComposerImagePreviewDecoderAndPopoverRendering() throws {
        let pngData = try makeSolidImageData(type: .png)
        let base64 = pngData.base64EncodedString()

        // 1. Standard base64 image attachment decodes with exact pixel dimensions.
        let imageAttachment = Attachment(
            kind: .image,
            fileName: "pasted-image-1.png",
            mimeType: "image/png",
            byteSize: pngData.count,
            path: nil,
            imageData: base64,
            textContent: nil,
            error: nil
        )
        let decoded = try XCTUnwrap(ComposerImagePreviewDecoder.decode(attachment: imageAttachment))
        XCTAssertEqual(decoded.pixelWidth, 2)
        XCTAssertEqual(decoded.pixelHeight, 2)
        XCTAssertEqual(decoded.dimensionsLabel, "2 × 2")

        // 2. Data-URI prefixed base64 also decodes cleanly.
        var dataURIAttachment = imageAttachment
        dataURIAttachment.imageData = "data:image/png;base64,\(base64)"
        let decodedURI = try XCTUnwrap(ComposerImagePreviewDecoder.decode(attachment: dataURIAttachment))
        XCTAssertEqual(decodedURI.pixelWidth, 2)
        XCTAssertEqual(decodedURI.pixelHeight, 2)

        // 3. File path fallback works when imageData is nil.
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("pie-composer-preview-\(UUID().uuidString).png")
        try pngData.write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }
        var pathOnlyAttachment = imageAttachment
        pathOnlyAttachment.imageData = nil
        pathOnlyAttachment.path = tempURL.path
        let decodedFromPath = try XCTUnwrap(ComposerImagePreviewDecoder.decode(attachment: pathOnlyAttachment))
        XCTAssertEqual(decodedFromPath.pixelWidth, 2)
        XCTAssertEqual(decodedFromPath.pixelHeight, 2)

        // 4. Corrupt image data and non-image attachments safely return nil.
        var corruptAttachment = imageAttachment
        corruptAttachment.imageData = "not-valid-png-bytes!!!"
        XCTAssertNil(ComposerImagePreviewDecoder.decode(attachment: corruptAttachment))

        let textAttachment = Attachment.pastedSnippet(text: "hello\nworld", index: 1)
        XCTAssertNil(ComposerImagePreviewDecoder.decode(attachment: textAttachment))

        // 5. ComposerImagePreviewPopover renders cleanly in both light & dark modes (valid + nil fallback).
        func renderPopover<V: View>(_ view: V, size: CGSize, appearance: NSAppearance.Name) -> CGSize {
            let host = NSHostingView(rootView: view)
            let window = KeyTestWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: appearance)
            window.contentView = host
            host.frame = NSRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            let fit = host.fittingSize
            window.close()
            return fit
        }

        let validFitLight = renderPopover(
            ComposerImagePreviewPopover(attachment: imageAttachment, decoded: decoded, onRemove: {}),
            size: CGSize(width: 460, height: 340),
            appearance: .aqua
        )
        let validFitDark = renderPopover(
            ComposerImagePreviewPopover(attachment: imageAttachment, decoded: decoded, onRemove: {}),
            size: CGSize(width: 460, height: 340),
            appearance: .darkAqua
        )
        let fallbackFit = renderPopover(
            ComposerImagePreviewPopover(attachment: corruptAttachment, decoded: nil, onRemove: {}),
            size: CGSize(width: 360, height: 220),
            appearance: .aqua
        )
        XCTAssertGreaterThanOrEqual(validFitLight.width, 320)
        XCTAssertGreaterThanOrEqual(validFitDark.height, 200)
        XCTAssertGreaterThanOrEqual(fallbackFit.width, 320)
    }

    func testPermissionRiskLevelsAndReasoningEffortTiersEscalateMonotonically() {
        // Permission popover order & operational risk escalation (safest -> riskiest).
        XCTAssertEqual(
            ComposerPermissionControl.popoverRiskOrder,
            [.plan, .dontAsk, .default, .acceptEdits, .auto, .bypass]
        )
        XCTAssertEqual(ComposerPermissionControl.riskLevel(for: .plan), 0)
        XCTAssertEqual(ComposerPermissionControl.riskLevel(for: .dontAsk), 0)
        XCTAssertEqual(ComposerPermissionControl.riskLevel(for: .default), 1)
        XCTAssertEqual(ComposerPermissionControl.riskLevel(for: .acceptEdits), 2)
        XCTAssertEqual(ComposerPermissionControl.riskLevel(for: .auto), 3)
        XCTAssertEqual(ComposerPermissionControl.riskLevel(for: .bypass), 4)

        // Reasoning intensity spectrum escalates monotonically from off -> peak.
        let off = ReasoningEffortVisualStyle.resolve(for: "off")
        let minimal = ReasoningEffortVisualStyle.resolve(for: "minimal")
        let low = ReasoningEffortVisualStyle.resolve(for: "low")
        let medium = ReasoningEffortVisualStyle.resolve(for: "medium")
        let high = ReasoningEffortVisualStyle.resolve(for: "high")
        let xhigh = ReasoningEffortVisualStyle.resolve(for: "xhigh")
        let maxLevel = ReasoningEffortVisualStyle.resolve(for: "max")

        XCTAssertFalse(off.isActive)
        XCTAssertEqual(off.litBars, 0)
        XCTAssertEqual(minimal.litBars, 1)
        XCTAssertEqual(low.litBars, 1)
        XCTAssertEqual(medium.litBars, 2)
        XCTAssertEqual(high.litBars, 3)
        XCTAssertEqual(xhigh.litBars, 4)
        XCTAssertEqual(maxLevel.litBars, 4)
        XCTAssertTrue(xhigh.isPeak)
        XCTAssertTrue(maxLevel.isPeak)
        XCTAssertFalse(high.isPeak)
    }

    func testComposerAndPromptCodecStripStrayBackspaceControlCharacters() {
        let (_, textView, window) = makeHostedTextView()
        defer { window.close() }

        // Bare U+0008 emitted via insertText must not pollute the buffer.
        textView.insertText("\u{08}", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(textView.text ?? "", "")

        // Leading/inline U+0008 and U+FFFC are stripped while preserving tabs, newlines, CJK, and emoji.
        textView.insertText("\u{08}review 一下\n\t代码\u{08}检查\u{FFFC}🚀", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(textView.text ?? "", "review 一下\n\t代码检查🚀")

        // Historical session JSONL entries containing leading \b parse cleanly for display.
        let parsed = PromptContextCodec.parse("\u{08}review 一下 https://example.com/mr/4425")
        XCTAssertEqual(parsed.userText, "review 一下 https://example.com/mr/4425")
        XCTAssertEqual(
            PromptContextCodec.cleanPromptSummary(from: "\u{08}语法上，也cr一下吧"),
            "语法上，也cr一下吧"
        )
    }

    private func makeHostedTextView() -> (NSScrollView, ComposerSTTextView, NSWindow) {
        let scrollView = ComposerSTTextView.scrollableTextView()
        let textView = scrollView.documentView as! ComposerSTTextView
        textView.allowsUndo = true
        textView.isEditable = true
        textView.isSelectable = true
        textView.font = .systemFont(ofSize: ComposerTextView.fontSize)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 180),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = scrollView
        scrollView.frame = NSRect(x: 0, y: 0, width: 480, height: 180)
        scrollView.layoutSubtreeIfNeeded()
        return (scrollView, textView, window)
    }

    private func makeSolidImageData(type: NSBitmapImageRep.FileType) throws -> Data {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 2,
            pixelsHigh: 2,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw NSError(domain: "ComposerTests", code: 1)
        }
        rep.setColor(.systemBlue, atX: 0, y: 0)
        rep.setColor(.systemBlue, atX: 1, y: 0)
        rep.setColor(.systemBlue, atX: 0, y: 1)
        rep.setColor(.systemBlue, atX: 1, y: 1)
        guard let data = rep.representation(using: type, properties: [:]) else {
            throw NSError(domain: "ComposerTests", code: 2)
        }
        return data
    }

    func testPauseResumeRPCProtocolModelsAndSubagentStates() {
        let suspendCmd = RPCCommand.suspend(reason: "Checking diff").json(id: "req-1")
        XCTAssertEqual(suspendCmd.string("type"), "suspend")
        XCTAssertEqual(suspendCmd.string("reason"), "Checking diff")

        let continueCmd = RPCCommand.continueSuspended.json(id: "req-2")
        XCTAssertEqual(continueCmd.string("type"), "continue_suspended")

        let continueStoppedCmd = RPCCommand.continueStopped.json(id: "req-3")
        XCTAssertEqual(continueStoppedCmd.string("type"), "continue_stopped")

        let resumeCmd = RPCCommand.resumeInterrupted(restartLimit: 3).json(id: "req-4")
        XCTAssertEqual(resumeCmd.string("type"), "resume_interrupted")
        XCTAssertEqual(resumeCmd.int("restartLimit"), 3)

        let abandonCmd = RPCCommand.abandonInterrupted.json(id: "req-5")
        XCTAssertEqual(abandonCmd.string("type"), "abandon_interrupted")

        let state = PiSessionState(json: .object([
            "isStreaming": .bool(false),
            "isSuspending": .bool(false),
            "isSuspended": .bool(true),
            "suspendReason": .object([
                "kind": .string("user_paused"),
                "summary": .string("Inspecting changes"),
            ]),
            "canContinueStopped": .bool(false),
            "pendingRecovery": .object([
                "runId": .string("run-7"),
                "phase": .object(["type": .string("tool_batch")]),
                "unresolvedTools": .array([
                    .object([
                        "toolName": .string("bash"),
                        "resultExists": .bool(false),
                    ]),
                ]),
            ]),
            "capabilities": .object(["suspend": .bool(true)]),
        ]))
        XCTAssertTrue(state.supportsSuspend)
        XCTAssertTrue(state.isSuspended)
        XCTAssertEqual(state.suspendReason?.summary, "Inspecting changes")
        XCTAssertEqual(state.pendingRecovery?.runId, "run-7")
        XCTAssertEqual(state.pendingRecovery?.unresolvedToolNames, ["bash"])

        let reqEv = PiEvent(json: .object([
            "type": .string("suspend_requested"),
            "runId": .string("run-1"),
            "reason": .object([
                "kind": .string("user_paused"),
                "summary": .string("Hold on"),
            ]),
        ]))
        if case .suspendRequested(let reason, let runId) = reqEv {
            XCTAssertEqual(reason?.summary, "Hold on")
            XCTAssertEqual(runId, "run-1")
        } else {
            XCTFail("Expected suspendRequested event")
        }

        let suspEv = PiEvent(json: .object([
            "type": .string("session_suspended"),
            "runId": .string("run-1"),
            "reason": .object([
                "kind": .string("user_paused"),
                "summary": .string("Hold on"),
            ]),
        ]))
        if case .sessionSuspended(let reason, let runId) = suspEv {
            XCTAssertEqual(reason?.summary, "Hold on")
            XCTAssertEqual(runId, "run-1")
        } else {
            XCTFail("Expected sessionSuspended event")
        }

        XCTAssertEqual(PiRunOutcome(raw: "suspended"), .suspended)
        XCTAssertEqual(SubagentLifecycleState(rawState: "suspending"), .suspending)
        XCTAssertEqual(SubagentLifecycleState(rawState: "suspended"), .suspended)
        XCTAssertEqual(SubagentLifecycleState(rawState: nil, outcome: "suspended"), .suspended)
        XCTAssertTrue(SubagentLifecycleState.suspended.isPaused)
        XCTAssertFalse(SubagentLifecycleState.suspended.isLive)
        XCTAssertTrue(SubagentLifecycleState.running.canPause)
    }

    // MARK: - Composer Responsiveness & Metadata Priority

    private final class ComposerMockRuntime: AgentRuntime, @unchecked Sendable {
        var descriptor: HarnessDescriptor = .descriptor(for: .pi)
        var onEvent: ((PiEvent, JSONValue) -> Void)?
        var onDisconnect: ((RuntimeDisconnectReason) -> Void)?
        var onConnectionStateChanged: ((RuntimeConnectionState) -> Void)?
        var onStderr: ((String) -> Void)?
        var onProtocolError: ((String) -> Void)?
        var onResponseWithoutID: ((RPCResponse) -> Void)?
        var onPayloadRecord: ((String) -> Void)?
        var recordsPayloads = false

        private let lock = NSLock()
        private var _recordedCommands: [String] = []
        var recordedCommands: [String] { lock.withLock { _recordedCommands } }
        var handler: (@Sendable (RPCCommand) async throws -> RPCResponse)?

        func start() throws {}
        func stop() {}
        func sendRaw(_ payload: JSONValue) {}

        func send(_ command: RPCCommand, timeout: TimeInterval) async throws -> RPCResponse {
            lock.withLock { _recordedCommands.append(command.name) }
            if let handler {
                return try await handler(command)
            }
            return RPCResponse(json: .object([
                "command": .string(command.name),
                "success": .bool(true)
            ]))
        }
    }

    private final class MockWaveState: @unchecked Sendable {
        let lock = NSLock()
        var currentThinking = "medium"
        var messagesRelease: CheckedContinuation<Void, Never>?
        var messagesEntered: CheckedContinuation<Void, Never>?
    }

    private final class MockGateState: @unchecked Sendable {
        let lock = NSLock()
        var gate: CheckedContinuation<Void, Error>?
        var arrived: CheckedContinuation<Void, Never>?
    }

    func testRefreshAllPrioritizesComposerMetadataBeforeHeavyMessages() async throws {
        PiSessionController.debugResetWarmMetadataCache()
        defer { PiSessionController.debugResetWarmMetadataCache() }

        let defaults = UserDefaults(suiteName: "composer-wave-priority-\(UUID().uuidString)")!
        let preferences = PreferencesStore(defaults: defaults)
        preferences.defaultThinkingLevel = "max"
        let drafts = DraftStore()
        let installation = HarnessInstallation(
            harnessID: .pi,
            executableURL: URL(fileURLWithPath: "/usr/bin/true"),
            version: "1.0.0",
            origin: "test"
        )
        let controller = PiSessionController(
            projectPath: "/tmp/composer-wave-test",
            sessionFile: nil,
            installation: installation,
            preferences: preferences,
            drafts: drafts,
            harness: .descriptor(for: .pi)
        )

        let mock = ComposerMockRuntime()
        let state = MockWaveState()

        mock.handler = { command in
            let currentLevel: String = state.lock.withLock { state.currentThinking }
            switch command {
            case .getState:
                return RPCResponse(json: .object([
                    "command": .string("get_state"),
                    "success": .bool(true),
                    "data": .object([
                        "sessionId": .string("s-wave-1"),
                        "thinkingLevel": .string(currentLevel),
                        "permissionMode": .string("bypass"),
                        "capabilities": .object(["permissions": .bool(true)]),
                        "model": .object([
                            "id": .string("gpt-6.2-sol"),
                            "name": .string("gpt-6.2-sol 7.5x"),
                            "provider": .string("ark"),
                            "reasoning": .bool(true),
                            "contextWindow": .number(200_000),
                            "thinking": .object([
                                "efforts": .array([.string("low"), .string("medium"), .string("high"), .string("max")])
                            ])
                        ])
                    ])
                ]))
            case .getSessionStats:
                return RPCResponse(json: .object([
                    "command": .string("get_session_stats"),
                    "success": .bool(true),
                    "data": .object([
                        "contextUsage": .object([
                            "tokens": .number(48_000),
                            "contextWindow": .number(200_000),
                            "percent": .number(24.0)
                        ])
                    ])
                ]))
            case .getAvailableModels:
                return RPCResponse(json: .object([
                    "command": .string("get_available_models"),
                    "success": .bool(true),
                    "data": .object([
                        "models": .array([
                            .object([
                                "id": .string("gpt-6.2-sol"),
                                "name": .string("gpt-6.2-sol 7.5x"),
                                "provider": .string("ark"),
                                "reasoning": .bool(true),
                                "contextWindow": .number(200_000),
                                "thinking": .object([
                                    "efforts": .array([.string("low"), .string("medium"), .string("high"), .string("max")])
                                ])
                            ])
                        ])
                    ])
                ]))
            case .getCommands:
                return RPCResponse(json: .object([
                    "command": .string("get_commands"),
                    "success": .bool(true),
                    "data": .object([
                        "commands": .array([
                            .object(["name": .string("compact"), "description": .string("Compact context"), "source": .string("session")])
                        ])
                    ])
                ]))
            case .setThinkingLevel(let level):
                state.lock.withLock { state.currentThinking = level }
                return RPCResponse(json: .object(["command": .string("set_thinking_level"), "success": .bool(true)]))
            case .getMessages:
                await withCheckedContinuation { cont in
                    let enter: CheckedContinuation<Void, Never>? = state.lock.withLock {
                        state.messagesRelease = cont
                        let e = state.messagesEntered
                        state.messagesEntered = nil
                        return e
                    }
                    enter?.resume()
                }
                return RPCResponse(json: .object([
                    "command": .string("get_messages"),
                    "success": .bool(true),
                    "data": .object(["messages": .array([])])
                ]))
            default:
                return RPCResponse(json: .object([
                    "command": .string(command.name),
                    "success": .bool(true),
                    "data": .object([:])
                ]))
            }
        }
        controller.debugAttachMockRuntime(mock)

        let refreshTask = Task {
            await controller.refreshAll(applyDefaultThinking: true)
        }

        // Wait until Wave 2 `get_messages` has started (meaning Wave 1 + default thinking finished).
        await withCheckedContinuation { cont in
            let alreadyStarted: Bool = state.lock.withLock {
                if state.messagesRelease != nil { return true }
                state.messagesEntered = cont
                return false
            }
            if alreadyStarted { cont.resume() }
        }

        // Before `get_messages` even finishes, composer chrome must ALREADY be fully hydrated!
        XCTAssertEqual(controller.model?.displayName, "gpt-6.2-sol 7.5x")
        XCTAssertEqual(controller.thinkingLevel, "max")
        XCTAssertEqual(controller.contextBudgetSnapshot?.roundedPercent, 24)
        XCTAssertEqual(controller.permissionMode, .bypass)
        XCTAssertTrue(controller.supportsPermissions)
        XCTAssertEqual(controller.commands.map(\.name), ["compact"])

        let commandsSoFar = mock.recordedCommands
        let messagesIndex = try XCTUnwrap(commandsSoFar.firstIndex(of: "get_messages"))
        for fastCmd in ["get_state", "get_session_stats", "get_available_models", "get_commands", "set_thinking_level"] {
            let idx = try XCTUnwrap(commandsSoFar.firstIndex(of: fastCmd), "Missing \(fastCmd)")
            XCTAssertLessThan(idx, messagesIndex, "\(fastCmd) must dispatch in Wave 1 ahead of heavy get_messages")
        }

        // Release `get_messages` and let Wave 2 finish cleanly.
        let release: CheckedContinuation<Void, Never>? = state.lock.withLock {
            let r = state.messagesRelease
            state.messagesRelease = nil
            return r
        }
        release?.resume()
        await refreshTask.value

        // A brand-new controller on the same harness should pre-seed warm composer metadata on Frame 0!
        preferences.defaultModelByHarness[HarnessID.pi.rawValue] = "ark/gpt-6.2-sol"
        let warmController = PiSessionController(
            projectPath: "/tmp/composer-wave-test",
            sessionFile: nil,
            installation: installation,
            preferences: preferences,
            drafts: drafts,
            harness: .descriptor(for: .pi)
        )
        XCTAssertEqual(warmController.model?.displayName, "gpt-6.2-sol 7.5x")
        XCTAssertEqual(warmController.thinkingLevel, "max")
        XCTAssertEqual(warmController.thinkingLevels, ["low", "medium", "high", "max"])
        XCTAssertTrue(warmController.supportsPermissions)
        XCTAssertEqual(warmController.permissionMode, .bypass)
        XCTAssertEqual(warmController.commands.map(\.name), ["compact"])
    }

    func testOptimisticModelThinkingAndPermissionUpdatesApplyImmediatelyAndRollbackOnError() async throws {
        PiSessionController.debugResetWarmMetadataCache()
        defer { PiSessionController.debugResetWarmMetadataCache() }

        let defaults = UserDefaults(suiteName: "composer-optimistic-\(UUID().uuidString)")!
        let preferences = PreferencesStore(defaults: defaults)
        let drafts = DraftStore()
        let installation = HarnessInstallation(
            harnessID: .pi,
            executableURL: URL(fileURLWithPath: "/usr/bin/true"),
            version: "1.0.0",
            origin: "test"
        )
        let modelA = try XCTUnwrap(PiModel(json: .object([
            "id": .string("model-a"),
            "name": .string("Model A"),
            "provider": .string("p"),
            "reasoning": .bool(true),
            "thinking": .object(["efforts": .array([.string("low"), .string("high")])])
        ])))
        let modelB = try XCTUnwrap(PiModel(json: .object([
            "id": .string("model-b"),
            "name": .string("Model B"),
            "provider": .string("p"),
            "reasoning": .bool(true),
            "thinking": .object(["efforts": .array([.string("low"), .string("medium"), .string("max")])])
        ])))

        let controller = PiSessionController(
            projectPath: "/tmp/composer-optimistic-test",
            sessionFile: nil,
            installation: installation,
            preferences: preferences,
            drafts: drafts,
            harness: .descriptor(for: .pi)
        )
        controller.configureForPreview(
            model: modelA,
            availableModels: [modelA, modelB],
            thinkingLevel: "low",
            thinkingLevels: ["low", "high"],
            supportsPermissions: true,
            permissionMode: .default
        )

        let mock = ComposerMockRuntime()
        let gateState = MockGateState()

        mock.handler = { command in
            switch command {
            case .setModel, .setThinkingLevel, .setPermissionMode:
                try await withCheckedThrowingContinuation { cont in
                    let enter: CheckedContinuation<Void, Never>? = gateState.lock.withLock {
                        gateState.gate = cont
                        let a = gateState.arrived
                        gateState.arrived = nil
                        return a
                    }
                    enter?.resume()
                }
                return RPCResponse(json: .object(["command": .string(command.name), "success": .bool(true)]))
            default:
                return RPCResponse(json: .object(["command": .string(command.name), "success": .bool(true)]))
            }
        }
        controller.debugAttachMockRuntime(mock)

        func waitForGate() async {
            await withCheckedContinuation { cont in
                let ready: Bool = gateState.lock.withLock {
                    if gateState.gate != nil { return true }
                    gateState.arrived = cont
                    return false
                }
                if ready { cont.resume() }
            }
        }

        func failGate() {
            let g: CheckedContinuation<Void, Error>? = gateState.lock.withLock {
                let current = gateState.gate
                gateState.gate = nil
                return current
            }
            g?.resume(throwing: PiRPCError.commandFailed(command: "test", message: "boom"))
        }

        // 1. Optimistic setModel + rollback on error
        let modelTask = Task { await controller.setModel(modelB) }
        await waitForGate()
        XCTAssertEqual(controller.model?.id, "model-b", "setModel must update composer model optimistically before RPC returns")
        XCTAssertEqual(controller.thinkingLevels, ["low", "medium", "max"])
        failGate()
        await modelTask.value
        XCTAssertEqual(controller.model?.id, "model-a", "Failed setModel must roll back to previous model")
        XCTAssertEqual(controller.thinkingLevels, ["low", "high"])

        // 2. Optimistic setThinkingLevel + rollback on error
        let thinkingTask = Task { await controller.setThinkingLevel("high") }
        await waitForGate()
        XCTAssertEqual(controller.thinkingLevel, "high", "setThinkingLevel must update optimistically before RPC returns")
        failGate()
        await thinkingTask.value
        XCTAssertEqual(controller.thinkingLevel, "low", "Failed setThinkingLevel must roll back to previous level")

        // 3. Optimistic setPermissionMode + rollback on error
        let permTask = Task { await controller.setPermissionMode(.bypass) }
        await waitForGate()
        XCTAssertEqual(controller.permissionMode, .bypass, "setPermissionMode must update optimistically before RPC returns")
        failGate()
        await permTask.value
        XCTAssertEqual(controller.permissionMode, .default, "Failed setPermissionMode must roll back to previous mode")
    }

    func testPlainProseTypingSkipsCaretScreenRectLayoutWhileTriggersComputeIt() throws {
        let scrollView = ComposerSTTextView.scrollableTextView()
        let textView = scrollView.documentView as! ComposerSTTextView
        textView.allowsUndo = true
        textView.isEditable = true
        textView.isSelectable = true
        textView.font = .systemFont(ofSize: ComposerTextView.fontSize)

        var textBinding = ""
        var emittedContexts: [ComposerCaretContext] = []
        let representable = ComposerTextView(
            text: Binding(get: { textBinding }, set: { textBinding = $0 }),
            placeholder: "Do anything",
            focusTick: 0,
            sendKey: .returnKey,
            suggestionsActive: false,
            isEnabled: true,
            onSend: {},
            onFollowUp: {},
            onEscape: {},
            onMoveSuggestion: { _ in },
            onAcceptSuggestion: {},
            onCaretContextChange: { emittedContexts.append($0) }
        )
        let coordinator = representable.makeCoordinator()
        coordinator.textView = textView
        textView.textDelegate = coordinator

        let window = KeyTestWindow(
            contentRect: NSRect(x: 100, y: 100, width: 480, height: 180),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = scrollView
        scrollView.frame = NSRect(x: 0, y: 0, width: 480, height: 180)
        scrollView.layoutSubtreeIfNeeded()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(textView)

        textView.text = ""
        textView.textSelection = NSRange(location: 0, length: 0)
        emittedContexts.removeAll()
        textView.insertText("hello world", replacementRange: .notFound)
        let proseContext = try XCTUnwrap(emittedContexts.last)
        XCTAssertEqual(proseContext.text, "hello world")
        XCTAssertEqual(proseContext.utf16Offset, 11)
        XCTAssertEqual(proseContext.caretScreenRect, .zero, "Plain prose typing must skip TextKit 2 caretScreenRect projection")

        emittedContexts.removeAll()
        textView.insertText(" @file", replacementRange: .notFound)
        let triggerContext = try XCTUnwrap(emittedContexts.last)
        XCTAssertNotEqual(triggerContext.caretScreenRect, .zero, "Active @ trigger must compute exact caretScreenRect for popover placement")
    }

    func testPromptSubmissionActivatesImmediatelySupportsEarlyPauseAbortAndResistsStaleRefreshState() async throws {
        PiSessionController.debugResetWarmMetadataCache()
        defer { PiSessionController.debugResetWarmMetadataCache() }

        let defaults = UserDefaults(suiteName: "composer-immediate-stop-\(UUID().uuidString)")!
        let preferences = PreferencesStore(defaults: defaults)
        preferences.checkpointEnabled = false
        let drafts = DraftStore()
        let installation = HarnessInstallation(
            harnessID: .pi,
            executableURL: URL(fileURLWithPath: "/usr/bin/true"),
            version: "1.0.0",
            origin: "test"
        )
        let controller = PiSessionController(
            projectPath: "/tmp/composer-immediate-stop-test",
            sessionFile: nil,
            installation: installation,
            preferences: preferences,
            drafts: drafts,
            harness: .descriptor(for: .pi)
        )

        final class SubmissionMockBox: @unchecked Sendable {
            let lock = NSLock()
            var promptGate: CheckedContinuation<RPCResponse, Error>?
            var promptArrived: CheckedContinuation<Void, Never>?
            var getStateGate: CheckedContinuation<RPCResponse, Error>?
            var getStateArrived: CheckedContinuation<Void, Never>?
            var gateGetState = true
            var commands: [String] = []
            var suspendAccepts = false
        }
        let box = SubmissionMockBox()
        let mock = ComposerMockRuntime()
        mock.handler = { command in
            box.lock.withLock { box.commands.append(command.name) }
            switch command {
            case .getState:
                let shouldGate = box.lock.withLock { box.gateGetState }
                guard shouldGate else {
                    return RPCResponse(json: .object([
                        "command": .string("get_state"),
                        "success": .bool(true),
                        "data": .object([
                            "isStreaming": .bool(false),
                            "isCompacting": .bool(false),
                            "isSuspending": .bool(false),
                            "isSuspended": .bool(false),
                            "capabilities": .object(["suspend": .bool(true)])
                        ])
                    ]))
                }
                return try await withCheckedThrowingContinuation { cont in
                    let enter: CheckedContinuation<Void, Never>? = box.lock.withLock {
                        box.getStateGate = cont
                        let a = box.getStateArrived
                        box.getStateArrived = nil
                        return a
                    }
                    enter?.resume()
                }
            case .prompt:
                return try await withCheckedThrowingContinuation { cont in
                    let enter: CheckedContinuation<Void, Never>? = box.lock.withLock {
                        box.promptGate = cont
                        let a = box.promptArrived
                        box.promptArrived = nil
                        return a
                    }
                    enter?.resume()
                }
            case .suspend:
                let accepts = box.lock.withLock { box.suspendAccepts }
                return RPCResponse(json: .object([
                    "command": .string("suspend"),
                    "success": .bool(true),
                    "data": .object([
                        "accepted": .bool(accepts),
                        "isSuspending": .bool(accepts),
                        "isSuspended": .bool(false)
                    ])
                ]))
            case .abort:
                return RPCResponse(json: .object(["command": .string("abort"), "success": .bool(true)]))
            default:
                return RPCResponse(json: .object(["command": .string(command.name), "success": .bool(true)]))
            }
        }
        controller.debugAttachMockRuntime(mock)

        func waitForGetState() async {
            await withCheckedContinuation { cont in
                let ready: Bool = box.lock.withLock {
                    if box.getStateGate != nil { return true }
                    box.getStateArrived = cont
                    return false
                }
                if ready { cont.resume() }
            }
        }

        func finishGetState(isStreaming: Bool, supportsSuspend: Bool = true) {
            let g: CheckedContinuation<RPCResponse, Error>? = box.lock.withLock {
                let current = box.getStateGate
                box.getStateGate = nil
                return current
            }
            g?.resume(returning: RPCResponse(json: .object([
                "command": .string("get_state"),
                "success": .bool(true),
                "data": .object([
                    "isStreaming": .bool(isStreaming),
                    "isCompacting": .bool(false),
                    "isSuspending": .bool(false),
                    "isSuspended": .bool(false),
                    "capabilities": .object(["suspend": .bool(supportsSuspend)])
                ])
            ])))
        }

        func waitForPrompt() async {
            await withCheckedContinuation { cont in
                let ready: Bool = box.lock.withLock {
                    if box.promptGate != nil { return true }
                    box.promptArrived = cont
                    return false
                }
                if ready { cont.resume() }
            }
        }

        func finishPrompt(disposition: String = "started") {
            let g: CheckedContinuation<RPCResponse, Error>? = box.lock.withLock {
                let current = box.promptGate
                box.promptGate = nil
                return current
            }
            g?.resume(returning: RPCResponse(json: .object([
                "command": .string("prompt"),
                "success": .bool(true),
                "data": .object(["disposition": .string(disposition)])
            ])))
        }

        // Seed capabilities (`supportsSuspend = true`) via an initial get_state.
        let initialRefresh = Task { await controller.refreshState() }
        await waitForGetState()
        finishGetState(isStreaming: false, supportsSuspend: true)
        await initialRefresh.value
        XCTAssertTrue(controller.supportsSuspend)

        // 1. Start a post-abort stale `refreshState()` BEFORE the user sends a new prompt.
        let staleRefresh = Task { await controller.refreshState() }
        await waitForGetState()

        // 2. Synchronously begin submission (what ComposerView.send() does on Return):
        // controller must immediately appear active so Pause/Stop & Esc work with zero delay.
        controller.beginPendingSubmissionIfIdle()
        XCTAssertTrue(controller.isSubmittingPrompt)
        XCTAssertTrue(controller.isActiveOrSubmitting)
        XCTAssertTrue(controller.hasPendingWork)

        let sendTask = Task { await controller.send(text: "123123") }
        await waitForPrompt()

        // 3. Stale `get_state` (`isStreaming: false`) resolves while prompt is in flight:
        // must be ignored and must NOT clobber submission/active state.
        finishGetState(isStreaming: false)
        await staleRefresh.value
        XCTAssertTrue(controller.isSubmittingPrompt)
        XCTAssertTrue(controller.isActiveOrSubmitting)

        // 4. User clicks Pause BEFORE `prompt` RPC even finishes:
        // `isSuspending` flips true immediately (button turns into red Stop for instant force-abort).
        await controller.pause(reason: "Wait a sec")
        XCTAssertTrue(controller.isSuspending)

        // 5. `prompt` is admitted (`disposition: "started"`), while `before_agent_start` has not
        // emitted `agent_start` yet. Even if `suspend` initially returns `accepted: false`,
        // `isSuspending` stays armed until `agent_start` retries it.
        finishPrompt(disposition: "started")
        let delivered = await sendTask.value
        XCTAssertTrue(delivered)
        XCTAssertEqual(controller.runtime, .working)
        XCTAssertTrue(controller.isStreaming)
        XCTAssertTrue(controller.isSuspending)

        // 6. Another `refreshState()` returning `isStreaming: false` during the pre-`agent_start`
        // `before_agent_start` gap must NOT clobber `.working` back to `.idle`.
        let preAgentStartRefresh = Task { await controller.refreshState() }
        await waitForGetState()
        finishGetState(isStreaming: false)
        await preAgentStartRefresh.value
        XCTAssertEqual(controller.runtime, .working)
        XCTAssertTrue(controller.isStreaming)
        XCTAssertTrue(controller.isActiveOrSubmitting)

        // 7. Once `agent_start` arrives, deferred `suspend` retries and succeeds.
        box.lock.withLock { box.suspendAccepts = true }
        controller.debugHandleEvent(.agentStart(runId: "run-1"))
        try await Task.sleep(for: .milliseconds(30))
        let suspendCount = box.lock.withLock { box.commands.filter { $0 == "suspend" }.count }
        XCTAssertGreaterThanOrEqual(suspendCount, 1)
        XCTAssertTrue(controller.isSuspending)

        // 8. Settling returns to idle cleanly; a subsequent immediate pre-dispatch abort
        // (before `.prompt` reaches RPC) cancels in 0ms without emitting an error.
        box.lock.withLock { box.gateGetState = false }
        controller.debugHandleEvent(.agentSettled(aborted: false, runId: "run-1"))
        XCTAssertEqual(controller.runtime, .idle)
        XCTAssertFalse(controller.isActiveOrSubmitting)

        controller.beginPendingSubmissionIfIdle()
        XCTAssertTrue(controller.isActiveOrSubmitting)
        await controller.abort()
        XCTAssertFalse(controller.isSubmittingPrompt)
        XCTAssertFalse(controller.isActiveOrSubmitting)
        XCTAssertEqual(controller.runtime, .idle)
        XCTAssertNil(controller.lastError)
    }
}
