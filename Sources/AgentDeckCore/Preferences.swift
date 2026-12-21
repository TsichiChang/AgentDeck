import Foundation

private let legacyTemporaryShortcutSlotCount = 6

public struct DeckCommand: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID = UUID()
    public var title: String
    public var prompt: String

    public init(id: UUID = UUID(), title: String, prompt: String) {
        self.id = id
        self.title = title
        self.prompt = prompt
    }

    public static let defaults = [
        DeckCommand(title: "Code Review", prompt: "Review the current changes. Report correctness issues and suggested fixes; do not modify files."),
        DeckCommand(title: "运行测试", prompt: "Run the project's relevant existing tests and report the results."),
        DeckCommand(title: "解释代码", prompt: "Explain the current implementation and any important trade-offs."),
        DeckCommand(title: "总结进度", prompt: "Summarize the current progress, blockers, and next steps."),
        DeckCommand(title: "检查差异", prompt: "Summarize the current code changes and any missing verification without modifying files."),
        DeckCommand(title: "诊断问题", prompt: "Investigate the current issue and explain the likely cause. Ask before making consequential changes."),
        DeckCommand(title: "整理计划", prompt: "Propose a concise implementation plan for the current task. Do not execute it yet.")
    ]
}

public struct DeckProfile: Codable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    public var commands: [DeckCommand]
    public var colors: [String: String]
    public var ambientEnabled: Bool = true
    public var lighting: AmbientLightingConfig?

    private enum CodingKeys: String, CodingKey {
        case id, name, commands, colors, ambientEnabled, lighting
    }

    private enum LegacyCodingKeys: String, CodingKey {
        case followSlot
    }

    public init(
        id: UUID = UUID(),
        name: String,
        commands: [DeckCommand],
        colors: [String: String],
        ambientEnabled: Bool = true,
        lighting: AmbientLightingConfig?
    ) {
        self.id = id
        self.name = name
        self.commands = commands
        self.colors = colors
        self.ambientEnabled = ambientEnabled
        self.lighting = lighting
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try values.decode(String.self, forKey: .name)
        commands = try values.decodeIfPresent([DeckCommand].self, forKey: .commands) ?? DeckCommand.defaults
        colors = try values.decodeIfPresent([String: String].self, forKey: .colors) ?? [:]
        if let explicitAmbient = try values.decodeIfPresent(Bool.self, forKey: .ambientEnabled) {
            ambientEnabled = explicitAmbient
        } else {
            let legacy = try decoder.container(keyedBy: LegacyCodingKeys.self)
            if let legacySlot = try legacy.decodeIfPresent(Int.self, forKey: .followSlot) {
                ambientEnabled = (legacySlot != -1)
            } else {
                ambientEnabled = true
            }
        }
        lighting = try values.decodeIfPresent(AmbientLightingConfig.self, forKey: .lighting)
    }

    public func matches(_ preferences: DeckPreferences) -> Bool {
        guard colors == preferences.colors,
              ambientEnabled == preferences.ambientEnabled,
              commands.count == preferences.commands.count else { return false }
        for (lhs, rhs) in zip(commands, preferences.commands) {
            if lhs.title != rhs.title || lhs.prompt != rhs.prompt { return false }
        }
        return (lighting ?? .standard).normalized() == preferences.lighting.normalized()
    }
}

public enum MenuBarDisplayStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case smartCount
    case statusDot
    case iconOnly

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .smartCount: "图标与计数"
        case .statusDot: "图标与光点"
        case .iconOnly: "极简图标"
        }
    }

    public var subtitle: String {
        switch self {
        case .smartCount: "状态光点与活跃数量"
        case .statusDot: "仅显示状态光点"
        case .iconOnly: "纯单色图标，最省空间"
        }
    }
}

public struct DeckPreferences: Codable, Sendable {
    public var projects: [DeckProject]
    /// `nil` = auto-detect local T3 installation; `true` / `false` = manual user override.
    public var t3IntegrationEnabled: Bool? = nil
    public var watchAllT3Projects: Bool = true
    public var liveSlotOrder: Bool = true
    public var commands: [DeckCommand] = DeckCommand.defaults
    public var favorites: Set<String> = []
    public var ambientEnabled: Bool = true
    public var refreshSeconds: Double = 5
    public var globalHotkeys: Bool = false
    public var notifications: Bool = false
    public var nativeAmbient: Bool = false
    public var menuBarStyle: MenuBarDisplayStyle = .smartCount
    public var openWindowOnLaunch: Bool = true
    public var colors: [String: String] = [:]
    public var lighting: AmbientLightingConfig = .standard
    public var profiles: [DeckProfile] = []
    /// Temporary workspace shortcut bindings retained until Ticket #6 replaces fixed hotkeys with `0…N` Anchors.
    public var slotProjects: [String: UUID] = [:]
    public static let refreshIntervals: [Double] = [3, 5, 10, 30]
    public static func initial(project: String?) -> Self { .init(projects: project.map { [DeckProject(path: $0)] } ?? []) }

    public init(projects: [DeckProject]) {
        self.projects = projects
    }

    public func isT3Enabled(detectedAvailable: Bool) -> Bool {
        t3IntegrationEnabled ?? detectedAvailable
    }

    public func slotProjectID(at index: Int) -> UUID? {
        guard (0..<legacyTemporaryShortcutSlotCount).contains(index) else { return nil }
        return slotProjects[String(index + 1)]
    }

    public func slotProject(at index: Int) -> DeckProject? {
        guard let id = slotProjectID(at: index) else { return nil }
        return projects.first { $0.id == id }
    }

    public var indexedSlotProjects: [Int: UUID] {
        var mapped: [Int: UUID] = [:]
        for index in 0..<legacyTemporaryShortcutSlotCount {
            if let id = slotProjectID(at: index) { mapped[index] = id }
        }
        return mapped
    }
}

// Older settings files may omit subsequently introduced fields or carry retired keys such as `followSlot`.
extension DeckPreferences {
    private enum LegacyCodingKeys: String, CodingKey {
        case followSlot
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        projects = try values.decodeIfPresent([DeckProject].self, forKey: .projects) ?? []
        t3IntegrationEnabled = try values.decodeIfPresent(Bool.self, forKey: .t3IntegrationEnabled)
        watchAllT3Projects = try values.decodeIfPresent(Bool.self, forKey: .watchAllT3Projects) ?? true
        liveSlotOrder = try values.decodeIfPresent(Bool.self, forKey: .liveSlotOrder) ?? true
        commands = try values.decodeIfPresent([DeckCommand].self, forKey: .commands) ?? DeckCommand.defaults
        favorites = try values.decodeIfPresent(Set<String>.self, forKey: .favorites) ?? []
        if let explicitAmbient = try values.decodeIfPresent(Bool.self, forKey: .ambientEnabled) {
            ambientEnabled = explicitAmbient
        } else {
            let legacy = try decoder.container(keyedBy: LegacyCodingKeys.self)
            if let legacySlot = try legacy.decodeIfPresent(Int.self, forKey: .followSlot) {
                ambientEnabled = (legacySlot != -1)
            } else {
                ambientEnabled = true
            }
        }
        refreshSeconds = try values.decodeIfPresent(Double.self, forKey: .refreshSeconds) ?? 5
        globalHotkeys = try values.decodeIfPresent(Bool.self, forKey: .globalHotkeys) ?? false
        notifications = try values.decodeIfPresent(Bool.self, forKey: .notifications) ?? false
        nativeAmbient = try values.decodeIfPresent(Bool.self, forKey: .nativeAmbient) ?? false
        menuBarStyle = try values.decodeIfPresent(MenuBarDisplayStyle.self, forKey: .menuBarStyle) ?? .smartCount
        openWindowOnLaunch = try values.decodeIfPresent(Bool.self, forKey: .openWindowOnLaunch) ?? true
        colors = try values.decodeIfPresent([String: String].self, forKey: .colors) ?? [:]
        lighting = try values.decodeIfPresent(AmbientLightingConfig.self, forKey: .lighting) ?? .standard
        profiles = try values.decodeIfPresent([DeckProfile].self, forKey: .profiles) ?? []
        slotProjects = try values.decodeIfPresent([String: UUID].self, forKey: .slotProjects) ?? [:]
    }
}

public enum PreferenceEdit {
    case addProject(String), removeProject(UUID), toggleFavorite(String)
    case t3IntegrationEnabled(Bool?)
    case watchAllT3Projects(Bool), liveSlotOrder(Bool)
    case bindSlotProject(Int, UUID?), clearSlotBindings
    case commandTitle(UUID, String), commandPrompt(UUID, String), resetCommands
    case refreshInterval(Double), hotkeys(Bool), notifications(Bool), nativeAmbient(Bool)
    case menuBarStyle(MenuBarDisplayStyle), openWindowOnLaunch(Bool)
    case ambientEnabled(Bool), color(DeckState, String), resetColors
    case keyMatrixEnabled(Bool), keyMatrixBackgroundColor(String)
    case updateLighting(AmbientLightingConfig), applyLightingPreset(AmbientLightingConfig), resetLighting
    case saveProfile(String), updateProfile(UUID), applyProfile(UUID), removeProfile(UUID)
}

public struct LoadedPreferences {
    public var value: DeckPreferences
    public var warning: String?
}

/// The preference module owns validation, old-file normalization, profiles, and atomic persistence.
/// Edits publish a new value only after it has been saved; callers cannot bypass these rules.
public struct PreferenceStore {
    public let url: URL
    public struct Rejection: LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }
    public init(url: URL) {
        self.url = url
    }
    public static func standard() -> Self {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("AgentDeck", isDirectory: true)
        return Self(url: dir.appendingPathComponent("preferences.json"))
    }
    public func load(defaultProject: String?) -> LoadedPreferences {
        do {
            let data = try Data(contentsOf: url)
            return LoadedPreferences(value: Self.normalize(try JSONDecoder().decode(DeckPreferences.self, from: data)))
        } catch {
            let missing = Self.isMissing(error)
            return LoadedPreferences(value: Self.normalize(.initial(project: defaultProject)), warning: missing ? nil : "配置无法读取；已使用默认值。请先备份或修复原文件，再修改配置。")
        }
    }
    public func apply(_ edit: PreferenceEdit, to current: DeckPreferences) throws -> DeckPreferences {
        var next = current
        switch edit {
        case .addProject(let path):
            let normalized = Self.normalizedPath(path)
            var directory: ObjCBool = false
            guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, FileManager.default.fileExists(atPath: normalized, isDirectory: &directory), directory.boolValue else { throw Rejection(message: "请选择存在的项目目录。") }
            guard !next.projects.contains(where: { $0.path == normalized }) else { throw Rejection(message: "这个项目已经添加。") }
            next.projects.append(DeckProject(path: normalized))
        case .removeProject(let id):
            next.projects.removeAll { $0.id == id }
            next.slotProjects = next.slotProjects.filter { $0.value != id }
        case .toggleFavorite(let id):
            if next.favorites.contains(id) { next.favorites.remove(id) } else { next.favorites.insert(id) }
        case .t3IntegrationEnabled(let value):
            next.t3IntegrationEnabled = value
        case .watchAllT3Projects(let value):
            next.watchAllT3Projects = value
        case .liveSlotOrder(let value):
            next.liveSlotOrder = value
        case .bindSlotProject(let index, let projectID):
            guard (0..<legacyTemporaryShortcutSlotCount).contains(index) else { throw Rejection(message: "无效的槽位编号。") }
            let key = String(index + 1)
            if let projectID {
                guard next.projects.contains(where: { $0.id == projectID }) else { throw Rejection(message: "目标项目不存在。") }
                next.slotProjects[key] = projectID
            } else {
                next.slotProjects.removeValue(forKey: key)
            }
        case .clearSlotBindings:
            next.slotProjects.removeAll()
        case .commandTitle(let id, let title):
            guard let i = next.commands.firstIndex(where: { $0.id == id }) else { throw Rejection(message: "该命令已被替换。") }; next.commands[i].title = title
        case .commandPrompt(let id, let prompt):
            guard let i = next.commands.firstIndex(where: { $0.id == id }) else { throw Rejection(message: "该命令已被替换。") }; next.commands[i].prompt = prompt
        case .resetCommands: next.commands = Self.freshCommands(DeckCommand.defaults)
        case .refreshInterval(let value):
            guard DeckPreferences.refreshIntervals.contains(value) else { throw Rejection(message: "不支持该刷新间隔。") }; next.refreshSeconds = value
        case .hotkeys(let value): next.globalHotkeys = value
        case .notifications(let value): next.notifications = value
        case .nativeAmbient(let value): next.nativeAmbient = value
        case .menuBarStyle(let style): next.menuBarStyle = style
        case .openWindowOnLaunch(let value): next.openWindowOnLaunch = value
        case .ambientEnabled(let value): next.ambientEnabled = value
        case .color(let state, let raw):
            guard let color = Self.validColor(raw) else { throw Rejection(message: "颜色必须为六位 RGB HEX。") }; next.colors[state.rawValue] = color
        case .resetColors: next.colors.removeAll()
        case .keyMatrixEnabled(let value):
            next.lighting.keyMatrixEnabled = value
        case .keyMatrixBackgroundColor(let raw):
            guard let color = Self.validColor(raw) else { throw Rejection(message: "底色必须为六位 RGB HEX。") }
            next.lighting.keyMatrixBackgroundColor = color
        case .updateLighting(let config): next.lighting = config.normalized()
        case .applyLightingPreset(let config):
            next.ambientEnabled = true
            var merged = config.normalized()
            merged.keyMatrixEnabled = next.lighting.keyMatrixEnabled
            merged.keyMatrixBackgroundColor = next.lighting.keyMatrixBackgroundColor
            next.lighting = merged
        case .resetLighting: next.lighting = .standard
        case .saveProfile(let raw):
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { throw Rejection(message: "请输入配置档名称。") }
            next.profiles.append(DeckProfile(name: name, commands: Self.freshCommands(next.commands), colors: next.colors, ambientEnabled: next.ambientEnabled, lighting: next.lighting.normalized()))
        case .updateProfile(let id):
            guard let i = next.profiles.firstIndex(where: { $0.id == id }) else { throw Rejection(message: "该配置档不存在。") }
            next.profiles[i].commands = Self.freshCommands(next.commands)
            next.profiles[i].colors = next.colors
            next.profiles[i].ambientEnabled = next.ambientEnabled
            next.profiles[i].lighting = next.lighting.normalized()
        case .applyProfile(let id):
            guard let profile = next.profiles.first(where: { $0.id == id }) else { throw Rejection(message: "该配置档不存在。") }
            next.commands = Self.freshCommands(profile.commands); next.colors = profile.colors; next.ambientEnabled = profile.ambientEnabled
            if let savedLighting = profile.lighting { next.lighting = savedLighting.normalized() }
        case .removeProfile(let id): next.profiles.removeAll { $0.id == id }
        }
        next = Self.normalize(next)
        try persist(next)
        return next
    }
    private static func isMissing(_ error: Error) -> Bool {
        let cocoa = error as NSError
        return cocoa.domain == NSCocoaErrorDomain && cocoa.code == NSFileReadNoSuchFileError
    }
    private func persist(_ preferences: DeckPreferences) throws {
        // Never overwrite a file that this version cannot read.
        do {
            _ = try JSONDecoder().decode(DeckPreferences.self, from: Data(contentsOf: url))
        } catch where Self.isMissing(error) {
            // First save.
        } catch {
            throw Rejection(message: "原配置无法读取，未覆盖。请先备份或修复 preferences.json。")
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(preferences).write(to: url, options: .atomic)
    }
    private static func normalizedPath(_ path: String) -> String { URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path }
    private static func validColor(_ raw: String) -> String? {
        DeckColorHex.normalizedHex(raw)
    }
    private static func normalizedColors(_ colors: [String: String]) -> [String: String] {
        var migrated: [String: String] = [:]
        for (rawKey, rawColor) in colors {
            guard let state = DeckState.migrateLegacyKey(rawKey),
                  let valid = validColor(rawColor) else { continue }
            if rawKey == state.rawValue || migrated[state.rawValue] == nil {
                migrated[state.rawValue] = valid
            }
        }
        return migrated
    }
    private static func freshCommands(_ commands: [DeckCommand]) -> [DeckCommand] {
        commands.map { DeckCommand(title: $0.title, prompt: $0.prompt) }
    }
    private static func normalizedCommands(_ commands: [DeckCommand]) -> [DeckCommand] {
        var result = Array(commands.prefix(DeckCommand.defaults.count))
        if result.count < DeckCommand.defaults.count { result += DeckCommand.defaults.dropFirst(result.count) }
        var ids = Set<UUID>()
        return result.map { command in
            var copy = command; if !ids.insert(copy.id).inserted { copy.id = UUID(); ids.insert(copy.id) }; return copy
        }
    }
    private static func normalize(_ value: DeckPreferences) -> DeckPreferences {
        var next = value, paths = Set<String>(), projectIDs = Set<UUID>(), profileIDs = Set<UUID>()
        next.projects = value.projects.compactMap { project in
            guard !project.path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            var copy = project; copy.path = normalizedPath(copy.path)
            guard paths.insert(copy.path).inserted else { return nil }
            if !projectIDs.insert(copy.id).inserted { copy.id = UUID(); projectIDs.insert(copy.id) }
            return copy
        }
        next.commands = normalizedCommands(value.commands)
        next.colors = normalizedColors(value.colors)
        next.lighting = value.lighting.normalized()
        if !DeckPreferences.refreshIntervals.contains(value.refreshSeconds) { next.refreshSeconds = 5 }
        let validProjectIDs = Set(next.projects.map(\.id))
        var normalizedSlots: [String: UUID] = [:]
        for slot in 1...legacyTemporaryShortcutSlotCount {
            let key = String(slot)
            if let id = value.slotProjects[key], validProjectIDs.contains(id) {
                normalizedSlots[key] = id
            }
        }
        next.slotProjects = normalizedSlots
        next.profiles = value.profiles.compactMap { profile in
            var copy = profile
            copy.name = copy.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !copy.name.isEmpty else { return nil }
            if !profileIDs.insert(copy.id).inserted { copy.id = UUID(); profileIDs.insert(copy.id) }
            copy.commands = normalizedCommands(copy.commands); copy.colors = normalizedColors(copy.colors)
            return copy
        }
        return next
    }
}
