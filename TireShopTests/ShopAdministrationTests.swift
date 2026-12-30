import XCTest
@testable import TireShop

final class ShopAdministrationTests: XCTestCase {
    func testContactAssignmentPatchPreservesUneditedFieldsAndSendsPreviousMembership() {
        let contact = ShopDirectory.Contact(id: "person", name: "Staff", email: "staff@example.com", phone: "123",
                                            published: true, warehouseIds: ["A","B"])
        var draft = DirectoryDraft(warehouse: false, contact: contact)
        XCTAssertTrue(draft.patch.isEmpty)
        draft.assignments.remove("A")
        draft.published = false
        XCTAssertEqual(draft.patch, [
            "published": .bool(false), "warehouseIds": .array([.string("B")]),
            "expectedWarehouseIds": .array([.string("A"),.string("B")])
        ])
    }

    func testWarehouseAddressEditsDoNotReplaceExistingState() {
        let source = ShopDirectory.Location(id: "1", code: "W", name: "Example", address: "123 Main",
            address2: nil, city: nil, state: "TX", postalCode: nil, active: true, published: false, salesContactIds: [])
        var draft = DirectoryDraft(warehouse: true, location: source)
        draft.fields["city"] = "Austin"
        XCTAssertEqual(draft.patch, ["city": .string("Austin")])
        draft.fields["city"] = ""
        draft.fields["address"] = ""
        XCTAssertEqual(draft.patch, ["address": .null, "state": .null])
    }

    func testRetailConfigurationPreservesVersionAndExplicitNullDeliveryFee() throws {
        var config = ShopRetailConfig()
        config.version = 27
        config.warehouses.append(.init(code: "A", displayName: "Warehouse"))
        config.setStatus("BUY", for: ["1","2"])
        config.setStatus("INQUIRY", for: ["1"])
        XCTAssertEqual(config.products.count, 2)
        let options = ShopRetailOptions(skus: [.init(id: "2", sku: "Test", brand: "Test", model: "A", size: "R22",
                                                    priceRetail: "0", active: true, storefrontVisible: true)],
                                        warehouses: [], customers: [], onlinePaymentReady: false)
        XCTAssertTrue(config.blockedProducts(in: options).isEmpty)
        config.enabled = true
        XCTAssertEqual(config.blockedProducts(in: options), ["2"])
        let data = try JSONEncoder().encode(config)
        let roundTrip = try JSONDecoder().decode(ShopRetailConfig.self, from: data)
        XCTAssertEqual(roundTrip, config)
        XCTAssertEqual(roundTrip.warehouses.first?.deliveryFee, .null)
    }

    func testPostedDepositProtectsInquiryClosureAndDuplicateCollection() throws {
        let raw = """
        {"id":"1","ref":"I-1","createdAt":"2026-12-14","status":"OPEN","fulfillment":"PICKUP",
        "contact":{"name":"Buyer","phone":"123","email":"test@example.com"},"lines":[],
        "depositRequiredAmount":"100","depositReceipt":{"ref":"rc-1","status":"POSTED","retailDepositAmount":"100"}}
        """
        let record = try JSONDecoder().decode(ShopInquiry.self, from: Data(raw.utf8))
        XCTAssertFalse(record.collectable)
        XCTAssertTrue(record.refundable)
        XCTAssertFalse(record.permits("CLOSED"))
        XCTAssertFalse(record.permits("CONVERTED"))
        XCTAssertTrue(record.permits("CONTACTED"))
    }

    func testHandoffReversalUsesNativeLineIDAndEarlierCorrections() throws {
        let raw = """
        {"id":"1","customerId":"2","customer":{"id":"2","name":"Buyer"},"status":"CONFIRMED","location":"A",
         "fulfillment":"PICKUP","subtotal":"12","total":"12","createdAt":"2026-12-14","handoffVersion":2,
         "lines":[{"id":"L","skuId":"Q","description":"Test","qty":12,"unitPrice":"1","lineTotal":"12","handedOverQty":5}],
         "handoffs":[{"id":"H","kind":"HANDOFF","createdAt":"2026-12-14","lines":[{"orderLineId":"L","qty":4}]},
         {"id":"C","kind":"CORRECTION","originalId":"H","createdAt":"2026-12-14","lines":[{"orderLineId":"L","qty":-1}]}]}
        """
        let operations = try JSONDecoder().decode(ShopOrderOperations.self, from: Data(raw.utf8))
        let line = try XCTUnwrap(operations.order.lines.first)
        let original = try XCTUnwrap(operations.facts.handoffs?.first)
        XCTAssertEqual(operations.limit(line, kind: "CORRECTION", original: original), 3)
        XCTAssertEqual(operations.limit(line, kind: "HANDOFF", original: nil), 7)
    }
}
