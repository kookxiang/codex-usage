import XCTest
@testable import CodexUsage
@testable import CodexUsageCore

final class SessionMonitorTests: XCTestCase {
    func testIncrementalAppendPartialLineTruncationAndArchiveReplay() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sessions = root.appendingPathComponent("sessions")
        let archive = root.appendingPathComponent("archived_sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        let file = sessions.appendingPathComponent("test.jsonl")
        let queue = DispatchQueue(label: "SessionMonitorTests")
        let store = MetadataStore(directory: root.appendingPathComponent("cache"))
        let monitor = SessionMonitor(home: root, store: store, queue: queue)
        let date = ISO8601DateFormatter().string(from: Date())
        func event(_ n: Int, _ last: Int, _ seconds: Int) -> String {
            let time = ISO8601DateFormatter().string(from: Date().addingTimeInterval(Double(seconds)))
            return "{\"timestamp\":\"\(time)\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":{\"total_token_usage\":{\"total_tokens\":\(n)},\"last_token_usage\":{\"total_tokens\":\(last)}}}}\n"
        }
        let prefix = "{\"timestamp\":\"\(date)\",\"type\":\"session_meta\",\"payload\":{\"id\":\"test\"}}\n{\"type\":\"turn_context\",\"payload\":{\"model\":\"m\"}}\n"
        let first = prefix + event(10,10,0)
        try Data(first.utf8).write(to: file)
        func scan() {
            let done = expectation(description: "scan")
            queue.async { monitor.onChange = { if !monitor.isScanning { done.fulfill() } }; monitor.discover() }
            wait(for: [done], timeout: 8)
        }
        scan(); XCTAssertEqual(store.records.reduce(0) { $0 + $1.counts.total }, 10)
        let second = Data(event(30,20,1).utf8)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd(); try handle.write(contentsOf: second.prefix(second.count - 4)); try handle.close()
        scan(); XCTAssertEqual(store.records.count, 1)
        let tail = try FileHandle(forWritingTo: file); try tail.seekToEnd(); try tail.write(contentsOf: second.suffix(4)); try tail.close()
        scan(); XCTAssertEqual(store.records.reduce(0) { $0 + $1.counts.total }, 30)
        try FileManager.default.copyItem(at: file, to: archive.appendingPathComponent("copy.jsonl"))
        scan(); XCTAssertEqual(store.records.count, 2)
        // Same file identity, shorter content: restart its parser; event ledger remains idempotent.
        let truncate = try FileHandle(forWritingTo: file); try truncate.truncate(atOffset: 0); try truncate.write(contentsOf: Data(first.utf8)); try truncate.close()
        scan(); XCTAssertEqual(store.records.count, 2)
        queue.sync { monitor.stop() }
    }
}
