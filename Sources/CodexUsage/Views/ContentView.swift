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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var model: UsageModel
    var maxHeight: CGFloat
#if !SWIFT_PACKAGE
    var softwareUpdates: SoftwareUpdates?
#endif
    @State private var contentHeight: CGFloat?
    @State private var showingStatus = false
    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 13) {
                        QuotaView(quotas: model.quotas, history: model.history, resets: model.resets, forecast: model.resetForecast, now: context.date)
                        TokenChartView(days: model.days, serverDays: model.serverDays, pricing: model.pricing)
                            .padding(.top, 5)
                        ResetList(resets: model.resets, signals: model.resetForecast?.cardSignals(at: context.date) ?? [], now: context.date)
                    }
                    .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 12)
                    .background(GeometryReader { g in Color.clear.preference(key: ContentHeight.self, value: g.size.height) })
                }
                .scrollIndicators(.hidden)
                .frame(height: min(contentHeight ?? 430, maxHeight - 41))
                Divider().opacity(0.5)
                footer(now: context.date).frame(height: 40)
            }
            .frame(width: 360)
            .background {
                ZStack {
                    (colorScheme == .dark
                     ? Color(red: 0.09, green: 0.105, blue: 0.14)
                     : Color(red: 0.985, green: 0.99, blue: 1)).opacity(0.94)
                    RadialGradient(colors: [.mint.opacity(colorScheme == .dark ? 0.12 : 0.10), .clear],
                                   center: .topLeading, startRadius: 0, endRadius: 245)
                }
                .ignoresSafeArea()
            }
            .tint(.primary)
            .monospacedDigit()
            .onPreferenceChange(ContentHeight.self) { value in
                guard value > 0 else { return }
                if let contentHeight, abs(contentHeight - value) <= 0.5 { return }
                // Measurement arrives after the selection animation transaction.
                let animate = contentHeight != nil && !reduceMotion
                withAnimation(animate ? .easeInOut(duration: 0.22) : nil) {
                    contentHeight = value
                }
            }
        }
    }
    private func footer(now: Date) -> some View {
        HStack(spacing: 6) {
            Button { showingStatus.toggle() } label: {
                HStack(spacing: 6) {
                    Circle().fill(statusColor(now: now)).frame(width: 7, height: 7)
                    RollingText(status(now: now))
                    Image(systemName: "info.circle")
                }
                .font(.callout)
                .frame(minHeight: 28).contentShape(Rectangle())
            }
            .help("查看同步状态、价格和更新")
            .popover(isPresented: $showingStatus) {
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
                Image(systemName: "arrow.clockwise").frame(width: 28, height: 28).contentShape(Rectangle())
                    .symbolEffect(.pulse, options: .repeating, isActive: model.refreshing && !reduceMotion)
            }.disabled(model.refreshing).accessibilityLabel("刷新额度").help("刷新额度（⌘R）").keyboardShortcut("r", modifiers: .command)
            Button { NSApp.terminate(nil) } label: { Image(systemName: "power").frame(width: 28, height: 28).contentShape(Rectangle()) }
                .accessibilityLabel("退出 Codex Usage").help("退出 Codex Usage（⌘Q）").keyboardShortcut("q", modifiers: .command)
        }.buttonStyle(.plain).foregroundStyle(.secondary).padding(.horizontal, 18)
    }
    private func statusColor(now: Date) -> Color {
        if model.refreshing { return .secondary }
        if model.error != nil { return .red }
        guard let updated = model.updated else { return .secondary }
        return now.timeIntervalSince(updated) > 600 ? .orange : .green
    }
    private func status(now: Date) -> String {
        if model.refreshing { return "正在同步额度…" }
        let time = model.updated?.formatted(.dateTime.hour().minute()) ?? "—"
        if model.error != nil { return "\(time) · 同步失败" }
        if let updated = model.updated, now.timeIntervalSince(updated) > 600 { return "\(time) · 数据陈旧" }
        if model.updated == nil { return "等待首次同步" }
        return "更新于 \(time)"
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
        if now.timeIntervalSince(updated) > 600 { return "额度数据待刷新" }
        let source = model.quotas.first?.source == .session ? "Codex 会话" : "app-server"
        return "额度同步正常 · " + source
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

private struct ResetList: View {
    let resets: ResetCredits?
    let signals: [ResetSignal]
    let now: Date

    var body: some View {
        if resets?.availableCount != 0 || !signals.isEmpty {
            VStack(spacing: 0) {
                if resets?.availableCount != 0 {
                    CreditRow(resets: resets, now: now)
                }
                ForEach(signals) { signal in
                    if let url = signal.url {
                        if resets?.availableCount != 0 || signal.id != signals.first?.id {
                            Divider().padding(.leading, 50).padding(.trailing, 12)
                        }
                        ResetMessageRow(signal: signal, url: url)
                    }
                }
            }
            .background(.primary.opacity(0.045))
            .clipShape(RoundedRectangle(cornerRadius: 13))
        }
    }
}

private struct CreditRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var expanded = false
    @State private var hovering = false
    let resets: ResetCredits?
    let now: Date

    var body: some View {
        let canExpand = resets?.credits?.contains { $0.status == "available" } == true
        let isOpen = expanded && canExpand
        let visible = resets?.visible(expanded: isOpen, now: now) ?? []
        let entries = visible.dropFirst(isOpen ? 0 : 1)
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { expanded.toggle() }
            } label: {
                HStack(spacing: 10) {
                    ResetIcon(symbol: "ticket.fill", color: .blue)
                    Text("重置卡").font(.headline).fixedSize()
                    if !isOpen, let first = visible.first {
                        if let expiry = first.expiresAt {
                            AlternatingTimeLabel(target: expiry) { now in
                                (UsageFormat.localDate(expiry) + " 到期", UsageFormat.countdown(expiry, now: now))
                            }
                            .help(UsageFormat.localDate(expiry) + " 到期 · " + UsageFormat.countdown(expiry, now: now))
                            .font(.caption).foregroundStyle(creditColor(first))
                            .transition(.opacity)
                        } else {
                            Text("到期时间未知").font(.caption).foregroundStyle(.secondary)
                        }
                    } else if !canExpand {
                        Text(resets == nil ? "等待同步" : "到期详情暂不可用").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    RollingText(resets.map { "\($0.availableCount) 张" } ?? "—")
                        .font(.body.weight(.medium)).fixedSize()
                    if canExpand {
                        Image(systemName: "chevron.down")
                            .font(.caption.weight(.semibold))
                            .rotationEffect(.degrees(isOpen ? 180 : 0))
                            .foregroundStyle(hovering ? Color.primary : .secondary)
                            .frame(width: 12)
                            .background(Circle().fill(.primary.opacity(hovering ? 0.09 : 0)).frame(width: 22, height: 22))
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 10).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canExpand)
            .onHover { hovering = $0 }
            .accessibilityHint(canExpand ? (isOpen ? "收起重置卡" : "展开全部重置卡") : "")

            if !entries.isEmpty {
                VStack(spacing: 0) {
                    ForEach(entries) { credit in
                        HStack(spacing: 10) {
                            Circle().fill(creditColor(credit)).frame(width: 6, height: 6)
                                .frame(width: 28)
                                .accessibilityHidden(true)
                            Text(credit.expiresAt.map(UsageFormat.localDate) ?? "日期未知")
                                .fontWeight(.medium).foregroundStyle(creditColor(credit))
                            Spacer(minLength: 2)
                            RollingText(UsageFormat.countdown(credit.expiresAt, now: now), countsDown: true)
                                .foregroundStyle(.secondary)
                        }
                        .font(.callout).frame(height: 28)
                        .accessibilityElement(children: .combine)
                    }
                }
                .background(alignment: .leading) {
                    Rectangle().fill(.primary.opacity(0.15)).frame(width: 1)
                        .padding(.vertical, 14).frame(width: 28)
                }
                .padding(.horizontal, 12).padding(.bottom, 10)
                .transition(.opacity)
            }
            if isOpen, let resets, visible.count < resets.availableCount {
                Text("另有 \(resets.availableCount - visible.count) 张未提供详情")
                    .font(.caption).foregroundStyle(.secondary).padding(.leading, 50).padding(.bottom, 9)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.85)
    }

    private func creditColor(_ credit: ResetCredit) -> Color {
        guard let date = credit.expiresAt, date.timeIntervalSince(now) < 86400 else { return .secondary }
        return colorScheme == .dark ? Color(red: 1, green: 0.78, blue: 0.55) : Color(red: 0.61, green: 0.28, blue: 0.04)
    }
}

private struct AlternatingTimeLabel: View {
    let target: Date?
    let labels: (Date) -> (absolute: String, remaining: String)
    @State private var now = Date()
    @State private var showsRemaining = false

    var body: some View {
        let (absolute, remaining) = labels(now)
        let relative = absolute != remaining && (showsRemaining || target.map { $0 <= now } == true)
        // Reserve the larger width so the trailing count never moves during a roll.
        ZStack(alignment: .leading) {
            Text(absolute).hidden()
            Text(remaining).hidden()
        }
        .overlay(alignment: .leading) {
            RollingText(relative ? remaining : absolute, countsDown: relative)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(absolute == remaining ? absolute : absolute + "，" + remaining)
        .task(id: target) {
            now = Date()
            showsRemaining = false
            while let target, now < target {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                now = Date()
                showsRemaining.toggle()
            }
        }
    }
}

struct RollingText: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let text: String
    private let countsDown: Bool
    private let animated: Bool

    init(_ text: String, countsDown: Bool = false, animated: Bool = true) {
        self.text = text
        self.countsDown = countsDown
        self.animated = animated
    }

    var body: some View {
        let moves = animated && !reduceMotion
        // Keep the same Text for digit changes. A new format slides in as a whole.
        ZStack(alignment: .leading) {
            Text(text)
                .contentTransition(moves ? .numericText(countsDown: countsDown) : .identity)
                .id(text.filter { !$0.isNumber })
                .transition(moves ? .push(from: .bottom) : .identity)
        }
        .lineLimit(1)
        .clipped()
        .animation(moves ? .easeInOut(duration: 0.32) : nil, value: text)
    }
}

private struct ResetIcon: View {
    let symbol: String
    let color: Color
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .medium)).foregroundStyle(color)
            .frame(width: 28, height: 28)
            .background(color.opacity(0.12), in: Circle())
            .accessibilityHidden(true)
    }
}

private struct ResetMessageRow: View {
    let signal: ResetSignal
    let url: URL
    @State private var hovering = false

    var body: some View {
        Link(destination: url) {
            HStack(spacing: 10) {
                if signal.accountResetAt != nil {
                    ResetIcon(symbol: "checkmark", color: .green)
                } else {
                    ResetIcon(symbol: signal.kind.symbol, color: .purple)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(signal.kind.title).font(.headline)
                        Text(signal.status)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    AlternatingTimeLabel(target: signal.accountResetAt == nil ? signal.targetAt : nil) { now in
                        let absolute = UsageFormat.resetTime(signal, now: now) ?? "时间待定"
                        return (absolute, UsageFormat.resetTime(signal, now: now, relative: true) ?? absolute)
                    }
                    .font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if signal.accountResetAt == nil, let score = signal.score {
                    RollingText("概率 \(score.formatted())%").font(.callout).fixedSize()
                }
                Image(systemName: "arrow.up.right").font(.caption.weight(.medium))
                    .foregroundStyle(.secondary).frame(width: 12).accessibilityHidden(true)
            }
            .lineLimit(1).minimumScaleFactor(0.85)
            .padding(.horizontal, 12).padding(.vertical, 10).contentShape(Rectangle())
        }
        .buttonStyle(ResetRowStyle(hovering: hovering))
        .onHover { hovering = $0 }
        .help("原文「" + signal.quote + "」\n" + (signal.accountResetAt == nil
              ? "概率取自该条消息的信号评分。" : "根据本账户额度周期的提前变更推算。"))
        .accessibilityElement(children: .combine)
        .accessibilityHint("打开原始消息")
    }
}

private struct ResetRowStyle: ButtonStyle {
    let hovering: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(.primary.opacity(configuration.isPressed ? 0.10 : hovering ? 0.055 : 0))
    }
}
