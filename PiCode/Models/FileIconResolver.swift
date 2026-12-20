//
//  FileIconResolver.swift
//  PiCode
//
//  Pure Foundation mapping from file paths/names to bundled Material Icon Theme
//  asset names under `Assets.xcassets/FileIcons` (MIT licensed).
//

import Foundation

enum FileIconResolver {
    static let fallbackIcon = "file"

    /// Resolves a file path or filename to a Material Icon Theme asset stem
    /// inside `Assets.xcassets/FileIcons`.
    static func iconName(for path: String) -> String {
        guard !path.isEmpty else { return fallbackIcon }
        let normalized = path.utf8.contains(0x5C)
            ? path.replacingOccurrences(of: "\\", with: "/")
            : path

        // Extract basename without NSString bridging.
        var end = normalized.endIndex
        while end > normalized.startIndex, normalized[normalized.index(before: end)] == "/" {
            end = normalized.index(before: end)
        }
        guard end > normalized.startIndex else { return fallbackIcon }
        let prefix = normalized[..<end]
        let fileNameSlice: Substring
        if let slash = prefix.lastIndex(of: "/") {
            fileNameSlice = prefix[normalized.index(after: slash)...]
        } else {
            fileNameSlice = prefix
        }
        guard !fileNameSlice.isEmpty else { return fallbackIcon }
        let lowerName = fileNameSlice.lowercased()

        // 1. Path-scoped rules (only lowercase full path when relevant)
        if lowerName.hasSuffix(".yml") || lowerName.hasSuffix(".yaml") {
            let lowerPath = normalized.lowercased()
            if lowerPath.contains("/.github/workflows/") || lowerPath.hasPrefix(".github/workflows/") {
                return "github-actions-workflow"
            }
        }

        // 2. Exact filename matches
        if let exact = exactFileNames[lowerName] {
            return exact
        }

        // 3. Prefix/pattern filename matches (dotenv, dockerfiles, config variants)
        if lowerName == ".env" || lowerName.hasPrefix(".env.") || lowerName.hasSuffix(".env") {
            return "tune"
        }
        if lowerName.hasPrefix("dockerfile") || lowerName.hasPrefix("containerfile")
            || lowerName.hasPrefix("docker-compose") || lowerName.hasPrefix("compose.") {
            if lowerName.hasPrefix("dockerfile") || lowerName.hasPrefix("containerfile")
                || lowerName.hasSuffix(".yml") || lowerName.hasSuffix(".yaml") {
                return "docker"
            }
        }
        if lowerName.hasPrefix("tsconfig.") && lowerName.hasSuffix(".json") {
            return "tsconfig"
        }
        if lowerName.hasPrefix("eslint.config.") || lowerName.hasPrefix(".eslintrc") {
            return "eslint"
        }
        if lowerName.hasPrefix("prettier.config.") || lowerName.hasPrefix(".prettierrc") {
            return "prettier"
        }
        if lowerName.hasPrefix("vite.config.") {
            return "vite"
        }
        if lowerName.hasPrefix("webpack.config.") {
            return "webpack"
        }
        if lowerName.hasPrefix("next.config.") {
            return "next"
        }
        if lowerName.hasPrefix("nuxt.config.") {
            return "nuxt"
        }
        if lowerName.hasPrefix("tailwind.config.") {
            return "tailwindcss"
        }
        if lowerName.hasPrefix("license") || lowerName.hasPrefix("licence") || lowerName == "copying" {
            return "license"
        }
        if lowerName.hasPrefix("readme") {
            return "readme"
        }
        if lowerName.hasPrefix("changelog") || lowerName == "history.md" {
            return "changelog"
        }

        // 4. Compound suffix matches (checked before single extension)
        if let dotIdx = lowerName.lastIndex(of: "."), dotIdx > lowerName.startIndex {
            // Only scan compound suffixes if there is a second dot earlier in the filename.
            if lowerName[..<dotIdx].contains(".") {
                for (suffix, icon) in compoundSuffixes where lowerName.hasSuffix(suffix) {
                    return icon
                }
            }

            // 5. Single extension matches
            let extStart = lowerName.index(after: dotIdx)
            if extStart < lowerName.endIndex {
                let ext = String(lowerName[extStart...])
                if let matched = extensions[ext] {
                    return matched
                }
            }
        }

        return fallbackIcon
    }

    /// All icon asset stems referenced by this resolver, used by tests to ensure
    /// every mapped icon exists in `Assets.xcassets/FileIcons`.
    static var allReferencedIconNames: Set<String> {
        var names: Set<String> = [
            fallbackIcon,
            "github-actions-workflow",
            "tune",
            "docker",
            "tsconfig",
            "eslint",
            "prettier",
            "vite",
            "webpack",
            "next",
            "nuxt",
            "tailwindcss",
            "license",
            "readme",
            "changelog",
        ]
        names.formUnion(exactFileNames.values)
        names.formUnion(compoundSuffixes.map(\.1))
        names.formUnion(extensions.values)
        return names
    }

    // MARK: - Lookup Tables

    private static let exactFileNames: [String: String] = [
        // AI agent context files
        "agents.md": "agent",
        "claude.md": "claude",
        "gemini.md": "gemini-ai",
        ".cursorrules": "cursor",
        ".cursorignore": "cursor",

        // Docs
        "readme": "readme",
        "readme.md": "readme",
        "readme.txt": "readme",
        "changelog.md": "changelog",
        "changes.md": "changelog",
        "license": "license",
        "license.md": "license",
        "license.txt": "license",

        // Rust / Cargo
        "cargo.toml": "toml",
        "cargo.lock": "lock",
        "rust-toolchain": "rust",
        "rust-toolchain.toml": "rust",
        "rustfmt.toml": "rust",
        ".rustfmt.toml": "rust",
        "clippy.toml": "rust",

        // Swift / Apple
        "package.swift": "swift",
        "package.resolved": "lock",

        // JS / TS / Package managers
        "package.json": "nodejs",
        "package-lock.json": "nodejs",
        ".nvmrc": "nodejs",
        ".node-version": "nodejs",
        ".npmrc": "npm",
        ".npmignore": "npm",
        "pnpm-lock.yaml": "pnpm",
        "pnpm-workspace.yaml": "pnpm",
        ".pnpmfile.cjs": "pnpm",
        "yarn.lock": "yarn",
        ".yarnrc": "yarn",
        ".yarnrc.yml": "yarn",
        "bun.lock": "bun",
        "bun.lockb": "bun",
        "bunfig.toml": "bun",
        "tsconfig.json": "tsconfig",
        "jsconfig.json": "tsconfig",
        ".eslintignore": "eslint",
        ".prettierignore": "prettier",

        // Go
        "go.mod": "go-mod",
        "go.sum": "go-mod",
        "go.work": "go-mod",

        // Build / Infra / Git
        "dockerfile": "docker",
        "containerfile": "docker",
        ".dockerignore": "docker",
        "makefile": "makefile",
        "gnumakefile": "makefile",
        "justfile": "makefile",
        "cmakelists.txt": "cmake",
        "build": "bazel",
        "build.bazel": "bazel",
        "workspace": "bazel",
        "workspace.bazel": "bazel",
        "module.bazel": "bazel",
        "pom.xml": "maven",
        "build.gradle": "gradle",
        "build.gradle.kts": "gradle",
        "settings.gradle": "gradle",
        "settings.gradle.kts": "gradle",
        "gradlew": "gradle",
        "flake.nix": "nix",
        "flake.lock": "lock",
        "gemfile": "ruby",
        "gemfile.lock": "lock",
        "podfile": "ruby",
        "podfile.lock": "lock",
        "poetry.lock": "lock",
        "uv.lock": "lock",
        "pipfile": "python",
        "pipfile.lock": "lock",
        "pyproject.toml": "toml",
        "requirements.txt": "python",
        ".gitignore": "git",
        ".gitattributes": "git",
        ".gitmodules": "git",
        ".gitkeep": "git",
        ".editorconfig": "editorconfig",
        "favicon.ico": "favicon",
    ]

    private static let compoundSuffixes: [(String, String)] = [
        (".d.ts", "typescript-def"),
        (".d.mts", "typescript-def"),
        (".d.cts", "typescript-def"),
        (".test.tsx", "test-jsx"),
        (".spec.tsx", "test-jsx"),
        (".test.jsx", "test-jsx"),
        (".spec.jsx", "test-jsx"),
        (".test.ts", "test-ts"),
        (".spec.ts", "test-ts"),
        (".test.mts", "test-ts"),
        (".test.js", "test-js"),
        (".spec.js", "test-js"),
        (".test.mjs", "test-js"),
        (".test.cjs", "test-js"),
        (".stories.tsx", "storybook"),
        (".stories.ts", "storybook"),
        (".stories.jsx", "storybook"),
        (".stories.js", "storybook"),
        (".js.map", "javascript-map"),
        (".mjs.map", "javascript-map"),
        (".cjs.map", "javascript-map"),
        (".tar.gz", "zip"),
        (".tar.bz2", "zip"),
        (".tar.xz", "zip"),
    ]

    private static let extensions: [String: String] = [
        // Swift / Apple
        "swift": "swift",
        "xcstrings": "i18n",
        "strings": "i18n",
        "stringsdict": "i18n",
        "pbxproj": "settings",
        "xcconfig": "settings",
        "entitlements": "xml",
        "plist": "xml",
        "xib": "xml",
        "storyboard": "xml",
        "xcscheme": "xml",

        // Rust / Systems
        "rs": "rust",
        "c": "c",
        "m": "c",
        "h": "h",
        "cc": "cpp",
        "cpp": "cpp",
        "cxx": "cpp",
        "mm": "cpp",
        "hh": "hpp",
        "hpp": "hpp",
        "hxx": "hpp",
        "zig": "zig",
        "cmake": "cmake",
        "mk": "makefile",

        // JS / TS / Web
        "ts": "typescript",
        "mts": "typescript",
        "cts": "typescript",
        "js": "javascript",
        "mjs": "javascript",
        "cjs": "javascript",
        "jsx": "react",
        "tsx": "react_ts",
        "vue": "vue",
        "svelte": "svelte",
        "astro": "astro",
        "html": "html",
        "htm": "html",
        "css": "css",
        "scss": "sass",
        "sass": "sass",
        "less": "less",

        // Backend / Scripting / Mobile
        "py": "python",
        "pyi": "python",
        "pyw": "python",
        "ipynb": "python",
        "go": "go",
        "java": "java",
        "kt": "kotlin",
        "kts": "kotlin",
        "gradle": "gradle",
        "cs": "csharp",
        "rb": "ruby",
        "rake": "ruby",
        "gemspec": "ruby",
        "php": "php",
        "lua": "lua",
        "dart": "dart",
        "ex": "elixir",
        "exs": "elixir",
        "scala": "scala",
        "sbt": "scala",
        "r": "r",
        "sh": "console",
        "bash": "console",
        "zsh": "console",
        "fish": "console",
        "ps1": "console",
        "bat": "console",
        "cmd": "console",
        "nix": "nix",
        "bzl": "bazel",
        "bazel": "bazel",

        // Data / Config / Schemas / Infra
        "json": "json",
        "jsonc": "json",
        "json5": "json",
        "jsonl": "json",
        "ndjson": "json",
        "yaml": "yaml",
        "yml": "yaml",
        "toml": "toml",
        "xml": "xml",
        "xsd": "xml",
        "xsl": "xml",
        "ini": "settings",
        "cfg": "settings",
        "conf": "settings",
        "config": "settings",
        "properties": "settings",
        "env": "tune",
        "sql": "database",
        "sqlite": "database",
        "sqlite3": "database",
        "db": "database",
        "graphql": "graphql",
        "gql": "graphql",
        "proto": "proto",
        "prisma": "prisma",
        "http": "http",
        "rest": "http",
        "tf": "terraform",
        "tfvars": "terraform",
        "hcl": "terraform",
        "dockerfile": "docker",
        "lock": "lock",

        // Docs & Text
        "md": "markdown",
        "mdx": "markdown",
        "markdown": "markdown",
        "txt": "document",
        "rtf": "document",
        "rst": "document",
        "adoc": "document",
        "csv": "table",
        "tsv": "table",
        "xls": "table",
        "xlsx": "table",

        // Media / Fonts / Archives / Binary
        "pdf": "pdf",
        "svg": "svg",
        "png": "image",
        "jpg": "image",
        "jpeg": "image",
        "gif": "image",
        "webp": "image",
        "heic": "image",
        "ico": "image",
        "icns": "image",
        "bmp": "image",
        "tiff": "image",
        "avif": "image",
        "mp4": "video",
        "mov": "video",
        "mkv": "video",
        "webm": "video",
        "avi": "video",
        "mp3": "audio",
        "wav": "audio",
        "flac": "audio",
        "aac": "audio",
        "m4a": "audio",
        "ogg": "audio",
        "ttf": "font",
        "otf": "font",
        "woff": "font",
        "woff2": "font",
        "zip": "zip",
        "tar": "zip",
        "gz": "zip",
        "tgz": "zip",
        "bz2": "zip",
        "xz": "zip",
        "7z": "zip",
        "rar": "zip",
        "dmg": "zip",
        "wasm": "webassembly",
        "wat": "webassembly",
        "bin": "hex",
        "node": "hex",
        "dylib": "hex",
        "so": "hex",
        "dll": "hex",
        "o": "hex",
        "a": "hex",
        "log": "log",
        "diff": "diff",
        "patch": "diff",
        "key": "key",
        "pem": "key",
        "pub": "key",
        "crt": "certificate",
        "cer": "certificate",
        "p12": "certificate",
    ]
}
