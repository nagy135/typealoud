import Foundation

struct Catalog {
    struct Model: Identifiable {
        let id: String
        let family: String
        let version: String
        let name: String

        init(_ id: String) {
            self.id = id
            if let match = id.wholeMatch(of: /claude-([a-z]+)-([0-9]+)(?:-([0-9]{1,3}))?(?:-[0-9]{8})?/) {
                family = String(match.1)
                version = String(match.2) + (match.3.map { "." + $0 } ?? "")
                name = "Claude \(family.capitalized) \(version)"
            } else if let match = id.wholeMatch(of: /gpt-([0-9]+(?:\.[0-9]+)?)(?:-(.+))?/) {
                family = String(match.2 ?? "gpt")
                version = String(match.1)
                name = "GPT-\(version)" + (match.2.map { " " + $0.capitalized } ?? "")
            } else {
                family = id
                version = ""
                name = id.replacingOccurrences(of: "-", with: " ").capitalized
                    .replacingOccurrences(of: "Gpt ", with: "GPT ")
            }
        }
    }

    private let claude: [Model]
    private let codex: [Model]

    init(claude: [String], codex: [String]) {
        self.claude = Self.latest(claude)
        self.codex = Self.latest(codex)
    }

    private static func latest(_ ids: [String]) -> [Model] {
        var result: [Model] = []
        for model in ids.map(Model.init) {
            if let index = result.firstIndex(where: { $0.family == model.family }) {
                if model.version.compare(result[index].version, options: .numeric) == .orderedDescending {
                    result[index] = model
                }
            } else {
                result.append(model)
            }
        }
        return result
    }

    func models(_ provider: Provider) -> [Model] {
        switch provider {
        case .none: []
        case .claude: claude
        case .codex: codex
        }
    }

    // Resolve saved aliases and superseded IDs the same way in Settings and at cleanup.
    func selection(_ preferences: Preferences) -> String {
        let choices = models(preferences.provider)
        let saved = preferences.profile.model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let family = Model(saved).family
        if let match = choices.first(where: { $0.family == family }) { return match.id }
        if preferences.provider == .claude, let sonnet = choices.first(where: { $0.family == "sonnet" }) {
            return sonnet.id
        }
        return choices.first?.id ?? ""
    }

    static func local() -> Catalog {
        let env = ProcessInfo.processInfo.environment
        let claude = env["CLAUDE_CONFIG_DIR"].map { URL(filePath: $0) } ?? URL.homeDirectory.appending(path: ".claude")
        let codex = env["CODEX_HOME"].map { URL(filePath: $0) } ?? URL.homeDirectory.appending(path: ".codex")
        return load(claude: claude, codex: codex)
    }

    static func load(claude: URL, codex: URL) -> Catalog {
        // Use the last known versions before a signed-in CLI has populated its cache.
        let claudeIDs = claudeModels(in: claude.appending(path: "cache/model-catalog"))
            ?? ["claude-sonnet-5-5", "claude-opus-5-5", "claude-haiku-5-5", "claude-fable-5-2"]
        let codexIDs = codexModels(at: codex.appending(path: "models_cache.json"))
            ?? ["gpt-6.3-astra", "gpt-6.2-sol", "gpt-6.1-terra", "gpt-6-luna"]
        return Catalog(claude: claudeIDs, codex: codexIDs)
    }

    private static func claudeModels(in directory: URL) -> [String]? {
        struct Cache: Decodable {
            struct Entry: Decodable { let id: String }
            struct Config: Decodable { let models: [Entry] }
            struct Content: Decodable { let config: Config }
            let catalog: Content
        }
        let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
        func date(_ file: URL) -> Date {
            (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }
        let catalogs = (files ?? []).filter { $0.lastPathComponent.hasSuffix("-cc.json") }
        for file in catalogs.sorted(by: { date($0) > date($1) }) {
            if let data = try? Data(contentsOf: file),
               let cache = try? JSONDecoder().decode(Cache.self, from: data),
               !cache.catalog.config.models.isEmpty {
                return cache.catalog.config.models.map(\.id)
            }
        }
        return nil
    }

    private static func codexModels(at file: URL) -> [String]? {
        struct Cache: Decodable {
            struct Entry: Decodable { let slug: String; let visibility: String? }
            let models: [Entry]
        }
        guard let data = try? Data(contentsOf: file),
              let cache = try? JSONDecoder().decode(Cache.self, from: data) else { return nil }
        // These standalone models also support cleanup by explicit ID.
        let models = cache.models.filter {
            $0.visibility != "hide" || $0.slug == "gpt-reserve" || $0.slug == "codex-auto-review"
        }
        return models.isEmpty ? nil : models.map(\.slug)
    }
}
