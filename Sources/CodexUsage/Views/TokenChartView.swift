import SwiftUI
import Charts
import CodexUsageCore

struct TokenChartView: View {
    let days: [TokenDay]
    let serverDays: [ServerDay]
    let pricing: PricingCatalog?
    @AppStorage("showAPIEquivalentCost") private var showCost = false

    var body: some View {
        let activity = showCost || serverDays.isEmpty ? nil : TokenActivity(
            serverDays: serverDays, today: days.last?.date ?? .now)
        TokenActivityView(days: days, pricing: pricing, activity: activity, showCost: $showCost)
    }
}

private struct UsageUnitPicker: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var showCost: Bool
    @Namespace private var indicator

    var body: some View {
        HStack(spacing: 0) {
            option("Token", cost: false)
            option("API 估算", cost: true)
        }
        .padding(2)
        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: showCost)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("统计单位")
    }

    private func option(_ title: String, cost: Bool) -> some View {
        let active = showCost == cost
        return Button {
            showCost = cost
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(active ? Color.primary : Color.secondary)
                .padding(.horizontal, 10)
                .frame(height: 19)
                .background {
                    if active {
                        RoundedRectangle(cornerRadius: 5)
                            .fill(.white.opacity(colorScheme == .dark ? 0.14 : 1))
                            .shadow(color: .black.opacity(0.1), radius: 1, y: 0.5)
                            .matchedGeometryEffect(id: "selection", in: indicator)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(cost ? "本机 API 等价金额（美元）" : "Token 用量")
    }
}

private struct TokenActivityView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let days: [TokenDay]
    let pricing: PricingCatalog?
    let activity: TokenActivity?
    @Binding var showCost: Bool
    @State private var selected: Date?
    @State private var hovered: Date?
    @FocusState private var heatmapFocused: Bool

    private var indigo: Color {
        colorScheme == .dark ? Color(red: 0.62, green: 0.65, blue: 1) : Color(red: 0.32, green: 0.36, blue: 0.83)
    }
    private func amount(_ value: CostEstimate) -> String {
        guard value.hasAmount else { return "未计价" }
        return "US$ " + NSDecimalNumber(decimal: value.usd).doubleValue.formatted(.number.precision(.fractionLength(2))) + (value.partial ? "+" : "")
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
        let costs = showCost ? Dictionary(uniqueKeysWithValues: days.map {
            ($0.date, CostEstimate(models: $0.models, catalog: pricing))
        }) : [:]
        let focus = hovered ?? selected
        let local = days.first { $0.date == focus }
        let cost = focus.flatMap { costs[$0] } ?? costs.values.reduce(CostEstimate(models: [:], catalog: pricing), +)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                UsageUnitPicker(showCost: $showCost).fixedSize()
                if let activity {
                    if let focus {
                        Text(UsageFormat.day(focus)).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Text(activity.amount(for: focus))
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .help("仅统计有账户汇总的日期。" + (colorScheme == .dark ? "蓝色越亮，用量越高。" : "蓝色越深，用量越高。"))
                } else {
                    Text(local.map { UsageFormat.day($0.date) } ?? "近 30 天").font(.callout).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Text(showCost ? amount(cost) : UsageFormat.tokens(local?.counts.total ?? days.reduce(0) { $0 + $1.counts.total }))
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .help(showCost && cost.partial ? "部分模型未计价，金额仅包含可计价的用量" : "本机用量")
                }
            }
            if let activity {
                heatmap(activity)
            } else {
                dailyChart(days, costs: costs)
            }
            if let selected, let local = days.first(where: { $0.date == selected }) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(hovered != nil && hovered != selected ? "\(UsageFormat.day(selected)) · 本机模型" : "本机模型").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button { self.selected = nil } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 22, height: 22)
                        }
                        .buttonStyle(.plain).accessibilityLabel("收起模型明细")
                    }
                    ForEach(sortedModels(local.models), id: \.key) { model, counts in
                        HStack {
                            Text(model).lineLimit(1)
                            Spacer()
                            Text(showCost ? amount(CostEstimate(models: [model: counts], catalog: pricing)) : UsageFormat.tokens(counts.total))
                                .foregroundStyle(.secondary)
                        }
                        .help("输入 \(counts.input) · 缓存输入 \(counts.cachedInput) · 输出 \(counts.output) · 推理输出 \(counts.reasoningOutput)")
                    }
                    if local.models.isEmpty { Text("该日没有本机模型记录").foregroundStyle(.secondary) }
                }.font(.body).padding(.top, 4)
            }
        }
        .onChange(of: activity?.dates.first) {
            hovered = nil
            if let selected, !(activity?.dates.contains(selected) ?? days.contains { $0.date == selected }) { self.selected = nil }
        }
    }

    private func heatmap(_ activity: TokenActivity) -> some View {
        VStack(spacing: 5) {
            heatmapGrid(activity)
            monthLabels(activity)
        }
        .focusable()
        .focused($heatmapFocused)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { moveHeatmap(-7, activity); return .handled }
        .onKeyPress(.rightArrow) { moveHeatmap(7, activity); return .handled }
        .onKeyPress(.upArrow) { moveHeatmap(-1, activity); return .handled }
        .onKeyPress(.downArrow) { moveHeatmap(1, activity); return .handled }
        .onKeyPress(.escape) { selected = nil; hovered = nil; return .handled }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(activity.period(for: nil)) Token 用量")
        .accessibilityValue(activity.period(for: hovered ?? selected) + "，" + activity.amount(for: hovered ?? selected))
        .accessibilityHint("左右切换周，上下切换日期，Escape 取消选择")
        .accessibilityAdjustableAction { direction in
            moveHeatmap(direction == .increment ? 1 : -1, activity)
        }
    }

    private func heatmapGrid(_ activity: TokenActivity) -> some View {
        let palette: [Color] = colorScheme == .dark
            ? [Color.white.opacity(0.09), Color(red: 0.01, green: 0.22, blue: 0.41),
               Color(red: 0, green: 0.32, blue: 0.59), Color(red: 0, green: 0.55, blue: 1),
               Color(red: 0.40, green: 0.73, blue: 1)]
            : [Color.black.opacity(0.08), Color(red: 0.77, green: 0.89, blue: 1),
               Color(red: 0.48, green: 0.75, blue: 1), Color(red: 0.13, green: 0.53, blue: 0.95),
               Color(red: 0.02, green: 0.29, blue: 0.65)]
        let focusIndex = activity.dates.firstIndex { $0 == (hovered ?? selected) }
        return GeometryReader { geometry in
            let pitch = geometry.size.width / CGFloat(activity.columns)
            Canvas { context, _ in
                drawTiles(activity, in: &context, pitch: pitch, palette: palette, focusIndex: focusIndex)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): hovered = activity.date(at: point, pitch: pitch)
                case .ended: hovered = nil
                }
            }
            .onTapGesture { point in
                guard let date = activity.date(at: point, pitch: pitch) else { return }
                heatmapFocused = true
                selected = selected == date ? nil : date
            }
        }
        .aspectRatio(CGFloat(activity.columns) / 7, contentMode: .fit)
    }

    private func drawTiles(_ activity: TokenActivity, in context: inout GraphicsContext,
                           pitch: CGFloat, palette: [Color], focusIndex: Int?) {
        let inset = pitch * 0.10
        for (index, level) in activity.levels.enumerated() {
            let slot = activity.leadingSlots + index
            let cell = CGRect(x: CGFloat(slot / 7) * pitch, y: CGFloat(slot % 7) * pitch,
                              width: pitch, height: pitch)
            let tile = Path(roundedRect: cell.insetBy(dx: inset, dy: inset), cornerRadius: pitch * 0.24)
            context.fill(tile, with: .color(palette[level]))
            if index == focusIndex {
                context.stroke(tile, with: .color(.primary), lineWidth: 1.5)
            }
        }
    }

    private func monthLabels(_ activity: TokenActivity) -> some View {
        GeometryReader { geometry in
            ForEach(activity.months.indices, id: \.self) { index in
                Text("\(activity.months[index].month)月")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .position(x: activity.monthCenter(at: index, width: geometry.size.width), y: 7)
            }
        }
        .frame(height: 14)
        .accessibilityHidden(true)
    }

    private func moveHeatmap(_ delta: Int, _ activity: TokenActivity) {
        guard let last = activity.dates.indices.last else { return }
        let index = selected.flatMap { activity.dates.firstIndex(of: $0) } ?? last
        hovered = nil
        selected = activity.dates[max(0, min(last, index + delta))]
    }

    private func dailyChart(_ displayed: [TokenDay], costs: [Date: CostEstimate]) -> some View {
        func barValue(_ day: TokenDay) -> Double {
            showCost ? NSDecimalNumber(decimal: costs[day.date]?.usd ?? 0).doubleValue : Double(day.counts.total)
        }
        let ticks = displayed.indices.compactMap { index -> Date? in
            guard index % 7 == 4 else { return nil }
            return Calendar.current.date(byAdding: .hour, value: 12, to: displayed[index].date)
        }
        return Chart(displayed) { day in
            BarMark(x: .value("日期", day.date, unit: .day), y: .value(showCost ? "美元" : "Token", barValue(day)), width: .ratio(0.7))
                .cornerRadius(2.5)
                .foregroundStyle(indigo.gradient.opacity((hovered ?? selected).map { $0 == day.date ? 1 : 0.36 } ?? 0.9))
                .accessibilityLabel("\(UsageFormat.day(day.date))，\(showCost ? costs[day.date].map(amount) ?? "未计价" : UsageFormat.tokens(day.counts.total) + " Token")")
        }
        .chartXScale(domain: (days.first?.date ?? Date())...(Calendar.current.date(byAdding: .day, value: 1, to: days.last?.date ?? Date()) ?? Date()))
        .chartYScale(domain: 0...max(1, displayed.map(barValue).max() ?? 1))
        .chartYAxis(.hidden)
        .chartXAxis {
            AxisMarks(values: ticks) { value in
                AxisValueLabel(centered: false) {
                    if let date = value.as(Date.self) {
                        Text(date.formatted(.dateTime.month(.defaultDigits).day().locale(Locale(identifier: "en_US"))))
                    }
                }
            }
        }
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
                        guard let day = date(at: point.x, proxy: proxy, geometry: geometry) else { return }
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                            selected = selected == day ? nil : day
                        }
                    }
            }
        }
        .frame(height: 73)
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { move(-1); return .handled }
        .onKeyPress(.rightArrow) { move(1); return .handled }
        .onKeyPress(.escape) { selected = nil; hovered = nil; return .handled }
        .accessibilityHint("左右方向键选择日期，Escape 取消选择")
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
        guard !days.isEmpty else { return }
        hovered = nil
        selected = days[max(0, min(days.count - 1, index + delta))].date
    }
}

struct TokenActivity {
    static let dayCount = 180
    let leadingSlots: Int
    let columns: Int
    let dates: [Date]
    let values: [Int64?]
    let levels: [Int]
    let total: Int64?
    let months: [(month: Int, center: CGFloat)]

    init(serverDays: [ServerDay], today: Date, timeZone: TimeZone = .current) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let end = calendar.startOfDay(for: today)
        let days = ((1 - Self.dayCount)...0).compactMap { calendar.date(byAdding: .day, value: $0, to: end) }
        dates = days
        // Leave empty slots before the first date so every column starts on Monday.
        let offset = (calendar.component(.weekday, from: days.first ?? end) + 5) % 7
        let weekCount = (offset + days.count + 6) / 7
        leadingSlots = offset
        columns = weekCount

        // Keep labels aligned with each month's visible span, including partial months.
        let groups = Dictionary(grouping: days.indices) { calendar.component(.month, from: days[$0]) }
        months = groups.compactMap { month, indices in
            guard let first = indices.first, let last = indices.last else { return nil }
            return (month, CGFloat(2 * offset + first + last + 1) / CGFloat(2 * weekCount * 7))
        }.sorted { $0.1 < $1.1 }

        let lookup = Dictionary(serverDays.map { ($0.startDate, $0.tokens) }, uniquingKeysWith: { _, last in last })
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = timeZone
        format.dateFormat = "yyyy-MM-dd"
        values = days.map { lookup[format.string(from: $0)] }
        let known = values.compactMap { $0 }
        total = known.isEmpty ? nil : known.reduce(0, +)
        let peak = Double(known.max() ?? 0)
        levels = values.map { value in
            guard let value, value > 0, peak > 0 else { return 0 }
            return Int(ceil(sqrt(Double(value) / peak) * 4))
        }
    }

    func monthCenter(at index: Int, width: CGFloat) -> CGFloat {
        // Leave room for adjacent labels when an edge month has only a few days.
        let left: CGFloat = 14 + CGFloat(index) * 30
        let right: CGFloat = width - 14 - CGFloat(months.count - 1 - index) * 30
        return min(right, max(left, width * months[index].center))
    }

    func date(at point: CGPoint, pitch: CGFloat) -> Date? {
        guard pitch > 0, point.x >= 0, point.y >= 0, point.y < 7 * pitch else { return nil }
        let index = Int(point.x / pitch) * 7 + Int(point.y / pitch) - leadingSlots
        return dates.indices.contains(index) ? dates[index] : nil
    }

    func period(for date: Date?) -> String {
        date.map(UsageFormat.day) ?? "近 \(Self.dayCount) 天"
    }

    func amount(for date: Date?) -> String {
        let tokens: Int64?
        if let date, let index = dates.firstIndex(of: date) {
            tokens = values[index]
        } else {
            tokens = total
        }
        return tokens.map(UsageFormat.tokens) ?? "暂无汇总"
    }
}
