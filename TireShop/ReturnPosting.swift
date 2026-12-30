import SwiftUI

extension Notification.Name {
    static let returnDraftDidChange = Notification.Name("tireShop.returnDraftDidChange")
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
            $0.isActive && (mode != .refund || ($0.processor?.nilIfBlank == nil && $0.account.code != "2400"))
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
        guard !check || CheckDates.isValid(depositDay) else { return nil }
        return PostReturnInput(netPayment: .init(paymentMethodId: selected.id, amount: amount,
            reference: reference.nilIfBlank, note: note.nilIfBlank, plannedDepositDate: check ? depositDay : nil), netRefund: nil)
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

    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @State private var posting = false
    @State private var deleting = false
    @State private var errorText: String?
    @State private var initial: AppSessionIdentity?

    private var editable: Bool {
        record.status == "DRAFT" && initial?.isCurrent(auth) == true && auth.has("returns.view") && auth.user?.isDemo != true
    }
    private var canDelete: Bool { editable && auth.has("returns.void") }
    private var canPost: Bool { editable && auth.has("returns.post") }

    var body: some View {
        Section {
            if let errorText { InlineErrorText(message: errorText) }
            if auth.has("returns.post") {
                Button { posting = true } label: {
                    Label(i18n.plan("Review and post", "复核并过账"), systemImage: "checkmark.circle")
                }.disabled(!canPost || busy)
            }
            if auth.has("returns.void") {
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
        initial?.isCurrent(auth) == true && auth.has("returns.view") && auth.has("returns.post") && auth.user?.isDemo != true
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
                        Button(i18n.plan("Post return", "退货过账")) { asking = true }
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
            .confirmationDialog(i18n.plan("Post this return?", "确认退货过账？"), isPresented: $asking, titleVisibility: .visible) {
                Button(i18n.plan("Post return", "退货过账")) { Task { await post() } }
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
            let posted: ReturnRecord = try await APIClient.shared.request("/returns", pathSegments: [record.id, "post"],
                method: "POST", body: input, expectedServerURL: initial?.server)
            guard initial?.isCurrent(auth) == true, auth.has("returns.view") else { return }
            guard posted.id == record.id, posted.saleId == record.saleId, ReturnDraftSettlement.validIdentity(posted), posted.status == "POSTED" else { throw URLError(.badServerResponse) }
            complete(posted)
        } catch {
            guard allowed else { return }
            if submitted {
                // Posting has no request ID. Recover a lost reply without reposting.
                let refreshed: ReturnRecord? = try? await APIClient.shared.request("/returns", pathSegments: [record.id],
                                                                                  cachePolicy: .reloadIgnoringLocalCacheData)
                guard allowed else { return }
                if let refreshed, refreshed.id == record.id, refreshed.saleId == record.saleId, ReturnDraftSettlement.validIdentity(refreshed), refreshed.status != "DRAFT" {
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
