import Foundation

/// Owned by the collection queue; one conditional download per day, no inference or account data sent.
public final class PricingService {
    public private(set) var catalog: PricingCatalog?
    public private(set) var error: String?
    public private(set) var refreshing = false
    public private(set) var usingBundled = false
    public var onChange: (() -> Void)?
    private let queue: DispatchQueue
    private let cacheURL: URL
    private let session: URLSession
    private var task: URLSessionDataTask?
    private var nextAttempt = Date.distantPast
    private var failures = 0
    public init(directory: URL, queue: DispatchQueue, session: URLSession = .shared, bundled: PricingCatalog? = PricingService.bundledCatalog()) {
        self.queue = queue; cacheURL = directory.appendingPathComponent("model-pricing.json"); self.session = session
        if let data = try? Data(contentsOf: cacheURL), let cached = try? JSONDecoder().decode(PricingCatalog.self, from: data), cached.isValid() {
            catalog = cached
        } else { catalog = bundled; usingBundled = bundled != nil }
    }
    public static func bundledCatalog() -> PricingCatalog? {
        guard let url = Bundle.module.url(forResource: "ModelPricing", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let stamp = root["downloadedAt"] as? String, let date = ISO8601DateFormatter().date(from: stamp) else { return nil }
        return try? PricingCatalog.parse(data, at: date)
    }
    public func refreshIfNeeded(force: Bool = false, now: Date = Date()) {
        guard !refreshing, force || (now >= nextAttempt && (usingBundled || catalog == nil || now.timeIntervalSince(catalog!.checkedAt) >= 86400)) else { return }
        refreshing = true; onChange?()
        var request = URLRequest(url: PricingCatalog.sourceURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let etag = catalog?.etag, !usingBundled { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        task = session.dataTask(with: request) { [weak self] data, response, failure in
            self?.queue.async { [weak self] in
                guard let self, self.refreshing else { return }
                self.task = nil; self.refreshing = false
                defer { self.onChange?() }
                guard failure == nil, let response = response as? HTTPURLResponse else { self.failed("价格更新失败，继续使用已有价格"); return }
                let received = Date()
                var replacement: PricingCatalog
                if response.statusCode == 304, var current = self.catalog, !self.usingBundled {
                    current.checkedAt = received; replacement = current
                } else if response.statusCode == 200, let data, data.count <= 30 * 1024 * 1024,
                          let parsed = try? PricingCatalog.parse(data, at: received, etag: response.value(forHTTPHeaderField: "ETag")) {
                    replacement = parsed
                } else { self.failed("价格响应无效（HTTP \(response.statusCode)），保留已有价格"); return }
                self.catalog = replacement; self.usingBundled = false; self.failures = 0
                self.error = nil; self.nextAttempt = received.addingTimeInterval(86400)
                do {
                    try FileManager.default.createDirectory(at: self.cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try JSONEncoder().encode(replacement).write(to: self.cacheURL, options: .atomic)
                } catch { self.error = "价格已更新，但本地缓存写入失败" }
            }
        }
        task?.resume()
    }
    private func failed(_ message: String) {
        error = message; failures += 1
        nextAttempt = Date().addingTimeInterval(min(21600, pow(2, Double(min(failures - 1, 6))) * 900))
    }
    public func stop() { refreshing = false; task?.cancel(); task = nil }
}
