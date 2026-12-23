//
//  SettingsComponents.swift
//  PiCode
//
//  The building blocks of a settings page: a scrolling column of titled
//  sections with macOS 27 Liquid Glass floating controls, pills, dropdowns,
//  and segmented switches paired with crisp opaque content cards.
//

import SwiftUI

// MARK: - Responsive Layout Breakpoints & Primitives

/// Discrete width tier for the Settings detail pane, injected once at the
/// `SettingsView` detail container via `onGeometryChange` so child views adapt
/// cleanly across narrow, standard, and wide windows without per-pixel churn.
enum SettingsLayoutTier: Equatable, Hashable, Sendable {
    /// Detail pane width < 580 pt (compact window / split-screen).
    case compact
    /// Detail pane width 580..<860 pt (standard desktop Settings window).
    case regular
    /// Detail pane width >= 860 pt (wide / expanded desktop window).
    case wide

    init(detailWidth: CGFloat) {
        if detailWidth < 580 {
            self = .compact
        } else if detailWidth < 860 {
            self = .regular
        } else {
            self = .wide
        }
    }

    var isCompact: Bool { self == .compact }
    var isWide: Bool { self == .wide }

    var horizontalPadding: CGFloat {
        switch self {
        case .compact: return 16
        case .regular: return 24
        case .wide: return 32
        }
    }

    var sectionSpacing: CGFloat {
        switch self {
        case .compact: return 18
        case .regular: return 24
        case .wide: return 26
        }
    }
}

private struct SettingsLayoutTierKey: EnvironmentKey {
    static let defaultValue: SettingsLayoutTier = .regular
}

private struct SettingsMaxContentWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat = 820
}

extension EnvironmentValues {
    var settingsLayoutTier: SettingsLayoutTier {
        get { self[SettingsLayoutTierKey.self] }
        set { self[SettingsLayoutTierKey.self] = newValue }
    }

    var settingsMaxContentWidth: CGFloat {
        get { self[SettingsMaxContentWidthKey.self] }
        set { self[SettingsMaxContentWidthKey.self] = newValue }
    }
}

/// Wrapping flow layout for badges, legends, metrics, and filter chips inside Settings.
struct SettingsFlowLayout: Layout {
    var spacing: CGFloat = 8
    var rowSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxRowWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                maxRowWidth = max(maxRowWidth, x - spacing)
                x = 0
                y += rowHeight + rowSpacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        maxRowWidth = max(maxRowWidth, max(0, x - spacing))
        return CGSize(
            width: maxWidth.isFinite ? maxWidth : maxRowWidth,
            height: y + rowHeight
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + rowSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// Adaptive two-slot bar that arranges leading and trailing controls horizontally
/// on regular/wide panes and stacks them cleanly vertically on compact panes.
struct SettingsAdaptiveBar<Leading: View, Trailing: View>: View {
    var horizontalSpacing: CGFloat = 10
    var verticalSpacing: CGFloat = 8
    var alignment: VerticalAlignment = .center
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    @Environment(\.settingsLayoutTier) private var layoutTier

    var body: some View {
        if layoutTier.isCompact {
            VStack(alignment: .leading, spacing: verticalSpacing) {
                leading
                trailing
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(alignment: alignment, spacing: horizontalSpacing) {
                leading
                Spacer(minLength: horizontalSpacing)
                trailing
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A page's scrolling column of sections.
/// Defaults to lazy section materialization (`LazyVStack`) so switching tabs
/// in Settings only mounts the sections visible in the viewport instead of
/// synchronously constructing the entire page on click.
struct SettingsPage<Content: View>: View {
    var lazy: Bool = true
    @ViewBuilder var content: Content

    @Environment(\.settingsLayoutTier) private var layoutTier
    @Environment(\.settingsMaxContentWidth) private var maxContentWidth

    var body: some View {
        let hPad = layoutTier.horizontalPadding
        let spacing = layoutTier.sectionSpacing
        ScrollView {
            if lazy {
                LazyVStack(alignment: .leading, spacing: spacing) {
                    content
                }
                .padding(.horizontal, hPad)
                .padding(.top, 20)
                .padding(.bottom, 32)
                .frame(maxWidth: maxContentWidth, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .top)
            } else {
                VStack(alignment: .leading, spacing: spacing) {
                    content
                }
                .padding(.horizontal, hPad)
                .padding(.top, 20)
                .padding(.bottom, 32)
                .frame(maxWidth: maxContentWidth, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .top)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Hairline divider matching `SettingsDividedLayout` for use inside `SettingsLazySection`.
struct SettingsRowDivider: View {
    var body: some View {
        Rectangle()
            .fill(AppTheme.cardStroke.opacity(0.7))
            .frame(height: 1)
            .padding(.horizontal, 16)
    }
}

/// Virtualized variant of `SettingsSection` backed by `LazyVStack` (no eager
/// `_VariadicView.Tree` materialization) for long scrolling lists such as Skills,
/// Sessions, and Initialization Context contributors.
struct SettingsLazySection<Content: View>: View {
    var title: DisplayText?
    var caption: DisplayText?
    @ViewBuilder var content: Content
    @Environment(\.piAppearanceRevision) private var appearanceRevision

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
        let _ = appearanceRevision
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
            LazyVStack(alignment: .leading, spacing: 0) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(AppTheme.settingsCard)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(AppTheme.cardStroke.opacity(0.85), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
}

/// A heading, an optional caption, and a crisp card of rows.
struct SettingsSection<Content: View>: View {
    var title: DisplayText?
    var caption: DisplayText?
    @ViewBuilder var content: Content
    @Environment(\.piAppearanceRevision) private var appearanceRevision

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
        let _ = appearanceRevision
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

/// Elevated banner bar for Settings notices and inline action strips.
/// Uses a lightweight opaque/tinted card surface instead of live Liquid Glass
/// backdrop compositing so scrolling Settings stays locked at 120Hz.
struct SettingsGlassBar<Content: View>: View {
    var tint: Color? = nil
    var cornerRadius: CGFloat = 14
    @ViewBuilder var content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                shape.fill(tint ?? AppTheme.elevated)
            )
            .overlay(
                shape.strokeBorder(
                    tint != nil ? tint!.opacity(0.45) : AppTheme.cardStroke.opacity(0.85),
                    lineWidth: 1
                )
            )
    }
}

/// Sliding segmented switcher for Settings views.
/// Uses a lightweight capsule track instead of live Liquid Glass refraction
/// so switching tabs and scrolling Settings incur zero off-screen blur passes.
struct SettingsGlassSegmentedControl<Value: Hashable & Identifiable>: View {
    @Binding var selection: Value
    var options: [Value]
    var label: (Value) -> String

    @Namespace private var activeNamespace
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let isSelected = option == selection
                Button {
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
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
                                            .strokeBorder(
                                                colorScheme == .dark
                                                    ? Color.white.opacity(0.14)
                                                    : AppTheme.cardStroke.opacity(0.9),
                                                lineWidth: 0.75
                                            )
                                    )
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
                .strokeBorder(AppTheme.cardStroke.opacity(0.65), lineWidth: 0.75)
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

    @Environment(\.settingsLayoutTier) private var layoutTier

    var body: some View {
        let hPad: CGFloat = layoutTier.isCompact ? 14 : 16
        HStack(alignment: .center, spacing: layoutTier.isCompact ? 12 : 16) {
            SettingsLabel(title, detail: detail)
            Spacer(minLength: 10)
            trailing
        }
        .padding(.horizontal, hPad)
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

/// Lightweight capsule pill button for Settings & inline action bars.
/// Avoids attaching per-button live Liquid Glass backdrop passes inside scrolling
/// views while preserving crisp contrast and responsive hover/press states.
struct SettingsPillButtonStyle: ButtonStyle {
    var prominent = false
    var destructive = false

    func makeBody(configuration: Configuration) -> some View {
        SettingsPillButtonBody(
            configuration: configuration,
            prominent: prominent,
            destructive: destructive
        )
    }
}

private struct SettingsPillButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let prominent: Bool
    let destructive: Bool

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    var body: some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, 13)
            .padding(.vertical, 6)
            .background(Capsule().fill(fillColor))
            .overlay(
                Capsule().strokeBorder(strokeColor, lineWidth: (prominent || destructive) ? 0 : 0.75)
            )
            .contentShape(Capsule())
            .opacity(!isEnabled ? 0.45 : configuration.isPressed ? 0.82 : 1)
            .onHover { isHovered = $0 }
    }

    private var fillColor: Color {
        if destructive {
            return isHovered ? Color.red.opacity(0.92) : Color.red
        }
        if prominent {
            return isHovered ? AppTheme.accent.opacity(0.92) : AppTheme.accent
        }
        if configuration.isPressed {
            return AppTheme.railSelection
        }
        return isHovered ? AppTheme.sidebarRowHighlight : AppTheme.railSelection.opacity(0.65)
    }

    private var strokeColor: Color {
        (prominent || destructive) ? .clear : AppTheme.cardStroke.opacity(isHovered ? 1.0 : 0.85)
    }

    private var foregroundColor: Color {
        if destructive { return Color.white }
        if prominent { return AppTheme.accentForeground }
        return Color.primary
    }
}

extension ButtonStyle where Self == SettingsPillButtonStyle {
    static var settingsPill: SettingsPillButtonStyle { SettingsPillButtonStyle() }
    static var settingsPillProminent: SettingsPillButtonStyle { SettingsPillButtonStyle(prominent: true) }
    static var settingsPillDestructive: SettingsPillButtonStyle { SettingsPillButtonStyle(destructive: true) }
}

/// Lightweight, non-glass icon button for high-density scrolling list rows.
/// Avoids creating dozens of live Liquid Glass backdrop layers inside a `ScrollView`.
struct SettingsRowIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SettingsRowIconButtonBody(configuration: configuration)
    }
}

private struct SettingsRowIconButtonBody: View {
    let configuration: ButtonStyleConfiguration
    @State private var isHovered = false

    var body: some View {
        configuration.label
            .foregroundStyle(isHovered ? Color.primary : Color.secondary)
            .frame(width: 26, height: 26)
            .background(
                Circle().fill(
                    configuration.isPressed
                        ? Color.primary.opacity(0.14)
                        : (isHovered ? Color.primary.opacity(0.08) : Color.clear)
                )
            )
            .contentShape(Circle())
            .onHover { isHovered = $0 }
    }
}

/// Lightweight, non-glass pill button for actions repeated on every row inside a scrolling list.
struct SettingsRowPillButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SettingsRowPillButtonBody(configuration: configuration)
    }
}

private struct SettingsRowPillButtonBody: View {
    let configuration: ButtonStyleConfiguration
    @State private var isHovered = false

    var body: some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 4.5)
            .background(
                Capsule().fill(
                    configuration.isPressed
                        ? Color.primary.opacity(0.12)
                        : (isHovered ? Color.primary.opacity(0.08) : AppTheme.background.opacity(0.85))
                )
            )
            .overlay(
                Capsule().stroke(AppTheme.cardStroke.opacity(0.8), lineWidth: 0.75)
            )
            .contentShape(Capsule())
            .onHover { isHovered = $0 }
    }
}

extension ButtonStyle where Self == SettingsRowIconButtonStyle {
    static var settingsRowIcon: SettingsRowIconButtonStyle { SettingsRowIconButtonStyle() }
}

extension ButtonStyle where Self == SettingsRowPillButtonStyle {
    static var settingsRowPill: SettingsRowPillButtonStyle { SettingsRowPillButtonStyle() }
}

/// Lightweight capsule dropdown: plain text for the current value
/// with a down chevron on the right. Opens a menu of the options.
struct Dropdown<Value: Hashable>: View {
    struct Option {
        var label: String
        var value: Value
    }

    @Binding var selection: Value
    var options: [Option]
    @State private var isHovered = false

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
            .background(
                Capsule().fill(isHovered ? AppTheme.sidebarRowHighlight : AppTheme.railSelection.opacity(0.55))
            )
            .overlay(
                Capsule().strokeBorder(AppTheme.cardStroke.opacity(isHovered ? 1.0 : 0.78), lineWidth: 0.75)
            )
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { isHovered = $0 }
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
