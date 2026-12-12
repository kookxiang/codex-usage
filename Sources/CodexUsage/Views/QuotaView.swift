import SwiftUI
import Charts
import CodexUsageCore

struct QuotaView: View {
    @Environment(\.colorScheme) private var colorScheme
    let quotas: [QuotaSnapshot]
    let history: [QuotaSnapshot]
    let resets: ResetCredits?
    let forecast: ResetForecast?
    let now: Date
    @State private var selection = ""
    @State private var selectedDeadline: QuotaDeadline?
    private var quota: QuotaSnapshot? { quotas.first { $0.id == selection } ?? quotas.first }
    private var mint: Color {
        colorScheme == .dark ? Color(red: 0.21, green: 0.90, blue: 0.76) : Color(red: 0, green: 0.51, blue: 0.43)
    }
    private var warning: Color {
        colorScheme == .dark ? Color(red: 1, green: 0.48, blue: 0.44) : Color(red: 0.76, green: 0.16, blue: 0.13)
    }
    private var gaugeColor: Color {
        if quota?.restriction != nil || quota?.remainingPercent == 0 { return warning }
        return (quota?.remainingPercent ?? 100) < 15 ? .orange : mint
    }

    var body: some View {
        let options = QuotaDeadlines(end: quota?.resetsAt, resets: resets, forecast: forecast, now: now, selection: selectedDeadline)
        let prediction = quota.flatMap { QuotaPrediction.estimate($0, samples: history, now: now, until: options.current?.date) }
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 22) {
                QuotaDial(percent: quota?.remainingPercent, color: gaugeColor)
                VStack(alignment: .leading, spacing: 8) {
                    header
                    if let current = options.current {
                        HStack(spacing: 3) {
                            DeadlineButton(deadline: current, now: now)
                            if let next = options.next {
                                Spacer(minLength: 0)
                                Button { selectedDeadline = next } label: {
                                    Image(systemName: "arrow.left.arrow.right")
                                        .font(.system(size: 12, weight: .medium))
                                        .frame(width: 26, height: 26)
                                        .background(.primary.opacity(0.07), in: Circle())
                                        .contentShape(Circle())
                                }
                                .buttonStyle(.plain)
                                .help("切换到" + next.title)
                                .accessibilityLabel("切换到" + next.title)
                            }
                        }
                        .frame(height: 26)
                    } else {
                        Text("等待额度数据").font(.headline)
                    }
                    predictionLabel(prediction, deadline: options.current)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let quota, let start = quota.cycleStart, let end = quota.resetsAt, let current = options.current {
                quotaChart(quota, start: start, end: end, deadline: current)
            }
        }
        .onChange(of: quota?.id) { selectedDeadline = nil }
        .onChange(of: quota?.resetsAt) { old, new in
            if let old, let new, abs(new.timeIntervalSince(old)) <= 60 { return }
            selectedDeadline = nil
        }
        .onChange(of: options.current) { _, current in
            if selectedDeadline?.kind == .cycle && current?.kind == .cycle {
                selectedDeadline = current
            } else if selectedDeadline != current {
                selectedDeadline = nil
            }
        }
    }

    private var header: some View {
        HStack(spacing: 5) {
            if let icon = MenuBarIcon.image {
                Image(nsImage: icon).resizable().frame(width: 21, height: 21)
                    .padding(.leading, -4).accessibilityHidden(true)
            }
            Text("Codex").font(.headline).fixedSize()
            Text("·").foregroundStyle(.secondary)
            if quotas.count > 1 {
                Menu {
                    ForEach(quotas) { q in
                        Button { selection = q.id } label: {
                            if q.id == quota?.id { Label(q.title, systemImage: "checkmark") }
                            else { Text(q.title) }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(quota?.title ?? "额度").lineLimit(1).truncationMode(.middle)
                        Image(systemName: "chevron.up.chevron.down").font(.caption2)
                    }
                    .padding(.horizontal, 7).frame(height: 21)
                    .background(.primary.opacity(0.065), in: Capsule())
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden)
                .fixedSize(horizontal: false, vertical: true)
                .help("切换额度周期")
            } else {
                Text(quota?.title ?? "额度").font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
        }
    }

    private func predictionLabel(_ prediction: QuotaPrediction?, deadline: QuotaDeadline?) -> some View {
        let prefix = deadline?.kind == .credit ? "到期时预计" : "重置前预计"
        let message: String
        let alert: Bool
        if quota?.restriction != nil {
            message = "服务端额度受限"
            alert = true
        } else if let end = quota?.resetsAt, end <= now {
            message = "等待新周期同步"
            alert = false
        } else {
            switch prediction {
            case .remaining(let value):
                message = "\(prefix)剩余 \(Int(value.rounded()))%"
                alert = false
            case .overrun(let value):
                message = "\(prefix)超出 \(Int(value.rounded()))%"
                alert = true
            case nil:
                message = "积累数据后预测"
                alert = false
            }
        }
        return HStack(spacing: 4) {
            if alert { Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true) }
            RollingText(message)
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(alert ? warning : .secondary)
        .lineLimit(1).minimumScaleFactor(0.8)
    }

    private func referenceLine(from start: Date, to end: Date, label: String, color: Color, dash: [CGFloat]) -> some ChartContent {
        ForEach([start, end], id: \.self) { date in
            LineMark(x: .value("时间", date), y: .value("剩余", date == start ? 100 : 0), series: .value("类别", label))
                .foregroundStyle(color).lineStyle(StrokeStyle(lineWidth: 1.2, dash: dash))
        }
    }

    private func quotaChart(_ q: QuotaSnapshot, start: Date, end: Date, deadline: QuotaDeadline) -> some View {
        let points = history.filter { $0.isSameCycle(as: q) && $0.effectiveDate >= start && $0.effectiveDate <= end && $0.remainingPercent != nil }.sorted { $0.effectiveDate < $1.effectiveDate }
        let needsStartPoint = points.first.map { $0.effectiveDate > start } ?? true
        let fill = LinearGradient(colors: [mint.opacity(0.3), mint.opacity(0.025)], startPoint: .top, endPoint: .bottom)
        return Chart {
            // This visual anchor never enters persisted history or prediction samples.
            if needsStartPoint {
                AreaMark(x: .value("时间", start), yStart: .value("零", 0), yEnd: .value("剩余", 100))
                    .foregroundStyle(fill)
                LineMark(x: .value("时间", start), y: .value("剩余", 100), series: .value("类别", "实际"))
                    .foregroundStyle(mint).lineStyle(StrokeStyle(lineWidth: 2))
            }
            ForEach(Array(points.enumerated()), id: \.offset) { _, point in
                AreaMark(x: .value("时间", point.effectiveDate), yStart: .value("零", 0), yEnd: .value("剩余", point.remainingPercent!))
                    .foregroundStyle(fill)
                LineMark(x: .value("时间", point.effectiveDate), y: .value("剩余", point.remainingPercent!), series: .value("类别", "实际"))
                    .foregroundStyle(mint).lineStyle(StrokeStyle(lineWidth: 2))
            }
            switch deadline.kind {
            case .cycle:
                referenceLine(from: start, to: end, label: deadline.title, color: .secondary.opacity(0.85), dash: [3, 3])
            case .credit:
                referenceLine(from: start, to: deadline.date, label: deadline.title, color: .blue, dash: [6, 3])
            case .forecast:
                referenceLine(from: start, to: deadline.date, label: deadline.title, color: .purple, dash: [4, 2, 1, 2])
            }
            if let latest = points.last {
                PointMark(x: .value("时间", latest.effectiveDate), y: .value("剩余", latest.remainingPercent!))
                    .symbol {
                        Circle().fill(mint).frame(width: 7, height: 7)
                            .background(Circle().fill(mint.opacity(0.2)).frame(width: 15, height: 15))
                    }
            }
        }
        .chartXScale(domain: start...end).chartYScale(domain: 0...100)
        .chartLegend(.hidden)
        .chartYAxis {
            AxisMarks(position: .trailing, values: [0, 50, 100]) { value in
                AxisGridLine().foregroundStyle(.primary.opacity(0.1))
                AxisValueLabel { if let number = value.as(Int.self) { Text("\(number)%") } }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { value in
                AxisValueLabel {
                    if let date = value.as(Date.self) {
                        Text(q.windowDuration == 604800 ? date.formatted(.dateTime.month(.defaultDigits).day().locale(Locale(identifier: "en_US"))) : date.formatted(.dateTime.hour()))
                    }
                }
            }
        }
        .frame(height: 90)
        .help("周期重置于 \(UsageFormat.localDate(end))\n虚线表示在\(deadline.title)时匀速用完额度。\n周期起点缺少记录时按 100% 绘制参考起点，不计入真实采样或预测。")
        .accessibilityLabel("本周期额度趋势，共 \(points.count) 个真实采样点\(needsStartPoint ? "，周期起点按 100% 补齐" : "")")
    }
}

private struct QuotaDial: View {
    let percent: Double?
    let color: Color
    private var value: Int? { percent.map { Int($0.rounded()) } }

    var body: some View {
        ZStack {
            Canvas { context, size in
                let radius = size.width / 2
                context.translateBy(x: radius, y: radius)
                for index in 0..<100 {
                    let active = index < (value ?? 0)
                    let length: CGFloat = index.isMultiple(of: 5) ? 10 : 7
                    let tick = CGRect(x: -0.9, y: -radius, width: 1.8, height: length)
                    context.fill(Path(roundedRect: tick, cornerRadius: 0.9),
                                 with: .color(active ? color : .primary.opacity(0.12)))
                    context.rotate(by: .degrees(3.6))
                }
            }
            VStack(spacing: 1) {
                RollingText(value.map { "\($0)%" } ?? "—", countsDown: true)
                    .font(.system(size: 23, weight: .bold, design: .rounded))
                Text("剩余额度").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(width: 96, height: 96)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("剩余额度")
        .accessibilityValue(value.map { "\($0)%" } ?? "暂无数据")
    }
}

struct QuotaDeadline: Equatable {
    enum Kind: Equatable {
        case cycle, credit, forecast(announced: Bool, by: Bool)
    }
    let kind: Kind
    let date: Date

    var title: String {
        switch kind {
        case .cycle: return "周期重置"
        case .credit: return "重置卡到期"
        case .forecast: return "预计提前重置"
        }
    }

    func label(now: Date, clock: Bool) -> String {
        if date <= now && !clock { return "已到期，等待同步" }
        let event: String
        let by: Bool
        switch kind {
        case .cycle:
            event = "重置"
            by = false
        case .credit:
            event = title
            by = false
        case .forecast(let announced, let deadline):
            event = announced ? "预计重置" : "可能重置"
            by = deadline
        }
        if clock {
            let time = UsageFormat.weekdayTime(by ? UsageFormat.deadlineMinute(date) : date)
            return time + (by ? " 前" : " ") + event
        }
        let time = UsageFormat.duration(until: date, now: now, showMinutesWithHours: kind != .credit)
        return time + (by ? "内" : "后") + event
    }
}

struct QuotaDeadlines {
    let current: QuotaDeadline?
    let next: QuotaDeadline?

    init(end: Date?, resets: ResetCredits?, forecast: ResetForecast?, now: Date, selection: QuotaDeadline?) {
        guard let end else { current = nil; next = nil; return }
        var events = [QuotaDeadline(kind: .cycle, date: end)]
        if let date = resets?.nextExpiry(after: now, before: end) {
            events.append(QuotaDeadline(kind: .credit, date: date))
        }
        if let signal = forecast?.nextDirectResetSignal(after: now, before: end), let date = signal.targetAt {
            events.append(QuotaDeadline(kind: .forecast(announced: signal.announced, by: signal.targetKind == "deadline"), date: date))
        }
        events.sort { $0.date < $1.date }
        let index = events.firstIndex { event in
            guard let selection else { return false }
            if event.kind == .cycle && selection.kind == .cycle {
                return abs(event.date.timeIntervalSince(selection.date)) <= 60
            }
            return event == selection
        } ?? 0
        current = events[index]
        next = events.count > 1 ? events[(index + 1) % events.count] : nil
    }
}

private struct DeadlineButton: View {
    let deadline: QuotaDeadline
    let now: Date
    @State private var showsClockTime = false

    var body: some View {
        let nextFormat = showsClockTime ? "剩余时间" : deadline.title + "时间"
        Button { showsClockTime.toggle() } label: {
            RollingText(deadline.label(now: now, clock: showsClockTime), countsDown: !showsClockTime)
                .font(.system(size: 18, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.75)
                .frame(minHeight: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("点击显示" + nextFormat)
        .accessibilityHint("切换为" + nextFormat)
    }
}
