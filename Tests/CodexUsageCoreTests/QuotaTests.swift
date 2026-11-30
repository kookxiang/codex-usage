import XCTest
@testable import CodexUsageCore

final class QuotaTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func snapshot(_ remaining: Double?, observed: Double = 0, reset: Double = 1000, source: QuotaSource = .session, confidence: TimestampConfidence = .observed) -> QuotaSnapshot {
        QuotaSnapshot(accountId: "a", windowDuration: 18000, remainingPercent: remaining, resetsAt: now.addingTimeInterval(reset), observedAt: confidence == .observed ? now.addingTimeInterval(observed) : nil, receivedAt: now.addingTimeInterval(100), source: source, confidence: confidence)
    }
    func testLateSnapshotCannotOverwriteNewerOrCrossCycle() {
        var a = QuotaAggregator(); a.merge(snapshot(40))
        XCTAssertNil(a.merge(snapshot(60, observed: -1)))
        XCTAssertNil(a.merge(snapshot(30, observed: 1, reset: 900)))
        XCTAssertEqual(a.snapshots.values.first?.remainingPercent, 40)
        a.merge(snapshot(100, observed: 2, reset: 19000))
        XCTAssertEqual(a.snapshots.values.first?.remainingPercent, 100)
    }
    func testUnclockedNotificationCannotOverwriteObservedEvent() {
        var a = QuotaAggregator(); a.merge(snapshot(40))
        XCTAssertNil(a.merge(snapshot(80, source: .appServer, confidence: .receivedOnly)))
    }
    func testReadRequestLowerBoundRespectsConcurrentEvent() {
        var a = QuotaAggregator(); a.merge(snapshot(40))
        var read = snapshot(50, source: .appServer, confidence: .requestBounded)
        read.requestStartedAt = now.addingTimeInterval(-10)
        XCTAssertNil(a.merge(read))
        read.requestStartedAt = now.addingTimeInterval(1)
        XCTAssertNotNil(a.merge(read))
    }
    func testSparsePreservesMissingFieldsAndNewCycleDoesNotCarryPercent() {
        var a = QuotaAggregator(); a.merge(snapshot(40))
        var patch = snapshot(nil, observed: 2); patch.windowDuration = nil; patch.resetsAt = nil
        let merged = a.merge(patch)
        XCTAssertEqual(merged?.remainingPercent, 40); XCTAssertEqual(merged?.windowDuration, 18000)
        XCTAssertNil(a.merge(snapshot(nil, observed: 3, reset: 19000))?.remainingPercent)
    }
    func testRestrictionRequiresExplicitBackendRecovery() {
        var a = QuotaAggregator(); var q = snapshot(20); q.restriction = "weekly"; a.merge(q)
        XCTAssertEqual(a.merge(snapshot(100, observed: 1, reset: 19000))?.restriction, "weekly")
        var recovery = snapshot(100, observed: 2, reset: 19000, source: .appServer); recovery.restrictionProvided = true
        XCTAssertNil(a.merge(recovery)?.restriction)
    }
    func testUnavailableSpendMetadataDoesNotClearRestriction() {
        var a = QuotaAggregator(); var q = snapshot(30); q.restriction = "spendControlReached"; a.merge(q)
        var patch = snapshot(90, observed: 1, source: .appServer); patch.restrictionProvided = true
        XCTAssertEqual(a.merge(patch)?.restriction, "spendControlReached")
        patch.observedAt = now.addingTimeInterval(2); patch.spendControlReached = false
        XCTAssertNil(a.merge(patch)?.restriction)
    }
    func testSparseMetadataDoesNotAdvancePercentageClock() {
        var a = QuotaAggregator(); a.merge(snapshot(40))
        var patch = snapshot(nil, observed: 10); patch.resetsAt = nil; patch.complete = false
        a.merge(patch)
        XCTAssertEqual(a.snapshots.values.first?.observedAt, now)
        XCTAssertEqual(a.merge(snapshot(35, observed: 5))?.remainingPercent, 35)
    }
    func testResetEpochRoundingDoesNotSplitCycleOrBlockFreshRead() {
        var a = QuotaAggregator(); let q = snapshot(55, reset: 1001); a.merge(q)
        let fresh = snapshot(54, observed: 1, reset: 1000, source: .appServer)
        XCTAssertTrue(q.isSameCycle(as: fresh))
        XCTAssertEqual(a.merge(fresh)?.remainingPercent, 54)
        XCTAssertNil(a.merge(snapshot(55, observed: 2, reset: 1001)))
    }
    func testBucketsAccountsAndWindowsIndependent() {
        var a = QuotaAggregator(); let q = snapshot(40); a.merge(q)
        var b = q; b.accountId = "b"; a.merge(b)
        b = q; b.limitId = "other"; a.merge(b)
        b = q; b.window = "secondary"; a.merge(b)
        XCTAssertEqual(a.snapshots.count, 4)
    }
    func testPredictionAndInsufficientData() {
        var q = snapshot(58, reset: 16000); q.windowDuration = 18000
        var prior = q; prior.observedAt = now.addingTimeInterval(-120)
        guard case .overrun(let value) = QuotaPrediction.estimate(q, samples: [prior,q], now: now) else { return XCTFail("Expected overrun") }
        XCTAssertEqual(value, 278, accuracy: 0.01)
        XCTAssertNil(QuotaPrediction.estimate(q, samples: [q], now: now))
        q.remainingPercent = 99.9; XCTAssertNil(QuotaPrediction.estimate(q, samples: [prior,q], now: now))
    }
    func testInvalidPercentRejected() {
        var a = QuotaAggregator(); XCTAssertNil(a.merge(snapshot(-1))); XCTAssertNil(a.merge(snapshot(.nan)))
    }
    func testExpiryPredictionUsesCyclePaceAndSampleThresholds() {
        var quota = snapshot(60, reset: 14400)
        let history = [snapshot(65, observed: -300, reset: 14400), quota]
        let expiry = now.addingTimeInterval(3600)
        XCTAssertEqual(QuotaPrediction.estimate(quota, samples: history, now: now), .overrun(100))
        XCTAssertEqual(QuotaPrediction.estimate(quota, samples: history, now: now, until: expiry), .remaining(20))
        XCTAssertEqual(QuotaPrediction.estimate(quota, samples: history, now: now, until: now.addingTimeInterval(7200)), .overrun(20))
        XCTAssertNil(QuotaPrediction.estimate(quota, samples: [quota], now: now, until: expiry))
        quota.restriction = "weekly"
        XCTAssertNil(QuotaPrediction.estimate(quota, samples: history, now: now, until: expiry))
    }
    func testNextExpiryUsesNearestAvailableCardStrictlyInsideRemainingCycle() {
        let end = now.addingTimeInterval(3600)
        let first = now.addingTimeInterval(600)
        let second = now.addingTimeInterval(1200)
        let cards = [
            ResetCredit(id: "later", status: "available", expiresAt: second),
            ResetCredit(id: "expired", status: "available", expiresAt: now),
            ResetCredit(id: "unknown", status: "available", expiresAt: nil),
            ResetCredit(id: "used", status: "consumed", expiresAt: now.addingTimeInterval(60)),
            ResetCredit(id: "nearest", status: "available", expiresAt: first),
            ResetCredit(id: "at-reset", status: "available", expiresAt: end),
            ResetCredit(id: "next-cycle", status: "available", expiresAt: end.addingTimeInterval(60))
        ]
        let resets = ResetCredits(availableCount: 5, credits: cards)
        XCTAssertEqual(resets.nextExpiry(after: now, before: end), first)
        XCTAssertEqual(resets.nextExpiry(after: first, before: end), second)
        XCTAssertNil(resets.nextExpiry(after: second, before: end))
        XCTAssertNil(ResetCredits(availableCount: 0, credits: cards).nextExpiry(after: now, before: end))
        XCTAssertNil(ResetCredits(availableCount: 2, credits: nil).nextExpiry(after: now, before: end))
    }
    func testResetNullEmptyUnknownAndSevenDayRule() {
        XCTAssertNil(MetadataParser.resets(["rateLimitResetCredits": ["availableCount": 3, "credits": NSNull()]])?.credits)
        XCTAssertEqual(MetadataParser.resets(["rateLimitResetCredits": ["availableCount": 3, "credits": []]])?.credits?.count, 0)
        let resets = ResetCredits(availableCount: 4, credits: [ResetCredit(id: "soon", status: "available", expiresAt: now.addingTimeInterval(60)), ResetCredit(id: "later", status: "available", expiresAt: now.addingTimeInterval(8*86400)), ResetCredit(id: "unknown", status: "available", expiresAt: nil), ResetCredit(id: "used", status: "consumed", expiresAt: now)])
        XCTAssertEqual(resets.visible(expanded: false, now: now).map(\.id), ["soon"])
        XCTAssertEqual(resets.visible(expanded: true, now: now).map(\.id), ["soon", "later", "unknown"])
    }
    func testCollapsedResetsShowNearestWhenNoneExpireSoon() {
        let resets = ResetCredits(availableCount: 3, credits: [
            ResetCredit(id: "unknown", status: "available", expiresAt: nil),
            ResetCredit(id: "later", status: "available", expiresAt: now.addingTimeInterval(20 * 86400)),
            ResetCredit(id: "used", status: "consumed", expiresAt: now.addingTimeInterval(60)),
            ResetCredit(id: "nearest", status: "available", expiresAt: now.addingTimeInterval(8 * 86400))
        ])
        XCTAssertEqual(resets.visible(expanded: false, now: now).map(\.id), ["nearest"])
        XCTAssertEqual(resets.visible(expanded: true, now: now).map(\.id), ["nearest", "later", "unknown"])
    }
    func testCollapsedResetsKeepAllExpiringSoon() {
        let resets = ResetCredits(availableCount: 3, credits: [
            ResetCredit(id: "later", status: "available", expiresAt: now.addingTimeInterval(8 * 86400)),
            ResetCredit(id: "boundary", status: "available", expiresAt: now.addingTimeInterval(7 * 86400)),
            ResetCredit(id: "soon", status: "available", expiresAt: now.addingTimeInterval(60))
        ])
        XCTAssertEqual(resets.visible(expanded: false, now: now).map(\.id), ["soon", "boundary"])
        XCTAssertTrue(ResetCredits(availableCount: 0, credits: []).visible(expanded: false, now: now).isEmpty)
        XCTAssertTrue(ResetCredits(availableCount: 2, credits: nil).visible(expanded: false, now: now).isEmpty)
        let unknown = ResetCredit(id: "unknown", status: "available", expiresAt: nil)
        XCTAssertEqual(ResetCredits(availableCount: 1, credits: [unknown]).visible(expanded: false, now: now), [unknown])
    }
}
