import SwiftUI
import UIKit

/// Supplier profile page — parity with the web `/suppliers/[id]` page added
/// in backend PR #407. Shows the six summary figures from
/// `GET /api/suppliers/:id` plus four paginated activity tabs
/// (containers / bills / payments / warranty claims).
struct SupplierDetailNativeView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore

    let id: String

    @State private var supplier: SupplierDetail?
    @State private var loading = false
    @State private var errorMessage: String?
    @State private var editing: SupplierEditTarget?
    @State private var tab: SupplierDetailTab = .containers
    @State private var paymentTarget: String?
    @State private var paymentsFilter = AccountingRecordFilter(kind: .supplier)
    // Bumped after a pull-to-refresh or a payment-document change so the
    // active tab reloads its list (tabs are recreated on switch, so they
    // otherwise only load once).
    @State private var reloadToken = 0

    private var canManage: Bool {
        auth.has("purchasing.manage")
    }

    private var canViewPayments: Bool {
        auth.has("payables.view")
    }

    private var canViewReturns: Bool {
        auth.has("returns.view")
    }

    private var visibleTabs: [SupplierDetailTab] {
        var tabs: [SupplierDetailTab] = [.containers, .costs]
        if canViewPayments { tabs.append(.payments) }
        if canViewReturns { tabs.append(.returns) }
        return tabs
    }

    var body: some View {
        Group {
            if loading && supplier == nil {
                LoadingView(label: "Loading...")
            } else if let errorMessage, supplier == nil {
                RetryView(message: errorMessage) { Task { await load() } }
            } else if let supplier {
                detail(supplier)
            } else {
                LoadingView(label: "Loading...")
            }
        }
        .background(Theme.background)
        .navigationTitle(supplier?.name ?? "Supplier")
        .toolbar {
            if canManage, let supplier {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        editing = SupplierEditTarget(supplier: supplier.asSupplier, id: supplier.id)
                    } label: {
                        Label(i18n.t("suppliers.edit"), systemImage: "pencil")
                    }
                }
            }
        }
        .sheet(item: $editing) { target in
            SupplierEditorView(supplier: target.supplier) {
                editing = nil
                Task { await load() }
            }
        }
        .sheet(item: Binding(
            get: { paymentTarget.map { PaymentSheetTarget(id: $0) } },
            set: { paymentTarget = $0?.id }
        )) { target in
            SupplierPaymentDetailSheet(id: target.id, canReverse: auth.canActOrRequest("payables.pay")) {
                reloadToken += 1
                // A reversal changes amountPaid, so the summary figures
                // (owed/paid to supplier) must refresh too, not just the tab.
                Task { await load() }
            }
        }
        .task {
            if supplier == nil { await load() }
        }
    }

    private func detail(_ supplier: SupplierDetail) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.lg) {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text(supplier.name)
                        .font(.title3)
                        .fontWeight(.bold)
                        .foregroundStyle(Theme.text)
                    Text(subline(supplier))
                        .font(.subheadline)
                        .foregroundStyle(Theme.muted)
                }

                // A failed pull-to-refresh, post-edit reload, or post-reversal
                // summary reload must not leave stale figures on screen with
                // no warning (the web profile renders the same banner).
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
                    ("Owed to supplier", AppFormat.money(supplier.summary.supplierOpenAP)),
                    ("Other container costs", AppFormat.money(supplier.summary.otherOpenAP)),
                    ("Paid to supplier", AppFormat.money(supplier.summary.supplierPaid)),
                    ("Landed value received", AppFormat.money(supplier.summary.landedValue)),
                    ("Containers", "\(supplier.summary.receivedContainerCount) / \(supplier.summary.containerCount)"),
                    ("Tires received", "\(supplier.summary.tiresReceived)")
                ])

                NavigationLink(value: AppRoute.supplierPurchaseOrders(id)) {
                    RowLine(
                        title: i18n.t("purchasing.po.allForSupplier"),
                        trailing: supplier.summary.purchaseOrderCount.map(String.init)
                    )
                }

                if let unlinked = supplier.summary.unlinkedContainerCount, unlinked > 0 {
                    Text(i18n.t("purchasing.po.unlinkedContainers", ["n": unlinked]))
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                }

                ProfileInfoSection(title: "Supplier info", rows: [
                    ("Contact", supplier.contactName ?? "-"),
                    ("Phone", AppFormat.phone(supplier.phone).nilIfBlank ?? "-"),
                    ("Email", supplier.email ?? "-"),
                    ("Address", supplier.address ?? "-"),
                    ("Notes", supplier.notes ?? "-"),
                    ("Default DDP", supplier.defaultDDP == true ? "Yes" : "No"),
                    ("First order", supplier.summary.firstOrderAt.map(AppFormat.shortDate) ?? "-"),
                    ("Last order", supplier.summary.lastOrderAt.map(AppFormat.shortDate) ?? "-")
                ])

                if let payee = supplier.payeeVendor,
                   auth.has("vendors.view") || auth.has("paymentapps.manage")
                {
                    AdaptiveStack {
                        SectionHeader("Pay to")
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if auth.has("paymentapps.manage"), payee.active {
                            NavigationLink(value: AppRoute.paymentApplicationEditor(id: nil, vendorId: payee.id)) {
                                Label("New application", systemImage: "doc.badge.plus")
                                    .font(.subheadline.weight(.semibold))
                            }
                        }
                    }
                    if auth.has("vendors.view") {
                        VendorBankAccountsSection(vendorId: payee.id)
                    }
                }

                SectionTabs("Section", selection: $tab, options: visibleTabs, label: \.title)

                switch tab {
                case .containers:
                    SupplierContainersTab(supplierId: id, reloadToken: reloadToken)
                case .costs:
                    SupplierCostsTab(supplierId: id, reloadToken: reloadToken)
                case .payments:
                    SupplierPaymentsTab(supplierId: id, reloadToken: reloadToken, filter: $paymentsFilter) { paymentId in
                        paymentTarget = paymentId
                    }
                case .returns:
                    SupplierReturnsTab(supplierId: id, reloadToken: reloadToken)
                }
            }
            .padding(Theme.Space.lg)
        }
        .refreshable {
            await load()
            reloadToken += 1
        }
    }

    private func subline(_ supplier: SupplierDetail) -> String {
        [supplier.country, supplier.currency]
            .compactMap { $0?.nilIfBlank }
            .joined(separator: " · ")
    }

    @MainActor
    private func load() async {
        loading = true
        errorMessage = nil
        do {
            supplier = try await SuppliersAPI().get(id: id)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load supplier."
        }
        loading = false
    }
}

private enum SupplierDetailTab: String, CaseIterable, Identifiable {
    case containers
    case costs
    case payments
    case returns

    var id: String { rawValue }

    var title: String {
        switch self {
        case .containers: "Containers"
        case .costs: "Bills"
        case .payments: "Payments"
        case .returns: "Warranty claims"
        }
    }
}

private struct SupplierEditTarget: Identifiable {
    let supplier: Supplier?
    let id: String
}

private struct PaymentSheetTarget: Identifiable {
    let id: String
}

private extension SupplierDetail {
    var asSupplier: Supplier {
        Supplier(
            id: id,
            name: name,
            contactName: contactName,
            phone: phone,
            email: email,
            country: country,
            address: address,
            currency: currency,
            defaultDDP: defaultDDP,
            notes: notes,
            createdAt: createdAt,
            updatedAt: updatedAt,
            count: nil
        )
    }
}

private enum SupplierDetailLabels {
    static func costCategory(_ value: String) -> String {
        switch value {
        case "DOWN_PAYMENT": return "Down payment"
        case "BALANCE_PAYMENT": return "Balance payment"
        case "SUPPLIER_OTHER": return "Supplier other"
        case "FREIGHT": return "Freight"
        case "DUTY": return "Duty"
        case "TRUCKING": return "Trucking"
        case "LABOR": return "Labor"
        case "OTHER": return "Other"
        default: return value.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    static func costStatus(_ value: String) -> String {
        switch value {
        case "DUE": return "Due"
        case "PAID": return "Paid"
        case "VOID": return "Void"
        default: return value.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    static func containerStatus(_ value: String) -> String {
        switch value {
        case "DRAFT": return "Draft"
        case "ORDERED": return "Ordered"
        case "IN_TRANSIT": return "In transit"
        case "ARRIVED": return "Arrived"
        case "RECEIVED": return "Received"
        case "CANCELLED": return "Cancelled"
        default: return value.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    static func returnType(_ value: String) -> String {
        switch value {
        case "RETURN": return "Return"
        case "EXCHANGE": return "Exchange"
        case "WARRANTY": return "Warranty"
        default: return value.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    static func returnStatus(_ value: String) -> String {
        switch value {
        case "DRAFT": return "Draft"
        case "POSTED": return "Posted"
        case "VOIDED": return "Voided"
        default: return value.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    static func warrantyDisposition(_ value: String?) -> String {
        switch value {
        case "SUPPLIER_CLAIM": return "Supplier claim"
        case "WRITE_OFF": return "Write off"
        default: return "-"
        }
    }
}

/// Inline error line shown under a list that already has data when a page
/// load fails, so paging failures are never silent.

// MARK: - Containers tab

private struct SupplierContainersTab: View {
    let supplierId: String
    let reloadToken: Int

    private let pageSize = 25

    @State private var data: Paged<SupplierContainerRow>?
    @State private var page = 1
    @State private var loading = false
    @State private var errorMessage: String?
    // Monotonic request id: responses older than the newest request are
    // dropped so overlapping loads (filter chips, refresh, paging) can never
    // overwrite newer data out of order.
    @State private var requestID = 0

    private var totalPages: Int {
        guard let data, data.pageSize > 0 else { return 1 }
        return max(1, (data.total + data.pageSize - 1) / data.pageSize)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let errorMessage, data == nil {
                RetryView(message: errorMessage) { Task { await load() } }
            } else if let data, data.items.isEmpty {
                ProfileEmptyRow(text: "No activity yet.")
                // A failed request after a previously-empty response must not
                // masquerade as "this filter has no records".
                if let errorMessage {
                    InlineErrorText(message: errorMessage)
                }
            } else if let data {
                VStack(spacing: 0) {
                    ForEach(data.items) { row in
                        NavigationLink(value: AppRoute.containerDetail(row.id)) {
                            SupplierContainerRowView(row: row)
                        }
                        .buttonStyle(.plain)
                        Divider()
                    }
                }
                .background(Theme.card)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))

                if let errorMessage {
                    InlineErrorText(message: errorMessage)
                }
            } else {
                LoadingView(label: "Loading...")
            }

            if let data, data.total > 0 {
                PagedFooter(
                    page: data.page,
                    totalPages: totalPages,
                    total: data.total,
                    label: "containers",
                    singularLabel: "container",
                    loading: loading
                ) {
                    // Navigate from the last successful page, never the local
                    // `page` state: a failed request must not advance past the
                    // page the user is actually looking at.
                    Task { await load(page: max(1, data.page - 1)) }
                } onNext: {
                    Task { await load(page: min(totalPages, data.page + 1)) }
                }
            }
        }
        .task {
            if data == nil { await load() }
        }
        .onChange(of: reloadToken) { _, _ in
            Task { await load() }
        }
    }

    @MainActor
    private func load() async {
        await load(page: page)
    }

    @MainActor
    private func load(page requested: Int) async {
        let request = requestID + 1
        requestID = request
        loading = true
        errorMessage = nil
        do {
            let result = try await SuppliersAPI().containers(id: supplierId, page: requested, pageSize: pageSize)
            guard request == requestID else { return }
            data = result
            page = requested
            loading = false
        } catch {
            guard request == requestID else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load containers."
            loading = false
        }
    }
}

private struct SupplierContainerRowView: View {
    @EnvironmentObject private var i18n: I18nStore

    let row: SupplierContainerRow

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            AdaptiveStack(alignment: .firstTextBaseline) {
                Text(row.ref ?? String(row.id.prefix(8)))
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(i18n.t("status.\(row.status)"))
                    .font(.caption2)
                    .fontWeight(.bold)
                    .padding(.horizontal, Theme.Space.sm)
                    .padding(.vertical, 4)
                    .foregroundStyle(Theme.primary)
                    .background(Theme.primary.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
            }

            LabeledContent(i18n.t("purchasing.ref"), value: row.reference?.nilIfBlank ?? "—")
                .font(.caption)
                .foregroundStyle(Theme.muted)

            AdaptiveStack(alignment: .firstTextBaseline) {
                Text(i18n.t("purchasing.paymentStatus"))
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let costs = row.costs {
                    let status = PurchasePaymentStatus.from(costs: costs)
                    Text(status.label(using: i18n))
                        .fontWeight(.semibold)
                        .padding(.horizontal, Theme.Space.sm)
                        .padding(.vertical, Theme.Space.xs)
                        .foregroundStyle(status.color)
                        .background(status.color.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
                } else {
                    Text("—")
                }
            }
            .font(.caption)
            .foregroundStyle(Theme.muted)

            AdaptiveStack {
                Text("\(i18n.t("purchasing.lines")): \(row.count.map { String($0.lines) } ?? "—")")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("\(i18n.t("purchasing.totalTires")): \(row.tireQty)")
            }
            .font(.caption)
            .foregroundStyle(Theme.muted)

            LabeledContent(i18n.t("purchasing.created"), value: AppFormat.shortDate(row.createdAt))
                .font(.caption)
                .foregroundStyle(Theme.muted)
        }
        .padding(.horizontal, Theme.Space.md)
        .padding(.vertical, Theme.Space.sm)
    }
}

// MARK: - Bills (costs) tab

private struct SupplierCostsTab: View {
    let supplierId: String
    let reloadToken: Int

    private let pageSize = 25
    private let scopes: [(String, String)] = [
        ("", "All costs"),
        ("supplier", "Owed to supplier"),
        ("other", "Other costs")
    ]
    private let statuses: [(String, String)] = [
        // Blank omits the status param, and the backend's default excludes
        // VOID costs — so label the subset accurately rather than "All".
        ("", "Non-void"),
        ("DUE", "Due"),
        ("PAID", "Paid"),
        ("VOID", "Void")
    ]

    @State private var data: Paged<SupplierCostRow>?
    @State private var page = 1
    @State private var scope = ""
    @State private var status = ""
    @State private var loading = false
    @State private var errorMessage: String?
    // Monotonic request id: responses older than the newest request are
    // dropped so overlapping loads (filter chips, refresh, paging) can never
    // overwrite newer data out of order.
    @State private var requestID = 0

    private var totalPages: Int {
        guard let data, data.pageSize > 0 else { return 1 }
        return max(1, (data.total + data.pageSize - 1) / data.pageSize)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Theme.Space.sm) {
                    ForEach(scopes, id: \.0) { option in
                        chip(value: option.0, selected: $scope, label: option.1)
                    }
                }
            }
            .padding(.bottom, Theme.Space.sm)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Theme.Space.sm) {
                    ForEach(statuses, id: \.0) { option in
                        chip(value: option.0, selected: $status, label: option.1)
                    }
                }
            }
            .padding(.bottom, Theme.Space.sm)

            if let errorMessage, data == nil {
                RetryView(message: errorMessage) { Task { await load() } }
            } else if let data, data.items.isEmpty {
                ProfileEmptyRow(text: "No activity yet.")
                // A failed request after a previously-empty response must not
                // masquerade as "this filter has no records".
                if let errorMessage {
                    InlineErrorText(message: errorMessage)
                }
            } else if let data {
                VStack(spacing: 0) {
                    ForEach(data.items) { cost in
                        SupplierCostRowView(cost: cost)
                        Divider()
                    }
                }
                .background(Theme.card)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))

                if let errorMessage {
                    InlineErrorText(message: errorMessage)
                }
            } else {
                LoadingView(label: "Loading...")
            }

            if let data, data.total > 0 {
                PagedFooter(
                    page: data.page,
                    totalPages: totalPages,
                    total: data.total,
                    label: "bills",
                    singularLabel: "bill",
                    loading: loading
                ) {
                    // Navigate from the last successful page, never the local
                    // `page` state: a failed request must not advance past the
                    // page the user is actually looking at.
                    Task { await load(page: max(1, data.page - 1)) }
                } onNext: {
                    Task { await load(page: min(totalPages, data.page + 1)) }
                }
            }
        }
        .task {
            if data == nil { await load() }
        }
        .onChange(of: reloadToken) { _, _ in
            Task { await load() }
        }
    }

    private func chip(value: String, selected: Binding<String>, label: String) -> some View {
        CompactFilterChip(title: label, selected: selected.wrappedValue == value) {
            guard selected.wrappedValue != value else { return }
            selected.wrappedValue = value
            // Filter changes restart at page 1; the request id guard makes
            // sure a slower response for the previous filter can't land after
            // this one.
            Task { await load(page: 1) }
        }
    }

    @MainActor
    private func load() async {
        await load(page: page)
    }

    @MainActor
    private func load(page requested: Int) async {
        let request = requestID + 1
        requestID = request
        loading = true
        errorMessage = nil
        do {
            let result = try await SuppliersAPI().costs(
                id: supplierId,
                page: requested,
                pageSize: pageSize,
                scope: scope.nilIfBlank,
                status: status.nilIfBlank
            )
            guard request == requestID else { return }
            data = result
            page = requested
            loading = false
        } catch {
            guard request == requestID else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load bills."
            loading = false
        }
    }
}

private struct SupplierCostRowView: View {
    let cost: SupplierCostRow

    var body: some View {
        Group {
            if let container = cost.container {
                NavigationLink(value: AppRoute.containerDetail(container.id)) {
                    content(containerLabel: container.ref ?? String(container.id.prefix(8)))
                }
                .buttonStyle(.plain)
            } else {
                content(containerLabel: "-")
            }
        }
        .padding(.horizontal, Theme.Space.md)
        .padding(.vertical, Theme.Space.sm)
        .opacity(cost.status == "VOID" ? 0.45 : 1)
        .strikethrough(cost.status == "VOID")
    }

    private func content(containerLabel: String) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            AdaptiveStack(alignment: .firstTextBaseline) {
                Text(SupplierDetailLabels.costCategory(cost.category))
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
                Text("\(SupplierDetailLabels.costStatus(cost.status)) - \(cost.vendor ?? "No vendor")")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("Paid \(AppFormat.money(cost.amountPaid))")
            }
            .font(.caption)
            .foregroundStyle(Theme.muted)

            AdaptiveStack {
                Text([
                    cost.description,
                    cost.reference,
                    "Bill \(AppFormat.calendarDate(cost.occurredAt ?? cost.createdAt))",
                    cost.dueAt.map { "Due \(AppFormat.shortDate($0))" },
                    cost.paidAt.map { "Paid \(AppFormat.shortDate($0))" }
                ].compactMap { $0?.nilIfBlank }.joined(separator: " - "))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("Container \(containerLabel)")
            }
            .font(.caption)
            .foregroundStyle(Theme.muted)
        }
    }
}

// MARK: - Payments tab

private struct SupplierPaymentsTab: View {
    let supplierId: String
    let reloadToken: Int
    @Binding var filter: AccountingRecordFilter
    let onOpenPayment: (String) -> Void

    private let pageSize = 25

    @State private var data: Paged<SupplierPaymentRow>?
    @State private var page = 1
    @State private var loading = false
    @State private var errorMessage: String?
    // Monotonic request id: responses older than the newest request are
    // dropped so overlapping loads (refresh, paging) can never overwrite
    // newer data out of order.
    @State private var requestID = 0

    private var totalPages: Int {
        guard let data, data.pageSize > 0 else { return 1 }
        return max(1, (data.total + data.pageSize - 1) / data.pageSize)
    }

    var body: some View {
        VStack(spacing: 0) {
            AccountingRecordControls(filter: filter, showsExport: false) { updated in
                guard updated != filter else { return }
                filter = updated
                data = nil
                page = 1
                errorMessage = nil
            }
            if let errorMessage, data == nil {
                RetryView(message: errorMessage) { Task { await load() } }
            } else if let data, data.items.isEmpty {
                ProfileEmptyRow(text: "No activity yet.")
                // A failed request after a previously-empty response must not
                // masquerade as "this filter has no records".
                if let errorMessage {
                    InlineErrorText(message: errorMessage)
                }
            } else if let data {
                VStack(spacing: 0) {
                    ForEach(data.items) { payment in
                        Button {
                            onOpenPayment(payment.id)
                        } label: {
                            SupplierPaymentRowView(payment: payment)
                        }
                        .buttonStyle(.plain)
                        Divider()
                    }
                }
                .background(Theme.card)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))

                if let errorMessage {
                    InlineErrorText(message: errorMessage)
                }
            } else {
                LoadingView(label: "Loading...")
            }

            if let data, data.total > 0 {
                PagedFooter(
                    page: data.page,
                    totalPages: totalPages,
                    total: data.total,
                    label: "payments",
                    singularLabel: "payment",
                    loading: loading
                ) {
                    // Navigate from the last successful page, never the local
                    // `page` state: a failed request must not advance past the
                    // page the user is actually looking at.
                    Task { await load(page: max(1, data.page - 1)) }
                } onNext: {
                    Task { await load(page: min(totalPages, data.page + 1)) }
                }
            }
        }
        .task(id: filter) { await load() }
        .onChange(of: reloadToken) { _, _ in
            Task { await load() }
        }
    }

    @MainActor
    private func load() async {
        await load(page: page)
    }

    @MainActor
    private func load(page requested: Int) async {
        let selected = filter
        let request = requestID + 1
        requestID = request
        loading = true
        errorMessage = nil
        do {
            let result = try await SuppliersAPI().payments(id: supplierId, page: requested, pageSize: pageSize, filter: selected)
            guard request == requestID, !Task.isCancelled, filter == selected else { return }
            data = result
            page = requested
            loading = false
        } catch {
            guard request == requestID, !Task.isCancelled, filter == selected else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load payments."
            loading = false
        }
    }
}

private struct SupplierPaymentRowView: View {
    @EnvironmentObject private var i18n: I18nStore
    let payment: SupplierPaymentRow

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            AdaptiveStack(alignment: .firstTextBaseline) {
                Text(payment.ref)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(payment.status)
                    .font(.caption2)
                    .fontWeight(.bold)
                    .padding(.horizontal, Theme.Space.sm)
                    .padding(.vertical, 4)
                    .foregroundStyle(payment.status == "POSTED" ? Theme.success : Theme.danger)
                    .background((payment.status == "POSTED" ? Theme.success : Theme.danger).opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
            }

            AdaptiveStack {
                Text(payment.vendor ?? "No vendor")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("Total \(AppFormat.money(payment.total))")
            }
            .font(.caption)
            .foregroundStyle(Theme.muted)

            AdaptiveStack {
                Text([
                    payment.fundingAccount.map { "\($0.name) (\($0.code))" },
                    payment.reference,
                    AppFormat.shortDate(payment.paidAt)
                ].compactMap { $0?.nilIfBlank }.joined(separator: " - "))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("Applied here \(AppFormat.money(payment.appliedToSupplier))")
            }
            .font(.caption)
            .foregroundStyle(Theme.muted)

            if let created = payment.createdAt {
                Text(i18n.plan("Entry created", "录入时间") + " · " + AppFormat.dateTime(created))
                    .font(.caption).foregroundStyle(Theme.muted)
            }
            if !payment.lines.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(payment.lines) { line in
                        Text([
                            SupplierDetailLabels.costCategory(line.containerCost.category),
                            line.containerCost.container.map { $0.ref ?? String($0.id.prefix(8)) },
                            AppFormat.money(line.amount)
                        ].compactMap { $0?.nilIfBlank }.joined(separator: " · "))
                        .font(.caption2)
                        .foregroundStyle(Theme.muted)
                    }
                }
            }
        }
        .padding(.horizontal, Theme.Space.md)
        .padding(.vertical, Theme.Space.sm)
        .opacity(payment.status == "REVERSED" ? 0.45 : 1)
        .strikethrough(payment.status == "REVERSED")
    }
}

// MARK: - Warranty claims (returns) tab

private struct SupplierReturnsTab: View {
    let supplierId: String
    let reloadToken: Int

    private let pageSize = 25

    @State private var data: Paged<SupplierReturnRow>?
    @State private var page = 1
    @State private var loading = false
    @State private var errorMessage: String?
    // Monotonic request id: responses older than the newest request are
    // dropped so overlapping loads (refresh, paging) can never overwrite
    // newer data out of order.
    @State private var requestID = 0

    private var totalPages: Int {
        guard let data, data.pageSize > 0 else { return 1 }
        return max(1, (data.total + data.pageSize - 1) / data.pageSize)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let errorMessage, data == nil {
                RetryView(message: errorMessage) { Task { await load() } }
            } else if let data, data.items.isEmpty {
                ProfileEmptyRow(text: "No activity yet.")
                // A failed request after a previously-empty response must not
                // masquerade as "this filter has no records".
                if let errorMessage {
                    InlineErrorText(message: errorMessage)
                }
            } else if let data {
                VStack(spacing: 0) {
                    ForEach(data.items) { record in
                        NavigationLink(value: AppRoute.returnDetail(record.id)) {
                            SupplierReturnRowView(record: record)
                        }
                        .buttonStyle(.plain)
                        Divider()
                    }
                }
                .background(Theme.card)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))

                if let errorMessage {
                    InlineErrorText(message: errorMessage)
                }
            } else {
                LoadingView(label: "Loading...")
            }

            if let data, data.total > 0 {
                PagedFooter(
                    page: data.page,
                    totalPages: totalPages,
                    total: data.total,
                    label: "claims",
                    singularLabel: "claim",
                    loading: loading
                ) {
                    // Navigate from the last successful page, never the local
                    // `page` state: a failed request must not advance past the
                    // page the user is actually looking at.
                    Task { await load(page: max(1, data.page - 1)) }
                } onNext: {
                    Task { await load(page: min(totalPages, data.page + 1)) }
                }
            }
        }
        .task {
            if data == nil { await load() }
        }
        .onChange(of: reloadToken) { _, _ in
            Task { await load() }
        }
    }

    @MainActor
    private func load() async {
        await load(page: page)
    }

    @MainActor
    private func load(page requested: Int) async {
        let request = requestID + 1
        requestID = request
        loading = true
        errorMessage = nil
        do {
            let result = try await SuppliersAPI().returns(id: supplierId, page: requested, pageSize: pageSize)
            guard request == requestID else { return }
            data = result
            page = requested
            loading = false
        } catch {
            guard request == requestID else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load warranty claims."
            loading = false
        }
    }
}

private struct SupplierReturnRowView: View {
    let record: SupplierReturnRow

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            AdaptiveStack(alignment: .firstTextBaseline) {
                Text(record.ref ?? String(record.id.prefix(8)))
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(AppFormat.money(record.refundTotal))
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.text)
            }

            AdaptiveStack {
                Text("\(SupplierDetailLabels.returnType(record.type)) - \(SupplierDetailLabels.returnStatus(record.status))")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("\(record.count?.lines ?? 0) lines")
            }
            .font(.caption)
            .foregroundStyle(Theme.muted)

            HStack {
                Text([
                    SupplierDetailLabels.warrantyDisposition(record.warrantyDisposition),
                    record.sale.ref.map { "Sale \($0)" },
                    AppFormat.shortDate(record.createdAt)
                ].compactMap { $0?.nilIfBlank }.joined(separator: " - "))
                Spacer()
            }
            .font(.caption)
            .foregroundStyle(Theme.muted)
        }
        .padding(.horizontal, Theme.Space.md)
        .padding(.vertical, Theme.Space.sm)
        .opacity(record.status == "VOIDED" ? 0.45 : 1)
        .strikethrough(record.status == "VOIDED")
    }
}

struct SupplierSelection: Identifiable {
    let id = UUID()
    let items: [Supplier]
}

struct SupplierDeletionSheet: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss
    let items: [Supplier]
    let onChange: () -> Void
    @State private var selected: Set<String> = []
    @State private var failures: [String: String] = [:]
    @State private var deleted = 0
    @State private var busy = false
    @State private var confirm = false
    @State private var completed = false

    private func eligible(_ supplier: Supplier) -> Bool {
        (supplier.count?.containers ?? 0) == 0 && (supplier.count?.purchaseOrders ?? 0) == 0
    }

    var body: some View {
        NavigationStack {
            List {
                if completed {
                    Text(i18n.plan("Deleted \(deleted) suppliers", "已删除 \(deleted) 家供应商"))
                    ForEach(items) { item in
                        if let error = failures[item.id] { RowLine(title: item.name, subtitle: error) }
                    }
                } else {
                    Text(i18n.plan("Suppliers linked to containers or purchase orders will be kept.",
                                   "将保留已关联货柜或采购订单的供应商。")).font(.footnote)
                    if busy { ProgressView() }
                    Button(i18n.plan("Delete \(selected.count) suppliers", "删除 \(selected.count) 家供应商"), role: .destructive) {
                        confirm = true
                    }.disabled(selected.isEmpty)
                    ForEach(items) { item in
                        Button {
                            if !selected.insert(item.id).inserted { selected.remove(item.id) }
                        } label: {
                            Label(item.name, systemImage: selected.contains(item.id) ? "checkmark.circle.fill" : "circle")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.disabled(!eligible(item))
                    }
                }
            }
            .disabled(busy)
            .interactiveDismissDisabled(busy)
            .navigationTitle(i18n.plan("Delete suppliers", "批量删除供应商"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(i18n.t(completed ? "common.done" : "common.cancel")) { dismiss() }.disabled(busy)
                }
            }
            .onChange(of: AppSessionIdentity(auth)) { dismiss() }
            .confirmationDialog(i18n.plan("Permanently delete \(selected.count) suppliers?", "永久删除 \(selected.count) 家供应商？"),
                                isPresented: $confirm, titleVisibility: .visible) {
                Button(i18n.plan("Delete", "删除"), role: .destructive) { Task { await remove() } }
            }
        }
    }

    @MainActor private func remove() async {
        guard !busy, !completed, !selected.isEmpty else { return }
        let session = AppSessionIdentity(auth)
        busy = true
        defer { busy = false }
        for item in items where selected.contains(item.id) && eligible(item) {
            guard !Task.isCancelled, session.isCurrent(auth), auth.has("purchasing.manage"), auth.user?.isDemo != true else { return }
            do {
                let removed = try await SuppliersAPI().remove(id: item.id, server: session.server)
                guard removed.id == item.id else { throw URLError(.badServerResponse) }
                deleted += 1
            } catch { failures[item.id] = error.localizedDescription }
        }
        guard session.isCurrent(auth) else { return }
        completed = true
        onChange()
    }
}
