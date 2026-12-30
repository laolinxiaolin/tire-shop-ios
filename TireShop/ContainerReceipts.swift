import CryptoKit
import SwiftUI

/// Legacy containers have no contract events. Correction IDs refer to the
/// original packing line, even after earlier partial corrections.
struct LegacyReceiptSources: Decodable {
    struct Source: Decodable, Identifiable {
        let id, skuLabel: String
        let qty, originalQty: Int
        let receivedAt: String?
    }
    let version, currentBusinessDate, status: String
    let sources: [Source]

    func selection(_ id: String, quantity: String) -> LegacyReceiptSelection? {
        guard status == "RECEIVED", version.nilIfBlank != nil, CheckDates.isValid(currentBusinessDate),
              let row = sources.first(where: { $0.id == id }), !id.isEmpty,
              let count = Int32(quantity), count > 0, count <= row.qty else { return nil }
        return LegacyReceiptSelection(sourceId: id, sku: row.skuLabel, version: version, day: currentBusinessDate,
                                      qty: Int(count), available: row.qty)
    }
}

struct LegacyReceiptSelection: Equatable {
    let sourceId, sku, version, day: String
    let qty, available: Int

    func matches(_ impact: PurchaseReceiptImpact) -> Bool {
        impact.allowed && impact.reasons.isEmpty && impact.sourceEventId == sourceId &&
            impact.businessDate == day && impact.qty == qty && impact.inventoryQty == -qty &&
            impact.remainingQty == available - qty && impact.costAmount != nil
    }

    func correction(impact: PurchaseReceiptImpact, reason: String) -> ContainerReceiptRequest? {
        guard matches(impact), let reason = reason.nilIfBlank, reason.utf16.count <= 4000 else { return nil }
        return ContainerReceiptRequest(requestId: UUID().uuidString, businessDate: day, expectedVersion: version,
                                       sourceId: sourceId, qty: qty, reason: reason)
    }
}

struct ContainerReceiptRequest: Codable, Equatable {
    let requestId: String
    let businessDate: String?
    var expectedContainerUpdatedAt, cutoverDecision, evidence: String?
    var expectedVersion, sourceId: String?
    var qty: Int?
    var reason: String?

    static func receipt(version: String?, day: String?, decision: String, evidence: String, canConfirm: Bool) -> Self? {
        guard let version = version?.nilIfBlank, day == nil || CheckDates.isValid(day ?? "") else { return nil }
        let choice = decision.nilIfBlank
        let proof = evidence.nilIfBlank
        if let choice {
            guard day != nil, canConfirm, ["INCLUDED", "EXCLUDED"].contains(choice),
                  let proof, proof.utf16.count <= 4000 else { return nil }
        }
        return Self(requestId: UUID().uuidString, businessDate: day, expectedContainerUpdatedAt: version,
                    cutoverDecision: choice, evidence: choice == nil ? nil : proof)
    }

    var isCorrection: Bool { sourceId != nil }
    var action: String { isCorrection ? "receipt-corrections" : "receive" }
    var lookup: String { isCorrection ? "receipt-corrections" : "receive-submissions" }

    struct Result: Decodable {
        let id, status, requestId, sourceEventId, businessDate: String?
        let qty: Int?
    }
    struct Lookup: Decodable {
        let status: String
        let result: Result?
    }

    func confirms(_ result: Result, containerId: String) -> Bool {
        if isCorrection {
            return requestId == result.requestId && sourceId == result.sourceEventId &&
                businessDate == result.businessDate && qty == result.qty
        }
        return result.id == containerId && result.status == "RECEIVED"
    }
}

/// Store one unresolved receipt or correction per operator and container.
/// A retry reuses the exact reviewed body, including the original business day.
protocol ContainerSubmissionPayload: Codable, Equatable {
    static var storageName: String { get }
    var requestId: String { get }
}

extension ContainerReceiptRequest: ContainerSubmissionPayload {
    static let storageName = "ContainerReceiptSubmissions"
}

typealias ContainerReceiptJournal = ContainerSubmissionJournal<ContainerReceiptRequest>

struct ContainerSubmissionJournal<Payload: ContainerSubmissionPayload> {
    private let file: URL

    init(server: String, user: String, container: String, directory: URL? = nil) throws {
        let base = try directory ?? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                             appropriateFor: nil, create: true)
        var folder = base.appendingPathComponent(Payload.storageName, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        let scope = try JSONEncoder().encode([server, user, container])
        let digest = SHA256.hash(data: scope).map { String(format: "%02x", $0) }.joined()
        file = folder.appendingPathComponent(digest)
    }

    func read() throws -> Payload? {
        let data: Data
        do { data = try Data(contentsOf: file) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
        let body = try JSONDecoder().decode(Payload.self, from: data)
        guard body.requestId.nilIfBlank != nil else { throw CocoaError(.fileReadCorruptFile) }
        return body
    }

    @MainActor func stage(_ body: Payload, replaying: Bool) throws {
        let stored = try read()
        if replaying {
            guard stored == body else { throw CocoaError(.fileReadCorruptFile) }
            return
        }
        guard stored == nil else { throw CocoaError(.fileWriteFileExists) }
        try JSONEncoder().encode(body).write(to: file, options: [.atomic, .completeFileProtection])
    }

    @MainActor func resolve(_ body: Payload) throws {
        guard try read() == body else { return }
        try FileManager.default.removeItem(at: file)
    }
}

extension ContainersAPI {
    func legacySources(_ id: String) async throws -> LegacyReceiptSources {
        try await client.request("/containers", pathSegments: [id, "receipt-correction-sources"],
                                 cachePolicy: .reloadIgnoringLocalCacheData)
    }

    func legacyPreview(_ id: String, selection: LegacyReceiptSelection) async throws -> PurchaseReceiptImpact {
        var components = URLComponents()
        components.queryItems = [
            URLQueryItem(name: "sourceId", value: selection.sourceId),
            URLQueryItem(name: "qty", value: String(selection.qty)),
            URLQueryItem(name: "businessDate", value: selection.day)
        ]
        guard let query = components.percentEncodedQuery else { throw URLError(.badURL) }
        return try await client.request("/containers?" + query.replacingOccurrences(of: "+", with: "%2B"),
                                        pathSegments: [id, "receipt-corrections", "preview"],
                                        cachePolicy: .reloadIgnoringLocalCacheData)
    }

    func postReceipt(_ id: String, request: ContainerReceiptRequest, server: String) async throws -> ContainerReceiptRequest.Result {
        try await client.request("/containers", pathSegments: [id, request.action], method: "POST",
                                 body: request, expectedServerURL: server)
    }

    func receiptLookup(_ id: String, request: ContainerReceiptRequest) async throws -> ContainerReceiptRequest.Lookup {
        try await client.request("/containers", pathSegments: [id, request.lookup, request.requestId],
                                 cachePolicy: .reloadIgnoringLocalCacheData)
    }
}

struct ContainerReceiptSheet: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss
    let container: Container
    let onSaved: () -> Void

    @State private var session: AppSessionIdentity?
    @State private var journal: ContainerReceiptJournal?
    @State private var pending: ContainerReceiptRequest?
    @State private var sources: LegacyReceiptSources?
    @State private var sourceId = ""
    @State private var quantity = ""
    @State private var reason = ""
    @State private var preview: PurchaseReceiptImpact?
    @State private var reviewed: LegacyReceiptSelection?
    @State private var dateEnabled = false
    @State private var receiptDate = Date()
    @State private var decision = ""
    @State private var evidence = ""
    @State private var busy = false
    @State private var confirming = false
    @State private var errorText: String?
    @State private var notice: String?

    private var allowed: Bool {
        session?.isCurrent(auth) == true && auth.has("purchasing.receive") && auth.has("purchasing.view")
    }
    private var canSubmit: Bool {
        allowed && auth.user?.isDemo != true && journal != nil &&
            (pending?.cutoverDecision == nil || auth.has("fet.confirm"))
    }
    private var selection: LegacyReceiptSelection? { sources?.selection(sourceId, quantity: quantity) }
    private var request: ContainerReceiptRequest? {
        guard canSubmit else { return nil }
        if let pending { return pending }
        if container.status == "RECEIVED" {
            guard let selection, let preview, reviewed == selection else { return nil }
            return selection.correction(impact: preview, reason: reason)
        }
        guard container.status == "ARRIVED", !container.hasContractLines, !container.lines.isEmpty else { return nil }
        return .receipt(version: container.updatedAt, day: dateEnabled ? CheckDates.string(receiptDate) : nil,
                        decision: dateEnabled ? decision : "", evidence: evidence, canConfirm: auth.has("fet.confirm"))
    }
    private var correcting: Bool { pending?.isCorrection ?? (container.status == "RECEIVED") }
    private var title: String {
        correcting ? i18n.plan("Correct receipt", "更正收货") : i18n.plan("Receive into inventory", "收货入库")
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
                    } else if journal != nil {
                        if correcting { correctionFields } else { receiptFields }
                    }
                    if request != nil || (!correcting && pending == nil) {
                        Button(actionLabel, role: correcting ? .destructive : nil) { confirming = true }
                            .disabled(request == nil)
                    }
                }
            }
            .disabled(busy)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(busy)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(i18n.plan("Close", "关闭")) { dismiss() }.disabled(busy)
                }
            }
            .confirmationDialog(title, isPresented: $confirming, titleVisibility: .visible) {
                Button(actionLabel, role: correcting ? .destructive : nil) { Task { await submit() } }
            } message: {
                Text([container.ref, request?.sourceId.flatMap { skuLabel(for: $0) }, request?.businessDate,
                      request?.qty.map(String.init)].compactMap { $0 }.joined(separator: " · "))
            }
            .task(id: AppSessionIdentity(auth)) {
                if session != nil && !allowed { dismiss(); return }
                session = AppSessionIdentity(auth)
                await reload()
            }
        }
    }

    private var actionLabel: String {
        if pending != nil { return i18n.plan("Retry original request", "重试原请求") }
        return correcting ? i18n.plan("Reverse quantity", "冲正数量") : i18n.plan("Confirm receipt", "确认收货")
    }

    private func skuLabel(for id: String) -> String {
        sources?.sources.first { $0.id == id }?.skuLabel ?? container.lines.first { $0.id == id }?.sku.sku ?? id
    }

    @ViewBuilder private var receiptFields: some View {
        Section {
            LabeledContent(i18n.plan("Tires to receive", "收货数量"), value: String(container.lines.reduce(0) { $0 + $1.qty }))
            ForEach(container.lines) { line in
                LabeledContent(line.sku.sku, value: String(line.qty))
            }
        }
        Section {
            Toggle(i18n.plan("Specify receipt date", "指定收货日期"), isOn: $dateEnabled)
            if dateEnabled {
                AdaptiveDatePicker(i18n.plan("Receipt date", "收货日期"), selection: $receiptDate,
                                   in: Date.distantPast...Date(), displayedComponents: .date)
                    .environment(\.timeZone, ShopClock.calendar.timeZone)
                if auth.has("fet.confirm") {
                    Picker(i18n.plan("FET opening review", "联邦消费税期初复核"), selection: $decision) {
                        Text("—").tag("")
                        Text(i18n.plan("Included", "已计入")).tag("INCLUDED")
                        Text(i18n.plan("Excluded", "未计入")).tag("EXCLUDED")
                    }
                    if !decision.isEmpty {
                        TextField(i18n.plan("Required evidence", "必填凭证"), text: $evidence, axis: .vertical)
                        if evidence.utf16.count > 4000 {
                            Text(i18n.plan("Use at most 4,000 characters.", "限 4000 个字符。")).foregroundStyle(Theme.danger)
                        }
                    }
                }
            }
        } footer: {
            Text(i18n.plan("This posts inventory and the related accounting entries together.",
                           "此操作将同时登记库存和相关会计分录。"))
        }
    }

    @ViewBuilder private var correctionFields: some View {
        Section(i18n.plan("Receipt line", "收货明细")) {
            if let sources {
                LabeledContent(i18n.plan("Posting date", "过账日期"), value: sources.currentBusinessDate)
                if sources.sources.isEmpty {
                    Text(i18n.plan("No receipt quantities remain.", "没有可冲正的收货数量。"))
                } else {
                    Picker("SKU", selection: $sourceId) {
                        ForEach(sources.sources) { row in
                            Text(row.skuLabel + " · \(row.qty) / \(row.originalQty)").tag(row.id)
                        }
                    }
                    .onChange(of: sourceId) {
                        quantity = ""
                        preview = nil
                    }
                    if let row = sources.sources.first(where: { $0.id == sourceId }) {
                        if let date = row.receivedAt {
                            LabeledContent(i18n.plan("Received", "已收货"), value: AppFormat.shortDate(date))
                        }
                        LabeledContent(i18n.plan("Quantity to reverse", "冲正数量")) {
                            TextField("1–\(row.qty)", text: $quantity)
                                .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                        }.onChange(of: quantity) { preview = nil }
                    }
                    TextField(i18n.plan("Required reason", "必填原因"), text: $reason, axis: .vertical)
                    if reason.utf16.count > 4000 {
                        Text(i18n.plan("Use at most 4,000 characters.", "限 4000 个字符。")).foregroundStyle(Theme.danger)
                    }
                    Button(i18n.plan("Preview reversal", "预览冲正")) { Task { await inspect() } }.disabled(selection == nil)
                }
            }
            Button(i18n.plan("Refresh receipt lines", "刷新收货明细")) { Task { await reload() } }
        }
        if let preview, reviewed == selection { ReceiptImpactSections(impact: preview) }
    }

    private func recovery(_ pending: ContainerReceiptRequest) -> some View {
        Section(i18n.plan("Unconfirmed request", "请求待确认")) {
            if let id = pending.sourceId { Text(skuLabel(for: id)).font(.headline) }
            if let qty = pending.qty { LabeledContent(i18n.plan("Quantity", "数量"), value: String(qty)) }
            if let day = pending.businessDate { Text(day) }
            if let reason = pending.reason { Text(reason) }
            if let choice = pending.cutoverDecision { Text(choice) }
            if let proof = pending.evidence { Text(proof) }
            Text(pending.requestId).font(.caption.monospaced()).textSelection(.enabled)
            Button(i18n.plan("Check request status", "查询请求状态")) { Task { await lookup(pending) } }
        }
    }

    @MainActor private func reload() async {
        guard allowed, let session, let user = session.userId, !busy else { return }
        busy = true
        defer { busy = false }
        errorText = nil
        preview = nil
        reviewed = nil
        sources = nil
        journal = nil
        do {
            let file = try ContainerReceiptJournal(server: session.server, user: user, container: container.id)
            pending = try file.read()
            journal = file
            guard pending == nil, correcting else { return }
            let response = try await ContainersAPI().legacySources(container.id)
            guard allowed, !Task.isCancelled else { return }
            sources = response
            if !response.sources.contains(where: { $0.id == sourceId }) {
                sourceId = response.sources.first?.id ?? ""
            }
            quantity = ""
        } catch { if allowed { errorText = error.localizedDescription } }
    }

    @MainActor private func inspect() async {
        guard canSubmit, !busy, pending == nil, let selection else { return }
        busy = true
        defer { busy = false }
        errorText = nil
        notice = nil
        preview = nil
        do {
            let impact = try await ContainersAPI().legacyPreview(container.id, selection: selection)
            guard allowed, !Task.isCancelled, self.selection == selection else { return }
            if impact.allowed && !selection.matches(impact) { throw URLError(.badServerResponse) }
            reviewed = selection
            preview = impact
        } catch { if allowed { errorText = error.localizedDescription } }
    }

    @MainActor private func lookup(_ request: ContainerReceiptRequest) async {
        guard allowed, !busy, let journal else { return }
        busy = true
        defer { busy = false }
        errorText = nil
        notice = nil
        do {
            let result = try await ContainersAPI().receiptLookup(container.id, request: request)
            guard allowed else { return }
            if result.status == "NOT_FOUND" {
                notice = i18n.plan("No confirmation yet. Keep this request for recovery.", "暂未查到确认结果，请保留原请求。")
                return
            }
            guard result.status == "CONFIRMED", let value = result.result,
                  request.confirms(value, containerId: container.id) else { throw URLError(.badServerResponse) }
            try journal.resolve(request)
            onSaved()
        } catch { if allowed { errorText = error.localizedDescription } }
    }

    @MainActor private func submit() async {
        guard !busy, canSubmit, let journal, let request, let session else { return }
        let replaying = pending != nil
        busy = true
        defer { busy = false }
        errorText = nil
        notice = nil
        do {
            try journal.stage(request, replaying: replaying)
            pending = request
            let result = try await ContainersAPI().postReceipt(container.id, request: request, server: session.server)
            guard allowed else { return }
            guard request.confirms(result, containerId: container.id) else { throw URLError(.badServerResponse) }
            try journal.resolve(request)
            onSaved()
        } catch {
            guard allowed else { return }
            errorText = error.localizedDescription
            if !PendingReceiptCorrection.keepAfterFailure(error, replaying: replaying) {
                do {
                    try journal.resolve(request)
                    pending = nil
                    preview = nil
                    sources = nil
                    if (error as? APIError)?.status == 409 {
                        notice = i18n.plan("The receipt changed. Refresh the source before trying again.",
                                           "收货记录已更改，请刷新后再试。")
                    }
                } catch { errorText = error.localizedDescription }
            }
        }
    }
}
