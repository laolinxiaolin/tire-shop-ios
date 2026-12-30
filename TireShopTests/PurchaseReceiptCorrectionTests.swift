import XCTest
@testable import TireShop

final class PurchaseReceiptCorrectionTests: XCTestCase {
    private func ledger(_ reverse: String = "") throws -> PurchaseContractLedger {
        let json = """
        {"version":6,"quantityStatus":"RECORDED","lines":[
        {"id":"contract","skuId":"sku","skuLabel":"Truck","quantities":{"U":12},
         "plans":[{"id":"open","qty":5,"confirmed":true,"cancelled":false},{"id":"closed","qty":6,"confirmed":false,"cancelled":true}],
         "events":[{"id":"receipt","qty":8,"kind":"RECEIVE","businessDate":"2026-01-04","currentBusinessDate":"2026-02-01","disposition":"SALEABLE"}\(reverse)]}]}
        """
        return try JSONDecoder().decode(PurchaseContractLedger.self, from: Data(json.utf8))
    }

    private func source() throws -> PurchaseReceiptSource {
        try XCTUnwrap(PurchaseReceiptSource(ledger: try ledger(), orderId: "order", lineId: "contract", eventId: "receipt"))
    }

    private func impact() throws -> PurchaseReceiptImpact {
        let json = """
        {"allowed":true,"reasons":[],"qty":3,"sourceEventId":"receipt","businessDate":"2026-02-01",
         "inventoryQty":-3,"costAmount":180.50,"remainingQty":5,"receiptStatusAfter":"PARTIALLY_REVERSED",
         "bills":[{"status":"DUE","id":"a","amount":"481.00","amountPaid":0,"action":"RETIRE","afterStatus":"VOID"},
                  {"status":"DUE","id":null,"amount":300.5,"amountPaid":"0","action":"CREATE"}]}
        """
        return try JSONDecoder().decode(PurchaseReceiptImpact.self, from: Data(json.utf8))
    }

    private func original() throws -> PendingReceiptCorrection {
        try XCTUnwrap(try impact().request(source: try source(), quantity: "3", day: "2026-02-01", reason: "  documented shortage  "))
    }

    func testMissingAndReversedSourcesCannotBeSelected() throws {
        let reversed = try ledger(#",{"kind":"REVERSE","qty":8,"id":"r","originalEventId":"receipt"}"#)
        XCTAssertNil(PurchaseReceiptSource(ledger: reversed, orderId: "order", lineId: "contract", eventId: "receipt"))
        XCTAssertNil(PurchaseReceiptSource(ledger: try ledger(), orderId: "order", lineId: "other", eventId: "receipt"))
        let source = try source()
        XCTAssertEqual(source.currentDate, "2026-02-01")
        XCTAssertNil(source.valid(quantity: "9", day: "2026-02-01"))
        XCTAssertNil(source.valid(quantity: "1", day: "2026-02-29"))
        XCTAssertNil(source.valid(quantity: "0", day: "2026-02-01"))
    }

    func testBlockedOrChangedReceiptRequiresNewPreview() throws {
        let source = try source()
        let blocked = try JSONDecoder().decode(PurchaseReceiptImpact.self,
            from: Data(#"{"allowed":false,"reasons":["Accounting period locked"]}"#.utf8))
        XCTAssertEqual(blocked.reasons.first, "Accounting period locked")
        XCTAssertNil(blocked.request(source: source, quantity: "3", day: source.currentDate, reason: "checked"))
        let impact = try impact()
        XCTAssertEqual(impact.bills?.first?.amount?.text, "481.00")
        XCTAssertEqual(impact.bills?.last?.amount?.text, "300.5")
        XCTAssertNil(impact.request(source: source, quantity: "4", day: source.currentDate, reason: "checked"))
        XCTAssertNil(impact.request(source: source, quantity: "3", day: "2026-02-02", reason: "checked"))
        XCTAssertNil(impact.request(source: source, quantity: "3", day: source.currentDate, reason: " "))
        let request = try original()
        XCTAssertEqual(request.body.sourceEvidence, "documented shortage")
        XCTAssertEqual(request.body.expectedVersion, 6)
        XCTAssertEqual(request.route, ["order", "contract-lines", "contract", "receipts", "receipt", "correct"])
        XCTAssertEqual(request.lookupRoute.last, request.body.requestId)
        let data = try JSONEncoder().encode(request.body)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["qty", "sourceEvidence", "businessDate", "requestId", "expectedVersion"])
    }

    func testResultIdentityAndReplayErrorHandling() throws {
        let request = try original()
        let confirmed = PendingReceiptCorrection.Result(requestId: request.body.requestId, reversalEventId: "reverse", correctedQty: 3,
                                                        retainedQty: 5, version: 8, retainedEventId: "retained")
        XCTAssertTrue(request.matches(confirmed))
        XCTAssertFalse(request.matches(.init(requestId: "other", reversalEventId: "reverse", correctedQty: 3, retainedQty: 5, version: 8, retainedEventId: "r")))
        XCTAssertFalse(request.matches(.init(requestId: request.body.requestId, reversalEventId: "reverse", correctedQty: 3, retainedQty: 5,
                                             version: 8, retainedEventId: nil)))
        XCTAssertTrue(PendingReceiptCorrection.keepAfterFailure(URLError(.timedOut), replaying: false))
        for status in [401, 403, 404, 408, 429, 500] {
            XCTAssertTrue(PendingReceiptCorrection.keepAfterFailure(APIError(status: status, message: "unknown"), replaying: true))
        }
        XCTAssertTrue(PendingReceiptCorrection.keepAfterFailure(APIError(status: 409, message: "", code: "CONTRACT_IDEMPOTENCY_CONFLICT"), replaying: true))
        XCTAssertFalse(PendingReceiptCorrection.keepAfterFailure(APIError(status: 409, message: "", code: "CONTRACT_VERSION_CONFLICT"), replaying: true))
    }

    @MainActor func testRecoveryJournalSurvivesLaunchAndCannotOverwriteADifferentRequest() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = try ReceiptCorrectionJournal(server: "one", user: "u", order: "order", directory: directory)
        let original = try original()
        try journal.save(original)
        try journal.save(original)
        let reopened = try ReceiptCorrectionJournal(server: "one", user: "u", order: "order", directory: directory)
        XCTAssertEqual(try reopened.read(), original)
        XCTAssertNil(try ReceiptCorrectionJournal(server: "two", user: "u", order: "order", directory: directory).read())
        XCTAssertNil(try ReceiptCorrectionJournal(server: "one", user: "v", order: "order", directory: directory).read())
        let other = try self.original()
        XCTAssertThrowsError(try reopened.save(other))
        try reopened.resolve(other)
        XCTAssertEqual(try journal.read(), original)
        try reopened.resolve(original)
        XCTAssertNil(try journal.read())
    }

    func testBatchRequiresMatchingContractSkuAndAnOpenPlan() throws {
        let json = """
        {"id":"c","status":"ORDERED","location":"MAIN","purchaseOrderId":"order","lines":[
        {"id":"a","skuId":"sku","qty":4},{"id":"b","skuId":"wrong","qty":3},
        {"id":"c","skuId":"sku","qty":3,"contractLineId":"elsewhere"},
        {"id":"d","skuId":"sku","qty":4,"contractLineId":"contract","contractPlanId":"open"}]}
        """
        let batch = try JSONDecoder().decode(PurchaseBatchDetail.self, from: Data(json.utf8))
        let line = try XCTUnwrap(try ledger().lines.first)
        XCTAssertEqual(batch.eligible(order: "order", line: line).map(\.id), ["a", "d"])
        XCTAssertTrue(batch.eligible(order: "different", line: line).isEmpty)
        let shipped = try JSONDecoder().decode(PurchaseBatchDetail.self,
            from: Data(json.replacingOccurrences(of: "ORDERED", with: "IN_TRANSIT").utf8))
        XCTAssertTrue(shipped.eligible(order: "order", line: line).isEmpty)
        func binding(_ row: String, _ plan: String, _ removing: Bool) -> PurchaseBatchBinding? {
            PurchaseBatchBinding(version: 6, order: "order", line: line, batch: batch, selected: row,
                                 plan: plan, evidence: "", removing: removing)
        }
        XCTAssertNotNil(binding("a", "open", false))
        XCTAssertNil(binding("a", "closed", false))
        XCTAssertNil(binding("d", "open", false))
        XCTAssertNil(binding("a", "", true))
        let unlink = try XCTUnwrap(binding("d", "open", true))
        XCTAssertNil(unlink.planId)
        XCTAssertEqual(unlink.expectedVersion, 6)
    }
}
