import Foundation
import CryptoKit

public enum MetadataParser {
    public static func date(_ value: Any?) -> Date? {
        if let n = value as? NSNumber { return Date(timeIntervalSince1970: n.doubleValue) }
        guard let s = value as? String else { return nil }
        return fractional.date(from: s) ?? iso.date(from: s)
    }
    private static let fractional: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()
    private static let iso = ISO8601DateFormatter()
    public static func hash(_ value: String) -> String { SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined() }
    public static func quotas(_ payload: [String: Any], account: String, source: QuotaSource, observed: Date? = nil, received: Date = Date(), requestStart: Date? = nil, full: Bool = false) -> [QuotaSnapshot] {
        var buckets: [String: [String: Any]] = [:]
        if let many = payload["rateLimitsByLimitId"] as? [String: [String: Any]] { buckets = many }
        if let single = (payload["rateLimits"] ?? payload["rate_limits"]) as? [String: Any] {
            let id = single["limitId"] as? String ?? single["limit_id"] as? String ?? "codex"
            if buckets[id] == nil { buckets[id] = single }
        }
        return buckets.flatMap { id, bucket in
            ["primary", "secondary"].compactMap { window -> QuotaSnapshot? in
                guard let raw = bucket[window] as? [String: Any] else { return nil }
                let used = (raw["usedPercent"] ?? raw["used_percent"]) as? Double
                let mins = (raw["windowDurationMins"] ?? raw["window_minutes"]) as? Double
                let restrictionKey = source == .session ? "rate_limit_reached_type" : "rateLimitReachedType"
                let spend = (bucket["spendControlReached"] ?? bucket["spend_control_reached"]) as? Bool
                return QuotaSnapshot(accountId: account, limitId: id, window: window, windowDuration: mins.map { $0 * 60 }, remainingPercent: used.map { 100 - $0 }, resetsAt: date(raw["resetsAt"] ?? raw["resets_at"]), observedAt: observed, receivedAt: received, requestStartedAt: requestStart, source: source, confidence: observed != nil ? .observed : requestStart != nil ? .requestBounded : .receivedOnly, complete: full || (used != nil && mins != nil), restriction: spend == true ? "spendControlReached" : bucket[restrictionKey] as? String, restrictionProvided: full && bucket.keys.contains(restrictionKey), spendControlReached: spend, ordinaryUsageAllowed: payload["ordinaryUsageAllowed"] as? Bool)
            }
        }
    }
    public static func resets(_ payload: [String: Any]) -> ResetCredits? {
        guard let raw = payload["rateLimitResetCredits"] as? [String: Any], let count = raw["availableCount"] as? Int else { return nil }
        let credits = (raw["credits"] as? [[String: Any]])?.compactMap { row -> ResetCredit? in
            guard let id = row["id"] as? String, let status = row["status"] as? String else { return nil }
            return ResetCredit(id: id, status: status, expiresAt: date(row["expiresAt"]), grantedAt: date(row["grantedAt"]))
        }
        return ResetCredits(availableCount: count, credits: credits)
    }
}
