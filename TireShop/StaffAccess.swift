import SwiftUI

struct AssignableRole: Decodable, Identifiable {
    let id, name: String
    let description: String?
}

struct StaffDirectory {
    let roles: [AssignableRole]
    let warehouses: [Warehouse]

    static func load(admin: Bool, legacy: Bool) async throws -> Self {
        let roles: [AssignableRole]
        if legacy {
            roles = try await RolesAPI().list().map { .init(id: $0.id, name: $0.name, description: $0.description) }
        } else {
            roles = try await APIClient.shared.request("/users/assignable-roles")
        }
        return try await Self(roles: roles, warehouses: admin ? WarehousesAPI().list(activeOnly: true) : [])
    }
}

/// Administrative edits distinguish a blank default, removing access, and
/// fields the actor is not authorized to send at all.
struct StaffAccessWrite: Encodable {
    let fullName: String
    var email, password, roleId, employeeId, homeWarehouse, warehouseScope, warehouseId: String?
    var demoMode, active: Bool?

    private enum CodingKeys: String, CodingKey {
        case fullName, email, password, roleId, employeeId, homeWarehouse, warehouseScope, warehouseId, demoMode, active
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(fullName, forKey: .fullName)
        try c.encodeIfPresent(email, forKey: .email)
        try c.encodeIfPresent(password, forKey: .password)
        try c.encodeIfPresent(roleId, forKey: .roleId)
        try c.encodeIfPresent(employeeId, forKey: .employeeId)
        try c.encodeIfPresent(active, forKey: .active)
        try c.encodeIfPresent(demoMode, forKey: .demoMode)
        try c.encodeIfPresent(homeWarehouse, forKey: .homeWarehouse)
        if let warehouseScope {
            try c.encode(warehouseScope, forKey: .warehouseScope)
            try c.encode(warehouseId, forKey: .warehouseId)
        }
    }
}

struct StaffAssignment {
    var roleId: String
    var access: String
    var home: String

    mutating func selectRole(_ id: String) {
        if id == "role_admin" { access = "ALL" }
        else if roleId == "role_admin" || (id == "role_manager" && ["ALL", "UNASSIGNED"].contains(access)) {
            access = ""
        }
        roleId = id
    }

    func write(actor: SessionUser, target: UserAccount?, fullName: String, email: String, password: String,
               active: Bool, demo: Bool, employeeID: String?, roles: [AssignableRole], warehouses: [Warehouse]) -> StaffAccessWrite? {
        let own = actor.id == target?.id
        let admin = actor.isAdmin
        let legacy = actor.warehouseScope == nil
        guard let name = fullName.nilIfBlank, actor.hasValidAssignment, !actor.isDemo,
              admin || actor.warehouseGrants().direct.contains("users.manageLocal") ||
                (legacy && actor.permissions.contains("users.manage")),
              own || roles.contains(where: { $0.id == roleId }),
              target != nil || (email.nilIfBlank != nil && password.count >= 8) else { return nil }
        var body = StaffAccessWrite(fullName: name)
        if !own {
            body.roleId = roleId
            if let target, target.active != active { body.active = active }
            if admin && (target?.demo ?? false) != demo { body.demoMode = demo }
        }
        if target == nil {
            body.email = email.nilIfBlank
            body.password = password
            if admin { body.employeeId = employeeID }
        }
        if actor.isLocal {
            guard !own, actor.roleId == "role_manager", employeeID == nil, roleId != "role_admin",
                  roleId != "role_manager", target == nil ||
                    (target?.warehouseScope == "LOCAL" && target?.warehouseId == actor.warehouseId &&
                     target?.demo != true && roles.contains { $0.id == target?.roleId }) else { return nil }
            return body
        }
        if !legacy && !own {
            guard admin else { return nil }
            if access == "ALL" || access == "UNASSIGNED" {
                guard roleId != "role_manager", roleId != "role_admin" || access == "ALL" else { return nil }
                body.warehouseScope = access
            } else {
                guard roleId != "role_admin", warehouses.contains(where: { $0.active && $0.id == access }) else { return nil }
                body.warehouseScope = "LOCAL"
                body.warehouseId = access
            }
        }
        if legacy || (admin && access == "ALL") {
            guard home.isEmpty || warehouses.contains(where: { $0.active && $0.code == home }) else { return nil }
            if target?.homeWarehouse != home { body.homeWarehouse = home }
        }
        return body
    }
}

struct EmployeeLoginSheet: View {
    let employee: Employee
    let onSaved: () -> Void
    @EnvironmentObject private var auth: AuthStore
    @State private var directory: StaffDirectory?
    @State private var failure: String?
    @State private var retry = 0

    var body: some View {
        Group {
            if let directory {
                UserEditorView(user: nil, roles: directory.roles, warehouses: directory.warehouses,
                               employee: employee, onSaved: onSaved)
            } else if let failure {
                RetryView(message: failure) { retry += 1 }
            } else { ProgressView() }
        }.task(id: retry) {
            guard auth.user?.isAdmin == true, auth.user?.warehouseScope != nil else { return }
            failure = nil
            do { directory = try await StaffDirectory.load(admin: true, legacy: false) }
            catch { failure = error.localizedDescription }
        }
    }
}
