import SwiftUI

struct ContractGapReport: Decodable {
    let purchaseOrderId: String
    let expectedPurchaseOrderVersion: Int
    let order: Order
    let gaps: [Gap]
    let recordedLines: [RecordedContractLine]?
    let legacy: [LegacyContractLine]?

    struct Order: Decodable {
        let ref: String
        let contractDate: String?
    }

    struct Assignment: Decodable {
        let responsibleParty: String?
        let sourceEvidence: String
    }

    struct Gap: Decodable {
        let field, sourceType, sourceId: String
        let responsibleParty, blockedReason: String?
        let actionable: Bool?
        let assignment: Assignment?
        let containerId: String?
    }
}

struct ContractChange: Identifiable {
    typealias Event = PurchaseContractLedger.Event
    enum Kind {
        case contractDate(String?)
        case assignment(ContractGapReport.Gap)
        case facts(Event)
        case protection(Event)
        case quality(Event)
        case cancel(Int, String?)
        case reverse(Event)
    }

    let id = UUID()
    let version: Int
    let lineId: String?
    let kind: Kind
    var evidence = ""
    var day = ""
    var quantity = ""
    var owner = ""
    var confirmed = false

    init(_ kind: Kind, version: Int, lineId: String? = nil) {
        self.kind = kind
        self.version = version
        self.lineId = lineId
        switch kind {
        case .contractDate(let date): day = date ?? ""
        case .assignment(let gap):
            owner = gap.assignment?.responsibleParty ?? gap.responsibleParty ?? ""
            evidence = gap.assignment?.sourceEvidence ?? ""
        case .facts(let event):
            day = event.businessDate ?? ""
            evidence = event.sourceEvidence ?? ""
        case .quality(let event):
            day = event.qcSaleableDate ?? ""
            confirmed = event.qcDateConfirmed == true
        case .protection(let event): quantity = event.protectedQty.map(String.init) ?? ""
        case .reverse(let event): day = event.currentBusinessDate ?? ShopClock.dayString(from: Date())
        case .cancel(_, let current): day = current ?? ShopClock.dayString(from: Date())
        }
    }

    @MainActor func allowed(_ auth: AuthStore) -> Bool {
        guard auth.has("purchasing.view"), auth.user?.isDemo != true else { return false }
        switch kind {
        case .quality: return auth.has("purchasing.receive")
        case .contractDate, .assignment, .facts: return auth.user?.isAdmin == true
        default: return auth.has("purchasing.manage")
        }
    }

    var limit: Int? {
        switch kind {
        case .cancel(let unshipped, _): return unshipped
        case .protection(let event):
            guard let current = event.protectedQty, current >= 0 else { return nil }
            if let remaining = event.remainingProtectableQty { return remaining >= current ? remaining : nil }
            return event.protectionAvailabilityKnown == false ? current : nil
        default: return nil
        }
    }

    struct Request: Equatable {
        let path: [String]
        let method: String
        let body: [String: JSONValue]
    }

    func request(order: String) -> Request? {
        guard let note = evidence.nilIfBlank, day.isEmpty || CheckDates.isValid(day) else { return nil }
        var body: [String: JSONValue] = ["expectedVersion": .number(Double(version)), "sourceEvidence": .string(note)]
        let date = day.isEmpty ? JSONValue.null : .string(day)
        let key = JSONValue.string(id.uuidString)
        var method = "PATCH"
        var path = [order, "quantity-ledger"]
        if let lineId { path = [order, "contract-lines", lineId, "events"] }
        switch kind {
        case .contractDate:
            path.append("contract-date")
            body["contractDate"] = date
            body["idempotencyKey"] = key
        case .assignment(let gap):
            path.append("gap-assignment")
            body["sourceType"] = .string(gap.sourceType)
            body["sourceId"] = .string(gap.sourceId)
            body["field"] = .string(gap.field)
            body["responsibleParty"] = owner.nilIfBlank.map(JSONValue.string) ?? .null
            body["idempotencyKey"] = key
        case .facts(let event):
            guard lineId != nil, event.factsEditable == true else { return nil }
            path += [event.id, "facts"]
            body["businessDate"] = date
            body["idempotencyKey"] = key
        case .protection(let event):
            guard lineId != nil, event.reversedAt == nil, let limit,
                  let qty = Int32(quantity), qty >= 0, qty <= limit else { return nil }
            path += [event.id, "protection"]
            body["protectedQty"] = .number(Double(qty))
            body["idempotencyKey"] = key
        case .quality(let event):
            guard lineId != nil, event.kind == "RECEIVE", event.disposition == "QC",
                  event.reversedAt == nil, !confirmed || !day.isEmpty else { return nil }
            path += [event.id, "qc-date"]
            body["saleableDate"] = date
            body["confirmed"] = .bool(confirmed)
        case .cancel(let unshipped, _):
            guard lineId != nil, let qty = Int32(quantity), qty > 0, qty <= unshipped else { return nil }
            method = "POST"
            body["sourceEventId"] = key
            body["kind"] = .string("CANCEL")
            body["qty"] = .number(Double(qty))
            body["businessDate"] = date
        case .reverse(let event):
            guard lineId != nil, ["SHIP", "CANCEL"].contains(event.kind), event.reversedAt == nil,
                  event.legacyMappingArchivedAt == nil else { return nil }
            method = "POST"
            body["sourceEventId"] = key
            body["kind"] = .string("REVERSE")
            body["originalEventId"] = .string(event.id)
            body["qty"] = .number(Double(event.qty))
            body["businessDate"] = date
        }
        return Request(path: path, method: method, body: body)
    }
}

struct ContractGapScreen: View {
    let orderId: String
    let readOnly: Bool
    @EnvironmentObject private var i18n: I18nStore
    @EnvironmentObject private var auth: AuthStore
    @State private var report: ContractGapReport?
    @State private var edit: ContractChange?
    @State private var mapping: MappingSelection?
    @State private var error: String?
    @State private var loading = false
    @State private var generation = UUID()

    var body: some View {
        List {
            if loading { ProgressView() }
            if let error {
                InlineErrorText(message: error)
                Button(i18n.t("common.retry")) { Task { await load() } }
            }
            if let report, auth.user?.isAdmin == true, auth.has("purchasing.view") {
                Section(report.order.ref) {
                    let date = report.order.contractDate ?? "—"
                    LabeledContent(i18n.plan("Contract date", "合同日期"), value: date)
                    if canEdit {
                        Button(i18n.plan("Verify contract date", "核实合同日期")) {
                            edit = ContractChange(.contractDate(report.order.contractDate),
                                                  version: report.expectedPurchaseOrderVersion)
                        }
                    }
                }
                if canEdit, let lines = report.legacy, !lines.isEmpty {
                    matchingOptions(lines)
                }
                Section(i18n.plan("Missing information", "待核实信息") + " · \(report.gaps.count)") {
                    if report.gaps.isEmpty { Text(i18n.plan("No open items", "没有待处理事项")) }
                    ForEach(report.gaps.indices, id: \.self) { index in
                        let gap = report.gaps[index]
                        VStack(alignment: .leading, spacing: 5) {
                            Text(gap.field).font(.headline)
                            Text(gap.sourceType + " · " + gap.sourceId).font(.caption).textSelection(.enabled)
                            if let owner = gap.assignment?.responsibleParty ?? gap.responsibleParty {
                                Label(owner, systemImage: "person")
                            }
                            if let evidence = gap.assignment?.sourceEvidence { Text(evidence) }
                            if let blocker = gap.blockedReason { Text(blocker).foregroundStyle(.secondary) }
                            if canEdit {
                                Button(i18n.plan("Assign reviewer", "指定负责人")) {
                                    edit = ContractChange(.assignment(gap), version: report.expectedPurchaseOrderVersion)
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(i18n.plan("Contract verification", "合同核实"))
        .refreshable { await load() }
        .task(id: AppSessionIdentity(auth)) {
            report = nil
            edit = nil
            mapping = nil
            await load()
        }
        .sheet(item: $mapping) { selection in
            if let report {
                ContractMappingSheet(report: report, selection: selection) {
                    mapping = nil
                    Task { await load() }
                }
            }
        }
        .sheet(item: $edit) { change in
            ContractChangeSheet(order: orderId, draft: change) {
                edit = nil
                Task { await load() }
            }
        }
    }

    private func matchingOptions(_ lines: [LegacyContractLine]) -> some View {
        let sources = Dictionary(grouping: lines.flatMap(\.nativeSources), by: \.containerId)
        return Section(i18n.plan("Match legacy records", "关联历史记录")) {
            ForEach(lines, id: \.lineId) { line in
                Button(line.skuLabel) { mapping = MappingSelection(mode: .line, lines: [line]) }
            }
            Button(i18n.plan("Review entire contract", "复核整个合同")) {
                mapping = MappingSelection(mode: .contract, lines: lines)
            }
            ForEach(sources.keys.sorted(), id: \.self) { id in
                if let first = sources[id]?.first {
                    Button(i18n.plan("Review container", "复核货柜") + " · " + (first.containerRef ?? id)) {
                        mapping = MappingSelection(mode: .container(id, first.expectedContainerUpdatedAt),
                            lines: lines.filter { $0.nativeSources.contains { $0.containerId == id } })
                    }
                }
            }
        }
    }

    private var canEdit: Bool {
        !readOnly && !loading && error == nil && auth.user?.isAdmin == true && auth.user?.isDemo != true
    }

    private func load() async {
        guard auth.user?.isAdmin == true, auth.has("purchasing.view") else { return }
        let session = AppSessionIdentity(auth)
        let token = UUID()
        generation = token
        loading = true
        error = nil
        defer { if generation == token { loading = false } }
        do {
            let reply: ContractGapReport = try await APIClient.shared.request(
                "/purchase-orders", pathSegments: [orderId, "quantity-ledger", "gaps"],
                cachePolicy: .reloadIgnoringLocalCacheData)
            guard token == generation, session.isCurrent(auth), !Task.isCancelled else { return }
            guard reply.purchaseOrderId == orderId else { throw URLError(.badServerResponse) }
            report = reply
        } catch {
            if token == generation, session.isCurrent(auth), !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

struct ContractChangeSheet: View {
    let order: String
    @State var draft: ContractChange
    let completed: () -> Void
    @EnvironmentObject private var i18n: I18nStore
    @EnvironmentObject private var auth: AuthStore
    @Environment(\.dismiss) private var dismiss
    @State private var pending: ContractChange.Request?
    @State private var failure: String?
    @State private var busy = false
    @State private var stale = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    switch draft.kind {
                    case .assignment:
                        TextField(i18n.plan("Responsible person", "负责人"), text: $draft.owner)
                        Text(i18n.plan("Leave blank to clear the assignment.", "留空可取消指派。")).font(.footnote)
                    case .contractDate, .facts, .quality:
                        TextField(i18n.plan("Date (YYYY-MM-DD)", "日期 (YYYY-MM-DD)"), text: $draft.day)
                        if case .quality = draft.kind {
                            Toggle(i18n.plan("Saleable date confirmed", "已确认可售日期"), isOn: $draft.confirmed)
                        }
                    case .cancel, .protection:
                        if let limit = draft.limit {
                            Text(i18n.plan("Maximum", "最大值") + " · \(limit)")
                            TextField(i18n.plan("Quantity", "数量"), text: $draft.quantity).keyboardType(.numberPad)
                        } else {
                            Text(i18n.plan("Reconcile the source balance first.", "请先核对来源数量。"))
                        }
                    case .reverse(let event):
                        Text(i18n.plan("Reverse this event", "冲销此记录") + " · \(event.kind) × \(event.qty)")
                    }
                    TextField(i18n.plan("Source evidence and reason", "来源凭证及原因"), text: $draft.evidence,
                              axis: .vertical).lineLimit(2...6)
                }
                .disabled(pending != nil || busy || stale)
                if let failure { InlineErrorText(message: failure) }
                if busy { ProgressView() }
                if stale {
                    Button(i18n.plan("Reload record", "重新加载记录"), action: completed)
                } else {
                    Button(pending != nil ? i18n.t("common.retry") : i18n.t("common.saveChanges")) {
                        Task { await submit() }
                    }
                    .disabled(!draft.allowed(auth) || busy || draft.request(order: order) == nil)
                }
            }
            .navigationTitle(i18n.plan("Contract review", "合同复核"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(i18n.t("common.cancel")) {
                        if pending != nil || stale { completed() } else { dismiss() }
                    }.disabled(busy)
                }
            }
            .interactiveDismissDisabled(busy || pending != nil || stale)
        }
    }

    private func submit() async {
        guard !busy, !stale, draft.allowed(auth), let request = pending ?? draft.request(order: order) else { return }
        busy = true
        failure = nil
        pending = request
        let session = AppSessionIdentity(auth)
        defer { busy = false }
        do {
            let _: EmptyResponse = try await APIClient.shared.request("/purchase-orders", pathSegments: request.path,
                method: request.method, body: request.body, expectedServerURL: session.server)
            guard session.isCurrent(auth) else { return }
            completed()
        } catch {
            guard session.isCurrent(auth) else { return }
            failure = error.localizedDescription
            if let status = (error as? APIError)?.status, (400..<500).contains(status), status != 408 {
                stale = status == 409 || status == 412
                pending = nil
            } else if case .quality = draft.kind {
                // No replay key on the QC endpoint. Read the server state before attempting another write.
                stale = true
            } else {
                failure = i18n.plan("Result unknown. Retry sends the identical request, or cancel to refresh.",
                                    "结果未知。重试将发送相同请求，取消后刷新。")
            }
        }
    }
}
