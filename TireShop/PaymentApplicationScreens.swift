import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

private let paymentApplicationUploadTypes: [UTType] = [.pdf, .jpeg, .png, .webP, .heic, .heif]
    + [UTType(filenameExtension: "docx"), UTType(filenameExtension: "xlsx")].compactMap { $0 }

// Payment applications are intentionally rendered like compact ledger cards:
// the document number anchors each row, status is always visible, and money is
// set apart from supporting metadata. This keeps the approval queue scannable
// without recreating the web console's wide tables on a phone.

private let paymentApplicationStatuses = [
    "DRAFT",
    "PENDING_APPROVAL",
    "APPROVED",
    "PARTIALLY_PAID",
    "PAID",
    "REJECTED",
    "VOID"
]

private let paymentApplicationPurposes = [
    "GOODS",
    "LOGISTICS",
    "CUSTOMS",
    "WAREHOUSING",
    "OTHER"
]

private func paymentApplicationLabel(_ value: String) -> String {
    switch value {
    case "PENDING_APPROVAL": return "Pending approval"
    case "PARTIALLY_PAID": return "Partially paid"
    default: return value.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

private func paymentApplicationMoney(_ amount: Double, currency: String) -> String {
    let formatter = NumberFormatter()
    formatter.numberStyle = .currency
    formatter.currencyCode = currency.uppercased()
    formatter.locale = Locale(identifier: "en_US")
    return formatter.string(from: NSNumber(value: amount))
        ?? "\(currency.uppercased()) \(String(format: "%.2f", amount))"
}

/// Keeps an ambiguous payment/email attempt stable across sheet dismissal or
/// app termination. Only a SHA-256 fingerprint and UUID are persisted; no bank,
/// recipient, note, or reference data is written to UserDefaults.
///
/// Once an attempt exists it stays locked to its key until the caller receives
/// a definitive outcome and clears it. A changed form is intentionally sent
/// with that same key first: the server can then replay the original operation
/// or reject the mismatch without performing a second financial side effect.
struct PaymentApplicationSubmissionIdentity {
    private struct Stored: Codable {
        let fingerprint: String
        let idempotencyKey: String
    }

    private let storageKey: String
    private let defaults: UserDefaults

    init(
        kind: String,
        applicationID: String,
        userID: String?,
        defaults: UserDefaults = .standard
    ) {
        storageKey = [
            "payment-application-attempt",
            kind,
            userID ?? "unknown-user",
            applicationID
        ].joined(separator: ":")
        self.defaults = defaults
    }

    func key<Body: Encodable>(for body: Body) throws -> String {
        if let data = defaults.data(forKey: storageKey),
           let stored = try? JSONDecoder().decode(Stored.self, from: data)
        {
            return stored.idempotencyKey
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let fingerprint = SHA256.hash(data: try encoder.encode(body))
            .map { String(format: "%02x", $0) }
            .joined()

        let key = UUID().uuidString
        let stored = Stored(fingerprint: fingerprint, idempotencyKey: key)
        defaults.set(try JSONEncoder().encode(stored), forKey: storageKey)
        return key
    }

    func clear() {
        defaults.removeObject(forKey: storageKey)
    }
}

private struct PaymentApplicationStatusBadge: View {
    let status: PaymentApplicationStatus

    private var color: Color {
        switch status {
        case "APPROVED": return .blue
        case "PARTIALLY_PAID": return .orange
        case "PAID": return Theme.success
        case "REJECTED", "VOID": return Theme.danger
        case "PENDING_APPROVAL": return .purple
        default: return Theme.muted
        }
    }

    var body: some View {
        Text(paymentApplicationLabel(status).uppercased())
            .font(.system(.caption2, design: .rounded).weight(.bold))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .foregroundStyle(color)
            .background(color.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
    }
}

struct PaymentApplicationsNativeView: View {
    private enum Scope: String, CaseIterable {
        case mine = "Mine"
        case all = "All"
    }

    @EnvironmentObject private var auth: AuthStore

    @State private var scope: Scope = .mine
    @State private var status = ""
    @State private var q = ""
    @StateObject private var store = PaymentApplicationsListStore()

    private var data: Paged<PaymentApplicationRow>? { store.data }
    private var loading: Bool { store.loading }
    private var errorMessage: String? { store.errorMessage }
    private var filter: PaymentApplicationListFilter {
        PaymentApplicationListFilter(view: scope.rawValue.lowercased(), query: q.nilIfBlank, status: status.nilIfBlank)
    }

    private var totalPages: Int {
        guard let data, data.pageSize > 0 else { return 1 }
        return max(1, (data.total + data.pageSize - 1) / data.pageSize)
    }

    var body: some View {
        AdaptiveFilterList(page: data?.page, onRefresh: { await load() }) {
            VStack(spacing: Theme.Space.sm) {
                SectionTabs("View", selection: $scope, options: Scope.allCases, label: \.rawValue)

                AdaptiveStack(spacing: Theme.Space.sm) {
                    Picker("Status", selection: $status) {
                        Text("All statuses").tag("")
                        ForEach(paymentApplicationStatuses, id: \.self) { value in
                            Text(paymentApplicationLabel(value)).tag(value)
                        }
                    }
                    .pickerStyle(.menu)

                    if auth.has("paymentapps.manage") {
                        NavigationLink(value: AppRoute.paymentApplicationEditor(id: nil, vendorId: nil)) {
                            Label("New", systemImage: "plus")
                                .font(.subheadline.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
            .padding(.horizontal, Theme.Space.lg)
            .padding(.vertical, Theme.Space.sm)
            .background(Theme.background)
        } rows: {
            if loading && data == nil {
                LoadingView(label: "Loading payment applications...")
            } else if let errorMessage, data == nil {
                RetryView(message: errorMessage) { Task { await load() } }
            } else if let data, data.items.isEmpty, errorMessage == nil {
                EmptyStateView(text: "No payment applications match these filters.")
            } else if let data {
                if let errorMessage {
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundStyle(Theme.danger)
                    Button("Retry") { Task { await store.retry() } }
                        .disabled(loading)
                }

                ForEach(data.items) { application in
                    NavigationLink(value: AppRoute.paymentApplicationDetail(application.id)) {
                        PaymentApplicationListRow(application: application)
                    }
                }

                if data.total > data.pageSize {
                    AdaptiveStack {
                        Button("Previous") {
                            Task { await load(page: max(1, data.page - 1)) }
                        }
                        .disabled(data.page <= 1 || loading)
                        Text("Page \(data.page) of \(totalPages)")
                            .font(.caption)
                            .foregroundStyle(Theme.muted)
                            .frame(maxWidth: .infinity)
                        Button("Next") {
                            Task { await load(page: min(totalPages, data.page + 1)) }
                        }
                        .disabled(data.page >= totalPages || loading)
                    }
                    .buttonStyle(.borderless)
                }
            } else {
                LoadingView(label: "Loading payment applications...")
            }
        }
        .searchable(text: $q, prompt: "Reference or payee")
        .task(id: filter) {
            await store.load(filter: filter, page: store.page, debounceSearch: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: .paymentApplicationsChanged)) { _ in
            Task { await load() }
        }
        .onDisappear { store.invalidate() }
    }

    @MainActor
    private func load(page: Int? = nil) async {
        await store.load(filter: filter, page: page ?? store.page)
    }
}

/// The one-line identification the reject sheet shows above the reason field.
func paymentApplicationSummary(_ row: PaymentApplicationRow) -> String {
    "\(row.ref) · \(row.vendor) · \(paymentApplicationMoney(row.totalAmount, currency: row.currency))"
}

/// One payment application waiting on a signature, as it appears in the shop's
/// single approval queue on Approvals.
///
/// These documents run their own PENDING_APPROVAL state machine rather than an
/// `ApprovalRequest` row, so they are loaded from their own endpoint and merged
/// into that screen rather than arriving with the generic queue.
struct PaymentApplicationApprovalCard: View {
    let row: PaymentApplicationRow
    let canDecide: Bool
    let deciding: Bool
    let onApprove: () -> Void
    let onReject: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            AdaptiveStack(spacing: Theme.Space.sm) {
                Text("Approve payment application")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.text)
                PaymentApplicationStatusBadge(status: row.status)
            }

            Text("\(row.ref) · \(row.vendor) · \(paymentApplicationMoney(row.totalAmount, currency: row.currency))")
                .font(.subheadline)
                .foregroundStyle(Theme.text)

            Text("Requested by \(row.requestedBy) · \(AppFormat.calendarDate(row.requestedAt))")
                .font(.caption)
                .foregroundStyle(Theme.muted)

            VStack(alignment: .leading, spacing: 2) {
                metaRow("Purpose", paymentApplicationLabel(row.purpose))
                metaRow("Bills to pay", "\(row.lineCount)")
                metaRow("Attachments", "\(row.attachmentCount)")
                if row.plannedPayAt != nil {
                    metaRow("Planned pay", AppFormat.calendarDate(row.plannedPayAt))
                }
            }

            AdaptiveStack(spacing: Theme.Space.sm) {
                // The bills and the bank snapshot frozen at submit are what an
                // approver actually signs; Back returns to the queue.
                NavigationLink(value: AppRoute.paymentApplicationDetail(row.id)) {
                    Text("Details").font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)

                if canDecide {
                    Button(action: onApprove) {
                        Text("Approve").font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)

                    Button(role: .destructive, action: onReject) {
                        Text("Reject").font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                }

                if deciding { ProgressView() }
            }
            .disabled(deciding)
        }
        .padding(.vertical, Theme.Space.xs)
    }

    private func metaRow(_ label: String, _ value: String) -> some View {
        AdaptiveStack(alignment: .firstTextBaseline, spacing: Theme.Space.sm) {
            Text(label)
                .font(.caption)
                .foregroundStyle(Theme.muted)
            Text(value)
                .font(.caption.weight(.medium))
                .foregroundStyle(Theme.text)
        }
    }
}

private struct PaymentApplicationListRow: View {
    let application: PaymentApplicationRow

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            AdaptiveStack(alignment: .firstTextBaseline) {
                Text(application.ref)
                    .font(.system(.body, design: .monospaced).weight(.bold))
                    .foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                PaymentApplicationStatusBadge(status: application.status)
            }

            Text(application.vendor)
                .font(.headline)
                .foregroundStyle(Theme.text)

            AdaptiveStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(paymentApplicationLabel(application.purpose))
                    Text("Requested by \(application.requestedBy) · \(AppFormat.calendarDate(application.requestedAt))")
                }
                .font(.caption)
                .foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(paymentApplicationMoney(application.totalAmount, currency: application.currency))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.text)
                    if application.paidAmount > 0 {
                        Text("\(paymentApplicationMoney(application.totalAmount - application.paidAmount, currency: application.currency)) left")
                            .font(.caption2)
                            .foregroundStyle(Theme.muted)
                    }
                }
            }
        }
        .padding(.vertical, Theme.Space.xs)
    }
}

struct PaymentApplicationEditorNativeView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var auth: AuthStore

    let id: String?
    let presetVendorId: String?

    @State private var vendorOptions: [PaymentApplicationOpenBillVendor] = []
    @State private var vendorId: String
    @State private var vendorName = ""
    @StateObject private var resources = PaymentApplicationResourcesStore()
    @State private var currency = "USD"
    @State private var purpose = "GOODS"
    @State private var requestedAt = Date()
    @State private var plannedPayAt = Date()
    @State private var hasPlannedPayAt = false
    @State private var note = ""
    @State private var loading = true
    @State private var saving = false
    @State private var errorMessage: String?
    @State private var visible = true

    private var isEditing: Bool { id != nil }

    private var total: Double {
        resources.selectedBillIDs.reduce(0) { result, billID in
            result + (PaymentApplicationAmount.parse(resources.amounts[billID] ?? "") ?? 0)
        }
    }

    init(id: String?, presetVendorId: String?) {
        self.id = id
        self.presetVendorId = presetVendorId
        _vendorId = State(initialValue: presetVendorId ?? "")
    }

    var body: some View {
        Group {
            if loading {
                LoadingView(label: isEditing ? "Loading draft..." : "Loading open bills...")
            } else {
                Form {
                    Section("Details") {
                        if isEditing {
                            LabeledContent("Payee", value: vendorName)
                        } else {
                            FormOptionPicker(title: "Payee", selection: Binding(
                                get: { vendorId },
                                set: { value in
                                    vendorId = value
                                    reloadResources()
                                }
                            ), options: vendorOptions, id: \.vendorId, placeholder: "Select payee") { option in
                                "\(option.vendor ?? option.vendorId) · \(paymentApplicationMoney(option.applicable, currency: currency))"
                            }
                        }

                        FormOptionPicker(title: "Purpose", selection: $purpose, options: paymentApplicationPurposes,
                                         id: \.self, label: paymentApplicationLabel)

                        TextField("Currency", text: Binding(
                            get: { currency },
                            set: { value in
                                let normalized = String(value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().prefix(8))
                                guard normalized != currency else { return }
                                currency = normalized
                                reloadResources()
                            }
                        ))
                        .textInputAutocapitalization(.characters)

                        AdaptiveDatePicker("Request date", selection: $requestedAt, displayedComponents: .date)
                        Toggle("Plan a payment date", isOn: $hasPlannedPayAt)
                        if hasPlannedPayAt {
                            AdaptiveDatePicker("Planned payment", selection: $plannedPayAt, displayedComponents: .date)
                        }

                        FormOptionPicker(title: "Pay to", selection: Binding(
                            get: { resources.bankAccountId },
                            set: { resources.selectBankAccount($0) }
                        ), options: resources.bankOptions, id: \.id,
                            placeholder: resources.banksLoading ? "Loading accounts..." : resources.bankOptions.isEmpty ? "No active account" : "Select account"
                        ) { account in
                            "\(account.label?.nilIfBlank ?? account.bankName) · \(account.accountMasked)"
                        }
                        .disabled(!resources.canSelectBank(vendorId: vendorId, currency: currency))
                    }

                    Section("Bills") {
                        if vendorId.isEmpty {
                            Text("Choose a payee to see open bills.")
                                .foregroundStyle(Theme.muted)
                        } else if resources.billsLoading {
                            ProgressView("Loading open bills...")
                        } else if resources.bills.isEmpty {
                            Text("This payee has no applicable open bills.")
                                .foregroundStyle(Theme.muted)
                        }

                        ForEach(resources.bills) { bill in
                            PaymentApplicationBillDraftRow(
                                bill: bill,
                                currency: currency,
                                selected: Binding(
                                    get: { resources.selectedBillIDs.contains(bill.id) },
                                    set: { selected in resources.toggle(bill, selected: selected) }
                                ),
                                amount: Binding(
                                    get: { resources.amounts[bill.id] ?? "" },
                                    set: { resources.amounts[bill.id] = $0 }
                                ),
                                note: Binding(
                                    get: { resources.lineNotes[bill.id] ?? "" },
                                    set: { resources.lineNotes[bill.id] = $0 }
                                )
                            )
                        }
                    }
                    .disabled(!resources.canSelectBills(vendorId: vendorId))

                    Section("Summary") {
                        LabeledContent("Requested total", value: paymentApplicationMoney(total, currency: currency))
                        TextField("Note (optional)", text: $note, axis: .vertical)
                            .lineLimit(2...6)
                    }

                    if let message = errorMessage ?? resources.errorMessage {
                        Section {
                            Text(message)
                                .font(.subheadline)
                                .foregroundStyle(Theme.danger)
                            if resources.billsError != nil || resources.banksError != nil {
                                Button("Retry bills and bank accounts") { reloadResources() }
                            } else if !resources.canSelectBills(vendorId: vendorId) {
                                Button("Retry") { Task { await initialLoad() } }
                            }
                        }
                    }
                }
                .disabled(saving || !auth.has("paymentapps.manage"))
            }
        }
        .navigationTitle(isEditing ? "Edit application" : "New application")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(saving ? "Saving..." : "Save") { Task { await save() } }
                    .disabled(saving || loading || !auth.has("paymentapps.manage")
                        || !resources.ownsSelections(vendorId: vendorId, currency: currency))
            }
        }
        .task { await initialLoad() }
        .onAppear { visible = true }
        .onDisappear { visible = false; resources.invalidate() }
    }

    @MainActor
    private func initialLoad() async {
        let session = AppSessionIdentity(auth)
        loading = true
        errorMessage = nil
        defer { loading = false }
        do {
            async let vendorsTask = PaymentApplicationsAPI().openBillVendors()
            if let id {
                async let draftTask = PaymentApplicationsAPI().get(id: id)
                let (loadedVendors, draft) = try await (vendorsTask, draftTask)
                guard visible, session.isCurrent(auth), !Task.isCancelled else { return }
                vendorOptions = loadedVendors
                vendorId = draft.vendor.id
                vendorName = draft.vendor.name
                currency = draft.currency
                purpose = draft.purpose
                requestedAt = PaymentApplicationDay.date(draft.requestedAt) ?? Date()
                let planned = PaymentApplicationDay.date(draft.plannedPayAt)
                plannedPayAt = planned ?? requestedAt
                hasPlannedPayAt = planned != nil
                note = draft.note ?? ""
                let amounts = Dictionary(uniqueKeysWithValues: draft.lines.map {
                    ($0.containerCostId, String(format: "%.2f", $0.amount))
                })
                let lineNotes = Dictionary(uniqueKeysWithValues: draft.lines.map {
                    ($0.containerCostId, $0.note ?? "")
                })
                async let openTask = PaymentApplicationsAPI().openBills(vendorId: draft.vendor.id)
                async let banksTask = PaymentApplicationsAPI().bankOptions(vendorId: draft.vendor.id, currency: draft.currency)
                let (open, banks) = try await (openTask, banksTask)
                guard visible, session.isCurrent(auth), !Task.isCancelled else { return }
                var known = Dictionary(uniqueKeysWithValues: open.map { ($0.id, $0) })
                for line in draft.lines where known[line.containerCostId] == nil {
                    known[line.containerCostId] = PaymentApplicationOpenBill(
                        id: line.containerCostId,
                        vendor: draft.vendor.name,
                        vendorId: draft.vendor.id,
                        category: line.category,
                        description: line.description ?? line.cost.description,
                        reference: line.vendorRef ?? line.cost.reference,
                        poReference: line.poReference,
                        amount: line.billAmount,
                        amountPaid: line.cost.amountPaid,
                        committed: 0,
                        applicable: max(0, line.amount - line.paidAmount),
                        occurredAt: draft.requestedAt,
                        dueAt: nil,
                        createdAt: draft.requestedAt
                    )
                }
                resources.seed(vendorId: draft.vendor.id, currency: draft.currency,
                    bills: known.values.sorted { $0.occurredAt < $1.occurredAt }, bankOptions: banks,
                    preferredBankId: draft.bank.accountId, selectedBillIDs: Set(draft.lines.map(\.containerCostId)),
                    amounts: amounts, lineNotes: lineNotes)
            } else {
                let vendors = try await vendorsTask
                guard visible, session.isCurrent(auth), !Task.isCancelled else { return }
                vendorOptions = vendors
                let request = resources.prepare(vendorId: vendorId, currency: currency)
                await resources.load(request)
            }
        } catch {
            guard visible, session.isCurrent(auth), !Task.isCancelled else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription
                ?? "Could not prepare the application."
        }
    }

    @MainActor
    private func reloadResources() {
        errorMessage = nil
        let request = resources.prepare(vendorId: vendorId, currency: currency)
        Task { await resources.load(request) }
    }

    @MainActor
    private func save() async {
        guard !saving, !loading, auth.has("paymentapps.manage") else { return }
        guard !vendorId.isEmpty else { errorMessage = "Select a payee."; return }
        guard resources.ownsSelections(vendorId: vendorId, currency: currency) else {
            errorMessage = "Wait for this payee's bills and bank accounts, then select an active account and at least one bill."
            return
        }
        let session = AppSessionIdentity(auth)

        var lines: [PaymentApplicationLineInput] = []
        for billID in resources.selectedBillIDs.sorted() {
            guard let amount = PaymentApplicationAmount.parse(resources.amounts[billID] ?? "") else {
                errorMessage = "Every selected bill needs a positive amount with at most two decimal places."
                return
            }
            if let bill = resources.bills.first(where: { $0.id == billID }), amount > bill.applicable + 0.005, !isEditing {
                errorMessage = "An amount exceeds the bill's applicable balance."
                return
            }
            lines.append(PaymentApplicationLineInput(
                containerCostId: billID,
                amount: amount,
                note: resources.lineNotes[billID]?.nilIfBlank
            ))
        }

        saving = true
        errorMessage = nil
        defer { saving = false }
        do {
            if let id {
                _ = try await PaymentApplicationsAPI().update(
                    id: id,
                    body: PaymentApplicationUpdateInput(
                        bankAccountId: resources.bankAccountId,
                        currency: currency,
                        purpose: purpose,
                        requestedAt: ShopClock.dayString(from: requestedAt),
                        plannedPayAt: hasPlannedPayAt ? ShopClock.dayString(from: plannedPayAt) : nil,
                        note: note.nilIfBlank,
                        lines: lines
                    )
                )
            } else {
                _ = try await PaymentApplicationsAPI().create(PaymentApplicationCreateInput(
                    vendorId: vendorId,
                    bankAccountId: resources.bankAccountId,
                    currency: currency,
                    purpose: purpose,
                    requestedAt: ShopClock.dayString(from: requestedAt),
                    plannedPayAt: hasPlannedPayAt ? ShopClock.dayString(from: plannedPayAt) : nil,
                    note: note.nilIfBlank,
                    lines: lines
                ))
            }
            guard visible, session.isCurrent(auth), !Task.isCancelled else { return }
            NotificationCenter.default.post(name: .paymentApplicationsChanged, object: nil)
            dismiss()
        } catch {
            guard visible, session.isCurrent(auth), !Task.isCancelled else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not save the application."
        }
    }
}

private struct PaymentApplicationBillDraftRow: View {
    let bill: PaymentApplicationOpenBill
    let currency: String
    @Binding var selected: Bool
    @Binding var amount: String
    @Binding var note: String

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            Toggle(isOn: $selected) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(bill.description?.nilIfBlank ?? paymentApplicationLabel(bill.category))
                        .font(.subheadline.weight(.semibold))
                    Text([bill.purchaseOrderRef, bill.poReference, bill.reference].compactMap { $0?.nilIfBlank }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                }
            }

            AdaptiveStack {
                Text("Bill \(AppFormat.calendarDate(bill.occurredAt)) · \(dueLabel(bill.dueAt))")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("Available \(paymentApplicationMoney(bill.applicable, currency: currency))")
            }
            .font(.caption2)
            .foregroundStyle(Theme.muted)

            if selected {
                TextField("Amount", text: $amount)
                    .keyboardType(.decimalPad)
                TextField("Line note (optional)", text: $note)
            }
        }
        .padding(.vertical, 2)
    }

    private func dueLabel(_ value: String?) -> String {
        guard let value, let due = ShopClock.date(fromDayString: String(value.prefix(10))) else {
            return "No due date"
        }
        let today = ShopClock.startOfDay()
        let days = ShopClock.calendar.dateComponents([.day], from: today, to: due).day ?? 0
        switch days {
        case 0: return "Due today"
        case 1: return "1 day left"
        case 2...: return "\(days) days left"
        case -1: return "1 day overdue"
        default: return "\(abs(days)) days overdue"
        }
    }
}

extension Notification.Name {
    static let paymentApplicationsChanged = Notification.Name("paymentApplicationsChanged")
}

struct PaymentApplicationDetailNativeView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @EnvironmentObject private var navigation: AppNavigationModel
    @Environment(\.dismiss) private var dismiss

    let id: String

    @State private var application: PaymentApplicationDetail?
    @State private var loading = false
    @State private var actionLoading = false
    @State private var errorMessage: String?
    @State private var requestID = 0
    @State private var paymentPresented = false
    @State private var emailPresented = false
    @State private var preparingAttachment = false
    @State private var pendingAttachment: DocumentUploadDraft?
    @State private var confirmingDiscardAndLeave = false
    @State private var preview: PreviewFile?
    @State private var removeAttachmentTarget: PaymentApplicationAttachment?
    @State private var relatedDocumentsPresented = false
    @State private var confirmingAction: String?

    private var canManage: Bool { auth.has("paymentapps.manage") }
    private var canApprove: Bool {
        auth.has("paymentapps.view")
            && auth.has("paymentapps.viewAll")
            && auth.has("paymentapps.approve")
    }
    private var canPay: Bool { auth.has("paymentapps.pay") }
    private var canRegister: Bool { canPay && auth.has("payables.pay") }
    private var canSend: Bool { auth.has("paymentapps.send") && auth.user?.isDemo != true }
    private var canVoid: Bool { auth.has("paymentapps.void") }

    var body: some View {
        Group {
            if loading && application == nil {
                LoadingView(label: "Loading application...")
            } else if let errorMessage, application == nil {
                RetryView(message: errorMessage) { Task { await load() } }
            } else if let application {
                content(application)
            } else {
                LoadingView(label: "Loading application...")
            }
        }
        .background(Theme.background)
        .navigationTitle(application?.ref ?? "Payment application")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(preparingAttachment || pendingAttachment != nil)
        .interactiveDismissDisabled(preparingAttachment || pendingAttachment != nil)
        .toolbar {
            if preparingAttachment || pendingAttachment != nil {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        confirmingDiscardAndLeave = true
                    } label: {
                        Label(i18n.t("common.back"), systemImage: "chevron.left")
                    }
                    .disabled(actionLoading || preparingAttachment)
                }
            }
            if let application {
                AppOverflowMenu(
                    title: i18n.t("common.actions"),
                    isLoading: actionLoading,
                    isDisabled: preparingAttachment || pendingAttachment != nil
                ) {
                    actionMenu(application)
                }
            }
        }
        .task { if application == nil { await load() } }
        .refreshable { await load() }
        .sheet(isPresented: $paymentPresented) {
            if let application {
                PaymentApplicationPaymentSheet(application: application) {
                    paymentPresented = false
                    Task { await load() }
                }
            }
        }
        .sheet(isPresented: $emailPresented, onDismiss: { Task { await load() } }) {
            if let application, canSend {
                PaymentApplicationEmailSheet(application: application) {
                    emailPresented = false
                }
            }
        }
        .sheet(item: $preview) { file in
            QuickLookSheet(url: file.url)
        }
        .sheet(isPresented: $relatedDocumentsPresented) {
            PaymentApplicationRelatedDocumentsSheet(applicationId: id) {
                await load()
            }
        }
        .alert(i18n.t("documentUpload.leaveTitle"), isPresented: $confirmingDiscardAndLeave) {
            Button(i18n.t("common.cancel"), role: .cancel) {}
            Button(i18n.t("documentUpload.discardAndLeave"), role: .destructive) {
                pendingAttachment = nil
                dismiss()
            }
        } message: {
            Text(i18n.t("documentUpload.leaveMessage"))
        }
        .alert("Remove this document?", isPresented: Binding(
            get: { removeAttachmentTarget != nil },
            set: { if !$0 { removeAttachmentTarget = nil } }
        )) {
            Button("Cancel", role: .cancel) { removeAttachmentTarget = nil }
            Button("Remove", role: .destructive) { Task { await removeAttachment() } }
        } message: {
            Text("The document stays in prior email history, but is removed from this application.")
        }
        .confirmationDialog(
            confirmationTitle,
            isPresented: Binding(
                get: { confirmingAction != nil },
                set: { if !$0 { confirmingAction = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let action = confirmingAction {
                Button(confirmationButton(action), role: action == "void" ? .destructive : nil) {
                    confirmingAction = nil
                    Task { await runAction(action) }
                }
                Button("Cancel", role: .cancel) { confirmingAction = nil }
            }
        } message: {
            Text(confirmationMessage)
        }
    }

    @ViewBuilder
    private func actionMenu(_ application: PaymentApplicationDetail) -> some View {
        let status = application.status
        if canManage && status == "DRAFT" {
            NavigationLink(value: AppRoute.paymentApplicationEditor(id: application.id, vendorId: nil)) {
                Label("Edit draft", systemImage: "pencil")
            }
            Button { confirmingAction = "submit" } label: {
                Label("Submit for approval", systemImage: "paperplane")
            }
        }
        if canManage && status == "PENDING_APPROVAL" {
            Button { confirmingAction = "withdraw" } label: {
                Label("Withdraw", systemImage: "arrow.uturn.backward")
            }
        }
        // Signing off happens in the shop's one approval queue, not here.
        if canApprove && status == "PENDING_APPROVAL" {
            Button {
                navigation.selectDestination("approvals")
            } label: {
                Label("Decide in Approvals", systemImage: "checkmark.seal")
            }
        }
        if canManage && status == "REJECTED" {
            Button { Task { await runAction("reopen") } } label: {
                Label("Reopen as draft", systemImage: "arrow.counterclockwise")
            }
        }
        if canRegister && ["APPROVED", "PARTIALLY_PAID"].contains(status) {
            Button { paymentPresented = true } label: {
                Label("Register payment", systemImage: "banknote")
            }
        }
        if canPay && status == "PARTIALLY_PAID" {
            Button { confirmingAction = "cancel-remaining" } label: {
                Label("Cancel remaining", systemImage: "slash.circle")
            }
        }
        if canPay && status == "PAID" && application.remainingCancelledAt != nil {
            Button { confirmingAction = "restore-remaining" } label: {
                Label("Restore remaining", systemImage: "arrow.clockwise")
            }
        }
        if canSend && ["APPROVED", "PARTIALLY_PAID", "PAID"].contains(status) {
            Button { emailPresented = true } label: {
                Label("Email payee", systemImage: "envelope")
            }
        }
        Button { Task { await downloadPDF(application, variant: "application") } } label: {
            Label("Application PDF", systemImage: "doc.richtext")
        }
        if ["APPROVED", "PARTIALLY_PAID", "PAID"].contains(status) {
            Button { Task { await downloadPDF(application, variant: "notice") } } label: {
                Label("Payment notice PDF", systemImage: "doc.text")
            }
        }
        if canVoid && ["DRAFT", "REJECTED", "APPROVED"].contains(status) {
            Button(role: .destructive) { confirmingAction = "void" } label: {
                Label("Void application", systemImage: "nosign")
            }
        }
    }

    private var confirmationTitle: String {
        switch confirmingAction {
        case "submit": return "Submit for approval?"
        case "withdraw": return "Withdraw this application?"
        case "cancel-remaining": return "Cancel the remaining balance?"
        case "restore-remaining": return "Restore the remaining balance?"
        case "void": return "Void this application?"
        default: return "Confirm action"
        }
    }

    private var confirmationMessage: String {
        switch confirmingAction {
        case "submit":
            return "The bills, amount, and bank snapshot will be frozen for an approver to review."
        case "withdraw":
            return "The application returns to draft so it can be edited and submitted again."
        case "cancel-remaining":
            return "The unpaid approved balance will be released back to Accounts Payable."
        case "restore-remaining":
            return "The server will reclaim the released balance if it is still available."
        case "void":
            return "This retires the application and releases any balance it still holds."
        default:
            return ""
        }
    }

    private func confirmationButton(_ action: String) -> String {
        switch action {
        case "submit": return "Submit"
        case "withdraw": return "Withdraw"
        case "cancel-remaining": return "Cancel remaining"
        case "restore-remaining": return "Restore"
        case "void": return "Void"
        default: return "Continue"
        }
    }

    private func content(_ application: PaymentApplicationDetail) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.lg) {
                VStack(alignment: .leading, spacing: Theme.Space.sm) {
                    AdaptiveStack {
                        Text(application.ref)
                            .font(.system(.title3, design: .monospaced).weight(.bold))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        PaymentApplicationStatusBadge(status: application.status)
                    }
                    Text(application.vendor.name)
                        .font(.title2.weight(.bold))
                    Text("Requested by \(application.requestedBy.fullName) · \(AppFormat.calendarDate(application.requestedAt))")
                        .font(.subheadline)
                        .foregroundStyle(Theme.muted)
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundStyle(Theme.danger)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Theme.Space.md)
                        .background(Theme.danger.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
                }

                PaymentApplicationAmountRail(application: application)

                PaymentApplicationInfoCard(title: "Purpose & timing", systemImage: "calendar") {
                    paymentApplicationInfoRow("Purpose", paymentApplicationLabel(application.purpose))
                    paymentApplicationInfoRow("Requested", AppFormat.calendarDate(application.requestedAt))
                    paymentApplicationInfoRow("Planned payment", AppFormat.calendarDate(application.plannedPayAt))
                    if let note = application.note?.nilIfBlank {
                        Divider()
                        Text(note).font(.subheadline).foregroundStyle(Theme.muted)
                    }
                    if let decisionNote = application.decisionNote?.nilIfBlank {
                        Divider()
                        Text("Decision note: \(decisionNote)")
                            .font(.subheadline)
                            .foregroundStyle(Theme.danger)
                    }
                }

                PaymentApplicationBankCard(bank: application.bank)
                    .id(application.id)

                SectionHeader("Bills")
                VStack(spacing: 0) {
                    ForEach(application.lines) { line in
                        PaymentApplicationLineRow(line: line, currency: application.currency)
                        if line.id != application.lines.last?.id { Divider() }
                    }
                }
                .background(Theme.card)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.sm).stroke(Theme.border))

                paymentHistory(application)
                attachments(application)
                approvalHistory(application)
                emailHistory(application)
            }
            .padding(Theme.Space.lg)
        }
    }

    private func paymentHistory(_ application: PaymentApplicationDetail) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            SectionHeader("Payment history")
            let payments = application.supplierPayments ?? []
            if payments.isEmpty {
                Text("No payments registered.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.muted)
            } else {
                ForEach(payments, id: \.stableID) { payment in
                    VStack(alignment: .leading, spacing: 3) {
                        AdaptiveStack {
                            Text(payment.ref).font(.system(.subheadline, design: .monospaced).weight(.semibold))
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(paymentApplicationMoney(payment.total, currency: application.currency))
                                .font(.subheadline.weight(.semibold))
                        }
                        Text("\(AppFormat.calendarDate(payment.paidAt)) · \(payment.method ?? "Payment")")
                            .font(.caption)
                            .foregroundStyle(Theme.muted)
                        if let account = payment.fundingAccount {
                            Text("\(account.code) · \(account.name)")
                                .font(.caption)
                                .foregroundStyle(Theme.muted)
                        }
                    }
                    .padding(Theme.Space.md)
                    .background(Theme.card)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
                }
            }
        }
    }

    private func attachments(_ application: PaymentApplicationDetail) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            AdaptiveStack {
                SectionHeader("Documents")
                    .frame(maxWidth: .infinity, alignment: .leading)
                if canChangeAttachments(application) {
                    DocumentUploadSourcePicker(
                        disabled: actionLoading || pendingAttachment != nil,
                        preparing: $preparingAttachment,
                        onPrepared: { document in
                            pendingAttachment = document
                            Task { await uploadPendingAttachment() }
                        },
                        onError: { errorMessage = $0 },
                        titleKey: "pa.uploadAttachment",
                        filenamePrefix: "Payment application document",
                        allowedContentTypes: paymentApplicationUploadTypes
                    )
                    .font(.subheadline.weight(.semibold))
                }
            }

            if canChangeAttachments(application) {
                RemoteUploadButton(target: .application, recordID: application.id, onAttached: { _ in
                    Task { await load() }
                })
                .disabled(actionLoading || preparingAttachment || pendingAttachment != nil)
                Button(i18n.t("pa.fromPurchasing")) { relatedDocumentsPresented = true }
                    .disabled(actionLoading || preparingAttachment || pendingAttachment != nil)
                Text(i18n.t("pa.copyEvidenceNote"))
                    .font(.caption).foregroundStyle(Theme.muted)
            }

            if let pendingAttachment {
                VStack(alignment: .leading, spacing: Theme.Space.sm) {
                    Label(pendingAttachment.filename, systemImage: "doc.badge.clock")
                        .font(.subheadline)
                    if actionLoading {
                        ProgressView(i18n.t("documentUpload.uploading"))
                    } else {
                        AdaptiveStack {
                            if canChangeAttachments(application) {
                                Button(i18n.t("expenseReceipt.retry")) {
                                    Task { await uploadPendingAttachment() }
                                }
                            }
                            Button(i18n.t("documentUpload.discard"), role: .destructive) {
                                self.pendingAttachment = nil
                                errorMessage = nil
                            }
                        }
                    }
                }
                .padding(Theme.Space.md)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.card)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
            }

            if application.attachments.isEmpty {
                Text("No documents attached.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.muted)
            }
            ForEach(application.attachments) { attachment in
                Button { Task { await openAttachment(application, attachment: attachment) } } label: {
                    HStack(spacing: Theme.Space.md) {
                        Image(systemName: attachment.kind == "PAYMENT_PROOF" ? "checkmark.seal" : "doc")
                            .foregroundStyle(Theme.primary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(attachment.filename)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.text)
                            Text("\(paymentApplicationLabel(attachment.kind)) · \(attachment.sizeBytes / 1024) KB")
                                .font(.caption)
                                .foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(Theme.muted)
                    }
                    .padding(Theme.Space.md)
                    .background(Theme.card)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
                }
                .buttonStyle(.plain)
                .contextMenu {
                    if canChangeAttachments(application) {
                        Button("Remove", role: .destructive) { removeAttachmentTarget = attachment }
                            .disabled(actionLoading || preparingAttachment)
                    }
                }
            }
        }
    }

    private func approvalHistory(_ application: PaymentApplicationDetail) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            SectionHeader("Decision history")
            if application.approvals.isEmpty {
                Text("No approval decisions yet.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.muted)
            }
            ForEach(application.approvals) { approval in
                HStack(alignment: .top, spacing: Theme.Space.md) {
                    Circle()
                        .fill(approval.decision == "APPROVED" ? Theme.success : Theme.danger)
                        .frame(width: 10, height: 10)
                        .padding(.top, 5)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Round \(approval.round) · \(paymentApplicationLabel(approval.decision))")
                            .font(.subheadline.weight(.semibold))
                        Text("\(approval.decidedBy) · \(AppFormat.dateTime(approval.decidedAt))")
                            .font(.caption)
                            .foregroundStyle(Theme.muted)
                        if let comment = approval.comment?.nilIfBlank {
                            Text(comment).font(.caption).foregroundStyle(Theme.muted)
                        }
                    }
                }
            }
        }
    }

    private func emailHistory(_ application: PaymentApplicationDetail) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            SectionHeader("Email history")
            if application.emails.isEmpty {
                Text("No payment emails sent.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.muted)
            }
            ForEach(application.emails) { email in
                VStack(alignment: .leading, spacing: 3) {
                    AdaptiveStack {
                        Text(email.subject).font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(email.status)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(emailStatusColor(email.status))
                    }
                    Text("To \(email.toAddress) · \(AppFormat.dateTime(email.sentAt))")
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                    if let documents = email.extraAttachments, !documents.isEmpty {
                        Text("Included: \(documents.map(\.filename).joined(separator: ", "))")
                            .font(.caption)
                            .foregroundStyle(Theme.muted)
                    }
                }
                .padding(Theme.Space.md)
                .background(Theme.card)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
            }
        }
    }

    private func emailStatusColor(_ status: String) -> Color {
        switch status {
        case "SENT": Theme.success
        case "FAILED": Theme.danger
        default: .orange
        }
    }

    private func canChangeAttachments(_ application: PaymentApplicationDetail) -> Bool {
        canManage && !["PENDING_APPROVAL", "REJECTED"].contains(application.status)
    }

    @MainActor
    private func load() async {
        requestID += 1
        let current = requestID
        loading = true
        do {
            let result = try await PaymentApplicationsAPI().get(id: id)
            guard current == requestID else { return }
            application = result
            errorMessage = nil
        } catch {
            guard current == requestID else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load the application."
        }
        if current == requestID { loading = false }
    }

    @MainActor
    private func runAction(_ action: String) async {
        actionLoading = true
        errorMessage = nil
        do {
            application = try await PaymentApplicationsAPI().action(id: id, name: action)
            NotificationCenter.default.post(name: .paymentApplicationsChanged, object: nil)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "The action could not be completed."
        }
        actionLoading = false
    }

    @MainActor
    private func downloadPDF(_ application: PaymentApplicationDetail, variant: String) async {
        actionLoading = true
        do {
            let url = try await PaymentApplicationsAPI().downloadPDF(
                id: application.id,
                ref: application.ref,
                variant: variant
            )
            preview = PreviewFile(url: url)
            errorMessage = nil
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not prepare the PDF."
        }
        actionLoading = false
    }

    @MainActor
    private func openAttachment(
        _ application: PaymentApplicationDetail,
        attachment: PaymentApplicationAttachment
    ) async {
        do {
            let url = try await PaymentApplicationsAPI().downloadAttachment(
                id: application.id,
                attachment: attachment
            )
            preview = PreviewFile(url: url)
            errorMessage = nil
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not open the document."
        }
    }

    @MainActor
    private func uploadPendingAttachment() async {
        guard let application, canChangeAttachments(application), !actionLoading,
              let document = pendingAttachment else { return }
        defer { withExtendedLifetime(document) {} }
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            _ = try await PaymentApplicationsAPI().uploadAttachment(
                id: application.id,
                fileURL: document.url,
                fileName: document.filename,
                mimeType: document.mimeType
            )
            pendingAttachment = nil
            await load()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not upload the document."
        }
    }

    @MainActor
    private func removeAttachment() async {
        guard let target = removeAttachmentTarget else { return }
        removeAttachmentTarget = nil
        actionLoading = true
        do {
            _ = try await PaymentApplicationsAPI().removeAttachment(id: id, attachmentId: target.id)
            await load()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not remove the document."
        }
        actionLoading = false
    }
}

private struct PaymentApplicationAmountRail: View {
    let application: PaymentApplicationDetail

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Theme.Space.sm) { amounts }
                .fixedSize()
            VStack(spacing: Theme.Space.sm) { amounts }
        }
        .frame(maxWidth: .infinity)
        .padding(Theme.Space.md)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.sm).stroke(Theme.border))
    }

    @ViewBuilder
    private var amounts: some View {
        amount("Approved", application.totalAmount, color: Theme.text)
        Divider()
        amount("Paid", application.paidAmount, color: Theme.success)
        Divider()
        amount("Remaining", application.remaining, color: application.remaining > 0 ? .orange : Theme.success)
    }

    private func amount(_ label: String, _ value: Double, color: Color) -> some View {
        VStack(spacing: 4) {
            Text(label.uppercased())
                .font(.caption2.weight(.bold))
                .foregroundStyle(Theme.muted)
            Text(paymentApplicationMoney(value, currency: application.currency))
                .font(.system(.subheadline, design: .rounded).weight(.bold))
                .foregroundStyle(color)
        }
        .multilineTextAlignment(.center)
    }
}

private struct PaymentApplicationInfoCard<Content: View>: View {
    let title: String
    let systemImage: String
    let content: Content

    init(title: String, systemImage: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.systemImage = systemImage
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            Label(title, systemImage: systemImage)
                .font(.headline)
                .foregroundStyle(Theme.text)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Theme.Space.md)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.sm).stroke(Theme.border))
    }
}

private func paymentApplicationInfoRow(_ label: String, _ value: String) -> some View {
    AdaptiveStack(alignment: .firstTextBaseline) {
        Text(label).font(.caption).foregroundStyle(Theme.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
        Text(value).font(.subheadline)
    }
}

enum BankAccountPresentation {
    static func number(_ full: String?, mask: String?, canView: Bool, revealed: Bool) -> String? {
        if canView, revealed, let number = full?.nilIfBlank { return number }
        guard let mask = mask?.nilIfBlank else { return full?.nilIfBlank == nil ? nil : "****" }
        // Never expose a malformed unmasked value in the fallback field.
        guard mask.hasPrefix("****"), mask.count <= 8 else { return "****" }
        return mask
    }

    static func mayClear(_ account: VendorBankAccount?, canView: Bool) -> Bool {
        canView && account?.intermediaryAccount?.nilIfBlank != nil
    }
}

private struct BankDisclosureButton: View {
    @EnvironmentObject private var lang: I18nStore
    @Environment(\.scenePhase) private var phase
    @Binding var revealed: Bool

    var body: some View {
        Button { revealed.toggle() } label: {
            Label(revealed ? lang.accounting("Hide account numbers", "隐藏完整账号")
                           : lang.accounting("Show full account numbers", "显示完整账号"),
                  systemImage: revealed ? "eye.slash" : "eye")
                .font(.subheadline.weight(.semibold))
        }
        .onChange(of: phase) { if phase != .active { revealed = false } }
        .onDisappear { revealed = false }
    }
}

private struct PaymentApplicationBankCard: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var lang: I18nStore
    @State private var revealed = false
    let bank: PaymentApplicationBankSnapshot

    private var canView: Bool { auth.has("paymentapps.bank.view") }

    var body: some View {
        PaymentApplicationInfoCard(title: lang.accounting("Payee bank", "收款银行"), systemImage: "building.columns") {
            if bank.bankName == nil && bank.beneficiaryName == nil {
                Text("Bank details are selected and frozen when the draft is submitted.")
                    .font(.subheadline).foregroundStyle(Theme.muted)
            } else {
                if canView && (bank.accountNumber != nil || bank.intermediaryAccount != nil) {
                    BankDisclosureButton(revealed: $revealed)
                }
                row("Beneficiary", "收款人", bank.beneficiaryName)
                row("Bank", "银行", bank.bankName)
                row("Account", "银行账号", number(bank.accountNumber, bank.accountMasked))
                    .privacySensitive()
                row("Country", "国家", bank.bankCountry)
                row("Routing", "路由号码", bank.routingNumber)
                row("SWIFT", "SWIFT", bank.swift)
                row("Bank address", "银行地址", bank.bankAddress)
                row("Intermediary bank", "中转银行", bank.intermediary)
                row("Intermediary account", "中转银行账号", number(bank.intermediaryAccount, bank.intermediaryAccountMasked))
                    .privacySensitive()
                row("Finance email", "财务邮箱", bank.financeEmail)
                if let date = bank.snapshotAt {
                    row("Frozen at submission", "提交时锁定", AppFormat.dateTime(date))
                }
            }
        }
    }

    private func number(_ full: String?, _ mask: String?) -> String? {
        BankAccountPresentation.number(full, mask: mask, canView: canView, revealed: revealed)
    }

    @ViewBuilder
    private func row(_ label: String, _ chinese: String, _ value: String?) -> some View {
        if let value = value?.nilIfBlank { paymentApplicationInfoRow(lang.accounting(label, chinese), value) }
    }
}

extension PaymentApplicationLine {
    // A blank description is part of the signed document. A later bill edit
    // must never change what an approver sees here or on the PDF.
    var documentDescription: String { description?.nilIfBlank ?? paymentApplicationLabel(category) }
    var documentReference: String {
        let company = companyRef?.nilIfBlank ?? String(containerCostId.prefix(8))
        let references: [String?] = [company, purchaseOrderRef, poReference, vendorRef]
        return references.compactMap { $0?.nilIfBlank }.joined(separator: " · ")
    }
}

private struct PaymentApplicationLineRow: View {
    @EnvironmentObject private var lang: I18nStore
    let line: PaymentApplicationLine
    let currency: String

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            AdaptiveStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(line.documentDescription)
                        .font(.subheadline.weight(.semibold))
                    Text(line.documentReference)
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(paymentApplicationMoney(line.amount, currency: currency))
                    .font(.subheadline.weight(.semibold))
            }
            paymentApplicationInfoRow(lang.accounting("Bill amount", "账单金额"),
                                      paymentApplicationMoney(line.billAmount, currency: currency))
            if line.paidAmount > 0 {
                ProgressView(value: min(1, line.paidAmount / max(line.amount, 0.01)))
                    .tint(Theme.success)
                Text("Paid \(paymentApplicationMoney(line.paidAmount, currency: currency))")
                    .font(.caption2)
                    .foregroundStyle(Theme.muted)
            }
            if let note = line.note?.nilIfBlank {
                Text(note).font(.caption).foregroundStyle(Theme.muted)
            }
        }
        .padding(Theme.Space.md)
    }
}

struct PaymentApplicationRejectSheet: View {
    @Environment(\.dismiss) private var dismiss

    let id: String
    let summary: String
    let onDone: () -> Void

    @State private var comment = ""
    @State private var saving = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(summary)
                        .font(.subheadline)
                        .foregroundStyle(Theme.muted)
                    TextField("Reason for rejection", text: $comment, axis: .vertical)
                        .lineLimit(3...8)
                } footer: {
                    Text("The applicant will see this reason and can reopen the document as a draft.")
                }
                if let errorMessage {
                    Text(errorMessage).font(.subheadline).foregroundStyle(Theme.danger)
                }
            }
            .navigationTitle("Reject application")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Rejecting..." : "Reject", role: .destructive) {
                        Task { await reject() }
                    }
                    .disabled(saving || comment.nilIfBlank == nil)
                }
            }
        }
    }

    @MainActor
    private func reject() async {
        guard let comment = comment.nilIfBlank else { return }
        saving = true
        do {
            _ = try await PaymentApplicationsAPI().reject(id: id, comment: comment)
            NotificationCenter.default.post(name: .paymentApplicationsChanged, object: nil)
            onDone()
            dismiss()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not reject the application."
        }
        saving = false
    }
}

private struct PaymentRegistrationFingerprint: Codable {
    let amount: Double
    let paidAt: String
    let accountId: String
    let method: String?
    let reference: String?
    let note: String?
}

private struct PaymentApplicationPaymentSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var auth: AuthStore

    @EnvironmentObject private var lang: I18nStore
    let application: PaymentApplicationDetail
    let onDone: () -> Void

    @State private var accounts: [PaymentFundingAccount] = []
    @State private var accountId = ""
    @State private var amount: String
    @State private var paidAt = Date()
    @State private var method = ""
    @State private var reference = ""
    @State private var note = ""
    @State private var proof: DocumentUploadDraft?
    @State private var preparingProof = false
    @State private var loading = true
    @State private var saving = false
    @State private var errorMessage: String?

    init(application: PaymentApplicationDetail, onDone: @escaping () -> Void) {
        self.application = application
        self.onDone = onDone
        _amount = State(initialValue: String(format: "%.2f", application.remaining))
    }

    private var eligible: [PaymentFundingAccount] {
        guard let value = PaymentApplicationAmount.parse(amount) else { return [] }
        let sites = PaymentApplicationLine.installmentSites(application.lines, amount: value)
        return accounts.filter { $0.funds(sites) }
    }

    var body: some View {
        let options = eligible
        let funding = Binding(get: { options.contains(where: { $0.id == accountId }) ? accountId : "" },
                              set: { accountId = $0 })
        NavigationStack {
            Form {
                Section("Payment") {
                    LabeledContent("Remaining", value: paymentApplicationMoney(application.remaining, currency: application.currency))
                    TextField("Amount", text: $amount)
                        .keyboardType(.decimalPad)
                    AdaptiveDatePicker("Paid on", selection: $paidAt, displayedComponents: .date)
                    FormOptionPicker(title: "Paid from", selection: funding, options: options, id: \.id,
                                     placeholder: loading ? "Loading accounts..." : "Select account") { account in
                        account.fundingLabel(lang)
                    }
                    TextField("Method (wire, ACH, check)", text: $method)
                    TextField("Reference / confirmation #", text: $reference)
                    TextField("Note (optional)", text: $note, axis: .vertical)
                        .lineLimit(2...5)
                }

                Section {
                    if !loading && options.isEmpty && PaymentApplicationAmount.parse(amount) != nil {
                        Text(lang.accounting("No account covers the warehouses in this installment.", "没有可支付本次分期涉及仓库的账户。")).foregroundStyle(Theme.warning)
                    }
                    if let proof {
                        Label(proof.filename, systemImage: "doc.badge.checkmark")
                            .foregroundStyle(Theme.success)
                    }
                    DocumentUploadSourcePicker(
                        disabled: saving,
                        preparing: $preparingProof,
                        onPrepared: { document in
                            proof = document
                            errorMessage = nil
                        },
                        onError: { errorMessage = $0 },
                        titleKey: proof == nil ? "documentUpload.chooseProof" : "documentUpload.replace",
                        filenamePrefix: "Payment proof",
                        allowedContentTypes: paymentApplicationUploadTypes
                    )
                    RemoteUploadButton(target: .proof, recordID: application.id, onProof: { document in
                        guard !saving else { return }
                        proof = document
                        errorMessage = nil
                    })
                    .disabled(preparingProof || saving)
                } header: {
                    Text("Payment proof")
                } footer: {
                    Text("A PDF, image, Word document, or spreadsheet is required before money can be registered.")
                }

                if let errorMessage {
                    Text(errorMessage).font(.subheadline).foregroundStyle(Theme.danger)
                }
            }
            .disabled(saving)
            .navigationTitle("Register payment")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(saving || preparingProof)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Registering..." : "Register") { Task { await submit() } }
                        .disabled(saving || loading || preparingProof || !options.contains(where: { $0.id == accountId }))
                }
            }
        }
        .interactiveDismissDisabled(saving || preparingProof)
        .task { if accounts.isEmpty { await loadAccounts() } }
    }

    @MainActor
    private func loadAccounts() async {
        loading = true
        do {
            accounts = try await PaymentApplicationsAPI().payoutAccounts()
            if accountId.isEmpty {
                accountId = eligible.first(where: { $0.code == "1020" })?.id ?? eligible.first?.id ?? ""
            }
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load payout accounts."
        }
        loading = false
    }

    @MainActor
    private func submit() async {
        guard !saving, !preparingProof else { return }
        guard let amount = PaymentApplicationAmount.parse(amount) else {
            errorMessage = "Enter a positive amount with at most two decimal places."
            return
        }
        guard amount <= application.remaining + 0.005 else {
            errorMessage = "The amount exceeds the approved remaining balance."
            return
        }
        guard eligible.contains(where: { $0.id == accountId }) else {
            errorMessage = "Select a funding account."
            return
        }
        guard let proof else {
            errorMessage = "Choose the payment proof or bank receipt."
            return
        }

        saving = true
        do {
            let paidAtValue = ShopClock.dayString(from: paidAt)
            let identity = PaymentApplicationSubmissionIdentity(
                kind: "register-payment",
                applicationID: application.id,
                userID: auth.user?.id
            )
            let fingerprint = PaymentRegistrationFingerprint(
                amount: amount,
                paidAt: paidAtValue,
                accountId: accountId,
                method: method.nilIfBlank,
                reference: reference.nilIfBlank,
                note: note.nilIfBlank
            )
            let idempotencyKey = try identity.key(for: fingerprint)
            _ = try await PaymentApplicationsAPI().registerPayment(
                id: application.id,
                proofURL: proof.url,
                fileName: proof.filename,
                mimeType: proof.mimeType,
                idempotencyKey: idempotencyKey,
                amount: amount,
                paidAt: paidAtValue,
                accountId: accountId,
                method: method.nilIfBlank,
                reference: reference.nilIfBlank,
                note: note.nilIfBlank
            )
            identity.clear()
            NotificationCenter.default.post(name: .paymentApplicationsChanged, object: nil)
            onDone()
            dismiss()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not register the payment."
            // A definite client-side rejection did not move money. Give the
            // corrected payload a fresh identity; transport failures keep the
            // key so an exact retry cannot double-pay.
            if let apiError = error as? APIError, (400..<500).contains(apiError.status), apiError.status != 408, apiError.status != 409 {
                PaymentApplicationSubmissionIdentity(
                    kind: "register-payment",
                    applicationID: application.id,
                    userID: auth.user?.id
                ).clear()
            }
        }
        saving = false
    }
}

private struct PaymentApplicationEmailSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var auth: AuthStore

    let application: PaymentApplicationDetail
    let onDone: () -> Void

    @State private var preview: PaymentApplicationEmailPreview?
    @State private var to = ""
    @State private var cc = ""
    @State private var variant = "application"
    @State private var subject = ""
    @State private var message = ""
    @State private var selectedDocumentIDs: [String] = []
    @State private var documents: [PaymentApplicationEmailDocument] = []
    @State private var truncated = false
    @State private var preparing = false
    @State private var updatingDocuments = false
    @State private var awaitingRefreshIDs: [String] = []
    @EnvironmentObject private var lang: I18nStore

    private var canSend: Bool {
        auth.has("paymentapps.view") && auth.has("paymentapps.send") && auth.user?.isDemo != true
    }
    private var busy: Bool { saving || preparing || updatingDocuments }
    private var selectedSize: Int {
        documents.filter { selectedDocumentIDs.contains($0.id) }.reduce(0) { $0 + $1.sizeBytes }
    }
    private var overBudget: Bool { selectedSize > (preview?.maxAttachmentBytes ?? Int.max) }
    private var canUpload: Bool {
        canSend && auth.has("paymentapps.manage") && preview?.documents != nil
    }

    @State private var loading = true
    @State private var saving = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Group {
                if loading {
                    LoadingView(label: "Preparing email...")
                } else {
                    Form {
                        Section("Message") {
                            LabeledContent(
                                "Document",
                                value: variant == "notice" ? "Payment notice" : "Application"
                            )
                            TextField("To", text: $to)
                                .keyboardType(.emailAddress)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            TextField("CC (optional)", text: $cc)
                                .keyboardType(.emailAddress)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            TextField("Subject", text: $subject)
                            TextField("Message", text: $message, axis: .vertical)
                                .lineLimit(5...12)
                        }

                        if preview?.documents != nil {
                            Section {
                                documentActions
                                ForEach(documents) { document in
                                    Button { toggle(document.id) } label: {
                                        HStack {
                                            Image(systemName: selectedDocumentIDs.contains(document.id) ? "checkmark.circle.fill" : "circle")
                                                .foregroundStyle(selectedDocumentIDs.contains(document.id) ? Theme.primary : Theme.muted)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(document.filename).foregroundStyle(Theme.text)
                                                Text("\(paymentApplicationLabel(document.kind)) · \(document.sizeBytes / 1024) KB")
                                                    .font(.caption)
                                                    .foregroundStyle(Theme.muted)
                                            }
                                        }
                                    }
                                    .disabled(busy || (!selectedDocumentIDs.contains(document.id) && selectedDocumentIDs.count >= (preview?.maxAttachments ?? 20)))
                                }
                            } header: {
                                Text("Supporting documents")
                            } footer: {
                                Text("Selected documents are emailed alongside the generated PDF and recorded in email history.")
                            }
                        }

                        if truncated {
                            Text("Only the newest supporting documents are shown.")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                        if let errorMessage {
                            Text(errorMessage).font(.subheadline).foregroundStyle(Theme.danger)
                        }
                    }
                }
            }
            .navigationTitle("Email payee")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Sending..." : "Send") { Task { await send() } }
                        .disabled(busy || loading || !canSend || preview == nil || overBudget || !awaitingRefreshIDs.isEmpty)
                }
            }
        }
        .interactiveDismissDisabled(busy)
        .task { await loadPreview() }
    }

    @MainActor
    private func loadPreview() async {
        loading = true
        do {
            let result = try await PaymentApplicationsAPI().emailPreview(id: application.id)
            preview = result
            to = result.to
            cc = result.cc ?? ""
            // Variant and compose defaults are one server-authored snapshot.
            // Letting the client change only the variant paired a notice PDF
            // with the application subject and body.
            variant = result.variant
            subject = result.subject
            message = result.body
            documents = result.documents ?? []
            truncated = result.documentsTruncated == true
            let visibleIDs = Set(documents.map(\.id))
            selectedDocumentIDs.removeAll { !visibleIDs.contains($0) }
            errorMessage = nil
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not prepare the email."
        }
        loading = false
    }

    @ViewBuilder private var documentActions: some View {
        if canUpload {
            DocumentUploadSourcePicker(
                disabled: busy || !awaitingRefreshIDs.isEmpty,
                preparing: $preparing,
                onPrepared: { file in Task { await updateDocuments(upload: file) } },
                onError: { errorMessage = $0 },
                titleKey: "pa.uploadAttachment",
                filenamePrefix: "Payment application document",
                allowedContentTypes: paymentApplicationUploadTypes
            )
            RemoteUploadButton(target: .application, recordID: application.id, onAttached: { ids in
                guard canUpload, !busy else { return }
                awaitingRefreshIDs = ids
                Task { await updateDocuments(upload: nil) }
            })
            .disabled(busy || !awaitingRefreshIDs.isEmpty)
            Text(lang.accounting("New uploads stay on the application even if you cancel this email.", "取消邮件后，新上传的文件仍会保留在付款申请中。"))
                .font(.caption).foregroundStyle(.secondary)
        }
        Button {
            Task { await updateDocuments(upload: nil) }
        } label: {
            Label(lang.accounting("Refresh documents", "刷新附件"), systemImage: "arrow.clockwise")
        }.disabled(busy)
        if updatingDocuments { ProgressView() }
        if let preview {
            let size = ByteCountFormatter.string(fromByteCount: Int64(selectedSize), countStyle: .file)
            let limit = preview.maxAttachmentBytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
            Text("\(selectedDocumentIDs.count) / \(preview.maxAttachments ?? 20) · " + [size, limit].compactMap { $0 }.joined(separator: " / "))
                .font(.caption).foregroundColor(overBudget ? .red : .secondary)
            if overBudget { Text(lang.accounting("Remove an attachment to fit the email size limit.", "请减少附件，避免超过邮件大小限制。")).foregroundStyle(.red) }
        }
    }

    @MainActor private func updateDocuments(upload: DocumentUploadDraft?) async {
        guard canSend, !saving, !updatingDocuments, upload == nil || canUpload else { return }
        let identity = AppSessionIdentity(auth)
        updatingDocuments = true
        errorMessage = nil
        defer { updatingDocuments = false }
        do {
            if let upload {
                defer { withExtendedLifetime(upload) {} }
                let created = try await PaymentApplicationsAPI().uploadAttachment(
                    id: application.id, fileURL: upload.url, fileName: upload.filename, mimeType: upload.mimeType
                )
                guard identity.isCurrent(auth), canSend else { return }
                awaitingRefreshIDs = [created.id]
            }
            let response: AccountingEmailDocuments = try await APIClient.shared.request(
                "/payment-applications", pathSegments: [application.id, "email-documents"],
                cachePolicy: .reloadIgnoringLocalCacheData
            )
            guard identity.isCurrent(auth), canSend else { return }
            let ids = Set(response.documents.map(\.id))
            let removed = selectedDocumentIDs.contains { !ids.contains($0) }
            selectedDocumentIDs.removeAll { !ids.contains($0) }
            documents = response.documents
            truncated = response.truncated
            if removed { errorMessage = lang.accounting("A selected file is no longer available. Review the attachments.", "部分附件已不可用，请检查选择。") }
            for id in awaitingRefreshIDs where !selectedDocumentIDs.contains(id) {
                if ids.contains(id), selectedDocumentIDs.count < (preview?.maxAttachments ?? 20) {
                    selectedDocumentIDs.append(id)
                } else {
                    errorMessage = lang.accounting("The file was saved to the application. Select it separately for this email.", "文件已保存在申请中，请另行选择邮件附件。")
                }
            }
            awaitingRefreshIDs.removeAll()
        } catch {
            if identity.isCurrent(auth) {
                errorMessage = (awaitingRefreshIDs.isEmpty ? "" : lang.accounting("File uploaded. Refresh the document list. ", "已上传文件，请刷新附件列表。")) + error.localizedDescription
            }
        }
    }

    private func toggle(_ id: String) {
        if selectedDocumentIDs.contains(id) {
            selectedDocumentIDs.removeAll { $0 == id }
        } else if selectedDocumentIDs.count < (preview?.maxAttachments ?? 20) {
            selectedDocumentIDs.append(id)
        }
    }

    @MainActor
    private func send() async {
        guard !busy, canSend, preview != nil, !overBudget, awaitingRefreshIDs.isEmpty else { return }
        guard to.nilIfBlank != nil else { errorMessage = "Enter the payee's email address."; return }
        guard let subject = subject.nilIfBlank else { errorMessage = "Enter an email subject."; return }
        guard let message = message.nilIfBlank else { errorMessage = "Enter an email message."; return }
        saving = true
        do {
            let attachmentIds = selectedDocumentIDs.isEmpty ? nil : selectedDocumentIDs
            let fingerprint = PaymentApplicationEmailFingerprint(
                to: to.nilIfBlank,
                cc: cc.nilIfBlank,
                variant: variant,
                subject: subject,
                body: message,
                attachmentIds: attachmentIds
            )
            let identity = PaymentApplicationSubmissionIdentity(
                kind: "send-email",
                applicationID: application.id,
                userID: auth.user?.id
            )
            let idempotencyKey = try identity.key(for: fingerprint)
            let result = try await PaymentApplicationsAPI().sendEmail(
                id: application.id,
                body: PaymentApplicationEmailInput(
                    idempotencyKey: idempotencyKey,
                    to: to.nilIfBlank,
                    cc: cc.nilIfBlank,
                    variant: variant,
                    subject: subject,
                    body: message,
                    attachmentIds: attachmentIds
                )
            )
            guard result.status == "SENT", result.warning == nil else {
                let message = result.warning
                    ?? (result.status == "FAILED"
                        ? "Delivery failed. Review the message and try a new attempt."
                        : "Delivery is still pending. Retry with the same message to check it.")
                if result.status == "FAILED" {
                    identity.clear()
                    await loadPreview()
                }
                errorMessage = message
                saving = false
                return
            }
            identity.clear()
            NotificationCenter.default.post(name: .paymentApplicationsChanged, object: nil)
            onDone()
            dismiss()
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? "Could not send the email."
            if let apiError = error as? APIError,
               (400..<500).contains(apiError.status),
               apiError.status != 408
            {
                // Email preparation rejects stale document state with 409
                // before transport. It is therefore safe to start a new
                // identity, but only from a fresh status-sensitive preview.
                PaymentApplicationSubmissionIdentity(
                    kind: "send-email",
                    applicationID: application.id,
                    userID: auth.user?.id
                ).clear()
                await loadPreview()
            }
            errorMessage = message
        }
        saving = false
    }
}

private struct PaymentApplicationEmailFingerprint: Codable {
    let to: String?
    let cc: String?
    let variant: String
    let subject: String?
    let body: String?
    let attachmentIds: [String]?
}

struct VendorBankAccountsSection: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var lang: I18nStore

    let vendorId: String

    @State private var revealed = false
    @State private var loadID = UUID()
    @State private var accounts: [VendorBankAccount] = []
    @State private var loaded = false
    @State private var busy = false
    @State private var errorMessage: String?
    @State private var editing: VendorBankAccountEditorTarget?
    @State private var deactivateTarget: VendorBankAccount?

    private var canManage: Bool { auth.has("paymentapps.bank.manage") }
    private var canView: Bool { auth.has("paymentapps.bank.view") }

    private func number(_ full: String?, _ mask: String?) -> String? {
        BankAccountPresentation.number(full, mask: mask, canView: canView, revealed: revealed)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            AdaptiveStack {
                SectionHeader(lang.accounting("Bank accounts", "银行账户"))
                    .frame(maxWidth: .infinity, alignment: .leading)
                if canManage {
                    Button { editing = VendorBankAccountEditorTarget(account: nil) } label: {
                        Label("Add account", systemImage: "plus")
                    }
                    .font(.subheadline.weight(.semibold))
                    .disabled(!loaded || busy)
                }
            }

            if canView && accounts.contains(where: { $0.accountNumber != nil || $0.intermediaryAccount != nil }) {
                BankDisclosureButton(revealed: $revealed)
            }

            if !loaded {
                HStack { ProgressView(); Text("Loading bank accounts...") }
                    .font(.subheadline)
                    .foregroundStyle(Theme.muted)
            } else if accounts.isEmpty && errorMessage == nil {
                Text(canManage
                    ? "Add an active bank account before creating a payment application for this payee."
                    : "No bank accounts are on file.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.muted)
            }

            ForEach(accounts) { account in accountRow(account) }

            if let errorMessage {
                Text(errorMessage)
                    .font(.subheadline)
                    .foregroundStyle(Theme.danger)
                Button(lang.t("common.retry")) { Task { await load() } }
                    .disabled(busy)
            }
        }
        .task(id: vendorId) {
            loaded = false
            accounts = []
            revealed = false
            editing = nil
            deactivateTarget = nil
            await load()
        }
        .onChange(of: canView) { revealed = false }
        .onChange(of: canManage) { editing = nil; deactivateTarget = nil }
        .sheet(item: $editing) { target in
            VendorBankAccountEditor(vendorId: vendorId, account: target.account) {
                editing = nil
                Task { await load() }
            }
        }
        .alert("Deactivate bank account?", isPresented: Binding(
            get: { deactivateTarget != nil },
            set: { if !$0 { deactivateTarget = nil } }
        ), presenting: deactivateTarget) { account in
            Button("Cancel", role: .cancel) { deactivateTarget = nil }
            Button("Deactivate", role: .destructive) { Task { await deactivate(account) } }
        } message: { _ in
            Text("Existing payment applications keep their frozen bank snapshot. New applications cannot select this account.")
        }
    }

    private func accountRow(_ account: VendorBankAccount) -> some View {
        HStack(alignment: .top, spacing: Theme.Space.sm) {
            Button { editing = VendorBankAccountEditorTarget(account: account) } label: {
                AdaptiveStack(alignment: .top, spacing: Theme.Space.md) {
                    Image(systemName: "building.columns")
                        .foregroundStyle(account.active ? Theme.primary : Theme.muted)
                        .frame(minWidth: 24)
                    VStack(alignment: .leading, spacing: 3) {
                        AdaptiveStack {
                            Text(account.label?.nilIfBlank ?? account.bankName)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.text)
                            if account.isDefault {
                                Text("DEFAULT")
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .foregroundStyle(Theme.primary)
                                    .background(Theme.primary.opacity(0.1))
                                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
                            }
                        }
                        Text("\(account.beneficiaryName) · \(number(account.accountNumber, account.accountMasked) ?? "—")")
                            .font(.caption)
                            .foregroundStyle(Theme.muted)
                            .privacySensitive()
                        if let intermediary = number(account.intermediaryAccount, account.intermediaryAccountMasked) {
                            Text(lang.accounting("Intermediary account", "中转银行账号") + " · " + intermediary)
                                .font(.caption).foregroundStyle(Theme.muted)
                                .privacySensitive()
                        }
                        Text("\(account.currency) · \(account.bankCountry ?? "—")\(account.swift.map { " · SWIFT \($0)" } ?? "")")
                            .font(.caption2)
                            .foregroundStyle(Theme.muted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if !account.active {
                        Text("INACTIVE")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Theme.muted)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(!canManage || !account.active || busy)
            if canManage && account.active {
                Menu {
                    Button { editing = VendorBankAccountEditorTarget(account: account) } label: {
                        Label(lang.accounting("Edit", "编辑"), systemImage: "pencil")
                    }
                    if !account.isDefault {
                        Button("Make default") { Task { await setDefault(account) } }
                    }
                    Button("Deactivate", role: .destructive) { deactivateTarget = account }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel(lang.t("common.actions") + " · " + (account.label?.nilIfBlank ?? account.bankName))
                .disabled(busy)
            }
        }
        .padding(Theme.Space.md)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.sm).stroke(Theme.border))
        .opacity(account.active ? 1 : 0.55)
    }

    @MainActor
    private func load() async {
        let session = AppSessionIdentity(auth)
        let request = UUID()
        loadID = request
        do {
            let rows = try await VendorBankAccountsAPI().list(vendorId: vendorId)
            guard loadID == request, !Task.isCancelled, session.isCurrent(auth) else { return }
            accounts = rows
            errorMessage = nil
        } catch {
            guard loadID == request, !Task.isCancelled, session.isCurrent(auth) else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load bank accounts."
        }
        loaded = true
    }

    @MainActor
    private func setDefault(_ account: VendorBankAccount) async {
        guard canManage, !busy, account.active, account.vendorId == vendorId, !account.isDefault else { return }
        busy = true
        do {
            _ = try await VendorBankAccountsAPI().setDefault(vendorId: vendorId, id: account.id)
            await load()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not set the default account."
        }
        busy = false
    }

    @MainActor
    private func deactivate(_ target: VendorBankAccount) async {
        guard canManage, !busy, target.active, target.vendorId == vendorId else { return }
        deactivateTarget = nil
        busy = true
        do {
            _ = try await VendorBankAccountsAPI().deactivate(vendorId: vendorId, id: target.id)
            await load()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not deactivate the account."
        }
        busy = false
    }
}

private struct VendorBankAccountEditorTarget: Identifiable {
    let id = UUID()
    let account: VendorBankAccount?
}

enum VendorBankCountry {
    static let codes = Locale.Region.isoRegions.map(\.identifier).filter { $0.count == 2 }.sorted()

    // Only legacy accounts contain free text. Apple and the web can use
    // different regional names for the same ISO code.
    private static let legacyNames: [String: String] = {
        var names = [
            "USA": "US", "U.S.": "US", "U.S.A.": "US", "UNITED STATES OF AMERICA": "US",
            "UK": "GB", "U.K.": "GB", "中国": "CN", "中国大陆": "CN", "CHINA": "CN",
            "香港": "HK", "HONG KONG": "HK", "澳门": "MO", "MACAO": "MO"
        ]
        for locale in [Locale(identifier: "en"), Locale(identifier: "zh-Hans-CN")] {
            for code in codes {
                if let name = locale.localizedString(forRegionCode: code)?.nilIfBlank {
                    names[name.uppercased()] = code
                }
            }
        }
        return names
    }()

    static func normalized(_ input: String?) -> String {
        guard let value = input?.nilIfBlank?.uppercased() else { return "" }
        if codes.contains(value) { return value }
        return legacyNames[value] ?? ""
    }

    static func validCoordinates(country: String, routing: String, swift: String) -> Bool {
        if country == "US" {
            return routing.filter { !$0.isWhitespace }.range(of: "^[0-9]{9}$", options: .regularExpression) != nil
        }
        return codes.contains(country) && swift.filter { !$0.isWhitespace }.uppercased()
            .range(of: "^[A-Z0-9]{8}([A-Z0-9]{3})?$", options: .regularExpression) != nil
    }
}

private struct VendorBankAccountEditor: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var lang: I18nStore

    let vendorId: String
    let account: VendorBankAccount?
    let onSaved: () -> Void

    @State private var label: String
    @State private var beneficiaryName: String
    @State private var bankName: String
    @State private var accountNumber = ""
    @State private var bankCountry: String
    @State private var currency: String
    @State private var routingNumber: String
    @State private var swift: String
    @State private var bankAddress: String
    @State private var intermediaryBankName: String
    @State private var intermediarySwift: String
    @State private var intermediaryAccount = ""
    @State private var clearIntermediaryAccount = false
    @State private var financeContactName: String
    @State private var financeContactEmail: String
    @State private var isDefault: Bool
    @State private var note: String
    @State private var saving = false
    @State private var errorMessage: String?

    init(vendorId: String, account: VendorBankAccount?, onSaved: @escaping () -> Void) {
        self.vendorId = vendorId
        self.account = account
        self.onSaved = onSaved
        _label = State(initialValue: account?.label ?? "")
        _beneficiaryName = State(initialValue: account?.beneficiaryName ?? "")
        _bankName = State(initialValue: account?.bankName ?? "")
        _bankCountry = State(initialValue: account == nil ? "US" : VendorBankCountry.normalized(account?.bankCountry))
        _currency = State(initialValue: account?.currency ?? "USD")
        _routingNumber = State(initialValue: account?.routingNumber ?? "")
        _swift = State(initialValue: account?.swift ?? "")
        _bankAddress = State(initialValue: account?.bankAddress ?? "")
        _intermediaryBankName = State(initialValue: account?.intermediaryBankName ?? "")
        _intermediarySwift = State(initialValue: account?.intermediarySwift ?? "")
        _financeContactName = State(initialValue: account?.financeContactName ?? "")
        _financeContactEmail = State(initialValue: account?.financeContactEmail ?? "")
        _isDefault = State(initialValue: account?.isDefault ?? false)
        _note = State(initialValue: account?.note ?? "")
    }

    private var canClear: Bool {
        BankAccountPresentation.mayClear(account, canView: auth.has("paymentapps.bank.view"))
    }

    private var countryPicker: some View {
        let locale = Locale(identifier: lang.language == .zh ? "zh_CN" : "en")
        return Picker(lang.accounting("Bank country", "银行所在国家或地区"), selection: $bankCountry) {
            if bankCountry.isEmpty { Text(lang.accounting("Choose a country", "请选择国家或地区")).tag("") }
            ForEach(VendorBankCountry.codes, id: \.self) { code in
                Text("\(code) · \(locale.localizedString(forRegionCode: code) ?? code)").tag(code)
            }
        }
        .pickerStyle(.navigationLink)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Beneficiary") {
                    TextField("Label (optional)", text: $label)
                    TextField("Beneficiary name", text: $beneficiaryName)
                    TextField("Bank name", text: $bankName)
                    TextField(account == nil ? "Account number" : "New account number (blank keeps current)", text: $accountNumber)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .privacySensitive()
                    if let account {
                        LabeledContent("Current account", value: BankAccountPresentation.number(nil, mask: account.accountMasked, canView: false, revealed: false) ?? "—")
                    }
                    countryPicker
                    TextField("Currency", text: $currency)
                        .textInputAutocapitalization(.characters)
                        .onChange(of: currency) { _, value in currency = String(value.uppercased().prefix(8)) }
                    Toggle("Default for this currency", isOn: $isDefault)
                }

                Section("Routing") {
                    TextField(bankCountry == "US" ? lang.accounting("Routing number (9 digits)", "路由号码（9 位数字）") : lang.accounting("Routing number", "路由号码"), text: $routingNumber)
                        .autocorrectionDisabled()
                    TextField(bankCountry == "US" ? "SWIFT / BIC" : lang.accounting("SWIFT / BIC (8 or 11 characters)", "SWIFT / BIC（8 或 11 位）"), text: $swift)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                    TextField("Bank address", text: $bankAddress, axis: .vertical)
                        .lineLimit(2...5)
                }

                Section("Intermediary bank") {
                    TextField("Bank name", text: $intermediaryBankName)
                    TextField("SWIFT / BIC", text: $intermediarySwift)
                        .textInputAutocapitalization(.characters)
                    if let mask = BankAccountPresentation.number(account?.intermediaryAccount, mask: account?.intermediaryAccountMasked, canView: false, revealed: false) {
                        LabeledContent("Current account", value: mask)
                    }
                    if canClear && intermediaryAccount.nilIfBlank == nil {
                        Toggle(lang.accounting("Remove intermediary account number", "清除中转银行账号"), isOn: $clearIntermediaryAccount)
                    }
                    if !clearIntermediaryAccount {
                        TextField(account == nil ? "Account number" : "New account number (blank keeps current)", text: $intermediaryAccount)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.characters)
                            .privacySensitive()
                    }
                }

                Section("Finance contact") {
                    TextField("Name", text: $financeContactName)
                    TextField("Email", text: $financeContactEmail)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Note", text: $note, axis: .vertical)
                        .lineLimit(2...5)
                }

                if let errorMessage {
                    Text(errorMessage).font(.subheadline).foregroundStyle(Theme.danger)
                }
            }
            .disabled(saving)
            .navigationTitle(account == nil ? "Add bank account" : "Edit bank account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Saving..." : "Save") { Task { await save() } }
                        .disabled(saving)
                }
            }
        }
        .interactiveDismissDisabled(saving)
        .onChange(of: AppSessionIdentity(auth)) { dismiss() }
        .onChange(of: canClear) { if !canClear { clearIntermediaryAccount = false } }
    }

    @MainActor
    private func save() async {
        guard !saving, auth.has("paymentapps.bank.manage"), account?.active != false,
              account == nil || account?.vendorId == vendorId,
              !clearIntermediaryAccount || canClear else { return }
        guard let beneficiaryName = beneficiaryName.nilIfBlank else { errorMessage = "Beneficiary name is required."; return }
        guard let bankName = bankName.nilIfBlank else { errorMessage = "Bank name is required."; return }
        guard VendorBankCountry.codes.contains(bankCountry) else { errorMessage = lang.accounting("Choose the bank country.", "请选择银行所在国家或地区。"); return }
        guard let currency = currency.nilIfBlank?.uppercased() else { errorMessage = "Currency is required."; return }
        guard VendorBankCountry.validCoordinates(country: bankCountry, routing: routingNumber, swift: swift) else {
            errorMessage = bankCountry == "US"
                ? lang.accounting("Enter the 9-digit routing number.", "请输入 9 位路由号码。")
                : lang.accounting("Enter an 8- or 11-character SWIFT code.", "请输入 8 或 11 位 SWIFT 代码。")
            return
        }
        if account == nil, accountNumber.nilIfBlank == nil {
            errorMessage = "Account number is required."
            return
        }

        saving = true
        do {
            if let account {
                _ = try await VendorBankAccountsAPI().update(
                    vendorId: vendorId,
                    id: account.id,
                    body: VendorBankAccountPatchInput(
                        label: label.nilIfBlank,
                        beneficiaryName: beneficiaryName,
                        bankName: bankName,
                        accountNumber: accountNumber.nilIfBlank,
                        bankCountry: bankCountry,
                        currency: currency,
                        routingNumber: routingNumber.nilIfBlank,
                        swift: swift.nilIfBlank,
                        bankAddress: bankAddress.nilIfBlank,
                        intermediaryBankName: intermediaryBankName.nilIfBlank,
                        intermediarySwift: intermediarySwift.nilIfBlank,
                        intermediaryAccount: intermediaryAccount.nilIfBlank,
                        financeContactName: financeContactName.nilIfBlank,
                        financeContactEmail: financeContactEmail.nilIfBlank,
                        isDefault: isDefault,
                        note: note.nilIfBlank,
                        clearIntermediaryAccount: clearIntermediaryAccount
                    )
                )
            } else {
                _ = try await VendorBankAccountsAPI().create(
                    vendorId: vendorId,
                    body: VendorBankAccountCreateInput(
                        label: label.nilIfBlank,
                        beneficiaryName: beneficiaryName,
                        bankName: bankName,
                        accountNumber: accountNumber.nilIfBlank ?? "",
                        bankCountry: bankCountry,
                        currency: currency,
                        routingNumber: routingNumber.nilIfBlank,
                        swift: swift.nilIfBlank,
                        bankAddress: bankAddress.nilIfBlank,
                        intermediaryBankName: intermediaryBankName.nilIfBlank,
                        intermediarySwift: intermediarySwift.nilIfBlank,
                        intermediaryAccount: intermediaryAccount.nilIfBlank,
                        financeContactName: financeContactName.nilIfBlank,
                        financeContactEmail: financeContactEmail.nilIfBlank,
                        isDefault: isDefault,
                        note: note.nilIfBlank
                    )
                )
            }
            onSaved()
            dismiss()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not save the bank account."
        }
        saving = false
    }
}
