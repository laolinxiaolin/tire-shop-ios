import Foundation

extension SessionUser {
    var isLocal: Bool { !isAdmin && warehouseScope == "LOCAL" }

    var hasValidAssignment: Bool {
        guard id.nilIfBlank != nil else { return false }
        if isAdmin { return true }
        switch warehouseScope {
        case "LOCAL":
            return warehouseId?.nilIfBlank != nil && warehouseCode?.nilIfBlank != nil
        case "ALL":
            return roleId != "role_manager" && warehouseId == nil && warehouseCode == nil
        case nil:
            // Servers predating warehouse assignments return none of these fields.
            return warehouseId == nil && warehouseCode == nil && roleId != "role_manager"
        default: return false
        }
    }

    // Mirror the scoped server's policy so stale role grants cannot expose actions.
    // The API remains authoritative for each record and approval limit.
    private static let reserved: Set<String> = [
        "users.manage", "settings.manage", "warehouses.manage", "replenishment.scope.manage",
        "apikeys.manage", "accounting.manage"
    ]
    static let controlledLocalActions: Set<String> = [
        "inventory.adjust", "inventory.count.post", "payments.reverse", "sales.void", "returns.post"
    ]
    private static let localGrants: Set<String> = [
        "dashboard.view", "sales.view", "sales.viewAll", "sales.manage", "sales.price.override",
        "customers.view", "customers.viewAll", "customers.manage", "payments.collect", "inventory.view",
        "inventory.export", "inventory.cost.view", "inventory.count.view", "inventory.count.manage",
        "transfers.view", "transfers.manage", "transfers.post", "orders.manage", "receivables.view",
        "accounting.view", "accounting.recordLocalExpense", "workorders.view", "workorders.manage",
        "returns.view", "returns.create", "returns.void", "users.manageLocal", "purchasing.view", "purchasing.receive"
    ]

    private func allows(_ key: String) -> Bool {
        if warehouseScope == nil { return key != "users.manageLocal" }
        if Self.reserved.contains(key) { return false }
        if key == "users.manageLocal" { return isLocal && roleId == "role_manager" }
        if key == "accounting.recordLocalExpense" { return isLocal && !isDemo && permissions.contains("accounting.view") }
        return !isLocal || Self.localGrants.contains(key) || Self.controlledLocalActions.contains(key)
            || (key.hasSuffix(".approve") && Self.controlledLocalActions.contains(String(key.dropLast(8))))
    }

    func warehouseGrants() -> (direct: Set<String>, requests: Set<String>) {
        guard hasValidAssignment else { return ([], []) }
        if isAdmin { return (Set(permissions), []) }
        var direct = Set(permissions.filter(allows))
        var requests = Set((approvalPermissions ?? []).filter(allows))
        if isLocal {
            requests.formUnion(direct.intersection(Self.controlledLocalActions))
            direct.subtract(Self.controlledLocalActions)
        }
        return (direct, requests)
    }

    func sameAccess(as other: Self) -> Bool {
        id == other.id && roleId == other.roleId && isAdmin == other.isAdmin && isDemo == other.isDemo &&
            warehouseScope == other.warehouseScope && warehouseId == other.warehouseId &&
            warehouseCode == other.warehouseCode && employeeId == other.employeeId &&
            Set(permissions) == Set(other.permissions) && Set(approvalPermissions ?? []) == Set(other.approvalPermissions ?? [])
    }
}

extension AuthStore {
    var isLocal: Bool { user?.isLocal == true }
    var localWarehouseID: String? { isLocal ? user?.warehouseId?.nilIfBlank : nil }
    var localWarehouseCode: String? { isLocal ? user?.warehouseCode?.nilIfBlank : nil }
    var canViewCost: Bool { has("inventory.cost.view") || (user?.warehouseScope == nil && has("inventory.view")) }
    var canManageStaff: Bool { user?.isDemo != true && (has("users.manage") || has("users.manageLocal")) }
    var canExportRecords: Bool {
        user != nil && user?.isDemo != true && (user?.warehouseScope == nil || has("inventory.export"))
    }
}
