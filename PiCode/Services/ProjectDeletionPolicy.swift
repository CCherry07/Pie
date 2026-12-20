//
//  ProjectDeletionPolicy.swift
//  PiCode
//
//  Safety checks and Finder-Trash execution for removing a project from PiCode.
//  Zero third-party dependencies so standalone smoke tests compile it directly.
//

import Foundation

/// User-selected scope when deleting a project from PiCode.
/// Defaults are strictly non-destructive: sidebar removal only.
struct ProjectDeletionOptions: Equatable, Sendable {
    var deleteSessions: Bool = false
    var moveFolderToTrash: Bool = false
}

/// Reason a local folder cannot be moved to the Finder Trash.
enum ProjectTrashEligibility: Equatable, Sendable {
    case allowed
    case missing
    case notDirectory
    case protectedPath
}

enum ProjectDeletionError: LocalizedError, Equatable, Sendable {
    case protectedDirectory(String)
    case missingDirectory(String)
    case trashFailed(String)

    var errorDescription: String? {
        switch self {
        case .protectedDirectory(let path):
            return L10n.string("“\(path.abbreviatingHomeDirectory)” is a protected folder and cannot be moved to Trash.")
        case .missingDirectory(let path):
            return L10n.string("“\(path.abbreviatingHomeDirectory)” no longer exists on disk.")
        case .trashFailed(let detail):
            return L10n.string("Could not move the project folder to Trash: \(detail)")
        }
    }
}

enum ProjectDeletionPolicy {
    /// Checks whether `path` is a real, non-protected directory that may be moved
    /// to the macOS Finder Trash if the user explicitly opts in.
    static func trashEligibility(
        for path: String,
        homeDirectory: String = NSHomeDirectory()
    ) -> ProjectTrashEligibility {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .missing }

        let canonical = trimTrailingSlash(CanonicalPath.of(trimmed))
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: canonical, isDirectory: &isDir) else {
            return .missing
        }
        guard isDir.boolValue else {
            return .notDirectory
        }
        guard !isProtectedDirectory(canonical, homeDirectory: homeDirectory) else {
            return .protectedPath
        }
        return .allowed
    }

    static func isProtectedDirectory(
        _ path: String,
        homeDirectory: String = NSHomeDirectory()
    ) -> Bool {
        let canonical = trimTrailingSlash(CanonicalPath.of(path))
        let canonicalHome = trimTrailingSlash(CanonicalPath.of(homeDirectory))

        var protected: Set<String> = [
            "/",
            canonicalHome,
            "/Applications",
            "/System",
            "/Library",
            "/Users",
            "/Volumes",
            "/bin",
            "/sbin",
            "/usr",
            "/etc",
            "/private/etc",
            "/var",
            "/private/var",
            "/private",
            "/opt",
            "/tmp",
            "/private/tmp"
        ]

        let homeSubfolders = [
            "Desktop",
            "Documents",
            "Downloads",
            "Library",
            "Pictures",
            "Movies",
            "Music",
            "Applications",
            "Public"
        ]
        for folder in homeSubfolders {
            let sub = URL(fileURLWithPath: canonicalHome).appendingPathComponent(folder).path
            protected.insert(trimTrailingSlash(CanonicalPath.of(sub)))
        }

        // Also reject any ancestor of $HOME (e.g. /Users or /)
        if canonicalHome.hasPrefix(canonical + "/") {
            return true
        }
        return protected.contains(canonical)
    }

    /// Moves `path` to the macOS Finder Trash after re-verifying all safety guards.
    @discardableResult
    static func trashFolder(
        at path: String,
        homeDirectory: String = NSHomeDirectory()
    ) throws -> URL? {
        let canonical = trimTrailingSlash(CanonicalPath.of(path))
        switch trashEligibility(for: canonical, homeDirectory: homeDirectory) {
        case .allowed:
            break
        case .protectedPath:
            throw ProjectDeletionError.protectedDirectory(canonical)
        case .missing, .notDirectory:
            throw ProjectDeletionError.missingDirectory(canonical)
        }

        var trashedURL: NSURL?
        do {
            try FileManager.default.trashItem(
                at: URL(fileURLWithPath: canonical, isDirectory: true),
                resultingItemURL: &trashedURL
            )
            return trashedURL as URL?
        } catch {
            throw ProjectDeletionError.trashFailed(error.localizedDescription)
        }
    }

    private static func trimTrailingSlash(_ path: String) -> String {
        guard path.count > 1 else { return path }
        var copy = path
        while copy.count > 1 && copy.hasSuffix("/") {
            copy.removeLast()
        }
        return copy
    }
}
