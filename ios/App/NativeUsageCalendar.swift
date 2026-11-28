import SwiftUI

struct WorkspaceUsageDay: Decodable, Identifiable {
    let date: String
    let requestCount: Int
    let totalCost: String
    let totalTokens: Int
    let totalInputTokens: Int?
    let totalCacheCreationTokens: Int?
    let totalCacheReadTokens: Int?

    var id: String { date }

    var cacheHitRate: Double? {
        guard let input = totalInputTokens,
              let creation = totalCacheCreationTokens,
              let read = totalCacheReadTokens else { return nil }
        let total = Double(input) + Double(creation) + Double(read)
        return total > 0 ? Double(read) / total : nil
    }
}

enum WorkspaceUsageMetric: String, CaseIterable, Identifiable {
    case requests = "请求", tokens = "Token", cost = "费用", cache = "缓存命中"
    var id: Self { self }

    func value(for day: WorkspaceUsageDay, display: UsageDisplayPreferences) -> Double? {
        switch self {
        case .requests: Double(day.requestCount)
        case .tokens: Double(day.totalTokens)
        case .cost: display.amount(day.totalCost).map { NSDecimalNumber(decimal: $0).doubleValue }
        case .cache: day.cacheHitRate
        }
    }

    func spokenValue(for day: WorkspaceUsageDay, display: UsageDisplayPreferences) -> String {
        switch self {
        case .requests: day.requestCount.formatted() + " 次请求"
        case .tokens: day.totalTokens.formatted() + " Token"
        case .cost: display.money(day.totalCost)
        case .cache: day.cacheHitRate?.formatted(.percent.precision(.fractionLength(1))) ?? "暂无命中率"
        }
    }
}

struct WorkspaceUsageCalendar: View {
    let api: NativeWorkspaceAPI
    let filters: [String: String]
    let display: UsageDisplayPreferences
    @Binding var metric: WorkspaceUsageMetric

    @State private var month = WorkspaceUsageCalendar.monthStart(Date())
    @State private var firstUsageDay: String?
    @State private var days: [WorkspaceUsageDay]?
    @State private var selectedDate: Date?
    @State private var error: String?

    private static let calendar = Calendar(identifier: .gregorian)
    private static let keys: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    var body: some View {
        List {
            Section {
                HStack {
                    Button("上个月", systemImage: "chevron.left") { moveMonth(-1) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .disabled(!canGoBack)
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityIdentifier("usage-calendar-previous")
                    Spacer()
                    Text(month.formatted(.dateTime.year().month(.wide)))
                        .font(.headline)
                        .accessibilityIdentifier("usage-calendar-month")
                    Spacer()
                    Button("下个月", systemImage: "chevron.right") { moveMonth(1) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .disabled(month >= Self.monthStart(Date()))
                        .frame(minWidth: 44, minHeight: 44)
                }
                Picker("热力图指标", selection: $metric) {
                    ForEach(WorkspaceUsageMetric.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.menu)
                if let days {
                    calendarGrid(days)
                } else if error == nil {
                    ProgressView("正在读取每日用量")
                }
                if let error { WorkspaceLoadError(message: error, retry: loadMonth) }
            } footer: {
                Text("活跃度按月内每日用量着色，日期按主机统计。")
            }
            if let selectedDate, let days {
                details(for: selectedDate, stats: days.first { $0.id == Self.keys.string(from: selectedDate) })
            }
        }
        .navigationTitle("用量热力图")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            do {
                let result: String? = try await api.invoke("get_usage_first_date", args: filters)
                if !Task.isCancelled { firstUsageDay = result ?? Self.keys.string(from: month) }
            } catch {
                // The date limit is optional. Keep older months reachable if it could not be read.
            }
        }
        .task(id: month) { await loadMonth() }
        .refreshable { await loadMonth() }
    }

    private var canGoBack: Bool {
        guard let firstUsageDay else { return true }
        return firstUsageDay < Self.keys.string(from: month)
    }

    private func calendarGrid(_ days: [WorkspaceUsageDay]) -> some View {
        let byDate = Dictionary(days.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let values = days.compactMap { levelValue($0) }.sorted()
        let thresholds = values.isEmpty ? [] : [1, 2, 3].map { values[values.count * $0 / 4] }
        let dates = Self.calendar.range(of: .day, in: .month, for: month) ?? (1..<1)
        let indentation = (Self.calendar.component(.weekday, from: month) + 5) % 7
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
            ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) {
                Text($0).font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
            }
            ForEach((-indentation)..<0, id: \.self) { _ in Color.clear.accessibilityHidden(true) }
            ForEach(dates, id: \.self) { number in
                if let date = Self.calendar.date(byAdding: .day, value: number - 1, to: month) {
                    let key = Self.keys.string(from: date)
                    let item = byDate[key]
                    let level = item.flatMap(levelValue).map { value in
                        1 + thresholds.filter { value > $0 }.count
                    } ?? 0
                    let selected = selectedDate == date
                    Button { selectedDate = date } label: {
                        Text(number.formatted())
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(level >= 3 ? Color.white : Color.primary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(level == 0 ? Color.secondary.opacity(0.12) : Color.indigo.opacity(Double(level) * 0.22))
                            .clipShape(.rect(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(Color.accentColor, lineWidth: selected ? 2 : 0))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(date.formatted(date: .complete, time: .omitted))
                    .accessibilityValue(item.map { metric.spokenValue(for: $0, display: display) } ?? "暂无用量")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("usage-calendar-day-\(key)")
                }
            }
        }
    }

    private func details(for date: Date, stats: WorkspaceUsageDay?) -> some View {
        Section(date.formatted(date: .abbreviated, time: .omitted)) {
            if let stats, stats.requestCount > 0 || stats.totalTokens > 0 || (Double(stats.totalCost) ?? 0) != 0 {
                LabeledContent("请求数", value: stats.requestCount.formatted())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("请求数")
                    .accessibilityValue(stats.requestCount.formatted())
                    .accessibilityIdentifier("usage-calendar-requests")
                LabeledContent("Token", value: stats.totalTokens.formatted())
                LabeledContent("费用", value: display.money(stats.totalCost))
                if let hitRate = stats.cacheHitRate {
                    LabeledContent("缓存命中率", value: hitRate.formatted(.percent.precision(.fractionLength(1))))
                }
            } else {
                Text("这一天暂无用量。").foregroundStyle(.secondary)
            }
        }
    }

    private func levelValue(_ day: WorkspaceUsageDay) -> Double? {
        guard let value = metric.value(for: day, display: display), value.isFinite,
              metric == .cache || value > 0 else { return nil }
        return value
    }

    private func moveMonth(_ offset: Int) {
        if let next = Self.calendar.date(byAdding: .month, value: offset, to: month) {
            days = nil
            selectedDate = nil
            error = nil
            month = next
        }
    }

    private func loadMonth() async {
        let target = month
        guard let next = Self.calendar.date(byAdding: .month, value: 1, to: target),
              let start = Self.calendar.date(byAdding: .day, value: -2, to: target),
              let end = Self.calendar.date(byAdding: .day, value: 2, to: next) else { return }
        let from = Self.keys.string(from: target)
        let until = Self.keys.string(from: next)

        // Include both boundaries in the host time zone, then keep only the selected local date labels.
        var args: [String: Any] = filters
        args["startDate"] = Int64(start.timeIntervalSince1970)
        args["endDate"] = Int64(end.timeIntervalSince1970)
        do {
            let rows: [WorkspaceUsageDay] = try await api.invoke("get_usage_trends", args: args)
            guard !Task.isCancelled, target == month else { return }
            days = rows.filter { $0.date >= from && $0.date < until }
            error = nil
        } catch {
            if !Task.isCancelled, target == month { self.error = error.localizedDescription }
        }
    }

    private static func monthStart(_ date: Date) -> Date {
        calendar.dateInterval(of: .month, for: date)?.start ?? calendar.startOfDay(for: date)
    }
}
