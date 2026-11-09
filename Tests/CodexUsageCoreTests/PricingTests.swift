import XCTest
@testable import CodexUsageCore

final class PricingTests: XCTestCase {
    private let fixture = Data(#"{"openai":{"models":{"example":{"cost":{"input":2,"output":10,"cache_read":0.1,"cache_write":2.5,"tiers":[{"input":4}]}}}},"other":{"models":{"example":{"cost":{"input":999,"output":999}}}}}"#.utf8)

    func testCacheAndReasoningAreNotDoubleCharged() throws {
        let catalog = try PricingCatalog.parse(fixture)
        let counts = TokenCounts(["input_tokens": 10_000_000, "cached_input_tokens": 9_000_000,
                                  "output_tokens": 100_000, "reasoning_output_tokens": 50_000])
        XCTAssertEqual(catalog.price(for: "example")?.estimate(counts), Decimal(string: "3.9"))
        XCTAssertEqual(catalog.price(for: "openai/example"), catalog.price(for: "example"))
        XCTAssertNil(catalog.price(for: "example-latest"))
        let written = TokenCounts(["input_tokens": 3_000_000, "cached_input_tokens": 1_000_000,
                                   "cache_write_input_tokens": 1_000_000])
        XCTAssertEqual(catalog.price(for: "example")?.estimate(written), Decimal(string: "4.6"))
    }
    func testUnknownModelsAndMissingCategoriesRemainUnpriced() throws {
        let catalog = try PricingCatalog.parse(fixture)
        let counts = TokenCounts(["input_tokens": 1_000_000])
        let estimate = CostEstimate(models: ["example": counts, "unknown-model": counts], catalog: catalog)
        XCTAssertEqual(estimate.usd, 2); XCTAssertEqual(estimate.unpricedTokens, 1_000_000)
        XCTAssertEqual(estimate.unpricedModels, ["unknown-model"]); XCTAssertTrue(estimate.partial)
        XCTAssertFalse(CostEstimate(models: ["example": counts], catalog: nil).hasAmount)
        XCTAssertNil(ModelPrice(input: 2, output: 10).estimate(TokenCounts(["input_tokens": 10, "cached_input_tokens": 5])))
        XCTAssertNil(catalog.price(for: "example")?.estimate(TokenCounts(["input_tokens": 10, "cached_input_tokens": 9, "cache_write_input_tokens": 2])))
        XCTAssertNil(catalog.price(for: "example")?.estimate(TokenCounts(["total_tokens": 10])))
    }
    func testAutoReviewAlwaysUsesZeroPrice() throws {
        var catalog = try PricingCatalog.parse(fixture)
        catalog.models["codex-auto-review"] = ModelPrice(input: 999, output: 999)
        let counts = TokenCounts(["input_tokens": 1_000_000, "cached_input_tokens": 400_000,
                                  "cache_write_input_tokens": 100_000, "output_tokens": 200_000])
        for model in ["codex-auto-review", "openai/codex-auto-review"] {
            XCTAssertEqual(catalog.price(for: model)?.estimate(counts), 0)
            for source in [catalog, nil] {
                // The fixed zero price also applies when only total usage is available.
                for usage in [counts, TokenCounts(["total_tokens": 10])] {
                    let estimate = CostEstimate(models: [model: usage], catalog: source)
                    XCTAssertEqual(estimate.usd, 0)
                    XCTAssertEqual(estimate.pricedTokens, usage.total)
                    XCTAssertTrue(estimate.hasAmount)
                    XCTAssertFalse(estimate.partial)
                    XCTAssertTrue(estimate.unpricedModels.isEmpty)
                }
            }
        }
        let mixed = CostEstimate(models: ["example": TokenCounts(["input_tokens": 1_000_000]), "codex-auto-review": counts], catalog: catalog)
        XCTAssertEqual(mixed.usd, 2)
        XCTAssertFalse(mixed.partial)
        XCTAssertNil(catalog.price(for: "codex-auto-review-latest"))
    }
    func testRejectInvalidPriceAndProviderData() throws {
        for value in ["true", "-2", "null", "\"2 dollars\"", "\"NaN\"", "1000001"] {
            let data = Data("{\"openai\":{\"models\":{\"m\":{\"cost\":{\"input\":\(value),\"output\":1}}}}}".utf8)
            XCTAssertThrowsError(try PricingCatalog.parse(data), value)
        }
        XCTAssertThrowsError(try PricingCatalog.parse(Data(#"{"other":{"models":{}}}"#.utf8)))
        XCTAssertTrue(try PricingCatalog.parse(fixture).isValid())
        XCTAssertTrue(try XCTUnwrap(PricingService.bundledCatalog()).isValid())
    }
    func testDownloadCacheConditionalRefreshAndInvalidResponsePreservesPrices() throws {
        let queue = DispatchQueue(label: "pricing-test")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PricingProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let service = PricingService(directory: directory, queue: queue, session: session, bundled: nil)
        let first = expectation(description: "download")
        PricingProtocol.handler = { request in
            XCTAssertNil(request.value(forHTTPHeaderField: "If-None-Match"))
            return (200, ["ETag": "prices-v1"], self.fixture)
        }
        queue.sync {
            service.onChange = { if !service.refreshing { first.fulfill() } }
            service.refreshIfNeeded()
            service.refreshIfNeeded() // coalesce the in-flight request
        }
        wait(for: [first], timeout: 3)
        let original = queue.sync { service.catalog }
        XCTAssertEqual(original?.etag, "prices-v1")
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("model-pricing.json").path))
        let cached = PricingService(directory: directory, queue: queue, session: session, bundled: nil)
        XCTAssertEqual(cached.catalog?.models, original?.models)
        queue.sync {
            cached.refreshIfNeeded()
            XCTAssertFalse(cached.refreshing) // daily TTL does not start another request
        }
        let unchanged = expectation(description: "304")
        PricingProtocol.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "If-None-Match"), "prices-v1")
            return (304, [:], Data())
        }
        queue.sync {
            service.onChange = { if !service.refreshing { unchanged.fulfill() } }
            service.refreshIfNeeded(force: true)
        }
        wait(for: [unchanged], timeout: 3)
        queue.sync {
            XCTAssertEqual(service.catalog?.downloadedAt, original?.downloadedAt)
            XCTAssertGreaterThanOrEqual(service.catalog!.checkedAt, original!.checkedAt)
        }
        let failed = expectation(description: "bad response")
        PricingProtocol.handler = { _ in (200, [:], Data("broken".utf8)) }
        queue.sync {
            service.onChange = { if !service.refreshing { failed.fulfill() } }
            service.refreshIfNeeded(force: true)
        }
        wait(for: [failed], timeout: 3)
        queue.sync {
            XCTAssertNotNil(service.error)
            XCTAssertEqual(service.catalog?.models, original?.models)
            service.refreshIfNeeded(); XCTAssertFalse(service.refreshing)
        }
        let offline = expectation(description: "offline")
        PricingProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
        queue.sync {
            service.onChange = { if !service.refreshing { offline.fulfill() } }
            service.refreshIfNeeded(force: true)
        }
        wait(for: [offline], timeout: 3)
        queue.sync { XCTAssertEqual(service.catalog?.models, original?.models); XCTAssertNotNil(service.error) }
    }
}

private final class PricingProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int, [String: String], Data))!
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, headers, data) = try Self.handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
