import XCTest
@testable import CodexUsageCore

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
        XCTAssertEqual(days.count, 30); XCTAssertEqual(Set(days.map(\.date)).count, 30)
        XCTAssertEqual(days.first { cal.component(.day, from: $0.date) == 1 }?.counts.total, 8)
        XCTAssertEqual(days.reduce(0) { $0 + $1.counts.total }, 8)
    }
    func testCachedAndReasoningTokensAreSubsetsNotAddedToTotal() {
        let counts = TokenCounts(["input_tokens": 100, "cached_input_tokens": 80, "output_tokens": 10, "reasoning_output_tokens": 5, "total_tokens": 110])
        XCTAssertEqual(counts.total, 110); XCTAssertEqual(counts.cachedInput, 80)
    }
}
