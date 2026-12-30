import XCTest
@testable import TireShop

final class ConsoleWorkflowTests: XCTestCase {
    func testTierPriceWarningsAreAdvisoryAndRespectCents() {
        XCTAssertEqual(StandardSkuPrice.readiness(wholesale: "", fleet: "120", retail: "135"), .incomplete)
        XCTAssertEqual(StandardSkuPrice.readiness(wholesale: "95", fleet: "0", retail: "135"), .incomplete)
        XCTAssertEqual(StandardSkuPrice.readiness(wholesale: "100", fleet: "100.00", retail: "125"), .unusualOrder)
        XCTAssertEqual(StandardSkuPrice.readiness(wholesale: "100", fleet: "120", retail: "110"), .unusualOrder)
        XCTAssertEqual(StandardSkuPrice.readiness(wholesale: "100", fleet: "100.01", retail: "100.02"), .ready)
    }

    func testStaffPasswordUsesAllFourCharacterGroups() {
        for _ in 1...20 {
            let password = StaffPassword.generate()
            XCTAssertEqual(password.count, 18)
            XCTAssertTrue(password.contains(where: \.isLowercase))
            XCTAssertTrue(password.contains(where: \.isUppercase))
            XCTAssertTrue(password.contains(where: \.isNumber))
            XCTAssertTrue(password.contains { !$0.isLetter && !$0.isNumber })
        }
    }

    func testCatalogWritesNeedNoWarehouseJoinsAndSupportExternalCodes() throws {
        let data = Data(#"{"id":"a","sku":"SKU-1","size":"11R24.5","model":"FD405","plyRating":"16"}"#.utf8)
        let result = try JSONDecoder().decode(SavedSku.self, from: data)
        XCTAssertEqual(result.id, "a")
        XCTAssertEqual(result.plyRating, "16")
        let new = SkuInput(brand: "Double Coin", model: "FD405", size: "11R24.5", category: "TBR",
                           position: "DRIVE", priceRetail: 100, itemCode: "0001", productCode: "A+B", notes: "prior label")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(new)) as? [String: Any])
        XCTAssertNil(body["sku"])
        XCTAssertEqual(body["itemCode"] as? String, "0001")
        XCTAssertEqual(body["productCode"] as? String, "A+B")
        XCTAssertEqual(body["notes"] as? String, "prior label")
        let update = TireSkuPatchInput(itemCode: "", notes: "Revised")
        XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: JSONEncoder().encode(update)),
                       ["itemCode": "", "notes": "Revised"])
    }

    func testLiveCodePreviewDoesNotMistakeWheelDiametersForPly() {
        for (size, ply, prefix) in [("11R24.5-16PR", "", "11R24.5-16"),
                                    ("ST235/85R16-16", "16PLY", "ST235-85R16-16"),
                                    ("11R24.5-14PR", "16", "11R24.5-14PR-16"),
                                    ("7.50-16", "16", "7.50-16-16")] {
            XCTAssertEqual(SkuPreview.code(size: size, ply: ply, model: "FD 405", brand: "Double Coin", position: "all_position"),
                           prefix + "-FD405-DOUBLECOIN-AP")
        }
    }

    func testCatalogAndStockSettingsUseSeparateKeysAndSurviveUnknownFields() throws {
        let saved = UserPreferences(inventoryColumns: ["stock", "stock", "unknown", "sku"], inventoryHiddenColumns: ["brand", "unknown"],
                                    skuColumns: ["productCode", "notes"], skuHiddenColumns: ["itemCode"])
        let list = TableColumns(.inventory, defaults: CatalogField.inventory, settings: saved)
        XCTAssertEqual(Array(list.visible.prefix(2)), [.stock, .sku])
        XCTAssertEqual(list.visible.count, CatalogField.inventory.count - 1)
        XCTAssertFalse(list.visible.contains(.brand))
        var catalog = TableColumns(.sku, defaults: CatalogField.management, settings: saved)
        XCTAssertEqual(catalog.visible.first, .productCode)
        XCTAssertFalse(catalog.visible.contains(.itemCode))
        XCTAssertFalse(catalog.order.contains(.stock))
        catalog.toggle(.itemCode)
        catalog.toggle(.priceCost)
        let fields = try JSONDecoder().decode([String: [String]].self, from: JSONEncoder().encode(catalog.patch))
        XCTAssertEqual(Set(fields.keys), ["skuColumns", "skuHiddenColumns"])
        XCTAssertEqual(fields["skuHiddenColumns"], ["priceCost"])
        catalog.reset()
        XCTAssertEqual(catalog.visible, CatalogField.management)
    }

    func testReportRestoresHiddenColumnsAndMigratesOldMobileSelection() throws {
        let defaults = MonthlySalesColumnKey.allCases
        XCTAssertEqual(defaults.count, 23)
        let saved = UserPreferences(monthlySalesColumns: ["invoiceNo", "salesperson", "rateSource", "address"],
                                    monthlySalesHiddenColumns: ["rateSource", "unitCost"])
        var layout = TableColumns(.monthlySales, defaults: defaults, settings: saved)
        XCTAssertEqual(Array(layout.visible.prefix(3)), [.invoiceNo, .salesperson, .address])
        XCTAssertFalse(layout.visible.contains(.unitCost))
        XCTAssertTrue(layout.visible.contains(.totalFet))
        for field in defaults where layout.visible.contains(field) { layout.toggle(field) }
        XCTAssertEqual(layout.visible.count, 1)
        let old = TableColumns(.monthlySales, defaults: defaults,
                               settings: .init(monthlySalesColumns: ["date", "invoiceNo"]))
        XCTAssertEqual(old.visible, [.date, .invoiceNo])
        XCTAssertEqual(TableColumns(.monthlySales, defaults: defaults, settings: old.patch), old)
        XCTAssertEqual(old.patch.monthlySalesHiddenColumns?.count, 21)
    }

    func testTranslatedTireAttributesClearOneLabelAndLeaveTheOtherAlone() throws {
        let original = TireAttribute(id: "1", kind: "POSITION", value: "ON_ROAD", label: "Road", sortOrder: 1,
                                     active: true, usageCount: 1, labelEn: "Highway", labelZh: "公路")
        XCTAssertEqual(original.displayLabel(.zh), "公路")
        var draft = AttributeDraft(kind: "POSITION", original: original)
        draft.english = ""
        XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: JSONEncoder().encode(draft.patch)), ["labelEn": ""])
        draft.chinese = "公路用"
        XCTAssertEqual(draft.patch.labelZh, "公路用")
    }

    func testPlanningFiltersRoundTripWithWarehouseAndPermissionChanges() throws {
        let settings = PlanningFilters.restored(["sku": "A + B", "inactive": "1", "sort": "amount", "group": "TBR",
                                                 "supplier": "v", "hasSales": "1", "risk": "purchase"], canViewCost: true)
        let patch = settings.preference(warehouseId: "W")
        let saved = try XCTUnwrap(patch.replenishmentFilters)
        XCTAssertEqual(saved["warehouseId"], "W")
        XCTAssertNil(patch.inventoryColumns)
        XCTAssertEqual(PlanningFilters.restored(saved, canViewCost: true), settings)
        XCTAssertEqual(PlanningFilters.restored(saved, canViewCost: false).sort, "risk")
        XCTAssertTrue(settings.includeInactive && settings.hasSales)
        XCTAssertEqual(settings.sku, "A + B")
    }

    func testReplenishmentInspectionAndStatusStayOnTheOriginalSnapshot() throws {
        let snapshot = """
        {"id":"run","warehouseId":"wh","configurationVersion":3,"status":"DRAFT","snapshotHash":"same",
         "stale":false,"createdAt":"2026-12-28","readView":"group","inspectedGroupId":"g",
         "input":[{"group":{"id":"g"},"warehouseId":"wh","members":[{"skuId":"a"}]}],
         "result":[{"groupId":"g","groupName":"Steer","warehouseId":"wh",
                    "normal":{"risks":[],"daily":[{"date":"2026-12-28","demandQty":2}]},"fastest":{"risks":[]}}]}
        """
        let live = """
        {"id":"run","warehouseId":"wh","snapshotHash":"same","status":"SUBMITTED","stale":true,"reviewEvents":[]}
        """
        let decoder = JSONDecoder()
        let details = try decoder.decode(PlanningRun.self, from: Data(snapshot.utf8))
        let overview = try decoder.decode(PlanningRun.self, from: Data(snapshot.replacingOccurrences(of: "\"group\",", with: "\"overview\",").utf8))
        XCTAssertNil(overview.inspection(for: "g", in: overview))
        XCTAssertNil(details.inspection(for: "other", in: overview))
        let updated = try XCTUnwrap(overview.updating(decoder.decode(PlanningLiveStatus.self, from: Data(live.utf8))))
        XCTAssertTrue(updated.stale)
        XCTAssertEqual(updated.status, "SUBMITTED")
        XCTAssertEqual(details.inspection(for: "g", in: updated)?.1.normal.daily?.first?.demandQty, 2)
        for key in ["wh", "same", "run"] {
            let other = try decoder.decode(PlanningLiveStatus.self, from: Data(live.replacingOccurrences(of: key, with: "different").utf8))
            XCTAssertNil(overview.updating(other))
            let mismatch = try decoder.decode(PlanningRun.self, from: Data(snapshot.replacingOccurrences(of: key, with: "different").utf8))
            XCTAssertNil(mismatch.inspection(for: "g", in: overview))
        }
    }

    func testQuickSubstitutionsRequireIndependentConsentAndProtectExistingGroups() {
        var proposal = SubstituteProposal(warehouseId: "wh", expectedVersion: 3, groupId: nil,
                                          memberSkuIds: ["a", "b"], mode: "DIRECTED", active: true, reason: "")
        func pair(review: Bool = true, reverse: Bool = true, confirm: Bool = true, groups: [SubstituteGroup] = []) -> SubstitutePair? {
            SubstitutePair(proposal: proposal, groups: groups, verified: true, bothWays: true,
                           reverseVerified: reverse, confirm: confirm, canReview: review)
        }
        XCTAssertEqual(pair()?.reverseConfirmed, true)
        XCTAssertNil(pair(review: false))
        XCTAssertNil(pair(reverse: false))
        let conflict = SubstituteGroup(id: "other", name: "Other", mode: "DIRECTED", confirmed: true,
                                       memberSkuIds: ["b", "c"], compatibility: [])
        XCTAssertNil(pair(groups: [conflict]))
        proposal.effectiveFrom = "2027-01-01"
        XCTAssertNil(pair())
        XCTAssertEqual(pair(review: false, confirm: false)?.confirmed, false)
        proposal.effectiveTo = "2026-12-31"
        XCTAssertNil(pair(confirm: false))
    }

    func testFeedLinksAndAlertsArePermissionAndTimeBound() {
        func page(_ day: String, read: Bool = false) -> NotificationsPage {
            let note = AppNotification(id: day, type: "order.new", title: "New order", body: nil,
                                       entityType: "Order", entityId: "ord1", readAt: read ? day : nil,
                                       createdAt: "2026-12-\(day)T12:00:00.000Z")
            return NotificationsPage(items: [note], total: 1, page: 1, pageSize: 1, unread: read ? 0 : 1)
        }
        let first = page("10")
        XCTAssertEqual(first.items.first?.destination(canViewOrders: true), .orderDetail("ord1"))
        XCTAssertNil(first.items.first?.destination(canViewOrders: false))
        var state = FeedBadge()
        state.accept(first)
        XCTAssertEqual(state.alertSequence, 0)
        state.accept(page("12"))
        state.accept(first)
        state.accept(page("12"))
        state.accept(page("13", read: true))
        XCTAssertEqual(state.alertSequence, 1)
        XCTAssertEqual(state.unread, 0)
    }
}
