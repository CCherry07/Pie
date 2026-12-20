//
//  PiProviderService.swift
//  PiCode
//
//  Providers, models, and credentials are Pi's, not PiCode's. This service only
//  reads and writes the files Pi itself documents, so anything configured here
//  also works in the terminal:
//
//  * `auth.json`   — Pi's credential store. `/login` writes it; PiCode writes only
//                    the documented `{ "type": "api_key", "key": "…" }` shape and
//                    never touches OAuth entries.
//  * `models.json` — Pi's custom/third-party provider catalog (OpenAI-compatible
//                    servers, Anthropic-compatible proxies, Google, local models).
//
//  Two rules keep this honest:
//
//  1. **Secrets are write-only.** A stored key is never read back into the UI or
//     into logs; PiCode shows a fingerprint (`sk-ant…4f2a`). References like
//     `$MY_KEY` or `!op read …` are configuration, not secrets, so they stay
//     visible.
//  2. **Nothing is written unless the user asks.** Every mutation is an explicit
//     call from Settings; there is no "fix it for me" path that runs on launch.
//
//  Readiness comes from Pi's own answer (`pi auth check --json --no-refresh`),
//  never from guessing: `--no-refresh` matters because the default would refresh
//  OAuth tokens, i.e. mutate Pi's credential file as a side effect of a status
//  query. `--credentials` is never used.
//

import Foundation

enum PiProviderService {

    // MARK: - Credentials in Pi's auth.json

    struct Credential: Identifiable, Equatable {
        enum Kind: Equatable {
            /// A literal secret. PiCode masks it after reading.
            case apiKey
            /// Provider-scoped environment map (`env` in Pi's format).
            case apiKeyWithEnvironment
            /// `$VAR` / `!command` reference — configuration, not a secret.
            case reference(String)
            case oauth
        }

        var provider: String
        var kind: Kind
        /// Masked form of a literal key: never the key itself.
        var fingerprint: String?

        var id: String { provider }

        var kindLabel: String {
            switch kind {
            case .apiKey: return L10n.string("API key")
            case .apiKeyWithEnvironment: return L10n.string("API key + environment")
            case .reference: return L10n.string("Key reference")
            case .oauth: return "OAuth"
            }
        }
    }

    /// An entry Pi cannot read. Worth surfacing loudly: Pi's credential store
    /// fails as a whole, so *every* provider reports `invalid_state` while one
    /// malformed entry sits in the file.
    struct Problem: Identifiable, Equatable {
        var provider: String
        var reason: String

        var id: String { provider }
    }

    enum CredentialError: LocalizedError {
        case unreadableFile(String)
        case providerMissing(String)
        case emptyKey

        var errorDescription: String? {
            switch self {
            case .unreadableFile(let detail):
                return L10n.string("Pi's auth.json could not be parsed: \(detail). Fix or remove the entry first; PiCode will not overwrite a file it cannot read.")
            case .providerMissing(let provider):
                return L10n.string("There is no credential for “\(provider)” to remove.")
            case .emptyKey:
                return L10n.string("The API key was empty.")
            }
        }
    }

    // MARK: Reading

    /// Credentials Pi owns, with secrets reduced to fingerprints.
    static func credentials(at url: URL = PiPaths.authFile) -> [Credential] {
        guard let root = try? readObject(at: url) else { return [] }
        return root.keys.sorted().compactMap { provider in
            guard let entry = root[provider]?.objectValue else { return nil }
            switch entry["type"]?.stringValue {
            case "api_key":
                let key = entry["key"]?.stringValue
                let hasEnvironment = entry["env"]?.objectValue?.isEmpty == false
                if let key, key.hasPrefix("$") || key.hasPrefix("!") {
                    return Credential(provider: provider, kind: .reference(key), fingerprint: nil)
                }
                let kind: Credential.Kind = hasEnvironment ? .apiKeyWithEnvironment : .apiKey
                return Credential(provider: provider, kind: kind, fingerprint: key.map(fingerprint(of:)))
            case "oauth":
                return Credential(provider: provider, kind: .oauth, fingerprint: nil)
            default:
                return nil
            }
        }
    }

    /// Mirrors the validation Pi applies when it loads the file
    /// (`ReadOnlyAuthStorage.load`): one bad entry makes the whole store
    /// unreadable, which Pi reports only as `invalid_state`.
    static func problems(at url: URL = PiPaths.authFile) -> [Problem] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        guard let root = try? readObject(at: url) else {
            return [Problem(provider: url.lastPathComponent, reason: "the file is not a JSON object")]
        }
        var problems: [Problem] = []
        for provider in root.keys.sorted() {
            guard let entry = root[provider]?.objectValue else {
                problems.append(Problem(provider: provider, reason: "the entry is not an object"))
                continue
            }
            switch entry["type"]?.stringValue {
            case "api_key":
                let keyIsValid = entry["key"] == nil || entry["key"]?.stringValue != nil
                let environmentIsValid = entry["env"] == nil || (entry["env"]?.objectValue.map { env in
                    env.values.allSatisfy { $0.stringValue != nil }
                } ?? false)
                if !keyIsValid || !environmentIsValid {
                    problems.append(Problem(provider: provider, reason: "key/env must be strings"))
                }
            case "oauth":
                let hasAccess = entry["access"]?.stringValue != nil
                let hasRefresh = entry["refresh"]?.stringValue != nil
                let hasExpiry = entry["expires"]?.doubleValue.map { $0.isFinite } ?? false
                if !hasAccess || !hasRefresh || !hasExpiry {
                    problems.append(Problem(provider: provider, reason: "OAuth entry needs access, refresh, and expires"))
                }
            case .some(let other):
                problems.append(Problem(provider: provider, reason: "unknown type “\(other)”"))
            case nil:
                // This is the shape this machine actually had: a models.json
                // provider block pasted into auth.json. Pi cannot read it.
                problems.append(Problem(provider: provider, reason: "missing “type”; provider configuration belongs in models.json"))
            }
        }
        return problems
    }

    // MARK: Writing credentials

    /// Stores an API key the way `/login` does. Acquires `auth.json.lock`
    /// (matching `pi-rs`'s OAuth refresh lock), preserves unrelated providers,
    /// and clears stale OAuth secret fields when converting an entry to `api_key`.
    static func setAPIKey(_ key: String, for provider: String, at url: URL = PiPaths.authFile) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CredentialError.emptyKey }
        let lockURL = URL(fileURLWithPath: url.path + ".lock")
        try PiFileLock.withExclusiveLock(lockURL: lockURL, domain: "PiCode.Auth") {
            var root = try mutableRoot(at: url)
            var entry = root[provider]?.objectValue ?? [:]
            entry.removeValue(forKey: "access")
            entry.removeValue(forKey: "refresh")
            entry.removeValue(forKey: "expires")
            entry["type"] = .string("api_key")
            entry["key"] = .string(trimmed)
            root[provider] = .object(entry)
            try write(.object(root), to: url)
        }
    }

    static func removeCredential(for provider: String, at url: URL = PiPaths.authFile) throws {
        let lockURL = URL(fileURLWithPath: url.path + ".lock")
        try PiFileLock.withExclusiveLock(lockURL: lockURL, domain: "PiCode.Auth") {
            var root = try mutableRoot(at: url)
            guard root[provider] != nil else { throw CredentialError.providerMissing(provider) }
            root.removeValue(forKey: provider)
            try write(.object(root), to: url)
        }
    }

    /// Drops entries Pi cannot read. Offered as an explicit repair because a
    /// single bad entry disables every provider; the user still chooses it.
    @discardableResult
    static func removeUnreadableEntries(at url: URL = PiPaths.authFile) throws -> [String] {
        let lockURL = URL(fileURLWithPath: url.path + ".lock")
        return try PiFileLock.withExclusiveLock(lockURL: lockURL, domain: "PiCode.Auth") {
            let broken = Set(problems(at: url).map(\.provider))
            guard !broken.isEmpty else { return [] }
            var root = try mutableRoot(at: url)
            // A file that is not an object at all cannot be repaired selectively.
            guard root.isEmpty || !broken.contains(url.lastPathComponent) else {
                throw CredentialError.unreadableFile(url.lastPathComponent)
            }
            for provider in broken where root[provider] != nil { root.removeValue(forKey: provider) }
            try write(.object(root), to: url)
            return broken.sorted()
        }
    }

    private static func mutableRoot(at url: URL) throws -> [String: JSONValue] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        do {
            return try readObject(at: url)
        } catch {
            throw CredentialError.unreadableFile(error.localizedDescription)
        }
    }

    private static func readObject(at url: URL) throws -> [String: JSONValue] {
        do {
            return try ProviderConfigurationStore.readObject(at: url)
        } catch {
            throw CredentialError.unreadableFile(error.localizedDescription)
        }
    }

    /// Writes `0600` like Pi does, via a sibling temporary file so an interrupted
    /// write cannot truncate credentials.
    static func write(_ value: JSONValue, to url: URL) throws {
        try ProviderConfigurationStore.write(value, to: url)
    }

    static func fingerprint(of key: String) -> String {
        guard key.count > 10 else { return String(repeating: "•", count: max(key.count, 4)) }
        return "\(key.prefix(5))…\(key.suffix(4))"
    }

    // MARK: - Custom (third-party) providers in Pi's models.json

    typealias CustomModel = ProviderModelConfiguration
    typealias CustomProvider = ProviderConfiguration

    static let supportedAPIs = [
        "openai-completions",
        "openai-responses",
        "openai-codex-responses",
        "anthropic-messages",
        "google-generative-ai",
        "google-vertex",
        "azure-openai-responses",
        "mistral-conversations",
        "bedrock-converse-stream",
        "pi-messages"
    ]

    static func customProviders(at url: URL = PiPaths.modelsFile) -> [CustomProvider] {
        ProviderConfigurationStore.load(from: url)
    }

    /// Replaces the `providers` map while preserving the rest of the file,
    /// including per-model fields this UI does not edit.
    static func saveCustomProviders(_ providers: [CustomProvider], at url: URL = PiPaths.modelsFile) throws {
        try ProviderConfigurationStore.save(providers, to: url, modelTransform: ensureCost)
    }

    /// Gives a model without pricing a zero `cost`, keeping one the user set.
    /// Pi only fills the default in on its own `models.json` load; a provider
    /// re-registered through an extension's `registerProvider` (for example
    /// pi-setup-custom-providers, which replays this file) keeps the entry as
    /// written, and Pi's usage accounting then fails every reply with
    /// `Cannot read properties of undefined (reading 'tiers')`.
    static func ensureCost(_ model: ProviderModelConfiguration, _ object: inout [String: JSONValue]) {
        guard object["cost"]?.objectValue == nil else { return }
        object["cost"] = .object([
            "input": .number(0),
            "output": .number(0),
            "cacheRead": .number(0),
            "cacheWrite": .number(0)
        ])
    }

    /// Problems Pi will complain about when it loads models.json. Pi reports
    /// these through `getError()` / `/model`; PiCode shows them next to the entry.
    static func customProviderProblems(at url: URL = PiPaths.modelsFile) -> [Problem] {
        guard let root = try? readObject(at: url), let providers = root["providers"]?.objectValue else { return [] }
        var problems: [Problem] = []
        for id in providers.keys.sorted() {
            guard let entry = providers[id]?.objectValue else {
                problems.append(Problem(provider: id, reason: "the entry is not an object"))
                continue
            }
            let modelsArray = entry["models"]?.arrayValue ?? []
            let modelAPIs = modelsArray.compactMap { $0.objectValue?["api"]?.stringValue }
            let hasAPI = entry["api"]?.stringValue != nil || !modelAPIs.isEmpty
            let isBuiltInOverride = modelsArray.isEmpty
                && (entry["headers"]?.objectValue != nil
                    || entry["modelOverrides"]?.objectValue != nil
                    || entry["apiKey"]?.stringValue != nil)
            if isBuiltInOverride {
                continue
            }
            if entry["baseUrl"]?.stringValue == nil {
                problems.append(Problem(provider: id, reason: "baseUrl is required for a custom provider"))
            } else if !hasAPI {
                problems.append(Problem(provider: id, reason: "api is required at provider or model level"))
            }
        }
        return problems
    }
}
