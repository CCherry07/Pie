//
//  FileSystem.swift
//  PiCode
//
//  Small filesystem helpers shared by services and views.
//

import Foundation

extension String {
    /// Replaces the home directory prefix with `~` for display.
    var abbreviatingHomeDirectory: String {
        let home = NSHomeDirectory()
        guard hasPrefix(home) else { return self }
        return "~" + dropFirst(home.count)
    }

    var expandedTildePath: String {
        (self as NSString).expandingTildeInPath
    }

    var fileURL: URL {
        URL(fileURLWithPath: self)
    }

    var isAbsolutePath: Bool {
        hasPrefix("/")
    }

    var pathExtensionLowercased: String {
        (self as NSString).pathExtension.lowercased()
    }
}

enum FileClassification {
    /// Extensions treated as images that Pi can forward to a vision model.
    static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "bmp", "heic", "heif", "tiff"
    ]

    /// Extensions read as text and inlined into the prompt.
    static let textExtensions: Set<String> = [
        "txt", "md", "markdown", "json", "jsonl", "ndjson", "geojson", "yaml", "yml", "toml", "xml", "svg", "csv", "tsv",
        "swift", "ts", "tsx", "js", "jsx", "mjs", "cjs", "py", "rb", "go", "rs", "java", "kt",
        "c", "h", "cc", "cpp", "hpp", "cs", "php", "sh", "bash", "zsh", "fish", "sql", "graphql",
        "html", "htm", "xhtml", "css", "scss", "sass", "less", "vue", "svelte", "env", "ini", "cfg", "conf",
        "diff", "patch", "log", "plist", "pbxproj", "gradle", "dockerfile", "makefile", "gitignore"
    ]

    static func isImage(path: String) -> Bool {
        imageExtensions.contains(path.pathExtensionLowercased)
    }

    static func isTextLike(path: String) -> Bool {
        let ext = path.pathExtensionLowercased
        if textExtensions.contains(ext) { return true }
        let name = (path as NSString).lastPathComponent.lowercased()
        return name == "dockerfile" || name == "makefile" || name == "license" || name.hasPrefix(".")
    }

    static func mimeType(for path: String) -> String {
        switch path.pathExtensionLowercased {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "bmp": return "image/bmp"
        case "heic": return "image/heic"
        case "heif": return "image/heif"
        case "tiff", "tif": return "image/tiff"
        case "json": return "application/json"
        case "md", "markdown": return "text/markdown"
        case "txt": return "text/plain"
        default: return "text/plain"
        }
    }
}

/// A read-only snapshot of one file used by the Files inspector preview.
struct FilePreview: Equatable {
    var path: String
    var text: String
    var truncated: Bool
    var byteSize: Int
    var modifiedAt: Date?
    var error: String?

    var language: SyntaxLanguage { SyntaxLanguage(path: path) }
}

enum FilePreviewLoader {
    /// Files above this size are truncated with an explicit "Show All" affordance.
    static let previewLimit = 512 * 1024
    /// Hard safety cap for "Show All" so huge log/bundle files cannot OOM the app.
    static let maxFullPreviewBytes = 24 * 1024 * 1024

    static func load(path: String, limit: Int = previewLimit) -> FilePreview {
        let url = URL(fileURLWithPath: path)
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        let modified = attributes?[.modificationDate] as? Date

        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return FilePreview(
                path: path,
                text: "",
                truncated: false,
                byteSize: size,
                modifiedAt: modified,
                error: "Could not open the file."
            )
        }
        defer { try? handle.close() }

        let data: Data
        do {
            data = try handle.read(upToCount: limit) ?? Data()
        } catch {
            return FilePreview(
                path: path,
                text: "",
                truncated: false,
                byteSize: size,
                modifiedAt: modified,
                error: error.localizedDescription
            )
        }

        if data.prefix(8192).contains(0) {
            return FilePreview(
                path: path,
                text: "",
                truncated: false,
                byteSize: size,
                modifiedAt: modified,
                error: "This looks like a binary file, so PiCode does not preview it."
            )
        }

        let isTruncated = size > limit
        let decodedText: String
        if let exact = String(data: data, encoding: .utf8) {
            decodedText = exact
        } else if isTruncated {
            // Byte-capped reads can land mid-multi-byte UTF-8 sequence (e.g. CJK);
            // trim up to 3 trailing bytes before falling back to lossy UTF-8 decoding.
            var trimmed = data
            var matched: String?
            for _ in 0..<3 where !trimmed.isEmpty {
                trimmed.removeLast()
                if let valid = String(data: trimmed, encoding: .utf8) {
                    matched = valid
                    break
                }
            }
            decodedText = matched ?? String(decoding: data, as: UTF8.self)
        } else {
            decodedText = String(decoding: data, as: UTF8.self)
        }

        return FilePreview(
            path: path,
            text: decodedText,
            truncated: isTruncated,
            byteSize: size,
            modifiedAt: modified,
            error: nil
        )
    }

    static func loadFully(path: String) -> FilePreview {
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        let effectiveLimit = min(max(size, 1), maxFullPreviewBytes)
        return load(path: path, limit: effectiveLimit)
    }
}

/// One node in the Files inspector tree.
struct FileNode: Identifiable, Equatable, Hashable, Sendable {
    var id: String { path }
    var path: String
    var name: String
    var isDirectory: Bool
    var byteSize: Int
    var children: [FileNode]?

    static func == (lhs: FileNode, rhs: FileNode) -> Bool {
        lhs.path == rhs.path && lhs.children?.count == rhs.children?.count
    }

    func hash(into hasher: inout Hasher) { hasher.combine(path) }
}

enum ProjectFileTree {
    /// Directories that would swamp the tree and are never useful in review.
    static let skippedDirectories: Set<String> = [
        ".git", "node_modules", ".build", "build", "DerivedData", ".venv", "venv",
        "__pycache__", ".next", ".turbo", "dist", ".cache", "Pods", ".idea", ".gradle",
        "target", "out", "coverage", "vendor", ".cargo", ".swiftpm", ".nuxt",
        ".svelte-kit", ".zig-cache", "zig-out", ".pytest_cache"
    ]

    static func children(of directory: String, includeHidden: Bool = false) -> [FileNode] {
        let url = URL(fileURLWithPath: directory)
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .isSymbolicLinkKey]
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: keys,
            options: includeHidden ? [] : [.skipsHiddenFiles]
        ) else { return [] }

        return entries.compactMap { entry -> FileNode? in
            let values = try? entry.resourceValues(forKeys: Set(keys))
            let isDirectory = values?.isDirectory ?? false
            let size = values?.fileSize ?? 0
            if isDirectory, skippedDirectories.contains(entry.lastPathComponent) { return nil }
            return FileNode(
                path: entry.path,
                name: entry.lastPathComponent,
                isDirectory: isDirectory,
                byteSize: size,
                children: nil
            )
        }
        .sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    /// A flat, filtered view used when the user searches the tree.
    static func search(root: String, query: String, limit: Int = 400, maxVisitedEntries: Int = 50_000) -> [FileNode] {
        guard !root.isEmpty, limit > 0 else { return [] }
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        var results: [FileNode] = []
        var queue = [root]
        var cursor = 0
        var visitedEntries = 0
        while cursor < queue.count, results.count < limit, visitedEntries < maxVisitedEntries {
            if Task.isCancelled { return results }
            let directory = queue[cursor]
            cursor += 1
            for node in children(of: directory) {
                visitedEntries += 1
                if visitedEntries > maxVisitedEntries { break }
                if node.isDirectory {
                    queue.append(node.path)
                } else if needle.isEmpty {
                    results.append(node)
                    if results.count >= limit { break }
                } else {
                    let relative = relativePath(of: node.path, from: root).lowercased()
                    if node.name.lowercased().contains(needle) || relative.contains(needle) {
                        results.append(node)
                        if results.count >= limit { break }
                    }
                }
            }
        }
        return results
    }

    /// Relative path used for compact display and prompt references.
    static func relativePath(of path: String, from root: String) -> String {
        if path.hasPrefix(root) {
            return stripLeadingSlash(String(path.dropFirst(root.count)))
        }
        let normalizedPath = stripPrivatePrefix(path)
        let normalizedRoot = stripPrivatePrefix(root)
        guard normalizedPath.hasPrefix(normalizedRoot) else { return path }
        return stripLeadingSlash(String(normalizedPath.dropFirst(normalizedRoot.count)))
    }

    private static func stripPrivatePrefix(_ path: String) -> String {
        for prefix in ["/private/var/", "/private/tmp/", "/private/etc/"] {
            if path.hasPrefix(prefix) {
                return String(path.dropFirst("/private".count))
            }
        }
        return path
    }

    private static func stripLeadingSlash(_ path: String) -> String {
        path.hasPrefix("/") ? String(path.dropFirst()) : path
    }
}

/// Cached per-project file index powering instant `@` file completion.
/// Uses `git ls-files --cached --others --exclude-standard -z` (honoring `.gitignore`)
/// with a bounded BFS fallback for non-git folders, cached for 30 s per canonical root.
actor ProjectFileIndex {
    static let shared = ProjectFileIndex()

    struct IndexedFile: Sendable {
        let path: String
        let name: String
        let lowerName: String
        let lowerRelativePath: String
    }

    private struct CacheEntry {
        let files: [IndexedFile]
        let fetchedAt: ContinuousClock.Instant
    }

    private static let ttl: Duration = .seconds(30)
    private static let maxIndexedFiles = 100_000
    private static let maxCachedRoots = 12

    private var cache: [String: CacheEntry] = [:]
    private var inFlight: [String: Task<[IndexedFile], Never>] = [:]

    func search(root: String, query: String, limit: Int = 60) async -> [FileNode] {
        guard !root.isEmpty, limit > 0 else { return [] }
        let canonicalRoot = CanonicalPath.of(root)
        let files = await indexedFiles(for: canonicalRoot)
        guard !Task.isCancelled else { return [] }

        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        if needle.isEmpty {
            return files.prefix(limit).map {
                FileNode(path: $0.path, name: $0.name, isDirectory: false, byteSize: 0, children: nil)
            }
        }

        // Prioritize filename matches before deeper path-only matches.
        var nameMatches: [FileNode] = []
        var pathMatches: [FileNode] = []
        nameMatches.reserveCapacity(min(limit, 32))
        pathMatches.reserveCapacity(min(limit, 32))

        for entry in files {
            if entry.lowerName.contains(needle) {
                nameMatches.append(FileNode(path: entry.path, name: entry.name, isDirectory: false, byteSize: 0, children: nil))
                if nameMatches.count >= limit { break }
            } else if nameMatches.count + pathMatches.count < limit,
                      entry.lowerRelativePath.contains(needle) {
                pathMatches.append(FileNode(path: entry.path, name: entry.name, isDirectory: false, byteSize: 0, children: nil))
            }
        }

        if nameMatches.count >= limit {
            return nameMatches
        }
        let remaining = limit - nameMatches.count
        if remaining > 0, !pathMatches.isEmpty {
            nameMatches.append(contentsOf: pathMatches.prefix(remaining))
        }
        return nameMatches
    }

    struct MultiRootFileMatch: Sendable, Equatable {
        let root: WorkspaceRootDescriptor
        let node: FileNode
    }

    /// Searches across all workspace roots in parallel, prioritizing filename hits
    /// over deeper path-only hits across roots.
    func search(
        roots: [WorkspaceRootDescriptor],
        query: String,
        limit: Int = 60
    ) async -> [MultiRootFileMatch] {
        guard !roots.isEmpty, limit > 0 else { return [] }
        if roots.count == 1, let only = roots.first {
            let nodes = await search(root: only.path, query: query, limit: limit)
            return nodes.map { MultiRootFileMatch(root: only, node: $0) }
        }

        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        var uniqueRoots: [WorkspaceRootDescriptor] = []
        var seenCanonical: Set<String> = []
        for root in roots {
            let canonical = CanonicalPath.of(root.path)
            if seenCanonical.insert(canonical).inserted {
                var copy = root
                copy.path = canonical
                uniqueRoots.append(copy)
            }
        }

        var indexedByRoot: [(WorkspaceRootDescriptor, [IndexedFile])] = []
        indexedByRoot.reserveCapacity(uniqueRoots.count)
        for root in uniqueRoots {
            guard !Task.isCancelled else { return [] }
            let files = await indexedFiles(for: root.path)
            indexedByRoot.append((root, files))
        }
        guard !Task.isCancelled else { return [] }

        if needle.isEmpty {
            let perRoot = max(1, (limit + indexedByRoot.count - 1) / indexedByRoot.count)
            var out: [MultiRootFileMatch] = []
            for (root, files) in indexedByRoot {
                for entry in files.prefix(perRoot) {
                    out.append(MultiRootFileMatch(
                        root: root,
                        node: FileNode(path: entry.path, name: entry.name, isDirectory: false, byteSize: 0, children: nil)
                    ))
                    if out.count >= limit { return out }
                }
            }
            return out
        }

        var nameMatches: [MultiRootFileMatch] = []
        var pathMatches: [MultiRootFileMatch] = []
        nameMatches.reserveCapacity(min(limit, 32))
        pathMatches.reserveCapacity(min(limit, 32))

        for (root, files) in indexedByRoot {
            let lowerRootName = root.name.lowercased()
            let rootPrefixMatches = lowerRootName.contains(needle)
            for entry in files {
                if entry.lowerName.contains(needle) {
                    nameMatches.append(MultiRootFileMatch(
                        root: root,
                        node: FileNode(path: entry.path, name: entry.name, isDirectory: false, byteSize: 0, children: nil)
                    ))
                    if nameMatches.count >= limit { break }
                } else if nameMatches.count + pathMatches.count < limit,
                          entry.lowerRelativePath.contains(needle)
                              || "\(lowerRootName)/\(entry.lowerRelativePath)".contains(needle)
                              || rootPrefixMatches {
                    pathMatches.append(MultiRootFileMatch(
                        root: root,
                        node: FileNode(path: entry.path, name: entry.name, isDirectory: false, byteSize: 0, children: nil)
                    ))
                }
            }
            if nameMatches.count >= limit { break }
        }

        if nameMatches.count >= limit {
            return Array(nameMatches.prefix(limit))
        }
        let remaining = limit - nameMatches.count
        if remaining > 0, !pathMatches.isEmpty {
            nameMatches.append(contentsOf: pathMatches.prefix(remaining))
        }
        return nameMatches
    }

    func invalidate(root: String) {
        let canonicalRoot = CanonicalPath.of(root)
        cache.removeValue(forKey: canonicalRoot)
        inFlight[canonicalRoot]?.cancel()
        inFlight.removeValue(forKey: canonicalRoot)
    }

    func invalidateAll() {
        cache.removeAll()
        for task in inFlight.values { task.cancel() }
        inFlight.removeAll()
    }

    private func indexedFiles(for canonicalRoot: String) async -> [IndexedFile] {
        let now = ContinuousClock.now
        if let entry = cache[canonicalRoot], now - entry.fetchedAt < Self.ttl {
            return entry.files
        }
        if let existingTask = inFlight[canonicalRoot] {
            return await existingTask.value
        }

        let buildTask = Task.detached(priority: .userInitiated) {
            await Self.buildIndex(canonicalRoot: canonicalRoot)
        }
        inFlight[canonicalRoot] = buildTask
        let files = await buildTask.value
        inFlight.removeValue(forKey: canonicalRoot)

        if !Task.isCancelled {
            if cache.count >= Self.maxCachedRoots, let oldestKey = cache.min(by: { $0.value.fetchedAt < $1.value.fetchedAt })?.key {
                cache.removeValue(forKey: oldestKey)
            }
            cache[canonicalRoot] = CacheEntry(files: files, fetchedAt: ContinuousClock.now)
        }
        return files
    }

    private static func buildIndex(canonicalRoot: String) async -> [IndexedFile] {
        let gitURL = URL(fileURLWithPath: "/usr/bin/git")
        if FileManager.default.isExecutableFile(atPath: gitURL.path) {
            let result = await HarnessDiscoveryService.runProcess(
                executable: gitURL,
                arguments: [
                    "-C", canonicalRoot, "--no-optional-locks",
                    "ls-files", "--cached", "--others", "--exclude-standard", "-z"
                ],
                timeout: 5,
                maxOutputBytes: 16 * 1024 * 1024
            )
            if result.exitCode == 0, !result.stdout.isEmpty {
                return parseGitLsFiles(result.stdout, canonicalRoot: canonicalRoot)
            }
        }
        return buildFallbackBFSIndex(canonicalRoot: canonicalRoot)
    }

    private static func parseGitLsFiles(_ output: String, canonicalRoot: String) -> [IndexedFile] {
        let prefix = canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/"
        var entries: [IndexedFile] = []
        entries.reserveCapacity(1024)

        for raw in output.split(separator: "\0", omittingEmptySubsequences: true) {
            if entries.count >= maxIndexedFiles { break }
            let relative = String(raw)
            // Skip any path whose directory component is in skippedDirectories.
            var skipped = false
            for component in relative.split(separator: "/").dropLast() {
                if ProjectFileTree.skippedDirectories.contains(String(component)) {
                    skipped = true
                    break
                }
            }
            if skipped { continue }

            let name: String
            if let slashIdx = relative.lastIndex(of: "/") {
                name = String(relative[relative.index(after: slashIdx)...])
            } else {
                name = relative
            }
            entries.append(IndexedFile(
                path: prefix + relative,
                name: name,
                lowerName: name.lowercased(),
                lowerRelativePath: relative.lowercased()
            ))
        }
        return entries
    }

    private static func buildFallbackBFSIndex(canonicalRoot: String) -> [IndexedFile] {
        let prefix = canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/"
        var entries: [IndexedFile] = []
        var queue = [canonicalRoot]
        var cursor = 0
        var visited = 0
        let maxVisited = 50_000

        while cursor < queue.count, visited < maxVisited, entries.count < maxIndexedFiles {
            if Task.isCancelled { break }
            let directory = queue[cursor]
            cursor += 1
            for node in ProjectFileTree.children(of: directory) {
                visited += 1
                if visited > maxVisited { break }
                if node.isDirectory {
                    queue.append(node.path)
                } else {
                    let relative: String
                    if node.path.hasPrefix(prefix) {
                        relative = String(node.path.dropFirst(prefix.count))
                    } else {
                        relative = ProjectFileTree.relativePath(of: node.path, from: canonicalRoot)
                    }
                    entries.append(IndexedFile(
                        path: node.path,
                        name: node.name,
                        lowerName: node.name.lowercased(),
                        lowerRelativePath: relative.lowercased()
                    ))
                    if entries.count >= maxIndexedFiles { break }
                }
            }
        }
        return entries
    }
}

// MARK: - Cross-process POSIX File Locking & Safe Atomic Writers

/// Calls libc `flock(2)` directly because `Darwin.flock` resolves to the
/// `struct flock` type in Swift on macOS. Declared once at top level as a
/// free function so Whole Module Optimization (Release) never sees conflicting
/// `@convention(method)` receiver types for the same C symbol.
@_silgen_name("flock")
func piPosixFlock(_ fd: Int32, _ operation: Int32) -> Int32

enum PiFileLock {
    /// Holds an exclusive POSIX `flock(2)` on `lockURL` (a regular `0600` file
    /// that is never unlinked, matching `pi-rs`'s `fs2::FileExt::lock_exclusive`
    /// protocol).
    static func withExclusiveLock<T>(
        lockURL: URL,
        domain: String = "PiCode.FileLock",
        _ body: () throws -> T
    ) throws -> T {
        let lockPath = lockURL.path
        try FileManager.default.createDirectory(
            at: lockURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let fd = Darwin.open(lockPath, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else {
            let code = errno
            let message = String(cString: strerror(code))
            throw NSError(
                domain: domain,
                code: Int(code),
                userInfo: [NSLocalizedDescriptionKey: "Could not open lock file at \(lockPath): \(message)"]
            )
        }

        while piPosixFlock(fd, LOCK_EX) != 0 {
            let code = errno
            if code == EINTR { continue }
            _ = Darwin.close(fd)
            let message = String(cString: strerror(code))
            throw NSError(
                domain: domain,
                code: Int(code),
                userInfo: [NSLocalizedDescriptionKey: "Could not lock \(lockPath): \(message)"]
            )
        }

        defer {
            _ = piPosixFlock(fd, LOCK_UN)
            _ = Darwin.close(fd)
        }
        return try body()
    }

    /// Atomically writes `data` to `url` via a sibling temporary file created
    /// directly with `permissions` (eliminating any `0644` TOCTOU exposure window
    /// for secret files), `fsync`s the file before atomic rename, and re-asserts
    /// `permissions` on the final path.
    static func writeAtomically(
        _ data: Data,
        to url: URL,
        permissions: mode_t = 0o600,
        directoryPermissions: Int? = nil,
        fsync: Bool = true
    ) throws {
        let fm = FileManager.default
        let directory = url.deletingLastPathComponent()
        if let directoryPermissions {
            try fm.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: directoryPermissions]
            )
        } else {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        let temporary = directory.appendingPathComponent(".\(url.lastPathComponent).pie-\(UUID().uuidString)")
        let fd = Darwin.open(temporary.path, O_CREAT | O_EXCL | O_WRONLY, permissions)
        guard fd >= 0 else {
            let code = errno
            throw NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(code),
                userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(code))]
            )
        }
        var closed = false
        defer {
            if !closed { _ = Darwin.close(fd) }
        }

        do {
            try data.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return }
                var offset = 0
                let count = rawBuffer.count
                while offset < count {
                    let written = Darwin.write(fd, base.advanced(by: offset), count - offset)
                    if written < 0 {
                        let code = errno
                        if code == EINTR { continue }
                        throw NSError(
                            domain: NSPOSIXErrorDomain,
                            code: Int(code),
                            userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(code))]
                        )
                    }
                    offset += written
                }
            }
            _ = Darwin.fchmod(fd, permissions)
            if fsync {
                _ = Darwin.fsync(fd)
            }
            _ = Darwin.close(fd)
            closed = true

            if Darwin.rename(temporary.path, url.path) != 0 {
                let code = errno
                throw NSError(
                    domain: NSPOSIXErrorDomain,
                    code: Int(code),
                    userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(code))]
                )
            }
            _ = Darwin.chmod(url.path, permissions)
        } catch {
            try? fm.removeItem(at: temporary)
            throw error
        }
    }
}

/// Strips `//` line comments and `/* ... */` block comments outside JSON strings
/// so `pi-rs` JSONC config files (`models.json`) decode cleanly without data loss.
enum JSONCStripper {
    static func strip(_ data: Data) -> Data {
        let bytes = Array(data)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var i = 0
        var inString = false
        var escaped = false

        while i < bytes.count {
            let b = bytes[i]
            if inString {
                out.append(b)
                if escaped {
                    escaped = false
                } else if b == 0x5C { // '\'
                    escaped = true
                } else if b == 0x22 { // '"'
                    inString = false
                }
                i += 1
                continue
            }

            if b == 0x22 { // '"'
                inString = true
                out.append(b)
                i += 1
            } else if b == 0x2F, i + 1 < bytes.count, bytes[i + 1] == 0x2F { // '//'
                i += 2
                while i < bytes.count && bytes[i] != 0x0A {
                    i += 1
                }
            } else if b == 0x2F, i + 1 < bytes.count, bytes[i + 1] == 0x2A { // '/*'
                i += 2
                while i + 1 < bytes.count && !(bytes[i] == 0x2A && bytes[i + 1] == 0x2F) {
                    if bytes[i] == 0x0A { out.append(0x0A) }
                    i += 1
                }
                i = min(i + 2, bytes.count)
            } else {
                out.append(b)
                i += 1
            }
        }
        return Data(out)
    }
}
