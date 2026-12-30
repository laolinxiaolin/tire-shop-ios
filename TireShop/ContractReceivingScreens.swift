import SwiftUI

extension Container {
    var hasContractLines: Bool { lines.contains { $0.contractLineId != nil } }
}

struct ContractReceivingSheet: View {
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var i18n: I18nStore
    @StateObject private var store: ContractReceivingStore
    @State private var selectedShipmentID = ""
    @State private var quantity = ""
    @State private var businessDate = ""
    @State private var disposition: ContractReceiptDisposition = .saleable

    init(container: Container, store: ContractReceivingStore? = nil, onSaved: @escaping () -> Void) {
        self.onSaved = onSaved
        _store = StateObject(wrappedValue: store ?? ContractReceivingStore(container: container))
    }

    private var selectedShipment: ContractReceiptShipment? {
        store.shipments.first { $0.id == selectedShipmentID }
    }

    private var locked: Bool {
        store.loading || store.saving || store.pendingRequest != nil || store.saved || store.requiresRefresh
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(i18n.t("purchasing.receipt.help"))
                        .foregroundStyle(Theme.muted)
                    if store.loading {
                        ProgressView(i18n.t("common.loading"))
                    } else if store.saving {
                        ProgressView(i18n.t("common.saving"))
                    }
                }

                if !store.shipments.isEmpty {
                    receiptFields
                } else if !store.loading && store.pendingRequest == nil && !store.saved {
                    Section {
                        Text(i18n.t("purchasing.receipt.noShipments"))
                            .foregroundStyle(Theme.muted)
                    }
                }

                if let error = store.errorMessage {
                    Section {
                        Text(i18n.t(error)).foregroundStyle(Theme.danger)
                    }
                }

                if store.pendingRequest != nil && !store.saving {
                    Section {
                        Text(i18n.t("purchasing.receipt.uncertain"))
                            .foregroundStyle(Theme.muted)
                        Button(i18n.t("purchasing.receipt.retry")) {
                            Task { await store.retry() }
                        }
                        .disabled(store.saving || store.loading || store.saved)
                    }
                }

                Section {
                    Button(i18n.t("common.refresh")) { Task { await store.load() } }
                        .disabled(store.saving || store.loading || store.saved)
                }
            }
            .navigationTitle(i18n.t("purchasing.receipt.navigationTitle"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(i18n.t("common.cancel")) { dismiss() }
                        .disabled(store.saving || store.pendingRequest != nil)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(i18n.t("common.save")) {
                        guard let shipment = selectedShipment else { return }
                        Task {
                            await store.submit(shipment: shipment, quantity: quantity,
                                               businessDate: businessDate, disposition: disposition)
                        }
                    }
                    .disabled(locked || selectedShipment == nil || quantity.isEmpty || businessDate.isEmpty)
                }
            }
            .interactiveDismissDisabled(store.saving || store.pendingRequest != nil)
            .task {
                await store.load()
                selectAvailableShipment()
            }
            .onChange(of: selectedShipmentID) { _, _ in seedSelection() }
            .onChange(of: store.shipments) { _, shipments in
                if !shipments.contains(where: { $0.id == selectedShipmentID }) {
                    selectedShipmentID = shipments.first?.id ?? ""
                }
                seedSelection()
            }
            .onChange(of: store.loading) { _, loading in
                if !loading { selectAvailableShipment() }
            }
            .onChange(of: store.saved) { _, saved in
                if saved { onSaved(); dismiss() }
            }
        }
    }

    private var receiptFields: some View {
        Section {
            Picker(i18n.t("purchasing.receipt.shipment"), selection: $selectedShipmentID) {
                ForEach(store.shipments) { shipment in
                    Text(shipment.label).tag(shipment.id)
                }
            }
            if let shipment = selectedShipment {
                LabeledContent(i18n.t("purchasing.receipt.remaining"), value: String(shipment.remainingQty))
                LabeledContent(i18n.t("purchasing.receipt.shippedDate"), value: shipment.businessDate)
            }
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(i18n.t("purchasing.receipt.quantity"))
                    .font(.subheadline).foregroundStyle(Theme.muted)
                TextField("0", text: $quantity)
                    .keyboardType(.numberPad)
                    .accessibilityLabel(i18n.t("purchasing.receipt.quantity"))
            }
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(i18n.t("purchasing.receipt.date"))
                    .font(.subheadline).foregroundStyle(Theme.muted)
                TextField("YYYY-MM-DD", text: $businessDate)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityLabel(i18n.t("purchasing.receipt.date"))
            }
            Picker(i18n.t("purchasing.receipt.disposition"), selection: $disposition) {
                ForEach(ContractReceiptDisposition.allCases) { option in
                    Text(i18n.t("purchasing.receipt.disposition.\(option.rawValue)")).tag(option)
                }
            }
        }
        .disabled(locked)
    }

    private func seedSelection() {
        guard !locked, let shipment = selectedShipment else { return }
        quantity = String(shipment.remainingQty)
        businessDate = shipment.currentBusinessDate
    }

    private func selectAvailableShipment() {
        if selectedShipment == nil { selectedShipmentID = store.shipments.first?.id ?? "" }
        seedSelection()
    }
}

/// The preview and the posted request must cover the same source shipments,
/// warehouse, business day, evidence and disposition quantities.
struct ContractBatchReceiptSheet: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss
    let container: Container
    let onSaved: () -> Void
    @StateObject private var store: ContractReceivingStore
    @State private var session: AppSessionIdentity?
    @State private var journal: ContractBatchJournal?
    @State private var pending: ContractBatchSubmission?
    @State private var rows: [ContractBatchDraft] = []
    @State private var warehouse = ""
    @State private var date = ""
    @State private var evidence = ""
    @State private var preview: ContractBatchSubmission.Impact?
    @State private var reviewed: ContractBatchSubmission.Body?
    @State private var busy = false
    @State private var confirming = false
    @State private var errorText: String?
    @State private var notice: String?

    init(container: Container, onSaved: @escaping () -> Void) {
        self.container = container
        self.onSaved = onSaved
        _store = StateObject(wrappedValue: ContractReceivingStore(container: container))
    }

    private var order: String? { container.purchaseOrderId ?? container.purchaseOrder?.id }
    private var allowed: Bool {
        auth.has("purchasing.receive") && auth.has("purchasing.view") && session?.isCurrent(auth) == true
    }
    private var canPost: Bool {
        guard allowed, journal != nil, auth.user?.isDemo != true else { return false }
        if let pending {
            return auth.has("fet.confirm") || pending.body.rows.allSatisfy { $0.cutoverDecision == nil }
        }
        guard let reviewed, reviewed == draft, let preview else { return false }
        return preview.authorizes(reviewed)
    }

    private var draft: ContractBatchSubmission.Body? {
        guard pending == nil, !store.requiresRefresh else { return nil }
        return .preview(version: store.version, warehouse: warehouse, day: date, evidence: evidence, drafts: rows,
                        canConfirm: auth.has("fet.confirm"))
    }

    var body: some View {
        NavigationStack {
            Form {
                if let errorText { InlineErrorText(message: errorText) }
                if let notice { Text(notice).foregroundStyle(Theme.warning) }
                if busy { ProgressView() }
                if allowed {
                    Section(container.ref ?? container.id) {
                        LabeledContent(i18n.plan("Destination", "目的仓库"), value: container.location)
                    }
                    if let pending {
                        recovery(pending)
                    } else {
                        editor
                        if let preview, reviewed == draft { impact(preview) }
                    }
                    if canPost {
                        Button(pending == nil ? i18n.plan("Confirm receipt", "确认收货")
                               : i18n.plan("Retry original receipt", "重试原收货请求")) { confirming = true }
                    }
                }
            }
            .disabled(busy)
            .interactiveDismissDisabled(busy)
            .navigationTitle(i18n.plan("Receive shipments", "批量收货"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(i18n.plan("Close", "关闭")) { dismiss() }.disabled(busy)
                }
            }
            .confirmationDialog(i18n.plan("Post the reviewed receipt?", "提交复核过的收货记录？"),
                                isPresented: $confirming, titleVisibility: .visible) {
                Button(i18n.plan("Confirm receipt", "确认收货")) { Task { await submit() } }
            } message: {
                Text("\(container.location) · \(pending?.body.totalQty ?? draft?.totalQty ?? 0) · \(pending?.body.businessDate ?? date)")
            }
            .task(id: AppSessionIdentity(auth)) {
                if session != nil && !allowed { dismiss(); return }
                session = AppSessionIdentity(auth)
                await reload()
            }
            .onChange(of: draft) { preview = nil; reviewed = nil }
        }
    }

    @ViewBuilder private var editor: some View {
        Section {
            if let message = store.errorMessage { InlineErrorText(message: i18n.t(message)) }
            if rows.isEmpty, !busy, store.errorMessage == nil { Text(i18n.t("purchasing.receipt.noShipments")) }
            Button(i18n.plan("Reload shipments", "刷新发货明细")) { Task { await reload() } }
            if !rows.isEmpty {
                LabeledContent(i18n.t("purchasing.receipt.date")) {
                    TextField("YYYY-MM-DD", text: $date).multilineTextAlignment(.trailing)
                }
                TextField(i18n.plan("Source evidence", "来源凭证"), text: $evidence, axis: .vertical)
            }
        } footer: {
            if !rows.isEmpty {
                Text(i18n.plan("Enter zero for units you are leaving on the shipment. A FET decision requires evidence.",
                               "本次不收货的数量填 0。期初税费复核需提供依据。"))
            }
        }
        ForEach($rows) { $row in
            Section(row.source.label) {
                LabeledContent(i18n.t("purchasing.receipt.remaining"), value: String(row.source.remainingQty))
                LabeledContent(i18n.t("purchasing.receipt.shippedDate"), value: row.source.businessDate)
                quantity(i18n.plan("Saleable", "可售"), $row.saleable)
                quantity(i18n.plan("Quality control", "质检"), $row.qc)
                quantity(i18n.plan("Damaged", "损坏"), $row.damaged)
                if auth.has("fet.confirm") {
                    Picker(i18n.plan("FET opening review", "联邦消费税期初复核"), selection: $row.decision) {
                        Text("—").tag("")
                        Text(i18n.plan("Included", "已计入")).tag("INCLUDED")
                        Text(i18n.plan("Excluded", "未计入")).tag("EXCLUDED")
                    }
                }
                if row.row == nil { InlineErrorText(message: i18n.t("purchasing.receipt.invalidQuantity")) }
            }
        }
        if !rows.isEmpty {
            Section {
                if let draft { LabeledContent(i18n.plan("Total quantity", "总数量"), value: String(draft.totalQty)) }
                Button(i18n.plan("Preview receipt", "预览收货")) { Task { await inspect() } }
                    .disabled(draft == nil)
            } footer: {
                if draft == nil {
                    Text(i18n.plan("Check quantities, date, warehouse and evidence. Select up to 200 shipment lines.",
                                   "请核对数量、日期、仓库和凭证。每次最多选择 200 条发货明细。"))
                }
            }
        }
    }

    private func quantity(_ label: String, _ value: Binding<String>) -> some View {
        LabeledContent(label) {
            TextField("0", text: value).multilineTextAlignment(.trailing).keyboardType(.numberPad)
        }
    }

    private func impact(_ result: ContractBatchSubmission.Impact) -> some View {
        Section(i18n.plan("Receipt preview", "收货预览")) {
            ForEach(result.reasons, id: \.self) { Text($0).foregroundStyle(Theme.danger) }
            if let amount = result.newPayableAmount {
                LabeledContent(i18n.plan("New payable", "新增应付"), value: AppFormat.money(amount))
            }
            if let amount = result.landedAmount {
                LabeledContent(i18n.plan("Landed amount", "到岸金额"), value: AppFormat.money(amount))
            }
            ForEach(Array((result.rows ?? []).enumerated()), id: \.offset) { _, row in
                let sku = rows.first { $0.id == row.shipmentId }?.source.label ?? row.shipmentId
                let disposition = ContractReceiptDisposition(rawValue: row.disposition)
                let label = disposition.map { i18n.t("purchasing.receipt.disposition." + $0.rawValue) } ?? row.disposition
                RowLine(title: sku, subtitle: [label, row.bill?.vendor].compactMap { $0 }.joined(separator: " · "),
                        trailing: [String(row.qty), row.bill.map { AppFormat.money($0.amount) }].compactMap { $0 }.joined(separator: " · "))
            }
        }
    }

    private func recovery(_ original: ContractBatchSubmission) -> some View {
        Section(i18n.plan("Unconfirmed receipt", "待确认收货")) {
            Text(original.body.businessDate)
            ForEach(original.body.rows, id: \.shipmentId) { row in
                let sku = container.lines.first { $0.id == row.containerLineId }?.sku.sku ?? row.containerLineId
                RowLine(title: sku, subtitle: i18n.plan("Saleable \(row.saleableQty) · QC \(row.qcQty) · Damaged \(row.damagedQty)",
                                                       "可售 \(row.saleableQty) · 质检 \(row.qcQty) · 损坏 \(row.damagedQty)"))
            }
            if let evidence = original.body.sourceEvidence { Text(evidence) }
            Text(original.requestId).font(.caption.monospaced()).textSelection(.enabled)
            Button(i18n.plan("Check request status", "查询请求状态")) { Task { await lookup(original) } }
        }
    }

    @MainActor private func reload() async {
        guard !busy, allowed, let session, let user = session.userId else { return }
        busy = true
        defer { busy = false }
        errorText = nil
        preview = nil
        reviewed = nil
        rows = []
        warehouse = ""
        do {
            let file = try ContractBatchJournal(server: session.server, user: user, container: container.id)
            pending = try file.read()
            journal = file
            guard pending == nil else { return }
            async let locations = WarehousesAPI().list(activeOnly: true)
            await store.load()
            let list = try await locations
            guard !Task.isCancelled, allowed, !store.requiresRefresh else { return }
            guard let location = list.first(where: { $0.code == container.location }) else {
                errorText = i18n.plan("This warehouse is unavailable.", "此仓库不可用。")
                return
            }
            warehouse = location.id
            date = store.shipments.first?.currentBusinessDate ?? ""
            rows = store.shipments.map(ContractBatchDraft.init)
        } catch { if allowed { errorText = error.localizedDescription } }
    }

    @MainActor private func inspect() async {
        guard !busy, allowed, let draft, let order, let session else { return }
        busy = true
        defer { busy = false }
        errorText = nil
        notice = nil
        preview = nil
        do {
            let path = [order, "containers", container.id, "receipts", "preview"]
            let value: ContractBatchSubmission.Impact = try await APIClient.shared.request("/purchase-orders",
                pathSegments: path, method: "POST", body: draft, expectedServerURL: session.server)
            guard allowed, draft == self.draft else { return }
            guard !value.allowed || value.authorizes(draft) else { throw URLError(.badServerResponse) }
            reviewed = draft
            preview = value
        } catch { if allowed { errorText = error.localizedDescription } }
    }

    @MainActor private func lookup(_ original: ContractBatchSubmission) async {
        guard !busy, allowed, let journal else { return }
        busy = true
        defer { busy = false }
        errorText = nil
        notice = nil
        do {
            let result: ContractBatchSubmission.Lookup = try await APIClient.shared.request("/purchase-orders",
                pathSegments: original.path + [original.requestId], cachePolicy: .reloadIgnoringLocalCacheData)
            guard allowed else { return }
            if result.status == "NOT_CONFIRMED" {
                notice = i18n.plan("No confirmation yet. Keep this request for recovery.", "暂未查到确认结果，请保留原请求。")
                return
            }
            guard result.status == "CONFIRMED", let value = result.result,
                  original.confirms(value) else { throw URLError(.badServerResponse) }
            try journal.resolve(original)
            onSaved()
        } catch { if allowed { errorText = error.localizedDescription } }
    }

    @MainActor private func submit() async {
        guard !busy, canPost, let journal, let session else { return }
        let original: ContractBatchSubmission
        let replaying = pending != nil
        if let pending { original = pending }
        else if let draft, let preview, let order,
                let request = ContractBatchSubmission(order: order, container: container.id, draft: draft, impact: preview) {
            original = request
        } else { return }
        busy = true
        defer { busy = false }
        errorText = nil
        notice = nil
        do {
            try journal.stage(original, replaying: replaying)
            pending = original
            let value: ContractBatchSubmission.Result = try await APIClient.shared.request("/purchase-orders",
                pathSegments: original.path, method: "POST", body: original.body, expectedServerURL: session.server)
            guard allowed else { return }
            guard original.confirms(value) else { throw URLError(.badServerResponse) }
            try journal.resolve(original)
            onSaved()
        } catch {
            guard allowed else { return }
            errorText = error.localizedDescription
            if !PendingReceiptCorrection.keepAfterFailure(error, replaying: replaying) {
                do {
                    try journal.resolve(original)
                    pending = nil
                    preview = nil
                    rows = []
                    notice = i18n.plan("Reload shipments and review a new preview before submitting again.",
                                       "请刷新发货明细，重新核对预览后再提交。")
                } catch { errorText = error.localizedDescription }
            }
        }
    }
}
