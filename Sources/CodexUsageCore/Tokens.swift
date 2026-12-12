import Foundation

public struct TokenCounts: Codable, Equatable {
    public var input: Int64 = 0
    public var cachedInput: Int64 = 0
    public var output: Int64 = 0
    public var reasoningOutput: Int64 = 0
    public var cacheWriteInput: Int64 = 0
    public var total: Int64 = 0
    public init(_ raw: [String: Any] = [:]) {
        func n(_ k: String) -> Int64 { max(0, (raw[k] as? NSNumber)?.int64Value ?? 0) }
        input = n("input_tokens"); cachedInput = n("cached_input_tokens"); output = n("output_tokens")
        reasoningOutput = n("reasoning_output_tokens"); cacheWriteInput = n("cache_write_input_tokens")
        total = raw["total_tokens"] == nil ? input + output : n("total_tokens")
    }
    public static func + (a: Self, b: Self) -> Self {
        var c = a; c.input += b.input; c.cachedInput += b.cachedInput; c.output += b.output; c.reasoningOutput += b.reasoningOutput; c.cacheWriteInput += b.cacheWriteInput; c.total += b.total; return c
    }
    public func subtracting(_ b: Self) -> Self {
        var c = self; c.input = max(0, input-b.input); c.cachedInput = max(0, cachedInput-b.cachedInput); c.output = max(0, output-b.output); c.reasoningOutput = max(0, reasoningOutput-b.reasoningOutput); c.cacheWriteInput = max(0, cacheWriteInput-b.cacheWriteInput); c.total = max(0, total-b.total); return c
    }
}
public struct TokenRecord: Codable, Identifiable {
    public var schemaVersion = 1
    public var id: String
    public var sessionId: String
    public var accountId: String
    public var date: Date
    public var model: String
    public var counts: TokenCounts
    public var source = "local-session"
    public var coverage = "local-device"
}
public struct SessionCursor: Codable {
    public var sessionId = ""
    public var accountId = "local-unattributed"
    public var model = "未知模型"
    public var previous: TokenCounts?
    public var previousTime: Date?
    public var inherited = false
    public init() {}
    public mutating func consume(_ row: [String: Any]) -> (records: [TokenRecord], quotas: [QuotaSnapshot]) {
        guard let payload = row["payload"] as? [String: Any], let type = row["type"] as? String else { return ([], []) }
        if type == "session_meta" {
            sessionId = payload["id"] as? String ?? payload["session_id"] as? String ?? sessionId
            if let id = payload["creator_account_id"] as? String { accountId = id }
            // Forked rollouts may contain inherited usage; do not bill it to the child.
            inherited = payload["forked_from_id"] != nil
            return ([], [])
        }
        if type == "turn_context" { model = payload["model"] as? String ?? "未知模型"; return ([], []) }
        guard type == "event_msg", payload["type"] as? String == "token_count", let date = MetadataParser.date(row["timestamp"]) else { return ([], []) }
        let quotas = MetadataParser.quotas(payload, account: accountId, source: .session, observed: date)
        guard let info = payload["info"] as? [String: Any], !sessionId.isEmpty else { return ([], quotas) }
        let total = (info["total_token_usage"] as? [String: Any]).map(TokenCounts.init)
        let last = (info["last_token_usage"] as? [String: Any]).map(TokenCounts.init)
        if let previousTime, date < previousTime { return ([], quotas) }
        var delta: TokenCounts
        if let total, let previous {
            if total == previous { return ([], quotas) }
            delta = total.total >= previous.total ? total.subtracting(previous) : (last ?? TokenCounts())
        } else { delta = last ?? TokenCounts() }
        let identityData = (try? JSONSerialization.data(withJSONObject: info, options: [.sortedKeys])) ?? Data()
        let key = MetadataParser.hash("\(sessionId)|\(row["timestamp"] ?? "")|\(String(decoding: identityData, as: UTF8.self))")
        var records: [TokenRecord] = []
        // A first cumulative value may include earlier days/models. Keep only the
        // identifiable last increment; do not invent a day/model for missing history.
        if delta.total > 0 {
            let known = last.map { delta.total > $0.total ? $0 : delta } ?? delta
            if delta.total > known.total {
                records.append(TokenRecord(id: key + ":unattributed", sessionId: sessionId, accountId: accountId, date: date, model: "未知模型", counts: delta.subtracting(known), coverage: "local-device-gap"))
            }
            records.append(TokenRecord(id: key, sessionId: sessionId, accountId: accountId, date: date, model: model, counts: known))
        }
        previous = total; previousTime = date
        return (records, quotas)
    }
}
public struct TokenDay: Identifiable {
    public var date: Date
    public var counts: TokenCounts
    public var models: [String: TokenCounts]
    public var id: Date { date }
}
public enum TokenStatistics {
    public static let dayCount = 180
    // Keep a few extra days for time zone changes and delayed maintenance.
    public static let retention: TimeInterval = TimeInterval(dayCount + 5) * 86400

    public static func days(records: [TokenRecord], now: Date = Date(), calendar: Calendar = .current) -> [TokenDay] {
        let today = calendar.startOfDay(for: now)
        let grouped = Dictionary(grouping: records) { calendar.startOfDay(for: $0.date) }
        return ((1 - dayCount)...0).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: offset, to: today) else { return nil }
            var counts = TokenCounts(), models: [String: TokenCounts] = [:]
            for record in grouped[date] ?? [] { counts = counts + record.counts; models[record.model] = (models[record.model] ?? TokenCounts()) + record.counts }
            return TokenDay(date: date, counts: counts, models: models)
        }
    }
}
