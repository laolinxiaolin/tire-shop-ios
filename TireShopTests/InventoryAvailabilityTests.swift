import XCTest
@testable import TireShop

final class InventoryAvailabilityTests: XCTestCase {
    func testWarehouseValuationRoundsEachBookRowAndNeverSubstitutesCatalogCost() throws {
        var first = stock("ONE", onHand: 1, reserved: 0)
        var last = stock("TWO", onHand: 1, reserved: 1)
        first["unitCost"] = "1.0050"
        last["unitCost"] = "2.0050"
        let tire = try sku("a", inventory: [first, last])
        XCTAssertEqual(InventoryTotals.subtotal([tire], location: "ONE").costValue, 1.01)
        XCTAssertEqual(InventoryTotals.subtotal([tire], location: nil).costValue, 3.02)
        XCTAssertEqual(InventoryValuation.variance(before: 1, after: 2, unitCost: "0.0050"), 0)
        XCTAssertNil(tire.unitCost(at: "THREE"))
        last["unitCost"] = NSNull()
        let hidden = try sku("a", inventory: [first, last])
        XCTAssertNil(hidden.unitCost(at: "TWO"))
        XCTAssertNil(InventoryTotals.subtotal([hidden], location: nil).costValue)
        XCTAssertEqual(InventoryTotals.subtotal([hidden], location: "ONE").costValue, 1.01)
    }

    func testSubtotalsSeparateLoadedRangesSelectedRowsAndAllMatches() throws {
        let first = try sku("a", inventory: [stock("MAIN", onHand: 2, reserved: 1), stock("OTHER", onHand: 8, reserved: 2)])
        let second = try sku("b", inventory: [stock("MAIN", onHand: 5, reserved: 2)])
        let third = try sku("c", inventory: [stock("MAIN", onHand: 1, reserved: 0)])
        XCTAssertTrue(first.isLowStock(at: "MAIN"))
        XCTAssertFalse(first.isLowStock(at: nil))
        let matching = InventoryTotals(skus: 8, units: 15, reserved: 3, available: 12,
                                       costValue: 1200, retailValue: 1875, location: "MAIN")
        let result = InventoryBreakdown(items: [first, second, third], pageSize: 2, location: "MAIN",
                                        selected: ["a", "c", "not-loaded"], matching: matching)
        XCTAssertEqual(result.matching, matching)
        XCTAssertEqual(result.selection, .init(skus: 2, units: 3, reserved: 1, available: 2,
                                              costValue: 240, retailValue: 375, location: "MAIN"))
        XCTAssertEqual(result.ranges.map(\.id), [1, 3])
        XCTAssertEqual(result.ranges.map(\.lastRow), [2, 3])
        XCTAssertEqual(result.ranges.map(\.total.units), [7, 1])
        XCTAssertEqual(InventoryTotals.subtotal([first, second], location: nil).units, 15)
        let empty = InventoryBreakdown(items: [], pageSize: 0, location: nil, selected: [], matching: nil)
        XCTAssertTrue(empty.ranges.isEmpty)
        XCTAssertNil(empty.selection)
    }

    func testExcessReservationsDoNotHideAnotherTiresSellableStock() throws {
        let overreserved = try sku("a", inventory: [stock("MAIN", onHand: 2, reserved: 6)])
        let sellable = try sku("b", inventory: [stock("MAIN", onHand: 5, reserved: 0)])
        let summary = InventoryAvailability.summary(items: [overreserved, sellable], location: "MAIN", hasMorePages: false)

        XCTAssertEqual(InventoryAvailability.quantity(for: overreserved, location: "MAIN"), 0)
        XCTAssertEqual(InventoryAvailability.quantity(for: sellable, location: "MAIN"), 5)
        XCTAssertEqual(summary.quantity, 5)
    }

    func testWarehouseScopeClampsEachStockRowBeforeSumming() throws {
        let tire = try sku("a", inventory: [stock("MAIN", onHand: 2, reserved: 6), stock("OTHER", onHand: 5, reserved: 1)])

        XCTAssertEqual(InventoryAvailability.quantity(for: tire, location: "MAIN"), 0)
        XCTAssertEqual(InventoryAvailability.quantity(for: tire, location: "OTHER"), 4)
        XCTAssertEqual(InventoryAvailability.quantity(for: tire, location: "MISSING"), 0)
        XCTAssertEqual(InventoryAvailability.quantity(for: tire, location: nil), 4)
    }

    func testPartialSummaryBecomesCompleteAfterRemainingItemsLoad() throws {
        let firstPage = [try sku("a", inventory: [stock("MAIN", onHand: 5, reserved: 1)])]
        let partial = InventoryAvailability.summary(items: firstPage, location: "MAIN", hasMorePages: true)
        XCTAssertEqual(partial.quantity, 4)
        XCTAssertEqual(partial.title, "Available in loaded items")

        let allItems = firstPage + [try sku("b", inventory: [stock("MAIN", onHand: 8, reserved: 2)])]
        let complete = InventoryAvailability.summary(items: allItems, location: "MAIN", hasMorePages: false)
        XCTAssertEqual(complete.quantity, 10)
        XCTAssertEqual(complete.title, "Available inventory")
    }

    @MainActor
    func testInventoryPagesReplaceOverlapAndRecalculateWarehouseTotals() async throws {
        let original = try sku("a", inventory: [stock("MAIN", onHand: 5, reserved: 1)])
        let updated = try sku("a", inventory: [
            stock("MAIN", onHand: 8, reserved: 3), stock("OTHER", onHand: 15, reserved: 1)
        ])
        let other = try sku("b", inventory: [stock("MAIN", onHand: 4, reserved: 1)])
        let store = InventoryListStore(forQuote: false) { _, page, size in
            XCTAssertEqual(size, 100)
            return InventorySkuPage(items: page == 1 ? [original, original] : [updated, other],
                                    total: 3, page: page, pageSize: 2, totals: nil)
        }

        await store.reload(scope: request(location: "MAIN"))
        XCTAssertEqual(store.items.count, 1)
        XCTAssertEqual(store.totals?.units, 5)
        XCTAssertTrue(store.hasMore)
        await store.loadMore()
        XCTAssertEqual(store.items, [updated, other])
        XCTAssertEqual(store.totals, InventoryTotals(skus: 2, units: 12, reserved: 4, available: 8,
                                                   costValue: 960, retailValue: 1500, location: "MAIN"))
        XCTAssertFalse(store.hasMore)
    }

    @MainActor
    func testServerTotalsPersistAcrossPagesAndResetWithWarehouse() async throws {
        let server = InventoryTotals(skus: 2, units: 15, reserved: 0, available: 15,
                                     costValue: 1200, retailValue: 1875, location: "MAIN")
        let row = try sku("a", inventory: [stock("OTHER", onHand: 6, reserved: 0)])
        let store = InventoryListStore(forQuote: false) { request, page, _ in
            let totals = request.location == "MAIN" && page == 1 ? server : nil
            return InventorySkuPage(items: [row], total: 2, page: page, pageSize: 1, totals: totals)
        }

        await store.reload(scope: request(location: "MAIN"))
        await store.loadMore()
        XCTAssertEqual(store.totals, server)
        await store.reload(scope: request(location: "OTHER"))
        XCTAssertNil(store.serverTotals)
        XCTAssertEqual(store.totals?.units, 6)
        XCTAssertEqual(store.totals?.location, "OTHER")
    }

    @MainActor
    func testQuoteCatalogUpdatesAvailabilityAndPriceCandidatesAsPagesAndCustomersChange() async throws {
        let first = try sku("b", inventory: [stock("MAIN", onHand: 2, reserved: 6)])
        let second = try sku("a", inventory: [stock("MAIN", onHand: 8, reserved: 2)])
        let store = InventoryListStore(forQuote: true) { _, page, _ in
            InventorySkuPage(items: [page == 1 ? first : second], total: 2, page: page, pageSize: 1, totals: nil)
        }

        await store.reload(scope: request(location: "MAIN"))
        XCTAssertEqual(store.quoteAvailability?.quantity, 0)
        XCTAssertEqual(store.priceRequest(customerID: "buyer").skuIds, ["b"])
        await store.loadMore()
        XCTAssertEqual(store.quoteAvailability?.quantity, 6)
        XCTAssertEqual(store.priceRequest(customerID: "buyer").skuIds, ["a", "b"])
        XCTAssertEqual(store.priceRequest(customerID: "next").customerId, "next")
        XCTAssertTrue(store.priceRequest(customerID: nil).skuIds.isEmpty)
        await store.reload(scope: request(location: "OTHER"))
        XCTAssertEqual(store.quoteAvailability?.quantity, 0)
        XCTAssertEqual(store.priceRequest(customerID: "next").skuIds, ["b"])
    }

    private func request(location: String) -> InventoryListRequest {
        InventoryListRequest(q: nil, category: nil, position: nil, brand: nil, sortBy: nil,
                             sortOrder: nil, inStock: true, location: location)
    }

    private func stock(_ location: String, onHand: Int, reserved: Int) -> [String: Any] {
        ["id": location, "location": location, "qtyOnHand": onHand, "qtyReserved": reserved, "unitCost": "80.00"]
    }

    private func sku(_ id: String, inventory: [[String: Any]]) throws -> TireSku {
        let json: [String: Any] = [
            "id": id, "sku": id, "brand": "Example", "model": "Road", "size": "225/65R17",
            "category": "PCR", "position": "ALL_POSITION", "priceRetail": "125.00", "priceCost": "80.00",
            "reorderPoint": 2, "active": true, "inventory": inventory
        ]
        return try JSONDecoder().decode(TireSku.self, from: JSONSerialization.data(withJSONObject: json))
    }
}
