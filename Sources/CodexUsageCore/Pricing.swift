import Foundation
import CoreFoundation

/// USD per million tokens, using the provider's base/Standard rates.
public struct ModelPrice: Codable, Equatable {
    public var input: Decimal
    public var output: Decimal
    public var cacheRead: Decimal?
    public var cacheWrite: Decimal?
    public init(input: Decimal, output: Decimal, cacheRead: Decimal? = nil, cacheWrite: Decimal? = nil) {
        self.input = input; self.output = output; self.cacheRead = cacheRead; self.cacheWrite = cacheWrite
    }
    public func estimate(_ counts: TokenCounts) -> Decimal? {
        guard counts.input >= 0, counts.output >= 0, counts.cachedInput >= 0, counts.cacheWriteInput >= 0,
              counts.cachedInput <= counts.input, counts.cacheWriteInput <= counts.input - counts.cachedInput,
              counts.total == counts.input + counts.output else { return nil }
        guard counts.cachedInput == 0 || cacheRead != nil, counts.cacheWriteInput == 0 || cacheWrite != nil else { return nil }
        let ordinary = counts.input - counts.cachedInput - counts.cacheWriteInput
        return (Decimal(ordinary) * input + Decimal(counts.output) * output
                + Decimal(counts.cachedInput) * (cacheRead ?? 0)
                + Decimal(counts.cacheWriteInput) * (cacheWrite ?? 0)) / 1_000_000
    }
}

public struct PricingCatalog: Codable {
    // App-defined zero-price override, independent of the downloaded catalog.
    static let zeroCostModels: Set<String> = ["codex-auto-review", "openai/codex-auto-review"]
    public static let sourceURL = URL(string: "https://models.dev/api.json?type=all")!
    public var schemaVersion = 1
    public var downloadedAt: Date
    public var checkedAt: Date
    public var etag: String?
    public var models: [String: ModelPrice]
    public init(downloadedAt: Date, checkedAt: Date? = nil, etag: String? = nil, models: [String: ModelPrice]) {
        self.downloadedAt = downloadedAt; self.checkedAt = checkedAt ?? downloadedAt; self.etag = etag; self.models = models
    }
    public enum ParseError: Error { case invalidCatalog }
    public static func parse(_ data: Data, at date: Date = Date(), etag: String? = nil) throws -> Self {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let provider = root["openai"] as? [String: Any],
              let raw = provider["models"] as? [String: [String: Any]] else { throw ParseError.invalidCatalog }
        var models: [String: ModelPrice] = [:]
        for (id, entry) in raw {
            guard let cost = entry["cost"] as? [String: Any],
                  let input = rate(cost["input"]), let output = rate(cost["output"]), input > 0 || output > 0 else { continue }
            // A malformed optional rate must not silently become a zero-cost category.
            if let value = cost["cache_read"], !(value is NSNull), rate(value) == nil { continue }
            if let value = cost["cache_write"], !(value is NSNull), rate(value) == nil { continue }
            models[id] = ModelPrice(input: input, output: output, cacheRead: rate(cost["cache_read"]), cacheWrite: rate(cost["cache_write"]))
        }
        guard !models.isEmpty else { throw ParseError.invalidCatalog }
        return Self(downloadedAt: date, etag: etag, models: models)
    }
    private static func rate(_ raw: Any?) -> Decimal? {
        let text: String
        if let number = raw as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            text = number.stringValue
        } else if let string = raw as? String { text = string }
        else { return nil }
        guard text.range(of: #"^[0-9]+(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?$"#, options: .regularExpression) != nil,
              let value = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")), !value.isNaN,
              value >= 0, value <= 1_000_000 else { return nil }
        return value
    }
    public func price(for model: String) -> ModelPrice? {
        if Self.zeroCostModels.contains(model) { return ModelPrice(input: 0, output: 0, cacheRead: 0, cacheWrite: 0) }
        let id = model.hasPrefix("openai/") ? String(model.dropFirst(7)) : model
        return models[id] // Never guess aliases or map unknown models to a public model.
    }
    public func isValid() -> Bool {
        schemaVersion == 1 && !models.isEmpty && models.values.allSatisfy { price in
            [price.input, price.output, price.cacheRead, price.cacheWrite].compactMap { $0 }
                .allSatisfy { !$0.isNaN && $0 >= 0 && $0 <= 1_000_000 }
        }
    }
}

public struct CostEstimate: Equatable {
    public var usd: Decimal = 0
    public var pricedTokens: Int64 = 0
    public var unpricedTokens: Int64 = 0
    public var unpricedModels: Set<String> = []
    public init(models: [String: TokenCounts], catalog: PricingCatalog?) {
        for (model, counts) in models where counts.total > 0 {
            if PricingCatalog.zeroCostModels.contains(model) {
                pricedTokens += counts.total
                continue
            }
            if let price = catalog?.price(for: model), let amount = price.estimate(counts) {
                usd += amount; pricedTokens += counts.total
            } else { unpricedTokens += counts.total; unpricedModels.insert(model) }
        }
    }
    public var hasAmount: Bool { pricedTokens > 0 || unpricedTokens == 0 }
    public var partial: Bool { unpricedTokens > 0 }
    public static func + (a: Self, b: Self) -> Self {
        var value = a; value.usd += b.usd; value.pricedTokens += b.pricedTokens
        value.unpricedTokens += b.unpricedTokens; value.unpricedModels.formUnion(b.unpricedModels); return value
    }
}
