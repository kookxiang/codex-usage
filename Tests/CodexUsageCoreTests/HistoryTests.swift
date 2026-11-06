import XCTest
@testable import CodexUsageCore

final class HistoryTests: XCTestCase {
    func testDuplicateSourcesUnchangedDownsamplingAndCycleRetention() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = MetadataStore(directory: dir)
        let now = Date()
        var q = QuotaSnapshot(accountId: "a", windowDuration: 18000, remainingPercent: 50, resetsAt: now.addingTimeInterval(1000), observedAt: now)
        store.record(q)
        q.source = .appServer; q.observedAt = now.addingTimeInterval(30); store.record(q)
        XCTAssertEqual(store.history.count, 1)
        q.observedAt = now.addingTimeInterval(3601); store.record(q)
        XCTAssertEqual(store.history.count, 2)
        q.resetsAt = now.addingTimeInterval(19000); q.remainingPercent = 100; store.record(q)
        store.compact(now: now)
        XCTAssertEqual(store.history.count, 3)
        XCTAssertEqual(MetadataStore(directory: dir).history.count, 3)
    }
    func testWriteFailureKeepsLiveSnapshot() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("not a directory".utf8).write(to: file)
        let store = MetadataStore(directory: file)
        store.record(QuotaSnapshot(accountId: "a", remainingPercent: 50, observedAt: Date()))
        XCTAssertEqual(store.history.count, 1); XCTAssertNotNil(store.warning)
    }
    func testMalformedTailDoesNotSwallowSubsequentRecords() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{\"partial\":".utf8).write(to: dir.appendingPathComponent("quota-history.jsonl"))
        let store = MetadataStore(directory: dir)
        store.record(QuotaSnapshot(accountId: "a", remainingPercent: 50, observedAt: Date()))
        XCTAssertEqual(MetadataStore(directory: dir).history.count, 1)
    }
}
