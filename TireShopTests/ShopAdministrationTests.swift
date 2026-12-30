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

extension ShopAdministrationTests {
    private func shopOrder(_ fields: [String: Any] = [:]) throws -> ShopOrderOperations {
        var json: [String: Any] = [
            "id": "1", "customerId": "2", "customer": ["id": "2", "name": "Buyer"], "status": "CONFIRMED",
            "location": "A", "fulfillment": "PICKUP", "subtotal": "12", "total": "12", "createdAt": "2026-12-14",
            "handoffVersion": 2, "handoffState": "OPEN", "lines": [], "retailIdempotencyKey": "KEY",
            "saleId": "S", "sale": ["id": "S", "status": "INVOICED"], "retailPaymentMethod": "PAY_ON_FULFILLMENT"
        ]
        json.merge(fields) { _, update in update }
        return try JSONDecoder().decode(ShopOrderOperations.self, from: JSONSerialization.data(withJSONObject: json))
    }

    func testWarehouseOrderPreparationAndReadOnlyHandoffs() throws {
        let row = try shopOrder(["canHandoff": true, "canCorrect": true, "canReconcile": true, "canConfirmPickup": true,
                                 "retailPickupAt": "2026-12-15T09:00:00Z", "retailPickupStatus": "REQUESTED"])
        XCTAssertTrue(row.permitsUpdate("fulfillment", payload: ["status": "PROCESSING"], local: true))
        XCTAssertFalse(row.permitsUpdate("fulfillment", payload: ["status": "READY_FOR_PICKUP"], local: true))
        let pickup = ["pickupAt": "2026-12-15T09:00:00Z"]
        XCTAssertFalse(row.permitsUpdate("pickup-confirmation", payload: pickup, local: true))
        XCTAssertTrue(row.permitsUpdate("pickup-confirmation", payload: pickup, local: false))
        for kind in ["HANDOFF", "CORRECTION", "RECONCILIATION"] {
            XCTAssertFalse(row.permitsHandoff(kind, local: true))
        }
        XCTAssertFalse(row.permitsHandoff("HANDOFF", local: false))
        XCTAssertTrue(try shopOrder(["canHandoff": true]).permitsHandoff("HANDOFF", local: false))
        let pending = try shopOrder(["status": "PENDING"])
        XCTAssertTrue(pending.permitsUpdate("pickup-written-hold", payload: ["note": "Approved"], local: false))
        XCTAssertFalse(pending.permitsUpdate("pickup-written-hold", payload: ["note": "Approved"], local: true))
    }

    func testPaymentReadinessAndExpiredOrInactiveOrders() throws {
        let online = try shopOrder(["retailPaymentMethod": "ONLINE", "paidAt": "2026-12-13"])
        XCTAssertEqual(online.confirmationBlock, .checkout)
        XCTAssertEqual(online.preparationTargets, ["PROCESSING"])
        let paid = try shopOrder(["retailPaymentMethod": "ONLINE", "retailFulfillmentPaymentReady": true])
        XCTAssertEqual(paid.preparationTargets, ["PROCESSING", "READY_FOR_PICKUP"])
        XCTAssertEqual(try shopOrder(["fulfillment": "FREIGHT"]).preparationTargets, ["PROCESSING"])
        XCTAssertEqual(try shopOrder(["fulfillment": "DELIVERY"]).preparationTargets, ["PROCESSING", "SHIPPED"])
        XCTAssertEqual(try shopOrder(["storefrontPrepaid": true]).confirmationBlock, .checkout)
        XCTAssertEqual(try shopOrder(["retailStripeSessionId": "session"]).confirmationBlock, .checkout)
        let inactive = try shopOrder(["warehouseActive": false])
        XCTAssertEqual(inactive.confirmationBlock, .inactive)
        XCTAssertEqual(inactive.preparationTargets, [])
        let expired = try shopOrder(["handoffBlockReason": "PICKUP_EXPIRED"])
        XCTAssertEqual(expired.confirmationBlock, .expired)
        XCTAssertFalse(expired.pickupPayment)
        XCTAssertTrue(try shopOrder().pickupPayment)
        XCTAssertEqual(expired.preparationTargets, [])
        XCTAssertNil(expired.reservationDeadline)
    }

    func testOrderTotalsUseTaxSnapshotAndSeparateActiveCardQuote() throws {
        XCTAssertNil(try shopOrder().tax)
        XCTAssertEqual(try shopOrder(["taxAmount": "0"]).tax, 0)
        let legacy = try shopOrder(["taxAmount": "2.17", "deliveryFee": "0"])
        XCTAssertEqual(legacy.tax, 2.17)
        XCTAssertNil(legacy.taxPercentage)
        XCTAssertNil(legacy.deliveryFee)
        let fields = ["retailPaymentMethod": "ONLINE", "retailCardSurcharge": "12.34", "deliveryFee": "75"]
        XCTAssertEqual(try shopOrder(fields).deliveryFee, "75")
        XCTAssertEqual(try shopOrder(fields).quotedCardFee, "12.34")
        XCTAssertNil(try shopOrder(fields.merging(["fulfillmentStatus": "EXPIRED"]) { _, new in new }).quotedCardFee)
    }
}
