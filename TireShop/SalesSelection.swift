import SwiftUI

/// Retain selected amounts across page loads and re-sorting. A changed result
/// filter is a different selection, even if some sale IDs happen to match.
struct SalesSelection {
    private var rows: [String: SaleListItem] = [:]

    var ids: Set<String> { Set(rows.keys) }
    var count: Int { rows.count }
    func contains(_ id: String) -> Bool { rows[id] != nil }

    mutating func toggle(_ sale: SaleListItem) {
        if rows.removeValue(forKey: sale.id) == nil { rows[sale.id] = sale }
    }

    mutating func select(_ items: [SaleListItem]) {
        for sale in items { rows[sale.id] = sale }
    }

    mutating func refresh(_ items: [SaleListItem], complete: Bool = false) {
        guard !rows.isEmpty else { return }
        if complete {
            let current = Set(items.map(\.id))
            rows = rows.filter { current.contains($0.key) }
        }
        for sale in items where contains(sale.id) { rows[sale.id] = sale }
    }

    var summary: SalesSummary? {
        guard !rows.isEmpty else { return nil }
        func sum(_ value: (SaleListItem) -> String?) -> String? {
            var result: Decimal = 0
            for row in rows.values {
                // A withheld profit makes the whole selection's profit unavailable.
                guard let raw = value(row) else { return nil }
                guard let amount = Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX")) else { return "—" }
                result += amount
            }
            return NSDecimalNumber(decimal: result).stringValue
        }
        return SalesSummary(count: count, tireQty: rows.values.reduce(0) { $0 + $1.tireQty },
                            taxAmount: sum { $0.taxAmount } ?? "—", grossProfit: sum { $0.grossProfit },
                            total: sum { $0.total } ?? "—", chargedTotal: sum { $0.chargedTotal ?? $0.total },
                            surchargeTotal: sum { $0.surchargeTotal ?? "0" })
    }
}

struct SalesCustomerPreview: View {
    let customer: CustomerSummary
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if auth.has("customers.view") {
                    AsyncContentView(load: { try await CustomersAPI().get(id: customer.id) }) { details in
                        List {
                            Section {
                                RowLine(title: details.name, subtitle: details.company)
                                if details.taxExempt {
                                    RowLine(title: i18n.shop("Tax exempt", "免税"), subtitle: details.taxExemptNumber)
                                }
                                RowLine(title: i18n.shop("Account", "账户"), trailing: details.accountEnabled
                                    ? i18n.shop("On account", "可赊账") : i18n.shop("Cash only", "现结"))
                            }
                            Section {
                                RowLine(title: i18n.shop("Phone", "电话"), subtitle: AppFormat.phone(details.phone))
                                RowLine(title: i18n.shop("Email", "电子邮箱"), subtitle: details.email ?? "—")
                                RowLine(title: i18n.shop("Address", "地址"), subtitle: address(details))
                                if let notes = details.notes?.nilIfBlank {
                                    RowLine(title: i18n.shop("Notes", "备注"), subtitle: notes)
                                }
                            }.textSelection(.enabled)
                            NavigationLink(value: AppRoute.customerDetail(id: details.id, name: details.name)) {
                                Label(i18n.shop("Open customer profile", "打开客户资料"), systemImage: "person.crop.circle")
                            }
                        }
                    }
                }
            }
            .navigationDestination(for: AppRoute.self) { AppRouteDestinationView(route: $0) }
            .navigationTitle(i18n.t("saleDetail.customer"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(i18n.t("common.done")) { dismiss() }
                }
            }
        }
    }

    private func address(_ info: Customer) -> String {
        [info.address, info.address2, info.city, info.state, info.postalCode]
            .compactMap { $0?.nilIfBlank }.joined(separator: ", ").nilIfBlank ?? "—"
    }
}
