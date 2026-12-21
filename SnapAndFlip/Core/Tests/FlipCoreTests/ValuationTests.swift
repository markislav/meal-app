import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import FlipCore

/// The file the backend's own tests produce and check, so both sides agree on the format.
func fixture() throws -> Data {
    try Data(contentsOf: URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Backend/fixtures/valuation-response.json"))
}
func sample() throws -> Valuation { try JSONDecoder().decode(Valuation.self, from: fixture()) }

struct StubTransport: HTTPTransport {
    var status = 200
    var body = Data()
    var headers: [String: String] = [:]
    var error: URLError?
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if let error { throw error }
        return (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
    }
}

@Suite struct ValuationTests {
    @Test func decodesTheBackendsAnswer() throws {
        let v = try sample()
        #expect(v.item.brand == "Country Road")
        #expect(v.estimatedSold == 56)
        #expect(v.basis == .activeListings)
        #expect(v.visiblePriceTag == 12)
        #expect(v.suggestedParcel == .medium)
        #expect(v.comps.allSatisfy { $0.isAustralian && $0.link != nil })
    }

    func error(_ transport: StubTransport) async -> ValuationError? {
        let client = ValuationClient(transport: transport) { .init(address: "https://x.example", token: "t") }
        do throws(ValuationError) { _ = try await client.value(.init(jpeg: Data(), cues: .init())); return nil } catch { return error }
    }

    @Test func mapsFailures() async throws {
        #expect(await error(StubTransport(body: try fixture())) == nil)
        #expect(await error(StubTransport(error: URLError(.notConnectedToInternet))) == .offline)
        #expect(await error(StubTransport(status: 401)) == .unauthorised)
        #expect(await error(StubTransport(status: 429, headers: ["Retry-After": "17"])) == .rateLimited(retryAfter: 17))
        #expect(await error(StubTransport(status: 502)) == .server(status: 502))
        #expect(await error(StubTransport(status: 422, body: Data(#"{"error":{"message":"Blurry"}}"#.utf8))) == .rejected(message: "Blurry"))
        #expect(await error(StubTransport(body: Data("{}".utf8))) == .unexpectedResponse)
    }

    @Test func refusesToSendTheTokenUnencrypted() {
        #expect(ValuationClient.Configuration(address: "http://x.example", token: "t") == nil)
        #expect(ValuationClient.Configuration(address: "https://x.example", token: " ") == nil)
        #expect(ValuationClient.Configuration(address: " https://x.example ", token: "t") != nil)
        #expect(ValuationClient.Configuration(address: "http://localhost:8787", token: "t") != nil)
    }

    @Test func shakyPricesNeverSayBuy() throws {
        let margin = MarginCalculator(buyPrice: 5, salePrice: 100, fees: FeeSchedule())
        func verdict(_ change: (inout Valuation) -> Void, confirmed: Bool = false) throws -> Verdict {
            var v = try sample()
            change(&v)
            return Assessment(margin: margin, rules: .init(), valuation: v, salePriceConfirmed: confirmed).verdict
        }
        #expect(try verdict { _ in } == .buy)
        #expect(try verdict { $0.basis = .modelEstimate; $0.confidence = 0.9 } == .maybe)
        #expect(try verdict { $0.confidence = 0.2 } == .maybe)
        #expect(try verdict({ $0.basis = .modelEstimate }, confirmed: true) == .buy)
    }

    @Test func soldSearchIsAustralianAndEscaped() throws {
        let url = try #require(Valuation.soldSearchURL(for: "Levi's 501 & belt"))
        #expect(url.absoluteString.hasPrefix("https://www.ebay.com.au/sch/i.html?_nkw=Levi's%20501%20%26%20belt&LH_Sold=1"))
        #expect(Valuation.soldSearchURL(for: "") == nil)
    }

    @Test func headlineCues() {
        func headline(_ lines: [String], _ codes: [String] = []) -> String? { LocalCues.headline(.init(textLines: lines, barcodes: codes)) }
        #expect(headline(["100% WOOL", "COUNTRY ROAD"]) == "Country Road")
        #expect(headline(["RM WILLIAMS BOOTS"]) == "R.M. Williams")
        #expect(headline(["INDIANA JONES"]) == "INDIANA JONES")
        #expect(headline(["12"], ["9780141439518"]) == "ISBN 9780141439518")
        #expect(headline(["12"]) == nil)
        #expect(!LocalCues.isISBN("9780141439519"))
        #expect(!LocalCues.isISBN("9300675000000"))
    }
}
