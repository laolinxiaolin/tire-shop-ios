import SwiftUI

extension PurchaseOrderListView {
    @MainActor func label(_ i18n: I18nStore) -> String {
        self == .ordered ? i18n.plan("Not shipped", "尚未发货") : i18n.t(localizationKey)
    }

    /// Stage can reflect actual receipts even when the container's saved status
    /// still says ARRIVED. Never combine a completed stage with the pending view.
    func including(stage: String) -> Self {
        guard !stage.isEmpty, self != .all else { return self }
        if ["RECEIVED", "CANCELLED"].contains(stage) { return .history }
        if self == .ordered && ["DRAFT", "ORDERED"].contains(stage) { return .ordered }
        return .pending
    }
}

struct ContainerRegisterFilter: Equatable {
    let search: String?
    let view: PurchaseOrderListView
    let stage: String?
    let sortBy, sortOrder: String

    init(search: String, view: PurchaseOrderListView, stage: String, sortBy: String, sortOrder: String) {
        self.search = search.nilIfBlank
        self.view = view.including(stage: stage)
        self.stage = stage.nilIfBlank
        self.sortBy = sortBy.nilIfBlank ?? "execution"
        self.sortOrder = self.sortBy == "execution" ? "asc" : sortOrder
    }

    var parameters: [String: Any?] {
        ["q": search, "view": view.rawValue, "stage": stage, "sortBy": sortBy, "sortOrder": sortOrder]
    }
}

struct ContainerLogistics: Codable, Equatable {
    let containerId, containerRef, stage, view, nextDate, nextDateNode, missingDateField: String?
    let overdue, arrivalNeedsReview, portEtaNeedsReview: Bool?
    let overdueNode: String?
    let remainingQty, historicalPortDelayDays: Int?
}

struct PurchaseExecution: Codable, Equatable {
    let stage, contractDate, portEtaDate, nextArrivalDate, nextArrivalNode: String?
    let overdue, quantityUnknown, quantityAnomaly: Bool?
    let overdueNodes: [String]?
    let missingDateCount, unplannedQty, receivedQty, saleableQty, qcQty, damagedQty: Int?
    let logisticsSources: [ContainerLogistics]?

    var currentOverdueNodes: [String] {
        guard overdue == true else { return [] }
        if let overdueNodes, !overdueNodes.isEmpty { return overdueNodes }
        return [nextArrivalNode ?? ""]
    }
}

private extension I18nStore {
    func arrivalNode(_ node: String?) -> String {
        node == "WAREHOUSE_ARRIVAL" ? plan("Warehouse arrival", "到仓日期") : plan("Port arrival", "到港日期")
    }

    func overdueMessage(_ node: String?) -> String {
        switch node {
        case "WAREHOUSE_ARRIVAL": return plan("Warehouse arrival overdue", "到仓逾期")
        case "PORT_ARRIVAL": return plan("Port arrival overdue", "到港逾期")
        default: return plan("Arrival overdue", "到货逾期")
        }
    }
}

struct ContainerLogisticsSummary: View {
    @EnvironmentObject private var i18n: I18nStore
    let value: ContainerLogistics

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if value.view != "history" {
                if let day = value.nextDate {
                    Text(i18n.arrivalNode(value.nextDateNode) + " · " + day)
                } else if let missing = value.missingDateField {
                    Label(missing == "expectedWarehouseArrivalDate"
                          ? i18n.plan("Add warehouse arrival date", "补充到仓日期")
                          : i18n.plan("Add port arrival date", "补充到港日期"), systemImage: "calendar.badge.exclamationmark")
                        .foregroundStyle(Theme.warning)
                }
                if let qty = value.remainingQty {
                    Text(i18n.plan("\(qty) left to receive", "待收货 \(qty) 条")).monospacedDigit()
                }
            }
            if value.overdue == true {
                Label(i18n.overdueMessage(value.overdueNode), systemImage: "clock.badge.exclamationmark")
                    .foregroundStyle(Theme.danger)
            }
            if value.arrivalNeedsReview == true {
                Text(i18n.plan("Verify actual port arrival", "核实实际到港日期")).foregroundStyle(Theme.warning)
            } else if let days = value.historicalPortDelayDays, days > 0 {
                Text(i18n.plan("Past port delay · \(days) days", "历史到港延误 \(days) 天")).foregroundStyle(Theme.muted)
            }
            if value.portEtaNeedsReview == true {
                Text(i18n.plan("Verify planned port arrival", "核实预计到港日期")).foregroundStyle(Theme.warning)
            }
        }.font(.caption)
    }
}

struct PurchaseExecutionSummary: View {
    @EnvironmentObject private var i18n: I18nStore
    let value: PurchaseExecution
    var detailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let date = value.contractDate {
                Text(i18n.plan("Contract date", "合同日期") + " · " + date)
            }
            if let eta = value.portEtaDate, value.nextArrivalNode != "PORT_ARRIVAL" || value.nextArrivalDate != eta {
                Text(i18n.plan("Port ETA", "预计到港日期") + " · " + eta)
            }
            if let date = value.nextArrivalDate {
                Text(i18n.arrivalNode(value.nextArrivalNode) + " · " + date)
            } else if value.stage == "RECEIVED_BALANCE_UNVERIFIED" {
                Text(i18n.plan("Received · balance unverified", "已收货 · 余额待核实")).foregroundStyle(Theme.warning)
            }
            ForEach(value.currentOverdueNodes, id: \.self) { node in
                Label(i18n.overdueMessage(node), systemImage: "clock.badge.exclamationmark").foregroundStyle(Theme.danger)
            }
            if let missing = value.missingDateCount, missing > 0 {
                Text(i18n.plan("\(missing) missing dates", "缺少 \(missing) 个日期")).foregroundStyle(Theme.warning)
            }
            if value.quantityAnomaly == true || value.quantityUnknown == true {
                Text(i18n.plan("Verify contract quantities", "核实合同数量")).foregroundStyle(Theme.warning)
            }
            if let qty = value.unplannedQty, qty > 0 {
                Text(i18n.plan("\(qty) unplanned", "未安排 \(qty) 条")).foregroundStyle(Theme.warning)
            }
            if detailed {
                if let qty = value.receivedQty { LabeledContent(i18n.plan("Received", "已收货"), value: String(qty)) }
                if let qty = value.saleableQty { LabeledContent(i18n.plan("Saleable", "可售"), value: String(qty)) }
                if let qty = value.qcQty { LabeledContent(i18n.plan("Quality control", "质检"), value: String(qty)) }
                if let qty = value.damagedQty { LabeledContent(i18n.plan("Damaged", "损坏"), value: String(qty)) }
            }
        }.font(detailed ? .subheadline : .caption).monospacedDigit()
    }
}

struct ContainerCancellation: Codable, Equatable {
    struct Detail: Codable, Equatable { let reason: String? }
    struct Operator: Codable, Equatable { let fullName: String? }
    let data: Detail?
    let user: Operator?
    let createdAt: String?
}

struct ContainerCancellationTarget: Identifiable {
    let id, ref, reviewedAt: String

    init?(id: String, ref: String?, status: String, arrivedAt: String?, receivedAt: String?, updatedAt: String?) {
        guard ["DRAFT", "ORDERED"].contains(status), arrivedAt == nil, receivedAt == nil,
              let updatedAt = updatedAt?.nilIfBlank else { return nil }
        self.id = id
        self.ref = ref ?? id
        self.reviewedAt = updatedAt
    }

    static func reason(_ input: String) -> String? {
        guard let text = input.nilIfBlank, text.utf16.count <= 1000 else { return nil }
        return text
    }
}

struct ContainerCancellationSheet: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss
    let target: ContainerCancellationTarget
    let onSaved: (Container) -> Void
    @State private var reason = ""
    @State private var error: String?
    @State private var busy = false
    @State private var confirming = false

    private var title: String { i18n.plan("Cancel container", "取消货柜") }
    private var canSubmit: Bool {
        auth.has("purchasing.manage") && auth.user?.isDemo != true && !busy &&
            ContainerCancellationTarget.reason(reason) != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(target.ref).font(.headline)
                    TextField(i18n.plan("Reason for cancellation", "取消原因"), text: $reason, axis: .vertical)
                        .lineLimit(3...6)
                    if reason.utf16.count > 1000 {
                        Text(i18n.plan("Use at most 1,000 characters.", "限 1000 个字符。")).foregroundStyle(Theme.danger)
                    }
                } footer: {
                    Text(i18n.plan("The cancellation and reason will be recorded in the audit log.",
                                   "取消操作和原因将记入审计日志。"))
                }
                if let error { InlineErrorText(message: error) }
                if busy { ProgressView() }
                Button(title, role: .destructive) { confirming = true }.disabled(!canSubmit)
            }
            .disabled(busy)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(busy)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(i18n.plan("Keep", "保留")) { dismiss() }.disabled(busy)
                }
            }
            .confirmationDialog(i18n.plan("Cancel \(target.ref)?", "取消 \(target.ref)？"),
                                isPresented: $confirming, titleVisibility: .visible) {
                Button(title, role: .destructive) { Task { await submit() } }
            }
        }
    }

    @MainActor private func submit() async {
        guard canSubmit, let reason = ContainerCancellationTarget.reason(reason) else { return }
        let session = AppSessionIdentity(auth)
        busy = true
        defer { busy = false }
        do {
            let result = try await ContainersAPI().cancel(id: target.id, expectedContainerUpdatedAt: target.reviewedAt,
                                                          reason: reason, server: session.server)
            guard session.isCurrent(auth), !Task.isCancelled else { return }
            guard result.id == target.id, result.status == "CANCELLED" else { throw URLError(.cannotParseResponse) }
            onSaved(result)
        } catch {
            if session.isCurrent(auth) { self.error = error.localizedDescription }
        }
    }
}

/// Freeze both review tokens while the operator checks how the saved packing
/// quantities change each contract line. Group repeated bindings before adding.
struct ContainerShipmentReview: Identifiable {
    struct Row: Identifiable {
        let id, label: String
        let shipped, delta: Int
        let unshipped: Int?
    }
    let id = UUID()
    let containerId, updatedAt: String
    let version: Int
    let rows: [Row]

    init?(container: Container, ledger: PurchaseContractLedger) {
        guard container.status == "ORDERED", let updatedAt = container.updatedAt?.nilIfBlank, ledger.version > 0 else { return nil }
        let grouped = Dictionary(grouping: container.lines.filter { $0.contractLineId != nil }, by: { $0.contractLineId ?? "" })
        var result: [Row] = []
        for id in grouped.keys.sorted() {
            guard let sources = grouped[id], let line = ledger.lines.first(where: { $0.id == id }),
                  let shipped = line.quantities.S, (0...Int(Int32.max)).contains(shipped),
                  sources.allSatisfy({ $0.qty > 0 && $0.qty <= Int32.max && $0.skuId == line.skuId }) else { return nil }
            let delta = sources.reduce(0) { $0 + $1.qty }
            if let remaining = line.quantities.U, remaining < delta { return nil }
            result.append(Row(id: id, label: line.skuLabel, shipped: shipped, delta: delta, unshipped: line.quantities.U))
        }
        guard !result.isEmpty else { return nil }
        containerId = container.id
        self.updatedAt = updatedAt
        version = ledger.version
        rows = result
    }
}

struct ShipmentReviewSheet: View {
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss
    let review: ContainerShipmentReview
    let onConfirm: () -> Void

    var body: some View {
        NavigationStack {
            List {
                ForEach(review.rows) { row in
                    Section(row.label) {
                        LabeledContent(i18n.plan("Shipping now", "本次发货"), value: String(row.delta))
                        LabeledContent(i18n.plan("Shipped", "已发货"), value: "\(row.shipped) → \(row.shipped + row.delta)")
                        LabeledContent(i18n.plan("Not shipped", "尚未发货"),
                                       value: row.unshipped.map { "\($0) → \($0 - row.delta)" } ?? "—")
                    }
                }
                Button(i18n.plan("Confirm shipment", "确认发货"), action: onConfirm)
            }
            .navigationTitle(i18n.plan("Review shipment", "复核发货"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(i18n.t("common.cancel")) { dismiss() }
                }
            }
        }
    }
}
