import SwiftUI
import Charts
import CodexUsageCore

struct TokenChartView: View {
    @Environment(\.colorScheme) private var colorScheme
    let days: [TokenDay]
    let serverDays: [ServerDay]
    let pricing: PricingCatalog?
    @AppStorage("showAPIEquivalentCost") private var showCost = false
    @State private var selected: Date?
    @State private var hovered: Date?
    private var serverScope: Bool { !serverDays.isEmpty }
    private var cyan: Color {
        colorScheme == .dark ? Color(red: 0.04, green: 0.79, blue: 0.84) : Color(red: 0, green: 0.42, blue: 0.46)
    }
    private var displayedDays: [TokenDay] {
        guard serverScope && !showCost else { return days }
        let format = DateFormatter(); format.dateFormat = "yyyy-MM-dd"; format.locale = Locale(identifier: "en_US_POSIX")
        let map = Dictionary(serverDays.map { ($0.startDate, $0.tokens) }, uniquingKeysWith: { _, b in b })
        return days.map { day in var d = day; d.counts = TokenCounts(["total_tokens": map[format.string(from: day.date)] ?? 0]); return d }
    }
    private var costs: [Date: CostEstimate] { Dictionary(uniqueKeysWithValues: days.map { ($0.date, CostEstimate(models: $0.models, catalog: pricing)) }) }
    private var zeroCost: CostEstimate { CostEstimate(models: [:], catalog: pricing) }
    private var totalCost: CostEstimate { costs.values.reduce(zeroCost, +) }
    private var activeDay: TokenDay? { displayedDays.first { $0.date == selected } }
    private func amount(_ value: CostEstimate) -> String {
        guard value.hasAmount else { return "未计价" }
        return "US$ " + NSDecimalNumber(decimal: value.usd).doubleValue.formatted(.number.precision(.fractionLength(2)))
    }
    private func barValue(_ day: TokenDay) -> Double {
        showCost ? NSDecimalNumber(decimal: costs[day.date]?.usd ?? 0).doubleValue : Double(day.counts.total)
    }
    private var summary: String {
        if showCost { return amount(selected.flatMap { costs[$0] } ?? totalCost) }
        return UsageFormat.tokens(activeDay?.counts.total ?? displayedDays.reduce(0) { $0 + $1.counts.total })
    }
    private func sortedModels(_ models: [String: TokenCounts]) -> [(key: String, value: TokenCounts)] {
        models.sorted { lhs, rhs in
            if showCost {
                let left = CostEstimate(models: [lhs.key: lhs.value], catalog: pricing)
                let right = CostEstimate(models: [rhs.key: rhs.value], catalog: pricing)
                if left.hasAmount != right.hasAmount { return left.hasAmount }
                if left.usd != right.usd { return left.usd > right.usd }
            } else if lhs.value.total != rhs.value.total {
                return lhs.value.total > rhs.value.total
            }
            return lhs.key < rhs.key
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(selected.map(UsageFormat.day) ?? "近 30 天").font(.system(size: 16, weight: .semibold))
                Spacer()
                Button { showCost.toggle() } label: {
                    if let hovered, let day = displayedDays.first(where: { $0.date == hovered }) {
                        Text("\(UsageFormat.day(hovered)) · \(showCost ? amount(costs[hovered] ?? zeroCost) : UsageFormat.tokens(day.counts.total))")
                            .font(.system(size: 12)).lineLimit(1)
                    } else { Text(summary).font(.system(size: 16)) }
                }.buttonStyle(.plain).foregroundStyle(.secondary)
                    .help(showCost ? "API 等价估算（本机）。点击切换回 Token。" : "点击查看本机 API 等价金额")
                    .accessibilityLabel(showCost ? "API 等价金额 \(summary)，切换到 Token" : "\(summary) Token，切换到 API 等价金额")
            }
            Chart(displayedDays) { day in
                BarMark(x: .value("日期", day.date, unit: .day), y: .value(showCost ? "美元" : "Token", barValue(day)), width: .ratio(0.68))
                    .cornerRadius(2)
                    .foregroundStyle(cyan.opacity((hovered ?? selected).map { $0 == day.date ? 1 : 0.28 } ?? (colorScheme == .dark ? 0.68 : 0.85)))
                    .accessibilityLabel("\(UsageFormat.day(day.date))，\((showCost ? amount(costs[day.date] ?? zeroCost) : UsageFormat.tokens(day.counts.total) + " Token"))")
            }
            .chartXScale(domain: (days.first?.date ?? Date())...(Calendar.current.date(byAdding: .day, value: 1, to: days.last?.date ?? Date()) ?? Date()))
            .chartYScale(domain: 0...max(1, displayedDays.map(barValue).max() ?? 1))
            .chartYAxis(.hidden).chartXAxis(.hidden)
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let location): hovered = date(at: location.x, proxy: proxy, geometry: geometry)
                            case .ended: hovered = nil
                            }
                        }
                        .onTapGesture { point in
                            if let day = date(at: point.x, proxy: proxy, geometry: geometry) { withAnimation(.easeInOut(duration: 0.18)) { selected = selected == day ? nil : day } }
                        }
                }
            }
            .frame(height: 78)
            .focusable()
            .focusEffectDisabled()
            .onKeyPress(.leftArrow) { move(-1); return .handled }
            .onKeyPress(.rightArrow) { move(1); return .handled }
            .onKeyPress(.escape) { selected = nil; return .handled }
            .accessibilityHint("左右方向键选择日期，Escape 取消选择")
            if let selected, let local = days.first(where: { $0.date == selected }) {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(sortedModels(local.models), id: \.key) { model, counts in
                        HStack { Text(model).lineLimit(1); Spacer(); Text(showCost ? amount(CostEstimate(models: [model: counts], catalog: pricing)) : UsageFormat.tokens(counts.total)).foregroundStyle(.secondary) }
                            .help("输入 \(counts.input) · 缓存输入 \(counts.cachedInput) · 输出 \(counts.output) · 推理输出 \(counts.reasoningOutput)")
                    }
                    if local.models.isEmpty { Text("该日没有本机模型记录").foregroundStyle(.secondary) }
                }.font(.system(size: 14)).padding(.top, 1)
            }
        }
    }
    private func date(at x: CGFloat, proxy: ChartProxy, geometry: GeometryProxy) -> Date? {
        guard let frame = proxy.plotFrame else { return nil }
        let rect = geometry[frame]; guard rect.minX...rect.maxX ~= x else { return nil }
        guard let date: Date = proxy.value(atX: x - rect.minX) else { return nil }
        let day = Calendar.current.startOfDay(for: date)
        return days.contains { $0.date == day } ? day : nil
    }
    private func move(_ delta: Int) {
        let index = selected.flatMap { date in days.firstIndex { $0.date == date } } ?? (days.count - 1)
        guard !days.isEmpty else { return }; selected = days[max(0, min(days.count - 1, index + delta))].date
    }
}
