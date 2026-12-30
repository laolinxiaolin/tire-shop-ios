import XCTest
@testable import TireShop

final class ReplenishmentSetupTests: XCTestCase {
    private func draft(_ kind: PlanningSetupDraft.Kind) -> PlanningSetupDraft {
        var draft = PlanningSetupDraft(kind: kind)
        draft.proof.source = "SO-4"
        draft.proof.owner = "operator"
        draft.proof.evidence = "Checked against signed delivery record"
        draft.proof.start = "2026-01-01"
        draft.proof.end = "2026-01-31"
        draft.skuId = "s"
        draft.supplierId = "partner"
        draft.lead = "15"
        draft.moq = "0"
        draft.pack = "1"
        draft.priority = "3"
        draft.cost = "19.50"
        return draft
    }

    private var catalog: PlanningSetupCatalog {
        let sku = SubstituteCatalog.Item(id: "s", sku: "T1", brand: "North", model: "T", size: "20", category: nil, position: nil, active: true)
        return PlanningSetupCatalog(skus: [sku], suppliers: [.init(id: "partner", name: "Supplier")])
    }

    func testOfferPreservesCostRedactionAndVersionsBothProofs() throws {
        let original: [String: JSONValue] = ["groups": .array([]), "planningScope": .object(["mode": .string("ALL_CATALOG")])]
        let offer = draft(.offer)
        XCTAssertNil(offer.apply(to: original, warehouse: "w", catalog: catalog, canCost: false, canReview: false))
        let applied = try XCTUnwrap(offer.apply(to: original, warehouse: "w", catalog: catalog, canCost: false, canReview: true))
        XCTAssertEqual(applied["planningScope"], original["planningScope"])
        guard case .array(let groups) = applied["groups"],
              case .array(let candidates) = groups.first?.planObject?["candidates"] else { return XCTFail() }
        XCTAssertNil(candidates.first?.planObject?["cost"])
        XCTAssertEqual(candidates.first?.planObject?["moq"], .number(0))
        let revised = try XCTUnwrap(offer.apply(to: applied, warehouse: "w", catalog: catalog, canCost: true, canReview: true))
        let proofs = try XCTUnwrap(revised["confirmations"]?.planObject)
        XCTAssertEqual(proofs["group:setup:s"]?.planObject?["version"], .number(2))
        XCTAssertEqual(proofs["candidate:setup-candidate:s"]?.planObject?["version"], .number(2))
        var edit = draft(.offer)
        edit.loadOffer("s", data: revised, canCost: true)
        XCTAssertEqual(edit.cost, "19.5")
        edit.loadOffer("s", data: revised, canCost: false)
        XCTAssertEqual(edit.cost, "")
    }

    func testSimpleOfferCannotReplaceCustomMembershipOrIncompleteDrafts() {
        let offer = draft(.offer)
        let shared: JSONValue = .object(["id": .string("custom"), "memberSkuIds": .array([.string("s"), .string("other")])])
        XCTAssertFalse(offer.supportsOffer(in: ["groups": .array([shared])]))
        XCTAssertFalse(offer.supportsOffer(in: ["groups": .array([.object([:])])]))
        let candidate: JSONValue = .object(["id": .string("setup-candidate:s")])
        let collision: JSONValue = .object(["memberSkuIds": .array([.string("other")]), "candidates": .array([candidate])])
        XCTAssertFalse(offer.supportsOffer(in: ["groups": .array([collision])]))
    }

    func testCutoffReviewBindsDateAndBothRemainingQuantities() throws {
        var cutoff = draft(.cutoffCoverage)
        cutoff.day = "2026-02-01"
        cutoff.demand = "8"
        cutoff.supply = "0"
        let original: [String: JSONValue] = ["sourceEvidence": .object(["stock": .array([])])]
        XCTAssertNil(cutoff.apply(to: original, warehouse: "w", catalog: nil, canCost: false, canReview: true))
        cutoff.day = "2026-01-31"
        cutoff.demand = "2.3"
        XCTAssertNil(cutoff.apply(to: original, warehouse: "w", catalog: nil, canCost: false, canReview: true))
        cutoff.demand = "8"
        let result = try XCTUnwrap(cutoff.apply(to: original, warehouse: "w", catalog: nil, canCost: false, canReview: true))
        let facts = try XCTUnwrap(result["sourceEvidence"]?.planObject)
        XCTAssertEqual(facts["stock"], .array([]))
        XCTAssertEqual(facts["cutoffCoverage"]?.planObject?["remainingDaySupplyQty"], .number(0))
        XCTAssertEqual(facts["cutoffCoverage"]?.planObject?["remainingDayDemandQty"], .number(8))
        XCTAssertNil(facts["cutoffCoverage"]?.planObject?["confirmedBy"])
    }

    func testEvidenceRejectsUnreviewedPromotionAndDuplicatesOfSupplyReferences() throws {
        var confirmation = draft(.confirmation)
        confirmation.key = "candidate:ABC"
        XCTAssertNil(confirmation.apply(to: [:], warehouse: "w", catalog: nil, canCost: false, canReview: false))
        confirmation.confirmed = false
        XCTAssertNotNil(confirmation.apply(to: [:], warehouse: "w", catalog: nil, canCost: false, canReview: false))
        var supply = draft(.additionalSupplies)
        supply.reference = "PO-1"
        supply.quantity = "5"
        let result = try XCTUnwrap(supply.apply(to: [:], warehouse: "w", catalog: catalog, canCost: false, canReview: true))
        XCTAssertNil(supply.apply(to: result, warehouse: "w", catalog: catalog, canCost: false, canReview: true))
    }

    func testGrantReplacementDetectsConcurrentEditsAndPreservesUnlistedWarehouses() throws {
        let existing: Set<String> = ["known", "unlisted"]
        XCTAssertNil(PlanningGrantUpdate(user: "u", original: existing, selected: existing, reason: "No changes"))
        XCTAssertNil(PlanningGrantUpdate(user: "u", original: existing, selected: [], reason: "   "))
        let update = try XCTUnwrap(PlanningGrantUpdate(user: "u", original: existing, selected: existing.union(["add"]), reason: "New role"))
        XCTAssertEqual(update.warehouseIds, ["add", "known", "unlisted"])
        let grants = existing.map { PlanningGrant(userId: "u", warehouseId: $0, grantedById: nil, createdAt: nil) }
        XCTAssertTrue(update.stillCurrent(grants, original: existing))
        XCTAssertFalse(update.stillCurrent(Array(grants.dropLast()), original: existing))
        XCTAssertFalse(update.stillCurrent([PlanningGrant(userId: "other", warehouseId: "known", grantedById: nil, createdAt: nil)], original: ["known"]))
        XCTAssertEqual(PlanningGrantUpdate(user: "u", original: existing, selected: [], reason: "Revoked")?.warehouseIds, [])
    }
}
