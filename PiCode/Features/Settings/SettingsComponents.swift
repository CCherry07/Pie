//
//  SettingsComponents.swift
//  PiCode
//
//  The building blocks of a settings page: a scrolling column of titled
//  sections with macOS 27 Liquid Glass floating controls, pills, dropdowns,
//  and segmented switches paired with crisp opaque content cards.
//

import SwiftUI

/// A page's scrolling column of sections.
struct SettingsPage<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                content
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
    }
}

/// A heading, an optional caption, and a crisp card of rows.
struct SettingsSection<Content: View>: View {
    var title: DisplayText?
    var caption: DisplayText?
    @ViewBuilder var content: Content

    init(_ title: LocalizedStringKey? = nil, caption: LocalizedStringKey? = nil, @ViewBuilder content: () -> Content) {
        self.title = title.map(DisplayText.localized)
        self.caption = caption.map(DisplayText.localized)
        self.content = content()
    }

    init(verbatim title: String, caption: LocalizedStringKey? = nil, @ViewBuilder content: () -> Content) {
        self.title = .verbatim(title)
        self.caption = caption.map(DisplayText.localized)
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title, !title.isEmpty {
                title.text.font(.system(size: 15, weight: .semibold))
            }
            if let caption, !caption.isEmpty {
                caption.text
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 0) {
                _VariadicView.Tree(SettingsDividedLayout()) { content }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(AppTheme.settingsCard)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(AppTheme.cardStroke.opacity(0.85), lineWidth: 1)
            )
        }
    }
}

/// Floating macOS 27 Liquid Glass bar for Settings banners, toolbars, and
/// elevated control strips, with automatic Reduce Transparency fallback.
struct SettingsGlassBar<Content: View>: View {
    var tint: Color? = nil
    var cornerRadius: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .piGlassSurface(
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
                interactive: false,
                tint: tint,
                fallbackFill: AppTheme.elevated,
                fallbackStroke: tint != nil ? tint?.opacity(0.55) : AppTheme.cardStroke,
                fallbackShadow: AppTheme.composerShadow
            )
    }
}

/// Native macOS 27 Liquid Glass sliding segmented switcher for Settings views.
struct SettingsGlassSegmentedControl<Value: Hashable & Identifiable>: View {
    @Binding var selection: Value
    var options: [Value]
    var label: (Value) -> String

    @Namespace private var activeNamespace

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let isSelected = option == selection
                Button {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                        selection = option
                    }
                } label: {
                    Text(verbatim: label(option))
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(AppTheme.settingsCard)
                                    .overlay(
                                        Capsule()
                                            .stroke(AppTheme.cardStroke.opacity(0.9), lineWidth: 0.5)
                                    )
                                    .shadow(color: Color.black.opacity(0.08), radius: 2, y: 1)
                                    .matchedGeometryEffect(id: "settings-segment-active", in: activeNamespace)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .zIndex(isSelected ? 1 : 0)
            }
        }
        .padding(3)
        .background(
            Capsule()
                .fill(AppTheme.sidebarRowHighlight.opacity(0.65))
        )
        .overlay(
            Capsule()
                .stroke(AppTheme.cardStroke.opacity(0.6), lineWidth: 0.5)
        )
        .fixedSize()
    }
}

/// Lays children out with a hairline between each.
private struct SettingsDividedLayout: _VariadicView_UnaryViewRoot {
    func body(children: _VariadicView.Children) -> some View {
        let last = children.last?.id
        VStack(alignment: .leading, spacing: 0) {
            ForEach(children) { child in
                child
                if child.id != last {
                    Rectangle().fill(AppTheme.cardStroke.opacity(0.7)).frame(height: 1).padding(.horizontal, 16)
                }
            }
        }
    }
}

/// The label/description pair every row and block uses, so type stays uniform.
struct SettingsLabel: View {
    var title: DisplayText
    var detail: DisplayText?

    init(_ title: DisplayText, detail: DisplayText? = nil) {
        self.title = title
        self.detail = detail
    }

    init(_ title: LocalizedStringKey, detail: LocalizedStringKey? = nil) {
        self.title = .localized(title)
        self.detail = detail.map(DisplayText.localized)
    }

    init(_ title: LocalizedStringKey, verbatimDetail detail: String?) {
        self.title = .localized(title)
        self.detail = detail.map(DisplayText.verbatim)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            title.text.font(.system(size: 14, weight: .medium))
            if let detail, !detail.isEmpty {
                detail.text
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A title with an optional description on the left, a control on the right.
struct SettingsRow<Trailing: View>: View {
    var title: DisplayText
    var detail: DisplayText?
    @ViewBuilder var trailing: Trailing

    init(_ title: LocalizedStringKey, detail: LocalizedStringKey? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = .localized(title)
        self.detail = detail.map(DisplayText.localized)
        self.trailing = trailing()
    }

    init(_ title: LocalizedStringKey, verbatimDetail detail: String?, @ViewBuilder trailing: () -> Trailing) {
        self.title = .localized(title)
        self.detail = detail.map(DisplayText.verbatim)
        self.trailing = trailing()
    }

    init(verbatim title: String, verbatimDetail detail: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = .verbatim(title)
        self.detail = detail.map(DisplayText.verbatim)
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            SettingsLabel(title, detail: detail)
            Spacer(minLength: 12)
            trailing
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension SettingsRow where Trailing == EmptyView {
    init(_ title: LocalizedStringKey, detail: LocalizedStringKey? = nil) {
        self.init(title, detail: detail) { EmptyView() }
    }

    init(_ title: LocalizedStringKey, verbatimDetail detail: String?) {
        self.init(title, verbatimDetail: detail) { EmptyView() }
    }

    init(verbatim title: String, verbatimDetail detail: String? = nil) {
        self.init(verbatim: title, verbatimDetail: detail) { EmptyView() }
    }
}

/// A free-form block inside a card, with the card's padding.
struct SettingsBlock<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// macOS 27 Liquid Glass interactive capsule pill button for Settings actions.
struct SettingsPillButtonStyle: ButtonStyle {
    var prominent = false
    var destructive = false

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.piReduceTransparencyOverride) private var reduceTransparencyOverride

    private var usesSolidFallback: Bool {
        reduceTransparency || reduceTransparencyOverride
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, 14)
            .padding(.vertical, 6.5)
            .piGlassSurface(
                in: Capsule(),
                interactive: true,
                tint: glassTint,
                fallbackFill: fallbackFillColor,
                fallbackStroke: (prominent || destructive) ? nil : AppTheme.cardStroke.opacity(0.85)
            )
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .opacity(!isEnabled ? 0.45 : configuration.isPressed ? 0.85 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }

    private var glassTint: Color? {
        if destructive { return Color.red.opacity(0.85) }
        if prominent { return Color.accentColor.opacity(0.88) }
        return nil
    }

    private var fallbackFillColor: Color {
        if destructive { return Color.red }
        if prominent { return AppTheme.prominentPillFill }
        return AppTheme.railSelection.opacity(0.75)
    }

    private var foregroundColor: Color {
        if destructive { return Color.white }
        guard prominent else { return Color.primary }
        return usesSolidFallback ? AppTheme.prominentPillText : Color.white
    }
}

extension ButtonStyle where Self == SettingsPillButtonStyle {
    static var settingsPill: SettingsPillButtonStyle { SettingsPillButtonStyle() }
    static var settingsPillProminent: SettingsPillButtonStyle { SettingsPillButtonStyle(prominent: true) }
    static var settingsPillDestructive: SettingsPillButtonStyle { SettingsPillButtonStyle(destructive: true) }
}

/// A macOS 27 Liquid Glass capsule dropdown: plain text for the current value
/// with a down chevron on the right. Opens a menu of the options.
struct Dropdown<Value: Hashable>: View {
    struct Option {
        var label: String
        var value: Value
    }

    @Binding var selection: Value
    var options: [Option]

    init(selection: Binding<Value>, options: [Option]) {
        _selection = selection
        self.options = options
    }

    init(selection: Binding<Value>, values: [Value], label: @escaping (Value) -> String) {
        _selection = selection
        options = values.map { Option(label: label($0), value: $0) }
    }

    private var currentLabel: String {
        options.first { $0.value == selection }?.label ?? ""
    }

    var body: some View {
        Menu {
            ForEach(options.indices, id: \.self) { index in
                let option = options[index]
                Button {
                    selection = option.value
                } label: {
                    if option.value == selection {
                        Label(option.label.capitalizedFirst, systemImage: "checkmark")
                    } else {
                        Text(option.label.capitalizedFirst)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(currentLabel.capitalizedFirst)
                    .font(.system(size: 13))
                    .foregroundStyle(.primary)
                HugeIcon(name: "arrow-down-01")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .piGlassSurface(
                in: Capsule(),
                interactive: true,
                fallbackFill: AppTheme.railSelection.opacity(0.55),
                fallbackStroke: AppTheme.cardStroke.opacity(0.75)
            )
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

/// Shared session-restart notice bar used across MCP, Plugins, and Skills settings.
struct SettingsReloadBanner: View {
    var message: LocalizedStringKey
    var onRestart: () -> Void

    var body: some View {
        SettingsGlassBar {
            HStack(spacing: 10) {
                HugeIcon(name: "information-circle")
                    .foregroundStyle(.secondary)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Restart Sessions", action: onRestart)
                    .buttonStyle(.settingsPill)
            }
        }
    }
}

/// Shared orange shield banner shown when a project must be trusted before loading
/// project-scoped MCP servers or skills.
struct SettingsUntrustedProjectBanner: View {
    var message: String
    var projectPath: String?
    var onTrust: (String) -> Void

    var body: some View {
        SettingsGlassBar(tint: .orange.opacity(0.16)) {
            HStack(alignment: .center, spacing: 10) {
                HugeIcon(name: "shield-01")
                    .foregroundStyle(.orange)
                Text(verbatim: message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if let projectPath {
                    Button("Trust Project") {
                        onTrust(projectPath)
                    }
                    .buttonStyle(.settingsPill)
                }
            }
        }
    }
}
