import SwiftUI

struct PurchaseBatchOrder: Decodable {
    struct Batch: Decodable, Identifiable {
        let id, status: String
        let ref: String?
        let location: String
    }
    let id: String
    let version: Int
    let archivedAt: String?
    let containers: [Batch]

    var available: [Batch] {
        guard archivedAt == nil else { return [] }
        return containers.filter { ["DRAFT", "ORDERED"].contains($0.status) }
    }
}

struct PurchaseBatchDetail: Decodable {
    struct Line: Decodable, Identifiable {
        let id, skuId: String
        let qty: Int
        let contractLineId, contractPlanId: String?
    }
    let id, status, location: String
    let purchaseOrderId: String?
    let lines: [Line]

    func eligible(order: String, line: PurchaseContractLedger.Line) -> [Line] {
        guard !line.isLegacy, purchaseOrderId == order, ["DRAFT", "ORDERED"].contains(status) else { return [] }
        return lines.filter { $0.skuId == line.skuId && ($0.contractLineId == nil || $0.contractLineId == line.id) }
    }
}

struct PurchaseBatchBinding: Encodable {
    let expectedVersion: Int
    let containerLineId: String
    let planId: String?
    let sourceEvidence: String?

    init?(version: Int, order: String, line: PurchaseContractLedger.Line, batch: PurchaseBatchDetail, selected: String,
          plan: String, evidence: String, removing: Bool) {
        guard version > 0, evidence.utf16.count <= 4000,
              let row = batch.eligible(order: order, line: line).first(where: { $0.id == selected }) else { return nil }
        if removing {
            guard row.contractLineId == line.id else { return nil }
            planId = nil
        } else {
            guard plan.isEmpty || line.plans.contains(where: { !$0.cancelled && $0.id == plan }),
                  row.contractLineId != line.id || row.contractPlanId != plan.nilIfBlank else { return nil }
            planId = plan.nilIfBlank
        }
        expectedVersion = version
        containerLineId = row.id
        sourceEvidence = evidence.nilIfBlank
    }
}

struct PurchaseBatchLinkSheet: View {
    let orderId, lineId: String
    let version: Int
    let completed: () -> Void
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss
    @State private var line: PurchaseContractLedger.Line?
    @State private var batches = [PurchaseBatchOrder.Batch]()
    @State private var batch: PurchaseBatchDetail?
    @State private var selectedBatch = ""
    @State private var selectedRow = ""
    @State private var plan = ""
    @State private var evidence = ""
    @State private var currentVersion = 0
    @State private var errorText: String?
    @State private var session: AppSessionIdentity?
    @State private var busy = false
    @State private var saving = false
    @State private var remove = false
    @State private var confirming = false

    private var allowed: Bool {
        auth.has("purchasing.manage") && auth.has("purchasing.view") &&
            auth.user?.isDemo != true && session?.isCurrent(auth) == true
    }
    private var choices: [PurchaseBatchDetail.Line] {
        guard let line, let batch, batch.id == selectedBatch else { return [] }
        return batch.eligible(order: orderId, line: line)
    }
    private func request(removing: Bool) -> PurchaseBatchBinding? {
        guard let line, let batch, batch.id == selectedBatch, allowed else { return nil }
        return PurchaseBatchBinding(version: currentVersion, order: orderId, line: line, batch: batch, selected: selectedRow,
            plan: plan, evidence: auth.user?.isAdmin == true ? evidence : "", removing: removing)
    }

    var body: some View {
        NavigationStack {
            Form {
                if let errorText {
                    InlineErrorText(message: errorText)
                    Button(i18n.plan("Reload order", "重新加载采购单")) { Task { await reload() } }
                }
                if busy || saving { ProgressView() }
                if let line, allowed {
                    Section(line.skuLabel) {
                        if version != currentVersion {
                            Text(i18n.plan("Order changed. Check the updated selections.", "采购单已变更，请核对最新选择。")).foregroundStyle(Theme.warning)
                        }
                        if batches.isEmpty {
                            Text(i18n.plan("No draft or ordered containers", "没有草稿或已下单的集装箱"))
                        } else {
                            Picker(i18n.plan("Container", "集装箱"), selection: $selectedBatch) {
                                Text(i18n.plan("Choose", "请选择")).tag("")
                                ForEach(batches) { item in
                                    Text((item.ref ?? item.id) + " · " + item.location + " · " + i18n.t("status." + item.status)).tag(item.id)
                                }
                            }
                        }
                    }
                    if batch?.id == selectedBatch {
                        Section(i18n.plan("Matching lines", "匹配的装箱行")) {
                            if choices.isEmpty {
                                Text(i18n.plan("No eligible lines for this SKU in the selected container.", "所选集装箱中没有该 SKU 的可用装箱行。"))
                            }
                            ForEach(choices) { row in
                                Button {
                                    selectedRow = row.id
                                    plan = line.plans.first(where: { !$0.cancelled && $0.id == row.contractPlanId })?.id ?? ""
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Label("\(line.skuLabel) × \(row.qty)", systemImage: selectedRow == row.id ? "checkmark.circle.fill" : "circle")
                                        Text(row.contractLineId == nil ? i18n.plan("Unlinked", "未关联") : i18n.plan("Linked to this contract line", "已关联此合同行"))
                                        Text(row.id).font(.caption.monospaced()).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    if let row = choices.first(where: { $0.id == selectedRow }) { actions(line, row) }
                }
            }
            .disabled(busy || saving)
            .navigationTitle(i18n.plan("Link container batch", "关联装箱批次"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(i18n.plan("Close", "关闭")) { dismiss() }.disabled(saving)
                }
            }
            .interactiveDismissDisabled(saving)
            .confirmationDialog(remove ? i18n.plan("Unlink this container line?", "解除该装箱行关联？") :
                                    i18n.plan("Link this container line?", "关联该装箱行？"),
                                isPresented: $confirming, titleVisibility: .visible) {
                Button(remove ? i18n.plan("Unlink", "解除关联") : i18n.plan("Link", "关联"), role: remove ? .destructive : nil) {
                    Task { await save() }
                }
                Button(i18n.plan("Cancel", "取消"), role: .cancel) {}
            } message: {
                Text((line?.skuLabel ?? "") + " · " + (batches.first(where: { $0.id == selectedBatch })?.ref ?? selectedBatch))
            }
            .task(id: AppSessionIdentity(auth)) {
                if session != nil && !allowed { dismiss(); return }
                session = AppSessionIdentity(auth)
                await reload()
            }
            .task(id: selectedBatch) {
                guard !selectedBatch.isEmpty else { return }
                await loadBatch(selectedBatch)
            }
        }
    }

    private func actions(_ line: PurchaseContractLedger.Line, _ row: PurchaseBatchDetail.Line) -> some View {
        Section {
            Picker(i18n.plan("Delivery plan", "交付计划"), selection: $plan) {
                Text(i18n.plan("Unplanned", "未分配计划")).tag("")
                ForEach(line.plans.filter { !$0.cancelled }) { item in
                    Text("\(item.qty) · " + (item.saleableDate ?? item.expectedArrivalDate ?? "—") + " · " + item.id).tag(item.id)
                }
            }
            if auth.user?.isAdmin == true {
                TextField(i18n.plan("Evidence (optional)", "凭证（选填）"), text: $evidence, axis: .vertical)
            }
            Button(i18n.plan("Link to contract", "关联合同")) { remove = false; confirming = true }
                .disabled(request(removing: false) == nil || errorText != nil)
            if row.contractLineId == lineId {
                Button(i18n.plan("Unlink from contract", "解除合同关联"), role: .destructive) { remove = true; confirming = true }
                    .disabled(request(removing: true) == nil || errorText != nil)
            }
        }
    }

    @MainActor private func reload() async {
        guard allowed, !busy else { return }
        busy = true
        defer { busy = false }
        errorText = nil
        selectedBatch = ""
        line = nil
        batch = nil
        selectedRow = ""
        do {
            let order: PurchaseBatchOrder = try await APIClient.shared.request("/purchase-orders", pathSegments: [orderId],
                                                                              cachePolicy: .reloadIgnoringLocalCacheData)
            guard allowed, !Task.isCancelled else { return }
            guard order.id == orderId, order.archivedAt == nil else { throw URLError(.badServerResponse) }
            let ledger: PurchaseContractLedger = try await APIClient.shared.request("/purchase-orders", pathSegments: [orderId, "quantity-ledger"],
                                                                                    cachePolicy: .reloadIgnoringLocalCacheData)
            guard allowed, !Task.isCancelled else { return }
            guard ledger.version == order.version, let value = ledger.lines.first(where: { $0.id == lineId && !$0.isLegacy }) else {
                errorText = i18n.plan("Contract changed. Reload the order.", "合同已变更，请重新加载采购单。")
                return
            }
            line = value
            currentVersion = ledger.version
            batches = order.available
        } catch { if allowed && !Task.isCancelled { errorText = error.localizedDescription } }
    }

    @MainActor private func loadBatch(_ id: String) async {
        guard allowed else { return }
        busy = true
        defer { if id == selectedBatch { busy = false } }
        errorText = nil
        selectedRow = ""
        batch = nil
        do {
            let detail: PurchaseBatchDetail = try await APIClient.shared.request("/containers", pathSegments: [id],
                                                                                cachePolicy: .reloadIgnoringLocalCacheData)
            guard allowed, !Task.isCancelled, selectedBatch == id else { return }
            guard detail.id == id, detail.purchaseOrderId == orderId else { throw URLError(.badServerResponse) }
            batch = detail
        } catch { if allowed && !Task.isCancelled { errorText = error.localizedDescription } }
    }

    @MainActor private func save() async {
        struct Result: Decodable { let lineId, containerLineId: String }
        guard !saving, !busy, errorText == nil, let body = request(removing: remove) else { return }
        saving = true
        defer { saving = false }
        do {
            let result: Result = try await APIClient.shared.request("/purchase-orders", pathSegments: [orderId, "contract-lines", lineId, "batches"],
                method: remove ? "DELETE" : "POST", body: body, expectedServerURL: session?.server)
            guard allowed else { return }
            guard result.lineId == lineId, result.containerLineId == body.containerLineId else { throw URLError(.badServerResponse) }
            dismiss()
            completed()
        } catch { if allowed { errorText = error.localizedDescription } }
    }
}
