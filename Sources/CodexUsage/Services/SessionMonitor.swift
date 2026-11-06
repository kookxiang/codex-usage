import Foundation
import CoreServices
import CodexUsageCore

final class SessionMonitor {
    struct FileCursor: Codable { var offset: UInt64 = 0; var inode: UInt64 = 0; var session = SessionCursor(); var modified = Date.distantPast }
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
                monitor.pending.insert(paths[i])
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
        let cutoff = Date().addingTimeInterval(-31 * 86400)
        for root in ["sessions", "archived_sessions"] {
            let url = home.appendingPathComponent(root)
            guard let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey], options: [.skipsHiddenFiles]) else { continue }
            for case let file as URL in files {
                guard file.pathExtension == "jsonl" || file.lastPathComponent.hasSuffix(".jsonl.zst"),
                      let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]), values.isRegularFile == true,
                      (values.contentModificationDate ?? .distantPast) >= cutoff else { continue }
                pending.insert(file.path)
            }
        }
        schedule()
    }
    private func schedule() {
        guard !scheduled else { return }; scheduled = true
        queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.drain() }
    }
    private func drain() {
        scheduled = false
        // Bound each pass so live RPC results are not starved by first-run backfill.
        let batch = Array(pending.sorted(by: >).prefix(8)); pending.subtract(batch)
        for path in batch { read(path) }
        if store.warning == nil { store.save(cursors, name: "session-cursors.json") }
        onChange?()
        if !pending.isEmpty { schedule() }
    }
    var isScanning: Bool { !pending.isEmpty || scheduled }
    private func read(_ path: String) {
        guard path.hasSuffix(".jsonl") || path.hasSuffix(".jsonl.zst") else { return }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path), let size = attrs[.size] as? UInt64 else { return }
        let modified = attrs[.modificationDate] as? Date ?? .distantPast
        let inode = attrs[.systemFileNumber] as? UInt64 ?? 0
        var cursor = cursors[path] ?? FileCursor()
        if cursor.inode != inode || (!path.hasSuffix(".zst") && cursor.offset > size) { cursor = FileCursor() }
        if cursor.modified == modified && cursor.inode == inode { return }
        cursor.inode = inode
        var process: Process?
        let handle: FileHandle
        do {
            if path.hasSuffix(".zst") {
                guard let zstd = ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd", "/usr/bin/zstd"].first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { warning = "部分压缩会话未统计：未找到 zstd"; return }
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
            if let process { process.waitUntilExit(); if process.terminationStatus != 0 { warning = "压缩会话读取失败"; return } }
            cursor.modified = modified; cursors[path] = cursor
        } catch { warning = "部分会话暂时无法读取" }
    }
    func prune() {
        let cutoff = Date().addingTimeInterval(-35 * 86400)
        cursors = cursors.filter { $0.value.modified >= cutoff }
    }
}
