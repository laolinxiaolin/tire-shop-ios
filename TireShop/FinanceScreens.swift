import Foundation
import SwiftUI

// Full-featured finance screens ported from the web UI:
// apps/web/app/{money,accounting,accounting/cash,accounting/fet,accounting/eod}.
// Money = AR/AP ledgers + numbered settlement documents; Accounting = P&L /
// trial balance / journal; Cash = balances, transfers, expenses, methods.

// MARK: - Shared helpers

private enum FinanceDay {
    static func string(_ date: Date) -> String { ShopClock.dayString(from: date) }

    static var todayString: String { string(Date()) }

    static var monthStart: Date {
        ShopClock.monthStart()
    }

    /// Format a plain calendar date (yyyy-MM-dd) without any timezone shift.
    static func calendar(_ s: String) -> String {
        let parts = s.split(separator: "-")
        guard parts.count == 3 else { return s }
        return "\(Int(parts[1]) ?? 0)/\(Int(parts[2]) ?? 0)/\(parts[0])"
    }
}

private struct FinanceSubmissionIdentity {
    private var fingerprint: Data?
    private var idempotencyKey = UUID().uuidString

    mutating func key<Body: Encodable>(for body: Body) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let nextFingerprint = try encoder.encode(body)

        if fingerprint != nextFingerprint {
            fingerprint = nextFingerprint
            idempotencyKey = UUID().uuidString
        }

        return idempotencyKey
    }
}

enum FinanceMoney {
    static func excess(amount: Double, balance: Double) -> Double {
        let difference = ((amount - balance) * 100).rounded() / 100
        return difference > 0 ? difference : 0
    }

    // Older manual-payment backends recognize credit only when the
    // excess is strictly greater than one cent. Preserve that tender in the
    // form and require correction instead of silently dropping or misbooking it.
    static func isUnsupportedCredit(_ excess: Double) -> Bool {
        excess > 0.005 && excess < 0.015
    }
}

struct FinanceAllocationAmounts {
    private(set) var amounts: [String: Double] = [:]
    private(set) var invalidRows: Set<String> = []

    var canSubmit: Bool { !amounts.isEmpty && invalidRows.isEmpty }

    init(_ entries: [String: String]) {
        for (id, entry) in entries {
            let text = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { continue }
            guard let amount = Double(text), amount.isFinite, amount >= 0 else {
                invalidRows.insert(id)
                continue
            }
            if amount > 0 { amounts[id] = amount }
        }
    }
}

enum ReceivableOverpaymentPolicy {
    static let storeCreditAccountCode = "2400"

    static func excess(received: Double, openBalance: Double) -> Double {
        FinanceMoney.excess(amount: received, balance: openBalance)
    }

    static func allowsStoreCredit(excess: Double, paymentMethodAccountCode: String?) -> Bool {
        excess <= 0.005 || paymentMethodAccountCode != storeCreditAccountCode
    }

    /// The receipts endpoint accepts invoice lines only. Put the unapplied
    /// tender on the final line so the server can cap that invoice and create
    /// the matching customer-credit ledger entry for the excess.
    static func applicationsForSubmission(
        _ applications: [ReceivableApplication],
        excess: Double
    ) throws -> [ReceivableApplication] {
        guard !FinanceMoney.isUnsupportedCredit(excess) else {
            throw APIError(status: 400, message: "payment.oneCentOverpaymentUnsupported")
        }
        guard excess > 0.005, let last = applications.indices.last else { return applications }
        var result = applications
        result[last] = ReceivableApplication(
            invoiceId: result[last].invoiceId,
            amount: roundMoney(result[last].amount + excess)
        )
        return result
    }

    private static func roundMoney(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }
}

/// Human label for a container-cost category code.
private func prettyCostCategory(_ c: String) -> String {
    switch c {
    case "DOWN_PAYMENT": return "Down payment"
    case "BALANCE_PAYMENT": return "Balance payment"
    case "SUPPLIER_OTHER": return "Supplier — other"
    case "FREIGHT": return "Sea freight"
    case "DUTY": return "Customs duty"
    case "TRUCKING": return "Trucking"
    case "LABOR": return "Unloading labor"
    case "OTHER": return "Other"
    default: return c
    }
}

private struct DocStatusBadge: View {
    let status: String

    var body: some View {
        let reversed = status == "REVERSED"
        Text(reversed ? "REVERSED" : "POSTED")
            .font(.caption2)
            .fontWeight(.semibold)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background((reversed ? Color.red : Color.green).opacity(0.15))
            .foregroundStyle(reversed ? Color.red : Color.green)
            .clipShape(Capsule())
    }
}

// MARK: - Money (AR / AP / documents)

struct MoneyNativeView: View {
    private enum Tab: String, CaseIterable {
        case receivables
        case payables
        case applications
        case history

        var titleKey: String {
            switch self {
            case .receivables: "money.tab.collect"
            case .payables: "money.tab.pay"
            case .applications: "money.tab.requests"
            case .history: "money.tab.history"
            }
        }
    }

    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @State private var tab: Tab = .receivables

    private var tabs: [Tab] {
        var available: [Tab] = []
        if auth.has("receivables.view") { available.append(.receivables) }
        if !auth.isLocal && auth.has("payables.view") { available.append(.payables) }
        if !auth.isLocal && auth.has("paymentapps.view") { available.append(.applications) }
        // Numbered documents carry their own permissions: someone who can only
        // see payment applications must not mount the receipt and
        // supplier-payment requests.
        if auth.has("payments.collect") || auth.has("payables.view") {
            available.append(.history)
        }
        return available
    }

    private var selectedTab: Tab? {
        tabs.contains(tab) ? tab : tabs.first
    }

    var body: some View {
        VStack(spacing: 0) {
            if let selectedTab {
                if auth.isLocal {
                    DisclosureGroup(i18n.accounting("Supplier bills and local expenses", "供应商账单和本仓支出")) {
                        Text(i18n.accounting("Head office pays supplier bills. Send the vendor, bill reference and warehouse code to your accountant.", "供应商账单由总部付款。请将供应商、单据号和仓库代码交给总部会计。"))
                            .font(.subheadline)
                        if auth.has("accounting.recordLocalExpense") {
                            NavigationLink(value: AppRoute.module("cashAccounts")) {
                                Label(i18n.accounting("Record a local expense", "记录本仓支出"), systemImage: "minus.circle")
                            }
                        }
                    }.padding(.horizontal).padding(.bottom, Theme.Space.sm)
                }
                if tabs.count > 1 {
                    SectionTabs(i18n.t("nav.money"), selection: Binding(
                        get: { self.selectedTab ?? selectedTab }, set: { tab = $0 }
                    ), options: tabs) { i18n.t($0.titleKey) }
                    .padding(.horizontal, Theme.Space.lg)
                    .padding(.bottom, Theme.Space.sm)
                }
                switch selectedTab {
                case .receivables: ReceivablesTabView()
                case .payables: PayablesTabView()
                case .applications: PaymentApplicationsNativeView()
                case .history: MoneyDocumentsTabView()
                }
            } else {
                EmptyStateView(text: i18n.t("money.noAccess"))
            }
        }
        .background(Theme.background)
        .onChange(of: selectedTab) { _, next in
            if let next, tab != next {
                tab = next
            }
        }
    }
}

private struct ReceivablesTabView: View {
    @EnvironmentObject private var i18n: I18nStore
    @EnvironmentObject private var auth: AuthStore
    @StateObject private var balances = BalanceListStore<ReceivableCustomer> { page, size, q in
        try await MoneyAPI().receivables(page: page, pageSize: size, q: q)
    }
    @State private var query = ""
    @State private var documentCustomer: ReceivableCustomer?
    @State private var collectTarget: ReceivableCustomer?
    @State private var emailTarget: ReceivableCustomer?
    @State private var statementPreview: PreviewFile?
    @State private var downloadingStatement = false
    @State private var failedStatement: ReceivableCustomer?
    @State private var statementError: String?
    @State private var profile: AppRoute?

    var body: some View {
        MoneyBalanceList(kind: .receivables, balances: balances, query: $query) { row in
            HStack(spacing: Theme.Space.xs) {
                Button {
                    collectTarget = row
                } label: {
                    MoneyBalanceRow(kind: .receivables, name: row.customer.company?.nilIfBlank ?? row.customer.name,
                                    amount: row.openBalance, itemCount: row.openCount, ageDays: row.ageDays, showsDetail: false)
                }.buttonStyle(.plain)
                Menu {
                    Button { collectTarget = row } label: {
                        Label(auth.has("payments.collect") ? i18n.accounting("Collect", "收款") : i18n.accounting("Open invoices", "未结发票"),
                              systemImage: "banknote")
                    }
                    if auth.has("customers.view") {
                        Button { profile = .customerDetail(id: row.id, name: row.customer.name) } label: {
                            Label(i18n.accounting("Customer profile", "客户资料"), systemImage: "person.crop.circle")
                        }
                    }
                    statementActions(row)
                } label: {
                    Label(i18n.t("common.actions") + " · " + row.customer.name, systemImage: "ellipsis.circle")
                        .labelStyle(.iconOnly).frame(width: 44, height: 44)
                }.buttonStyle(.borderless)
            }
            .swipeActions(allowsFullSwipe: false) { statementActions(row) }
            .contextMenu { statementActions(row) }
        }
        .navigationDestination(item: $profile) { route in AppRouteDestinationView(route: route) }
        .overlay(alignment: .bottom) {
            if downloadingStatement {
                ProgressView(i18n.t("money.preparingStatement"))
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Theme.Radius.lg))
            }
        }
        .alert(i18n.t("money.statementFailed"), isPresented: Binding(
            get: { failedStatement != nil },
            set: { if !$0 { failedStatement = nil } }
        ), presenting: failedStatement) { row in
            Button(i18n.t("common.retry")) { Task { await downloadStatement(row) } }
            Button(i18n.t("common.cancel"), role: .cancel) {}
        } message: { _ in
            Text(statementError ?? "")
        }
        .workbookExport(.receivables)
        .sheet(item: $documentCustomer) { row in
            AccountingDocuments(source: .customer(row.id), title: row.customer.company?.nilIfBlank ?? row.customer.name)
        }
        .sheet(item: $collectTarget) { target in
            CollectReceivableSheet(customer: target.customer) {
                Task { await balances.reload(query: query) }
            }
        }
        .sheet(item: $emailTarget) { target in
            EmailStatementSheet(customer: target.customer)
        }
        .sheet(item: $statementPreview) { preview in
            QuickLookSheet(url: preview.url)
        }
    }

    @ViewBuilder
    private func statementActions(_ row: ReceivableCustomer) -> some View {
        if AccountingDocumentSource.customer(row.id).canRead(auth) {
            Button { documentCustomer = row } label: {
                Label(i18n.accounting("Documents", "附件"), systemImage: "paperclip")
            }
            .tint(.teal)
        }
        Button {
            Task { await downloadStatement(row) }
        } label: {
            Label(i18n.t("money.statement"), systemImage: "doc.text")
        }
        .tint(Theme.primary)
        .disabled(downloadingStatement)
        if auth.user?.isDemo != true {
            Button {
                emailTarget = row
            } label: {
                Label(i18n.accounting("Email statement", "发送对账单"), systemImage: "envelope")
            }
            .tint(.indigo)
        }
    }

    @MainActor
    private func downloadStatement(_ row: ReceivableCustomer) async {
        guard !downloadingStatement else { return }
        downloadingStatement = true
        defer { downloadingStatement = false }
        do {
            let url = try await MoneyAPI().downloadStatement(customerId: row.customer.id)
            statementPreview = PreviewFile(url: url)
        } catch {
            statementError = error.localizedDescription
            failedStatement = row
        }
    }
}

extension ReceivableCustomer: Identifiable {
    var id: String { customer.id }
}

private struct EmailStatementSheet: View {
    let customer: CustomerSummary

    @Environment(\.dismiss) private var dismiss
    @State private var to = ""
    @State private var subject = ""
    @State private var message = ""
    @State private var busy = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Customer's email on file", text: $to)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Subject (blank = default)", text: $subject)
                    TextField("Message (blank = default)", text: $message, axis: .vertical)
                        .lineLimit(3...8)
                } footer: {
                    Text("The statement PDF is attached automatically.")
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red).font(.subheadline)
                }
            }
            .navigationTitle("Email statement")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(busy ? "Sending..." : "Send") { Task { await send() } }
                        .disabled(busy)
                }
            }
        }
    }

    @MainActor
    private func send() async {
        busy = true
        errorMessage = nil
        do {
            _ = try await MoneyAPI().emailStatement(
                customerId: customer.id,
                body: StatementEmailInput(to: to.nilIfBlank, subject: subject.nilIfBlank, message: message.nilIfBlank)
            )
            dismiss()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not send the statement."
        }
        busy = false
    }
}

/// Exact full allocations follow price changes. Preserve partial, overpaid,
/// and malformed entries, and retain the last valid balance while an
/// adjustment is incomplete.
struct ReceivableCollectionDraft {
    private(set) var allocations: [String: String] = [:]
    private(set) var adjustments: [String: CollectionAdjustmentDraft] = [:]
    private var validBalances: [String: Double] = [:]

    func balance(invoiceId: String, original: Double) -> Double {
        validBalances[invoiceId] ?? original
    }

    func isSelected(_ invoiceId: String) -> Bool {
        (CollectionMoney.cents(allocations[invoiceId] ?? "") ?? 0) > 0
    }

    mutating func setAllocation(_ text: String, invoiceId: String) {
        allocations[invoiceId] = text
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || CollectionMoney.cents(text) == 0 {
            adjustments.removeValue(forKey: invoiceId)
            validBalances.removeValue(forKey: invoiceId)
        }
    }

    mutating func setAdjustment(_ draft: CollectionAdjustmentDraft, invoiceId: String, original: Double) {
        adjustments[invoiceId] = draft
        guard let revised = try? draft.adjustedBalance(originalBalance: original) else { return }
        followBalance(invoiceId: invoiceId, from: balance(invoiceId: invoiceId, original: original), to: revised)
        validBalances[invoiceId] = revised
    }

    mutating func removeAdjustment(invoiceId: String, original: Double) {
        followBalance(invoiceId: invoiceId, from: balance(invoiceId: invoiceId, original: original), to: original)
        adjustments.removeValue(forKey: invoiceId)
        validBalances.removeValue(forKey: invoiceId)
    }

    mutating func removeAllAdjustments(originalBalances: [String: Double]) {
        for invoiceId in Array(adjustments.keys) {
            removeAdjustment(invoiceId: invoiceId, original: originalBalances[invoiceId] ?? 0)
        }
    }

    /// Returns the tender left for store credit, in cents.
    mutating func split(invoices: [(id: String, balance: Double)], totalCents: Int64) -> Int64 {
        var remaining = totalCents
        var next: [String: String] = [:]
        for invoice in invoices {
            let due = CollectionMoney.cents(balance(invoiceId: invoice.id, original: invoice.balance)) ?? 0
            let applied = min(remaining, due)
            next[invoice.id] = applied > 0 ? CollectionMoney.text(cents: applied) : ""
            if applied == 0 {
                adjustments.removeValue(forKey: invoice.id)
                validBalances.removeValue(forKey: invoice.id)
            }
            remaining -= applied
        }
        allocations = next
        return remaining
    }

    func submissionAdjustments(originalBalances: [String: Double]) throws -> [InvoiceCollectionAdjustment] {
        try adjustments.keys.sorted().compactMap { invoiceId in
            guard isSelected(invoiceId), let original = originalBalances[invoiceId] else {
                throw APIError(status: 400, message: "payment.adjustmentInvoiceMismatch")
            }
            return try adjustments[invoiceId]?.adjustment(invoiceId: invoiceId, originalBalance: original)
        }
    }

    private mutating func followBalance(invoiceId: String, from oldBalance: Double, to newBalance: Double) {
        guard let currentCents = CollectionMoney.cents(allocations[invoiceId] ?? ""),
              let oldCents = CollectionMoney.cents(oldBalance), currentCents > 0, currentCents == oldCents,
              let newCents = CollectionMoney.cents(newBalance) else { return }
        allocations[invoiceId] = CollectionMoney.text(cents: newCents)
    }
}

/// Each line settles its own invoice. A short payment on one invoice never
/// cancels out credit created on another, even if the grand totals match.
struct ReceivableCollectionPlan: Equatable {
    enum Problem: Equatable {
        case invalidCredit, needsFullInvoice, unsupportedCent, redeemingCredit, insufficientCredit
    }
    private(set) var applications: [ReceivableApplication] = []
    private(set) var invalidRows = Set<String>()
    private(set) var invoiceCredit: [String: Double] = [:]
    private(set) var totalApplied = 0.0
    private(set) var totalShort = 0.0
    private(set) var shortCount = 0
    private(set) var credit = 0.0
    private(set) var totalReceived = 0.0
    private(set) var problem: Problem?
    var canSubmit: Bool { !applications.isEmpty && invalidRows.isEmpty && problem == nil }
    var needsConfirmation: Bool { shortCount > 0 || credit > 0 }

    init(invoices: [(id: String, balance: Double)], draft: ReceivableCollectionDraft,
         creditText: String, methodCode: String?, existingCredit: Double?) {
        var applied: Int64 = 0, leftOpen: Int64 = 0, rowExcess: Int64 = 0
        var target: Int?
        var excessByInvoice: [String: Int64] = [:]
        for invoice in invoices {
            guard let text = draft.allocations[invoice.id]?.nilIfBlank else { continue }
            let balance = draft.balance(invoiceId: invoice.id, original: invoice.balance)
            guard let tender = CollectionMoney.cents(text), let due = CollectionMoney.cents(balance), due > 0 else {
                invalidRows.insert(invoice.id)
                continue
            }
            guard tender > 0 else { continue }
            if tender >= due {
                target = applications.count
                let excess = tender - due
                if excess > 0 {
                    excessByInvoice[invoice.id] = excess
                    invoiceCredit[invoice.id] = CollectionMoney.amount(cents: excess)
                    rowExcess += excess
                }
            } else {
                shortCount += 1
                leftOpen += due - tender
            }
            applied += min(tender, due)
            applications.append(.init(invoiceId: invoice.id, amount: CollectionMoney.amount(cents: tender)))
        }
        totalApplied = CollectionMoney.amount(cents: applied)
        totalShort = CollectionMoney.amount(cents: leftOpen)
        let extra = CollectionMoney.cents(creditText.nilIfBlank ?? "0")
        credit = CollectionMoney.amount(cents: rowExcess + (extra ?? 0))
        totalReceived = CollectionMoney.amount(cents: applied + rowExcess + (extra ?? 0))
        guard let extra else { problem = .invalidCredit; return }
        if methodCode == ReceivableOverpaymentPolicy.storeCreditAccountCode {
            guard credit == 0 else { problem = .redeemingCredit; return }
            if let existingCredit, totalReceived > existingCredit { problem = .insufficientCredit }
            return
        }
        if extra > 0 {
            // The API only accepts invoice lines. Folding additional credit
            // onto a partially paid line would consume it as an invoice payment.
            guard let target else { problem = .needsFullInvoice; return }
            let line = applications[target]
            guard let amount = CollectionMoney.cents(line.amount), amount <= CollectionMoney.maximumCents - extra else {
                problem = .invalidCredit
                return
            }
            excessByInvoice[line.invoiceId, default: 0] += extra
            applications[target] = .init(invoiceId: line.invoiceId, amount: CollectionMoney.amount(cents: amount + extra))
        }
        // Evaluate the final submitted lines individually, after merging the
        // explicit credit, because the legacy threshold applies per payment.
        if excessByInvoice.values.contains(1) { problem = .unsupportedCent }
    }
}

/// Receivables become one receipt line per invoice. Round each line's fee
/// before adding them, including any credit carried on the application.
enum ReceivableCollectionFee {
    static func total(
        applications: [ReceivableApplication], excess: Double,
        paymentMethodAccountCode: String?, feeRate: String?
    ) throws -> Decimal {
        guard paymentMethodAccountCode != ReceivableOverpaymentPolicy.storeCreditAccountCode else { return 0 }
        let submitted = try ReceivableOverpaymentPolicy.applicationsForSubmission(applications, excess: excess)
        return try submitted.reduce(Decimal(0)) { sum, application in
            guard let cents = CollectionMoney.cents(application.amount) else {
                throw APIError(status: 400, message: "payment.invalidAmount")
            }
            return sum + ManualTenderAmounts.surcharge(amount: CollectionMoney.text(cents: cents), feeRate: feeRate)
        }
    }
}

/// Receipt writes have no replay guarantee. Retain the affected invoice set until
/// receipt history and current customer balances have refreshed, then discard the draft.
struct ReceivableCollectionRecovery {
    private(set) var invoiceIds: Set<String> = []
    var needsRefresh: Bool { !invoiceIds.isEmpty }

    mutating func recordFailure(_ error: Error, invoiceIds: Set<String>) {
        let apiError = error as? APIError
        let status = apiError?.status
        if status == nil || status == 0 || (status ?? 0) >= 500 || [408, 409, 429].contains(status ?? 0)
            || apiError?.code == "PAYMENT_ADJUSTMENT_STALE" {
            self.invoiceIds.formUnion(invoiceIds)
        }
    }

    func readRefresh<Value>(
        history: @Sendable () async throws -> Void,
        balances: () async throws -> Value
    ) async throws -> Value {
        if needsRefresh { try await history() }
        return try await balances()
    }

    mutating func refreshed() { invoiceIds.removeAll() }
}

struct CollectReceivableSheet: View {
    let customer: CustomerSummary
    let onPaid: () -> Void
    private let detailLoader: (String) async throws -> ReceivableCustomerDetail
    private let methodsLoader: () async throws -> [PaymentMethod]
    private let pricingPolicyLoader: () async throws -> FleetPricingPolicy
    private let historyLoader: @Sendable () async throws -> Void

    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss

    @State private var statement: ReceivableCustomerDetail?
    @State private var location = ""
    private var detail: ReceivableCustomerDetail? { statement?.receipt(at: location) }

    private func switchWarehouse(_ code: String) {
        guard !controlsLocked, location != code else { return }
        location = code
        collectionDraft = ReceivableCollectionDraft()
        bulkAmount = ""
        bulkFollowsFull = false
        unappliedQuickAmount = false
        creditText = ""
        reference = ""
        note = ""
        plannedDepositDate = ""
        review = nil
        errorMessage = nil
        submissionIdentity = FinanceSubmissionIdentity()
    }

    @State private var methods: [PaymentMethod] = []
    @State private var paymentMethodId = ""
    @State private var reference = ""
    @State private var note = ""
    @State private var plannedDepositDate = ""
    @State private var bulkAmount = ""
    @State private var bulkFollowsFull = false
    @State private var unappliedQuickAmount = false
    @State private var loadedSession: AppSessionIdentity?
    @State private var collectionDraft: ReceivableCollectionDraft
    @State private var policyEnabled: Bool?
    @State private var recovery = ReceivableCollectionRecovery()
    @State private var refreshing = false
    @State private var creditText = ""
    @State private var busy = false
    @State private var errorMessage: String?
    @State private var postedRef: String?
    @State private var postedStoreCredit: Double?
    @State private var postedStoreCreditExpected = false
    @State private var submissionIdentity = FinanceSubmissionIdentity()
    @State private var submissionTask: Task<Void, Never>?
    @State private var review: ReceivableCollectionPlan?

    @MainActor
    init(
        customer: CustomerSummary,
        initialDraft: ReceivableCollectionDraft = .init(),
        detailLoader: @escaping (String) async throws -> ReceivableCustomerDetail = {
            try await MoneyAPI().receivable(customerId: $0)
        },
        methodsLoader: @escaping () async throws -> [PaymentMethod] = { try await CashAccountsAPI().methods() },
        pricingPolicyLoader: @escaping () async throws -> FleetPricingPolicy = { try await FleetPricingAPI().policy() },
        historyLoader: @escaping @Sendable () async throws -> Void = {
            try await MoneyAPI().refreshCollectionHistory()
        },
        onPaid: @escaping () -> Void
    ) {
        self.customer = customer
        self.onPaid = onPaid
        self.detailLoader = detailLoader
        self.methodsLoader = methodsLoader
        self.pricingPolicyLoader = pricingPolicyLoader
        self.historyLoader = historyLoader
        _collectionDraft = State(initialValue: initialDraft)
    }

    private var controlsLocked: Bool {
        busy || postedRef != nil || recovery.needsRefresh || refreshing || review != nil
    }

    private var canCollect: Bool { auth.has("payments.collect") }
    private var sessionIdentity: AppSessionIdentity { AppSessionIdentity(auth) }
    private var canAdjust: Bool {
        canCollect && CollectionAdjustmentPermission.allows(
            hasOverride: auth.has("sales.price.override"), policyEnabled: policyEnabled
        )
    }
    private var originalBalances: [String: Double] {
        Dictionary(uniqueKeysWithValues: (detail?.openInvoices ?? []).map { ($0.id, $0.balance) })
    }
    private var adjustedTotalBalance: Double {
        let cents = (detail?.openInvoices ?? []).reduce(Int64(0)) {
            $0 + (CollectionMoney.cents(revisedBalance($1)) ?? 0)
        }
        return CollectionMoney.amount(cents: cents)
    }
    private var adjustmentError: String? {
        for invoice in detail?.openInvoices ?? [] {
            if let draft = collectionDraft.adjustments[invoice.id] {
                if !canAdjust { return i18n.t("payment.adjustmentUnavailable") }
                if let key = draft.validationError(originalBalance: invoice.balance) { return i18n.t(key) }
                if !collectionDraft.isSelected(invoice.id) { return i18n.t("payment.adjustmentNeedsPayment") }
            }
        }
        return nil
    }

    private func revisedBalance(_ invoice: ReceivableCustomerDetail.OpenInvoice) -> Double {
        collectionDraft.balance(invoiceId: invoice.id, original: invoice.balance)
    }

    private var selectedMethod: PaymentMethod? {
        methods.first { $0.id == paymentMethodId }
    }

    private var plannedDepositDateError: String? {
        selectedMethod?.account.code == "1010" && !CheckDates.isValid(plannedDepositDate)
            ? i18n.t("payment.depositDateRequired")
            : nil
    }

    private var allocationState: ReceivableCollectionPlan {
        ReceivableCollectionPlan(
            invoices: (detail?.openInvoices ?? []).map { ($0.id, $0.balance) },
            draft: collectionDraft, creditText: creditText, methodCode: selectedMethod?.account.code,
            existingCredit: detail?.storeCredit
        )
    }

    private func collectionError(_ state: ReceivableCollectionPlan) -> String? {
        switch state.problem {
        case .invalidCredit: return i18n.t("payment.invalidAmount")
        case .needsFullInvoice:
            return i18n.accounting("Pay at least one invoice in full to add store credit.", "请至少结清一张发票，才能存入额外预存余额。")
        case .unsupportedCent: return i18n.t("payment.oneCentOverpaymentUnsupported")
        case .redeemingCredit: return i18n.t("payment.storeCreditCannotCreateCredit")
        case .insufficientCredit: return i18n.t("payment.overCredit", ["amount": AppFormat.money(detail?.storeCredit)])
        case nil: return nil
        }
    }

    var body: some View {
        let state = allocationState
        NavigationStack {
            Group {
                if let detail {
                    form(detail, state: state)
                        .disabled(busy || postedRef != nil)
                } else if let errorMessage {
                    RetryView(message: errorMessage) { Task { await load() } }
                } else {
                    LoadingView(label: "Loading open invoices...")
                }
            }
            .navigationTitle(customer.company?.nilIfBlank ?? customer.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { Task { await close() } }
                        .disabled(busy || refreshing || review != nil)
                }
                if canCollect {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(busy ? "Posting..." : "Collect") { requestSubmission() }
                            .disabled(
                                controlsLocked
                                    || adjustmentError != nil
                                    || !state.canSubmit
                                    || selectedMethod == nil
                                    || unappliedQuickAmount
                            )
                    }
                }
            }
            .alert(i18n.accounting("Review payment", "核对收款"), isPresented: Binding(
                get: { review != nil }, set: { if !$0 { review = nil } }
            ), presenting: review) { plan in
                Button(i18n.t("common.cancel"), role: .cancel) {}
                Button(plan.credit > 0 ? i18n.t("payment.confirmCollectCredit") : i18n.accounting("Collect", "收款")) {
                    startSubmission(plan)
                }
            } message: { plan in
                Text(confirmationMessage(state: plan))
            }
            .alert("Payment recorded", isPresented: Binding(
                get: { postedRef != nil },
                set: { if !$0 { postedRef = nil; onPaid(); dismiss() } }
            )) {
                Button("OK") {}
            } message: {
                if let postedStoreCredit, postedStoreCredit > 0.005 {
                    Text(
                        "Receipt # \(postedRef ?? "")\n"
                            + i18n.t("payment.creditSaved", [
                                "credit": AppFormat.money(postedStoreCredit),
                            ])
                    )
                } else if postedStoreCredit == nil, postedStoreCreditExpected {
                    Text("Receipt # \(postedRef ?? "")\n" + i18n.t("payment.creditConfirmationUnavailable"))
                } else {
                    Text("Receipt # \(postedRef ?? "")")
                }
            }
        }
        .task(id: sessionIdentity) {
            let session = sessionIdentity
            if let loadedSession, loadedSession != session {
                submissionTask?.cancel()
                collectionDraft = ReceivableCollectionDraft()
                recovery = ReceivableCollectionRecovery()
                dismiss()
                return
            }
            loadedSession = session
            await load()
        }
        .task(id: sessionIdentity) { if canCollect { await loadPolicy() } }
        .onChange(of: canAdjust) { _, allowed in
            if !allowed {
                collectionDraft.removeAllAdjustments(originalBalances: originalBalances)
                updateBulkAfterAdjustment()
            }
        }
        .interactiveDismissDisabled(busy || recovery.needsRefresh || refreshing)
        .onDisappear {
            if busy {
                submissionTask?.cancel()
            }
        }
    }

    private func form(_ detail: ReceivableCustomerDetail, state: ReceivableCollectionPlan) -> some View {
        Form {
            if recovery.needsRefresh {
                Section {
                    Text(i18n.t("payment.adjustmentRefreshRequired"))
                        .font(.subheadline)
                    Button(i18n.t("payment.refreshBalancesAndHistory")) {
                        Task { await load() }
                    }
                    .disabled(refreshing)
                }
            }
            if let locations = statement?.receiptLocations, locations.count > 1 {
                Picker(i18n.accounting("Warehouse", "仓库"), selection: Binding(get: { location }, set: switchWarehouse)) {
                    ForEach(locations, id: \.self) { code in
                        Text(code.nilIfBlank ?? i18n.accounting("Unassigned", "未分配")).tag(code)
                    }
                }.disabled(controlsLocked)
            } else if !location.isEmpty {
                LabeledContent(i18n.accounting("Warehouse", "仓库"), value: location)
            }
            if canCollect {
                Section("Payment") {
                    if methods.isEmpty {
                        Text(i18n.accounting("No active manual payment methods are available.", "当前没有可用的手动收款方式。"))
                            .foregroundStyle(.orange)
                    } else {
                        FormOptionPicker(title: "Method", selection: $paymentMethodId, options: methods, id: \.id) { $0.name }
                            .onChange(of: paymentMethodId) { _, _ in
                                plannedDepositDate = ""
                                review = nil
                            }
                    }
                    if let credit = detail.storeCredit {
                        LabeledContent(i18n.accounting("Current store credit", "当前预存余额"), value: AppFormat.money(credit))
                    }
                    if selectedMethod?.account.code == "1010" {
                        PlannedCheckDepositDateField(date: $plannedDepositDate)
                    }
                    TextField("Reference / check #", text: $reference)
                    TextField("Note (optional)", text: $note)
                }
                .disabled(controlsLocked)

                Section {
                    HStack {
                        Text("$")
                            .foregroundStyle(Theme.muted)
                        TextField("\(String(format: "%.2f", adjustedTotalBalance)) = pay all", text: Binding(
                            get: { bulkAmount },
                            set: { bulkAmount = $0; bulkFollowsFull = false; unappliedQuickAmount = $0.nilIfBlank != nil }
                        ))
                            .keyboardType(.decimalPad)
                    }
                    Button("Collect all in full") { collectAllInFull(detail) }
                    Button("Apply oldest first") { applyOldestFirst(detail) }
                } header: {
                    Text("Quick split")
                } footer: {
                    if unappliedQuickAmount {
                        Text(i18n.accounting("Apply this amount or clear it before collecting.", "请先分配或清空此金额再收款。"))
                    } else if state.credit > 0 {
                        Text(i18n.t("payment.excessBecomesCredit"))
                    } else {
                        Text("Or type an amount on each invoice below.")
                    }
                }
                .disabled(controlsLocked)
            }

            Section("Open invoices — total \(AppFormat.money(adjustedTotalBalance))") {
                ForEach(detail.openInvoices) { inv in
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        AdaptiveStack {
                            Text(inv.ref ?? inv.id)
                                .font(.subheadline)
                                .fontWeight(.semibold)
                            AgeBadge(days: inv.ageDays)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(AppFormat.money(revisedBalance(inv)))
                                .font(.subheadline.monospacedDigit())
                                .frame(maxWidth: .infinity, alignment: .trailing)
                        }
                        if canCollect {
                            AdaptiveStack {
                                Text("Apply $")
                                    .font(.caption)
                                    .foregroundStyle(Theme.muted)
                                TextField("0.00", text: Binding(
                                    get: { collectionDraft.allocations[inv.id] ?? "" },
                                    set: {
                                        collectionDraft.setAllocation($0, invoiceId: inv.id)
                                        bulkAmount = ""
                                        bulkFollowsFull = false
                                        unappliedQuickAmount = false
                                        review = nil
                                    }
                                ))
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                                .accessibilityLabel(i18n.accounting("Amount collected", "实收金额") + " · " + (inv.ref ?? inv.id))
                                .font(.body.weight(.semibold))
                            }
                            adjustmentControl(inv)
                            if let excess = state.invoiceCredit[inv.id] {
                                Text(i18n.accounting("Over balance", "超出余额") + " +" + AppFormat.money(excess))
                                    .font(.caption)
                                    .foregroundStyle(state.problem == nil ? Color.orange : Color.red)
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                            } else if state.invalidRows.contains(inv.id) {
                                Text(i18n.t("payment.invalidAmount"))
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                    .disabled(controlsLocked)
                }

            }

            if canCollect {
                Section {
                    LabeledContent(i18n.accounting("Additional store credit", "额外存入预存余额")) {
                        TextField("0.00", text: Binding(
                            get: { creditText },
                            set: {
                                creditText = $0
                                bulkAmount = ""
                                bulkFollowsFull = false
                                unappliedQuickAmount = false
                                review = nil
                            }
                        )).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                          .accessibilityLabel(i18n.accounting("Additional store credit", "额外存入预存余额"))
                    }.disabled(controlsLocked)
                } footer: {
                    Text(i18n.accounting("Enter only the extra amount beyond the invoice entries. Any overpayment on a row is already included.", "只填写发票行以外的额外金额。每行超出的金额已自动计入预存余额。"))
                }
                Section {
                    AdaptiveStack {
                        Text(i18n.t("payment.appliedToInvoices"))
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(AppFormat.money(state.totalApplied))
                            .fontWeight(.semibold)
                    }
                    if state.credit > 0 {
                        RowLine(
                            title: i18n.t(state.problem == nil ? "payment.storeCredit" : "payment.overpayment"),
                            subtitle: state.problem == nil ? i18n.t("payment.creditFromOverpayment") : nil,
                            trailing: AppFormat.money(state.credit)
                        )
                        AdaptiveStack {
                            Text(i18n.t("payment.totalReceived"))
                                .fontWeight(.semibold)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(AppFormat.money(state.totalReceived))
                                .fontWeight(.semibold)
                        }
                    }
                }
            }

            if canCollect, let fee = feeNote(state: state) {
                Section {
                    Text(fee)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            if state.needsConfirmation && state.problem == nil {
                Section {
                    if state.shortCount > 0 {
                        LabeledContent(i18n.accounting("Left open on partial invoices", "部分付款发票未结清金额"), value: AppFormat.money(state.totalShort))
                            .foregroundStyle(.orange)
                    }
                    if state.credit > 0, let before = detail.storeCredit {
                        LabeledContent(i18n.accounting("Expected store credit", "预计预存余额"), value: AppFormat.money(before + state.credit))
                    }
                }
            }

            if let adjustmentError {
                Section { Text(adjustmentError).foregroundStyle(.red).font(.subheadline) }
            }

            if let overpaymentError = collectionError(state) {
                Section {
                    Text(overpaymentError).foregroundStyle(.red).font(.subheadline)
                }
            }

            if let errorMessage {
                Section {
                    Text(errorMessage).foregroundStyle(.red).font(.subheadline)
                }
            }
        }
    }

    @ViewBuilder
    private func adjustmentControl(_ invoice: ReceivableCustomerDetail.OpenInvoice) -> some View {
        if canAdjust, collectionDraft.isSelected(invoice.id), ["INVOICED", "PAID"].contains(invoice.sale.status) {
            CollectionAdjustmentEditor(
                originalBalance: invoice.balance,
                draft: Binding(
                    get: { collectionDraft.adjustments[invoice.id] ?? CollectionAdjustmentDraft() },
                    set: { draft in
                        updateAdjustment(draft, invoice: invoice)
                    }
                ),
                invoiceRef: invoice.ref,
                isEnabled: !controlsLocked,
                onRemove: {
                    collectionDraft.removeAdjustment(invoiceId: invoice.id, original: invoice.balance)
                    updateBulkAfterAdjustment()
                }
            )
        }
    }

    private func updateAdjustment(_ draft: CollectionAdjustmentDraft, invoice: ReceivableCustomerDetail.OpenInvoice) {
        collectionDraft.setAdjustment(draft, invoiceId: invoice.id, original: invoice.balance)
        errorMessage = nil
        updateBulkAfterAdjustment()
    }

    private func updateBulkAfterAdjustment() {
        if bulkFollowsFull {
            bulkAmount = String(format: "%.2f", adjustedTotalBalance)
            creditText = ""
        } else if !unappliedQuickAmount, let received = CollectionMoney.cents(bulkAmount), received > 0, let detail {
            // A typed bulk amount is the actual tender. Re-split that same
            // amount after repricing instead of silently changing cash received.
            let excess = collectionDraft.split(
                invoices: detail.openInvoices.map { (id: $0.id, balance: $0.balance) }, totalCents: received
            )
            creditText = excess > 0 ? CollectionMoney.text(cents: excess) : ""
        }
        review = nil
    }

    private func collectionFee(state: ReceivableCollectionPlan) -> Double {
        let fee = (try? ReceivableCollectionFee.total(
            applications: state.applications, excess: 0,
            paymentMethodAccountCode: selectedMethod?.account.code, feeRate: selectedMethod?.feeRate
        )) ?? 0
        return NSDecimalNumber(decimal: fee).doubleValue
    }

    private func feeNote(state: ReceivableCollectionPlan) -> String? {
        let totalReceived = state.totalReceived
        guard let method = selectedMethod, method.account.code != ReceivableOverpaymentPolicy.storeCreditAccountCode,
              let rate = method.feeRate.flatMap(Double.init), rate > 0, totalReceived > 0
        else { return nil }
        let fee = collectionFee(state: state)
        return "A \(String(format: "%.1f", rate * 100))% card fee applies: +\(AppFormat.money(fee)) (customer pays \(AppFormat.money(totalReceived + fee)))."
    }

    private func confirmationMessage(state: ReceivableCollectionPlan) -> String {
        var lines = [
            customer.company?.nilIfBlank ?? customer.name,
            (selectedMethod?.name ?? "—") + " · " + AppFormat.money(state.totalReceived),
            i18n.t("payment.appliedToInvoices") + " " + AppFormat.money(state.totalApplied)
        ]
        if !location.isEmpty { lines.insert(location, at: 1) }
        if state.shortCount > 0 {
            lines.append(i18n.accounting("Left open on partial invoices", "部分付款发票未结清金额") + " (\(state.shortCount)) " + AppFormat.money(state.totalShort))
        }
        if state.credit > 0 {
            lines.append(i18n.t("payment.storeCredit") + " +" + AppFormat.money(state.credit))
            if let before = detail?.storeCredit {
                lines.append(AppFormat.money(before) + " → " + AppFormat.money(before + state.credit))
            }
        }
        let fee = collectionFee(state: state)
        if fee > 0 {
            lines.append(i18n.t("payment.feeAppliesSummary", [
                "fee": AppFormat.money(fee), "total": AppFormat.money(state.totalReceived + fee)
            ]))
        }
        return lines.joined(separator: "\n")
    }

    private func collectAllInFull(_ detail: ReceivableCustomerDetail) {
        bulkFollowsFull = true
        bulkAmount = String(format: "%.2f", adjustedTotalBalance)
        split(detail, total: adjustedTotalBalance)
    }

    private func applyOldestFirst(_ detail: ReceivableCustomerDetail) {
        guard let cents = CollectionMoney.cents(bulkAmount), cents > 0 else {
            errorMessage = "Enter a positive amount first"
            return
        }
        errorMessage = nil
        bulkFollowsFull = false
        split(detail, total: CollectionMoney.amount(cents: cents))
    }

    private func split(_ detail: ReceivableCustomerDetail, total: Double) {
        guard let cents = CollectionMoney.cents(total) else { return }
        unappliedQuickAmount = false
        let excess = collectionDraft.split(
            invoices: detail.openInvoices.map { (id: $0.id, balance: $0.balance) }, totalCents: cents
        )
        creditText = excess > 0 ? CollectionMoney.text(cents: excess) : ""
        review = nil
    }

    @MainActor
    private func loadPolicy() async {
        let session = sessionIdentity
        let loaded = try? await pricingPolicyLoader()
        guard !Task.isCancelled, session.isCurrent(auth) else { return }
        policyEnabled = loaded?.enabled
    }

    @MainActor
    private func load() async {
        guard !refreshing else { return }
        let session = sessionIdentity
        let recovering = recovery.needsRefresh
        let recoverySnapshot = recovery
        refreshing = true
        errorMessage = nil
        defer { if session.isCurrent(auth) { refreshing = false } }
        do {
            // History must succeed before replacing a stale price snapshot.
            // A failed read leaves the original form retired and cannot replay it.
            let (loadedDetail, loadedMethods) = try await recoverySnapshot.readRefresh(
                history: historyLoader,
                balances: {
                    async let d = detailLoader(customer.id)
                    async let ms = canCollect ? methodsLoader() : []
                    return try await (d, ms)
                }
            )
            try Task.checkCancellation()
            guard session.isCurrent(auth) else { return }
            statement = loadedDetail
            if !loadedDetail.receiptLocations.contains(location) {
                location = loadedDetail.receiptLocations.first ?? ""
            }
            // This endpoint records manual tenders. Processor-backed methods
            // must use their gateway flow and are rejected by the backend here.
            methods = loadedMethods.filter { $0.isActive && $0.processor == nil }
            if !methods.contains(where: { $0.id == paymentMethodId }) {
                paymentMethodId = methods.first?.id ?? ""
            }
            if recovering {
                collectionDraft = ReceivableCollectionDraft()
                bulkAmount = ""
                bulkFollowsFull = false
                unappliedQuickAmount = false
                creditText = ""
                submissionIdentity = FinanceSubmissionIdentity()
                review = nil
                recovery.refreshed()
                onPaid()
            }
        } catch {
            guard !Task.isCancelled, session.isCurrent(auth) else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load invoices."
        }
    }

    @MainActor
    private func close() async {
        guard !busy, !refreshing else { return }
        if recovery.needsRefresh {
            await load()
            guard !recovery.needsRefresh else { return }
        }
        dismiss()
    }

    @MainActor
    private func submit(reviewed: ReceivableCollectionPlan) async {
        let session = sessionIdentity
        guard loadedSession == session, session.isCurrent(auth) else {
            dismiss()
            return
        }
        guard !busy, postedRef == nil, !recovery.needsRefresh, !refreshing else { return }
        guard canCollect else {
            errorMessage = "You do not have permission to collect payments."
            return
        }
        if let adjustmentError {
            errorMessage = adjustmentError
            return
        }
        let state = allocationState
        guard state == reviewed, state.canSubmit, !unappliedQuickAmount, selectedMethod != nil else {
            errorMessage = collectionError(state) ?? i18n.accounting("Payment details changed. Review them again.", "收款详情已变化，请重新核对。")
            return
        }
        guard plannedDepositDateError == nil else {
            errorMessage = plannedDepositDateError
            return
        }

        busy = true
        errorMessage = nil
        defer { busy = false }

        do {
            let expectedStoreCredit = state.credit > 0
            guard let detail else { return }
            let applications = try detail.reviewedApplications(
                state.applications, methodCode: selectedMethod?.account.code, feeRate: selectedMethod?.feeRate
            )
            let adjustments = try collectionDraft.submissionAdjustments(originalBalances: originalBalances)
            let input = ReceivablesPayInput(
                customerId: customer.id,
                paymentMethodId: paymentMethodId,
                applications: applications,
                reference: reference.nilIfBlank,
                note: note.nilIfBlank,
                plannedDepositDate: selectedMethod?.account.code == "1010"
                    ? plannedDepositDate
                    : nil,
                adjustments: adjustments.isEmpty ? nil : adjustments
            )
            let idempotencyKey = try submissionIdentity.key(for: input)
            let confirmation = try await MoneyAPI().payReceivablesWithCreditConfirmation(
                input,
                idempotencyKey: idempotencyKey
            )
            guard !Task.isCancelled, session.isCurrent(auth) else { return }
            if let ref = confirmation.result.ref {
                postedStoreCredit = confirmation.createdStoreCredit
                postedStoreCreditExpected = expectedStoreCredit
                postedRef = ref
            } else {
                busy = false
                onPaid()
                dismiss()
            }
        } catch {
            guard session.isCurrent(auth) else { return }
            recovery.recordFailure(error, invoiceIds: Set(state.applications.map(\.invoiceId)))
            if (error as? APIError)?.code == "PAYMENT_STORE_CREDIT_INSUFFICIENT" {
                let fresh = try? await detailLoader(customer.id)
                guard session.isCurrent(auth), !Task.isCancelled else { return }
                statement?.storeCredit = fresh?.storeCredit ?? 0
                statement?.storeCreditByLocation = fresh?.storeCreditByLocation ?? [:]
            }
            if !Task.isCancelled {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not record the payment."
            }
        }
    }

    private func startSubmission(_ reviewed: ReceivableCollectionPlan) {
        guard submissionTask == nil, !busy, postedRef == nil, !recovery.needsRefresh, !refreshing else { return }
        submissionTask = Task { @MainActor in
            await submit(reviewed: reviewed)
            submissionTask = nil
        }
    }

    private func requestSubmission() {
        guard submissionTask == nil, !busy, postedRef == nil, !recovery.needsRefresh, !refreshing else { return }
        if let adjustmentError {
            errorMessage = adjustmentError
            return
        }
        if let message = plannedDepositDateError {
            errorMessage = message
            return
        }
        let plan = allocationState
        guard plan.canSubmit, !unappliedQuickAmount, selectedMethod != nil else {
            errorMessage = collectionError(plan)
            return
        }
        if plan.needsConfirmation {
            review = plan
        } else {
            startSubmission(plan)
        }
    }
}

private struct PayablesTabView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @StateObject private var balances = BalanceListStore<PayableVendor> { page, size, q in
        try await MoneyAPI().payables(page: page, pageSize: size, q: q)
    }
    @State private var query = ""
    @State private var documentVendor: PayableVendor?
    @State private var payTarget: PayableVendor?
    @State private var destination: AppRoute?

    var body: some View {
        let canPay = auth.canActOrRequest("payables.pay")
        MoneyBalanceList(kind: .payables, balances: balances, query: $query) { row in
            let documents = AccountingDocumentSource.vendor(row.vendorKey).canRead(auth)
            let vendor = row.vendorId?.nilIfBlank
            let canOpen = vendor != nil && auth.has("vendors.view")
            let canRequest = vendor != nil && auth.has("paymentapps.manage")
            let content = MoneyBalanceRow(kind: .payables, name: row.vendor?.nilIfBlank ?? i18n.t("money.noVendor"),
                                          amount: row.totalDue, itemCount: row.count, ageDays: row.ageDays,
                                          showsDetail: false)
            HStack(spacing: Theme.Space.xs) {
                if canPay || documents || canOpen || canRequest {
                    Button {
                        if canPay { payTarget = row }
                        else if canOpen, let vendor { destination = .vendorDetail(vendor) }
                        else if documents { documentVendor = row }
                        else if canRequest, let vendor { destination = .paymentApplicationEditor(id: nil, vendorId: vendor) }
                    } label: { content }
                    .buttonStyle(.plain)
                    Menu {
                        if canPay {
                            Button { payTarget = row } label: {
                                Label(i18n.accounting("Pay vendor", "支付供应商"), systemImage: "banknote")
                            }
                        }
                        vendorActions(row)
                    } label: {
                        Label(i18n.t("common.actions") + " · " + (row.vendor ?? i18n.t("money.noVendor")), systemImage: "ellipsis.circle")
                            .labelStyle(.iconOnly).frame(width: 44, height: 44)
                    }.buttonStyle(.borderless)
                } else {
                    content
                    if auth.has("vendors.view") || auth.has("paymentapps.manage") {
                        Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
                    }
                }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) { vendorActions(row) }
            .contextMenu { vendorActions(row) }
        }
        .navigationDestination(item: $destination) { route in AppRouteDestinationView(route: route) }
        .workbookExport(.payables)
        .sheet(item: $documentVendor) { row in
            AccountingDocuments(source: .vendor(row.vendorKey), title: row.vendor ?? i18n.t("money.noVendor"))
        }
        .sheet(item: $payTarget) { target in
            PayVendorSheet(vendorKey: target.vendorKey) {
                Task { await balances.reload(query: query) }
            }
        }
    }

    @ViewBuilder private func vendorActions(_ row: PayableVendor) -> some View {
        if AccountingDocumentSource.vendor(row.vendorKey).canRead(auth) {
            Button { documentVendor = row } label: {
                Label(i18n.accounting("Documents", "附件"), systemImage: "paperclip")
            }.tint(.teal)
        }
        if let vendor = row.vendorId?.nilIfBlank {
            if auth.has("vendors.view") {
                Button { destination = .vendorDetail(vendor) } label: {
                    Label(i18n.accounting("Vendor profile", "供应商资料"), systemImage: "building.2")
                }
            }
            if auth.has("paymentapps.manage") {
                Button { destination = .paymentApplicationEditor(id: nil, vendorId: vendor) } label: {
                    Label(i18n.accounting("Request payment", "申请付款"), systemImage: "doc.badge.plus")
                }
            }
        }
    }
}

extension PayableVendor: Identifiable {
    var id: String { vendorKey }
}

private struct PayVendorSheet: View {
    @EnvironmentObject private var lang: I18nStore
    let vendorKey: String
    let onPaid: () -> Void

    @EnvironmentObject private var auth: AuthStore
    @Environment(\.dismiss) private var dismiss

    @State private var detail: PayableVendorDetail?
    @State private var source: AppRoute?
    @State private var accounts: [PaymentFundingAccount] = []
    @State private var accountId = ""
    @State private var paidAt = Date()
    @State private var reference = ""
    @State private var note = ""
    @State private var amounts: [String: String] = [:]
    @State private var pendingApproval = false
    @State private var busy = false
    @State private var errorMessage: String?
    @State private var postedRef: String?
    @State private var approvalQueued = false
    @State private var submissionIdentity = FinanceSubmissionIdentity()
    @State private var submissionTask: Task<Void, Never>?

    private var canPay: Bool {
        auth.canActOrRequest("payables.pay")
    }

    /// Parse once for the form so row validation and submissions use the
    /// same amounts instead of rebuilding the allocation state for each row.
    private struct PayableState {
        var applications: [PayableApplication] = []
        var sites: [String?] = []
        var eligible: [PaymentFundingAccount] = []
        var parsedAmounts = FinanceAllocationAmounts([:])
        var overpaidRows: Set<String> = []
        var totalSelected = 0.0

        var invalidRows: Set<String> { parsedAmounts.invalidRows }
    }

    private var payableState: PayableState {
        var state = PayableState()
        let items = detail?.items ?? []
        state.parsedAmounts = FinanceAllocationAmounts(Dictionary(uniqueKeysWithValues:
            items.map { ($0.id, amounts[$0.id] ?? "") }))
        for item in items {
            guard let amount = state.parsedAmounts.amounts[item.id] else { continue }
            state.applications.append(
                PayableApplication(costId: item.id, amount: amount)
            )
            state.totalSelected += amount
            state.sites.append(item.fundingSite)

            if FinanceMoney.excess(amount: amount, balance: item.availableForDirectPayment) > 0 {
                state.overpaidRows.insert(item.id)
            }
        }
        let sites = state.sites
        state.eligible = accounts.filter { $0.funds(sites) }
        return state
    }

    var body: some View {
        let state = payableState
        NavigationStack {
            Group {
                if let detail {
                    form(detail, state: state)
                } else if let errorMessage {
                    RetryView(message: errorMessage) { Task { await load() } }
                } else {
                    LoadingView(label: "Loading...")
                }
            }
            .navigationTitle(detail?.vendor ?? "Pay vendor")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(item: $source) { route in AppRouteDestinationView(route: route) }
            .navigationDestination(for: AppRoute.self) { route in AppRouteDestinationView(route: route) }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .disabled(busy)
                }
                if canPay {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(busy ? "Saving..." : "Pay \(AppFormat.money(state.totalSelected))") {
                            startSubmission()
                        }
                        .disabled(
                            busy
                                || !state.parsedAmounts.canSubmit
                                || !state.eligible.contains(where: { $0.id == accountId })
                                || !state.overpaidRows.isEmpty
                                || pendingApproval
                        )
                    }
                }
            }
            .alert("Payment recorded", isPresented: Binding(
                get: { postedRef != nil },
                set: { if !$0 { postedRef = nil; onPaid(); dismiss() } }
            )) {
                Button("OK") {}
            } message: {
                Text("Payment # \(postedRef ?? "")")
            }
            .alert("Submitted for approval", isPresented: $approvalQueued) {
                Button("OK") { onPaid(); dismiss() }
            } message: {
                Text("The payment needs a manager's approval before it posts.")
            }
        }
        .task { if detail == nil { await load() } }
        .interactiveDismissDisabled(busy)
        .onDisappear {
            if busy {
                submissionTask?.cancel()
            }
        }
    }

    private func form(_ detail: PayableVendorDetail, state: PayableState) -> some View {
        Form {
            Section("Payment") {
                AdaptiveDatePicker("Paid on", selection: $paidAt, displayedComponents: .date)
                let funding = Binding(get: { state.eligible.contains(where: { $0.id == accountId }) ? accountId : "" },
                                      set: { accountId = $0 })
                FormOptionPicker(title: "Paid from", selection: funding, options: state.eligible, id: \.id,
                                 placeholder: lang.accounting("Select a funding account", "请选择付款账户")) {
                    $0.fundingLabel(lang)
                }
                if state.eligible.isEmpty && !state.applications.isEmpty {
                    Text(lang.accounting("No account covers all selected warehouses. Pay one warehouse at a time.", "没有账户可支付全部所选仓库的账单。请按仓库分别付款。")).foregroundStyle(Theme.warning)
                }
                TextField("Reference / wire #", text: $reference)
                TextField("Note (optional)", text: $note)
                if detail.mixedDestinations {
                    Text(lang.accounting("Choose the bills to pay, or fill one warehouse.", "请选择账单或按仓库填入金额。")).font(.subheadline)
                    ForEach(detail.fundingSites, id: \.self) { code in
                        Button(lang.accounting("Fill ", "填入 ") + code) { payAll(detail, site: code) }
                    }
                }
                Button("Pay all available balances") { payAll(detail) }
            }

            Section("Open costs — due \(AppFormat.money(detail.totalDue))") {
                ForEach(detail.items) { item in
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        AdaptiveStack {
                            Text(prettyCostCategory(item.category))
                                .font(.subheadline)
                                .fontWeight(.semibold)
                            AgeBadge(days: item.ageDays)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(AppFormat.money(item.remaining))
                                .font(.subheadline)
                        }
                        if let code = item.fundingSite {
                            Label(code, systemImage: "shippingbox").font(.caption).foregroundStyle(Theme.muted)
                        }
                        if let container = item.container {
                            sourceLink("\(container.ref ?? container.id) · \(container.supplier.name)",
                                       route: .containerDetail(container.id), permitted: auth.has("purchasing.view"))
                        } else if let transfer = item.transfer {
                            sourceLink("\(transfer.ref ?? transfer.id) · \(transfer.fromLocation) → \(transfer.toLocation)",
                                       route: .transferDetail(transfer.id), permitted: auth.has("transfers.view"))
                        }
                        if let description = item.description?.nilIfBlank {
                            Text(description)
                                .font(.caption)
                                .foregroundStyle(Theme.muted)
                        }
                        if let committed = item.committed, committed > 0 {
                            LabeledContent("Committed", value: AppFormat.money(committed)).font(.caption)
                            LabeledContent("Available to pay", value: AppFormat.money(item.availableForDirectPayment)).font(.subheadline.bold())
                        }
                        if item.amountPaid > 0 {
                            Text("\(AppFormat.money(item.amountPaid)) of \(AppFormat.money(item.amount)) already paid")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                        AdaptiveStack {
                            Text("Apply $")
                                .font(.caption)
                                .foregroundStyle(Theme.muted)
                            TextField("0.00", text: Binding(
                                get: { amounts[item.id] ?? "" },
                                set: { amounts[item.id] = $0 }
                            ))
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            if state.parsedAmounts.amounts[item.id] == nil {
                                Button("Full") { amounts[item.id] = String(format: "%.2f", item.availableForDirectPayment) }
                                    .font(.caption)
                                    .buttonStyle(.borderless)
                            } else {
                                Button("Skip") { amounts[item.id] = "" }
                                    .font(.caption)
                                    .buttonStyle(.borderless)
                                    .tint(Theme.muted)
                            }
                        }
                        .disabled(item.availableForDirectPayment <= 0)
                        if state.overpaidRows.contains(item.id) {
                            Text("Amount exceeds the available balance.")
                                .font(.caption)
                                .foregroundStyle(.red)
                        } else if state.invalidRows.contains(item.id) {
                            Text("Enter zero or a positive dollar amount.")
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                    .padding(.vertical, 2)
                }

                AdaptiveStack {
                    Text("Total being paid")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(AppFormat.money(state.totalSelected))
                        .fontWeight(.semibold)
                }
            }

            if pendingApproval {
                Section {
                    Text("A payment for this vendor is already awaiting approval. Wait for the decision before paying again.")
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                }
            }

            if let errorMessage {
                Section {
                    Text(errorMessage).foregroundStyle(.red).font(.subheadline)
                }
            }
        }
        .disabled(!canPay || busy)
    }

    @ViewBuilder private func sourceLink(_ text: String, route: AppRoute, permitted: Bool) -> some View {
        if permitted {
            Button { source = route } label: {
                Label(text, systemImage: "doc.text.magnifyingglass")
                    .font(.subheadline).frame(minHeight: 44)
            }.buttonStyle(.borderless)
        } else {
            Text(text).font(.caption).foregroundStyle(Theme.muted)
        }
    }

    private func payAll(_ detail: PayableVendorDetail, site: String? = nil) {
        var next: [String: String] = [:]
        for item in detail.items where site == nil || site == item.fundingSite {
            next[item.id] = String(format: "%.2f", item.availableForDirectPayment)
        }
        amounts = next
    }

    @MainActor
    private func load() async {
        errorMessage = nil
        do {
            async let d = MoneyAPI().payable(vendorKey: vendorKey)
            async let accts = PaymentApplicationsAPI().payoutAccounts()
            let (loadedDetail, loadedAccounts) = try await (d, accts)
            detail = loadedDetail
            accounts = loadedAccounts
            if accountId.isEmpty {
                accountId = loadedAccounts.first(where: { $0.code == "1020" })?.id ?? loadedAccounts.first(where: { $0.warehouseId == nil })?.id ?? ""
            }
            if !loadedDetail.mixedDestinations { payAll(loadedDetail) }

            let costIds = Set(loadedDetail.items.map(\.id))
            if let approvals = try? await ApprovalsAPI().list(status: "PENDING", pageSize: 100) {
                pendingApproval = approvals.items.contains {
                    $0.action == "payable.pay" && $0.entityId.map(costIds.contains) == true
                }
            }
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load the vendor's open costs."
        }
    }

    @MainActor
    private func submit() async {
        guard canPay else {
            errorMessage = "You do not have permission to pay vendors."
            return
        }
        let state = payableState
        guard state.invalidRows.isEmpty else {
            errorMessage = "One or more payable amounts are invalid."
            return
        }
        guard !state.applications.isEmpty else {
            errorMessage = "Enter an amount for at least one payable."
            return
        }
        guard state.overpaidRows.isEmpty else {
            errorMessage = "One or more amounts exceed the available balance."
            return
        }
        guard state.eligible.contains(where: { $0.id == accountId }) else {
            errorMessage = "Select the account to pay from."
            return
        }

        busy = true
        errorMessage = nil
        defer { busy = false }

        do {
            let input = PayablesPayInput(
                expectedVendorKey: vendorKey,
                applications: state.applications,
                paidAt: FinanceDay.string(paidAt),
                reference: reference.nilIfBlank,
                note: note.nilIfBlank,
                accountId: accountId.nilIfBlank
            )
            let idempotencyKey = try submissionIdentity.key(for: input)
            let result = try await MoneyAPI().payPayables(
                input,
                idempotencyKey: idempotencyKey
            )
            if result.approvalRequest != nil {
                approvalQueued = true
            } else if let ref = result.ref {
                postedRef = ref
            } else {
                busy = false
                onPaid()
                dismiss()
            }
        } catch {
            if !Task.isCancelled {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not record the payment."
            }
        }
    }

    private func startSubmission() {
        guard submissionTask == nil else { return }
        submissionTask = Task { @MainActor in
            await submit()
            submissionTask = nil
        }
    }
}

// MARK: - Money documents (receipt / supplier payment history)

private struct MoneyDocumentsTabView: View {
    private enum Kind { case receipts, payments }

    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @State private var kind: Kind = .receipts

    private var kinds: [Kind] {
        var available: [Kind] = []
        if auth.has("payments.collect") { available.append(.receipts) }
        if auth.has("payables.view") { available.append(.payments) }
        return available
    }

    var body: some View {
        VStack(spacing: 0) {
            if kinds.count > 1 {
                SectionTabs(i18n.t("receipt.history"), selection: $kind, options: kinds, style: .filter) {
                    i18n.t($0 == .receipts ? "money.receipts" : "money.supplierPayments")
                }
                .padding(.horizontal, Theme.Space.lg)
                .padding(.bottom, Theme.Space.sm)
            }
            // Resolve permissions before mounting a list and starting its request.
            if let selected = kinds.contains(kind) ? kind : kinds.first {
                switch selected {
                case .receipts: ReceiptsListView()
                case .payments: SupplierPaymentsListView()
                }
            }
        }
    }
}

private struct ReceiptsListView: View {
    @EnvironmentObject private var auth: AuthStore

    @State private var items: [CustomerReceipt] = []
    @State private var total = 0
    @State private var loaded = false
    @State private var loadingMore = false
    @State private var loadedPage = 1
    @State private var errorMessage: String?
    @State private var openId: String?

    private let pageSize = 50

    var body: some View {
        Group {
            if !loaded {
                LoadingView(label: "Loading...")
            } else if let errorMessage, items.isEmpty {
                RetryView(message: errorMessage) { Task { await reload() } }
            } else if items.isEmpty {
                EmptyStateView(text: "No receipts yet.")
            } else {
                List(items) { doc in
                    Button {
                        openId = doc.id
                    } label: {
                        documentRow(
                            ref: doc.ref,
                            party: doc.customer?.company?.nilIfBlank ?? doc.customer?.name ?? "—",
                            total: doc.total,
                            lineCount: doc.lineCount,
                            date: doc.createdAt,
                            status: doc.status
                        )
                    }
                    .tint(Theme.text)
                    .onAppear {
                        if doc.id == items.last?.id { Task { await loadMore() } }
                    }
                }
                .listStyle(.plain)
                .refreshable { await reload() }
            }
        }
        .task { if !loaded { await reload() } }
        .sheet(item: Binding(
            get: { openId.map { DocumentSheetTarget(id: $0) } },
            set: { openId = $0?.id }
        )) { target in
            ReceiptDetailSheet(id: target.id, canReverse: auth.canActOrRequest("payments.reverse")) {
                Task { await reload() }
            }
        }
    }

    @MainActor
    private func reload() async {
        errorMessage = nil
        do {
            let page = try await MoneyAPI().receipts(page: 1, pageSize: pageSize)
            items = page.items
            total = page.total
            loadedPage = 1
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load receipts."
        }
        loaded = true
    }

    @MainActor
    private func loadMore() async {
        guard !loadingMore, items.count < total else { return }
        loadingMore = true
        let nextPage = loadedPage + 1
        if let page = try? await MoneyAPI().receipts(page: nextPage, pageSize: pageSize) {
            items.appendNewElements(from: page.items)
            total = page.total
            loadedPage = nextPage
        }
        loadingMore = false
    }
}

private struct DocumentSheetTarget: Identifiable {
    let id: String
}

private func documentRow(ref: String, party: String, total: Double, lineCount: Int, date: String, status: String) -> some View {
    VStack(alignment: .leading, spacing: Theme.Space.xs) {
        AdaptiveStack {
            Text(ref)
                .font(.subheadline)
                .fontWeight(.semibold)
                .monospaced()
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(AppFormat.money(total))
                .font(.subheadline)
                .fontWeight(.semibold)
        }
        AdaptiveStack {
            Text(party)
                .font(.caption)
                .foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("\(lineCount) line\(lineCount == 1 ? "" : "s") · \(AppFormat.shortDate(date))")
                .font(.caption)
                .foregroundStyle(Theme.muted)
            DocStatusBadge(status: status)
        }
    }
    .padding(.vertical, 2)
}

private struct ReceiptDetailSheet: View {
    let id: String
    let canReverse: Bool
    let onChanged: () -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var lang: I18nStore
    @State private var doc: CustomerReceiptDetail?
    @State private var busy = false
    @State private var confirmingReverse = false
    @State private var approvalQueued = false
    @State private var errorMessage: String?

    private var requestOnly: Bool { !auth.has("payments.reverse") }

    var body: some View {
        NavigationStack {
            Group {
                if let doc {
                    List {
                        Section {
                            RowLine(title: "Customer", subtitle: nil, trailing: doc.customer?.company?.nilIfBlank ?? doc.customer?.name ?? "—")
                            RowLine(title: "Total", trailing: AppFormat.money(doc.total))
                            RowLine(title: "Method", trailing: doc.paymentMethod ?? "—")
                            if let reference = doc.reference?.nilIfBlank {
                                RowLine(title: "Reference", trailing: reference)
                            }
                            if let note = doc.note?.nilIfBlank {
                                LabeledContent(lang.accounting("Note", "备注"), value: note)
                            }
                            if let credit = doc.createdStoreCredit, credit > 0 {
                                LabeledContent(lang.accounting("Store credit issued", "存入预存余额"), value: AppFormat.money(credit))
                            }
                            AdaptiveStack {
                                Text("Status").fontWeight(.semibold)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                DocStatusBadge(status: doc.status)
                            }
                        }

                        Section("Lines") {
                            ForEach(doc.lines) { line in
                                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                                    RowLine(
                                        title: line.invoiceRef ?? line.invoiceId,
                                        subtitle: line.paymentMethod,
                                        trailing: AppFormat.money(line.amount)
                                    )
                                    if let planned = line.plannedDepositDate {
                                        LabeledContent(lang.t("payment.plannedDepositDate"), value: AppFormat.calendarDate(planned))
                                            .font(.caption)
                                    }
                                    if line.surchargeAmount > 0 {
                                        LabeledContent(lang.accounting("Fee", "手续费"), value: AppFormat.money(line.surchargeAmount))
                                            .font(.caption)
                                    }
                                }
                            }
                        }

                        if canReverse && doc.status == "POSTED" {
                            Section {
                                Button(requestOnly ? lang.accounting("Request reversal", "申请冲销") : lang.accounting("Reverse receipt", "冲销收据"),
                                       role: .destructive) { confirmingReverse = true }
                                    .disabled(busy)
                            }
                        }

                        if let errorMessage {
                            Section {
                                Text(errorMessage).foregroundStyle(.red).font(.subheadline)
                            }
                        }
                    }
                } else if let errorMessage {
                    RetryView(message: errorMessage) { Task { await load() } }
                } else {
                    LoadingView(label: "Loading...")
                }
            }
            .navigationTitle(doc.map { "Receipt \($0.ref)" } ?? "Receipt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(busy) }
            }
            .alert(requestOnly ? lang.accounting("Request reversal?", "申请冲销？") : lang.accounting("Reverse this receipt?", "冲销此收据？"), isPresented: $confirmingReverse) {
                Button("Cancel", role: .cancel) {}
                Button(requestOnly ? lang.accounting("Request", "申请") : lang.accounting("Reverse", "冲销"), role: .destructive) { Task { await reverse() } }
            } message: {
                if requestOnly {
                    Text(lang.accounting("The receipt stays posted until a manager approves the reversal.", "经主管批准冲销后，收据才会撤销入账。"))
                } else {
                    Text("This reopens the invoices the receipt paid and backs out the cash.")
                }
            }
            .alert("Submitted for approval", isPresented: $approvalQueued) {
                Button("OK") { onChanged(); dismiss() }
            }
        }
        .interactiveDismissDisabled(busy)
        .task { if doc == nil { await load() } }
    }

    @MainActor
    private func load() async {
        do {
            doc = try await MoneyAPI().receipt(id: id)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load the receipt."
        }
    }

    @MainActor
    private func reverse() async {
        guard !busy, canReverse, auth.canActOrRequest("payments.reverse"), doc?.status == "POSTED" else { return }
        busy = true
        errorMessage = nil
        do {
            let result = try await MoneyAPI().reverseReceipt(id: id)
            if result.approvalRequest != nil { approvalQueued = true }
            else { onChanged(); dismiss() }
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not reverse the receipt."
        }
        busy = false
    }
}

private struct SupplierPaymentsListView: View {
    @EnvironmentObject private var auth: AuthStore

    @State private var filter = AccountingRecordFilter(kind: .supplier)
    @State private var generation = 0
    @State private var items: [SupplierPayment] = []
    @State private var total = 0
    @State private var loaded = false
    @State private var loadingMore = false
    @State private var loadedPage = 1
    @State private var errorMessage: String?
    @State private var openId: String?

    private let pageSize = 50

    var body: some View {
        List {
            AccountingRecordControls(filter: filter) { newFilter in
                guard filter != newFilter else { return }
                filter = newFilter
                items = []
                loaded = false
                Task { await reload() }
            }
            if !loaded {
                LoadingView(label: "Loading...")
            } else {
                if let errorMessage {
                    RetryView(message: errorMessage) { Task { await reload() } }
                } else if items.isEmpty {
                    EmptyStateView(text: "No matching supplier payments.")
                }
                ForEach(items) { doc in
                    Button {
                        openId = doc.id
                    } label: {
                        documentRow(
                            ref: doc.ref,
                            party: doc.vendor ?? "—",
                            total: doc.total,
                            lineCount: doc.lineCount,
                            date: doc.paidAt,
                            status: doc.status
                        )
                    }
                    .tint(Theme.text)
                    .onAppear {
                        if doc.id == items.last?.id { Task { await loadMore() } }
                    }
                }
            }
        }
        .listStyle(.plain)
        .refreshable { await reload() }
        .task { if !loaded { await reload() } }
        .sheet(item: Binding(
            get: { openId.map { DocumentSheetTarget(id: $0) } },
            set: { openId = $0?.id }
        )) { target in
            SupplierPaymentDetailSheet(id: target.id, canReverse: auth.canActOrRequest("payables.pay")) {
                Task { await reload() }
            }
        }
    }

    @MainActor
    private func reload() async {
        generation += 1
        let request = generation
        loadingMore = true
        errorMessage = nil
        do {
            let page = try await filter.load(SupplierPayment.self, page: 1, size: pageSize)
            guard request == generation else { return }
            items = page.items
            total = page.total
            loadedPage = 1
        } catch {
            guard request == generation else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load supplier payments."
        }
        loadingMore = false
        loaded = true
    }

    @MainActor
    private func loadMore() async {
        guard !loadingMore, items.count < total else { return }
        loadingMore = true
        let nextPage = loadedPage + 1
        let request = generation
        do {
            let page = try await filter.load(SupplierPayment.self, page: nextPage, size: pageSize)
            guard request == generation else { return }
            items.appendNewElements(from: page.items)
            total = page.total
            loadedPage = nextPage
        } catch {
            guard request == generation else { return }
            errorMessage = error.localizedDescription
        }
        loadingMore = false
    }
}

struct SupplierPaymentDetailSheet: View {
    let id: String
    let canReverse: Bool
    let onChanged: () -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var lang: I18nStore
    @State private var showDocuments = false
    @State private var doc: SupplierPaymentDetail?
    @State private var busy = false
    @State private var confirmingReverse = false
    @State private var approvalQueued = false
    @State private var errorMessage: String?

    private var requestOnly: Bool { !auth.has("payables.pay") }

    var body: some View {
        NavigationStack {
            Group {
                if let doc {
                    List {
                        Section {
                            RowLine(title: "Vendor", trailing: doc.vendor ?? "—")
                            RowLine(title: "Total", trailing: AppFormat.money(doc.total))
                            RowLine(
                                title: "Paid from",
                                trailing: doc.fundingAccount.map { "\($0.name) (\($0.code))" } ?? "Bank Account (1020)"
                            )
                            if let reference = doc.reference?.nilIfBlank {
                                RowLine(title: "Reference", trailing: reference)
                            }
                            AdaptiveStack {
                                Text("Status").fontWeight(.semibold)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                DocStatusBadge(status: doc.status)
                            }
                        }

                        if AccountingDocumentSource.payment(id).canRead(auth) {
                            Button { showDocuments = true } label: {
                                Label("Supporting documents", systemImage: "paperclip")
                            }
                            .sheet(isPresented: $showDocuments) {
                                AccountingDocuments(source: .payment(id), title: doc.ref)
                            }
                        }

                        Section("Lines") {
                            ForEach(doc.lines) { line in
                                RowLine(
                                    title: prettyCostCategory(line.category),
                                    subtitle: line.container.map { $0.ref ?? $0.id }
                                        ?? line.transfer.map { $0.ref ?? $0.id }
                                        ?? "Source document",
                                    trailing: AppFormat.money(line.amount)
                                )
                            }
                        }

                        if canReverse && doc.status == "POSTED" {
                            Section {
                                Button(requestOnly ? lang.accounting("Request reversal", "申请冲销") : lang.accounting("Reverse payment", "冲销付款"),
                                       role: .destructive) { confirmingReverse = true }
                                    .disabled(busy)
                            }
                        }

                        if let errorMessage {
                            Section {
                                Text(errorMessage).foregroundStyle(.red).font(.subheadline)
                            }
                        }
                    }
                } else if let errorMessage {
                    RetryView(message: errorMessage) { Task { await load() } }
                } else {
                    LoadingView(label: "Loading...")
                }
            }
            .navigationTitle(doc.map { "Payment \($0.ref)" } ?? "Payment")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(busy) }
            }
            .alert(requestOnly ? lang.accounting("Request reversal?", "申请冲销？") : lang.accounting("Reverse this payment?", "冲销此付款？"), isPresented: $confirmingReverse) {
                Button("Cancel", role: .cancel) {}
                Button(requestOnly ? lang.accounting("Request", "申请") : lang.accounting("Reverse", "冲销"), role: .destructive) { Task { await reverse() } }
            } message: {
                if requestOnly {
                    Text(lang.accounting("The payment stays posted until a manager approves the reversal.", "经主管批准冲销后，付款才会撤销入账。"))
                } else {
                    Text("This reopens the supplier costs and returns the cash to the funding account.")
                }
            }
            .alert("Submitted for approval", isPresented: $approvalQueued) {
                Button("OK") { onChanged(); dismiss() }
            }
        }
        .interactiveDismissDisabled(busy)
        .task { if doc == nil { await load() } }
    }

    @MainActor
    private func load() async {
        do {
            doc = try await MoneyAPI().supplierPayment(id: id)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load the payment."
        }
    }

    @MainActor
    private func reverse() async {
        guard !busy, canReverse, auth.canActOrRequest("payables.pay"), doc?.status == "POSTED" else { return }
        busy = true
        errorMessage = nil
        do {
            let result = try await MoneyAPI().reverseSupplierPayment(id: id)
            if result.approvalRequest != nil {
                approvalQueued = true
            } else {
                onChanged()
                dismiss()
            }
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not reverse the payment."
        }
        busy = false
    }
}

// MARK: - Accounting (P&L / trial balance / journal)

/// Recreate finance content and its sheets when its authorization changes.
/// In-flight work from the previous scope can only update discarded view state.
struct FinanceReadScope: Hashable {
    let session: AppSessionIdentity
    let canReadSales: Bool
    let canManage: Bool

    @MainActor init(_ auth: AuthStore) {
        session = AppSessionIdentity(auth)
        canReadSales = auth.has("sales.viewAll")
        canManage = auth.has("accounting.manage")
    }
}

struct AccountingNativeView: View {
    enum Tab: String, CaseIterable {
        case pnl = "P&L"
        case accounts = "Accounts"
        case journal = "Journal"

        static func available(canReadSales: Bool) -> [Self] {
            canReadSales ? allCases : [.accounts]
        }
    }

    @EnvironmentObject private var auth: AuthStore

    var body: some View {
        if auth.has("accounting.view") {
            LedgerScopeView { _ in
                AccountingContentView(canReadSales: auth.has("sales.viewAll"))
            }.id(FinanceReadScope(auth))
        }
    }
}

private struct AccountingContentView: View {
    @Environment(\.ledgerFilter) private var ledger
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var lang: I18nStore
    typealias Tab = AccountingNativeView.Tab
    let canReadSales: Bool
    @State private var tab: Tab = .pnl

    private var tabs: [Tab] { Tab.available(canReadSales: canReadSales) }
    private var selection: Binding<Tab> {
        Binding(get: { tabs.contains(tab) ? tab : .accounts }, set: { tab = $0 })
    }

    var body: some View {
        VStack(spacing: 0) {
            SectionTabs("Section", selection: selection, options: tabs, label: \.rawValue)
                .padding(.horizontal, Theme.Space.lg)
                .padding(.bottom, Theme.Space.sm)

            switch selection.wrappedValue {
            case .pnl: PnlTabView()
            case .accounts: TrialBalanceTabView()
            case .journal: JournalTabView()
            }
        }
        .background(Theme.background)
        .toolbar {
            if auth.administersLedger && auth.user?.warehouseScope != nil {
                ToolbarItem(placement: .secondaryAction) {
                    NavigationLink(lang.accounting("Warehouse accounts", "仓库资产账户")) {
                        WarehouseAccountsScreen(warehouseID: ledger.warehouseID)
                    }
                }
                ToolbarItem(placement: .secondaryAction) {
                    NavigationLink(lang.accounting("Payment accounts", "仓库收款账户")) {
                        PaymentAccountsScreen(warehouseID: ledger.warehouseID)
                    }
                }
            }
        }
    }
}

private struct PnlRequestKey: Hashable {
    let from: String
    let to: String
}

private struct PnlTabView: View {
    @Environment(\.ledgerFilter) private var ledger
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @State private var from = FinanceDay.monthStart
    @State private var to = Date()
    @State private var report: (period: PnlRequestKey, values: Pnl)?
    @State private var activeRequest: UUID?
    @State private var errorMessage: String?

    private var requestKey: PnlRequestKey {
        PnlRequestKey(from: FinanceDay.string(from), to: FinanceDay.string(to))
    }

    var body: some View {
        List {
            Section {
                AdaptiveDatePicker("Start date", selection: $from, displayedComponents: .date)
                AdaptiveDatePicker("End date", selection: $to, displayedComponents: .date)
            }

            if let errorMessage {
                Section {
                    Text(errorMessage).foregroundStyle(.red).font(.subheadline)
                }
            }

            if let report, report.period == requestKey {
                let pnl = report.values
                if ledger.company && !ledger.sites.isEmpty {
                    NavigationLink(i18n.accounting("Compare warehouses", "仓库对比")) {
                        WarehouseProfitComparison(sites: ledger.sites, from: requestKey.from, to: requestKey.to)
                    }
                }
                pnlSection(rows: pnl.revenue, total: pnl.revenueTotal, positive: true)
                pnlSection(rows: pnl.expenses, total: pnl.expensesTotal, positive: false)

                Section {
                    AdaptiveStack {
                        Text(i18n.t("accounting.netIncome"))
                            .fontWeight(.bold)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(AppFormat.money(pnl.netIncome))
                            .fontWeight(.bold)
                            .foregroundStyle(pnl.netIncome >= 0 ? Color.green : Color.red)
                    }
                }
            } else if activeRequest != nil {
                Section {
                    HStack {
                        ProgressView()
                        Text("Loading...").foregroundStyle(Theme.muted)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { await load(requestKey) }
        .task(id: requestKey) { await load(requestKey) }
    }

    private func pnlSection(rows: [Pnl.Line], total: Double, positive: Bool) -> some View {
        Section(i18n.t(positive ? "accounting.revenue" : "accounting.expenses")) {
            if rows.isEmpty {
                Text("No activity in this period.")
                    .foregroundStyle(Theme.muted)
            }
            ForEach(rows, id: \.code) { row in
                RowLine(title: row.name, subtitle: row.code, trailing: AppFormat.money(row.total))
            }
            AdaptiveStack {
                Text(i18n.t(positive ? "accounting.totalRevenue" : "accounting.totalExpenses"))
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(AppFormat.money(total))
                    .fontWeight(.semibold)
                    .foregroundStyle(positive ? Color.green : Theme.text)
            }
        }
    }

    @MainActor
    private func load(_ key: PnlRequestKey) async {
        guard key == requestKey, !Task.isCancelled, auth.has("accounting.view"), auth.has("sales.viewAll") else { return }
        guard key.from <= key.to else {
            activeRequest = nil
            errorMessage = i18n.t("salesList.rangeInvalid")
            return
        }
        let session = AppSessionIdentity(auth)
        let request = UUID()
        activeRequest = request
        defer { if activeRequest == request { activeRequest = nil } }
        errorMessage = nil
        do {
            let loaded = try await AccountingAPI(warehouseID: ledger.warehouseID).pnl(from: key.from, to: key.to)
            guard activeRequest == request, key == requestKey, !Task.isCancelled, session.isCurrent(auth),
                  auth.has("sales.viewAll") else { return }
            report = (key, loaded)
        } catch {
            guard activeRequest == request, key == requestKey, !Task.isCancelled, session.isCurrent(auth),
                  auth.has("sales.viewAll"), !isFinanceRequestCancellation(error) else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load the P&L."
        }
    }
}

private struct TrialBalanceTabView: View {
    @Environment(\.ledgerFilter) private var ledger
    @EnvironmentObject private var auth: AuthStore
    @State private var selected: CashAccount?

    var body: some View {
        AsyncContentView(load: AccountingAPI(warehouseID: ledger.warehouseID).accounts) { accounts in
            List(accounts) { account in
                let row = RowLine(
                    title: "\(account.code) · \(account.name)",
                    subtitle: ([account.type] + (account.warehouseAccess ?? []).map(\.code)).joined(separator: " · "),
                    trailing: AppFormat.money(account.balance)
                )
                if auth.has("sales.viewAll") {
                    Button {
                        selected = CashAccount(id: account.id, code: account.code, name: account.name,
                                               type: account.type, balance: account.balance)
                    } label: { row }
                } else {
                    row
                }
            }.listStyle(.plain)
        }
        .workbookExport(.trialBalance)
        .sheet(item: $selected) { account in
            if auth.has("sales.viewAll") { AccountHistorySheet(account: account, cash: false) }
        }
    }
}

/// Resolve a journal entry's ref (type + id) to the in-app route for the source
/// transaction, or nil when it has no native detail screen.
func journalRefRoute(refType: String?, refId: String?) -> AppRoute? {
    guard let refType, let refId, let id = String(refId.prefix(while: { $0 != ":" })).nilIfBlank,
          !id.contains("/"), id != ".", id != ".." else { return nil }
    let type = refType.hasPrefix("reversal:") ? String(refType.dropFirst("reversal:".count)) : refType
    if type.hasPrefix("sale") { return .saleDetail(id) }
    if type == "Container" || type.hasPrefix("container") { return .containerDetail(id) }
    if type == "inventory-count" { return .inventoryCountDetail(id) }
    if type == "stock-transfer" { return .transferDetail(id) }
    return nil
}

/// A journal reference may identify a payment or adjustment. Only follow a
/// sale link the server has resolved and authorized for the current user.
func journalRefRoute(refType: String?, refId: String?, saleId: String?) -> AppRoute? {
    if let sale = saleId?.nilIfBlank, !sale.contains("/"), !sale.contains(":"), sale != ".", sale != ".." {
        return .saleDetail(sale)
    }
    guard let route = journalRefRoute(refType: refType, refId: refId) else { return nil }
    if case .saleDetail = route { return nil }
    return route
}

private struct JournalTabView: View {
    @Environment(\.ledgerFilter) private var ledger
    @EnvironmentObject private var auth: AuthStore
    @State private var items: [JournalEntry] = []
    @State private var total = 0
    @State private var loaded = false
    @State private var loadingMore = false
    @State private var loadedPage = 1
    @State private var errorMessage: String?

    private let pageSize = 25

    var body: some View {
        Group {
            if !loaded {
                LoadingView(label: "Loading...")
            } else if let errorMessage, items.isEmpty {
                RetryView(message: errorMessage) { Task { await reload() } }
            } else if items.isEmpty {
                EmptyStateView(text: "No journal entries yet.")
            } else {
                List(items) { entry in
                    JournalEntryRow(entry: entry)
                        .onAppear {
                            if entry.id == items.last?.id { Task { await loadMore() } }
                        }
                }
                .listStyle(.plain)
                .refreshable { await reload() }
            }
        }
        .task { if !loaded { await reload() } }
    }

    @MainActor
    private func reload() async {
        guard auth.has("accounting.view"), auth.has("sales.viewAll") else { return }
        let session = AppSessionIdentity(auth)
        errorMessage = nil
        do {
            let page = try await AccountingAPI(warehouseID: ledger.warehouseID).journal(page: 1, pageSize: pageSize)
            guard !Task.isCancelled, session.isCurrent(auth), auth.has("sales.viewAll") else { return }
            items = page.items
            total = page.total
            loadedPage = 1
        } catch {
            guard !Task.isCancelled, session.isCurrent(auth), auth.has("sales.viewAll") else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load the journal."
        }
        loaded = true
    }

    @MainActor
    private func loadMore() async {
        guard auth.has("accounting.view"), auth.has("sales.viewAll"),
              !loadingMore, items.count < total else { return }
        let session = AppSessionIdentity(auth)
        loadingMore = true
        let nextPage = loadedPage + 1
        if let page = try? await AccountingAPI(warehouseID: ledger.warehouseID).journal(page: nextPage, pageSize: pageSize) {
            guard !Task.isCancelled, session.isCurrent(auth), auth.has("sales.viewAll") else { return }
            items.appendNewElements(from: page.items)
            total = page.total
            loadedPage = nextPage
        }
        loadingMore = false
    }
}

private struct JournalEntryRow: View {
    let entry: JournalEntry

    private var isReversal: Bool { entry.refType?.hasPrefix("reversal:") == true }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            AdaptiveStack {
                Text(AppFormat.shortDate(entry.date))
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if isReversal {
                    Text("REVERSAL")
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .foregroundStyle(.orange)
                }
            }

            if let route = journalRefRoute(refType: entry.refType, refId: entry.refId, saleId: entry.saleId) {
                NavigationLink(value: route) {
                    Text(entry.memo ?? "—")
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundStyle(Theme.primary)
                }
                .buttonStyle(.plain)
            } else {
                Text(entry.memo ?? "—")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.text)
            }

            ForEach(entry.lines) { line in
                AdaptiveStack {
                    Text([line.warehouse?.code, "\(line.account.code) \(line.account.name)"].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let debit = Double(line.debit), debit > 0 {
                        Text("−\(AppFormat.money(debit))")
                            .font(.caption)
                            .fontWeight(.medium)
                            .foregroundStyle(.red)
                    }
                    if let credit = Double(line.credit), credit > 0 {
                        Text("+\(AppFormat.money(credit))")
                            .font(.caption)
                            .fontWeight(.medium)
                            .foregroundStyle(.green)
                    }
                }
            }
        }
        .padding(.vertical, Theme.Space.xs)
    }
}

// MARK: - Cash accounts

/// Only transfer evidence requires global sales access; the other cash panels
/// use the accounting grant independently.
struct CashAccountsSnapshot {
    let accounts: Result<[CashAccount], Error>
    let transfers: Result<Paged<CashTransfer>, Error>?
    let expenses: Result<Paged<ExpensePayment>, Error>
    let methods: Result<Paged<PaymentMethod>, Error>

    static func load(
        canReadSales: Bool, pageSize: Int = 30, api: CashAccountsAPI = .init(), company: Bool = true,
        transferFilter: AccountingRecordFilter = .init(kind: .transfers),
        expenseFilter: AccountingRecordFilter = .init(kind: .expenses)
    ) async -> Self {
        if !company || api.warehouseID != nil {
            let accounts = await financeResult { try await api.list() }
            return Self(accounts: accounts, transfers: nil,
                        expenses: .success(.init(items: [], total: 0, page: 1, pageSize: pageSize)),
                        methods: .success(.init(items: [], total: 0, page: 1, pageSize: pageSize)))
        }
        async let accounts = financeResult { try await api.list() }
        async let transfers: Result<Paged<CashTransfer>, Error>? = canReadSales
            ? await financeResult { try await transferFilter.load(CashTransfer.self, page: 1, size: pageSize, client: api.client) } : nil
        async let expenses = financeResult { try await expenseFilter.load(ExpensePayment.self, page: 1, size: pageSize, client: api.client) }
        async let methods = financeResult { try await api.methodsPaged(page: 1, pageSize: pageSize) }
        return await Self(accounts: accounts, transfers: transfers, expenses: expenses, methods: methods)
    }
}

struct CashAccountsNativeView: View {
    @EnvironmentObject private var auth: AuthStore

    enum Tab: String, CaseIterable {
        case transfers = "Transfers"
        case expenses = "Expenses"
        case methods = "Payment Methods"

        static func available(canReadSales: Bool) -> [Self] {
            canReadSales ? allCases : [.expenses, .methods]
        }
    }

    var body: some View {
        if auth.has("accounting.view") {
            LedgerScopeView { _ in
                CashAccountsContentView(scope: FinanceReadScope(auth))
            }.id(FinanceReadScope(auth))
        }
    }
}

private struct CashAccountsContentView: View {
    @Environment(\.ledgerFilter) private var ledger
    typealias Tab = CashAccountsNativeView.Tab
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    let scope: FinanceReadScope

    @State private var accounts: [CashAccount] = []
    @State private var tab: Tab = .transfers
    @State private var loaded = false
    @State private var errorMessage: String?

    @State private var showingAddAccount = false
    @State private var loadGeneration = 0
    @State private var refreshing = false
    @State private var showingTransfer = false
    @State private var showingExpense = false
    @State private var showingAddMethod = false
    @State private var historyAccount: CashAccount?
    @State private var accountSearch = ""
    @State private var selectedTransfer: CashTransfer?
    @State private var receiptsExpense: ExpensePayment?
    @State private var reverseTransferTarget: CashTransfer?
    @State private var reverseExpenseTarget: ExpensePayment?
    @State private var deleteMethodTarget: PaymentMethod?
    @State private var editingMethod: PaymentMethod?

    @State private var transferFilter = AccountingRecordFilter(kind: .transfers)
    @State private var expenseFilter = AccountingRecordFilter(kind: .expenses)

    // Independent infinite-scroll pagination state per tab.
    @State private var transfers: [CashTransfer] = []
    @State private var transfersTotal = 0
    @State private var transfersPage = 0
    @State private var transfersLoadingMore = false

    @State private var expenses: [ExpensePayment] = []
    @State private var expensesTotal = 0
    @State private var expensesPage = 0
    @State private var expensesLoadingMore = false

    @State private var methods: [PaymentMethod] = []
    @State private var methodsTotal = 0
    @State private var methodsPage = 0
    @State private var methodsLoadingMore = false

    private let pageSize = 30

    @State private var accessAccount: CashAccount?
    private var canManage: Bool {
        auth.has("accounting.manage") && !auth.isLocal && auth.user?.isDemo != true && ledger.active
    }
    private var canRecordExpense: Bool {
        canManage || (auth.isLocal && auth.localWarehouseID != nil && auth.localWarehouseCode != nil &&
                      auth.user?.isDemo != true && auth.has("accounting.recordLocalExpense"))
    }
    private var canReadSales: Bool { auth.has("sales.viewAll") }
    private var isCurrent: Bool { scope == FinanceReadScope(auth) && !Task.isCancelled }
    private var tabs: [Tab] { Tab.available(canReadSales: canReadSales) }
    private var selection: Binding<Tab> {
        Binding(get: { tabs.contains(tab) ? tab : .expenses }, set: { tab = $0 })
    }
    private var balanceFilter: CashBalanceFilter { CashBalanceFilter(accountSearch) }

    var body: some View {
        Group {
            if !loaded {
                LoadingView(label: "Loading...")
            } else if let errorMessage, accounts.isEmpty {
                RetryView(message: errorMessage) { Task { await load() } }
            } else {
                content
            }
        }
        .background(Theme.background)
        .task { if !loaded { await load() } }
        .toolbar {
            if canRecordExpense {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if auth.administersLedger && ledger.active {
                            Button { showingAddAccount = true } label: { Label(i18n.t("accounting.cash.addAccount"), systemImage: "building.columns") }
                        }
                        if canManage && canReadSales {
                            Button { showingTransfer = true } label: { Label("Transfer funds", systemImage: "arrow.left.arrow.right") }
                        }
                        Button { showingExpense = true } label: { Label("Record expense", systemImage: "minus.circle") }
                        if canManage && ledger.company {
                            Button { showingAddMethod = true } label: { Label("Add payment method", systemImage: "creditcard") }
                        }
                    } label: {
                        Label(i18n.t("common.actions"), systemImage: "plus")
                    }
                }
            }
        }
        .workbookExport(.cashBalances(balanceFilter))
        .sheet(item: $accessAccount) { account in
            if auth.administersLedger { CashAccessSheet(account: account) { Task { await load() } } }
        }
        .sheet(isPresented: $showingAddAccount) {
            AddCashAccountSheet { account in
                loadGeneration += 1
                refreshing = false
                if ledger.company {
                    accounts.removeAll { $0.id == account.id }
                    accounts.append(account)
                    accounts.sort { $0.code < $1.code }
                }
                Task { await load() }
            }
        }
        .sheet(isPresented: $showingTransfer) {
            if canReadSales {
                TransferFundsSheet(accounts: accounts) { Task { await load() } }
            }
        }
        .sheet(isPresented: $showingExpense) {
            RecordExpenseSheet(accounts: accounts) { Task { await load() } }
        }
        .sheet(isPresented: $showingAddMethod) {
            AddPaymentMethodSheet(accounts: accounts) { Task { await load() } }
        }
        .sheet(item: $editingMethod) { method in
            AddPaymentMethodSheet(accounts: accounts, editing: method) { Task { await load() } }
        }
        .sheet(item: $historyAccount) { account in
            if canReadSales { AccountHistorySheet(account: account) }
        }
        .sheet(item: $selectedTransfer) { transfer in
            if canReadSales { CheckTransferDetailSheet(summary: transfer) }
        }
        .sheet(item: $receiptsExpense) { expense in
            ExpenseReceiptsSheet(expense: expense, canManage: canManage) { Task { await load() } }
        }
        .alert("Reverse this transfer?", isPresented: Binding(
            get: { reverseTransferTarget != nil },
            set: { if !$0 { reverseTransferTarget = nil } }
        )) {
            Button("Cancel", role: .cancel) { reverseTransferTarget = nil }
            Button("Reverse", role: .destructive) { Task { await reverseTransfer() } }
        } message: {
            Text("This cannot be undone.")
        }
        .alert("Reverse this expense?", isPresented: Binding(
            get: { reverseExpenseTarget != nil },
            set: { if !$0 { reverseExpenseTarget = nil } }
        )) {
            Button("Cancel", role: .cancel) { reverseExpenseTarget = nil }
            Button("Reverse", role: .destructive) { Task { await reverseExpense() } }
        } message: {
            Text("The money is returned to the account it was paid from.")
        }
        .alert("Delete payment method?", isPresented: Binding(
            get: { deleteMethodTarget != nil },
            set: { if !$0 { deleteMethodTarget = nil } }
        )) {
            Button("Cancel", role: .cancel) { deleteMethodTarget = nil }
            Button("Delete", role: .destructive) { Task { await deleteMethod() } }
        } message: {
            Text("\"\(deleteMethodTarget?.name ?? "")\" is removed permanently. Methods with recorded payments can't be deleted.")
        }
    }

    private var content: some View {
        List {
            if let errorMessage {
                Section {
                    Text(errorMessage).foregroundStyle(.red).font(.subheadline)
                    Button("Retry") { Task { await load() } }.disabled(refreshing)
                }
            }

            Section("Balances") {
                let visible = balanceFilter.matching(accounts)
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted)
                    TextField(i18n.accounting("Search accounts", "搜索账户"), text: $accountSearch)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    if !accountSearch.isEmpty {
                        Button { accountSearch = "" } label: {
                            Label(i18n.accounting("Clear search", "清空搜索"), systemImage: "xmark.circle.fill")
                                .labelStyle(.iconOnly).frame(width: 44, height: 44)
                        }.buttonStyle(.borderless)
                    }
                }.frame(minHeight: 44)
                if !balanceFilter.valid {
                    Text(i18n.accounting("Limit your search to 200 characters.", "搜索文字最多 200 个字符。")).foregroundStyle(.red)
                } else if visible.isEmpty && !balanceFilter.search.isEmpty {
                    Text(i18n.accounting("No matching accounts.", "没有符合条件的账户。")).foregroundStyle(Theme.muted)
                }
                ForEach(visible) { account in
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        if canReadSales {
                            Button { historyAccount = account } label: { accountRow(account) }.buttonStyle(.plain)
                        } else {
                            accountRow(account)
                        }
                        if let access = account.warehouseAccess {
                            let codes = access.map(\.code).joined(separator: ", ")
                            let status = codes.nilIfBlank ?? i18n.accounting("Company only", "仅限公司")
                            if auth.administersLedger {
                                Button { accessAccount = account } label: {
                                    Label(status, systemImage: "building.2").font(.subheadline).frame(minHeight: 36)
                                }.buttonStyle(.borderless)
                            } else { Text(status).font(.caption).foregroundStyle(Theme.muted) }
                        }
                        if account.cashReadOnly == true { Text(i18n.accounting("History only", "仅历史记录")).font(.caption) }
                    }
                }
                AdaptiveStack {
                    Text(balanceFilter.search.isEmpty ? i18n.t("accounting.cash.totalCashPosition") : i18n.accounting("Filtered balance", "筛选账户余额合计"))
                        .fontWeight(.bold)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(AppFormat.money(visible.reduce(0.0) { $0 + $1.balance }))
                        .fontWeight(.bold)
                }
            }

            if ledger.company {
                Section {
                    SectionTabs("Category", selection: selection, options: tabs, label: \.rawValue)
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)

                switch selection.wrappedValue {
                case .transfers:
                    transfersSection
                case .expenses:
                    expensesSection
                case .methods:
                    methodsSection
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { await load() }
    }

    private func accountRow(_ account: CashAccount) -> some View {
        AdaptiveStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(account.name)
                    .font(.body)
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.text)
                Text(account.code)
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
                    .monospaced()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                Text(AppFormat.money(account.balance))
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(account.balance >= 0 ? Color.green : Color.red)
                if canReadSales {
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(Theme.muted)
                }
            }
        }
    }

    private func transferDetails(_ transfer: CashTransfer) -> String {
        var details = [AppFormat.shortDate(transfer.createdAt)]
        let checks = transfer.counts.depositChecks
        if checks > 0 { details.append("\(checks) check\(checks == 1 ? "" : "s")") }
        if let fee = Double(transfer.fee), fee > 0 { details.append("fee \(AppFormat.money(fee))") }
        if let reference = transfer.reference?.nilIfBlank { details.append(reference) }
        if let note = transfer.note?.nilIfBlank { details.append(note) }
        return details.joined(separator: " · ")
    }

    private func expenseDetails(_ expense: ExpensePayment) -> String {
        var details = [AppFormat.shortDate(expense.date)]
        if let payee = expense.payee?.nilIfBlank { details.append(payee) }
        details.append("\(expense.paidFromCode) · \(expense.paidFromName)")
        if let reference = expense.reference?.nilIfBlank { details.append(reference) }
        if let note = expense.note?.nilIfBlank { details.append(note) }
        let count = expense.receiptCount
        details.append(count > 0 ? "\(count) receipt\(count == 1 ? "" : "s")" : "No receipts")
        return details.joined(separator: " · ")
    }

    private func transferRow(_ transfer: CashTransfer) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            AdaptiveStack {
                Text(transfer.ref)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if transfer.reversedAt != nil {
                    Text("REVERSED")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.red)
                }
                Text(AppFormat.money(transfer.amount))
                    .font(.subheadline)
                    .fontWeight(.semibold)
            }
            Text("\(transfer.fromAccount.name) → \(transfer.toAccount.name)")
                .font(.caption)
                .foregroundStyle(Theme.muted)
            Text(transferDetails(transfer))
                .font(.caption)
                .foregroundStyle(Theme.muted)
        }
    }

    private var transfersSection: some View {
        Section("Transfer history") {
            AccountingRecordControls(filter: transferFilter, accounts: accounts) { newFilter in
                guard newFilter != transferFilter else { return }
                transferFilter = newFilter
                transfers = []
                transfersPage = 0
                transfersTotal = 0
                Task { await load() }
            }
            if transfers.isEmpty && !loaded {
                Text("Loading...").foregroundStyle(Theme.muted)
            } else if transfers.isEmpty {
                Text("No transfers yet.").foregroundStyle(Theme.muted)
            }
            ForEach(transfers) { transfer in
                Button { selectedTransfer = transfer } label: {
                    HStack(alignment: .center, spacing: Theme.Space.sm) {
                        transferRow(transfer)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.muted)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(i18n.t("accounting.cash.transferDetailTitle"))
                .swipeActions {
                    if canReadSales && canManage && transfer.reversedAt == nil {
                        Button("Reverse", role: .destructive) { reverseTransferTarget = transfer }
                    }
                }
                .opacity(transfer.reversedAt == nil ? 1 : 0.55)
                .onAppear {
                    if transfer.id == transfers.last?.id { Task { await loadMoreTransfers() } }
                }
            }
            if transfersLoadingMore {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
            }
        }
    }

    private var expensesSection: some View {
        Section("Operating expenses") {
            AccountingRecordControls(filter: expenseFilter, accounts: accounts) { newFilter in
                guard newFilter != expenseFilter else { return }
                expenseFilter = newFilter
                expenses = []
                expensesPage = 0
                expensesTotal = 0
                Task { await load() }
            }
            if expenses.isEmpty && !loaded {
                Text("Loading...").foregroundStyle(Theme.muted)
            } else if expenses.isEmpty {
                Text("No expenses recorded.").foregroundStyle(Theme.muted)
            }
            ForEach(expenses) { expense in
                Button {
                    receiptsExpense = expense
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        AdaptiveStack {
                            Text("\(expense.expenseCode) \(expense.expenseName)")
                                .font(.subheadline)
                                .fontWeight(.semibold)
                                .foregroundStyle(Theme.text)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(AppFormat.money(expense.amount))
                                .font(.subheadline)
                                .fontWeight(.semibold)
                                .foregroundStyle(Theme.text)
                        }
                        Text(expenseDetails(expense))
                            .font(.caption)
                            .foregroundStyle(Theme.muted)
                    }
                }
                .swipeActions {
                    if canManage {
                        Button("Reverse", role: .destructive) { reverseExpenseTarget = expense }
                    }
                }
                .onAppear {
                    if expense.id == expenses.last?.id { Task { await loadMoreExpenses() } }
                }
            }
            if expensesLoadingMore {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
            }
        }
    }

    private var methodsSection: some View {
        Section("Payment methods") {
            if methods.isEmpty && !loaded {
                Text("Loading...").foregroundStyle(Theme.muted)
            } else if methods.isEmpty {
                Text("No payment methods.").foregroundStyle(Theme.muted)
            }
            ForEach(methods) { method in
                AdaptiveStack {
                    Button {
                        if canManage {
                            editingMethod = method
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(method.name)
                                .font(.subheadline)
                                .fontWeight(.semibold)
                                .foregroundStyle(Theme.text)
                            Text("\(method.account.code) \(method.account.name)\(feeLabel(method))")
                                .font(.caption)
                                .foregroundStyle(Theme.muted)
                            if let payout = method.payoutAccount {
                                Text("Pays out to \(payout.code) \(payout.name)")
                                    .font(.caption2)
                                    .foregroundStyle(Theme.muted)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "pencil")
                            .font(.caption)
                            .foregroundStyle(Theme.muted)
                    }
                    .buttonStyle(.borderless)
                    .disabled(!canManage)

                    if canManage {
                        Button {
                            Task { await toggleMethod(method) }
                        } label: {
                            Text(method.isActive ? "Active" : "Off")
                                .font(.caption)
                                .fontWeight(.semibold)
                                .foregroundStyle(method.isActive ? Theme.primary : Theme.muted)
                        }
                        .buttonStyle(.borderless)
                    } else {
                        Text(method.isActive ? "Active" : "Off")
                            .font(.caption)
                            .foregroundStyle(method.isActive ? Theme.primary : Theme.muted)
                    }
                }
                .swipeActions {
                    if canManage {
                        Button("Delete", role: .destructive) { deleteMethodTarget = method }
                    }
                }
                .onAppear {
                    if method.id == methods.last?.id { Task { await loadMoreMethods() } }
                }
            }
            if methodsLoadingMore {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
            }
        }
    }

    private func feeLabel(_ method: PaymentMethod) -> String {
        guard let rate = method.feeRate.flatMap(Double.init), rate > 0 else { return "" }
        return String(format: " · %.2f%% fee", rate * 100)
    }

    @MainActor
    private func load() async {
        guard isCurrent else { return }
        loadGeneration += 1
        let generation = loadGeneration
        refreshing = true
        transfersLoadingMore = false
        expensesLoadingMore = false
        methodsLoadingMore = false
        errorMessage = nil
        defer { if generation == loadGeneration { refreshing = false; loaded = true } }
        let snapshot = await CashAccountsSnapshot.load(
            canReadSales: canReadSales, pageSize: pageSize,
            api: CashAccountsAPI(warehouseID: ledger.warehouseID), company: ledger.company,
            transferFilter: transferFilter, expenseFilter: expenseFilter
        )
        guard generation == loadGeneration, isCurrent else { return }
        var failures: [String] = []
        switch snapshot.accounts {
        case .success(let value): accounts = value
        case .failure(let error): failures.append(error.localizedDescription)
        }
        switch snapshot.transfers {
        case .some(.success(let value)):
            transfers = value.items
            transfersTotal = value.total
            transfersPage = 1
        case .some(.failure(let error)): failures.append(error.localizedDescription)
        case .none:
            transfers = []
            transfersTotal = 0
            transfersPage = 0
        }
        switch snapshot.expenses {
        case .success(let value):
            expenses = value.items
            expensesTotal = value.total
            expensesPage = 1
        case .failure(let error): failures.append(error.localizedDescription)
        }
        switch snapshot.methods {
        case .success(let value):
            methods = value.items
            methodsTotal = value.total
            methodsPage = 1
        case .failure(let error): failures.append(error.localizedDescription)
        }
        errorMessage = failures.isEmpty ? nil : failures.joined(separator: "\n")
    }

    @MainActor
    private func loadMoreTransfers() async {
        guard isCurrent, canReadSales, !refreshing, !transfersLoadingMore,
              transfersPage * pageSize < transfersTotal else { return }
        let generation = loadGeneration
        transfersLoadingMore = true
        defer { if generation == loadGeneration { transfersLoadingMore = false } }
        do {
            let page = try await transferFilter.load(CashTransfer.self, page: transfersPage + 1, size: pageSize)
            guard generation == loadGeneration, isCurrent else { return }
            transfers.appendNewElements(from: page.items)
            transfersPage += 1
            transfersTotal = page.total
        } catch {
            guard generation == loadGeneration, isCurrent else { return }
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func loadMoreExpenses() async {
        guard isCurrent, !refreshing, !expensesLoadingMore, expensesPage * pageSize < expensesTotal else { return }
        let generation = loadGeneration
        expensesLoadingMore = true
        defer { if generation == loadGeneration { expensesLoadingMore = false } }
        do {
            let page = try await expenseFilter.load(ExpensePayment.self, page: expensesPage + 1, size: pageSize)
            guard generation == loadGeneration, isCurrent else { return }
            expenses.appendNewElements(from: page.items)
            expensesPage += 1
            expensesTotal = page.total
        } catch {
            guard generation == loadGeneration, isCurrent else { return }
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func loadMoreMethods() async {
        guard isCurrent, !refreshing, !methodsLoadingMore, methodsPage * pageSize < methodsTotal else { return }
        let generation = loadGeneration
        methodsLoadingMore = true
        defer { if generation == loadGeneration { methodsLoadingMore = false } }
        do {
            let page = try await CashAccountsAPI().methodsPaged(page: methodsPage + 1, pageSize: pageSize)
            guard generation == loadGeneration, isCurrent else { return }
            methods.appendNewElements(from: page.items)
            methodsPage += 1
            methodsTotal = page.total
        } catch {
            guard generation == loadGeneration, isCurrent else { return }
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func reverseTransfer() async {
        guard isCurrent, canReadSales, canManage, let target = reverseTransferTarget else { return }
        reverseTransferTarget = nil
        do {
            _ = try await CashAccountsAPI().reverseTransfer(id: target.id)
            guard isCurrent else { return }
            await load()
        } catch {
            guard isCurrent else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not reverse the transfer."
        }
    }

    @MainActor
    private func reverseExpense() async {
        guard isCurrent, canManage, let target = reverseExpenseTarget else { return }
        reverseExpenseTarget = nil
        do {
            _ = try await CashAccountsAPI().reverseExpense(id: target.id)
            guard isCurrent else { return }
            await load()
        } catch {
            guard isCurrent else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not reverse the expense."
        }
    }

    @MainActor
    private func toggleMethod(_ method: PaymentMethod) async {
        guard isCurrent, canManage else { return }
        do {
            _ = try await CashAccountsAPI().updateMethod(id: method.id, body: PaymentMethodPatchInput(isActive: !method.isActive))
            guard isCurrent else { return }
            await load()
        } catch {
            guard isCurrent else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not update the payment method."
        }
    }

    @MainActor
    private func deleteMethod() async {
        guard isCurrent, canManage, let target = deleteMethodTarget else { return }
        deleteMethodTarget = nil
        do {
            _ = try await CashAccountsAPI().deleteMethod(id: target.id)
            guard isCurrent else { return }
            await load()
        } catch {
            guard isCurrent else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not delete the payment method."
        }
    }
}

private struct AccountHistorySheet: View {
    @Environment(\.ledgerFilter) private var ledger
    let account: CashAccount
    var cash = true

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var lang: I18nStore
    @State private var items: [AccountHistory.Item] = []
    @State private var total = 0
    @State private var balance: Double?
    @State private var loaded = false
    @State private var loadingMore = false
    @State private var loadedPage = 1
    @State private var errorMessage: String?

    private let pageSize = 50

    // Money in/out depends on the account's normal side: debit-normal accounts
    // (assets, expenses) grow with debits; credit-normal accounts are reversed.
    private var debitNormal: Bool { account.type == "ASSET" || account.type == "EXPENSE" }

    var body: some View {
        NavigationStack {
            Group {
                if !loaded {
                    LoadingView(label: "Loading...")
                } else if let errorMessage, items.isEmpty {
                    RetryView(message: errorMessage) { Task { await reload() } }
                } else if items.isEmpty {
                    EmptyStateView(text: "No activity on this account yet.")
                } else {
                    List {
                        Section {
                            RowLine(title: "Balance", trailing: AppFormat.money(balance ?? account.balance))
                        }
                        Section {
                            ForEach(items) { item in
                                historyRow(item)
                                    .onAppear {
                                        if item.id == items.last?.id { Task { await loadMore() } }
                                    }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("\(account.code) · \(account.name)")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: AppRoute.self) { route in
                AppRouteDestinationView(route: route)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
        }
        .task { if !loaded { await reload() } }
    }

    private func historyRow(_ item: AccountHistory.Item) -> some View {
        let moneyIn = debitNormal ? item.debit : item.credit
        let moneyOut = debitNormal ? item.credit : item.debit
        return VStack(alignment: .leading, spacing: 2) {
            AdaptiveStack {
                Text(AppFormat.shortDate(item.date))
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if moneyOut > 0 {
                    Text("−\(AppFormat.money(moneyOut))")
                        .font(.subheadline)
                        .fontWeight(.medium)
                        .foregroundStyle(.red)
                }
                if moneyIn > 0 {
                    Text("+\(AppFormat.money(moneyIn))")
                        .font(.subheadline)
                        .fontWeight(.medium)
                        .foregroundStyle(.green)
                }
            }
            Text(item.memo ?? "—")
                .font(.subheadline)
                .foregroundStyle(Theme.text)
            if let code = item.warehouseCode { Text(code).font(.caption).foregroundStyle(Theme.muted) }
            if item.mainCash == true { Text(lang.accounting("Main cash", "主仓现金")).font(.caption) }
            if let route = journalRefRoute(refType: item.refType, refId: item.refId, saleId: item.saleId) {
                NavigationLink(value: route) {
                    Label(lang.accounting("View transaction", "查看交易"), systemImage: "doc.text.magnifyingglass")
                        .font(.subheadline.weight(.medium)).foregroundStyle(Theme.primary)
                }
            }
        }
        .padding(.vertical, 2)
    }

    @MainActor
    private func reload() async {
        guard auth.has("accounting.view"), auth.has("sales.viewAll") else { return }
        let session = AppSessionIdentity(auth)
        errorMessage = nil
        do {
            let page = try await AccountingAPI(warehouseID: ledger.warehouseID).accountHistory(code: account.code, page: 1, pageSize: pageSize, cash: cash)
            guard !Task.isCancelled, session.isCurrent(auth), auth.has("sales.viewAll") else { return }
            items = page.items
            total = page.total
            loadedPage = 1
            balance = page.account.balance
        } catch {
            guard !Task.isCancelled, session.isCurrent(auth), auth.has("sales.viewAll") else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load the account history."
        }
        loaded = true
    }

    @MainActor
    private func loadMore() async {
        guard auth.has("accounting.view"), auth.has("sales.viewAll"),
              !loadingMore, items.count < total else { return }
        let session = AppSessionIdentity(auth)
        loadingMore = true
        let nextPage = loadedPage + 1
        if let page = try? await AccountingAPI(warehouseID: ledger.warehouseID).accountHistory(code: account.code, page: nextPage, pageSize: pageSize, cash: cash) {
            guard !Task.isCancelled, session.isCurrent(auth), auth.has("sales.viewAll") else { return }
            items.appendNewElements(from: page.items)
            total = page.total
            loadedPage = nextPage
        }
        loadingMore = false
    }
}

struct TransferFundsSheet: View {
    @Environment(\.ledgerFilter) private var ledger
    let accounts: [CashAccount]
    let onDone: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var i18n: I18nStore
    @State private var source = CashWarehouseChoice()
    @State private var destination = CashWarehouseChoice()
    @State private var checkLocation: String?
    @State private var settlementKey = UUID().uuidString
    @State private var charges: [String: LedgerSplit.Charges] = [:]
    @State private var fromCode: String
    @State private var toCode: String
    @State private var amount = ""
    @State private var fee = ""
    @State private var reference = ""
    @State private var note = ""
    @State private var checks: UndepositedChecks?
    @State private var checksError: String?
    @State private var checksRequest: UUID?
    private var loadingChecks: Bool { checksRequest != nil }
    @State private var checkedIds = Set<String>()
    @State private var today = CheckDates.string(Date())
    @State private var confirmationFor: CheckDepositDraft?
    @State private var saving = false
    @State private var errorMessage: String?
    @State private var submissionIdentity = FinanceSubmissionIdentity()
    @State private var submissionTask: Task<Void, Never>?
    @AccessibilityFocusState private var warningFocused: Bool

    init(
        accounts: [CashAccount],
        initialFromCode: String? = nil,
        initialToCode: String? = nil,
        onDone: @escaping () -> Void
    ) {
        self.accounts = accounts
        self.onDone = onDone
        let available = accounts.filter { $0.cashReadOnly != true }
        let codes = available.map(\.code)
        func preset(_ code: String?) -> String? {
            guard let code else { return nil }
            return available.first { $0.code == code }?.code ?? available.first { $0.sourceCode == code }?.code ?? code
        }
        _fromCode = State(initialValue: CheckDepositDraft.initialAccountCode(
            preset: preset(initialFromCode), accountCodes: codes, fallbackIndex: 0
        ))
        _toCode = State(initialValue: CheckDepositDraft.initialAccountCode(
            preset: preset(initialToCode), accountCodes: codes, fallbackIndex: 1
        ))
    }

    private var sourceAccounts: [CashAccount] { source.accounts(in: ledger, initial: accounts) }
    private var from: CashAccount? { sourceAccounts.first { $0.code == fromCode } }
    private var isCheckDeposit: Bool { from?.isCheckDrawer == true }
    private var settlementSites: [LedgerSite] { from?.sharedSites ?? [] }
    private var settlement: Bool { !settlementSites.isEmpty }
    private var direct: Bool { !isCheckDeposit && !settlement }
    private var fromID: String? { source.id(ledger) ?? (direct ? from?.postingWarehouse : nil) }
    private var toID: String? { destination.id(ledger) ?? (direct ? to?.postingWarehouse : nil) }
    private var drawerOwner: String? { source.id(ledger) ?? from?.warehouseId }

    private var checkLocations: [String] {
        var seen = Set<String>()
        return (checks?.items ?? []).map { $0.location ?? "" }.filter { seen.insert($0).inserted }
    }
    private var location: String {
        if let drawerOwner {
            return ledger.sites.first(where: { $0.id == drawerOwner })?.code ?? from?.warehouseCode ?? ""
        }
        return checkLocation ?? checkLocations.first ?? ""
    }
    private var eligibleChecks: [UndepositedCheck] {
        (checks?.items ?? []).filter { ($0.location ?? "") == location }
    }
    private var checkedItems: [UndepositedCheck] { eligibleChecks.filter { checkedIds.contains($0.id) } }
    private var destinations: [CashAccount] {
        let options = isCheckDeposit ? sourceAccounts : destination.accounts(in: ledger, initial: accounts)
        return options.filter { account in
            guard !account.isCheckDrawer else { return false }
            if settlement { return account.code == "1020" }
            return !isCheckDeposit || account.acceptsChecks(owner: drawerOwner, location: location)
        }
    }
    private var to: CashAccount? { destinations.first { $0.code == toCode } }
    private var needsSite: Bool {
        direct && ((fromID == nil && from?.needsWarehouse == true) || (toID == nil && to?.needsWarehouse == true))
    }
    private var needsCompany: Bool { settlement && (fromID != nil || toID != nil) }
    private var splits: [LedgerSplit]? {
        guard settlement, let gross = LedgerCurrency.parse(amount), let fees = LedgerCurrency.parse(fee.nilIfBlank ?? "0") else { return nil }
        return LedgerSplit.matching(charges, sites: settlementSites, gross: gross, fees: fees)
    }

    private func resetTransfer() {
        checkedIds = []
        charges = [:]
        confirmationFor = nil
        amount = ""
        fee = ""
        reference = ""
        note = ""
        errorMessage = nil
    }

    private var accountsSection: some View {
        Section {
            CashWarehousePicker(title: i18n.accounting("From warehouse", "转出仓库"), choice: $source) {
                resetTransfer()
                fromCode = ""
                checkLocation = nil
                checks = nil
            }
            FormOptionPicker(title: i18n.t("accounting.cash.fromAccount"), selection: $fromCode,
                             options: sourceAccounts, id: \.code, placeholder: i18n.t("accounting.cash.selectAccount")) {
                "\($0.code) — \($0.name)"
            }
            if !isCheckDeposit {
                CashWarehousePicker(title: i18n.accounting("To warehouse", "转入仓库"), choice: $destination) {
                    resetTransfer()
                    toCode = ""
                }
            } else if drawerOwner == nil && checkLocations.count > 1 {
                Picker(i18n.accounting("Deposit warehouse", "存款仓库"), selection: Binding(get: { location }, set: {
                    checkLocation = $0
                    checkedIds = []
                    confirmationFor = nil
                    toCode = ""
                })) {
                    ForEach(checkLocations, id: \.self) { code in
                        Text(code.nilIfBlank ?? i18n.accounting("Unassigned", "未分配")).tag(code)
                    }
                }
            }
            FormOptionPicker(title: i18n.t("accounting.cash.toAccount"), selection: $toCode,
                             options: destinations, id: \.code, placeholder: i18n.t("accounting.cash.selectAccount")) {
                "\($0.code) — \($0.name)"
            }
            if needsSite {
                Text(i18n.accounting("Choose a warehouse for each shared account.", "请为每个共享账户选择仓库。")).foregroundStyle(Theme.warning)
            } else if needsCompany {
                Text(i18n.accounting("Choose Company on both sides for card settlement.", "银行卡结算时转出、转入仓库均请选择公司。")).foregroundStyle(Theme.warning)
            }
        }
    }

    private var checkedTotal: Double { checkedItems.reduce(0) { $0 + $1.amount } }

    private var effectiveAmount: Double { isCheckDeposit ? checkedTotal : (Double(amount) ?? 0) }

    private var checksNeedingConfirmation: [UndepositedCheck] {
        guard isCheckDeposit else { return [] }
        return checkedItems.filter {
            let status = CheckDates.status(plannedDepositDate: $0.plannedDepositDate, asOf: today)
            return status == .future || status == .unscheduled
        }
    }

    private var draft: CheckDepositDraft { currentDraft(asOf: today) }

    private var confirmationVisible: Bool { draft.isConfirmed(by: confirmationFor) }

    private var submissionDisabled: Bool {
        saving || from == nil || to == nil || needsSite || needsCompany || (settlement && splits == nil) ||
        (isCheckDeposit && (checks == nil || checksError != nil || loadingChecks || checkedItems.isEmpty))
    }

    private func currentDraft(asOf day: String) -> CheckDepositDraft {
        CheckDepositDraft(
            fromCode: fromCode, toCode: toCode, amount: amount, fee: fee,
            reference: reference, note: note, today: day,
            selectedChecks: checkedItems.sorted { $0.id < $1.id }.map {
                CheckDepositDraft.SelectedCheck(id: $0.id, amount: $0.amount, plannedDepositDate: $0.plannedDepositDate)
            }
        )
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
                Form {
                    accountsSection

                    if isCheckDeposit {
                        checkSelectionSection
                    } else {
                        Section {
                            TextField(i18n.t("accounting.cash.amountDollars"), text: $amount)
                                .keyboardType(.decimalPad)
                        }
                    }

                    Section {
                        TextField(i18n.t("accounting.cash.feeDollars"), text: $fee)
                            .keyboardType(.decimalPad)
                        TextField(i18n.t("accounting.cash.referencePlaceholderTransfer"), text: $reference)
                            .accessibilityLabel(i18n.t("accounting.cash.referenceOptional"))
                        TextField(i18n.t("accounting.cash.noteOptional"), text: $note)
                    } footer: {
                        if let feeValue = Double(fee), feeValue > 0, effectiveAmount > 0 {
                            Text(i18n.t("accounting.cash.feeNote", [
                                "arrive": AppFormat.money(effectiveAmount - feeValue),
                                "fee": AppFormat.money(feeValue)
                            ]))
                        }
                    }

                    if settlement && !needsCompany {
                        LedgerSplitFields(sites: settlementSites, gross: LedgerCurrency.parse(amount) ?? 0,
                                          fees: LedgerCurrency.parse(fee) ?? 0, charges: $charges)
                    }

                    if confirmationVisible {
                        confirmationSection.id("deposit-warning")
                    }

                    if let errorMessage {
                        Section {
                            Text(errorMessage).foregroundStyle(Theme.danger).font(.subheadline)
                        }
                    }
                }
                .onChange(of: confirmationVisible) { _, visible in
                    if visible {
                        withAnimation { scroll.scrollTo("deposit-warning", anchor: .top) }
                        warningFocused = true
                    }
                }
            }
            .navigationTitle(i18n.t(isCheckDeposit ? "accounting.cash.depositChecksTitle" : "accounting.cash.transferTitle"))
            .navigationBarTitleDisplayMode(.inline)
            .disabled(saving)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(i18n.t("accounting.cash.cancel")) { dismiss() }
                        .disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(i18n.t(saving ? "accounting.cash.transferring" :
                        (isCheckDeposit ? "accounting.cash.confirmDeposit" : "accounting.cash.confirmTransfer"))) {
                        startSubmission()
                    }
                    .disabled(submissionDisabled || confirmationVisible)
                }
            }
            .onChange(of: fromCode) {
                checkedIds = []
                charges = [:]
                confirmationFor = nil
                checkLocation = nil
                if isCheckDeposit || settlement {
                    toCode = destinations.first { ($0.sourceCode ?? $0.code) == "1020" }?.code ?? ""
                } else if to == nil { toCode = "" }
            }
            .onChange(of: draft) { _, updated in
                if confirmationFor != updated { confirmationFor = nil }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { today = CheckDates.string(Date()) }
            }
            .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) { now in
                today = CheckDates.string(now)
            }
            .task(id: isCheckDeposit ? fromCode : "") {
                guard isCheckDeposit else { return }
                await loadChecks()
            }
            .interactiveDismissDisabled(saving)
            .onDisappear {
                if saving { submissionTask?.cancel() }
            }
        }
    }

    private var checkSelectionSection: some View {
        Section {
            if let checksError {
                Text(checksError).foregroundStyle(Theme.danger)
                Button(i18n.t("common.retry")) { Task { await loadChecks() } }
                    .disabled(loadingChecks)
            } else if loadingChecks || checks == nil {
                ProgressView(i18n.t("common.loading"))
            } else if eligibleChecks.isEmpty {
                Text(i18n.t("checks.empty")).foregroundStyle(Theme.muted)
            } else {
                Button(i18n.t(checkedItems.count == eligibleChecks.count ? "accounting.cash.deselectAll" : "accounting.cash.selectAll")) {
                    checkedIds = checkedItems.count == eligibleChecks.count ? [] : Set(eligibleChecks.map(\.id))
                }
                ForEach(eligibleChecks) { check in
                    Button {
                        if checkedIds.contains(check.id) {
                            checkedIds.remove(check.id)
                        } else {
                            checkedIds.insert(check.id)
                        }
                    } label: {
                        checkRow(check)
                    }
                    .accessibilityAddTraits(checkedIds.contains(check.id) ? .isSelected : [])
                }
                AdaptiveStack {
                    Text(i18n.t("accounting.cash.checksSelected", ["n": checkedItems.count]))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(AppFormat.money(checkedTotal))
                }
                .fontWeight(.semibold)
            }
        } header: {
            Text(i18n.t("accounting.cash.checksToDeposit"))
        }
    }

    private func checkRow(_ check: UndepositedCheck) -> some View {
        AdaptiveStack(alignment: .top) {
            Image(systemName: checkedIds.contains(check.id) ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(checkedIds.contains(check.id) ? Theme.primary : Theme.muted)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(check.customerName + (check.reference.map { " · #\($0)" } ?? ""))
                    .font(.subheadline)
                    .foregroundStyle(Theme.text)
                Text(([CheckDisplay.received(check.createdAt, locale: i18n.language.locale)] + [check.receiptRef, check.invoiceRef].compactMap { $0 }).joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
                Text(i18n.t("payment.plannedDepositDate"))
                    .font(.caption)
                    .foregroundStyle(Theme.text)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) {
                        CheckDepositDateLabel(plannedDepositDate: check.plannedDepositDate, asOf: today)
                        checkStatusLabel(check)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        CheckDepositDateLabel(plannedDepositDate: check.plannedDepositDate, asOf: today)
                        checkStatusLabel(check)
                    }
                }
                .font(.caption)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(AppFormat.money(check.amount))
                .font(.subheadline)
                .foregroundStyle(Theme.text)
        }
    }

    @ViewBuilder
    private func checkStatusLabel(_ check: UndepositedCheck) -> some View {
        switch CheckDates.status(plannedDepositDate: check.plannedDepositDate, asOf: today) {
        case .future: Text(i18n.t("checks.notDueYet")).foregroundStyle(Theme.text)
        case .dueToday: Text(i18n.t("checks.dueToday")).foregroundStyle(Theme.text)
        case .overdue: Text(i18n.t("checks.overdue")).foregroundStyle(Theme.text)
        case .unscheduled: EmptyView()
        }
    }

    private var confirmationSection: some View {
        Section {
            Text(i18n.t("accounting.cash.depositWarningTitle"))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($warningFocused)
            Text(i18n.t("accounting.cash.depositWarningBody"))
                .font(.subheadline)
            ForEach(checksNeedingConfirmation) { check in
                VStack(alignment: .leading, spacing: 4) {
                    Text(([check.customerName] + [check.reference.map { "#\($0)" }, check.receiptRef, check.invoiceRef].compactMap { $0 }
                        + [AppFormat.money(check.amount)]).joined(separator: " · "))
                        .font(.subheadline.weight(.semibold))
                    Text(check.plannedDepositDate.flatMap { CheckDates.isValid($0) ? $0 : nil }.map { date in
                        i18n.t("accounting.cash.depositWarningFuture", ["date": CheckDepositDateLabel.calendarLabel(date)])
                    } ?? i18n.t("accounting.cash.depositWarningUnscheduled"))
                        .font(.caption)
                }
            }
            Button(i18n.t("accounting.cash.reviewChecks")) { confirmationFor = nil }
            Button(i18n.t("accounting.cash.depositAnyway")) { startSubmission(confirmed: true) }
                .fontWeight(.semibold)
                .disabled(submissionDisabled)
        }
    }

    @MainActor
    private func loadChecks() async {
        let request = UUID()
        checksRequest = request
        checksError = nil
        defer { if checksRequest == request { checksRequest = nil } }
        do {
            let response = try await CashAccountsAPI(warehouseID: source.id(ledger)).undepositedChecks()
            guard !Task.isCancelled, checksRequest == request else { return }
            checks = response
            checkedIds.formIntersection(Set(response.items.map(\.id)))
        } catch {
            guard !Task.isCancelled, checksRequest == request else { return }
            checksError = (error as? LocalizedError)?.errorDescription ?? i18n.t("accounting.cash.checksLoadFailed")
        }
    }

    @MainActor
    private func submit(confirmed: Bool) async {
        guard !submissionDisabled else {
            errorMessage = i18n.t("accounting.cash.selectAccount")
            return
        }
        guard fromCode != toCode || (direct && fromID != toID) else {
            errorMessage = i18n.t("accounting.cash.differentAccounts")
            return
        }
        if isCheckDeposit {
            guard checks != nil, checksError == nil, !loadingChecks else { return }
            guard !checkedItems.isEmpty else {
                errorMessage = i18n.t("accounting.cash.selectChecks")
                return
            }
        } else if !effectiveAmount.isFinite || effectiveAmount <= 0 {
            errorMessage = i18n.t("accounting.cash.enterPositiveAmount")
            return
        }
        let feeValue = fee.isEmpty ? 0 : Double(fee)
        guard let feeValue, feeValue.isFinite, feeValue >= 0 else {
            errorMessage = i18n.t("accounting.cash.enterValidFee")
            return
        }
        // Validate against the live shop day as well as the timer-backed view.
        // A suspended app or a tap at midnight cannot reuse yesterday's review.
        let liveToday = CheckDates.string(Date())
        let submittedDraft = currentDraft(asOf: liveToday)
        today = liveToday
        if submittedDraft.needsConfirmation && !(confirmed && submittedDraft.isConfirmed(by: confirmationFor)) {
            errorMessage = nil
            confirmationFor = submittedDraft
            return
        }
        saving = true
        errorMessage = nil
        defer { saving = false }

        do {
            let input = TransferCreateInput(
                fromCode: fromCode,
                toCode: toCode,
                amount: effectiveAmount,
                fee: feeValue,
                note: note.nilIfBlank,
                reference: reference.nilIfBlank,
                paymentIds: isCheckDeposit ? checkedItems.map(\.id).sorted() : nil,
                fromWarehouseId: fromID,
                toWarehouseId: isCheckDeposit ? nil : toID,
                allocations: splits,
                idempotencyKey: settlement ? settlementKey : nil
            )
            let idempotencyKey = try submissionIdentity.key(for: input)
            _ = try await CashAccountsAPI().createTransfer(input, idempotencyKey: idempotencyKey)
            saving = false
            onDone()
            dismiss()
        } catch {
            if !Task.isCancelled {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? i18n.t("accounting.cash.transferFailed")
            }
        }
    }

    private func startSubmission(confirmed: Bool = false) {
        guard submissionTask == nil, !saving else { return }
        submissionTask = Task { @MainActor in
            await submit(confirmed: confirmed)
            submissionTask = nil
        }
    }
}

private struct RecordExpenseSheet: View {
    @Environment(\.ledgerFilter) private var ledger
    let accounts: [CashAccount]
    let onDone: () -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var i18n: I18nStore
    @State private var expenseAccounts: [ExpenseAccount] = []
    @State private var vendors: [Vendor] = []
    @State private var expenseCode = ""
    @State private var paidFromCode = ""
    @State private var amount = ""
    @State private var date = Date()
    @State private var vendorId = ""
    @State private var payee = ""
    @State private var reference = ""
    @State private var note = ""
    @StateObject private var receiptSubmission = ExpenseReceiptSubmission()
    @State private var errorMessage: String?
    @State private var submissionIdentity = FinanceSubmissionIdentity()
    @State private var submissionTask: Task<Void, Never>?
    @State private var preparingReceipt = false
    @State private var confirmingFinishLater = false
    @State private var choice = CashWarehouseChoice()
    private var eligible: [CashAccount] {
        choice.accounts(in: ledger, initial: accounts).filter { $0.allowsExpense(local: ledger.local) }
    }
    private var selectedAccount: CashAccount? { eligible.first { $0.code == paidFromCode } }
    private var needsSite: Bool {
        !ledger.local && choice.id(ledger) == nil && selectedAccount?.needsWarehouse == true
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    FormOptionPicker(title: "Category", selection: $expenseCode, options: expenseAccounts, id: \.code, placeholder: "Select...") {
                        "\($0.code) — \($0.name)"
                    }
                    CashWarehousePicker(title: i18n.accounting("Expense warehouse", "支出仓库"), choice: $choice) {
                        paidFromCode = ""
                        errorMessage = nil
                    }
                    FormOptionPicker(title: "Paid from", selection: $paidFromCode, options: eligible, id: \.code, placeholder: i18n.t("accounting.cash.selectAccount")) {
                        "\($0.code) — \($0.name)"
                    }
                    if needsSite {
                        Text(i18n.accounting("Choose the warehouse paying this expense.", "请选择支付本次支出的仓库。")).foregroundStyle(Theme.warning)
                    }
                    TextField("Amount $", text: $amount)
                        .keyboardType(.decimalPad)
                    AdaptiveDatePicker("Date", selection: $date, displayedComponents: .date)
                }
                .disabled(receiptSubmission.createdExpenseId != nil)

                Section("Payee (optional)") {
                    if !ledger.local {
                        FormOptionPicker(title: "Vendor", selection: $vendorId, options: vendors, id: \.id, placeholder: "None") { $0.name }
                    }
                    TextField("Payee name", text: $payee)
                }
                .disabled(receiptSubmission.createdExpenseId != nil)

                Section {
                    TextField("Reference (check #, invoice #)", text: $reference)
                    TextField("Note (optional)", text: $note)
                }
                .disabled(receiptSubmission.createdExpenseId != nil)

                if !ledger.local {
                    Section {
                        ForEach(receiptSubmission.pendingReceipts) { receipt in
                            HStack {
                                Label(receipt.filename, systemImage: "doc")
                                    .font(.subheadline)
                                Spacer()
                                Button(role: .destructive) {
                                    receiptSubmission.pendingReceipts.removeAll { $0.id == receipt.id }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(i18n.t("expenseReceipt.remove", ["filename": receipt.filename]))
                            }
                        }
                        DocumentUploadSourcePicker(disabled: receiptSubmission.saving, preparing: $preparingReceipt) { receipt in
                            receiptSubmission.pendingReceipts.append(receipt)
                            errorMessage = nil
                        } onError: { message in
                            errorMessage = message
                        }
                    } header: {
                        Text(i18n.t("expenseReceipt.optional"))
                    } footer: {
                        Text(i18n.t(receiptSubmission.createdExpenseId == nil ? "expenseReceipt.uploadAfterSave" : "expenseReceipt.saved"))
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(.red).font(.subheadline)
                    }
                }
            }
            .navigationTitle("Record expense")
            .navigationBarTitleDisplayMode(.inline)
            .disabled(receiptSubmission.saving)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(i18n.t(receiptSubmission.createdExpenseId == nil ? "common.cancel" : "expenseReceipt.finishLater")) {
                        if receiptSubmission.createdExpenseId != nil, !receiptSubmission.pendingReceipts.isEmpty {
                            confirmingFinishLater = true
                        } else {
                            dismiss()
                        }
                    }
                    .disabled(receiptSubmission.saving || preparingReceipt)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(submitTitle) { startSubmission() }
                        .disabled(receiptSubmission.saving || preparingReceipt)
                }
            }
            .onAppear {
                if paidFromCode.isEmpty && (!ledger.local || eligible.count == 1) { paidFromCode = eligible.first?.code ?? "" }
            }
            .onChange(of: vendorId) {
                if let vendor = vendors.first(where: { $0.id == vendorId }) {
                    payee = vendor.name
                }
            }
            .task {
                if expenseAccounts.isEmpty {
                    do {
                        expenseAccounts = try await AccountingAPI().expenseAccounts()
                        if expenseCode.isEmpty { expenseCode = expenseAccounts.first?.code ?? "" }
                    } catch {
                        errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load expense categories."
                    }
                    if !ledger.local { vendors = (try? await VendorsAPI().list(active: true, pageSize: 200).items) ?? [] }
                }
            }
            .interactiveDismissDisabled(receiptSubmission.saving || preparingReceipt || (receiptSubmission.createdExpenseId != nil && !receiptSubmission.pendingReceipts.isEmpty))
            .alert(i18n.t("expenseReceipt.finishLaterTitle"), isPresented: $confirmingFinishLater) {
                Button(i18n.t("common.cancel"), role: .cancel) {}
                Button(i18n.t("expenseReceipt.finishLater")) { dismiss() }
            } message: {
                Text(i18n.t("expenseReceipt.finishLaterMessage"))
            }
            .onDisappear {
                if receiptSubmission.saving {
                    submissionTask?.cancel()
                }
            }
        }
    }

    @MainActor
    private func submit() async {
        guard let value = Double(amount), value.isFinite, value > 0 else {
            errorMessage = "Enter a positive amount"
            return
        }
        guard !expenseCode.isEmpty else {
            errorMessage = "Select a category"
            return
        }
        guard let selectedAccount, !needsSite else {
            errorMessage = "Select the account it was paid from"
            return
        }
        errorMessage = nil

        do {
            try await receiptSubmission.submit {
                let input = ExpenseCreateInput(
                    amount: value,
                    expenseCode: expenseCode,
                    paidFromCode: paidFromCode,
                    date: FinanceDay.string(date),
                    payee: payee.nilIfBlank,
                    vendorId: ledger.local ? nil : vendorId.nilIfBlank,
                    reference: reference.nilIfBlank,
                    note: note.nilIfBlank,
                    warehouseId: ledger.local ? nil : (choice.id(ledger) ?? selectedAccount.postingWarehouse)
                )
                let idempotencyKey = try submissionIdentity.key(for: input)
                return try await CashAccountsAPI().createExpense(
                    input,
                    idempotencyKey: idempotencyKey
                )
            } upload: { expenseId, receipt in
                _ = try await CashAccountsAPI().uploadExpenseReceipt(
                    expenseId: expenseId,
                    fileURL: receipt.url,
                    fileName: receipt.filename,
                    mimeType: receipt.mimeType
                )
            }
            onDone()
            dismiss()
        } catch {
            if !Task.isCancelled {
                let detail = (error as? LocalizedError)?.errorDescription ?? "Could not record the expense."
                errorMessage = receiptSubmission.createdExpenseId == nil
                    ? detail
                    : i18n.t("expenseReceipt.uploadFailedAfterSave", ["error": detail])
                if receiptSubmission.createdExpenseId != nil { onDone() }
            }
        }
    }

    private var submitTitle: String {
        if receiptSubmission.saving {
            return i18n.t(receiptSubmission.createdExpenseId == nil ? "expenseReceipt.recording" : "expenseReceipt.uploading")
        }
        if receiptSubmission.createdExpenseId != nil {
            return i18n.t(receiptSubmission.pendingReceipts.isEmpty ? "common.done" : "expenseReceipt.retry")
        }
        return i18n.t("expenseReceipt.record")
    }

    private func startSubmission() {
        guard submissionTask == nil else { return }
        submissionTask = Task { @MainActor in
            await submit()
            submissionTask = nil
        }
    }
}

private struct AddPaymentMethodSheet: View {
    let accounts: [CashAccount]
    var editing: PaymentMethod?
    let onDone: () -> Void

    init(accounts: [CashAccount], editing: PaymentMethod? = nil, onDone: @escaping () -> Void) {
        self.accounts = accounts.filter { $0.warehouseId == nil && $0.cashReadOnly != true }
        self.editing = editing
        self.onDone = onDone
        _name = State(initialValue: editing?.name ?? "")
        _accountCode = State(initialValue: editing?.account.code ?? "")
        _payoutAccountCode = State(initialValue: editing?.payoutAccount?.code ?? "")
        _feeRatePercent = State(initialValue: editing.flatMap { $0.feeRate.flatMap(Double.init) }.map { String(format: "%.2f", $0 * 100) } ?? "")
    }

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var accountCode: String
    @State private var payoutAccountCode: String
    @State private var feeRatePercent: String
    @State private var saving = false
    @State private var errorMessage: String?

    private var isEditing: Bool { editing != nil }

    /// Parsed fee rate (fraction) or `nil` when the field is blank.
    private var feeRateValue: Double? {
        guard let trimmed = feeRatePercent.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank else { return nil }
        return AppFormat.parseAmount(trimmed).map { $0 / 100 }
    }

    /// True when the fee field has content that can't be parsed as a number or
    /// falls outside the accepted 0–100% range.
    private var feeRateInvalid: Bool {
        let trimmed = feeRatePercent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard let value = AppFormat.parseAmount(trimmed) else { return true }
        return value < 0 || value > 100
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name (e.g. Venmo)", text: $name)
                    FormOptionPicker(title: "Linked account", selection: $accountCode, options: accounts, id: \.code, placeholder: "Select...") {
                        "\($0.code) — \($0.name)"
                    }
                    FormOptionPicker(title: "Pays out to", selection: $payoutAccountCode, options: accounts.filter { $0.canFundPayouts != false }, id: \.code, placeholder: "Select...") {
                        "\($0.code) — \($0.name)"
                    }
                    TextField("Fee rate % (optional)", text: $feeRatePercent)
                        .keyboardType(.decimalPad)
                } footer: {
                    Text("Payments taken with this method post to the linked cash account; outgoing commission/refund payouts use the pays-out-to account.")
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(.red).font(.subheadline)
                    }
                }
            }
            .navigationTitle(isEditing ? "Edit payment method" : "Add payment method")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Saving..." : (isEditing ? "Save" : "Add")) { Task { await submit() } }
                        .disabled(saving || name.trimmingCharacters(in: .whitespaces).isEmpty || accountCode.isEmpty || feeRateInvalid)
                }
            }
        }
    }

    @MainActor
    private func submit() async {
        saving = true
        errorMessage = nil
        do {
            if let editing {
                _ = try await CashAccountsAPI().updateMethod(
                    id: editing.id,
                    body: PaymentMethodPatchInput(
                        name: name.trimmingCharacters(in: .whitespaces),
                        accountCode: accountCode,
                        feeRate: .some(feeRateValue),
                        payoutAccountCode: .some(payoutAccountCode.nilIfBlank)
                    )
                )
            } else {
                _ = try await CashAccountsAPI().createMethod(
                    PaymentMethodCreateInput(
                        name: name.trimmingCharacters(in: .whitespaces),
                        accountCode: accountCode,
                        feeRate: feeRateValue,
                        payoutAccountCode: payoutAccountCode.nilIfBlank
                    )
                )
            }
            onDone()
            dismiss()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not save the payment method."
        }
        saving = false
    }
}

private struct ExpenseReceiptsSheet: View {
    let expense: ExpensePayment
    let canManage: Bool
    let onChanged: () -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var i18n: I18nStore
    @State private var receipts: [ExpenseReceipt] = []
    @State private var loaded = false
    @State private var busy = false
    @State private var preparingReceipt = false
    @State private var pendingUpload: DocumentUploadDraft?
    @State private var confirmingDiscardAndClose = false
    @State private var preview: PreviewFile?
    @State private var deleteTarget: ExpenseReceipt?
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    RowLine(
                        title: expense.expenseName,
                        subtitle: expense.payee?.nilIfBlank,
                        trailing: AppFormat.money(expense.amount)
                    )
                }

                Section("Receipts") {
                    if loaded && receipts.isEmpty {
                        Text("No receipts attached.").foregroundStyle(Theme.muted)
                    }
                    ForEach(receipts) { receipt in
                        Button {
                            Task { await open(receipt) }
                        } label: {
                            RowLine(
                                title: receipt.filename,
                                subtitle: AppFormat.shortDate(receipt.createdAt),
                                trailing: "\(receipt.size / 1024) KB"
                            )
                        }
                        .tint(Theme.text)
                        .swipeActions {
                            if canManage {
                                Button("Delete", role: .destructive) { deleteTarget = receipt }
                                    .disabled(busy || preparingReceipt)
                            }
                        }
                    }
                    if canManage {
                        if let pendingUpload {
                            Text(pendingUpload.filename)
                                .font(.subheadline)
                            if busy {
                                ProgressView(i18n.t("expenseReceipt.uploading"))
                            } else {
                                Button(i18n.t("expenseReceipt.retry")) { Task { await uploadPending() } }
                                Button(i18n.t("expenseReceipt.discard"), role: .destructive) {
                                    self.pendingUpload = nil
                                    errorMessage = nil
                                }
                            }
                        }
                        DocumentUploadSourcePicker(
                            disabled: busy || pendingUpload != nil,
                            preparing: $preparingReceipt
                        ) { receipt in
                            pendingUpload = receipt
                            Task { await uploadPending() }
                        } onError: { message in
                            errorMessage = message
                        }
                        RemoteUploadButton(target: .receipt, recordID: expense.id, metadata: [:], onAttached: { ids in
                            guard !ids.isEmpty, canManage else { return }
                            Task {
                                await reload()
                                onChanged()
                            }
                        })
                        .disabled(busy || preparingReceipt || pendingUpload != nil)
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(.red).font(.subheadline)
                    }
                }
            }
            .navigationTitle("Expense receipts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        if pendingUpload != nil {
                            confirmingDiscardAndClose = true
                        } else {
                            dismiss()
                            onChanged()
                        }
                    }
                    .disabled(busy || preparingReceipt)
                }
            }
            .interactiveDismissDisabled(busy || preparingReceipt || pendingUpload != nil)
            .sheet(item: $preview) { file in
                QuickLookSheet(url: file.url)
            }
            .alert(i18n.t("documentUpload.leaveTitle"), isPresented: $confirmingDiscardAndClose) {
                Button(i18n.t("common.cancel"), role: .cancel) {}
                Button(i18n.t("documentUpload.discardAndLeave"), role: .destructive) {
                    pendingUpload = nil
                    dismiss()
                    onChanged()
                }
            } message: {
                Text(i18n.t("documentUpload.leaveMessage"))
            }
            .alert("Delete this receipt?", isPresented: Binding(
                get: { deleteTarget != nil },
                set: { if !$0 { deleteTarget = nil } }
            )) {
                Button("Cancel", role: .cancel) { deleteTarget = nil }
                Button("Delete", role: .destructive) { Task { await remove() } }
            }
        }
        .task { if !loaded { await reload() } }
    }

    @MainActor
    private func reload() async {
        do {
            receipts = try await CashAccountsAPI().expenseReceipts(expenseId: expense.id)
            errorMessage = nil
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load receipts."
        }
        loaded = true
    }

    @MainActor
    private func open(_ receipt: ExpenseReceipt) async {
        errorMessage = nil
        do {
            let url = try await CashAccountsAPI().downloadExpenseReceipt(receipt)
            preview = PreviewFile(url: url)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not open the receipt."
        }
    }

    @MainActor
    private func uploadPending() async {
        guard canManage, !busy, let pendingUpload else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }

        do {
            _ = try await CashAccountsAPI().uploadExpenseReceipt(
                expenseId: expense.id,
                fileURL: pendingUpload.url,
                fileName: pendingUpload.filename,
                mimeType: pendingUpload.mimeType
            )
            self.pendingUpload = nil
            await reload()
            onChanged()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not upload the receipt."
        }
    }

    @MainActor
    private func remove() async {
        guard canManage, !busy, !preparingReceipt, let target = deleteTarget else { return }
        deleteTarget = nil
        busy = true
        do {
            _ = try await CashAccountsAPI().deleteExpenseReceipt(id: target.id)
            await reload()
            onChanged()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not delete the receipt."
        }
        busy = false
    }

}

// MARK: - FET (federal excise tax)

struct FetNativeView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore

    @State private var status: FetStatus?
    @State private var loaded = false
    @State private var errorMessage: String?
    @State private var paySheet: FetPayTarget?
    @State private var reverseTarget: FetStatus.Payment?
    @State private var reversalReason = ""
    @State private var reversing = false

    private var canManage: Bool { auth.has("accounting.manage") && auth.user?.isDemo != true }

    var body: some View {
        Group {
            if !loaded {
                LoadingView(label: "Loading...")
            } else if let errorMessage, status == nil {
                RetryView(message: errorMessage) { Task { await load() } }
            } else if let status {
                content(status)
            }
        }
        .background(Theme.background)
        .task { await load() }
        .toolbar {
            if canManage, let status, status.allowsDirectPayment {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        paySheet = FetPayTarget(quarter: nil)
                    } label: {
                        Label(status.hasSourceLedger == true ? i18n.accounting("Legacy FET payment", "历史 FET 缴款") : i18n.t("payment.recordPayment"), systemImage: "banknote")
                    }
                }
            }
        }
        .sheet(item: $paySheet) { target in
            if canManage, let status, status.allowsDirectPayment {
                PayFetSheet(payable: status.directPaymentBalance, quarter: target.quarter,
                            legacyOnly: status.hasSourceLedger == true,
                            timeZone: status.timezone.flatMap(TimeZone.init(identifier:)) ?? ShopClock.timeZone) {
                    Task { await load() }
                }
            }
        }
        .alert("Reverse this FET payment?", isPresented: Binding(
            get: { reverseTarget != nil },
            set: { if !$0 { reverseTarget = nil } }
        ), presenting: reverseTarget) { payment in
            TextField(i18n.accounting("Reason", "原因"), text: $reversalReason)
            Button("Cancel", role: .cancel) { reverseTarget = nil }
            Button("Reverse", role: .destructive) {
                guard let reason = reversalReason.nilIfBlank else { return }
                Task { await reverse(payment, reason: reason) }
            }.disabled(reversalReason.nilIfBlank == nil || reversing)
        } message: { payment in
            Text(AppFormat.money(payment.amount) + " · " + AppFormat.shortDate(payment.date))
        }
    }

    private func content(_ status: FetStatus) -> some View {
        List {
            if let errorMessage {
                Section {
                    Text(errorMessage).foregroundStyle(.red).font(.subheadline)
                }
            }

            Section {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text("FET OWED TO THE IRS")
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .foregroundStyle(Theme.muted)
                    Text(AppFormat.money(status.payable))
                        .font(.title.bold().monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.45)
                        .foregroundStyle(status.payable > 0.005 ? .orange : status.payable < -0.005 ? .red : .green)
                }
                .padding(.vertical, Theme.Space.xs)
            } footer: {
                Text("Federal excise tax accrues on each taxable tire sold and is reported quarterly on IRS Form 720.")
            }

            Section {
                NavigationLink(destination: FETLedgerScreen()) {
                    Label(i18n.accounting("FET ledger", "FET 明细账"), systemImage: "list.bullet.rectangle")
                }
                NavigationLink(destination: FETSourcesScreen()) {
                    Label(i18n.accounting("FET inventory sources", "FET 库存来源"), systemImage: "shippingbox")
                }
                if status.hasSourceLedger == true {
                    LabeledContent(i18n.accounting("Legacy payable", "历史应付税款"), value: AppFormat.money(status.legacyPayable))
                }
            }

            Section("Form 720 quarters") {
                if status.quarters.isEmpty {
                    Text("No FET accrued yet.").foregroundStyle(Theme.muted)
                }
                ForEach(status.quarters, id: \.key) { quarter in
                    quarterRow(quarter, status: status)
                }
            }

            Section("Payment history") {
                if status.payments.isEmpty {
                    Text("No FET payments recorded.").foregroundStyle(Theme.muted)
                }
                ForEach(status.payments) { payment in
                    VStack(alignment: .leading, spacing: 2) {
                        AdaptiveStack {
                            Text(AppFormat.shortDate(payment.date))
                                .font(.caption)
                                .foregroundStyle(Theme.muted)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(AppFormat.money(payment.amount))
                                .font(.subheadline)
                                .fontWeight(.semibold)
                        }
                        Text(payment.memo ?? "—")
                            .font(.subheadline)
                            .foregroundStyle(Theme.text)
                    }
                    .swipeActions {
                        if canManage && !reversing {
                            Button("Reverse", role: .destructive) {
                                reversalReason = ""
                                reverseTarget = payment
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { await load() }
    }

    private func quarterRow(_ quarter: FetQuarter, status: FetStatus) -> some View {
        let today = ShopClock.dayString(from: Date(), in: status.timezone.flatMap(TimeZone.init(identifier:)))
        let overdue = (quarter.needsFiling ?? (quarter.fetDue > 0.005)) && quarter.formDueDate < today
        let paid = (status.paidPerQuarter[quarter.key] ?? 0) >= quarter.fetDue - 0.005
        return VStack(alignment: .leading, spacing: Theme.Space.xs) {
            AdaptiveStack {
                Text(quarter.label)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(AppFormat.money(quarter.fetDue))
                    .font(.subheadline)
                    .fontWeight(.semibold)
            }
            Text("\(FinanceDay.calendar(quarter.periodStart)) – \(FinanceDay.calendar(quarter.periodEnd))")
                .font(.caption)
                .foregroundStyle(Theme.muted)
            AdaptiveStack {
                Text("Form 720 due \(FinanceDay.calendar(quarter.formDueDate))\(overdue ? " — OVERDUE" : "")")
                    .font(.caption)
                    .foregroundStyle(overdue ? .red : Theme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(quarter.depositRequired ? "Semimonthly EFTPS deposits" : "Pay with return")
                    .font(.caption)
                    .foregroundStyle(quarter.depositRequired ? .orange : Theme.muted)
            }
            if status.hasSourceLedger == true {
                NavigationLink(destination: FETLedgerScreen(period: quarter.key)) {
                    Text(i18n.accounting("View allocations", "查看分配明细")).font(.subheadline)
                }
            } else if canManage && quarter.fetDue > 0.005 {
                if paid {
                    Text("Paid")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(.green)
                } else {
                    Button("Pay this quarter") {
                        paySheet = FetPayTarget(quarter: quarter)
                    }
                    .font(.caption)
                    .buttonStyle(.borderless)
                }
            }
        }
        .padding(.vertical, 2)
    }

    @MainActor
    private func load() async {
        errorMessage = nil
        do {
            status = try await FetAPI().status()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load FET status."
        }
        loaded = true
    }

    @MainActor
    private func reverse(_ target: FetStatus.Payment, reason: String) async {
        guard canManage, !reversing else { return }
        reversing = true
        defer { reversing = false }
        do {
            _ = try await FetAPI().reversePayment(refId: target.refId, reason: reason)
            await load()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not reverse the payment."
        }
    }
}

private struct FetPayTarget: Identifiable {
    let quarter: FetQuarter?
    var id: String { quarter?.key ?? "full" }
}

private struct PayFetSheet: View {
    let payable: Double
    let quarter: FetQuarter?
    let legacyOnly: Bool
    let timeZone: TimeZone
    let onDone: () -> Void

    @EnvironmentObject private var auth: AuthStore

    @Environment(\.dismiss) private var dismiss
    @State private var amount = ""
    @State private var date = Date()
    @State private var reference = ""
    @State private var note = ""
    @State private var saving = false
    @State private var errorMessage: String?
    @State private var submissionIdentity = FinanceSubmissionIdentity()
    @State private var submissionTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Amount $", text: $amount)
                        .keyboardType(.decimalPad)
                    AdaptiveDatePicker("Payment date", selection: $date, displayedComponents: .date)
                        .environment(\.timeZone, timeZone)
                    if payable > 0.005 {
                        Button("Pay full balance (\(AppFormat.money(payable)))") {
                            amount = String(format: "%.2f", payable)
                        }
                    }
                }

                Section {
                    TextField("Reference (EFTPS confirmation #)", text: $reference)
                    TextField("Note (optional)", text: $note)
                } footer: {
                    Text("Posts a journal entry moving the amount out of the bank and clearing the FET payable.")
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(.red).font(.subheadline)
                    }
                }
            }
            .navigationTitle(quarter.map { "Pay \($0.label)" } ?? "Record FET payment")
            .navigationBarTitleDisplayMode(.inline)
            .disabled(saving)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Recording..." : "Record") { startSubmission() }
                        .disabled(saving)
                }
            }
            .onAppear {
                if amount.isEmpty {
                    if let quarter {
                        amount = String(format: "%.2f", quarter.fetDue)
                        reference = "IRS Form 720 — \(quarter.label)"
                    } else if payable > 0 {
                        amount = String(format: "%.2f", payable)
                    }
                }
            }
            .interactiveDismissDisabled(saving)
            .onDisappear {
                if saving {
                    submissionTask?.cancel()
                }
            }
        }
    }

    @MainActor
    private func submit() async {
        guard auth.has("accounting.manage"), auth.user?.isDemo != true else { return }
        guard let parsed = FETValue.parse(amount), parsed > 0 else {
            errorMessage = "Enter a positive dollar amount with up to two decimal places."
            return
        }
        let value = NSDecimalNumber(decimal: parsed).doubleValue
        guard !legacyOnly || value <= payable else {
            errorMessage = "Amount exceeds the legacy balance. Use the FET ledger for tracked amounts."
            return
        }
        saving = true
        errorMessage = nil
        defer { saving = false }

        do {
            let input = FetPayInput(
                amount: value,
                date: ShopClock.dayString(from: date, in: timeZone),
                reference: reference.nilIfBlank,
                note: note.nilIfBlank,
                quarterKey: quarter?.key
            )
            let idempotencyKey = try submissionIdentity.key(for: input)
            _ = try await FetAPI().pay(
                input,
                idempotencyKey: idempotencyKey
            )
            saving = false
            onDone()
            dismiss()
        } catch {
            if !Task.isCancelled {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not record the payment."
            }
        }
    }

    private func startSubmission() {
        guard submissionTask == nil else { return }
        submissionTask = Task { @MainActor in
            await submit()
            submissionTask = nil
        }
    }
}

// MARK: - End of day report

struct EodNativeView: View {
    var body: some View {
        LedgerScopeView { _ in EodScopedContent() }
    }
}

private struct EodScopedContent: View {
    @Environment(\.ledgerFilter) private var ledger
    @EnvironmentObject private var auth: AuthStore
    @State private var date = Date()
    @State private var report: EodReport?
    @State private var activeRequest: UUID?
    @State private var errorMessage: String?

    private var loading: Bool { activeRequest != nil }
    private var matchingReport: EodReport? {
        guard !loading, report?.date == requestDay else { return nil }
        return report
    }

    private var requestDay: String {
        FinanceDay.string(date)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.lg) {
                AdaptiveDatePicker("Report date", selection: $date, in: ...Date(), displayedComponents: .date)

                if loading {
                    HStack {
                        ProgressView()
                        Text("Loading...").foregroundStyle(Theme.muted)
                    }
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundStyle(.red)
                }

                if let report = matchingReport {
                    StatGrid(stats: [
                        ("Sales invoiced", AppFormat.money(report.sales.summary.total)),
                        ("Payments collected", AppFormat.money(report.payments.summary.total)),
                        ("Expenses paid", AppFormat.money(report.expenses.total)),
                        ("Net income", AppFormat.money(report.pnl.netIncome))
                    ])

                    salesPanel(report)
                    paymentsPanel(report)
                    expensesPanel(report)
                    pnlPanel(report)
                    if !report.cashMovement.isEmpty {
                        cashMovementPanel(report)
                    }
                }
            }
            .padding(Theme.Space.lg)
        }
        .background(Theme.background)
        .workbookExport(.eod(requestDay), enabled: matchingReport != nil)
        .task(id: requestDay) { await load(requestDay) }
        .refreshable { await load(requestDay) }
    }

    private func panel<Content: View>(_ title: String, subtitle: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            Text(title)
                .font(.headline)
                .foregroundStyle(Theme.text)
            if let subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Theme.Space.md)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.sm).stroke(Theme.border))
    }

    private func salesPanel(_ report: EodReport) -> some View {
        panel(
            "Sales",
            subtitle: "\(report.sales.summary.count) invoice(s) · subtotal \(AppFormat.money(report.sales.summary.subtotal)) · tax \(AppFormat.money(report.sales.summary.tax))"
        ) {
            if report.sales.items.isEmpty {
                Text("No sales this day.").font(.subheadline).foregroundStyle(Theme.muted)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(report.sales.items.enumerated()), id: \.offset) { _, sale in
                        VStack(alignment: .leading, spacing: 2) {
                            AdaptiveStack {
                                Text(sale.saleRef ?? "—")
                                    .font(.subheadline)
                                    .fontWeight(.semibold)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text(AppFormat.money(sale.total))
                                    .font(.subheadline)
                                    .fontWeight(.semibold)
                            }
                            AdaptiveStack {
                                Text("\(AppFormat.dateTime(sale.at)) · \(sale.customer) · \(sale.soldBy)")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text(sale.status)
                            }
                            .font(.caption)
                            .foregroundStyle(Theme.muted)
                            SaleFulfillmentBadge(fulfillment: sale.fulfillment)
                        }
                        .padding(.vertical, Theme.Space.xs)
                        Divider()
                    }
                    AdaptiveStack {
                        Text("Total").fontWeight(.semibold)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(AppFormat.money(report.sales.summary.total)).fontWeight(.semibold)
                    }
                    .font(.subheadline)
                    .padding(.top, Theme.Space.xs)
                }
            }
        }
    }

    private func paymentsPanel(_ report: EodReport) -> some View {
        panel(
            "Payments",
            subtitle: "\(report.payments.summary.count) payment(s) · \(AppFormat.money(report.payments.summary.total))"
        ) {
            if report.payments.items.isEmpty {
                Text("No payments this day.").font(.subheadline).foregroundStyle(Theme.muted)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Theme.Space.sm) {
                        ForEach(report.payments.byMethod, id: \.method) { m in
                            Text("\(m.method): \(AppFormat.money(m.amount)) (\(m.count))")
                                .font(.caption)
                                .padding(.horizontal, Theme.Space.sm)
                                .padding(.vertical, 4)
                                .background(Theme.background)
                                .clipShape(Capsule())
                        }
                    }
                }
                VStack(spacing: 0) {
                    ForEach(Array(report.payments.items.enumerated()), id: \.offset) { _, payment in
                        AdaptiveStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(payment.method)
                                    .font(.subheadline)
                                    .fontWeight(.semibold)
                                Text("\(AppFormat.dateTime(payment.at))\(payment.reference.map { " · \($0)" } ?? "")")
                                    .font(.caption)
                                    .foregroundStyle(Theme.muted)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(AppFormat.money(payment.amount))
                                    .font(.subheadline)
                                    .fontWeight(.semibold)
                                if payment.surcharge > 0 {
                                    Text("+\(AppFormat.money(payment.surcharge)) fee")
                                        .font(.caption)
                                        .foregroundStyle(Theme.muted)
                                }
                            }
                        }
                        .padding(.vertical, Theme.Space.xs)
                        Divider()
                    }
                }
            }
        }
    }

    private func expensesPanel(_ report: EodReport) -> some View {
        panel(
            "Expenses",
            subtitle: "\(report.expenses.items.count) payment(s) · \(AppFormat.money(report.expenses.total))"
        ) {
            if report.expenses.items.isEmpty {
                Text("No expenses this day.").font(.subheadline).foregroundStyle(Theme.muted)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(report.expenses.items.enumerated()), id: \.offset) { _, expense in
                        AdaptiveStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(expense.memo ?? "—")
                                    .font(.subheadline)
                                Text(AppFormat.dateTime(expense.at))
                                    .font(.caption)
                                    .foregroundStyle(Theme.muted)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Text(AppFormat.money(expense.amount))
                                .font(.subheadline)
                                .fontWeight(.semibold)
                        }
                        .padding(.vertical, Theme.Space.xs)
                        Divider()
                    }
                }
            }
        }
    }

    private func pnlPanel(_ report: EodReport) -> some View {
        panel("Profit & loss") {
            pnlList("Revenue", rows: report.pnl.revenue, total: report.pnl.revenueTotal)
            pnlList("Expenses (incl. COGS)", rows: report.pnl.expenses, total: report.pnl.expensesTotal)
            Divider()
            AdaptiveStack {
                Text("Net income").fontWeight(.bold)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(AppFormat.money(report.pnl.netIncome))
                    .fontWeight(.bold)
                    .foregroundStyle(report.pnl.netIncome >= 0 ? Color.green : Color.red)
            }
        }
    }

    private func pnlList(_ title: String, rows: [Pnl.Line], total: Double) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text(title)
                .font(.subheadline)
                .fontWeight(.semibold)
            if rows.isEmpty {
                Text("No activity.").font(.caption).foregroundStyle(Theme.muted)
            }
            ForEach(rows, id: \.code) { row in
                AdaptiveStack {
                    Text("\(row.code) \(row.name)")
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(AppFormat.money(row.total))
                        .font(.caption)
                }
            }
            AdaptiveStack {
                Text("Total \(title.lowercased())")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(AppFormat.money(total))
                    .font(.caption)
                    .fontWeight(.semibold)
            }
        }
    }

    private func cashMovementPanel(_ report: EodReport) -> some View {
        panel("Cash movement") {
            VStack(spacing: 0) {
                ForEach(report.cashMovement, id: \.code) { row in
                    AdaptiveStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.name)
                                .font(.subheadline)
                                .fontWeight(.semibold)
                            Text("\(row.code) · in \(AppFormat.money(row.incoming)) · out \(AppFormat.money(row.out))")
                                .font(.caption)
                                .foregroundStyle(Theme.muted)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Text(AppFormat.money(row.net))
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .foregroundStyle(row.net >= 0 ? Color.green : Color.red)
                    }
                    .padding(.vertical, Theme.Space.xs)
                    Divider()
                }
            }
        }
    }

    @MainActor
    private func load(_ day: String) async {
        guard !Task.isCancelled, day == requestDay, DestinationRegistry.isVisible("eod", auth: auth) else { return }
        let session = AppSessionIdentity(auth)
        let id = UUID()
        activeRequest = id
        defer { if activeRequest == id { activeRequest = nil } }
        errorMessage = nil
        do {
            let loaded = try await EodAPI(warehouseID: ledger.warehouseID).report(date: day)
            guard activeRequest == id, day == requestDay, !Task.isCancelled, session.isCurrent(auth) else { return }
            guard loaded.date == day else { throw URLError(.badServerResponse) }
            report = loaded
        } catch {
            guard activeRequest == id, day == requestDay, !Task.isCancelled, session.isCurrent(auth),
                  !isFinanceRequestCancellation(error) else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load the report."
            report = nil
        }
    }
}

private func isFinanceRequestCancellation(_ error: Error) -> Bool {
    if error is CancellationError {
        return true
    }

    return (error as? URLError)?.code == .cancelled
}

private func financeResult<T>(_ operation: () async throws -> T) async -> Result<T, Error> {
    do { return .success(try await operation()) }
    catch { return .failure(error) }
}
