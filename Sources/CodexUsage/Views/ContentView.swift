import SwiftUI
import CodexUsageCore
#if !SWIFT_PACKAGE
import Sparkle
#endif

private struct ContentHeight: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
struct ContentView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var model: UsageModel
    var maxHeight: CGFloat
    var resize: (CGFloat) -> Void
#if !SWIFT_PACKAGE
    var softwareUpdates: SoftwareUpdates?
#endif
    @State private var contentHeight: CGFloat = 430
    @State private var expanded = false
    @State private var showingStatus = false
    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Text("Codex 额度").font(.system(size: 18, weight: .bold)).padding(.bottom, 1)
                        QuotaView(quotas: model.quotas, history: model.history, resets: model.resets, now: context.date)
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
                UsageStatusPopover(model: model, now: now, onRescan: {
                    model.rebuild()
                    showingStatus = false
                }) {
#if !SWIFT_PACKAGE
                    if let softwareUpdates {
                        Divider()
                        SoftwareUpdateControls(updater: softwareUpdates.controller.updater)
                    }
#endif
                }
            }
            Spacer(minLength: 0)
#if !SWIFT_PACKAGE
            if let softwareUpdates { PendingUpdateButton(updates: softwareUpdates) }
#endif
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

private struct UsageStatusPopover<UpdateControls: View>: View {
    @ObservedObject var model: UsageModel
    let now: Date
    let onRescan: () -> Void
    @ViewBuilder var updateControls: () -> UpdateControls
    @State private var showsExplanation = false

    var body: some View {
        ViewThatFits(in: .vertical) {
            sections.fixedSize(horizontal: false, vertical: true)
            ScrollView { sections }
        }
        .frame(width: 300)
        .frame(maxHeight: 450)
        .buttonStyle(.bordered)
        .controlSize(.small)
        .foregroundStyle(.primary)
    }

    private var sections: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("用量同步").font(.headline)
                    Spacer()
                    Button("重新扫描", action: onRescan)
                        .accessibilityLabel("重新扫描本地用量")
                }
                if let error = model.error {
                    Text(error).textSelection(.enabled)
                } else {
                    Text(syncStatus).foregroundStyle(.secondary)
                }
                if model.scanning { Text("正在扫描本地用量…").foregroundStyle(.secondary) }
                if let error = model.resetForecastError { Text(error).textSelection(.enabled) }
            }
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("模型价格").font(.headline)
                    Spacer()
                    Button(model.pricingRefreshing ? "更新中…" : "更新价格") { model.refreshPricing() }
                        .disabled(model.pricingRefreshing)
                }
                if let pricing = model.pricing {
                    Text("models.dev\(model.pricingBundled ? "（内置快照）" : "") · 上次检查 \(UsageFormat.localDate(pricing.checkedAt))")
                        .foregroundStyle(.secondary)
                }
                if let error = model.pricingError { Text(error).textSelection(.enabled) }
            }
            updateControls()
            Divider()
            DisclosureGroup("统计与计价说明", isExpanded: $showsExplanation) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("每 5 分钟同步额度，会话事件实时更新。倒计时在本地刷新。")
                    Text(model.serverDays.isEmpty
                         ? "Token 用量按本地会话统计，以本地时区划分日期。"
                         : "Token 总量和日期取自账户汇总。模型明细来自本地会话，合计可能小于账户总量。")
                    Text("API 等价金额按可计价的本地用量和 Standard 基础价估算。缓存写入按基础时长费率计算，长上下文、Fast、地区加价及工具费用未计入。估算金额不代表订阅扣费。")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
            }
        }
        .font(.callout)
        .padding(14)
    }

    private var syncStatus: String {
        if model.refreshing { return "正在同步额度…" }
        guard let updated = model.updated else { return "等待首次同步" }
        return now.timeIntervalSince(updated) > 600 ? "额度数据待刷新" : "额度同步正常"
    }
}

#if !SWIFT_PACKAGE
private struct PendingUpdateButton: View {
    @ObservedObject var updates: SoftwareUpdates

    var body: some View {
        if let version = updates.pendingVersion {
            Button { updates.controller.checkForUpdates(nil) } label: {
                Image(systemName: "arrow.down.circle")
            }
            .help("更新 Codex Usage 至 " + version)
            .accessibilityLabel("查看 Codex Usage 更新 " + version)
        }
    }
}

private struct SoftwareUpdateControls: View {
    let updater: SPUUpdater
    @State private var canCheck = false
    @State private var automaticChecks = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("软件更新").font(.headline)
                Spacer()
                Button("检查更新…") { updater.checkForUpdates() }
                    .accessibilityLabel("检查软件更新")
                    .disabled(!canCheck)
            }
            Toggle("自动检查更新", isOn: Binding(
                get: { automaticChecks },
                set: { updater.automaticallyChecksForUpdates = $0 }
            ))
            .toggleStyle(.checkbox)
        }
        .onReceive(updater.publisher(for: \.canCheckForUpdates)) { canCheck = $0 }
        .onReceive(updater.publisher(for: \.automaticallyChecksForUpdates)) { automaticChecks = $0 }
    }
}
#endif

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
                VStack(alignment: .leading, spacing: 4) {
                    if let chance {
                        probabilityLine(hours: 24, percent: chance.h24)
                        probabilityLine(hours: 48, percent: chance.h48)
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
    private func probabilityLine(hours: Int, percent: Int) -> some View {
        let color: Color = percent >= 60 ? .green : percent >= 30 ? .yellow : .red
        let level = percent >= 60 ? "较高" : percent >= 30 ? "中等" : "较低"
        return HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
                .overlay(Circle().strokeBorder(.primary.opacity(0.18), lineWidth: 0.5))
            Text("\(hours)h").foregroundStyle(.secondary).frame(width: 24, alignment: .leading)
            Text("\(percent)%").foregroundStyle(.primary).frame(width: 30, alignment: .trailing)
        }
        .font(.system(size: 10.5, weight: .medium)).monospacedDigit()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(hours) 小时概率 \(percent)%，\(level)")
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
