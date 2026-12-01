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
    private var quota: QuotaSnapshot? { quotas.first { $0.id == selection } ?? quotas.first }
    private var red: Color {
        colorScheme == .dark ? Color(red: 1, green: 0.30, blue: 0.36) : Color(red: 0.80, green: 0.12, blue: 0.19)
    }
    private var barRed: Color {
        colorScheme == .dark ? Color(red: 1, green: 0.43, blue: 0.48) : red
    }
    var body: some View {
        let prediction = quota.flatMap { QuotaPrediction.estimate($0, samples: history, now: now) }
        let expiry = quota?.resetsAt.flatMap { resets?.nextExpiry(after: now, before: $0) }
        let target = quota?.resetsAt.flatMap { forecast?.nextDirectReset(after: now, before: $0) }
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                if quotas.count > 1 {
                    Menu {
                        ForEach(quotas) { q in Button(q.title) { selection = q.id } }
                    } label: { HStack(spacing: 4) { Text(quota?.title ?? "额度"); Image(systemName: "chevron.down").font(.caption) } }
                    .menuStyle(.borderlessButton).fixedSize()
                } else { Text(quota?.title ?? "每周限额") }
                Spacer()
                Text(quota?.remainingPercent.map { "\(Int($0.rounded()))%" } ?? "—%")
                    .font(.system(size: 23, weight: .bold)).contentTransition(.numericText())
            }.font(.system(size: 16, weight: .semibold))
            GeometryReader { geometry in
                Capsule().fill(.primary.opacity(0.13))
                    .overlay(alignment: .leading) {
                        Capsule().fill(barColor(for: prediction)).frame(width: geometry.size.width * CGFloat((quota?.remainingPercent ?? 0) / 100))
                    }
            }.frame(height: 9)
            HStack(spacing: 4) {
                if expiry != nil || target != nil { Text("周期结束时") }
                Text(predictionText(for: prediction)).foregroundStyle(predictionColor(for: prediction)).fontWeight(.semibold)
                Spacer(minLength: 4)
                if let resetsAt = quota?.resetsAt {
                    DeadlineButton(date: resetsAt, now: now, event: "重置")
                } else {
                    Text("等待额度数据").foregroundStyle(.secondary)
                }
            }.font(.system(size: 12.5)).lineLimit(1).minimumScaleFactor(0.8)
            if let quota, let start = quota.cycleStart, let end = quota.resetsAt {
                if let expiry {
                    estimateRow("重置卡到期时", quota: quota, date: expiry, event: "到期")
                }
                if let target {
                    estimateRow("预估重置时", quota: quota, date: target, event: "预计重置")
                }
                quotaChart(quota, start: start, end: end, expiry: expiry, target: target)
                    .help("重置于 \(UsageFormat.localDate(end))\n周期起点缺少记录时按 100% 绘制参考起点，不计入真实采样或预测。\n灰色短虚线表示按周期匀速用完额度。"
                          + (expiry.map { "\n蓝色长虚线表示在重置卡到期（\(UsageFormat.localDate($0))）时匀速用完额度。" } ?? "")
                          + (target.map { "\n紫色点划线表示在预计重置（\(UsageFormat.localDate($0))）时匀速用完额度。" } ?? ""))
            } else {
                RoundedRectangle(cornerRadius: 7).stroke(.primary.opacity(0.12)).overlay {
                    Text("等待真实额度记录").font(.caption).foregroundStyle(.secondary)
                }.frame(height: 112)
            }
        }
    }
    private func estimateRow(_ title: String, quota: QuotaSnapshot, date: Date, event: String) -> some View {
        let estimate = QuotaPrediction.estimate(quota, samples: history, now: now, until: date)
        return HStack(spacing: 4) {
            Text(title)
            Text(predictionText(for: estimate)).foregroundStyle(predictionColor(for: estimate)).fontWeight(.semibold)
            Spacer(minLength: 4)
            DeadlineButton(date: date, now: now, event: event)
        }.font(.system(size: 12.5)).lineLimit(1).minimumScaleFactor(0.8)
    }
    private func predictionText(for prediction: QuotaPrediction?) -> String {
        if quota?.restriction != nil { return "服务端额度受限" }
        if let end = quota?.resetsAt, end <= now { return "等待新周期同步" }
        switch prediction {
        case .remaining(let value): return "预计剩余 \(Int(value.rounded()))%"
        case .overrun(let value): return "预计超出 \(Int(value.rounded()))%"
        case nil: return "积累数据后预测"
        }
    }
    private func predictionColor(for prediction: QuotaPrediction?) -> Color {
        if quota?.restriction != nil { return red }
        if case .overrun = prediction { return red }
        return (quota?.remainingPercent ?? 100) < 15 ? .orange : .primary
    }
    private func barColor(for prediction: QuotaPrediction?) -> Color {
        if case .overrun = prediction { return barRed }
        return (quota?.remainingPercent ?? 100) < 15 ? .orange : barRed
    }
    private func referenceLine(from start: Date, to end: Date, label: String, color: Color, dash: [CGFloat]) -> some ChartContent {
        ForEach([start, end], id: \.self) { date in
            LineMark(x: .value("时间", date), y: .value("剩余", date == start ? 100 : 0), series: .value("类别", label))
                .foregroundStyle(color).lineStyle(StrokeStyle(lineWidth: 1, dash: dash))
        }
    }
    private func quotaChart(_ q: QuotaSnapshot, start: Date, end: Date, expiry: Date?, target: Date?) -> some View {
        let points = history.filter { $0.isSameCycle(as: q) && $0.effectiveDate >= start && $0.effectiveDate <= end && $0.remainingPercent != nil }.sorted { $0.effectiveDate < $1.effectiveDate }
        let needsStartPoint = points.first.map { $0.effectiveDate > start } ?? true
        return Chart {
            // This visual anchor never enters persisted history or prediction samples.
            if needsStartPoint {
                AreaMark(x: .value("时间", start), yStart: .value("零", 0), yEnd: .value("剩余", 100))
                    .foregroundStyle(LinearGradient(colors: [red.opacity(0.22), red.opacity(0.03)], startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("时间", start), y: .value("剩余", 100), series: .value("类别", "实际"))
                    .foregroundStyle(red).lineStyle(StrokeStyle(lineWidth: 1.7))
                if points.isEmpty {
                    PointMark(x: .value("时间", start), y: .value("剩余", 100)).foregroundStyle(red).symbolSize(35)
                }
            }
            ForEach(Array(points.enumerated()), id: \.offset) { _, point in
                AreaMark(x: .value("时间", point.effectiveDate), yStart: .value("零", 0), yEnd: .value("剩余", point.remainingPercent!))
                    .foregroundStyle(LinearGradient(colors: [red.opacity(0.22), red.opacity(0.03)], startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("时间", point.effectiveDate), y: .value("剩余", point.remainingPercent!), series: .value("类别", "实际"))
                    .foregroundStyle(red).lineStyle(StrokeStyle(lineWidth: 1.7))
            }
            referenceLine(from: start, to: end, label: "周期结束", color: .secondary.opacity(0.7), dash: [2, 4])
            if let expiry {
                referenceLine(from: start, to: expiry, label: "重置卡到期", color: .blue, dash: [6, 3])
            }
            if let target {
                referenceLine(from: start, to: target, label: "预计重置", color: .purple, dash: [4, 2, 1, 2])
            }
            if let latest = points.last {
                PointMark(x: .value("时间", latest.effectiveDate), y: .value("剩余", latest.remainingPercent!)).foregroundStyle(red).symbolSize(35)
            }
        }
        .chartXScale(domain: start...end).chartYScale(domain: 0...100)
        .chartLegend(.hidden).chartYAxis(.hidden)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: q.windowDuration == 604800 ? 7 : 5)) { value in
                AxisGridLine().foregroundStyle(.primary.opacity(0.1))
                AxisValueLabel {
                    if let date = value.as(Date.self) {
                        Text(q.windowDuration == 604800 ? date.formatted(.dateTime.month(.defaultDigits).day().locale(Locale(identifier: "en_US"))) : date.formatted(.dateTime.hour()))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .chartPlotStyle { plot in plot.background(.primary.opacity(0.025)).overlay(RoundedRectangle(cornerRadius: 6).stroke(.primary.opacity(0.15))).clipped() }
        .frame(height: 112)
        .accessibilityLabel("本周期额度趋势，共 \(points.count) 个真实采样点\(needsStartPoint ? "，周期起点按 100% 补齐" : "")")
    }
}

private struct DeadlineButton: View {
    let date: Date
    let now: Date
    let event: String
    @State private var showsClockTime = false

    var body: some View {
        let nextFormat = showsClockTime ? "剩余时间" : "\(event)时间"
        Button { showsClockTime.toggle() } label: {
            Text(showsClockTime ? "\(UsageFormat.weekdayTime(date)) \(event)" : UsageFormat.countdown(date, now: now))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help("点击显示\(nextFormat)")
        .accessibilityHint("切换为\(nextFormat)")
    }
}
