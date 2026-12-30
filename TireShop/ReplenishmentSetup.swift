import SwiftUI

struct PlanningSetupCatalog: Decodable {
    struct Supplier: Decodable, Identifiable { let id, name: String }
    let skus: [SubstituteCatalog.Item]
    let suppliers: [Supplier]
}

private extension JSONValue {
    var setupArray: [JSONValue]? {
        guard case .array(let values) = self else { return nil }
        return values
    }
    var setupText: String? {
        switch self {
        case .string(let value): return value
        case .number(let value): return NSDecimalNumber(value: value).stringValue
        default: return nil
        }
    }
}

struct PlanningEvidence: Equatable {
    var source = ""
    var owner = ""
    var start = ShopClock.dayString(from: Date())
    var end = ShopClock.dayString(from: Date())
    var evidence = ""

    init() {}

    init(previous: [String: JSONValue], owner: String) {
        source = previous["sourceId"]?.setupText ?? ""
        self.owner = previous["ownerId"]?.setupText ?? owner
        start = previous["effectiveFrom"]?.setupText ?? start
        end = previous["effectiveTo"]?.setupText ?? end
        evidence = previous["evidence"]?.setupText ?? ""
    }

    var valid: Bool {
        CheckDates.isValid(start) && CheckDates.isValid(end) && start <= end &&
            [source, owner, evidence].allSatisfy { $0.nilIfBlank != nil && $0.utf16.count <= 4000 }
    }

    func next(_ previous: JSONValue?, confirmed: Bool = true) -> JSONValue? {
        guard valid, previous == nil || previous?.planObject != nil else { return nil }
        var record = previous?.planObject ?? [:]
        var revision = 1.0
        if let prior = record["version"] {
            guard case .number(let old) = prior, (1..<1e9).contains(old), old.rounded() == old else { return nil }
            revision = old + 1
        }
        // The service stamps identity and time when saving reviewed facts.
        record["confirmedAt"] = nil
        record["confirmedBy"] = nil
        record["version"] = .number(revision)
        record["confirmed"] = .bool(confirmed)
        record["sourceId"] = .string(source.trimmingCharacters(in: .whitespacesAndNewlines))
        record["ownerId"] = .string(owner.trimmingCharacters(in: .whitespacesAndNewlines))
        record["evidence"] = .string(evidence.trimmingCharacters(in: .whitespacesAndNewlines))
        record["effectiveFrom"] = .string(start)
        record["effectiveTo"] = .string(end)
        return .object(record)
    }
}

struct PlanningSetupDraft: Equatable {
    enum Kind: String, CaseIterable {
        case offer, cutoffCoverage, demandCoverage, salesFact, historicalAvailability, additionalSupplies, override, confirmation
    }
    let kind: Kind
    var proof = PlanningEvidence()
    var skuId = ""
    var supplierId = ""
    var lead = ""
    var moq = ""
    var pack = ""
    var priority = ""
    var cost = ""
    var day = ""
    var demand = ""
    var supply = ""
    var start = ""
    var end = ""
    var quantity = ""
    var key = ""
    var reference = ""
    var transfer = false
    var additional = false
    var daily = false
    var confirmed = true
    var reason = ""
    let recordId = UUID().uuidString

    private func whole(_ text: String, min: Int = 0, max: Int = 1_000_000_000) -> Double? {
        guard let value = Int(text), (min...max).contains(value) else { return nil }
        return Double(value)
    }
    private func number(_ text: String) -> Double? {
        guard let amount = Double(text.replacingOccurrences(of: ",", with: ".")),
              amount.isFinite, (0...1e9).contains(amount) else { return nil }
        return amount
    }

    private var groupId: String { "setup:" + skuId }
    private var candidateId: String { "setup-candidate:" + skuId }

    /// A simple offer can edit its own singleton only. Never overwrite a custom
    /// group, a second supplier, a detached origin or a membership conflict.
    func supportsOffer(in data: [String: JSONValue]) -> Bool {
        guard !skuId.isEmpty, let groups = data["groups"]?.setupArray else { return false }
        var matched = false
        for item in groups {
            guard let group = item.planObject, let ids = group["memberSkuIds"]?.setupArray, !ids.isEmpty,
                  ids.allSatisfy({ if case .string(let id) = $0 { return id.nilIfBlank != nil }; return false }),
                  group["candidates"] == nil || group["candidates"]?.setupArray != nil else { return false }
            let candidates = group["candidates"]?.setupArray ?? []
            guard ids.contains(.string(skuId)) || group["id"] == .string(groupId) else {
                if candidates.contains(where: { $0.planObject?["id"] == .string(candidateId) }) { return false }
                continue
            }
            guard !matched, group["id"] == .string(groupId), ids == [.string(skuId)],
                  group["name"]?.setupText?.nilIfBlank != nil,
                  case .bool = group["confirmed"], case .number(let revision) = group["version"],
                  (1..<1e9).contains(revision), revision.rounded() == revision,
                  group["parameters"] == nil, group["detachedOrigin"] == nil, group["mode"] == nil,
                  ["segments", "compatibility", "safetyComposition"].allSatisfy({ group[$0] == nil || group[$0] == .array([]) }),
                  candidates.count <= 1 else { return false }
            if let first = candidates.first {
                guard first.planObject?["id"] == .string(candidateId), first.planObject?["skuId"] == .string(skuId) else { return false }
            }
            matched = true
        }
        return true
    }

    mutating func loadOffer(_ id: String, data: [String: JSONValue], canCost: Bool) {
        skuId = id
        let group = data["groups"]?.setupArray?.first { $0.planObject?["id"] == .string(groupId) }?.planObject
        let row = group?["candidates"]?.setupArray?.first?.planObject
        supplierId = row?["supplierId"]?.setupText ?? ""
        lead = row?["leadTimeDays"]?.setupText ?? ""
        moq = row?["moq"]?.setupText ?? ""
        pack = row?["packSize"]?.setupText ?? ""
        priority = row?["priority"]?.setupText ?? ""
        cost = canCost ? row?["cost"]?.setupText ?? "" : ""
    }

    func apply(to data: [String: JSONValue], warehouse: String, catalog: PlanningSetupCatalog?,
               canCost: Bool, canReview: Bool) -> [String: JSONValue]? {
        guard proof.valid, canReview || (kind == .confirmation && !confirmed),
              data["sourceEvidence"] == nil || data["sourceEvidence"]?.planObject != nil,
              data["confirmations"] == nil || data["confirmations"]?.planObject != nil else { return nil }
        var output = data
        var confirmations = data["confirmations"]?.planObject ?? [:]
        var facts = data["sourceEvidence"]?.planObject ?? [:]
        switch kind {
        case .offer:
            guard supportsOffer(in: data), var groups = data["groups"]?.setupArray,
                  let catalog, let item = catalog.skus.first(where: { $0.active && $0.id == skuId }),
                  catalog.suppliers.contains(where: { $0.id == supplierId }),
                  let lead = whole(lead, min: 1, max: 3660), let moq = whole(moq),
                  let pack = whole(pack, min: 1), let priority = whole(priority) else { return nil }
            let index = groups.firstIndex { $0.planObject?["id"] == .string(groupId) }
            var group = index.flatMap { groups[$0].planObject } ?? [:]
            var candidate = group["candidates"]?.setupArray?.first?.planObject ?? [:]
            candidate["id"] = .string(candidateId)
            candidate["skuId"] = .string(skuId)
            candidate["supplierId"] = .string(supplierId)
            candidate["leadTimeDays"] = .number(lead)
            candidate["moq"] = .number(moq)
            candidate["packSize"] = .number(pack)
            candidate["priority"] = .number(priority)
            candidate["confirmed"] = .bool(true)
            // Omission preserves the current price when the server redacts costs.
            if canCost {
                if cost.nilIfBlank == nil { candidate["cost"] = .null }
                else if let value = number(cost) { candidate["cost"] = .number(value) }
                else { return nil }
            } else { candidate["cost"] = nil }
            group["id"] = .string(groupId)
            group["name"] = group["name"] ?? .string([item.sku, item.brand, item.model, item.size].joined(separator: " · "))
            group["version"] = .number((Double(group["version"]?.setupText ?? "") ?? 0) + 1)
            group["confirmed"] = .bool(true)
            group["memberSkuIds"] = .array([.string(skuId)])
            group["compatibility"] = .array([])
            group["candidates"] = .array([.object(candidate)])
            if let index { groups[index] = .object(group) } else { groups.append(.object(group)) }
            output["groups"] = .array(groups)
            for key in ["group:" + groupId, "candidate:" + candidateId] {
                guard let next = proof.next(confirmations[key]) else { return nil }
                confirmations[key] = next
            }
            output["confirmations"] = .object(confirmations)
        case .confirmation:
            guard let key = key.nilIfBlank, key.utf16.count <= 4000,
                  canReview || confirmations[key]?.planObject?["confirmed"] != .bool(true),
                  let next = proof.next(confirmations[key], confirmed: confirmed) else { return nil }
            confirmations[key] = next
            output["confirmations"] = .object(confirmations)
        case .override:
            guard var overrides = (data["overrides"] ?? .array([])).setupArray,
                  let key = key.nilIfBlank, let reason = reason.nilIfBlank, reason.utf16.count <= 4000,
                  let qty = number(quantity), let evidence = proof.next(nil) else { return nil }
            var override: [String: JSONValue] = [
                "id": .string(recordId), "segmentId": .string(key), "reason": .string(reason),
                "effectiveFrom": .string(proof.start), "effectiveTo": .string(proof.end),
                "additional": .bool(additional), "confirmed": .bool(true)
            ]
            if daily { override["dailyRate"] = .number(qty) }
            else {
                guard CheckDates.isValid(day), day >= proof.start, day <= proof.end else { return nil }
                override["qty"] = .number(qty)
                override["date"] = .string(day)
            }
            overrides.append(.object(override))
            output["overrides"] = .array(overrides)
            confirmations["override:" + recordId] = evidence
            output["confirmations"] = .object(confirmations)
        case .additionalSupplies:
            guard let item = catalog?.skus.first(where: { $0.active && $0.id == skuId }),
                  let ref = reference.nilIfBlank, ref.utf16.count <= 4000,
                  let qty = whole(quantity, min: 1), day.isEmpty || CheckDates.isValid(day),
                  var rows = (facts[kind.rawValue] ?? .array([])).setupArray,
                  !rows.contains(where: { $0.planObject?["sourceRef"] == .string(ref) }),
                  var fact = proof.next(nil)?.planObject else { return nil }
            fact["kind"] = .string(transfer ? "TRANSFER" : "EMERGENCY")
            fact["status"] = .string("CONFIRMED")
            fact["id"] = .string(recordId)
            fact["skuId"] = .string(item.id)
            fact["warehouseId"] = .string(warehouse)
            fact["qty"] = .number(qty)
            fact["saleableDate"] = day.isEmpty ? .null : .string(day)
            fact["sourceRef"] = .string(ref)
            if canCost, cost.nilIfBlank != nil {
                guard let value = number(cost) else { return nil }
                fact["cost"] = .number(value)
            }
            rows.append(.object(fact))
            facts[kind.rawValue] = .array(rows)
            output["sourceEvidence"] = .object(facts)
        case .cutoffCoverage, .demandCoverage, .salesFact, .historicalAvailability:
            guard var fact = proof.next(facts[kind.rawValue])?.planObject else { return nil }
            if kind == .cutoffCoverage {
                guard CheckDates.isValid(day), day >= proof.start, day <= proof.end,
                      let demand = whole(demand), let supply = whole(supply) else { return nil }
                fact["businessDate"] = .string(day)
                fact["remainingDayDemandQty"] = .number(demand)
                fact["remainingDaySupplyQty"] = .number(supply)
            } else if kind == .historicalAvailability {
                guard CheckDates.isValid(start), CheckDates.isValid(end), start <= end, let days = whole(quantity) else { return nil }
                fact["startDate"] = .string(start)
                fact["endDate"] = .string(end)
                fact["availableDays"] = .number(days)
            } else {
                if kind == .salesFact {
                    guard CheckDates.isValid(start) else { return nil }
                    fact["coverageFrom"] = .string(start)
                }
                fact["verified"] = .bool(true)
            }
            facts[kind.rawValue] = .object(fact)
            output["sourceEvidence"] = .object(facts)
        }
        return output
    }
}

private extension PlanningSetupDraft.Kind {
    @MainActor func label(_ i18n: I18nStore) -> String {
        switch self {
        case .offer: return i18n.plan("Single SKU offer", "单 SKU 报价")
        case .cutoffCoverage: return i18n.plan("Remaining demand and supply", "当日剩余供需")
        case .demandCoverage: return i18n.plan("Outstanding demand verification", "未完成需求核对")
        case .salesFact: return i18n.plan("Sales coverage", "销售记录覆盖")
        case .historicalAvailability: return i18n.plan("Historical availability", "历史库存可用性")
        case .additionalSupplies: return i18n.plan("Additional arrival", "额外到货")
        case .override: return i18n.plan("Forecast override", "预测调整")
        case .confirmation: return i18n.plan("Confirmation evidence", "确认凭证")
        }
    }
}

struct PlanningSetupScreen: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    let warehouseId: String
    @Binding var data: [String: JSONValue]
    @State private var catalog: PlanningSetupCatalog?
    @State private var error: String?
    @State private var updated: String?
    @State private var edit: PlanningSetupDraft?
    @State private var search = ""

    private var canReview: Bool { auth.has("replenishment.review") }
    private var allowed: Bool {
        auth.has("replenishment.view") && auth.has("replenishment.manage") &&
        auth.has("replenishment.evidence.view") && auth.user?.isDemo != true
    }
    private var confirmations: [String: JSONValue] { data["confirmations"]?.planObject ?? [:] }
    private var facts: [String: JSONValue] { data["sourceEvidence"]?.planObject ?? [:] }

    var body: some View {
        List {
            if allowed {
                if let error { InlineErrorText(message: error) }
                if let updated { Label(updated, systemImage: "checkmark.circle").foregroundStyle(Theme.primary) }
                Section {
                    ForEach(PlanningSetupDraft.Kind.allCases, id: \.self) { kind in
                        if canReview || kind == .confirmation {
                            Button { open(kind) } label: {
                                Label(kind.label(i18n), systemImage: "plus.circle")
                            }.disabled(catalog == nil && (kind == .offer || kind == .additionalSupplies))
                        }
                    }
                } footer: {
                    Text(i18n.plan("Apply each change here, then save a new version in planning settings.",
                                   "在此应用各项变更，随后返回计划设置保存新版本。"))
                }
                if !confirmations.isEmpty {
                    Section(i18n.plan("Confirmation records", "确认记录")) {
                        ForEach(confirmations.keys.sorted().filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) }, id: \.self) { key in
                            let record = confirmations[key]?.planObject ?? [:]
                            DisclosureGroup(key) {
                                evidenceDetails(record)
                                if canReview || record["confirmed"] != .bool(true) {
                                    Button(i18n.plan("Edit evidence", "编辑凭证")) { open(.confirmation, key: key) }
                                }
                            }
                        }
                    }
                }
                Section(i18n.plan("Recorded sources", "已记录来源")) {
                    ForEach(facts.keys.sorted(), id: \.self) { key in
                        let name = PlanningSetupDraft.Kind(rawValue: key)?.label(i18n) ?? i18n.planStatus(key)
                        if let record = facts[key]?.planObject {
                            DisclosureGroup(name) { evidenceDetails(record) }
                        } else if let rows = facts[key]?.setupArray, !rows.isEmpty {
                            DisclosureGroup(name + " · \(rows.count)") {
                                ForEach(rows.indices, id: \.self) { index in evidenceDetails(rows[index].planObject ?? [:]) }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(i18n.plan("SKU offers and evidence", "SKU 报价与凭证"))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: i18n.plan("Confirmation key", "确认键"))
        .task {
            guard allowed else { return }
            let session = AppSessionIdentity(auth)
            do {
                let result: PlanningSetupCatalog = try await ReplenishmentAPI.load("catalog", ["warehouseId": warehouseId])
                if session.isCurrent(auth), !Task.isCancelled, allowed { catalog = result }
            } catch { if session.isCurrent(auth) && !Task.isCancelled { self.error = error.localizedDescription } }
        }
        .sheet(item: $edit) { draft in
            PlanningEvidenceEditor(warehouse: warehouseId, data: data, catalog: catalog, draft: draft) { result in
                guard allowed else { return }
                data = result
                updated = draft.kind.label(i18n) + " · " + i18n.plan("Pending save", "待保存")
                edit = nil
            }
        }
    }

    private func evidenceDetails(_ record: [String: JSONValue]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(record["sourceId"]?.setupText ?? "—").fontWeight(.semibold)
            if let text = record["evidence"]?.setupText { Text(text) }
            Text([record["effectiveFrom"]?.setupText, record["effectiveTo"]?.setupText].compactMap { $0 }.joined(separator: " – "))
            Text([record["ownerId"]?.setupText, record["version"]?.setupText.map { "v" + $0 }].compactMap { $0 }.joined(separator: " · "))
            Text(record["confirmed"] == .bool(true) ? i18n.plan("Confirmed", "已确认") : i18n.plan("Draft", "草稿"))
                .foregroundStyle(.secondary)
        }.font(.footnote).textSelection(.enabled)
    }

    private func open(_ kind: PlanningSetupDraft.Kind, key: String = "") {
        var draft = PlanningSetupDraft(kind: kind)
        let previous = (kind == .confirmation ? confirmations[key] : facts[kind.rawValue])?.planObject ?? [:]
        draft.proof = PlanningEvidence(previous: previous, owner: auth.user?.id ?? "")
        draft.key = key
        draft.confirmed = canReview && previous["confirmed"] != .bool(false)
        draft.day = previous["businessDate"]?.setupText ?? ""
        draft.supply = previous["remainingDaySupplyQty"]?.setupText ?? ""
        draft.demand = previous["remainingDayDemandQty"]?.setupText ?? ""
        draft.start = previous["coverageFrom"]?.setupText ?? previous["startDate"]?.setupText ?? ""
        draft.end = previous["endDate"]?.setupText ?? ""
        draft.quantity = previous["availableDays"]?.setupText ?? ""
        edit = draft
    }
}

extension PlanningSetupDraft: Identifiable { var id: String { recordId } }

private struct PlanningEvidenceEditor: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss
    let warehouse: String
    let data: [String: JSONValue]
    let catalog: PlanningSetupCatalog?
    @State var draft: PlanningSetupDraft
    let apply: ([String: JSONValue]) -> Void
    @State private var search = ""
    @State private var attested = false

    private var canCost: Bool { auth.has("replenishment.cost.view") }
    private var canReview: Bool { auth.has("replenishment.review") }
    private var allowed: Bool {
        auth.has("replenishment.view") && auth.has("replenishment.manage") &&
        auth.has("replenishment.evidence.view") && auth.user?.isDemo != true
    }
    private var value: [String: JSONValue]? {
        guard allowed else { return nil }
        return draft.apply(to: data, warehouse: warehouse, catalog: catalog, canCost: canCost, canReview: canReview)
    }

    var body: some View {
        NavigationStack {
            Form {
                if allowed {
                    attributes
                    Section(i18n.plan("Source and owner", "来源与责任人")) {
                        TextField(i18n.plan("Source ID", "来源 ID"), text: $draft.proof.source)
                        TextField(i18n.plan("Owner ID", "责任人 ID"), text: $draft.proof.owner)
                        date(i18n.plan("From", "生效日"), $draft.proof.start)
                        date(i18n.plan("Through", "截止日"), $draft.proof.end)
                        TextField(i18n.plan("Evidence", "凭证依据"), text: $draft.proof.evidence, axis: .vertical)
                    }
                    Section {
                        if draft.kind != .confirmation || draft.confirmed {
                            Toggle(attestation, isOn: $attested)
                        }
                        Button(i18n.plan("Apply to draft", "应用到草稿")) {
                            guard let value, attested || (draft.kind == .confirmation && !draft.confirmed) else { return }
                            apply(value)
                        }.disabled(value == nil || (!attested && (draft.kind != .confirmation || draft.confirmed)))
                    } footer: {
                        if value == nil {
                            Text(i18n.plan("Check all required fields, quantities and effective dates. Use YYYY-MM-DD for dates.",
                                           "请核对必填项、数量和生效日期。日期格式为 YYYY-MM-DD。"))
                        }
                    }
                }
            }
            .navigationTitle(draft.kind.label(i18n))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(i18n.plan("Cancel", "取消")) { dismiss() } }
            }
            .onChange(of: draft) { attested = false }
        }
    }

    private var attestation: String {
        switch draft.kind {
        case .offer: return i18n.plan("I verified the supplier offer and single-SKU scope.", "我已核实供应商报价和单品范围。")
        case .cutoffCoverage: return i18n.plan("I verified both remaining quantities for this business date.", "我已核实该业务日的两项剩余数量。")
        case .demandCoverage: return i18n.plan("I verified all outstanding customer demand at this warehouse.", "我已核对此仓库的全部未完成客户需求。")
        default: return i18n.plan("I verified these facts against the stated source.", "我已对照所填来源核实以上事实。")
        }
    }

    @ViewBuilder private var attributes: some View {
        switch draft.kind {
        case .offer, .additionalSupplies:
            sku
            if draft.kind == .offer {
                Section {
                    Picker(i18n.plan("Supplier", "供应商"), selection: $draft.supplierId) {
                        Text("—").tag("")
                        ForEach(catalog?.suppliers ?? []) { item in Text(item.name).tag(item.id) }
                    }
                    amount(i18n.plan("Lead days", "交期天数"), $draft.lead)
                    amount(i18n.plan("Minimum order", "最小订购量"), $draft.moq)
                    amount(i18n.plan("Pack size", "包装数量"), $draft.pack)
                    amount(i18n.plan("Priority", "优先级"), $draft.priority)
                }
            } else {
                Section {
                    TextField(i18n.plan("Source reference", "来源单号"), text: $draft.reference)
                    Toggle(i18n.plan("Transfer instead of emergency purchase", "使用调拨供货"), isOn: $draft.transfer)
                    amount(i18n.plan("Quantity", "数量"), $draft.quantity)
                    date(i18n.plan("Saleable", "可售日"), $draft.day)
                }
            }
            if canCost { amount(i18n.plan("Cost (optional)", "成本（选填）"), $draft.cost, decimal: true) }
        case .cutoffCoverage:
            Section {
                date(i18n.plan("Business date", "业务日期"), $draft.day)
                amount(i18n.plan("Demand remaining today", "当日剩余需求"), $draft.demand)
                amount(i18n.plan("Supply remaining today", "当日剩余供应"), $draft.supply)
            }
        case .salesFact:
            date(i18n.plan("Coverage starts", "覆盖起始日"), $draft.start)
        case .historicalAvailability:
            date(i18n.plan("Start", "开始"), $draft.start)
            date(i18n.plan("End", "结束"), $draft.end)
            amount(i18n.plan("Available days", "有货天数"), $draft.quantity)
        case .confirmation:
            TextField(i18n.plan("Confirmation key", "确认键"), text: $draft.key)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
            if canReview { Toggle(i18n.plan("Confirm evidence", "确认凭证"), isOn: $draft.confirmed) }
        case .override:
            Section {
                TextField(i18n.plan("Segment ID", "需求分段 ID"), text: $draft.key)
                Toggle(i18n.plan("Daily rate", "日均值"), isOn: $draft.daily)
                if !draft.daily { date(i18n.plan("Date", "日期"), $draft.day) }
                amount(i18n.plan("Quantity", "数量"), $draft.quantity, decimal: true)
                Toggle(i18n.plan("Add to existing forecast", "叠加至现有预测"), isOn: $draft.additional)
                TextField(i18n.plan("Reason for adjustment", "调整原因"), text: $draft.reason)
            }
        case .demandCoverage: EmptyView()
        }
    }

    private var sku: some View {
        Section("SKU") {
            if let item = catalog?.skus.first(where: { $0.id == draft.skuId }) {
                Text(item.label)
                if draft.kind == .offer && !draft.supportsOffer(in: data) {
                    Text(i18n.plan("This SKU has custom group or supplier settings. Edit the existing group to preserve them.",
                                   "该 SKU 已有自定义分组或供应商设置，请使用现有分组编辑以保留设置。")).foregroundStyle(Theme.warning)
                }
                Button(i18n.plan("Change SKU", "更换 SKU")) { draft.loadOffer("", data: data, canCost: canCost); search = "" }
            } else {
                TextField(i18n.plan("Search SKU or size", "搜索 SKU 或规格"), text: $search).autocorrectionDisabled()
                if let term = search.nilIfBlank {
                    ForEach((catalog?.skus ?? []).filter { $0.active && $0.label.localizedCaseInsensitiveContains(term) }.prefix(40)) { item in
                        Button(item.label) {
                            if draft.kind == .offer { draft.loadOffer(item.id, data: data, canCost: canCost) }
                            else { draft.skuId = item.id }
                        }
                    }
                }
            }
        }
    }

    private func amount(_ label: String, _ value: Binding<String>, decimal: Bool = false) -> some View {
        LabeledContent(label) {
            TextField("—", text: value).multilineTextAlignment(.trailing).keyboardType(decimal ? .decimalPad : .numberPad)
        }
    }

    private func date(_ label: String, _ value: Binding<String>) -> some View {
        LabeledContent(label) { TextField("YYYY-MM-DD", text: value).multilineTextAlignment(.trailing) }
    }
}
