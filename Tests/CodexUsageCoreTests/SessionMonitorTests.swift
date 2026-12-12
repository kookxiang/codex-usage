import XCTest
@testable import CodexUsage
@testable import CodexUsageCore

final class SessionMonitorTests: XCTestCase {
    func testIncrementalAppendPartialLineTruncationAndArchiveReplay() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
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
            queue.async { monitor.onChange = { if !monitor.isScanning { done.fulfill() } }; monitor.discover(); if !monitor.isScanning { done.fulfill() } }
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

    private func scan(_ monitor: SessionMonitor, on queue: DispatchQueue, rebuild: Bool = false) {
        let done = expectation(description: "scan finishes")
        queue.async {
            monitor.onChange = { if !monitor.isScanning { done.fulfill() } }
            monitor.discover(rebuild: rebuild)
            if !monitor.isScanning { done.fulfill() }
        }
        wait(for: [done], timeout: 8)
    }

    func testOldArchivesAreOnlyReplayedOnRebuildAndPersistAfterCompaction() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let archive = root.appendingPathComponent("archived_sessions")
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        let file = archive.appendingPathComponent("older.jsonl")
        let date = Date(timeIntervalSinceNow: -120 * 86400)
        let data = """
        {"type":"session_meta","payload":{"id":"older"}}
        {"type":"turn_context","payload":{"model":"m"}}
        {"timestamp":"\(ISO8601DateFormatter().string(from: date))","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":1000000}}}}

        """
        try Data(data.utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        let directory = root.appendingPathComponent("cache")
        let queue = DispatchQueue(label: "SessionMonitorTests.backfill")
        let store = MetadataStore(directory: directory)
        scan(SessionMonitor(home: root, store: store, queue: queue), on: queue)
        XCTAssertTrue(store.records.isEmpty)
        scan(SessionMonitor(home: root, store: store, queue: queue), on: queue, rebuild: true)
        XCTAssertEqual(store.records.count, 1)
        scan(SessionMonitor(home: root, store: store, queue: queue), on: queue, rebuild: true)
        store.compact()
        let reloaded = MetadataStore(directory: directory)
        XCTAssertEqual(reloaded.records.count, 1)
        let days = TokenStatistics.days(records: reloaded.records)
        let prices = PricingCatalog(downloadedAt: Date(), models: ["m": ModelPrice(input: 2, output: 1)])
        let activity = TokenActivity(localDays: days, showCost: true, pricing: prices)
        XCTAssertEqual(activity.total?.magnitude, 2)
        let restarted = SessionMonitor(home: root, store: reloaded, queue: queue)
        queue.sync {
            restarted.discover()
            XCTAssertFalse(restarted.isScanning)
        }
    }

    func testRestartSkipsUnchangedFilesWithoutWritingCacheOrPublishing() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let sessions = root.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let modified = Date(timeIntervalSinceNow: -60.123456)
        for index in 0..<24 {
            let file = sessions.appendingPathComponent("session-\(index).jsonl")
            try Data("{}\n".utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
        }
        let directory = root.appendingPathComponent("cache")
        let queue = DispatchQueue(label: "SessionMonitorTests.restart")
        let store = MetadataStore(directory: directory)
        scan(SessionMonitor(home: root, store: store, queue: queue), on: queue)
        let cache = directory.appendingPathComponent("session-cursors.json")
        // A no-op discovery must not even schedule work, regardless of file count.
        let sentinel = Date(timeIntervalSince1970: 1_000_000)
        try FileManager.default.setAttributes([.modificationDate: sentinel], ofItemAtPath: cache.path)
        let restarted = SessionMonitor(home: root, store: MetadataStore(directory: directory), queue: queue)
        queue.sync {
            restarted.onChange = { XCTFail("Unchanged files must not publish/recompute charts") }
            restarted.discover()
            XCTAssertFalse(restarted.isScanning)
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: cache.path)
        XCTAssertEqual(attributes[.modificationDate] as? Date, sentinel)
    }

    func testSizeChangeIsReadEvenWhenModificationTimeIsUnchanged() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let sessions = root.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let file = sessions.appendingPathComponent("test.jsonl")
        try Data("{\"type\":\"session_meta\",\"payload\":{\"id\":\"test\"}}\n".utf8).write(to: file)
        let modified = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date)
        let queue = DispatchQueue(label: "SessionMonitorTests.size")
        let store = MetadataStore(directory: root.appendingPathComponent("cache"))
        let monitor = SessionMonitor(home: root, store: store, queue: queue)
        scan(monitor, on: queue)
        let date = ISO8601DateFormatter().string(from: Date())
        let event = "{\"timestamp\":\"\(date)\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":{\"total_token_usage\":{\"total_tokens\":10},\"last_token_usage\":{\"total_tokens\":10}}}}\n"
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd(); try handle.write(contentsOf: Data(event.utf8)); try handle.close()
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
        scan(monitor, on: queue)
        XCTAssertEqual(store.records.reduce(0) { $0 + $1.counts.total }, 10)
    }

    func testCompressedArchiveAndLegacyCursorUpgradeSurviveRestart() throws {
        guard let zstd = ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd", "/usr/bin/zstd"].first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw XCTSkip("zstd is not installed")
        }
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let archive = root.appendingPathComponent("archived_sessions")
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        let input = root.appendingPathComponent("input.jsonl")
        let file = archive.appendingPathComponent("test.jsonl.zst")
        try Data("{}\n".utf8).write(to: input)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: zstd)
        process.arguments = ["-q", input.path, "-o", file.path]
        try process.run(); process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60.123456)], ofItemAtPath: file.path)
        let queue = DispatchQueue(label: "SessionMonitorTests.archive")
        let directory = root.appendingPathComponent("cache")
        let store = MetadataStore(directory: directory)
        scan(SessionMonitor(home: root, store: store, queue: queue), on: queue)
        let cache = directory.appendingPathComponent("session-cursors.json")
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: cache)) as? [String: [String: Any]])
        XCTAssertEqual(legacy.count, 1)
        let key = try XCTUnwrap(legacy.keys.first)
        legacy[key]?.removeValue(forKey: "modifiedStamp")
        legacy[key]?.removeValue(forKey: "size")
        try JSONSerialization.data(withJSONObject: legacy).write(to: cache)
        // Old checkpoints remain decodable and are upgraded after one check.
        let upgraded = SessionMonitor(home: root, store: MetadataStore(directory: directory), queue: queue)
        scan(upgraded, on: queue)
        XCTAssertNil(upgraded.warning)
        let saved = try XCTUnwrap(store.load("session-cursors.json", as: [String: SessionMonitor.FileCursor].self))
        XCTAssertNotNil(saved[key]?.modifiedStamp)
        XCTAssertNotNil(saved[key]?.size)
        let restarted = SessionMonitor(home: root, store: MetadataStore(directory: directory), queue: queue)
        queue.sync {
            restarted.onChange = { XCTFail("Unchanged archives must not be decompressed again") }
            restarted.discover()
            XCTAssertFalse(restarted.isScanning)
        }
    }

}
