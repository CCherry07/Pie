//
//  PiRuntimeDiagnostics.swift
//  PieCore
//
//  Pure Foundation stderr diagnostics for `pi-rs` runtime failures.
//

import Foundation

public enum PiRuntimeDiagnostics {
    /// Returns a localized user-facing diagnostic hint when `stderr` matches a
    /// known `pi-rs` startup failure mode (such as a standalone native-only Rust
    /// binary encountering active JavaScript/TypeScript extensions).
    public static func diagnosticHint(forStderr stderr: String) -> String? {
        if stderr.localizedCaseInsensitiveContains("native-only Rust adapter") {
            return PieCoreL10n.string("JavaScript/TypeScript extensions require the `@pi-rs/cli` npm launcher. This standalone Rust `pi` binary is native-only; switch to `@pi-rs/cli` or pass `--no-extensions` in launch arguments.")
        }
        return nil
    }
}
