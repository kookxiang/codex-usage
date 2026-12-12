import Foundation
import CoreServices
import CodexUsageCore

final class SessionMonitor {
    struct FileCursor: Codable {
        var offset: UInt64 = 0
        var inode: UInt64 = 0
        var session = SessionCursor()
        var modified = Date.distantPast
        // MetadataStore encodes dates to whole seconds. Keep an exact numeric
        // timestamp and size so a restart does not replay unchanged archives.
        var modifiedStamp: Double?
        var size: UInt64?
    }
    private struct FileState {
        var size: UInt64
        var inode: UInt64
        var modified: Date
    }
    private let queue: DispatchQueue
    private let home: URL
    private let store: MetadataStore
    private var cursors: [String: FileCursor]
    private var stream: FSEventStreamRef?
    private var pending = Set<String>()
    private var scheduled = false
    var onQuota: ((QuotaSnapshot) -> Void)?
    var onChange: (() -> Void)?
    var warning: String?
    init(home: URL, store: MetadataStore, queue: DispatchQueue) {
        self.home = home; self.store = store; self.queue = queue
        cursors = store.load("session-cursors.json", as: [String: FileCursor].self) ?? [:]
    }
    func start() {
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        stream = FSEventStreamCreate(nil, { _, info, count, paths, flags, _ in
            guard let info else { return }
            let monitor = Unmanaged<SessionMonitor>.fromOpaque(info).takeUnretainedValue()
            let paths = unsafeBitCast(paths, to: NSArray.self) as! [String]
            for i in 0..<count {
                if flags[i] & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0 { monitor.discover(); return }
                monitor.enqueue(paths[i])
            }
            monitor.schedule()
        }, &context, [home.appendingPathComponent("sessions").path, home.appendingPathComponent("archived_sessions").path] as CFArray,
        FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1, UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot))
        if let stream { FSEventStreamSetDispatchQueue(stream, queue); FSEventStreamStart(stream) }
        discover()
    }
    func stop() { if let stream { FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream) }; stream = nil }
    func discover(rebuild: Bool = false) {
        if rebuild { cursors = [:] }
        // Keep normal discovery incremental. Only an explicit rebuild replays older archives.
        let scanDays = rebuild ? TokenStatistics.dayCount + 1 : 31
        let cutoff = Date().addingTimeInterval(-TimeInterval(scanDays) * 86400)
        for root in ["sessions", "archived_sessions"] {
            let url = home.appendingPathComponent(root)
            guard let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey], options: [.skipsHiddenFiles]) else { continue }
            for case let file as URL in files {
                guard file.pathExtension == "jsonl" || file.lastPathComponent.hasSuffix(".jsonl.zst"),
                      let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]), values.isRegularFile == true,
                      (values.contentModificationDate ?? .distantPast) >= cutoff else { continue }
                enqueue(file.path)
            }
        }
        schedule()
    }
    private func fileState(_ path: String) -> FileState? {
        guard path.hasSuffix(".jsonl") || path.hasSuffix(".jsonl.zst"),
              let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let size = attrs[.size] as? UInt64 else { return nil }
        return FileState(size: size, inode: attrs[.systemFileNumber] as? UInt64 ?? 0,
                         modified: attrs[.modificationDate] as? Date ?? .distantPast)
    }
    private func isUnchanged(_ cursor: FileCursor, _ state: FileState) -> Bool {
        cursor.inode == state.inode && cursor.size == state.size &&
        cursor.modifiedStamp == state.modified.timeIntervalSinceReferenceDate
    }
    private func enqueue(_ path: String) {
        guard let state = fileState(path) else { return }
        if let cursor = cursors[path], isUnchanged(cursor, state) { return }
        pending.insert(path)
    }
    private func schedule() {
        guard !scheduled, !pending.isEmpty else { return }; scheduled = true
        queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.drain() }
    }
    private func drain() {
        scheduled = false
        // Bound each pass so live RPC results are not starved by first-run backfill.
        let batch = Array(pending.sorted(by: >).prefix(8)); pending.subtract(batch)
        var changed = false
        for path in batch { if read(path) { changed = true } }
        if changed && store.warning == nil { store.save(cursors, name: "session-cursors.json") }
        onChange?()
        if !pending.isEmpty { schedule() }
    }
    var isScanning: Bool { !pending.isEmpty || scheduled }
    @discardableResult private func read(_ path: String) -> Bool {
        guard let state = fileState(path) else { return false }
        var cursor = cursors[path] ?? FileCursor()
        if isUnchanged(cursor, state) { return false }
        if cursor.inode != state.inode || (!path.hasSuffix(".zst") && cursor.offset > state.size) { cursor = FileCursor() }
        cursor.inode = state.inode
        var process: Process?
        let handle: FileHandle
        do {
            if path.hasSuffix(".zst") {
                guard let zstd = ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd", "/usr/bin/zstd"].first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { warning = "部分压缩会话未统计：未找到 zstd"; return false }
                cursor.offset = 0; cursor.session = SessionCursor()
                let p = Process(), pipe = Pipe(); p.executableURL = URL(fileURLWithPath: zstd); p.arguments = ["-dc", "--", path]; p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
                try p.run(); process = p; handle = pipe.fileHandleForReading
            } else { handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path)); try handle.seek(toOffset: cursor.offset) }
            defer { try? handle.close() }
            var framer = JSONLFramer()
            while let bytes = try handle.read(upToCount: 262144), !bytes.isEmpty {
                framer.consume(bytes) { line in
                    cursor.offset += UInt64(line.count + 1)
                    let prefix = line.prefix(512)
                    guard prefix.range(of: Data("token_count".utf8)) != nil || prefix.range(of: Data("turn_context".utf8)) != nil || prefix.range(of: Data("session_meta".utf8)) != nil else { return }
                    guard let row = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
                    let result = cursor.session.consume(row)
                    for r in result.records { store.record(r) }
                    for q in result.quotas { onQuota?(q) }
                }
            }
            if let process { process.waitUntilExit(); if process.terminationStatus != 0 { warning = "压缩会话读取失败"; return false } }
            cursor.modified = state.modified
            cursor.modifiedStamp = state.modified.timeIntervalSinceReferenceDate
            cursor.size = state.size
            cursors[path] = cursor
            return true
        } catch { warning = "部分会话暂时无法读取"; return false }
    }
    func prune() {
        let cutoff = Date().addingTimeInterval(-TokenStatistics.retention)
        cursors = cursors.filter { $0.value.modified >= cutoff }
    }
}
