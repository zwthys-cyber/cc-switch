import SwiftUI

struct UsageDisplayPreferences: Codable {
    enum Currency: String, Codable, CaseIterable, Identifiable {
        case USD, CNY, EUR, JPY, TWD, TRY, KRW

        var id: Self { self }

        var fallbackRate: Double {
            switch self {
            case .USD: 1
            case .CNY: 6.8
            case .EUR: 0.87
            case .JPY: 158
            case .TWD: 32
            case .TRY: 48
            case .KRW: 1325
            }
        }

        var title: String {
            let name = Locale(identifier: "zh-Hans").localizedString(forCurrencyCode: rawValue) ?? rawValue
            return "\(name) · \(rawValue)"
        }
    }

    enum RateSource: String, Codable, CaseIterable, Identifiable {
        case manual = "手动填写", automatic = "自动获取"
        var id: Self { self }
    }

    enum ChartStyle: String, Codable, CaseIterable, Identifiable {
        case bars = "柱形图", area = "曲线面积图"
        var id: Self { self }
    }

    struct Quote: Codable {
        let rates: [String: Double]
        let fetchedAt: Int64
        let source: String

        var date: Date { Date(timeIntervalSince1970: Double(fetchedAt) / 1000) }
        var attribution: (name: String, url: URL) {
            if source == "floatrates.com" {
                return ("FloatRates", URL(string: "https://www.floatrates.com/")!)
            }
            return ("ExchangeRate-API", URL(string: "https://www.exchangerate-api.com/")!)
        }
    }

    var currency = Currency.USD
    var rateSource = RateSource.manual
    var chartStyle = ChartStyle.bars
    var manualRates: [String: Double] = [:]
    var quote: Quote?

    var rate: Double {
        if currency == .USD { return 1 }
        if rateSource == .automatic, let value = quote?.rates[currency.rawValue], Self.validRate(value) {
            return value
        }
        if let value = manualRates[currency.rawValue], Self.validRate(value) { return value }
        return currency.fallbackRate
    }

    var refreshDue: Bool {
        guard currency != .USD, rateSource == .automatic else { return false }
        guard let date = quote?.date else { return true }
        return Date().timeIntervalSince(date) >= 12 * 60 * 60
    }

    private static let posix = Locale(identifier: "en_US_POSIX")

    static func validRate(_ number: Double) -> Bool { number.isFinite && number > 0 }

    func amount(_ usd: String) -> Decimal? {
        guard Double(usd)?.isFinite == true,
              let base = Decimal(string: usd, locale: Self.posix),
              let multiplier = Decimal(string: String(rate), locale: Self.posix) else { return nil }
        let total = base * multiplier
        return total.isNaN ? nil : total
    }

    func money(_ usd: String) -> String {
        guard let value = amount(usd) else { return "—" }
        let amount = value != 0 && abs(value) < Decimal(1) / Decimal(1_000_000)
            ? NSDecimalNumber(decimal: value).stringValue
            : value.formatted(.number.precision(.fractionLength(2...6)))
        return "\(currency.rawValue) \(amount)"
    }
}

struct WorkspaceUsageSettings: View {
    let api: NativeWorkspaceAPI
    @Binding var display: UsageDisplayPreferences
    @Binding var scanInterval: Int
    let autoScan: Bool?
    let lastScan: Date?
    let scanStatusError: String?
    let operationMessage: String?
    let busy: Bool
    let refreshingRates: Bool
    let rateError: String?
    let onLoadScanStatus: () async -> Void
    let onToggleAutoScan: (Bool) async -> Void
    let onSync: () async -> Void
    let onRebuild: () async -> Void
    let onRefreshRates: () async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var rateDraft = ""
    @State private var manualError = false
    @State private var confirmRebuild = false
    @FocusState private var editingRate: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section("费用与趋势") {
                    Picker("显示币种", selection: $display.currency) {
                        ForEach(UsageDisplayPreferences.Currency.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("usage-currency-picker")
                    if display.currency != .USD { exchangeRate }
                    Picker("趋势图样式", selection: $display.chartStyle) {
                        ForEach(UsageDisplayPreferences.ChartStyle.allCases) { Text($0.rawValue).tag($0) }
                    }
                }
                Section {
                    if let autoScan {
                        Toggle("自动扫描会话记录", isOn: Binding(
                            get: { autoScan },
                            set: { value in Task { await onToggleAutoScan(value) } }
                        ))
                        .disabled(busy)
                        if autoScan {
                            Picker("用量页扫描间隔", selection: $scanInterval) {
                                ForEach([5, 10, 30, 60], id: \.self) { interval in
                                    Text("\(interval) 秒").tag(interval)
                                }
                            }
                        }
                    } else if scanStatusError == nil {
                        ProgressView("正在读取扫描设置")
                    }
                    if let scanStatusError {
                        WorkspaceLoadError(message: scanStatusError, retry: onLoadScanStatus)
                    }
                    if let lastScan {
                        LabeledContent("上次扫描", value: lastScan.formatted(date: .abbreviated, time: .shortened))
                    }
                    Button("立即同步会话用量", systemImage: "arrow.triangle.2.circlepath") { Task { await onSync() } }
                        .disabled(busy)
                        .accessibilityIdentifier("usage-sync-now")
                    if busy { ProgressView("正在更新") }
                    if let operationMessage { Text(operationMessage).font(.footnote) }
                } header: {
                    Text("会话用量")
                } footer: {
                    Text("开启后，主机会定期扫描。iPhone 在用量页停留时也会按所选间隔扫描。")
                }
                Section("主机维护") {
                    NavigationLink("路由服务与请求日志") { WorkspaceProxySettings(api: api) }
                    NavigationLink("模型定价") { WorkspaceModelPricing(api: api) }
                    Button("重建 Codex 用量", role: .destructive) { confirmRebuild = true }
                        .disabled(busy)
                }
            }
            .navigationTitle("用量设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .alert("确认重建 Codex 用量", isPresented: $confirmRebuild) {
                Button("备份并重建", role: .destructive) { Task { await onRebuild() } }
                Button("取消", role: .cancel) {}
            } message: {
                Text("主机会先备份数据库，再清除 Codex 会话用量并从本地日志重新导入。已删除的日志无法重新导入。")
            }
            .onAppear(perform: resetRateDraft)
            .onChange(of: display.currency) { resetRateDraft() }
            .onChange(of: display.rateSource) { resetRateDraft() }
        }
    }

    @ViewBuilder
    private var exchangeRate: some View {
        Picker("汇率来源", selection: $display.rateSource) {
            ForEach(UsageDisplayPreferences.RateSource.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("usage-rate-source-picker")
        if display.rateSource == .manual {
            TextField("1 USD 折合 \(display.currency.rawValue)", text: $rateDraft)
                .keyboardType(.decimalPad)
                .focused($editingRate)
                .accessibilityIdentifier("usage-manual-rate")
            Button("保存手动汇率", action: saveRate)
            if manualError {
                Text("请输入大于零的有效汇率。").font(.footnote).foregroundStyle(.red)
            }
        } else {
            LabeledContent("1 USD", value: "\(display.rate.formatted()) \(display.currency.rawValue)")
            if let quote = display.quote {
                LabeledContent("汇率更新", value: quote.date.formatted(date: .abbreviated, time: .shortened))
                let attribution = quote.attribution
                Link(attribution.name, destination: attribution.url).font(.footnote)
            }
            Button("更新汇率", systemImage: "arrow.clockwise") { Task { await onRefreshRates() } }
                .disabled(refreshingRates)
            if refreshingRates { ProgressView("正在更新汇率") }
            if let rateError { Text(rateError).font(.footnote).foregroundStyle(.secondary) }
        }
        Text("费用按显示币种估算，主机按美元记账。").font(.footnote).foregroundStyle(.secondary)
    }

    private func resetRateDraft() {
        rateDraft = display.rate.formatted(.number.grouping(.never).precision(.significantDigits(1...15)))
        manualError = false
    }

    private func saveRate() {
        let separator = Locale.current.decimalSeparator ?? "."
        let raw = rateDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: separator, with: ".")
        guard let value = Double(raw), UsageDisplayPreferences.validRate(value) else {
            manualError = true
            return
        }
        display.manualRates[display.currency.rawValue] = value
        editingRate = false
        resetRateDraft()
    }
}
