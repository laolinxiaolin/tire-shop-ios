import XCTest
@testable import TireShop

final class WarehouseReceivingTests: XCTestCase {
    private func delivery(_ status: String = "ARRIVED", contract: Bool = false, version: String = "v1",
                          includeLines: Bool = true, costs: Bool = false) throws -> WarehouseDelivery {
        let prices = costs ? #","unitCost":"13.75","landedUnitCost":"14.52""# : ""
        let line = """
        {"id":"l1","sku":{"sku":"S1","size":"235/60R18"},"qty":40,"legacyReceivedQty":35\(prices)}
        """
        let json = """
        {"id":"abc","location":"W1","status":"\(status)","updatedAt":"\(version)",
         "supplier":{"name":"Supplier"},"contractLinked":\(contract),"attachments":[{"id":"a1","filename":"manifest.pdf"}],
         "lines":[\(includeLines ? line : "")]}
        """
        return try JSONDecoder().decode(WarehouseDelivery.self, from: Data(json.utf8))
    }

    func testReceiptMatchesManifestAndWebRetryKey() throws {
        let delivery = try delivery()
        XCTAssertEqual(delivery.total, 40)
        XCTAssertNil(delivery.lines.first?.unitCost)
        XCTAssertEqual(delivery.attachments.first?.filename, "manifest.pdf")
        let receipt = try XCTUnwrap(delivery.receipt(warehouse: "W1", permitted: true))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(receipt)) as? [String: String])
        XCTAssertEqual(object, ["requestId": "warehouse-abc-v1", "expectedContainerUpdatedAt": "v1"])
        XCTAssertEqual(receipt, delivery.receipt(warehouse: "W1", permitted: true))
        XCTAssertNil(delivery.receipt(warehouse: "W2", permitted: true))
        XCTAssertNil(delivery.receipt(warehouse: "W1", permitted: false))
    }

    func testContractUnarrivedAndEmptyShipmentsCannotBeReceived() throws {
        for row in try [delivery("IN_TRANSIT"), delivery("ORDERED"), delivery("RECEIVED"), delivery("DRAFT"),
                        delivery("CANCELLED"), delivery(contract: true), delivery(version: ""), delivery(includeLines: false)] {
            XCTAssertNil(row.receipt(warehouse: "W1", permitted: true))
        }
        XCTAssertFalse(try delivery("DRAFT").belongs(to: "W1"))
        XCTAssertFalse(try delivery("CANCELLED").belongs(to: "W1"))
    }

    func testReopenedManifestUsesOriginalQuantitiesAndUnitCost() throws {
        let received = try delivery("RECEIVED", costs: true)
        XCTAssertEqual(received.total, 35)
        XCTAssertEqual(received.lines.first?.cost(received: received.received, visible: true), "14.52")
        XCTAssertNil(received.lines.first?.cost(received: received.received, visible: false))
        let reopened = try delivery(costs: true)
        XCTAssertEqual(reopened.total, 40)
        XCTAssertEqual(reopened.lines.first?.cost(received: reopened.received, visible: true), "13.75")
        XCTAssertNil(reopened.lines.first?.cost(received: reopened.received, visible: false))
    }
}
