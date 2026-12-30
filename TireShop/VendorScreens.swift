import SwiftUI
import UIKit

private enum VendorLabels {
    static let categories: [(VendorCategory, String)] = [
        ("TRUCKING", "Trucking"),
        ("FREIGHT", "Freight"),
        ("CUSTOMS", "Customs"),
        ("LANDLORD", "Landlord"),
        ("UTILITIES", "Utilities"),
        ("SUPPLIES", "Supplies"),
        ("LABOR", "Labor"),
        ("SERVICES", "Services"),
        ("OTHER", "Other")
    ]

    @MainActor static func category(_ value: VendorCategory?, using i18n: I18nStore) -> String {
        guard let value else { return i18n.plan("Uncategorized", "未分类") }
        let english = categories.first { $0.0 == value }?.1 ?? plain(value)
        let chinese = ["TRUCKING": "卡车运输", "FREIGHT": "货运", "CUSTOMS": "清关", "LANDLORD": "房东",
                       "UTILITIES": "水电", "SUPPLIES": "用品", "LABOR": "人工", "SERVICES": "服务", "OTHER": "其他"]
        return i18n.plan(english, chinese[value] ?? english)
    }

    static func plain(_ value: String) -> String {
        value.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

private struct VendorEditorTarget: Identifiable {
    let vendor: VendorDetail?
    let id: String
}

struct VendorsListNativeView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore

    private struct Scope: Equatable {
        let search, category: String?
        let active: Bool?
    }

    @State private var q = ""
    @State private var category = ""
    @State private var activeFilter = ""
    @State private var editing: VendorEditorTarget?
    @StateObject private var pages = PagedListStore<Vendor, Scope>(pageSize: 50) { query, page, size in
        try await VendorsAPI().list(q: query.search, category: query.category, active: query.active,
                                    page: page, pageSize: size)
    }

    private var scope: Scope {
        Scope(search: q.nilIfBlank, category: category.nilIfBlank, active: Bool(activeFilter))
    }

    var body: some View {
        AdaptiveFilterList(onRefresh: { await pages.reload(scope: scope) }) {
            VStack(alignment: .leading, spacing: Theme.Space.sm) {
                HStack(spacing: Theme.Space.sm) {
                    BrowsingSearchField(prompt: i18n.plan("Name, contact, email, phone", "名称、联系人、邮箱、电话"), query: $q) {
                        Task { await pages.reload(scope: scope) }
                    }
                    if !q.isEmpty || !category.isEmpty || !activeFilter.isEmpty {
                        Button(i18n.plan("Reset", "重置")) { q = ""; category = ""; activeFilter = "" }
                            .frame(minHeight: 44)
                    }
                }
                chips([("", i18n.plan("All", "全部"))] + VendorLabels.categories.map {
                    ($0.0, VendorLabels.category($0.0, using: i18n))
                }, selected: $category)
                chips([("", i18n.plan("Any status", "全部状态")), ("true", i18n.plan("Active", "已启用")),
                       ("false", i18n.plan("Inactive", "已停用"))], selected: $activeFilter)
            }
            .padding(.horizontal, Theme.Space.lg)
            .padding(.bottom, Theme.Space.sm)
            .background(Theme.background)
        } rows: {
            if pages.scope != scope || !pages.loaded || (pages.loading && pages.items.isEmpty) {
                LoadingView(label: i18n.t("common.loading"))
            } else if let error = pages.errorMessage, pages.items.isEmpty {
                RetryView(message: error) { Task { await pages.retry() } }
            } else if pages.items.isEmpty {
                EmptyStateView(text: i18n.plan("No vendors found.", "未找到供应商。"))
            } else {
                ForEach(pages.items) { vendor in
                    NavigationLink(value: AppRoute.vendorDetail(vendor.id)) {
                        VendorListRow(vendor: vendor)
                    }
                }
                PagedListFooter(store: pages)
            }
        }
        .background(Theme.background)
        .toolbar {
            if auth.has("vendors.manage") {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        editing = VendorEditorTarget(vendor: nil, id: UUID().uuidString)
                    } label: {
                        Label(i18n.t("vendors.new"), systemImage: "plus")
                    }
                }
            }
        }
        .sheet(item: $editing) { target in
            VendorEditorView(vendor: target.vendor) {
                editing = nil
                Task { await pages.reload(scope: scope) }
            }
        }
        .task(id: scope) { [scope] in
            guard pages.scope != scope || !pages.loaded else { return }
            await pages.reload(scope: scope, debounce: pages.scope?.search != scope.search && scope.search != nil)
        }
    }

    private func chips(_ options: [(String, String)], selected: Binding<String>) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Theme.Space.sm) {
                    ForEach(options, id: \.0) { value, label in
                        CompactFilterChip(title: label, selected: selected.wrappedValue == value) {
                            selected.wrappedValue = value
                        }.id(value)
                    }
                }
            }
            .onChange(of: selected.wrappedValue, initial: true) { _, value in
                proxy.scrollTo(value, anchor: .center)
            }
        }
    }
}

private struct VendorListRow: View {
    @EnvironmentObject private var i18n: I18nStore
    let vendor: Vendor

    private var contactLine: String {
        let values = [
            vendor.contactName,
            vendor.phone.map(AppFormat.phone),
            vendor.email
        ].compactMap { $0?.nilIfBlank }
        return values.joined(separator: " - ")
    }

    private var countsLine: String? {
        guard let counts = vendor.counts else { return nil }
        return i18n.plan("Costs \(counts.costs) · Expenses \(counts.expenses) · Refunds \(counts.refunds)",
                         "成本 \(counts.costs) · 费用 \(counts.expenses) · 退款 \(counts.refunds)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            AdaptiveStack(alignment: .firstTextBaseline) {
                Text(vendor.name)
                    .font(.body)
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                VendorStatusBadge(active: vendor.active)
            }

            Text(VendorLabels.category(vendor.category, using: i18n))
                .font(.subheadline)
                .foregroundStyle(Theme.muted)

            if !contactLine.isEmpty {
                Text(contactLine)
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
            }

            if let countsLine {
                Text(countsLine)
                    .font(.caption2)
                    .foregroundStyle(Theme.muted)
            }
        }
        .padding(.vertical, Theme.Space.xs)
    }
}

private struct VendorStatusBadge: View {
    @EnvironmentObject private var i18n: I18nStore
    let active: Bool

    var body: some View {
        Text(active ? i18n.plan("Active", "已启用") : i18n.plan("Inactive", "已停用"))
            .font(.caption2)
            .fontWeight(.bold)
            .padding(.horizontal, Theme.Space.sm)
            .padding(.vertical, 4)
            .foregroundStyle(active ? Theme.success : Theme.muted)
            .background((active ? Theme.success : Theme.muted).opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
    }
}

struct VendorDetailNativeView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore

    let id: String

    @State private var vendor: VendorDetail?
    @State private var loading = false
    @State private var actionLoading = false
    @State private var errorMessage: String?
    @State private var actionError: String?
    @State private var editing: VendorEditorTarget?
    @State private var showingRefund = false
    @State private var confirmDeactivate = false
    @State private var reverseTarget: VendorRefundRecord?

    // Activity lists come from the paginated endpoints added in backend PR
    // #407 (`GET /api/vendors/:id/{costs,expenses,refunds}`); each keeps its
    // own page and load state so paging or failing one list never disturbs
    // the others.
    @State private var costs: Paged<VendorRecentCost>?
    @State private var costsPage = 1
    @State private var costsLoading = false
    @State private var costsError: String?
    @State private var costsRequestID = 0
    @State private var expenses: Paged<VendorRecentExpense>?
    @State private var expensesPage = 1
    @State private var expensesLoading = false
    @State private var expensesError: String?
    @State private var expensesRequestID = 0
    @State private var refunds: Paged<VendorRefundRecord>?
    @State private var refundsPage = 1
    @State private var refundsLoading = false
    @State private var refundsError: String?
    @State private var refundsRequestID = 0

    private let listPageSize = 25

    private var canManage: Bool {
        auth.has("vendors.manage")
    }

    private var canPay: Bool {
        auth.has("payables.pay")
    }

    var body: some View {
        Group {
            if loading && vendor == nil {
                LoadingView(label: "Loading...")
            } else if let errorMessage, vendor == nil {
                RetryView(message: errorMessage) { Task { await load() } }
            } else if let vendor {
                detail(vendor)
            } else {
                LoadingView(label: "Loading...")
            }
        }
        .background(Theme.background)
        .navigationTitle(vendor?.name ?? "Vendor")
        .toolbar {
            if canManage, let vendor {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        editing = VendorEditorTarget(vendor: vendor, id: vendor.id)
                    } label: {
                        Label(i18n.t("vendors.edit"), systemImage: "pencil")
                    }
                }
            }
        }
        .sheet(item: $editing) { target in
            VendorEditorView(vendor: target.vendor) {
                editing = nil
                Task { await load() }
            }
        }
        .sheet(isPresented: $showingRefund) {
            VendorRefundEditorView(vendorId: id) {
                showingRefund = false
                Task { await load() }
            }
        }
        .alert("Deactivate vendor?", isPresented: $confirmDeactivate) {
            Button("Cancel", role: .cancel) {}
            Button("Deactivate", role: .destructive) {
                Task { await deactivate() }
            }
        } message: {
            Text("This keeps the vendor history and hides it from active use.")
        }
        .alert("Reverse refund?", isPresented: Binding(
            get: { reverseTarget != nil },
            set: { if !$0 { reverseTarget = nil } }
        )) {
            Button("Cancel", role: .cancel) { reverseTarget = nil }
            Button("Reverse", role: .destructive) {
                Task { await reverseRefund() }
            }
        } message: {
            Text("This will reverse the selected vendor refund.")
        }
        .task {
            if vendor == nil { await load() }
        }
    }

    private func detail(_ vendor: VendorDetail) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.lg) {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    AdaptiveStack {
                        Text(vendor.name)
                            .font(.title3)
                            .fontWeight(.bold)
                            .foregroundStyle(Theme.text)
                        VendorStatusBadge(active: vendor.active)
                    }
                    Text(VendorLabels.category(vendor.category, using: i18n))
                        .font(.subheadline)
                        .foregroundStyle(Theme.muted)
                }

                // A failed post-edit/deactivate/refund reload must not leave
                // stale headline totals on screen with no warning (same banner
                // as the supplier profile).
                if let errorMessage {
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundStyle(Theme.danger)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Theme.Space.md)
                        .background(Theme.danger.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
                }

                StatGrid(stats: [
                    ("Open A/P", AppFormat.money(vendor.summary.openAP)),
                    ("Paid out", AppFormat.money(vendor.summary.paidOut)),
                    ("Refunds", AppFormat.money(vendor.summary.refunds)),
                    ("Net spend", AppFormat.money(vendor.summary.netSpend))
                ])

                if canPay || (canManage && vendor.active) {
                    VStack(spacing: Theme.Space.sm) {
                        if canPay {
                            PrimaryButton(title: "Record refund", loading: actionLoading, disabled: actionLoading) {
                                showingRefund = true
                            }
                        }

                        if canManage && vendor.active {
                            SecondaryButton(title: "Deactivate vendor", disabled: actionLoading) {
                                confirmDeactivate = true
                            }
                        }
                    }
                }

                if let actionError {
                    Text(actionError)
                        .font(.subheadline)
                        .foregroundStyle(.red)
                }

                ProfileInfoSection(title: "Vendor info", rows: [
                    ("Contact", vendor.contactName ?? "-"),
                    ("Phone", AppFormat.phone(vendor.phone).nilIfBlank ?? "-"),
                    ("Email", vendor.email ?? "-"),
                    ("Address", vendor.address ?? "-"),
                    ("Notes", vendor.notes ?? "-")
                ])

                VendorBankAccountsSection(vendorId: vendor.id)

                SectionHeader("Recent costs")
                if let costsError, costs == nil {
                    RetryView(message: costsError) { Task { await loadCosts() } }
                } else if let costs, !costs.items.isEmpty {
                    VendorCostList(costs: costs.items, showReference: vendor.supplier != nil)
                    if costs.total > 0 {
                        PagedFooter(
                            page: costs.page,
                            totalPages: totalPages(costs),
                            total: costs.total,
                            label: "costs",
                            singularLabel: "cost",
                            loading: costsLoading
                        ) {
                            // Navigate from the last successful page, never
                            // the local page state: a failed request must not
                            // advance past the page being viewed.
                            Task { await loadCosts(page: max(1, costs.page - 1)) }
                        } onNext: {
                            Task { await loadCosts(page: min(totalPages(costs), costs.page + 1)) }
                        }
                    }
                    if let costsError {
                        InlineErrorText(message: costsError)
                    }
                } else if costsLoading {
                    LoadingView(label: "Loading...")
                } else {
                    ProfileEmptyRow(text: "No recent costs.")
                    // A failed request after a previously-empty response must
                    // not masquerade as "no costs".
                    if let costsError {
                        InlineErrorText(message: costsError)
                    }
                }

                SectionHeader("Recent expenses")
                if let expensesError, expenses == nil {
                    RetryView(message: expensesError) { Task { await loadExpenses() } }
                } else if let expenses, !expenses.items.isEmpty {
                    VendorExpenseList(expenses: expenses.items)
                    if expenses.total > 0 {
                        PagedFooter(
                            page: expenses.page,
                            totalPages: totalPages(expenses),
                            total: expenses.total,
                            label: "expenses",
                            singularLabel: "expense",
                            loading: expensesLoading
                        ) {
                            Task { await loadExpenses(page: max(1, expenses.page - 1)) }
                        } onNext: {
                            Task { await loadExpenses(page: min(totalPages(expenses), expenses.page + 1)) }
                        }
                    }
                    if let expensesError {
                        InlineErrorText(message: expensesError)
                    }
                } else if expensesLoading {
                    LoadingView(label: "Loading...")
                } else {
                    ProfileEmptyRow(text: "No recent expenses.")
                    // A failed request after a previously-empty response must
                    // not masquerade as "no expenses".
                    if let expensesError {
                        InlineErrorText(message: expensesError)
                    }
                }

                SectionHeader("Refund history")
                if let refundsError, refunds == nil {
                    RetryView(message: refundsError) { Task { await loadRefunds() } }
                } else if let refunds, !refunds.items.isEmpty {
                    VendorRefundList(refunds: refunds.items, canReverse: canPay) { refund in
                        reverseTarget = refund
                    }
                    if refunds.total > 0 {
                        PagedFooter(
                            page: refunds.page,
                            totalPages: totalPages(refunds),
                            total: refunds.total,
                            label: "refunds",
                            singularLabel: "refund",
                            loading: refundsLoading
                        ) {
                            Task { await loadRefunds(page: max(1, refunds.page - 1)) }
                        } onNext: {
                            Task { await loadRefunds(page: min(totalPages(refunds), refunds.page + 1)) }
                        }
                    }
                    if let refundsError {
                        InlineErrorText(message: refundsError)
                    }
                } else if refundsLoading {
                    LoadingView(label: "Loading...")
                } else {
                    ProfileEmptyRow(text: "No refunds yet.")
                    // A failed request after a previously-empty response must
                    // not masquerade as "no refunds".
                    if let refundsError {
                        InlineErrorText(message: refundsError)
                    }
                }
            }
            .padding(Theme.Space.lg)
        }
        .refreshable {
            await load()
        }
    }

    @MainActor
    private func load() async {
        loading = true
        errorMessage = nil
        actionError = nil
        do {
            vendor = try await VendorsAPI().get(id: id)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load vendor."
        }
        loading = false
        await loadLists()
    }

    @MainActor
    private func loadLists() async {
        // Each list loads independently: a failure on one must not blank the
        // other two (the old all-or-nothing `async let` tuple discarded every
        // list's results when any single request failed).
        async let costsTask = loadCosts()
        async let expensesTask = loadExpenses()
        async let refundsTask = loadRefunds()
        _ = await costsTask
        _ = await expensesTask
        _ = await refundsTask
    }

    @MainActor
    private func loadCosts() async {
        await loadCosts(page: costsPage)
    }

    @MainActor
    private func loadCosts(page requested: Int) async {
        let request = costsRequestID + 1
        costsRequestID = request
        costsLoading = true
        costsError = nil
        do {
            let result = try await VendorsAPI().costs(id: id, page: requested, pageSize: listPageSize)
            guard request == costsRequestID else { return }
            costs = result
            costsPage = requested
            costsLoading = false
        } catch {
            guard request == costsRequestID else { return }
            costsError = (error as? LocalizedError)?.errorDescription ?? "Could not load costs."
            costsLoading = false
        }
    }

    @MainActor
    private func loadExpenses() async {
        await loadExpenses(page: expensesPage)
    }

    @MainActor
    private func loadExpenses(page requested: Int) async {
        let request = expensesRequestID + 1
        expensesRequestID = request
        expensesLoading = true
        expensesError = nil
        do {
            let result = try await VendorsAPI().expenses(id: id, page: requested, pageSize: listPageSize)
            guard request == expensesRequestID else { return }
            expenses = result
            expensesPage = requested
            expensesLoading = false
        } catch {
            guard request == expensesRequestID else { return }
            expensesError = (error as? LocalizedError)?.errorDescription ?? "Could not load expenses."
            expensesLoading = false
        }
    }

    @MainActor
    private func loadRefunds() async {
        await loadRefunds(page: refundsPage)
    }

    @MainActor
    private func loadRefunds(page requested: Int) async {
        let request = refundsRequestID + 1
        refundsRequestID = request
        refundsLoading = true
        refundsError = nil
        do {
            let result = try await VendorsAPI().refunds(id: id, page: requested, pageSize: listPageSize)
            guard request == refundsRequestID else { return }
            refunds = result
            refundsPage = requested
            refundsLoading = false
        } catch {
            guard request == refundsRequestID else { return }
            refundsError = (error as? LocalizedError)?.errorDescription ?? "Could not load refunds."
            refundsLoading = false
        }
    }

    private func totalPages<T>(_ data: Paged<T>) -> Int {
        guard data.pageSize > 0 else { return 1 }
        return max(1, (data.total + data.pageSize - 1) / data.pageSize)
    }

    @MainActor
    private func deactivate() async {
        guard let vendor else { return }
        actionLoading = true
        actionError = nil
        do {
            _ = try await VendorsAPI().update(
                id: vendor.id,
                body: VendorSaveInput(
                    name: vendor.name,
                    category: vendor.category,
                    contactName: vendor.contactName,
                    phone: vendor.phone,
                    email: vendor.email,
                    address: vendor.address,
                    notes: vendor.notes,
                    active: false,
                    encodeNulls: true
                )
            )
            await load()
        } catch {
            actionError = (error as? LocalizedError)?.errorDescription ?? "Could not deactivate vendor."
        }
        actionLoading = false
    }

    @MainActor
    private func reverseRefund() async {
        guard let target = reverseTarget else { return }
        actionLoading = true
        actionError = nil
        do {
            _ = try await VendorsAPI().reverseRefund(id: target.id)
            reverseTarget = nil
            await load()
        } catch {
            actionError = (error as? LocalizedError)?.errorDescription ?? "Could not reverse refund."
        }
        actionLoading = false
    }
}

private struct VendorCostList: View {
    let costs: [VendorRecentCost]
    let showReference: Bool

    var body: some View {
        VStack(spacing: 0) {
            ForEach(costs) { cost in
                VendorCostRow(cost: cost, showReference: showReference)
                Divider()
            }
        }
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
    }
}

private struct VendorCostRow: View {
    @EnvironmentObject private var i18n: I18nStore

    let cost: VendorRecentCost
    let showReference: Bool

    var body: some View {
        Group {
            if let container = cost.container {
                NavigationLink(value: AppRoute.containerDetail(container.id)) {
                    content(containerLabel: container.ref ?? String(container.id.prefix(8)))
                }
            } else {
                content(containerLabel: "-")
            }
        }
        .padding(.horizontal, Theme.Space.md)
        .padding(.vertical, Theme.Space.sm)
    }

    private func content(containerLabel: String) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            AdaptiveStack(alignment: .firstTextBaseline) {
                Text(containerLabel)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(AppFormat.money(cost.amount))
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.text)
            }

            AdaptiveStack {
                Text("\(VendorLabels.plain(cost.category)) - \(VendorLabels.plain(cost.status))")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("Paid \(AppFormat.money(cost.amountPaid))")
            }
            .font(.caption)
            .foregroundStyle(Theme.muted)

            if showReference {
                LabeledContent(i18n.t("vendors.reference"), value: cost.reference?.nilIfBlank ?? cost.container?.reference?.nilIfBlank ?? "—")
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
            }

            AdaptiveStack {
                Text(cost.description ?? "No description")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(AppFormat.shortDate(cost.createdAt))
            }
            .font(.caption)
            .foregroundStyle(Theme.muted)
        }
    }
}

private struct VendorExpenseList: View {
    let expenses: [VendorRecentExpense]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(expenses) { expense in
                RowLine(
                    title: expense.expenseCode,
                    subtitle: [expense.reference, AppFormat.shortDate(expense.date)].compactMap { $0?.nilIfBlank }.joined(separator: " - "),
                    trailing: AppFormat.money(expense.amount)
                )
                .opacity(expense.reversedAt == nil ? 1 : 0.45)
                .strikethrough(expense.reversedAt != nil)
                .padding(.horizontal, Theme.Space.md)
                Divider()
            }
        }
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
    }
}

private struct VendorRefundList: View {
    let refunds: [VendorRefundRecord]
    let canReverse: Bool
    let onReverse: (VendorRefundRecord) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(refunds) { refund in
                AdaptiveStack(alignment: .center, spacing: Theme.Space.md) {
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        Text(refund.ref)
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .foregroundStyle(Theme.text)

                        Text([
                            AppFormat.shortDate(refund.date),
                            "Deposit \(refund.depositToCode)",
                            "Credit \(refund.creditCode)"
                        ].joined(separator: " - "))
                        .font(.caption)
                        .foregroundStyle(Theme.muted)

                        if let reference = refund.reference, !reference.isEmpty {
                            Text(reference)
                                .font(.caption)
                                .foregroundStyle(Theme.muted)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: .trailing, spacing: Theme.Space.xs) {
                        Text(AppFormat.money(refund.amount))
                            .font(.subheadline)
                            .fontWeight(.semibold)
                        if refund.reversedAt != nil {
                            Text("Reversed")
                                .font(.caption2)
                                .foregroundStyle(Theme.muted)
                        } else if canReverse {
                            Button("Reverse") {
                                onReverse(refund)
                            }
                            .font(.caption)
                            .buttonStyle(.bordered)
                        }
                    }
                }
                .opacity(refund.reversedAt == nil ? 1 : 0.45)
                .strikethrough(refund.reversedAt != nil)
                .padding(.horizontal, Theme.Space.md)
                .padding(.vertical, Theme.Space.sm)
                Divider()
            }
        }
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
    }
}

struct VendorEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @State private var accounts: [NewVendorBankDraft] = []
    private var canAddBank: Bool {
        !isEditing && auth.has("paymentapps.bank.manage") && auth.user?.isDemo != true
    }
    private var canSave: Bool {
        guard !saving, auth.has("vendors.manage"), name.nilIfBlank != nil else { return false }
        return accounts.isEmpty || (canAddBank && NewVendorBankDraft.validated(accounts) != nil)
    }

    let vendor: VendorDetail?
    let onSaved: () -> Void

    @State private var name: String
    @State private var category: VendorCategory
    @State private var contactName: String
    @State private var phone: String
    @State private var email: String
    @State private var address: String
    @State private var notes: String
    @State private var active: Bool
    @State private var saving = false
    @State private var errorMessage: String?

    private var isEditing: Bool {
        vendor != nil
    }

    init(vendor: VendorDetail?, onSaved: @escaping () -> Void) {
        self.vendor = vendor
        self.onSaved = onSaved
        _name = State(initialValue: vendor?.name ?? "")
        _category = State(initialValue: vendor?.category ?? "")
        _contactName = State(initialValue: vendor?.contactName ?? "")
        _phone = State(initialValue: vendor?.phone ?? "")
        _email = State(initialValue: vendor?.email ?? "")
        _address = State(initialValue: vendor?.address ?? "")
        _notes = State(initialValue: vendor?.notes ?? "")
        _active = State(initialValue: vendor?.active ?? true)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Vendor") {
                    AppTextField(label: "Name", text: $name, placeholder: "Vendor name")

                    Picker("Category", selection: $category) {
                        Text("Uncategorized").tag("")
                        ForEach(VendorLabels.categories, id: \.0) { option in
                            Text(VendorLabels.category(option.0, using: i18n)).tag(option.0)
                        }
                    }

                    AppTextField(label: "Contact", text: $contactName, textContentType: .name)
                    AppTextField(label: "Phone", text: $phone, keyboardType: .phonePad, textContentType: .telephoneNumber)
                    AppTextField(label: "Email", text: $email, keyboardType: .emailAddress, textContentType: .emailAddress)
                    AppTextField(label: "Address", text: $address, textContentType: .fullStreetAddress)
                    Toggle("Active", isOn: $active)
                }

                if canAddBank { NewVendorBanksSection(accounts: $accounts, vendor: name) }

                Section("Notes") {
                    TextEditor(text: $notes)
                        .frame(minHeight: 80)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundStyle(.red)
                    }
                }
            }
            .disabled(saving)
            .interactiveDismissDisabled(saving)
            .onChange(of: AppSessionIdentity(auth)) { dismiss() }
            .onChange(of: canAddBank) { if !canAddBank { accounts = [] } }
            .navigationTitle(isEditing ? "Edit Vendor" : "New Vendor")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await save() }
                    } label: {
                        if saving {
                            ProgressView()
                        } else {
                            Text("Save")
                        }
                    }
                    .disabled(!canSave)
                }
            }
        }
    }

    @MainActor
    private func save() async {
        guard canSave, let cleanName = name.nilIfBlank else { return }
        let session = AppSessionIdentity(auth)
        saving = true
        errorMessage = nil

        let input = VendorSaveInput(
            name: cleanName,
            category: category.nilIfBlank,
            contactName: contactName.nilIfBlank,
            phone: phone.nilIfBlank,
            email: email.nilIfBlank,
            address: address.nilIfBlank,
            notes: notes.nilIfBlank,
            active: active,
            bankAccounts: canAddBank ? NewVendorBankDraft.validated(accounts) : nil,
            encodeNulls: isEditing
        )

        do {
            if let vendor {
                _ = try await VendorsAPI().update(id: vendor.id, body: input)
            } else {
                _ = try await VendorsAPI().create(input, server: session.server)
            }
            guard session.isCurrent(auth) else { return }
            onSaved()
            dismiss()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not save vendor."
        }

        saving = false
    }
}

struct VendorRefundEditorView: View {
    @Environment(\.dismiss) private var dismiss

    let vendorId: String
    let onSaved: () -> Void

    @State private var cashAccounts: [CashAccount] = []
    @State private var expenseAccounts: [ExpenseAccount] = []
    @State private var amount = ""
    @State private var depositToCode = ""
    @State private var creditCode = ""
    @State private var date = Date()
    @State private var reference = ""
    @State private var note = ""
    @State private var loadingAccounts = false
    @State private var saving = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Refund") {
                    Text("Record money received back from a vendor and offset it against an expense account.")
                        .font(.caption)
                        .foregroundStyle(Theme.muted)

                    AppTextField(label: "Amount", text: $amount, keyboardType: .decimalPad)

                    FormOptionPicker(title: "Deposit to", selection: $depositToCode,
                                     options: cashAccounts, id: \.code) {
                        "\($0.code) - \($0.name)"
                    }

                    FormOptionPicker(title: "Offset account", selection: $creditCode,
                                     options: expenseAccounts, id: \.code, placeholder: "Select account") {
                        "\($0.code) - \($0.name)"
                    }

                    AdaptiveDatePicker("Refund date", selection: $date, displayedComponents: .date)
                }

                Section("Reference") {
                    AppTextField(label: "Reference", text: $reference)
                    AppTextField(label: "Note", text: $note)
                }

                if loadingAccounts {
                    Section {
                        HStack {
                            ProgressView()
                            Text("Loading accounts...")
                                .foregroundStyle(Theme.muted)
                        }
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Record Refund")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await save() }
                    } label: {
                        if saving {
                            ProgressView()
                        } else {
                            Text("Save")
                        }
                    }
                    .disabled(saving || loadingAccounts)
                }
            }
            .task {
                if cashAccounts.isEmpty && expenseAccounts.isEmpty {
                    await loadAccounts()
                }
            }
        }
    }

    @MainActor
    private func loadAccounts() async {
        loadingAccounts = true
        errorMessage = nil
        do {
            async let cashTask = CashAccountsAPI().list()
            async let expenseTask = AccountingAPI().expenseAccounts()
            let (cash, expenses) = try await (cashTask, expenseTask)
            cashAccounts = cash
            expenseAccounts = expenses
            depositToCode = cash.first?.code ?? ""
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load accounts."
        }
        loadingAccounts = false
    }

    @MainActor
    private func save() async {
        saving = true
        errorMessage = nil

        do {
            guard let parsedAmount = Double(amount), parsedAmount > 0 else {
                throw APIError(status: 0, message: "Amount must be positive.")
            }
            guard depositToCode.nilIfBlank != nil, creditCode.nilIfBlank != nil else {
                throw APIError(status: 0, message: "Deposit and offset accounts are required.")
            }

            _ = try await VendorsAPI().recordRefund(
                id: vendorId,
                body: VendorRefundInput(
                    amount: parsedAmount,
                    depositToCode: depositToCode,
                    creditCode: creditCode,
                    date: ShopClock.dayString(from: date),
                    reference: reference.nilIfBlank,
                    note: note.nilIfBlank
                )
            )
            onSaved()
            dismiss()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not record refund."
        }

        saving = false
    }
}

struct NewVendorBankDraft: Identifiable {
    let id = UUID()
    var label = ""
    var beneficiary: String
    var bankName = ""
    var number = ""
    var country = "US"
    var currency = "USD"
    var routing = ""
    var swift = ""
    var email = ""
    var isDefault = false

    var countryCode: String { country.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
    var denomination: String { currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
    var fingerprint: String { number.filter { !$0.isWhitespace && $0 != "-" } }

    enum Issue { case required, number, duplicate, routing, swiftCode, email, length }
    func issue(in accounts: [Self]) -> Issue? {
        guard beneficiary.nilIfBlank != nil, bankName.nilIfBlank != nil,
              Locale.Region.isoRegions.contains(where: { $0.identifier == countryCode }),
              denomination.range(of: "^[A-Z]{3}$", options: .regularExpression) != nil else { return .required }
        guard label.utf16.count <= 80, beneficiary.utf16.count <= 120, bankName.utf16.count <= 120,
              number.utf16.count <= 64 else { return .length }
        guard number.filter({ $0.isASCII && $0.isNumber }).count >= 4 else { return .number }
        guard !accounts.contains(where: { $0.id != id && $0.fingerprint == fingerprint }) else { return .duplicate }
        if countryCode == "US" {
            guard routing.filter({ !$0.isWhitespace }).range(of: "^[0-9]{9}$", options: .regularExpression) != nil else { return .routing }
        } else {
            guard swift.filter({ !$0.isWhitespace }).uppercased()
                .range(of: "^[A-Z0-9]{8}([A-Z0-9]{3})?$", options: .regularExpression) != nil else { return .swiftCode }
        }
        if let email = email.nilIfBlank, email.range(of: #"^[^\s@]+@[^\s@]+\.[^\s@]+$"#, options: .regularExpression) == nil {
            return .email
        }
        return nil
    }

    static func validated(_ accounts: [Self]) -> [VendorBankAccountCreateInput]? {
        guard (1...10).contains(accounts.count), accounts.allSatisfy({ $0.issue(in: accounts) == nil }) else { return nil }
        let defaults = accounts.filter(\.isDefault).map(\.denomination)
        guard Set(defaults).count == defaults.count else { return nil }
        return accounts.map { row in
            VendorBankAccountCreateInput(
                label: row.label.nilIfBlank, beneficiaryName: row.beneficiary.nilIfBlank ?? "",
                bankName: row.bankName.nilIfBlank ?? "", accountNumber: row.number.nilIfBlank ?? "",
                bankCountry: row.countryCode, currency: row.denomination,
                routingNumber: row.countryCode == "US" ? row.routing.filter { !$0.isWhitespace } : nil,
                swift: row.countryCode == "US" ? nil : row.swift.filter { !$0.isWhitespace }.uppercased(),
                bankAddress: nil, intermediaryBankName: nil, intermediarySwift: nil,
                intermediaryAccount: nil, financeContactName: nil, financeContactEmail: row.email.nilIfBlank,
                isDefault: row.isDefault, note: nil)
        }
    }

    static func normalizeDefaults(_ rows: inout [Self], preferred: UUID? = nil) {
        var defaults: [String: UUID] = [:]
        for item in rows where defaults[item.denomination] == nil || item.isDefault {
            defaults[item.denomination] = item.id
        }
        if let preferred, let row = rows.first(where: { $0.id == preferred }) {
            defaults[row.denomination] = preferred
        }
        for index in rows.indices {
            let selected = defaults[rows[index].denomination] == rows[index].id
            rows[index].isDefault = selected
        }
    }
}

private struct NewVendorBanksSection: View {
    @EnvironmentObject private var i18n: I18nStore
    @Binding var accounts: [NewVendorBankDraft]
    let vendor: String

    var body: some View {
        ForEach($accounts) { $row in
            Section {
                TextField(i18n.plan("Label (optional)", "标签（选填）"), text: $row.label)
                TextField(i18n.plan("Beneficiary", "收款人"), text: $row.beneficiary)
                TextField(i18n.plan("Bank name", "开户行"), text: $row.bankName)
                TextField(i18n.plan("Account number", "银行账号"), text: $row.number)
                    .privacySensitive().autocorrectionDisabled().textInputAutocapitalization(.characters)
                TextField(i18n.plan("Country code (US, CN…)", "国家代码（US、CN 等）"), text: $row.country)
                    .autocorrectionDisabled().textInputAutocapitalization(.characters)
                TextField(i18n.plan("Currency (USD, CNY…)", "币种（USD、CNY 等）"), text: $row.currency)
                    .autocorrectionDisabled().textInputAutocapitalization(.characters)
                    .onChange(of: row.denomination) { NewVendorBankDraft.normalizeDefaults(&accounts) }
                if row.countryCode == "US" {
                    TextField(i18n.plan("Routing number", "银行路由号"), text: $row.routing).keyboardType(.numberPad)
                } else {
                    TextField("SWIFT", text: $row.swift).autocorrectionDisabled().textInputAutocapitalization(.characters)
                }
                TextField(i18n.plan("Finance email (optional)", "财务邮箱（选填）"), text: $row.email)
                    .autocorrectionDisabled().textInputAutocapitalization(.never).keyboardType(.emailAddress)
                Button {
                    let preferred = row.id
                    NewVendorBankDraft.normalizeDefaults(&accounts, preferred: preferred)
                } label: {
                    Label(i18n.plan("Default for \(row.denomination)", "\(row.denomination) 默认账户"),
                          systemImage: row.isDefault ? "checkmark.circle.fill" : "circle")
                }.disabled(row.isDefault)
                Button(i18n.plan("Remove account", "移除账户"), role: .destructive) {
                    let id = row.id
                    accounts.removeAll { $0.id == id }
                    NewVendorBankDraft.normalizeDefaults(&accounts)
                }
            } header: {
                Text(i18n.plan("Bank account", "银行账户"))
            } footer: {
                if let issue = row.issue(in: accounts) {
                    Text(message(issue)).foregroundStyle(issue == .required ? Theme.muted : Theme.danger)
                }
            }
        }
        Section {
            Button {
                accounts.append(NewVendorBankDraft(beneficiary: vendor))
                NewVendorBankDraft.normalizeDefaults(&accounts)
            } label: {
                Label(i18n.plan("Add bank account", "添加银行账户"), systemImage: "plus.circle")
            }.disabled(accounts.count >= 10)
        } footer: {
            Text(i18n.plan("Save up to ten accounts with this vendor.", "可与供应商资料一起保存最多十个银行账户。"))
        }
    }

    private func message(_ issue: NewVendorBankDraft.Issue) -> String {
        switch issue {
        case .required: return i18n.plan("Enter a beneficiary, bank name, two-letter country and three-letter currency.",
                                         "请填写收款人、银行名称、两位国家代码及三位币种代码。")
        case .number: return i18n.plan("Enter an account number with at least four digits.", "账号需包含至少四位数字。")
        case .duplicate: return i18n.plan("This account number is already listed.", "该账号已添加。")
        case .routing: return i18n.plan("Enter a nine-digit routing number.", "请输入九位银行路由号。")
        case .swiftCode: return i18n.plan("Enter an 8- or 11-character SWIFT code.", "请输入 8 或 11 位 SWIFT 代码。")
        case .email: return i18n.plan("Check the finance email address.", "请核对财务邮箱地址。")
        case .length: return i18n.plan("Check field lengths.", "请检查输入长度。")
        }
    }
}
