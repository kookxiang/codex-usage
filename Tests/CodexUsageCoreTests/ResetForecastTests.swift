import XCTest
@testable import CodexUsageCore
@testable import CodexUsage

final class ResetForecastTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_794_480_000)
    private func stamp(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }
    private func signal(_ type: String? = nil, id: String = "post") -> [String: Any] {
        var row: [String: Any] = ["post": ["id": id, "at": stamp(now.addingTimeInterval(-3600)),
            "quote": "A possible reset", "url": "https://x.com/thsottiaux/status/123"],
            "expires_at": stamp(now.addingTimeInterval(3600))]
        row["reset_type"] = type
        return row
    }
    private func root() -> [String: Any] {
        ["updated_at": stamp(now), "probabilities": ["raw_24h": 0.18, "raw_48h": 0.33, "rounded_24h": 52, "rounded_48h": 77],
         "tease_signal": signal(),
         "reset_outlook": ["scope": "global_or_new_banked", "probabilities": ["rounded_24h": 52, "rounded_48h": 77], "tease_signal": signal("banked")]]
    }
    private func parse(_ root: [String: Any]) throws -> ResetForecast {
        try ResetForecast.parse(JSONSerialization.data(withJSONObject: root), at: now)
    }
    func testAccountResetUsesEarlyCycleBoundaryWithoutChangingPublicForecast() throws {
        let start = now.addingTimeInterval(-50)
        var row = signal("global")
        row["score"] = ["value": 83]
        row["window"] = ["target_kind": "deadline", "target_at": stamp(now.addingTimeInterval(-105))]
        var json = root()
        json["official_signal"] = row
        json["reset_outlook"] = ["display_signal": row]
        let feed = try parse(json)
        let current = QuotaSnapshot(accountId: "a", windowDuration: 604800, remainingPercent: 98,
                                    resetsAt: start.addingTimeInterval(604800), observedAt: now)
        var previous = QuotaSnapshot(accountId: "a", windowDuration: 604800, remainingPercent: 13,
                                     resetsAt: now.addingTimeInterval(400000), observedAt: start.addingTimeInterval(-16))
        func resolved() -> ResetForecast {
            feed.matchingAccountReset(quota: current, history: [previous, current], now: now)
        }
        let local = resolved()
        let card = try XCTUnwrap(local.cardSignals(at: now).first)
        XCTAssertEqual(card.accountResetAt, start)
        XCTAssertEqual(card.status, "本账户已重置")
        XCTAssertEqual(UsageFormat.resetTime(card, now: now), "新周期始于 " + UsageFormat.localDate(start))
        XCTAssertTrue(local.notificationSignals(at: now).isEmpty)
        XCTAssertEqual(feed.notificationSignals(at: now).count, 1)
        XCTAssertNil(feed.signals.first?.accountResetAt)

        previous.accountId = "b"
        XCTAssertNil(resolved().signals.first?.accountResetAt)
        previous.accountId = "a"
        previous.window = "secondary"
        XCTAssertNil(resolved().signals.first?.accountResetAt)
        previous.window = "primary"
        previous.resetsAt = start.addingTimeInterval(5)
        XCTAssertNil(resolved().signals.first?.accountResetAt)
    }

    func testEarlyCycleDoesNotConfirmCardIssuanceOrLaterAnnouncements() throws {
        let start = now.addingTimeInterval(-100)
        let current = QuotaSnapshot(accountId: "a", windowDuration: 604800, remainingPercent: 100,
                                    resetsAt: start.addingTimeInterval(604800), observedAt: now)
        let previous = QuotaSnapshot(accountId: "a", windowDuration: 604800, remainingPercent: 0,
                                     resetsAt: now.addingTimeInterval(400000), observedAt: start.addingTimeInterval(-100))
        var row = signal("global")
        row["score"] = ["value": 90]
        row["window"] = ["target_kind": "deadline", "target_at": stamp(now.addingTimeInterval(600))]
        func resolved(_ value: [String: Any]) throws -> ResetForecast {
            var json = root()
            json["reset_outlook"] = ["display_signal": value]
            return try parse(json).matchingAccountReset(quota: current, history: [previous], now: now)
        }
        let local = try resolved(row)
        XCTAssertEqual(local.signals.first?.accountResetAt, start)
        XCTAssertNil(local.nextDirectReset(after: now, before: now.addingTimeInterval(7200)))
        row["window"] = ["target_kind": "deadline", "target_at": stamp(start.addingTimeInterval(1800))]
        XCTAssertEqual(try resolved(row).signals.first?.accountResetAt, start)
        row["window"] = ["target_kind": "deadline", "target_at": stamp(start.addingTimeInterval(1801))]
        XCTAssertNil(try resolved(row).signals.first?.accountResetAt)
        row["window"] = ["target_kind": "scheduled", "target_at": stamp(start.addingTimeInterval(61))]
        XCTAssertNil(try resolved(row).signals.first?.accountResetAt)
        row["window"] = nil
        row["reset_type"] = "banked"
        XCTAssertNil(try resolved(row).signals.first?.accountResetAt)
        row["reset_type"] = "global"
        row["post"] = ["id": "later", "at": stamp(now), "quote": "Another reset"]
        XCTAssertNil(try resolved(row).signals.first?.accountResetAt)
    }

    func testEarlierAccountResetKeepsNextDeadlineInCardAndCountdown() throws {
        let start = now.addingTimeInterval(-6 * 3600)
        let target = now.addingTimeInterval(11 * 3600)
        let end = start.addingTimeInterval(604800)
        let previous = QuotaSnapshot(accountId: "a", windowDuration: 604800, remainingPercent: 20,
                                     resetsAt: start.addingTimeInterval(5 * 86400), observedAt: start.addingTimeInterval(-180))
        let current = QuotaSnapshot(accountId: "a", windowDuration: 604800, remainingPercent: 94,
                                    resetsAt: end, observedAt: now)
        let row: [String: Any] = [
            "tweet_id": "next", "at": stamp(now.addingTimeInterval(-14 * 3600)), "summary": "Second reset",
            "url": "https://x.com/thsottiaux/status/123", "reset_type": "global", "score": ["value": 93],
            "window": ["target_kind": "deadline", "target_at": stamp(target), "end_at": stamp(target)]
        ]
        let json: [String: Any] = ["updated_at": stamp(now), "official_signal": row,
                                   "reset_outlook": ["display_signal": row]]
        let forecast = try parse(json).matchingAccountReset(quota: current, history: [previous, current], now: now)
        let card = try XCTUnwrap(forecast.cardSignals(at: now).first)
        XCTAssertEqual(card.status, "预告待确认")
        XCTAssertEqual(UsageFormat.resetTime(card, now: now), "预计 " + UsageFormat.localDate(target) + " 前")
        XCTAssertEqual(forecast.notificationSignals(at: now).map(\.id), ["next"])
        let deadlines = QuotaDeadlines(end: end, resets: nil, forecast: forecast, now: now, selection: nil)
        XCTAssertEqual(deadlines.current?.date, target)
        XCTAssertEqual(deadlines.current?.label(now: now, clock: false), "11 小时内预计重置")
        XCTAssertEqual(deadlines.next?.kind, .cycle)
    }

    func testDeadlineRotationStartsWithEarliestAndSkipsExpiredEvents() throws {
        let end = now.addingTimeInterval(7200)
        let expiry = now.addingTimeInterval(1500)
        let target = now.addingTimeInterval(599)
        let resets = ResetCredits(availableCount: 1, credits: [
            ResetCredit(id: "card", status: "available", expiresAt: expiry)
        ])
        var row = signal("global")
        row["window"] = ["target_kind": "deadline", "target_at": stamp(target)]
        row["score"] = ["value": 93]
        var json = root()
        json["official_signal"] = row
        json["reset_outlook"] = ["display_signal": row]
        let forecast = try parse(json)
        func deadlines(_ selection: QuotaDeadline?, at date: Date) -> QuotaDeadlines {
            QuotaDeadlines(end: end, resets: resets, forecast: forecast, now: date, selection: selection)
        }

        let first = deadlines(nil, at: now)
        XCTAssertEqual(first.current?.date, target)
        XCTAssertEqual(first.current?.label(now: now, clock: true),
                       UsageFormat.weekdayTime(UsageFormat.deadlineMinute(target)) + " 前预计重置")
        let second = deadlines(first.next, at: now)
        XCTAssertEqual(second.current?.kind, .credit)
        XCTAssertEqual(second.current?.date, expiry)
        let third = deadlines(second.next, at: now)
        XCTAssertEqual(third.current?.kind, .cycle)
        XCTAssertEqual(third.next, first.current)

        XCTAssertEqual(deadlines(first.current, at: target).current?.kind, .credit)
        let last = deadlines(second.current, at: expiry)
        XCTAssertEqual(last.current?.kind, .cycle)
        XCTAssertNil(last.next)
    }

    func testDeadlineLabelsPutTimeBeforeTheEvent() {
        let date = now.addingTimeInterval(18 * 3600 + 23 * 60)
        let clock = UsageFormat.weekdayTime(date)
        let credit = QuotaDeadline(kind: .credit, date: date)
        XCTAssertEqual(credit.label(now: now, clock: false), "18 小时后重置卡到期")
        XCTAssertEqual(credit.label(now: date.addingTimeInterval(-900), clock: false), "15 分钟后重置卡到期")
        XCTAssertEqual(credit.label(now: now, clock: true), clock + " 重置卡到期")
        XCTAssertEqual(UsageFormat.countdown(date, now: now), "还剩 18 小时 23 分")

        let cycle = QuotaDeadline(kind: .cycle, date: date)
        XCTAssertEqual(cycle.label(now: now, clock: false), "18 小时 23 分后重置")
        XCTAssertEqual(cycle.label(now: now, clock: true), clock + " 重置")
        let hint = QuotaDeadline(kind: .forecast(announced: false, by: false), date: date)
        XCTAssertEqual(hint.label(now: now, clock: false), "18 小时 23 分后可能重置")
        XCTAssertEqual(hint.label(now: now, clock: true), clock + " 可能重置")
        let deadline = QuotaDeadline(kind: .forecast(announced: true, by: true), date: date)
        XCTAssertEqual(deadline.label(now: now, clock: false), "18 小时 23 分内预计重置")
    }

    func testNoDeadlineOrOnlyCycleWhenNoEligibleAlternatives() {
        let end = now.addingTimeInterval(3600)
        let resets = ResetCredits(availableCount: 1, credits: [
            ResetCredit(id: "card", status: "available", expiresAt: end)
        ])
        let unknown = QuotaDeadlines(end: nil, resets: resets, forecast: nil, now: now, selection: nil)
        XCTAssertNil(unknown.current)
        XCTAssertNil(unknown.next)
        let only = QuotaDeadlines(end: end, resets: resets, forecast: nil, now: now, selection: nil)
        XCTAssertEqual(only.current?.date, end)
        XCTAssertNil(only.next)
        XCTAssertEqual(only.current?.label(now: end, clock: false), "已到期，等待同步")
    }

    func testBankedHintNeverBecomesDirectResetOrStandaloneBankedProbability() throws {
        let forecast = try parse(root())
        XCTAssertEqual(forecast.signals.first?.kind.title, "发放重置卡")
        XCTAssertNil(forecast.signals.first?.score)
        XCTAssertEqual(forecast.signals.count, 1)
        XCTAssertEqual(forecast.signals.first?.kind, .banked)
        XCTAssertFalse(try XCTUnwrap(forecast.signals.first).announced)
    }
    func testDirectAndBankedSignalsCanCoexist() throws {
        var json = root()
        json["official_signal"] = signal("hard", id: "direct")
        let forecast = try parse(json)
        XCTAssertEqual(Set(forecast.signals.map(\.kind)), [.direct, .banked])
        XCTAssertEqual(forecast.signals.first(where: { $0.kind == .direct })?.announced, true)
    }
    func testUntypedMessageStaysUnknownEvenWhenScopeIsGlobal() throws {
        var json = root(); json["reset_outlook"] = nil
        var row = signal(); row["scope"] = "global"
        json["tease_signal"] = row
        XCTAssertEqual(try parse(json).signals.first?.kind, .unknown)
    }
    func testExpiredSignalsAndStalePredictionsAreWithdrawn() throws {
        let forecast = try parse(root())
        XCTAssertTrue(forecast.isFresh(at: now))
        XCTAssertFalse(forecast.isFresh(at: now.addingTimeInterval(1801)))
        XCTAssertTrue(forecast.activeSignals(at: now.addingTimeInterval(1801)).isEmpty)
        var json = root()
        var row = signal("banked"); row["expires_at"] = stamp(now)
        json["tease_signal"] = nil
        json["reset_outlook"] = ["tease_signal": row]
        XCTAssertTrue(try parse(json).signals.isEmpty)
    }
    func testLandedEventRemovesHintWithoutMixingEventKinds() throws {
        var json = root()
        json["last_reset_at"] = stamp(now)
        XCTAssertEqual(try parse(json).signals.first?.kind, .banked)
        var outlook = json["reset_outlook"] as! [String: Any]
        outlook["last_opportunity"] = ["at": stamp(now), "types": ["banked"]]
        json["reset_outlook"] = outlook
        XCTAssertTrue(try parse(json).signals.isEmpty)
    }
    func testWithdrawnBankedHintDoesNotFallBackToLegacyUntypedPost() throws {
        // Captured response shape after the Nov 13 banked grant: legacy hint
        // remains, but the combined outlook explicitly withdraws both signals.
        var json = root()
        json["reset_outlook"] = [
            "scope": "global_or_new_banked", "tease_signal": NSNull(), "display_signal": NSNull(),
            "last_opportunity": ["at": stamp(now), "types": ["banked"]]
        ]
        XCTAssertTrue(try parse(json).cardSignals(at: now).isEmpty)
    }
    func testExplicitNullWithdrawsSignalsEvenWithoutLandingMetadata() throws {
        var json = root(); json["official_signal"] = signal("hard", id: "announced")
        json["reset_outlook"] = ["tease_signal": NSNull(), "display_signal": NSNull()]
        XCTAssertTrue(try parse(json).signals.isEmpty)
    }
    func testMissingNestedSignalFieldsKeepLegacyFallback() throws {
        var json = root(); json["tease_signal"] = signal("banked")
        json["official_signal"] = signal("hard", id: "announced")
        json["reset_outlook"] = ["scope": "global_or_new_banked"]
        let signals = try parse(json).signals
        XCTAssertEqual(Set(signals.map(\.kind)), [.direct, .banked])
        XCTAssertEqual(signals.count, 2)
    }
    func testOldParsedCacheIsNotReusedAfterWithdrawalFix() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let legacy = try parse(root())
        try JSONEncoder().encode(legacy).write(to: directory.appendingPathComponent("reset-forecast.json"))
        let service = ResetForecastService(directory: directory, queue: DispatchQueue(label: "legacy-reset-cache"))
        XCTAssertNil(service.forecast) // fetch again instead of showing old, already-parsed signals
    }
    func testInvalidScoresAreOmitted() throws {
        for value: Any in [true, -1, 101, "93"] {
            var row = signal("global")
            row["score"] = ["value": value]
            var json = root()
            json["reset_outlook"] = ["display_signal": row]
            let message = try XCTUnwrap(parse(json).signals.first)
            XCTAssertNil(message.score)
            XCTAssertNil(message.targetAt)
        }
    }
    func testUnsafeLinksAndInvalidResponses() throws {
        var json = root()
        var row = signal("hard")
        var post = row["post"] as! [String: Any]; post["url"] = "javascript:alert(1)"; row["post"] = post
        json["reset_outlook"] = nil; json["tease_signal"] = row
        XCTAssertNil(try parse(json).signals.first?.url)
        XCTAssertThrowsError(try ResetForecast.parse(Data("{}".utf8)))
        json["updated_at"] = stamp(now.addingTimeInterval(301))
        XCTAssertThrowsError(try parse(json))
    }
    func testPreviousLandingRecordedAfterNextAnnouncementKeepsNewCard() throws {
        let end = now.addingTimeInterval(86400)
        var row = signal("global", id: "next")
        row["window"] = ["target_kind": "deadline", "target_at": stamp(end.addingTimeInterval(-1))]
        row["score"] = ["value": 93]
        var json = root()
        json["official_signal"] = row
        json["last_reset_at"] = stamp(now)
        var landing: [String: Any] = ["at": stamp(now), "types": ["global"], "member_ids": ["previous"]]
        json["reset_outlook"] = ["display_signal": row, "last_opportunity": landing]
        let forecast = try parse(json)
        let card = try XCTUnwrap(forecast.cardSignals(at: now).first)
        XCTAssertEqual(card.id, "next")
        XCTAssertEqual(UsageFormat.resetTime(card, now: now), "预计 " + UsageFormat.localDate(end) + " 前")
        XCTAssertEqual(UsageFormat.resetTime(card, now: now, relative: true), "预计 23 小时 59 分内")
        XCTAssertEqual(forecast.notificationSignals(at: now).map(\.id), ["next"])
        XCTAssertEqual(forecast.nextDirectReset(after: now, before: end), end.addingTimeInterval(-1))
        landing["member_ids"] = ["next"]
        json["reset_outlook"] = ["display_signal": row, "last_opportunity": landing]
        let completed = try parse(json)
        XCTAssertTrue(completed.cardSignals(at: now).isEmpty)
        XCTAssertTrue(completed.notificationSignals(at: now).isEmpty)
    }
    func testAnnouncedTimeAndScoreBelongToTheirSignal() throws {
        let target = now.addingTimeInterval(2400)
        let end = target.addingTimeInterval(3600)
        var row: [String: Any] = ["tweet_id": "direct", "at": stamp(now),
            "summary": "Global reset around 4pm PST", "url": "https://x.com/thsottiaux/status/123",
            "window": ["target_at": stamp(target), "end_at": stamp(end)],
            "score": ["value": 93], "reset_type": "global"]
        var banked = signal("banked")
        banked["score"] = ["value": 65]
        banked["window"] = ["target_at": stamp(now.addingTimeInterval(60))]
        var json = root()
        json["reset_outlook"] = ["tease_signal": banked, "display_signal": row]
        let forecast = try parse(json)
        let direct = try XCTUnwrap(forecast.signals.first { $0.kind == .direct })
        XCTAssertEqual(direct.targetAt, target)
        XCTAssertEqual(direct.expiresAt, end)
        XCTAssertEqual(direct.score, 93)
        let hint = try XCTUnwrap(forecast.signals.first { $0.kind == .banked })
        XCTAssertEqual(hint.score, 65)
        XCTAssertEqual(UsageFormat.resetTime(hint, now: now), "可能在 " + UsageFormat.localDate(now.addingTimeInterval(60)))
        XCTAssertEqual(UsageFormat.resetTime(hint, now: now, relative: true), "可能在 1 分钟后")
        XCTAssertEqual(forecast.nextDirectReset(after: now, before: end), target)
        XCTAssertNil(forecast.nextDirectReset(after: now, before: target))
        XCTAssertNil(forecast.nextDirectReset(after: now.addingTimeInterval(1801), before: end))
        row["window"] = ["target_at": stamp(now), "end_at": stamp(end)]
        json["reset_outlook"] = ["display_signal": row]
        XCTAssertNil(try parse(json).nextDirectReset(after: now, before: end))
        row["window"] = ["end_at": stamp(end)]
        json["reset_outlook"] = ["display_signal": row]
        XCTAssertNil(try parse(json).nextDirectReset(after: now, before: end))
    }
    func testDelayedAnnouncementKeepsItsTargetUntilRescheduledWithdrawnOrLanded() throws {
        let target = now.addingTimeInterval(600)
        let later = target.addingTimeInterval(7200)
        var row = signal("global")
        row["expires_at"] = nil
        row["score"] = ["value": 93]
        row["window"] = ["target_at": stamp(target), "end_at": stamp(target.addingTimeInterval(3600))]
        var json = root()
        json["reset_outlook"] = ["display_signal": row]
        let initial = try parse(json)
        let first = try XCTUnwrap(initial.cardSignals(at: now).first)
        XCTAssertEqual(first.kind.title, "直接重置")
        XCTAssertEqual(UsageFormat.resetTime(first, now: now), "预计 " + UsageFormat.localDate(target))
        XCTAssertEqual(UsageFormat.resetTime(first, now: now, relative: true), "预计 10 分钟后")
        XCTAssertEqual(UsageFormat.resetTime(first, now: target), "原定于 " + UsageFormat.localDate(target))
        XCTAssertEqual(UsageFormat.resetTime(first, now: target, relative: true), "原定于 " + UsageFormat.localDate(target))

        // The service reloads its last parsed forecast from disk after a restart.
        let cached = try JSONDecoder().decode(ResetForecast.self, from: JSONEncoder().encode(initial))
        json["updated_at"] = stamp(later)
        func refresh(previous: ResetForecast = cached) throws -> ResetForecast {
            try ResetForecast.parse(JSONSerialization.data(withJSONObject: json), at: later, previous: previous)
        }
        XCTAssertEqual(try refresh().cardSignals(at: later).first?.targetAt, target)
        row["window"] = NSNull()
        json["reset_outlook"] = ["display_signal": row]
        let delayed = try refresh()
        let card = try XCTUnwrap(delayed.cardSignals(at: later).first)
        XCTAssertEqual(card.id, first.id)
        XCTAssertEqual(UsageFormat.resetTime(card, now: later), "原定于 " + UsageFormat.localDate(target))
        XCTAssertNil(delayed.nextDirectReset(after: later, before: later.addingTimeInterval(86400)))
        XCTAssertTrue(delayed.cardSignals(at: later.addingTimeInterval(1801)).isEmpty)

        let revised = later.addingTimeInterval(1800)
        row["window"] = ["target_at": stamp(revised)]
        json["reset_outlook"] = ["display_signal": row]
        XCTAssertEqual(try refresh(previous: delayed).cardSignals(at: later).first?.targetAt, revised)
        var other = signal("global", id: "new-post")
        other["expires_at"] = nil
        other["score"] = ["value": 90]
        json["reset_outlook"] = ["display_signal": other]
        let newCard = try XCTUnwrap(refresh().cardSignals(at: later).first)
        XCTAssertNil(UsageFormat.resetTime(newCard, now: later))
        json["reset_outlook"] = ["display_signal": NSNull()]
        XCTAssertTrue(try refresh().cardSignals(at: later).isEmpty)
        json["reset_outlook"] = ["display_signal": row]
        json["last_reset_at"] = stamp(later)
        XCTAssertTrue(try refresh().cardSignals(at: later).isEmpty)
    }

    func testMessageModuleRequiresFreshSignalWithOriginalLink() throws {
        var row = signal("direct")
        row["score"] = ["value": 81]
        var json = root()
        json["reset_outlook"] = ["display_signal": row]
        let forecast = try parse(json)
        XCTAssertEqual(forecast.cardSignals(at: now).map(\.kind), [.direct])
        XCTAssertTrue(forecast.cardSignals(at: now.addingTimeInterval(1801)).isEmpty)
        json["tease_signal"] = nil; json["reset_outlook"] = nil
        XCTAssertTrue(try parse(json).cardSignals(at: now).isEmpty)
        var post = row["post"] as! [String: Any]; post["url"] = nil; row["post"] = post
        json["tease_signal"] = row
        XCTAssertEqual(try parse(json).signals.count, 1)
        XCTAssertTrue(try parse(json).cardSignals(at: now).isEmpty)
    }
    func testScoreThresholdsForCardsChartsAndNotifications() throws {
        let target = now.addingTimeInterval(600)
        for kind in ["direct", "banked", "unknown"] {
            for score: Double? in [nil, 60, 60.1, 80, 80.1, 93] {
                var row = signal(kind)
                row["score"] = score.map { ["value": $0] }
                row["window"] = ["target_at": stamp(target)]
                var json = root()
                json["reset_outlook"] = ["tease_signal": row]
                let forecast = try parse(json)
                let card = (score ?? 0) > 60
                XCTAssertEqual(!forecast.cardSignals(at: now).isEmpty, card)
                XCTAssertEqual(!forecast.notificationSignals(at: now).isEmpty, (score ?? 0) > 80)
                XCTAssertEqual(forecast.nextDirectReset(after: now, before: now.addingTimeInterval(900)),
                               card && kind == "direct" ? target : nil)
            }
        }
    }
    func testUntypedAnnouncementOfBankedHintKeepsBankedCardAndNotification() throws {
        var json = root()
        var hint = signal("banked")
        hint["score"] = ["value": 85]
        let announcement = signal()
        json["official_signal"] = announcement
        json["reset_outlook"] = ["tease_signal": hint, "display_signal": announcement]
        let forecast = try parse(json)
        XCTAssertEqual(forecast.cardSignals(at: now).map(\.kind), [.banked])
        XCTAssertEqual(forecast.notificationSignals(at: now).map(\.kind), [.banked])
    }
    func testQualifyingSignalsNotifyTogetherAndIgnoreLandedOrStaleEvents() throws {
        var json = root()
        var direct = signal("direct", id: "direct")
        var banked = signal("banked", id: "banked")
        direct["score"] = ["value": 93]
        banked["score"] = ["value": 89]
        json["official_signal"] = direct
        json["reset_outlook"] = ["tease_signal": banked, "display_signal": direct]
        let forecast = try parse(json)
        XCTAssertEqual(forecast.notificationSignals(at: now).map(\.id).sorted(), ["banked", "direct"])
        XCTAssertTrue(forecast.notificationSignals(at: now.addingTimeInterval(1801)).isEmpty)
        json["last_reset_at"] = stamp(now)
        XCTAssertEqual(try parse(json).notificationSignals(at: now).map(\.id), ["banked"])
    }

    @MainActor
    func testOfficialNotificationRetriesAndDeduplicatesAcrossLaunches() async throws {
        let suite = "ResetForecastTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let current = Date()
        func forecast(_ id: String) throws -> ResetForecast {
            let json: [String: Any] = ["updated_at": stamp(current), "reset_outlook": [:],
                "official_signal": ["tweet_id": id, "summary": "Reset announced", "at": stamp(current), "score": ["value": 93]]]
            return try ResetForecast.parse(JSONSerialization.data(withJSONObject: json), at: current)
        }
        let first = try forecast("first")
        var allowed = false
        var failed = true
        var deliveries: [String] = []
        let send: (ResetSignal) async throws -> Void = { signal in
            if failed { throw URLError(.cannotConnectToHost) }
            deliveries.append(signal.id)
        }
        let notifier = ResetSignalNotifier(defaults: defaults, authorize: { allowed }, deliver: send)
        await notifier.update(first)
        allowed = true
        await notifier.update(first)
        failed = false
        await notifier.update(first)
        await notifier.update(first)
        let relaunched = ResetSignalNotifier(defaults: defaults, authorize: { true }, deliver: send)
        await relaunched.update(first)
        await relaunched.update(try forecast("second"))
        XCTAssertEqual(deliveries, ["first", "second"])
    }
    func testRefreshDeduplicatesCachesAndPreservesDataOnFailure() throws {
        let queue = DispatchQueue(label: "reset-forecast-test")
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [ResetForecastProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let service = ResetForecastService(directory: directory, queue: queue, session: session)
        var json = root(); json["updated_at"] = stamp(Date())
        let data = try JSONSerialization.data(withJSONObject: json)
        let downloaded = expectation(description: "download")
        var requests = 0
        ResetForecastProtocol.handler = { request in
            requests += 1
            XCTAssertEqual(request.url, ResetForecast.sourceURL)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            return (200, data)
        }
        queue.sync {
            service.onChange = { if !service.refreshing { downloaded.fulfill() } }
            service.refreshIfNeeded(); service.refreshIfNeeded(force: true)
        }
        wait(for: [downloaded], timeout: 3)
        queue.sync {
            XCTAssertEqual(requests, 1)
            XCTAssertNotNil(service.forecast)
            service.refreshIfNeeded(); XCTAssertFalse(service.refreshing)
        }
        let cached = ResetForecastService(directory: directory, queue: queue, session: session)
        queue.sync { XCTAssertNotNil(cached.forecast); cached.refreshIfNeeded(); XCTAssertFalse(cached.refreshing) }
        for status in [403, 200] {
            let failed = expectation(description: "invalid response \(status)")
            ResetForecastProtocol.handler = { _ in (status, Data("broken".utf8)) }
            queue.sync {
                service.onChange = { if !service.refreshing { failed.fulfill() } }
                service.refreshIfNeeded(force: true)
            }
            wait(for: [failed], timeout: 3)
            queue.sync {
                XCTAssertNotNil(service.error); XCTAssertNotNil(service.forecast)
                service.refreshIfNeeded(); XCTAssertFalse(service.refreshing)
            }
        }
        queue.sync { service.stop() }
    }
}

private final class ResetForecastProtocol: URLProtocol {
    static var handler: ((URLRequest) -> (Int, Data))!
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (status, data) = Self.handler(request)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
