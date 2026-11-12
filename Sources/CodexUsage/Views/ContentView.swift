import SwiftUI
import CodexUsageCore

private struct ContentHeight: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
struct ContentView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var model: UsageModel
    var maxHeight: CGFloat
    var resize: (CGFloat) -> Void
    @State private var contentHeight: CGFloat = 430
    @State private var expanded = false
    @State private var showingStatus = false
    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Text("Codex 额度").font(.system(size: 18, weight: .bold)).padding(.bottom, 1)
                        QuotaView(quotas: model.quotas, history: model.history, now: context.date)
                        TokenChartView(days: model.days, serverDays: model.serverDays, pricing: model.pricing)
                        if model.resets?.availableCount != 0 {
                            resetSection(now: context.date)
                        }
                        if let forecast = model.resetForecast, !forecast.linkedSignals(at: context.date).isEmpty {
                            ResetForecastView(forecast: forecast, signals: forecast.linkedSignals(at: context.date))
                        }
                    }.padding(18)
                        .background(GeometryReader { g in Color.clear.preference(key: ContentHeight.self, value: g.size.height) })
                }
                .scrollIndicators(.hidden)
                .frame(height: min(contentHeight, maxHeight - 43))
                Divider().opacity(0.5)
                footer(now: context.date).frame(height: 42)
            }
            .frame(width: 360)
            .tint(.primary)
            .monospacedDigit()
            .onPreferenceChange(ContentHeight.self) { value in
                guard abs(contentHeight - value) > 0.5 else { return }; contentHeight = value; resize(min(value + 43, maxHeight))
            }
        }
    }
    private func resetSection(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { expanded.toggle() }
            } label: {
                HStack {
                    Text("重置卡").foregroundStyle(.primary).fontWeight(.semibold)
                    Spacer()
                    Text(model.resets.map { "\($0.availableCount) 张" } ?? "— 张").foregroundStyle(.secondary)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.system(size: 11)).foregroundStyle(.secondary)
                }.font(.system(size: 16)).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(expanded ? "收起重置卡，保留临期卡或最近到期的一张" : "展开全部重置卡")
            if let resets = model.resets {
                VStack(spacing: 9) {
                    ForEach(resets.visible(expanded: expanded, now: now)) { credit in
                        HStack(alignment: .firstTextBaseline) {
                            Text(UsageFormat.countdown(credit.expiresAt, now: now)).fontWeight(.medium)
                                .foregroundStyle(credit.expiresAt.map { $0.timeIntervalSince(now) < 86400 } == true ? expiringCreditColor : .primary)
                            Spacer(minLength: 6)
                            Text(credit.expiresAt.map(UsageFormat.localDate) ?? "日期未知").foregroundStyle(.secondary)
                        }.font(.system(size: 12.5)).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    if resets.credits == nil { Text("仅返回数量，过期详情暂不可用").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
                    else if expanded && (resets.credits?.count ?? 0) < resets.availableCount {
                        Text("另有 \(resets.availableCount - (resets.credits?.count ?? 0)) 张未提供详情").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }
    private var expiringCreditColor: Color {
        colorScheme == .dark ? Color(red: 1, green: 0.81, blue: 0.66) : Color(red: 0.64, green: 0.29, blue: 0.04)
    }
    private func footer(now: Date) -> some View {
        HStack(spacing: 12) {
            Button { showingStatus.toggle() } label: {
                Text(status(now: now)).lineLimit(1).font(.system(size: 11)).foregroundStyle(.secondary)
            }.buttonStyle(.plain).popover(isPresented: $showingStatus) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(model.error ?? "额度同步正常").font(.caption).textSelection(.enabled)
                    Text("每 5 分钟主动同步；会话事件实时增量更新。\n倒计时仅更新界面，不触发网络请求。").font(.caption).foregroundStyle(.secondary)
                    Text(model.serverDays.isEmpty ? "Token 图当前使用本机统计，按本地时区归日。" : "Token 图优先使用账户汇总，日期沿用服务端口径；模型明细仅涵盖本机会话，可能小于账户总量。")
                        .font(.caption).foregroundStyle(.secondary)
                    if model.scanning { Text("正在补录本地模型明细…").font(.caption).foregroundStyle(.secondary) }
                    Divider()
                    Text("API 等价金额仅计算本机可计价用量，按当前 Standard 基础档价格折算，不代表订阅扣费。未推算长上下文、Fast、地区加价或工具费用；缓存写入按基础时长费率。")
                        .font(.caption).foregroundStyle(.secondary)
                    if let pricing = model.pricing {
                        Text("价格来源：models.dev\(model.pricingBundled ? "（内置快照）" : "")\n检查于 \(UsageFormat.localDate(pricing.checkedAt))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let error = model.pricingError { Text(error).font(.caption).foregroundStyle(.secondary) }
                    if let error = model.resetForecastError { Text(error).font(.caption).foregroundStyle(.secondary) }
                    Button(model.pricingRefreshing ? "正在更新价格…" : "更新价格") { model.refreshPricing() }.disabled(model.pricingRefreshing)
                    Button("重新扫描本地用量") { model.rebuild(); showingStatus = false }
                }.padding(14).frame(width: 280)
            }
            Spacer(minLength: 0)
            Button { model.refresh() } label: {
                Image(systemName: "arrow.clockwise").font(.system(size: 16)).symbolEffect(.pulse, options: .repeating, isActive: model.refreshing)
            }.disabled(model.refreshing).help("刷新额度（⌘R）").keyboardShortcut("r", modifiers: .command)
            Button { NSApp.terminate(nil) } label: { Image(systemName: "power").font(.system(size: 16)) }
                .help("退出 Codex Usage（⌘Q）").keyboardShortcut("q", modifiers: .command)
        }.buttonStyle(.plain).foregroundStyle(.secondary).padding(.horizontal, 18)
    }
    private func status(now: Date) -> String {
        let time = model.updated?.formatted(.dateTime.hour().minute()) ?? "—"
        let source = model.quotas.first?.source == .session ? "Codex 会话" : "app-server"
        if model.error != nil { return "\(time) · 同步失败 ⓘ" }
        if let updated = model.updated, now.timeIntervalSince(updated) > 600 { return "\(time) · 数据陈旧 ⓘ" }
        return "更新于 \(time) · \(source)"
    }
}

private struct ResetForecastView: View {
    let forecast: ResetForecast
    let signals: [ResetSignal]
    var body: some View {
        VStack(spacing: 7) {
            ForEach(signals) { signal in
                if let url = signal.url {
                    ResetMessageRow(signal: signal, url: url,
                        chance: signal.kind == .direct ? forecast.directChance : forecast.combinedChance)
                }
            }
        }
    }
}

private struct ResetMessageRow: View {
    let signal: ResetSignal
    let url: URL
    let chance: ResetChance?
    @State private var hovering = false
    private var probabilityColor: Color {
        switch chance?.tier { case 2: return .green; case 1: return .yellow; default: return .red }
    }
    private var probabilityLevel: String {
        switch chance?.tier { case 2: return "24 小时概率较高"; case 1: return "24 小时概率中等"; default: return "24 小时概率较低" }
    }
    private var probabilityScope: String { signal.kind == .direct ? "历史模型" : "综合机会" }
    private var explanation: String {
        let basis = signal.kind == .direct ? "直接重置的历史模型估计，置信度低。" : "综合机会包含直接重置或发卡，不能视为单独发卡概率。"
        return signal.quote + "\n" + basis + "\n点击打开原始消息。"
    }
    var body: some View {
        Link(destination: url) {
            HStack(spacing: 9) {
                Image(systemName: signal.kind.symbol).font(.system(size: 16))
                    .foregroundStyle(.secondary).frame(width: 20).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(signal.kind.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.primary)
                    Text(signal.status).font(.system(size: 10)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 2)
                VStack(alignment: .trailing, spacing: 4) {
                    if let chance {
                        HStack(spacing: 5) {
                            Circle().fill(probabilityColor).frame(width: 7, height: 7)
                                .overlay(Circle().strokeBorder(.primary.opacity(0.18), lineWidth: 0.5))
                                .accessibilityLabel(probabilityLevel)
                            Text("24h \(chance.h24)% · 48h \(chance.h48)%")
                                .font(.system(size: 10.5, weight: .medium)).foregroundStyle(.primary)
                        }
                        Text(probabilityScope).font(.system(size: 10)).foregroundStyle(.secondary)
                    } else {
                        Text("概率未提供").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                }.fixedSize()
                Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.tertiary).accessibilityHidden(true)
            }.padding(.horizontal, 10).padding(.vertical, 10)
                .frame(maxWidth: .infinity).contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(ResetMessageStyle(hovering: hovering))
        .onHover { hovering = $0 }
        .help(explanation)
        .accessibilityElement(children: .combine)
        .accessibilityHint("打开原始消息。" + (signal.kind == .direct ? "概率为历史模型估计。" : "综合机会包含直接重置或发卡。"))
    }
}

private struct ResetMessageStyle: ButtonStyle {
    let hovering: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(.primary.opacity(configuration.isPressed ? 0.13 : hovering ? 0.085 : 0.045), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(hovering ? 0.12 : 0.055)))
    }
}
