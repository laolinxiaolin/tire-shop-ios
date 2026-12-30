import SwiftUI

enum SaleVoidAccess: Equatable {
    case direct, request

    static func resolve(sale: Sale, canView: Bool, direct: Bool, canRequest: Bool, demo: Bool) -> Self? {
        guard canView, !demo, ["CONFIRMED", "INVOICED", "PAID"].contains(sale.status) else { return nil }
        return direct ? .direct : canRequest ? .request : nil
    }

    @MainActor static func resolve(sale: Sale, auth: AuthStore) -> Self? {
        resolve(sale: sale, canView: auth.has("sales.view"), direct: auth.has("sales.void"),
                canRequest: auth.canActOrRequest("sales.void"), demo: auth.user?.isDemo == true)
    }

    var label: String { self == .direct ? "saleDetail.voidSale" : "saleDetail.requestVoid" }
}

enum SaleVoidReview: Equatable {
    case ready, changed, hasPayments, pending(String)

    // The approval endpoint accepts a request before the eventual execution
    // checks payments. Recheck both the full queue and this exact invoice.
    static func check(_ sale: Sale, client: APIClient = .shared) async throws -> Self {
        let current: Sale = try await client.request("/sales", pathSegments: [sale.id], cachePolicy: .reloadIgnoringLocalCacheData)
        guard sale == current else { return .changed }
        if let invoice = sale.invoice {
            guard Double(invoice.paidTotal) == 0 else { return .hasPayments }
            try Task.checkCancellation()
            let payments = try await PaymentsAPI(client: client).invoicePayments(invoiceId: invoice.id)
            guard payments.isEmpty else { return .hasPayments }
        }
        for status in ["PENDING", "PROCESSING"] {
            var page = 1
            while true {
                try Task.checkCancellation()
                let records: Paged<ApprovalRequest> = try await client.request(
                    "/approvals?status=\(status)&page=\(page)&pageSize=100",
                    cachePolicy: .reloadIgnoringLocalCacheData
                )
                if let match = records.items.first(where: {
                    $0.action == "sale.void" && $0.entityId == sale.id && ["PENDING", "PROCESSING"].contains($0.status)
                }) { return .pending(match.requestedBy.fullName) }
                guard records.page == page, (1...100).contains(records.pageSize), records.total >= 0 else {
                    throw URLError(.badServerResponse)
                }
                if records.page * records.pageSize >= records.total { break }
                guard !records.items.isEmpty else { throw URLError(.badServerResponse) }
                page += 1
            }
        }
        return .ready
    }
}

struct SaleVoidSheet: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss
    let sale: Sale
    let access: SaleVoidAccess
    let session: AppSessionIdentity
    let onRefresh: () -> Void

    @State private var reason = ""
    @State private var review: SaleVoidReview?
    @State private var busy = false
    @State private var confirm = false
    @State private var problem: String?
    @State private var needsRefresh = false
    @State private var submitted = false

    private var authorized: Bool {
        session.isCurrent(auth) && SaleVoidAccess.resolve(sale: sale, auth: auth) == access
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(sale.ref ?? sale.id) {
                    RowLine(title: sale.customer.company?.nilIfBlank ?? sale.customer.name,
                            subtitle: AppFormat.dateTime(sale.createdAt), trailing: AppFormat.money(sale.total))
                }
                if let problem { InlineErrorText(message: problem) }
                if busy {
                    ProgressView()
                } else if needsRefresh || review == .changed {
                    Text(i18n.shop("Refresh the sale to verify its current status.", "请刷新销售单以核实当前状态。"))
                    Button(i18n.shop("Refresh sale", "刷新销售单")) { finish() }
                } else if submitted {
                    Label(i18n.t("saleDetail.submittedForApproval"), systemImage: "checkmark.circle")
                } else if case .pending(let name) = review {
                    Label(i18n.t("saleDetail.voidRequestPending"), systemImage: "clock")
                    Text(i18n.t("saleDetail.voidRequestedBy", ["name": name]))
                } else if review == .hasPayments {
                    Text(i18n.t("saleDetail.reversePaymentsFirst"))
                } else if review == .ready {
                    Section {
                        Text(i18n.t("saleDetail.voidBody"))
                        if access == .request { Text(i18n.t("saleDetail.voidNeedsApproval")) }
                        TextField(i18n.t("saleDetail.cancelQuoteReason"), text: $reason, axis: .vertical)
                    }
                    Button(i18n.t(access.label), role: .destructive) { confirm = true }
                        .disabled(!authorized)
                } else if problem != nil {
                    Button(i18n.t("common.retry")) { Task { await run(submit: false) } }
                }
            }
            .navigationTitle(i18n.t(access.label))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(i18n.t("common.done")) { finish() }.disabled(busy)
                }
            }
            .interactiveDismissDisabled(busy || needsRefresh)
            .alert(i18n.t(access == .direct ? "saleDetail.voidTitle" : "saleDetail.requestVoidTitle"), isPresented: $confirm) {
                Button(i18n.t(access.label), role: .destructive) { Task { await run(submit: true) } }
                Button(i18n.t("common.cancel"), role: .cancel) {}
            } message: {
                Text(i18n.t(access == .direct ? "saleDetail.voidBody" : "saleDetail.voidNeedsApproval"))
            }
            .task { await run(submit: false) }
            .onChange(of: authorized) { if !authorized { dismiss() } }
        }
    }

    private func finish() {
        dismiss()
        if needsRefresh || review == .changed { onRefresh() }
    }

    private func run(submit: Bool) async {
        guard authorized, !busy, !needsRefresh, !submitted, !submit || review == .ready else { return }
        busy = true
        problem = nil
        defer { busy = false }
        var sent = false
        do {
            let result = try await SaleVoidReview.check(sale)
            guard authorized, !Task.isCancelled else { return }
            review = result
            guard submit, result == .ready else { return }
            sent = true
            let response = try await SalesAPI().voidSale(id: sale.id, reason: reason,
                                                         expectedInvoiceId: auth.user?.warehouseScope == nil ? nil : sale.invoice?.id,
                                                         server: session.server)
            guard session.isCurrent(auth) else { return }
            switch response {
            case .approval:
                submitted = true
            case .immediate:
                needsRefresh = true
                finish()
            }
        } catch {
            guard session.isCurrent(auth), !Task.isCancelled else { return }
            review = nil
            needsRefresh = sent
            problem = error.localizedDescription
        }
    }
}
