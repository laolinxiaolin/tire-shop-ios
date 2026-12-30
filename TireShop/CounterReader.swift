import SwiftUI

struct CounterReader: Decodable, Identifiable, Equatable {
    let id: String
    let label, status, deviceType: String?
    var available: Bool { status?.lowercased() == "online" }
    var title: String { [label?.nilIfBlank ?? id, deviceType, status].compactMap { $0 }.joined(separator: " · ") }

    struct Directory: Decodable { let readers: [CounterReader] }
}

struct CounterReaderRequest: Encodable, Equatable {
    let invoiceId: String
    let readerId: String
    let grossAmount: Double

    static func isSettled(_ payments: [InvoicePayment], intent: String) -> Bool {
        !intent.isEmpty && payments.contains { $0.externalId == intent && $0.status == "SETTLED" }
    }

    static func amount(_ raw: String) -> Double? {
        let normalized = raw.replacingOccurrences(of: ",", with: ".")
        guard normalized.range(of: #"^[0-9]{1,10}(\.[0-9]{1,2})?$"#, options: .regularExpression) != nil,
              let value = Double(normalized), value > 0 else { return nil }
        return value
    }

    init?(invoice: String, reader: CounterReader?, text: String, quote: ChargePreflight?, acknowledged: Bool) {
        guard let reader, reader.available, !reader.id.isEmpty, !invoice.isEmpty, let quote,
              let amount = Self.amount(text), abs(amount - quote.amount) < 0.005,
              quote.applied > 0, quote.applied <= quote.balance + 0.005,
              quote.surcharge >= 0, abs(quote.applied + quote.surcharge - amount) < 0.005,
              quote.warnings.isEmpty || acknowledged else { return nil }
        invoiceId = invoice
        readerId = reader.id
        grossAmount = amount
    }
}

extension PaymentsAPI {
    func counterReaders() async throws -> [CounterReader] {
        let result: CounterReader.Directory = try await client.request(
            "/payments/stripe/readers", cachePolicy: .reloadIgnoringLocalCacheData)
        return result.readers
    }

    func sendToCounter(_ input: CounterReaderRequest, server: String) async throws -> TerminalIntent {
        try await client.request("/payments/stripe/terminal/intent", method: "POST",
                                 body: input, expectedServerURL: server)
    }
}

// Share pending attempts across windows. Returning to this invoice only checks
// for an existing payment and never resubmits the reader action.
@MainActor
private final class CounterAttempts: ObservableObject {
    static let shared = CounterAttempts()
    struct Key: Hashable { let server, invoice: String }
    enum Phase: Equatable { case sending, waiting(String), uncertain }
    @Published var entries: [Key: Phase] = [:]
}

struct CounterReaderLink: View {
    let invoice: String
    let reference: String?
    let customer: String
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore

    var body: some View {
        if !auth.isLocal && auth.has("payments.collect"), auth.has("sales.view"), auth.user?.isDemo != true {
            NavigationLink {
                CounterReaderScreen(invoice: invoice, reference: reference, customer: customer)
                    .id(AppSessionIdentity(auth))
            } label: {
                Label(i18n.plan("Charge on card reader", "使用读卡器收款"), systemImage: "creditcard.and.123")
            }
        }
    }
}

private struct CounterReaderScreen: View {
    let invoice: String
    let reference: String?
    let customer: String
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var attempts = CounterAttempts.shared
    @State private var readers: [CounterReader] = []
    @State private var selected = ""
    @State private var amount = ""
    @State private var quote: ChargePreflight?
    @State private var acknowledged = false
    @State private var busy = false
    @State private var problem: String?
    @State private var recorded = false
    @State private var verifyReset = false
    @State private var session: AppSessionIdentity?

    private var key: CounterAttempts.Key { .init(server: session?.server ?? Server.baseURLString, invoice: invoice) }
    private var allowed: Bool {
        !auth.isLocal && auth.has("payments.collect") && auth.has("sales.view") && auth.user?.isDemo != true && session?.isCurrent(auth) == true
    }
    private var request: CounterReaderRequest? {
        CounterReaderRequest(invoice: invoice, reader: readers.first { $0.id == selected }, text: amount,
                             quote: quote, acknowledged: acknowledged)
    }

    var body: some View {
        Form {
            Section(reference ?? invoice) {
                Text(customer).font(.headline)
                if busy { ProgressView() }
                if let problem { InlineErrorText(message: problem) }
            }
            if recorded {
                Label(i18n.plan("Payment recorded", "收款已入账"), systemImage: "checkmark.circle.fill")
                Button(i18n.plan("Done", "完成")) { dismiss() }
            } else if let pending = attempts.entries[key] {
                pendingSection(pending)
            } else if allowed {
                selection
            }
        }
        .navigationTitle(i18n.plan("Card reader", "读卡器"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(attempts.entries[key] == .sending)
        .task {
            session = AppSessionIdentity(auth)
            if attempts.entries[key] == nil && !recorded { await check(refresh: true) }
        }
        .task(id: attempts.entries[key]) {
            if case .waiting(let intentID) = attempts.entries[key] { await poll(intentID) }
        }
    }

    @ViewBuilder private var selection: some View {
        Section(i18n.plan("Registered readers", "已注册读卡器")) {
            Picker(i18n.plan("Reader", "读卡器"), selection: $selected) {
                Text(i18n.plan("Select a reader", "请选择读卡器")).tag("")
                ForEach(readers) { reader in
                    Text(reader.title).tag(reader.id).disabled(!reader.available)
                }
            }
            if !busy && !readers.contains(where: \.available) {
                Text(i18n.plan("No reader is online.", "没有在线的读卡器。"))
            }
            Button(i18n.plan("Refresh readers and balance", "刷新读卡器和余额")) {
                Task { await check(refresh: true) }
            }
        }.disabled(busy)
        Section(i18n.plan("Amount including fee", "含手续费金额")) {
            TextField("0.00", text: Binding(get: { amount }, set: {
                amount = $0
                quote = nil
                acknowledged = false
            })).keyboardType(.decimalPad)
            if let quote {
                LabeledContent(i18n.plan("Balance", "未付余额"), value: AppFormat.money(quote.balance))
                LabeledContent(i18n.plan("Applied to invoice", "抵扣发票"), value: AppFormat.money(quote.applied))
                LabeledContent(i18n.plan("Card fee", "手续费"), value: AppFormat.money(quote.surcharge))
                LabeledContent(i18n.plan("Remaining", "剩余应付"), value: AppFormat.money(quote.remaining))
                if !quote.warnings.isEmpty {
                    ForEach(quote.warnings.indices, id: \.self) { index in
                        Label(quote.warnings[index].message, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(Theme.warning)
                    }
                    Toggle(i18n.plan("I reviewed the warnings", "已核对风险提示"), isOn: $acknowledged)
                }
                Button(i18n.plan("Charge ", "收款 ") + AppFormat.money(quote.amount)) {
                    Task { await send() }
                }.disabled(request == nil)
            } else {
                Button(i18n.plan("Review charge", "核对收款")) { Task { await check(refresh: false) } }
                    .disabled(CounterReaderRequest.amount(amount) == nil)
            }
        }.disabled(busy)
    }

    @ViewBuilder private func pendingSection(_ phase: CounterAttempts.Phase) -> some View {
        Section {
            Text(i18n.plan("Check the reader and invoice before taking another payment. Leaving this screen won't cancel the charge.",
                           "请先核实读卡器和发票状态。离开此页面不会取消收款。"))
            if case .waiting(let intent) = phase {
                Text(intent).font(.footnote).textSelection(.enabled)
                Button(i18n.plan("Check payment status", "查询支付状态")) { Task { await poll(intent, verify: true) } }
                    .disabled(busy)
            }
            if phase != .sending && !busy && allowed {
                Button(i18n.plan("Reader did not charge", "读卡器未扣款"), role: .destructive) { verifyReset = true }
                    .confirmationDialog(i18n.plan("Verified no payment was taken and the reader is idle?",
                                                  "已确认没有扣款且读卡器空闲？"), isPresented: $verifyReset, titleVisibility: .visible) {
                        Button(i18n.plan("Reload invoice", "重新加载发票"), role: .destructive) {
                            guard attempts.entries[key] == phase else { return }
                            attempts.entries[key] = nil
                            dismiss()
                        }
                    }
            }
        }
    }

    private func check(refresh: Bool) async {
        guard allowed, !busy, attempts.entries[key] == nil else { return }
        busy = true
        defer { busy = false }
        problem = nil
        quote = nil
        acknowledged = false
        do {
            if refresh {
                let online = try await PaymentsAPI().counterReaders()
                guard allowed, !Task.isCancelled else { return }
                readers = online
                if !readers.contains(where: { $0.id == selected && $0.available }) { selected = "" }
            }
            let result = try await PaymentsAPI().chargePreflight(invoiceId: invoice, processor: .terminal,
                grossAmount: refresh ? nil : CounterReaderRequest.amount(amount))
            guard allowed, !Task.isCancelled else { return }
            if refresh { amount = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), result.amount) }
            quote = result
        } catch { if allowed && !Task.isCancelled { problem = error.localizedDescription } }
    }

    private func send() async {
        guard allowed, !busy, let request, let quote, let session, attempts.entries[key] == nil else { return }
        let entry = key
        busy = true
        problem = nil
        defer { busy = false }
        var sent = false
        do {
            let latest = try await PaymentsAPI().chargePreflight(invoiceId: invoice, processor: .terminal,
                                                                 grossAmount: request.grossAmount)
            guard allowed, !Task.isCancelled, attempts.entries[entry] == nil, self.request == request else { return }
            guard latest == quote else {
                self.quote = latest
                acknowledged = false
                problem = i18n.plan("Invoice details changed. Review again.", "发票信息已变更，请重新核对。")
                return
            }
            attempts.entries[entry] = .sending
            sent = true
            let intent = try await PaymentsAPI().sendToCounter(request, server: session.server)
            guard intent.readerId == request.readerId, !intent.paymentIntentId.isEmpty,
                  abs(intent.amount - request.grossAmount) < 0.005 else {
                attempts.entries[entry] = .uncertain
                return
            }
            attempts.entries[entry] = .waiting(intent.paymentIntentId)
        } catch {
            if sent && attempts.entries[entry] == .sending { attempts.entries[entry] = .uncertain }
            if allowed { problem = error.localizedDescription }
        }
    }

    private func poll(_ intent: String, verify: Bool = false) async {
        guard allowed, !busy, attempts.entries[key] == .waiting(intent) else { return }
        busy = true
        defer { busy = false }
        do {
            if verify, auth.user?.warehouseScope != nil {
                // Reconcile only this original intent. Never dispatch another charge on retry.
                let status = try await PaymentsAPI().settleTerminal(paymentIntentId: intent)
                guard allowed, attempts.entries[key] == .waiting(intent), !Task.isCancelled else { return }
                if status.booked {
                    recorded = true
                    attempts.entries[key] = nil
                    return
                }
            }
            for _ in 0..<60 {
                try await Task.sleep(for: .seconds(2))
                guard allowed, attempts.entries[key] == .waiting(intent) else { return }
                let payments: [InvoicePayment] = try await APIClient.shared.request(
                    "/invoices", pathSegments: [invoice, "payments"], cachePolicy: .reloadIgnoringLocalCacheData)
                guard allowed, attempts.entries[key] == .waiting(intent), !Task.isCancelled else { return }
                if payments.contains(where: { $0.externalId == intent && ["FAILED", "REFUNDED"].contains($0.status) }) {
                    problem = i18n.plan("Failed or refunded. Check the invoice before collecting another payment.",
                                       "付款失败或已退款，请核对发票后再收款。")
                    return
                }
                if CounterReaderRequest.isSettled(payments, intent: intent) {
                    recorded = true
                    attempts.entries[key] = nil
                    return
                }
            }
            problem = i18n.plan("Still waiting for confirmation. Check status again.", "尚未收到支付确认，请再次查询。")
        } catch { if allowed && !Task.isCancelled { problem = error.localizedDescription } }
    }
}
