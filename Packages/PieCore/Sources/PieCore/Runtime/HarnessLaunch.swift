//
//  HarnessLaunch.swift
//  PiCode
//
//  Builds the child-process argv for a harness. Each harness has its own flags
//  for sessions, system prompts, trust, and model selection; keeping that here
//  means the session controller never hard-codes one harness's CLI.
//

import Foundation

public enum HarnessLaunch {
    /// Arguments that put a harness into its structured, headless session mode.
    public static func sessionModeArguments(for id: HarnessID) -> [String] {
        id == .pi ? ["--mode", "rpc"] : []
    }

    /// Full argv for a Pi-family runtime process.
    public static func piFamilyArguments(for descriptor: HarnessDescriptor,
                                  sessionFile: String?,
                                  sessionDirectory: String? = nil,
                                  workspacePreset: String? = nil,
                                  additionalDirectories: [String] = [],
                                  workingDirectoryOverride: String? = nil,
                                  systemPrompt: String?,
                                  model: String?,
                                  trustArguments: [String],
                                  extra: [String]) -> [String] {
        var arguments = sessionModeArguments(for: descriptor.id)

        if let sessionFile, descriptor.id == .pi {
            arguments.append(contentsOf: ["--session", sessionFile])
        } else {
            if let sessionDirectory, !sessionDirectory.isEmpty, descriptor.id == .pi {
                arguments.append(contentsOf: ["--session-dir", sessionDirectory])
            }
            // Only apply workspace preset / additional directories on brand-new sessions;
            // resuming an existing v4 session restores its exact saved header workspace
            // even if `workspaces.json` was later edited or renamed.
            if descriptor.capabilities.contains(.multiRootWorkspace) {
                if let workingDirectoryOverride, !workingDirectoryOverride.isEmpty {
                    arguments.append(contentsOf: ["--cwd", workingDirectoryOverride])
                }
                if let workspacePreset {
                    let trimmed = workspacePreset.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        arguments.append(contentsOf: ["--workspace", trimmed])
                    }
                }
                for dir in additionalDirectories where !dir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    arguments.append(contentsOf: ["--add-dir", dir])
                }
            }
        }

        // Trust semantics are Pi's; a harness without the capability gets none.
        if descriptor.capabilities.contains(.trust) {
            arguments.append(contentsOf: trustArguments)
        }

        if descriptor.capabilities.contains(.cliSystemPromptAppend),
           let systemPrompt, !systemPrompt.isEmpty {
            arguments.append(contentsOf: ["--append-system-prompt", systemPrompt])
        }

        // Only pass an explicit model on a brand-new session; resuming keeps the
        // session's own model and the picker can change it afterwards.
        if let model, !model.isEmpty, sessionFile == nil {
            arguments.append(contentsOf: ["--model", model])
        }

        arguments.append(contentsOf: extra)
        return arguments
    }
}
