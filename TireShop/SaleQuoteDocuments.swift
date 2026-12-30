import SwiftUI

enum SaleQuoteAction: CaseIterable {
    case preview, share, print, email, promote, revert, cancel

    var label: String {
        switch self {
        case .preview: return "saleDetail.previewQuote"
        case .share: return "saleDetail.shareQuote"
        case .print: return "saleDetail.printQuote"
        case .email: return "saleDetail.emailQuote"
        case .promote: return "saleDetail.promoteToQuote"
        case .revert: return "saleDetail.backToDraft"
        case .cancel: return "saleDetail.cancelQuote"
        }
    }

    var icon: String {
        switch self {
        case .preview: return "doc.text"
        case .share: return "square.and.arrow.up"
        case .print: return "printer"
        case .email: return "envelope"
        case .promote: return "doc.badge.plus"
        case .revert: return "arrow.uturn.backward"
        case .cancel: return "xmark.circle"
        }
    }

    func isAvailable(for sale: Sale, canView: Bool, canManage: Bool, demo: Bool) -> Bool {
        guard canView, sale.invoice == nil, !sale.requiresReturnWorkflow else { return false }
        switch self {
        case .preview, .share, .print:
            // As on web the server renders a masked PDF for demo sessions.
            return sale.status == "QUOTE"
        case .email:
            return sale.status == "QUOTE" && canManage && !demo
        case .promote:
            return sale.status == "DRAFT" && canManage && !sale.lines.isEmpty
        case .revert, .cancel:
            return sale.status == "QUOTE" && canManage
        }
    }

    @MainActor
    func isAvailable(for sale: Sale, auth: AuthStore) -> Bool {
        isAvailable(for: sale, canView: auth.has("sales.view"), canManage: auth.has("sales.manage"),
                    demo: auth.user?.isDemo == true)
    }
}

struct QuoteEmailInput: Encodable {
    let to: String?
    let subject: String?
    let message: String?

    init(to: String, subject: String, message: String) {
        self.to = to.nilIfBlank
        self.subject = subject.nilIfBlank
        self.message = message.nilIfBlank
    }
}

extension SalesAPI {
    static func quoteFileName(_ reference: String?) -> String {
        guard let reference = reference?.nilIfBlank else { return "quote.pdf" }
        let unsafe = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:"))
        return "quote-\(reference.components(separatedBy: unsafe).joined(separator: "-")).pdf"
    }

    // The quote document endpoints render the current sale even if a different
    // window has already invoiced it. Check the reviewed version before use.
    func isCurrentQuote(_ sale: Sale) async throws -> Bool {
        guard sale.status == "QUOTE", sale.invoice == nil, !sale.requiresReturnWorkflow else { return false }
        let current: Sale = try await client.request("/sales/\(sale.id)", cachePolicy: .reloadIgnoringLocalCacheData)
        return current == sale
    }

    func downloadQuotePDF(_ sale: Sale) async throws -> URL {
        try await client.download("/sales/\(sale.id)/quote-pdf", fileName: Self.quoteFileName(sale.ref),
                                  preserveFileName: true)
    }

    func emailQuote(id: String, body: QuoteEmailInput, server: String) async throws -> InvoiceEmailResult {
        try await client.request("/sales/\(id)/quote-email", method: "POST", body: body, expectedServerURL: server)
    }
}

struct QuoteEmailView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss
    let sale: Sale

    @State private var to: String
    @State private var subject = ""
    @State private var message = ""
    @State private var sending = false
    @State private var sentTo: String?
    @State private var errorMessage: String?
    @State private var needsReview = false
    @State private var request: Task<Void, Never>?

    init(sale: Sale) {
        self.sale = sale
        _to = State(initialValue: sale.customer.email ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    RowLine(title: sale.customer.name, subtitle: sale.ref, trailing: AppFormat.money(sale.total))
                    if let sentTo {
                        Label(i18n.t("saleDetail.emailSentBody", ["to": sentTo]), systemImage: "checkmark.circle.fill")
                            .foregroundStyle(Theme.success)
                    } else {
                        AppTextField(label: i18n.t("saleDetail.emailToLabel"), text: $to,
                                     placeholder: i18n.t("saleDetail.emailToPlaceholder"),
                                     keyboardType: .emailAddress, textContentType: .emailAddress)
                        Text(i18n.t("saleDetail.emailHint"))
                            .font(.footnote)
                            .foregroundStyle(Theme.muted)
                    }
                }
                if sentTo == nil {
                    Section {
                        TextField(i18n.t("saleDetail.quoteSubject"), text: $subject)
                        TextField(i18n.t("saleDetail.quoteMessage"), text: $message, axis: .vertical)
                            .lineLimit(3...8)
                    } footer: {
                        Text(i18n.t("saleDetail.quoteAttached"))
                    }
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(Theme.danger)
                }
            }
            .disabled(sending)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(i18n.t("saleDetail.emailQuote"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(i18n.t(sentTo == nil ? "common.cancel" : "common.done")) { dismiss() }
                        .disabled(sending)
                }
                if sentTo == nil && !needsReview {
                    ToolbarItem(placement: .confirmationAction) {
                        Button {
                            request = Task { await send() }
                        } label: {
                            if sending {
                                ProgressView().accessibilityLabel(i18n.t("saleDetail.emailSending"))
                            } else {
                                Text(i18n.t("saleDetail.sendQuote"))
                            }
                        }
                        .disabled(sending || !SaleQuoteAction.email.isAvailable(for: sale, auth: auth))
                    }
                }
            }
        }
        .interactiveDismissDisabled(sending)
        .onDisappear { request?.cancel() }
    }

    @MainActor
    private func send() async {
        guard !Task.isCancelled, !sending, !needsReview, sentTo == nil,
              SaleQuoteAction.email.isAvailable(for: sale, auth: auth) else { return }
        let session = AppSessionIdentity(auth)
        let input = QuoteEmailInput(to: to, subject: subject, message: message)
        errorMessage = nil
        sending = true
        defer { sending = false }
        let api = SalesAPI()
        var submitted = false
        do {
            let current = try await api.isCurrentQuote(sale)
            guard !Task.isCancelled, session.isCurrent(auth),
                  SaleQuoteAction.email.isAvailable(for: sale, auth: auth) else { return }
            guard current else {
                needsReview = true
                errorMessage = i18n.t("saleDetail.quoteChanged")
                return
            }
            submitted = true
            let result = try await api.emailQuote(id: sale.id, body: input, server: session.server)
            guard !Task.isCancelled, session.isCurrent(auth) else { return }
            if result.ok {
                sentTo = result.to
            } else {
                errorMessage = i18n.t("saleDetail.quoteEmailFailed")
            }
        } catch {
            guard !Task.isCancelled, session.isCurrent(auth) else { return }
            let status = (error as? APIError)?.status ?? 0
            if submitted && (status == 0 || status == 408 || status >= 500) {
                // The mailer has no idempotency key. Never automatically retry.
                needsReview = true
                errorMessage = i18n.t("saleDetail.quoteEmailUncertain")
            } else {
                errorMessage = error.localizedDescription
            }
        }
    }
}
