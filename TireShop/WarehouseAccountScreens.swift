import SwiftUI

/// A write with an uncertain result must be reconciled against a fresh read
/// before it can be repeated. This also prevents retrying a stale chart.
@MainActor
final class LedgerWriter: ObservableObject {
    @Published private(set) var saving = false
    @Published private(set) var failure: String?
    var locked: Bool { saving || failure != nil }

    func send<Body: Encodable & Sendable>(_ path: String, method: String = "POST", body: Body, auth: AuthStore,
                               success: () -> Void) async {
        guard !locked, auth.administersLedger else { return }
        let session = AppSessionIdentity(auth)
        saving = true
        defer { saving = false }
        do {
            let _: EmptyResponse = try await APIClient.shared.request(path, method: method, body: body, expectedServerURL: session.server)
            guard session.isCurrent(auth), auth.administersLedger else { return }
            success()
        } catch {
            if session.isCurrent(auth) { failure = error.localizedDescription }
        }
    }
}

private struct LedgerWriteFeedback: View {
    @EnvironmentObject private var lang: I18nStore
    @ObservedObject var writer: LedgerWriter
    let reload: () -> Void

    var body: some View {
        if writer.saving { ProgressView() }
        if let failure = writer.failure {
            Section {
                InlineErrorText(message: failure)
                Button(lang.accounting("Reload and review", "重新加载并核对"), action: reload)
            }
        }
    }
}

struct WarehouseAccountsScreen: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var lang: I18nStore
    @State private var revision = 0
    @State private var selected: String?
    @State private var notice: String?

    init(warehouseID: String? = nil) { _selected = State(initialValue: warehouseID) }

    var body: some View {
        List {
            if !auth.administersLedger {
                Text(lang.accounting("Only administrators can configure warehouse accounts.", "仅管理员可设置仓库账户。"))
            } else {
                if let notice { Text(notice).foregroundStyle(Theme.success) }
                AccountingRead(path: LedgerEndpoint.assets, revision: revision) { (chart: WarehouseChart) in
                    assetSections(chart)
                }
            }
        }
        .navigationTitle(lang.accounting("Warehouse accounts", "仓库资产账户"))
    }

    @ViewBuilder private func assetSections(_ chart: WarehouseChart) -> some View {
        let id = selected ?? chart.sites.first?.id ?? ""
        if !chart.sites.isEmpty {
            Section(lang.accounting("Warehouse", "仓库")) {
                if chart.sites.count > 1 {
                    SectionTabs(lang.accounting("Warehouse", "仓库"), selection: Binding(
                        get: { id }, set: { selected = $0; notice = nil }
                    ), options: chart.sites.map(\.id)) { option in
                        chart.sites.first { $0.id == option }?.code ?? option
                    }
                }
                if let site = chart.sites.first(where: { $0.id == id }) {
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        Text(site.code + " · " + site.name).font(.headline)
                        Text(lang.accounting("\(site.accountRoutes.count) of \(chart.assets.count) accounts configured",
                                             "已配置 \(site.accountRoutes.count) / \(chart.assets.count) 个账户"))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }.fixedSize(horizontal: false, vertical: true)
                }
            }
            if let site = chart.sites.first(where: { $0.id == id }) {
                NavigationLink(lang.accounting("Payment accounts", "仓库收款账户")) {
                    PaymentAccountsScreen(warehouseID: site.id)
                }
                WarehouseMappingForm(chart: chart, site: site) { saved in
                    guard (selected ?? chart.sites.first?.id) == site.id else { return }
                    selected = site.id
                    notice = saved ? lang.accounting("Accounts configured.", "账户已配置。") : nil
                    revision += 1
                }.id(site.id)
            } else {
                InlineErrorText(message: lang.accounting("Warehouse unavailable.", "仓库不可用。"))
            }
        } else {
            Text(lang.accounting("No active warehouses.", "暂无启用的仓库。"))
        }
        if !chart.settlementOptions.isEmpty {
            Section(lang.accounting("Shared Stripe clearing", "Stripe 统一清算")) {
                NavigationLink(lang.accounting("Allocate a payout", "分摊结算单")) {
                    PayoutAllocationScreen(sites: chart.settlementOptions)
                }
                NavigationLink(lang.accounting("Review latest allocation", "核对最近一笔分摊")) {
                    PayoutReversalScreen()
                }
            }
        }
    }
}

private struct WarehouseMappingForm: View {
    @EnvironmentObject private var lang: I18nStore
    @EnvironmentObject private var auth: AuthStore
    let chart: WarehouseChart
    let site: WarehouseChart.Site
    let reload: (Bool) -> Void
    @StateObject private var writer = LedgerWriter()
    @State private var proposed: Set<String>?
    @State private var confirming = false
    private var shared: Set<String> { proposed ?? site.shared }
    private var draft: WarehouseChart.Configuration? { chart.configuration(site, shared: shared) }

    var body: some View {
        Section {
            ForEach(chart.assets) { asset in assetRow(asset) }
        } header: {
            Text(lang.accounting("Posting accounts", "入账账户") + " · " + site.code)
        } footer: {
            Text(lang.accounting("Permanent mappings route receipts and payouts to the document’s warehouse. Stripe clearing (1031) must be shared.", "永久映射将收付款记入原始单据的仓库。Stripe 清算科目 1031 必须共享。"))
        }.disabled(writer.locked)
        if chart.configured(site) {
            NavigationLink(lang.accounting("Review opening balances", "核对期初余额")) {
                WarehouseOpeningScreen(site: site, assets: chart.assets)
            }
        } else {
            Section {
                Text(site.accountRoutes.isEmpty
                     ? lang.accounting("For manual receipts alone, use Payment accounts. Permanent mappings are optional.", "仅手动收款时，可使用收款账户，无需启用永久映射。")
                     : lang.accounting("Local staff cannot post to unmapped accounts.", "本仓库员工无法使用未映射的账户。"))
                    .font(.footnote)
                Button(lang.accounting("Activate accounts for ", "启用仓库账户 · ") + site.code) { confirming = true }
                    .disabled(draft == nil || writer.locked)
                    .alert(lang.accounting("Lock account mappings?", "确认锁定科目映射？"), isPresented: $confirming) {
                        Button(lang.t("common.cancel"), role: .cancel) {}
                        Button(lang.accounting("Activate", "启用"), role: .destructive) {
                            guard let draft else { return }
                            Task { await writer.send(LedgerEndpoint.site(site.id), body: draft, auth: auth) { reload(true) } }
                        }
                    } message: {
                        Text(site.code + " · " + lang.accounting(
                            "This permanently locks the reviewed accounts, replaces manual payment settings and transfers balances already tagged to this warehouse. Review the activation journal before allocating opening balances.",
                            "这将永久锁定所选账户，替换手动收款设置，并转入已标记为本仓的余额。分配期初余额前，请核对启用分录。"))
                    }
            }
            LedgerWriteFeedback(writer: writer) { reload(false) }
        }
    }

    private func assetRow(_ asset: WarehouseChart.Asset) -> some View {
        let route = site.accountRoutes.first { $0.sourceAccountId == asset.id }
        let checked = shared.contains(asset.code)
        let target = route?.account.code ?? (checked ? asset.code : asset.code == "1031" ? "—" : asset.code + "-" + site.code)
        return VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text(asset.name).font(.headline)
            Text("\(asset.code) → \(target)").font(.subheadline.monospacedDigit())
            if route != nil {
                Label(checked ? lang.accounting("Shared", "共享") : lang.accounting("Dedicated", "仓库专用"), systemImage: "lock")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if asset.shareable {
                Toggle(lang.accounting("Share with company", "与公司共享"), isOn: Binding(
                    get: { checked },
                    set: { on in proposed = on ? shared.union([asset.code]) : shared.subtracting([asset.code]) }
                ))
            }
        }
    }
}

private struct WarehouseOpeningScreen: View {
    @EnvironmentObject private var lang: I18nStore
    @EnvironmentObject private var auth: AuthStore
    let site: WarehouseChart.Site
    let assets: [WarehouseChart.Asset]
    @State private var revision = 0
    @State private var notice: String?
    private var url: String { LedgerEndpoint.site(site.id) + "/opening" }
    var body: some View {
        Form {
            Text(site.code + " · " + lang.accounting("Allocate only unassigned balances reconciled by Finance. Each account can receive one opening entry in the current period.", "仅分配财务已核实且尚未归属仓库的余额。每个账户只可在当前期间录入一次期初余额。"))
                .font(.footnote)
            if let notice { Text(notice).foregroundStyle(Theme.success) }
            if auth.administersLedger {
                AccountingRead(path: url, revision: revision) { (rows: [WarehouseOpening]) in
                    OpeningEntryForm(site: site, rows: rows, assets: assets) { saved in
                        notice = saved ? lang.accounting("Opening entry posted.", "期初余额已入账。") : nil
                        revision += 1
                    }.id(revision)
                }
            }
        }
        .navigationTitle(lang.accounting("Opening balances", "期初余额"))
    }
}

private struct OpeningEntryForm: View {
    @EnvironmentObject private var lang: I18nStore
    @EnvironmentObject private var auth: AuthStore
    let site: WarehouseChart.Site
    let rows: [WarehouseOpening]
    let assets: [WarehouseChart.Asset]
    let reload: (Bool) -> Void
    @StateObject private var writer = LedgerWriter()
    @State private var code = ""
    @State private var amount = ""
    @State private var reference = ""
    @State private var confirming = false

    var body: some View {
        Section {
            Picker(lang.accounting("Source asset", "来源科目"), selection: $code) {
                Text(lang.t("common.select")).tag("")
                ForEach(rows) { row in
                    Text(row.sourceCode + " · " + (assets.first { $0.code == row.sourceCode }?.name ?? "") + " → " + row.targetCode)
                        .tag(row.sourceCode)
                }
            }.onChange(of: code) { amount = ""; reference = "" }.disabled(rows.isEmpty)
            if let row = rows.first(where: { $0.sourceCode == code }) {
                LabeledContent(lang.accounting("Unassigned balance", "未分配余额"), value: LedgerCurrency.display(row.available))
                LabeledContent(lang.accounting("Allocated here", "本仓已分配"), value: LedgerCurrency.display(row.allocated))
                if row.allocated == 0 && row.available > 0 {
                    let input = row.input(amount: amount, reference: reference)
                    AppTextField(label: lang.accounting("Opening amount (USD)", "期初金额（美元）"), text: $amount, keyboardType: .decimalPad)
                    AppTextField(label: lang.accounting("Finance review reference", "财务核对单号"), text: $reference)
                    Button(lang.accounting("Post opening balance", "期初余额入账")) { confirming = true }
                        .disabled(input == nil)
                        .alert(lang.accounting("Confirm reconciled amount", "确认已核对的金额"), isPresented: $confirming) {
                            Button(lang.t("common.cancel"), role: .cancel) {}
                            Button(lang.accounting("Post", "入账")) {
                                guard let input else { return }
                                Task { await writer.send(LedgerEndpoint.site(site.id) + "/opening", body: input, auth: auth) { reload(true) } }
                            }
                        } message: {
                            Text([site.code, row.targetCode, LedgerCurrency.display(input?.amount ?? 0), reference].joined(separator: " · "))
                        }
                }
            }
        }.disabled(writer.locked)
        LedgerWriteFeedback(writer: writer) { reload(false) }
    }
}

struct PaymentAccountsScreen: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var lang: I18nStore
    @State private var warehouseID: String
    @State private var revision = 0
    @State private var saved = false

    init(warehouseID: String? = nil) { _warehouseID = State(initialValue: warehouseID ?? "") }

    var body: some View {
        Form {
            if auth.administersLedger {
                AccountingRead(path: "/warehouses", revision: revision) { (sites: [LedgerSite]) in
                    let active = sites.filter { $0.active == true }
                    if !active.isEmpty {
                        Section(lang.accounting("Warehouse", "仓库")) {
                            SectionTabs(lang.accounting("Warehouse", "仓库"), selection: $warehouseID,
                                        options: active.map(\.id)) { option in
                                active.first { $0.id == option }?.code ?? option
                            }
                            .onChange(of: warehouseID) { saved = false }
                            .onAppear {
                                if warehouseID.isEmpty {
                                    let home = active.first { $0.code == auth.user?.homeWarehouse }
                                    warehouseID = home?.id ?? active.first?.id ?? ""
                                }
                            }
                            if let site = active.first(where: { $0.id == warehouseID }) {
                                Text(site.label(lang)).font(.headline).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    if saved { Text(lang.accounting("Saved", "已保存")).foregroundStyle(Theme.success) }
                    if active.contains(where: { $0.id == warehouseID }) {
                        let path = LedgerEndpoint.payments(warehouseID)
                        AccountingRead(path: path, revision: revision) { (setup: ReceiptAccountSettings) in
                            PaymentAccountForm(warehouseID: warehouseID, data: setup) { success in
                                guard path == LedgerEndpoint.payments(warehouseID) else { return }
                                saved = success
                                revision += 1
                            }.id(path)
                        }
                    } else if !warehouseID.isEmpty || active.isEmpty {
                        InlineErrorText(message: lang.accounting("Select an active warehouse.", "请选择启用的仓库。"))
                    }
                }
            } else {
                Text(lang.accounting("Only administrators can set payment accounts.", "仅管理员可设置收款账户。"))
            }
        }
        .navigationTitle(lang.accounting("Payment accounts", "仓库收款账户"))
    }
}

private struct PaymentAccountForm: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var lang: I18nStore
    let warehouseID: String
    let data: ReceiptAccountSettings
    let reload: (Bool) -> Void
    @StateObject private var writer = LedgerWriter()
    @State private var choices: [String: String] = [:]
    var body: some View {
        if data.configured {
            Text(lang.accounting("This warehouse uses permanent asset mappings for receipts.", "本仓库已启用永久资产映射。"))
            NavigationLink(lang.accounting("View warehouse accounts", "查看仓库资产账户")) {
                WarehouseAccountsScreen(warehouseID: warehouseID)
            }
        } else {
            Section {
                ForEach(data.methods) { method in
                    let choicesForMethod = data.accounts.filter(method.accepts)
                    let selected = choices[method.id] ?? method.accountId ?? ""
                    let invalid = !selected.isEmpty && !choicesForMethod.contains(where: { $0.id == selected })
                    Picker(method.name, selection: Binding(get: { selected }, set: { choices[method.id] = $0 })) {
                        Text(lang.accounting("Off", "停用")).tag("")
                        if invalid { Text(lang.accounting("Account unavailable", "原账户不可用")).tag(selected).disabled(true) }
                        ForEach(choicesForMethod) { account in Text(account.code + " · " + account.name).tag(account.id) }
                    }
                    if invalid {
                        InlineErrorText(message: lang.accounting("Choose an available account or Off.", "请改选可用账户或停用。"))
                    }
                }
                if data.methods.isEmpty { Text(lang.accounting("No active manual payment methods.", "暂无启用的手动收款方式。")) }
            } footer: {
                Text(lang.accounting("New manual receipts use these accounts. Existing balances stay in place. Off hides the method from local staff. Head office can still use it. Manage warehouse access in Cash accounts.",
                                     "新录入的手动收款使用所选账户，已有余额不变。停用仅对本仓库员工隐藏该方式，总部仍可使用。可在资金账户中设置仓库使用权限。"))
            }.disabled(writer.locked)
            let patch = data.patch(choices)
            Button(lang.accounting("Save changes", "保存更改")) {
                guard let patch else { return }
                Task { await writer.send(LedgerEndpoint.payments(warehouseID), method: "PATCH", body: patch, auth: auth) { reload(true) } }
            }.disabled(patch == nil || writer.locked)
            LedgerWriteFeedback(writer: writer) { reload(false) }
        }
    }
}

struct LedgerSplitFields: View {
    @EnvironmentObject private var lang: I18nStore
    let sites: [LedgerSite]
    let gross, fees: Decimal
    @Binding var charges: [String: LedgerSplit.Charges]

    private func amount(_ id: String, _ field: WritableKeyPath<LedgerSplit.Charges, String>) -> Binding<String> {
        Binding(get: { charges[id]?[keyPath: field] ?? "" },
                set: { charges[id, default: .init()][keyPath: field] = $0 })
    }

    var body: some View {
        Section {
            LabeledContent(lang.accounting("Gross", "总额"), value: LedgerCurrency.display(gross))
            LabeledContent(lang.accounting("Fees", "手续费"), value: LedgerCurrency.display(fees))
            ForEach(sites) { site in
                VStack(alignment: .leading, spacing: Theme.Space.sm) {
                    Text(site.label(lang)).font(.headline)
                    AppTextField(label: lang.accounting("Gross", "总额"), text: amount(site.id, \.gross), keyboardType: .numbersAndPunctuation)
                    AppTextField(label: lang.accounting("Fees", "手续费"), text: amount(site.id, \.fees), keyboardType: .decimalPad)
                }
            }
            if LedgerSplit.matching(charges, sites: sites, gross: gross, fees: fees) == nil {
                Text(lang.accounting("Match the statement totals to the cent. Use negative gross for net refunds. Retained fees can be allocated on their own.", "按对账单精确分摊到分。退款超过收款时总额可为负数，也可只分摊保留的手续费。"))
                    .font(.footnote).foregroundStyle(Theme.warning)
            }
        } header: { Text(lang.accounting("Warehouse allocations", "按仓库分摊")) }
    }
}

private struct PayoutAllocationScreen: View {
    @EnvironmentObject private var lang: I18nStore
    @EnvironmentObject private var auth: AuthStore
    let sites: [LedgerSite]
    @State private var revision = 0
    @State private var posted = false

    var body: some View {
        Form {
            if posted { Text(lang.accounting("Settlement allocated.", "已分摊。")).foregroundStyle(Theme.success) }
            if auth.administersLedger {
                AccountingRead(path: LedgerEndpoint.payouts + "/unallocated", revision: revision) { (rows: [UnallocatedPayout]) in
                    PayoutAllocationForm(sites: sites, rows: rows) { success in
                        posted = success
                        revision += 1
                    }.id(revision)
                }
            }
        }.navigationTitle(lang.accounting("Stripe payouts", "Stripe 结算分摊"))
    }
}

private struct PayoutAllocationForm: View {
    @EnvironmentObject private var lang: I18nStore
    @EnvironmentObject private var auth: AuthStore
    let sites: [LedgerSite]
    let rows: [UnallocatedPayout]
    let reload: (Bool) -> Void
    @StateObject private var writer = LedgerWriter()
    @State private var ref = ""
    @State private var charges: [String: LedgerSplit.Charges] = [:]
    @State private var confirming = false

    var body: some View {
        Group {
            if rows.isEmpty { Text(lang.accounting("No pending payouts.", "暂无待分摊结算单。")) }
            else {
                Picker(lang.accounting("Payout", "结算单"), selection: $ref) {
                    Text(lang.t("common.select")).tag("")
                    ForEach(rows) { row in
                        Text([String(row.date.prefix(10)), row.ref, LedgerCurrency.display(row.net)].joined(separator: " · ")).tag(row.ref)
                    }
                }.onChange(of: ref) { charges = [:] }
            }
            if let row = rows.first(where: { $0.ref == ref }) {
                if let missing = row.unmatched?.nilIfBlank {
                    InlineErrorText(message: lang.accounting("Reconcile this Stripe transaction and reload before allocating.", "分摊前请核对以下 Stripe 交易并重新加载。") + " " + missing)
                    Button(lang.accounting("Reload", "重新加载")) { reload(false) }
                } else {
                    LedgerSplitFields(sites: sites, gross: row.gross, fees: row.fees, charges: $charges)
                    let input = row.input(charges, sites: sites)
                    Button(lang.accounting("Post allocation", "确认分摊")) { confirming = true }
                        .disabled(input == nil)
                        .alert(lang.accounting("Confirm statement allocation", "确认对账单分摊"), isPresented: $confirming) {
                            Button(lang.t("common.cancel"), role: .cancel) {}
                            Button(lang.accounting("Post", "入账")) {
                                guard let input else { return }
                                Task { await writer.send(LedgerEndpoint.payout(ref), body: input, auth: auth) { reload(true) } }
                            }
                        } message: {
                            Text(ref + " · " + LedgerCurrency.display(row.net))
                        }
                }
            }
        }.disabled(writer.locked)
        LedgerWriteFeedback(writer: writer) { reload(false) }
    }
}

private struct PayoutReversalScreen: View {
    struct Latest: Decodable { let allocation: ReviewedPayout? }
    @EnvironmentObject private var lang: I18nStore
    @EnvironmentObject private var auth: AuthStore
    @StateObject private var writer = LedgerWriter()
    @State private var reason = ""
    @State private var confirming = false
    @State private var reversed = false

    var body: some View {
        Form {
            if reversed {
                Text(lang.accounting("Reversed. Review the reopened payout before reallocating.", "已冲销，请重新核对并分摊。"))
            } else if auth.administersLedger {
                AccountingRead(path: LedgerEndpoint.payouts + "/latest") { (response: Latest) in
                    if let row = response.allocation {
                        Section(row.payout) {
                            ForEach(row.allocations.indices, id: \.self) { i in
                                let site = row.allocations[i]
                                LabeledContent(site.code, value: LedgerCurrency.display(site.gross) + " · " + lang.accounting("Fees ", "手续费 ") + LedgerCurrency.display(site.fees))
                            }
                            AppTextField(label: lang.accounting("Reversal reason", "冲销原因"), text: $reason)
                            let reversal = row.reversal(reason: reason)
                            Button(lang.accounting("Reverse allocation", "冲销分摊"), role: .destructive) { confirming = true }
                                .disabled(reversal == nil)
                                .alert(lang.accounting("Reopen this payout?", "重新打开结算单？"), isPresented: $confirming) {
                                    Button(lang.t("common.cancel"), role: .cancel) {}
                                    Button(lang.accounting("Reverse", "冲销"), role: .destructive) {
                                        guard let reversal else { return }
                                        Task { await writer.send(LedgerEndpoint.payout(row.payout) + "/reverse", body: reversal, auth: auth) { reversed = true } }
                                    }
                                } message: {
                                    Text(lang.accounting("This removes the warehouse split and preserves the original bank deposit.", "将撤销该仓库分摊，保留银行到账记录。"))
                                }
                        }.disabled(writer.locked)
                    } else {
                        Text(lang.accounting("No allocation to reverse.", "没有可冲销的分摊。"))
                    }
                }
                if let failure = writer.failure {
                    InlineErrorText(message: failure)
                    Text(lang.accounting("Reopen this screen to review the latest allocation.", "请重新打开此页面核对最新的分摊记录。"))
                }
            }
        }.navigationTitle(lang.accounting("Review allocation", "核对分摊"))
    }
}

struct CashAccessSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var lang: I18nStore
    @EnvironmentObject private var auth: AuthStore
    let account: CashAccount
    let updated: () -> Void
    @State private var revision = 0

    var body: some View {
        NavigationStack {
            Form {
                if auth.administersLedger {
                    AccountingRead(path: LedgerEndpoint.cashAccess(account.id), revision: revision) { (rows: [CashSiteAccess]) in
                        CashAccessEditor(account: account, rows: rows) { saved in
                            if saved { updated(); dismiss() } else { revision += 1 }
                        }.id(revision)
                    }
                }
            }
            .navigationTitle(account.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(lang.t("common.cancel")) { dismiss() } } }
        }
    }
}

private struct CashAccessEditor: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var lang: I18nStore
    let account: CashAccount
    let rows: [CashSiteAccess]
    let reload: (Bool) -> Void
    @StateObject private var writer = LedgerWriter()
    @State private var choices: [String: Bool] = [:]

    var body: some View {
        Section(lang.accounting("Warehouse access", "仓库权限")) {
            ForEach(rows) { site in
                let hasBalance = site.optionalDrawer == true && site.enabled && account.balance != 0
                Toggle(isOn: Binding(get: { choices[site.id] ?? site.enabled }, set: { choices[site.id] = $0 })) {
                    VStack(alignment: .leading) {
                        Text("\(site.code) · \(site.name)")
                        if hasBalance {
                            Text(lang.accounting("Clear the balance first.", "请先清零余额。")).font(.caption)
                        } else if !site.editable {
                            Text(site.routedCode ?? lang.accounting("Locked", "已锁定")).font(.caption)
                        }
                    }
                }.disabled(!site.editable || hasBalance)
            }
            let enabled = Set(rows.filter { choices[$0.id] ?? $0.enabled }.map(\.id))
            let patch = CashSiteAccess.patch(rows, enabled: enabled)
            Button(lang.accounting("Save access", "保存权限")) {
                guard let patch else { return }
                Task { await writer.send(LedgerEndpoint.cashAccess(account.id), method: "PATCH", body: patch, auth: auth) { reload(true) } }
            }.disabled(patch == nil)
        }.disabled(writer.locked)
        LedgerWriteFeedback(writer: writer) { reload(false) }
    }
}
