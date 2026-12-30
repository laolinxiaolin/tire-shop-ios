import SwiftUI

struct RecordedContractLine: Decodable {
    let lineId, skuId: String
    let skuLabel, warehouseId, warehouseLabel, obligationReference: String?
    let canAssociate: Bool?
    let totalQty: Int?
    let quantities: PurchaseContractLedger.Balance?
}

struct LegacyContractLine: Decodable {
    struct NativeSource: Decodable {
        let containerLineId, containerId, expectedContainerUpdatedAt: String
        let containerRef, nativeReceiptTimestamp: String?
        let canReviewNeverShipped: Bool?
    }
    struct Source: Decodable {
        let containerLineId, containerUpdatedAt: String
        let shipmentDate, receiptDate, sourceEvidence: String?
        let shippedQty, receivedQty: Int?
    }
    struct Worksheet: Decodable {
        let obligationReference, targetLineId, sourceEvidence, warehouseId: String?
        let totalQty, cancelledUnshippedQty: Int?
        let shipments: [Source]
        let neverShippedSources: [Source]?
    }
    struct Saved: Decodable { let mapping: Worksheet }
    let skuId, skuLabel, lineId: String
    let nativeSources: [NativeSource]
    let mappingPreview: Worksheet
    let latestDraft: Saved?
    let mappingDrafts: [Saved]?
}

struct MappingPreview: Decodable {
    let purchaseOrderId, status: String
    let expectedPurchaseOrderVersion: Int
    let readOnly, canApply: Bool
    let errors: [String]
    let quantities: PurchaseContractLedger.Balance?
    let unknownDates: [MissingDate]
    struct MissingDate: Decodable { let field, containerLineId: String }

    func approves(order: String, version: Int) -> Bool {
        purchaseOrderId == order && expectedPurchaseOrderVersion == version && readOnly &&
            canApply && status == "VALID_READ_ONLY_PREVIEW" && errors.isEmpty
    }
}

struct ContractMappingDraft: Identifiable {
    typealias MappingPayload = [String: JSONValue]
    struct Row: Identifiable {
        let id: String
        let label, updated: String
        let shipped, received: Int
        let lockedReceipt, neverShipped: Bool
        var included: Bool
        var sentDay, receivedDay, evidence: String

        var valid: Bool {
            !included || ([sentDay, receivedDay].allSatisfy { $0.isEmpty || CheckDates.isValid($0) }
                && evidence.count <= 4000 && !updated.isEmpty)
        }

        func value(fallback: String?) -> JSONValue? {
            guard valid, let note = evidence.nilIfBlank ?? fallback else { return nil }
            var data: MappingPayload = ["containerLineId": .string(id), "containerUpdatedAt": .string(updated),
                              "sourceEvidence": .string(note)]
            if !neverShipped {
                data["shippedQty"] = .number(Double(shipped))
                data["receivedQty"] = .number(Double(received))
                data["shipmentDate"] = sentDay.nilIfBlank.map(JSONValue.string) ?? .null
                data["receiptDate"] = receivedDay.nilIfBlank.map(JSONValue.string) ?? .null
            }
            return .object(data)
        }
    }

    let line: LegacyContractLine
    let targets: [RecordedContractLine]
    var id: String { line.lineId }
    var target: String
    var reference, total, cancelled, evidence: String
    var warehouseId: String?
    var rows: [Row]

    init(line: LegacyContractLine, targets: [RecordedContractLine], target: String = "", container: String? = nil) {
        self.line = line
        self.targets = targets.filter { $0.skuId == line.skuId && $0.canAssociate == true }
        let selected = self.targets.first { $0.lineId == target }
        self.target = selected?.lineId ?? ""
        let saved = selected == nil ? line.latestDraft?.mapping :
            line.mappingDrafts?.first { $0.mapping.targetLineId == selected?.lineId }?.mapping
        let sheet = saved ?? line.mappingPreview
        reference = selected == nil ? sheet.obligationReference ?? "" : ""
        warehouseId = selected == nil ? sheet.warehouseId : selected?.warehouseId
        total = (selected == nil ? sheet.totalQty : selected?.quantities?.Q ?? selected?.totalQty).map(String.init) ?? ""
        cancelled = (selected == nil ? sheet.cancelledUnshippedQty : selected?.quantities?.C).map(String.init) ?? ""
        evidence = sheet.sourceEvidence ?? ""
        // Always bind to current quantities, timestamps and locked receipt dates.
        // A draft may supply evidence and editable dates only.
        rows = []
        for source in line.nativeSources where container == nil || source.containerId == container {
            let key = source.containerLineId
            let actual = line.mappingPreview.shipments.first { $0.containerLineId == key }
            let never = actual == nil && source.canReviewNeverShipped == true
            guard actual != nil || never else { continue }
            let prior = (never ? saved?.neverShippedSources : saved?.shipments)?.first { $0.containerLineId == key }
            let locked = source.nativeReceiptTimestamp != nil
            let received = actual?.receivedQty ?? 0
            let receipt = locked ? actual?.receiptDate : prior?.receiptDate ?? actual?.receiptDate
            let include = never ? prior != nil : (prior != nil || (saved == nil && selected == nil))
            rows.append(Row(id: key, label: source.containerRef ?? source.containerId,
                updated: source.expectedContainerUpdatedAt, shipped: actual?.shippedQty ?? 0, received: received,
                lockedReceipt: locked, neverShipped: never, included: include,
                sentDay: prior?.shipmentDate ?? actual?.shipmentDate ?? "",
                receivedDay: received == 0 ? "" : receipt ?? "", evidence: prior?.sourceEvidence ?? ""))
        }
    }

    func body(order: String, version: Int, commonEvidence: String? = nil) -> MappingPayload? {
        guard let note = evidence.nilIfBlank ?? commonEvidence, note.count <= 4000, reference.count <= 200,
              [total, cancelled].allSatisfy({ $0.isEmpty || (Int32($0) ?? -1) >= 0 }) else { return nil }
        let selected = rows.filter(\.included)
        guard !selected.isEmpty, selected.allSatisfy({ $0.value(fallback: commonEvidence) != nil }) else { return nil }
        var data: MappingPayload = [
            "skuId": .string(line.skuId), "sourceEvidence": .string(note),
            "totalQty": Int32(total).map { .number(Double($0)) } ?? .null,
            "cancelledUnshippedQty": Int32(cancelled).map { .number(Double($0)) } ?? .null,
            "warehouseId": warehouseId.map(JSONValue.string) ?? .null,
            "shipments": .array(selected.filter { !$0.neverShipped }.compactMap { $0.value(fallback: commonEvidence) }),
            "neverShippedSources": .array(selected.filter(\.neverShipped).compactMap { $0.value(fallback: commonEvidence) })
        ]
        if commonEvidence == nil {
            data["purchaseOrderId"] = .string(order)
            data["expectedVersion"] = .number(Double(version))
        }
        if !target.isEmpty { data["targetLineId"] = .string(target) }
        else if let reference = reference.nilIfBlank { data["obligationReference"] = .string(reference) }
        return data
    }
}

struct MappingSelection: Identifiable {
    enum Mode { case line, contract, container(String, String) }
    let id = UUID()
    let mode: Mode
    let lines: [LegacyContractLine]
}

struct ContractMappingSheet: View {
    typealias MappingPayload = ContractMappingDraft.MappingPayload
    let report: ContractGapReport
    let selection: MappingSelection
    let completed: () -> Void
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss
    @State private var drafts: [ContractMappingDraft] = []
    @State private var sharedEvidence = ""
    @State private var reviewed: MappingPayload?
    @State private var preview: MappingPreview?
    @State private var pending: (String, MappingPayload)?
    @State private var working = false
    @State private var problem: String?
    @State private var stale = false
    @State private var confirming = false
    @State private var session: AppSessionIdentity?

    private var version: Int { report.expectedPurchaseOrderVersion }
    private var order: String { report.purchaseOrderId }
    private var batch: Bool { if case .line = selection.mode { return false }; return true }
    private var cabinet: String? { if case .container(let id, _) = selection.mode { return id }; return nil }
    private var allowed: Bool { auth.user?.isAdmin == true && auth.user?.isDemo != true && session?.isCurrent(auth) == true }

    private var payload: MappingPayload? {
        guard !drafts.isEmpty else { return nil }
        if !batch { return drafts.first?.body(order: order, version: version) }
        guard let note = sharedEvidence.nilIfBlank, note.count <= 4000 else { return nil }
        let mappings = drafts.compactMap { $0.body(order: order, version: version, commonEvidence: note) }
        guard mappings.count == drafts.count else { return nil }
        var data: MappingPayload = ["expectedVersion": .number(Double(version)), "sourceEvidence": .string(note),
                          "mappings": .array(mappings.map(JSONValue.object))]
        if case .container(let id, let stamp) = selection.mode {
            data["containerId"] = .string(id)
            data["expectedContainerUpdatedAt"] = .string(stamp)
        }
        return data
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(report.order.ref) {
                    Text(i18n.plan("Review recorded shipments and receipts. Mapping does not change physical receipts.",
                                   "核实已记录的发货和收货数量，关联不会更改实际收货记录。"))
                    if batch {
                        TextField(i18n.plan("Shared evidence for all selected sources", "所选来源的共同凭证"),
                                  text: $sharedEvidence, axis: .vertical)
                    }
                }.disabled(working || pending != nil || stale)
                ForEach($drafts) { $draft in
                    mappingFields($draft).disabled(working || pending != nil || stale)
                }
                Section {
                    if working { ProgressView() }
                    if let problem { InlineErrorText(message: problem) }
                    if stale {
                        Button(i18n.plan("Reload order", "重新加载订单"), action: completed)
                    } else if let pending {
                        Button(i18n.plan("Retry same request", "重试相同请求")) { Task { await send(pending.0) } }
                    } else if batch {
                        Button(i18n.plan("Review batch", "复核整批")) { confirming = true }.disabled(payload == nil)
                    } else {
                        Button(i18n.plan("Save mapping draft", "保存关联草稿")) { Task { await send("draft") } }
                            .disabled(payload == nil)
                        Button(i18n.plan("Preview mapping", "预览关联")) { Task { await send("preview") } }
                            .disabled(payload == nil)
                        if let preview, reviewed == payload {
                            previewFields(preview)
                            if preview.approves(order: order, version: version) {
                                Button(i18n.plan("Apply reviewed mapping", "应用已核实的关联")) { confirming = true }
                            }
                        }
                    }
                }.disabled(working || !allowed)
            }
            .navigationTitle(i18n.plan("Match contract quantities", "关联合同数量"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(i18n.t("common.cancel")) {
                        if pending != nil || stale { completed() } else { dismiss() }
                    }.disabled(working)
                }
            }
            .interactiveDismissDisabled(working || pending != nil || stale)
            .confirmationDialog(i18n.plan("Apply these reviewed quantities?", "应用已核实的数量？"),
                                isPresented: $confirming, titleVisibility: .visible) {
                Button(i18n.plan("Confirm and apply", "确认并应用")) {
                    Task { await send(batch ? (cabinet == nil ? "contract" : "cabinet") : "") }
                }
            } message: {
                Text(report.order.ref + " · " + drafts.map { $0.line.skuLabel }.joined(separator: ", "))
            }
        }
        .onAppear {
            guard session == nil else { return }
            session = AppSessionIdentity(auth)
            drafts = selection.lines.map {
                ContractMappingDraft(line: $0, targets: report.recordedLines ?? [], container: cabinet)
            }
        }
    }

    private func mappingFields(_ draft: Binding<ContractMappingDraft>) -> some View {
        let row = draft.wrappedValue
        return Section(row.line.skuLabel) {
            if !batch && !row.targets.isEmpty {
                Picker(i18n.plan("Contract line", "合同行"), selection: Binding(get: { row.target }, set: { target in
                    draft.wrappedValue = ContractMappingDraft(line: row.line, targets: row.targets, target: target)
                })) {
                    Text(i18n.plan("New contract line", "新合同行")).tag("")
                    ForEach(row.targets, id: \.lineId) { target in
                        Text([target.obligationReference, target.warehouseLabel, target.lineId].compactMap { $0 }.joined(separator: " · ")).tag(target.lineId)
                    }
                }
            }
            if row.target.isEmpty {
                TextField(i18n.plan("Obligation reference", "履约编号"), text: draft.reference)
            }
            TextField(i18n.plan("Total contracted", "合同总量"), text: draft.total)
                .keyboardType(.numberPad).disabled(!row.target.isEmpty)
            TextField(i18n.plan("Cancelled before shipping", "发货前取消量"), text: draft.cancelled)
                .keyboardType(.numberPad).disabled(!row.target.isEmpty)
            TextField(i18n.plan("Line evidence", "合同行凭证"), text: draft.evidence, axis: .vertical)
            ForEach(draft.rows) { $source in
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(source.label, isOn: $source.included)
                    if source.included {
                        if source.neverShipped {
                            Text(i18n.plan("Never shipped", "未发货"))
                        } else {
                            Text(i18n.plan("Shipped / received", "已发货 / 已收货") + " · \(source.shipped) / \(source.received)")
                            TextField(i18n.plan("Ship date (YYYY-MM-DD)", "发货日 (YYYY-MM-DD)"), text: $source.sentDay)
                            if source.received > 0 {
                                TextField(i18n.plan("Receipt date (YYYY-MM-DD)", "收货日 (YYYY-MM-DD)"), text: $source.receivedDay)
                                    .disabled(source.lockedReceipt)
                            }
                        }
                        TextField(i18n.plan("Source evidence", "来源凭证"), text: $source.evidence, axis: .vertical)
                    }
                }
            }
        }
    }

    @ViewBuilder private func previewFields(_ preview: MappingPreview) -> some View {
        if let values = preview.quantities {
            Text(i18n.plan("Shipped / received", "已发货 / 已收货") + " · \(values.S ?? 0) / \(values.R ?? 0)")
            if let unshipped = values.U {
                LabeledContent(i18n.plan("Unshipped", "未发货"), value: String(unshipped))
            }
        }
        ForEach(preview.errors.indices, id: \.self) { InlineErrorText(message: preview.errors[$0]) }
        ForEach(preview.unknownDates.indices, id: \.self) {
            Text(preview.unknownDates[$0].field + " · " + preview.unknownDates[$0].containerLineId)
                .foregroundStyle(Theme.warning)
        }
    }

    private func send(_ action: String) async {
        guard allowed, let session, !working, !stale, var data = pending?.1 ?? payload else { return }
        if action.isEmpty && pending == nil {
            guard reviewed == data, preview?.approves(order: order, version: version) == true else { return }
        }
        if action != "preview" && pending == nil {
            data["idempotencyKey"] = .string(UUID().uuidString)
            pending = (action, data)
        }
        let path = [order, "quantity-ledger", "mapping"] + (action.isEmpty ? [] : [action])
        working = true
        problem = nil
        defer { working = false }
        do {
            if action == "preview" {
                preview = nil
                let result: MappingPreview = try await APIClient.shared.request("/purchase-orders", pathSegments: path,
                    method: "POST", body: data, expectedServerURL: session.server)
                guard allowed else { return }
                preview = result
                reviewed = data
            } else {
                let _: EmptyResponse = try await APIClient.shared.request("/purchase-orders", pathSegments: path,
                    method: "POST", body: data, expectedServerURL: session.server)
                guard allowed else { return }
                pending = nil
                completed()
            }
        } catch {
            guard allowed else { return }
            if let status = (error as? APIError)?.status, (400..<500).contains(status), status != 408 {
                pending = nil
                stale = status == 409 || status == 412
            }
            problem = pending == nil ? error.localizedDescription :
                i18n.plan("Result unknown. Retry sends the identical request.", "结果未知，重试将发送相同请求。")
        }
    }
}
