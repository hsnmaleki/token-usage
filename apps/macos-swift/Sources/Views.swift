import SwiftUI

// MARK: - Root

struct RootView: View {
    @EnvironmentObject var store: Store
    @State private var tab: Tab

    enum Tab { case usage, settings }

    init() {
        let initial: Tab = ProcessInfo.processInfo.environment["OXYUSAGE_DEBUG_TAB"] == "settings" ? .settings : .usage
        _tab = State(initialValue: initial)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Picker("", selection: $tab) {
                Text("مصرف").tag(Tab.usage)
                Text("تنظیمات").tag(Tab.settings)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            Group {
                if tab == .usage { UsageView() } else { SettingsView() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            footer
        }
        .frame(width: 430, height: 690)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.layoutDirection, store.config.rtl ? .rightToLeft : .leftToRight)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "gauge.with.dots.needle.33percent")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 1) {
                Text("Token Usage").font(.system(size: 13, weight: .bold))
                Text(store.lastUpdated.map { "آخرین به‌روزرسانی: \(timeString($0))" } ?? "در حال اتصال…")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if store.isRefreshing {
                ProgressView().controlSize(.small)
            }
            Button {
                store.refresh()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(.borderless)
            .disabled(store.isRefreshing)
            .help("به‌روزرسانی")
        }
        .padding(12)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(footerColor)
                .frame(width: 6, height: 6)
            Text(footerText)
                .font(.system(size: 9))
                .foregroundStyle(footerColor == .green ? Color.secondary : footerColor)
                .lineLimit(1)
            Spacer()
            Button("خروج") { NSApp.terminate(nil) }
                .buttonStyle(.borderless)
                .font(.system(size: 9))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.thinMaterial)
    }

    private var offlineCount: Int {
        guard store.config.showAPIMonitor else { return 0 }
        var count = store.providers.filter { store.isProviderVisible($0.id) && !$0.online }.count
        if let server = store.serverStatus, store.isProviderVisible(server.id), !server.online { count += 1 }
        return count
    }

    private var footerText: String {
        if let error = store.errors.first { return error }
        if offlineCount > 0 { return "\(offlineCount) سرویس در دسترس نیست" }
        return "همه‌ی منابع در دسترس"
    }

    private var footerColor: Color {
        if !store.errors.isEmpty || offlineCount > 0 { return .orange }
        return .green
    }
}

// MARK: - Usage

struct UsageView: View {
    @EnvironmentObject var store: Store

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                rangePicker
                providerModelsSection
                if store.config.showAPIMonitor { APIMonitorSection() }
                summarySection
                if store.config.showOpenCode { usageSection }
            }
            .padding(12)
        }
    }

    private var rangePicker: some View {
        Picker("", selection: Binding(get: { store.config.range }, set: { store.setRange($0) })) {
            ForEach(RangeMode.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private var summarySection: some View {
        let s = store.stats
        return VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "مصرف توکن", subtitle: "از OpenCode")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                MetricCard(title: "ورودی", value: fmtTokens(s.input), icon: "arrow.down.circle", tint: .blue)
                MetricCard(title: "خروجی", value: fmtTokens(s.output), icon: "arrow.up.circle", tint: .green)
                MetricCard(title: "استدلال", value: fmtTokens(s.reasoning), icon: "brain", tint: .purple)
                MetricCard(title: "کش (خواندن)", value: fmtTokens(s.cacheRead), icon: "bolt.circle", tint: .orange)
                MetricCard(title: "هزینه", value: fmtCost(s.cost), icon: "dollarsign.circle", tint: .pink)
                MetricCard(title: "گام‌ها", value: fmtInt(s.steps), icon: "shippingbox", tint: .teal)
            }
            HStack(spacing: 10) {
                Label("\(fmtInt(s.sessions)) نشست", systemImage: "bubble.left.and.bubble.right")
                Label("\(fmtInt(s.streak)) روز پیوسته", systemImage: "flame")
                Label("\(fmtInt(s.activeDays)) روز فعال", systemImage: "calendar")
            }
            .font(.system(size: 9))
            .foregroundStyle(.secondary)
            if store.stats.activity.count > 1 {
                ActivityChart(days: Array(store.stats.activity.suffix(16)))
                    .padding(.top, 2)
            }
        }
    }

    private var providerModelsSection: some View {
        let ordered = orderedProviders
        return VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "مدل‌های همه‌ی پروایدرها", subtitle: "نوار سهمیه یا مصرف هر مدل")
            if ordered.isEmpty {
                EmptyHint(text: "پروایدری برای نمایش انتخاب نشده")
            } else {
                ForEach(ordered) { p in
                    ProviderRow(status: p)
                }
            }
        }
    }

    private var orderedProviders: [ProviderStatus] {
        store.providers
            .filter { store.isProviderVisible($0.id) && !$0.models.isEmpty }
            .sorted {
                let a = store.providerOrderIndex($0.id)
                let b = store.providerOrderIndex($1.id)
                if a != b { return a < b }
                return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
    }

    private var usageSection: some View {
        let visible = store.modelUsage.filter { store.isVisible("oc:\($0.provider)/\($0.model)", category: $0.category) }
        return VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "مصرف مدل‌ها", subtitle: "تفکیک‌شده از تاریخچه‌ی OpenCode")
            if visible.isEmpty {
                EmptyHint(text: "مدلی برای نمایش انتخاب نشده")
            } else {
                ForEach(usageGroups(visible, grouping: store.config.grouping)) { group in
                    if store.config.grouping != .flat {
                        CategoryHeader(title: group.title, symbol: group.symbol)
                    }
                    ForEach(group.usage) { item in
                        UsageRow(usage: item, quota: store.quota(for: item.model))
                    }
                }
            }
        }
    }
}

// MARK: - API monitor

struct APIMonitorSection: View {
    @EnvironmentObject var store: Store

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: "رصد API ها", subtitle: "\(providerCount) سرویس")
            if let server = store.serverStatus, store.isProviderVisible(server.id) {
                ProviderDotRow(status: server)
            }
            ForEach(store.providers.filter { store.isProviderVisible($0.id) }) { p in
                ProviderDotRow(status: p)
            }
            if store.serverStatus == nil && store.providers.isEmpty {
                EmptyHint(text: "سرویسی شناسایی نشد")
            }
        }
    }

    private var providerCount: Int {
        let server = store.serverStatus.map { store.isProviderVisible($0.id) ? 1 : 0 } ?? 0
        return server + store.providers.filter { store.isProviderVisible($0.id) }.count
    }
}

struct ProviderDotRow: View {
    let status: ProviderStatus

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
            Text(status.name)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(statusText)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(dotColor)
            if status.latencyMs > 0 {
                Text("\(status.latencyMs)ms")
                    .font(.system(size: 8, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
            if let credits = status.credits {
                Badge(text: fmtCost(credits), color: .green)
            }
        }
        .padding(.vertical, 1)
    }

    private var dotColor: Color {
        if !status.online { return .red }
        return status.authorized ? .green : .yellow
    }

    private var statusText: String {
        if !status.online { return "قطع" }
        return status.authorized ? "متصل" : "بدون دسترسی"
    }
}


struct ProviderRow: View {
    @EnvironmentObject var store: Store
    let status: ProviderStatus
    @State private var expanded = ProcessInfo.processInfo.environment["OXYUSAGE_DEBUG_EXPAND"] == "1"
    @State private var query = ""

    private let pageSize = 60

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            header
            providerBar
            if expanded {
                expandedList
            }
        }
        .padding(.vertical, 3)
    }

    private var providerBar: some View {
        let usage = store.providerTotals[status.id] ?? 0
        let hasModels = !status.models.isEmpty
        if let quota = status.averageQuota {
            return AnyView(
                HStack(spacing: 6) {
                    QuotaBar(percent: quota).frame(height: 4)
                    Text("میانگین \(Int(quota.rounded()))%")
                        .font(.system(size: 8, design: .rounded))
                        .foregroundStyle(quotaColor(quota))
                        .frame(width: 60, alignment: .trailing)
                }
                .padding(.leading, 15)
            )
        }
        if hasModels {
            return AnyView(
                HStack(spacing: 6) {
                    UsageShareBar(value: usage, maxValue: store.maxProviderTotal).frame(height: 4)
                    Text(fmtTokens(usage))
                        .font(.system(size: 8, design: .rounded))
                        .foregroundStyle(usage > 0 ? .blue : .secondary)
                        .frame(width: 40, alignment: .trailing)
                }
                .padding(.leading, 15)
            )
        }
        return AnyView(EmptyView())
    }

    private var header: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(status.name)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    if let credits = status.credits {
                        Badge(text: fmtCost(credits), color: .green)
                    }
                }
                Text(subtitle)
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 1) {
                Text(statusText)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(dotColor)
                if status.latencyMs > 0 {
                    Text("\(status.latencyMs)ms")
                        .font(.system(size: 8, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
            }
            if !visibleModels.isEmpty {
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() }
                } label: {
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .frame(width: 12, height: 12)
                }
                .buttonStyle(.borderless)
            }
        }
    }

    private var expandedList: some View {
        VStack(alignment: .leading, spacing: 3) {
            if visibleModels.count > 12 {
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 8))
                        .foregroundStyle(.secondary)
                    TextField("جستجوی مدل…", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 9))
                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill").font(.system(size: 8))
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .padding(.horizontal, 5)
                .padding(.vertical, 3)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
            }
            ForEach(shownModels) { m in
                ModelBarRow(model: m, usage: usageIndex["\(status.id)/\(m.id)".lowercased()], maxUsage: maxUsage)
            }
            if shownModels.count < filteredModels.count {
                Text("\(filteredModels.count - shownModels.count) مدل دیگر — جستجو کنید")
                    .font(.system(size: 8))
                    .foregroundStyle(.tertiary)
            }
            if filteredModels.isEmpty {
                Text("مدلی با این نام پیدا نشد")
                    .font(.system(size: 8))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.leading, 15)
    }

    // MARK: Data helpers

    private var usageIndex: [String: ModelUsage] { store.usageIndex }

    private var visibleModels: [ProviderModel] {
        status.models.filter { store.isCategoryVisible(ModelCategory.of($0.id)) }
    }

    private var filteredModels: [ProviderModel] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let matched = q.isEmpty ? visibleModels : visibleModels.filter { $0.id.lowercased().contains(q) }
        return matched.sorted { a, b in
            let ra = a.remaining ?? 100
            let rb = b.remaining ?? 100
            if ra != rb { return ra < rb }
            return a.id.localizedCaseInsensitiveCompare(b.id) == .orderedAscending
        }
    }

    private var shownModels: [ProviderModel] {
        Array(filteredModels.prefix(pageSize))
    }

    private var maxUsage: Int {
        max(visibleModels.compactMap { usageIndex["\(status.id)/\($0.id)".lowercased()]?.total }.max() ?? 1, 1)
    }

    // MARK: Display helpers

    private var dotColor: Color {
        if !status.online { return .red }
        return status.authorized ? .green : .yellow
    }

    private var statusText: String {
        if !status.online { return "قطع" }
        return status.authorized ? "متصل" : "بدون دسترسی"
    }

    private var subtitle: String {
        var parts: [String] = []
        if let host = URL(string: status.baseURL)?.host {
            if let port = URL(string: status.baseURL)?.port {
                parts.append("\(host):\(port)")
            } else {
                parts.append(host)
            }
        } else if !status.baseURL.isEmpty {
            parts.append(status.baseURL)
        }
        if status.modelCount > 0 { parts.append("\(status.modelCount) مدل") }
        if status.kind == "local" { parts.append("محلی") }
        if let detail = status.detail { parts.append(detail) }
        if let error = status.error { parts.append(error) }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Model rows

struct ModelBarRow: View {
    let model: ProviderModel
    let usage: ModelUsage?
    let maxUsage: Int

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 3) {
                Text(model.id)
                    .font(.system(size: 9))
                    .lineLimit(1)
                if model.paidOnly { Badge(text: "پولی", color: .pink) }
                if model.thinking { Badge(text: "thinking", color: .purple) }
            }
            Spacer(minLength: 4)
            if let remaining = model.remaining {
                QuotaBar(percent: remaining)
                    .frame(width: 76)
                Text("\(Int(remaining.rounded()))%")
                    .font(.system(size: 8, weight: .semibold, design: .rounded))
                    .foregroundStyle(quotaColor(remaining))
                    .frame(width: 28, alignment: .trailing)
            } else if let usage {
                UsageShareBar(value: usage.total, maxValue: maxUsage)
                    .frame(width: 76)
                Text(fmtTokens(usage.total))
                    .font(.system(size: 8, weight: .semibold, design: .rounded))
                    .foregroundStyle(.blue)
                    .frame(width: 40, alignment: .trailing)
            } else {
                Capsule()
                    .fill(Color.secondary.opacity(0.08))
                    .frame(width: 76, height: 3)
                Text("—")
                    .font(.system(size: 8))
                    .foregroundStyle(.tertiary)
                    .frame(width: 28, alignment: .trailing)
            }
        }
        .padding(.vertical, 1)
    }
}

struct UsageShareBar: View {
    let value: Int
    let maxValue: Int

    var body: some View {
        let ratio = maxValue > 0 ? Double(value) / Double(maxValue) : 0
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.15))
                if ratio > 0 {
                    Capsule()
                        .fill(Color.blue.opacity(0.8))
                        .frame(width: max(2, geo.size.width * CGFloat(ratio)))
                }
            }
        }
        .frame(height: 4)
    }
}

struct UsageRow: View {
    let usage: ModelUsage
    let quota: Double?

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(usage.model)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                Text(usage.provider)
                    .font(.system(size: 8))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if let quota {
                QuotaBar(percent: quota)
                    .frame(width: 50)
            }
            VStack(alignment: .trailing, spacing: 1) {
                Text(fmtTokens(usage.total))
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                Text(fmtCost(usage.cost))
                    .font(.system(size: 8))
                    .foregroundStyle(.secondary)
            }
            .frame(width: 58, alignment: .trailing)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Settings

struct SettingsView: View {
    @EnvironmentObject var store: Store
    @State private var expandedCategories: Set<String> = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                generalSection
                providersSection
                providerOrderSection
                modelsSection
                systemSection
            }
            .padding(12)
        }
    }

    private var generalSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "نمایش", subtitle: "شخصی‌سازی ویجت")
            settingRow("فاصله‌ی به‌روزرسانی") {
                Picker("", selection: Binding(get: { store.config.refreshSeconds }, set: { store.setRefresh($0) })) {
                    Text("۳۰ ثانیه").tag(30)
                    Text("۱ دقیقه").tag(60)
                    Text("۲ دقیقه").tag(120)
                    Text("۵ دقیقه").tag(300)
                    Text("۱۵ دقیقه").tag(900)
                }
                .labelsHidden()
                .frame(width: 110)
            }
            settingRow("گروه‌بندی مدل‌ها") {
                Picker("", selection: Binding(get: { store.config.grouping }, set: { store.setGrouping($0) })) {
                    ForEach(GroupingMode.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .frame(width: 150)
            }
            settingRow("نمایش روی نوار منو") {
                Picker("", selection: Binding(get: { store.config.menuBarMode }, set: { store.setMenuBarMode($0) })) {
                    ForEach(MenuBarMode.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .frame(width: 130)
            }
            Toggle(isOn: Binding(get: { store.config.rtl }, set: { store.setRTL($0) })) {
                Text("چیدمان راست‌به‌چپ").font(.system(size: 12))
            }
            .toggleStyle(.switch).controlSize(.mini)
            Toggle(isOn: Binding(get: { store.config.showAPIMonitor }, set: { store.setShowAPIMonitor($0) })) {
                Text("نمایش رصد API ها").font(.system(size: 12))
            }
            .toggleStyle(.switch).controlSize(.mini)
            Toggle(isOn: Binding(get: { store.config.showOpenCode }, set: { store.setShowOpenCode($0) })) {
                Text("نمایش مصرف مدل‌ها").font(.system(size: 12))
            }
            .toggleStyle(.switch).controlSize(.mini)
        }
    }

    private var providersSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: "API های متصل", subtitle: "انتخاب سرویس‌های قابل رصد")
            if let server = store.serverStatus {
                providerToggle(id: server.id, name: server.name)
            }
            ForEach(store.providers) { p in
                providerToggle(id: p.id, name: p.name)
            }
            if store.providers.isEmpty {
                EmptyHint(text: "پس از اتصال، سرویس‌ها اینجا فهرست می‌شوند")
            }
        }
    }

    private var providerOrderSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: "ترتیب پروایدرها", subtitle: "")
            let ordered = store.providers.sorted {
                let a = store.providerOrderIndex($0.id)
                let b = store.providerOrderIndex($1.id)
                if a != b { return a < b }
                return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
            ForEach(Array(ordered.enumerated()), id: \.element.id) { i, p in
                HStack(spacing: 6) {
                    Text("\(i + 1)").font(.system(size: 9)).foregroundStyle(.secondary).frame(width: 14)
                    Text(p.name).font(.system(size: 11)).lineLimit(1)
                    Spacer()
                    Button {
                        store.moveProvider(p.id, up: i > 0)
                    } label: {
                        Image(systemName: "chevron.up").font(.system(size: 9))
                    }
                    .buttonStyle(.borderless)
                    .disabled(i == 0)
                    Button {
                        store.moveProvider(p.id, up: false)
                    } label: {
                        Image(systemName: "chevron.down").font(.system(size: 9))
                    }
                    .buttonStyle(.borderless)
                    .disabled(i == ordered.count - 1)
                }
            }
        }
    }

    private var modelsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: "مدل‌ها", subtitle: "به تفکیک دسته‌بندی")
            ForEach(ModelCategory.allCases) { category in
                let oxy = store.oxyModels.filter { $0.category == category }
                let usage = store.modelUsage.filter { $0.category == category }
                if !oxy.isEmpty || !usage.isEmpty {
                    categoryGroup(category, oxy: oxy, usage: usage)
                }
            }
        }
    }

    private var systemSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "سیستم", subtitle: "")
            Toggle(isOn: Binding(get: { store.config.launchAtLogin }, set: { store.setLaunchAtLogin($0) })) {
                Text("اجرا هنگام ورود به سیستم").font(.system(size: 12))
            }
            .toggleStyle(.switch).controlSize(.mini)
            HStack {
                Button("بازنشانی تنظیمات") { store.resetConfig() }
                    .controlSize(.small)
                Spacer()
                Button("به‌روزرسانی") { store.refresh() }
                    .controlSize(.small)
            }
        }
    }

    // MARK: Settings helpers

    private func settingRow<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack {
            Text(title).font(.system(size: 12))
            Spacer()
            content()
        }
    }

    private func providerToggle(id: String, name: String) -> some View {
        Toggle(isOn: Binding(get: { store.isProviderVisible(id) }, set: { store.setProviderVisible($0, id: id) })) {
            Text(name).font(.system(size: 11))
        }
        .toggleStyle(.switch)
        .controlSize(.mini)
    }

    private func categoryGroup(_ category: ModelCategory, oxy: [OxyModel], usage: [ModelUsage]) -> some View {
        let isExpanded = expandedCategories.contains(category.rawValue)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: category.symbol)
                    .font(.system(size: 10))
                    .frame(width: 14)
                Text(category.title)
                    .font(.system(size: 11, weight: .semibold))
                Text("\(oxy.count + usage.count)")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    store.setCategoryVisible(!store.isCategoryVisible(category), category: category)
                } label: {
                    Image(systemName: store.isCategoryVisible(category) ? "eye" : "eye.slash")
                        .font(.system(size: 10))
                }
                .buttonStyle(.borderless)
                Button {
                    withAnimation(.easeOut(duration: 0.15)) {
                        if isExpanded { expandedCategories.remove(category.rawValue) }
                        else { expandedCategories.insert(category.rawValue) }
                    }
                } label: {
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                }
                .buttonStyle(.borderless)
            }
            if isExpanded {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(oxy) { m in
                        modelToggle(key: "oxy:\(m.id)", title: "\(m.id) · Oxy", category: category)
                    }
                    ForEach(usage) { u in
                        modelToggle(key: "oc:\(u.provider)/\(u.model)", title: "\(u.model) · \(u.provider)", category: category)
                    }
                }
                .padding(.leading, 20)
            }
        }
    }

    private func modelToggle(key: String, title: String, category: ModelCategory) -> some View {
        Toggle(isOn: Binding(
            get: { store.isVisible(key, category: category) },
            set: { store.setVisible($0, modelKey: key, category: category) }
        )) {
            Text(title)
                .font(.system(size: 10))
                .lineLimit(1)
        }
        .toggleStyle(.switch)
        .controlSize(.mini)
    }
}

// MARK: - Grouping

func oxyGroups(_ models: [OxyModel], grouping: GroupingMode) -> [DisplayGroup] {
    switch grouping {
    case .flat:
        return [DisplayGroup(id: "all", title: "همه", symbol: "square.grid.2x2",
                             oxy: models.sorted { $0.remainingPercent < $1.remainingPercent }, usage: [])]
    case .family:
        return ModelCategory.allCases.compactMap { c in
            let list = models.filter { $0.category == c }
            guard !list.isEmpty else { return nil }
            return DisplayGroup(id: c.rawValue, title: c.title, symbol: c.symbol,
                                oxy: list.sorted { $0.remainingPercent < $1.remainingPercent }, usage: [])
        }
    case .tier:
        let free = models.filter { !$0.paidOnly }
        let paid = models.filter { $0.paidOnly }
        var groups: [DisplayGroup] = []
        if !free.isEmpty {
            groups.append(DisplayGroup(id: "free", title: "رایگان", symbol: "checkmark.seal", oxy: free, usage: []))
        }
        if !paid.isEmpty {
            groups.append(DisplayGroup(id: "paid", title: "پولی", symbol: "creditcard", oxy: paid, usage: []))
        }
        return groups
    }
}

func usageGroups(_ usage: [ModelUsage], grouping: GroupingMode) -> [DisplayGroup] {
    switch grouping {
    case .flat:
        return [DisplayGroup(id: "all", title: "همه", symbol: "square.grid.2x2", oxy: [],
                             usage: usage.sorted { $0.total > $1.total })]
    case .family:
        return ModelCategory.allCases.compactMap { c in
            let list = usage.filter { $0.category == c }
            guard !list.isEmpty else { return nil }
            return DisplayGroup(id: c.rawValue, title: c.title, symbol: c.symbol, oxy: [],
                                usage: list.sorted { $0.total > $1.total })
        }
    case .tier:
        let free = usage.filter { $0.cost <= 0 }
        let paid = usage.filter { $0.cost > 0 }
        var groups: [DisplayGroup] = []
        if !free.isEmpty {
            groups.append(DisplayGroup(id: "free", title: "رایگان", symbol: "checkmark.seal", oxy: [],
                                       usage: free.sorted { $0.total > $1.total }))
        }
        if !paid.isEmpty {
            groups.append(DisplayGroup(id: "paid", title: "هزینه‌دار", symbol: "creditcard", oxy: [],
                                       usage: paid.sorted { $0.cost > $1.cost }))
        }
        return groups
    }
}

// MARK: - Shared components

struct SectionHeader: View {
    let title: String
    let subtitle: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title).font(.system(size: 12, weight: .bold))
            if !subtitle.isEmpty {
                Text(subtitle).font(.system(size: 9)).foregroundStyle(.secondary)
            }
            Spacer()
        }
    }
}

struct CategoryHeader: View {
    let title: String
    let symbol: String

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 9))
            Text(title).font(.system(size: 10, weight: .semibold))
            Spacer()
        }
        .foregroundStyle(.secondary)
        .padding(.top, 2)
    }
}

struct MetricCard: View {
    let title: String
    let value: String
    let icon: String
    let tint: Color

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 12))
                .foregroundStyle(tint)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 0) {
                Text(value)
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(title)
                    .font(.system(size: 8))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct QuotaBar: View {
    let percent: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.15))
                Capsule()
                    .fill(LinearGradient(colors: [color.opacity(0.7), color], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(2, geo.size.width * CGFloat(max(0, min(100, percent)) / 100)))
            }
        }
        .frame(height: 5)
    }

    private var color: Color { quotaColor(percent) }
}

struct Badge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.system(size: 7, weight: .bold))
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}

struct EmptyHint: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 9))
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 2)
    }
}

struct ActivityChart: View {
    let days: [ActivityDay]

    var body: some View {
        let maxValue = max(days.map(\.steps).max() ?? 1, 1)
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(days) { day in
                VStack(spacing: 2) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.accentColor.opacity(0.25 + 0.75 * Double(day.steps) / Double(maxValue)))
                        .frame(height: max(2, 30 * CGFloat(day.steps) / CGFloat(maxValue)))
                    Text(dayLabel(day.date))
                        .font(.system(size: 6))
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 40)
    }

    private func dayLabel(_ date: String) -> String {
        let parts = date.split(separator: "-")
        return parts.count == 3 ? String(Int(parts[2]) ?? 0) : ""
    }
}

// MARK: - Helpers

func quotaColor(_ percent: Double) -> Color {
    if percent >= 50 { return .green }
    if percent >= 20 { return .orange }
    return .red
}

func timeString(_ date: Date) -> String {
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss"
    return f.string(from: date)
}
