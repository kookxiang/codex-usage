import Foundation
import CoreFoundation

public enum ResetEventKind: String, Codable, CaseIterable {
    case direct, banked, unknown
    public var title: String {
        switch self { case .direct: return "直接重置"; case .banked: return "发放重置卡"; case .unknown: return "重置相关消息" }
    }
    public var symbol: String {
        switch self { case .direct: return "arrow.clockwise"; case .banked: return "ticket"; case .unknown: return "questionmark.circle" }
    }
}

public struct ResetSignal: Codable, Identifiable, Equatable {
    public var id: String
    public var kind: ResetEventKind
    public var announced: Bool
    public var postedAt: Date
    public var expiresAt: Date
    public var targetAt: Date?
    public var targetKind: String?
    public var score: Double?
    public var quote: String
    public var url: URL?
    public fileprivate(set) var accountResetAt: Date?
    public var status: String {
        if accountResetAt != nil { return "本账户已重置" }
        return announced ? "预告待确认" : "暗示待确认"
    }
}

public struct ResetForecast: Codable, Equatable {
    public static let sourceURL = URL(string: "https://codex-reset.com/api/forecast")!
    public var updatedAt: Date
    public var checkedAt: Date
    public var signals: [ResetSignal]
    private var officialSignal: ResetSignal?
    private func activeOfficialSignal(at now: Date) -> ResetSignal? {
        guard isFresh(at: now), let officialSignal, officialSignal.expiresAt > now,
              officialSignal.postedAt <= now.addingTimeInterval(300) else { return nil }
        return officialSignal
    }
    public func isFresh(at now: Date) -> Bool { now.timeIntervalSince(updatedAt) <= 1800 && updatedAt <= now.addingTimeInterval(300) }
    public func activeSignals(at now: Date) -> [ResetSignal] {
        guard isFresh(at: now) else { return [] }
        return signals.filter { $0.expiresAt > now && $0.postedAt <= now.addingTimeInterval(300) }
    }
    public func cardSignals(at now: Date) -> [ResetSignal] {
        activeSignals(at: now).filter { $0.url != nil && ($0.score ?? 0) > 60 }
    }
    // Resolve against this account only, without changing the shared feed or its on-disk cache.
    public func matchingAccountReset(quota: QuotaSnapshot?, history: [QuotaSnapshot], now: Date) -> Self {
        guard let quota, quota.limitId == "codex", let start = quota.cycleStart,
              start <= now, let end = quota.resetsAt, now < end,
              quota.remainingPercent != nil, quota.effectiveDate >= start.addingTimeInterval(-60) else { return self }
        // A deadline may land slightly early. Compare against the cycle boundary, not
        // the current time, so an unrelated reset cannot claim it as the deadline nears.
        let eligible = allActiveSignals(at: now).filter { signal in
            guard signal.kind == .direct, signal.postedAt <= start else { return false }
            guard let target = signal.targetAt else { return true }
            let earlyTolerance: TimeInterval = signal.targetKind == "deadline" ? 30 * 60 : 60
            return target.timeIntervalSince(start) <= earlyTolerance
        }
        guard let match = eligible.min(by: { lhs, rhs in
            let left = lhs.targetAt.map { abs($0.timeIntervalSince(start)) } ?? .infinity
            let right = rhs.targetAt.map { abs($0.timeIntervalSince(start)) } ?? .infinity
            return left == right ? lhs.postedAt > rhs.postedAt : left < right
        }) else { return self }

        // The prior cycle must still have had time left. A normal rollover is not an extra reset.
        let prior = history.lazy.filter {
            $0.id == quota.id && $0.windowDuration == quota.windowDuration &&
            $0.effectiveDate < start && !$0.isSameCycle(as: quota) && $0.resetsAt != nil
        }.max { $0.effectiveDate < $1.effectiveDate }
        guard let previousEnd = prior?.resetsAt, previousEnd.timeIntervalSince(start) > 60 else { return self }

        var result = self
        if let index = result.signals.firstIndex(where: { $0.id == match.id }) {
            result.signals[index].accountResetAt = start
        }
        if result.officialSignal?.id == match.id { result.officialSignal?.accountResetAt = start }
        return result
    }

    private func allActiveSignals(at now: Date) -> [ResetSignal] {
        var candidates = activeSignals(at: now)
        if let official = activeOfficialSignal(at: now), !candidates.contains(where: { $0.id == official.id }) {
            candidates.append(official)
        }
        return candidates
    }

    public func notificationSignals(at now: Date) -> [ResetSignal] {
        allActiveSignals(at: now).filter { $0.accountResetAt == nil && ($0.score ?? 0) > 80 }
    }
    public func nextDirectReset(after now: Date, before cycleEnd: Date) -> Date? {
        nextDirectResetSignal(after: now, before: cycleEnd)?.targetAt
    }
    public func nextDirectResetSignal(after now: Date, before cycleEnd: Date) -> ResetSignal? {
        cardSignals(at: now).filter {
            guard $0.kind == .direct, $0.accountResetAt == nil, let target = $0.targetAt else { return false }
            return now < target && target < cycleEnd
        }.min { ($0.targetAt ?? .distantFuture) < ($1.targetAt ?? .distantFuture) }
    }
    public static func parse(_ data: Data, at now: Date = Date(), previous: ResetForecast? = nil) throws -> ResetForecast {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let updated = date(root["updated_at"]), updated <= now.addingTimeInterval(300),
              root["reset_outlook"] is [String: Any] || root["probabilities"] is [String: Any] else { throw URLError(.cannotParseResponse) }
        let outlook = root["reset_outlook"] as? [String: Any] ?? [:]
        func hasLanded(_ signal: ResetSignal) -> Bool {
            let last = outlook["last_opportunity"] as? [String: Any] ?? [:]
            let opportunityAt = date(last["at"])
            let types = last["types"] as? [String] ?? []
            let landed: Date?
            let type: String
            switch signal.kind {
            case .direct: type = "global"; landed = date(root["last_reset_at"])
            case .banked: type = "banked"; landed = types.contains(type) ? opportunityAt : nil
            case .unknown: return false
            }
            guard let landed, landed >= signal.postedAt else { return false }
            if types.contains(type), opportunityAt == landed,
               let members = last["member_ids"] as? [String], !members.isEmpty {
                return members.contains(signal.id)
            }
            return true
        }
        func restoringTarget(_ signal: ResetSignal) -> ResetSignal {
            guard signal.targetAt == nil, let previous else { return signal }
            let prior = previous.signals.first { $0.id == signal.id } ?? previous.officialSignal
            guard let prior, prior.id == signal.id, prior.postedAt == signal.postedAt,
                  prior.kind == signal.kind || prior.kind == .unknown || signal.kind == .unknown else { return signal }
            var restored = signal
            restored.targetAt = prior.targetAt
            restored.targetKind = prior.targetKind
            return restored
        }
        var signals: [String: ResetSignal] = [:]
        var official = (root["official_signal"] as? [String: Any]).flatMap { signal($0, announced: true, now: now, updated: updated) }
        // An explicit null in the combined outlook withdraws the legacy signal.
        // Fall back only when the nested field is absent, never when it is null.
        let candidates: [(Any?, Bool)] = [
            (outlook.keys.contains("tease_signal") ? outlook["tease_signal"] : root["tease_signal"], false),
            (outlook.keys.contains("display_signal") ? outlook["display_signal"] : root["official_signal"] ?? root["display_signal"], true)
        ]
        for (value, announced) in candidates {
            guard let row = value as? [String: Any],
                  var signal = signal(row, announced: announced, now: now, updated: updated) else { continue }
            // The announcement can repeat a typed hint without repeating its metadata.
            if let prior = signals[signal.id] ?? (official?.id == signal.id ? official : nil) {
                if signal.kind == .unknown { signal.kind = prior.kind }
                signal.score = signal.score ?? prior.score
                if signal.targetAt == nil {
                    signal.targetAt = prior.targetAt
                    signal.targetKind = prior.targetKind
                }
            }
            signals[signal.id] = signal
        }
        signals = signals.mapValues(restoringTarget)
        if let announcement = official { official = signals[announcement.id] ?? restoringTarget(announcement) }
        return ResetForecast(updatedAt: updated, checkedAt: now,
            signals: signals.values.filter { !hasLanded($0) }.sorted { $0.postedAt > $1.postedAt },
            officialSignal: official.flatMap { hasLanded($0) ? nil : $0 })
    }
    private static func score(_ row: [String: Any]) -> Double? {
        guard let score = row["score"] as? [String: Any], let value = score["value"] as? NSNumber,
              CFGetTypeID(value) != CFBooleanGetTypeID(), (0...100).contains(value.doubleValue) else { return nil }
        return value.doubleValue
    }
    private static func signal(_ row: [String: Any], announced: Bool, now: Date, updated: Date) -> ResetSignal? {
        let post = row["post"] as? [String: Any] ?? row
        guard let posted = date(post["at"]), posted <= now.addingTimeInterval(300),
              now.timeIntervalSince(posted) < 7 * 86400,
              let id = (post["id"] ?? post["tweet_id"]) as? String,
              let quote = (post["quote"] ?? post["text"] ?? post["summary"]) as? String, !quote.isEmpty else { return nil }
        let window = row["window"] as? [String: Any] ?? [:]
        var windowEnd = date(window["end_at"])
        if announced, let end = windowEnd {
            // A fresh feed can continue to report an announcement after its scheduled window.
            windowEnd = max(end, updated.addingTimeInterval(1800))
        }
        let expires = date(row["expires_at"]) ?? windowEnd ?? posted.addingTimeInterval(60 * 3600)
        guard expires > now else { return nil }
        let type = row["reset_type"] as? String ?? row["reset_kind"] as? String
        let kind: ResetEventKind
        switch type { case "banked": kind = .banked; case "hard", "global", "direct", "reset": kind = .direct; default: kind = .unknown }
        let url = (post["url"] as? String).flatMap(URL.init(string:)).flatMap { url -> URL? in
            guard url.scheme == "https", ["x.com", "twitter.com", "codex-reset.com"].contains(url.host?.lowercased() ?? "") else { return nil }; return url
        }
        return ResetSignal(id: id, kind: kind, announced: announced, postedAt: posted, expiresAt: expires,
            targetAt: date(window["target_at"]), targetKind: window["target_kind"] as? String, score: score(row), quote: quote, url: url)
    }
    private static func date(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
}

public final class ResetForecastService {
    private struct Cache: Codable { var parsingVersion: Int; var forecast: ResetForecast }
    private static let parsingVersion = 6
    public private(set) var forecast: ResetForecast?
    public private(set) var error: String?
    public private(set) var refreshing = false
    public var onChange: (() -> Void)?
    private let queue: DispatchQueue
    private let session: URLSession
    private let cacheURL: URL
    private var task: URLSessionDataTask?
    private var nextAttempt = Date.distantPast
    private var failures = 0
    public init(directory: URL, queue: DispatchQueue, session: URLSession = .shared) {
        self.queue = queue; self.session = session; cacheURL = directory.appendingPathComponent("reset-forecast.json")
        if let data = try? Data(contentsOf: cacheURL), let cached = try? JSONDecoder().decode(Cache.self, from: data),
           [5, Self.parsingVersion].contains(cached.parsingVersion) {
            forecast = cached.forecast
            if cached.parsingVersion == Self.parsingVersion {
                nextAttempt = cached.forecast.checkedAt.addingTimeInterval(600)
            }
        }
    }
    public func refreshIfNeeded(force: Bool = false, now: Date = Date()) {
        guard !refreshing, force || now >= nextAttempt else { return }
        refreshing = true; onChange?()
        var request = URLRequest(url: ResetForecast.sourceURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        task = session.dataTask(with: request) { [weak self] data, response, failure in
            self?.queue.async { [weak self] in
                guard let self, self.refreshing else { return }
                self.task = nil; self.refreshing = false
                defer { self.onChange?() }
                guard failure == nil, let response = response as? HTTPURLResponse, response.statusCode == 200,
                      let data, data.count <= 1024 * 1024, let parsed = try? ResetForecast.parse(data, previous: self.forecast) else {
                    self.failures += 1
                    self.nextAttempt = Date().addingTimeInterval(min(900, pow(2, Double(min(self.failures - 1, 4))) * 60))
                    self.error = "重置动态更新失败，稍后重试"; return
                }
                self.forecast = parsed; self.error = nil; self.failures = 0
                self.nextAttempt = Date().addingTimeInterval(600)
                do {
                    try FileManager.default.createDirectory(at: self.cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try JSONEncoder().encode(Cache(parsingVersion: Self.parsingVersion, forecast: parsed)).write(to: self.cacheURL, options: .atomic)
                } catch { self.error = "重置动态已更新，但缓存写入失败" }
            }
        }
        task?.resume()
    }
    public func stop() { refreshing = false; task?.cancel(); task = nil }
}
