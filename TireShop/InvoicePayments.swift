import SwiftUI

extension InvoicePayment {
    enum Correction: Equatable { case request, reverse, refund }

    @MainActor func correction(_ auth: AuthStore, pending: Set<String>) -> Correction? {
        guard auth.has("sales.view"), auth.user?.isDemo != true, status == "SETTLED",
              !pending.contains(id), let value = Double(amount), value.isFinite, value > 0 else { return nil }
        if processor != nil {
            guard processor?.nilIfBlank != nil, externalId?.nilIfBlank != nil else { return nil }
            return auth.has("payments.reverse") ? .refund : nil
        }
        guard auth.canActOrRequest("payments.reverse") else { return nil }
        return auth.has("payments.reverse") ? .reverse : .request
    }
}

struct InvoicePaymentsView: View {
    let invoiceId, reference: String
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @State private var payments: [InvoicePayment] = []
    @State private var pending = Set<String>()
    @State private var submitted = Set<String>()
    @State private var selected: InvoicePayment?
    @State private var reason = ""
    @State private var busy = false
    @State private var problem: String?
    @State private var notice: String?
    @State private var session: AppSessionIdentity?

    var body: some View {
        List {
            Section(reference) {
                if busy { ProgressView() }
                if let problem {
                    InlineErrorText(message: problem)
                    Button(i18n.t("common.retry")) { Task { await load() } }.disabled(busy)
                }
                if let notice { Text(notice) }
                if !busy && payments.isEmpty && problem == nil {
                    Text(i18n.plan("No payments recorded", "暂无收款记录")).foregroundStyle(.secondary)
                }
                ForEach(payments) { payment in
                    VStack(alignment: .leading, spacing: 6) {
                        RowLine(title: payment.paymentMethod?.name ?? payment.processor ?? payment.id,
                                subtitle: payment.status, trailing: AppFormat.money(payment.amount))
                        if let date = payment.createdAt { Text(AppFormat.dateTime(date)).font(.footnote) }
                        if let fee = payment.surchargeAmount, (Double(fee) ?? 0) > 0 {
                            LabeledContent(i18n.plan("Card fee", "手续费"), value: AppFormat.money(fee))
                        }
                        if let value = payment.reference { Text(value).textSelection(.enabled) }
                        if let value = payment.note { Text(value) }
                        if let deposit = payment.plannedDepositDate { Text(deposit) }
                        if pending.contains(payment.id) {
                            Text(i18n.plan("Reversal awaiting approval", "撤销待审批")).foregroundStyle(Theme.warning)
                        } else if let operation = payment.correction(auth, pending: submitted), problem == nil {
                            Button(title(operation), role: .destructive) {
                                reason = ""
                                selected = payment
                            }.buttonStyle(.borderless).disabled(busy)
                        }
                    }
                }
            }
        }
        .navigationTitle(i18n.plan("Payment history", "收款记录"))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: AppSessionIdentity(auth)) {
            payments = []
            pending = []
            submitted = []
            selected = nil
            notice = nil
            session = AppSessionIdentity(auth)
            await load()
        }
        .refreshable { await load() }
        .sheet(item: $selected) { payment in
            NavigationStack {
                Form {
                    if let operation = payment.correction(auth, pending: submitted.union(pending)) {
                        Section(reference) {
                            Text(payment.paymentMethod?.name ?? payment.id)
                            Text(AppFormat.money(payment.amount)).font(.title2.bold())
                            if let date = payment.createdAt { Text(AppFormat.dateTime(date)) }
                            Text(operation == .refund
                                ? i18n.plan("This sends a full refund to the original card.", "将原路全额退回银行卡。")
                                : i18n.plan("This reverses the recorded payment. Return any funds separately.",
                                            "此操作会撤销收款记录，实际退款需另行处理。"))
                            TextField(i18n.plan("Reason", "原因"), text: $reason, axis: .vertical)
                        }
                        Button(title(operation), role: .destructive) {
                            Task { await submit(payment, operation) }
                        }
                        .disabled(reason.nilIfBlank == nil)
                    }
                    if busy { ProgressView() }
                }
                .disabled(busy)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(i18n.t("common.cancel")) { selected = nil }.disabled(busy)
                    }
                }.interactiveDismissDisabled(busy)
            }
        }
    }

    private func title(_ correction: InvoicePayment.Correction) -> String {
        switch correction {
        case .request: return i18n.plan("Request reversal", "申请撤销")
        case .reverse: return i18n.plan("Reverse payment", "撤销收款")
        case .refund: return i18n.plan("Refund card", "退回银行卡")
        }
    }

    private func pendingIDs() async throws -> Set<String> {
        guard auth.canActOrRequest("payments.reverse") else { return [] }
        var ids = Set<String>()
        var page = 1
        while let session, session.isCurrent(auth) {
            let result = try await ApprovalsAPI().list(status: "PENDING", mine: false, page: page, pageSize: 50)
            ids.formUnion(result.items.compactMap { $0.action == "payment.reverse" ? $0.entityId : nil })
            if result.pageSize <= 0 || result.items.isEmpty || result.page * result.pageSize >= result.total { break }
            guard result.page == page else { throw URLError(.badServerResponse) }
            page += 1
        }
        return ids
    }

    private func load() async {
        guard !busy, let session, session.isCurrent(auth), auth.has("sales.view") else { return }
        busy = true
        defer { busy = false }
        problem = nil
        do {
            let records = try await PaymentsAPI().invoicePayments(invoiceId: invoiceId)
            guard session.isCurrent(auth), !Task.isCancelled else { return }
            payments = records
            if records.contains(where: { $0.status == "SETTLED" }) {
                let ids = try await pendingIDs()
                if session.isCurrent(auth) { pending = ids }
            }
        } catch { if session.isCurrent(auth), !Task.isCancelled { problem = error.localizedDescription } }
    }

    private func submit(_ payment: InvoicePayment, _ operation: InvoicePayment.Correction) async {
        guard !busy, let session, session.isCurrent(auth), let note = reason.nilIfBlank,
              selected == payment, operation == payment.correction(auth, pending: pending.union(submitted)) else { return }
        busy = true
        problem = nil
        notice = nil
        defer { busy = false; selected = nil }
        do {
            let ids = try await pendingIDs()
            guard session.isCurrent(auth), !Task.isCancelled else { return }
            let items = try await PaymentsAPI().invoicePayments(invoiceId: invoiceId)
            guard session.isCurrent(auth), !Task.isCancelled else { return }
            payments = items
            pending = ids
            guard items.contains(payment), operation == payment.correction(auth, pending: ids.union(submitted)) else {
                notice = i18n.plan("Payment changed. Review its current status.", "收款记录有变动，请重新核实。")
                return
            }
            submitted.insert(payment.id)
            if operation == .refund {
                let result = try await PaymentsAPI().refundProcessor(paymentId: payment.id, reason: note)
                guard session.isCurrent(auth) else { return }
                notice = result.status == "succeeded"
                    ? i18n.plan("Card refund succeeded.", "银行卡退款成功。")
                    : i18n.plan("Refund unconfirmed. Check the processor before retrying.", "退款尚未确认，请先核实支付平台状态。")
            } else {
                let result = try await PaymentsAPI().reverse(paymentId: payment.id, reason: note)
                guard session.isCurrent(auth) else { return }
                if result.approvalRequest != nil {
                    pending.insert(payment.id)
                    notice = i18n.plan("Reversal requested.", "已提交撤销申请。")
                } else { notice = i18n.plan("Payment reversed.", "已撤销收款。") }
            }
            let updated = try await PaymentsAPI().invoicePayments(invoiceId: invoiceId)
            if session.isCurrent(auth) { payments = updated }
        } catch {
            guard session.isCurrent(auth) else { return }
            if let rejection = error as? APIError, (400..<500).contains(rejection.status), rejection.status != 408 {
                problem = rejection.localizedDescription
            } else if submitted.contains(payment.id) {
                problem = i18n.plan("Check payment status before another attempt. Refresh only reads the invoice.",
                                    "请核对收款状态后再试，刷新仅重新读取发票。")
            } else { problem = error.localizedDescription }
        }
    }
}
