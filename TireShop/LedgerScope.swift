import SwiftUI

struct LedgerFilter: Equatable {
    var sites: [LedgerSite] = []
    var site: LedgerSite?
    var local = false
    var warehouseID: String? { local ? nil : site?.id }
    var company: Bool { !local && site == nil }
    var active: Bool { site?.active != false }

    func exportPath(_ report: WorkbookExport) -> String? {
        guard let warehouseID else { return report.path }
        guard warehouseID.nilIfBlank != nil else { return nil }
        switch report {
        case .trialBalance:
            return AccountingRoute.query("/accounting/export", ["warehouseId": warehouseID])
        case .cashBalances(let filter):
            guard filter.valid else { return nil }
            return AccountingRoute.query("/accounting/cash-accounts/export", ["search": filter.search, "warehouseId": warehouseID])
        case .eod(let date):
            guard report.path != nil else { return nil }
            return AccountingRoute.query("/accounting/reports/eod/export", ["date": date, "warehouseId": warehouseID])
        default: return report.path
        }
    }
}

private struct LedgerFilterKey: EnvironmentKey {
    static let defaultValue = LedgerFilter()
}

extension EnvironmentValues {
    var ledgerFilter: LedgerFilter {
        get { self[LedgerFilterKey.self] }
        set { self[LedgerFilterKey.self] = newValue }
    }
}

/// The server scopes local sessions automatically. Never send a warehouse
/// override on their behalf, or fall back to a company report after a switch.
struct LedgerScopeView<Content: View>: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var lang: I18nStore
    @State private var sites: [LedgerSite] = []
    @State private var selected = ""
    @State private var retry = 0
    @State private var failure: String?
    @ViewBuilder let content: (LedgerFilter) -> Content

    private var chooser: Bool { !auth.isLocal && auth.canChooseLedger && auth.user?.warehouseScope != nil }
    private var ledger: LedgerFilter {
        LedgerFilter(sites: chooser ? sites : [], site: chooser ? sites.first { $0.id == selected } : nil, local: auth.isLocal)
    }

    var body: some View {
        VStack(spacing: 0) {
            if auth.isLocal {
                Label(auth.localWarehouseCode ?? lang.accounting("Local warehouse", "本仓库"), systemImage: "shippingbox")
                    .font(.subheadline).foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal)
            } else if chooser, !sites.isEmpty {
                Menu {
                    Picker(lang.accounting("Report scope", "报表范围"), selection: $selected) {
                        Text(lang.accounting("All warehouses", "全部仓库")).tag("")
                        ForEach(sites) { site in Text(site.label(lang)).tag(site.id) }
                    }
                } label: {
                    HStack {
                        Label(ledger.site?.label(lang) ?? lang.accounting("All warehouses", "全部仓库"), systemImage: "shippingbox")
                            .multilineTextAlignment(.leading)
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down").font(.caption)
                    }.frame(minHeight: 44).padding(.horizontal).contentShape(Rectangle())
                }
            } else if chooser, let failure {
                Button { retry += 1 } label: {
                    Label(lang.accounting("Reload warehouses", "重新加载仓库"), systemImage: "arrow.clockwise")
                }.accessibilityHint(failure).frame(minHeight: 44)
            }
            if selected.isEmpty || ledger.site != nil || auth.isLocal {
                content(ledger).environment(\.ledgerFilter, ledger)
                    .id(ledger.warehouseID ?? auth.localWarehouseID ?? "")
            } else {
                Button(lang.accounting("Return to company report", "返回公司报表")) { selected = "" }
            }
        }
        .task(id: "\(auth.sessionRevision):\(chooser):\(retry)") {
            guard chooser else { return }
            let session = AppSessionIdentity(auth)
            failure = nil
            do {
                let rows: [LedgerSite] = try await APIClient.shared.request("/warehouses", cachePolicy: .reloadIgnoringLocalCacheData)
                guard !Task.isCancelled, session.isCurrent(auth) else { return }
                sites = rows
            } catch {
                if !Task.isCancelled, session.isCurrent(auth) { failure = error.localizedDescription }
            }
        }
    }
}

struct WarehouseProfitComparison: View {
    @EnvironmentObject private var lang: I18nStore
    let sites: [LedgerSite]
    let from, to: String

    var body: some View {
        List {
            Text("\(from) – \(to)").foregroundStyle(Theme.muted)
            ForEach(sites) { site in
                Section(site.label(lang)) {
                    let path = AccountingRoute.query("/accounting/reports/pnl", ["warehouseId": site.id, "from": from, "to": to])
                    AccountingRead(path: path) { (pnl: Pnl) in
                        RowLine(title: lang.accounting("Revenue", "收入"), subtitle: nil, trailing: AppFormat.money(pnl.revenueTotal))
                        RowLine(title: lang.accounting("Expenses", "支出"), subtitle: nil, trailing: AppFormat.money(pnl.expensesTotal))
                        RowLine(title: lang.t("accounting.netIncome"), subtitle: nil, trailing: AppFormat.money(pnl.netIncome))
                    }
                }
            }
        }.navigationTitle(lang.accounting("Compare warehouses", "仓库对比"))
    }
}

extension CashAccount {
    var isCheckDrawer: Bool { (sourceCode ?? code) == "1010" }
    var postingWarehouse: String? { warehouseAccess?.count == 1 ? warehouseAccess?.first?.id : nil }
    var needsWarehouse: Bool { (warehouseAccess?.count ?? 0) > 1 }

    func allowsExpense(local: Bool) -> Bool {
        guard cashReadOnly != true, !isCheckDrawer else { return false }
        guard local else { return true }
        let reserved = ["1010", "1030", "1031"]
        return type == "ASSET" && canFundPayouts == true && code >= "1000" && code < "1100"
            && !reserved.contains(code) && !reserved.contains(sourceCode ?? code)
    }

    func acceptsChecks(owner: String?, location: String) -> Bool {
        guard !isCheckDrawer, cashReadOnly != true, canFundPayouts != false else { return false }
        if let access = warehouseAccess, warehouseId != nil || !access.isEmpty {
            return access.contains { site in owner.map { $0 == site.id } ?? (location == site.code) }
        }
        guard let warehouseId else { return true }
        return owner.map { $0 == warehouseId } ?? (warehouseCode == location)
    }
}

/// Until a changed scope loads, there is no account to submit. A failed
/// warehouse request cannot leave a previously selected account available.
struct CashWarehouseChoice {
    var selection: String?
    var loadedID: String?
    var loaded: [CashAccount] = []

    func id(_ ledger: LedgerFilter) -> String? {
        (selection ?? ledger.warehouseID)?.nilIfBlank
    }

    func accounts(in ledger: LedgerFilter, initial: [CashAccount]) -> [CashAccount] {
        let key = id(ledger)
        let rows = key == ledger.warehouseID ? initial : ((key ?? "") == loadedID && loadedID != nil ? loaded : [])
        return rows.filter { $0.cashReadOnly != true }
    }
}

struct CashWarehousePicker: View {
    @EnvironmentObject private var lang: I18nStore
    @EnvironmentObject private var auth: AuthStore
    @Environment(\.ledgerFilter) private var ledger
    let title: String
    @Binding var choice: CashWarehouseChoice
    let reset: () -> Void
    @State private var failure: String?
    @State private var retry = 0
    private var key: String { choice.id(ledger) ?? "" }

    var body: some View {
        if !ledger.local && !ledger.sites.isEmpty {
            Picker(title, selection: Binding(get: { key }, set: { value in
                guard value != key else { return }
                choice = CashWarehouseChoice(selection: value)
                reset()
            })) {
                Text(lang.accounting("Company", "公司")).tag("")
                ForEach(ledger.sites.filter { $0.active == true }) { site in Text(site.label(lang)).tag(site.id) }
            }.task(id: "\(key):\(retry)") {
                let id = key, session = AppSessionIdentity(auth)
                failure = nil
                guard id != (ledger.warehouseID ?? "") else { return }
                do {
                    let rows = try await CashAccountsAPI(warehouseID: id.nilIfBlank).list()
                    guard !Task.isCancelled, session.isCurrent(auth), key == id else { return }
                    choice = .init(selection: id, loadedID: id, loaded: rows)
                } catch {
                    if !Task.isCancelled, session.isCurrent(auth), key == id { failure = error.localizedDescription }
                }
            }
            if let failure {
                Text(failure).foregroundStyle(Theme.danger)
                Button(lang.t("common.retry")) { retry += 1 }
            } else if key != (ledger.warehouseID ?? "") && key != choice.loadedID {
                ProgressView()
            }
        }
    }
}
