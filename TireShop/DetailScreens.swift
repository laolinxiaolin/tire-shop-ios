import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum SaleSalespersonPolicy {
    static func allowsAssignment(status: SaleStatus) -> Bool {
        status == "INVOICED" || status == "PAID"
    }

    static func options(
        staff: [CustomerSalesperson],
        currentID: String?,
        current: CustomerSalesperson?
    ) -> [CustomerSalesperson] {
        var people: [String: CustomerSalesperson] = [:]
        for person in staff where person.status == "ACTIVE" {
            people[person.id] = person
        }
        if let currentID {
            // Keep an existing attribution visible even when its employee is
            // inactive or absent from the active staff page. Prefer fresh staff
            // status to the sale snapshot when both contain the employee.
            people[currentID] = staff.first { $0.id == currentID }
                ?? (current?.id == currentID ? current : nil)
                ?? CustomerSalesperson(id: currentID, fullName: "Assigned salesperson", status: nil)
        }
        return people.values.sorted {
            $0.fullName.localizedCaseInsensitiveCompare($1.fullName) == .orderedAscending
        }
    }

    static func canSave(
        status: SaleStatus,
        selectedID: String?,
        currentID: String?,
        options: [CustomerSalesperson]
    ) -> Bool {
        guard allowsAssignment(status: status), selectedID != currentID else { return false }
        guard let selectedID else { return true }
        return options.contains { $0.id == selectedID && $0.status == "ACTIVE" }
    }
}

struct SaleDetailNativeView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @EnvironmentObject private var presentationContext: ScenePresentationContext
    @Environment(\.dismiss) private var dismiss

    let id: String
    var warehouseCodes: [String] = []
    var saleLoader: (String) async throws -> Sale = { try await SalesAPI().get(id: $0) }
    var skuDetailsLoader: ([String]) async throws -> [String: TireSku] = {
        try await SaleDetailSkuLoader().load(itemIDs: $0)
    }
    var salespersonLoader: () async throws -> [CustomerSalesperson] = {
        try await EmployeesAPI().list(pageSize: 200).items.map {
            CustomerSalesperson(id: $0.id, fullName: $0.fullName, status: $0.status)
        }
    }
    @State private var paymentContext: PaymentContext?
    @State private var pdfPreview: PreviewFile?
    @State private var downloadingPDF = false
    @State private var printingPDF = false
    @State private var emailContext: EmailContext?
    @State private var quoteEmail: Sale?
    @State private var quoteShare: PreviewFile?
    @State private var quoteAction: SaleQuoteAction?
    @State private var quoteDownload: Task<Void, Never>?
    @State private var cancellingQuote: Sale?
    @State private var quoteCancellationReason = ""
    @State private var actionError: String?
    @State private var showReverseConfirm = false
    @State private var reviewedInvoiceID: String?
    @State private var voidContext: VoidContext?
    @State private var reverting = false
    @State private var showDeleteConfirm = false
    @State private var draftForDeletion: Sale?
    @State private var deleting = false
    @State private var confirming = false
    @State private var reloadToken = UUID()
    @State private var hasAppeared = false
    @State private var salespersonOptions: [CustomerSalesperson] = []
    @State private var selectedSalespersonId = ""
    @State private var salespersonOptionsLoaded = false
    @State private var salespersonOptionsLoading = false
    @State private var salespersonSeeded = false
    @State private var savingSalesperson = false
    @State private var showPayLink = false
    @State private var payLinkContext: PayLinkContext?
    @State private var skusByLineItemId: [String: TireSku] = [:]
    @State private var skuDetailsRequestID = UUID()

    private var canSend: Bool {
        auth.has("sales.manage")
    }

    private func canAssignSalesperson(for sale: Sale) -> Bool {
        auth.has("sales.salesperson.assign") && auth.has("employees.view") && auth.has("sales.viewAll")
            && SaleSalespersonPolicy.allowsAssignment(status: sale.status)
    }

    private func invoiceNumber(for sale: Sale, invoice: SaleInvoice?) -> String {
        sale.ref?.nilIfBlank ?? invoice?.ref?.nilIfBlank ?? invoice?.id ?? ""
    }

    private struct VoidContext: Identifiable {
        let sale: Sale
        let access: SaleVoidAccess
        let session: AppSessionIdentity
        var id: String { sale.id }
    }

    @ViewBuilder
    private func saleHeader(_ sale: Sale) -> some View {
        let name = sale.customer.company?.nilIfBlank ?? sale.customer.name
        let reference = [sale.ref ?? sale.id, AppFormat.dateTime(sale.createdAt),
                         sale.channel == "ONLINE" ? i18n.t("salesList.online") : nil]
            .compactMap { $0 }.joined(separator: " · ")
        let header = RowLine(title: name, subtitle: reference, trailing: AppFormat.money(sale.total))
        if auth.has("customers.view") {
            NavigationLink(value: AppRoute.customerDetail(id: sale.customerId, name: sale.customer.name)) { header }
        } else { header }
    }

    @ViewBuilder
    private func saleTotals(_ sale: Sale) -> some View {
        let rate = Double(sale.taxRate).map { SaleTaxPercentage.text(SaleTaxPercentage.fromFraction($0)) }
        RowLine(title: i18n.t("saleDetail.subtotal"), trailing: AppFormat.money(sale.subtotal))
        RowLine(title: rate.map { i18n.t("saleDetail.tax", ["rate": $0]) } ?? i18n.t("salesList.col.tax"),
                trailing: AppFormat.money(sale.taxAmount))
        RowLine(title: i18n.t("saleDetail.total"), trailing: AppFormat.money(sale.total))
        if auth.has("accounting.view") && auth.has("sales.viewAll") {
            NavigationLink { FETLedgerScreen(saleID: sale.id) } label: {
                Label(i18n.shop("FET allocations", "联邦消费税分配"), systemImage: "book.closed")
            }
        }
    }

    var body: some View {
        AsyncContentView(load: { SaleDetailSnapshot(sale: try await saleLoader(id)) }) { detail in
            let sale = detail.sale
            List {
                Section {
                    saleHeader(sale)
                    RowLine(title: "Status", subtitle: sale.status)
                    AdaptiveStack {
                        Text(i18n.t("saleForm.fulfillment"))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        SaleFulfillmentBadge(fulfillment: sale.fulfillment)
                    }
                    RowLine(title: i18n.t("customers.priceLevel"),
                            trailing: sale.priceLevelAtQuote.map { i18n.t($0.localizationKey) } ?? "—")
                    if let address = sale.deliveryAddressData {
                        RowLine(title: i18n.t("shipment.destination"), subtitle: address.display)
                    }
                    if let fee = sale.deliveryFee, (Double(fee) ?? 0) > 0 {
                        RowLine(title: i18n.t("shipment.fee"), trailing: AppFormat.money(fee))
                    }
                    if let day = sale.estimatedDeliveryAt {
                        RowLine(title: i18n.t("shipment.estimated"), trailing: String(day.prefix(10)))
                    }
                    if let reason = sale.manualTaxRateReason {
                        RowLine(title: i18n.t("shipment.reason"), subtitle: reason)
                    }
                    AdaptiveStack {
                        Text(i18n.t("saleForm.warehouse"))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        // The detail endpoint currently returns just the primary site.
                        SaleWarehouseBadges(codes: warehouseCodes.first == sale.location ? warehouseCodes : [sale.location])
                    }
                    if canAssignSalesperson(for: sale) || sale.salesperson != nil {
                        salespersonRows(sale)
                    }
                }

                Section("Lines") {
                    ForEach(sale.lines) { line in
                        SaleLineDetailRow(line: line, sku: skusByLineItemId[line.itemId])
                    }
                    saleTotals(sale)
                }

                if sale.id == id {
                    quoteSection(sale)
                }

                if let invoice = sale.invoice {
                    let balance = max(0, (Double(invoice.amountDue) ?? 0) - (Double(invoice.paidTotal) ?? 0))
                    Section("Invoice") {
                        RowLine(
                            title: "Invoice # \(invoiceNumber(for: sale, invoice: invoice))",
                            subtitle: "Paid \(AppFormat.money(invoice.paidTotal))",
                            trailing: AppFormat.money(balance)
                        )

                        if auth.has("sales.view") {
                            NavigationLink {
                                InvoicePaymentsView(invoiceId: invoice.id, reference: invoiceNumber(for: sale, invoice: invoice))
                            } label: {
                                Label(i18n.plan("Payment history", "收款记录"), systemImage: "clock.arrow.circlepath")
                            }
                        }
                        Button {
                            Task { await downloadPDF(invoice: invoice, saleRef: sale.ref) }
                        } label: {
                            HStack {
                                Label("View invoice PDF", systemImage: "doc.text")
                                if downloadingPDF {
                                    Spacer()
                                    ProgressView()
                                }
                            }
                        }
                        .disabled(downloadingPDF || printingPDF)

                        Button {
                            Task { await printPDF(invoice: invoice, sale: sale) }
                        } label: {
                            HStack {
                                Label("Print invoice", systemImage: "printer")
                                if printingPDF {
                                    Spacer()
                                    ProgressView()
                                }
                            }
                        }
                        .disabled(downloadingPDF || printingPDF)

                        if canSend {
                            Button {
                                emailContext = EmailContext(invoice: invoice, saleRef: sale.ref)
                            } label: {
                                Label("Email invoice", systemImage: "envelope")
                            }

                            if !auth.isLocal {
                                Button {
                                    payLinkContext = PayLinkContext(invoice: invoice, saleRef: sale.ref)
                                } label: {
                                    Label("Create / share pay link", systemImage: "link")
                                }
                            }
                        }

                        if balance > 0.005 && auth.has("payments.collect") {
                            if !auth.isLocal {
                                NavigationLink(value: AppRoute.tapToPay(
                                    invoiceId: invoice.id,
                                    amount: balance,
                                    saleId: sale.id,
                                    saleRef: sale.ref,
                                    customerName: sale.customer.company ?? sale.customer.name
                                )) {
                                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                                        Label("Tap to Pay on iPhone", systemImage: "wave.3.right.circle")
                                            .fontWeight(.semibold)
                                        Text("Accept Apple Pay, contactless cards, and other contactless digital wallets on an eligible iPhone.")
                                            .font(.caption)
                                            .foregroundStyle(Theme.muted)
                                    }
                                }
                            }
                            CounterReaderLink(invoice: invoice.id, reference: sale.ref,
                                              customer: sale.customer.company ?? sale.customer.name)
                            Button {
                                paymentContext = PaymentContext(invoice: invoice, customerId: sale.customerId)
                            } label: {
                                Label("Card / manual payment", systemImage: "creditcard")
                            }
                        }
                    }
                }

                Section {
                    if sale.requiresReturnWorkflow, ["DRAFT", "QUOTE"].contains(sale.status) {
                        Label(i18n.shop("This sale is linked to a return. Review it in Returns.", "此销售单关联退货，请在退货中复核。"), systemImage: "link")
                            .foregroundStyle(Theme.muted)
                        if let linked = sale.replacementForReturn, auth.has("returns.view") {
                            NavigationLink(i18n.shop("Review return", "复核退货"), value: AppRoute.returnDetail(linked.id))
                        }
                    } else if sale.draftRetention == "FET", sale.status == "DRAFT" {
                        Text(i18n.shop("This draft is retained for federal excise tax records.", "此草稿需保留以备联邦消费税记录。"))
                            .foregroundStyle(Theme.muted)
                    }
                    if canSend, sale.id == id, !sale.requiresReturnWorkflow, sale.invoice == nil,
                       sale.status == "DRAFT" || sale.status == "QUOTE" {
                        Button {
                            Task { await confirmAndInvoice(sale) }
                        } label: {
                            HStack {
                                Label("Confirm & invoice", systemImage: "checkmark.seal")
                                if confirming {
                                    Spacer()
                                    ProgressView()
                                }
                            }
                        }
                        .disabled(confirming)
                    }

                    if canSend, sale.id == id {
                        if sale.canEditOrdinaryDraft {
                            NavigationLink(value: AppRoute.editSale(sale.id)) {
                                Text("Edit sale")
                            }
                        }
                    }
                    if sale.id == id, ["INVOICED", "PAID"].contains(sale.status), sale.invoice != nil,
                       auth.has("returns.create"), auth.has("returns.view"), auth.user?.isDemo != true {
                        NavigationLink(value: AppRoute.startReturn(saleId: sale.id, saleRef: sale.ref)) {
                            Text("Return")
                        }
                    }

                    if canSend, !auth.isLocal, !sale.requiresReturnWorkflow, sale.id == id, sale.status == "INVOICED", let invoice = sale.invoice,
                       Double(invoice.paidTotal) == 0, auth.user?.isDemo != true {
                        Button(role: .destructive) {
                            reviewedInvoiceID = invoice.id
                            showReverseConfirm = true
                        } label: {
                            HStack {
                                Label("Return to draft", systemImage: "arrow.uturn.backward")
                                if reverting {
                                    Spacer()
                                    ProgressView()
                                }
                            }
                        }
                        .disabled(reverting)
                    }

                    if canSend, sale.id == id, sale.canDeleteOrdinaryDraft {
                        Button(role: .destructive) {
                            draftForDeletion = sale
                            showDeleteConfirm = true
                        } label: {
                            HStack {
                                Label("Delete draft", systemImage: "trash")
                                if deleting {
                                    Spacer()
                                    ProgressView()
                                }
                            }
                        }
                        .disabled(deleting)
                    }
                }
                .disabled(quoteAction != nil)
                if sale.id == id, let access = SaleVoidAccess.resolve(sale: sale, auth: auth) {
                    Section {
                        Button(role: .destructive) {
                            voidContext = VoidContext(sale: sale, access: access, session: AppSessionIdentity(auth))
                        } label: {
                            Label(i18n.t(access.label), systemImage: "xmark.seal")
                        }
                        .disabled(reverting || savingSalesperson)
                    } footer: {
                        Text(i18n.t(access == .direct ? "saleDetail.undoNote" : "saleDetail.undoNoteApproval"))
                    }
                }
            }
            .listStyle(.insetGrouped)
            .task(id: detail.revision) { await loadSkuDetails(for: sale) }
            .onChange(of: detail.revision) { _, _ in resetQuoteDocuments() }
        }
        .id(reloadToken)
        .navigationTitle("Sale")
        .sheet(item: $voidContext) { context in
            SaleVoidSheet(sale: context.sale, access: context.access, session: context.session) {
                guard context.session.isCurrent(auth), id == context.sale.id else { return }
                reloadToken = UUID()
                BrowsingRecords.changed(.sale, id: context.sale.id)
            }
        }
        .sheet(item: $paymentContext) { context in
            PaymentSheetNativeView(
                invoiceId: context.invoice.id,
                balance: max(0, (Double(context.invoice.amountDue) ?? 0) - (Double(context.invoice.paidTotal) ?? 0)),
                customerId: context.customerId,
                onPaid: {
                    let session = AppSessionIdentity(auth)
                    async let sale = SalesAPI().get(id: id)
                    async let payments = PaymentsAPI().invoicePayments(invoiceId: context.invoice.id)
                    _ = try await (sale, payments)
                    guard session.isCurrent(auth) else { throw CancellationError() }
                    paymentContext = nil
                    reloadToken = UUID()
                    BrowsingRecords.changed(.sale, id: id)
                }
            )
        }
        .sheet(item: $pdfPreview) { preview in
            QuickLookSheet(url: preview.url)
        }
        .sheet(item: $emailContext) { context in
            InvoiceEmailView(invoice: context.invoice, saleRef: context.saleRef)
        }
        .sheet(item: $quoteEmail) { sale in
            QuoteEmailView(sale: sale)
        }
        .sheet(item: $quoteShare) { file in
            ActivityShareSheet(items: [file.url])
        }
        .alert(i18n.t("saleDetail.cancelQuoteTitle"), isPresented: Binding(
            get: { cancellingQuote != nil }, set: { if !$0 { cancellingQuote = nil } }
        ), presenting: cancellingQuote) { sale in
            TextField(i18n.t("saleDetail.cancelQuoteReason"), text: $quoteCancellationReason)
            Button(i18n.t("saleDetail.cancelQuote"), role: .destructive) {
                runQuoteAction(.cancel, sale: sale, reason: quoteCancellationReason.nilIfBlank)
            }
            Button(i18n.t("common.cancel"), role: .cancel) {}
        } message: { _ in
            Text(i18n.t("saleDetail.cancelQuoteBody"))
        }
        .sheet(item: $payLinkContext) { context in
            PayLinkSheet(invoice: context.invoice, saleRef: context.saleRef)
        }
        .alert("Return to draft?", isPresented: $showReverseConfirm) {
            Button("Return to draft", role: .destructive) {
                Task { await reverseToDraft() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Tires are restocked, the invoice is removed, and journal entries are reversed. You can then edit the sale.")
        }
        .alert("Delete draft?", isPresented: $showDeleteConfirm) {
            Button("Delete", role: .destructive) {
                Task { await deleteDraft() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently deletes the draft sale. This cannot be undone.")
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } }
        )) {
            Button("OK", role: .cancel) { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
        .onAppear {
            if hasAppeared {
                reloadToken = UUID()
            } else {
                hasAppeared = true
            }
        }
        .onChange(of: id) { _, _ in resetQuoteDocuments() }
        .onDisappear { quoteDownload?.cancel() }
    }

    @ViewBuilder
    private func quoteSection(_ sale: Sale) -> some View {
        let actions = SaleQuoteAction.allCases.filter { $0.isAvailable(for: sale, auth: auth) }
        if !actions.isEmpty {
            Section {
                ForEach(actions, id: \.self) { action in
                    Button(role: action == .cancel ? .destructive : nil) {
                        if action == .cancel {
                            quoteCancellationReason = ""
                            cancellingQuote = sale
                        } else {
                            runQuoteAction(action, sale: sale)
                        }
                    } label: {
                        HStack {
                            Label(i18n.t(action.label), systemImage: action.icon)
                                .fixedSize(horizontal: false, vertical: true)
                            if action == quoteAction {
                                Spacer()
                                ProgressView()
                            }
                        }
                        .frame(minHeight: 44)
                    }
                }
            } header: {
                Text(i18n.t("status.QUOTE"))
            } footer: {
                Text(i18n.t(sale.status == "DRAFT" ? "saleDetail.saveQuoteHint" : "saleDetail.quoteNote"))
            }
            .disabled(quoteAction != nil || confirming || deleting)
        }
    }

    private func resetQuoteDocuments() {
        quoteDownload?.cancel()
        quoteEmail = nil
        quoteShare = nil
        pdfPreview = nil
        cancellingQuote = nil
    }

    private func runQuoteAction(_ action: SaleQuoteAction, sale: Sale, reason: String? = nil) {
        guard quoteAction == nil, !confirming, !deleting, sale.id == id,
              action.isAvailable(for: sale, auth: auth) else { return }
        if action == .email {
            quoteEmail = sale
            return
        }
        actionError = nil
        quoteAction = action
        let session = AppSessionIdentity(auth)
        let task = Task { @MainActor in
            defer { quoteAction = nil }
            guard !Task.isCancelled, session.isCurrent(auth) else { return }
            let api = SalesAPI()
            do {
                if sale.status == "QUOTE" {
                    let current = try await api.isCurrentQuote(sale)
                    guard !Task.isCancelled, session.isCurrent(auth),
                          action.isAvailable(for: sale, auth: auth) else { return }
                    guard current else {
                        actionError = i18n.t("saleDetail.quoteChanged")
                        return
                    }
                }
                switch action {
                case .preview, .share, .print:
                    let url = try await api.downloadQuotePDF(sale)
                    guard !Task.isCancelled, session.isCurrent(auth), action.isAvailable(for: sale, auth: auth) else {
                        TemporaryDownloadStore.remove(url)
                        return
                    }
                    if action == .print {
                        DocumentPrinter.print(url: url, jobName: url.lastPathComponent, from: presentationContext.topViewController)
                    } else if action == .share {
                        quoteShare = PreviewFile(url: url)
                    } else {
                        pdfPreview = PreviewFile(url: url)
                    }
                    return
                case .promote:
                    _ = try await api.promoteToQuote(id: sale.id, expectedUpdatedAt: auth.user?.warehouseScope == nil ? nil : sale.updatedAt)
                case .revert: _ = try await api.revertQuoteToDraft(id: sale.id)
                case .cancel: _ = try await api.cancelQuote(id: sale.id, reason: reason)
                case .email: return
                }
                guard session.isCurrent(auth) else { return }
                reloadToken = UUID()
                BrowsingRecords.changed(.sale, id: sale.id)
            } catch {
                guard !Task.isCancelled, session.isCurrent(auth) else { return }
                actionError = error.localizedDescription
            }
        }
        if action == .preview || action == .share || action == .print {
            quoteDownload = task
        }
    }

    @MainActor
    private func deleteDraft() async {
        guard !deleting, !confirming, quoteAction == nil, canSend, let draft = draftForDeletion,
              draft.id == id, draft.canDeleteOrdinaryDraft else { return }
        let session = AppSessionIdentity(auth)
        deleting = true
        defer { deleting = false; draftForDeletion = nil }
        actionError = nil
        do {
            let fresh: Sale = try await APIClient.shared.request("/sales", pathSegments: [id], cachePolicy: .reloadIgnoringLocalCacheData)
            guard session.isCurrent(auth), canSend, !Task.isCancelled else { return }
            guard fresh == draft, fresh.canDeleteOrdinaryDraft else {
                actionError = i18n.shop("The draft changed. Review it before deletion.", "草稿已变更，请复核后再删除。")
                reloadToken = UUID()
                return
            }
            _ = try await SalesAPI().deleteDraft(id: id)
            guard session.isCurrent(auth) else { return }
            BrowsingRecords.changed(.sale, id: id, deleted: true)
            dismiss()
        } catch {
            actionError = (error as? LocalizedError)?.errorDescription ?? "The draft could not be deleted."
        }
    }

    @MainActor
    private func reverseToDraft() async {
        guard !reverting, !auth.isLocal, canSend, let invoice = reviewedInvoiceID?.nilIfBlank else { return }
        let session = AppSessionIdentity(auth)
        reverting = true
        defer { reverting = false; reviewedInvoiceID = nil }
        actionError = nil
        do {
            let payments = try await PaymentsAPI().invoicePayments(invoiceId: invoice)
            guard session.isCurrent(auth), !Task.isCancelled else { return }
            guard payments.isEmpty else { throw APIError(status: 409, message: "Review this invoice’s payment history first.") }
            _ = try await SalesAPI().reverseToDraft(id: id, expectedInvoiceId: auth.user?.warehouseScope == nil ? nil : invoice)
            guard session.isCurrent(auth) else { return }
            reloadToken = UUID()
            BrowsingRecords.changed(.sale, id: id)
        } catch {
            actionError = (error as? LocalizedError)?.errorDescription ?? "The sale could not be returned to draft."
        }
    }

    @MainActor
    private func confirmAndInvoice(_ sale: Sale) async {
        guard !deleting, !confirming, quoteAction == nil, canSend, sale.id == id,
              !sale.requiresReturnWorkflow, sale.invoice == nil, ["DRAFT", "QUOTE"].contains(sale.status) else { return }
        let session = AppSessionIdentity(auth)
        confirming = true
        defer { confirming = false }
        actionError = nil
        do {
            _ = try await SalesAPI().confirm(id: id, expectedUpdatedAt: auth.user?.warehouseScope == nil ? nil : sale.updatedAt)
            guard session.isCurrent(auth) else { return }
            reloadToken = UUID()
            BrowsingRecords.changed(.sale, id: id)
        } catch {
            actionError = (error as? LocalizedError)?.errorDescription ?? "The draft could not be confirmed and invoiced."
        }
    }

    @MainActor
    private func loadSkuDetails(for sale: Sale) async {
        let session = AppSessionIdentity(auth)
        let requestID = UUID()
        skuDetailsRequestID = requestID
        skusByLineItemId = [:]
        let skuIds = sale.lines.filter { $0.itemType.uppercased() == "SKU" }.map(\.itemId)
        do {
            let details = try await skuDetailsLoader(skuIds)
            guard !Task.isCancelled, session.isCurrent(auth), skuDetailsRequestID == requestID else { return }
            skusByLineItemId = details
        } catch {
            // Historical line snapshots remain visible when current inventory
            // details are missing or unavailable.
        }
    }

    /// Loads the salesperson picker options once, lazily, only when the row is
    /// shown (permission-gated) rather than on every sale-detail load. The
    /// current selection is seeded synchronously before any `await` so the Save
    /// button can't be tapped against an empty picker mid-fetch.
    @MainActor
    private func loadSalespersonOptionsIfNeeded(sale: Sale) async {
        guard canAssignSalesperson(for: sale) else { return }
        if !salespersonSeeded {
            salespersonSeeded = true
            selectedSalespersonId = sale.salespersonId ?? ""
        }
        guard !salespersonOptionsLoading, !salespersonOptionsLoaded else { return }
        salespersonOptionsLoading = true
        defer { salespersonOptionsLoading = false }
        if let people = try? await salespersonLoader() {
            salespersonOptions = SaleSalespersonPolicy.options(
                staff: people, currentID: sale.salespersonId, current: sale.salesperson
            )
            // Only mark loaded on success so a transient failure can be retried.
            salespersonOptionsLoaded = true
        }
    }

    @ViewBuilder
    private func salespersonRows(_ sale: Sale) -> some View {
        if canAssignSalesperson(for: sale) {
            Picker("Salesperson", selection: $selectedSalespersonId) {
                Text("None").tag("")
                ForEach(salespersonOptions) { person in
                    Text(person.fullName).tag(person.id)
                        .disabled(person.status != "ACTIVE")
                }
            }
            .disabled(savingSalesperson)
            .task { await loadSalespersonOptionsIfNeeded(sale: sale) }

            Button {
                Task { await saveSalesperson(for: sale) }
            } label: {
                Label(savingSalesperson ? "Saving..." : "Save salesperson", systemImage: "person.crop.circle")
            }
            .buttonStyle(.borderless)
            .disabled(savingSalesperson || salespersonOptionsLoading || !salespersonOptionsLoaded
                || !SaleSalespersonPolicy.canSave(
                    status: sale.status, selectedID: selectedSalespersonId.nilIfBlank,
                    currentID: sale.salespersonId, options: salespersonOptions
                ))
        } else if let salesperson = sale.salesperson {
            RowLine(title: "Salesperson", subtitle: salesperson.fullName)
        }

        Text("Commissions are attributed to the assigned salesperson. Leave empty to attribute the sale's credit to the store.")
            .font(.caption)
            .foregroundStyle(Theme.muted)
    }

    @MainActor
    private func saveSalesperson(for sale: Sale) async {
        guard canAssignSalesperson(for: sale), !savingSalesperson,
              salespersonOptionsLoaded, !salespersonOptionsLoading,
              SaleSalespersonPolicy.canSave(
                status: sale.status, selectedID: selectedSalespersonId.nilIfBlank,
                currentID: sale.salespersonId, options: salespersonOptions
              ) else { return }
        savingSalesperson = true
        actionError = nil
        do {
            let patched = try await SalesAPI().assignSalesperson(
                id: id,
                body: SaleSalespersonPatch(salespersonId: selectedSalespersonId.nilIfBlank)
            )
            selectedSalespersonId = patched.salespersonId ?? ""
            reloadToken = UUID()
            BrowsingRecords.changed(.sale, id: id)
        } catch {
            actionError = (error as? LocalizedError)?.errorDescription ?? "Could not save the salesperson."
        }
        savingSalesperson = false
    }

    @MainActor
    private func downloadPDF(invoice: SaleInvoice, saleRef: String?) async {
        downloadingPDF = true
        actionError = nil
        do {
            let url = try await InvoicesAPI().downloadPDF(invoice: invoice, saleRef: saleRef)
            pdfPreview = PreviewFile(url: url)
        } catch {
            actionError = (error as? LocalizedError)?.errorDescription ?? "The invoice PDF could not be downloaded."
        }
        downloadingPDF = false
    }

    @MainActor
    private func printPDF(invoice: SaleInvoice, sale: Sale) async {
        printingPDF = true
        actionError = nil
        do {
            let url = try await InvoicesAPI().downloadPDF(invoice: invoice, saleRef: sale.ref)
            DocumentPrinter.print(
                url: url,
                jobName: "Invoice \(invoiceNumber(for: sale, invoice: invoice))",
                from: presentationContext.topViewController
            )
        } catch {
            actionError = (error as? LocalizedError)?.errorDescription ?? "The invoice PDF could not be printed."
        }
        printingPDF = false
    }

    private struct PaymentContext: Identifiable {
        let invoice: SaleInvoice
        let customerId: String

        var id: String { invoice.id }
    }

    private struct EmailContext: Identifiable {
        let invoice: SaleInvoice
        let saleRef: String?

        var id: String { invoice.id }
    }

    private struct PayLinkContext: Identifiable {
        let invoice: SaleInvoice
        let saleRef: String?

        var id: String { invoice.id }
    }

    private struct SaleDetailSnapshot {
        let sale: Sale
        let revision = UUID()
    }

}

private struct SaleLineDetailRow: View {
    @EnvironmentObject private var i18n: I18nStore
    let line: SaleLine
    let sku: TireSku?

    private var parsed: ParsedSaleLineDetails {
        ParsedSaleLineDetails(description: line.description)
    }

    private var brand: String? {
        firstNonBlank(line.brand, line.sku?.brand, sku?.brand, parsed.brand)
    }

    private var rawSize: String? {
        firstNonBlank(line.size, line.sku?.size, sku?.size, parsed.size)
    }

    private var displaySize: String? {
        rawSize.flatMap(Self.sizeWithoutPly)
    }

    private var model: String? {
        firstNonBlank(line.model, line.sku?.model, sku?.model, parsed.model)
    }

    private var pattern: String? {
        firstNonBlank(line.pattern, line.sku?.pattern, sku?.pattern, parsed.pattern)
    }

    private var plyRating: String? {
        firstNonBlank(line.plyRating, line.sku?.plyRating, sku?.plyRating, parsed.plyRating, rawSize.flatMap(Self.plyRating))
    }

    private var position: String? {
        firstNonBlank(line.position, line.sku?.position, sku?.position, parsed.position)
    }

    private var isTireLine: Bool {
        line.itemType.uppercased() == "SKU" || [brand, displaySize, model, pattern, plyRating, position].contains { $0 != nil }
    }

    private var itemTypeLabel: String {
        line.itemType.replacingOccurrences(of: "_", with: " ").capitalized
    }

    private var title: String {
        [brand, modelPattern].compactMap { $0 }.joined(separator: " ").nilIfBlank ?? line.description
    }

    private var subtitle: String {
        if isTireLine {
            return (["Qty \(line.qty)", displaySize, plyRating, position.map(Self.formatPosition)] as [String?])
                .compactMap { $0?.nilIfBlank }
                .joined(separator: " - ")
        }

        return "Qty \(line.qty) - \(itemTypeLabel)"
    }

    private var modelPattern: String? {
        let cleanModel = model?.nilIfBlank
        let cleanPattern = pattern?.nilIfBlank
        guard cleanPattern != cleanModel else { return cleanModel }
        return [cleanModel, cleanPattern].compactMap { $0 }.joined(separator: " / ").nilIfBlank
    }

    var body: some View {
        AdaptiveStack(alignment: .top, spacing: Theme.Space.md) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(title)
                    .font(.body)
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.text)

                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(Theme.muted)
                if line.itemType == "SKU" {
                    if let standard = line.standardUnitPrice {
                        Text("\(i18n.t("pricing.standard")): \(AppFormat.money(standard))")
                            .font(.caption).foregroundStyle(Theme.muted)
                    }
                    if let component = line.customerFetPerUnit {
                        Text("\(i18n.t("saleForm.customerFet")) · \(AppFormat.money(component))")
                            .font(.caption).foregroundStyle(Theme.muted)
                    }
                    Text("\(i18n.t("pricing.actual")): \(AppFormat.money(line.unitPrice))")
                        .font(.caption).foregroundStyle(Theme.muted)
                    if let standard = line.standardUnitPrice.flatMap(Double.init),
                       let actual = Double(line.unitPrice) {
                        let difference = actual - standard
                        Text("\(i18n.t("pricing.difference")): \(difference > 0 ? "+" : difference < 0 ? "−" : "")\(AppFormat.money(abs(difference)))")
                            .font(.caption).foregroundStyle(Theme.muted)
                    }
                } else {
                    Text("\(i18n.t("pricing.actual")): \(AppFormat.money(line.unitPrice))")
                        .font(.caption).foregroundStyle(Theme.muted)
                }
                if (Double(line.discount) ?? 0) > 0 {
                    Text("\(i18n.t("pricing.additionalAdjustment")): −\(AppFormat.money(line.discount))")
                        .font(.caption).foregroundStyle(Theme.muted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(AppFormat.money(line.lineTotal))
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, Theme.Space.xs)
    }

    private func firstNonBlank(_ values: String?...) -> String? {
        values.compactMap { $0?.nilIfBlank }.first
    }

    fileprivate static func sizeWithoutPly(_ value: String) -> String? {
        var result = value
        if let range = result.range(of: #"\s*-?\s*[0-9]{1,3}\s?PR\b"#, options: [.regularExpression, .caseInsensitive]) {
            result.removeSubrange(range)
        }
        return result.nilIfBlank
    }

    fileprivate static func plyRating(from value: String) -> String? {
        guard let range = value.range(of: #"[0-9]{1,3}\s?PR\b"#, options: [.regularExpression, .caseInsensitive]) else {
            return nil
        }
        return value[range].uppercased().replacingOccurrences(of: " ", with: "")
    }

    private static func formatPosition(_ value: String) -> String {
        switch value.replacingOccurrences(of: "-", with: "_").uppercased() {
        case "STEER":
            return "Steer"
        case "DRIVE":
            return "Drive"
        case "TRAILER":
            return "Trailer"
        case "ALL_POS", "ALL_POSITION":
            return "All position"
        default:
            return value.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}

private struct ParsedSaleLineDetails {
    let brand: String?
    let model: String?
    let size: String?
    let position: String?
    let pattern: String?
    let plyRating: String?

    init(description: String) {
        var text = description.trimmingCharacters(in: .whitespacesAndNewlines)
        var parsedPosition: String?

        if let open = text.lastIndex(of: "("),
           let close = text[open...].firstIndex(of: ")") {
            parsedPosition = String(text[text.index(after: open)..<close]).nilIfBlank
            text = String(text[..<open]).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let parts = text.split(separator: " ")
        guard let sizeIndex = parts.firstIndex(where: Self.looksLikeTireSize) else {
            brand = nil
            model = nil
            size = nil
            position = parsedPosition
            pattern = nil
            plyRating = nil
            return
        }

        let beforeSize = parts[..<sizeIndex].map(String.init)
        let sizeText = String(parts[sizeIndex])
        let parsedModel: String?

        if beforeSize.count >= 2 {
            brand = beforeSize.dropLast().joined(separator: " ").nilIfBlank
            parsedModel = beforeSize.last?.nilIfBlank
        } else {
            brand = beforeSize.first?.nilIfBlank
            parsedModel = nil
        }

        model = parsedModel
        size = SaleLineDetailRow.sizeWithoutPly(sizeText)
        position = parsedPosition
        pattern = parsedModel
        plyRating = SaleLineDetailRow.plyRating(from: sizeText)
    }

    private static func looksLikeTireSize(_ value: Substring) -> Bool {
        guard value.first?.isNumber == true else { return false }
        let uppercased = value.uppercased()
        return uppercased.contains("R") || uppercased.contains("PR") || value.contains("/")
    }
}

struct InvoiceEmailView: View {
    @Environment(\.dismiss) private var dismiss

    let invoice: SaleInvoice
    var saleRef: String? = nil

    private var number: String {
        saleRef?.nilIfBlank ?? invoice.ref?.nilIfBlank ?? invoice.id
    }

    @State private var email = ""
    @State private var sending = false
    @State private var errorMessage: String?
    @State private var sentTo: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let sentTo {
                        Label("Sent to \(sentTo)", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(Theme.success)
                    } else {
                        AppTextField(label: "Recipient email", text: $email, placeholder: "name@example.com", keyboardType: .emailAddress, textContentType: .emailAddress)
                        Text("Leave blank to send to the customer's email on file.")
                            .font(.caption)
                            .foregroundStyle(Theme.muted)
                    }
                } header: {
                    Text("Invoice \(number)")
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(Theme.danger)
                    }
                }
            }
            .navigationTitle("Email Invoice")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(sentTo == nil ? "Cancel" : "Done") { dismiss() }
                }
                if sentTo == nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            Task { await send() }
                        } label: {
                            if sending {
                                ProgressView()
                            } else {
                                Text("Send")
                            }
                        }
                        .disabled(sending)
                    }
                }
            }
        }
    }

    @MainActor
    private func send() async {
        sending = true
        errorMessage = nil
        do {
            let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
            let result = try await InvoicesAPI().email(invoiceId: invoice.id, to: trimmed.isEmpty ? nil : trimmed)
            sentTo = result.to
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "The invoice email could not be sent."
        }
        sending = false
    }
}

// MARK: - Pay links

struct PayLinkSheet: View {
    @Environment(\.dismiss) private var dismiss

    let invoice: SaleInvoice
    let saleRef: String?

    @State private var amountText = ""
    @State private var created: PayLink?
    @State private var emailCustomer = false
    @State private var creating = false
    @State private var errorMessage: String?
    @State private var shareItem: ShareText?
    /// Server-quoted fee-inclusive total for the whole balance: the default and
    /// the ceiling. The client never works the card fee out itself.
    @State private var maxGross: Double?
    @State private var quoting = true

    private var balance: Double {
        max(0, (Double(invoice.amountDue) ?? 0) - (Double(invoice.paidTotal) ?? 0))
    }

    private var amountValue: Double {
        // Invalid/blank input reads as 0 (invalid) rather than silently
        // defaulting to the full balance while the field shows something else.
        AppFormat.parseAmount(amountText) ?? 0
    }

    private var validAmount: Bool {
        guard let maxGross else { return false }
        return amountValue > 0 && amountValue <= maxGross + 0.005
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    RowLine(title: "Invoice", trailing: saleRef?.nilIfBlank ?? invoice.id)
                    RowLine(title: "Balance", trailing: AppFormat.money(balance))
                    if let maxGross {
                        RowLine(title: "With card fee", trailing: AppFormat.money(maxGross))
                    }
                }

                if created == nil {
                    Section {
                        TextField("Card total for this link", text: $amountText)
                            .keyboardType(.decimalPad)
                            .disabled(maxGross == nil)
                        Button("Bill the full balance") {
                            if let maxGross { amountText = String(format: "%.2f", maxGross) }
                        }
                        .disabled(maxGross == nil)
                        // Emailing happens as part of creating the link, and the
                        // server sends it to the customer's address on file, so
                        // this is a choice made up front rather than a recipient
                        // to type in afterwards.
                        Toggle("Email the link to the customer", isOn: $emailCustomer)
                    } header: {
                        Text("Card total for this link")
                    } footer: {
                        if quoting {
                            Text("Getting the card total from the server...")
                        } else if let maxGross {
                            Text("This is what the customer's card is charged, card fee included. Up to \(AppFormat.money(maxGross)). Enter less to bill part of the balance.")
                        } else {
                            Text("The server could not price this invoice, so there is no link to create.")
                        }
                    }
                }

                if let created {
                    Section("Pay link") {
                        if let url = created.url?.nilIfBlank {
                            Text(url)
                                .font(.footnote)
                                .textSelection(.enabled)
                            Button {
                                shareItem = ShareText(text: url)
                            } label: {
                                Label("Share link", systemImage: "square.and.arrow.up")
                            }
                        } else {
                            Text("Stripe did not return a link for this session. Try creating it again.")
                                .font(.subheadline)
                                .foregroundStyle(Theme.danger)
                        }
                    }

                    Section("Customer pays") {
                        RowLine(title: "Applied to invoice", trailing: AppFormat.money(created.applied))
                        if created.surcharge > 0 {
                            RowLine(title: "Card fee", trailing: AppFormat.money(created.surcharge))
                        }
                        RowLine(title: "Total on the link", trailing: AppFormat.money(created.amount))
                        if created.remaining > 0 {
                            RowLine(title: "Remaining balance", trailing: AppFormat.money(created.remaining))
                        }
                    }

                    Section("Email") {
                        if created.emailed {
                            Label("Emailed to the customer", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(Theme.success)
                        } else if emailCustomer {
                            // Asked for, but the server had nowhere to send it.
                            Label(
                                "Not emailed — this customer has no email address on file. Share the link instead.",
                                systemImage: "exclamationmark.triangle.fill"
                            )
                            .foregroundStyle(Theme.danger)
                        } else {
                            Text("Not emailed. Share the link instead.")
                                .font(.subheadline)
                                .foregroundStyle(Theme.muted)
                        }
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(.red).font(.subheadline)
                    }
                }
            }
            .navigationTitle("Pay link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(created == nil ? "Cancel" : "Done") { dismiss() }
                }
                if created == nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(creating ? "Creating..." : "Create link") { Task { await create() } }
                            .disabled(creating || !validAmount)
                    }
                }
            }
            .task {
                await loadCeiling()
            }
            .sheet(item: $shareItem) { item in
                ActivityShareSheet(items: [item.text])
            }
        }
    }

    /// Quote the whole balance once on open. Its gross is both the ceiling and
    /// the default, so the fee is never calculated on this side.
    @MainActor
    private func loadCeiling() async {
        guard maxGross == nil else { return }
        quoting = true
        defer { quoting = false }
        do {
            let quote = try await PaymentsAPI().chargePreflight(invoiceId: invoice.id, processor: .payLink)
            maxGross = quote.amount
            if amountText.isEmpty {
                amountText = String(format: "%.2f", quote.amount)
            }
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not price this invoice."
        }
    }

    @MainActor
    private func create() async {
        creating = true
        errorMessage = nil
        do {
            created = try await PaymentsAPI().payLink(
                invoiceId: invoice.id,
                body: PayLinkCreateInput(email: emailCustomer, grossAmount: amountValue)
            )
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not create the pay link."
        }
        creating = false
    }
}

private struct ShareText: Identifiable {
    let text: String
    let id = UUID()
}

private struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct WorkOrderDetailNativeView: View {
    @EnvironmentObject private var auth: AuthStore

    let id: String

    @State private var order: WorkOrder?
    @State private var loading = false
    @State private var errorMessage: String?
    @State private var taskDescription = ""
    @State private var savingTask = false
    @State private var busyTaskId: String?
    @State private var deletingTask: WorkOrderTask?
    @State private var editing = false

    private var canManage: Bool {
        auth.has("workorders.manage")
    }

    var body: some View {
        Group {
            if loading && order == nil {
                LoadingView(label: "Loading...")
            } else if let order {
                content(order)
            } else if let errorMessage {
                RetryView(message: errorMessage) { Task { await load() } }
            } else {
                LoadingView(label: "Loading...")
            }
        }
        .navigationTitle("Work Order")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if canManage, order != nil {
                    Button {
                        editing = true
                    } label: {
                        Label("Edit", systemImage: "slider.horizontal.3")
                    }
                }
            }
        }
        .sheet(isPresented: $editing) {
            if let order {
                WorkOrderEditorView(order: order) {
                    editing = false
                    Task { await load() }
                }
            }
        }
        .alert("Delete task?", isPresented: Binding(
            get: { deletingTask != nil },
            set: { if !$0 { deletingTask = nil } }
        )) {
            Button("Cancel", role: .cancel) { deletingTask = nil }
            Button("Delete", role: .destructive) {
                Task { await deleteTask() }
            }
        } message: {
            Text("This removes the task from the work order.")
        }
        .task {
            if order == nil { await load() }
        }
        .refreshable {
            await load()
        }
    }

    private func content(_ order: WorkOrder) -> some View {
        List {
            Section {
                NavigationLink(value: AppRoute.saleDetail(order.sale.id)) {
                    RowLine(
                        title: order.sale.customer.name,
                        subtitle: order.sale.ref ?? order.sale.id,
                        trailing: AppFormat.money(order.sale.total)
                    )
                }
                RowLine(title: "Status", subtitle: WorkOrderLabels.title(order.status))
                RowLine(title: "Bay", subtitle: order.bay ?? "-")
                RowLine(title: "Notes", subtitle: order.notes ?? "-")
            }

            if !order.sale.lines.isEmpty {
                Section("Sale Lines") {
                    ForEach(order.sale.lines) { line in
                        RowLine(
                            title: line.description,
                            subtitle: "Qty \(line.qty) - \(line.itemType.replacingOccurrences(of: "_", with: " ").capitalized)"
                        )
                    }
                }
            }

            Section("Tasks") {
                if order.tasks.isEmpty {
                    Text("No tasks yet.")
                        .foregroundStyle(Theme.muted)
                } else {
                    ForEach(order.tasks) { task in
                        WorkOrderTaskRow(
                            task: task,
                            canManage: canManage,
                            busy: busyTaskId == task.id,
                            onToggle: { Task { await toggleTask(task) } },
                            onDelete: { deletingTask = task }
                        )
                    }
                }

                if canManage {
                    HStack(spacing: Theme.Space.sm) {
                        TextField("New task", text: $taskDescription)
                            .textInputAutocapitalization(.sentences)
                            .onSubmit {
                                Task { await addTask() }
                            }

                        Button {
                            Task { await addTask() }
                        } label: {
                            if savingTask {
                                ProgressView()
                            } else {
                                Image(systemName: "plus.circle.fill")
                            }
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Add task")
                        .disabled(savingTask || taskDescription.nilIfBlank == nil)
                    }
                }
            }

            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .foregroundStyle(Theme.danger)
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    @MainActor
    private func load() async {
        loading = true
        errorMessage = nil
        do {
            order = try await WorkOrdersAPI().get(id: id)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load work order."
        }
        loading = false
    }

    @MainActor
    private func addTask() async {
        guard let description = taskDescription.nilIfBlank else { return }
        savingTask = true
        errorMessage = nil
        do {
            _ = try await WorkOrdersAPI().addTask(id: id, description: description)
            taskDescription = ""
            await load()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not add task."
        }
        savingTask = false
    }

    @MainActor
    private func toggleTask(_ task: WorkOrderTask) async {
        busyTaskId = task.id
        errorMessage = nil
        do {
            _ = try await WorkOrdersAPI().toggleTask(workOrderId: id, taskId: task.id, done: !task.done)
            await load()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not update task."
        }
        busyTaskId = nil
    }

    @MainActor
    private func deleteTask() async {
        guard let task = deletingTask else { return }
        deletingTask = nil
        busyTaskId = task.id
        errorMessage = nil
        do {
            _ = try await WorkOrdersAPI().deleteTask(workOrderId: id, taskId: task.id)
            await load()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not delete task."
        }
        busyTaskId = nil
    }
}

private struct WorkOrderTaskRow: View {
    let task: WorkOrderTask
    let canManage: Bool
    let busy: Bool
    let onToggle: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.md) {
            Button {
                onToggle()
            } label: {
                Image(systemName: task.done ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(task.done ? Theme.success : Theme.muted)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(task.done ? "Mark task incomplete" : "Mark task complete")
            .accessibilityHint(task.description)
            .disabled(!canManage || busy)

            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(task.description)
                    .foregroundStyle(task.done ? Theme.muted : Theme.text)
                    .strikethrough(task.done)

                if let doneAt = task.doneAt {
                    Text(AppFormat.dateTime(doneAt))
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                }
            }

            Spacer()

            if busy {
                ProgressView()
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if canManage {
                Button("Delete", role: .destructive) {
                    onDelete()
                }
            }
        }
    }
}

private struct WorkOrderEditorView: View {
    @Environment(\.dismiss) private var dismiss

    let order: WorkOrder
    let onSaved: () -> Void

    @State private var status: WorkOrderStatus
    @State private var bay: String
    @State private var notes: String
    @State private var saving = false
    @State private var errorMessage: String?

    init(order: WorkOrder, onSaved: @escaping () -> Void) {
        self.order = order
        self.onSaved = onSaved
        _status = State(initialValue: order.status)
        _bay = State(initialValue: order.bay ?? "")
        _notes = State(initialValue: order.notes ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Work Order") {
                    Picker("Status", selection: $status) {
                        ForEach(WorkOrderLabels.statuses, id: \.0) { value, label in
                            Text(label).tag(value)
                        }
                    }

                    TextField("Bay", text: $bay)
                    TextField("Notes", text: $notes, axis: .vertical)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(Theme.danger)
                    }
                }
            }
            .navigationTitle("Edit Work Order")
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
                    .disabled(saving)
                }
            }
        }
    }

    @MainActor
    private func save() async {
        saving = true
        errorMessage = nil
        do {
            _ = try await WorkOrdersAPI().update(
                id: order.id,
                body: WorkOrderPatchInput(status: status, bay: bay.nilIfBlank, notes: notes.nilIfBlank)
            )
            onSaved()
            dismiss()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not save work order."
        }
        saving = false
    }
}
struct ContainerDetailNativeView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore

    let id: String

    @State private var container: Container?
    @State private var loading = false
    @State private var busy = false
    @State private var errorMessage: String?
    @State private var actionMessage: String?

    @State private var freight = ContainerSchedule()
    @State private var reviewingContainer = false
    @State private var reference = ""
    @State private var bolNumber = ""
    @State private var isDDP = false
    @State private var costSpread: CostSpreadMethod = "VALUE"
    @State private var location = "MAIN"
    @State private var warehouses: [Warehouse] = []
    @State private var etaAt = ""
    @State private var arrivedAt = ""
    @State private var balanceDueAt = ""
    @State private var notes = ""
    @State private var lines: [ContainerDraftLineEditor] = []

    @State private var editingCost: ContainerCostEditorTarget?
    @State private var dueDateTarget: ContainerCost?
    @State private var deleteCostTarget: ContainerCost?
    @State private var reverseCostTarget: ContainerCost?
    @State private var reverseCostReason = ""
    @State private var skuSearchLineId: String?
    @State private var cancelTarget: ContainerCancellationTarget?
    @State private var showingContainerReceipt = false
    @State private var pendingReceipt = false
    @State private var pendingBatch = false
    @State private var shippingReview: ContainerShipmentReview?
    @State private var showingBatchReceipt = false
    @State private var showingContractReceipt = false
    @State private var skuCorrectionLine: ContainerLine?
    @State private var showingSupplierCorrection = false
    @State private var attachmentPreview: PreviewFile?
    @State private var deleteAttachmentTarget: ContainerAttachment?
    @State private var choosingAttachmentSource = false
    @State private var importingAttachment = false
    @State private var selectingAttachmentPhoto = false
    @State private var attachmentPhotoSelection: PhotosPickerItem?
    @State private var capturingAttachmentPhoto = false
    @State private var attachmentKind: ContainerAttachmentKind = "OTHER"
    @State private var attachmentNote = ""
    @State private var uploadingAttachment = false
    @State private var deletingAttachmentId: String?

    private var canManage: Bool {
        auth.has("purchasing.manage")
    }

    private var canReceive: Bool {
        auth.has("purchasing.receive") && auth.user?.isDemo != true
    }

    private var canChangeSupplier: Bool {
        guard auth.has("purchasing.supplier.change"), let container, container.status != "CANCELLED" else { return false }
        return container.purchaseOrderId == nil || container.purchaseOrder?.count?.containers == 1
    }

    private var editable: Bool {
        guard let container else { return false }
        return ContainerDetailLabels.isEditable(container.status)
    }

    private var canEditDraft: Bool {
        canManage && editable
    }

    private var locationIsActive: Bool {
        warehouses.isEmpty || warehouses.contains { $0.code == location }
    }

    var body: some View {
        Group {
            if loading && container == nil {
                LoadingView(label: "Loading...")
            } else if let container {
                content(container)
            } else if let errorMessage {
                RetryView(message: errorMessage) { Task { await load() } }
            } else {
                LoadingView(label: "Loading...")
            }
        }
        .navigationTitle(container?.ref ?? "Container")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if container == nil { await load() }
        }
        .refreshable {
            await load()
        }
        .sheet(isPresented: $reviewingContainer) {
            if let container {
                ContainerReviewSheet(container: container) {
                    reviewingContainer = false
                    Task { await load(preservingDraft: true) }
                }
            }
        }
        .sheet(item: $editingCost) { target in
            ContainerCostEditorView(containerId: id, cost: target.cost, status: container?.status ?? "CANCELLED",
                                    session: AppSessionIdentity(auth), container: container) {
                editingCost = nil
                Task { await load(preservingDraft: true) }
            }
        }
        .sheet(item: $dueDateTarget) { cost in
            ContainerCostDueDateSheet(containerId: id, cost: cost) {
                dueDateTarget = nil
                Task { await load(preservingDraft: true) }
            }
        }
        .sheet(isPresented: $showingSupplierCorrection) {
            if let container, canChangeSupplier {
                PurchaseSupplierCorrectionSheet(container: container) { updated in
                    guard updated.id == id else { return }
                    // Supplier correction must preserve unsaved shipping,
                    // price, quantity, and reference edits in this draft.
                    self.container = updated
                    actionMessage = i18n.t("purchasing.supplierChange.success", ["name": updated.supplier.name])
                    showingSupplierCorrection = false
                }
            }
        }
        .sheet(item: $skuCorrectionLine) { saved in
            if canManage {
                PurchaseSkuCorrectionSheet(containerId: id, line: saved) { replacement in
                    // Only the persisted SKU changed. Preserve unrelated local draft edits.
                    if let index = lines.firstIndex(where: { $0.id == saved.id && $0.skuId == saved.skuId }) {
                        lines[index].skuId = replacement.id
                        lines[index].skuLabel = replacement.label
                    }
                    skuCorrectionLine = nil
                    actionMessage = i18n.plan("SKU corrected.", "已更正 SKU。")
                    Task { await load(preservingDraft: true) }
                }
            }
        }
        .sheet(isPresented: $showingContainerReceipt, onDismiss: checkPendingReceipt) {
            if let container {
                ContainerReceiptSheet(container: container) {
                    showingContainerReceipt = false
                    self.container = nil
                    Task { await load() }
                }
            }
        }
        .sheet(isPresented: $showingBatchReceipt, onDismiss: checkPendingReceipt) {
            if let container {
                ContractBatchReceiptSheet(container: container) {
                    showingBatchReceipt = false
                    self.container = nil
                    Task { await load() }
                }
            }
        }
        .sheet(isPresented: $showingContractReceipt) {
            if let container, container.hasContractLines {
                ContractReceivingSheet(container: container) {
                    showingContractReceipt = false
                    Task { await load(preservingDraft: true) }
                }
            }
        }
        .sheet(item: $attachmentPreview) { preview in
            QuickLookSheet(url: preview.url)
        }
        .sheet(isPresented: Binding(
            get: { skuSearchLineId != nil },
            set: { if !$0 { skuSearchLineId = nil } }
        )) {
            SkuSearchSheet { sku in
                if let lineId = skuSearchLineId {
                    setLineSku(lineId: lineId, sku: sku)
                }
                skuSearchLineId = nil
            }
        }
        .fileImporter(
            isPresented: $importingAttachment,
            allowedContentTypes: [.pdf, .jpeg, .png, .heic, .heif],
            allowsMultipleSelection: false
        ) { result in
            Task { await handleAttachmentImport(result) }
        }
        .photosPicker(
            isPresented: $selectingAttachmentPhoto,
            selection: $attachmentPhotoSelection,
            matching: .images,
            preferredItemEncoding: .current
        )
        .onChange(of: attachmentPhotoSelection) { _, item in
            guard let item else { return }
            Task { await handleAttachmentPhoto(item) }
        }
        .fullScreenCover(isPresented: $capturingAttachmentPhoto) {
            CameraUploadPicker(
                temporaryPrefix: "purchase-doc-camera",
                fallbackFilenamePrefix: "Purchase document"
            ) { result in
                Task { await handleAttachmentCameraCapture(result) }
            }
            .ignoresSafeArea()
        }
        .confirmationDialog(
            "Add purchase document",
            isPresented: $choosingAttachmentSource,
            titleVisibility: .visible
        ) {
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button {
                    capturingAttachmentPhoto = true
                } label: {
                    Label("Take Photo", systemImage: "camera")
                }
            }

            Button {
                selectingAttachmentPhoto = true
            } label: {
                Label("Choose from Photos", systemImage: "photo.on.rectangle")
            }

            Button {
                importingAttachment = true
            } label: {
                Label("Browse Files", systemImage: "folder")
            }
        } message: {
            Text("Choose where to get the document.")
        }
        .alert("Reverse this cost payment?", isPresented: Binding(
            get: { reverseCostTarget != nil },
            set: { if !$0 { reverseCostTarget = nil } }
        ), presenting: reverseCostTarget) { cost in
            TextField("Reason (optional)", text: $reverseCostReason)
            Button("Cancel", role: .cancel) {}
            Button("Reverse payment", role: .destructive) {
                let reason = reverseCostReason.nilIfBlank
                Task { await reverseCostPayment(cost, reason: reason) }
            }
        } message: { cost in
            Text("\(ContainerDetailLabels.costCategory(cost.category)) · \(AppFormat.money(Double(cost.amountPaid)))\nThe cost will become due again. Payments linked to a supplier document must be reversed from that document.")
        }
        .alert("Delete cost?", isPresented: Binding(
            get: { deleteCostTarget != nil },
            set: { if !$0 { deleteCostTarget = nil } }
        ), presenting: deleteCostTarget) { cost in
            Button("Cancel", role: .cancel) { deleteCostTarget = nil }
            Button("Delete", role: .destructive) {
                Task { await deleteCost(cost) }
            }
        } message: { cost in
            Text("\(cost.reference ?? cost.id) · \(AppFormat.money(cost.amount))\n" + i18n.plan(
                "This removes the bill from current costs. Bills with accounting history are marked void.",
                "此账单将从当前费用中移除。如有账务历史，账单将标记为作废。"
            ))
        }
        .alert("Delete document?", isPresented: Binding(
            get: { deleteAttachmentTarget != nil },
            set: { if !$0 { deleteAttachmentTarget = nil } }
        ), presenting: deleteAttachmentTarget) { attachment in
            Button("Cancel", role: .cancel) { deleteAttachmentTarget = nil }
            Button("Delete", role: .destructive) {
                Task { await deleteAttachment(attachment) }
            }
        } message: { _ in
            Text("This removes the file from the purchase order.")
        }
        .sheet(item: $shippingReview) { review in
            ShipmentReviewSheet(review: review) {
                shippingReview = nil
                Task { await advance(to: "IN_TRANSIT", review: review) }
            }
        }
        .sheet(item: $cancelTarget) { target in
            ContainerCancellationSheet(target: target) { updated in
                cancelTarget = nil
                seed(updated)
                Task { await load() }
            }
        }
    }

    private func content(_ container: Container) -> some View {
        let preview = ContainerLocalPreview.compute(
            isDDP: isDDP, costSpread: costSpread, costs: container.costs, lines: lines, savedLines: container.lines
        )
        return List {
            Section {
                RowLine(
                    title: container.ref ?? container.reference ?? "Container",
                    subtitle: container.supplier.name,
                    trailing: ContainerDetailLabels.status(container.status)
                )
                if let country = container.supplier.country?.nilIfBlank {
                    RowLine(title: "Supplier country", subtitle: country)
                }
                RowLine(title: "Destination warehouse", trailing: container.location)
                if let order = container.purchaseOrder {
                    NavigationLink(value: AppRoute.purchaseOrderDetail(order.id)) {
                        RowLine(title: i18n.t("purchasing.po.currentOrder"), subtitle: order.supplierReference, trailing: order.ref)
                    }
                } else if let orderId = container.purchaseOrderId {
                    NavigationLink(value: AppRoute.purchaseOrderDetail(orderId)) {
                        Text(i18n.t("purchasing.po.currentOrder"))
                    }
                }
                StatusTimelineView(status: container.status)
                if let facts = container.logistics { ContainerLogisticsSummary(value: facts) }
                if let cancelled = container.cancellation {
                    if let reason = cancelled.data?.reason { Text(reason) }
                    Text([cancelled.user?.fullName, cancelled.createdAt.map(AppFormat.dateTime)]
                        .compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(Theme.muted)
                }
            }

            if let actionMessage {
                Section {
                    Text(actionMessage)
                        .font(.subheadline)
                        .foregroundStyle(actionMessageIsError(actionMessage) ? Theme.danger : Theme.success)
                }
            }

            Section("Actions") {
                if (auth.has("fet.confirm") || canManage), container.status != "CANCELLED", auth.user?.isDemo != true {
                    Button {
                        reviewingContainer = true
                    } label: {
                        Label(i18n.plan("Availability and tax review", "可售日期及税费复核"), systemImage: "checklist")
                    }.disabled(busy || loading)
                }
                if auth.has("purchasing.supplier.change"), (container.purchaseOrder?.count?.containers ?? 0) > 1 {
                    Text(i18n.t("purchaseOrders.groupedSupplierHelp"))
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                }
                if canChangeSupplier {
                    Button {
                        showingSupplierCorrection = true
                    } label: {
                        Label(i18n.t("purchasing.supplierChange.title"), systemImage: "arrow.triangle.swap")
                    }
                    .disabled(busy)
                }
                if canEditDraft {
                    Button {
                        Task { await saveDraft() }
                    } label: {
                        Label(busy ? "Saving..." : "Save draft", systemImage: "square.and.arrow.down")
                    }
                    .disabled(busy || !linesAreValid || !locationIsActive)

                    if let next = ContainerDetailLabels.nextStatus(after: container.status), next != "RECEIVED" {
                        if container.hasContractLines && next == "IN_TRANSIT" {
                            Button { Task { await reviewShipment() } } label: {
                                Label(i18n.plan("Save draft and review shipment", "保存草稿并复核发货"), systemImage: "truck.box")
                            }
                            .disabled(busy || loading || !linesAreValid || !locationIsActive)
                        } else {
                            Button { Task { await advance(to: next) } } label: {
                                Label("Mark \(ContainerDetailLabels.status(next))", systemImage: "arrow.right.circle")
                            }
                            .disabled(busy || loading)
                        }
                    }

                    if auth.user?.isDemo != true, let target = ContainerCancellationTarget(
                        id: container.id, ref: container.ref, status: container.status, arrivedAt: container.arrivedAt,
                        receivedAt: container.receivedAt, updatedAt: container.updatedAt
                    ) {
                        Button(role: .destructive) { cancelTarget = target } label: {
                            Label(i18n.plan("Cancel container", "取消货柜"), systemImage: "xmark.circle")
                        }
                        .disabled(busy || loading)
                    }
                } else if !canChangeSupplier && !canReceive {
                    Text("No actions available for this status.")
                        .foregroundStyle(Theme.muted)
                }

                if canReceive, pendingBatch || (container.hasContractLines && ["IN_TRANSIT", "ARRIVED"].contains(container.status)) {
                    Button { showingBatchReceipt = true } label: {
                        Label(pendingBatch ? i18n.plan("Check pending shipment receipt", "查询待确认批量收货")
                              : i18n.plan("Receive multiple shipments", "批量收货"), systemImage: "shippingbox.and.arrow.backward")
                    }.disabled(busy || loading)
                }
                if pendingReceipt, canReceive {
                    Button { showingContainerReceipt = true } label: {
                        Label(i18n.plan("Check pending receipt", "查询待确认收货"), systemImage: "clock.arrow.circlepath")
                    }.disabled(busy || loading)
                } else if container.status == "RECEIVED", canReceive, !container.hasContractLines {
                    Button { showingContainerReceipt = true } label: {
                        Label(i18n.plan("Correct receipt", "更正收货"), systemImage: "arrow.uturn.backward.circle")
                    }.disabled(busy || loading)
                } else if container.status == "ARRIVED", canReceive, !pendingBatch {
                    Button {
                        Task { await receiveContainer() }
                    } label: {
                        Label(container.hasContractLines ? i18n.t("purchasing.receipt.title") : i18n.plan("Receive into inventory", "收货入库"),
                              systemImage: "shippingbox.and.arrow.backward")
                    }
                    .disabled(busy || (container.hasContractLines ? container.lines.isEmpty
                        : (canEditDraft ? (lines.isEmpty || !linesAreValid || !locationIsActive) : container.lines.isEmpty)))
                }
                if container.hasContractLines, canReceive {
                    Text(i18n.t(container.status == "RECEIVED" ? "purchasing.receipt.reversalHelp" : "purchasing.receipt.savedHelp"))
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                }
            }

            Section("Order and Shipping") {
                ContainerScheduleFields(schedule: $freight).disabled(!canEditDraft)
                TextField("PO reference", text: $reference)
                    .disabled(!canEditDraft)
                TextField("BOL / container #", text: $bolNumber)
                    .disabled(!canEditDraft)
                AppTextField(label: "ETA (YYYY-MM-DD)", text: $etaAt, keyboardType: .numbersAndPunctuation, disabled: !canEditDraft)
                AppTextField(label: "Arrived (YYYY-MM-DD)", text: $arrivedAt, keyboardType: .numbersAndPunctuation, disabled: !canEditDraft)
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    AppTextField(label: "Balance payment due (YYYY-MM-DD)", text: $balanceDueAt,
                                 keyboardType: .numbersAndPunctuation, disabled: !canEditDraft)
                    Text("Due date for the supplier balance bill created when this container is received.")
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                }
                Picker("Cost spread", selection: $costSpread) {
                    ForEach(ContainerDetailLabels.spreadOptions, id: \.0) { option in
                        Text(option.1).tag(option.0)
                    }
                }
                .disabled(!canEditDraft || isDDP)
                if !warehouses.isEmpty {
                    WarehousePicker(title: "Destination warehouse", selection: $location,
                                    warehouses: warehouses)
                    .disabled(!canEditDraft)
                } else {
                    TextField("Destination warehouse", text: $location)
                        .textInputAutocapitalization(.characters)
                        .disabled(!canEditDraft)
                }
                if !locationIsActive {
                    Text("Choose an active destination warehouse before saving or receiving.")
                        .font(.caption)
                        .foregroundStyle(Theme.danger)
                }
                Toggle("DDP pricing", isOn: $isDDP)
                    .disabled(!canEditDraft)
                TextField("Notes", text: $notes, axis: .vertical)
                    .lineLimit(2...5)
                    .disabled(!canEditDraft)
            }

            costsSection(title: "Supplier Payments", costs: supplierPaymentCosts, totalLabel: "Recorded")
            costsSection(title: "Container Costs", costs: containerExtraCosts, totalLabel: isDDP ? "Extra costs" : "To spread", allowsEntry: true)
            let retired = container.costs.filter { $0.status == "VOID" }
            if !retired.isEmpty {
                Section(i18n.plan("Voided bills", "已作废账单")) {
                    ForEach(retired) { cost in ContainerCostRow(cost: cost) }
                }
            }

            Section {
                if lines.isEmpty {
                    Text(canEditDraft ? "No lines yet. Add tires before receiving." : "No lines.")
                        .foregroundStyle(Theme.muted)
                } else {
                    ForEach(lines) { line in
                        ContainerLineEditRow(
                            line: binding(for: line.id),
                            editable: canEditDraft,
                            previewLine: preview.lines.first { $0.id == line.id },
                            onPickSku: { skuSearchLineId = line.id },
                            onRemove: { removeLine(line.id) }
                        )
                        if canManage, ["IN_TRANSIT", "ARRIVED"].contains(container.status),
                           let saved = container.lines.first(where: { $0.id == line.id && $0.skuId == line.skuId }) {
                            Button {
                                skuCorrectionLine = saved
                            } label: {
                                Label(i18n.plan("Correct SKU", "更正 SKU") + " · " + saved.sku.sku, systemImage: "arrow.triangle.2.circlepath")
                            }
                            .disabled(busy || loading)
                        }
                    }
                }

                if canEditDraft {
                    Button {
                        addLine()
                    } label: {
                        Label("Add line", systemImage: "plus.circle")
                    }
                }
            } header: {
                Text("Lines")
            } footer: {
                if !linesAreValid {
                    Text("Each line needs a SKU, quantity, unit cost, and FET at 0 or above.")
                        .foregroundStyle(Theme.danger)
                }
            }

            Section {
                if canManage, container.status != "CANCELLED" {
                    Picker("Document type", selection: $attachmentKind) {
                        ForEach(ContainerDetailLabels.attachmentKinds, id: \.0) { kind, label in
                            Text(label).tag(kind)
                        }
                    }
                    .disabled(uploadingAttachment)

                    TextField("Note (optional)", text: $attachmentNote)
                        .disabled(uploadingAttachment)

                    Button {
                        choosingAttachmentSource = true
                    } label: {
                        Label(uploadingAttachment ? "Uploading..." : "Upload document", systemImage: "doc.badge.plus")
                    }
                    .disabled(uploadingAttachment)

                    let metadata = ["kind": attachmentKind, "note": attachmentNote.nilIfBlank].compactMapValues { $0 }
                    RemoteUploadButton(target: .container, recordID: container.id, metadata: metadata, onAttached: { ids in
                        guard !ids.isEmpty, canManage else { return }
                        Task { await load(preservingDraft: true) }
                    })
                    .disabled(uploadingAttachment || deletingAttachmentId != nil)
                }

                let attachments = container.attachments ?? []
                if attachments.isEmpty {
                    Text("No documents on file.")
                        .foregroundStyle(Theme.muted)
                } else {
                    ForEach(attachments) { attachment in
                        AdaptiveStack(alignment: .top) {
                            Button {
                                Task { await openAttachment(attachment) }
                            } label: {
                                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                                    Text(attachment.filename)
                                        .multilineTextAlignment(.leading)
                                    Text(ContainerDetailLabels.attachmentSubtitle(attachment))
                                        .font(.caption)
                                        .foregroundStyle(Theme.muted)
                                        .multilineTextAlignment(.leading)
                                }
                            }
                            .buttonStyle(.plain)
                            .frame(maxWidth: .infinity, alignment: .leading)

                            if canManage {
                                Button(role: .destructive) {
                                    deleteAttachmentTarget = attachment
                                } label: {
                                    if deletingAttachmentId == attachment.id {
                                        ProgressView()
                                    } else {
                                        Image(systemName: "trash")
                                            .frame(minWidth: 44, minHeight: 44)
                                    }
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Delete \(attachment.filename)")
                                .disabled(deletingAttachmentId != nil)
                            }
                        }
                    }
                }
            } header: {
                Text("Documents")
            } footer: {
                Text("Take a photo or choose a PDF, JPEG, PNG, HEIC or HEIF file.")
            }

            Section(i18n.plan("Landed cost estimate", "到岸成本估算")) {
                RowLine(title: "Total tires", trailing: "\(preview.totalQty)")
                RowLine(title: "Supplier total", trailing: AppFormat.money(preview.supplierTotal))
                RowLine(title: i18n.plan("Supplier amount unbilled", "供应商未开账单金额"), trailing: AppFormat.money(preview.supplierBalance))
                RowLine(title: "Container extras", trailing: AppFormat.money(preview.extrasTotal))
                RowLine(title: "FET total", trailing: AppFormat.money(preview.fetTotal))
                RowLine(title: i18n.plan("Deferred FET", "递延 FET"), trailing: AppFormat.money(preview.deferredFet))
                RowLine(title: "Grand landed", trailing: AppFormat.money(preview.grandLanded))
            }
        }
        .listStyle(.insetGrouped)
    }

    private var supplierPaymentCosts: [ContainerCost] {
        (container?.costs ?? []).filter { $0.status != "VOID" && ContainerDetailLabels.supplierPaymentCategories.contains($0.category) }
    }

    private var containerExtraCosts: [ContainerCost] {
        (container?.costs ?? []).filter { $0.status != "VOID" && !ContainerDetailLabels.supplierPaymentCategories.contains($0.category) }
    }

    private var linesAreValid: Bool {
        lines.allSatisfy { line in
            line.skuId.nilIfBlank != nil
                && (Int(line.qty) ?? 0) > 0
                && (Double(line.unitCost) ?? -1) >= 0
                && (Double(line.fetPerUnit) ?? -1) >= 0
        }
    }

    private func canReverseCostPayment(_ cost: ContainerCost) -> Bool {
        auth.user?.isDemo != true && auth.canActOrRequest("payables.pay")
            && cost.status == "PAID" && container?.status != "CANCELLED"
            && container?.costs.contains(where: { $0.id == cost.id && $0.status == "PAID" }) == true
    }

    @MainActor private func reverseCostPayment(_ cost: ContainerCost, reason: String?) async {
        guard !busy, canReverseCostPayment(cost) else { return }
        let request = AppSessionIdentity(auth)
        busy = true
        defer { busy = false }
        do {
            let result: SettlementResult = try await APIClient.shared.request(
                "/payables/costs", pathSegments: [cost.id, "reverse"], method: "POST",
                body: reason.map { ["reason": $0] } ?? [:], expectedServerURL: request.server
            )
            guard request.isCurrent(auth) else { return }
            await load(preservingDraft: true)
            actionMessage = result.approvalRequest == nil ? "Payment reversed." : "Reversal sent for approval."
        } catch {
            if request.isCurrent(auth) { errorMessage = error.localizedDescription }
        }
    }

    private func costsSection(title: String, costs: [ContainerCost], totalLabel: String, allowsEntry: Bool = false) -> some View {
        Section {
            if costs.isEmpty {
                Text("None recorded yet.")
                    .foregroundStyle(Theme.muted)
            } else {
                ForEach(costs) { cost in
                    ContainerCostRow(cost: cost)
                        .swipeActions(edge: .leading, allowsFullSwipe: false) {
                            if canReverseCostPayment(cost) {
                                Button("Reverse payment", role: .destructive) {
                                    reverseCostReason = ""
                                    reverseCostTarget = cost
                                }.disabled(busy)
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if canEditDraft && cost.isEditableBill && auth.user?.isDemo != true {
                                Button("Delete", role: .destructive) {
                                    deleteCostTarget = cost
                                }.disabled(busy)
                                Button("Edit") {
                                    editingCost = ContainerCostEditorTarget(cost: cost)
                                }
                                .tint(Theme.primary)
                            }
                            // Rescheduling stays available after receipt, when
                            // every costing field is frozen and Edit/Delete are
                            // gone — otherwise the balance payment that receipt
                            // generates could never be dated at all.
                            if canManage && auth.user?.isDemo != true && cost.status == "DUE" && container?.status != "CANCELLED" {
                                Button("Due date") {
                                    dueDateTarget = cost
                                }
                                .tint(Theme.primary)
                            }
                        }
                }
            }

            if allowsEntry && canManage && auth.user?.isDemo != true {
                Button {
                    editingCost = ContainerCostEditorTarget(cost: nil)
                } label: {
                    if container?.status == "CANCELLED" {
                        Label(i18n.plan("Check cost submission", "查询费用提交"), systemImage: "magnifyingglass")
                    } else {
                        Label(i18n.plan("Add or recover cost", "新增或恢复费用"), systemImage: "plus.circle")
                    }
                }
            }
        } header: {
            Text(title)
        } footer: {
            Text("\(totalLabel): \(AppFormat.money(costs.reduce(0) { $0 + (Double($1.amount) ?? 0) }))")
        }
    }

    private func binding(for lineId: String) -> Binding<ContainerDraftLineEditor> {
        Binding(
            get: {
                lines.first { $0.id == lineId } ?? ContainerDraftLineEditor.empty(id: lineId)
            },
            set: { updated in
                if let index = lines.firstIndex(where: { $0.id == lineId }) {
                    lines[index] = updated
                }
            }
        )
    }

    private func addLine() {
        lines.append(ContainerDraftLineEditor.empty(id: UUID().uuidString))
    }

    private func removeLine(_ lineId: String) {
        lines.removeAll { $0.id == lineId }
    }

    private func setLineSku(lineId: String, sku: TireSku) {
        if lines.contains(where: { $0.id != lineId && $0.skuId == sku.id }) {
            actionMessage = "\(sku.sku) is already on this container."
            return
        }
        guard let index = lines.firstIndex(where: { $0.id == lineId }) else { return }
        lines[index].skuId = sku.id
        lines[index].skuLabel = "\(sku.sku) - \(sku.brand) \(sku.model) \(sku.size)"
        if (Double(lines[index].unitCost) ?? 0) <= 0, let price = sku.priceCost {
            lines[index].unitCost = price
        }
    }

    @MainActor
    private func load(preservingDraft: Bool = false) async {
        loading = true
        errorMessage = nil
        do {
            async let containerTask = ContainersAPI().get(id: id)
            async let warehousesTask = WarehousesAPI().list(activeOnly: true)
            let loaded = try await containerTask
            warehouses = (try? await warehousesTask) ?? []
            if preservingDraft {
                refreshRelatedRecords(loaded)
            } else {
                seed(loaded)
            }
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load container."
        }
        loading = false
    }

    @MainActor
    private func openAttachment(_ attachment: ContainerAttachment) async {
        actionMessage = nil
        do {
            let url = try await ContainersAPI().downloadAttachment(id: id, attachment: attachment)
            attachmentPreview = PreviewFile(url: url)
        } catch {
            actionMessage = (error as? LocalizedError)?.errorDescription ?? "Could not open document."
        }
    }

    @MainActor
    private func handleAttachmentImport(_ result: Result<[URL], Error>) async {
        guard canManage else { return }
        uploadingAttachment = true
        actionMessage = nil
        var tempURL: URL?
        defer {
            if let tempURL {
                try? FileManager.default.removeItem(at: tempURL)
            }
            uploadingAttachment = false
        }

        do {
            let source = try result.get().first
            guard let source else { return }
            let copied = try await UploadFilePreparation.copySecurityScopedFile(
                source,
                prefix: "purchase-doc"
            )
            tempURL = copied
            try await uploadContainerAttachment(
                fileURL: copied,
                fileName: source.lastPathComponent,
                mimeType: mimeType(for: source)
            )
        } catch {
            actionMessage = (error as? LocalizedError)?.errorDescription ?? "Could not upload document."
        }
    }

    @MainActor
    private func handleAttachmentPhoto(_ item: PhotosPickerItem) async {
        guard canManage else { return }
        uploadingAttachment = true
        actionMessage = nil
        var tempURL: URL?
        defer {
            if let tempURL {
                try? FileManager.default.removeItem(at: tempURL)
            }
            attachmentPhotoSelection = nil
            uploadingAttachment = false
        }

        do {
            guard let photo = try await item.loadTransferable(type: UploadPhotoFile.self) else {
                throw APIError(status: 0, message: "Could not read the selected photo.")
            }
            tempURL = photo.url

            let contentType = item.supportedContentTypes.first(where: { $0.conforms(to: .image) })
                ?? UTType(filenameExtension: photo.url.pathExtension)
                ?? .jpeg
            let fileExtension = contentType.preferredFilenameExtension ?? "jpg"
            let filename = Self.capturedAttachmentFilename(fileExtension: fileExtension)

            try await uploadContainerAttachment(
                fileURL: photo.url,
                fileName: filename,
                mimeType: contentType.preferredMIMEType ?? "application/octet-stream"
            )
        } catch {
            actionMessage = (error as? LocalizedError)?.errorDescription ?? "Could not upload photo."
        }
    }

    @MainActor
    private func handleAttachmentCameraCapture(
        _ result: Result<PreparedCameraUpload, Error>
    ) async {
        let capture: PreparedCameraUpload
        do {
            capture = try result.get()
        } catch {
            actionMessage = (error as? LocalizedError)?.errorDescription ?? "Could not prepare photo."
            return
        }
        defer {
            try? FileManager.default.removeItem(at: capture.url)
        }

        guard canManage else { return }
        uploadingAttachment = true
        actionMessage = nil
        defer { uploadingAttachment = false }

        do {
            try await uploadContainerAttachment(
                fileURL: capture.url,
                fileName: capture.filename,
                mimeType: capture.mimeType
            )
        } catch {
            actionMessage = (error as? LocalizedError)?.errorDescription ?? "Could not upload photo."
        }
    }

    @MainActor
    private func uploadContainerAttachment(fileURL: URL, fileName: String, mimeType: String) async throws {
        _ = try await ContainersAPI().uploadAttachment(
            id: id,
            fileURL: fileURL,
            fileName: fileName,
            mimeType: mimeType,
            kind: attachmentKind,
            note: attachmentNote.nilIfBlank
        )
        let updated = try await ContainersAPI().get(id: id)
        refreshRelatedRecords(updated)
        attachmentNote = ""
        actionMessage = "Document uploaded."
    }

    @MainActor
    private func deleteAttachment(_ attachment: ContainerAttachment) async {
        deleteAttachmentTarget = nil
        deletingAttachmentId = attachment.id
        actionMessage = nil
        defer { deletingAttachmentId = nil }

        do {
            _ = try await ContainersAPI().deleteAttachment(id: id, attachmentId: attachment.id)
            let updated = try await ContainersAPI().get(id: id)
            refreshRelatedRecords(updated)
            actionMessage = "Document deleted."
        } catch {
            actionMessage = (error as? LocalizedError)?.errorDescription ?? "Could not delete document."
        }
    }

    @MainActor
    private func saveDraft() async {
        guard let body = draftBody() else { return }
        busy = true
        actionMessage = nil
        do {
            let updated = try await ContainersAPI().update(id: id, body: body)
            seed(updated)
            actionMessage = "Saved"
        } catch {
            actionMessage = (error as? LocalizedError)?.errorDescription ?? "Could not save container."
        }
        busy = false
    }

    @MainActor
    private func reviewShipment() async {
        guard canManage, !busy, !loading, let container, container.status == "ORDERED",
              container.hasContractLines, container.updatedAt != nil,
              let order = container.purchaseOrderId ?? container.purchaseOrder?.id, let draft = draftBody() else { return }
        let session = AppSessionIdentity(auth)
        busy = true
        defer { busy = false }
        actionMessage = nil
        do {
            let updated = try await ContainersAPI().update(id: id, body: draft)
            guard canManage, session.isCurrent(auth), !Task.isCancelled else { return }
            seed(updated)
            let ledger: PurchaseContractLedger = try await APIClient.shared.request(
                "/purchase-orders", pathSegments: [order, "quantity-ledger"], cachePolicy: .reloadIgnoringLocalCacheData
            )
            guard canManage, session.isCurrent(auth), !Task.isCancelled else { return }
            guard (updated.purchaseOrderId ?? updated.purchaseOrder?.id) == order,
                  let review = ContainerShipmentReview(container: updated, ledger: ledger) else {
                actionMessage = i18n.t("purchasing.receipt.refreshRequired")
                return
            }
            shippingReview = review
        } catch { if session.isCurrent(auth) { actionMessage = error.localizedDescription } }
    }

    @MainActor
    private func advance(to status: ContainerStatus, review: ContainerShipmentReview? = nil) async {
        guard canManage, !busy, let container else { return }
        if container.hasContractLines && status == "IN_TRANSIT" {
            guard let review, review.containerId == id, review.updatedAt == container.updatedAt else {
                actionMessage = i18n.t("purchasing.receipt.refreshRequired")
                return
            }
        }
        if status == "ARRIVED", (arrivedAt.isEmpty && (!freight.savedArrival.isEmpty || freight.unverifiedArrival != nil)) ||
            (!arrivedAt.isEmpty && !CheckDates.isValid(arrivedAt)) {
            actionMessage = i18n.plan("Enter a valid actual port arrival date.", "请输入有效的实际到港日期。")
            return
        }
        if container.hasContractLines && (container.updatedAt == nil || (review?.version ?? container.purchaseOrder?.version) == nil) {
            actionMessage = i18n.t("purchasing.receipt.refreshRequired")
            return
        }
        busy = true
        actionMessage = nil
        do {
            let updated = try await ContainersAPI().setStatus(
                id: id, status: status, expectedContractVersion: review?.version ?? container.purchaseOrder?.version,
                expectedContainerUpdatedAt: container.updatedAt,
                actualPortArrivalDate: status == "ARRIVED" && arrivedAt != freight.savedArrival ? arrivedAt.nilIfBlank : nil
            )
            seed(updated)
            actionMessage = "Moved to \(ContainerDetailLabels.status(status))"
        } catch {
            actionMessage = (error as? LocalizedError)?.errorDescription ?? "Could not update status."
        }
        busy = false
    }

    @MainActor
    private func receiveContainer() async {
        guard canReceive, !busy, container?.status == "ARRIVED" else { return }
        if container?.hasContractLines == true {
            showingContractReceipt = true
            return
        }
        let session = AppSessionIdentity(auth)
        guard let user = session.userId else { return }
        busy = true
        actionMessage = nil
        defer { busy = false }
        do {
            let file = try ContainerReceiptJournal(server: session.server, user: user, container: id)
            if try file.read() != nil {
                showingContainerReceipt = true
                return
            }
            if canEditDraft {
                guard let draft = draftBody(), !lines.isEmpty else { return }
                let updated = try await ContainersAPI().update(id: id, body: draft)
                guard session.isCurrent(auth), canReceive, !Task.isCancelled else { return }
                seed(updated)
            }
            guard container?.status == "ARRIVED", container?.updatedAt?.nilIfBlank != nil,
                  container?.hasContractLines == false else {
                actionMessage = i18n.t("purchasing.receipt.refreshRequired")
                return
            }
            showingContainerReceipt = true
        } catch {
            if session.isCurrent(auth) { actionMessage = error.localizedDescription }
        }
    }

    @MainActor private func checkPendingReceipt() {
        pendingReceipt = false
        pendingBatch = false
        let session = AppSessionIdentity(auth)
        guard canReceive, let user = session.userId else { return }
        do {
            let file = try ContainerReceiptJournal(server: session.server, user: user, container: id)
            pendingReceipt = try file.read() != nil
            let batches = try ContractBatchJournal(server: session.server, user: user, container: id)
            pendingBatch = try batches.read() != nil
        } catch { actionMessage = error.localizedDescription }
    }

    @MainActor
    private func deleteCost(_ cost: ContainerCost) async {
        guard !busy, canEditDraft, auth.user?.isDemo != true, cost.isEditableBill,
              container?.costs.contains(cost) == true else { return }
        let session = AppSessionIdentity(auth)
        busy = true
        defer { busy = false }
        actionMessage = nil
        do {
            let result = try await ContainersAPI().deleteCost(id: id, costId: cost.id, expectedCostVersion: cost.cleanupVersion)
            guard session.isCurrent(auth) else { return }
            await load(preservingDraft: true)
            guard session.isCurrent(auth), result.ok else { return }
            actionMessage = result.outcome?.contains("VOID") == true
                ? i18n.plan("Bill voided.", "账单已作废。")
                : i18n.plan("Bill deleted.", "账单已删除。")
        } catch {
            guard session.isCurrent(auth) else { return }
            actionMessage = (error as? LocalizedError)?.errorDescription ?? "Could not delete cost."
        }
    }

    private func draftBody() -> ContainerPatchInput? {
        guard locationIsActive else {
            actionMessage = "Choose an active destination warehouse before saving."
            return nil
        }
        guard linesAreValid else {
            actionMessage = "Fix the container lines before saving."
            return nil
        }

        guard freight.valid, [etaAt, arrivedAt].allSatisfy({ $0.isEmpty || CheckDates.isValid($0) }) else {
            actionMessage = i18n.t("shipment.invalidDay")
            return nil
        }
        let inputLines = lines.compactMap { line -> ContainerDraftLineInput? in
            guard
                let skuId = line.skuId.nilIfBlank,
                let qty = Int(line.qty),
                let unitCost = Double(line.unitCost),
                let fet = Double(line.fetPerUnit)
            else {
                return nil
            }
            return ContainerDraftLineInput(skuId: skuId, qty: qty, unitCost: unitCost, fetPerUnit: fet)
        }

        return ContainerPatchInput(
            reference: reference.nilIfBlank,
            bolNumber: bolNumber.nilIfBlank,
            isDDP: isDDP,
            costSpread: costSpread,
            location: location.nilIfBlank,
            etaAt: etaAt.nilIfBlank,
            arrivedAt: arrivedAt.nilIfBlank,
            balanceDueAt: balanceDueAt.nilIfBlank,
            notes: notes.nilIfBlank,
            lines: inputLines,
            expectedContainerUpdatedAt: container?.updatedAt,
            schedule: freight
        )
    }

    private func actionMessageIsError(_ message: String) -> Bool {
        message == i18n.t("purchasing.receipt.refreshRequired")
            || message.hasPrefix("Could not")
            || message.hasPrefix("Choose")
            || message.hasPrefix("Fix")
            || message.contains("already")
    }

    private func mimeType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "pdf": return "application/pdf"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "heic": return "image/heic"
        case "heif": return "image/heif"
        default: return "application/octet-stream"
        }
    }

    private static func capturedAttachmentFilename(fileExtension: String) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm"
        return "Purchase document \(formatter.string(from: Date())).\(fileExtension)"
    }

    @MainActor
    private func refreshRelatedRecords(_ value: Container) {
        // Document and cost changes do not submit the editable purchase fields.
        // Keep those local values, including edits made while the request ran.
        if canEditDraft && ContainerDetailLabels.isEditable(value.status) {
            container = value
        } else {
            seed(value)
        }
    }

    @MainActor
    private func seed(_ value: Container) {
        checkPendingReceipt()
        container = value
        freight = ContainerSchedule(container: value)
        reference = value.reference ?? ""
        bolNumber = value.bolNumber ?? ""
        isDDP = value.isDDP
        costSpread = value.costSpread
        location = value.location
        etaAt = freight.savedETA
        arrivedAt = freight.savedArrival
        balanceDueAt = ContainerDetailLabels.dateField(value.balanceDueAt)
        notes = value.notes ?? ""
        lines = value.lines.map(ContainerDraftLineEditor.init)
    }
}

private enum ContainerDetailLabels {
    static let supplierPaymentCategories = PurchasePaymentStatus.supplierCategories
    static let statusFlow: [ContainerStatus] = ["DRAFT", "ORDERED", "IN_TRANSIT", "ARRIVED", "RECEIVED"]
    static let spreadOptions: [(CostSpreadMethod, String)] = [
        ("VALUE", "By value"),
        ("QUANTITY", "By quantity"),
        ("NONE", "No allocation")
    ]
    static let costCategories: [(ContainerCostCategory, String)] = [
        ("DOWN_PAYMENT", "Down payment"),
        ("BALANCE_PAYMENT", "Balance payment"),
        ("SUPPLIER_OTHER", "Supplier - other"),
        ("FREIGHT", "Sea freight"),
        ("DUTY", "Customs duty"),
        ("TRUCKING", "Trucking"),
        ("LABOR", "Unloading labor"),
        ("OTHER", "Other")
    ]
    static let attachmentKinds: [(ContainerAttachmentKind, String)] = [
        ("BOL", "BOL"),
        ("PACKING_LIST", "Packing list"),
        ("INVOICE", "Invoice"),
        ("RECEIPT", "Receipt"),
        ("PHOTO", "Photo"),
        ("OTHER", "Other")
    ]

    static func status(_ value: ContainerStatus) -> String {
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

    static func costCategory(_ value: ContainerCostCategory) -> String {
        costCategories.first { $0.0 == value }?.1 ?? value.replacingOccurrences(of: "_", with: " ").capitalized
    }

    static func attachmentKind(_ value: ContainerAttachmentKind) -> String {
        attachmentKinds.first { $0.0 == value }?.1
            ?? value.replacingOccurrences(of: "_", with: " ").capitalized
    }

    static func attachmentSubtitle(_ attachment: ContainerAttachment) -> String {
        var parts = [
            attachmentKind(attachment.kind),
            ByteCountFormatter.string(fromByteCount: Int64(attachment.sizeBytes), countStyle: .file),
            AppFormat.dateTime(attachment.createdAt)
        ]
        if let note = attachment.note?.nilIfBlank {
            parts.append(note)
        }
        return parts.joined(separator: " · ")
    }

    static func isEditable(_ status: ContainerStatus) -> Bool {
        status != "RECEIVED" && status != "CANCELLED"
    }

    static func nextStatus(after status: ContainerStatus) -> ContainerStatus? {
        guard let index = statusFlow.firstIndex(of: status), index + 1 < statusFlow.count else { return nil }
        return statusFlow[index + 1]
    }

    static func dateField(_ value: String?) -> String {
        guard let value, value.count >= 10 else { return "" }
        return String(value.prefix(10))
    }
}

private struct StatusTimelineView: View {
    let status: ContainerStatus

    var body: some View {
        if status == "CANCELLED" {
            Text("Cancelled")
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundStyle(Theme.danger)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Theme.Space.xs) {
                    ForEach(ContainerDetailLabels.statusFlow, id: \.self) { step in
                        let active = step == status
                        let completed = isCompleted(step)
                        Text(ContainerDetailLabels.status(step))
                            .font(.caption)
                            .fontWeight(.semibold)
                            .padding(.horizontal, Theme.Space.sm)
                            .padding(.vertical, 6)
                            .foregroundStyle(active ? Theme.primaryText : completed ? Theme.success : Theme.muted)
                            .background(active ? Theme.primary : completed ? Theme.success.opacity(0.12) : Theme.border.opacity(0.45))
                            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
                    }
                }
                .padding(.vertical, 2)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func isCompleted(_ step: ContainerStatus) -> Bool {
        guard
            let currentIndex = ContainerDetailLabels.statusFlow.firstIndex(of: status),
            let stepIndex = ContainerDetailLabels.statusFlow.firstIndex(of: step)
        else {
            return false
        }
        return stepIndex < currentIndex
    }
}

struct ContainerDraftLineEditor: Identifiable, Equatable {
    let id: String
    var skuId: String
    var skuLabel: String
    var qty: String
    var unitCost: String
    var fetPerUnit: String

    init(line: ContainerLine) {
        id = line.id
        skuId = line.skuId
        skuLabel = "\(line.sku.sku) - \(line.sku.brand) \(line.sku.model) \(line.sku.size)"
        qty = String(line.qty)
        unitCost = line.unitCost
        fetPerUnit = line.fetPerUnit
    }

    static func empty(id: String) -> ContainerDraftLineEditor {
        ContainerDraftLineEditor(id: id, skuId: "", skuLabel: "", qty: "1", unitCost: "0", fetPerUnit: "0")
    }

    private init(id: String, skuId: String, skuLabel: String, qty: String, unitCost: String, fetPerUnit: String) {
        self.id = id
        self.skuId = skuId
        self.skuLabel = skuLabel
        self.qty = qty
        self.unitCost = unitCost
        self.fetPerUnit = fetPerUnit
    }
}

struct ContainerPreviewLine: Identifiable {
    let id: String
    let allocPerUnit: Double
    let landedUnitCost: Double
    let landedTotal: Double
}

struct ContainerLocalPreview {
    let totalQty: Int
    let supplierTotal: Double
    let extrasTotal: Double
    let fetTotal: Double
    let deferredFet: Double
    let grandLanded: Double
    let supplierPaid: Double
    let supplierBalance: Double
    let lines: [ContainerPreviewLine]

    private struct Row {
        let id: String
        let qty: Int
        let rate: Double
        let price: ContainerFETPrice
        let weight: Double
        let booked: ContainerLine.BookedReceipt?
        var frozen: Bool { booked?.qty == qty }
        var supplierUnits: Double { (price.supplier * 10_000).rounded() * Double(qty) }
        var deferred: Double { ((price.deferred * 10_000).rounded() * Double(qty) / 100).rounded() / 100 }

        init(draft: ContainerDraftLineEditor, saved: ContainerLine?) {
            id = draft.id
            qty = max(0, Int(draft.qty) ?? 0)
            rate = Double(draft.fetPerUnit) ?? 0
            price = ContainerFETPrice(quoted: Double(draft.unitCost) ?? 0, rate: rate,
                                      basis: saved?.fetQuoteBasis, responsibility: saved?.fetResponsibility)
            let unitWeight = saved?.feeWeightUnitCost.flatMap(Double.init) ?? price.gross
            weight = Double(qty) * unitWeight
            booked = saved?.bookedReceipt
        }
    }

    /// Preserve posted cents. Apply only the outstanding rounding difference
    /// to lines that can still be received without crossing a booked floor.
    private static func reconcile(_ target: Double, values: [Double], floors: [Double], rows: [Row]) -> [Double] {
        var cents = values.map { ($0 * 100).rounded() }
        var remainder = (target * 100).rounded() - cents.reduce(0, +)
        for i in rows.indices.reversed() where !rows[i].frozen && remainder != 0 {
            let correction = max(remainder, min(0, (floors[i] * 100).rounded() - cents[i]))
            cents[i] += correction
            remainder -= correction
        }
        return cents.map { $0 / 100 }
    }

    static func compute(
        isDDP: Bool,
        costSpread: CostSpreadMethod,
        costs: [ContainerCost],
        lines draftLines: [ContainerDraftLineEditor],
        savedLines: [ContainerLine] = []
    ) -> ContainerLocalPreview {
        let saved = Dictionary(savedLines.map { ($0.skuId, $0) }, uniquingKeysWith: { first, _ in first })
        let rows = draftLines.map { Row(draft: $0, saved: saved[$0.skuId]) }
        let quantity = rows.reduce(0) { sum, row in
            let addition = sum.addingReportingOverflow(row.qty)
            return addition.overflow ? Int.max : addition.partialValue
        }
        let value = rows.reduce(0.0) { $0 + $1.weight }
        let order = rows.indices.sorted { rows[$0].id < rows[$1].id }
        var shares = [Double](repeating: 0, count: rows.count)
        var supplierBills = 0.0, extras = 0.0, legacy = 0.0
        for cost in costs where cost.status != "VOID" {
            let amount = Double(cost.amount) ?? 0
            if ContainerDetailLabels.supplierPaymentCategories.contains(cost.category) {
                supplierBills += amount
                continue
            }
            guard cost.costTreatment != "EXPENSE" else { continue }
            extras += amount
            guard cost.costTreatment == "CAPITALIZE", !rows.isEmpty else { legacy += amount; continue }
            let byValue = cost.allocationMethod != "QUANTITY" && value > 0
            let total = byValue ? value : Double(quantity)
            var cumulative = 0.0, assigned = 0.0
            for index in order {
                cumulative += byValue ? rows[index].weight : Double(rows[index].qty)
                let next = total > 0 ? round(amount * cumulative / total, places: 2) : assigned
                let target = index == order.last ? amount : next
                shares[index] += round(target - assigned, places: 2)
                assigned = target
            }
        }

        let supplierTotal = (rows.reduce(0.0) { $0 + $1.supplierUnits } / 100).rounded() / 100
        let supplier = reconcile(supplierTotal, values: rows.map { row in
            if row.frozen, let booked = row.booked { return booked.supplierGoods }
            return (row.supplierUnits / 100).rounded() / 100
        }, floors: rows.map { $0.booked?.supplierGoods ?? 0 }, rows: rows)
        let deferred = round(rows.reduce(0.0) { $0 + $1.deferred }, places: 2)
        let byQuantity = (!isDDP && costSpread == "QUANTITY") || value <= 0
        for i in rows.indices {
            let weight = byQuantity ? Double(rows[i].qty) : rows[i].weight
            let total = byQuantity ? Double(quantity) : value
            if total > 0 { shares[i] += legacy * weight / total }
        }
        let landedTarget = round(supplierTotal + extras + deferred, places: 2)
        let landed = reconcile(landedTarget, values: rows.indices.map { i in
            if rows[i].frozen, let booked = rows[i].booked { return booked.landed }
            return supplier[i] + round(shares[i], places: 2) + rows[i].deferred
        }, floors: rows.indices.map { i in
            let booked = rows[i].booked
            return max(supplier[i], (booked?.landed ?? 0) - (booked?.deferred ?? 0)) + rows[i].deferred
        }, rows: rows)
        let preview = rows.indices.map { index in
            let row = rows[index]
            let perUnit = row.qty > 0 ? shares[index] / Double(row.qty) : 0
            return ContainerPreviewLine(id: row.id, allocPerUnit: round(perUnit, places: 4),
                                        landedUnitCost: round(row.price.gross + perUnit, places: 4),
                                        landedTotal: landed[index])
        }
        let fet = rows.reduce(0.0) { $0 + Double($1.qty) * $1.rate }
        return ContainerLocalPreview(
            totalQty: quantity, supplierTotal: supplierTotal, extrasTotal: round(extras, places: 2),
            fetTotal: round(fet, places: 2), deferredFet: deferred, grandLanded: rows.isEmpty ? 0 : landedTarget,
            supplierPaid: round(supplierBills, places: 2), supplierBalance: round(supplierTotal - supplierBills, places: 2),
            lines: preview
        )
    }

    private static func round(_ value: Double, places: Int) -> Double {
        let factor = pow(10, Double(places))
        return (value * factor).rounded() / factor
    }
}

private struct ContainerCostRow: View {
    let cost: ContainerCost

    private var statusLabel: String {
        switch cost.status {
        case "PAID": return "Paid"
        case "VOID": return "Retired"
        default: return "Due"
        }
    }

    private var billDetails: String {
        var fields = ["Bill \(AppFormat.calendarDate(cost.occurredAt ?? cost.createdAt))"]
        if let vendor = cost.vendor?.nilIfBlank { fields.append(vendor) }
        if let dueAt = cost.dueAt {
            fields.append("Due \(AppFormat.shortDate(dueAt))")
        } else if cost.status == "DUE" {
            fields.append("No due date")
        }
        return fields.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            AdaptiveStack(alignment: .firstTextBaseline) {
                Text(ContainerDetailLabels.costCategory(cost.category))
                    .font(.body)
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(AppFormat.money(cost.amount))
                    .font(.subheadline)
                    .fontWeight(.semibold)
            }

            AdaptiveStack(alignment: .firstTextBaseline) {
                // VOID is what an un-receive leaves a generated balance bill in:
                // history, not an open payable. Folded into the "Due" default it
                // announced a retired bill as money owed, for its full amount.
                Text(statusLabel)
                    .foregroundStyle(cost.status == "PAID" ? Theme.success : Theme.muted)
                Text(billDetails)
            }
            .font(.caption)
            .foregroundStyle(Theme.muted)

            if let detail = [cost.reference, cost.description].compactMap({ $0?.nilIfBlank }).joined(separator: " - ").nilIfBlank {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
            }
        }
        .padding(.vertical, Theme.Space.xs)
    }
}

private struct ContainerLineEditRow: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @Binding var line: ContainerDraftLineEditor

    let editable: Bool
    let previewLine: ContainerPreviewLine?
    let onPickSku: () -> Void
    let onRemove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            AdaptiveStack(alignment: .top) {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text(line.skuLabel.nilIfBlank ?? "No SKU selected")
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundStyle(line.skuId.isEmpty ? Theme.danger : Theme.text)

                    if editable {
                        Button(line.skuId.isEmpty ? "Pick SKU" : "Change SKU") {
                            onPickSku()
                        }
                        .font(.caption)
                        .buttonStyle(.borderless)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if editable {
                    Button(role: .destructive) {
                        onRemove()
                    } label: {
                        Image(systemName: "trash")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(line.skuLabel.nilIfBlank ?? "item")")
                }
            }

            AdaptiveStack(spacing: Theme.Space.sm, stacked: textSize >= .xLarge) {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text("Qty").font(.caption).foregroundStyle(Theme.muted)
                    TextField("Qty", text: $line.qty)
                        .keyboardType(.numberPad)
                        .disabled(!editable)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text("Unit").font(.caption).foregroundStyle(Theme.muted)
                    TextField("Cost", text: $line.unitCost)
                        .keyboardType(.decimalPad)
                        .disabled(!editable)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text("FET").font(.caption).foregroundStyle(Theme.muted)
                    TextField("FET", text: $line.fetPerUnit)
                        .keyboardType(.decimalPad)
                        .disabled(!editable)
                        .textFieldStyle(.roundedBorder)
                }
            }

            if let previewLine {
                AdaptiveStack(stacked: textSize >= .xLarge) {
                    Text("Alloc \(AppFormat.money(previewLine.allocPerUnit))")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("Landed \(AppFormat.money(previewLine.landedUnitCost))")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(AppFormat.money(previewLine.landedTotal))
                        .fontWeight(.semibold)
                }
                .font(.caption)
                .foregroundStyle(Theme.muted)
            }
        }
        .padding(.vertical, Theme.Space.xs)
    }
}

/// Reschedules one bill and nothing else.
///
/// Deliberately narrow: the full cost editor sends the locked costing fields
/// along with the date and is refused on a received container, which is exactly
/// how the balance payment generated at receive ended up permanently undated.
private struct ContainerCostDueDateSheet: View {
    @Environment(\.dismiss) private var dismiss

    let containerId: String
    let cost: ContainerCost
    let onSaved: () -> Void

    @State private var dueAt: String
    @State private var saving = false
    @State private var errorMessage: String?

    init(containerId: String, cost: ContainerCost, onSaved: @escaping () -> Void) {
        self.containerId = containerId
        self.cost = cost
        self.onSaved = onSaved
        _dueAt = State(initialValue: ContainerDetailLabels.dateField(cost.dueAt))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("\(ContainerDetailLabels.costCategory(cost.category)) · \(AppFormat.money(cost.amount))")
                        .font(.subheadline)
                        .foregroundStyle(Theme.muted)
                    AppTextField(label: "Due date (YYYY-MM-DD)", text: $dueAt, keyboardType: .numbersAndPunctuation)
                } footer: {
                    Text("Leave blank to clear the due date. Rescheduling a bill touches no journal.")
                }

                if let errorMessage {
                    Text(errorMessage).font(.subheadline).foregroundStyle(Theme.danger)
                }
            }
            .navigationTitle("Set due date")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Saving..." : "Save") { Task { await save() } }
                        .disabled(saving)
                }
            }
        }
    }

    @MainActor
    private func save() async {
        saving = true
        do {
            _ = try await ContainersAPI().setCostDueDate(
                id: containerId,
                costId: cost.id,
                dueAt: dueAt.nilIfBlank
            )
            onSaved()
            dismiss()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription
                ?? "Could not update the due date."
        }
        saving = false
    }
}

private struct ContainerCostEditorTarget: Identifiable {
    let cost: ContainerCost?
    let id: String

    init(cost: ContainerCost?) {
        self.cost = cost
        id = cost?.id ?? UUID().uuidString
    }
}

private struct ContainerCostEditorView: View {
    @Environment(\.dismiss) private var dismiss

    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    let status: String
    let session: AppSessionIdentity
    let containerId: String
    let cost: ContainerCost?
    let onSaved: () -> Void

    @State private var category: ContainerCostCategory
    @State private var amount: String
    @State private var occurredAt: String
    @State private var dueAt: String
    @State private var vendor: String
    @State private var reference: String
    @State private var description: String
    @State private var saving = false
    @State private var errorMessage: String?

    @State private var receipts: [ContainerAttachment]
    @State private var attachmentId = ""
    @State private var awaitingReceipts: [String] = []
    @State private var journal: ContainerCostJournal?
    @State private var pending: ContainerCostSaveInput?
    @State private var vendors: [Vendor] = []
    @State private var vendorId = ""
    @State private var treatment = "CAPITALIZE"
    @State private var allocation = "VALUE"
    @State private var reason = ""
    @State private var approveSplit = false
    @State private var duplicate: ContainerCostSaveInput?
    @State private var duplicateConfirmed = false

    init(containerId: String, cost: ContainerCost?, status: String, session: AppSessionIdentity, container: Container?, onSaved: @escaping () -> Void) {
        self.status = status
        self.session = session
        _receipts = State(initialValue: container.map(Self.availableReceipts) ?? [])
        self.containerId = containerId
        self.cost = cost
        self.onSaved = onSaved
        _category = State(initialValue: cost?.category ?? "FREIGHT")
        _amount = State(initialValue: cost?.amount ?? "")
        _occurredAt = State(initialValue: ContainerDetailLabels.dateField(cost?.occurredAt).nilIfBlank ?? ShopClock.dayString(from: Date()))
        _dueAt = State(initialValue: ContainerDetailLabels.dateField(cost?.dueAt))
        _vendor = State(initialValue: cost?.vendor ?? "")
        _reference = State(initialValue: cost?.reference ?? "")
        _description = State(initialValue: cost?.description ?? "")
    }

    private static func availableReceipts(_ container: Container) -> [ContainerAttachment] {
        let linked = Set(container.costs.compactMap(\.attachmentId))
        return (container.attachments ?? []).filter { $0.containerId == container.id && !linked.contains($0.id) }
    }

    private var additional: Bool {
        cost == nil && !ContainerDetailLabels.supplierPaymentCategories.contains(category)
    }

    private var draft: ContainerCostSaveInput? {
        guard let value = Double(amount), value.isFinite, value > 0 else { return nil }
        var request = ContainerCostSaveInput(category: category, amount: value, description: description.nilIfBlank,
            vendor: vendor.nilIfBlank, vendorId: cost?.vendorId, occurredAt: occurredAt.nilIfBlank,
            dueAt: dueAt.nilIfBlank, reference: reference.nilIfBlank, encodeNulls: cost != nil)
        if cost == nil { request.attachmentId = attachmentId.nilIfBlank }
        if additional {
            guard let selected = vendors.first(where: { $0.id == vendorId }), let explanation = reason.nilIfBlank,
                  explanation.count <= 4000, request.occurredAt != nil else { return nil }
            request.vendorId = selected.id
            request.vendor = selected.name
            request.reason = explanation
            request.costBearer = "BUSINESS"
            request.costTreatment = treatment
            request.allocationMethod = allocation
            if treatment == "CAPITALIZE" && approveSplit && auth.has("fet.confirm") { request.approveSourceCostSplit = true }
        }
        return request
    }

    private var canSubmit: Bool {
        guard !saving, awaitingReceipts.isEmpty, status != "CANCELLED", session.isCurrent(auth), auth.has("purchasing.manage"),
              auth.user?.isDemo != true, cost != nil || journal != nil else { return false }
        if let pending { return pending.approveSourceCostSplit != true || auth.has("fet.confirm") }
        guard let draft else { return false }
        return draft != duplicate || duplicateConfirmed
    }

    var body: some View {
        NavigationStack {
            Form {
                if let pending {
                    Section(i18n.plan("Submission unconfirmed", "费用提交待确认")) {
                        Text(pending.requestId ?? "").font(.footnote).textSelection(.enabled)
                        Text(i18n.plan("Check the original first. Retry sends the same bill and request ID.",
                                       "请先查询原提交。重试会发送相同的账单和请求编号。"))
                        Button(i18n.plan("Check original", "查询原提交")) { Task { await lookup() } }
                    }
                } else if status == "CANCELLED" && journal != nil {
                    Text(i18n.plan("No unresolved cost on this device.", "本机暂无待确认费用。"))
                }
                if status != "CANCELLED" || pending != nil {
                    Section("Cost") {
                        Picker("Category", selection: $category) {
                            ForEach(ContainerDetailLabels.costCategories, id: \.0) { option in
                                if status != "RECEIVED" || !ContainerDetailLabels.supplierPaymentCategories.contains(option.0) {
                                    Text(option.1).tag(option.0)
                                }
                            }
                        }
                        AppTextField(label: "Amount", text: $amount, placeholder: "0.00", keyboardType: .decimalPad)
                        AppTextField(label: "Bill date", text: $occurredAt, placeholder: "YYYY-MM-DD", keyboardType: .numbersAndPunctuation)
                        AppTextField(label: "Due date", text: $dueAt, placeholder: "YYYY-MM-DD", keyboardType: .numbersAndPunctuation)
                        if let pending {
                            LabeledContent("Vendor", value: pending.vendor ?? pending.vendorId ?? "—")
                        } else if additional {
                            Picker(i18n.plan("Service provider", "服务商"), selection: $vendorId) {
                                Text(i18n.plan("Select provider", "请选择服务商")).tag("")
                                ForEach(vendors) { Text($0.name).tag($0.id) }
                            }
                        } else if cost?.vendorId != nil {
                            LabeledContent("Vendor", value: vendor.nilIfBlank ?? "—")
                        } else {
                            AppTextField(label: "Vendor", text: $vendor, placeholder: "Vendor or payee")
                        }
                        AppTextField(label: "Reference", text: $reference)
                        TextField("Description", text: $description, axis: .vertical)
                            .lineLimit(2...4)
                    }

                    .disabled(pending != nil)
                    if cost == nil { receiptSection }
                    if additional {
                        Section(i18n.plan("Payable by the business", "公司承担的应付费用")) {
                            Picker(i18n.plan("Treatment", "核算方式"), selection: $treatment) {
                                Text(i18n.plan("Capitalize", "资本化")).tag("CAPITALIZE")
                                Text(i18n.plan("Expense", "费用化")).tag("EXPENSE")
                            }
                            if treatment == "CAPITALIZE" {
                                Picker(i18n.plan("Allocate by", "分摊方式"), selection: $allocation) {
                                    Text(i18n.plan("Value", "按金额")).tag("VALUE")
                                    Text(i18n.plan("Quantity", "按数量")).tag("QUANTITY")
                                }
                                if auth.has("fet.confirm") || approveSplit {
                                    Toggle(i18n.plan("Approve source cost split", "批准来源成本拆分"), isOn: $approveSplit)
                                }
                            }
                            TextField(i18n.plan("Reason for cost and treatment", "费用及核算原因"), text: $reason, axis: .vertical)
                        }.disabled(pending != nil)
                        if let duplicate, duplicate == draft {
                            Toggle(i18n.plan("I confirm this is a separate bill", "确认这是另一张账单"), isOn: $duplicateConfirmed)
                        }
                    }
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundStyle(Theme.danger)
                    }
                }
            }
            .disabled(saving)
            .task { await prepare() }
            .interactiveDismissDisabled(saving)
            .navigationTitle(cost == nil ? "Add Cost" : "Edit Cost")
            .navigationBarTitleDisplayMode(.inline)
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
                            Text(pending == nil ? i18n.plan("Save", "保存") : i18n.plan("Retry", "重试"))
                        }
                    }
                    .disabled(!canSubmit)
                }
            }
        }
    }

    private var receiptSection: some View {
        Section(i18n.plan("Receipt", "收据")) {
            if let pending {
                Text(receipts.first(where: { $0.id == pending.attachmentId })?.filename ?? pending.attachmentId ?? "—")
            } else if !awaitingReceipts.isEmpty {
                Button(i18n.plan("Reload uploaded receipts", "重新加载已上传收据")) { Task { await refreshReceipts() } }
            } else {
                Picker(i18n.plan("Link document", "关联单据"), selection: $attachmentId) {
                    Text(i18n.plan("None", "无")).tag("")
                    ForEach(receipts) { Text($0.filename).tag($0.id) }
                }
                RemoteUploadButton(target: .container, recordID: containerId, metadata: ["kind": "OTHER"], onAttached: { ids in
                    guard !ids.isEmpty, session.isCurrent(auth), pending == nil else { return }
                    awaitingReceipts = ids
                    Task { await refreshReceipts() }
                })
            }
        }
    }

    @MainActor private func refreshReceipts() async {
        guard !saving, session.isCurrent(auth), let first = awaitingReceipts.first else { return }
        saving = true
        defer { saving = false }
        do {
            let updated = try await ContainersAPI().get(id: containerId)
            guard session.isCurrent(auth) else { return }
            let available = Self.availableReceipts(updated)
            guard updated.id == containerId, awaitingReceipts.allSatisfy({ id in available.contains { $0.id == id } }) else {
                errorMessage = i18n.plan("Some uploaded receipts are unavailable. Reload before saving.",
                                         "部分收据尚不可用，请重新加载后再保存。")
                return
            }
            receipts = available
            if attachmentId.isEmpty { attachmentId = first }
            awaitingReceipts = []
            errorMessage = nil
        } catch { errorMessage = error.localizedDescription }
    }

    @MainActor private func prepare() async {
        guard cost == nil, session.isCurrent(auth), let user = session.userId, auth.has("purchasing.manage") else { return }
        do {
            let store = try ContainerCostJournal(server: session.server, user: user, container: containerId)
            pending = try store.read()
            journal = store
            if let pending {
                category = pending.category
                amount = String(pending.amount)
                occurredAt = pending.occurredAt ?? ""
                dueAt = pending.dueAt ?? ""
                description = pending.description ?? ""
                attachmentId = pending.attachmentId ?? ""
                vendorId = pending.vendorId ?? ""
                reference = pending.reference ?? ""
                treatment = pending.costTreatment ?? "CAPITALIZE"
                allocation = pending.allocationMethod ?? "VALUE"
                reason = pending.reason ?? ""
                approveSplit = pending.approveSourceCostSplit == true
            } else if status != "CANCELLED" {
                try await loadVendors()
            }
        } catch { errorMessage = error.localizedDescription }
    }

    @MainActor private func loadVendors() async throws {
        var page = 1
        var rows = [Vendor]()
        while session.isCurrent(auth) {
            let result = try await VendorsAPI().list(active: true, page: page, pageSize: 200)
            guard session.isCurrent(auth), result.page == page else { return }
            rows += result.items
            if result.items.isEmpty || rows.count >= result.total { break }
            page += 1
        }
        vendors = rows.filter { $0.active }
    }

    @MainActor private func lookup() async {
        guard !saving, let pending, let key = pending.requestId, let journal, session.isCurrent(auth),
              auth.has("purchasing.manage") else { return }
        saving = true
        defer { saving = false }
        do {
            let result = try await ContainersAPI().costSubmission(id: containerId, requestId: key)
            guard session.isCurrent(auth) else { return }
            guard result.confirmed else {
                errorMessage = i18n.plan("No confirmation yet. The original bill remains saved on this device.",
                                         "尚未确认，原始账单仍保留在本机。")
                return
            }
            try journal.resolve(pending)
            onSaved()
            dismiss()
        } catch { errorMessage = error.localizedDescription }
    }

    @MainActor private func save() async {
        guard canSubmit, var body = pending ?? draft else { return }
        let replaying = pending != nil
        saving = true
        defer { saving = false }
        errorMessage = nil
        do {
            if let cost {
                _ = try await ContainersAPI().updateCost(id: containerId, costId: cost.id, body: body)
            } else if let journal {
                if additional {
                    if !replaying {
                        if body == duplicate && duplicateConfirmed { body.duplicateConfirmed = true }
                        body.requestId = UUID().uuidString
                    }
                    try journal.stage(body, replaying: replaying)
                    pending = body
                }
                do {
                    let saved = try await ContainersAPI().addCost(id: containerId, body: body, server: session.server)
                    guard saved.containerId == containerId, !saved.id.isEmpty else { throw URLError(.badServerResponse) }
                } catch {
                    if additional && !PendingReceiptCorrection.keepAfterFailure(error, replaying: replaying) {
                        try journal.resolve(body)
                        pending = nil
                        if replaying { try await loadVendors() }
                        if (error as? APIError)?.code == "CONTAINER_COST_POSSIBLE_DUPLICATE" {
                            duplicate = draft
                            duplicateConfirmed = false
                        }
                    }
                    throw error
                }
                if additional { try journal.resolve(body) }
            } else { return }
            guard session.isCurrent(auth) else { return }
            onSaved()
            dismiss()
        } catch { errorMessage = error.localizedDescription }
    }
}

struct SkuSearchSheet: View {
    @Environment(\.dismiss) private var dismiss

    let onPick: (TireSku) -> Void

    @State private var q = ""
    @State private var results: [TireSku] = []
    @State private var loading = false
    @State private var errorMessage: String?
    @State private var searchTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                BrowsingSearchField(prompt: "Search SKU, code, brand, model, size, attribute...", query: $q) {
                    scheduleSearch(immediate: true)
                }
                .onChange(of: q) { _, _ in scheduleSearch() }
                .padding(Theme.Space.lg)

                if loading {
                    LoadingView(label: "Searching...")
                } else if let errorMessage {
                    RetryView(message: errorMessage) { scheduleSearch(immediate: true) }
                } else if results.isEmpty {
                    EmptyStateView(text: q.nilIfBlank == nil ? "Search for a SKU." : "No SKUs found.")
                } else {
                    List(results) { sku in
                        Button {
                            onPick(sku)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                                Text("\(sku.sku) - \(sku.brand) \(sku.model)")
                                    .fontWeight(.semibold)
                                    .foregroundStyle(Theme.text)
                                Text("\(sku.size) - \(sku.category)/\(sku.position.replacingOccurrences(of: "_", with: "-"))")
                                    .font(.caption)
                                    .foregroundStyle(Theme.muted)
                            }
                        }
                    }
                    .listStyle(.plain)
                    .scrollDismissesKeyboard(.interactively)
                }
            }
            .navigationTitle("Pick SKU")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
            }
            .onDisappear {
                searchTask?.cancel()
            }
        }
    }

    @MainActor
    private func scheduleSearch(immediate: Bool = false) {
        searchTask?.cancel()
        errorMessage = nil
        results = []
        guard let query = q.nilIfBlank else {
            loading = false
            return
        }

        loading = true
        searchTask = Task {
            do {
                if !immediate { try await Task.sleep(for: .milliseconds(250)) }
                let page = try await InventoryAPI().listSkus(q: query, pageSize: 30)
                guard !Task.isCancelled else { return }
                results = page.items
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not search SKUs."
            }
            loading = false
        }
    }
}

struct NewCustomerNativeView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var company = ""
    @State private var phone = ""
    @State private var email = ""
    @State private var address = ""
    @State private var address2 = ""
    @State private var state = "GA"
    @State private var county = ""
    @State private var city = ""
    @State private var postalCode = ""
    @State private var notes = ""
    @State private var taxExempt = false
    @State private var taxExemptNumber = ""
    @State private var taxExpiration = ""
    @State private var salespersonId = ""
    @State private var staff: [CustomerSalesperson] = []
    @State private var staffError: String?
    @State private var matches: [CustomerDuplicate] = []
    @State private var lastLookup: CustomerDuplicateQuery?
    @State private var priceLevel: PriceLevel = .retail
    @State private var saving = false
    @State private var errorMessage: String?

    private var canManagePriceLevel: Bool { auth.has("customers.priceLevel.manage") }

    private var canAssign: Bool {
        guard auth.has("customers.manage") else { return false }
        if auth.user?.warehouseScope == nil { return auth.has("employees.view") }
        guard auth.has("customers.viewAll") else { return false }
        return auth.isLocal ? auth.has("users.manageLocal") && auth.user?.isDemo != true : auth.has("employees.view")
    }
    private var lookup: CustomerDuplicateQuery {
        CustomerDuplicateQuery(name: name, phone: phone, taxId: taxExempt ? taxExemptNumber : nil)
    }
    private var hasMatch: Bool { lookup == lastLookup && !matches.isEmpty }

    var body: some View {
        Form {
            Section(i18n.shop("Customer", "客户")) {
                TextField(i18n.shop("Name", "姓名"), text: $name)
                TextField(i18n.shop("Company", "公司"), text: $company)
                TextField(i18n.shop("Phone", "电话"), text: $phone)
                    .keyboardType(.phonePad)
                TextField(i18n.shop("Email", "电子邮箱"), text: $email)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                TextField(i18n.shop("Address", "地址"), text: $address, axis: .vertical)
                TextField(i18n.shop("Address 2", "地址第二行"), text: $address2)
                AddressLookupFields(
                    postalCode: $postalCode,
                    state: $state,
                    city: $city,
                    county: $county
                )
                TextField(i18n.shop("Notes", "备注"), text: $notes, axis: .vertical)
            }

            if hasMatch { CustomerDuplicateSection(matches: matches) }

            if canAssign {
                Section(i18n.shop("Salesperson", "销售员")) {
                    if let staffError {
                        InlineErrorText(message: staffError)
                        Button(i18n.t("common.retry")) { Task { await loadStaff() } }
                    } else {
                        Picker(i18n.shop("Assign to", "分配给"), selection: $salespersonId) {
                            Text(i18n.shop("Unassigned", "未分配")).tag("")
                            ForEach(staff) { employee in
                                Text(employee.fullName).tag(employee.id)
                            }
                        }
                    }
                }
            }

            Section {
                Picker(i18n.t("customers.priceLevel"), selection: $priceLevel) {
                    Text(i18n.t("customers.level.RETAIL")).tag(PriceLevel.retail)
                    if canManagePriceLevel {
                        Text(i18n.t("customers.level.FLEET")).tag(PriceLevel.fleet)
                        Text(i18n.t("customers.level.WHOLESALE")).tag(PriceLevel.wholesale)
                    }
                }
                .disabled(!canManagePriceLevel || saving)
            } header: {
                Text(i18n.t("customers.priceLevel"))
            } footer: {
                Text(i18n.t("customers.priceLevelPending"))
            }

            if !auth.isLocal {
                Section(i18n.shop("Tax", "税务")) {
                    Toggle(i18n.shop("Tax exempt", "免税"), isOn: $taxExempt)
                    if taxExempt {
                        TextField(i18n.shop("Tax exemption number", "免税证号"), text: $taxExemptNumber)
                        TextField(i18n.shop("Expires YYYY-MM-DD", "有效期 YYYY-MM-DD"), text: $taxExpiration)
                            .keyboardType(.numbersAndPunctuation)
                    }
                }
            }

            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .foregroundStyle(Theme.danger)
                }
            }

            Section {
                Button(saving ? i18n.shop("Saving...", "正在保存…") : i18n.shop("Create customer", "创建客户")) {
                    Task { await save() }
                }
                .disabled(name.nilIfBlank == nil || saving || hasMatch)
            }
        }
        .disabled(saving)
        .navigationTitle(i18n.shop("New customer", "新增客户"))
        .task(id: canAssign) { await loadStaff() }
        .task(id: lookup) { await findDuplicates(lookup) }
        .onChange(of: canManagePriceLevel) { _, allowed in
            if !allowed { priceLevel = .retail }
        }
    }

    @MainActor
    private func loadStaff() async {
        guard canAssign else {
            staff = []
            salespersonId = ""
            return
        }
        do {
            let options = try await CustomersAPI().availableSalespeople(legacy: auth.user?.warehouseScope == nil)
            guard !Task.isCancelled, canAssign else { return }
            staff = options
            staffError = nil
        } catch {
            if !Task.isCancelled { staffError = error.localizedDescription }
        }
    }

    @MainActor
    private func findDuplicates(_ query: CustomerDuplicateQuery) async {
        guard auth.has("customers.manage"), query.path != nil else {
            lastLookup = nil
            matches = []
            return
        }
        do {
            try await Task.sleep(for: .milliseconds(300))
            let found = try await CustomersAPI().checkDuplicates(query)
            guard !Task.isCancelled, query == lookup else { return }
            lastLookup = query
            matches = found
        } catch {
            // The create endpoint also checks uniqueness and rejects conflicts.
            guard !Task.isCancelled, query == lookup else { return }
            lastLookup = nil
            matches = []
        }
    }

    @MainActor
    private func save() async {
        guard auth.has("customers.manage"), !saving, !hasMatch else { return }
        saving = true
        errorMessage = nil

        do {
            let normalizedPhone = try AppFormat.normalizeUSPhone(phone)
            let created = try await CustomersAPI().create(NewCustomerInput(
                name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                company: company.nilIfBlank,
                phone: normalizedPhone,
                email: email.nilIfBlank,
                address: address.nilIfBlank,
                address2: address2.nilIfBlank,
                state: state.nilIfBlank,
                county: county.nilIfBlank,
                city: city.nilIfBlank,
                postalCode: postalCode.nilIfBlank,
                notes: notes.nilIfBlank,
                taxExempt: auth.isLocal ? nil : taxExempt,
                taxExemptNumber: !auth.isLocal && taxExempt ? taxExemptNumber.nilIfBlank : nil,
                priceLevel: canManagePriceLevel ? priceLevel : .retail,
                taxExemptExpiresAt: !auth.isLocal && taxExempt ? try CalendarDateInput.serverValue(taxExpiration, label: i18n.shop("Expiration", "有效期")) : nil,
                salespersonId: canAssign ? salespersonId.nilIfBlank : nil,
                expectedWarehouse: auth.user?.warehouseScope == nil ? nil : (auth.localWarehouseCode ?? "")
            ))
            BrowsingRecords.changed(.customer, id: created.id)
            dismiss()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Something went wrong."
        }

        saving = false
    }
}

struct NewInventoryCountNativeView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @State private var created: String?
    @State private var uncertain = false

    @State private var category = ""
    @State private var position = ""
    @State private var location = ""
    @State private var loading = false
    @State private var warehouses: [Warehouse] = []
    @State private var notes = ""
    @State private var saving = false
    @State private var errorMessage: String?

    var body: some View {
        if let created {
            InventoryCountDetailNativeView(id: created)
        } else {
            countForm
        }
    }

    private var countForm: some View {
        Form {
            Section(i18n.plan("Scope", "范围")) {
                Picker(i18n.plan("Category", "类别"), selection: $category) {
                    ForEach(TireFilterOptions.categories) { Text(i18n.t($0.labelKey)).tag($0.value) }
                }
                Picker(i18n.plan("Position", "轮位"), selection: $position) {
                    ForEach(TireFilterOptions.positions) { Text(i18n.t($0.labelKey)).tag($0.value) }
                }
                if loading {
                    ProgressView()
                } else if warehouses.isEmpty {
                    Text(i18n.t("stockAdjust.noWarehouses"))
                    Button(i18n.t("common.retry")) { Task { await loadWarehouses() } }
                } else if auth.isLocal {
                    LabeledContent(i18n.t("inventory.warehouse"), value: location)
                } else {
                    FormOptionPicker(title: "Warehouse", selection: $location, options: warehouses, id: \.code) {
                        "\($0.code) — \($0.name)"
                    }
                }
                TextField("Notes", text: $notes, axis: .vertical)
            }

            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .foregroundStyle(Theme.danger)
                }
            }

            Section {
                Button(saving ? "Creating..." : "Create count") {
                    Task { await save() }
                }
                .disabled(saving || uncertain || !warehouses.contains(where: { $0.code == location }) || !auth.has("inventory.count.manage") || auth.user?.isDemo == true)
            }
        }
        .disabled(saving)
        .navigationTitle(i18n.t("inventoryCount.newCount"))
        .task { await loadWarehouses() }
    }

    @MainActor
    private func loadWarehouses() async {
        guard warehouses.isEmpty, !loading else { return }
        let session = AppSessionIdentity(auth)
        loading = true
        defer { loading = false }
        do {
            let loaded = try await WarehousesAPI().list(activeOnly: true)
            guard session.isCurrent(auth), !Task.isCancelled else { return }
            warehouses = loaded.filter { !auth.isLocal || $0.code == auth.localWarehouseCode }
            let home = auth.localWarehouseCode ?? auth.user?.homeWarehouse
            location = warehouses.first { $0.code == home }?.code ?? warehouses.first(where: \.isDefault)?.code
                ?? warehouses.first?.code ?? ""
            errorMessage = nil
        } catch {
            if session.isCurrent(auth), !Task.isCancelled { errorMessage = error.localizedDescription }
        }
    }

    @MainActor
    private func save() async {
        guard !saving, !uncertain, warehouses.contains(where: { $0.code == location }),
              !auth.isLocal || auth.localWarehouseCode == location, auth.has("inventory.count.manage"),
              auth.user?.isDemo != true else { return }
        let session = AppSessionIdentity(auth)
        saving = true
        defer { saving = false }
        errorMessage = nil

        do {
            let result = try await InventoryCountsAPI().create(InventoryCountCreateInput(
                scopeCategory: category.nilIfBlank,
                scopePosition: position.nilIfBlank,
                location: location.nilIfBlank,
                notes: notes.nilIfBlank
            ))
            guard session.isCurrent(auth) else { return }
            NotificationCenter.default.post(name: .inventoryCountChanged, object: nil)
            created = result.id
        } catch {
            guard session.isCurrent(auth) else { return }
            let status = (error as? APIError)?.status ?? 0
            uncertain = status == 0 || status == 408 || status >= 500
            errorMessage = uncertain
                ? i18n.plan("Check the count list before creating another count.", "请先查看盘点列表再创建新盘点。")
                : error.localizedDescription
        }
    }
}

struct CustomerPickerNativeView: View {
    var selectForQuote = false

    var body: some View {
        if selectForQuote {
            QuoteCustomerPickerList()
        } else {
            CustomersListNativeView()
                .navigationTitle("Select customer")
        }
    }
}

struct SkuPickerNativeView: View {
    var selectForQuote = false

    var body: some View {
        InventoryListNativeView(selectForQuote: selectForQuote)
            .navigationTitle("Add a tire")
    }
}

private struct QuoteCustomerPickerList: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var quote: QuoteStore
    @EnvironmentObject private var i18n: I18nStore

    @State private var q = ""
    @State private var customers: [Customer] = []
    @State private var loading = false
    @State private var errorMessage: String?
    @State private var selectingCustomerID: String?
    @State private var pricingProposal: QuotePricingProposal?

    var body: some View {
        VStack(spacing: 0) {
            customerSearchField

            Group {
                if loading && customers.isEmpty {
                    LoadingView(label: "Loading...")
                } else if let errorMessage, customers.isEmpty {
                    RetryView(message: errorMessage) { Task { await load() } }
                } else if customers.isEmpty {
                    EmptyStateView(text: "No customers match that search.")
                } else {
                    List(customers) { customer in
                        Button {
                            Task { await select(customer) }
                        } label: {
                            RowLine(
                                title: customer.company ?? customer.name,
                                subtitle: customer.company == nil ? nil : customer.name,
                                trailing: i18n.t(customer.priceLevel?.localizationKey ?? "customers.level.unassigned")
                            )
                        }
                    }
                    .listStyle(.plain)
                    .scrollDismissesKeyboard(.interactively)
                    .disabled(selectingCustomerID != nil)
                }
            }
            if let errorMessage, !customers.isEmpty {
                Text(errorMessage).foregroundStyle(Theme.danger).padding(Theme.Space.md)
            }
        }
        .task(id: q) {
            if !q.isEmpty {
                try? await Task.sleep(nanoseconds: 300_000_000)
                if Task.isCancelled { return }
            }
            await load()
        }
        .navigationTitle("Select customer")
        .sheet(item: $pricingProposal) { proposal in
            FleetPricingReviewView(proposal: proposal) {
                do {
                    try quote.acceptPrices(proposal)
                    dismiss()
                    return true
                } catch {
                    errorMessage = (error as? QuotePricingError).map { i18n.t($0.localizationKey) }
                        ?? (error as? LocalizedError)?.errorDescription
                    pricingProposal = nil
                    return false
                }
            }
        }
    }

    private var customerSearchField: some View {
        BrowsingSearchField(prompt: "Search name, company, phone…", query: $q)
            .padding(Theme.Space.lg)
            .background(Theme.background)
    }

    @MainActor
    private func select(_ customer: Customer) async {
        guard selectingCustomerID == nil else { return }
        selectingCustomerID = customer.id
        defer { selectingCustomerID = nil }
        errorMessage = nil

        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )

        do {
            pricingProposal = try await quote.prepareCustomerSelection(QuoteCustomer(customer: customer))
            if pricingProposal == nil { dismiss() }
        } catch {
            if !(error is CancellationError) {
                errorMessage = (error as? QuotePricingError).map { i18n.t($0.localizationKey) }
                    ?? (error as? LocalizedError)?.errorDescription
                    ?? i18n.t("salePrice.resolveError")
            }
        }
    }

    @MainActor
    private func load() async {
        loading = true
        errorMessage = nil
        do {
            let matches = try await CustomersAPI().list(q: q.nilIfBlank, pageSize: 50).items
            guard !Task.isCancelled else { return }
            customers = matches
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load customers."
        }
        loading = false
    }
}
