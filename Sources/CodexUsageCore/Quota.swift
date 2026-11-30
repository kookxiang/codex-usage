import Foundation

public enum QuotaSource: String, Codable { case appServer, session }
public enum TimestampConfidence: String, Codable { case observed, requestBounded, receivedOnly }
public struct QuotaSnapshot: Codable, Identifiable, Equatable {
    public var schemaVersion = 1
    public var accountId: String
    public var limitId: String
    public var window: String
    public var windowDuration: TimeInterval?
    public var remainingPercent: Double?
    public var resetsAt: Date?
    public var observedAt: Date?
    public var receivedAt: Date
    public var requestStartedAt: Date?
    public var source: QuotaSource
    public var confidence: TimestampConfidence
    public var complete: Bool
    public var restriction: String?
    public var restrictionProvided: Bool
    public var spendControlReached: Bool?
    public var ordinaryUsageAllowed: Bool?
    public var id: String { "\(accountId)|\(limitId)|\(window)" }
    public func isSameCycle(as other: QuotaSnapshot) -> Bool {
        guard id == other.id, let a = resetsAt, let b = other.resetsAt else { return false }
        if let x = windowDuration, let y = other.windowDuration, x != y { return false }
        // Session quota headers can round their reset epoch by a few seconds.
        return abs(a.timeIntervalSince(b)) <= 60
    }
    public var cycleStart: Date? { guard let end = resetsAt, let duration = windowDuration, duration > 0 else { return nil }; return end.addingTimeInterval(-duration) }
    public var effectiveDate: Date { observedAt ?? requestStartedAt ?? receivedAt }
    public init(accountId: String, limitId: String = "codex", window: String = "primary", windowDuration: TimeInterval? = nil, remainingPercent: Double? = nil, resetsAt: Date? = nil, observedAt: Date? = nil, receivedAt: Date = Date(), requestStartedAt: Date? = nil, source: QuotaSource = .session, confidence: TimestampConfidence = .observed, complete: Bool = true, restriction: String? = nil, restrictionProvided: Bool = false, spendControlReached: Bool? = nil, ordinaryUsageAllowed: Bool? = nil) {
        self.accountId = accountId; self.limitId = limitId; self.window = window; self.windowDuration = windowDuration; self.remainingPercent = remainingPercent; self.resetsAt = resetsAt; self.observedAt = observedAt; self.receivedAt = receivedAt; self.requestStartedAt = requestStartedAt; self.source = source; self.confidence = confidence; self.complete = complete; self.restriction = restriction; self.restrictionProvided = restrictionProvided; self.spendControlReached = spendControlReached; self.ordinaryUsageAllowed = ordinaryUsageAllowed
    }
    public var title: String {
        let label = windowDuration == 604800 ? "每周限额" : windowDuration == 18000 ? "5 小时限额" : windowDuration.map { "\(Int($0 / 60)) 分钟限额" } ?? "额度窗口"
        return limitId == "codex" ? label : "\(limitId) · \(label)"
    }
}

public struct QuotaAggregator {
    public private(set) var snapshots: [String: QuotaSnapshot] = [:]
    public init() {}
    @discardableResult public mutating func merge(_ patch: QuotaSnapshot) -> QuotaSnapshot? {
        if let p = patch.remainingPercent, !p.isFinite || !(0...100).contains(p) { return nil }
        if let d = patch.windowDuration, d <= 0 { return nil }
        guard var old = snapshots[patch.id] else { snapshots[patch.id] = patch; return patch }
        // A later receipt does not establish a later observation. Request start is a
        // conservative lower bound for explicit reads; notifications have no such bound.
        if patch.confidence == .receivedOnly {
            guard old.confidence == .receivedOnly, patch.receivedAt >= old.receivedAt else { return nil }
        } else if patch.effectiveDate < old.effectiveDate { return nil }
        if let prior = old.resetsAt, let next = patch.resetsAt, next.timeIntervalSince(prior) < -60 { return nil }
        let newCycle = patch.resetsAt != nil && !patch.isSameCycle(as: old)
        // Parallel sessions can repeat a cached older quota in a newer token event.
        // Only an explicit backend read may restore quota within an unchanged cycle.
        if patch.source == .session, !newCycle, let before = old.remainingPercent, let after = patch.remainingPercent, after > before { return nil }
        if newCycle {
            // Never carry percentage from a previous cycle into an incomplete new one.
            old.remainingPercent = nil; old.observedAt = nil
        }
        if let value = patch.remainingPercent { old.remainingPercent = value }
        if let value = patch.resetsAt { old.resetsAt = value }
        if let value = patch.windowDuration { old.windowDuration = value }
        // Only an explicit full backend read can clear a server restriction.
        if let restriction = patch.restriction { old.restriction = restriction }
        else if patch.source == .appServer && patch.restrictionProvided && patch.complete {
            if old.restriction == "spendControlReached" { if patch.spendControlReached == false { old.restriction = nil } }
            else if old.restriction == "ordinaryUsageUnavailable" { if patch.ordinaryUsageAllowed == true { old.restriction = nil } }
            else { old.restriction = nil }
        }
        if let spend = patch.spendControlReached { old.spendControlReached = spend }
        if let allowed = patch.ordinaryUsageAllowed { old.ordinaryUsageAllowed = allowed }
        if patch.remainingPercent != nil || newCycle {
            old.observedAt = patch.observedAt; old.receivedAt = patch.receivedAt
            old.requestStartedAt = patch.requestStartedAt; old.confidence = patch.confidence
            old.source = patch.source
        }
        old.complete = old.remainingPercent != nil && old.resetsAt != nil && old.windowDuration != nil
        old.restrictionProvided = patch.restrictionProvided
        snapshots[old.id] = old
        return old
    }
}

public enum QuotaPrediction: Equatable {
    case remaining(Double), overrun(Double)
    public static func estimate(_ quota: QuotaSnapshot, samples: [QuotaSnapshot], now: Date, until deadline: Date? = nil) -> Self? {
        guard let remaining = quota.remainingPercent, let start = quota.cycleStart,
              let duration = quota.windowDuration, let end = quota.resetsAt,
              now > start, quota.restriction == nil else { return nil }
        let target = deadline ?? end
        guard now < target, target <= end else { return nil }
        let elapsed = now.timeIntervalSince(start), used = 100 - remaining
        let points = samples.filter { $0.isSameCycle(as: quota) && $0.remainingPercent != nil }
        guard used >= 1, elapsed >= max(300, duration * 0.01), points.count >= 2,
              let first = points.map(\.effectiveDate).min(), let last = points.map(\.effectiveDate).max(), last.timeIntervalSince(first) >= 60 else { return nil }
        let projected = used * target.timeIntervalSince(start) / elapsed
        return projected > 100 ? .overrun(projected - 100) : .remaining(100 - projected)
    }
}

public struct ResetCredit: Codable, Identifiable, Equatable {
    public var id: String
    public var status: String
    public var expiresAt: Date?
    public var grantedAt: Date?
    public init(id: String, status: String, expiresAt: Date?, grantedAt: Date? = nil) { self.id = id; self.status = status; self.expiresAt = expiresAt; self.grantedAt = grantedAt }
}
public struct ResetCredits: Codable, Equatable {
    public var availableCount: Int
    public var credits: [ResetCredit]?
    public init(availableCount: Int, credits: [ResetCredit]?) { self.availableCount = availableCount; self.credits = credits }
    public func nextExpiry(after now: Date, before cycleEnd: Date) -> Date? {
        guard availableCount > 0 else { return nil }
        return credits?.lazy.filter { $0.status == "available" }.compactMap(\.expiresAt)
            .filter { now < $0 && $0 < cycleEnd }.min()
    }
    public func visible(expanded: Bool, now: Date) -> [ResetCredit] {
        let available = (credits ?? []).filter { $0.status == "available" }
            .sorted { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
        if expanded { return available }
        let expiringSoon = available.filter { $0.expiresAt.map { $0 <= now.addingTimeInterval(7 * 86400) } ?? false }
        return expiringSoon.isEmpty ? Array(available.prefix(1)) : expiringSoon
    }
}
