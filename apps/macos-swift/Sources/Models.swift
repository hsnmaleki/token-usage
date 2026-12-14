import Foundation

// MARK: - Categories

enum ModelCategory: String, CaseIterable, Codable, Identifiable {
    case claude, gpt, glm, qwen, kimi, minimax, deepseek, grok, gemini, muse, other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .claude: return "Claude"
        case .gpt: return "GPT"
        case .glm: return "GLM"
        case .qwen: return "Qwen"
        case .kimi: return "Kimi"
        case .minimax: return "MiniMax"
        case .deepseek: return "DeepSeek"
        case .grok: return "Grok"
        case .gemini: return "Gemini"
        case .muse: return "Muse"
        case .other: return "سایر"
        }
    }

    var symbol: String {
        switch self {
        case .claude: return "c.square"
        case .gpt: return "g.circle"
        case .glm: return "g.square"
        case .qwen: return "q.circle"
        case .kimi: return "k.circle"
        case .minimax: return "m.square"
        case .deepseek: return "d.circle"
        case .grok: return "x.circle"
        case .gemini: return "sparkles"
        case .muse: return "paintpalette"
        case .other: return "square.grid.2x2"
        }
    }

    static func of(_ modelID: String) -> ModelCategory {
        let m = modelID.lowercased()
        if m.contains("claude") { return .claude }
        if m.contains("gpt") || m.contains("-sol") || m.contains("luna") { return .gpt }
        if m.contains("glm") { return .glm }
        if m.contains("qwen") { return .qwen }
        if m.contains("kimi") { return .kimi }
        if m.contains("minimax") { return .minimax }
        if m.contains("deepseek") { return .deepseek }
        if m.contains("grok") { return .grok }
        if m.contains("gemini") { return .gemini }
        if m.contains("muse") { return .muse }
        return .other
    }
}

// MARK: - Data types

struct OxyModel: Identifiable, Equatable {
    let id: String
    let accessTier: String
    let remainingPercent: Double
    let thinking: Bool

    var paidOnly: Bool { accessTier == "paid_only" }
    var category: ModelCategory { ModelCategory.of(id) }
}

struct ModelUsage: Identifiable, Equatable {
    let provider: String
    let model: String
    var messages: Int = 0
    var input: Int = 0
    var output: Int = 0
    var reasoning: Int = 0
    var cacheRead: Int = 0
    var cacheWrite: Int = 0
    var cost: Double = 0

    var id: String { "\(provider)/\(model)" }
    var total: Int { input + output + reasoning }
    var category: ModelCategory { ModelCategory.of(model) }
}

struct ActivityDay: Identifiable, Equatable {
    let date: String
    let steps: Int
    var id: String { date }
}

struct OCStats: Equatable {
    var sessions = 0
    var subagents = 0
    var prompts = 0
    var steps = 0
    var input = 0
    var output = 0
    var reasoning = 0
    var cacheRead = 0
    var cacheWrite = 0
    var cost = 0.0
    var activeDays = 0
    var streak = 0
    var activity: [ActivityDay] = []
}

// MARK: - API monitor

struct ProviderModel: Identifiable, Equatable {
    let id: String
    let remaining: Double?
    let paidOnly: Bool
    let thinking: Bool
}

struct ProviderStatus: Identifiable, Equatable {
    let id: String
    let name: String
    let baseURL: String
    var kind: String = "remote" // "server" | "local" | "remote"
    var online = false
    var authorized = true
    var latencyMs = 0
    var modelCount = 0
    var models: [ProviderModel] = []
    var credits: Double? = nil
    var error: String? = nil
    var detail: String? = nil

    var quotaModels: [ProviderModel] {
        models.filter { $0.remaining != nil }
    }

    var averageQuota: Double? {
        let quota = quotaModels
        guard !quota.isEmpty else { return nil }
        return quota.map { $0.remaining ?? 0 }.reduce(0, +) / Double(quota.count)
    }
}

// MARK: - Display grouping

struct DisplayGroup: Identifiable {
    let id: String
    let title: String
    let symbol: String
    let oxy: [OxyModel]
    let usage: [ModelUsage]
}

// MARK: - Config

enum GroupingMode: String, Codable, CaseIterable, Identifiable {
    case family, tier, flat
    var id: String { rawValue }
    var title: String {
        switch self {
        case .family: return "دسته‌بندی خانواده"
        case .tier: return "رایگان / پولی"
        case .flat: return "بدون گروه‌بندی"
        }
    }
}

enum MenuBarMode: String, Codable, CaseIterable, Identifiable {
    case quota, todayTokens, icon
    var id: String { rawValue }
    var title: String {
        switch self {
        case .quota: return "کمترین سهمیه"
        case .todayTokens: return "توکن امروز"
        case .icon: return "فقط آیکون"
        }
    }
}

enum RangeMode: String, Codable, CaseIterable, Identifiable {
    case today, week, month, all
    var id: String { rawValue }
    var title: String {
        switch self {
        case .today: return "امروز"
        case .week: return "۷ روز"
        case .month: return "۳۰ روز"
        case .all: return "کل"
        }
    }
    var fromMs: Int64? {
        let now = Date()
        switch self {
        case .today:
            let start = Calendar.current.startOfDay(for: now)
            return Int64(start.timeIntervalSince1970 * 1000)
        case .week:
            return Int64(now.addingTimeInterval(-7 * 86400).timeIntervalSince1970 * 1000)
        case .month:
            return Int64(now.addingTimeInterval(-30 * 86400).timeIntervalSince1970 * 1000)
        case .all:
            return nil
        }
    }
}

struct AppConfig: Codable, Equatable {
    var refreshSeconds: Int = 120
    var hiddenModels: [String] = []
    var hiddenCategories: [String] = []
    var grouping: GroupingMode = .family
    var menuBarMode: MenuBarMode = .todayTokens
    var range: RangeMode = .week
    var showOxy: Bool = true
    var showOpenCode: Bool = true
    var showAPIMonitor: Bool = true
    var hiddenProviders: [String] = []
    var rtl: Bool = true
    var launchAtLogin: Bool = false
    var providerOrder: [String] = []

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        refreshSeconds = try c.decodeIfPresent(Int.self, forKey: .refreshSeconds) ?? 120
        hiddenModels = try c.decodeIfPresent([String].self, forKey: .hiddenModels) ?? []
        hiddenCategories = try c.decodeIfPresent([String].self, forKey: .hiddenCategories) ?? []
        grouping = try c.decodeIfPresent(GroupingMode.self, forKey: .grouping) ?? .family
        menuBarMode = try c.decodeIfPresent(MenuBarMode.self, forKey: .menuBarMode) ?? .todayTokens
        range = try c.decodeIfPresent(RangeMode.self, forKey: .range) ?? .week
        showOxy = try c.decodeIfPresent(Bool.self, forKey: .showOxy) ?? true
        showOpenCode = try c.decodeIfPresent(Bool.self, forKey: .showOpenCode) ?? true
        showAPIMonitor = try c.decodeIfPresent(Bool.self, forKey: .showAPIMonitor) ?? true
        hiddenProviders = try c.decodeIfPresent([String].self, forKey: .hiddenProviders) ?? []
        rtl = try c.decodeIfPresent(Bool.self, forKey: .rtl) ?? true
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? false
        providerOrder = try c.decodeIfPresent([String].self, forKey: .providerOrder) ?? []
    }
}

// MARK: - Formatting

func fmtTokens(_ n: Int) -> String {
    let d = Double(n)
    if n >= 1_000_000_000 { return String(format: "%.2fB", d / 1_000_000_000) }
    if n >= 1_000_000 { return String(format: "%.1fM", d / 1_000_000) }
    if n >= 1_000 { return String(format: "%.1fK", d / 1_000) }
    return "\(n)"
}

func fmtCost(_ c: Double) -> String {
    c >= 100 ? String(format: "$%.0f", c) : String(format: "$%.2f", c)
}

func fmtInt(_ n: Int) -> String {
    let f = NumberFormatter()
    f.numberStyle = .decimal
    f.locale = Locale(identifier: "en_US")
    return f.string(from: NSNumber(value: n)) ?? "\(n)"
}
