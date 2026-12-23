//
//  SessionInspectModels.swift
//  PieCore
//
//  Wire models for `get_session_inspect` and the pure, UI-free
//  `SessionInfoSnapshot` aggregator used by the Session Info inspector tab.
//

import Foundation

// MARK: - RPC Wire Model (`get_session_inspect`)

public enum PiSessionToolOrigin: String, Equatable, Hashable, Sendable {
    case local
    case mcp
}

public enum PiSessionToolExposure: String, Equatable, Hashable, Sendable {
    case direct
    case deferred
}

public struct PiSessionInspect: Equatable, Sendable {
    public struct PromptSection: Identifiable, Equatable, Hashable, Sendable {
        public var id: String { "\(index):\(name)" }
        public var index: Int
        public var name: String
        public var content: String
        public var contentChunks: [String]
        public var charCount: Int
        public var estimatedTokens: Int

        public init(
            index: Int = 0,
            name: String,
            content: String,
            charCount: Int? = nil,
            estimatedTokens: Int? = nil
        ) {
            self.index = index
            self.name = name
            self.content = content
            self.contentChunks = PiSessionInspect.chunkLines(content)
            self.charCount = charCount ?? content.count
            self.estimatedTokens = estimatedTokens ?? max(0, (content.utf8.count + 3) / 4)
        }

        public init(index: Int, json: JSONValue) {
            let text = json.string("content") ?? ""
            self.index = index
            self.name = json.string("name") ?? "section"
            self.content = text
            self.contentChunks = PiSessionInspect.chunkLines(text)
            self.charCount = max(0, json.int("charCount") ?? text.count)
            self.estimatedTokens = max(0, json.int("estimatedTokens") ?? ((text.utf8.count + 3) / 4))
        }
    }

    public struct PromptContribution: Identifiable, Equatable, Hashable, Sendable {
        public var id: String { "\(category.rawValue):\(name):\(index)" }
        public var index: Int
        public var category: PiContextCategory
        public var name: String
        public var estimatedTokens: Int
        public var included: Bool

        public init(
            index: Int = 0,
            category: PiContextCategory,
            name: String,
            estimatedTokens: Int,
            included: Bool = true
        ) {
            self.index = index
            self.category = category
            self.name = name
            self.estimatedTokens = max(0, estimatedTokens)
            self.included = included
        }

        public init?(index: Int, json: JSONValue) {
            guard let rawCategory = json.string("category"),
                  let category = PiContextCategory(rawValue: rawCategory) else {
                return nil
            }
            self.index = index
            self.category = category
            self.name = json.string("name") ?? ""
            self.estimatedTokens = max(0, json.int("estimatedTokens") ?? 0)
            self.included = json.bool("included") ?? true
        }
    }

    public struct Prompt: Equatable, Sendable {
        public var text: String
        public var charCount: Int
        public var byteCount: Int
        public var estimatedTokens: Int
        public var isOverridden: Bool
        public var sections: [PromptSection]
        public var contributions: [PromptContribution]

        public init(
            text: String = "",
            charCount: Int? = nil,
            byteCount: Int? = nil,
            estimatedTokens: Int? = nil,
            isOverridden: Bool = false,
            sections: [PromptSection] = [],
            contributions: [PromptContribution] = []
        ) {
            self.text = text
            self.charCount = charCount ?? text.count
            self.byteCount = byteCount ?? text.utf8.count
            self.estimatedTokens = estimatedTokens ?? max(0, (text.utf8.count + 3) / 4)
            self.isOverridden = isOverridden
            self.sections = sections
            self.contributions = contributions
        }

        public init(json: JSONValue?) {
            let text = json?.string("text") ?? ""
            self.text = text
            self.charCount = max(0, json?.int("charCount") ?? text.count)
            self.byteCount = max(0, json?.int("byteCount") ?? text.utf8.count)
            self.estimatedTokens = max(0, json?.int("estimatedTokens") ?? ((text.utf8.count + 3) / 4))
            self.isOverridden = json?.bool("isOverridden") ?? false
            self.sections = (json?.array("sections") ?? []).enumerated().map { idx, val in
                PromptSection(index: idx, json: val)
            }
            self.contributions = (json?.array("contributions") ?? []).enumerated().compactMap { idx, val in
                PromptContribution(index: idx, json: val)
            }
        }
    }

    public struct ToolEntry: Identifiable, Equatable, Hashable, Sendable {
        public var id: String { name }
        public var name: String
        public var description: String
        public var origin: PiSessionToolOrigin
        public var exposure: PiSessionToolExposure
        public var namespace: String?
        public var isActive: Bool
        public var isHidden: Bool
        public var schemaEstimatedTokens: Int

        public init(
            name: String,
            description: String = "",
            origin: PiSessionToolOrigin = .local,
            exposure: PiSessionToolExposure = .direct,
            namespace: String? = nil,
            isActive: Bool = true,
            isHidden: Bool = false,
            schemaEstimatedTokens: Int = 0
        ) {
            self.name = name
            self.description = description
            self.origin = origin
            self.exposure = exposure
            self.namespace = namespace
            self.isActive = isActive
            self.isHidden = isHidden
            self.schemaEstimatedTokens = max(0, schemaEstimatedTokens)
        }

        public init(json: JSONValue) {
            name = json.string("name") ?? ""
            description = json.string("description") ?? ""
            origin = PiSessionToolOrigin(rawValue: json.string("origin") ?? "") ?? .local
            exposure = PiSessionToolExposure(rawValue: json.string("exposure") ?? "") ?? .direct
            namespace = json.string("namespace")
            isActive = json.bool("isActive") ?? false
            isHidden = json.bool("isHidden") ?? false
            schemaEstimatedTokens = max(0, json.int("schemaEstimatedTokens") ?? 0)
        }
    }

    public struct Tools: Equatable, Sendable {
        public var active: [String]
        public var hidden: [String]
        public var catalog: [ToolEntry]

        public init(active: [String] = [], hidden: [String] = [], catalog: [ToolEntry] = []) {
            self.active = active
            self.hidden = hidden
            self.catalog = catalog
        }

        public init(json: JSONValue?) {
            active = json?.array("active")?.compactMap(\.stringValue) ?? []
            hidden = json?.array("hidden")?.compactMap(\.stringValue) ?? []
            catalog = json?.array("catalog")?.map(ToolEntry.init(json:)) ?? []
        }
    }

    public struct ResourceEntry: Identifiable, Equatable, Hashable, Sendable {
        public var id: String { "\(scope):\(name):\(path)" }
        public var scope: String
        public var source: String?
        public var name: String
        public var path: String

        public init(scope: String, source: String? = nil, name: String, path: String) {
            self.scope = scope
            self.source = source
            self.name = name
            self.path = path
        }

        public init(json: JSONValue) {
            scope = json.string("scope") ?? ""
            source = json.string("source")
            name = json.string("name") ?? ""
            path = json.string("path") ?? ""
        }
    }

    public struct InventoryDiagnostic: Identifiable, Equatable, Hashable, Sendable {
        public var id: String { "\(category):\(message):\(winner ?? ""):\(loser ?? "")" }
        public var category: String
        public var message: String
        public var winner: String?
        public var loser: String?

        public init(category: String, message: String, winner: String? = nil, loser: String? = nil) {
            self.category = category
            self.message = message
            self.winner = winner
            self.loser = loser
        }

        public init(json: JSONValue) {
            category = json.string("category") ?? ""
            message = json.string("message") ?? ""
            winner = json.string("winner")
            loser = json.string("loser")
        }
    }

    public struct Inventory: Equatable, Sendable {
        public var contextFiles: [ResourceEntry]
        public var skills: [ResourceEntry]
        public var prompts: [ResourceEntry]
        public var jsExtensions: [String]
        public var nativePlugins: [String]
        public var diagnostics: [InventoryDiagnostic]

        public init(
            contextFiles: [ResourceEntry] = [],
            skills: [ResourceEntry] = [],
            prompts: [ResourceEntry] = [],
            jsExtensions: [String] = [],
            nativePlugins: [String] = [],
            diagnostics: [InventoryDiagnostic] = []
        ) {
            self.contextFiles = contextFiles
            self.skills = skills
            self.prompts = prompts
            self.jsExtensions = jsExtensions
            self.nativePlugins = nativePlugins
            self.diagnostics = diagnostics
        }

        public init(json: JSONValue?) {
            contextFiles = json?.array("contextFiles")?.map(ResourceEntry.init(json:)) ?? []
            skills = json?.array("skills")?.map(ResourceEntry.init(json:)) ?? []
            prompts = json?.array("prompts")?.map(ResourceEntry.init(json:)) ?? []
            jsExtensions = json?.array("jsExtensions")?.compactMap(\.stringValue) ?? []
            nativePlugins = json?.array("nativePlugins")?.compactMap(\.stringValue) ?? []
            diagnostics = json?.array("diagnostics")?.map(InventoryDiagnostic.init(json:)) ?? []
        }
    }

    public struct PluginDiagnostic: Identifiable, Equatable, Hashable, Sendable {
        public var id: String { "\(pluginId):\(hook):\(message)" }
        public var pluginId: String
        public var hook: String
        public var sourcePath: String?
        public var message: String

        public init(pluginId: String, hook: String, sourcePath: String? = nil, message: String) {
            self.pluginId = pluginId
            self.hook = hook
            self.sourcePath = sourcePath
            self.message = message
        }

        public init(json: JSONValue) {
            pluginId = json.string("pluginId") ?? ""
            hook = json.string("hook") ?? ""
            sourcePath = json.string("sourcePath")
            message = json.string("message") ?? ""
        }
    }

    public struct ResourceDiagnostic: Identifiable, Equatable, Hashable, Sendable {
        public var id: String { "\(kind):\(path ?? source ?? ""):\(message)" }
        public var kind: String
        public var message: String
        public var path: String?
        public var source: String?

        public init(kind: String, message: String, path: String? = nil, source: String? = nil) {
            self.kind = kind
            self.message = message
            self.path = path
            self.source = source
        }

        public init(json: JSONValue) {
            kind = json.string("kind") ?? "warning"
            message = json.string("message") ?? ""
            path = json.string("path")
            source = json.string("source")
        }
    }

    public struct Runtime: Equatable, Sendable {
        public var pluginOrder: [String]
        public var pluginDiagnostics: [PluginDiagnostic]
        public var resourceDiagnostics: [ResourceDiagnostic]
        public var cacheWarmingMode: String
        public var cacheWarmingState: String
        public var cacheWarmingReason: String?

        public init(
            pluginOrder: [String] = [],
            pluginDiagnostics: [PluginDiagnostic] = [],
            resourceDiagnostics: [ResourceDiagnostic] = [],
            cacheWarmingMode: String = "off",
            cacheWarmingState: String = "inactive",
            cacheWarmingReason: String? = nil
        ) {
            self.pluginOrder = pluginOrder
            self.pluginDiagnostics = pluginDiagnostics
            self.resourceDiagnostics = resourceDiagnostics
            self.cacheWarmingMode = cacheWarmingMode
            self.cacheWarmingState = cacheWarmingState
            self.cacheWarmingReason = cacheWarmingReason
        }

        public init(json: JSONValue?) {
            pluginOrder = json?.array("pluginOrder")?.compactMap(\.stringValue) ?? []
            pluginDiagnostics = json?.array("pluginDiagnostics")?.map(PluginDiagnostic.init(json:)) ?? []
            resourceDiagnostics = json?.array("resourceDiagnostics")?.map(ResourceDiagnostic.init(json:)) ?? []
            cacheWarmingMode = json?.string("cacheWarmingMode") ?? "off"
            cacheWarmingState = json?.string("cacheWarmingState") ?? "inactive"
            cacheWarmingReason = json?.string("cacheWarmingReason")
        }
    }

    public var sessionId: String?
    public var sessionFile: String?
    public var sessionName: String?
    public var cwd: String?
    public var prompt: Prompt
    public var tools: Tools
    public var inventory: Inventory
    public var runtime: Runtime

    public init(
        sessionId: String? = nil,
        sessionFile: String? = nil,
        sessionName: String? = nil,
        cwd: String? = nil,
        prompt: Prompt = Prompt(),
        tools: Tools = Tools(),
        inventory: Inventory = Inventory(),
        runtime: Runtime = Runtime()
    ) {
        self.sessionId = sessionId
        self.sessionFile = sessionFile
        self.sessionName = sessionName
        self.cwd = cwd
        self.prompt = prompt
        self.tools = tools
        self.inventory = inventory
        self.runtime = runtime
    }

    public init?(json: JSONValue?) {
        guard let json, case .object = json else { return nil }
        sessionId = json.string("sessionId")
        sessionFile = json.string("sessionFile")
        sessionName = json.string("sessionName")
        cwd = json.string("cwd")
        prompt = Prompt(json: json["prompt"])
        tools = Tools(json: json["tools"])
        inventory = Inventory(json: json["inventory"])
        runtime = Runtime(json: json["runtime"])
    }

    /// Splits a large prompt section into bounded line chunks so scrolling views
    /// can lay out only visible lines instead of one monolithic multi-KB text node.
    public static func chunkLines(_ text: String, maxLinesPerChunk: Int = 28) -> [String] {
        guard !text.isEmpty else { return [] }
        let limit = max(1, maxLinesPerChunk)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.count <= limit {
            return [text]
        }
        var chunks: [String] = []
        chunks.reserveCapacity((lines.count + limit - 1) / limit)
        var start = 0
        while start < lines.count {
            let end = min(start + limit, lines.count)
            chunks.append(lines[start..<end].joined(separator: "\n"))
            start = end
        }
        return chunks
    }
}

// MARK: - Aggregated Session Info Presentation Snapshot

public enum SessionSkillTrigger: String, Equatable, Hashable, Sendable {
    case slashCommand
    case modelRead
}

public struct SessionUsedSkill: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { name }
    public var name: String
    public var path: String?
    public var description: String?
    public var scope: String?
    public var triggers: Set<SessionSkillTrigger>
    public var invocationCount: Int
    public var slashCount: Int
    public var readCount: Int
    public var firstUsedAt: Date?
    public var lastUsedAt: Date?
    public var sourceItemIDs: [String]

    public init(
        name: String,
        path: String? = nil,
        description: String? = nil,
        scope: String? = nil,
        triggers: Set<SessionSkillTrigger> = [],
        invocationCount: Int = 0,
        slashCount: Int = 0,
        readCount: Int = 0,
        firstUsedAt: Date? = nil,
        lastUsedAt: Date? = nil,
        sourceItemIDs: [String] = []
    ) {
        self.name = name
        self.path = path
        self.description = description
        self.scope = scope
        self.triggers = triggers
        self.invocationCount = invocationCount
        self.slashCount = slashCount
        self.readCount = readCount
        self.firstUsedAt = firstUsedAt
        self.lastUsedAt = lastUsedAt
        self.sourceItemIDs = sourceItemIDs
    }
}

public struct SessionLoadedSkill: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { name }
    public var name: String
    public var description: String?
    public var scope: String?
    public var source: String?
    public var path: String?
    public var estimatedTokens: Int?
    public var isUsed: Bool
    public var usageCount: Int
    public var triggers: Set<SessionSkillTrigger>

    public init(
        name: String,
        description: String? = nil,
        scope: String? = nil,
        source: String? = nil,
        path: String? = nil,
        estimatedTokens: Int? = nil,
        isUsed: Bool = false,
        usageCount: Int = 0,
        triggers: Set<SessionSkillTrigger> = []
    ) {
        self.name = name
        self.description = description
        self.scope = scope
        self.source = source
        self.path = path
        self.estimatedTokens = estimatedTokens
        self.isUsed = isUsed
        self.usageCount = usageCount
        self.triggers = triggers
    }
}

public struct SessionToolCallRef: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { nestedCallID.map { "\(itemID)::\($0)" } ?? itemID }
    public var itemID: String
    public var nestedCallID: String?
    public var isSuccess: Bool
    public var isFailure: Bool
    public var isRunning: Bool
    public var durationSeconds: TimeInterval?
    public var timestamp: Date?
    public var summary: String?
    public var filePath: String?
    public var hasDiffCandidate: Bool

    public init(
        itemID: String,
        nestedCallID: String? = nil,
        isSuccess: Bool = true,
        isFailure: Bool = false,
        isRunning: Bool = false,
        durationSeconds: TimeInterval? = nil,
        timestamp: Date? = nil,
        summary: String? = nil,
        filePath: String? = nil,
        hasDiffCandidate: Bool = false
    ) {
        self.itemID = itemID
        self.nestedCallID = nestedCallID
        self.isSuccess = isSuccess
        self.isFailure = isFailure
        self.isRunning = isRunning
        self.durationSeconds = durationSeconds
        self.timestamp = timestamp
        self.summary = summary
        self.filePath = filePath
        self.hasDiffCandidate = hasDiffCandidate
    }
}

public struct SessionToolUsageRow: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { name }
    public var name: String
    public var directCallCount: Int
    public var nestedCallCount: Int
    public var successCount: Int
    public var failureCount: Int
    public var runningCount: Int
    public var totalDurationSeconds: TimeInterval
    public var timedCallCount: Int
    public var origin: PiSessionToolOrigin?
    public var namespace: String?
    public var calls: [SessionToolCallRef]

    public var totalCallCount: Int { directCallCount + nestedCallCount }

    public var averageDurationSeconds: TimeInterval? {
        guard timedCallCount > 0 else { return nil }
        return totalDurationSeconds / Double(timedCallCount)
    }

    public init(
        name: String,
        directCallCount: Int = 0,
        nestedCallCount: Int = 0,
        successCount: Int = 0,
        failureCount: Int = 0,
        runningCount: Int = 0,
        totalDurationSeconds: TimeInterval = 0,
        timedCallCount: Int = 0,
        origin: PiSessionToolOrigin? = nil,
        namespace: String? = nil,
        calls: [SessionToolCallRef] = []
    ) {
        self.name = name
        self.directCallCount = directCallCount
        self.nestedCallCount = nestedCallCount
        self.successCount = successCount
        self.failureCount = failureCount
        self.runningCount = runningCount
        self.totalDurationSeconds = totalDurationSeconds
        self.timedCallCount = timedCallCount
        self.origin = origin
        self.namespace = namespace
        self.calls = calls
    }
}

public enum SessionToolInventoryStatus: String, Equatable, Hashable, Sendable {
    case active
    case hidden
    case undeclaredMcp
    case inactive
}

public struct SessionToolCatalogItem: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { "\(status.rawValue):\(name)" }
    public var name: String
    public var description: String
    public var origin: PiSessionToolOrigin
    public var exposure: PiSessionToolExposure
    public var namespace: String?
    public var status: SessionToolInventoryStatus
    public var schemaEstimatedTokens: Int?
    public var usedCallCount: Int

    public init(
        name: String,
        description: String = "",
        origin: PiSessionToolOrigin = .local,
        exposure: PiSessionToolExposure = .direct,
        namespace: String? = nil,
        status: SessionToolInventoryStatus = .active,
        schemaEstimatedTokens: Int? = nil,
        usedCallCount: Int = 0
    ) {
        self.name = name
        self.description = description
        self.origin = origin
        self.exposure = exposure
        self.namespace = namespace
        self.status = status
        self.schemaEstimatedTokens = schemaEstimatedTokens
        self.usedCallCount = usedCallCount
    }
}

public struct SessionContextFileItem: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { path.isEmpty ? name : path }
    public var name: String
    public var path: String
    public var scope: String?
    public var source: String?
    public var estimatedTokens: Int?

    public init(
        name: String,
        path: String,
        scope: String? = nil,
        source: String? = nil,
        estimatedTokens: Int? = nil
    ) {
        self.name = name
        self.path = path
        self.scope = scope
        self.source = source
        self.estimatedTokens = estimatedTokens
    }
}

public struct SessionCompactionRecord: Identifiable, Equatable, Hashable, Sendable {
    public var id: String
    public var kind: SummaryKind
    public var tokensBefore: Int?
    public var timestamp: Date?

    public init(id: String, kind: SummaryKind, tokensBefore: Int? = nil, timestamp: Date? = nil) {
        self.id = id
        self.kind = kind
        self.tokensBefore = tokensBefore
        self.timestamp = timestamp
    }
}

public struct SessionInfoSnapshot: Equatable, Sendable {
    // Identity & runtime configuration
    public var sessionId: String?
    public var sessionName: String?
    public var sessionFile: String?
    public var cwd: String
    public var modelName: String?
    public var providerName: String?
    public var thinkingLevel: String?
    public var permissionMode: PiPermissionMode?
    public var permissionRules: PiPermissionRuleSet?
    public var steeringMode: String?
    public var followUpMode: String?
    public var autoCompactionEnabled: Bool?
    public var autoRetryEnabled: Bool?
    public var workspace: SessionWorkspaceSnapshot?

    // Counts & metrics
    public var userMessageCount: Int
    public var assistantMessageCount: Int
    public var totalToolCallCount: Int
    public var failedToolCallCount: Int
    public var retryCount: Int
    public var errorCount: Int
    public var compactions: [SessionCompactionRecord]
    public var subagents: [SubagentSessionSummary]
    public var tokens: PiUsage
    public var cost: Double
    public var cacheHitPercent: Int?
    public var contextBudget: ContextBudgetSnapshot?
    public var contextCategoryItems: [PiContextCategory: [PiContextUsageItem]]

    // Prompt & context files
    public var inspect: PiSessionInspect?
    public var contextFiles: [SessionContextFileItem]

    // Skills
    public var usedSkills: [SessionUsedSkill]
    public var loadedSkills: [SessionLoadedSkill]

    // Tools
    public var toolUsage: [SessionToolUsageRow]
    public var toolCatalog: [SessionToolCatalogItem]

    // Prompts, plugins, diagnostics
    public var promptTemplates: [PiSessionInspect.ResourceEntry]
    public var jsExtensions: [String]
    public var nativePlugins: [String]
    public var pluginOrder: [String]
    public var inventoryDiagnostics: [PiSessionInspect.InventoryDiagnostic]
    public var pluginDiagnostics: [PiSessionInspect.PluginDiagnostic]
    public var resourceDiagnostics: [PiSessionInspect.ResourceDiagnostic]

    public var totalDiagnosticsCount: Int {
        inventoryDiagnostics.count + pluginDiagnostics.count + resourceDiagnostics.count
    }

    public static func build(
        inspect: PiSessionInspect?,
        state: PiSessionState?,
        stats: PiSessionStats?,
        budget: ContextBudgetSnapshot?,
        commands: [PiCommand],
        items: [TranscriptItem],
        subagents: [SubagentSessionSummary],
        projectPath: String,
        fallbackSessionId: String? = nil,
        fallbackSessionFile: String? = nil,
        fallbackSessionName: String? = nil,
        modelDisplayName: String? = nil,
        permissionMode: PiPermissionMode? = nil,
        permissionRules: PiPermissionRuleSet? = nil
    ) -> SessionInfoSnapshot {
        // 1. Context budget category items map
        var categoryItems: [PiContextCategory: [PiContextUsageItem]] = [:]
        if let rawCategories = stats?.contextBudget?.request.categories {
            for cat in rawCategories {
                categoryItems[cat.category, default: []].append(contentsOf: cat.items)
            }
        }

        // Token lookup maps from contextBudget items
        var toolBudgetTokens: [String: Int] = [:]
        var mcpToolNamesFromBudget: Set<String> = []
        for item in categoryItems[.systemTools] ?? [] {
            toolBudgetTokens[item.name] = item.tokens
        }
        for item in categoryItems[.mcpTools] ?? [] {
            toolBudgetTokens[item.name] = item.tokens
            mcpToolNamesFromBudget.insert(item.name)
        }

        var skillBudgetTokens: [String: Int] = [:]
        for item in categoryItems[.skills] ?? [] {
            skillBudgetTokens[item.name] = item.tokens
        }

        var memoryBudgetTokens: [String: Int] = [:]
        for item in categoryItems[.memoryFiles] ?? [] {
            memoryBudgetTokens[item.name] = item.tokens
        }

        // 2. Build catalog metadata index for skills (inspect inventory + get_commands)
        struct SkillMeta {
            var name: String
            var description: String?
            var scope: String?
            var source: String?
            var path: String?
        }

        var skillMetaByName: [String: SkillMeta] = [:]
        var skillNameByNormalizedPath: [String: String] = [:]

        func normalizePath(_ raw: String) -> String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return "" }
            if trimmed.hasPrefix("/") {
                return (trimmed as NSString).standardizingPath
            }
            if !projectPath.isEmpty {
                return ((projectPath as NSString).appendingPathComponent(trimmed) as NSString).standardizingPath
            }
            return (trimmed as NSString).standardizingPath
        }

        if let invSkills = inspect?.inventory.skills {
            for entry in invSkills where !entry.name.isEmpty {
                let norm = normalizePath(entry.path)
                skillMetaByName[entry.name] = SkillMeta(
                    name: entry.name,
                    description: nil,
                    scope: entry.scope.isEmpty ? nil : entry.scope,
                    source: entry.source,
                    path: entry.path.isEmpty ? nil : entry.path
                )
                if !norm.isEmpty {
                    skillNameByNormalizedPath[norm] = entry.name
                }
            }
        }

        for cmd in commands where cmd.source == .skill {
            let cleanName = stripSkillPrefix(cmd.name)
            guard !cleanName.isEmpty else { continue }
            var meta = skillMetaByName[cleanName] ?? SkillMeta(name: cleanName)
            if meta.description == nil, !cmd.description.isEmpty {
                meta.description = cmd.description
            }
            if meta.scope == nil, let loc = cmd.location, !loc.isEmpty {
                meta.scope = loc
            }
            if meta.path == nil, let path = cmd.path, !path.isEmpty {
                meta.path = path
            }
            skillMetaByName[cleanName] = meta
            if let path = meta.path {
                let norm = normalizePath(path)
                if !norm.isEmpty {
                    skillNameByNormalizedPath[norm] = cleanName
                }
            }
        }

        // Also ensure any skill appearing in contextBudget[.skills] is listed
        for item in categoryItems[.skills] ?? [] where !item.name.isEmpty {
            if skillMetaByName[item.name] == nil {
                skillMetaByName[item.name] = SkillMeta(name: item.name)
            }
        }

        // 3. Build tool metadata index from inspect catalog
        var inspectToolByName: [String: PiSessionInspect.ToolEntry] = [:]
        for entry in inspect?.tools.catalog ?? [] where !entry.name.isEmpty {
            inspectToolByName[entry.name] = entry
        }

        // 4. Scan transcript items for skills, tools, compactions, retries, errors
        var usedSkillsByName: [String: SessionUsedSkill] = [:]

        func recordUsedSkill(
            name: String,
            path: String?,
            trigger: SessionSkillTrigger,
            timestamp: Date?,
            itemID: String
        ) {
            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty else { return }
            let meta = skillMetaByName[trimmedName]
            var entry = usedSkillsByName[trimmedName] ?? SessionUsedSkill(
                name: trimmedName,
                path: path ?? meta?.path,
                description: meta?.description,
                scope: meta?.scope
            )
            if entry.path == nil, let resolvedPath = path ?? meta?.path, !resolvedPath.isEmpty {
                entry.path = resolvedPath
            }
            if entry.description == nil { entry.description = meta?.description }
            if entry.scope == nil { entry.scope = meta?.scope }
            entry.triggers.insert(trigger)
            entry.invocationCount += 1
            switch trigger {
            case .slashCommand: entry.slashCount += 1
            case .modelRead: entry.readCount += 1
            }
            if let timestamp {
                if let first = entry.firstUsedAt {
                    if timestamp < first { entry.firstUsedAt = timestamp }
                } else {
                    entry.firstUsedAt = timestamp
                }
                if let last = entry.lastUsedAt {
                    if timestamp > last { entry.lastUsedAt = timestamp }
                } else {
                    entry.lastUsedAt = timestamp
                }
            }
            if !entry.sourceItemIDs.contains(itemID) {
                entry.sourceItemIDs.append(itemID)
            }
            usedSkillsByName[trimmedName] = entry
        }

        func detectSkillFromReadPath(_ rawPath: String?, timestamp: Date?, itemID: String) {
            guard let rawPath, !rawPath.isEmpty else { return }
            let norm = normalizePath(rawPath)
            if let matchedName = skillNameByNormalizedPath[norm] {
                recordUsedSkill(
                    name: matchedName,
                    path: rawPath,
                    trigger: .modelRead,
                    timestamp: timestamp,
                    itemID: itemID
                )
                return
            }
            let fileName = (norm as NSString).lastPathComponent
            if fileName.caseInsensitiveCompare("SKILL.md") == .orderedSame {
                let parentName = ((norm as NSString).deletingLastPathComponent as NSString).lastPathComponent
                if !parentName.isEmpty && parentName != "/" && parentName != "." {
                    recordUsedSkill(
                        name: parentName,
                        path: rawPath,
                        trigger: .modelRead,
                        timestamp: timestamp,
                        itemID: itemID
                    )
                }
            }
        }

        var toolRowsByName: [String: SessionToolUsageRow] = [:]

        func resolveToolOriginAndNamespace(_ name: String) -> (PiSessionToolOrigin?, String?) {
            if let entry = inspectToolByName[name] {
                return (entry.origin, entry.namespace)
            }
            if mcpToolNamesFromBudget.contains(name) {
                return (.mcp, nil)
            }
            if toolBudgetTokens[name] != nil {
                return (.local, nil)
            }
            return (nil, nil)
        }

        func recordToolCall(
            name: String,
            isNested: Bool,
            isSuccess: Bool,
            isFailure: Bool,
            isRunning: Bool,
            durationSeconds: TimeInterval?,
            timestamp: Date?,
            itemID: String,
            nestedCallID: String?,
            summary: String?,
            filePath: String?,
            hasDiffCandidate: Bool
        ) {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            var row = toolRowsByName[trimmed] ?? {
                let (origin, ns) = resolveToolOriginAndNamespace(trimmed)
                return SessionToolUsageRow(name: trimmed, origin: origin, namespace: ns)
            }()
            if isNested {
                row.nestedCallCount += 1
            } else {
                row.directCallCount += 1
            }
            if isFailure {
                row.failureCount += 1
            } else if isRunning {
                row.runningCount += 1
            } else if isSuccess {
                row.successCount += 1
            }
            if let durationSeconds, durationSeconds.isFinite, durationSeconds >= 0 {
                row.totalDurationSeconds += durationSeconds
                row.timedCallCount += 1
            }
            row.calls.append(SessionToolCallRef(
                itemID: itemID,
                nestedCallID: nestedCallID,
                isSuccess: isSuccess,
                isFailure: isFailure,
                isRunning: isRunning,
                durationSeconds: durationSeconds,
                timestamp: timestamp,
                summary: summary,
                filePath: filePath,
                hasDiffCandidate: hasDiffCandidate
            ))
            toolRowsByName[trimmed] = row
        }

        var userCountFromItems = 0
        var assistantCountFromItems = 0
        var directToolCallsFromItems = 0
        var failedToolCalls = 0
        var retryCount = 0
        var errorCount = 0
        var compactions: [SessionCompactionRecord] = []

        for item in items {
            switch item.kind {
            case .user:
                userCountFromItems += 1
                for invocation in extractSkillInvocations(from: item.text) {
                    recordUsedSkill(
                        name: invocation.name,
                        path: invocation.location,
                        trigger: .slashCommand,
                        timestamp: item.timestamp,
                        itemID: item.id
                    )
                }

            case .assistant:
                assistantCountFromItems += 1

            case .toolCall:
                directToolCallsFromItems += 1
                let toolName = item.toolName ?? "tool"
                let isFailure = item.toolStatus == .failure
                let isRunning = item.toolStatus == .running || item.toolStatus == .pending
                let isSuccess = item.toolStatus == .success
                if isFailure { failedToolCalls += 1 }
                let callSummary = item.toolFileDisplayName ?? item.commandText.map {
                    let trimmed = $0.trimmingCharacters(in: .whitespacesAndNewlines)
                    return trimmed.count > 72 ? String(trimmed.prefix(72)) + "…" : trimmed
                }
                recordToolCall(
                    name: toolName,
                    isNested: false,
                    isSuccess: isSuccess,
                    isFailure: isFailure,
                    isRunning: isRunning,
                    durationSeconds: item.duration,
                    timestamp: item.timestamp,
                    itemID: item.id,
                    nestedCallID: nil,
                    summary: callSummary,
                    filePath: item.toolFilePath,
                    hasDiffCandidate: isDiffCandidateTool(toolName) || item.toolDetails?.string("diff") != nil
                )

                if isReadLikeTool(toolName) {
                    detectSkillFromReadPath(item.toolFilePath, timestamp: item.timestamp, itemID: item.id)
                }

                // Also inspect nested calls inside codemode / fabric_exec
                for nested in item.nestedCalls {
                    let nFailure = nested.status == .error
                    let nRunning = nested.status == .running
                    let nSuccess = nested.status == .ok
                    let nDuration = nested.durationMs.map { $0 / 1000.0 }
                    let nPath = extractPathFromArgs(nested.args)
                    let nSummary = nPath.map { ($0 as NSString).lastPathComponent }
                    recordToolCall(
                        name: nested.name,
                        isNested: true,
                        isSuccess: nSuccess,
                        isFailure: nFailure,
                        isRunning: nRunning,
                        durationSeconds: nDuration,
                        timestamp: item.timestamp,
                        itemID: item.id,
                        nestedCallID: nested.id,
                        summary: nSummary,
                        filePath: nPath,
                        hasDiffCandidate: nested.diff != nil || isDiffCandidateTool(nested.name)
                    )
                    if isReadLikeTool(nested.name) {
                        detectSkillFromReadPath(
                            nPath,
                            timestamp: item.timestamp,
                            itemID: item.id
                        )
                    }
                }

            case .compaction:
                compactions.append(SessionCompactionRecord(
                    id: item.id,
                    kind: item.summaryKind ?? .compaction,
                    tokensBefore: item.summaryTokensBefore,
                    timestamp: item.timestamp
                ))

            case .retry:
                retryCount += 1

            case .error:
                errorCount += 1

            case .thinking, .toolResult, .system, .subagentEvent, .turnDuration:
                break
            }
        }

        // 5. Sort used skills & build loaded skills list
        let usedSkills = usedSkillsByName.values.sorted { lhs, rhs in
            if lhs.invocationCount != rhs.invocationCount {
                return lhs.invocationCount > rhs.invocationCount
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        let loadedSkills: [SessionLoadedSkill] = skillMetaByName.values
            .map { meta in
                let used = usedSkillsByName[meta.name]
                let budgetTokens = skillBudgetTokens[meta.name]
                    ?? inspect?.prompt.contributions.first(where: {
                        $0.category == .skills && $0.name == meta.name
                    })?.estimatedTokens
                return SessionLoadedSkill(
                    name: meta.name,
                    description: meta.description,
                    scope: meta.scope,
                    source: meta.source,
                    path: meta.path,
                    estimatedTokens: budgetTokens,
                    isUsed: used != nil,
                    usageCount: used?.invocationCount ?? 0,
                    triggers: used?.triggers ?? []
                )
            }
            .sorted { lhs, rhs in
                if lhs.isUsed != rhs.isUsed { return lhs.isUsed }
                if lhs.usageCount != rhs.usageCount { return lhs.usageCount > rhs.usageCount }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }

        // 6. Sort tool usage rows
        let toolUsage = toolRowsByName.values.sorted { lhs, rhs in
            if lhs.totalCallCount != rhs.totalCallCount {
                return lhs.totalCallCount > rhs.totalCallCount
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        // 7. Build tool inventory (from inspect catalog + contextBudget fallback)
        var catalogItems: [SessionToolCatalogItem] = []
        var seenCatalogNames: Set<String> = []
        let undeclaredMcpSet = Set(stats?.contextBudget?.request.undeclaredMcpTools ?? [])

        for entry in inspect?.tools.catalog ?? [] {
            seenCatalogNames.insert(entry.name)
            let status: SessionToolInventoryStatus
            if entry.isActive && !entry.isHidden {
                status = .active
            } else if entry.isHidden {
                status = .hidden
            } else if undeclaredMcpSet.contains(entry.name) {
                status = .undeclaredMcp
            } else {
                status = .inactive
            }
            let usedCount = toolRowsByName[entry.name]?.totalCallCount ?? 0
            catalogItems.append(SessionToolCatalogItem(
                name: entry.name,
                description: entry.description,
                origin: entry.origin,
                exposure: entry.exposure,
                namespace: entry.namespace,
                status: status,
                schemaEstimatedTokens: entry.schemaEstimatedTokens > 0
                    ? entry.schemaEstimatedTokens
                    : toolBudgetTokens[entry.name],
                usedCallCount: usedCount
            ))
        }

        // Fallback when `get_session_inspect` is unavailable (older pi or offline history):
        // populate catalog from contextBudget `.systemTools` / `.mcpTools` / `undeclaredMcpTools`.
        if catalogItems.isEmpty {
            for item in categoryItems[.systemTools] ?? [] where !item.name.isEmpty && seenCatalogNames.insert(item.name).inserted {
                catalogItems.append(SessionToolCatalogItem(
                    name: item.name,
                    origin: .local,
                    exposure: .direct,
                    status: .active,
                    schemaEstimatedTokens: item.tokens,
                    usedCallCount: toolRowsByName[item.name]?.totalCallCount ?? 0
                ))
            }
            for item in categoryItems[.mcpTools] ?? [] where !item.name.isEmpty && seenCatalogNames.insert(item.name).inserted {
                catalogItems.append(SessionToolCatalogItem(
                    name: item.name,
                    origin: .mcp,
                    exposure: .direct,
                    status: .active,
                    schemaEstimatedTokens: item.tokens,
                    usedCallCount: toolRowsByName[item.name]?.totalCallCount ?? 0
                ))
            }
        }
        for name in (stats?.contextBudget?.request.undeclaredMcpTools ?? []) where !name.isEmpty && seenCatalogNames.insert(name).inserted {
            catalogItems.append(SessionToolCatalogItem(
                name: name,
                origin: .mcp,
                exposure: .deferred,
                status: .undeclaredMcp,
                schemaEstimatedTokens: nil,
                usedCallCount: toolRowsByName[name]?.totalCallCount ?? 0
            ))
        }

        catalogItems.sort { lhs, rhs in
            if lhs.usedCallCount != rhs.usedCallCount {
                return lhs.usedCallCount > rhs.usedCallCount
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        // 8. Context files (AGENTS.md / CLAUDE.md etc.)
        var contextFiles: [SessionContextFileItem] = []
        var seenContextPaths: Set<String> = []
        for entry in inspect?.inventory.contextFiles ?? [] {
            let key = entry.path.isEmpty ? entry.name : normalizePath(entry.path)
            guard seenContextPaths.insert(key).inserted else { continue }
            let estimated = memoryBudgetTokens[entry.path]
                ?? memoryBudgetTokens[entry.name]
                ?? memoryBudgetTokens[(entry.path as NSString).lastPathComponent]
                ?? inspect?.prompt.contributions.first(where: {
                    $0.category == .memoryFiles && ($0.name == entry.path || $0.name == entry.name || $0.name.hasSuffix("/" + entry.name))
                })?.estimatedTokens
            contextFiles.append(SessionContextFileItem(
                name: entry.name.isEmpty ? (entry.path as NSString).lastPathComponent : entry.name,
                path: entry.path,
                scope: entry.scope.isEmpty ? nil : entry.scope,
                source: entry.source,
                estimatedTokens: estimated
            ))
        }
        if contextFiles.isEmpty {
            for item in categoryItems[.memoryFiles] ?? [] where !item.name.isEmpty {
                let isPath = item.name.contains("/")
                contextFiles.append(SessionContextFileItem(
                    name: isPath ? (item.name as NSString).lastPathComponent : item.name,
                    path: isPath ? item.name : "",
                    estimatedTokens: item.tokens
                ))
            }
        }

        // 9. Prompt templates (inventory + commands fallback)
        var promptTemplates = inspect?.inventory.prompts ?? []
        if promptTemplates.isEmpty {
            promptTemplates = commands
                .filter { $0.source == .prompt }
                .map { cmd in
                    PiSessionInspect.ResourceEntry(
                        scope: cmd.location ?? "",
                        source: nil,
                        name: cmd.name,
                        path: cmd.path ?? ""
                    )
                }
        }

        // 10. Cache hit rate & tokens
        let tokens = stats?.tokens ?? .zero
        let totalInput = max(0, tokens.input) + max(0, tokens.cacheRead) + max(0, tokens.cacheWrite)
        let cacheHitPercent: Int? = (totalInput > 0 && tokens.cacheRead > 0)
            ? min(max(Int((Double(tokens.cacheRead) / Double(totalInput) * 100.0).rounded()), 0), 100)
            : nil

        let sortedSubagents = subagents.sorted { lhs, rhs in
            let lDate = lhs.updatedAt ?? lhs.createdAt ?? .distantPast
            let rDate = rhs.updatedAt ?? rhs.createdAt ?? .distantPast
            return lDate > rDate
        }

        return SessionInfoSnapshot(
            sessionId: inspect?.sessionId ?? state?.sessionId ?? stats?.sessionId ?? fallbackSessionId,
            sessionName: inspect?.sessionName ?? state?.sessionName ?? fallbackSessionName,
            sessionFile: inspect?.sessionFile ?? state?.sessionFile ?? stats?.sessionFile ?? fallbackSessionFile,
            cwd: inspect?.cwd ?? projectPath,
            modelName: modelDisplayName ?? state?.model?.displayName ?? stats?.contextBudget?.request.model,
            providerName: state?.model?.provider,
            thinkingLevel: state?.thinkingLevel,
            permissionMode: permissionMode ?? state?.permissionMode,
            permissionRules: permissionRules ?? state?.permissionRules,
            steeringMode: state?.steeringMode,
            followUpMode: state?.followUpMode,
            autoCompactionEnabled: state?.autoCompactionEnabled,
            autoRetryEnabled: state?.autoRetryEnabled,
            workspace: state?.workspace,
            userMessageCount: max(stats?.userMessages ?? 0, userCountFromItems),
            assistantMessageCount: max(stats?.assistantMessages ?? 0, assistantCountFromItems),
            totalToolCallCount: max(stats?.toolCalls ?? 0, directToolCallsFromItems),
            failedToolCallCount: failedToolCalls,
            retryCount: retryCount,
            errorCount: errorCount,
            compactions: compactions,
            subagents: sortedSubagents,
            tokens: tokens,
            cost: stats?.cost ?? 0,
            cacheHitPercent: cacheHitPercent,
            contextBudget: budget,
            contextCategoryItems: categoryItems,
            inspect: inspect,
            contextFiles: contextFiles,
            usedSkills: usedSkills,
            loadedSkills: loadedSkills,
            toolUsage: toolUsage,
            toolCatalog: catalogItems,
            promptTemplates: promptTemplates,
            jsExtensions: inspect?.inventory.jsExtensions ?? [],
            nativePlugins: inspect?.inventory.nativePlugins ?? [],
            pluginOrder: inspect?.runtime.pluginOrder ?? [],
            inventoryDiagnostics: inspect?.inventory.diagnostics ?? [],
            pluginDiagnostics: inspect?.runtime.pluginDiagnostics ?? [],
            resourceDiagnostics: inspect?.runtime.resourceDiagnostics ?? []
        )
    }

    // MARK: - Helpers

    private static func stripSkillPrefix(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("/") { value.removeFirst() }
        if value.hasPrefix("skill:") {
            value = String(value.dropFirst("skill:".count))
        }
        return value
    }

    private static func isReadLikeTool(_ toolName: String) -> Bool {
        let lower = toolName.lowercased()
        return lower == "read"
            || lower == "read_file"
            || lower == "view_file"
            || lower.hasSuffix(".read")
            || lower.hasSuffix(":read")
            || lower.hasSuffix("_read")
    }

    private static func isDiffCandidateTool(_ toolName: String) -> Bool {
        let lower = toolName.lowercased()
        return lower == "edit"
            || lower == "write"
            || lower == "write_file"
            || lower == "edit_file"
            || lower == "create_file"
            || lower == "apply_patch"
            || lower == "hashline_edit"
            || lower.hasSuffix(".edit")
            || lower.hasSuffix(".write")
            || lower.hasSuffix("_edit")
            || lower.hasSuffix("_write")
    }

    private static func extractPathFromArgs(_ args: JSONValue?) -> String? {
        for key in ["file_path", "path", "filePath", "target_file"] {
            if let path = args?.string(key), !path.isEmpty { return path }
        }
        return nil
    }

    /// Extracts `<skill name="..." location="...">` or `<skill name="...">` tags
    /// emitted by `pi-plugin-skills` when the user invokes `/skill:<name>`.
    public static func extractSkillInvocations(from text: String) -> [(name: String, location: String?)] {
        guard text.contains("<skill ") else { return [] }
        let ns = text as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        guard let regex = Self.skillTagRegex else { return [] }
        var results: [(String, String?)] = []
        for match in regex.matches(in: text, range: fullRange) {
            guard match.numberOfRanges >= 2 else { continue }
            let attrs = ns.substring(with: match.range(at: 1))
            guard let name = extractXMLAttribute("name", from: attrs), !name.isEmpty else { continue }
            let location = extractXMLAttribute("location", from: attrs)
            results.append((name, location))
        }
        return results
    }

    private static let skillTagRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"<skill\s+([^>]+)>"#,
        options: []
    )

    private static func extractXMLAttribute(_ attribute: String, from attrs: String) -> String? {
        let pattern = #"\b"# + NSRegularExpression.escapedPattern(for: attribute) + #"\s*=\s*"([^"]*)""#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let ns = attrs as NSString
        guard let match = regex.firstMatch(in: attrs, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 2 else {
            return nil
        }
        return ns.substring(with: match.range(at: 1))
    }
}
