import XCTest
@testable import TireShop

final class InventoryOperationsTests: XCTestCase {
    private func makeClient() -> APIClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [InventoryOperationsProtocol.self]
        return APIClient(session: URLSession(configuration: config))
    }

    @MainActor
    func testInitialResponseIsUsedOnceAndOnlyAtTheDefaultWarehouse() async throws {
        let catalog = InventoryFirstLoad(client: makeClient())
        var scope = InventoryListRequest(q: nil, category: nil, position: nil, brand: nil, sortBy: nil,
                                         sortOrder: nil, inStock: true, location: nil)
        let active = try await catalog.prepare(scope)
        scope.location = active.first(where: \.isDefault)?.code
        XCTAssertEqual(scope.location, "WEST")
        let page = try await catalog.load(scope, page: 1, size: 100)
        XCTAssertEqual(page.warehouses?.count, 2)
        let refresh = try await catalog.load(scope, page: 1, size: 100)
        XCTAssertNil(refresh.warehouses)
        _ = try await catalog.prepare(scope)
        scope.location = "MAIN"
        let changed = try await catalog.load(scope, page: 1, size: 100)
        XCTAssertNil(changed.warehouses)
    }

    func testPurchasingChangeRequiresReasonNewStatusAndVersion() throws {
        let invalid = ["", "\n ", String(repeating: "🛞", count: 251)]
        for reason in invalid {
            XCTAssertNil(SkuPurchasingChange(current: "NORMAL", next: "STOPPED", version: 1, reason: reason))
        }
        XCTAssertNil(SkuPurchasingChange(current: "NORMAL", next: "NORMAL", version: 1, reason: "same"))
        XCTAssertNil(SkuPurchasingChange(current: "STOPPED", next: "NORMAL", version: 0, reason: "reset"))
        let value = try XCTUnwrap(SkuPurchasingChange(current: "STOPPED", next: "NORMAL", version: 31, reason: "  reapproved  "))
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
        XCTAssertEqual(fields["reason"] as? String, "reapproved")
        XCTAssertEqual(fields["expectedVersion"] as? Int, 31)
        XCTAssertEqual(fields["purchasingStatus"] as? String, "NORMAL")
    }

    func testPurchasingMutationDecodesProjectionAndDeletionSeparatesBlockedSKUs() async throws {
        let api = InventoryAPI(client: makeClient())
        let change = try XCTUnwrap(SkuPurchasingChange(current: "NORMAL", next: "STOPPED", version: 3, reason: "no supply"))
        let saved = try await api.changePurchasing("sku-a", input: change, server: Server.baseURLString)
        XCTAssertEqual(saved.purchasingStatusVersion, 4)
        XCTAssertEqual(saved.purchasingStatus, "STOPPED")
        let response = try await api.deleteSkus(ids: ["sku-a", "sku-b"], server: Server.baseURLString)
        XCTAssertEqual(response.deleted, 1)
        XCTAssertEqual(response.blocked.map(\.id), ["sku-a"])
        XCTAssertEqual(response.blocked.first?.reason, "has history")
    }

    func testUnreadCountsExcludePinnedTabsAndUnpaidPrepaidOrders() {
        let counts = ShopUnreadCounts(orders: 2, inquiries: 5)
        XCTAssertEqual(counts.moreCount(pinned: []), 7)
        XCTAssertEqual(counts.moreCount(pinned: ["orders"]), 5)
        XCTAssertEqual(counts.moreCount(pinned: ["orders", "retailInquiries"]), 0)
        XCTAssertEqual(counts.count(for: "dashboard"), 0)
        XCTAssertFalse(ShopUnreadCounts.isPlaced(prepaid: true, paidAt: nil))
        XCTAssertTrue(ShopUnreadCounts.isPlaced(prepaid: false, paidAt: nil))
        XCTAssertTrue(ShopUnreadCounts.isPlaced(prepaid: true, paidAt: "2026-12-25T13:00:00Z"))
    }

    func testPickupReservationHonorsRequiredNoticeAndLatestDeadline() throws {
        func decode(_ deadline: String) throws -> ShopOrderOperations {
            let json = """
            {"id":"O","customerId":"C","customer":{"id":"C","name":"Customer"},"status":"PENDING","location":"WEST",
             "fulfillment":"PICKUP","subtotal":"12","total":"12","createdAt":"2026-12-01","lines":[],
             "retailIdempotencyKey":"KEY","retailPaymentMethod":"PAY_ON_FULFILLMENT","retailReservationNoticeRequired":true,
             "retailReservationNoticeDeadline":\(deadline),"retailPickupTimeZone":"America/Denver",
             "reservationExpiresAt":"2026-12-21T20:00:00Z","retailWrittenHoldUntil":"2026-12-24T20:00:00Z"}
            """
            return try JSONDecoder().decode(ShopOrderOperations.self, from: Data(json.utf8))
        }
        let pending = try decode("null")
        XCTAssertTrue(pending.canHold)
        XCTAssertTrue(pending.needsNotice)
        XCTAssertNil(pending.reservationDeadline)
        let notified = try decode("\"2026-12-22T16:00:00Z\"")
        XCTAssertEqual(notified.pickupZone.identifier, "America/Denver")
        XCTAssertEqual(notified.reservationDeadline, AppFormat.date("2026-12-24T20:00:00Z"))
    }
}

private final class InventoryOperationsProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else { return }
        let body: String
        switch (request.httpMethod, url.path) {
        case ("GET", "/api/inventory/skus/initial") where url.query?.contains("location=") != true:
            body = """
            {"items":[],"total":0,"page":1,"pageSize":100,"warehouses":[
            {"id":"1","code":"MAIN","name":"Main","active":true,"isDefault":false,"createdAt":"2026-10-01","updatedAt":"2026-10-01"},
            {"id":"2","code":"WEST","name":"West","active":true,"isDefault":true,"createdAt":"2026-10-01","updatedAt":"2026-10-01"}]}
            """
        case ("GET", "/api/inventory/skus") where url.query?.contains("location=") == true:
            body = #"{"items":[],"total":0,"page":1,"pageSize":100}"#
        case ("PATCH", "/api/inventory/skus/sku-a/purchasing-status"):
            body = #"{"id":"sku-a","purchasingStatus":"STOPPED","purchasingStatusVersion":4}"#
        case ("POST", "/api/inventory/skus/delete"):
            body = #"{"deleted":1,"blocked":[{"id":"sku-a","sku":"A","reason":"has history"}]}"#
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
