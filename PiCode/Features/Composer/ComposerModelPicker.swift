//
//  ComposerModelPicker.swift
//  PiCode
//
//  The composer's model control: a macOS 27 Liquid Glass drill-down popover for
//  Harness, Provider, and Model, paired with a native stepped reasoning slider.
//
//  Harness is not a per-chat setting: each runtime is its own process with its
//  own session store, so switching harness cannot carry the current conversation
//  across. Choosing another harness therefore starts a new chat on it, and the
//  current chat stays where it is.
//

import SwiftUI

struct ComposerModelPicker: View {
    @Bindable var controller: PiSessionController
    @Bindable var state: AppState
    var onDismiss: () -> Void

    @State private var level: ComposerModelPickerLevel = .root
    @State private var outgoingLevel: ComposerModelPickerLevel?
    @State private var slideDirection: CGFloat = 1
    @State private var slideProgress: CGFloat = 1
    @State private var animationGeneration = 0
    /// The provider chosen on the provider level; scopes the model list.
    @State private var providerFilter: String?
    @State private var query = ""
    @State private var isHoveringBack = false
    @State private var isHoveringAllFilter = false
    @State private var cachedProviders: [String] = []
    @State private var cachedModelCountsByProvider: [String: Int] = [:]
    @State private var cachedFilteredModels: [PiModel] = []
    @State private var cachedModelGroups: [(provider: String, models: [PiModel])] = []
    @FocusState private var isSearchFocused: Bool

    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        ZStack(alignment: .top) {
            if let outgoingLevel {
                content(for: outgoingLevel)
                    .offset(x: -slideDirection * ComposerModelPickerLayout.width * slideProgress)
                    .opacity(1 - Double(slideProgress) * 0.72)
                    .allowsHitTesting(false)
            }

            content(for: level)
                .offset(x: slideDirection * ComposerModelPickerLayout.width * (1 - slideProgress))
                .opacity(0.28 + Double(slideProgress) * 0.72)
        }
        .frame(width: ComposerModelPickerLayout.width,
               height: fittedHeight,
               alignment: .top)
        .clipped()
        .allowsHitTesting(outgoingLevel == nil)
        .animation(.spring(response: 0.28, dampingFraction: 0.90), value: fittedHeight)
        .task {
            rebuildModelIndex()
            await controller.refreshModels()
            rebuildModelIndex()
        }
        .onChange(of: controller.availableModels) { _, _ in
            rebuildModelIndex()
        }
        .onChange(of: providerFilter) { _, _ in
            rebuildFilteredModels()
        }
        .onChange(of: query) { _, _ in
            rebuildFilteredModels()
        }
        .onChange(of: level) { _, newLevel in
            isHoveringBack = false
            isHoveringAllFilter = false
            // The field is inserted in this same update; focus on the next one.
            Task { @MainActor in isSearchFocused = newLevel == .model }
        }
    }

    // MARK: - Content

    @ViewBuilder
    private func content(for level: ComposerModelPickerLevel) -> some View {
        switch level {
        case .root:
            rootList
        case .harness:
            submenu(title: L10n.string("Harness")) {
                harnessList
            }
        case .provider:
            submenu(
                title: L10n.string("Provider"),
                trailing: providers.isEmpty ? nil : AnyView(countBadge(providers.count))
            ) {
                providerList
            }
        case .model:
            submenu(
                title: providerFilter?.pickerCapitalized ?? L10n.string("Model"),
                trailing: modelHeaderTrailing
            ) {
                modelList
            }
        }
    }

    private func submenu<Body: View>(
        title: String,
        trailing: AnyView? = nil,
        @ViewBuilder body: () -> Body
    ) -> some View {
        VStack(spacing: 0) {
            submenuHeader(title: title, trailing: trailing)
            Rectangle()
                .fill(AppTheme.popoverDivider)
                .frame(height: 0.5)
            body()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private var rootList: some View {
        VStack(alignment: .leading, spacing: 10) {
            selectionCard
            ComposerReasoningSlider(
                levels: controller.thinkingLevels,
                selectedLevel: controller.thinkingLevel,
                onSelect: { level in
                    Task { await controller.setThinkingLevel(level) }
                }
            )
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var selectionCard: some View {
        let showHarness = state.harnesses.usableHarnesses.count > 1

        return VStack(alignment: .leading, spacing: 0) {
            if showHarness {
                pickerRow(
                    id: "root-harness",
                    title: "Harness",
                    value: controller.harness.displayName,
                    systemImage: "package",
                    accentIcon: false
                ) {
                    navigate(to: .harness)
                }

                insetCardDivider
            }

            pickerRow(
                id: "root-provider",
                title: "Provider",
                value: currentProvider?.pickerCapitalized ?? L10n.string("Any"),
                systemImage: "building",
                accentIcon: false
            ) {
                providerFilter = nil
                navigate(to: .provider)
            }

            insetCardDivider

            pickerRow(
                id: "root-model",
                title: "Model",
                value: controller.model?.displayName ?? L10n.string("Default"),
                systemImage: "cpu",
                accentIcon: true
            ) {
                providerFilter = currentProvider
                navigate(to: .model)
            }
        }
        .padding(4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(AppTheme.popoverCardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(AppTheme.popoverCardStroke, lineWidth: 0.5)
        )
    }

    private var insetCardDivider: some View {
        Rectangle()
            .fill(AppTheme.popoverDivider)
            .frame(height: 0.5)
            .padding(.leading, 44)
            .padding(.trailing, 8)
    }

    private var harnessList: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(state.harnesses.usableHarnesses) { descriptor in
                        let isCurrent = descriptor.id == controller.harness.id
                        selectionRow(
                            id: "harness-\(descriptor.id)",
                            title: descriptor.displayName,
                            subtitle: isCurrent
                                ? L10n.string("Current chat")
                                : L10n.string("Start a new chat on \(descriptor.displayName)"),
                            isSelected: isCurrent
                        ) {
                            selectHarness(descriptor)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])

            footnote("A harness is fixed for a chat. Choosing another starts a new chat on it; this conversation stays on \(controller.harness.displayName).")
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
                .padding(.top, 4)
        }
    }

    private var providerList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                if providers.isEmpty {
                    if let error = controller.modelCatalogError {
                        note("\(controller.harness.displayName) could not load its models: \(error)")
                    } else {
                        note("\(controller.harness.displayName) did not return any providers. Configure one in Settings → Providers, then reopen this menu.")
                    }
                } else {
                    ForEach(providers, id: \.self) { provider in
                        let modelCount = modelCount(forProvider: provider)
                        selectionRow(
                            id: "provider-\(provider)",
                            title: provider.pickerCapitalized,
                            subtitle: nil,
                            isSelected: provider == currentProvider,
                            trailing: AnyView(
                                HStack(spacing: 6) {
                                    if modelCount > 0 {
                                        Text(verbatim: "\(modelCount)")
                                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Capsule().fill(AppTheme.popoverControlFill))
                                    }
                                    HugeIcon(name: "arrow-right-01", size: 10)
                                        .foregroundStyle(.tertiary)
                                }
                            )
                        ) {
                            providerFilter = provider
                            navigate(to: .model)
                            Task {
                                if await state.refreshProviderModelsIfStale(provider) {
                                    await controller.refreshModels()
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
    }

    private var modelList: some View {
        VStack(spacing: 0) {
            searchCapsule
                .padding(.horizontal, 12)
                .padding(.top, 9)
                .padding(.bottom, 8)

            Rectangle()
                .fill(AppTheme.popoverDivider)
                .frame(height: 0.5)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if filteredModels.isEmpty {
                        let unavailableTitle: LocalizedStringKey = query.isEmpty ? "No models available" : "No matching models"
                        ContentUnavailableView(
                            unavailableTitle,
                            systemImage: "magnifyingglass",
                            description: Text(verbatim: emptyDescription)
                        )
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 20)
                    } else {
                        let showSectionHeaders = modelGroups.count > 1
                        ForEach(modelGroups, id: \.provider) { group in
                            if showSectionHeaders {
                                Text(verbatim: group.provider.pickerCapitalized)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 10)
                                    .padding(.top, group.provider == modelGroups.first?.provider ? 4 : 10)
                                    .padding(.bottom, 3)
                            }

                            ForEach(group.models) { model in
                                selectionRow(
                                    id: "model-\(model.qualifiedID)",
                                    title: model.displayName,
                                    subtitle: model.displayName == model.id ? nil : model.id,
                                    subtitleMonospaced: true,
                                    isSelected: isSelected(model),
                                    trailing: modelBadges(model, isSelected: isSelected(model))
                                ) {
                                    selectModel(model)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        }
    }

    private var searchCapsule: some View {
        HStack(spacing: 7) {
            HugeIcon(name: "search-01", size: 13)
                .foregroundStyle(isSearchFocused ? AppTheme.accent : .secondary)

            TextField("Search models", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .focused($isSearchFocused)
                .onSubmit {
                    if let first = filteredModels.first {
                        selectModel(first)
                    }
                }

            if !query.isEmpty {
                Button { query = "" } label: {
                    HugeIcon(name: "cancel-circle", size: 13)
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            Capsule(style: .continuous)
                .fill(AppTheme.popoverControlFill)
        )
        .overlay(
            Capsule(style: .continuous)
                .stroke(
                    isSearchFocused ? AppTheme.accent.opacity(0.55) : AppTheme.popoverCardStroke,
                    lineWidth: isSearchFocused ? 1 : 0.5
                )
        )
        .animation(.easeOut(duration: 0.14), value: isSearchFocused)
    }

    // MARK: - Submenu Header & Rows

    private func submenuHeader(title: String, trailing: AnyView? = nil) -> some View {
        HStack(spacing: 9) {
            Button { goBack() } label: {
                HugeIcon(name: "arrow-left-01", size: 11)
                    .fontWeight(.semibold)
                    .foregroundStyle(isHoveringBack ? .primary : .secondary)
                    .frame(width: 26, height: 26)
                    .background(
                        Circle()
                            .fill(isHoveringBack ? AppTheme.popoverRowHover : AppTheme.popoverControlFill)
                    )
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .help("Back")
            .accessibilityLabel("Back")
            .onHover { isHoveringBack = $0 }
            .animation(.easeOut(duration: 0.12), value: isHoveringBack)

            Text(verbatim: title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)

            Spacer(minLength: 6)

            if let trailing {
                trailing
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 11)
        .padding(.bottom, 9)
    }

    private var modelHeaderTrailing: AnyView? {
        if providerFilter != nil, providers.count > 1 {
            return AnyView(
                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        providerFilter = nil
                    }
                } label: {
                    Text("All")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(isHoveringAllFilter ? .primary : .secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(isHoveringAllFilter ? AppTheme.popoverRowHover : AppTheme.popoverControlFill)
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .onHover { isHoveringAllFilter = $0 }
                .pointerStyle(.link)
                .animation(.easeOut(duration: 0.12), value: isHoveringAllFilter)
            )
        }
        if !filteredModels.isEmpty {
            return AnyView(countBadge(filteredModels.count))
        }
        return nil
    }

    private func countBadge(_ count: Int) -> some View {
        Text(verbatim: "\(count)")
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(Capsule(style: .continuous).fill(AppTheme.popoverControlFill))
    }

    private func pickerRow(
        id: String,
        title: LocalizedStringKey,
        value: String,
        systemImage: String,
        accentIcon: Bool,
        action: @escaping () -> Void
    ) -> some View {
        ComposerModelPickerRootRow(
            title: title,
            value: value,
            systemImage: systemImage,
            accentIcon: accentIcon,
            action: action
        )
    }

    private func selectionRow(
        id: String,
        title: String,
        subtitle: String?,
        subtitleMonospaced: Bool = false,
        isSelected: Bool,
        trailing: AnyView? = nil,
        action: @escaping () -> Void
    ) -> some View {
        ComposerModelPickerSelectionRow(
            title: title,
            subtitle: subtitle,
            subtitleMonospaced: subtitleMonospaced,
            isSelected: isSelected,
            trailing: trailing,
            action: action
        )
    }

    private func modelBadges(_ model: PiModel, isSelected: Bool) -> AnyView {
        AnyView(
            HStack(spacing: 5) {
                if let contextWindow = model.contextWindow, contextWindow > 0 {
                    Text(verbatim: ContextBudgetSnapshot.formatCompactTokens(contextWindow))
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(isSelected ? AppTheme.accent : .secondary)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 2)
                        .background(
                            Capsule(style: .continuous)
                                .fill(isSelected ? AppTheme.accent.opacity(0.14) : AppTheme.popoverControlFill)
                        )
                }
                if model.reasoning {
                    HugeIcon(name: "bulb", size: 12)
                        .foregroundStyle(isSelected ? .secondary : .tertiary)
                }
                if model.supportsImages {
                    HugeIcon(name: "image-01", size: 12)
                        .foregroundStyle(isSelected ? .secondary : .tertiary)
                }
            }
            .fixedSize()
        )
    }

    private func footnote(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(AppTheme.popoverCardFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(AppTheme.popoverCardStroke, lineWidth: 0.5)
            )
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Actions

    private func navigate(to destination: ComposerModelPickerLevel, goingBack: Bool = false) {
        guard destination != level, outgoingLevel == nil else { return }

        animationGeneration += 1
        let generation = animationGeneration
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            outgoingLevel = level
            slideDirection = goingBack ? -1 : 1
            slideProgress = 0
            level = destination
        }

        Task { @MainActor in
            // Give SwiftUI one frame to commit both panels at their starting
            // offsets before driving them across the clipped viewport.
            try? await Task.sleep(for: .milliseconds(16))
            withAnimation(.spring(response: 0.26, dampingFraction: 0.90)) {
                slideProgress = 1
            }
            try? await Task.sleep(for: .milliseconds(280))
            guard generation == animationGeneration else { return }
            outgoingLevel = nil
        }
    }

    private func goBack() {
        let destination: ComposerModelPickerLevel
        switch level {
        case .root:
            return
        case .model where providerFilter != nil:
            destination = .provider
        default:
            destination = .root
        }
        query = ""
        navigate(to: destination, goingBack: true)
    }

    private func selectHarness(_ descriptor: HarnessDescriptor) {
        if descriptor.id == controller.harness.id {
            navigate(to: .root, goingBack: true)
            return
        }
        let projectPath = controller.projectPath
        onDismiss()
        Task { await state.startNewSession(projectPath: projectPath, harnessOverride: descriptor) }
    }

    private func selectModel(_ model: PiModel) {
        Task { await controller.setModel(model) }
        providerFilter = model.provider
        navigate(to: .root, goingBack: true)
        query = ""
    }

    // MARK: - Derived (cached)

    private var currentProvider: String? { controller.model?.provider }

    private var providers: [String] { cachedProviders }

    private func modelCount(forProvider provider: String) -> Int {
        cachedModelCountsByProvider[provider] ?? 0
    }

    private var filteredModels: [PiModel] { cachedFilteredModels }

    private var modelGroups: [(provider: String, models: [PiModel])] { cachedModelGroups }

    private func rebuildModelIndex() {
        var counts: [String: Int] = [:]
        for model in controller.availableModels {
            counts[model.provider, default: 0] += 1
        }
        cachedModelCountsByProvider = counts
        cachedProviders = counts.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        rebuildFilteredModels()
    }

    private func rebuildFilteredModels() {
        let scoped = providerFilter.map { provider in
            controller.availableModels.filter { $0.provider == provider }
        } ?? controller.availableModels
        let words = query.split(whereSeparator: \.isWhitespace)
        let sorted = scoped.sorted {
            if $0.provider != $1.provider {
                return $0.provider.localizedCaseInsensitiveCompare($1.provider) == .orderedAscending
            }
            return $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }
        let filtered: [PiModel]
        if words.isEmpty {
            filtered = sorted
        } else {
            filtered = sorted.filter { model in
                let haystack = "\(model.qualifiedID) \(model.displayName)"
                return words.allSatisfy { haystack.localizedCaseInsensitiveContains($0) }
            }
        }
        cachedFilteredModels = filtered
        let grouped = Dictionary(grouping: filtered, by: \.provider)
        cachedModelGroups = grouped.keys
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            .map { (provider: $0, models: grouped[$0] ?? []) }
    }

    private var fittedHeight: CGFloat {
        ComposerModelPickerLayout.height(
            for: level,
            harnessCount: state.harnesses.usableHarnesses.count,
            providerCount: providers.count,
            reasoningCount: controller.thinkingLevels.count,
            modelCount: filteredModels.count,
            modelGroupCount: modelGroups.count
        )
    }

    private var emptyDescription: String {
        if query.isEmpty {
            return L10n.string("\(controller.harness.displayName) did not return any compatible models.")
        }
        return L10n.string("Try a provider, model name, or qualified model ID.")
    }

    private func isSelected(_ model: PiModel) -> Bool {
        controller.model?.qualifiedID == model.qualifiedID
    }
}

private struct ComposerModelPickerRootRow: View {
    var title: LocalizedStringKey
    var value: String
    var systemImage: String
    var accentIcon: Bool
    var action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                HugeIcon(name: systemImage, size: 13)
                    .foregroundStyle(accentIcon ? AnyShapeStyle(AppTheme.accent) : AnyShapeStyle(.secondary))
                    .frame(width: 26, height: 26)
                    .background(
                        Circle()
                            .fill(accentIcon ? AppTheme.accent.opacity(0.14) : AppTheme.popoverControlFill)
                    )

                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: true, vertical: false)

                Spacer(minLength: 8)

                Text(verbatim: value)
                    .font(.system(size: 12.5))
                    .foregroundStyle(isHovered ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                HugeIcon(name: "arrow-right-01", size: 10)
                    .foregroundStyle(isHovered ? .secondary : .tertiary)
                    .fixedSize()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isHovered ? AppTheme.popoverRowHover : .clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .pointerStyle(.link)
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

private struct ComposerModelPickerSelectionRow: View {
    var title: String
    var subtitle: String?
    var subtitleMonospaced: Bool = false
    var isSelected: Bool
    var trailing: AnyView? = nil
    var action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(AppTheme.accent)
                    .opacity(isSelected ? 1 : 0)
                    .accessibilityHidden(!isSelected)
                    .frame(width: 14)

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(verbatim: title)
                        .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if let subtitle {
                        Text(verbatim: subtitle)
                            .font(subtitleMonospaced
                                  ? .system(size: 11, design: .monospaced)
                                  : .system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                Spacer(minLength: 6)

                if let trailing {
                    trailing
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, subtitle == nil ? 7.5 : 7)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        isSelected
                            ? AppTheme.accent.opacity(isHovered ? 0.16 : 0.11)
                            : (isHovered ? AppTheme.popoverRowHover : .clear)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .pointerStyle(.link)
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}
