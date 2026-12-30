import XCTest
@testable import TireShop

final class StockTransferWorkflowTests: XCTestCase {
    private func document(_ status: String = "IN_TRANSIT", received: Int = 2, short: Int = 1,
                          locked: Bool = false, revision: String = #""rev+2""#) throws -> StockTransfer {
        let data = """
        {"id":"t1","fromLocation":"A","toLocation":"B","status":"\(status)",
         "createdAt":"2026-07-11","updatedAt":\(revision),"costSpread":"VALUE","freightLocked":\(locked),
         "lines":[{"id":"l1","skuId":"s1","sku":{"id":"s1","sku":"A-1","brand":"B","model":"M","size":"S"},
                   "qty":8,"receivedQty":\(received),"shortageQty":\(short)}]}
        """
        return try JSONDecoder().decode(StockTransfer.self, from: Data(data.utf8))
    }

    private func rights(_ local: String?, direct: Bool = true, scoped: Bool = true) -> TransferRights {
        TransferRights(local: local, scoped: scoped, view: true, manage: true, directPost: direct,
                       dispatch: true, costs: local == nil)
    }

    private func object<T: Encodable>(_ value: T) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
    }

    func testRedactedDocumentsAndLocationRules() throws {
        let draft = try document("DRAFT")
        XCTAssertNil(draft.freightAmount)
        XCTAssertNil(draft.costs)
        XCTAssertTrue(rights("A").canEdit(draft))
        XCTAssertFalse(rights("B").canRead(draft))
        let locked = try document("DRAFT", locked: true)
        XCTAssertFalse(rights("A").canEdit(locked))
        XCTAssertTrue(rights("A").canDraft(locked))
        let inTransit = try document()
        XCTAssertTrue(rights("B").canReceive(inTransit))
        XCTAssertFalse(rights("B", direct: false).canReceive(inTransit))
        XCTAssertFalse(rights("A").canReceive(inTransit))
        XCTAssertFalse(rights("C").canRead(inTransit))
        XCTAssertFalse(rights(nil).canVoid(inTransit))
        XCTAssertTrue(rights(nil).canVoid(try document("POSTED")))
        XCTAssertFalse(rights("A").canVoid(try document("POSTED")))
    }

    func testRevisionAndRouteChecks() throws {
        let draft = try document("DRAFT")
        let skuIDs = (1...51).map { "sku+\($0)" } + ["sku+1"]
        let route = try XCTUnwrap(TransferRoute(from: "A", to: "B", draft: draft, skuIDs: skuIDs, rights: rights("A")))
        XCTAssertEqual(route.paths.count, 2)
        XCTAssertTrue(route.paths.allSatisfy { $0.contains("expectedUpdatedAt=rev%2B2") })
        XCTAssertEqual(route.paths.map { $0.components(separatedBy: "skuId=").count - 1 }, [50, 1])
        XCTAssertNil(TransferRoute(from: "B", to: "A", draft: draft, skuIDs: skuIDs, rights: rights("A")))
        let post = try XCTUnwrap(TransferDispatch(draft: draft, scoped: true, immediate: false))
        XCTAssertEqual(post.expectedUpdatedAt, "rev+2")
        XCTAssertEqual(post.expectedImmediate, false)
        let legacy = try document("DRAFT", revision: "null")
        XCTAssertNil(TransferDispatch(draft: legacy, scoped: true, immediate: true))
        XCTAssertTrue(try object(XCTUnwrap(TransferDispatch(draft: legacy, scoped: false, immediate: true))).isEmpty)
    }

    func testHiddenTermsNeverOverwriteFreightAndVisibleDueDateCanBeCleared() throws {
        func input(_ freight: Double?) -> StockTransferInput {
            StockTransferInput(fromLocation: "A", toLocation: "B", lines: [.init(skuId: "s1", qty: 3)],
                               costSpread: "VALUE", freightAmount: freight, freightVendorId: "hidden",
                               freightVendorName: nil, freightDueAt: nil, notes: nil, expectedUpdatedAt: "v2")
        }
        let hidden = try object(input(nil))
        XCTAssertFalse(hidden.keys.contains { $0.hasPrefix("freight") })
        XCTAssertNil(hidden["notes"])
        XCTAssertEqual(hidden["expectedUpdatedAt"] as? String, "v2")
        XCTAssertTrue(try object(input(0))["freightDueAt"] is NSNull)
        XCTAssertEqual(TransferTerms.day("2026-07-11"), "2026-07-11")
        XCTAssertEqual(TransferTerms.day("2026-07-11T02:00:00.000Z", timeZone: TimeZone(identifier: "America/New_York")),
                       "2026-07-10")
    }

    func testPartialReceiptsAndShortagesUseSharedRetryKeyAndValidateDelta() throws {
        let row = try document()
        XCTAssertEqual(row.lines.first?.outstanding, 5)
        func entry(_ qty: String, shortage: Bool = false, local: String? = "B", reason: String = "") -> TransferReceipt? {
            TransferReceipt(transfer: row, rights: rights(local), quantities: ["s1": qty],
                            shortage: shortage, explanation: reason)
        }
        for qty in ["", "-1", "0", "1.5", "6", "8", "1e2"] { XCTAssertNil(entry(qty)) }
        let receipt = try XCTUnwrap(entry("2"))
        XCTAssertEqual(receipt.requestId, "web-3")
        XCTAssertTrue(receipt.matches(try document(received: 4), after: row))
        XCTAssertFalse(receipt.matches(try document(short: 3), after: row))
        XCTAssertNil(entry("2", shortage: true, reason: "Broken"))
        XCTAssertNil(entry("2", shortage: true, local: nil, reason: " "))
        let loss = try XCTUnwrap(entry("2", shortage: true, local: nil, reason: " Damaged "))
        XCTAssertEqual(loss.requestId, receipt.requestId)
        XCTAssertEqual(loss.reason, "Damaged")
        XCTAssertTrue(loss.matches(try document(short: 3), after: row))
        XCTAssertFalse(loss.matches(try document(received: 4), after: row))
        XCTAssertNil(try document(received: 8, short: 1).lines.first?.outstanding)
    }
}

extension StockTransferWorkflowTests {
    func testApprovalFreightRedactionAndLegacyZeros() throws {
        func snapshot(_ amount: JSONValue, hidden: JSONValue? = nil, viewer: TransferRights? = nil) -> TransferApprovalSnapshot {
            var fields: [String: JSONValue] = [
                "ref": .string("T1"), "route": .string("A → B"), "totalQty": .number(10),
                "expectedImmediate": .bool(false), "freightAmount": amount, "freightVendor": .string("Carrier"),
                "freightDueAt": .string("2026-12-01"), "costSpread": .string("VALUE")
            ]
            fields["freightRedacted"] = hidden
            return TransferApprovalSnapshot(.object(fields), rights: viewer ?? rights(nil))
        }
        let local = snapshot(.number(12), hidden: .bool(false), viewer: rights("A"))
        XCTAssertNil(local.freight)
        XCTAssertEqual(local.reference, "T1")
        XCTAssertEqual(local.route, "A → B")
        XCTAssertEqual(local.units, 10)
        XCTAssertEqual(local.immediate, false)
        let noCost = TransferRights(local: nil, scoped: true, view: true, manage: true,
                                    directPost: true, dispatch: true, costs: false)
        XCTAssertNil(snapshot(.number(12), hidden: .bool(false), viewer: noCost).freight)
        XCTAssertNil(snapshot(.number(12), hidden: .bool(true)).freight)
        XCTAssertNil(snapshot(.string("12"), hidden: .bool(false)).freight)
        XCTAssertNil(snapshot(.number(0)).freight)
        XCTAssertNil(snapshot(.null).freight)
        XCTAssertEqual(snapshot(.number(0), hidden: .bool(false)).freight?.amount, 0)
        let old = try XCTUnwrap(snapshot(.number(12)).freight)
        XCTAssertEqual(old.amount, 12)
        XCTAssertEqual(old.vendor, "Carrier")
        XCTAssertEqual(old.dueAt, "2026-12-01")
        XCTAssertEqual(old.spread, "VALUE")
    }
}
