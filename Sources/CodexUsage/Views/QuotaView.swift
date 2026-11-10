import SwiftUI
import Charts
import CodexUsageCore

struct QuotaView: View {
    @Environment(\.colorScheme) private var colorScheme
    let quotas: [QuotaSnapshot]
    let history: [QuotaSnapshot]
    let now: Date
    @State private var selection = ""
    @State private var showingResetTime = false
    private var quota: QuotaSnapshot? { quotas.first { $0.id == selection } ?? quotas.first }
    private var red: Color {
        colorScheme == .dark ? Color(red: 1, green: 0.30, blue: 0.36) : Color(red: 0.80, green: 0.12, blue: 0.19)
    }
    private var barRed: Color {
        colorScheme == .dark ? Color(red: 1, green: 0.43, blue: 0.48) : red
    }
    var body: some View {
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
                        Capsule().fill(barColor).frame(width: geometry.size.width * CGFloat((quota?.remainingPercent ?? 0) / 100))
                    }
            }.frame(height: 9)
            HStack {
                Text(predictionText).foregroundStyle(predictionColor).fontWeight(.semibold)
                Spacer(minLength: 4)
                if let resetsAt = quota?.resetsAt {
                    Button { showingResetTime.toggle() } label: {
                        Text(showingResetTime ? UsageFormat.resetTime(resetsAt) : UsageFormat.countdown(resetsAt, now: now))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help(showingResetTime ? "点击显示剩余时间" : "点击显示重置时间")
                    .accessibilityHint(showingResetTime ? "切换为剩余时间" : "切换为重置时间")
                } else {
                    Text("等待额度数据").foregroundStyle(.secondary)
                }
            }.font(.system(size: 12.5)).lineLimit(1).minimumScaleFactor(0.8)
            if let quota, let start = quota.cycleStart, let end = quota.resetsAt {
                quotaChart(quota, start: start, end: end)
                    .help("重置于 \(UsageFormat.localDate(end))\n周期起点缺少记录时按 100% 绘制参考起点，不计入真实采样或预测。\n灰色虚线为匀速参考；预测为全周期线性趋势估计。")
                Text("重置于 \(UsageFormat.localDate(end))").font(.system(size: 10)).foregroundStyle(.tertiary)
            } else {
                RoundedRectangle(cornerRadius: 7).stroke(.primary.opacity(0.12)).overlay {
                    Text("等待真实额度记录").font(.caption).foregroundStyle(.secondary)
                }.frame(height: 112)
            }
        }
    }
    private var prediction: QuotaPrediction? { quota.flatMap { QuotaPrediction.estimate($0, samples: history, now: now) } }
    private var predictionText: String {
        if quota?.restriction != nil { return "服务端额度受限" }
        if let end = quota?.resetsAt, end <= now { return "等待新周期同步" }
        switch prediction {
        case .remaining(let value): return "预计剩余 \(Int(value.rounded()))%"
        case .overrun(let value): return "预计超出 \(Int(value.rounded()))%"
        case nil: return "积累数据后预测"
        }
    }
    private var predictionColor: Color {
        if quota?.restriction != nil { return red }
        if case .overrun = prediction { return red }
        return (quota?.remainingPercent ?? 100) < 15 ? .orange : .primary
    }
    private var barColor: Color {
        if case .overrun = prediction { return barRed }
        return (quota?.remainingPercent ?? 100) < 15 ? .orange : barRed
    }
    private func quotaChart(_ q: QuotaSnapshot, start: Date, end: Date) -> some View {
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
            LineMark(x: .value("时间", start), y: .value("剩余", 100), series: .value("类别", "参考"))
                .foregroundStyle(.secondary.opacity(0.7)).lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 4]))
            LineMark(x: .value("时间", end), y: .value("剩余", 0), series: .value("类别", "参考"))
                .foregroundStyle(.secondary.opacity(0.7)).lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 4]))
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
