import SwiftUI

extension Notification.Name {
    static let returnDraftDidChange = Notification.Name("tireShop.returnDraftDidChange")
}

extension AuthStore {
    var canReviewReturnSupplier: Bool { !isLocal && has("purchasing.view") }
}

extension ReturnRecord {
    var reviewBlock: String? {
        if let draftBlock { return draftBlock }
        if type == "EXCHANGE", replacementSale == nil { return "HANDOFF" }
        if let replacementSale {
            if lines.isEmpty { return "MISSING_LINES" }
            // Legacy responses have neither a pending flag nor replacement details.
            if pendingApproval != nil || replacementSale.lines != nil {
                guard let outgoing = replacementSale.lines, !outgoing.isEmpty,
                      Set(outgoing.map(\.id)).count == outgoing.count else { return "MISSING_LINES" }
            }
        }
        return nil
    }

    func rebuildInput(prices: [ReplacementLine], choices: [String: Bool], canOverride: Bool) -> RebuildReturnInput? {
        guard status == "DRAFT", pendingApproval != true, draftBlock == "REVIEW_PRICES",
              let replacementSale, replacementSale.status == "DRAFT",
              let outgoing = replacementSale.lines, !outgoing.isEmpty else { return nil }
        let unknown = type == "EXCHANGE" ? outgoing.filter { $0.priceSource == nil } : []
        guard Set(unknown.map(\.id)) == Set(prices.map(\.id)), unknown.count == prices.count else { return nil }
        var decisions = [RebuildReturnInput.Decision]()
        for row in prices {
            guard let keep = choices[row.id], !keep || canOverride,
                  let proposed = row.proposedUnitPrice, ReturnOptions.amount(proposed) != nil,
                  let price = ReturnOptions.amount(row.unitPrice),
                  unknown.contains(where: { $0.id == row.id && $0.qty == row.qty && $0.sku == row.sku &&
                      ReturnOptions.amount($0.unitPrice) == price }) else { return nil }
            decisions.append(.init(lineId: row.id, unitPrice: price, keep: keep))
        }
        return .init(reviewedPrices: decisions)
    }
}

enum ReturnSettlement: String, CaseIterable {
    case standard, even, collect, invoice, refund, credit
}

/// Always settle from the saved draft. Decimal arithmetic keeps one-cent
/// exchanges from being rounded differently depending on the payment method.
struct ReturnDraftSettlement {
    let net: Decimal
    let modes: [ReturnSettlement]

    init?(record: ReturnRecord) {
        guard Self.validIdentity(record), record.status == "DRAFT",
              record.pendingApproval != true, record.reviewBlock == nil,
              let delivery = Self.amount(record.deliveryFeeRefund ?? "0"),
              !record.lines.isEmpty || (record.type == "RETURN" && delivery > 0),
              let refund = Self.amount(record.refundTotal) else { return nil }
        if record.type == "EXCHANGE" {
            guard record.refundMethod == "STORE_CREDIT", let sale = record.replacementSale,
                  sale.status == "DRAFT", let replacement = Self.amount(sale.total) else { return nil }
            net = replacement - refund
            if net > 0 { modes = [.collect, .invoice] }
            else if net < 0 { modes = [.refund, .credit] }
            else { modes = [.even] }
        } else {
            guard ["RETURN", "WARRANTY"].contains(record.type) else { return nil }
            net = 0
            modes = [.standard]
        }
    }

    private static func amount(_ text: String) -> Decimal? {
        guard text.range(of: #"^[0-9]+([.][0-9]+)?$"#, options: .regularExpression) != nil,
              var value = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, 2, .plain)
        return value == rounded ? rounded : nil
    }

    var amount: Double { abs(NSDecimalNumber(decimal: net).doubleValue) }

    func eligible(_ methods: [PaymentMethod], for mode: ReturnSettlement) -> [PaymentMethod] {
        guard modes.contains(mode), [.collect, .refund].contains(mode) else { return [] }
        return methods.filter {
            $0.isActive && $0.processor?.nilIfBlank == nil && (mode != .refund || ($0.canRefund != false && $0.account.code != "2400"))
        }
    }

    func input(mode: ReturnSettlement, methods: [PaymentMethod], selected: String, depositDay: String,
               reference: String = "", note: String = "") -> PostReturnInput? {
        guard modes.contains(mode) else { return nil }
        if mode != .collect && mode != .refund { return PostReturnInput(netPayment: nil, netRefund: nil) }
        guard let selected = eligible(methods, for: mode).first(where: { $0.id == selected }) else { return nil }
        if mode == .refund {
            return PostReturnInput(netPayment: nil, netRefund: .init(paymentMethodId: selected.id,
                                                                      reference: reference.nilIfBlank, note: note.nilIfBlank))
        }
        let check = selected.account.code == "1010"
        guard let rate = Double(selected.account.code == "2400" ? "0" : (selected.feeRate ?? "0")), rate.isFinite, rate >= 0 else { return nil }
        guard !check || CheckDates.isValid(depositDay) else { return nil }
        return PostReturnInput(netPayment: .init(paymentMethodId: selected.id, amount: amount,
            reference: reference.nilIfBlank, note: note.nilIfBlank, plannedDepositDate: check ? depositDay : nil, expectedFeeRate: rate), netRefund: nil)
    }

    static func validIdentity(_ record: ReturnRecord) -> Bool {
        record.id.nilIfBlank != nil && record.saleId.nilIfBlank != nil &&
        (record.sale == nil || record.sale?.id == record.saleId)
    }

    static func stillDraft(_ saved: ReturnRecord, comparedWith original: ReturnRecord) -> Bool {
        validIdentity(saved) && saved.status == "DRAFT" && saved == original
    }
}

struct ReturnDraftActions: View {
    let record: ReturnRecord
    @Binding var busy: Bool
    let onChange: (ReturnRecord) -> Void
    let onDeleted: () -> Void
    let onRebuilt: (ReturnRecord) -> Void

    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @State private var posting = false
    @State private var rebuilding = false
    @State private var deleting = false
    @State private var errorText: String?
    @State private var initial: AppSessionIdentity?

    private var editable: Bool {
        record.status == "DRAFT" && initial?.isCurrent(auth) == true && auth.has("returns.view") && auth.user?.isDemo != true
    }
    private var canDelete: Bool {
        editable && auth.has("returns.void") && record.pendingApproval != true && record.reviewBlock != "HANDOFF"
    }
    private var canPost: Bool {
        editable && auth.canActOrRequest("returns.post") && record.pendingApproval != true && record.reviewBlock == nil
            && (record.warrantyDisposition != "SUPPLIER_CLAIM" || auth.canReviewReturnSupplier)
    }

    var body: some View {
        Section {
            if let errorText { InlineErrorText(message: errorText) }
            if record.pendingApproval == true {
                Label(i18n.shop("Pending approval", "等待审批"), systemImage: "clock")
            } else if let block = record.reviewBlock {
                if block == "REVIEW_PRICES" {
                    Text(i18n.shop("Review the replacement prices before continuing.", "请先复核替换轮胎价格。"))
                    if auth.has("returns.void") && auth.has("returns.create") {
                        Button(i18n.shop("Review prices and rebuild", "复核价格并重建草稿")) { rebuilding = true }
                            .disabled(!canDelete || busy)
                    }
                } else if block == "SUPPLIER_CLAIM" {
                    Text(i18n.shop("Supplier access is required to review this claim.", "复核此索赔需要供应商访问权限。"))
                } else {
                    Text(i18n.shop("The replacement sale is unavailable or incomplete. Ask an authorized colleague to review it.", "替换销售单不可用或不完整，请联系有权限的同事复核。"))
                }
            } else if auth.canActOrRequest("returns.post") {
                Button { posting = true } label: {
                    Label(auth.has("returns.post") ? i18n.plan("Review and post", "复核并过账")
                        : i18n.shop("Review and request approval", "复核并提交审批"), systemImage: "checkmark.circle")
                }.disabled(!canPost || busy)
            }
            if auth.has("returns.void"), record.pendingApproval != true, record.reviewBlock != "HANDOFF" {
                Button(role: .destructive) { deleting = true } label: {
                    Label(i18n.plan("Delete draft", "删除草稿"), systemImage: "trash")
                }.disabled(!canDelete || busy)
            }
            if busy { ProgressView() }
        }
        .onAppear { if initial == nil { initial = AppSessionIdentity(auth) } }
        .confirmationDialog(i18n.plan("Delete this return draft?", "删除此退货草稿？"), isPresented: $deleting, titleVisibility: .visible) {
            Button(i18n.plan("Delete draft", "删除草稿"), role: .destructive) { Task { await delete() } }
            Button(i18n.plan("Cancel", "取消"), role: .cancel) {}
        } message: {
            Text((record.ref ?? record.id) + " · " + AppFormat.money(record.refundTotal))
        }
        .sheet(isPresented: $rebuilding) {
            ReturnRebuildSheet(record: record, busy: $busy) { fresh in
                rebuilding = false
                onRebuilt(fresh)
            }
        }
        .sheet(isPresented: $posting) {
            if canPost {
                ReturnPostingSheet(record: record, busy: $busy) { fresh, message in
                    posting = false
                    errorText = message
                    onChange(fresh)
                }
            }
        }
    }

    @MainActor private func delete() async {
        guard canDelete, !busy else { return }
        busy = true
        defer { busy = false }
        errorText = nil
        do {
            let fresh: ReturnRecord = try await APIClient.shared.request("/returns", pathSegments: [record.id],
                                                                         cachePolicy: .reloadIgnoringLocalCacheData)
            guard canDelete, !Task.isCancelled else { return }
            guard fresh.id == record.id, fresh.saleId == record.saleId, ReturnDraftSettlement.validIdentity(fresh) else {
                throw URLError(.badServerResponse)
            }
            guard ReturnDraftSettlement.stillDraft(fresh, comparedWith: record) else {
                errorText = i18n.plan("The return changed. Review the updated record.", "退货已变更，请复核最新记录。")
                onChange(fresh)
                return
            }
            let response: OkResponse = try await APIClient.shared.request("/returns", pathSegments: [record.id], method: "DELETE")
            guard initial?.isCurrent(auth) == true else { return }
            guard response.ok == true else { throw URLError(.badServerResponse) }
            NotificationCenter.default.post(name: .returnDraftDidChange, object: nil)
            onDeleted()
        } catch {
            guard initial?.isCurrent(auth) == true else { return }
            errorText = error.localizedDescription
            NotificationCenter.default.post(name: .returnDraftDidChange, object: nil)
        }
    }
}

private struct ReturnPostingSheet: View {
    let record: ReturnRecord
    @Binding var busy: Bool
    let finished: (ReturnRecord, String?) -> Void
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss
    @State private var methods = [PaymentMethod]()
    @State private var mode: ReturnSettlement = .standard
    @State private var tender = ""
    @State private var reference = ""
    @State private var note = ""
    @State private var deposit: Date?
    @State private var errorText: String?
    @State private var methodError: String?
    @State private var loading = false
    @State private var asking = false
    @State private var initial: AppSessionIdentity?

    private var allowed: Bool {
        initial?.isCurrent(auth) == true && auth.has("returns.view") && auth.canActOrRequest("returns.post")
            && auth.user?.isDemo != true && record.pendingApproval != true && record.reviewBlock == nil
            && (record.warrantyDisposition != "SUPPLIER_CLAIM" || auth.canReviewReturnSupplier)
    }
    private var actionLabel: String {
        auth.has("returns.post") ? i18n.plan("Post return", "退货过账") : i18n.shop("Request approval", "提交审批")
    }
    private var settlement: ReturnDraftSettlement? { ReturnDraftSettlement(record: record) }
    private var cashFlow: Bool { mode == .collect || mode == .refund }
    private var depositDay: String { deposit.map { CheckDates.string($0) } ?? "" }
    private var selected: PaymentMethod? { methods.first { $0.id == tender } }
    private var bodyInput: PostReturnInput? {
        settlement?.input(mode: mode, methods: methods, selected: tender, depositDay: depositDay, reference: reference, note: note)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(record.ref ?? record.id) {
                    LabeledContent(i18n.plan("Refund total", "退款总额"), value: AppFormat.money(record.refundTotal))
                    if let replacement = record.replacementSale {
                        LabeledContent(i18n.plan("Replacement sale", "换货销售"), value: AppFormat.money(replacement.total))
                    }
                }
                if !record.lines.isEmpty {
                    Section(i18n.shop("Returned tires", "退回轮胎")) {
                        ForEach(record.lines) { line in
                            VStack(alignment: .leading, spacing: 4) {
                                Text([line.sku?.sku ?? line.skuId, line.saleLine?.description].compactMap { $0 }.joined(separator: " · "))
                                Text("\(line.qty) × " + AppFormat.money(line.unitRefund) + " · " +
                                    (line.inventoryDisposition == "RESTOCK" ? i18n.shop("Restock", "重新入库") : i18n.shop("Scrap", "报废")))
                                    .font(.subheadline.monospacedDigit())
                            }
                        }
                    }
                }
                ReturnReviewSections(record: record)
                if let settlement {
                    if settlement.modes.count > 1 {
                        Section {
                            LabeledContent(settlement.net > 0 ? i18n.plan("Customer owes", "客户应付") : i18n.plan("Customer credit", "客户余额"),
                                           value: AppFormat.money(settlement.amount))
                            Picker(i18n.plan("Settlement", "结算方式"), selection: $mode) {
                                ForEach(settlement.modes, id: \.self) { choice in Text(label(choice)).tag(choice) }
                            }.pickerStyle(.inline)
                        }
                        if cashFlow { paymentFields(settlement) }
                    } else if mode == .even {
                        Text(label(.even))
                    }
                    Section {
                        if let errorText { InlineErrorText(message: errorText) }
                        if busy { ProgressView() }
                        Button(actionLabel) { asking = true }
                            .disabled(!allowed || busy || bodyInput == nil || (cashFlow && loading))
                    } footer: {
                        Text(i18n.plan("Posting updates inventory and accounting.", "过账将更新库存和会计记录。"))
                    }
                } else {
                    InlineErrorText(message: i18n.plan("This draft is incomplete. Check its lines, totals and replacement sale.", "草稿不完整，请核对明细、总额和换货销售。"))
                }
            }
            .disabled(busy)
            .interactiveDismissDisabled(busy)
            .navigationTitle(i18n.plan("Review return", "复核退货"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(i18n.plan("Cancel", "取消")) { dismiss() }.disabled(busy)
                }
            }
            .confirmationDialog(auth.has("returns.post") ? i18n.plan("Post this return?", "确认退货过账？") : i18n.shop("Submit this return for approval?", "提交此退货单审批？"), isPresented: $asking, titleVisibility: .visible) {
                Button(actionLabel) { Task { await post() } }
                Button(i18n.plan("Cancel", "取消"), role: .cancel) {}
            } message: {
                Text([label(mode), mode == .standard ? AppFormat.money(record.refundTotal) : AppFormat.money(settlement?.amount),
                      cashFlow ? selected?.name : nil, depositDay.nilIfBlank].compactMap { $0 }.joined(separator: " · "))
            }
            .onChange(of: mode) { tender = ""; deposit = nil; reference = ""; note = "" }
            .onChange(of: tender) { deposit = nil }
            .task {
                initial = AppSessionIdentity(auth)
                mode = settlement?.modes.first ?? .standard
                if settlement?.modes.count == 2 { await loadMethods() }
            }
        }
    }

    private func label(_ mode: ReturnSettlement) -> String {
        switch mode {
        case .collect: return i18n.plan("Collect now", "立即收款")
        case .invoice: return i18n.plan("Leave on invoice", "保留应收账款")
        case .refund: return i18n.plan("Refund now", "立即退款")
        case .credit: return i18n.plan("Keep store credit", "保留店铺余额")
        case .even: return i18n.plan("Even exchange", "等额换货")
        case .standard: return i18n.plan("Post saved return", "按草稿过账")
        }
    }

    @ViewBuilder private func paymentFields(_ settlement: ReturnDraftSettlement) -> some View {
        Section {
            if loading { ProgressView() }
            if let methodError {
                InlineErrorText(message: methodError)
                Button(i18n.plan("Reload payment methods", "重新加载付款方式")) { Task { await loadMethods() } }
            }
            let available = settlement.eligible(methods, for: mode)
            Picker(i18n.plan("Payment method", "付款方式"), selection: $tender) {
                Text(i18n.plan("Choose", "请选择")).tag("")
                ForEach(available) { item in Text(item.name).tag(item.id) }
            }
            if available.isEmpty && !loading {
                Text(i18n.plan("No eligible payment method.", "没有可用付款方式。")).foregroundStyle(Theme.warning)
            }
            if mode == .collect, let rate = bodyInput?.netPayment?.expectedFeeRate, rate > 0 {
                let fee = ManualTenderAmounts.surcharge(amount: String(settlement.amount), feeRate: String(rate))
                let amount = NSDecimalNumber(decimal: fee).doubleValue
                LabeledContent(i18n.shop("Surcharge", "手续费"), value: AppFormat.money(amount))
                LabeledContent(i18n.shop("Customer pays", "客户支付"), value: AppFormat.money(settlement.amount + amount))
            }
            if mode == .collect, selected?.account.code == "1010" {
                if let deposit {
                    DatePicker(i18n.plan("Planned deposit", "预计存款日"),
                               selection: Binding(get: { deposit }, set: { self.deposit = $0 }), displayedComponents: .date)
                        .environment(\.timeZone, ShopClock.timeZone)
                } else {
                    Button(i18n.plan("Set planned check deposit date", "设置支票预计存款日")) { deposit = Date() }
                }
            }
            TextField(i18n.plan("Reference (optional)", "参考号（选填）"), text: $reference)
            TextField(i18n.plan("Note (optional)", "备注（选填）"), text: $note, axis: .vertical)
        }
    }

    @MainActor private func loadMethods() async {
        guard allowed, !loading else { return }
        loading = true
        methodError = nil
        defer { loading = false }
        do {
            let items: [PaymentMethod] = try await APIClient.shared.request("/accounting/payment-methods", cachePolicy: .reloadIgnoringLocalCacheData)
            if allowed, !Task.isCancelled { methods = items }
        } catch { if allowed && !Task.isCancelled { methodError = error.localizedDescription } }
    }

    @MainActor private func post() async {
        guard allowed, !busy, let input = bodyInput else { return }
        busy = true
        defer { busy = false }
        errorText = nil
        var submitted = false
        do {
            if cashFlow {
                let items: [PaymentMethod] = try await APIClient.shared.request("/accounting/payment-methods", cachePolicy: .reloadIgnoringLocalCacheData)
                guard allowed, !Task.isCancelled else { return }
                let previous = selected
                methods = items
                guard selected == previous, bodyInput == input else {
                    errorText = i18n.plan("Payment method changed. Review it again.", "付款方式已变更，请重新核对。")
                    tender = ""
                    return
                }
            }
            let fresh: ReturnRecord = try await APIClient.shared.request("/returns", pathSegments: [record.id], cachePolicy: .reloadIgnoringLocalCacheData)
            guard allowed, !Task.isCancelled, bodyInput == input else { return }
            guard fresh.id == record.id, fresh.saleId == record.saleId, ReturnDraftSettlement.validIdentity(fresh) else { throw URLError(.badServerResponse) }
            guard ReturnDraftSettlement.stillDraft(fresh, comparedWith: record) else {
                finished(fresh, i18n.plan("The saved return changed. Review its current totals before posting.", "退货已变更，请重新核对最新总额后再过账。"))
                return
            }
            submitted = true
            guard let initial else { return }
            let result = try await ReturnsAPI().post(id: record.id, body: input, server: initial.server)
            guard initial.isCurrent(auth), auth.has("returns.view") else { return }
            switch result {
            case .approval:
                var pending = record
                pending.pendingApproval = true
                NotificationCenter.default.post(name: .returnDraftDidChange, object: nil)
                finished(pending, nil)
            case .immediate(let posted):
                guard posted.id == record.id, posted.saleId == record.saleId,
                      ReturnDraftSettlement.validIdentity(posted), posted.status == "POSTED" else { throw URLError(.badServerResponse) }
                complete(posted)
            }
        } catch {
            guard allowed else { return }
            if submitted {
                // Posting has no request ID. Recover a lost reply without reposting.
                let refreshed: ReturnRecord? = try? await APIClient.shared.request("/returns", pathSegments: [record.id],
                                                                                  cachePolicy: .reloadIgnoringLocalCacheData)
                guard allowed else { return }
                if let refreshed, refreshed.id == record.id, refreshed.saleId == record.saleId, ReturnDraftSettlement.validIdentity(refreshed), refreshed.status != "DRAFT" || refreshed.pendingApproval == true || refreshed.reviewBlock != nil {
                    complete(refreshed)
                    return
                }
            }
            errorText = error.localizedDescription
        }
    }

    @MainActor private func complete(_ value: ReturnRecord) {
        CheckRegisterEvents.changed()
        NotificationCenter.default.post(name: .returnDraftDidChange, object: nil)
        finished(value, nil)
    }
}

struct ReturnReviewSections: View {
    let record: ReturnRecord
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore

    var body: some View {
        if let disposition = record.warrantyDisposition {
            Section(i18n.shop("Warranty", "质保")) {
                if disposition == "SUPPLIER_CLAIM" {
                    Text(i18n.shop("Supplier claim", "向供应商索赔"))
                    if auth.canReviewReturnSupplier, let supplier = record.supplier {
                        Text(supplier.name + " · " + supplier.id)
                    }
                } else {
                    Text(i18n.shop("Write off", "核销"))
                }
            }
        }
        if let rows = record.replacementSale?.lines, !rows.isEmpty {
            Section(i18n.shop("Replacement tires", "替换轮胎")) {
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.sku + " · " + row.description).font(.headline)
                        Text("\(row.qty) × " + AppFormat.money(row.unitPrice)).monospacedDigit()
                        if row.priceSource == "OVERRIDE" {
                            Label(i18n.shop("Negotiated price", "协商价格"), systemImage: "tag")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}

private struct ReturnRebuildSheet: View {
    let record: ReturnRecord
    @Binding var busy: Bool
    let finished: (ReturnRecord) -> Void
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @State private var session: AppSessionIdentity?
    @State private var prices: [ReturnRecord.ReplacementLine]?
    @State private var choices: [String: Bool] = [:]
    @State private var errorMessage: String?
    @State private var confirm = false
    @State private var uncertain = false

    private var allowed: Bool {
        session?.isCurrent(auth) == true && auth.has("returns.view") && auth.has("returns.create")
            && auth.has("returns.void") && auth.user?.isDemo != true && !uncertain
    }

    private var input: RebuildReturnInput? {
        guard let prices, allowed else { return nil }
        return record.rebuildInput(prices: prices, choices: choices, canOverride: auth.has("sales.price.override"))
    }

    var body: some View {
        NavigationStack {
            Form {
                ReturnReviewSections(record: record)
                if let prices {
                    ForEach(prices) { line in
                        Section(line.sku + " · \(line.qty) × " + line.description) {
                            if let proposed = line.proposedUnitPrice {
                                Picker(i18n.shop("Price to use", "采用价格"), selection: Binding<Bool?>(
                                    get: { choices[line.id] }, set: { choices[line.id] = $0 }
                                )) {
                                    Text(i18n.shop("Choose a price", "选择价格")).tag(nil as Bool?)
                                    Text(i18n.shop("Current", "当前价格") + " · " + AppFormat.money(proposed)).tag(Optional(false))
                                    if auth.has("sales.price.override") {
                                        Text(i18n.shop("Keep saved price", "保留原价") + " · " + AppFormat.money(line.unitPrice)).tag(Optional(true))
                                    }
                                }.pickerStyle(.inline)
                            } else {
                                InlineErrorText(message: i18n.shop("Current price unavailable", "当前价格不可用"))
                            }
                        }
                    }
                } else if errorMessage == nil { ProgressView() }
                if let errorMessage {
                    InlineErrorText(message: errorMessage)
                    if !uncertain { Button(i18n.t("common.retry")) { Task { await load() } } }
                }
                Button(i18n.shop("Rebuild draft", "重建草稿")) { confirm = true }.disabled(input == nil)
            }
            .disabled(busy)
            .interactiveDismissDisabled(busy)
            .navigationTitle(i18n.shop("Review prices", "复核价格"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(i18n.shop("Cancel", "取消")) { dismiss() }.disabled(busy)
                }
            }
            .confirmationDialog(i18n.shop("Replace both drafts with the reviewed prices?", "使用复核后的价格替换两份草稿？"),
                                isPresented: $confirm, titleVisibility: .visible) {
                Button(i18n.shop("Rebuild draft", "重建草稿"), role: .destructive) { Task { await rebuild() } }
            }
            .task {
                session = AppSessionIdentity(auth)
                await load()
            }
        }
    }

    private func load() async {
        guard allowed, !busy else { return }
        prices = nil
        choices = [:]
        errorMessage = nil
        do {
            // Proposed prices live on the scoped list, not the detail response.
            var page = 1
            while allowed && !Task.isCancelled {
                let result = try await ReturnsAPI().list(status: "DRAFT", saleId: record.saleId, page: page, pageSize: 50)
                guard allowed, !Task.isCancelled else { return }
                if let row = result.items.first(where: { $0.id == record.id }) {
                    guard row.saleId == record.saleId, row.replacementSale?.id == record.replacementSale?.id,
                          row.pendingApproval != true, row.draftBlock == "REVIEW_PRICES" else { break }
                    prices = row.unknownPrices ?? []
                    return
                }
                guard result.page == page, result.pageSize > 0, !result.items.isEmpty,
                      page < (result.total + result.pageSize - 1) / result.pageSize else { break }
                page += 1
            }
            errorMessage = i18n.shop("This draft changed. Reload the return.", "草稿已变更，请重新加载退货单。")
        } catch { if allowed, !Task.isCancelled { errorMessage = error.localizedDescription } }
    }

    private func rebuild() async {
        guard !busy, let input, let session else { return }
        busy = true
        defer { busy = false }
        var sent = false
        do {
            let fresh = try await ReturnsAPI().get(id: record.id)
            guard allowed, !Task.isCancelled, self.input == input else { return }
            guard ReturnDraftSettlement.stillDraft(fresh, comparedWith: record) else { throw URLError(.badServerResponse) }
            sent = true
            let next = try await ReturnsAPI().rebuild(id: record.id, body: input, server: session.server)
            guard allowed else { return }
            guard next.saleId == record.saleId, next.status == "DRAFT", next.id != record.id,
                  ReturnDraftSettlement.validIdentity(next) else { throw URLError(.badServerResponse) }
            NotificationCenter.default.post(name: .returnDraftDidChange, object: nil)
            finished(next)
        } catch {
            guard allowed else { return }
            let status = (error as? APIError)?.status ?? 0
            uncertain = sent && (status < 400 || status == 408 || status >= 500)
            errorMessage = uncertain
                ? i18n.shop("Check the returns list for the rebuilt draft before continuing.", "请先到退货列表检查重建的草稿。")
                : error.localizedDescription
            if uncertain { NotificationCenter.default.post(name: .returnDraftDidChange, object: nil) }
        }
    }
}
