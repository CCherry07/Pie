//
//  HarnessAPISettingsView.swift
//  PiCode
//
//  Harness-owned account and API configuration shown with that harness.
//

import SwiftUI

@Observable
@MainActor
final class PiHarnessAPIModel {
    private(set) var credentials: [PiProviderService.Credential] = []
    private(set) var problems: [PiProviderService.Problem] = []
    var lastError: String?
    var statusMessage: String?

    func reload() {
        credentials = PiProviderService.credentials()
        problems = PiProviderService.problems()
    }

    func setAPIKey(_ key: String, provider: String) {
        do {
            try PiProviderService.setAPIKey(key, for: provider)
            reload()
            statusMessage = L10n.string("Saved \(provider) for Pi.")
        } catch {
            lastError = error.localizedDescription
        }
    }

    func removeCredential(_ provider: String) {
        do {
            try PiProviderService.removeCredential(for: provider)
            reload()
            statusMessage = L10n.string("Removed \(provider) from Pi.")
        } catch {
            lastError = error.localizedDescription
        }
    }

    func repair() {
        do {
            let removed = try PiProviderService.removeUnreadableEntries()
            reload()
            statusMessage = removed.isEmpty
                ? L10n.string("Nothing to repair.")
                : L10n.string("Removed: \(removed.joined(separator: ", ")).")
        } catch {
            lastError = error.localizedDescription
        }
    }
}

struct HarnessAPISettingsView: View {
    @Bindable var state: AppState
    var descriptor: HarnessDescriptor

    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        PiHarnessAPISettingsView()
    }
}

private struct PiHarnessAPISettingsView: View {
    @State private var model = PiHarnessAPIModel()
    @State private var isAddingCredential = false
    @State private var pendingRemoval: String?

    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 16) {
                SettingsLabel(
                    "API & accounts",
                    detail: model.credentials.isEmpty ? "No Pi account credentials configured." : nil
                )
                Spacer(minLength: 12)
                Button("Set API Key…") { isAddingCredential = true }
                    .buttonStyle(.settingsPill)
            }
            if !model.credentials.isEmpty {
                ForEach(model.credentials) { credential in
                    HStack(spacing: 8) {
                        Text(credential.provider)
                            .font(.system(size: 13, weight: .medium))
                        Text(credential.kindLabel + (credential.fingerprint.map { " · \($0)" } ?? ""))
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Button("Remove") { pendingRemoval = credential.provider }
                            .buttonStyle(.settingsPill)
                    }
                }
            }
            if !model.problems.isEmpty {
                let problemKey: LocalizedStringKey = model.problems.count == 1
                    ? "Pi cannot read 1 credential entry."
                    : "Pi cannot read \(model.problems.count) credential entries."
                Label(problemKey, huge: "alert-01")
                    .font(.caption)
                    .foregroundStyle(.orange)
                HStack {
                    Button("Repair") { model.repair() }
                        .buttonStyle(.settingsPillProminent)
                    Button("Reveal auth.json") { WorkspaceLauncher.reveal(PiPaths.authFile.path) }
                        .buttonStyle(.settingsPill)
                }
            }
            if let message = model.statusMessage {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
            if let error = model.lastError {
                Text(error).font(.caption).foregroundStyle(.orange)
            }
        }
        .onAppear { model.reload() }
        .sheet(isPresented: $isAddingCredential) {
            HarnessCredentialSheet(existing: model.credentials.map(\.provider)) { provider, key in
                model.setAPIKey(key, provider: provider)
            }
        }
        .confirmationDialog("Remove this Pi credential?", isPresented: Binding(
            get: { pendingRemoval != nil },
            set: { if !$0 { pendingRemoval = nil } }
        ), titleVisibility: .visible) {
            if let provider = pendingRemoval {
                Button("Remove", role: .destructive) {
                    model.removeCredential(provider)
                    pendingRemoval = nil
                }
            }
            Button("Cancel", role: .cancel) { pendingRemoval = nil }
        }
    }
}

private struct HarnessCredentialSheet: View {
    var existing: [String]
    var onSave: (String, String) -> Void

    @State private var provider = ""
    @State private var key = ""
    @Environment(\.dismiss) private var dismiss

    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        VStack(alignment: .leading, spacing: 12) {
            Text("Set a Pi API key").font(.headline)
            TextField("Provider", text: $provider, prompt: Text("anthropic"))
                .textFieldStyle(.roundedBorder)
            if !existing.isEmpty {
                HStack(spacing: 4) {
                    ForEach(existing.prefix(6), id: \.self) { name in
                        Button(name) { provider = name }
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                }
            }
            SecureField("API key", text: $key, prompt: Text("sk-…"))
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer(minLength: 0)
                Button("Cancel") { dismiss() }
                    .buttonStyle(.settingsPill)
                Button("Save") {
                    onSave(provider.trimmingCharacters(in: .whitespaces), key)
                    dismiss()
                }
                .buttonStyle(.settingsPillProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(provider.trimmingCharacters(in: .whitespaces).isEmpty || key.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
