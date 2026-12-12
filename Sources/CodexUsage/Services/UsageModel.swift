import AppKit
import Combine
import CodexUsageCore

struct ServerDay: Codable { var startDate: String; var tokens: Int64 }
struct ServerCache: Codable { var account: String; var days: [ServerDay]; var resets: ResetCredits?; var updated: Date? }

@MainActor final class UsageModel: ObservableObject {
    @Published var quotas: [QuotaSnapshot] = []
    @Published var history: [QuotaSnapshot] = []
    @Published var days: [TokenDay] = TokenStatistics.days(records: [])
    @Published var serverDays: [ServerDay] = []
    @Published var pricing: PricingCatalog?
    @Published var pricingError: String?
    @Published var pricingRefreshing = false
    @Published var pricingBundled = false
    @Published var resetForecast: ResetForecast?
    @Published var resetForecastError: String?
    @Published var resets: ResetCredits?
    @Published var updated: Date?
    @Published var error: String?
    @Published var refreshing = true
    @Published var scanning = true
    @Published var account = ""
    private let collector: UsageCollector
    init() {
        let home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CODEX_HOME"] ?? NSHomeDirectory() + "/.codex")
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("CodexUsage")
        collector = UsageCollector(home: home, directory: support)
        collector.publish = { [weak self] state in DispatchQueue.main.async { self?.apply(state) } }
        collector.start()
    }
    private func apply(_ state: UsageCollector.State) {
        quotas = state.quotas; history = state.history; days = state.days; serverDays = state.serverDays
        pricing = state.pricing; pricingError = state.pricingError; pricingRefreshing = state.pricingRefreshing; pricingBundled = state.pricingBundled
        resetForecast = state.resetForecast; resetForecastError = state.resetForecastError
        resets = state.resets; updated = state.updated; error = state.error; refreshing = state.refreshing; scanning = state.scanning; account = state.account
    }
    func refresh() { collector.refresh() }
    func wake() { collector.wake() }
    func refreshPricing() { collector.refreshPricing() }
    func rebuild() { collector.rebuild() }
    func stop() { collector.stop() }
}

final class UsageCollector {
    struct State {
        var quotas: [QuotaSnapshot]; var history: [QuotaSnapshot]; var days: [TokenDay]; var serverDays: [ServerDay]
        var pricing: PricingCatalog?; var pricingError: String?; var pricingRefreshing: Bool; var pricingBundled: Bool
        var resetForecast: ResetForecast?; var resetForecastError: String?
        var resets: ResetCredits?; var updated: Date?; var error: String?; var refreshing: Bool; var scanning: Bool; var account: String
    }
    var publish: ((State) -> Void)?
    private let queue = DispatchQueue(label: "CodexUsage.collection", qos: .utility)
    private let home: URL, directory: URL
    private var store: MetadataStore!
    private var monitor: SessionMonitor!
    private var client: AppServerClient!
    private var pricing: PricingService!
    private var resetForecast: ResetForecastService!
    private var aggregator = QuotaAggregator()
    private var timer: DispatchSourceTimer?
    private var account = "server-unattributed"
    private var serverDays: [ServerDay] = []
    private var resets: ResetCredits?
    private var updated: Date?
    private var error: String?
    private var refreshing = false
    private var failureCount = 0
    private var nextRefresh = Date.distantPast
    private var lastMaintenance = Date.distantPast
    private var lastDiscovery = Date.distantPast
    private var usageSupported = true
    private var finishedInitialScan = false
    init(home: URL, directory: URL) { self.home = home; self.directory = directory }
    func start() { queue.async { self.bootstrap() } }
    private func bootstrap() {
        store = MetadataStore(directory: directory)
        for q in store.history.sorted(by: { $0.effectiveDate < $1.effectiveDate }) { aggregator.merge(q) }
        if let cache = store.load("server-summary.json", as: ServerCache.self) { account = cache.account; serverDays = cache.days; resets = cache.resets; updated = cache.updated }
        monitor = SessionMonitor(home: home, store: store, queue: queue)
        monitor.onQuota = { [weak self] q in self?.accept(q) }
        monitor.onChange = { [weak self] in
            guard let self else { return }
            if !self.finishedInitialScan && !self.monitor.isScanning {
                self.store.compact(); self.finishedInitialScan = true
            }
            self.emit()
        }
        client = AppServerClient(home: home, queue: queue)
        client.onReady = { [weak self] in self?.sync() }
        client.onFailure = { [weak self] message in self?.failed(message) }
        client.onNotification = { [weak self] method, payload in
            guard let self else { return }
            if method == "account/rateLimits/updated" {
                for q in MetadataParser.quotas(payload, account: self.account, source: .appServer) { self.accept(q) }
                self.emit()
                // A sparse event without an observation clock is a hint to read a
                // bounded snapshot. Debounced while an existing read is in flight.
                self.sync()
            } else if method == "account/updated" { self.serverDays = []; self.resets = nil; self.sync() }
        }
        pricing = PricingService(directory: directory, queue: queue)
        pricing.onChange = { [weak self] in self?.emit() }
        resetForecast = ResetForecastService(directory: directory, queue: queue)
        resetForecast.onChange = { [weak self] in self?.emit() }
        resetForecast.refreshIfNeeded()
        monitor.start(); lastDiscovery = Date(); client.connect(); pricing.refreshIfNeeded(); emit()
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer?.schedule(deadline: .now() + 30, repeating: 30, leeway: .seconds(5))
        timer?.setEventHandler { [weak self] in self?.tick() }; timer?.resume()
    }
    private func accept(_ q: QuotaSnapshot) {
        guard q.remainingPercent.map({ (0...100).contains($0) }) ?? true,
              q.effectiveDate <= Date().addingTimeInterval(60) else { return }
        store.record(q)
        if let merged = aggregator.merge(q), merged.source == .session { updated = max(updated ?? .distantPast, merged.effectiveDate) }
    }
    func refresh() { queue.async { self.resetForecast.refreshIfNeeded(force: true); self.nextRefresh = .distantPast; self.sync() } }
    func refreshPricing() { queue.async { self.pricing.refreshIfNeeded(force: true) } }
    func wake() { queue.async { self.resetForecast.refreshIfNeeded(); self.pricing.refreshIfNeeded(); self.monitor.discover(); self.lastDiscovery = Date(); if Date().timeIntervalSince(self.updated ?? .distantPast) > 300 { self.sync() }; self.emit() } }
    func rebuild() { queue.async { self.store.resetTokens(); self.finishedInitialScan = false; self.monitor.discover(rebuild: true); self.emit() } }
    func stop() { queue.sync { timer?.cancel(); resetForecast?.stop(); pricing?.stop(); monitor?.stop(); client?.onFailure = nil; client?.stop() } }
    private func tick() {
        resetForecast.refreshIfNeeded()
        pricing.refreshIfNeeded()
        if Date() >= nextRefresh { sync() }
        if Date().timeIntervalSince(lastDiscovery) >= 1800 { monitor.discover(); lastDiscovery = Date() }
        if Date().timeIntervalSince(lastMaintenance) >= 86400 { store.compact(); monitor.prune(); lastMaintenance = Date() }
        emit()
    }
    private func sync() {
        guard !refreshing else { return }
        guard client.ready else { client.connect(); return }
        refreshing = true; emit()
        client.request("account/rateLimits/read") { [weak self] result, start in
            guard let self else { return }
            self.refreshing = false
            switch result {
            case .success(let payload):
                let newAccount = payload["accountId"] as? String ?? self.account
                if self.account != newAccount { self.serverDays = []; self.resets = nil }
                self.account = newAccount
                for var q in MetadataParser.quotas(payload, account: newAccount, source: .appServer, requestStart: start, full: true) {
                    if payload["ordinaryUsageAllowed"] as? Bool == false { q.restriction = "ordinaryUsageUnavailable" }
                    self.accept(q)
                }
                if payload.keys.contains("rateLimitResetCredits") { self.resets = MetadataParser.resets(payload) }
                self.updated = Date(); self.error = nil; self.failureCount = 0; self.nextRefresh = Date().addingTimeInterval(300)
                self.cacheServer(); self.readUsage(); self.emit()
            case .failure(let e): self.failed(e.localizedDescription)
            }
        }
    }
    private func readUsage() {
        guard usageSupported else { return }; let expectedAccount = account
        client.request("account/usage/read") { [weak self] result, _ in
            guard let self, expectedAccount == self.account else { return }
            switch result {
            case .success(let payload):
                self.serverDays = (payload["dailyUsageBuckets"] as? [[String: Any]] ?? []).compactMap { row in
                    guard let date = row["startDate"] as? String, let tokens = row["tokens"] as? Int64 else { return nil }; return ServerDay(startDate: date, tokens: tokens)
                }
                self.cacheServer(); self.emit()
            case .failure(let e):
                if e.localizedDescription.localizedCaseInsensitiveContains("method") { self.usageSupported = false }
            }
        }
    }
    private func cacheServer() { store.save(ServerCache(account: account, days: serverDays, resets: resets, updated: updated), name: "server-summary.json") }
    private func failed(_ message: String) {
        refreshing = false; error = message; failureCount += 1
        nextRefresh = Date().addingTimeInterval(min(300, pow(2, Double(min(failureCount, 6))) * 5)); emit()
    }
    private func emit() {
        let all = Array(aggregator.snapshots.values)
        let scoped = all.filter { $0.accountId == account }
        let fallbackAccount = all.filter { $0.source == .session }.max(by: { $0.effectiveDate < $1.effectiveDate })?.accountId
        let quotas = (scoped.isEmpty ? all.filter { $0.accountId == fallbackAccount } : scoped).sorted { ($0.windowDuration ?? 0) > ($1.windowDuration ?? 0) }
        let records = store.records.filter { $0.accountId == account || (account == "server-unattributed" && $0.accountId == fallbackAccount) || $0.accountId == "local-unattributed" }
        let forecast = resetForecast?.forecast?.matchingAccountReset(
            quota: quotas.first { $0.limitId == "codex" && $0.accountId == account },
            history: store.history, now: Date())
        publish?(State(quotas: quotas, history: store.history.filter { q in quotas.contains { $0.isSameCycle(as: q) } }, days: TokenStatistics.days(records: records), serverDays: serverDays, pricing: pricing?.catalog, pricingError: pricing?.error, pricingRefreshing: pricing?.refreshing ?? false, pricingBundled: pricing?.usingBundled ?? false, resetForecast: forecast, resetForecastError: resetForecast?.error, resets: resets, updated: updated, error: error ?? store.warning ?? monitor.warning, refreshing: refreshing, scanning: monitor.isScanning, account: account))
    }
}
