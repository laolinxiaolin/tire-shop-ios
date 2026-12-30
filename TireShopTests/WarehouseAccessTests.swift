import XCTest
@testable import TireShop

@MainActor
final class WarehouseAccessTests: XCTestCase {
    private func person(_ role: String = "clerk", _ permissions: [String] = [], site: String? = "EAST") -> SessionUser {
        SessionUser(id: "user", email: "test@example.invalid", fullName: "User", roleId: role, roleName: role,
                    homeWarehouse: nil, isAdmin: role == "role_admin", permissions: permissions,
                    approvalPermissions: [], mfaMethod: nil, warehouseScope: site == nil ? "ALL" : "LOCAL",
                    warehouseId: site?.lowercased(), warehouseCode: site)
    }

    private func object(_ value: some Encodable) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
    }

    func testMissingAndUnassignedAreDistinct() {
        var old = person("clerk", ["customers.view"], site: nil)
        old.warehouseScope = nil
        XCTAssertTrue(old.hasValidAssignment)
        XCTAssertTrue(old.warehouseGrants().direct.contains("customers.view"))
        for scope in ["UNASSIGNED", "LOCAL", "unknown"] {
            old.warehouseScope = scope
            XCTAssertFalse(old.hasValidAssignment)
            XCTAssertTrue(old.warehouseGrants().direct.isEmpty)
        }
        XCTAssertFalse(person("role_manager", site: nil).hasValidAssignment)
        var invalid = person()
        invalid.warehouseCode = " "
        XCTAssertFalse(invalid.hasValidAssignment)
        XCTAssertTrue(person("role_admin", site: nil).hasValidAssignment)
    }

    func testLocalRoleCannotInheritCentralRightsOrSkipApprovals() {
        let auth = AuthStore(api: APIClient())
        let grants = ["inventory.view", "payments.collect", "inventory.adjust", "inventory.count.post", "returns.post",
                      "sales.void", "payments.reverse", "users.manage", "users.manageLocal", "accounting.manage",
                      "accounting.view", "accounting.recordLocalExpense", "settings.manage", "sales.viewAll", "purchasing.view"]
        auth.user = person("clerk", grants)
        XCTAssertFalse(auth.canViewCost)
        XCTAssertFalse(auth.canManageStaff)
        XCTAssertFalse(auth.has("accounting.manage"))
        XCTAssertFalse(auth.has("settings.manage"))
        XCTAssertTrue(auth.has("accounting.recordLocalExpense"))
        for action in SessionUser.controlledLocalActions {
            XCTAssertTrue(auth.canActOrRequest(action))
            XCTAssertFalse(auth.has(action))
        }
        for key in ["roles", "users", "warehouseAccounts", "paymentAccounts", "tapToPay", "warehousePerformance", "checks"] {
            XCTAssertFalse(DestinationRegistry.isVisible(key, auth: auth), key)
        }
        for key in ["money", "inventory", "purchasing"] {
            XCTAssertTrue(DestinationRegistry.isVisible(key, auth: auth), key)
        }
        auth.user = person("role_manager", grants + ["inventory.cost.view"])
        XCTAssertTrue(auth.canManageStaff)
        XCTAssertTrue(auth.canViewCost)
        XCTAssertTrue(DestinationRegistry.isVisible("users", auth: auth))
        auth.user?.demoMode = true
        XCTAssertFalse(auth.has("accounting.recordLocalExpense"))
    }

    func testLocalImportAndExportHaveSeparateRestrictions() {
        let auth = AuthStore(api: APIClient())
        let grants = ["customers.manage", "customers.view", "receivables.view"]
        auth.user = person("clerk", grants)
        XCTAssertFalse(SpreadsheetKind.customers.canImport(auth))
        XCTAssertFalse(WorkbookExport.records(.customers, ids: nil).isAllowed(auth))
        XCTAssertFalse(WorkbookExport.receivables.isAllowed(auth))
        auth.user = person("clerk", grants + ["inventory.export"])
        XCTAssertFalse(SpreadsheetKind.customers.canImport(auth))
        XCTAssertTrue(WorkbookExport.records(.customers, ids: nil).isAllowed(auth))
        XCTAssertTrue(WorkbookExport.receivables.isAllowed(auth))
        auth.user = person("clerk", grants, site: nil)
        XCTAssertTrue(SpreadsheetKind.customers.canImport(auth))
        XCTAssertFalse(WorkbookExport.receivables.isAllowed(auth))
    }

    func testManagerCreateOmitsPrivilegedFieldsAndCannotCreatePeer() throws {
        let manager = person("role_manager", ["users.manageLocal"])
        let roles = ["clerk", "role_admin", "role_manager"].map { AssignableRole(id: $0, name: $0, description: nil) }
        func write(_ id: String) -> StaffAccessWrite? {
            StaffAssignment(roleId: id, access: "ALL", home: "WEST").write(actor: manager, target: nil,
                fullName: " Taylor ", email: "test@example.invalid", password: "test-only-123", active: true,
                demo: true, employeeID: nil, roles: roles, warehouses: [])
        }
        let body = try object(XCTUnwrap(write("clerk")))
        XCTAssertEqual(Set(body.keys), ["roleId", "fullName", "email", "password"])
        XCTAssertEqual(body["fullName"] as? String, "Taylor")
        XCTAssertNil(write("role_admin"))
        XCTAssertNil(write("role_manager"))
        XCTAssertNil(write("not-assignable"))
    }

    func testAdminUnassignmentClearsPreviousWarehouseAndInactiveCannotBeSelected() throws {
        let roles = [AssignableRole(id: "clerk", name: "Clerk", description: nil)]
        func create(_ scope: String) -> StaffAccessWrite? {
            StaffAssignment(roleId: "clerk", access: scope, home: "").write(actor: person("role_admin", site: nil),
                target: nil, fullName: "Tester", email: "tester@example.invalid", password: "test-only-123",
                active: true, demo: false, employeeID: "employee", roles: roles, warehouses: [])
        }
        let body = try object(XCTUnwrap(create("UNASSIGNED")))
        XCTAssertEqual(body["warehouseScope"] as? String, "UNASSIGNED")
        XCTAssertTrue(body["warehouseId"] is NSNull)
        XCTAssertEqual(body["employeeId"] as? String, "employee")
        XCTAssertNil(create("missing"))
    }

    func testLocalRefundReviewRequiresExactSiteAndExplicitLocalRouting() throws {
        let json = #"{"id":"a","action":"payment.refund","payload":{"centralReview":false},"location":"EAST","requestedById":"other","requestedBy":{"id":"other","email":"test@example.invalid","fullName":"Other"},"requestedAt":"","status":"PENDING"}"#
        func approval(_ json: String) throws -> ApprovalRequest {
            try JSONDecoder().decode(ApprovalRequest.self, from: Data(json.utf8))
        }
        let row = try approval(json)
        let rights = ["payments.reverse.approve", "sales.viewAll"]
        var reviewer = person("role_manager", rights)
        XCTAssertTrue(row.canReview(reviewer))
        XCTAssertFalse(row.canReview(person("role_manager", rights, site: "WEST")))
        XCTAssertFalse(row.canReview(person("clerk", rights)))
        XCTAssertFalse(row.canReview(person("role_manager", ["payments.reverse.approve"])))
        XCTAssertFalse(try approval(json.replacingOccurrences(of: "false", with: "true")).canReview(reviewer))
        XCTAssertFalse(try approval(json.replacingOccurrences(of: "false", with: "null")).canReview(reviewer))
        XCTAssertFalse(try approval(json.replacingOccurrences(of: "other", with: "user")).canReview(reviewer))
        reviewer.demoMode = true
        XCTAssertFalse(row.canReview(reviewer))
        XCTAssertTrue(row.canReview(person("finance", rights, site: nil)))
    }

    func testSharedCustomerPatchOnlySendsLocalNotesAndReviewSite() throws {
        let patch = CustomerProfilePatch(name: "Shared", company: nil, phone: "555", email: nil, address: nil,
                                         address2: nil, state: nil, county: nil, city: nil, postalCode: nil, notes: nil,
                                         expectedWarehouse: "EAST", notesOnly: true)
        let json = try object(patch)
        XCTAssertEqual(Set(json.keys), ["expectedWarehouse", "notes"])
        XCTAssertTrue(json["notes"] is NSNull)
        XCTAssertTrue(try object(WarehousePriceWrite(priceLevel: nil))["priceLevel"] is NSNull)
        XCTAssertEqual(try object(WarehousePriceWrite(priceLevel: .fleet))["priceLevel"] as? String, "FLEET")
    }

    func testApprovalLimitsClearWithoutTouchingLiveRefundPolicy() throws {
        let json = #"{"id":"1","code":"EAST","name":"East","active":true,"isDefault":false,"createdAt":"","updatedAt":"","localApprovalLimit":"200.00"}"#
        let live = try JSONDecoder().decode(Warehouse.self, from: Data(json.utf8))
        let test = try JSONDecoder().decode(Warehouse.self, from: Data((String(json.dropLast()) + #","testRefundLimit":null}"#).utf8))
        var limits = SiteApprovalLimits(live)
        limits.policy = .full
        XCTAssertNil(limits.refundPatch)
        limits = SiteApprovalLimits(test)
        XCTAssertEqual(limits.original, .null)
        limits.policy = .custom
        limits.custom = "0.00"
        XCTAssertFalse(limits.valid)
        limits.custom = "25.75"
        XCTAssertEqual(limits.refundPatch, .number(25.75))
        XCTAssertEqual(SiteApprovalLimits.parse("0"), 0)
        for bad in ["1e3", "-1", "0.005", "10000000000", "NaN"] { XCTAssertNil(SiteApprovalLimits.parse(bad)) }
        let jsonPatch = try object(WarehousePatchInput(name: nil, notes: nil, active: nil, replaceApprovalLimit: true))
        XCTAssertEqual(Set(jsonPatch.keys), ["localApprovalLimit"])
        XCTAssertTrue(jsonPatch["localApprovalLimit"] is NSNull)
    }

    func testLocalRefundRequiresGatewaySupportAndNeverDirectlyRefunds() {
        let auth = AuthStore(api: APIClient())
        auth.user = person("clerk", ["sales.view", "payments.reverse", "payments.collect"])
        let payment = InvoicePayment(id: "p", externalId: "pi_example", amount: "12.50", status: "SETTLED",
                                     createdAt: nil, reference: nil, note: nil, processor: "stripe_terminal", paymentMethod: nil)
        XCTAssertNil(payment.correction(auth, pending: []))
        XCTAssertEqual(payment.correction(auth, pending: [], allowCardRequest: true), .requestRefund)
        XCTAssertNil(payment.correction(auth, pending: ["p"], allowCardRequest: true))
        auth.user = person("finance", ["sales.view", "payments.reverse"], site: nil)
        XCTAssertEqual(payment.correction(auth, pending: []), .refund)
    }
}
