import Foundation
import SQLite3
import Combine
import UserNotifications

final class Store: ObservableObject {
    static let shared = Store()

    @Published var config = AppConfig()
    @Published var oxyModels: [OxyModel] = []
    @Published var modelUsage: [ModelUsage] = []
    @Published var stats = OCStats()
    @Published var todayTokens: Int? = nil
    @Published var providers: [ProviderStatus] = []
    @Published var serverStatus: ProviderStatus?
    @Published var providerTotals: [String: Int] = [:]
    @Published var maxProviderTotal: Int = 1
    @Published var lastUpdated: Date?
    @Published var isRefreshing = false
    @Published var errors: [String] = []

    /// Called on the main thread whenever the menu bar label should change.
    var menuBarUpdate: ((String?) -> Void)?

    private let queue = DispatchQueue(label: "oxyusage.refresh", qos: .utility)
    private var timer: Timer?
    private let notifCenter = UNUserNotificationCenter.current()
    private var notifiedLowQuota: Set<String> = []

    private var configURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("TokenUsage/config.json")
    }

    init() {
        loadConfig()
    }

    // MARK: - Lifecycle

    func start() {
        refresh()
        scheduleTimer()
        requestNotificationPermission()
    }

    func refreshIfStale() {
        if lastUpdated == nil || Date().timeIntervalSince(lastUpdated!) > 60 {
            refresh()
        }
    }

    func refresh() {
        if isRefreshing { return }
        isRefreshing = true

        let range = config.range
        queue.async { [weak self] in
            guard let self else { return }
            var errors: [String] = []
            let stats = Self.fetchStats(range: range, &errors)
            let db = Self.queryDatabase(fromMs: range.fromMs, &errors)
            let apis = Self.fetchAPIs(&errors)

            var oxy: [OxyModel] = []
            if let oxyProvider = apis.providers.first(where: { $0.id == "oxy" }) {
                oxy = oxyProvider.models.compactMap { m in
                    guard let remaining = m.remaining else { return nil }
                    return OxyModel(id: m.id, accessTier: m.paidOnly ? "paid_only" : "all",
                                    remainingPercent: remaining, thinking: m.thinking)
                }
            }
            if oxy.isEmpty {
                oxy = Self.fetchOxyModels(&errors)
            }

            var providers = apis.providers
            if !providers.contains(where: { $0.id == "oxy" }), !oxy.isEmpty {
                var synthetic = ProviderStatus(id: "oxy", name: "Oxy", baseURL: "https://oxy-gen.ir/v1")
                synthetic.online = true
                synthetic.modelCount = oxy.count
                synthetic.models = oxy.map {
                    ProviderModel(id: $0.id, remaining: $0.remainingPercent,
                                  paidOnly: $0.paidOnly, thinking: $0.thinking)
                }
                providers.append(synthetic)
            }

            DispatchQueue.main.async {
                self.oxyModels = oxy
                self.stats = stats
                self.modelUsage = db.usage
                self.todayTokens = db.todayTokens
                self.providers = providers
                self.serverStatus = apis.server
                let ui = self.usageIndex
                var totals: [String: Int] = [:]
                for p in providers {
                    totals[p.id] = p.models.compactMap { ui["\(p.id)/\($0.id)".lowercased()]?.total }.reduce(0, +)
                }
                self.providerTotals = totals
                self.maxProviderTotal = max(totals.values.max() ?? 1, 1)
                self.checkLowQuotaNotifications()
                self.errors = errors
                self.lastUpdated = Date()
                self.isRefreshing = false
                self.updateMenuBar()
            }
        }
    }

    private func scheduleTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: TimeInterval(max(15, config.refreshSeconds)), repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    // MARK: - Config

    func update(needsRefresh: Bool = false, _ change: (inout AppConfig) -> Void) {
        change(&config)
        saveConfig()
        scheduleTimer()
        updateMenuBar()
        if needsRefresh { refresh() }
    }

    func setRange(_ range: RangeMode) { update(needsRefresh: true) { $0.range = range } }
    func setRefresh(_ seconds: Int) { update { $0.refreshSeconds = seconds } }
    func setGrouping(_ mode: GroupingMode) { update { $0.grouping = mode } }
    func setMenuBarMode(_ mode: MenuBarMode) { update { $0.menuBarMode = mode } }
    func setRTL(_ on: Bool) { update { $0.rtl = on } }
    func setShowOxy(_ on: Bool) {
        update { c in
            if on {
                c.hiddenProviders.removeAll { $0 == "oxy" }
            } else if !c.hiddenProviders.contains("oxy") {
                c.hiddenProviders.append("oxy")
            }
        }
    }
    func setShowOpenCode(_ on: Bool) { update { $0.showOpenCode = on } }
    func setShowAPIMonitor(_ on: Bool) { update { $0.showAPIMonitor = on } }

    func isProviderVisible(_ id: String) -> Bool {
        !config.hiddenProviders.contains(id)
    }

    func setProviderVisible(_ visible: Bool, id: String) {
        update { c in
            if visible {
                c.hiddenProviders.removeAll { $0 == id }
            } else if !c.hiddenProviders.contains(id) {
                c.hiddenProviders.append(id)
            }
        }
    }

    func providerOrderIndex(_ id: String) -> Int {
        config.providerOrder.firstIndex(of: id) ?? config.providerOrder.count
    }

    func moveProvider(_ id: String, up: Bool) {
        update { c in
            var order = c.providerOrder
            order.removeAll { $0 == id }
            if let i = c.providerOrder.firstIndex(of: id) {
                let target = up ? max(i - 1, 0) : min(i + 1, order.count)
                order.insert(id, at: target)
            } else {
                order.append(id)
            }
            c.providerOrder = order
        }
    }

    func resetConfig() {
        config = AppConfig()
        saveConfig()
        scheduleTimer()
        updateMenuBar()
        refresh()
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        let plistURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/com.hasan.tokenusage.plist")
        if enabled {
            let plist: [String: Any] = [
                "Label": "com.hasan.tokenusage",
                "ProgramArguments": [Bundle.main.executablePath ?? ""],
                "RunAtLoad": true,
                "KeepAlive": false
            ]
            if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
                try? FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: plistURL)
            }
        } else {
            try? FileManager.default.removeItem(at: plistURL)
        }
        update { $0.launchAtLogin = enabled }
    }

    private func loadConfig() {
        guard let data = try? Data(contentsOf: configURL),
              let c = try? JSONDecoder().decode(AppConfig.self, from: data) else { return }
        config = c
    }

    private func saveConfig() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? FileManager.default.createDirectory(at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? enc.encode(config) {
            try? data.write(to: configURL)
        }
    }

    // MARK: - Visibility

    func isCategoryVisible(_ category: ModelCategory) -> Bool {
        !config.hiddenCategories.contains(category.rawValue)
    }

    func isVisible(_ key: String, category: ModelCategory) -> Bool {
        !config.hiddenModels.contains(key) && isCategoryVisible(category)
    }

    func setVisible(_ visible: Bool, modelKey: String, category: ModelCategory) {
        update { c in
            if visible {
                c.hiddenModels.removeAll { $0 == modelKey }
                c.hiddenCategories.removeAll { $0 == category.rawValue }
            } else if !c.hiddenModels.contains(modelKey) {
                c.hiddenModels.append(modelKey)
            }
        }
    }

    func setCategoryVisible(_ visible: Bool, category: ModelCategory) {
        update { c in
            if visible {
                c.hiddenCategories.removeAll { $0 == category.rawValue }
            } else if !c.hiddenCategories.contains(category.rawValue) {
                c.hiddenCategories.append(category.rawValue)
            }
        }
    }

    // MARK: - Cross-source lookup

    func quota(for modelID: String) -> Double? {
        oxyModels.first { $0.id.caseInsensitiveCompare(modelID) == .orderedSame }?.remainingPercent
    }

    func usage(for modelID: String) -> ModelUsage? {
        modelUsage.first { $0.model.caseInsensitiveCompare(modelID) == .orderedSame }
    }

    var usageIndex: [String: ModelUsage] {
        var index: [String: ModelUsage] = [:]
        for item in modelUsage {
            let key = "\(item.provider)/\(item.model)".lowercased()
            index[key] = item
        }
        return index
    }

    // MARK: - Menu bar

    func updateMenuBar() {
        switch config.menuBarMode {
        case .icon:
            menuBarUpdate?(nil)
        case .quota:
            let visible = oxyModels.filter { isVisible("oxy:\($0.id)", category: $0.category) }
            guard let lowest = visible.map(\.remainingPercent).min() else { menuBarUpdate?(nil); return }
            menuBarUpdate?("\(Int(lowest.rounded()))%")
        case .todayTokens:
            if let tokens = todayTokens {
                menuBarUpdate?(fmtTokens(tokens))
            } else {
                menuBarUpdate?(nil)
            }
        }
    }

    // MARK: - Notifications

    private func requestNotificationPermission() {
        notifCenter.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func checkLowQuotaNotifications() {
        var keys: [String] = []
        for p in providers where p.online {
            for m in p.models {
                guard let rem = m.remaining, rem > 0, rem <= 10 else { continue }
                let key = "\(p.id):\(m.id)"
                if notifiedLowQuota.insert(key).inserted { keys.append(key) }
            }
        }
        for key in keys {
            let parts = key.split(separator: ":", maxSplits: 1)
            let pid = String(parts[0]), mid = String(parts[1])
            let content = UNMutableNotificationContent()
            content.title = "هشدار سهمیه‌ی مدل"
            content.body = "مدل \(mid) (\(pid)) سهمیه‌اش ۹۰٪ رسیده است."
            content.sound = .default
            notifCenter.add(UNNotificationRequest(identifier: key, content: content, trigger: nil))
        }
    }

    // MARK: - Networking / data (background)

    private static var home: URL { FileManager.default.homeDirectoryForCurrentUser }
    private static var opencodeConfigURL: URL { home.appendingPathComponent(".config/opencode/opencode.json") }
    private static var serviceURL: URL { home.appendingPathComponent(".local/state/opencode/service.json") }
    private static var dbURL: URL { home.appendingPathComponent(".local/share/opencode/opencode.db") }

    private static func httpGetFull(_ url: URL, headers: [String: String], timeout: TimeInterval = 15) -> (data: Data?, status: Int?, error: String?) {
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let sem = DispatchSemaphore(value: 0)
        var data: Data?
        var status: Int?
        var error: String?
        URLSession.shared.dataTask(with: req) { d, response, e in
            data = d
            status = (response as? HTTPURLResponse)?.statusCode
            if let e { error = e.localizedDescription }
            sem.signal()
        }.resume()
        sem.wait()
        return (data, status, error)
    }

    private static func httpGet(_ url: URL, headers: [String: String]) -> Data? {
        httpGetFull(url, headers: headers).data
    }

    private static func addError(_ errors: inout [String], _ message: String) {
        if !errors.contains(message) { errors.append(message) }
    }

    private static func oxyProvider() -> (base: String, key: String)? {
        guard let data = try? Data(contentsOf: opencodeConfigURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let providers = root["provider"] as? [String: Any],
              let oxy = providers["oxy"] as? [String: Any],
              let options = oxy["options"] as? [String: Any],
              let base = options["baseURL"] as? String,
              let key = options["apiKey"] as? String, !key.isEmpty
        else { return nil }
        return (base.hasSuffix("/") ? String(base.dropLast()) : base, key)
    }

    private struct OxyAPIResponse: Decodable {
        struct Model: Decodable {
            struct Thinking: Decodable { let supported: Bool? }
            let id: String
            let access_tier: String?
            let remaining_percent: Double?
            let thinking: Thinking?
        }
        let data: [Model]
    }

    private static func fetchOxyModels(_ errors: inout [String]) -> [OxyModel] {
        guard let provider = oxyProvider() else {
            errors.append("کلید Oxy در کانفیگ OpenCode پیدا نشد")
            return []
        }
        guard let url = URL(string: provider.base + "/models") else {
            errors.append("آدرس Oxy نامعتبر است")
            return []
        }
        guard let data = httpGet(url, headers: ["Authorization": "Bearer \(provider.key)"]) else {
            errors.append("اتصال به Oxy برقرار نشد")
            return []
        }
        guard let decoded = try? JSONDecoder().decode(OxyAPIResponse.self, from: data) else {
            errors.append("پاسخ Oxy قابل خواندن نبود (کلید نامعتبر؟)")
            return []
        }
        return decoded.data.map {
            OxyModel(
                id: $0.id,
                accessTier: $0.access_tier ?? "all",
                remainingPercent: $0.remaining_percent ?? 100,
                thinking: $0.thinking?.supported ?? false
            )
        }
    }

    private struct ServiceInfo: Decodable {
        let url: String
        let password: String
    }

    private static func serviceInfo() -> ServiceInfo? {
        guard let data = try? Data(contentsOf: serviceURL) else { return nil }
        return try? JSONDecoder().decode(ServiceInfo.self, from: data)
    }

    private static func basicAuth(_ svc: ServiceInfo) -> String {
        "Basic " + "opencode:\(svc.password)".data(using: .utf8)!.base64EncodedString()
    }

    private static func fetchStats(range: RangeMode, _ errors: inout [String]) -> OCStats {
        guard let svc = serviceInfo(),
              var comps = URLComponents(string: svc.url + "/api/experimental/session/stats")
        else {
            addError(&errors, "سرور OpenCode پیدا نشد")
            return OCStats()
        }
        var items = [
            URLQueryItem(name: "timezone", value: TimeZone.current.identifier),
            URLQueryItem(name: "tools", value: "summary")
        ]
        if let from = range.fromMs {
            items.append(URLQueryItem(name: "from", value: String(from)))
        }
        comps.queryItems = items
        guard let url = comps.url else { return OCStats() }
        guard let body = httpGet(url, headers: ["Authorization": basicAuth(svc)]) else {
            addError(&errors, "اتصال به OpenCode برقرار نشد")
            return OCStats()
        }
        return parseStats(body, &errors)
    }

    private static func parseStats(_ data: Data, _ errors: inout [String]) -> OCStats {
        var s = OCStats()
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let d = root["data"] as? [String: Any] else {
            errors.append("آمار OpenCode قابل خواندن نبود")
            return s
        }
        s.sessions = d["sessions"] as? Int ?? 0
        s.subagents = d["subagents"] as? Int ?? 0
        s.prompts = d["prompts"] as? Int ?? 0
        s.steps = d["steps"] as? Int ?? 0
        s.cost = d["cost"] as? Double ?? 0
        s.activeDays = d["activeDays"] as? Int ?? 0
        s.streak = d["streak"] as? Int ?? 0
        if let t = d["tokens"] as? [String: Any] {
            s.input = t["input"] as? Int ?? 0
            s.output = t["output"] as? Int ?? 0
            s.reasoning = t["reasoning"] as? Int ?? 0
            if let c = t["cache"] as? [String: Any] {
                s.cacheRead = c["read"] as? Int ?? 0
                s.cacheWrite = c["write"] as? Int ?? 0
            }
        }
        if let activity = d["activity"] as? [[String: Any]] {
            s.activity = activity.compactMap { item in
                guard let date = item["date"] as? String, let steps = item["steps"] as? Int else { return nil }
                return ActivityDay(date: date, steps: steps)
            }
        }
        return s
    }

    // MARK: - API monitor

    private static func fetchAPIs(_ errors: inout [String]) -> (server: ProviderStatus?, providers: [ProviderStatus]) {
        guard let svc = serviceInfo(), let base = URL(string: svc.url) else {
            addError(&errors, "سرور OpenCode پیدا نشد")
            return (nil, [])
        }
        let auth = basicAuth(svc)

        var server = ProviderStatus(id: "server", name: "OpenCode Server", baseURL: svc.url, kind: "server")
        let start = Date()
        let info = httpGetFull(base.appendingPathComponent("api/info"), headers: ["Authorization": auth], timeout: 6)
        server.latencyMs = Int(Date().timeIntervalSince(start) * 1000)
        if let code = info.status, code == 200, let data = info.data,
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            server.online = true
            if let version = root["version"] as? String, !version.isEmpty {
                server.detail = "نسخه \(version)"
            }
        } else {
            server.online = false
            server.error = "بدون پاسخ"
        }

        let resp = httpGetFull(base.appendingPathComponent("api/provider"), headers: ["Authorization": auth], timeout: 10)
        guard let data = resp.data,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = root["data"] as? [[String: Any]] else {
            addError(&errors, "فهرست API های متصل خوانده نشد")
            return (server, [])
        }

        struct Probe {
            let id: String
            let name: String
            let base: String
            let key: String?
            let kind: String
        }

        let probes: [Probe] = arr.compactMap { item in
            guard let id = item["id"] as? String, let name = item["name"] as? String else { return nil }
            let settings = item["settings"] as? [String: Any] ?? [:]
            let baseURL = settings["baseURL"] as? String ?? ""
            if baseURL.isEmpty { return nil }
            let key = settings["apiKey"] as? String
            let kind = baseURL.contains("127.0.0.1") || baseURL.contains("localhost") ? "local" : "remote"
            return Probe(id: id, name: name, base: baseURL, key: key, kind: kind)
        }

        var results: [String: ProviderStatus] = [:]
        let lock = NSLock()
        let group = DispatchGroup()
        for p in probes {
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                let status = probeProvider(p.id, p.name, p.base, p.key, p.kind)
                lock.lock()
                results[p.id] = status
                lock.unlock()
                group.leave()
            }
        }
        group.wait()

        let providers = probes
            .map { results[$0.id] ?? ProviderStatus(id: $0.id, name: $0.name, baseURL: $0.base) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return (server, providers)
    }

    private static func probeProvider(_ id: String, _ name: String, _ baseURL: String, _ apiKey: String?, _ kind: String) -> ProviderStatus {
        var s = ProviderStatus(id: id, name: name, baseURL: baseURL, kind: kind)
        var trimmed = baseURL
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard let url = URL(string: trimmed + "/models") else {
            s.error = "آدرس نامعتبر"
            return s
        }
        var headers: [String: String] = ["Accept": "application/json"]
        if let key = apiKey, !key.isEmpty { headers["Authorization"] = "Bearer \(key)" }

        let start = Date()
        let resp = httpGetFull(url, headers: headers, timeout: 10)
        s.latencyMs = Int(Date().timeIntervalSince(start) * 1000)

        if let code = resp.status {
            if code == 200, let data = resp.data, let list = parseModelList(data) {
                s.online = true
                s.modelCount = list.count
                s.models = list
            } else if code == 401 || code == 403 {
                s.online = true
                s.authorized = false
                s.error = "نیازمند احراز هویت"
            } else if code == 404 {
                s.online = true
                s.error = "endpoint /models ندارد"
            } else {
                s.online = false
                s.error = "HTTP \(code)"
            }
        } else {
            s.online = false
            s.error = resp.error ?? "بدون پاسخ"
        }

        if id == "openrouter", let key = apiKey, !key.isEmpty {
            s.credits = fetchOpenRouterBalance(key)
        }
        return s
    }

    private static func parseModelList(_ data: Data) -> [ProviderModel]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let items: [[String: Any]]
        if let d = root["data"] as? [[String: Any]] {
            items = d
        } else if let d = root["models"] as? [[String: Any]] {
            items = d
        } else {
            return nil
        }
        return items.compactMap { item in
            guard let id = item["id"] as? String else { return nil }
            return ProviderModel(
                id: id,
                remaining: (item["remaining_percent"] as? NSNumber)?.doubleValue,
                paidOnly: (item["access_tier"] as? String) == "paid_only",
                thinking: (item["thinking"] as? [String: Any]).flatMap { $0["supported"] as? Bool } ?? false
            )
        }
    }

    private static func fetchOpenRouterBalance(_ key: String) -> Double? {
        guard let url = URL(string: "https://openrouter.ai/api/v1/credits"),
              let data = httpGet(url, headers: ["Authorization": "Bearer \(key)"]),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let d = root["data"] as? [String: Any],
              let total = (d["total_credits"] as? NSNumber)?.doubleValue
        else { return nil }
        let used = (d["total_usage"] as? NSNumber)?.doubleValue ?? 0
        return total - used
    }

    private static func columnText(_ stmt: OpaquePointer?, _ index: Int32) -> String {
        guard let c = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: c)
    }

    private static func queryDatabase(fromMs: Int64?, _ errors: inout [String]) -> (usage: [ModelUsage], todayTokens: Int) {
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            errors.append("پایگاه‌داده OpenCode باز نشد")
            return ([], 0)
        }
        defer { sqlite3_close(db) }

        let sql = """
        SELECT provider, model,
               count(*),
               coalesce(sum(input),0),
               coalesce(sum(output),0),
               coalesce(sum(reasoning),0),
               coalesce(sum(cache_read),0),
               coalesce(sum(cache_write),0),
               coalesce(sum(cost),0)
        FROM (
            SELECT coalesce(json_extract(data,'$.providerID'),'') AS provider,
                   coalesce(json_extract(data,'$.modelID'),'') AS model,
                   coalesce(json_extract(data,'$.tokens.input'),0) AS input,
                   coalesce(json_extract(data,'$.tokens.output'),0) AS output,
                   coalesce(json_extract(data,'$.tokens.reasoning'),0) AS reasoning,
                   coalesce(json_extract(data,'$.tokens.cache.read'),0) AS cache_read,
                   coalesce(json_extract(data,'$.tokens.cache.write'),0) AS cache_write,
                   coalesce(json_extract(data,'$.cost'),0) AS cost
            FROM message
            WHERE data LIKE '%"tokens"%' AND time_created >= ?
            UNION ALL
            SELECT coalesce(json_extract(data,'$.model.providerID'),''),
                   coalesce(json_extract(data,'$.model.id'),''),
                   coalesce(json_extract(data,'$.tokens.input'),0),
                   coalesce(json_extract(data,'$.tokens.output'),0),
                   coalesce(json_extract(data,'$.tokens.reasoning'),0),
                   coalesce(json_extract(data,'$.tokens.cache.read'),0),
                   coalesce(json_extract(data,'$.tokens.cache.write'),0),
                   coalesce(json_extract(data,'$.cost'),0)
            FROM session_message
            WHERE data LIKE '%"tokens"%' AND time_created >= ?
        )
        GROUP BY provider, model
        ORDER BY 4 DESC
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            errors.append("کوئری پایگاه‌داده ناموفق بود")
            return ([], 0)
        }
        sqlite3_bind_int64(stmt, 1, fromMs ?? 0)
        sqlite3_bind_int64(stmt, 2, fromMs ?? 0)

        var usage: [ModelUsage] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let provider = columnText(stmt, 0)
            let model = columnText(stmt, 1)
            usage.append(ModelUsage(
                provider: provider.isEmpty ? "unknown" : provider,
                model: model.isEmpty ? "unknown" : model,
                messages: Int(sqlite3_column_int64(stmt, 2)),
                input: Int(sqlite3_column_int64(stmt, 3)),
                output: Int(sqlite3_column_int64(stmt, 4)),
                reasoning: Int(sqlite3_column_int64(stmt, 5)),
                cacheRead: Int(sqlite3_column_int64(stmt, 6)),
                cacheWrite: Int(sqlite3_column_int64(stmt, 7)),
                cost: sqlite3_column_double(stmt, 8)
            ))
        }
        sqlite3_finalize(stmt)

        var today = 0
        let todayStart = Int64(Calendar.current.startOfDay(for: Date()).timeIntervalSince1970 * 1000)
        let todaySQL = """
        SELECT coalesce(sum(input),0) + coalesce(sum(output),0) + coalesce(sum(reasoning),0)
        FROM (
            SELECT coalesce(json_extract(data,'$.tokens.input'),0) AS input,
                   coalesce(json_extract(data,'$.tokens.output'),0) AS output,
                   coalesce(json_extract(data,'$.tokens.reasoning'),0) AS reasoning
            FROM message
            WHERE data LIKE '%"tokens"%' AND time_created >= ?
            UNION ALL
            SELECT coalesce(json_extract(data,'$.tokens.input'),0),
                   coalesce(json_extract(data,'$.tokens.output'),0),
                   coalesce(json_extract(data,'$.tokens.reasoning'),0)
            FROM session_message
            WHERE data LIKE '%"tokens"%' AND time_created >= ?
        )
        """
        var todayStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, todaySQL, -1, &todayStmt, nil) == SQLITE_OK {
            sqlite3_bind_int64(todayStmt, 1, todayStart)
            sqlite3_bind_int64(todayStmt, 2, todayStart)
            if sqlite3_step(todayStmt) == SQLITE_ROW {
                today = Int(sqlite3_column_int64(todayStmt, 0))
            }
            sqlite3_finalize(todayStmt)
        }

        return (usage, today)
    }
}
