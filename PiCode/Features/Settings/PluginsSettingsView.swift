//
//  PluginsSettingsView.swift
//  PiCode
//
//  Unified Settings panel for both `pi-rs` Native Rust Plugins (`pi plugin ...`)
//  and JS Packages (`pi install/remove/update` + npm `pi-package` gallery).
//

import Observation
import SwiftUI

@Observable
@MainActor
final class NativePluginsModel {
    private(set) var globalPlugins: [PiPluginService.InstalledPlugin] = []
    private(set) var projectPlugins: [PiPluginService.InstalledPlugin] = []
    private(set) var isLoading = false
    private(set) var isSyncing = false
    private(set) var busyPluginIDs: Set<String> = []
    var needsSessionReload = false
    var statusMessage: String?
    var lastError: String?

    func isBusy(_ plugin: PiPluginService.InstalledPlugin) -> Bool {
        busyPluginIDs.contains(plugin.id)
    }

    func reload(projectPath: String?, installation: PiInstallation?) async {
        guard let installation else {
            globalPlugins = []
            projectPlugins = []
            return
        }
        isLoading = true
        lastError = nil
        defer { isLoading = false }

        let shouldLoadProject: Bool
        if let projectPath {
            shouldLoadProject = await Task.detached(priority: .userInitiated) {
                ProjectTrustService().effectiveTrust(cwd: projectPath)
            }.value
        } else {
            shouldLoadProject = false
        }

        async let globalResult: Result<[PiPluginService.InstalledPlugin], Error> = {
            do {
                return .success(try await PiPluginService.list(
                    scope: .global,
                    projectPath: projectPath,
                    installation: installation
                ))
            } catch {
                return .failure(error)
            }
        }()

        async let projectResult: [PiPluginService.InstalledPlugin] = {
            guard shouldLoadProject, let projectPath else { return [] }
            do {
                return try await PiPluginService.list(
                    scope: .project,
                    projectPath: projectPath,
                    installation: installation
                )
            } catch {
                // Project plugin listing may fail if untrusted or no lockfile; keep global list visible.
                return []
            }
        }()

        switch await globalResult {
        case .success(let plugins):
            globalPlugins = plugins
        case .failure(let error):
            lastError = error.localizedDescription
        }
        projectPlugins = await projectResult
    }

    func install(
        source: String,
        version: String?,
        scope: PiPluginService.Scope,
        projectPath: String?,
        installation: PiInstallation?
    ) async -> Bool {
        guard let installation else {
            lastError = PiPluginService.PluginError.piMissing.localizedDescription
            return false
        }
        lastError = nil
        statusMessage = nil
        do {
            let output = try await PiPluginService.install(
                source: source,
                version: version,
                scope: scope,
                projectPath: projectPath,
                installation: installation
            )
            needsSessionReload = true
            statusMessage = output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? L10n.string("Installed native plugin \(source).")
                : output.trimmingCharacters(in: .whitespacesAndNewlines)
            await reload(projectPath: projectPath, installation: installation)
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    func remove(
        _ plugin: PiPluginService.InstalledPlugin,
        projectPath: String?,
        installation: PiInstallation?
    ) async {
        guard let installation else {
            lastError = PiPluginService.PluginError.piMissing.localizedDescription
            return
        }
        busyPluginIDs.insert(plugin.id)
        lastError = nil
        statusMessage = nil
        defer { busyPluginIDs.remove(plugin.id) }

        do {
            _ = try await PiPluginService.remove(
                id: plugin.pluginID,
                scope: plugin.scope,
                projectPath: projectPath,
                installation: installation
            )
            needsSessionReload = true
            statusMessage = L10n.string("Removed native plugin “\(plugin.pluginID)”.")
            await reload(projectPath: projectPath, installation: installation)
        } catch {
            lastError = error.localizedDescription
        }
    }

    func sync(
        scope: PiPluginService.Scope,
        projectPath: String?,
        installation: PiInstallation?
    ) async {
        guard let installation else {
            lastError = PiPluginService.PluginError.piMissing.localizedDescription
            return
        }
        isSyncing = true
        lastError = nil
        statusMessage = nil
        defer { isSyncing = false }

        do {
            let output = try await PiPluginService.sync(
                scope: scope,
                projectPath: projectPath,
                installation: installation
            )
            needsSessionReload = true
            statusMessage = output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? L10n.string("Synchronized native plugins.")
                : output.trimmingCharacters(in: .whitespacesAndNewlines)
            await reload(projectPath: projectPath, installation: installation)
        } catch {
            lastError = error.localizedDescription
        }
    }
}

struct PluginsSettingsView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case native
        case packages

        var id: String { rawValue }

        var label: String {
            switch self {
            case .native: return L10n.string("Native Plugins")
            case .packages: return L10n.string("JS Packages")
            }
        }
    }

    @Bindable var state: AppState
    @Environment(\.locale) private var locale

    @State private var mode: Mode = .packages
    @State private var nativeModel = NativePluginsModel()
    @State private var packagesModel = PackagesModel()

    @State private var isInstallingNative = false
    @State private var pendingNativeRemoval: PiPluginService.InstalledPlugin?
    @State private var isInstallingCustomPackage = false
    @State private var pendingGalleryInstall: PiPackageService.GalleryPackage?
    @State private var pendingPackageRemoval: PiPackageService.InstalledPackage?

    var body: some View {
        let _ = locale

        SettingsPage {
            SettingsGlassSegmentedControl(
                selection: $mode,
                options: Mode.allCases,
                label: { $0.label }
            )

            if nativeModel.needsSessionReload {
                reloadBanner
            }

            switch mode {
            case .native:
                nativePluginsContent
            case .packages:
                jsPackagesContent
            }
        }
        .task {
            packagesModel.reloadInstalled(projectPath: state.selectedProjectPath)
            async let nativeLoad: Void = nativeModel.reload(
                projectPath: state.selectedProjectPath,
                installation: state.installation
            )
            async let galleryLoad: Void = packagesModel.performSearch()
            _ = await (nativeLoad, galleryLoad)
        }
        .onChange(of: state.selectedProjectPath) { _, path in
            packagesModel.reloadInstalled(projectPath: path)
            Task {
                await nativeModel.reload(projectPath: path, installation: state.installation)
            }
        }
        .onChange(of: packagesModel.query) { _, _ in
            packagesModel.scheduleSearch()
        }
        .sheet(isPresented: $isInstallingNative) {
            InstallNativePluginSheet(projectPath: state.selectedProjectPath) { source, version, scope in
                await nativeModel.install(
                    source: source,
                    version: version,
                    scope: scope,
                    projectPath: state.selectedProjectPath,
                    installation: state.installation
                )
            }
        }
        .sheet(item: $pendingGalleryInstall) { pkg in
            SettingsInstallPackageSheet(
                model: packagesModel,
                installation: state.installation,
                projectPath: state.selectedProjectPath,
                package: pkg
            ) {
                nativeModel.needsSessionReload = true
            }
        }
        .sheet(isPresented: $isInstallingCustomPackage) {
            SettingsInstallPackageSheet(
                model: packagesModel,
                installation: state.installation,
                projectPath: state.selectedProjectPath,
                package: nil
            ) {
                nativeModel.needsSessionReload = true
            }
        }
        .confirmationDialog(
            "Remove this native plugin?",
            isPresented: Binding(
                get: { pendingNativeRemoval != nil },
                set: { if !$0 { pendingNativeRemoval = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let plugin = pendingNativeRemoval {
                Button("Remove", role: .destructive) {
                    pendingNativeRemoval = nil
                    Task {
                        await nativeModel.remove(
                            plugin,
                            projectPath: state.selectedProjectPath,
                            installation: state.installation
                        )
                    }
                }
            }
            Button("Cancel", role: .cancel) { pendingNativeRemoval = nil }
        } message: {
            if let plugin = pendingNativeRemoval {
                Text("PiCode asks Pi to remove native plugin “\(plugin.pluginID)” from \(plugin.scope.label).")
            }
        }
        .confirmationDialog(
            "Remove this package?",
            isPresented: Binding(
                get: { pendingPackageRemoval != nil },
                set: { if !$0 { pendingPackageRemoval = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let package = pendingPackageRemoval {
                Button("Remove", role: .destructive) {
                    pendingPackageRemoval = nil
                    Task {
                        await packagesModel.remove(
                            package,
                            projectPath: state.selectedProjectPath,
                            installation: state.installation
                        )
                        nativeModel.needsSessionReload = true
                    }
                }
            }
            Button("Cancel", role: .cancel) { pendingPackageRemoval = nil }
        } message: {
            if let package = pendingPackageRemoval {
                Text("PiCode asks Pi to remove `\(package.source)` from \(package.scope.detail). Pi and the terminal lose it too.")
            }
        }
    }

    // MARK: - Reload banner

    private var reloadBanner: some View {
        SettingsReloadBanner(
            message: "Plugin changes apply to new sessions. Restart running sessions to reload them."
        ) {
            state.restartSessionsForConfigurationChange()
            nativeModel.needsSessionReload = false
        }
    }

    // MARK: - Native Plugins

    @ViewBuilder
    private var nativePluginsContent: some View {
        SettingsSection(
            "Native Rust Plugins",
            caption: "Managed by `pi plugin` with integrity verification and lockfiles."
        ) {
            SettingsBlock {
                PiGlassMorphContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        Button("Refresh") {
                            Task {
                                await nativeModel.reload(
                                    projectPath: state.selectedProjectPath,
                                    installation: state.installation
                                )
                            }
                        }
                        .buttonStyle(.settingsPill)
                        .disabled(nativeModel.isLoading)

                        Button(nativeModel.isSyncing ? "Syncing…" : "Sync") {
                            Task {
                                await nativeModel.sync(
                                    scope: .global,
                                    projectPath: state.selectedProjectPath,
                                    installation: state.installation
                                )
                            }
                        }
                        .buttonStyle(.settingsPill)
                        .disabled(nativeModel.isSyncing)

                        Spacer(minLength: 8)

                        Button("Install Plugin…") {
                            isInstallingNative = true
                        }
                        .buttonStyle(.settingsPillProminent)
                    }
                }
            }

            if nativeModel.isLoading {
                SettingsRow("Loading native plugins…") {
                    ProgressView().controlSize(.small)
                }
            } else if nativeModel.globalPlugins.isEmpty && nativeModel.projectPlugins.isEmpty {
                SettingsRow(
                    "No native plugins installed",
                    detail: "Install a native plugin from github:owner/repo@tag, registry:id@version, HTTP URL, or local bundle."
                )
            } else {
                ForEach(nativeModel.globalPlugins + nativeModel.projectPlugins) { plugin in
                    SettingsRow(
                        verbatim: "\(plugin.pluginID) \(plugin.version)",
                        verbatimDetail: "\(plugin.scope.label) · \(plugin.kind) · \(plugin.source)"
                    ) {
                        if nativeModel.isBusy(plugin) {
                            ProgressView().controlSize(.small)
                        } else {
                            Button("Remove") {
                                pendingNativeRemoval = plugin
                            }
                            .buttonStyle(.settingsPill)
                        }
                    }
                }
            }
        }

        if let status = nativeModel.statusMessage {
            Label(verbatim: status, huge: "checkmark-circle-01")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let error = nativeModel.lastError {
            Label(verbatim: error, huge: "alert-01")
                .font(.caption)
                .foregroundStyle(.orange)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - JS Packages

    @ViewBuilder
    private var jsPackagesContent: some View {
        if state.installation?.installSource == .localBinary {
            SettingsGlassBar(tint: .orange.opacity(0.16)) {
                HStack(alignment: .top, spacing: 10) {
                    HugeIcon(name: "information-circle")
                        .foregroundStyle(.orange)
                    Text("Your current `pi` binary is a standalone native install. Skills and prompt templates in JS packages load normally, while executable JS/TS extensions require Node-hosted `@pi-rs/cli`.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }

        SettingsSection(
            "Installed Packages",
            caption: "Packages listed in ~/.pi/agent/settings.json and the project's .pi/settings.json."
        ) {
            SettingsBlock {
                PiGlassMorphContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        Button("Refresh") {
                            packagesModel.reloadInstalled(projectPath: state.selectedProjectPath)
                        }
                        .buttonStyle(.settingsPill)

                        Button(packagesModel.isUpdatingAll ? "Updating…" : "Update All") {
                            Task {
                                await packagesModel.updateAll(
                                    projectPath: state.selectedProjectPath,
                                    installation: state.installation
                                )
                                nativeModel.needsSessionReload = true
                            }
                        }
                        .buttonStyle(.settingsPill)
                        .disabled(packagesModel.installed.isEmpty || packagesModel.isUpdatingAll)

                        Spacer(minLength: 8)

                        Button("Install from Source…") {
                            isInstallingCustomPackage = true
                        }
                        .buttonStyle(.settingsPillProminent)
                    }
                }
            }

            if packagesModel.installed.isEmpty {
                SettingsRow(
                    "Nothing installed yet",
                    detail: "Install a package from the gallery below or from an npm, git, or local source."
                )
            } else {
                ForEach(packagesModel.installed) { pkg in
                    SettingsRow(
                        verbatim: pkg.source,
                        verbatimDetail: "\(pkg.scope.label) · \(pkg.kindLabel)"
                    ) {
                        if packagesModel.isBusy(pkg.source) {
                            ProgressView().controlSize(.small)
                        } else {
                            HStack(spacing: 6) {
                                Button("Update") {
                                    Task {
                                        await packagesModel.update(
                                            pkg,
                                            projectPath: state.selectedProjectPath,
                                            installation: state.installation
                                        )
                                        nativeModel.needsSessionReload = true
                                    }
                                }
                                .buttonStyle(.settingsPill)

                                Button("Remove") {
                                    pendingPackageRemoval = pkg
                                }
                                .buttonStyle(.settingsPill)
                            }
                        }
                    }
                }
            }
        }

        SettingsSection(
            "Browse npm Gallery",
            caption: "Popular packages tagged `pi-package` on the public npm registry."
        ) {
            SettingsBlock {
                HStack(spacing: 8) {
                    HugeIcon(name: "search-01", size: 13)
                        .foregroundStyle(.secondary)
                    TextField("Search pi packages", text: $packagesModel.query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                    if packagesModel.isSearching {
                        ProgressView().controlSize(.small)
                    } else if !packagesModel.query.isEmpty {
                        Button {
                            packagesModel.query = ""
                        } label: {
                            HugeIcon(name: "cancel-circle", size: 12)
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(AppTheme.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(AppTheme.cardStroke, lineWidth: 1)
                )
            }

            if packagesModel.results.isEmpty {
                SettingsRow(packagesModel.isSearching ? "Searching npm…" : "No packages found.")
            } else {
                ForEach(packagesModel.results.prefix(15)) { pkg in
                    let isInstalled = packagesModel.isInstalled(named: pkg.name)
                    let isBusy = packagesModel.isBusy(pkg.source)
                    let detailParts = [pkg.version, pkg.summary].compactMap { $0 }.filter { !$0.isEmpty }
                    SettingsRow(
                        verbatim: pkg.name,
                        verbatimDetail: detailParts.joined(separator: " · ")
                    ) {
                        if isBusy {
                            ProgressView().controlSize(.small)
                        } else if isInstalled {
                            StatusPill(text: "Installed", systemImage: "checkmark-circle-01", tint: .green)
                        } else {
                            Button("Install") {
                                pendingGalleryInstall = pkg
                            }
                            .buttonStyle(.settingsPillProminent)
                        }
                    }
                }
            }
        }

        if let status = packagesModel.statusMessage {
            Label(verbatim: status, huge: "checkmark-circle-01")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let error = packagesModel.lastError {
            Label(verbatim: error, huge: "alert-01")
                .font(.caption)
                .foregroundStyle(.orange)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Install Native Plugin Sheet

private struct InstallNativePluginSheet: View {
    var projectPath: String?
    var onInstall: (String, String?, PiPluginService.Scope) async -> Bool

    @State private var source = ""
    @State private var version = ""
    @State private var scope: PiPluginService.Scope = .global
    @State private var isInstalling = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Install Native Plugin")
                .font(.headline)

            VStack(alignment: .leading, spacing: 6) {
                Text("Plugin source")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                TextField("Source", text: $source, prompt: Text("github:owner/repo@tag, registry:id@version, URL, or /path"))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.callout, design: .monospaced))
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Version requirement (optional)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                TextField("Version", text: $version, prompt: Text("^1.0.0"))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.callout, design: .monospaced))
            }

            Picker("Install for", selection: $scope) {
                ForEach(PiPluginService.Scope.allCases) { option in
                    Text(option.label).tag(option)
                }
            }
            .pickerStyle(.segmented)

            if scope == .project && projectPath == nil {
                Text("No project is selected, so a project-scoped install has nowhere to go.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            HStack(alignment: .top, spacing: 8) {
                HugeIcon(name: "security")
                    .foregroundStyle(.orange)
                Text("Native plugins execute compiled code with your account access. Install only plugins you trust.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                if isInstalling {
                    ProgressView().controlSize(.small)
                }
                Spacer(minLength: 0)
                Button("Cancel") { dismiss() }
                    .buttonStyle(.settingsPill)
                    .disabled(isInstalling)
                Button("Install") {
                    isInstalling = true
                    Task {
                        let ok = await onInstall(
                            source,
                            version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : version,
                            scope
                        )
                        isInstalling = false
                        if ok { dismiss() }
                    }
                }
                .buttonStyle(.settingsPillProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(isInstalling || source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (scope == .project && projectPath == nil))
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}

// MARK: - Install JS Package Sheet (Settings)

private struct SettingsInstallPackageSheet: View {
    @Bindable var model: PackagesModel
    var installation: PiInstallation?
    var projectPath: String?
    var package: PiPackageService.GalleryPackage?
    var onInstalled: () -> Void

    @State private var source = ""
    @State private var scope: PiPackageService.Scope = .user
    @State private var isInstalling = false
    @Environment(\.dismiss) private var dismiss

    private var effectiveSource: String {
        package?.source ?? source.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            let title: LocalizedStringKey = package == nil
                ? "Install a Pi package"
                : "Install \(package?.name ?? "")"
            Text(title)
                .font(.headline)

            if let package {
                LabeledContent("Source", value: package.source)
                if let version = package.version {
                    LabeledContent("Version", value: version)
                }
                if !package.summary.isEmpty {
                    Text(package.summary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                TextField("Source", text: $source, prompt: Text("npm:@scope/pkg, git:github.com/user/repo, or /path/to/package"))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.callout, design: .monospaced))
            }

            Picker("Install for", selection: $scope) {
                ForEach(PiPackageService.Scope.allCases) { option in
                    Text(option.label).tag(option)
                }
            }
            .pickerStyle(.segmented)

            if scope == .project && projectPath == nil {
                Text("No project is selected, so a project-scoped install has nowhere to go.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            HStack {
                if isInstalling {
                    ProgressView().controlSize(.small)
                }
                Spacer(minLength: 0)
                Button("Cancel") { dismiss() }
                    .buttonStyle(.settingsPill)
                    .disabled(isInstalling)
                Button("Install") {
                    isInstalling = true
                    Task {
                        await model.install(
                            source: effectiveSource,
                            scope: scope,
                            projectPath: projectPath,
                            installation: installation
                        )
                        isInstalling = false
                        if model.lastError == nil {
                            onInstalled()
                            dismiss()
                        }
                    }
                }
                .buttonStyle(.settingsPillProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(isInstalling || effectiveSource.isEmpty || (scope == .project && projectPath == nil))
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear {
            if source.isEmpty, let package { source = package.source }
        }
    }
}
