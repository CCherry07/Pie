//
//  PermissionsSettingsView.swift
//  PiCode
//
//  Settings tab for Stage 7 interactive permission defaults and declarative
//  `deny` > `ask` > `allow` tool rules synchronized with `~/.pi/agent/settings.json`
//  and live `pi --mode rpc` sessions.
//

import SwiftUI

struct PermissionsSettingsView: View {
    @Bindable var state: AppState

    @State private var storedConfig = PiPermissionsService.StoredConfig()
    @State private var selectedBucket: PiPermissionRuleBucket = .allow
    @State private var newRuleDraft = ""
    @State private var statusError: String?

    private var activeController: PiSessionController? {
        state.activeController
    }

    private var activeSupportsPermissions: Bool {
        activeController?.connection.isConnected == true && activeController?.supportsPermissions == true
    }

    private var effectiveRules: PiPermissionRuleSet {
        if activeSupportsPermissions, let controller = activeController {
            return controller.permissionRules
        }
        return storedConfig.rules
    }

    var body: some View {
        SettingsPage {
            SettingsSection(
                "Permission Mode",
                caption: "Controls when Pi asks before running tools or mutating files. Stored in ~/.pi/agent/settings.json so CLI, TUI, and Pie stay in sync."
            ) {
                SettingsRow(
                    "Default mode for new sessions",
                    detail: "Used when launching Pi without an explicit --permission-mode flag."
                ) {
                    Dropdown(
                        selection: Binding(
                            get: { storedConfig.defaultMode?.rawValue ?? "" },
                            set: { updateDefaultMode($0) }
                        ),
                        options: [
                            .init(label: L10n.string("Pi's default (Bypass)"), value: "")
                        ] + PiPermissionMode.allCases.map {
                            .init(label: $0.title, value: $0.rawValue)
                        }
                    )
                }

                if let controller = activeController, controller.connection.isConnected {
                    if controller.supportsPermissions {
                        SettingsRow(
                            "Active session mode",
                            detail: "Switches the running session immediately without restarting Pi (⇧⌘A)."
                        ) {
                            Dropdown(
                                selection: Binding(
                                    get: { controller.permissionMode },
                                    set: { mode in
                                        Task { await controller.setPermissionMode(mode) }
                                    }
                                ),
                                values: PiPermissionMode.allCases,
                                label: { $0.title }
                            )
                        }
                    } else {
                        SettingsRow(
                            "Active session",
                            detail: "The connected Pi runtime does not advertise interactive RPC permissions. Rules saved below apply once you update Pi."
                        ) {
                            StatusPill(
                                text: "Legacy Pi",
                                systemImage: "information-circle",
                                tint: .secondary
                            )
                        }
                    }
                }
            }

            SettingsSection(
                "Declarative Tool Rules",
                caption: "Evaluated in strict precedence order: Deny > Ask > Allow. Examples: `Bash(cargo test:*)`, `Bash(git push:*)`, `Write(docs/*)`, `mcp__github__*`."
            ) {
                SettingsBlock {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Dropdown(
                                selection: $selectedBucket,
                                values: PiPermissionRuleBucket.allCases,
                                label: { $0.title }
                            )

                            TextField(
                                "Rule pattern, e.g. Bash(cargo test:*)",
                                text: $newRuleDraft
                            )
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.callout, design: .monospaced))
                            .onSubmit { addRule() }

                            Button("Add Rule") {
                                addRule()
                            }
                            .buttonStyle(.settingsPillProminent)
                            .disabled(newRuleDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }

                        if let statusError {
                            Label(verbatim: statusError, huge: "alert-01")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }

                ForEach(PiPermissionRuleBucket.allCases) { bucket in
                    bucketBlock(bucket)
                }
            }
        }
        .task {
            reload()
            if activeSupportsPermissions {
                await activeController?.refreshPermissionRules()
            }
        }
    }

    @ViewBuilder
    private func bucketBlock(_ bucket: PiPermissionRuleBucket) -> some View {
        let rules = effectiveRules.rules(in: bucket)
        SettingsBlock {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(verbatim: bucket.title)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(bucketTint(bucket))
                    Text(verbatim: "\(rules.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(AppTheme.sidebarRowHighlight))
                    Spacer(minLength: 8)
                    Text(verbatim: bucket.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if rules.isEmpty {
                    Text("No rules in this bucket.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(rules, id: \.self) { rule in
                            HStack(spacing: 8) {
                                Text(verbatim: rule)
                                    .font(.system(size: 12.5, design: .monospaced))
                                    .foregroundStyle(.primary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                Button {
                                    removeRule(rule, from: bucket)
                                } label: {
                                    HugeIcon(name: "delete-01")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("Remove rule")
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(AppTheme.sidebarRowHighlight.opacity(0.6))
                            )
                        }
                    }
                }
            }
        }
    }

    private func bucketTint(_ bucket: PiPermissionRuleBucket) -> Color {
        switch bucket {
        case .deny: return .red
        case .ask: return .orange
        case .allow: return .green
        }
    }

    private func reload() {
        storedConfig = PiPermissionsService.load()
    }

    private func updateDefaultMode(_ raw: String) {
        statusError = nil
        let mode = raw.isEmpty ? nil : PiPermissionMode(wireValue: raw)
        do {
            storedConfig = try PiPermissionsService.setDefaultMode(mode)
        } catch {
            statusError = error.localizedDescription
        }
    }

    private func addRule() {
        let trimmed = newRuleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        statusError = nil
        newRuleDraft = ""

        if activeSupportsPermissions, let controller = activeController {
            let bucket = selectedBucket
            Task {
                _ = await controller.addPermissionRule(trimmed, to: bucket, persist: true)
                reload()
            }
        } else {
            do {
                let result = try PiPermissionsService.addRule(trimmed, to: selectedBucket)
                storedConfig = result.config
            } catch {
                statusError = error.localizedDescription
            }
        }
    }

    private func removeRule(_ rule: String, from bucket: PiPermissionRuleBucket) {
        statusError = nil
        if activeSupportsPermissions, let controller = activeController {
            Task {
                _ = await controller.removePermissionRule(rule, from: bucket, persist: true)
                reload()
            }
        } else {
            do {
                let result = try PiPermissionsService.removeRule(rule, from: bucket)
                storedConfig = result.config
            } catch {
                statusError = error.localizedDescription
            }
        }
    }
}
