import CryptoKit
import SwiftUI
import Combine

struct PurchaseReceiptSource: Equatable {
    let orderId, lineId, eventId: String
    let version, qty: Int
    let sku, kind, date, currentDate: String
    let disposition: String?

    init?(ledger: PurchaseContractLedger, orderId: String, lineId: String, eventId: String) {
        guard ledger.version > 0,
              let line = ledger.lines.first(where: { $0.id == lineId }), !line.isLegacy,
              let event = line.events.first(where: { $0.id == eventId }),
              ["RECEIVE", "RELEASE"].contains(event.kind),
              event.qty > 0, event.reversedAt == nil, event.legacyMappingArchivedAt == nil,
              !line.events.contains(where: {
                  $0.kind == "REVERSE" && $0.originalEventId == eventId &&
                  $0.reversedAt == nil && $0.legacyMappingArchivedAt == nil
              }) else { return nil }
        self.orderId = orderId
        self.lineId = lineId
        self.eventId = eventId
        version = ledger.version
        qty = event.qty
        sku = line.skuLabel
        kind = event.kind
        date = event.businessDate ?? "—"
        currentDate = event.currentBusinessDate ?? line.currentBusinessDate ?? ShopClock.dayString(from: Date())
        disposition = event.disposition
    }

    func valid(quantity: String, day: String) -> Int? {
        guard let value = Int32(quantity), value > 0, value <= qty, CheckDates.isValid(day) else { return nil }
        return Int(value)
    }
}

struct PurchaseReceiptImpact: Decodable {
    struct Bill: Decodable {
        let id, action, afterStatus: String?
        let status: String
        let amount, amountPaid, afterAmount: PurchaseContractLedger.Amount?
    }

    // A blocker raised before a source is loaded can omit the entire impact.
    let allowed: Bool
    let reasons: [String]
    let sourceEventId, businessDate: String?
    let qty, inventoryQty, remainingQty: Int?
    let costAmount: Double?
    let statusBefore, statusAfter, receiptStatusBefore, receiptStatusAfter: String?
    let bills: [Bill]?

    func matches(source: PurchaseReceiptSource, quantity: String, day: String) -> Bool {
        guard let count = source.valid(quantity: quantity, day: day) else { return false }
        return allowed && reasons.isEmpty && sourceEventId == source.eventId && businessDate == day &&
            count == qty && remainingQty == source.qty - count && inventoryQty != nil && costAmount != nil
    }

    func request(source: PurchaseReceiptSource, quantity: String, day: String, reason: String) -> PendingReceiptCorrection? {
        guard matches(source: source, quantity: quantity, day: day), let count = qty,
              let reason = reason.nilIfBlank, reason.utf16.count <= 4000 else { return nil }
        let body = PendingReceiptCorrection.Body(expectedVersion: source.version, qty: count,
            requestId: UUID().uuidString, businessDate: day, sourceEvidence: reason)
        return PendingReceiptCorrection(orderId: source.orderId, lineId: source.lineId, eventId: source.eventId,
                                        sku: source.sku, originalQty: source.qty, body: body)
    }
}

struct PendingReceiptCorrection: Codable, Equatable {
    struct Body: Codable, Equatable {
        let expectedVersion, qty: Int
        let requestId, businessDate, sourceEvidence: String
    }
    struct Result: Decodable {
        let requestId, reversalEventId: String
        let correctedQty, retainedQty, version: Int
        let retainedEventId: String?
    }
    struct Lookup: Decodable {
        let status: String
        let result: Result?
        let requestId: String?
    }
    let orderId, lineId, eventId, sku: String
    let originalQty: Int
    let body: Body
    var route: [String] { [orderId, "contract-lines", lineId, "receipts", eventId, "correct"] }
    var lookupRoute: [String] { [orderId, "contract-lines", lineId, "receipt-corrections", body.requestId] }

    func matches(_ result: Result) -> Bool {
        result.requestId == body.requestId && result.correctedQty == body.qty &&
        result.retainedQty == originalQty - body.qty && result.version > body.expectedVersion &&
        !result.reversalEventId.isEmpty && (result.retainedQty == 0 || result.retainedEventId?.nilIfBlank != nil)
    }

    static func keepAfterFailure(_ error: Error, replaying: Bool) -> Bool {
        guard let api = error as? APIError, (400..<500).contains(api.status), api.status != 408 else { return true }
        guard replaying else { return false }
        let code = api.code ?? ""
        return [401, 403, 404, 429].contains(api.status) || code.contains("IDEMPOTENCY") || code.contains("REQUEST_CHANGED")
    }
}

/// One pending correction per order, scoped to the server and operator. Every
/// check and retry must refer to the very same request after an uncertain write.
struct ReceiptCorrectionJournal {
    static let changed = Notification.Name("PurchaseReceiptCorrection.pendingChanged")
    let orderId: String
    let file: URL

    init(server: String, user: String, order: String, directory: URL? = nil) throws {
        let base = try directory ?? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                           appropriateFor: nil, create: true)
        var folder = base.appendingPathComponent("ReceiptCorrections", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        let scope = try JSONEncoder().encode([server, user, order])
        let digest = SHA256.hash(data: scope).map { String(format: "%02x", $0) }.joined()
        file = folder.appendingPathComponent(digest)
        orderId = order
    }

    func read() throws -> PendingReceiptCorrection? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let request = try JSONDecoder().decode(PendingReceiptCorrection.self, from: Data(contentsOf: file))
        guard request.orderId == orderId else { throw CocoaError(.fileReadCorruptFile) }
        return request
    }

    @MainActor func save(_ request: PendingReceiptCorrection) throws {
        guard request.orderId == orderId else { throw CocoaError(.fileWriteInvalidFileName) }
        if let existing = try read() {
            guard existing == request else { throw CocoaError(.fileWriteFileExists) }
            return
        }
        try JSONEncoder().encode(request).write(to: file, options: [.atomic, .completeFileProtection])
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    @MainActor func resolve(_ request: PendingReceiptCorrection) throws {
        guard try read() == request else { return }
        try FileManager.default.removeItem(at: file)
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }
}

struct PurchaseReceiptRecoveryRow: View {
    let orderId: String
    let version: Int
    var readOnly = false
    let completed: () -> Void
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    var body: some View {
        if auth.has("purchasing.receive"), auth.has("purchasing.view"), let user = auth.user?.id {
            ReceiptRecoveryButton(orderId: orderId, user: user, server: AppSessionIdentity(auth).server,
                                  version: version, readOnly: readOnly, completed: completed)
                .id(AppSessionIdentity(auth))
        }
    }
}

// Keep observing the journal when the list has no pending row to render.
// A server commit can remove the source from the ledger before lookup.
private final class ReceiptRecoveryMonitor: ObservableObject {
    @Published var pending: PendingReceiptCorrection?

    init(orderId: String, user: String, server: String) {
        guard let journal = try? ReceiptCorrectionJournal(server: server, user: user, order: orderId) else { return }
        pending = try? journal.read()
        NotificationCenter.default.publisher(for: ReceiptCorrectionJournal.changed)
            .map { _ in try? journal.read() }
            .assign(to: &$pending)
    }
}

private struct ReceiptRecoveryButton: View {
    @EnvironmentObject private var i18n: I18nStore
    @StateObject private var monitor: ReceiptRecoveryMonitor
    @State private var showing = false
    let version: Int
    let readOnly: Bool
    let completed: () -> Void

    init(orderId: String, user: String, server: String, version: Int, readOnly: Bool, completed: @escaping () -> Void) {
        _monitor = StateObject(wrappedValue: ReceiptRecoveryMonitor(orderId: orderId, user: user, server: server))
        self.version = version
        self.readOnly = readOnly
        self.completed = completed
    }

    var body: some View {
        if let request = monitor.pending {
            Button { showing = true } label: {
                Label(i18n.plan("Check receipt correction", "查询收货更正") + " · " + request.sku,
                      systemImage: "clock.arrow.circlepath")
            }
            .sheet(isPresented: $showing) {
                PurchaseReceiptCorrectionSheet(orderId: request.orderId, lineId: request.lineId, eventId: request.eventId,
                                               version: version, readOnly: readOnly, completed: completed)
            }
        }
    }
}

struct PurchaseReceiptCorrectionSheet: View {
    let orderId, lineId, eventId: String
    let version: Int
    var readOnly = false
    let completed: () -> Void
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss
    @State private var session: AppSessionIdentity?
    @State private var journal: ReceiptCorrectionJournal?
    @State private var pending: PendingReceiptCorrection?
    @State private var source: PurchaseReceiptSource?
    @State private var impact: PurchaseReceiptImpact?
    @State private var quantity = ""
    @State private var day = ""
    @State private var reason = ""
    @State private var busy = false
    @State private var confirming = false
    @State private var requiresReview = false
    @State private var errorText: String?
    @State private var notice: String?

    private var allowed: Bool {
        auth.has("purchasing.receive") && auth.has("purchasing.view") && session?.isCurrent(auth) == true
    }
    private var canWrite: Bool { allowed && !readOnly && auth.user?.isDemo != true }
    private var request: PendingReceiptCorrection? {
        guard let source, !requiresReview, canWrite else { return nil }
        return impact?.request(source: source, quantity: quantity, day: day, reason: reason)
    }

    var body: some View {
        NavigationStack {
            Form {
                if let errorText { InlineErrorText(message: errorText) }
                if let notice { Text(notice).foregroundStyle(Theme.warning) }
                if busy { ProgressView() }
                if let pending, allowed {
                    recovery(pending)
                } else if let source, canWrite {
                    editor(source)
                    if let impact { preview(impact) }
                } else if !busy, !readOnly {
                    Button(i18n.plan("Reload source", "重新加载来源")) { Task { await reload() } }
                }
            }
            .disabled(busy)
            .navigationTitle(i18n.plan("Correct receipt", "更正收货"))
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(busy)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(i18n.plan("Close", "关闭")) { dismiss() }.disabled(busy)
                }
            }
            .confirmationDialog(i18n.plan("Confirm this receipt correction?", "确认更正收货？"),
                                isPresented: $confirming, titleVisibility: .visible) {
                Button(i18n.plan("Confirm correction", "确认更正"), role: .destructive) { Task { await submit() } }
                Button(i18n.plan("Cancel", "取消"), role: .cancel) {}
            } message: {
                Text((pending?.sku ?? source?.sku ?? "") + " · \(pending?.body.qty ?? Int(quantity) ?? 0) · " + (pending?.body.businessDate ?? day))
            }
            .task(id: AppSessionIdentity(auth)) {
                if session != nil && !allowed { dismiss(); return }
                session = AppSessionIdentity(auth)
                await reload()
            }
            .onChange(of: quantity) { impact = nil }
            .onChange(of: day) { impact = nil }
        }
    }

    @ViewBuilder private func editor(_ source: PurchaseReceiptSource) -> some View {
        Section(source.sku) {
            Text([source.date, source.kind, source.disposition].compactMap { $0 }.joined(separator: " · "))
            LabeledContent(i18n.plan("Original quantity", "原始数量"), value: String(source.qty))
            LabeledContent(i18n.plan("Quantity to reverse", "冲正数量")) {
                TextField("1–\(source.qty)", text: $quantity).keyboardType(.numberPad).multilineTextAlignment(.trailing)
            }
            LabeledContent(i18n.plan("Business date", "业务日期")) {
                TextField("YYYY-MM-DD", text: $day).multilineTextAlignment(.trailing)
            }
            TextField(i18n.plan("Required reason or evidence", "必填原因或凭证"), text: $reason, axis: .vertical)
            if requiresReview {
                Button(i18n.plan("Review updated source v\(source.version)", "重新核对最新来源 v\(source.version)")) {
                    requiresReview = false
                    notice = nil
                }
            }
            Button(i18n.plan("Preview reversal", "预览冲正")) { Task { await inspect(source) } }
                .disabled(requiresReview || source.valid(quantity: quantity, day: day) == nil)
        }
    }

    @ViewBuilder private func preview(_ impact: PurchaseReceiptImpact) -> some View {
        ReceiptImpactSections(impact: impact)
        if impact.allowed && impact.reasons.isEmpty {
            Section {
                Button(i18n.plan("Reverse quantity", "冲正数量"), role: .destructive) { confirming = true }
                    .disabled(request == nil)
            } footer: {
                Text(i18n.plan("The original receipt is reversed. A partial correction records the unchanged remainder separately.",
                               "原收货记录将冲正。部分更正时，剩余数量将单独保留。"))
            }
        }
    }

    private func recovery(_ pending: PendingReceiptCorrection) -> some View {
        Section(i18n.plan("Unconfirmed correction", "更正结果待确认")) {
            Text(pending.sku).font(.headline)
            Text("\(pending.body.qty) · \(pending.body.businessDate)")
            Text(pending.body.sourceEvidence)
            Text(pending.body.requestId).font(.caption.monospaced()).textSelection(.enabled)
            Button(i18n.plan("Check request status", "查询请求状态")) { Task { await lookup(pending) } }
            if canWrite {
                Button(i18n.plan("Retry original correction", "重试原更正请求")) { confirming = true }
            }
        }
    }

    @MainActor private func reload(conflict: Bool = false) async {
        guard allowed, let user = auth.user?.id, let session else { return }
        busy = true
        defer { busy = false }
        source = nil
        impact = nil
        if !conflict { errorText = nil }
        notice = nil
        do {
            let storage = try ReceiptCorrectionJournal(server: session.server, user: user, order: orderId)
            journal = storage
            pending = try storage.read()
            guard pending == nil else { return }
            guard canWrite else { notice = i18n.plan("No unresolved correction.", "没有待查询的更正。"); return }
            let ledger: PurchaseContractLedger = try await APIClient.shared.request("/purchase-orders", pathSegments: [orderId, "quantity-ledger"],
                                                                                  cachePolicy: .reloadIgnoringLocalCacheData)
            guard allowed, !Task.isCancelled else { return }
            guard let current = PurchaseReceiptSource(ledger: ledger, orderId: orderId, lineId: lineId, eventId: eventId) else {
                notice = i18n.plan("This receipt is no longer available for correction.", "该收货记录已无法更正。")
                return
            }
            source = current
            if quantity.isEmpty { quantity = String(current.qty) }
            if day.isEmpty { day = current.currentDate }
            requiresReview = conflict || current.version != version
            if requiresReview {
                notice = i18n.plan("Order changed. Check the current receipt and preview again.", "采购单已变更，请核对当前收货记录并重新预览。")
            }
        } catch { if allowed { errorText = error.localizedDescription } }
    }

    @MainActor private func inspect(_ source: PurchaseReceiptSource) async {
        guard !busy, canWrite, pending == nil, !requiresReview,
              let count = source.valid(quantity: quantity, day: day) else { return }
        busy = true
        defer { busy = false }
        errorText = nil
        impact = nil
        let requestDay = day
        do {
            let path = "/purchase-orders?qty=\(count)&businessDate=\(requestDay)"
            let segments = [orderId, "contract-lines", lineId, "receipts", eventId, "reversal-preview"]
            let response: PurchaseReceiptImpact = try await APIClient.shared.request(path, pathSegments: segments, cachePolicy: .reloadIgnoringLocalCacheData)
            guard canWrite, source == self.source, Int(quantity) == count, requestDay == day else { return }
            if response.allowed && response.reasons.isEmpty && !response.matches(source: source, quantity: quantity, day: day) {
                throw URLError(.badServerResponse)
            }
            impact = response
        } catch { if allowed { errorText = error.localizedDescription } }
    }

    @MainActor private func lookup(_ original: PendingReceiptCorrection) async {
        guard !busy, allowed, let journal else { return }
        busy = true
        defer { busy = false }
        notice = nil
        errorText = nil
        do {
            let lookup: PendingReceiptCorrection.Lookup = try await APIClient.shared.request("/purchase-orders",
                pathSegments: original.lookupRoute, cachePolicy: .reloadIgnoringLocalCacheData)
            guard allowed else { return }
            if lookup.status == "NOT_CONFIRMED" && lookup.requestId == original.body.requestId {
                notice = i18n.plan("No confirmation yet. Keep this request for recovery.", "暂未查到确认结果，请保留原请求。")
                return
            }
            guard lookup.status == "CONFIRMED", let result = lookup.result, original.matches(result) else {
                throw URLError(.badServerResponse)
            }
            try finish(original, journal)
        } catch { if allowed { errorText = error.localizedDescription } }
    }

    @MainActor private func submit() async {
        guard !busy, canWrite, let journal, let original = pending ?? request else { return }
        let replaying = pending != nil
        busy = true
        defer { busy = false }
        errorText = nil
        notice = nil
        do {
            if let stored = try journal.read() {
                guard stored == pending else { pending = stored; return }
            } else if replaying {
                // Another window already resolved this submission.
                dismiss()
                completed()
                return
            }
            try journal.save(original)
            pending = original
            let result: PendingReceiptCorrection.Result = try await APIClient.shared.request("/purchase-orders",
                pathSegments: original.route, method: "POST", body: original.body, expectedServerURL: session?.server)
            guard allowed else { return }
            guard original.matches(result) else { throw URLError(.badServerResponse) }
            try finish(original, journal)
        } catch {
            guard allowed else { return }
            errorText = error.localizedDescription
            if !PendingReceiptCorrection.keepAfterFailure(error, replaying: replaying) {
                do {
                    try journal.resolve(original)
                    pending = nil
                    impact = nil
                    if (error as? APIError)?.code == "CONTRACT_VERSION_CONFLICT" { await reload(conflict: true) }
                } catch { errorText = error.localizedDescription }
            }
        }
    }

    @MainActor private func finish(_ request: PendingReceiptCorrection, _ journal: ReceiptCorrectionJournal) throws {
        try journal.resolve(request)
        dismiss()
        completed()
    }
}


struct ReceiptImpactSections: View {
    @EnvironmentObject private var i18n: I18nStore
    let impact: PurchaseReceiptImpact

    var body: some View {
        Section(i18n.plan("Simulated impact", "模拟影响")) {
            if let count = impact.inventoryQty {
                LabeledContent(i18n.plan("Inventory change", "库存变动"), value: String(count))
            }
            if let amount = impact.costAmount {
                LabeledContent(i18n.plan("Cost reversed", "冲正成本"), value: AppFormat.money(amount))
            }
            if let remaining = impact.remainingQty {
                LabeledContent(i18n.plan("Retained quantity", "保留数量"), value: String(remaining))
            }
            if let before = impact.statusBefore, let after = impact.statusAfter {
                LabeledContent(i18n.plan("Container", "集装箱"), value: i18n.t("status." + before) + " → " + i18n.t("status." + after))
            }
            if let before = impact.receiptStatusBefore, let after = impact.receiptStatusAfter {
                LabeledContent(i18n.plan("Receipt", "收货"), value: state(before) + " → " + state(after))
            }
            if !impact.allowed || !impact.reasons.isEmpty {
                Text(i18n.plan("Correction blocked", "无法更正")).foregroundStyle(Theme.danger)
                ForEach(impact.reasons.indices, id: \.self) { index in
                    Text(impact.reasons[index]).foregroundStyle(Theme.danger)
                }
            }
        }
        if let bills = impact.bills {
            Section(i18n.plan("Affected bills", "受影响账单")) {
                if bills.isEmpty { Text(i18n.plan("No affected bills", "无受影响账单")) }
                ForEach(bills.indices, id: \.self) { index in
                    let bill = bills[index]
                    VStack(alignment: .leading, spacing: 5) {
                        Text(bill.id ?? i18n.plan("Proposed new bill", "拟新增账单")).font(.headline)
                        if let action = bill.action { Text(state(action)) }
                        LabeledContent(i18n.plan("Amount", "金额"), value: bill.amount?.text ?? "—")
                        LabeledContent(i18n.plan("Paid", "已付"), value: bill.amountPaid?.text ?? "—")
                        Text([bill.status, bill.afterStatus].compactMap { $0 }.map(state).joined(separator: " → "))
                    }
                }
            }
        }
    }

    private func state(_ value: String) -> String {
        switch value {
        case "ACTIVE": return i18n.plan("Active", "有效")
        case "REVERSED": return i18n.plan("Reversed", "已冲正")
        case "PARTIALLY_REVERSED": return i18n.plan("Partially reversed", "部分冲正")
        case "RETIRE": return i18n.plan("Void original bill", "作废原账单")
        case "RETAIN": return i18n.plan("Retain bill", "保留账单")
        case "CREATE": return i18n.plan("Create bill", "创建账单")
        case "DUE": return i18n.plan("Due", "待付")
        case "PAID": return i18n.plan("Paid", "已付")
        case "VOID": return i18n.plan("Void", "已作废")
        default: return value
        }
    }
}
