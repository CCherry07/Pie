//
//  CreateProjectSheet.swift
//  PiCode
//
//  Creates a new folder on disk (optionally initialized with Git), registers it
//  in PiCode's persistent project list, and opens a fresh session in it.
//

import SwiftUI

struct CreateProjectSheet: View {
    @Bindable var state: AppState
    var onDone: () -> Void

    @State private var name = ""
    @State private var parentDirectory: String
    @State private var initializeGit = true
    @State private var isCreating = false
    @State private var creationError: String?
    @State private var hasEditedName = false
    @FocusState private var isNameFocused: Bool
    @Environment(\.locale) private var locale

    init(state: AppState, onDone: @escaping () -> Void) {
        self.state = state
        self.onDone = onDone
        _parentDirectory = State(initialValue: state.defaultNewProjectParentDirectory)
    }

    private var validation: Result<String, ProjectCreationError> {
        ProjectCreatorService.validate(name: name, parentDirectory: parentDirectory)
    }

    private var canCreate: Bool {
        if case .success = validation { return !isCreating }
        return false
    }

    private var destinationPreview: String? {
        if case .success(let path) = validation {
            return path.abbreviatingHomeDirectory
        }
        return nil
    }

    private var validationMessage: String? {
        guard case .failure(let error) = validation else { return nil }
        if error == .emptyName && !hasEditedName { return nil }
        return error.localizedDescription
    }

    var body: some View {
        let _ = locale
        return VStack(alignment: .leading, spacing: 0) {
            header
            Divider()

            Form {
                Section("Project") {
                    TextField("Project name", text: $name, prompt: Text("my-app"))
                        .textFieldStyle(.roundedBorder)
                        .focused($isNameFocused)
                        .onChange(of: name) { _, _ in
                            hasEditedName = true
                            creationError = nil
                        }
                        .onSubmit {
                            if canCreate { submit() }
                        }

                    LabeledContent("Location") {
                        HStack(spacing: 8) {
                            Text(verbatim: parentDirectory.abbreviatingHomeDirectory)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(parentDirectory)
                            Spacer(minLength: 4)
                            Button("Choose…") { chooseParentFolder() }
                                .controlSize(.small)
                        }
                    }

                    if let destinationPreview {
                        LabeledContent("Path") {
                            Text(verbatim: destinationPreview)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                        }
                    } else if let validationMessage {
                        Text(validationMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                Section("Options") {
                    Toggle("Initialize Git repository", isOn: $initializeGit)
                }

                if let creationError {
                    Section {
                        Text(creationError)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            Divider()
            footer
        }
        .frame(width: 460)
        .onAppear { isNameFocused = true }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("New Project")
                .font(.headline)
            Text("Create a new folder on disk and open a Pi session in it.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var footer: some View {
        HStack {
            if isCreating {
                ProgressView()
                    .controlSize(.small)
                Text("Creating…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Cancel", action: onDone)
                .keyboardShortcut(.cancelAction)
                .disabled(isCreating)
            Button("Create Project") { submit() }
                .keyboardShortcut(.defaultAction)
                .disabled(!canCreate)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private func chooseParentFolder() {
        if let picked = WorkspaceLauncher.chooseDirectory(prompt: L10n.string("Choose Location")) {
            parentDirectory = CanonicalPath.of(picked)
            creationError = nil
        }
    }

    private func submit() {
        hasEditedName = true
        guard canCreate else { return }
        isCreating = true
        creationError = nil
        let targetName = name
        let targetParent = parentDirectory
        let shouldInitGit = initializeGit
        Task {
            do {
                _ = try await state.createNewProject(
                    name: targetName,
                    parentDirectory: targetParent,
                    initializeGit: shouldInitGit
                )
                isCreating = false
                onDone()
            } catch {
                isCreating = false
                creationError = error.localizedDescription
            }
        }
    }
}
