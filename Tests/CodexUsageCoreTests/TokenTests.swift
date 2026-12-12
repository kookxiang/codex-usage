import XCTest
@testable import CodexUsageCore
@testable import CodexUsage

final class TokenTests: XCTestCase {
    func row(_ total: Int, last: Int, date: String = "2026-11-06T14:00:00Z") -> [String: Any] {
        ["type": "event_msg", "timestamp": date, "payload": ["type": "token_count", "info": ["total_token_usage": ["input_tokens": total, "total_tokens": total], "last_token_usage": ["input_tokens": last, "total_tokens": last]]]]
    }
    func testCumulativeRepeatedEventsModelSwitchAndReset() {
        var parser = SessionCursor()
        _ = parser.consume(["type": "session_meta", "payload": ["id": "session", "creator_account_id": "account"]])
        _ = parser.consume(["type": "turn_context", "payload": ["model": "model-a"]])
        XCTAssertEqual(parser.consume(row(100, last: 100)).records.first?.counts.total, 100)
        XCTAssertTrue(parser.consume(row(100, last: 100)).records.isEmpty)
        _ = parser.consume(["type": "turn_context", "payload": ["model": "model-b"]])
        let next = parser.consume(row(140, last: 40, date: "2026-11-06T14:01:00Z")).records
        XCTAssertEqual(next.first?.model, "model-b"); XCTAssertEqual(next.first?.counts.total, 40)
        XCTAssertEqual(parser.consume(row(20, last: 20, date: "2026-11-06T14:02:00Z")).records.first?.counts.total, 20)
    }
    func testFirstCumulativeDoesNotAssignOldUsageToCurrentModelAndDay() {
        var parser = SessionCursor(); parser.sessionId = "s"
        let result = parser.consume(row(1000, last: 30)).records
        XCTAssertEqual(result.reduce(0) { $0 + $1.counts.total }, 30)
        XCTAssertEqual(result.first?.model, "未知模型")
    }
    func testPartialLinesAndReplayDedupAcrossArchive() throws {
        var framer = JSONLFramer(), lines: [Data] = []
        framer.consume(Data("{\"a\":1".utf8)) { lines.append($0) }
        XCTAssertTrue(lines.isEmpty)
        framer.consume(Data("}\n{\"b\":2}\npartial".utf8)) { lines.append($0) }
        XCTAssertEqual(lines.count, 2); XCTAssertEqual(String(decoding: framer.pending, as: UTF8.self), "partial")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = MetadataStore(directory: dir)
        var a = SessionCursor(); a.sessionId = "s"
        var b = SessionCursor(); b.sessionId = "s"
        let date = ISO8601DateFormatter().string(from: Date())
        for r in a.consume(row(20, last: 20, date: date)).records + b.consume(row(20, last: 20, date: date)).records { store.record(r) }
        XCTAssertEqual(store.records.count, 1)
        XCTAssertEqual(MetadataStore(directory: dir).records.count, 1)
    }
    func testCalendarDaysAcrossDSTAndTimeZones() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let now = MetadataParser.date("2026-11-03T12:00:00Z")!
        let records = [TokenRecord(id: "a", sessionId: "s", accountId: "a", date: MetadataParser.date("2026-11-01T08:30:00Z")!, model: "m", counts: TokenCounts(["total_tokens": 3])), TokenRecord(id: "b", sessionId: "s", accountId: "a", date: MetadataParser.date("2026-11-01T09:30:00Z")!, model: "m", counts: TokenCounts(["total_tokens": 5]))]
        let days = TokenStatistics.days(records: records, now: now, calendar: cal)
        XCTAssertEqual(days.count, 180); XCTAssertEqual(Set(days.map(\.date)).count, 180)
        let fallbackDay = MetadataParser.date("2026-11-01T07:00:00Z")!
        XCTAssertEqual(days.first { $0.date == fallbackDay }?.counts.total, 8)
        XCTAssertEqual(days.reduce(0) { $0 + $1.counts.total }, 8)
    }
    func testCachedAndReasoningTokensAreSubsetsNotAddedToTotal() {
        let counts = TokenCounts(["input_tokens": 100, "cached_input_tokens": 80, "output_tokens": 10, "reasoning_output_tokens": 5, "total_tokens": 110])
        XCTAssertEqual(counts.total, 110); XCTAssertEqual(counts.cachedInput, 80)
    }
}

final class TokenActivityTests: XCTestCase {
    private let utc = TimeZone(secondsFromGMT: 0)!
    private let samples = [
        ServerDay(startDate: "2025-07-09", tokens: 800),
        ServerDay(startDate: "2026-01-01", tokens: 1),
        ServerDay(startDate: "2026-01-03", tokens: 0),
        ServerDay(startDate: "2026-01-04", tokens: 3),
        ServerDay(startDate: "2026-01-05", tokens: 5),
        ServerDay(startDate: "2026-01-05", tokens: 16),
        ServerDay(startDate: "2026-01-06", tokens: 900)
    ]

    func testRolling180DaysAndPartialWeekHitTesting() {
        let activity = TokenActivity(serverDays: samples, today: MetadataParser.date("2026-01-05T08:30:00Z")!, timeZone: utc)
        XCTAssertEqual(activity.dates.count, 180)
        XCTAssertEqual(activity.period(for: nil), "近 180 天")
        XCTAssertEqual(activity.dates.first, MetadataParser.date("2025-07-10T00:00:00Z"))
        XCTAssertEqual(activity.dates.last, MetadataParser.date("2026-01-05T00:00:00Z"))
        XCTAssertEqual(activity.months.map(\.month), [7, 8, 9, 10, 11, 12, 1])
        XCTAssertEqual(activity.columns, 27)
        XCTAssertNil(activity.date(at: CGPoint(x: 1, y: 47), pitch: 16))
        XCTAssertEqual(activity.date(at: CGPoint(x: 1, y: 48), pitch: 16), activity.dates.first)
        XCTAssertEqual(activity.date(at: CGPoint(x: 431, y: 15), pitch: 16), activity.dates.last)
        XCTAssertNil(activity.date(at: CGPoint(x: 431, y: 16), pitch: 16))
        XCTAssertNil(activity.date(at: CGPoint(x: 0, y: 112), pitch: 16))
    }

    func testOnlyReportedDaysInRangeCountOnce() {
        let activity = TokenActivity(serverDays: samples, today: MetadataParser.date("2026-01-05T08:30:00Z")!, timeZone: utc)
        XCTAssertEqual(Array(activity.values.suffix(5)), [.tokens(1), nil, .tokens(0), .tokens(3), .tokens(16)])
        XCTAssertEqual(activity.total, .tokens(20))
        XCTAssertEqual(Array(activity.levels.suffix(5)), [1, 0, 0, 2, 4])
        XCTAssertEqual(activity.amount(for: activity.dates[activity.dates.count - 4]), "暂无汇总")
        XCTAssertEqual(activity.amount(for: activity.dates[activity.dates.count - 3]), "0")
    }

    func testLeapDayAndDSTInFullLocalWeek() {
        let activity = TokenActivity(serverDays: [ServerDay(startDate: "2024-02-29", tokens: 42)],
                                     today: MetadataParser.date("2024-03-11T03:30:00Z")!,
                                     timeZone: TimeZone(identifier: "America/Los_Angeles")!)
        XCTAssertEqual(activity.dates.count, 180)
        XCTAssertEqual(Set(activity.dates).count, 180)
        XCTAssertEqual(activity.values[169], .tokens(42))
        XCTAssertEqual(activity.columns, 26)
        XCTAssertEqual(activity.date(at: CGPoint(x: 25, y: 6), pitch: 1), activity.dates.last)
    }

    func testCostHeatmapUsesLocalPricesAndMatchesTokenDates() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let now = MetadataParser.date("2026-01-05T08:30:00Z")!
        var days = TokenStatistics.days(records: [], now: now, calendar: calendar)
        let price = PricingCatalog(downloadedAt: now, models: ["m": ModelPrice(input: 1, output: 16)])
        let input = TokenCounts(["input_tokens": 1_000_000])
        let output = TokenCounts(["output_tokens": 1_000_000])
        days[0].models = ["m": input]
        days[176].models = ["codex-auto-review": input]
        days[177].models = ["unknown": output]
        days[179].models = ["m": output, "unknown": input]
        let activity = TokenActivity(localDays: days, showCost: true, pricing: price, calendar: calendar)
        let account = TokenActivity(serverDays: samples, today: now, timeZone: utc)
        XCTAssertEqual(activity.dates, account.dates)
        XCTAssertEqual(activity.columns, account.columns)
        XCTAssertEqual(activity.leadingSlots, account.leadingSlots)
        XCTAssertEqual(activity.levels.first, 1)
        XCTAssertEqual(Array(activity.levels.suffix(4)), [0, 0, 0, 4])
        XCTAssertEqual(activity.amount(for: days[176].date), UsageFormat.cost(CostEstimate(models: days[176].models, catalog: price)))
        XCTAssertEqual(activity.amount(for: days[177].date), "未计价")
        XCTAssertEqual(activity.amount(for: days[178].date), "无本机记录")
        XCTAssertTrue(activity.amount(for: days[179].date).hasSuffix("+"))
        guard case .cost(let sum) = activity.total else { return XCTFail("Missing estimate") }
        XCTAssertEqual(sum.usd, 17)
        XCTAssertTrue(sum.partial)
    }

    func testMissingLocalDataAndUnknownPricingAreNotZero() {
        var days = TokenStatistics.days(records: [])
        let empty = TokenActivity(localDays: days, showCost: true, pricing: nil)
        XCTAssertEqual(empty.amount(for: nil), "无本机记录")
        days[0].models = ["unknown": TokenCounts(["input_tokens": 300])]
        let unknown = TokenActivity(localDays: days, showCost: true, pricing: nil)
        XCTAssertEqual(unknown.amount(for: nil), "未计价")
        XCTAssertTrue(unknown.levels.allSatisfy { $0 == 0 })
    }
}
