import SwiftUI

struct ShopOrderOperations: Decodable {
    struct Facts: Decodable {
        struct Sale: Decodable {
            struct Invoice: Decodable {
                struct Count: Decodable { let payments: Int }
                let paidTotal: String
                let _count: Count
            }
            let status, handoffInvoiceVoidedAt: String?
            let invoice: Invoice?
        }
        struct Line: Decodable {
            struct SKU: Decodable { let sku: String? }
            let id: String
            let handedOverQty: Int?
            let sku: SKU?
        }
        struct LegacyCompletion: Decodable {
            let createdAt: String
            let actor: Entry.Actor?
        }
        let legacyCompletion: LegacyCompletion?
        let deliveryAddressData: SaleDestinationAddress?
        let handoffState, handoffBlockReason, fulfillmentStatus, paidAt: String?
        let handoffVersion: Int?
        let canHandoff, canCorrect, canReconcile, canConfirmPickup: Bool?
        let handoffs: [Entry]?
        let lines: [Line]
        let sale: Sale?
        let retailContact: ShopInquiry.Contact?
        let retailPickupAt, retailPickupTimeZone, retailIdempotencyKey, retailPaymentMethod: String?
        let retailReservationNoticeRequired, storefrontPrepaid: Bool?
        let retailPickupStatus, estimatedDeliveryAt, deliveryFee: String?
        let reservationExpiresAt, retailReservationNoticeDeadline, retailWrittenHoldUntil, retailWrittenHoldNote: String?
    }
    struct Entry: Decodable, Identifiable {
        struct Actor: Decodable { let fullName: String }
        struct Line: Decodable { let orderLineId: String; let qty: Int }
        let id, kind, createdAt: String
        let actor: Actor?
        let originalId, reason, method: String?
        let lines: [Line]
    }
    let order: Order
    let facts: Facts
    private let deliveredByID: [String: Int]
    let lineNames: [String: String]
    var handoffVersion: Int? { facts.handoffVersion }
    init(from decoder: Decoder) throws {
        order = try Order(from: decoder)
        facts = try Facts(from: decoder)
        deliveredByID = facts.lines.reduce(into: [:]) { $0[$1.id] = $1.handedOverQty }
        let sku = facts.lines.reduce(into: [String: String]()) { $0[$1.id] = $1.sku?.sku }
        let lines = order.lines.sorted { $0.id < $1.id }
        let totals = Dictionary(grouping: lines) { sku[$0.id] ?? $0.description }.mapValues(\.count)
        var names = [String: String]()
        for (index, line) in lines.enumerated() {
            let title = sku[line.id] ?? line.description
            names[line.id] = totals[title] == 1 ? title : "\(title) · #\(index + 1)"
        }
        lineNames = names
    }

    var remainingQuantities: [String: String] {
        order.lines.reduce(into: [:]) { result, line in
            let remaining = limit(line, kind: "HANDOFF", original: nil)
            if remaining > 0 { result[line.id] = String(remaining) }
        }
    }

    var unknownQuantities: Bool {
        ["LEGACY_COMPLETE", "NEEDS_REVIEW"].contains(facts.handoffState ?? "")
    }

    func delivered(_ id: String) -> Int { deliveredByID[id] ?? 0 }
    func limit(_ line: OrderLine, kind: String, original: Entry?) -> Int {
        if kind == "RECONCILIATION" { return line.qty }
        if let original {
            let adjustments = (facts.handoffs ?? []).filter { $0.originalId == original.id }.flatMap(\.lines)
            let units = (original.lines + adjustments).filter { $0.orderLineId == line.id }.reduce(0) { $0 + $1.qty }
            return max(0, min(units, delivered(line.id)))
        }
        return max(0, line.qty - delivered(line.id))
    }

    var closed: Bool {
        order.status == "CANCELLED" || facts.sale?.handoffInvoiceVoidedAt != nil ||
        (order.status == "CONFIRMED" && facts.sale == nil) || ["DRAFT","QUOTE","CANCELLED"].contains(facts.sale?.status ?? "")
    }
    var needsNotice: Bool {
        facts.retailReservationNoticeRequired == true && facts.retailReservationNoticeDeadline == nil
    }

    var reservationDeadline: Date? {
        guard !needsNotice, order.status == "PENDING" || canHold else { return nil }
        return [facts.reservationExpiresAt, facts.retailWrittenHoldUntil,
                facts.retailReservationNoticeRequired == true ? facts.retailReservationNoticeDeadline : nil]
            .compactMap { AppFormat.date($0) }.max()
    }

    var pickupZone: TimeZone {
        facts.retailPickupTimeZone.flatMap(TimeZone.init(identifier:)) ?? ShopClock.timeZone
    }

    var canHold: Bool {
        guard facts.retailIdempotencyKey != nil, order.fulfillment == "PICKUP",
              facts.retailPaymentMethod == "PAY_ON_FULFILLMENT" else { return false }
        if order.status == "PENDING" { return true }
        guard let invoice = facts.sale?.invoice else { return false }
        return order.status == "CONFIRMED" && facts.fulfillmentStatus != "COMPLETED" && facts.handoffState == "OPEN"
            && facts.paidAt == nil && !closed && facts.sale?.status == "INVOICED" && Double(invoice.paidTotal) == 0 && invoice._count.payments == 0
    }
}

struct ShopOrderActions: View {
    @EnvironmentObject private var i18n: I18nStore
    @EnvironmentObject private var auth: AuthStore
    let order: Order
    let details: ShopOrderOperations
    let reload: () async -> Void
    @State private var kind = ""
    @State private var original: ShopOrderOperations.Entry?
    @State private var quantities: [String:String] = [:]
    @State private var reason = ""
    @State private var submission = UUID()
    @State private var busy = false
    @State private var error: String?
    @State private var hold = Date()
    @State private var note = ""
    @State private var notice = false
    @State private var confirm = false
    @State private var stale = false
    private var facts: ShopOrderOperations.Facts { details.facts }
    private var handoffValid: Bool {
        guard facts.handoffVersion != nil, !stale, !order.lines.isEmpty,
              kind == "HANDOFF" || (reason.nilIfBlank != nil && reason.utf16.count <= 1000) else { return false }
        var positive = false
        for line in order.lines {
            let text = quantities[line.id] ?? ""
            if text.isEmpty, kind != "RECONCILIATION" { continue }
            guard text.utf8.allSatisfy({ (48...57).contains($0) }), let qty = Int(text), (0...details.limit(line, kind: kind, original: original)).contains(qty) else { return false }
            positive = positive || qty > 0
        }
        return positive || kind == "RECONCILIATION"
    }

    var body: some View {
        Group {
            if let error { InlineErrorText(message: error) }
            if stale { Button(i18n.shop("Reload order", "重新加载订单")) { Task { await reload(); stale = false; begin("") } } }
            if let state = facts.handoffState {
                Section(i18n.shop("Order handoff", "订单交付")) {
                    Text(i18n.orderLabel(state))
                    if let blocked = facts.handoffBlockReason { Text(i18n.orderLabel(blocked)).foregroundStyle(.orange) }
                    if kind.isEmpty {
                        progress
                        if facts.canHandoff == true { Button(i18n.shop("Record handoff", "登记交付")) { begin("HANDOFF") } }
                        if facts.canReconcile == true { Button(i18n.shop("Reconcile quantities", "核对交付数量")) { begin("RECONCILIATION") } }
                    } else { handoff }
                    history
                }
            }
            if facts.retailIdempotencyKey != nil || facts.retailPickupAt != nil { preparation }
        }
        .disabled(busy)
        .alert(i18n.shop("Save these handoff quantities?", "确认保存交付数量？"), isPresented: $confirm) {
            Button(i18n.shop("Confirm", "确认")) { Task { await submit() } }
            Button(i18n.shop("Cancel", "取消"), role: .cancel) {}
        }
    }

    @ViewBuilder private var progress: some View {
        if let completion = facts.legacyCompletion {
            Text([AppFormat.dateTime(completion.createdAt), completion.actor?.fullName].compactMap { $0 }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary)
        }
        DisclosureGroup(i18n.shop("Handoff progress", "交付进度")) {
            ForEach(order.lines.sorted { $0.id < $1.id }) { line in
                let name = details.lineNames[line.id] ?? line.description
                let delivered = details.delivered(line.id)
                VStack(alignment: .leading) {
                    Text(name).font(.headline)
                    if details.unknownQuantities {
                        Text(i18n.shop("Ordered \(line.qty) · Handoff unverified", "订购 \(line.qty) 件 · 交付数量待核实"))
                    } else {
                        Text(i18n.shop("Handed over \(delivered) of \(line.qty)", "已交付 \(delivered) / \(line.qty) 件"))
                        let count = line.qty - delivered
                        if !details.closed, count > 0 {
                            Text(i18n.shop("\(count) remaining", "剩余 \(count) 件")).foregroundStyle(.secondary)
                        }
                    }
                }.font(.subheadline)
            }
        }
    }

    @ViewBuilder private var history: some View {
        ForEach(facts.handoffs ?? []) { entry in
            DisclosureGroup(i18n.orderLabel(entry.kind) + " · " + AppFormat.dateTime(entry.createdAt)) {
                Text([entry.actor?.fullName, entry.method.map { i18n.orderLabel($0) }, entry.reason].compactMap { $0 }.joined(separator: " · "))
                if let source = facts.handoffs?.first(where: { $0.id == entry.originalId }) {
                    LabeledContent(i18n.shop("Original handoff", "原始交付"), value: AppFormat.dateTime(source.createdAt))
                }
                ForEach(entry.lines, id: \.orderLineId) { line in
                    LabeledContent(details.lineNames[line.orderLineId] ?? line.orderLineId, value: String(line.qty))
                }
                if facts.canCorrect == true, entry.kind != "CORRECTION", kind.isEmpty,
                   order.lines.contains(where: { details.limit($0, kind: "CORRECTION", original: entry) > 0 }) {
                    Button(i18n.shop("Correct handoff", "更正交付")) { begin("CORRECTION", entry) }
                }
            }
        }
    }

    @ViewBuilder private var handoff: some View {
        Text(i18n.orderLabel(kind)).font(.headline)
        if kind == "HANDOFF" {
            Button(i18n.shop("Fill remaining quantities", "填入剩余数量")) {
                quantities = details.remainingQuantities
                submission = UUID()
            }.disabled(stale)
        } else {
            Text(kind == "CORRECTION"
                 ? i18n.shop("Enter how many units to reverse from this handoff.", "输入本次交付需撤回的数量。")
                 : i18n.shop("Enter the verified total for every line, including zeros.", "输入每行已核实的交付总数，包括零。"))
                .font(.subheadline).foregroundStyle(.secondary)
        }
        ForEach(order.lines.sorted { $0.id < $1.id }) { line in
            let limit = details.limit(line, kind: kind, original: original)
            VStack(alignment: .leading) {
                Text(details.lineNames[line.id] ?? line.description)
                Text(details.unknownQuantities ? i18n.shop("Limit \(limit)", "上限 \(limit)") :
                     "\(i18n.shop("Handed over","已交付")) \(details.delivered(line.id))/\(line.qty) · \(i18n.shop("Limit","上限")) \(limit)")
                    .font(.caption)
                TextField(i18n.shop("Quantity", "数量"), text: Binding(get: { quantities[line.id] ?? "" }, set: {
                    quantities[line.id] = $0
                    submission = UUID()
                })).keyboardType(.numberPad).textFieldStyle(.roundedBorder)
            }
        }
        if kind != "HANDOFF" {
            TextField(i18n.shop("Reason", "原因"), text: $reason, axis: .vertical).onChange(of: reason) { _,_ in submission = UUID() }
        }
        Button(i18n.shop("Save", "保存")) { confirm = true }.disabled(!handoffValid)
        Button(i18n.shop("Cancel", "取消")) { begin("") }
    }

    private func begin(_ newKind: String, _ entry: ShopOrderOperations.Entry? = nil) {
        kind = newKind
        original = entry
        quantities = [:]
        reason = ""
        error = nil
        submission = UUID()
    }

    private func submit() async {
        guard auth.canOperateShopOrders, handoffValid, !busy, let version = details.handoffVersion else { return }
        var payload: [String:JSONValue] = [
            "kind": .string(kind), "method": .string(order.fulfillment), "expectedVersion": .number(Double(version)),
            "submissionId": .string(submission.uuidString),
            "lines": .array(order.lines.compactMap { line in
                guard let n = Int(quantities[line.id] ?? ""), n > 0 else { return nil }
                return .object(["orderLineId": .string(line.id), "qty": .number(Double(n))])
            })
        ]
        if let original { payload["originalId"] = .string(original.id) }
        if kind != "HANDOFF" { payload["reason"] = .string(reason.trimmingCharacters(in: .whitespacesAndNewlines)) }
        busy = true
        defer { busy = false }
        do {
            let _: EmptyResponse = try await APIClient.shared.request("/orders/\(order.id)/handoffs", method: "POST", body: payload)
            begin("")
            await reload()
        } catch {
            self.error = error.localizedDescription
            stale = (error as? APIError)?.status == 409
        }
    }

    private func displayTime(_ date: Date) -> String {
        AppFormat.dateTime(date, locale: i18n.language == .zh ? Locale(identifier: "zh_CN") : .current, timeZone: details.pickupZone)
    }

    private var preparation: some View {
        Section(i18n.shop("Order preparation", "订单备货")) {
            if let state = facts.fulfillmentStatus { Text(i18n.orderLabel(state)) }
            if let person = facts.retailContact {
                ShopContactLinks(person: person)
            }
            if let at = facts.retailPickupAt, order.fulfillment == "PICKUP" {
                LabeledContent(i18n.shop("Pickup", "自提"), value: AppFormat.date(at).map(displayTime) ?? at)
                Text(details.pickupZone.identifier).font(.caption).foregroundStyle(.secondary)
                if facts.retailPickupStatus == "CONFIRMED" {
                    Label(i18n.shop("Appointment confirmed", "已确认预约"), systemImage: "checkmark.circle")
                }
                if facts.canConfirmPickup == true {
                    Text(i18n.shop("Awaiting warehouse confirmation", "等待仓库确认")).foregroundStyle(.orange)
                    Button(i18n.shop("Confirm pickup appointment", "确认自提预约")) {
                        Task { await update("pickup-confirmation", ["pickupAt":at]) }
                    }
                }
            }
            if let until = details.reservationDeadline {
                LabeledContent(i18n.shop("Reserved until", "占库截止"), value: displayTime(until))
            } else if details.needsNotice && (order.status == "PENDING" || details.canHold) {
                Text(i18n.shop("Awaiting notice of the pickup deadline", "等待通知自提截止时间")).foregroundStyle(.orange)
            }
            if let until = AppFormat.date(facts.retailWrittenHoldUntil) {
                LabeledContent(i18n.shop("Written hold", "书面保留"), value: displayTime(until))
            }
            if let until = AppFormat.date(facts.retailReservationNoticeDeadline) {
                LabeledContent(i18n.shop("Notice deadline", "通知截止"), value: displayTime(until))
            }
            if let text = facts.retailWrittenHoldNote { Text(text) }
            if details.canHold {
                DisclosureGroup(i18n.shop("Record pickup deadline", "记录自提截止时间")) {
                    if facts.retailReservationNoticeRequired == true {
                        Toggle(i18n.shop("Customer notified", "已通知客户"), isOn: $notice)
                    }
                    DatePicker(i18n.shop("Until (local time)", "截止（本地时间）"), selection: $hold)
                    TextField(i18n.shop("Written agreement or notice", "书面承诺或通知详情"), text: $note, axis: .vertical)
                    Button(i18n.shop("Save deadline", "保存截止时间")) {
                        Task { await update(notice ? "pickup-notice" : "pickup-written-hold", ["until":hold.ISO8601Format(), "note":note]) }
                    }.disabled(note.nilIfBlank == nil || note.utf16.count > 2000)
                }
            }
            if facts.retailIdempotencyKey != nil && !details.closed && !["LEGACY_COMPLETE","FULFILLED"].contains(facts.handoffState ?? "") {
                let current = facts.fulfillmentStatus ?? "PENDING"
                if current == "PENDING" { statusButton("PROCESSING") }
                if order.status == "CONFIRMED", ["PENDING","PROCESSING"].contains(current) {
                    statusButton(order.fulfillment == "PICKUP" ? "READY_FOR_PICKUP" : "SHIPPED")
                }
            }
        }
    }
    private func statusButton(_ value: String) -> some View {
        Button(i18n.orderLabel(value)) { Task { await update("fulfillment", ["status":value]) } }
    }

    private func update(_ target: String, _ payload: [String:String]) async {
        guard auth.canOperateShopOrders, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let _: EmptyResponse = try await APIClient.shared.request("/retail/orders/\(order.id)/\(target)", method: "PATCH", body: payload)
            error = nil
            notice = false
            note = ""
            await reload()
        } catch { self.error = error.localizedDescription }
    }
}

struct ShopSubstitutions: Decodable {
    struct Line: Decodable {
        struct SKU: Decodable, Identifiable {
            let id, sku, brand, model, size: String
            var title: String { [sku,brand,model,size].joined(separator: " · ") }
        }
        struct Record: Decodable {
            struct Policy: Decodable {
                let allowedSkuIds: [String]
                let maxQty: Int
                let effectiveFrom, effectiveTo: String
                let requiredConditions: [String]?
            }
            let reason, evidence, action, changedAt: String
            let historyConflict: Bool?
            let version: Int
            let authorization: Policy?
        }
        let orderLineId, originalSkuId, expectedVersion: String
        let qty: Int
        let originalSku: SKU
        let candidates: [SKU]
        let state: Record?
    }
    let businessDate: String
    let estimatedDeliveryDate: String?
    let orderId: String
    let location: String?
    let alreadyApplied: Bool?
    var editable: Bool
    var readOnlyReason: String?
    var lines: [Line]

    /// A replayed PUT owns its target line only. Never restore revoked consent or reopen a closed order.
    func merging(_ response: Self, savedID: String? = nil) -> Self {
        guard orderId == response.orderId else { return self }
        var result = savedID == nil ? response : self
        if (!editable && readOnlyReason == "CLOSED") || (!response.editable && response.readOnlyReason == "CLOSED") {
            result.editable = false
            result.readOnlyReason = "CLOSED"
        } else if savedID != nil && !response.editable {
            result.editable = false
            result.readOnlyReason = response.readOnlyReason
        }
        var previous = [String: Line]()
        for line in lines { previous[line.orderLineId] = line }
        result.lines = response.lines.map { line in
            guard let prior = previous[line.orderLineId] else { return line }
            if let savedID, savedID != line.orderLineId { return prior }
            return (prior.state?.version ?? 0) > (line.state?.version ?? 0) ? prior : line
        }
        return result
    }
}

struct ShopSubstitutionsView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    let orderID: String
    let pending: Bool
    @State private var message: String?
    @State private var model: ShopSubstitutions?
    @State private var error: String?
    @State private var busy = false
    private var path: String { "/orders/\(orderID)/substitution-authorization" }
    var body: some View {
        Form {
            if let error {
                InlineErrorText(message: error)
                Button(i18n.shop("Reload", "重新加载")) { Task { await load() } }
            }
            if let model {
                if let message { Label(message, systemImage: "checkmark.circle").foregroundStyle(.green) }
                if let location = model.location { LabeledContent(i18n.shop("Warehouse", "仓库"), value: location) }
                if !model.editable {
                    Text(model.readOnlyReason == "DEMO"
                         ? i18n.shop("Demo orders are read only.", "演示订单只读。")
                         : i18n.shop("Only pending orders can be edited.", "仅待处理订单可以编辑。"))
                }
                if model.estimatedDeliveryDate == nil {
                    Text(i18n.shop("Delivery date pending", "送达日期待定")).foregroundStyle(.secondary)
                }
                ForEach(model.lines, id: \.orderLineId) { line in
                    ShopSubstitutionLine(data: model, line: line) { body in
                        guard auth.canOperateShopOrders, pending, self.model?.editable == true, !busy else { return }
                        message = nil
                        busy = true
                        defer { busy = false }
                        do {
                            let response: ShopSubstitutions = try await APIClient.shared.request(path, method: "PUT", body: body)
                            guard response.orderId == orderID, auth.canOperateShopOrders,
                                  response.lines.contains(where: { $0.orderLineId == line.orderLineId }) else { throw URLError(.badServerResponse) }
                            self.model = self.model?.merging(response, savedID: line.orderLineId)
                            message = response.alreadyApplied == true
                                ? i18n.shop("Already saved", "已保存过该操作") : i18n.shop("Authorization updated", "授权已更新")
                            error = nil
                        } catch { self.error = error.localizedDescription }
                    }
                    .id(line.orderLineId + line.expectedVersion)
                }
            } else if error == nil { ProgressView() }
        }
        .disabled(busy)
        .navigationTitle(i18n.shop("Substitutions", "替代品授权"))
        .task { await load() }
    }
    private func load() async {
        guard auth.canOperateShopOrders, !busy else { return }
        busy = true
        message = nil
        defer { busy = false }
        do {
            var response: ShopSubstitutions = try await APIClient.shared.request(path, cachePolicy: .reloadIgnoringLocalCacheData)
            guard response.orderId == orderID, auth.canOperateShopOrders else { throw URLError(.badServerResponse) }
            if !pending {
                response.editable = false
                response.readOnlyReason = "CLOSED"
            }
            model = model?.merging(response) ?? response
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

private struct ShopSubstitutionLine: View {
    @EnvironmentObject private var i18n: I18nStore
    let data: ShopSubstitutions
    let line: ShopSubstitutions.Line
    let save: ([String:JSONValue]) async -> Void
    @State private var from = ""
    @State private var to = ""
    @State private var qty = 0
    @State private var evidence = ""
    @State private var reason = ""
    @State private var conditions = ""
    @State private var confirmed = false
    @State private var allowed: Set<String> = []
    @State private var pending: [String:JSONValue] = [:]
    @State private var key = UUID()
    @State private var revoke = false

    var body: some View {
        Section(line.originalSku.title) {
            LabeledContent(i18n.shop("Ordered", "订购数量"), value: String(line.qty))
            if let state = line.state {
                Text(state.action == "AUTHORIZE" ? i18n.shop("Authorized", "已授权") : i18n.shop("Revoked", "已撤销"))
                Text([AppFormat.dateTime(state.changedAt), state.reason, state.evidence].joined(separator: " · ")).font(.caption)
                if state.historyConflict == true { Text(i18n.shop("History conflict", "历史记录冲突")).foregroundStyle(.orange) }
                if let rule = state.authorization {
                    Text("\(rule.effectiveFrom) – \(rule.effectiveTo) · × \(rule.maxQty)")
                    if let conditions = rule.requiredConditions, !conditions.isEmpty {
                        Text(conditions.joined(separator: "\n")).font(.subheadline)
                    }
                    Text(line.candidates.filter { rule.allowedSkuIds.contains($0.id) }.map(\.sku).joined(separator: ", "))
                }
            }
            if data.editable {
                DisclosureGroup(i18n.shop("Edit authorization", "编辑授权")) {
                    ForEach(line.candidates) { sku in
                        Toggle(sku.title, isOn: Binding(get: { allowed.contains(sku.id) }, set: { value in
                            if value { allowed.insert(sku.id) } else { allowed.remove(sku.id) }
                        })).disabled(sku.id == line.originalSkuId)
                    }
                    Stepper("\(i18n.shop("Maximum", "最大数量")) \(qty)", value: $qty, in: 1...max(1,line.qty))
                    LabeledContent(i18n.shop("From", "开始")) { TextField("YYYY-MM-DD", text: $from) }
                    LabeledContent(i18n.shop("To", "结束")) { TextField("YYYY-MM-DD", text: $to) }
                    TextField(i18n.shop("Conditions, one per line", "限制条件，每行一条"), text: $conditions, axis: .vertical)
                    TextField(i18n.shop("Reason", "原因"), text: $reason, axis: .vertical)
                    TextField(i18n.shop("Evidence", "凭证"), text: $evidence, axis: .vertical)
                    Toggle(i18n.shop("Customer confirmed", "客户已确认"), isOn: $confirmed)
                    Button(i18n.shop("Authorize", "授权")) { submit(true) }
                        .disabled(!confirmed || allowed.count < 2 || qty < 1 || qty > line.qty || reason.nilIfBlank == nil ||
                                  evidence.nilIfBlank == nil || reason.utf16.count > 4000 || evidence.utf16.count > 4000 ||
                                  !CheckDates.isValid(from) || !CheckDates.isValid(to) || from > to)
                    Button(i18n.shop("Revoke", "撤销"), role: .destructive) { revoke = true }
                        .disabled(reason.nilIfBlank == nil || evidence.nilIfBlank == nil || reason.utf16.count > 4000 || evidence.utf16.count > 4000)
                }
            }
        }
        .alert(i18n.shop("Revoke authorization?", "撤销授权？"), isPresented: $revoke) {
            Button(i18n.shop("Revoke", "撤销"), role: .destructive) { submit(false) }
            Button(i18n.shop("Cancel", "取消"), role: .cancel) {}
        }
        .onAppear {
            if qty > 0 { return }
            let policy = line.state?.authorization
            from = policy?.effectiveFrom ?? data.businessDate
            to = policy?.effectiveTo ?? max(data.estimatedDeliveryDate ?? "", data.businessDate)
            qty = policy?.maxQty ?? line.qty
            allowed = Set(policy?.allowedSkuIds ?? [line.originalSkuId])
            conditions = policy?.requiredConditions?.joined(separator: "\n") ?? ""
        }
    }

    private func submit(_ authorize: Bool) {
        var params: [String:JSONValue] = ["orderLineId":.string(line.orderLineId), "expectedVersion":.string(line.expectedVersion),
            "action":.string(authorize ? "AUTHORIZE" : "REVOKE"), "reason":.string(reason), "evidence":.string(evidence)]
        if authorize {
            params["allowedSkuIds"] = .array(allowed.sorted().map(JSONValue.string))
            params["customerConfirmed"] = .bool(confirmed)
            params["maxQty"] = .number(Double(qty))
            params["effectiveFrom"] = .string(from)
            params["effectiveTo"] = .string(to)
            params["requiredConditions"] = .array(conditions.components(separatedBy: .newlines).compactMap { $0.nilIfBlank }.map(JSONValue.string))
        }
        if params != pending { key = UUID(); pending = params }
        params["idempotencyKey"] = .string(key.uuidString)
        Task { await save(params) }
    }
}
