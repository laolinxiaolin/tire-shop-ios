import SwiftUI
import Foundation
import UIKit
import StripePaymentSheet

struct TireFilterOption: Identifiable, Hashable {
    let value: String
    let labelKey: String

    var id: String { value.isEmpty ? "all" : value }
}

enum TireFilterOptions {
    static let categories = [
        TireFilterOption(value: "", labelKey: "status.ALL"),
        TireFilterOption(value: "SEMI", labelKey: "tire.category.SEMI"),
        TireFilterOption(value: "LT", labelKey: "tire.category.LT")
    ]

    static let positions = [
        TireFilterOption(value: "", labelKey: "status.ALL"),
        TireFilterOption(value: "STEER", labelKey: "tire.position.STEER"),
        TireFilterOption(value: "DRIVE", labelKey: "tire.position.DRIVE"),
        TireFilterOption(value: "TRAILER", labelKey: "tire.position.TRAILER"),
        TireFilterOption(value: "ALL_POSITION", labelKey: "tire.position.ALL_POSITION")
    ]
}

struct FilterChips: View {
    @EnvironmentObject private var i18n: I18nStore

    @Binding var value: String
    let options: [TireFilterOption]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Space.sm) {
                ForEach(options) { option in
                    CompactFilterChip(
                        title: i18n.t(option.labelKey),
                        selected: value == option.value
                    ) {
                        value = option.value
                    }
                }
            }
            .padding(.horizontal, Theme.Space.lg)
            .padding(.vertical, Theme.Space.xs)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct CompactFilterChip: View {
    let title: String
    let selected: Bool
    var invalid = false
    var accessibilityLabel: String?
    var minimumHeight: CGFloat = 44
    var action: (() -> Void)?

    var body: some View {
        Group {
            if let action {
                Button(action: action) {
                    label
                }
                .buttonStyle(.plain)
            } else {
                label
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel ?? title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var label: some View {
        Text(title)
            .font(.caption)
            .fontWeight(.semibold)
            .padding(.horizontal, Theme.Space.md)
            .padding(.vertical, Theme.Space.xs)
            .frame(minWidth: 44, minHeight: minimumHeight)
            .background(selected ? accentColor : Theme.card)
            .foregroundStyle(selected ? Theme.primaryText : foregroundColor)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.sm)
                    .stroke(selected ? accentColor : borderColor)
            )
    }

    private var accentColor: Color {
        invalid ? Theme.danger : Theme.primary
    }

    private var foregroundColor: Color {
        invalid ? Theme.danger : Theme.text
    }

    private var borderColor: Color {
        invalid ? Theme.danger : Theme.border
    }
}

struct FormOptionPicker<Option>: View {
    let title: String
    @Binding var selection: String
    let options: [Option]
    let id: KeyPath<Option, String>
    var placeholder: String?
    let label: (Option) -> String

    var body: some View {
        Picker(LocalizedStringKey(title), selection: $selection) {
            if let placeholder { Text(LocalizedStringKey(placeholder)).tag("") }
            ForEach(options, id: id) { option in
                Text(label(option)).tag(option[keyPath: id])
            }
        }
        .wrappingPickerLabel(title, value: options.first { $0[keyPath: id] == selection }.map(label)
            ?? (selection.isEmpty ? placeholder ?? "" : selection))
    }
}

/// The system form picker shortens long selected values even in a stacked row.
/// Keep the original options and selection binding inside the wrapping menu.
private struct WrappingPickerLabel: ViewModifier {
    @Environment(\.dynamicTypeSize) private var textSize
    let title: String
    let value: String

    @ViewBuilder func body(content: Content) -> some View {
        if textSize >= .xLarge {
            Menu {
                content.labelsHidden().pickerStyle(.inline)
            } label: {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    HStack {
                        Text(LocalizedStringKey(title)).foregroundStyle(Theme.text)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.up.chevron.down").font(.caption)
                    }
                    Text(value).font(.subheadline)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .foregroundStyle(Theme.primary)
                .multilineTextAlignment(.leading)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(LocalizedStringKey(title)))
            .accessibilityValue(value)
        } else {
            content
        }
    }
}

extension View {
    func wrappingPickerLabel(_ title: String, value: String) -> some View {
        modifier(WrappingPickerLabel(title: title, value: value))
    }
}

struct WarehousePicker: View {
    let title: String
    @Binding var selection: String
    let warehouses: [Warehouse]
    var placeholder: String?

    private var selected: String {
        if selection.isEmpty { return placeholder ?? "" }
        guard let warehouse = warehouses.first(where: { $0.code == selection }) else {
            return "\(selection) (inactive)"
        }
        return "\(warehouse.code) — \(warehouse.name)"
    }

    var body: some View {
        Picker(LocalizedStringKey(title), selection: $selection) {
            if let placeholder { Text(LocalizedStringKey(placeholder)).tag("") }
            if !selection.isEmpty, !warehouses.contains(where: { $0.code == selection }) {
                Text("\(selection) (inactive)").tag(selection)
            }
            ForEach(warehouses) { warehouse in
                Text("\(warehouse.code) — \(warehouse.name)").tag(warehouse.code)
            }
        }
        .wrappingPickerLabel(title, value: selected)
    }
}

enum ManualPaymentOverpaymentPolicy {
    static func isOverpayment(totalApplied: Double, balance: Double) -> Bool {
        totalApplied - balance > 0.005
    }

    static func amount(totalApplied: Double, balance: Double) -> Double {
        guard isOverpayment(totalApplied: totalApplied, balance: balance) else { return 0 }
        return roundMoney(totalApplied - balance)
    }

    static func appliedToInvoice(totalApplied: Double, balance: Double) -> Double {
        isOverpayment(totalApplied: totalApplied, balance: balance)
            ? max(0, roundMoney(balance))
            : max(0, roundMoney(totalApplied))
    }

    static func allowsOverpayment(customerId: String?, storeCreditApplied: Double) -> Bool {
        guard customerId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
            return false
        }
        return storeCreditApplied <= 0.005
    }

    private static func roundMoney(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }
}

struct PaymentSheetNativeView: View {
    private let storeCreditCode = "2400"

    let invoiceId: String
    let balance: Double
    let customerId: String?
    let onPaid: () async throws -> Void
    let methodsLoader: () async throws -> [PaymentMethod]
    let pricingPolicyLoader: () async throws -> FleetPricingPolicy
    let creditLoader: (String) async -> Double?

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var i18n: I18nStore
    @EnvironmentObject private var presentationContext: ScenePresentationContext
    @EnvironmentObject private var auth: AuthStore

    @State private var methods: [PaymentMethod] = []
    @State private var creditBalance: Double?
    @State private var rows: [PaymentRow] = []
    @State private var loading = false
    @StateObject private var receipt: ManualReceiptStore
    @State private var adjustmentDraft: CollectionAdjustmentDraft
    @State private var lastValidAdjustedBalance: Double
    @State private var policyEnabled: Bool?
    @State private var policyLoading = false
    @State private var policyUnavailable = false
    private var recording: Bool { receipt.recording || receipt.reconciling }
    @State private var errorMessage: String?
    @State private var recordingTask: Task<Void, Never>?
    @State private var showCardSheet = false
    @State private var canKeyInLocally = false
    @State private var showOverpaymentConfirmation = false
    @State private var receiptSession: AppSessionIdentity?

    @MainActor
    init(
        invoiceId: String, balance: Double, customerId: String?,
        onPaid: @escaping () async throws -> Void,
        initialAdjustment: CollectionAdjustmentDraft = .init(),
        methodsLoader: @escaping () async throws -> [PaymentMethod] = { try await CashAccountsAPI().methods() },
        pricingPolicyLoader: @escaping () async throws -> FleetPricingPolicy = { try await FleetPricingAPI().policy() },
        creditLoader: ((String) async -> Double?)? = nil,
        receiptStore: ManualReceiptStore? = nil
    ) {
        self.invoiceId = invoiceId
        self.balance = balance
        self.customerId = customerId
        self.onPaid = onPaid
        self.methodsLoader = methodsLoader
        self.pricingPolicyLoader = pricingPolicyLoader
        self.creditLoader = creditLoader ?? { customerID in
            try? await CustomersAPI().creditBalance(id: customerID, invoiceId: invoiceId).balance
        }
        _receipt = StateObject(wrappedValue: receiptStore ?? ManualReceiptStore())
        _adjustmentDraft = State(initialValue: initialAdjustment)
        let original = max(0, (balance * 100).rounded() / 100)
        _lastValidAdjustedBalance = State(initialValue:
            (try? initialAdjustment.adjustedBalance(originalBalance: original)) ?? original)
    }

    private var originalBalance: Double { max(0, roundMoney(balance)) }
    private var canAdjust: Bool {
        auth.has("payments.collect") && CollectionAdjustmentPermission.allows(
            hasOverride: auth.has("sales.price.override"), policyEnabled: policyEnabled)
    }
    private var adjustmentError: String? { adjustmentDraft.validationError(originalBalance: originalBalance) }
    private var adjustmentHasInput: Bool { !adjustmentDraft.isEmpty }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent {
                        Text(AppFormat.money(effectiveBalance))
                            .font(.title2.weight(.semibold)).monospacedDigit()
                    } label: {
                        Text(i18n.t("payment.balanceDue"))
                            .foregroundStyle(Theme.muted)
                    }
                }

                if !adjustmentHasInput && (!auth.isLocal || canKeyInLocally) { Section("Card") {
                    Button {
                        showCardSheet = true
                    } label: {
                        Label(i18n.t("payment.enterCardNumber"), systemImage: "creditcard")
                    }
                    .disabled(recording || receipt.needsReconciliation || effectiveBalance <= 0
                        || adjustmentHasInput || !auth.has("payments.collect"))
                } }

                if loading {
                    Section(i18n.t("payment.manualRecord")) {
                        ProgressView()
                    }
                } else if methods.isEmpty {
                    Section(i18n.t("payment.manualRecord")) {
                        Text(i18n.t("payment.noManualMethods"))
                            .foregroundStyle(Theme.muted)
                    }
                } else {
                    Section(i18n.t("payment.manualRecord")) {
                        ForEach($rows) { $row in
                            PaymentRowEditor(
                                row: $row,
                                methods: methods,
                                creditBalance: creditBalance,
                                storeCreditCode: storeCreditCode
                            )
                            .disabled(recording || receipt.needsReconciliation)
                            .deleteDisabled(recording || receipt.needsReconciliation)
                        }
                        .onDelete { offsets in
                            guard !recording, !receipt.needsReconciliation else { return }
                            for index in offsets.reversed() {
                                rows.remove(at: index)
                            }
                        }

                        Button(i18n.t("payment.addMethod")) {
                            addRow()
                        }
                        .disabled(recording || receipt.needsReconciliation)
                    }

                    if canAdjust || policyLoading || policyUnavailable {
                        Section {
                            if canAdjust {
                                CollectionAdjustmentEditor(originalBalance: originalBalance, draft: $adjustmentDraft,
                                    isEnabled: !recording && !receipt.needsReconciliation && !showOverpaymentConfirmation)
                            } else if policyLoading {
                                ProgressView(i18n.t("payment.checkingAdjustmentAccess"))
                                    .font(.caption)
                            } else {
                                Button(i18n.t("payment.retryAdjustmentAccess")) {
                                    Task { await loadAdjustmentPolicy() }
                                }
                                .font(.subheadline)
                                .disabled(recording || receipt.needsReconciliation)
                            }
                            if adjustmentHasInput {
                                Text(i18n.t("payment.adjustmentManualOnly"))
                                    .font(.caption).foregroundStyle(Theme.muted)
                            }
                        }
                    }

                    Section(i18n.t("payment.totals")) {
                        let totals = paymentTotals
                        let remainder = remaining(totals)
                        LabeledContent(
                            i18n.t("payment.appliedToInvoice"),
                            value: AppFormat.money(ManualPaymentOverpaymentPolicy.appliedToInvoice(
                                totalApplied: totals.applied,
                                balance: effectiveBalance
                            ))
                        )
                        if totals.surcharge > 0 {
                            LabeledContent(i18n.t("payment.cardFee"), value: AppFormat.money(totals.surcharge))
                            LabeledContent(i18n.t("payment.customerPaysTotal"), value: AppFormat.money(totals.customerPays))
                        }
                        if isOverpay(totals) {
                            let overpayment = ManualPaymentOverpaymentPolicy.amount(
                                totalApplied: totals.applied,
                                balance: effectiveBalance
                            )
                            RowLine(
                                title: overpaymentError(totals) == nil
                                    ? i18n.t("payment.storeCredit")
                                    : i18n.t("payment.overpayment"),
                                subtitle: overpaymentError(totals) == nil
                                    ? i18n.t("payment.creditFromOverpayment")
                                    : nil,
                                trailing: AppFormat.money(overpayment)
                            )
                            if let message = overpaymentError(totals) {
                                Text(message)
                                    .font(.caption)
                                    .foregroundStyle(Theme.danger)
                            } else {
                                Label(
                                    i18n.t("payment.verifyManualOverpayment"),
                                    systemImage: "exclamationmark.triangle.fill"
                                )
                                .font(.caption)
                                .fontWeight(.semibold)
                                .foregroundStyle(.orange)
                            }
                        } else {
                            LabeledContent(
                                i18n.t("payment.remainingBalance"),
                                value: AppFormat.money(max(0, remainder))
                            )
                        }
                    }
                }

                if let message = errorMessage ?? receipt.error {
                    Section {
                        Text(message)
                            .foregroundStyle(Theme.danger)
                    }
                }

                if receipt.needsReconciliation {
                    Section {
                        Text(i18n.t("payment.verifyBeforeRetry")).foregroundStyle(Theme.danger)
                        Button(i18n.t("payment.closeAndRefresh")) {
                            Task { await reconcileAndClose() }
                        }
                        .disabled(recording)
                    }
                } else {
                    Section {
                        let totals = paymentTotals
                        Button(recording ? i18n.t("payment.recording") : recordTitle(totals)) {
                            requestRecording(totals)
                        }
                        .disabled(!canRecord(totals))
                    }
                }
            }
            .disabled(recording)
            .navigationTitle(i18n.t("payment.takePayment"))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Cancel") {
                        if receipt.needsReconciliation {
                            Task { await reconcileAndClose() }
                        } else {
                            dismiss()
                        }
                    }
                    .disabled(recording)
                }
            }
            .task {
                if receiptSession == nil { receiptSession = AppSessionIdentity(auth) }
                async let policy: Void = loadAdjustmentPolicy()
                await load()
                await policy
            }
            .onChange(of: adjustmentDraft) { _, draft in updateAdjustedBalance(draft) }
            .onChange(of: canAdjust) { _, allowed in
                if !allowed {
                    adjustmentDraft = .init()
                    updateAdjustedBalance(adjustmentDraft)
                }
            }
            .onChange(of: AppSessionIdentity(auth)) { _, _ in dismiss() }
            .task(id: AppSessionIdentity(auth)) {
                canKeyInLocally = false
                guard auth.isLocal, auth.has("payments.collect") else { return }
                let status = try? await PaymentsAPI().gatewayStatus()
                guard !Task.isCancelled else { return }
                canKeyInLocally = status?.enabled == true && status?.canKeyIn == true
            }
            .sheet(isPresented: $showCardSheet) {
                if !adjustmentHasInput { KeyedCardSplitSheet(
                    invoiceId: invoiceId,
                    balance: effectiveBalance,
                    onPaid: { paymentIntentId in
                        guard let session = receiptSession, session.isCurrent(auth) else { return }
                        receipt.requireCardReconciliation(paymentIntentId: paymentIntentId)
                        errorMessage = nil
                        showCardSheet = false
                        Task { await reconcileAndClose() }
                    }
                ) }
            }
            .alert(i18n.t("payment.confirmOverpayment"), isPresented: $showOverpaymentConfirmation) {
                Button(i18n.t("common.cancel"), role: .cancel) {}
                Button(i18n.t("payment.confirmRecordCredit")) { startRecording() }
            } message: {
                let totals = paymentTotals
                Text(overpaymentConfirmationMessage(totals))
            }
            .interactiveDismissDisabled(recording || receipt.needsReconciliation)
            .onDisappear {
                if recording {
                    recordingTask?.cancel()
                }
            }
        }
    }

    private static func isValid(_ row: PaymentRow) -> Bool {
        row.amountValue.isFinite && row.amountValue > 0 && !row.paymentMethodId.isEmpty
    }

    private var validRows: [PaymentRow] {
        rows.filter(Self.isValid)
    }

    private var plannedDepositDateError: String? {
        let hasInvalidCheck = validRows.contains { row in
            method(for: row)?.account.code == "1010"
                && !CheckDates.isValid(row.plannedDepositDate)
        }
        return hasInvalidCheck ? i18n.t("payment.depositDateRequired") : nil
    }

    private var effectiveBalance: Double {
        lastValidAdjustedBalance
    }

    private func updateAdjustedBalance(_ draft: CollectionAdjustmentDraft) {
        guard let revised = try? draft.adjustedBalance(originalBalance: originalBalance) else { return }
        if let amounts = CollectionTenderAutofill.followBalance(
            amounts: rows.map(\.amount), from: lastValidAdjustedBalance, to: revised
        ) {
            for index in rows.indices { rows[index].amount = amounts[index] }
        }
        lastValidAdjustedBalance = revised
        showOverpaymentConfirmation = false
    }

    /// The totals the sheet renders. Resolved in one pass over `rows` with a
    /// single `methods` lookup per row, because every value here derives from
    /// the same set of valid rows and the sheet reads all of them together.
    private struct PaymentTotals {
        var validRowCount = 0
        var applied = 0.0
        var surcharge = 0.0
        var storeCredit = 0.0
        var customerPays = 0.0
    }

    private var paymentTotals: PaymentTotals {
        var totals = PaymentTotals()
        var applied = Decimal()
        var fee = Decimal()
        var credit = Decimal()
        for row in rows where Self.isValid(row) {
            let rowMethod = method(for: row)
            totals.validRowCount += 1
            let net = Decimal(string: row.amount, locale: Locale(identifier: "en_US_POSIX")) ?? 0
            applied += net
            if rowMethod?.account.code != storeCreditCode {
                fee += ManualTenderAmounts.surcharge(amount: row.amount, feeRate: rowMethod?.feeRate)
            }
            if rowMethod?.account.code == storeCreditCode {
                credit += net
            }
        }

        totals.applied = NSDecimalNumber(decimal: applied).doubleValue
        totals.surcharge = NSDecimalNumber(decimal: fee).doubleValue
        totals.storeCredit = NSDecimalNumber(decimal: credit).doubleValue
        totals.customerPays = NSDecimalNumber(decimal: applied + fee).doubleValue
        return totals
    }

    private func remaining(_ totals: PaymentTotals) -> Double {
        roundMoney(effectiveBalance - totals.applied)
    }

    private func isOverpay(_ totals: PaymentTotals) -> Bool {
        ManualPaymentOverpaymentPolicy.isOverpayment(
            totalApplied: totals.applied,
            balance: effectiveBalance
        )
    }

    private func allowsOverpay(_ totals: PaymentTotals) -> Bool {
        ManualPaymentOverpaymentPolicy.allowsOverpayment(
            customerId: customerId,
            storeCreditApplied: totals.storeCredit
        )
    }

    private func overpaymentError(_ totals: PaymentTotals) -> String? {
        let amounts = rows.filter { Self.isValid($0) }.compactMap { ManualReceiptInput.money($0.amount) }
        if ManualPaymentCreditCompatibility.hasUnsupportedCredit(amounts: amounts, balance: effectiveBalance) {
            return i18n.t("payment.oneCentOverpaymentUnsupported")
        }
        guard isOverpay(totals), !allowsOverpay(totals) else { return nil }
        if customerId?.nilIfBlank == nil {
            return i18n.t("payment.customerRequiredForOverpayment")
        }
        return i18n.t("payment.storeCreditCannotCreateCredit")
    }

    private func isOverCredit(_ totals: PaymentTotals) -> Bool {
        guard let creditBalance else { return false }
        return totals.storeCredit > creditBalance + 0.005
    }

    private func canRecord(_ totals: PaymentTotals) -> Bool {
        !recording && totals.validRowCount > 0
            && auth.has("payments.collect") && !receipt.needsReconciliation && !receipt.completed
            && adjustmentError == nil && (!adjustmentHasInput || canAdjust)
            && !rows.contains { !$0.amount.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && CollectionMoney.cents($0.amount) == nil }
            && overpaymentError(totals) == nil
            && !isOverCredit(totals)
    }

    private func recordTitle(_ totals: PaymentTotals) -> String {
        totals.validRowCount <= 1
            ? i18n.t("payment.recordOne")
            : i18n.t("payment.recordN", ["n": totals.validRowCount])
    }

    private func overpaymentConfirmationMessage(_ totals: PaymentTotals) -> String {
        let overpayment = ManualPaymentOverpaymentPolicy.amount(
            totalApplied: totals.applied,
            balance: effectiveBalance
        )
        var message = i18n.t("payment.confirmSingleOverpayment", [
            "balance": AppFormat.money(effectiveBalance),
            "payment": AppFormat.money(totals.applied),
            "credit": AppFormat.money(overpayment),
        ])
        if totals.surcharge > 0.005 {
            message += " " + i18n.t("payment.feeAppliesSummary", [
                "fee": AppFormat.money(totals.surcharge),
                "total": AppFormat.money(totals.customerPays),
            ])
        }
        return message
    }

    @MainActor
    private func present(paymentSheet: PaymentSheet) async throws -> PaymentSheetResult {
        guard let controller = presentationContext.topViewController else {
            throw APIError(status: 0, message: "Card entry could not open.")
        }

        return await withCheckedContinuation { continuation in
            paymentSheet.present(from: controller) { result in
                continuation.resume(returning: result)
            }
        }
    }

    @MainActor
    private func load() async {
        guard methods.isEmpty else { return }
        loading = true
        errorMessage = nil

        do {
            let loadedMethods = try await methodsLoader()
            guard let session = receiptSession, session.isCurrent(auth), !Task.isCancelled else { return }
            methods = loadedMethods.filter { $0.isActive && $0.processor == nil }
            if let customerId {
                creditBalance = await creditLoader(customerId)
                guard session.isCurrent(auth), !Task.isCancelled else { return }
            }
            if let first = methods.first(where: { $0.account.code != storeCreditCode }) ?? methods.first {
                rows = [
                    PaymentRow(
                        paymentMethodId: first.id,
                        amount: String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), effectiveBalance),
                        reference: ""
                    )
                ]
            }
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Something went wrong."
        }

        loading = false
    }

    @MainActor
    private func loadAdjustmentPolicy() async {
        guard !policyLoading else { return }
        let session = AppSessionIdentity(auth)
        policyLoading = true
        policyUnavailable = false
        defer { if session.isCurrent(auth) { policyLoading = false } }
        do {
            let policy = try await pricingPolicyLoader()
            guard session.isCurrent(auth), !Task.isCancelled else { return }
            policyEnabled = policy.enabled
        } catch {
            guard session.isCurrent(auth), !Task.isCancelled else { return }
            policyEnabled = nil
            policyUnavailable = true
        }
    }

    @MainActor
    private func record() async {
        guard !recording, !receipt.needsReconciliation else { return }
        guard let session = receiptSession, session.isCurrent(auth) else { dismiss(); return }
        errorMessage = nil
        do {
            guard auth.has("payments.collect") else {
                throw APIError(status: 403, message: "You do not have permission to collect payments.")
            }
            if let adjustmentError { throw APIError(status: 400, message: adjustmentError) }
            guard !adjustmentHasInput || canAdjust else {
                throw APIError(status: 403, message: "payment.adjustmentUnavailable")
            }
            let adjustments = try adjustmentDraft.adjustment(invoiceId: invoiceId, originalBalance: originalBalance)
                .map { [$0] } ?? []
            let input = try ManualReceiptInput.make(invoiceId: invoiceId, customerId: customerId,
                rows: rows, methods: methods, balance: originalBalance, adjustments: adjustments)
            let totals = paymentTotals
            if let message = overpaymentError(totals) { throw APIError(status: 400, message: message) }
            if isOverCredit(totals) {
                throw APIError(status: 400, message: "Store credit exceeds the available balance.")
            }
            await receipt.record(input, refresh: {
                guard session.isCurrent(auth) else { throw CancellationError() }
                try await onPaid()
                guard session.isCurrent(auth) else { throw CancellationError() }
            })
            if receipt.completed { dismiss() }
        } catch {
            errorMessage = i18n.t(error.localizedDescription)
        }
    }

    @MainActor
    private func reconcileAndClose() async {
        guard let session = receiptSession, session.isCurrent(auth) else { dismiss(); return }
        await receipt.reconcile(invoicePayments: {
            guard session.isCurrent(auth) else { throw CancellationError() }
            let payments = try await PaymentsAPI().invoicePayments(invoiceId: invoiceId)
            guard session.isCurrent(auth) else { throw CancellationError() }
            return payments
        }, refresh: {
            guard session.isCurrent(auth) else { throw CancellationError() }
            try await onPaid()
            guard session.isCurrent(auth) else { throw CancellationError() }
        })
        if receipt.completed { dismiss() }
    }

    private func startRecording() {
        guard recordingTask == nil else { return }
        recordingTask = Task {
            await record()
            recordingTask = nil
        }
    }

    private func requestRecording(_ totals: PaymentTotals) {
        guard recordingTask == nil else { return }
        if let message = plannedDepositDateError {
            errorMessage = message
            return
        }
        if let message = overpaymentError(totals) {
            errorMessage = message
            return
        }
        if isOverpay(totals) {
            showOverpaymentConfirmation = true
        } else {
            startRecording()
        }
    }

    private func addRow() {
        let remainingAmount = max(0, remaining(paymentTotals))
        rows.append(PaymentRow(
            paymentMethodId: methods.first?.id ?? "",
            amount: remainingAmount > 0 ? String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), remainingAmount) : "",
            reference: ""
        ))
    }

    private func method(for row: PaymentRow) -> PaymentMethod? {
        methods.first { $0.id == row.paymentMethodId }
    }

    private func surcharge(for row: PaymentRow) -> Double {
        surcharge(for: row, method: method(for: row))
    }

    private func surcharge(for row: PaymentRow, method: PaymentMethod?) -> Double {
        guard
            let method,
            method.account.code != storeCreditCode,
            let feeText = method.feeRate,
            let feeRate = Double(feeText),
            feeRate > 0
        else {
            return 0
        }

        return NSDecimalNumber(decimal: ManualTenderAmounts.surcharge(amount: row.amount, feeRate: feeText)).doubleValue
    }

    private func roundMoney(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }
}

// MARK: - Keyed card split charge (partial amounts + preflight)

enum KeyedCardChargePreparation {
    static func prepare(
        grossAmount: Double,
        gatewayStatus: () async throws -> GatewayStatus,
        createIntent: (Double) async throws -> CardPaymentIntent,
        validateSession: () throws -> Void = {}
    ) async throws -> (publishableKey: String, intent: CardPaymentIntent, paymentIntentId: String) {
        guard grossAmount.isFinite, grossAmount > 0 else {
            throw APIError(status: 0, message: "Check the charge amount again before charging.")
        }
        try validateSession()
        let status = try await gatewayStatus()
        try validateSession()
        guard status.enabled, status.provider.lowercased() == "stripe" else {
            throw APIError(status: 0, message: "Stripe payments are not enabled.")
        }
        guard let publishableKey = status.publishableKey?.nilIfBlank else {
            throw APIError(status: 0, message: "Stripe publishable key is not configured.")
        }
        let intent = try await createIntent(grossAmount)
        try validateSession()
        guard let clientSecret = intent.clientSecret?.nilIfBlank else {
            throw APIError(status: 0, message: "The server did not return a card payment client secret.")
        }
        let secretIntentId = clientSecret.range(of: "_secret_").map { String(clientSecret[..<$0.lowerBound]) }
        guard let paymentIntentId = intent.paymentIntentId?.nilIfBlank ?? secretIntentId?.nilIfBlank else {
            throw APIError(status: 0, message: "The server did not identify the card payment. Refresh before charging.")
        }
        if let amount = intent.amount, !amount.isFinite || abs(amount - grossAmount) >= 0.005 {
            throw APIError(status: 0, message: "The charge amount changed. Check the amount again before charging.")
        }
        return (publishableKey, intent, paymentIntentId)
    }
}

/// Collects a keyed-card charge. The amount entered is what the card is charged,
/// fee included — the server divides the fee back out and applies the rest to
/// the invoice. Anything below the fee-inclusive ceiling splits the payment,
/// leaving the remainder for another tender.
private struct KeyedCardSplitSheet: View {
    let invoiceId: String
    let balance: Double
    let onPaid: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var presentationContext: ScenePresentationContext
    @EnvironmentObject private var auth: AuthStore
    @State private var amountText = ""
    @State private var preflight: ChargePreflight?
    /// The server's fee-inclusive full-balance total: both the default and the
    /// most this card can be charged. Quoted, never computed here — the client
    /// has no business knowing the fee rate.
    @State private var maxGross: Double?
    @State private var quoting = true
    @State private var checked = false
    @State private var acknowledgedWarnings = false
    @State private var charging = false
    @State private var errorMessage: String?

    private var amountValue: Double {
        AppFormat.parseAmount(amountText) ?? 0
    }

    private var validAmount: Bool {
        guard let maxGross else { return false }
        return amountValue > 0 && amountValue <= maxGross + 0.005
    }

    private var hasWarnings: Bool {
        (preflight?.warnings.isEmpty ?? true) == false
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    RowLine(title: "Invoice balance", trailing: AppFormat.money(balance))
                    if let maxGross {
                        RowLine(title: "With card fee", trailing: AppFormat.money(maxGross))
                    }
                }

                Section {
                    TextField("Amount charged to the card", text: $amountText)
                        .keyboardType(.decimalPad)
                        .disabled(maxGross == nil || charging)
                    Button("Charge the full balance") {
                        if let maxGross { amountText = String(format: "%.2f", maxGross) }
                    }
                    .disabled(maxGross == nil || charging)
                } header: {
                    Text("Amount charged to the card")
                } footer: {
                    if quoting {
                        Text("Getting the card total from the server...")
                    } else if let maxGross {
                        Text("This is what the card is charged, card fee included. Up to \(AppFormat.money(maxGross)). Enter less to leave the rest for another tender.")
                    } else {
                        Text("The server could not quote this invoice, so there is no amount to charge.")
                    }
                }

                if checked {
                    if let preflight {
                        Section("Breakdown") {
                            RowLine(title: "Charged to the card", trailing: AppFormat.money(preflight.amount))
                            RowLine(title: "Applied to invoice", trailing: AppFormat.money(preflight.applied))
                            if preflight.surcharge > 0 {
                                RowLine(title: "Card fee", trailing: AppFormat.money(preflight.surcharge))
                            }
                            if preflight.isPartial {
                                RowLine(title: "Balance left open", trailing: AppFormat.money(preflight.remaining))
                                if let remainingGross = preflight.remainingGross {
                                    RowLine(title: "Next full card charge", trailing: AppFormat.money(remainingGross))
                                }
                            }
                        }

                        if hasWarnings {
                            Section("Warnings") {
                                ForEach(preflight.warnings, id: \.code) { warning in
                                    Label(warning.message, systemImage: "exclamationmark.triangle.fill")
                                        .foregroundStyle(Theme.danger)
                                }
                                Button(acknowledgedWarnings ? "Warnings acknowledged" : "Acknowledge warnings") {
                                    acknowledgedWarnings = true
                                }
                                .disabled(acknowledgedWarnings)
                            }
                        }
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(.red).font(.subheadline)
                    }
                }

                Section {
                    Button(checked ? (charging ? "Charging..." : "Charge \(AppFormat.money(preflight?.amount ?? amountValue))") : "Check charge") {
                        Task { await continueFlow() }
                    }
                    .disabled(charging || !validAmount || (checked && hasWarnings && !acknowledgedWarnings))
                }
            }
            .navigationTitle("Card payment")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(charging)
                }
            }
            .task {
                await loadCeiling()
            }
            .onChange(of: amountText) { _, _ in
                checked = false
                preflight = nil
                acknowledgedWarnings = false
            }
            .interactiveDismissDisabled(charging)
        }
    }

    @MainActor
    private func continueFlow() async {
        guard !charging else { return }
        errorMessage = nil
        if !checked {
            await checkPreflight()
            return
        }
        await charge()
    }

    /// Quote the whole balance once on open. Its gross is the ceiling and the
    /// default, so the fee never has to be worked out on this side.
    @MainActor
    private func loadCeiling() async {
        guard maxGross == nil else { return }
        quoting = true
        defer { quoting = false }
        do {
            let quote = try await PaymentsAPI().chargePreflight(invoiceId: invoiceId, processor: .keyedCard)
            maxGross = quote.amount
            if amountText.isEmpty {
                amountText = String(format: "%.2f", quote.amount)
            }
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not price this invoice."
        }
    }

    @MainActor
    private func checkPreflight() async {
        charging = true
        defer { charging = false }
        do {
            preflight = try await PaymentsAPI().chargePreflight(
                invoiceId: invoiceId,
                processor: .keyedCard,
                grossAmount: roundMoney(amountValue)
            )
            checked = true
            acknowledgedWarnings = false
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not check this charge."
        }
    }

    @MainActor
    private func charge() async {
        guard checked, let confirmedQuote = preflight,
              confirmedQuote.warnings.isEmpty || acknowledgedWarnings else { return }
        charging = true
        errorMessage = nil
        defer { charging = false }
        let session = AppSessionIdentity(auth)
        do {
            let prepared = try await KeyedCardChargePreparation.prepare(
                grossAmount: confirmedQuote.amount,
                gatewayStatus: {
                    let gateway = try await PaymentsAPI().gatewayStatus()
                    guard !auth.isLocal || gateway.canKeyIn == true else {
                        throw APIError(status: 403, message: "Keyed card payments are unavailable at this warehouse.")
                    }
                    return gateway
                },
                createIntent: { gross in
                    try await PaymentsAPI().cardIntent(invoiceId: invoiceId, grossAmount: gross)
                },
                validateSession: {
                    guard session.isCurrent(auth) else { throw CancellationError() }
                }
            )
            let intent = prepared.intent
            guard let clientSecret = intent.clientSecret?.nilIfBlank else { return }

            STPAPIClient.shared.publishableKey = prepared.publishableKey

            var configuration = PaymentSheet.Configuration()
            configuration.merchantDisplayName = "Tire Force US"
            configuration.allowsDelayedPaymentMethods = false

            let paymentSheet = PaymentSheet(
                paymentIntentClientSecret: clientSecret,
                configuration: configuration
            )
            let result = try await present(paymentSheet: paymentSheet)
            guard session.isCurrent(auth) else { throw CancellationError() }

            switch result {
            case .completed:
                _ = try? await PaymentsAPI().settleManual(paymentIntentId: prepared.paymentIntentId)
                guard session.isCurrent(auth) else { throw CancellationError() }
                onPaid(prepared.paymentIntentId)
                dismiss()
            case .canceled:
                errorMessage = "Card entry canceled."
            case .failed(let error):
                throw error
            }
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Card payment failed."
        }
    }

    @MainActor
    private func present(paymentSheet: PaymentSheet) async throws -> PaymentSheetResult {
        guard let controller = presentationContext.topViewController else {
            throw APIError(status: 0, message: "Card entry could not open.")
        }

        return await withCheckedContinuation { continuation in
            paymentSheet.present(from: controller) { result in
                continuation.resume(returning: result)
            }
        }
    }

    private func roundMoney(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }
}

struct PaymentRow: Identifiable {
    let id = UUID()
    var paymentMethodId: String
    var amount: String
    var reference: String
    var plannedDepositDate = ""

    var amountValue: Double { Double(amount) ?? 0 }
}

private struct PaymentRowEditor: View {
    @Binding var row: PaymentRow
    @EnvironmentObject private var i18n: I18nStore

    let methods: [PaymentMethod]
    let creditBalance: Double?
    let storeCreditCode: String

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            FormOptionPicker(title: "Method", selection: $row.paymentMethodId, options: methods, id: \.id) { $0.name }
            .onChange(of: row.paymentMethodId) { _, _ in
                row.plannedDepositDate = ""
            }

            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(i18n.t("payment.amountToCollect"))
                    .font(.caption).foregroundStyle(Theme.muted)
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.sm) {
                    Text("$").foregroundStyle(Theme.muted)
                    TextField("0.00", text: $row.amount)
                        .font(.title3.weight(.semibold)).monospacedDigit()
                        .keyboardType(.decimalPad)
                        .accessibilityLabel(i18n.t("payment.amountToCollect"))
                }
                if !row.amount.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   CollectionMoney.cents(row.amount) == nil {
                    Text(i18n.t("payment.invalidAmount"))
                        .font(.caption).foregroundStyle(Theme.danger)
                }
            }

            TextField("Reference", text: $row.reference)

            if let method = methods.first(where: { $0.id == row.paymentMethodId }) {
                if method.account.code == "1010" {
                    PlannedCheckDepositDateField(date: $row.plannedDepositDate)
                }
                if method.account.code == storeCreditCode {
                    Text("Available store credit: \(AppFormat.money(creditBalance))")
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                } else if let feeText = method.feeRate, let feeRate = Double(feeText), feeRate > 0 {
                    Text("Card fee: \(String(format: "%.2f", feeRate * 100))%")
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                }
            }
        }
        .padding(.vertical, Theme.Space.xs)
    }
}

struct PlannedCheckDepositDateField: View {
    @Binding var date: String
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.timeZone) private var timeZone
    @State private var showingDatePicker = false
    @State private var selectedDate = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text(i18n.t("payment.plannedDepositDate"))
                .font(.subheadline)
            Button {
                selectedDate = CheckDates.date(date, in: timeZone) ?? Date()
                showingDatePicker = true
            } label: {
                Label(date.isEmpty ? i18n.t("checks.setDate") : date, systemImage: "calendar")
            }
            .buttonStyle(.bordered)
            .accessibilityLabel(i18n.t("payment.plannedDepositDate"))
            .accessibilityValue(date.isEmpty ? i18n.t("checks.unscheduled") : date)
        }
        .sheet(isPresented: $showingDatePicker) {
            NavigationStack {
                ScrollView {
                    DatePicker(i18n.t("payment.plannedDepositDate"), selection: $selectedDate, displayedComponents: .date)
                        .datePickerStyle(.graphical)
                        .padding()
                }
                .navigationTitle(i18n.t("checks.plannedDate"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(i18n.t("common.cancel")) {
                            showingDatePicker = false
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(i18n.t("common.done")) {
                            date = CheckDates.string(selectedDate, in: timeZone)
                            showingDatePicker = false
                        }
                    }
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }
}
