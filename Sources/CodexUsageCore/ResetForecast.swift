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
    public var quote: String
    public var url: URL?
    public var status: String { announced ? "已宣布 · 等待落地" : "有相关暗示 · 尚未确认" }
}

public struct ResetChance: Codable, Equatable {
    public var h24: Int
    public var h48: Int
    public var tier: Int { h24 >= 60 ? 2 : h24 >= 30 ? 1 : 0 }
}

public struct ResetForecast: Codable {
    public static let sourceURL = URL(string: "https://codex-reset.com/api/forecast")!
    public var updatedAt: Date
    public var checkedAt: Date
    public var directChance: ResetChance?
    public var combinedChance: ResetChance?
    public var signals: [ResetSignal]
    public func isFresh(at now: Date) -> Bool { now.timeIntervalSince(updatedAt) <= 1800 && updatedAt <= now.addingTimeInterval(300) }
    public func activeSignals(at now: Date) -> [ResetSignal] {
        guard isFresh(at: now) else { return [] }
        return signals.filter { $0.expiresAt > now && $0.postedAt <= now.addingTimeInterval(300) }
    }
    public func linkedSignals(at now: Date) -> [ResetSignal] { activeSignals(at: now).filter { $0.url != nil } }
    public static func parse(_ data: Data, at now: Date = Date()) throws -> ResetForecast {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let updated = date(root["updated_at"]), updated <= now.addingTimeInterval(300),
              root["probabilities"] is [String: Any] else { throw URLError(.cannotParseResponse) }
        let outlook = root["reset_outlook"] as? [String: Any] ?? [:]
        var signals: [String: ResetSignal] = [:]
        // An explicit null in the combined outlook withdraws the legacy signal.
        // Fall back only when the nested field is absent, never when it is null.
        let candidates: [(Any?, Bool)] = [
            (outlook.keys.contains("tease_signal") ? outlook["tease_signal"] : root["tease_signal"], false),
            (outlook.keys.contains("display_signal") ? outlook["display_signal"] : root["official_signal"] ?? root["display_signal"], true)
        ]
        for (value, announced) in candidates {
            guard let row = value as? [String: Any],
                  let signal = signal(row, announced: announced, now: now) else { continue }
            let landed: Date?
            switch signal.kind {
            case .direct: landed = date(root["last_reset_at"])
            case .banked:
                let last = outlook["last_opportunity"] as? [String: Any] ?? [:]
                landed = (last["types"] as? [String])?.contains("banked") == true ? date(last["at"]) : nil
            case .unknown: landed = nil
            }
            if let landed, landed >= signal.postedAt { signals.removeValue(forKey: signal.id); continue }
            if let previous = signals[signal.id], previous.announced && !signal.announced { continue }
            signals[signal.id] = signal
        }
        let direct = root["probabilities"] as? [String: Any] ?? [:]
        let combined = outlook["probabilities"] as? [String: Any] ?? [:]
        // Legacy rounded_* includes a banked tease floor. Only raw model values
        // are attributable to direct global resets. Combined odds stay separate.
        return ResetForecast(updatedAt: updated, checkedAt: now,
            directChance: chance(direct, keys: ("raw_24h", "raw_48h"), scale: 100),
            combinedChance: outlook["scope"] as? String == "global_or_new_banked" ? chance(combined, keys: ("rounded_24h", "rounded_48h"), scale: 1) : nil,
            signals: signals.values.sorted { $0.postedAt > $1.postedAt })
    }
    private static func chance(_ row: [String: Any], keys: (String, String), scale: Double) -> ResetChance? {
        func number(_ key: String) -> Double? {
            guard let value = row[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
            let n = value.doubleValue * scale
            return n.isFinite && (0...100).contains(n) ? n : nil
        }
        guard let a = number(keys.0), let b = number(keys.1), a <= b else { return nil }
        return ResetChance(h24: Int(a.rounded()), h48: Int(b.rounded()))
    }
    private static func signal(_ row: [String: Any], announced: Bool, now: Date) -> ResetSignal? {
        let post = row["post"] as? [String: Any] ?? row
        guard let posted = date(post["at"]), posted <= now.addingTimeInterval(300),
              now.timeIntervalSince(posted) < 7 * 86400,
              let id = (post["id"] ?? post["tweet_id"]) as? String,
              let quote = (post["quote"] ?? post["text"] ?? post["summary"]) as? String, !quote.isEmpty else { return nil }
        let window = row["window"] as? [String: Any] ?? [:]
        let expires = date(row["expires_at"]) ?? date(window["end_at"]) ?? posted.addingTimeInterval(60 * 3600)
        guard expires > now else { return nil }
        let type = row["reset_type"] as? String ?? row["reset_kind"] as? String
        let kind: ResetEventKind
        switch type { case "banked": kind = .banked; case "hard", "global", "direct", "reset": kind = .direct; default: kind = .unknown }
        let url = (post["url"] as? String).flatMap(URL.init(string:)).flatMap { url -> URL? in
            guard url.scheme == "https", ["x.com", "twitter.com", "codex-reset.com"].contains(url.host?.lowercased() ?? "") else { return nil }; return url
        }
        return ResetSignal(id: id, kind: kind, announced: announced, postedAt: posted, expiresAt: expires, quote: quote, url: url)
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
    private static let parsingVersion = 2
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
           cached.parsingVersion == Self.parsingVersion {
            forecast = cached.forecast; nextAttempt = cached.forecast.checkedAt.addingTimeInterval(600)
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
                      let data, data.count <= 1024 * 1024, let parsed = try? ResetForecast.parse(data) else {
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
