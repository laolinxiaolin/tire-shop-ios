import SwiftUI

struct PurchaseContractLedger: Decodable {
    let version: Int
    let quantityStatus: String
    let lines: [Line]

    struct Amount: Decodable {
        let text: String
        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let string = try? value.decode(String.self) {
                text = string
            } else {
                text = NSDecimalNumber(decimal: try value.decode(Decimal.self)).stringValue
            }
        }
    }
    struct Line: Decodable, Identifiable {
        let id, skuId, skuLabel: String
        let warehouseId, warehouseLabel, fetQuoteBasis, sourceEvidence: String?
        let legacyImported: Bool?
        let currentBusinessDate: String?
        let totalQty: Int?
        let unitPrice, expectedFetPerUnit: Amount?
        let quantities: Balance
        let plans: [Plan]
        let events: [Event]
        var isLegacy: Bool { legacyImported == true || id.hasPrefix("legacy:") }
        var canPlan: Bool { !isLegacy && quantities.U != nil && quantities.planningConflict != true }
    }
    struct Balance: Decodable {
        let Q, C, S, U, R, T, plannedQty, unplannedQty, saleableQty, qcQty, damagedQty: Int?
        let planningConflict: Bool?
    }
    struct Plan: Decodable, Identifiable {
        let id: String
        let qty: Int
        let warehouseId, expectedArrivalDate, saleableDate, sourceEvidence: String?
        let confirmed, cancelled: Bool
    }
    struct Event: Decodable, Identifiable {
        let id, kind: String
        let qty: Int
        let businessDate, disposition, reversedAt, warehouseLabel: String?
        let currentBusinessDate, sourceEvidence, qcSaleableDate, legacyMappingArchivedAt, originalEventId: String?
        let protectedQty, remainingProtectableQty: Int?
        let protectionAvailabilityKnown, factsEditable, qcDateConfirmed: Bool?
        let sourceDocument: Document?
        struct Document: Decodable { let id: String; let ref: String? }
    }
}

struct PurchaseContractDraft: Identifiable {
    let id = UUID()
    let version: Int
    let line: PurchaseContractLedger.Line?
    let isPlan: Bool
    let plan: PurchaseContractLedger.Plan?
    var skuId: String
    var label: String
    var warehouse: String
    var qty: String
    var unitPrice: String
    var fet: String
    var basis: String
    var arrival: String
    var saleable: String
    var confirmed: Bool
    var cancelled: Bool
    var evidence = ""

    init(version: Int, line: PurchaseContractLedger.Line? = nil, isPlan: Bool = false, plan: PurchaseContractLedger.Plan? = nil) {
        self.version = version
        self.line = line
        self.isPlan = isPlan
        self.plan = plan
        skuId = line?.skuId ?? ""
        label = line?.skuLabel ?? ""
        warehouse = (plan == nil ? line?.warehouseId : plan?.warehouseId) ?? ""
        qty = (isPlan ? plan?.qty : line?.totalQty).map(String.init) ?? ""
        unitPrice = line?.unitPrice?.text ?? ""
        fet = line?.expectedFetPerUnit?.text ?? ""
        basis = line?.fetQuoteBasis ?? "PENDING"
        arrival = plan?.expectedArrivalDate ?? ""
        saleable = plan?.saleableDate ?? ""
        confirmed = plan?.confirmed ?? false
        cancelled = plan?.cancelled ?? false
    }

    var method: String { (isPlan ? plan?.id : line?.id) == nil ? "POST" : "PATCH" }
    func pathSegments(order: String) -> [String] {
        var path = [order, "contract-lines"]
        if let line { path.append(line.id) }
        if isPlan { path.append("plans") }
        if let plan { path.append(plan.id) }
        return path
    }

    private func amount(_ input: String, maxDigits: Int) -> JSONValue? {
        guard let input = input.nilIfBlank else { return .null }
        let value = input.replacingOccurrences(of: ",", with: ".")
        guard value.range(of: "^[0-9]{1,\(maxDigits)}([.][0-9]{1,4})?$", options: .regularExpression) != nil,
              let number = Double(value) else { return nil }
        return .number(number)
    }

    var payload: [String: JSONValue]? {
        guard version > 0, line?.isLegacy != true, !skuId.isEmpty, evidence.utf16.count <= 4000 else { return nil }
        var result: [String: JSONValue] = [
            "expectedVersion": .number(Double(version)),
            "warehouseId": warehouse.nilIfBlank.map(JSONValue.string) ?? .null
        ]
        if let evidence = evidence.nilIfBlank { result["sourceEvidence"] = .string(evidence) }
        let count = Int32(qty)
        if isPlan {
            guard let line, line.canPlan || plan != nil,
                  let count, count > 0,
                  arrival.isEmpty || CheckDates.isValid(arrival),
                  saleable.isEmpty || CheckDates.isValid(saleable),
                  !confirmed || (!warehouse.isEmpty && (!arrival.isEmpty || !saleable.isEmpty)) else { return nil }
            result["qty"] = .number(Double(count))
            result["expectedArrivalDate"] = arrival.isEmpty ? .null : .string(arrival)
            result["saleableDate"] = saleable.isEmpty ? .null : .string(saleable)
            result["confirmed"] = .bool(confirmed)
            result["cancelled"] = .bool(cancelled)
        } else {
            guard qty.isEmpty || (count ?? -1) >= 0,
                  let price = amount(unitPrice, maxDigits: 10),
                  let tax = amount(fet, maxDigits: 8),
                  ["PENDING", "INCLUDED", "EXCLUDED"].contains(basis) else { return nil }
            if basis == "INCLUDED", case .number(let priceValue) = price,
               case .number(let taxValue) = tax, taxValue > priceValue { return nil }
            result["skuId"] = .string(skuId)
            result["totalQty"] = count.map { .number(Double($0)) } ?? .null
            result["unitPrice"] = price
            result["expectedFetPerUnit"] = tax
            result["fetQuoteBasis"] = .string(basis)
        }
        return result
    }
}

struct PurchaseContractLedgerScreen: View {
    let orderId: String
    var readOnly = false
    private struct ReceiptTarget: Identifiable {
        let lineId, id: String
        let version: Int
    }
    @State private var change: ContractChange?
    @State private var correction: ReceiptTarget?
    @State private var batch: ReceiptTarget?
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @State private var ledger: PurchaseContractLedger?
    @State private var errorText: String?
    @State private var loading = false
    @State private var draft: PurchaseContractDraft?
    @State private var search = ""
    @State private var generation = UUID()

    private var canAct: Bool {
        !readOnly && !loading && errorText == nil && auth.has("purchasing.view") && auth.user?.isDemo != true
    }
    private var canManage: Bool { canAct && auth.has("purchasing.manage") }

    var body: some View {
        List {
            if auth.has("purchasing.view") {
                if let errorText {
                    InlineErrorText(message: errorText)
                    Button(i18n.plan("Retry", "重试")) { Task { await load() } }
                }
                if loading { ProgressView() }
                if let ledger {
                    if auth.has("purchasing.receive") {
                        PurchaseReceiptRecoveryRow(orderId: orderId, version: ledger.version, readOnly: readOnly) {
                            Task { await load() }
                        }
                    }
                    Section {
                        if ledger.quantityStatus != "RECORDED" {
                            Label(i18n.plan("Some quantities are unconfirmed.", "部分数量待确认。"), systemImage: "exclamationmark.triangle")
                                .foregroundStyle(Theme.warning)
                        }
                        if canManage {
                            Button { draft = PurchaseContractDraft(version: ledger.version) } label: {
                                Label(i18n.plan("Add contract line", "添加合同行"), systemImage: "plus")
                            }
                        }
                        if ledger.lines.isEmpty { Text(i18n.plan("No contract lines", "暂无合同行")) }
                    }
                    ForEach(ledger.lines.filter { search.isEmpty || $0.skuLabel.localizedCaseInsensitiveContains(search) }) { line in
                        lineSection(line, version: ledger.version)
                    }
                }
            }
        }
        .navigationTitle(i18n.plan("Contract quantities", "合同数量"))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "SKU")
        .refreshable { await load() }
        .task(id: AppSessionIdentity(auth)) {
            draft = nil
            change = nil
            correction = nil
            batch = nil
            ledger = nil
            await load()
        }
        .sheet(item: $change) { item in
            ContractChangeSheet(order: orderId, draft: item) {
                change = nil
                ledger = nil
                Task { await load() }
            }
        }
        .sheet(item: $batch) { item in
            PurchaseBatchLinkSheet(orderId: orderId, lineId: item.lineId, version: item.version) {
                batch = nil
                ledger = nil
                Task { await load() }
            }
        }
        .sheet(item: $correction) { item in
            PurchaseReceiptCorrectionSheet(orderId: orderId, lineId: item.lineId, eventId: item.id, version: item.version) {
                correction = nil
                ledger = nil
                Task { await load() }
            }
        }
        .sheet(item: $draft) { item in
            PurchaseContractEditor(orderId: orderId, draft: item) {
                draft = nil
                ledger = nil
                Task { await load() }
            }
        }
    }

    private func lineSection(_ line: PurchaseContractLedger.Line, version: Int) -> some View {
        Section {
            if let name = line.warehouseLabel { Label(name, systemImage: "shippingbox") }
            if line.isLegacy {
                Text(i18n.plan("Legacy line awaiting source review", "历史行待核对来源")).foregroundStyle(.secondary)
            }
            if line.quantities.planningConflict == true {
                Text(i18n.plan("Quantity or planning conflict", "数量或计划冲突")).foregroundStyle(Theme.danger)
            }
            balance(line.quantities)
            if let price = line.unitPrice { LabeledContent(i18n.plan("Unit price", "单价"), value: price.text) }
            if let value = line.expectedFetPerUnit { LabeledContent(i18n.plan("FET per unit", "单件 FET"), value: value.text) }
            if let evidence = line.sourceEvidence { Text(evidence).font(.footnote).foregroundStyle(.secondary) }
            if !line.isLegacy && canManage {
                Button(i18n.plan("Manage batch links", "管理批次关联")) {
                    batch = ReceiptTarget(lineId: line.id, id: line.id, version: version)
                }
                Button(i18n.plan("Edit contract line", "编辑合同行")) {
                    draft = PurchaseContractDraft(version: version, line: line)
                }
            }
            ForEach(line.plans) { plan in
                VStack(alignment: .leading, spacing: 5) {
                    Text(i18n.plan("Delivery plan", "交付计划") + " · \(plan.qty)").font(.headline)
                    Text(plan.cancelled ? i18n.plan("Cancelled", "已取消") :
                            (plan.confirmed ? i18n.plan("Confirmed", "已确认") : i18n.plan("Unconfirmed", "待确认")))
                    if let date = plan.expectedArrivalDate { Text(i18n.plan("Arrival", "到货") + " · " + date) }
                    if let date = plan.saleableDate { Text(i18n.plan("Saleable", "可售") + " · " + date) }
                    if canManage && !line.isLegacy {
                        Button(i18n.plan("Edit plan", "编辑计划")) {
                            draft = PurchaseContractDraft(version: version, line: line, isPlan: true, plan: plan)
                        }
                    }
                }.font(.subheadline)
            }
            if canManage && line.canPlan {
                Button(i18n.plan("Add delivery plan", "添加交付计划")) {
                    draft = PurchaseContractDraft(version: version, line: line, isPlan: true)
                }
            }
            if canManage, !line.isLegacy, let unshipped = line.quantities.U, unshipped > 0 {
                Button(i18n.plan("Cancel unshipped units", "取消未发货数量"), role: .destructive) {
                    change = ContractChange(.cancel(unshipped, line.currentBusinessDate), version: version, lineId: line.id)
                }
            }
            if !line.events.isEmpty {
                DisclosureGroup(i18n.plan("History", "历史记录") + " · \(line.events.count)") {
                    ForEach(line.events) { event in
                        eventRow(event, line: line, version: version)
                    }
                }
            }
        } header: { Text(line.skuLabel).textCase(nil) }
    }

    private func eventRow(_ event: PurchaseContractLedger.Event, line: PurchaseContractLedger.Line, version: Int) -> some View {
        let reversed = event.reversedAt != nil || event.legacyMappingArchivedAt != nil ||
            line.events.contains { $0.kind == "REVERSE" && $0.originalEventId == event.id }
        return VStack(alignment: .leading, spacing: 6) {
            Text("\(event.kind) · \(event.qty)").strikethrough(reversed)
            Text([event.businessDate, event.warehouseLabel, event.disposition].compactMap { $0 }.joined(separator: " · "))
                .font(.footnote).foregroundStyle(.secondary)
            if let source = event.sourceDocument {
                NavigationLink(source.ref ?? source.id, value: AppRoute.containerDetail(source.id))
            }
            if let evidence = event.sourceEvidence?.nilIfBlank {
                Text(evidence).font(.footnote)
            }
            if canAct && !reversed && (canManage ||
                (auth.has("purchasing.receive") && ["RECEIVE", "RELEASE"].contains(event.kind))) {
                Menu {
                    if auth.user?.isAdmin == true && event.factsEditable == true {
                        Button(i18n.plan("Verify date and evidence", "核实日期和凭证")) {
                            change = ContractChange(.facts(event), version: version, lineId: line.id)
                        }
                    }
                    if canManage && ["SHIP", "RECEIVE", "RELEASE"].contains(event.kind) {
                        Button(i18n.plan("Protected quantity", "受保护数量")) {
                            change = ContractChange(.protection(event), version: version, lineId: line.id)
                        }
                    }
                    if auth.has("purchasing.receive") && ["RECEIVE", "RELEASE"].contains(event.kind) {
                        if event.kind == "RECEIVE" && event.disposition == "QC" {
                            Button(i18n.plan("QC saleable date", "质检可售日期")) {
                                change = ContractChange(.quality(event), version: version, lineId: line.id)
                            }
                        }
                        Button(i18n.plan("Review receipt correction", "复核收货更正")) {
                            correction = ReceiptTarget(lineId: line.id, id: event.id, version: version)
                        }
                    }
                    if canManage && ["SHIP", "CANCEL"].contains(event.kind) {
                        Button(i18n.plan("Reverse event", "冲销记录"), role: .destructive) {
                            change = ContractChange(.reverse(event), version: version, lineId: line.id)
                        }
                    }
                } label: { Label(i18n.plan("Review", "复核"), systemImage: "ellipsis.circle") }
                .buttonStyle(.borderless)
            }
        }
    }

    @ViewBuilder private func balance(_ q: PurchaseContractLedger.Balance) -> some View {
        LabeledContent(i18n.plan("Contract quantity", "合同数量"), value: q.Q.map(String.init) ?? "—")
        LabeledContent(i18n.plan("Unshipped", "未发货"), value: q.U.map(String.init) ?? "—")
        LabeledContent(i18n.plan("In transit", "运输中"), value: q.T.map(String.init) ?? "—")
        LabeledContent(i18n.plan("Received", "已收货"), value: q.R.map(String.init) ?? "—")
        DisclosureGroup(i18n.plan("Quantity breakdown", "数量明细")) {
            LabeledContent(i18n.plan("Shipped", "已发货"), value: q.S.map(String.init) ?? "—")
            LabeledContent(i18n.plan("Cancelled", "已取消"), value: q.C.map(String.init) ?? "—")
            LabeledContent(i18n.plan("Planned", "已计划"), value: q.plannedQty.map(String.init) ?? "—")
            LabeledContent(i18n.plan("Unplanned", "未计划"), value: q.unplannedQty.map(String.init) ?? "—")
            LabeledContent(i18n.plan("Saleable", "可售"), value: q.saleableQty.map(String.init) ?? "—")
            LabeledContent(i18n.plan("QC", "质检"), value: q.qcQty.map(String.init) ?? "—")
            LabeledContent(i18n.plan("Damaged", "损坏"), value: q.damagedQty.map(String.init) ?? "—")
        }
    }

    @MainActor private func load() async {
        let session = AppSessionIdentity(auth)
        let token = UUID()
        generation = token
        errorText = nil
        loading = true
        defer { if generation == token { loading = false } }
        guard auth.has("purchasing.view") else { return }
        do {
            let path = [orderId, "quantity-ledger"]
            let result: PurchaseContractLedger = try await APIClient.shared.request("/purchase-orders", pathSegments: path, cachePolicy: .reloadIgnoringLocalCacheData)
            guard generation == token, session.isCurrent(auth), auth.has("purchasing.view") else { return }
            ledger = result
        } catch {
            if generation == token && session.isCurrent(auth) && !Task.isCancelled { errorText = error.localizedDescription }
        }
    }
}

private struct PurchaseContractEditor: View {
    let orderId: String
    @State var draft: PurchaseContractDraft
    let onSaved: () -> Void
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss
    @State private var warehouses = [Warehouse]()
    @State private var skuSearch = false
    @State private var saving = false
    @State private var errorText: String?
    @State private var warehouseError: String?
    @State private var session: AppSessionIdentity?

    private var allowed: Bool {
        session?.isCurrent(auth) == true && auth.has("purchasing.view") && auth.has("purchasing.manage")
    }

    var body: some View {
        NavigationStack {
            Form {
                if let errorText { InlineErrorText(message: errorText) }
                Section("SKU") {
                    if !draft.isPlan && draft.line?.events.isEmpty != false && draft.line?.plans.isEmpty != false {
                        Button(draft.label.nilIfBlank ?? i18n.plan("Select SKU", "选择 SKU")) { skuSearch = true }
                    } else { Text(draft.label) }
                    if let warehouseError { InlineErrorText(message: warehouseError) }
                    Picker(i18n.plan("Warehouse", "仓库"), selection: $draft.warehouse) {
                        Text(i18n.plan("Unassigned", "未指定")).tag("")
                        if !draft.warehouse.isEmpty && !warehouses.contains(where: { $0.id == draft.warehouse }) {
                            Text(draft.warehouse).tag(draft.warehouse)
                        }
                        ForEach(warehouses) { item in Text(item.code + " · " + item.name).tag(item.id) }
                    }
                    TextField(i18n.plan("Quantity", "数量"), text: $draft.qty).keyboardType(.numberPad)
                }
                if draft.isPlan { planFields } else { priceFields }
                Section {
                    TextField(i18n.plan("Source evidence (optional)", "来源凭证（选填）"), text: $draft.evidence, axis: .vertical)
                }
                if draft.payload == nil {
                    Text(draft.isPlan ? i18n.plan("Use a positive quantity and valid dates. Confirmed plans need a warehouse and at least one date.", "数量须大于零，日期须有效。已确认计划须指定仓库和至少一个日期。") :
                            i18n.plan("Choose a SKU, check the quantity and use up to four decimal places for prices.", "请选择 SKU、核对数量，金额最多四位小数。"))
                        .foregroundStyle(.secondary).font(.footnote)
                }
            }
            .disabled(saving)
            .navigationTitle(draft.isPlan ? i18n.plan("Delivery plan", "交付计划") : i18n.plan("Contract line", "合同行"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(i18n.plan("Cancel", "取消")) { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(i18n.plan("Save", "保存")) { Task { await save() } }
                        .disabled(saving || draft.payload == nil || !allowed)
                }
            }
            .interactiveDismissDisabled(saving)
            .sheet(isPresented: $skuSearch) {
                SkuSearchSheet { sku in
                    draft.skuId = sku.id
                    draft.label = sku.sku + " · " + sku.size
                    skuSearch = false
                }
            }
            .task {
                session = AppSessionIdentity(auth)
                do {
                    let list = try await WarehousesAPI().list(activeOnly: true)
                    if allowed { warehouses = list }
                } catch { if allowed { warehouseError = error.localizedDescription } }
            }
        }
    }

    private var priceFields: some View {
        Section {
            LabeledContent(i18n.plan("Unit price", "单价")) {
                TextField("—", text: $draft.unitPrice).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
            }
            Picker("FET", selection: $draft.basis) {
                Text(i18n.plan("Pending", "待定")).tag("PENDING")
                Text(i18n.plan("Included", "包含")).tag("INCLUDED")
                Text(i18n.plan("Excluded", "不含")).tag("EXCLUDED")
            }
            LabeledContent(i18n.plan("FET per unit", "单件 FET")) {
                TextField("—", text: $draft.fet).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
            }
        } footer: { Text(i18n.plan("Blank amounts or quantities are unknown. Zero is a recorded value.", "金额或数量留空表示未知，零为已记录值。")) }
    }

    private var planFields: some View {
        Section {
            LabeledContent(i18n.plan("Arrival", "到仓")) {
                TextField("YYYY-MM-DD", text: $draft.arrival).multilineTextAlignment(.trailing)
            }
            LabeledContent(i18n.plan("Saleable", "可售")) {
                TextField("YYYY-MM-DD", text: $draft.saleable).multilineTextAlignment(.trailing)
            }
            Toggle(i18n.plan("Confirmed", "已确认"), isOn: $draft.confirmed)
            if draft.plan != nil { Toggle(i18n.plan("Cancelled", "已取消"), isOn: $draft.cancelled) }
        }
    }

    @MainActor private func save() async {
        struct Result: Decodable { let id: String }
        guard allowed, !saving, let payload = draft.payload else { return }
        saving = true
        defer { saving = false }
        do {
            let result: Result = try await APIClient.shared.request("/purchase-orders", pathSegments: draft.pathSegments(order: orderId), method: draft.method,
                                                                    body: payload, expectedServerURL: session?.server)
            guard allowed else { return }
            guard !result.id.isEmpty else { throw URLError(.badServerResponse) }
            onSaved()
        } catch { if allowed { errorText = error.localizedDescription } }
    }
}
