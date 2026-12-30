import XCTest
@testable import TireShop

final class SalesWebActionsTests: XCTestCase {
    private func sale(_ status: String = "INVOICED", total: String = "120.00") throws -> Sale {
        try JSONDecoder().decode(Sale.self, from: QuoteDocumentStub.fixture(
            status: status, total: total, empty: false, invoiced: status != "DRAFT"
        ))
    }

    private func row(_ id: String, base: String = "40.10", fee: String? = nil, charged: String? = nil) throws -> SaleListItem {
        var json: [String: Any] = [
            "id": id, "status": "PAID", "channel": "ONLINE", "location": "MAIN",
            "customerId": "c", "customer": ["id": "c", "name": "Fleet"],
            "createdAt": "2026-12-29T17:00:00Z", "lines": [], "tireQty": 2, "extraLineCount": 0,
            "subtotal": "38.00", "taxRate": "0.055", "taxAmount": "2.10", "total": base, "grossProfit": "7.20"
        ]
        json["surchargeTotal"] = fee
        json["chargedTotal"] = charged
        return try JSONDecoder().decode(SaleListItem.self, from: JSONSerialization.data(withJSONObject: json))
    }

    func testSelectionPreservesNewAndLegacyTotalsAndReplacesChangedRows() throws {
        let first = try row("a", fee: "1.20", charged: "41.30")
        let second = try row("b")
        XCTAssertEqual(first.channel, "ONLINE")
        XCTAssertEqual(try JSONDecoder().decode(SaleListItem.self, from: JSONEncoder().encode(first)), first)
        var selection = SalesSelection()
        selection.select([first, first, second])
        XCTAssertEqual(selection.ids, ["a", "b"])
        let summary = try XCTUnwrap(selection.summary)
        XCTAssertEqual(summary.count, 2)
        XCTAssertEqual(summary.tireQty, 4)
        XCTAssertEqual(summary.total, "80.2")
        XCTAssertEqual(summary.chargedTotal, "81.4")
        XCTAssertEqual(summary.surchargeTotal, "1.2")
        XCTAssertEqual(summary.taxAmount, "4.2")
        XCTAssertEqual(summary.grossProfit, "14.4")
        selection.refresh([try row("a", base: "40.40"), try row("c")])
        XCTAssertEqual(selection.summary?.chargedTotal, "80.5")
        selection.toggle(second)
        XCTAssertEqual(selection.ids, ["a"])
        selection.toggle(first)
        XCTAssertNil(selection.summary)
    }

    func testSelectionsReachBothExportsWithoutBroadeningToAllSales() throws {
        for lines in [true, false] {
            let request = SalesExportRequest(q: "A+B", status: "PAID", ids: ["b", "a"])
            XCTAssertTrue(request.canExport(lines: lines))
            let url = try XCTUnwrap(URLComponents(string: request.path(lines: lines)))
            XCTAssertEqual(url.path, lines ? "/sales/export-lines" : "/sales/export")
            XCTAssertEqual(url.queryItems?.first(where: { $0.name == "ids" })?.value, "a,b")
            XCTAssertEqual(url.queryItems?.first(where: { $0.name == "q" })?.value, "A+B")
            XCTAssertTrue(SalesExportRequest().canExport(lines: lines))
            for ids: Set<String> in [[], [""], [" a"], ["a,b"], [String(repeating: "x", count: 8200)]] {
                XCTAssertFalse(SalesExportRequest(ids: ids).canExport(lines: lines))
            }
        }
    }

    func testShopCalendarAndRollingPeriodsStayDistinct() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let instant = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-03-10T02:00:00Z"))
        XCTAssertEqual(SalesDateRange.weekToDate.params(now: instant, timeZone: zone).from, "2026-03-08")
        XCTAssertEqual(SalesDateRange.week.params(now: instant, timeZone: zone).from, "2026-03-03")
        XCTAssertEqual(SalesDateRange.monthToDate.params(now: instant, timeZone: zone).from, "2026-03-01")
        XCTAssertEqual(SalesDateRange.yesterday.params(now: instant, timeZone: zone).to, "2026-03-08")
        XCTAssertEqual(SalesDateRange.year.params(now: instant, timeZone: zone).to, "2026-03-09")
    }

    func testVoidRequiresPermissionAndAnIssuedSale() throws {
        func access(_ status: String, direct: Bool = true, request: Bool = true,
                    view: Bool = true, demo: Bool = false) throws -> SaleVoidAccess? {
            try SaleVoidAccess.resolve(sale: sale(status), canView: view, direct: direct, canRequest: request, demo: demo)
        }
        XCTAssertEqual(try access("INVOICED"), .direct)
        XCTAssertEqual(try access("CONFIRMED", direct: false), .request)
        XCTAssertNil(try access("INVOICED", direct: false, request: false))
        XCTAssertNil(try access("INVOICED", view: false))
        XCTAssertNil(try access("INVOICED", demo: true))
        for status in ["CANCELLED", "DRAFT", "QUOTE", "UNKNOWN"] { XCTAssertNil(try access(status)) }
    }

    @MainActor
    func testCustomerFetIsPartOfNetTirePriceAndZeroClearsSavedComponent() throws {
        let data = QuoteDocumentStub.fixture(status: "DRAFT", total: "120.00", empty: false, invoiced: false)
        let json = String(decoding: data, as: UTF8.self).replacingOccurrences(
            of: #""description":"Tire""#, with: #""description":"Tire","customerFetPerUnit":"3.25""#)
        let source = try JSONDecoder().decode(Sale.self, from: Data(json.utf8))
        let quote = QuoteStore()
        quote.seed(from: source, customer: QuoteCustomer(summary: source.customer))
        let line = try XCTUnwrap(quote.lines.first)
        XCTAssertEqual(line.customerFetText, "3.25")
        XCTAssertEqual(try quote.saleInput().lines.first?.customerFetPerUnit, Decimal(string: "3.25"))
        quote.updateCustomerFet(line.id, text: "4,30")
        XCTAssertEqual(try quote.saleInput().lines.first?.customerFetPerUnit, Decimal(string: "4.30"))
        XCTAssertEqual(quote.subtotal, 120)
        quote.addLine(itemType: "SKU", itemId: "sku", description: "Tire", unitPrice: 120)
        XCTAssertEqual(quote.lines.count, 2)
        XCTAssertEqual(try quote.saleInput().lines.last?.customerFetPerUnit, 0)
        for invalid in ["-1", "12.001", "120.01", "text"] {
            quote.updateCustomerFet(line.id, text: invalid)
            XCTAssertThrowsError(try quote.saleInput())
        }
        quote.lines[0].discount = 0.01
        quote.updateCustomerFet(line.id, text: "120")
        XCTAssertThrowsError(try quote.saleInput())
        quote.updateCustomerFet(line.id, text: "")
        let cleared = try XCTUnwrap(quote.saleInput().lines.first)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(cleared)) as? [String: Any])
        XCTAssertEqual(body["customerFetPerUnit"] as? Int, 0)
    }
}

extension SalesWebActionsTests {
    func testReviewDetectsPaymentChangesAndLaterPagesOfPendingApprovals() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [VoidReviewStub.self]
        let client = APIClient(session: URLSession(configuration: config))
        let changed = try await SaleVoidReview.check(sale(total: "1.00"), client: client)
        XCTAssertEqual(changed, .changed)
        let pending = try await SaleVoidReview.check(sale(), client: client)
        XCTAssertEqual(pending, .pending("J. Smith"))
        let request = try await SalesAPI(client: client).voidSale(id: "sale-1", reason: " Testing ", server: Server.baseURLString)
        guard case let .approval(reference) = request else { return XCTFail("Expected an approval") }
        XCTAssertEqual(reference.id, "request-1")
        let paid = try JSONDecoder().decode(Sale.self, from: VoidReviewStub.paidFixture)
        let blocked = try await SaleVoidReview.check(paid, client: client)
        XCTAssertEqual(blocked, .hasPayments)
    }

    func testEditingInteractionsClearsDetailsAndPreservesPreciseTimestamp() throws {
        let date = "2026-12-29T16:00:05.123Z"
        let interaction = CustomerInteraction(id: "i", customerId: "c", type: "VISIT", summary: "Old", body: "Details",
                                              occurredAt: date, createdById: nil, createdByName: nil, createdAt: date)
        let record = CustomerRelationshipRecord.interaction(interaction)
        let stamp = try XCTUnwrap(AppFormat.date(date))
        XCTAssertEqual(record.path, "/crm/interactions")
        XCTAssertNil(record.patch(title: " ", details: "", date: stamp, option: "CALL"))
        XCTAssertNil(record.patch(title: "New", details: "", date: stamp, option: "UNKNOWN"))
        XCTAssertEqual(record.patch(title: "  New ", details: "", date: stamp, option: "CALL"),
                       ["summary": .string("New"), "body": .null, "type": .string("CALL"), "occurredAt": .string(date)])
    }

    func testEditingFollowUpsUnassignsWithoutChangingCompletion() throws {
        let data = Data("""
        {"id":"f","customerId":"c","title":"Old","note":"Assigned","status":"DONE","assignedToId":"u",
         "dueAt":"2026-12-29T16:00:00Z","createdAt":"2026-12-28T16:00:00Z","updatedAt":"2026-12-29T16:00:00Z"}
        """.utf8)
        let record = CustomerRelationshipRecord.followUp(try JSONDecoder().decode(CustomerFollowUp.self, from: data))
        let date = try XCTUnwrap(AppFormat.date("2026-12-30T18:00:00Z"))
        XCTAssertEqual(record.path, "/crm/follow-ups")
        let patch = try XCTUnwrap(record.patch(title: " Updated ", details: " ", date: date, option: ""))
        XCTAssertEqual(patch, ["title": .string("Updated"), "dueAt": .string("2026-12-30T18:00:00Z"),
                               "assignedToId": .null, "note": .null])
        XCTAssertNil(patch["status"])
        XCTAssertTrue(CustomerFollowUpFilter.overdue.overdueOnly == true)
        XCTAssertNil(CustomerFollowUpFilter.overdue.status)
        XCTAssertEqual(CustomerFollowUpFilter.cancelled.status, "CANCELLED")
        XCTAssertNil(CustomerFollowUpFilter.done.overdueOnly)
    }
}

private final class VoidReviewStub: URLProtocol {
    static var paidFixture: Data {
        let json = String(decoding: QuoteDocumentStub.fixture(
            status: "INVOICED", total: "120.00", empty: false, invoiced: true
        ), as: UTF8.self)
        return Data(json.replacingOccurrences(of: "sale-1", with: "sale-2")
            .replacingOccurrences(of: #""inv""#, with: #""paid-invoice""#).utf8)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
        else { return }
        let data: Data
        switch (request.httpMethod, url.path) {
        case ("GET", "/api/sales/sale-1"):
            data = QuoteDocumentStub.fixture(status: "INVOICED", total: "120.00", empty: false, invoiced: true)
        case ("GET", "/api/sales/sale-2"):
            data = Self.paidFixture
        case ("GET", "/api/invoices/inv/payments"):
            data = Data("[]".utf8)
        case ("GET", "/api/invoices/paid-invoice/payments"):
            data = Data(#"[{"id":"p","amount":"12.00","status":"SETTLED"}]"#.utf8)
        case ("GET", "/api/approvals"):
            let page = url.query?.contains("page=2") == true ? 2 : 1
            let sale = page == 2 ? "sale-1" : "another-sale"
            data = Data("""
            {"items":[{"id":"a","action":"sale.void","entityId":"\(sale)","status":"PENDING",
             "requestedById":"u","requestedBy":{"id":"u","fullName":"J. Smith","email":"staff@example.invalid"},
             "requestedAt":"2026-12-29T16:00:00Z"}],"total":2,"pageSize":1,"page":\(page)}
            """.utf8)
        case ("POST", "/api/sales/sale-1/void"):
            data = Data(#"{"approvalRequest":{"id":"request-1"}}"#.utf8)
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

extension SalesWebActionsTests {
    func testCompleteRefreshPrunesMissingSalesOnlyAfterLastPage() throws {
        let a = try row("a")
        let b = try row("b")
        var selection = SalesSelection()
        selection.select([a, b])
        selection.refresh([a])
        XCTAssertEqual(selection.count, 2)
        selection.refresh([a], complete: true)
        XCTAssertEqual(selection.ids, ["a"])
    }

    func testHandoffShortcutSkipsCompletedRowsAndDisambiguatesDuplicateSKUs() throws {
        let raw = """
        {"id":"order","customerId":"c","customer":{"id":"c","name":"Fleet"},"status":"PENDING","location":"A",
         "fulfillment":"PICKUP","subtotal":"10","total":"10","createdAt":"2026-12-14","handoffVersion":2,
         "lines":[{"id":"b","skuId":"Q","sku":{"sku":"QR"},"description":"Tire","qty":6,"unitPrice":"1","lineTotal":"6","handedOverQty":2},
                  {"id":"a","skuId":"Q","sku":{"sku":"QR"},"description":"Tire","qty":4,"unitPrice":"1","lineTotal":"4","handedOverQty":4}]}
        """
        let order = try JSONDecoder().decode(ShopOrderOperations.self, from: Data(raw.utf8))
        XCTAssertEqual(order.lineNames, ["a": "QR · #1", "b": "QR · #2"])
        XCTAssertEqual(order.remainingQuantities, ["b": "4"])
    }

    func testSubstitutionReplayCannotRestoreRevokedConsentOrReopenOrder() throws {
        func view(_ version: Int, closed: Bool = false, id: String = "o") throws -> ShopSubstitutions {
            let line = """
            {"originalSkuId":"A","qty":1,"originalSku":{"id":"A","sku":"A","brand":"A","model":"A","size":"10"},
            "expectedVersion":"v\(version)","candidates":[],"state":{"action":"\(version == 2 ? "REVOKE" : "AUTHORIZE")",
            "version":\(version),"reason":"test","evidence":"test","changedAt":"2026-12-29"},"orderLineId":
            """
            let data = """
            {"orderId":"\(id)","businessDate":"2026-12-29","editable":\(!closed),"readOnlyReason":\(closed ? "\"CLOSED\"" : "null"),
             "lines":[\(line)"left"},\(line)"right"}]}
            """
            return try JSONDecoder().decode(ShopSubstitutions.self, from: Data(data.utf8))
        }
        let snapshot = try view(2)
        let replay = snapshot.merging(try view(1, closed: true), savedID: "left")
        XCTAssertEqual(replay.lines.first?.state?.action, "REVOKE")
        XCTAssertFalse(replay.editable)
        let saved = replay.merging(try view(3), savedID: "right")
        XCTAssertFalse(saved.editable)
        XCTAssertEqual(saved.lines.map(\.expectedVersion), ["v2", "v3"])
        XCTAssertEqual(saved.merging(try view(4, id: "other")).lines.map(\.expectedVersion), ["v2", "v3"])
    }

    func testInquiryQuoteValidatesDeliveryAndWarehousePickupZone() throws {
        func inquiry(_ method: String) throws -> ShopInquiry {
            let raw = """
            {"id":"i","ref":"IN","status":"OPEN","fulfillment":"\(method)","createdAt":"2026-12-29",
             "contact":{"name":"Buyer","email":"","phone":""},"lines":[]}
            """
            return try JSONDecoder().decode(ShopInquiry.self, from: Data(raw.utf8))
        }
        let local = ShopInquiry.Warehouse(code: "A", displayName: "A", pickup: true, delivery: true, pickupTimeZone: "America/New_York")
        let remote = ShopInquiry.Warehouse(code: "B", displayName: "B", pickup: true, delivery: true, pickupTimeZone: nil)
        let delivery = try inquiry("DELIVERY")
        var fields = ["address": " 123 Main ", "city": "Atlanta", "state": "ga", "postalCode": "30301", "unknown": "unsafe"]
        let input = try XCTUnwrap(delivery.orderInput(warehouse: local, address: fields, pickup: nil))
        XCTAssertEqual(input["deliveryAddress"], .object(["address": .string("123 Main"), "address2": .string(""),
            "city": .string("Atlanta"), "state": .string("GA"), "postalCode": .string("30301")]))
        fields["postalCode"] = "123"
        XCTAssertNil(delivery.orderInput(warehouse: local, address: fields, pickup: nil))
        let pickup = try inquiry("PICKUP")
        XCTAssertNotNil(pickup.orderInput(warehouse: remote, address: [:], pickup: nil))
        XCTAssertNil(pickup.orderInput(warehouse: remote, address: [:], pickup: Date()))
        XCTAssertNotNil(pickup.orderInput(warehouse: local, address: [:], pickup: Date())?["pickupAt"])
    }

    func testLiveReturnEstimateHandlesExchangeFeesAndFreeWarranty() throws {
        let original = Returnable(saleId: "s", saleRef: nil, saleStatus: "PAID", taxRate: 0.07, originalPaymentMethodId: nil,
            originalPaymentMethodName: nil, lines: [.init(saleLineId: "line", skuId: "A", description: "Tire", unitPrice: 10.50,
                qtySold: 2, qtyAlreadyReturned: 1, qtyRemaining: 1)], customerId: "c", remainingDeliveryFee: 5)
        var options = ReturnOptions()
        options.type = "EXCHANGE"
        options.delivery = "1"
        options.fees = "2.05"
        options.replacements = [.init(id: "B", title: "Tire B", price: "10.00", canEdit: false)]
        let qty = ["line": 1]
        let exchange = try XCTUnwrap(options.estimate(for: original, quantities: qty))
        XCTAssertEqual(exchange.tax, Decimal(81) / 100)
        XCTAssertEqual(exchange.refund, Decimal(1026) / 100)
        XCTAssertEqual(exchange.net, Decimal(44) / 100)
        options.type = "WARRANTY"
        options.warrantyReplace = true
        let warranty = try XCTUnwrap(options.estimate(for: original, quantities: qty))
        XCTAssertEqual(warranty.refund, 0)
        XCTAssertEqual(warranty.replacement, 0)
        let draft = options.input(for: original, quantities: qty, refund: "STORE_CREDIT", tender: nil, reason: nil, notes: nil)
        XCTAssertEqual(draft?.lines.first?.inventoryDisposition, "SCRAP")
        XCTAssertNil(options.estimate(for: original, quantities: ["line": 2]))
    }
}
