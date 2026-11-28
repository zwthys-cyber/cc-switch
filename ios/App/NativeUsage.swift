import Charts
import SwiftUI

struct NativeUsageScreen: View {
    private enum Range: String, CaseIterable, Identifiable {
        case today = "今天", week = "近 7 天", month = "近 30 天", all = "全部"
        var id: Self { self }

        func start(relativeTo now: Date) -> Date? {
            let calendar = Calendar.current
            let day = calendar.startOfDay(for: now)
            switch self {
            case .today: return day
            case .week: return calendar.date(byAdding: .day, value: -6, to: day)
            case .month: return calendar.date(byAdding: .day, value: -29, to: day)
            case .all: return nil
            }
        }
    }

    private enum Page: String, CaseIterable, Identifiable {
        case overview = "概览", providers = "供应商", models = "模型", requests = "请求"
        var id: Self { self }
    }

    private enum TrendMetric: String, CaseIterable, Identifiable {
        case requests = "请求", tokens = "Token", cost = "费用"
        var id: Self { self }

        func value(for day: Day, display: UsageDisplayPreferences) -> Double {
            switch self {
            case .requests: Double(day.requestCount)
            case .tokens: Double(day.totalTokens)
            case .cost: display.amount(day.totalCost).map { NSDecimalNumber(decimal: $0).doubleValue } ?? 0
            }
        }

        func spokenValue(for day: Day, display: UsageDisplayPreferences) -> String {
            switch self {
            case .requests: day.requestCount.formatted() + " 次请求"
            case .tokens: day.totalTokens.formatted() + " Token"
            case .cost: display.money(day.totalCost)
            }
        }
    }

    private struct Selection: Equatable {
        var tool: WorkspaceTool?
        var range = Range.month
        var page = Page.overview
        var provider: String?
        var model: String?
    }

    private struct Day: Decodable, Identifiable {
        let date: String
        let requestCount: Int
        let totalCost: String
        let totalTokens: Int
        var id: String { date }
    }

    private struct ProviderStat: Decodable, Identifiable {
        let providerId: String
        let appType: String
        let providerName: String
        let requestCount: Int
        let totalTokens: Int
        let totalCost: String
        var id: String { "\(appType):\(providerId)" }
    }

    private struct ModelStat: Decodable, Identifiable {
        let model: String
        let requestCount: Int
        let totalTokens: Int
        let totalCost: String
        var id: String { model }
    }

    private struct RequestList: Decodable {
        let data: [Request]
        let total: Int
    }

    private struct Request: Decodable, Identifiable {
        let requestId: String
        let providerName: String?
        let appType: String
        let model: String
        let inputTokens: Int
        let outputTokens: Int
        let cacheReadTokens: Int
        let totalCostUsd: String
        let latencyMs: Int
        let firstTokenMs: Int?
        let statusCode: Int
        let errorMessage: String?
        let createdAt: Int64
        let dataSource: String?
        var id: String { requestId }
        var date: Date { Date(timeIntervalSince1970: TimeInterval(createdAt)) }
    }

    private struct SyncReport: Decodable {
        let imported: Int
        let errors: [String]
        let suspectedDuplicates: Int?
        let deferredFiles: Int?
    }

    private struct ScanSettings: Decodable { let sessionAutoSyncEnabled: Bool }

    let service: any NativeWorkspaceService
    let api: NativeWorkspaceAPI?
    @State private var selection = Selection()
    @State private var applied: Selection?
    @State private var summary: WorkspaceUsage?
    @State private var days = [Day]()
    @State private var metric = TrendMetric.requests
    @State private var providers = [ProviderStat]()
    @State private var models = [ModelStat]()
    @State private var requests = [Request]()
    @State private var requestTotal = 0
    @State private var nextPage = 0
    @State private var moreLoading = false
    @State private var generation = UUID()
    @State private var requestFilters: [String: Any] = [:]
    @State private var error: String?
    @State private var trendError: String?
    @State private var syncing = false
    @State private var syncMessage: String?

    @State private var showingSettings = false
    @State private var autoScan: Bool?
    @State private var lastScan: Date?
    @State private var scanStatusError: String?
    @State private var refreshingRates = false
    @State private var rateError: String?
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("nativeUsage.display") private var displayData = Data()
    @AppStorage("nativeUsage.scanInterval") private var scanInterval = 60

    private var displayPreferences: Binding<UsageDisplayPreferences> {
        Binding(
            get: { (try? JSONDecoder().decode(UsageDisplayPreferences.self, from: displayData)) ?? UsageDisplayPreferences() },
            set: { if let data = try? JSONEncoder().encode($0) { displayData = data } }
        )
    }

    private var display: UsageDisplayPreferences { displayPreferences.wrappedValue }

    private var automaticRatesActive: Bool {
        api != nil && scenePhase == .active && display.rateSource == .automatic && display.currency != .USD
    }

    var body: some View {
        List {
            if api != nil {
                filters
            }
            if let error, applied == selection {
                WorkspaceLoadError(message: error, retry: load)
            }
            if applied != selection {
                ProgressView("正在读取用量")
            } else {
                switch selection.page {
                case .overview: overview
                case .providers: providerRows
                case .models: modelRows
                case .requests: requestRows
                }
            }
        }
        .navigationTitle("用量")
        .toolbar {
            if api != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("设置") { showingSettings = true }
                        .accessibilityIdentifier("usage-settings")
                }
            }
        }
        .sheet(isPresented: $showingSettings) {
            if let api {
                WorkspaceUsageSettings(
                    api: api, display: displayPreferences, scanInterval: $scanInterval,
                    autoScan: autoScan, lastScan: lastScan, scanStatusError: scanStatusError,
                    operationMessage: syncMessage, busy: syncing, refreshingRates: refreshingRates,
                    rateError: rateError, onLoadScanStatus: loadScanStatus, onToggleAutoScan: setAutoScan,
                    onSync: { await sync() }, onRebuild: { await sync(rebuild: true) },
                    onRefreshRates: refreshRates
                )
                .task { await loadScanStatus() }
            }
        }
        .task(id: selection) { await load() }
        .task(id: scenePhase) { if scenePhase == .active { await loadScanStatus() } }
        .task(id: autoScan == true && !showingSettings && scenePhase == .active ? scanInterval : nil) {
            await scanWhileVisible()
        }
        .task(id: automaticRatesActive) {
            if automaticRatesActive && display.refreshDue { await refreshRates() }
        }
        .refreshable {
            await load()
            await loadScanStatus()
        }
    }

    private var filters: some View {
        Section {
            Picker("时间", selection: $selection.range) {
                ForEach(Range.allCases) { Text($0.rawValue).tag($0) }
            }
            Picker("应用", selection: Binding(
                get: { selection.tool },
                set: { tool in
                    var next = selection
                    next.tool = tool
                    next.provider = nil
                    next.model = nil
                    selection = next
                }
            )) {
                Text("全部应用").tag(Optional<WorkspaceTool>.none)
                ForEach(WorkspaceTool.allCases) { Text($0.title).tag(Optional($0)) }
            }
            if let provider = selection.provider {
                Button("清除供应商筛选（\(provider)）", systemImage: "xmark.circle") { selection.provider = nil }
            }
            if let model = selection.model {
                Button("清除模型筛选（\(model)）", systemImage: "xmark.circle") { selection.model = nil }
            }
            Picker("用量视图", selection: $selection.page) {
                ForEach(Page.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
        }
    }

    @ViewBuilder
    private var overview: some View {
        if let summary {
            Section(api == nil || selection.range == .all ? "累计用量" : "区间用量") {
                LabeledContent("请求数", value: summary.totalRequests.formatted())
                LabeledContent("输入 Token", value: summary.totalInputTokens.formatted())
                LabeledContent("输出 Token", value: summary.totalOutputTokens.formatted())
                if let cached = summary.totalCacheReadTokens {
                    LabeledContent("缓存命中 Token", value: cached.formatted())
                }
                if let rate = summary.successRate {
                    LabeledContent("成功率", value: (rate / 100).formatted(.percent.precision(.fractionLength(1))))
                }
                LabeledContent("费用", value: display.money(summary.totalCost))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("费用")
                    .accessibilityValue(display.money(summary.totalCost))
                    .accessibilityIdentifier("usage-total-cost")
            }
        }
        if let trendError {
            WorkspaceLoadError(message: trendError, retry: load)
        } else if !days.isEmpty {
            Section(selection.range == .today ? "每小时趋势" : (selection.range == .all ? "每日趋势（近 30 天）" : "每日趋势")) {
                Picker("趋势指标", selection: $metric) {
                    ForEach(TrendMetric.allCases) { option in Text(option.rawValue).tag(option) }
                }
                .pickerStyle(.segmented)
                let stride = max(1, (days.count + 4) / 5)
                let ticks = days.enumerated().compactMap { index, day in index.isMultiple(of: stride) ? day.date : nil }
                let preferences = display
                Chart(days) { day in
                    let x = PlottableValue.value("日期", day.date)
                    let y = PlottableValue.value(metric.rawValue, metric.value(for: day, display: preferences))
                    switch preferences.chartStyle {
                    case .bars:
                        BarMark(x: x, y: y)
                            .foregroundStyle(Color.indigo.gradient)
                            .accessibilityLabel(Text(day.date))
                            .accessibilityValue(Text(metric.spokenValue(for: day, display: preferences)))
                    case .area:
                        AreaMark(x: x, y: y)
                            .foregroundStyle(Color.indigo.opacity(0.2).gradient)
                            .accessibilityHidden(true)
                        LineMark(x: x, y: y)
                            .foregroundStyle(Color.indigo)
                            .accessibilityLabel(Text(day.date))
                            .accessibilityValue(Text(metric.spokenValue(for: day, display: preferences)))
                    }
                }
                .chartYAxis {
                    AxisMarks { tick in
                        AxisGridLine()
                        AxisTick()
                        AxisValueLabel {
                            if let value = tick.as(Double.self) {
                                if metric == .cost {
                                    Text("\(preferences.currency.rawValue) \(value.formatted())")
                                } else {
                                    Text(value.formatted())
                                }
                            }
                        }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: ticks) { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let date = value.as(String.self) { Text(String(date.suffix(5))) }
                        }
                    }
                }
                .frame(height: 180)
            }
        }
    }

    private var providerRows: some View {
        Section {
            if providers.isEmpty, error == nil {
                ContentUnavailableView("暂无供应商用量", systemImage: "chart.bar")
            }
            ForEach(providers) { stat in
                Button {
                    var next = selection
                    next.provider = stat.providerName
                    next.tool = WorkspaceTool(rawValue: stat.appType) ?? selection.tool
                    next.page = .requests
                    selection = next
                } label: {
                    statRow(stat.providerName, subtitle: toolName(stat.appType),
                            requests: stat.requestCount, tokens: stat.totalTokens, cost: stat.totalCost)
                }
            }
        }
    }

    private var modelRows: some View {
        Section {
            if models.isEmpty, error == nil {
                ContentUnavailableView("暂无模型用量", systemImage: "chart.bar")
            }
            ForEach(models) { stat in
                Button {
                    selection.model = stat.model
                    selection.page = .requests
                } label: {
                    statRow(stat.model, subtitle: nil, requests: stat.requestCount, tokens: stat.totalTokens, cost: stat.totalCost)
                }
            }
        }
    }

    private var requestRows: some View {
        Section {
            if requests.isEmpty, error == nil {
                ContentUnavailableView("暂无请求记录", systemImage: "list.bullet.rectangle")
            }
            ForEach(requests) { request in
                NavigationLink {
                    requestDetail(request)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(request.model).font(.body.weight(.medium))
                        Text([request.providerName ?? toolName(request.appType),
                              request.date.formatted(date: .abbreviated, time: .shortened),
                              String(request.statusCode)].joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if requests.count < requestTotal {
                Button("加载更多") { Task { await loadMore() } }.disabled(moreLoading)
                if moreLoading { ProgressView().controlSize(.small) }
            }
        }
    }

    private func statRow(_ title: String, subtitle: String?, requests: Int, tokens: Int, cost: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).foregroundStyle(.primary).font(.body.weight(.medium))
            if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
            Text("\(requests.formatted()) 次请求 · \(tokens.formatted()) Token · \(display.money(cost))")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func requestDetail(_ item: Request) -> some View {
        List {
            Section("请求") {
                LabeledContent("模型", value: item.model)
                LabeledContent("供应商", value: item.providerName ?? toolName(item.appType))
                LabeledContent("时间", value: item.date.formatted(date: .abbreviated, time: .standard))
                LabeledContent("状态码", value: String(item.statusCode))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("状态码")
                    .accessibilityValue(String(item.statusCode))
                    .accessibilityIdentifier("usage-request-status")
                if let source = item.dataSource { LabeledContent("来源", value: source) }
                if let message = item.errorMessage, !message.isEmpty { Text(verbatim: message).textSelection(.enabled) }
            }
            Section("统计") {
                LabeledContent("输入 Token", value: item.inputTokens.formatted())
                LabeledContent("输出 Token", value: item.outputTokens.formatted())
                LabeledContent("缓存命中 Token", value: item.cacheReadTokens.formatted())
                LabeledContent("耗时", value: item.latencyMs.formatted() + " ms")
                if let first = item.firstTokenMs { LabeledContent("首字耗时", value: first.formatted() + " ms") }
                LabeledContent("费用", value: display.money(item.totalCostUsd))
            }
        }
        .navigationTitle("请求详情")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func toolName(_ id: String) -> String { WorkspaceTool(rawValue: id)?.title ?? id }

    private func filters(for target: Selection, now: Date, limitTrend: Bool = false) -> [String: Any] {
        let range = limitTrend && target.range == .all ? Range.month : target.range
        var values: [String: Any] = ["endDate": Int64(now.timeIntervalSince1970)]
        if let start = range.start(relativeTo: now) { values["startDate"] = Int64(start.timeIntervalSince1970) }
        if let tool = target.tool { values["appType"] = tool.id }
        if let provider = target.provider { values["providerName"] = provider }
        if let model = target.model { values["model"] = model }
        return values
    }

    private func load() async {
        let target = selection
        let run = UUID()
        generation = run
        let now = Date()
        let query = filters(for: target, now: now)
        error = nil
        trendError = nil
        applied = nil
        switch target.page {
        case .overview: summary = nil; days = []
        case .providers: providers = []
        case .models: models = []
        case .requests: requests = []; requestTotal = 0; nextPage = 0
        }
        do {
            if let api {
                switch target.page {
                case .overview:
                    let trendQuery = filters(for: target, now: now, limitTrend: true)
                    async let metrics: WorkspaceUsage = api.invoke("get_usage_summary", args: query)
                    async let timeline: [Day]? = try? api.invoke("get_usage_trends", args: trendQuery)
                    let (totals, trend) = (try await metrics, await timeline)
                    guard !Task.isCancelled, selection == target, generation == run else { return }
                    summary = totals
                    days = trend ?? []
                    if trend == nil { trendError = "暂时无法读取每日趋势。" }
                case .providers:
                    let rows: [ProviderStat] = try await api.invoke("get_provider_stats", args: query)
                    guard !Task.isCancelled, selection == target, generation == run else { return }
                    providers = rows
                case .models:
                    let rows: [ModelStat] = try await api.invoke("get_model_stats", args: query)
                    guard !Task.isCancelled, selection == target, generation == run else { return }
                    models = rows
                case .requests:
                    let result: RequestList = try await api.invoke("get_request_logs", args: [
                        "filters": query, "page": 0, "pageSize": 25,
                    ])
                    guard !Task.isCancelled, selection == target, generation == run else { return }
                    requestFilters = query
                    requests = result.data
                    requestTotal = result.total
                    nextPage = 1
                }
            } else {
                let value = try await service.usage()
                guard !Task.isCancelled, generation == run else { return }
                summary = value
            }
            applied = target
        } catch {
            guard !Task.isCancelled, selection == target, generation == run else { return }
            self.error = error.localizedDescription
            applied = target
        }
    }

    private func loadMore() async {
        guard let api, !moreLoading, selection == applied, requests.count < requestTotal else { return }
        let target = selection
        let page = nextPage
        let run = generation
        moreLoading = true
        defer { moreLoading = false }
        do {
            let result: RequestList = try await api.invoke("get_request_logs", args: [
                "filters": requestFilters, "page": page, "pageSize": 25,
            ])
            guard !Task.isCancelled, selection == target, applied == target, nextPage == page, generation == run else { return }
            let ids = Set(requests.map(\.id))
            requests.append(contentsOf: result.data.filter { !ids.contains($0.id) })
            requestTotal = result.data.isEmpty ? requests.count : result.total
            nextPage += 1
            error = nil
        } catch {
            if !Task.isCancelled, selection == target, generation == run { self.error = error.localizedDescription }
        }
    }

    private func loadScanStatus() async {
        guard let api else { return }
        do {
            let settings: ScanSettings = try await api.invoke("get_settings")
            await updateLastScan(api)
            guard !Task.isCancelled else { return }
            autoScan = settings.sessionAutoSyncEnabled
            scanStatusError = nil
        } catch {
            if !Task.isCancelled { scanStatusError = error.localizedDescription }
        }
    }

    private func updateLastScan(_ api: NativeWorkspaceAPI) async {
        do {
            let stamp: Int64? = try await api.invoke("get_session_usage_last_sync")
            guard !Task.isCancelled else { return }
            lastScan = stamp.map { Date(timeIntervalSince1970: Double($0) / 1000) }
        } catch {
            // A transient status read should keep the last known scan time visible.
        }
    }

    private func setAutoScan(_ enabled: Bool) async {
        guard let api, !syncing else { return }
        syncing = true
        defer { syncing = false }
        do {
            let _: HostEmptyResult = try await api.invoke("set_session_auto_sync_enabled", args: ["enabled": enabled])
            autoScan = enabled
            scanStatusError = nil
        } catch {
            scanStatusError = error.localizedDescription
        }
    }

    private func scanWhileVisible() async {
        guard api != nil, autoScan == true, !showingSettings, scenePhase == .active else { return }
        let interval = [5, 10, 30, 60].contains(scanInterval) ? scanInterval : 60
        while !Task.isCancelled {
            if lastScan.map({ Date().timeIntervalSince($0) >= Double(interval) }) ?? true {
                await sync(silent: true)
            }
            do {
                try await Task.sleep(for: .seconds(interval))
            } catch {
                return
            }
        }
    }

    private func sync(rebuild: Bool = false, silent: Bool = false) async {
        guard let api, !syncing, !Task.isCancelled else { return }
        syncing = true
        if !silent { syncMessage = nil }
        defer { syncing = false }
        do {
            let command = rebuild ? "rebuild_codex_usage" : "sync_session_usage"
            let report: SyncReport = try await api.invoke(command, args: silent ? ["automatic": true] : [:])
            guard !Task.isCancelled else { return }
            if rebuild {
                syncMessage = "已重建 Codex 用量，导入 \(report.imported) 条，错误 \(report.errors.count) 项，疑似重复 \(report.suspectedDuplicates ?? 0) 条，暂缓 \(report.deferredFiles ?? 0) 个文件。"
            } else if !silent {
                syncMessage = report.errors.isEmpty
                    ? "已导入 \(report.imported) 条记录。"
                    : "已导入 \(report.imported) 条记录，\(report.errors.count) 项未能同步。"
            }
            await updateLastScan(api)
            if rebuild || !silent || report.imported > 0 { await load() }
        } catch {
            if !silent, !Task.isCancelled { syncMessage = error.localizedDescription }
        }
    }

    private func refreshRates() async {
        guard let api, display.currency != .USD, display.rateSource == .automatic, !refreshingRates else { return }
        refreshingRates = true
        rateError = nil
        defer { refreshingRates = false }
        do {
            let quote: UsageDisplayPreferences.Quote = try await api.invoke("fetch_exchange_rates")
            guard !Task.isCancelled else { return }
            displayPreferences.wrappedValue.quote = quote
        } catch {
            if !Task.isCancelled {
                rateError = "暂时无法获取汇率，正在使用上次汇率、手动汇率或预设值。"
            }
        }
    }
}
