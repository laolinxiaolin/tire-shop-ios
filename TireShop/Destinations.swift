import Foundation
import SwiftUI

enum DestinationGroup: String, CaseIterable, Identifiable {
    case main
    case operations
    case finance
    case team
    case admin

    var id: String { rawValue }

    var title: String {
        switch self {
        case .main: return ""
        case .operations: return "Operations"
        case .finance: return "Finance"
        case .team: return "Team"
        case .admin: return "Admin"
        }
    }

    @MainActor
    func localizedTitle(using i18n: I18nStore) -> String {
        guard self != .main else { return "" }
        return i18n.t("nav.group.\(rawValue)")
    }
}

struct Destination: Identifiable, Hashable {
    let key: String
    let title: String
    let systemImage: String
    let group: DestinationGroup
    let permission: String?
    let alternatePermission: String?
    let additionalPermissions: [String]
    let requiredPermissions: [String]
    let isBuilt: Bool
    let blurb: String?

    var id: String { key }

    init(
        key: String,
        title: String,
        systemImage: String,
        group: DestinationGroup,
        permission: String?,
        alternatePermission: String? = nil,
        additionalPermissions: [String] = [],
        requiredPermissions: [String] = [],
        isBuilt: Bool,
        blurb: String?
    ) {
        self.key = key
        self.title = title
        self.systemImage = systemImage
        self.group = group
        self.permission = permission
        self.alternatePermission = alternatePermission
        self.additionalPermissions = additionalPermissions
        self.requiredPermissions = requiredPermissions
        self.isBuilt = isBuilt
        self.blurb = blurb
    }

    @MainActor
    func localizedTitle(using i18n: I18nStore) -> String {
        i18n.t("nav.\(key)")
    }
}

enum DestinationRegistry {
    static let all: [Destination] = [
        Destination(key: "dashboard", title: "Home", systemImage: "house", group: .main, permission: "dashboard.view", isBuilt: true, blurb: nil),
        Destination(key: "notifications", title: "Notifications", systemImage: "bell", group: .main, permission: nil, isBuilt: true, blurb: nil),
        Destination(key: "newQuote", title: "New Sale", systemImage: "plus.circle", group: .operations, permission: "sales.manage", isBuilt: true, blurb: nil),
        Destination(key: "sales", title: "Sales", systemImage: "creditcard", group: .operations, permission: "sales.view", isBuilt: true, blurb: nil),
        Destination(key: "orders", title: "Web Orders", systemImage: "cart", group: .operations, permission: "orders.manage", requiredPermissions: ["sales.viewAll"], isBuilt: true, blurb: nil),
        Destination(key: "retailInquiries", title: "Retail Inquiries", systemImage: "bubble.left.and.text.bubble.right", group: .operations, permission: "orders.manage", requiredPermissions: ["sales.viewAll"], isBuilt: true, blurb: nil),
        Destination(key: "inventory", title: "Inventory", systemImage: "circle.grid.3x3", group: .operations, permission: "inventory.view", isBuilt: true, blurb: nil),
        Destination(key: "transfers", title: "Transfers", systemImage: "arrow.left.arrow.right", group: .operations, permission: "transfers.view", isBuilt: true, blurb: nil),
        Destination(key: "skuManagement", title: "SKU Management", systemImage: "tag", group: .operations, permission: "inventory.manage", isBuilt: true, blurb: nil),
        Destination(key: "storefrontManage", title: "Storefront", systemImage: "storefront", group: .operations, permission: "inventory.manage", alternatePermission: "storefront.manage", isBuilt: true, blurb: nil),
        Destination(key: "storefrontSettings", title: "Storefront Settings", systemImage: "slider.horizontal.3", group: .operations, permission: "storefront.manage", requiredPermissions: ["pricing.manage"], isBuilt: true, blurb: nil),
        Destination(key: "storefrontVisitors", title: "Storefront Visitors", systemImage: "person.2.wave.2", group: .operations, permission: "storefront.manage", isBuilt: true, blurb: nil),
        Destination(key: "tireAttributes", title: "Tire Attributes", systemImage: "gearshape", group: .operations, permission: "inventory.config", isBuilt: true, blurb: nil),
        Destination(key: "brandInfo", title: "Brand Info", systemImage: "book", group: .operations, permission: "brands.manage", isBuilt: true, blurb: nil),
        Destination(key: "inventoryCounts", title: "Inventory Counts", systemImage: "checkmark.circle", group: .operations, permission: "inventory.count.view", isBuilt: true, blurb: nil),
        Destination(key: "stockAdjustments", title: "Stock Adjustments", systemImage: "arrow.up.arrow.down.square", group: .operations, permission: "inventory.view", isBuilt: true, blurb: nil),
        Destination(key: "purchasing", title: "Purchasing", systemImage: "shippingbox", group: .operations, permission: "purchasing.view", isBuilt: true, blurb: nil),
        Destination(key: "replenishment", title: "Replenishment", systemImage: "shippingbox.and.arrow.backward", group: .operations, permission: "replenishment.view", isBuilt: true, blurb: nil),
        Destination(key: "suppliers", title: "Suppliers", systemImage: "building.2.crop.circle", group: .operations, permission: "purchasing.view", isBuilt: true, blurb: nil),
        Destination(key: "vendors", title: "Vendors", systemImage: "truck.box", group: .operations, permission: "vendors.view", isBuilt: true, blurb: nil),
        Destination(key: "customers", title: "Customers", systemImage: "person", group: .operations, permission: "customers.view", isBuilt: true, blurb: nil),
        Destination(key: "customerAnalytics", title: "Customer Analytics", systemImage: "chart.bar.xaxis", group: .operations, permission: "customers.analytics.view", isBuilt: true, blurb: nil),
        Destination(key: "customerRelations", title: "Customer Relations", systemImage: "heart", group: .operations, permission: "crm.view", isBuilt: true, blurb: nil),
        Destination(key: "workOrders", title: "Work Orders", systemImage: "wrench.adjustable", group: .operations, permission: "workorders.view", isBuilt: true, blurb: nil),
        Destination(key: "returns", title: "Returns", systemImage: "arrow.uturn.left", group: .operations, permission: "returns.view", isBuilt: true, blurb: nil),
        Destination(key: "money", title: "Payables & Receivables", systemImage: "dollarsign.circle", group: .finance, permission: "receivables.view", alternatePermission: "payables.view", additionalPermissions: ["paymentapps.view"], isBuilt: true, blurb: nil),
        Destination(key: "accounting", title: "Accounting", systemImage: "book.closed", group: .finance, permission: "accounting.view", isBuilt: true, blurb: nil),
        Destination(key: "accountingPeriods", title: "Accounting Periods", systemImage: "calendar.badge.clock", group: .finance, permission: "accounting.view", alternatePermission: "accounting.manage", isBuilt: true, blurb: nil),
        Destination(key: "stripeClearing", title: "Stripe Clearing", systemImage: "creditcard.and.123", group: .finance, permission: "accounting.view", isBuilt: true, blurb: nil),
        Destination(key: "cashAccounts", title: "Cash Accounts", systemImage: "building.columns", group: .finance, permission: "accounting.view", isBuilt: true, blurb: nil),
        Destination(key: "checks", title: "Checks", systemImage: "banknote", group: .finance, permission: "accounting.view", alternatePermission: "payments.collect", requiredPermissions: ["sales.viewAll"], isBuilt: true, blurb: nil),
        Destination(key: "fet", title: "FET", systemImage: "doc.text", group: .finance, permission: "accounting.view", requiredPermissions: ["sales.viewAll"], isBuilt: true, blurb: nil),
        Destination(key: "fetLedger", title: "FET Ledger", systemImage: "book.closed", group: .finance, permission: "accounting.view", requiredPermissions: ["sales.viewAll"], isBuilt: true, blurb: nil),
        Destination(key: "fetSources", title: "FET Sources", systemImage: "doc.text.magnifyingglass", group: .finance, permission: "accounting.view", requiredPermissions: ["sales.viewAll"], isBuilt: true, blurb: nil),
        Destination(key: "eod", title: "End of Day", systemImage: "moon", group: .finance, permission: "accounting.view", requiredPermissions: ["sales.viewAll"], isBuilt: true, blurb: nil),
        Destination(key: "monthlySales", title: "Monthly Sales", systemImage: "square.grid.2x2", group: .finance, permission: "accounting.view", requiredPermissions: ["sales.viewAll"], isBuilt: true, blurb: nil),
        Destination(key: "warehouseAccounts", title: "Warehouse Accounts", systemImage: "building.2", group: .finance, permission: "accounting.manage", isBuilt: true, blurb: nil),
        Destination(key: "paymentAccounts", title: "Payment Accounts", systemImage: "creditcard.and.123", group: .finance, permission: "accounting.manage", isBuilt: true, blurb: nil),
        Destination(key: "warehousePerformance", title: "Warehouse Performance", systemImage: "chart.bar.doc.horizontal", group: .finance, permission: "accounting.view", requiredPermissions: ["sales.viewAll"], isBuilt: true, blurb: nil),
        Destination(key: "tapToPay", title: "Tap to Pay on iPhone", systemImage: "wave.3.right.circle", group: .finance, permission: "payments.collect", isBuilt: true, blurb: nil),
        Destination(key: "employees", title: "Employees", systemImage: "person.2", group: .team, permission: "employees.view", isBuilt: true, blurb: nil),
        Destination(key: "commissions", title: "Commissions", systemImage: "percent", group: .team, permission: "employees.view", requiredPermissions: ["sales.viewAll"], isBuilt: true, blurb: nil),
        Destination(key: "approvals", title: "Approvals", systemImage: "checkmark.seal", group: .admin, permission: nil, isBuilt: true, blurb: nil),
        Destination(key: "activity", title: "Activity", systemImage: "waveform.path.ecg", group: .admin, permission: "activity.view", requiredPermissions: ["sales.viewAll"], isBuilt: true, blurb: nil),
        Destination(key: "users", title: "Users", systemImage: "person.crop.circle", group: .admin, permission: "users.manage", isBuilt: true, blurb: nil),
        Destination(key: "roles", title: "Roles", systemImage: "shield", group: .admin, permission: "users.manage", isBuilt: true, blurb: nil),
        Destination(key: "apiKeys", title: "API Keys", systemImage: "key", group: .admin, permission: "apikeys.manage", isBuilt: true, blurb: nil),
        Destination(key: "warehouses", title: "Warehouses", systemImage: "building.2", group: .admin, permission: "warehouses.manage", isBuilt: true, blurb: nil),
        Destination(key: "contactDirectory", title: "Contact Us", systemImage: "person.crop.rectangle", group: .admin, permission: "warehouses.manage", isBuilt: true, blurb: nil),
        Destination(key: "tiers", title: "Price Tiers", systemImage: "tag.circle", group: .admin, permission: "customers.view", isBuilt: true, blurb: nil),
        Destination(key: "taxData", title: "Tax Data", systemImage: "checkmark.shield", group: .admin, permission: nil, isBuilt: true, blurb: nil),
        Destination(key: "shopSettings", title: "Shop Settings", systemImage: "gear", group: .admin, permission: "settings.manage", isBuilt: true, blurb: nil)
    ]

    static let defaultPinned = ["dashboard", "newQuote", "sales", "inventory"]
    static let maxPinned = 4

    private static let byKey: [String: Destination] = Dictionary(
        uniqueKeysWithValues: all.map { ($0.key, $0) }
    )

    static func destination(for key: String) -> Destination? {
        byKey[key]
    }

    @MainActor
    static func visibleDestinations(auth: AuthStore) -> [Destination] {
        all.filter { isVisible($0, auth: auth) }
    }

    @MainActor
    static func groups(auth: AuthStore, search: String, using i18n: I18nStore) -> [(DestinationGroup, [Destination])] {
        let query = search.nilIfBlank
        let matches = visibleDestinations(auth: auth).filter { destination in
            guard let query else { return true }
            return destination.localizedTitle(using: i18n).localizedStandardContains(query)
                || destination.title.localizedStandardContains(query)
                || destination.group.title.localizedStandardContains(query)
                || destination.group.localizedTitle(using: i18n).localizedStandardContains(query)
        }
        let grouped = Dictionary(grouping: matches, by: \.group)
        return DestinationGroup.allCases.compactMap { group in
            grouped[group].map { (group, $0) }
        }
    }

    @MainActor
    static func isVisible(_ destination: Destination, auth: AuthStore) -> Bool {
        if destination.key == "taxData" { return auth.user?.isAdmin == true }
        if ["warehouseAccounts", "paymentAccounts"].contains(destination.key) {
            return auth.administersLedger
        }
        if auth.isLocal && ["tapToPay", "retailInquiries", "suppliers", "replenishment", "checks", "fet", "fetLedger",
                            "fetSources", "warehousePerformance", "accountingPeriods", "stripeClearing", "tiers"].contains(destination.key) {
            return false
        }
        if ["monthlySales", "warehousePerformance"].contains(destination.key),
           auth.user?.warehouseScope != nil && !auth.canViewCost { return false }
        if destination.key == "users" { return auth.canManageStaff }
        if destination.key == "money", auth.has("payments.collect") { return true }
        guard destination.requiredPermissions.allSatisfy(auth.has) else { return false }
        guard let permission = destination.permission else { return true }
        return auth.has(permission)
            || destination.alternatePermission.map(auth.has) == true
            || destination.additionalPermissions.contains(where: auth.has)
    }

    @MainActor
    static func isVisible(_ key: String, auth: AuthStore) -> Bool {
        destination(for: key).map { isVisible($0, auth: auth) } ?? false
    }
}

@MainActor
final class TabsStore: ObservableObject {
    private let storageKey = "ts_tabs"
    private let defaults: UserDefaults

    @Published private(set) var pinned = DestinationRegistry.defaultPinned

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        guard
            let data = defaults.data(forKey: storageKey),
            let decoded = try? JSONDecoder().decode([String].self, from: data)
        else {
            return
        }

        let sanitized = sanitize(decoded)
        if decoded.isEmpty || !sanitized.isEmpty {
            pinned = sanitized
        }
    }

    func visiblePinned(auth: AuthStore) -> [Destination] {
        pinned.compactMap(DestinationRegistry.destination(for:))
            .filter { DestinationRegistry.isVisible($0, auth: auth) }
    }

    func toggle(_ destination: Destination, auth: AuthStore) {
        guard DestinationRegistry.isVisible(destination, auth: auth) else { return }
        if pinned.contains(destination.key) {
            setPinned(pinned.filter { $0 != destination.key })
        } else {
            var next = pinned
            if next.count == DestinationRegistry.maxPinned {
                // A previous user's hidden tab must not block the last visible slot.
                guard let hidden = next.lastIndex(where: { !DestinationRegistry.isVisible($0, auth: auth) }) else { return }
                next.remove(at: hidden)
            }
            setPinned(next + [destination.key])
        }
    }

    func setPinned(_ keys: [String]) {
        let next = sanitize(keys)
        pinned = next

        if let data = try? JSONEncoder().encode(next) {
            defaults.set(data, forKey: storageKey)
        }
    }

    private func sanitize(_ keys: [String]) -> [String] {
        var seen = Set<String>()
        var output: [String] = []

        for key in keys where DestinationRegistry.destination(for: key) != nil && !seen.contains(key) {
            seen.insert(key)
            output.append(key)
        }

        return Array(output.prefix(DestinationRegistry.maxPinned))
    }
}
