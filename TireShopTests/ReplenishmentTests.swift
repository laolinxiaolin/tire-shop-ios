import XCTest
@testable import TireShop

final class ReplenishmentTests: XCTestCase {
    private func snapshot() throws -> PlanningRun {
        let hash = String(repeating: "1", count: 64)
        let json = """
        {"id":"run1","warehouseId":"wh1","configurationVersion":3,"status":"SUBMITTED",
         "snapshotHash":"\(hash)","submittedById":"submitter","stale":false,"createdAt":"2026-12-28",
         "freshness":{"status":"CURRENT"},"approvalEligible":true,
         "reviewRisks":[{"groupId":"g","code":"PRE_ARRIVAL_GAP","severity":"REVIEW"}],
         "reviewEvents":[{"action":"approve","createdAt":"2026-12-28","acknowledgements":[{"groupId":"g","code":"PRE_ARRIVAL_GAP"}]}],
         "input":[{"group":{"id":"g"},"members":[{"skuId":"A","brand":"North","size":"22"},
                {"skuId":"B","brand":"South","size":"24","active":false}]}],
         "result":[{"groupId":"g","groupName":"Steer","normal":{"purchaseQty":0,"risks":[]},
                  "fastest":{"purchaseQty":12,"risks":[]}}]}
        """
        return try JSONDecoder().decode(PlanningRun.self, from: Data(json.utf8))
    }

    func testGroupScopeDoesNotCombineDifferentMembersAndKeepsUnknownZeroes() throws {
        let run = try snapshot()
        var filters = PlanningFilters()
        filters.brand = "north"
        filters.size = "24"
        XCTAssertTrue(filters.filtered(run).isEmpty)
        filters.brand = "south"
        XCTAssertTrue(filters.filtered(run).isEmpty)
        filters.includeInactive = true
        let group = try XCTUnwrap(filters.filtered(run).first)
        XCTAssertNil(group.normal.metric(group.normal.purchaseQty))
        XCTAssertEqual(group.fastest.metric(group.fastest.purchaseQty), 12)
    }

    func testReviewRequiresEvidenceAndExplicitShortageSelectionForTheSnapshot() throws {
        let run = try snapshot()
        XCTAssertFalse(run.canReview(as: "submitter"))
        XCTAssertTrue(run.canReview(as: "reviewer"))
        let risk = try XCTUnwrap(run.uniqueRisks.first)
        var row = PlanningAcknowledgement(groupId: "g", code: risk.code, sourceId: nil, reason: "Late supply", evidence: "Invoice")
        XCTAssertNil(PlanningReview(run, decision: "approve", reason: "Verified", answers: [risk.key: row]))
        row.handling = "RETAIN"
        let result = try XCTUnwrap(PlanningReview(run, decision: "approve", reason: "Verified", answers: [risk.key: row]))
        XCTAssertEqual(result.snapshotHash, run.snapshotHash)
        XCTAssertEqual(result.acknowledgements, [row])
        XCTAssertNotNil(PlanningReview(run, decision: "return", reason: "Review shortage", answers: [:]))
        XCTAssertNil(PlanningReview(run, decision: "submit", reason: "", answers: [:]))
    }

    func testPolicyEditsKeepUnknownFieldsAndInvalidateOnlyChangedPolicy() throws {
        let original: [String: JSONValue] = [
            "confirmed": .bool(true), "groups": .array([.object(["id": .string("native")])]),
            "parameters": .object(["leadTimeDays": .number(10), "fastestLeadTimeDays": .number(2), "reviewDays": .number(5),
                                    "safetyQty": .number(20), "confirmed": .bool(true), "budget": .number(9_500)])]
        var policy = PlanningPolicy(original)
        XCTAssertEqual(policy.apply(to: original), original)
        policy.mode = .automatic
        policy.target = "100"
        XCTAssertNil(policy.apply(to: original))
        policy.target = "97"
        let saved = try XCTUnwrap(policy.apply(to: original))
        XCTAssertEqual(saved["confirmed"], .bool(false))
        XCTAssertEqual(saved["groups"], original["groups"])
        guard case .object(let params) = saved["parameters"] else { return XCTFail() }
        XCTAssertEqual(params["safetyQty"], .null)
        XCTAssertEqual(params["cycleServiceLevel"], .number(0.97))
        XCTAssertEqual(params["budget"], .number(9_500))
        XCTAssertEqual(params["shortageTreatmentConfirmed"], .bool(false))
    }

    func testExportKeepsSearchScopeAndEscapesLiteralPlus() throws {
        var filters = PlanningFilters()
        filters.sku = "A+B & C"
        filters.hasSales = true
        let url = ReplenishmentAPI.url("runs/record/export", filters.parameters)
        XCTAssertTrue(url.contains("sku=A%2BB%20%26%20C"))
        XCTAssertTrue(url.contains("hasSales=1"))
        XCTAssertFalse(url.contains("inactive"))
    }
}

final class PurchasePlanningTests: XCTestCase {
    func testContractLineValidatesMoneyAndPreservesUnknownAmounts() throws {
        var draft = PurchaseContractDraft(version: 18)
        draft.skuId = "sku1"
        XCTAssertEqual(draft.method, "POST")
        XCTAssertEqual(draft.payload?["totalQty"], .null)
        draft.qty = "0"
        draft.basis = "INCLUDED"
        draft.unitPrice = "0.24"
        draft.fet = "0.2456"
        XCTAssertNil(draft.payload)
        draft.unitPrice = "72.12345"
        XCTAssertNil(draft.payload)
        draft.unitPrice = "72.1234"
        let body = try XCTUnwrap(draft.payload)
        XCTAssertEqual(body["totalQty"], .number(0))
        XCTAssertEqual(body["unitPrice"], .number(72.1234))
        XCTAssertEqual(body["expectedVersion"], .number(18))
        draft.qty = "2147483648"
        XCTAssertNil(draft.payload)
    }

    func testPlanUsesOrderVersionAndRequiresConfirmedDestinationAndValidDates() throws {
        let json = """
        {"version":15,"quantityStatus":"RECORDED","lines":[
          {"id":"line","skuId":"s","skuLabel":"Road","totalQty":200,"unitPrice":"1.2300",
           "quantities":{"U":40},"plans":[{"id":"p","qty":40,"confirmed":false,"cancelled":false}],"events":[]},
          {"id":"legacy:order:sku","skuId":"s","skuLabel":"Road","legacyImported":true,
           "quantities":{"U":null},"plans":[],"events":[]}]}
        """
        let ledger = try JSONDecoder().decode(PurchaseContractLedger.self, from: Data(json.utf8))
        let line = try XCTUnwrap(ledger.lines.first)
        XCTAssertNil(PurchaseContractDraft(version: ledger.version, line: ledger.lines.last).payload)
        var edit = PurchaseContractDraft(version: ledger.version, line: line, isPlan: true, plan: line.plans.first)
        XCTAssertEqual(edit.method, "PATCH")
        XCTAssertEqual(edit.pathSegments(order: "po"), ["po", "contract-lines", "line", "plans", "p"])
        XCTAssertEqual(edit.payload?["expectedVersion"], .number(15))
        edit.confirmed = true
        XCTAssertNil(edit.payload)
        edit.warehouse = "w1"
        edit.arrival = "2026-02-29"
        XCTAssertNil(edit.payload)
        edit.arrival = "2028-02-29"
        XCTAssertEqual(edit.payload?["expectedArrivalDate"], .string("2028-02-29"))
        XCTAssertEqual(edit.payload?["saleableDate"], .null)
        XCTAssertNil(edit.payload?["unitPrice"])
    }

    func testSkuCorrectionIsBoundToReviewedLineAndRetainsUncertainRequests() throws {
        let hash = String(repeating: "c", count: 64)
        let json = """
        {"expectedVersion":"\(hash)","canCorrect":true,"blockers":[],"containerId":"c","containerLineId":"l",
          "previousSku":{"id":"old","sku":"1"},"nextSku":{"id":"new","sku":"2"},"shipmentIds":[],"planIds":[],
          "qty":12,"containerQty":100,"lineAmount":"103","containerAmount":"1000","unitCost":"8.58"}
        """
        let preview = try JSONDecoder().decode(PurchaseSkuPreview.self, from: Data(json.utf8))
        XCTAssertNil(preview.request(container: "c", line: "other", source: "old", target: "new", reason: "reviewed"))
        XCTAssertNil(preview.request(container: "c", line: "l", source: "old", target: "new", reason: "  "))
        let body = try XCTUnwrap(preview.request(container: "c", line: "l", source: "old", target: "new", reason: " verified "))
        XCTAssertEqual(body.reason, "verified")
        XCTAssertEqual(body.expectedVersion, hash)
        let restored = try JSONDecoder().decode(PurchaseSkuRequest.self, from: JSONEncoder().encode(body))
        XCTAssertEqual(restored.requestId, body.requestId)
        XCTAssertFalse(PurchaseSkuRequest.rejected(APIError(status: 503, message: "offline"), replaying: false))
        XCTAssertFalse(PurchaseSkuRequest.rejected(APIError(status: 409, message: "ambiguous"), replaying: true))
        XCTAssertTrue(PurchaseSkuRequest.rejected(APIError(status: 409, message: "stale", code: "CONTAINER_SKU_CORRECTION_VERSION"), replaying: true))
    }
}

final class ReplenishmentAdvancedTests: XCTestCase {
    func testScopeRequiresExplicitValidDirectionsAndMatchingApprovalToken() throws {
        let edge = SubstituteEdge(fromSkuId: "a", toSkuId: "b")
        var proposal = SubstituteProposal(warehouseId: "w", expectedVersion: 12, groupId: "g", memberSkuIds: ["a", "b"],
            mode: "DIRECTED", active: true, directions: [edge], reason: "Spec checked")
        let token = String(repeating: "c", count: 64)
        let json = """
        {"warehouseId":"w","configurationVersion":12,"groupId":"g","mode":"DIRECTED","active":true,"memberSkuIds":["b","a"],
         "previewToken":"\(token)","previousDirections":[],"directions":[{"fromSkuId":"a","toSkuId":"b"}],
         "addedDirections":[],"removedDirections":[],"blockingIssues":[]}
        """
        let result = try JSONDecoder().decode(SubstitutePreview.self, from: Data(json.utf8))
        XCTAssertTrue(proposal.valid)
        XCTAssertNil(proposal.approved(using: result, acknowledged: false))
        XCTAssertEqual(proposal.approved(using: result, acknowledged: true)?.previewToken, token)
        proposal.directions = [edge, edge]
        XCTAssertFalse(proposal.valid)
        proposal.mode = "ALL_MUTUAL"
        proposal.directions = nil
        XCTAssertTrue(proposal.valid)
        XCTAssertNil(proposal.approved(using: result, acknowledged: true))
        proposal.effectiveFrom = "2026-02-30"
        XCTAssertFalse(proposal.valid)
    }

    func testBacktestKeepsMissingMetricsAndIsolatesTheRequestedWarehouse() throws {
        let json = """
        {"warehouseId":"w","groupId":"g","evaluationCutoffDate":"2026-07-01","fastest":{"groups":[]},
        "normal":{"groups":[{"groupId":"g","report":{"cycleCount":4,"stockoutCycleCount":2,
        "cycleNoStockoutRate":0.5,"quantityFillRate":null,"calibrated":false,"excludedCycles":[{"cutoffDate":"2026-05-01"}]}}]}}
        """
        let report = try JSONDecoder().decode(PlanningBacktest.self, from: Data(json.utf8))
        let normal = try XCTUnwrap(report.report(warehouse: "w", group: "g", expedited: false))
        XCTAssertEqual(normal.cycleNoStockoutRate, 0.5)
        XCTAssertNil(normal.quantityFillRate)
        XCTAssertNil(normal.excludedCycles.first?.reason)
        XCTAssertNil(report.report(warehouse: "other", group: "g", expedited: false))
        XCTAssertNil(report.report(warehouse: "w", group: "g", expedited: true))
    }

    func testComparisonOnlyMatchesCompleteSetsEvenWhenTheGroupIsRenamed() throws {
        func run(_ id: String, fastest: String) throws -> PlanningRun {
            let json = """
            {"id":"\(id)","warehouseId":"w","configurationVersion":3,"status":"DRAFT","snapshotHash":"s","stale":false,"createdAt":"2026-01-01",
            "input":[{"warehouseId":"w","group":{"id":"\(id)"},"members":[{"skuId":"a"}]}],
            "result":[{"warehouseId":"w","groupId":"\(id)","groupName":"name","normal":{"members":[{"skuId":"a"}],"risks":[]},
            "fastest":{"members":[{"skuId":"\(fastest)"}],"risks":[]}}]}
            """
            return try JSONDecoder().decode(PlanningRun.self, from: Data(json.utf8))
        }
        let original = try run("before", fastest: "a")
        XCTAssertTrue(original.comparableGroups(to: original).isEmpty)
        XCTAssertTrue(original.comparableGroups(to: try run("changed", fastest: "b")).isEmpty)
        XCTAssertEqual(original.comparableGroups(to: try run("renamed", fastest: "a"))["before"]?.id, "renamed")
    }
}

final class PlanningSourceResolutionTests: XCTestCase {
    func testOpaqueDocumentAndCompoundReferenceReachServerWithoutSplitting() throws {
        let document = PlanningOriginalDocument(type: "PURCHASE_ORDER", id: "po-legacy", updatedAt: "2026-01-01")
        let lookup = PlanningDocumentLookup(document, reference: "PurchaseOrder:po-legacy:a/b+A:42")
        let query = try XCTUnwrap(lookup.query)
        XCTAssertEqual(query["documentId"], "po-legacy:a/b+A:42")
        XCTAssertEqual(query["reference"], "PurchaseOrder:po-legacy:a/b+A:42")
        XCTAssertTrue(ReplenishmentAPI.url("source-reference", query).contains("%2B"))
        XCTAssertNil(PlanningDocumentLookup(document, reference: nil).query)
        let compound = PlanningDocumentLookup(nil, reference: "PurchaseOrder:PO:line:C:plan:P")
        XCTAssertNil(compound.query?["documentId"])
        XCTAssertNil(compound.destination(nil))
    }

    func testResolvedLinePreservesCapturedFactsAndDoesNotReassignSnapshot() {
        let original = PlanningOriginalDocument(type: "PURCHASE_ORDER", id: "P", warehouseId: "w1",
                                                 updatedAt: "captured", containerLineId: "L")
        let lookup = PlanningDocumentLookup(original, reference: nil)
        let linked = PlanningOriginalDocument(type: "CONTAINER", id: "box", warehouseId: "w2",
                                             updatedAt: "now", containerLineId: "L")
        let result = lookup.destination(PlanningSourceResolution(status: "AVAILABLE", document: linked))
        XCTAssertEqual(result?.id, "box")
        XCTAssertEqual(result?.lineId, "L")
        XCTAssertEqual(result?.warehouseId, "w1")
        XCTAssertEqual(result?.updatedAt, "captured")
        XCTAssertEqual(lookup.captured?.id, "P")
        XCTAssertEqual(lookup.destination(nil), original)
        for status in ["MISSING", "INCOMPLETE", "FORBIDDEN", "UNRECOGNIZED"] {
            XCTAssertNil(lookup.destination(PlanningSourceResolution(status: status, document: linked)))
        }
    }

    func testInvalidSourceIdentitiesAndUnavailableDocumentsCannotNavigate() {
        for id in ["", " x", "x ", "../x", "x/..#unsafe", "x/\u{7f}", "x\nz"] {
            let document = PlanningOriginalDocument(type: "CONTAINER", id: id)
            XCTAssertNil(PlanningDocumentLookup(document, reference: nil).query)
        }
        let unavailable = PlanningOriginalDocument(type: "CONTAINER", id: "box", available: false)
        XCTAssertNil(PlanningDocumentLookup(unavailable, reference: nil).destination(nil))
        let reference = PlanningDocumentLookup(nil, reference: "contract-manifest:abc")
        XCTAssertNil(reference.destination(.init(status: "AVAILABLE", document: .init(type: "SALE", id: "invoice"))))
    }
}
