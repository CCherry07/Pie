//
//  BrowserElementPickerBar.swift
//  PiCode
//
//  Floating macOS 27 Liquid Glass confirmation bar shown after picking a DOM
//  element in `PiWebView`, allowing the user to route the element's selector,
//  styles, HTML snippet, optional React/Vue source hint, and clipped element
//  screenshot straight to Main Chat, Sidecar Chat, or the Stage 4 Annotation Pool.
//

import SwiftUI

struct BrowserElementPickerBar: View {
    var element: BrowserPickedElement
    @Bindable var tab: ManagedBrowserTab
    @Bindable var state: AppState

    @State private var includeScreenshot = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                HugeIcon(name: "magic-wand-01", size: 12)
                    .foregroundStyle(Color.accentColor)

                Text(verbatim: element.compactLabel)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if element.boundingRect.width > 0 || element.boundingRect.height > 0 {
                    Text(verbatim: "\(Int(element.boundingRect.width.rounded()))×\(Int(element.boundingRect.height.rounded()))")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 4)

                Button {
                    tab.lastPickedElement = nil
                } label: {
                    HugeIcon(name: "cancel-circle", size: 13)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Dismiss")
            }

            if let hint = element.frameworkHint, !hint.isEmpty {
                HStack(spacing: 5) {
                    HugeIcon(name: "code", size: 11)
                        .foregroundStyle(Color.accentColor)
                    Text(verbatim: hint)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            HStack(spacing: 8) {
                Toggle("Include screenshot", isOn: $includeScreenshot)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer(minLength: 4)

                Button("Add to Pool") {
                    state.addBrowserElementToAnnotations(element, tabID: tab.id)
                    tab.lastPickedElement = nil
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    let chosen = element
                    let withShot = includeScreenshot
                    tab.lastPickedElement = nil
                    Task {
                        await state.sendBrowserPickedElement(chosen, tabID: tab.id, includeScreenshot: withShot, to: .sidecar)
                    }
                } label: {
                    HStack(spacing: 4) {
                        HugeIcon(name: "message-multiple-01", size: 11)
                        Text("Ask Sidecar")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("Send to Main") {
                    let chosen = element
                    let withShot = includeScreenshot
                    tab.lastPickedElement = nil
                    Task {
                        await state.sendBrowserPickedElement(chosen, tabID: tab.id, includeScreenshot: withShot, to: .main)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: 540)
        .piGlassSurface(
            in: RoundedRectangle(cornerRadius: 14, style: .continuous),
            interactive: true,
            fallbackFill: AppTheme.elevated,
            fallbackStroke: AppTheme.cardStroke,
            fallbackShadow: AppTheme.composerShadow
        )
    }
}
