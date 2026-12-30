import SwiftUI

/// Shared by an unsaved editor and the read-only draft shown to a dispatcher.
struct TransferDispatchSection: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.scenePhase) private var phase
    let route: TransferRoute
    let total: Int
    let enabled: Bool
    @Binding var busy: Bool
    let submit: (_ immediate: Bool) async -> Void

    @State private var ready: TransferReadiness?
    @State private var error: String?
    @State private var confirming = false
    @State private var generation = 0

    var body: some View {
        Section {
            if let error { InlineErrorText(message: error) }
            switch ready {
            case .ready(let immediate):
                Text(hint(immediate))
                    .font(.subheadline)
                    .foregroundStyle(Theme.muted)
                Button {
                    confirming = true
                } label: {
                    Label(action(immediate), systemImage: immediate ? "arrow.left.arrow.right" : "shippingbox")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!enabled || total <= 0 || busy)
                .alert(action(immediate), isPresented: $confirming) {
                    Button(i18n.t("common.cancel"), role: .cancel) {}
                    Button(action(immediate)) { Task { await confirm(immediate) } }
                } message: {
                    Text("\(route.from) → \(route.to) · \(total.formatted())\n" + hint(immediate))
                }
            case .blockedByFET:
                InlineErrorText(message: i18n.shop(
                    "FET-tracked tires cannot travel in transit. Remove them or ask Finance to review this transfer.",
                    "有联邦消费税记录的轮胎暂不能在途调拨。请移除此类轮胎或联系财务。"))
            case .missingAccounts:
                InlineErrorText(message: i18n.shop("Ask an administrator to finish configuring both warehouse accounts.",
                                                  "请联系管理员完成两个仓库的科目配置。"))
            case nil:
                if error == nil {
                    ProgressView(i18n.shop("Checking route…", "正在检查路线…"))
                }
            }
            if let ready, case .ready = ready {
                EmptyView()
            } else if ready != nil || error != nil {
                Button(i18n.shop("Check again", "重新检查")) { Task { await check() } }.disabled(busy)
            }
        }
        .task(id: route) { await check() }
        .onChange(of: phase) { _, value in
            if value == .active, !busy { Task { await check() } }
        }
    }

    private func action(_ immediate: Bool) -> String {
        if !auth.has("transfers.post") { return i18n.shop("Request approval", "申请审批") }
        return immediate ? i18n.shop("Transfer now", "立即调拨") : i18n.shop("Dispatch", "发货")
    }

    private func hint(_ immediate: Bool) -> String {
        if immediate {
            return i18n.shop("Posting moves stock between warehouses immediately. No receipt is needed.",
                             "过账后库存立即转入目标仓库，无需另行收货。")
        }
        return i18n.shop("Dispatch takes stock out of \(route.from). It stays in transit until \(route.to) records a receipt.",
                         "发货后库存从 \(route.from) 扣除，直至 \(route.to) 登记收货前均为在途。")
    }

    @MainActor private func check() async {
        guard !busy else { return }
        generation += 1
        let request = generation
        let session = AppSessionIdentity(auth)
        ready = nil
        error = nil
        confirming = false
        do {
            let result = try await TransfersAPI().readiness(for: route)
            guard request == generation, session.isCurrent(auth), !Task.isCancelled else { return }
            ready = result
        } catch {
            guard request == generation, session.isCurrent(auth), !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    @MainActor private func confirm(_ immediate: Bool) async {
        guard enabled, !busy, ready == .ready(immediate: immediate), auth.canActOrRequest("transfers.post") else { return }
        let session = AppSessionIdentity(auth)
        busy = true
        defer { busy = false }
        error = nil
        do {
            // Revalidate before writing the draft. A warehouse mapping may have
            // changed between the preview and confirmation, even without an edit.
            let latest = try await TransfersAPI().readiness(for: route)
            guard session.isCurrent(auth), !Task.isCancelled else { return }
            guard latest == .ready(immediate: immediate) else {
                ready = latest
                self.error = i18n.shop("The route changed. Review it before continuing.", "调拨路线已变更，请重新确认。")
                return
            }
            await submit(immediate)
        } catch {
            guard session.isCurrent(auth), !Task.isCancelled else { return }
            ready = nil
            self.error = error.localizedDescription
        }
    }
}

struct TransferReceiptSheet: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss
    let transfer: StockTransfer
    let shortage: Bool
    let onSaved: (StockTransfer) -> Void

    @State private var quantities: [String: String] = [:]
    @State private var explanation = ""
    @State private var busy = false
    @State private var error: String?
    @State private var pending: TransferReceipt?

    private var action: String {
        shortage ? i18n.shop("Record shortage", "登记短缺") : i18n.shop("Receive stock", "登记收货")
    }

    private var request: TransferReceipt? {
        TransferReceipt(transfer: transfer, rights: .current(auth), quantities: quantities,
                        shortage: shortage, explanation: explanation)
    }

    private var remaining: [StockTransferLine] { transfer.lines.filter { ($0.outstanding ?? 0) > 0 } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent(transfer.ref ?? transfer.id, value: "\(transfer.fromLocation) → \(transfer.toLocation)")
                    Text(shortage
                        ? i18n.shop("These units will close as missing without adding stock at the destination.",
                                    "这些数量将计为短缺，不增加目标仓库库存。")
                        : i18n.shop("Enter only the units in this delivery. Other units will stay in transit.",
                                    "仅输入本次收到的数量，其他轮胎将继续保留在途状态。"))
                        .font(.footnote).foregroundStyle(Theme.muted)
                    Button(i18n.shop("Fill all remaining quantities", "填入全部剩余数量")) {
                        for line in remaining { quantities[line.skuId] = String(line.outstanding ?? 0) }
                    }
                }
                Section(i18n.shop("Outstanding tires", "待收轮胎")) {
                    ForEach(remaining) { line in
                        let due = line.outstanding ?? 0
                        VStack(alignment: .leading, spacing: Theme.Space.sm) {
                            Text(line.sku.sku).font(.headline)
                            Text("\(line.sku.brand) \(line.sku.model) · \(line.sku.size)").font(.subheadline)
                            AdaptiveStack {
                                Text(i18n.shop("\(due) outstanding", "待收 \(due) 条"))
                                    .foregroundStyle(Theme.muted)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                TextField("0", text: Binding(get: { quantities[line.skuId] ?? "" },
                                                             set: { quantities[line.skuId] = $0 }))
                                    .accessibilityLabel("\(line.sku.sku) · \(action)")
                                    .keyboardType(.numberPad)
                                    .textFieldStyle(.roundedBorder)
                                    .multilineTextAlignment(.trailing)
                                    .frame(maxWidth: 125)
                            }
                            if let raw = quantities[line.skuId]?.nilIfBlank,
                               Int(raw).map({ (0...due).contains($0) && raw.utf8.allSatisfy { (48...57).contains($0) } }) != true {
                                InlineErrorText(message: i18n.shop("Enter a whole number from 0 to \(due).", "请输入 0 至 \(due) 的整数。"))
                            }
                        }
                    }
                }
                if shortage {
                    Section(i18n.shop("Reason for shortage", "短缺原因")) {
                        TextField(i18n.shop("Required", "必填"), text: $explanation, axis: .vertical).lineLimit(2...5)
                        if explanation.utf16.count > 500 {
                            InlineErrorText(message: i18n.shop("Limit the reason to 500 characters.", "原因不能超过 500 个字符。"))
                        }
                    }
                }
                Section {
                    if let error { InlineErrorText(message: error) }
                    Button(role: shortage ? .destructive : nil) { pending = request } label: {
                        if busy { ProgressView() }
                        else { Text(action + (request.map { " · \($0.total.formatted())" } ?? "")) }
                    }
                    .disabled(request == nil)
                }
            }
            .disabled(busy)
            .navigationTitle(action)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(i18n.t("common.cancel")) { dismiss() }.disabled(busy)
                }
            }
            .interactiveDismissDisabled(busy)
            .alert(action, isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { entry in
                Button(i18n.t("common.cancel"), role: .cancel) {}
                Button(action, role: shortage ? .destructive : nil) { Task { await submit(entry) } }
            } message: { entry in
                Text(shortage
                     ? i18n.shop("Close \(entry.total) missing tires at \(transfer.toLocation)?", "确认 \(transfer.toLocation) 短缺 \(entry.total) 条轮胎？")
                     : i18n.shop("Receive \(entry.total) tires at \(transfer.toLocation)?", "确认 \(transfer.toLocation) 收到 \(entry.total) 条轮胎？"))
            }
        }
    }

    @MainActor private func submit(_ entry: TransferReceipt) async {
        guard !busy, request == entry else { return }
        let session = AppSessionIdentity(auth)
        error = nil
        busy = true
        defer { busy = false }
        do {
            let response = try await TransfersAPI().receive(id: transfer.id, receipt: entry, server: session.server)
            guard session.isCurrent(auth), !Task.isCancelled else { return }
            guard entry.matches(response, after: transfer) else { throw URLError(.cannotParseResponse) }
            onSaved(response)
            dismiss()
        } catch {
            guard session.isCurrent(auth), !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }
}

struct TransferApprovalSection: View {
    let request: ApprovalRequest
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore

    var body: some View {
        let rights = TransferRights.current(auth)
        let snapshot = TransferApprovalSnapshot(request.payload, rights: rights)
        Section(i18n.shop("Transfer submitted for approval", "调拨审批快照")) {
            if let ref = snapshot.reference { LabeledContent(i18n.shop("Reference", "编号"), value: ref) }
            if let date = snapshot.updatedAt {
                LabeledContent(i18n.shop("Draft updated", "草稿更新时间"), value: AppFormat.dateTime(date))
            }
            if let route = snapshot.route { LabeledContent(i18n.shop("Route", "路线"), value: route) }
            if let immediate = snapshot.immediate {
                LabeledContent(i18n.shop("Stock movement", "库存流转"), value: immediate
                               ? i18n.shop("Immediate transfer", "立即调拨")
                               : i18n.shop("Dispatch and receive", "先发货后收货"))
            }
            if let units = snapshot.units { LabeledContent(i18n.shop("Tires", "轮胎"), value: units.formatted()) }
            if let lines = snapshot.lines { Text(lines).font(.subheadline.monospaced()) }
            if let freight = snapshot.freight {
                LabeledContent(i18n.shop("Freight", "运费"), value: AppFormat.money(freight.amount))
                if let vendor = freight.vendor {
                    LabeledContent(i18n.shop("Trucking vendor", "承运商"), value: vendor)
                }
                if let due = freight.dueAt {
                    LabeledContent(i18n.shop("Due", "到期日"), value: TransferTerms.day(due))
                }
                if let spread = freight.spread {
                    LabeledContent(i18n.shop("Spread", "分摊方式"), value: transferSpreadLabel(spread, using: i18n))
                }
            } else {
                Label(i18n.shop("Freight is unavailable in this request. Verify the terms with head office before approval.",
                                "此审批记录未显示运费，审批前请与总部核对运费条款。"), systemImage: "info.circle")
                    .foregroundStyle(Theme.muted).font(.subheadline)
            }
            if rights.view, let id = request.entityId?.nilIfBlank {
                NavigationLink {
                    StockTransferDetailNativeView(id: id)
                } label: {
                    Label(i18n.shop("Open transfer", "查看调拨记录"), systemImage: "doc.text")
                }
            }
        }
    }
}
