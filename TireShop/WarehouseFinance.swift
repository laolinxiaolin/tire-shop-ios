import SwiftUI

/// Cash access lists contain just the warehouse ID and code. Reports may also
/// include a name and closed warehouses with outstanding historical activity.
struct LedgerSite: Codable, Identifiable, Hashable {
    let id, code: String
    var name: String? = nil
    var active: Bool? = nil

    @MainActor func label(_ lang: I18nStore) -> String {
        [code, name?.nilIfBlank, active == false ? lang.accounting("Inactive", "已停用") : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

extension AuthStore {
    var administersLedger: Bool {
        user?.isAdmin == true && user?.isDemo != true && has("accounting.manage") && !isLocal
    }

    var canExportLedger: Bool { canExportRecords }

    var canChooseLedger: Bool {
        user?.isAdmin == true || user?.warehouseScope == "ALL"
    }
}

struct WarehouseChart: Decodable {
    struct Asset: Decodable, Identifiable {
        let id, code, name: String
        let shareable: Bool
    }
    struct Route: Decodable {
        struct Account: Decodable { let code, name: String }
        let sourceAccountId: String
        let shared: Bool
        let account: Account
    }
    struct Site: Decodable, Identifiable {
        let id, code, name: String
        let accountRoutes: [Route]
        var shared: Set<String> { Set(accountRoutes.filter(\.shared).map(\.account.code)) }
    }
    struct Configuration: Encodable, Equatable, Sendable {
        let sharedCodes, sourceCodes: [String]
    }
    let sites: [Site]
    let assets: [Asset]
    let settlementSites: [LedgerSite]?

    var settlementOptions: [LedgerSite] {
        settlementSites ?? sites.filter { !$0.accountRoutes.isEmpty }.map { LedgerSite(id: $0.id, code: $0.code, name: $0.name) }
    }

    func configured(_ site: Site) -> Bool {
        !assets.isEmpty && Set(site.accountRoutes.map(\.sourceAccountId)) == Set(assets.map(\.id))
    }

    func configuration(_ site: Site, shared: Set<String>) -> Configuration? {
        let codes = assets.map(\.code)
        guard !configured(site), Set(codes).count == codes.count, shared.contains("1031"),
              shared.isSubset(of: Set(assets.filter(\.shareable).map(\.code))) else { return nil }
        for route in site.accountRoutes {
            guard let asset = assets.first(where: { $0.id == route.sourceAccountId }),
                  route.shared == shared.contains(asset.code) else { return nil }
        }
        return Configuration(sharedCodes: codes.filter(shared.contains), sourceCodes: codes)
    }
}

struct ReceiptAccountSettings: Decodable {
    struct Method: Decodable, Identifiable {
        let id, name, sourceCode: String
        let accountId: String?
        func accepts(_ account: Account) -> Bool {
            func cash(_ code: String) -> Bool {
                code.range(of: #"^(1000|1020|10[4-9][0-9])$"#, options: .regularExpression) != nil
            }
            return cash(sourceCode) ? account.canFundPayouts && cash(account.code) : account.code == sourceCode
        }
    }
    struct Account: Decodable, Identifiable {
        let id, code, name: String
        let canFundPayouts: Bool
    }
    struct Assignment: Encodable, Equatable, Sendable {
        let methodId, accountId: String
    }
    struct Patch: Encodable, Equatable, Sendable {
        let assignments, previous: [Assignment]
    }
    let configured: Bool
    let methods: [Method]
    let accounts: [Account]

    func patch(_ choices: [String: String]) -> Patch? {
        guard !configured, Set(methods.map(\.id)).count == methods.count else { return nil }
        var previous: [Assignment] = []
        var current: [Assignment] = []
        for method in methods {
            if let original = method.accountId?.nilIfBlank { previous.append(.init(methodId: method.id, accountId: original)) }
            guard let selected = (choices[method.id] ?? method.accountId)?.nilIfBlank else { continue }
            guard accounts.contains(where: { $0.id == selected && method.accepts($0) }) else { return nil }
            current.append(.init(methodId: method.id, accountId: selected))
        }
        return current == previous ? nil : Patch(assignments: current, previous: previous)
    }
}

struct CashSiteAccess: Decodable, Identifiable {
    let id, code, name: String
    let active, enabled: Bool
    let locked, optionalDrawer: Bool?
    let routedCode: String?

    struct Patch: Encodable, Equatable, Sendable {
        let warehouseIds, previousWarehouseIds: [String]
    }
    var editable: Bool { active && locked != true }

    static func patch(_ sites: [Self], enabled: Set<String>) -> Patch? {
        let previous = sites.filter(\.enabled).map(\.id)
        guard enabled != Set(previous), enabled.isSubset(of: Set(sites.map(\.id))),
              sites.allSatisfy({ $0.editable || $0.enabled == enabled.contains($0.id) }) else { return nil }
        return Patch(warehouseIds: sites.map(\.id).filter(enabled.contains), previousWarehouseIds: previous)
    }
}

enum LedgerCurrency {
    static func parse(_ text: String, signed: Bool = false) -> Decimal? {
        let pattern = signed ? #"^-?[0-9]+(?:\.[0-9]{1,2})?$"# : #"^[0-9]+(?:\.[0-9]{1,2})?$"#
        guard text.range(of: pattern, options: .regularExpression) != nil, text.utf8.count <= 30,
              let number = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")),
              abs(number) < Decimal(1_000_000_000_000 as Int64) else { return nil }
        return number
    }
    static func display(_ value: Decimal) -> String { AppFormat.money(NSDecimalNumber(decimal: value).doubleValue) }
}

struct WarehouseOpening: Decodable, Identifiable {
    struct Input: Encodable, Equatable, Sendable {
        let sourceCode: String
        let amount: Decimal
        let reference: String
    }
    let sourceCode, targetCode: String
    let available, allocated: Decimal
    var id: String { sourceCode }
    func input(amount: String, reference: String) -> Input? {
        guard allocated == 0, let value = LedgerCurrency.parse(amount), value > 0, value <= available,
              let review = reference.nilIfBlank, review.utf16.count <= 120 else { return nil }
        return Input(sourceCode: sourceCode, amount: value, reference: review)
    }
}

struct LedgerSplit: Codable, Equatable, Sendable {
    struct Charges: Equatable {
        var gross = ""
        var fees = ""
    }
    let warehouseId: String
    let gross, fees: Decimal

    // A refunded site can have negative receipts, or retain only fees.
    static func matching(_ input: [String: Charges], sites: [LedgerSite], gross: Decimal, fees: Decimal) -> [Self]? {
        guard Set(input.keys).isSubset(of: Set(sites.map(\.id))), Set(sites.map(\.id)).count == sites.count else { return nil }
        var lines: [Self] = []
        for site in sites {
            guard let entry = input[site.id] else { continue }
            guard let amount = LedgerCurrency.parse(entry.gross.nilIfBlank ?? "0", signed: true),
                  let fee = LedgerCurrency.parse(entry.fees.nilIfBlank ?? "0") else { return nil }
            if amount != 0 || fee != 0 { lines.append(Self(warehouseId: site.id, gross: amount, fees: fee)) }
        }
        guard !lines.isEmpty, lines.reduce(Decimal.zero, { $0 + $1.gross }) == gross,
              lines.reduce(Decimal.zero, { $0 + $1.fees }) == fees else { return nil }
        return lines
    }
}

struct UnallocatedPayout: Decodable, Identifiable {
    struct Input: Encodable, Equatable, Sendable {
        let allocations: [LedgerSplit]
        let priorAllocationId: String?
    }
    let ref, date: String
    let net, fees: Decimal
    let priorAllocationId, unmatched: String?
    var id: String { ref }
    var gross: Decimal { net + fees }

    func input(_ charges: [String: LedgerSplit.Charges], sites: [LedgerSite]) -> Input? {
        guard unmatched?.nilIfBlank == nil, let rows = LedgerSplit.matching(charges, sites: sites, gross: gross, fees: fees) else { return nil }
        return Input(allocations: rows, priorAllocationId: priorAllocationId)
    }
}

struct ReviewedPayout: Decodable {
    struct Line: Decodable { let code: String; let gross, fees: Decimal }
    struct Reversal: Encodable, Equatable, Sendable { let allocationId, reason: String }
    let id, payout: String
    let allocations: [Line]
    func reversal(reason: String) -> Reversal? {
        guard let text = reason.nilIfBlank, text.utf16.count <= 200 else { return nil }
        return Reversal(allocationId: id, reason: text)
    }
}

enum LedgerEndpoint {
    static let assets = "/accounting/warehouse-accounts"
    static let cash = "/accounting/cash-accounts"
    static let payouts = assets + "/payouts"
    static func site(_ id: String) -> String { assets + "/" + AccountingRoute.segment(id) }
    static func payout(_ ref: String) -> String { payouts + "/" + AccountingRoute.segment(ref) }
    static func cashAccess(_ id: String) -> String { cash + "/" + AccountingRoute.segment(id) + "/access" }
    static func payments(_ id: String) -> String {
        AccountingRoute.query("/accounting/payment-accounts", ["warehouseId": id])
    }
}

extension ReceivableCustomerDetail {
    var receiptLocations: [String] {
        var seen = Set<String>()
        return openInvoices.map { $0.sale.location ?? "" }.filter { seen.insert($0).inserted }
    }

    func receipt(at code: String) -> Self {
        let rows = openInvoices.filter { ($0.sale.location ?? "") == code }
        let legacy = code.isEmpty && storeCreditByLocation == nil && receiptLocations.allSatisfy(\.isEmpty)
        return Self(customer: customer, totalBalance: rows.reduce(0) { $0 + $1.balance }, openInvoices: rows,
                    storeCredit: legacy ? storeCredit : (storeCreditByLocation?[code] ?? 0))
    }

    func reviewedApplications(_ rows: [ReceivableApplication], methodCode: String?, feeRate: String?) throws -> [ReceivableApplication] {
        guard receiptLocations.count == 1 else { throw APIError(status: 400, message: "payment.invalidAmount") }
        return try rows.map { row in
            guard let invoice = openInvoices.first(where: { $0.id == row.invoiceId }),
                  let cents = CollectionMoney.cents(row.amount) else {
                throw APIError(status: 400, message: "payment.invalidAmount")
            }
            guard invoice.sale.location != nil else { return row }
            let fee = methodCode == "2400" ? Decimal.zero :
                ManualTenderAmounts.surcharge(amount: CollectionMoney.text(cents: cents), feeRate: feeRate)
            return .init(invoiceId: row.invoiceId, amount: row.amount, expectedBalance: invoice.balance,
                         expectedPaidTotal: invoice.paidTotal, expectedSurcharge: fee)
        }
    }
}

extension PaymentFundingAccount {
    func funds(_ sites: [String?]) -> Bool {
        // An explicitly empty access list revokes even the original assignment.
        let grants: [String]
        if let payoutSites { grants = payoutSites }
        else if warehouseId != nil { grants = [warehouseCode].compactMap { $0 } }
        else { return true }
        return !sites.isEmpty && sites.allSatisfy { site in
            guard let code = site?.nilIfBlank else { return false }
            return grants.contains(code)
        }
    }

    @MainActor func fundingLabel(_ lang: I18nStore) -> String {
        let owner = payoutSites?.joined(separator: " / ") ?? warehouseCode ?? lang.accounting("Company", "公司")
        return "\(owner) · \(code) · \(name)"
    }
}

extension PayableVendorDetail.Item {
    var fundingSite: String? { container?.location ?? transfer?.toLocation }
}

extension PayableVendorDetail {
    var mixedDestinations: Bool { Set(items.map(\.fundingSite)).count > 1 }
    var fundingSites: [String] { Set(items.compactMap(\.fundingSite)).sorted() }
}

extension PaymentApplicationLine {
    static func installmentSites(_ lines: [Self], amount: Double) -> [String?] {
        var cents = CollectionMoney.cents(amount) ?? 0
        var ordered: [(line: PaymentApplicationLine, date: Date)] = []
        for line in lines {
            let date = AppFormat.date(line.cost.createdAt) ?? Date.distantPast
            ordered.append((line: line, date: date))
        }
        ordered.sort { lhs, rhs in
            if lhs.date == rhs.date { return lhs.line.id < rhs.line.id }
            return lhs.date < rhs.date
        }
        var sites: [String?] = []
        for entry in ordered where cents > 0 {
            let line = entry.line
            guard let total = CollectionMoney.cents(line.amount), let paid = CollectionMoney.cents(line.paidAmount) else {
                return [nil]
            }
            guard total > paid else { continue }
            sites.append(line.cost.container?.location ?? line.cost.transfer?.toLocation)
            cents -= total - paid
        }
        if cents > 0 { sites.append(nil) }
        return sites
    }
}
