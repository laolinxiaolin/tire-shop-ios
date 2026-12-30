import XCTest
@testable import TireShop

final class SaleQuoteDocumentsTests: XCTestCase {
    func testDocumentAndStatusActionsMatchSaleStateAndAccess() throws {
        func actions(_ sale: Sale, view: Bool = true, manage: Bool = true, demo: Bool = false) -> [SaleQuoteAction] {
            SaleQuoteAction.allCases.filter {
                $0.isAvailable(for: sale, canView: view, canManage: manage, demo: demo)
            }
        }
        let quote = try sale()
        XCTAssertEqual(actions(quote, view: false), [])
        XCTAssertEqual(actions(quote, manage: false), [.preview, .share, .print])
        XCTAssertEqual(actions(quote), [.preview, .share, .print, .email, .revert, .cancel])
        XCTAssertFalse(actions(quote, demo: true).contains(.email))
        XCTAssertEqual(actions(try sale(status: "DRAFT")), [.promote])
        XCTAssertTrue(actions(try sale(status: "DRAFT"), manage: false).isEmpty)
        XCTAssertTrue(actions(try sale(status: "DRAFT", empty: true)).isEmpty)
        for status in ["INVOICED", "PAID", "CANCELLED", "VOID", "UNKNOWN"] {
            XCTAssertTrue(actions(try sale(status: status)).isEmpty)
        }
        XCTAssertTrue(actions(try sale(invoiced: true)).isEmpty)
    }

    func testQuoteFilenameAndDefaultEmailPayload() throws {
        XCTAssertEqual(SalesAPI.quoteFileName("   "), "quote.pdf")
        XCTAssertEqual(SalesAPI.quoteFileName(" QS/25\\1:4 "), "quote-QS-25-1-4.pdf")
        let empty = QuoteEmailInput(to: "  ", subject: "\n", message: "")
        let custom = QuoteEmailInput(to: " user@example.invalid ", subject: " Estimate ", message: "Hello\nthere ")
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        XCTAssertEqual(try decoder.decode([String: String].self, from: encoder.encode(empty)), [:])
        XCTAssertEqual(try decoder.decode([String: String].self, from: encoder.encode(custom)), [
            "to": "user@example.invalid", "subject": "Estimate", "message": "Hello\nthere"
        ])
        XCTAssertEqual(try sale().customer.email, "user@example.invalid")
    }

    func testQuoteFreshnessAndEmailEndpoints() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [QuoteDocumentStub.self]
        let api = SalesAPI(client: APIClient(session: URLSession(configuration: configuration)))
        let current = try await api.isCurrentQuote(sale())
        let changed = try await api.isCurrentQuote(sale(total: "240.00"))
        let draft = try await api.isCurrentQuote(sale(status: "DRAFT"))
        XCTAssertTrue(current)
        XCTAssertFalse(changed)
        XCTAssertFalse(draft)
        let email = try await api.emailQuote(id: "sale-1", body: QuoteEmailInput(to: "", subject: "", message: ""),
                                            server: Server.baseURLString)
        XCTAssertTrue(email.ok)
        XCTAssertEqual(email.to, "user@example.invalid")
    }

    @MainActor
    func testDraftSubmitSurvivesRemountAndCannotHijackInvoiceRetry() {
        let cart = QuoteStore()
        let first = cart.generation
        XCTAssertTrue(cart.beginSubmission(.saveDraft))
        XCTAssertFalse(cart.beginSubmission(.saveDraft))
        XCTAssertFalse(cart.beginSubmission(.primary))
        cart.clear()
        XCTAssertTrue(cart.beginSubmission(.primary))
        cart.endSubmission(for: first)
        XCTAssertEqual(cart.submission, .primary)
        cart.endSubmission(for: cart.generation)
        cart.pendingConfirmationSaleId = "known-sale"
        XCTAssertFalse(cart.beginSubmission(.saveDraft))
        XCTAssertTrue(cart.beginSubmission(.primary))
        cart.clear()
        cart.editingSaleId = "existing-draft"
        XCTAssertFalse(cart.beginSubmission(.saveDraft))
        cart.clear()
        cart.pendingCreationInput = SaleUpsertInput(customerId: "c", taxRate: nil, taxAmount: nil, lines: [])
        cart.pendingCreationIdempotencyKey = "in-flight"
        XCTAssertFalse(cart.beginSubmission(.saveDraft))
        XCTAssertFalse(cart.beginSubmission(.primary))
        XCTAssertEqual(cart.pendingCreationIdempotencyKey, "in-flight")
    }

    func testReturnReplacementAndRetentionPreventOrdinarySaleActions() throws {
        for status in ["DRAFT", "QUOTE"] {
            var linked = try sale(status: status)
            linked.replacementForReturn = .init(id: "ret")
            let restored = try JSONDecoder().decode(Sale.self, from: JSONEncoder().encode(linked))
            XCTAssertEqual(restored.replacementForReturn?.id, "ret")
            XCTAssertFalse(restored.canEditOrdinaryDraft)
            XCTAssertFalse(restored.canDeleteOrdinaryDraft)
            XCTAssertFalse(SaleQuoteAction.allCases.contains {
                $0.isAvailable(for: restored, canView: true, canManage: true, demo: false)
            })
        }
        var retained = try sale(status: "DRAFT")
        retained.draftRetention = "RETURN"
        XCTAssertFalse(retained.canEditOrdinaryDraft)
        XCTAssertFalse(retained.canDeleteOrdinaryDraft)
        retained.draftRetention = "FET"
        XCTAssertTrue(retained.canEditOrdinaryDraft)
        XCTAssertFalse(retained.canDeleteOrdinaryDraft)
        retained.draftRetention = nil
        XCTAssertTrue(retained.canDeleteOrdinaryDraft)
    }

    private func sale(status: String = "QUOTE", total: String = "120.00", empty: Bool = false,
                      invoiced: Bool = false) throws -> Sale {
        let data = QuoteDocumentStub.fixture(status: status, total: total, empty: empty, invoiced: invoiced)
        return try JSONDecoder().decode(Sale.self, from: data)
    }
}

final class QuoteDocumentStub: URLProtocol {
    static func fixture(status: String, total: String, empty: Bool, invoiced: Bool) -> Data {
        let line = """
        {"id":"1","itemType":"SKU","itemId":"sku","description":"Tire","qty":1,
         "unitPrice":"120.00","discount":"0.00","lineTotal":"120.00"}
        """
        let invoice = """
        {"id":"inv","amountDue":"120.00","paidTotal":"0.00"}
        """
        return Data("""
        {"id":"sale-1","ref":"Q-1","status":"\(status)","location":"MAIN","customerId":"c",
         "customer":{"id":"c","name":"Fleet","email":"user@example.invalid"},
         "subtotal":"120.00","taxRate":"0.00","taxAmount":"0.00","total":"\(total)",
         "createdAt":"2026-11-24T12:00:00Z","lines":[\(empty ? "" : line)],"invoice":\(invoiced ? invoice : "null")}
        """.utf8)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
        else { return }
        let data: Data
        if request.httpMethod == "GET", url.path == "/api/sales/sale-1",
           request.cachePolicy == .reloadIgnoringLocalCacheData {
            data = Self.fixture(status: "QUOTE", total: "120.00", empty: false, invoiced: false)
        } else if request.httpMethod == "POST", url.path == "/api/sales/sale-1/quote-email" {
            data = Data(#"{"ok":true,"to":"user@example.invalid","messageId":"accepted"}"#.utf8)
        } else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
