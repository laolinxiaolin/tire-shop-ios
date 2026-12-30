import XCTest
@testable import TireShop

final class ContainerReceiptsTests: XCTestCase {
    func testCorrectionRequiresTheSelectedLineAndExactShopDay() throws {
        let sources = try JSONDecoder().decode(LegacyReceiptSources.self, from: Data("""
            {"version":"v4","currentBusinessDate":"2026-12-24","status":"RECEIVED",
             "sources":[{"id":"a","skuLabel":"A","qty":44,"originalQty":47}]}
            """.utf8))
        XCTAssertNil(sources.selection("b", quantity: "1"))
        for quantity in ["0", "1.2", "-1", "45", "2147483649"] {
            XCTAssertNil(sources.selection("a", quantity: quantity))
        }
        let selection = try XCTUnwrap(sources.selection("a", quantity: "3"))
        let impact = try JSONDecoder().decode(PurchaseReceiptImpact.self, from: Data("""
            {"allowed":true,"reasons":[],"sourceEventId":"a","businessDate":"2026-12-24",
             "qty":3,"remainingQty":41,"inventoryQty":-3,"costAmount":300.50}
            """.utf8))
        XCTAssertNil(selection.correction(impact: impact, reason: "  "))
        XCTAssertNil(sources.selection("a", quantity: "2")?.correction(impact: impact, reason: "Recounted"))
        let nextDay = LegacyReceiptSelection(sourceId: "a", sku: "A", version: "v4", day: "2026-12-25",
                                             qty: 3, available: 44)
        XCTAssertFalse(nextDay.matches(impact))
        let request = try XCTUnwrap(selection.correction(impact: impact, reason: "  Recounted "))
        XCTAssertEqual(request.expectedVersion, "v4")
        XCTAssertEqual(request.qty, 3)
        XCTAssertEqual(request.reason, "Recounted")
        XCTAssertEqual(request.action, "receipt-corrections")
        XCTAssertEqual(request.lookup, request.action)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["requestId", "businessDate", "sourceId", "qty", "reason", "expectedVersion"])
        let result = try JSONDecoder().decode(ContainerReceiptRequest.Result.self, from: Data("""
            {"requestId":"\(request.requestId)","businessDate":"2026-12-24","sourceEventId":"a","qty":3}
            """.utf8))
        XCTAssertTrue(request.confirms(result, containerId: "c"))
        let other = try XCTUnwrap(selection.correction(impact: impact, reason: "Recounted"))
        XCTAssertFalse(other.confirms(result, containerId: "c"))
    }

    func testReceiptDateAndFetDecisionRequirePermissionAndEvidence() throws {
        for (day, proof, allowed) in [(nil as String?, "proof", true), ("2026-02-29", "proof", true),
                                      ("2026-12-25", "", true), ("2026-12-25", "proof", false)] {
            XCTAssertNil(ContainerReceiptRequest.receipt(version: "v3", day: day, decision: "INCLUDED",
                                                         evidence: proof, canConfirm: allowed))
        }
        let body = try XCTUnwrap(ContainerReceiptRequest.receipt(version: "v3", day: "2026-12-25", decision: "EXCLUDED",
                                                                evidence: "  Documentation  ", canConfirm: true))
        XCTAssertEqual(body.evidence, "Documentation")
        XCTAssertEqual(body.action, "receive")
        XCTAssertEqual(body.lookup, "receive-submissions")
        let standard = try XCTUnwrap(ContainerReceiptRequest.receipt(version: "v3", day: nil, decision: "",
                                                                     evidence: "Old evidence", canConfirm: false))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(standard)) as? [String: String])
        XCTAssertEqual(json, ["expectedContainerUpdatedAt": "v3", "requestId": standard.requestId])
        let result = try JSONDecoder().decode(ContainerReceiptRequest.Result.self, from: Data(#"{"id":"c","status":"RECEIVED"}"#.utf8))
        XCTAssertTrue(standard.confirms(result, containerId: "c"))
        XCTAssertFalse(standard.confirms(result, containerId: "other"))
    }

    @MainActor func testUncertainReceiptCannotBeReplacedOrRetriedByAnotherUser() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let file = try ContainerReceiptJournal(server: "s", user: "u", container: "c", directory: temp)
        let request = try XCTUnwrap(ContainerReceiptRequest.receipt(version: "v", day: nil, decision: "",
                                                                    evidence: "", canConfirm: false))
        try file.stage(request, replaying: false)
        let restored = try ContainerReceiptJournal(server: "s", user: "u", container: "c", directory: temp)
        XCTAssertEqual(try restored.read(), request)
        XCTAssertThrowsError(try restored.stage(request, replaying: false))
        try restored.stage(request, replaying: true)
        let other = try ContainerReceiptJournal(server: "s", user: "another", container: "c", directory: temp)
        XCTAssertNil(try other.read())
        XCTAssertThrowsError(try other.stage(request, replaying: true))
        try restored.resolve(request)
        XCTAssertNil(try file.read())
        XCTAssertThrowsError(try file.stage(request, replaying: true))
    }

    func testRegisterPreservesStageAndScopedSelection() throws {
        XCTAssertEqual(PurchaseOrderListView.ordered.including(stage: "DRAFT"), .ordered)
        XCTAssertEqual(PurchaseOrderListView.ordered.including(stage: "ARRIVED"), .pending)
        XCTAssertEqual(PurchaseOrderListView.history.including(stage: "IN_TRANSIT"), .pending)
        XCTAssertEqual(PurchaseOrderListView.all.including(stage: "CANCELLED"), .all)
        let filter = ContainerRegisterFilter(search: " A+B ", view: .pending, stage: "RECEIVED",
                                             sortBy: "", sortOrder: "desc")
        XCTAssertEqual(filter.view, .history)
        XCTAssertNil(WorkbookExport.records(.containerRegister(filter), ids: []).path)
        let path = try XCTUnwrap(WorkbookExport.records(.containerRegister(filter), ids: ["b", "a"]).path)
        let url = try XCTUnwrap(URLComponents(string: path))
        XCTAssertEqual(url.path, "/containers/export")
        let values = Dictionary(uniqueKeysWithValues: (url.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(values, ["view": "history", "stage": "RECEIVED", "sortBy": "execution",
                                "sortOrder": "asc", "q": "A+B", "ids": "a,b"])
        XCTAssertTrue(path.contains("A%2BB"))
    }

    func testOverdueBadgesDoNotMistakePastDelayForCurrentRisk() throws {
        let history = try JSONDecoder().decode(PurchaseExecution.self, from: Data("""
            {"overdue":false,"overdueNodes":["PORT_ARRIVAL"],"logisticsSources":[
              {"containerId":"c","historicalPortDelayDays":5,"view":"history","remainingQty":0}]}
            """.utf8))
        XCTAssertEqual(history.currentOverdueNodes, [])
        XCTAssertEqual(history.logisticsSources?.first?.historicalPortDelayDays, 5)
        let active = try JSONDecoder().decode(PurchaseExecution.self, from: Data("""
            {"overdue":true,"nextArrivalNode":"WAREHOUSE_ARRIVAL"}
            """.utf8))
        XCTAssertEqual(active.currentOverdueNodes, ["WAREHOUSE_ARRIVAL"])
    }

    func testCancellationNeedsReviewAndCannotCancelShipment() {
        for status in ["IN_TRANSIT", "ARRIVED", "RECEIVED", "CANCELLED"] {
            XCTAssertNil(ContainerCancellationTarget(id: "a", ref: nil, status: status, arrivedAt: nil,
                                                     receivedAt: nil, updatedAt: "v"))
        }
        XCTAssertNil(ContainerCancellationTarget(id: "a", ref: nil, status: "ORDERED", arrivedAt: nil,
                                                 receivedAt: nil, updatedAt: nil))
        XCTAssertNil(ContainerCancellationTarget.reason("  "))
        XCTAssertNil(ContainerCancellationTarget.reason(String(repeating: "x", count: 1001)))
        XCTAssertEqual(ContainerCancellationTarget.reason("  duplicate  "), "duplicate")
    }
}

extension ContainerReceiptsTests {
    func testContractReceiptSplitRequiresMatchingPreviewAndNoDuplicateSource() throws {
        let shipment = ContractReceiptShipment(id: "ship", contractLineID: "line", containerLineID: "manifest",
            label: "SKU", remainingQty: 10, businessDate: "2026-12-01", currentBusinessDate: "2026-12-23")
        var draft = ContractBatchDraft(shipment)
        draft.qc = "2"
        XCTAssertNil(draft.row)
        draft.saleable = "7"
        draft.damaged = "1"
        func quote(_ rows: [ContractBatchDraft]) -> ContractBatchSubmission.Body? {
            .preview(version: 1, warehouse: "main", day: "2026-12-15", evidence: "", drafts: rows, canConfirm: false)
        }
        XCTAssertNil(quote([draft, draft]))
        draft.decision = "INCLUDED"
        XCTAssertNil(quote([draft]))
        draft.decision = ""
        let body = try XCTUnwrap(quote([draft]))
        XCTAssertEqual(body.totalQty, 10)
        let impact = try JSONDecoder().decode(ContractBatchSubmission.Impact.self, from: Data("""
            {"allowed":true,"previewHash":"reviewed","businessDate":"2026-12-15","totalQty":10,"saleableQty":7,
             "qcQty":2,"damagedQty":1,"landedAmount":800.0,"newPayableAmount":100.25,"reasons":[]}
            """.utf8))
        let request = try XCTUnwrap(ContractBatchSubmission(order: "o", container: "c", draft: body, impact: impact))
        XCTAssertEqual(request.path, ["o", "containers", "c", "receipts"])
        XCTAssertNotEqual(request.requestId, body.requestId)
        XCTAssertEqual(request.body.previewHash, "reviewed")
        draft.qc = "1"
        draft.damaged = "2"
        XCTAssertFalse(impact.authorizes(try XCTUnwrap(quote([draft]))))
        draft.damaged = "-1"
        XCTAssertNil(quote([draft]))
    }
}

final class VendorCreationTests: XCTestCase {
    func testDefaultSelectionFollowsCurrencyAndRemoval() throws {
        var rows = [NewVendorBankDraft(beneficiary: "A"), NewVendorBankDraft(beneficiary: "B"),
                    NewVendorBankDraft(beneficiary: "C", currency: "cny")]
        NewVendorBankDraft.normalizeDefaults(&rows)
        XCTAssertEqual(rows.map(\.isDefault), [true, false, true])
        let preferred = rows[1].id
        NewVendorBankDraft.normalizeDefaults(&rows, preferred: preferred)
        XCTAssertEqual(rows.map(\.isDefault), [false, true, true])
        rows.remove(at: 1)
        NewVendorBankDraft.normalizeDefaults(&rows)
        XCTAssertEqual(rows.map(\.isDefault), [true, true])
    }

    func testBankDraftRejectsDuplicatesAndValidatesRoutingByCountry() throws {
        var us = NewVendorBankDraft(beneficiary: "Factory", bankName: "Bank", number: "123-456", routing: "1")
        XCTAssertNil(NewVendorBankDraft.validated([us]))
        us.routing = "123 456 789"
        var abroad = NewVendorBankDraft(beneficiary: "Office", bankName: "Bank", number: "123456", country: "cn",
                                        currency: "cny", swift: "bankcnaa")
        XCTAssertNil(NewVendorBankDraft.validated([us, abroad]))
        abroad.number = "5678"
        let values = try XCTUnwrap(NewVendorBankDraft.validated([us, abroad]))
        XCTAssertEqual(values[0].routingNumber, "123456789")
        XCTAssertNil(values[0].swift)
        XCTAssertEqual(values[1].swift, "BANKCNAA")
        XCTAssertNil(values[1].routingNumber)
        XCTAssertEqual(values[1].currency, "CNY")
        var vendor = VendorSaveInput(name: "Factory", bankAccounts: values)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(vendor)) as? [String: Any])
        XCTAssertEqual((payload["bankAccounts"] as? [[String: Any]])?.count, 2)
        vendor.encodeNulls = true
        let update = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(vendor)) as? [String: Any])
        XCTAssertNil(update["bankAccounts"])
    }
}
