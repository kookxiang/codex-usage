import Foundation

// All disk access is owned by the collection queue. No conversation text is stored.
public final class MetadataStore {
    public let directory: URL
    public private(set) var history: [QuotaSnapshot] = []
    public private(set) var records: [TokenRecord] = []
    public private(set) var warning: String?
    private var ids = Set<String>()
    private var historyIDs = Set<String>()
    private var writers: [String: FileHandle] = [:]
    private var lastHistory: [String: QuotaSnapshot] = [:]
    private let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys]; return e }()
    private let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
    public init(directory: URL) {
        self.directory = directory
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) } catch { warning = "无法创建历史目录" }
        history = read("quota-history.jsonl", as: QuotaSnapshot.self)
        records = read("token-history.jsonl", as: TokenRecord.self)
        let cutoff = Date().addingTimeInterval(-TokenStatistics.retention)
        records = records.filter { $0.date >= cutoff }
        ids = Set(records.map(\.id))
        historyIDs = Set(history.map(historyKey))
        for q in history.sorted(by: { $0.effectiveDate < $1.effectiveDate }) { lastHistory[q.id] = q }
    }
    public func read<T: Decodable>(_ name: String, as: T.Type) -> [T] {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)) else { return [] }
        return data.split(separator: 10).compactMap { try? decoder.decode(T.self, from: Data($0)) }
    }
    private func historyKey(_ q: QuotaSnapshot) -> String { "\(q.id)|\(q.resetsAt?.timeIntervalSince1970 ?? 0)|\(q.effectiveDate.timeIntervalSince1970)|\(q.remainingPercent ?? -1)" }
    public func record(_ q: QuotaSnapshot) {
        guard q.remainingPercent != nil else { return }
        let key = historyKey(q)
        guard !historyIDs.contains(key) else { return }
        if let old = lastHistory[q.id], old.isSameCycle(as: q), old.remainingPercent == q.remainingPercent,
           abs(q.effectiveDate.timeIntervalSince(old.effectiveDate)) < 3600 { return }
        historyIDs.insert(key); history.append(q)
        if q.effectiveDate >= (lastHistory[q.id]?.effectiveDate ?? .distantPast) { lastHistory[q.id] = q }
        append(q, to: "quota-history.jsonl")
    }
    public func record(_ r: TokenRecord) {
        guard r.date >= Date().addingTimeInterval(-TokenStatistics.retention), ids.insert(r.id).inserted else { return }
        records.append(r); append(r, to: "token-history.jsonl")
    }
    private func append<T: Encodable>(_ value: T, to name: String) {
        do {
            let url = directory.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
            let file: FileHandle
            if let writer = writers[name] { file = writer }
            else {
                file = try FileHandle(forWritingTo: url)
                let end = try file.seekToEnd()
                if end > 0, let reader = try? FileHandle(forReadingFrom: url) {
                    try reader.seek(toOffset: end - 1)
                    if try reader.read(upToCount: 1) != Data([10]) { try file.write(contentsOf: Data([10])) }
                    try reader.close()
                }
                writers[name] = file
            }
            var data = try encoder.encode(value); data.append(10); try file.write(contentsOf: data)
        } catch { warning = "历史写入失败，实时数据仍可用" }
    }
    deinit { for writer in writers.values { try? writer.close() } }
    public func save<T: Encodable>(_ value: T, name: String) {
        do { try encoder.encode(value).write(to: directory.appendingPathComponent(name), options: .atomic) }
        catch { warning = "缓存写入失败" }
    }
    public func load<T: Decodable>(_ name: String, as: T.Type) -> T? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)) else { return nil }
        return try? decoder.decode(T.self, from: data)
    }
    public func resetTokens() {
        records = []; ids = []; rewrite(records, name: "token-history.jsonl")
    }
    public func compact(now: Date = Date()) {
        records = records.filter { $0.date >= now.addingTimeInterval(-TokenStatistics.retention) }
        ids = Set(records.map(\.id))
        var previous: [String: QuotaSnapshot] = [:]
        history = history.sorted { $0.effectiveDate < $1.effectiveDate }.filter { q in
            guard q.effectiveDate >= now.addingTimeInterval(-400 * 86400) else { return false }
            guard let old = previous[q.id] else { previous[q.id] = q; return true }
            if q.isSameCycle(as: old), q.source == .session, let prior = old.remainingPercent, let next = q.remainingPercent, next > prior { return false }
            let keep = !q.isSameCycle(as: old) || q.remainingPercent != old.remainingPercent || q.effectiveDate.timeIntervalSince(old.effectiveDate) >= 3600
            if keep { previous[q.id] = q }
            return keep
        }
        historyIDs = Set(history.map(historyKey))
        rewrite(records, name: "token-history.jsonl"); rewrite(history, name: "quota-history.jsonl")
    }
    private func rewrite<T: Encodable>(_ rows: [T], name: String) {
        try? writers.removeValue(forKey: name)?.close()
        do { var data = Data(); for row in rows { data.append(try encoder.encode(row)); data.append(10) }; try data.write(to: directory.appendingPathComponent(name), options: .atomic) }
        catch { warning = "历史整理失败" }
    }
}

public struct JSONLFramer {
    public private(set) var pending = Data()
    public init() {}
    public mutating func consume(_ bytes: Data, line: (Data) -> Void) {
        pending.append(bytes)
        var start = pending.startIndex
        while let end = pending[start...].firstIndex(of: 10) { line(Data(pending[start..<end])); start = pending.index(after: end) }
        if start > pending.startIndex { pending = Data(pending[start...]) }
    }
}
