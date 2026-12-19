import SwiftUI
import CodexUsageCore

struct TokenChartView: View {
    let days: [TokenDay]
    let serverDays: [ServerDay]
    let pricing: PricingCatalog?
    @AppStorage("showAPIEquivalentCost") private var showCost = false

    var body: some View {
        let activity: TokenActivity
        if showCost || serverDays.isEmpty {
            activity = TokenActivity(localDays: days, showCost: showCost, pricing: pricing)
        } else {
            activity = TokenActivity(serverDays: serverDays, today: days.last?.date ?? .now)
        }
        return TokenActivityView(days: days, pricing: pricing, activity: activity, showCost: $showCost)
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    let days: [TokenDay]
    let pricing: PricingCatalog?
    let activity: TokenActivity
    @Binding var showCost: Bool
    @State private var selected: Date?
    @State private var hovered: Date?
    @FocusState private var heatmapFocused: Bool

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
        let focus = hovered ?? selected
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                UsageUnitPicker(showCost: $showCost).fixedSize()
                if let focus {
                    Text(UsageFormat.day(focus)).font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                RollingText(activity.amount(for: focus), animated: hovered == nil)
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .help(activity.explanation)
            }
            heatmap(activity)
            if let selected, let local = days.first(where: { $0.date == selected }), !local.models.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(hovered != nil && hovered != selected ? "\(UsageFormat.day(selected)) · 本机模型" : "本机模型").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button { selectDay(nil) } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 22, height: 22)
                        }
                        .buttonStyle(.plain).accessibilityLabel("收起模型明细")
                    }
                    ForEach(sortedModels(local.models), id: \.key) { model, counts in
                        HStack {
                            Text(model).lineLimit(1)
                            Spacer()
                            RollingText(showCost ? UsageFormat.cost(CostEstimate(models: [model: counts], catalog: pricing)) : UsageFormat.tokens(counts.total))
                                .foregroundStyle(.secondary)
                        }
                        .help("输入 \(counts.input) · 缓存输入 \(counts.cachedInput) · 输出 \(counts.output) · 推理输出 \(counts.reasoningOutput)")
                    }
                }
                .font(.body).padding(.top, 4)
                .transition(.opacity.combined(with: .offset(y: -6)))
            }
        }
        .onChange(of: activity.dates.first) {
            hovered = nil
            if let selected, !activity.dates.contains(selected) { selectDay(nil) }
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
        .onKeyPress(.escape) { selectDay(nil); hovered = nil; return .handled }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(showCost ? "本机 API 估算（美元）" : "Token 用量")
        .accessibilityValue(activity.period(for: hovered ?? selected) + "，" + activity.amount(for: hovered ?? selected))
        .accessibilityHint("左右切换周，上下切换日期，Escape 取消选择")
        .accessibilityAdjustableAction { direction in
            moveHeatmap(direction == .increment ? 1 : -1, activity)
        }
    }

    private var heatmapPalette: [Color] {
        let dark = colorScheme == .dark
        let empty = dark ? Color.white.opacity(0.09) : Color.black.opacity(0.08)
        if showCost {
            return dark
                ? [empty, Color(red: 0.21, green: 0.18, blue: 0.43), Color(red: 0.32, green: 0.27, blue: 0.66),
                   Color(red: 0.50, green: 0.43, blue: 0.95), Color(red: 0.74, green: 0.69, blue: 1)]
                : [empty, Color(red: 0.87, green: 0.84, blue: 1), Color(red: 0.70, green: 0.64, blue: 1),
                   Color(red: 0.51, green: 0.42, blue: 0.93), Color(red: 0.32, green: 0.23, blue: 0.72)]
        }
        return dark
            ? [empty, Color(red: 0.01, green: 0.22, blue: 0.41), Color(red: 0, green: 0.32, blue: 0.59),
               Color(red: 0, green: 0.55, blue: 1), Color(red: 0.40, green: 0.73, blue: 1)]
            : [empty, Color(red: 0.77, green: 0.89, blue: 1), Color(red: 0.48, green: 0.75, blue: 1),
               Color(red: 0.13, green: 0.53, blue: 0.95), Color(red: 0.02, green: 0.29, blue: 0.65)]
    }

    private func heatmapGrid(_ activity: TokenActivity) -> some View {
        let palette = heatmapPalette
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
                selectDay(selected == date ? nil : date)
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

    private func selectDay(_ date: Date?) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
            selected = date
        }
    }

    private func moveHeatmap(_ delta: Int, _ activity: TokenActivity) {
        guard let last = activity.dates.indices.last else { return }
        let index = selected.flatMap { activity.dates.firstIndex(of: $0) } ?? last
        hovered = nil
        selectDay(activity.dates[max(0, min(last, index + delta))])
    }
}

struct TokenActivity {
    enum Reading: Equatable {
        case tokens(Int64)
        case cost(CostEstimate)

        var magnitude: Double {
            switch self {
            case .tokens(let count): return Double(count)
            case .cost(let estimate): return NSDecimalNumber(decimal: estimate.usd).doubleValue
            }
        }
        var text: String {
            switch self {
            case .tokens(let count): return UsageFormat.tokens(count)
            case .cost(let estimate): return UsageFormat.cost(estimate)
            }
        }
    }

    let leadingSlots: Int
    let columns: Int
    let dates: [Date]
    let values: [Reading?]
    let levels: [Int]
    let total: Reading?
    let months: [(month: Int, center: CGFloat)]
    let explanation: String
    private let missing: String

    init(serverDays: [ServerDay], today: Date, timeZone: TimeZone = .current) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let end = calendar.startOfDay(for: today)
        let days = ((1 - TokenStatistics.dayCount)...0).compactMap { calendar.date(byAdding: .day, value: $0, to: end) }
        let lookup = Dictionary(serverDays.map { ($0.startDate, $0.tokens) }, uniquingKeysWith: { _, last in last })
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = timeZone
        format.dateFormat = "yyyy-MM-dd"
        let tokens = days.map { lookup[format.string(from: $0)] }
        self.init(dates: days, tokens: tokens, calendar: calendar, local: false)
    }

    init(localDays: [TokenDay], showCost: Bool, pricing: PricingCatalog?, calendar: Calendar = .current) {
        let dates = localDays.map(\.date)
        if showCost {
            let estimates = localDays.map { day in
                day.models.isEmpty ? nil : CostEstimate(models: day.models, catalog: pricing)
            }
            let sum = estimates.compactMap { $0 }.reduce(nil as CostEstimate?) { total, day in
                total.map { $0 + day } ?? day
            }
            self.init(dates: dates, values: estimates.map { $0.map(Reading.cost) }, total: sum.map(Reading.cost),
                      calendar: calendar, missing: "无本机记录",
                      explanation: "按本机模型用量估算美元金额。+ 表示部分模型未计价。")
        } else {
            let tokens = localDays.map { $0.models.isEmpty ? nil : $0.counts.total }
            self.init(dates: dates, tokens: tokens, calendar: calendar, local: true)
        }
    }

    private init(dates: [Date], tokens: [Int64?], calendar: Calendar, local: Bool) {
        let known = tokens.compactMap { $0 }
        self.init(dates: dates, values: tokens.map { $0.map(Reading.tokens) },
                  total: known.isEmpty ? nil : .tokens(known.reduce(0, +)), calendar: calendar,
                  missing: local ? "无本机记录" : "暂无汇总",
                  explanation: local ? "仅统计本机用量。" : "仅统计有账户汇总的日期。")
    }

    private init(dates days: [Date], values: [Reading?], total: Reading?, calendar: Calendar,
                 missing: String, explanation: String) {
        self.values = values
        self.total = total
        self.missing = missing
        self.explanation = explanation
        dates = days
        // Leave empty slots before the first date so every column starts on Monday.
        let offset = days.first.map { (calendar.component(.weekday, from: $0) + 5) % 7 } ?? 0
        let weekCount = max(1, (offset + days.count + 6) / 7)
        leadingSlots = offset
        columns = weekCount

        // Keep labels aligned with each month's visible span, including partial months.
        let groups = Dictionary(grouping: days.indices) { calendar.component(.month, from: days[$0]) }
        months = groups.compactMap { month, indices in
            guard let first = indices.first, let last = indices.last else { return nil }
            return (month, CGFloat(2 * offset + first + last + 1) / CGFloat(2 * weekCount * 7))
        }.sorted { $0.1 < $1.1 }

        let magnitudes = values.map { $0?.magnitude ?? 0 }
        let peak = magnitudes.max() ?? 0
        levels = magnitudes.map { value in
            guard value > 0, peak > 0 else { return 0 }
            return Int(ceil(sqrt(value / peak) * 4))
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
        date.map(UsageFormat.day) ?? "近 \(dates.count) 天"
    }

    func amount(for date: Date?) -> String {
        guard let date else { return total?.text ?? missing }
        guard let index = dates.firstIndex(of: date) else { return missing }
        return values[index]?.text ?? missing
    }
}
