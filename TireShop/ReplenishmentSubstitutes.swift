import SwiftUI

struct SubstituteCatalog: Decodable {
    struct Item: Decodable, Identifiable {
        let id, sku, brand, model, size: String
        let category, position: String?
        let active: Bool
        var label: String { [brand, model, size, sku, category, position].compactMap { $0 }.joined(separator: " · ") }
    }
    let skus: [Item]
}

struct SubstituteGroup: Decodable, Identifiable {
    let id, name: String
    let mode: String?
    let confirmed: Bool?
    let memberSkuIds: [String]
    let compatibility: [SubstituteEdge]?
}

struct SubstituteEdge: Codable, Hashable {
    let fromSkuId, toSkuId: String
    var effectiveFrom: String?
    var effectiveTo: String?
    var requiredConditions: [String]?
    var confirmed: Bool?
    var direction: Self { Self(fromSkuId: fromSkuId, toSkuId: toSkuId) }
}

struct SubstitutePair: Encodable, Equatable {
    let warehouseId: String
    let expectedVersion: Int
    let fromSkuId, toSkuId: String
    let confirmed: Bool
    let bidirectional, reverseConfirmed: Bool?
    let effectiveFrom, effectiveTo: String?
    let requiredConditions: [String]?

    init?(proposal: SubstituteProposal, groups: [SubstituteGroup], verified: Bool,
          bothWays: Bool, reverseVerified: Bool, confirm: Bool, canReview: Bool) {
        let ids = proposal.memberSkuIds
        guard verified, ids.count == 2, ids[0] != ids[1], ids.allSatisfy({ $0.nilIfBlank != nil && $0.utf16.count <= 100 }),
              proposal.validTerms, !bothWays || reverseVerified else { return nil }
        let current = groups.first { $0.memberSkuIds.contains(ids[0]) }
        if let other = groups.first(where: { $0.memberSkuIds.contains(ids[1]) }), other.id != current?.id { return nil }
        let forward = SubstituteEdge(fromSkuId: ids[0], toSkuId: ids[1])
        let reverse = SubstituteEdge(fromSkuId: ids[1], toSkuId: ids[0])
        let selected = bothWays ? [forward, reverse] : [forward]
        // Quick changes cannot remove evidence or replace a group's approved scope.
        let existing = (current?.compatibility ?? []).filter { selected.contains($0.direction) }
        if existing.contains(where: { $0.effectiveFrom != nil || $0.effectiveTo != nil || $0.requiredConditions?.isEmpty == false }) {
            return nil
        }
        let conditional = proposal.effectiveFrom != nil || proposal.effectiveTo != nil || proposal.requiredConditions?.isEmpty == false
        guard !confirm || (canReview && !conditional) else { return nil }
        if current?.mode != nil {
            guard !conditional, existing.count == selected.count, existing.allSatisfy({ $0.confirmed == confirm }) else { return nil }
        }
        warehouseId = proposal.warehouseId
        expectedVersion = proposal.expectedVersion
        fromSkuId = ids[0]
        toSkuId = ids[1]
        confirmed = confirm
        bidirectional = bothWays ? true : nil
        reverseConfirmed = bothWays ? true : nil
        effectiveFrom = proposal.effectiveFrom
        effectiveTo = proposal.effectiveTo
        requiredConditions = proposal.requiredConditions
    }
}

struct SubstituteProposal: Encodable, Equatable {
    let warehouseId: String
    let expectedVersion: Int
    let groupId: String?
    var memberSkuIds: [String]
    var mode: String
    var active: Bool
    var directions: [SubstituteEdge]?
    var effectiveFrom: String?
    var effectiveTo: String?
    var requiredConditions: [String]?
    var reason: String
    var confirmed: Bool?
    var previewToken: String?

    var validTerms: Bool {
        let rules = requiredConditions ?? []
        return rules.count <= 20 && Set(rules).count == rules.count &&
            rules.allSatisfy { $0.nilIfBlank != nil && $0.utf16.count <= 200 } &&
            [effectiveFrom, effectiveTo].compactMap { $0 }.allSatisfy(CheckDates.isValid) &&
            (effectiveFrom ?? "") <= (effectiveTo ?? "9999-12-31")
    }

    var valid: Bool {
        let ids = Set(memberSkuIds)
        guard (2...50).contains(ids.count), ids.count == memberSkuIds.count, !ids.contains(""),
              reason.nilIfBlank != nil, reason.utf16.count <= 4000, validTerms else { return false }
        if mode == "ALL_MUTUAL" { return directions == nil }
        guard mode == "DIRECTED", let directions, !directions.isEmpty,
              directions.count == Set(directions.map(\.direction)).count else { return false }
        return directions.allSatisfy {
            $0.fromSkuId != $0.toSkuId && ids.contains($0.fromSkuId) && ids.contains($0.toSkuId)
        }
    }

    func approved(using result: SubstitutePreview, acknowledged: Bool) -> Self? {
        guard valid, acknowledged, result.blockingIssues.isEmpty, result.previewToken.count == 64,
              result.warehouseId == warehouseId, result.configurationVersion == expectedVersion,
              result.mode == mode, result.active == active, groupId == nil || groupId == result.groupId,
              result.memberSkuIds.sorted() == memberSkuIds.sorted() else { return nil }
        var copy = self
        copy.confirmed = true
        copy.previewToken = result.previewToken
        return copy
    }
}

struct SubstitutePreview: Decodable {
    struct Issue: Decodable { let fromSkuId, toSkuId, reason: String }
    struct Change: Decodable {
        let skuId: String
        let retainsOriginalForecast, retainsPurchaseStrategy: Bool
    }
    let warehouseId: String
    let groupId: String?
    let mode, previewToken: String
    let configurationVersion: Int
    let active: Bool
    let memberSkuIds: [String]
    let previousDirections, directions, addedDirections, removedDirections: [SubstituteEdge]
    let blockingIssues: [Issue]
    let restoredMembers, detachedMembers: [Change]?
}

private struct SubstituteSaved: Decodable {
    let groupId: String
    let configuration: PlanningConfiguration
    let relationStatus: String
    let saved: Bool
}

private struct SubstituteTarget: Identifiable {
    let id = UUID()
    let group: SubstituteGroup?
    var pair = false
}

struct PlanningSubstitutes: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    let warehouseId: String
    let onChange: () -> Void

    @State private var catalog = [String: SubstituteCatalog.Item]()
    @State private var groups = [SubstituteGroup]()
    @State private var version: Int?
    @State private var search = ""
    @State private var target: SubstituteTarget?
    @State private var saved: SubstituteSaved?
    @State private var prior: Int?
    @State private var loading = false
    @State private var error: String?
    @State private var calculation: PlanningCreate?
    @State private var created: String?
    @State private var busy = false

    private var canEdit: Bool {
        auth.has("replenishment.view") && auth.has("replenishment.manage") &&
        auth.has("replenishment.evidence.view") && auth.user?.isDemo != true
    }
    private var visible: [SubstituteGroup] {
        guard let term = search.nilIfBlank else { return groups }
        return groups.filter { item in
            item.name.localizedCaseInsensitiveContains(term) ||
                item.memberSkuIds.contains(where: { catalog[$0]?.label.localizedCaseInsensitiveContains(term) == true })
        }
    }

    var body: some View {
        List {
            if let error {
                InlineErrorText(message: error)
                Button(i18n.t("common.retry")) { Task { await load() } }
            }
            if loading || busy { ProgressView() }
            if let version, auth.has("replenishment.view") {
                if let saved, let prior, version == saved.configuration.version {
                    Section(i18n.plan("Saved configuration", "已保存配置") + " · v\(version)") {
                        Text(i18n.planStatus(saved.relationStatus))
                        if saved.saved && auth.has("replenishment.manage") {
                            NavigationLink(i18n.plan("Compare purchase quantities", "比较采购量")) {
                                SubstituteComparisonScreen(warehouseId: warehouseId, version: version, groupId: saved.groupId, prior: prior)
                            }
                        }
                        if canEdit {
                            Button(i18n.plan("Calculate updated plan", "按新配置计算补货计划")) { Task { await calculate(version) } }
                        }
                    }
                }
                if canEdit {
                    Section {
                        Button { target = SubstituteTarget(group: nil, pair: true) } label: {
                            Label(i18n.plan("Add a substitution", "添加替代关系"), systemImage: "arrow.right")
                        }
                        if auth.has("replenishment.review") {
                            Button { target = SubstituteTarget(group: nil) } label: {
                                Label(i18n.plan("Create a group", "新建替代组"), systemImage: "plus")
                            }
                        }
                    }
                }
                Section(i18n.plan("Groups", "分组") + " · v\(version)") {
                    if visible.isEmpty { Text(i18n.plan("No matching groups", "没有匹配的分组")) }
                    ForEach(visible) { group in
                        DisclosureGroup(group.name) {
                            Text(group.confirmed == true ? i18n.plan("Confirmed", "已确认") : i18n.plan("Draft", "草稿"))
                            Text(group.mode == "ALL_MUTUAL" ? i18n.plan("Mutual", "双向互替") : i18n.plan("Directed", "指定方向"))
                            ForEach(group.memberSkuIds, id: \.self) { sku in
                                Text(catalog[sku]?.label ?? sku).font(.subheadline)
                            }
                            if let edges = group.compatibility, !edges.isEmpty {
                                SubstituteLinks(title: i18n.plan("Directions", "替代方向"), edges: edges, catalog: catalog)
                            }
                            NavigationLink(i18n.plan("Safety stock backtest", "安全库存回测")) {
                                PlanningBacktestScreen(warehouseId: warehouseId, groupId: group.id)
                            }
                            if canEdit, auth.has("replenishment.review") {
                                Button(i18n.plan("Edit group", "编辑替代组")) { target = SubstituteTarget(group: group) }
                            }
                        }
                    }
                }
            }
        }
        .disabled(loading || busy)
        .navigationTitle(i18n.plan("Substitute groups", "替代组"))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: i18n.plan("Group or SKU", "分组或 SKU"))
        .task { await load() }
        .refreshable { await load() }
        .sheet(item: $target) { item in
            if let version, canEdit {
                SubstituteEditor(warehouseId: warehouseId, version: version, catalog: catalog, groups: groups, target: item) { result in
                    self.target = nil
                    saved = result
                    prior = version
                    calculation = nil
                    onChange()
                    Task { await load() }
                }
            }
        }
        .navigationDestination(isPresented: Binding(get: { created != nil }, set: { if !$0 { created = nil } })) {
            if let created { PlanningRunScreen(id: created, warehouseId: warehouseId, onChange: onChange) }
        }
    }

    @MainActor private func load() async {
        guard !loading, !busy, auth.has("replenishment.view") else { return }
        let session = AppSessionIdentity(auth)
        loading = true
        error = nil
        defer { loading = false }
        do {
            let scope = ["warehouseId": warehouseId]
            let config: PlanningConfiguration = try await ReplenishmentAPI.load("configuration", scope)
            guard session.isCurrent(auth), config.warehouseId == warehouseId, !Task.isCancelled else { return }
            let values: SubstituteCatalog = try await ReplenishmentAPI.load("catalog", scope)
            guard session.isCurrent(auth), auth.has("replenishment.view"), !Task.isCancelled else { return }
            let data = try JSONEncoder().encode(config.data["groups"] ?? .array([]))
            groups = try JSONDecoder().decode([SubstituteGroup].self, from: data)
            catalog = Dictionary(values.skus.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            version = config.version
        } catch {
            guard session.isCurrent(auth), !Task.isCancelled else { return }
            version = nil
            self.error = error.localizedDescription
        }
    }

    @MainActor private func calculate(_ version: Int) async {
        guard !busy, canEdit else { return }
        let session = AppSessionIdentity(auth)
        let body = calculation ?? PlanningCreate(warehouseId: warehouseId, expectedVersion: version, idempotencyKey: UUID().uuidString)
        guard body.expectedVersion == version else { return }
        busy = true
        calculation = body
        defer { busy = false }
        do {
            let result = try await ReplenishmentAPI.create(body)
            guard session.isCurrent(auth), canEdit else { return }
            guard result.warehouseId == warehouseId && result.configurationVersion == version else { throw URLError(.badServerResponse) }
            calculation = nil
            created = result.id
            onChange()
        } catch { if session.isCurrent(auth) { self.error = error.localizedDescription } }
    }
}

private struct SubstituteLinks: View {
    let title: String
    let edges: [SubstituteEdge]
    let catalog: [String: SubstituteCatalog.Item]

    var body: some View {
        DisclosureGroup(title + " · \(edges.count)") {
            ForEach(edges.indices, id: \.self) { index in
                let edge = edges[index]
                VStack(alignment: .leading) {
                    Text((catalog[edge.fromSkuId]?.sku ?? edge.fromSkuId) + " → " + (catalog[edge.toSkuId]?.sku ?? edge.toSkuId))
                    if edge.effectiveFrom != nil || edge.effectiveTo != nil {
                        Text((edge.effectiveFrom ?? "…") + " – " + (edge.effectiveTo ?? "…"))
                    }
                    if let rules = edge.requiredConditions { Text(rules.joined(separator: " · ")) }
                }.font(.footnote)
            }
        }
    }
}

private struct SubstituteEditor: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss
    let warehouseId: String
    let version: Int
    let catalog: [String: SubstituteCatalog.Item]
    let groups: [SubstituteGroup]
    let target: SubstituteTarget
    let onSaved: (SubstituteSaved) -> Void
    @State private var members: [String] = []
    @State private var mode = "DIRECTED"
    @State private var edges: [SubstituteEdge] = []
    @State private var from = ""
    @State private var to = ""
    @State private var search = ""
    @State private var start = ""
    @State private var end = ""
    @State private var conditions = ""
    @State private var reason = ""
    @State private var active = true
    @State private var preview: SubstitutePreview?
    @State private var reviewed: SubstituteProposal?
    @State private var confirmed = false
    @State private var pairReady = false
    @State private var bothWays = false
    @State private var reverseVerified = false
    @State private var conflicted = false
    @State private var errorText: String?
    @State private var busy = false
    @State private var session: AppSessionIdentity?

    private var allowed: Bool {
        !conflicted && session?.isCurrent(auth) == true && auth.user?.isDemo != true &&
        auth.has("replenishment.view") && auth.has("replenishment.manage") && auth.has("replenishment.evidence.view") &&
        (target.pair || auth.has("replenishment.review"))
    }

    private var proposal: SubstituteProposal {
        let rules = conditions.components(separatedBy: .newlines).compactMap(\.nilIfBlank)
        return SubstituteProposal(warehouseId: warehouseId, expectedVersion: version, groupId: target.group?.id,
            memberSkuIds: members, mode: mode, active: active, directions: mode == "DIRECTED" ? edges : nil,
            effectiveFrom: start.nilIfBlank, effectiveTo: end.nilIfBlank,
            requiredConditions: rules.isEmpty ? nil : rules, reason: reason.nilIfBlank ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                if let errorText { InlineErrorText(message: errorText) }
                if busy { ProgressView() }
                if let preview, reviewed == proposal { review(preview) }
                else {
                    selection
                    if !target.pair { directionFields }
                    Section(i18n.plan("Conditions", "适用条件")) {
                        TextField(i18n.plan("From YYYY-MM-DD", "开始 YYYY-MM-DD"), text: $start)
                        TextField(i18n.plan("Until YYYY-MM-DD", "截止 YYYY-MM-DD"), text: $end)
                        TextField(i18n.plan("One condition per line", "每行一个条件"), text: $conditions, axis: .vertical)
                        if !target.pair {
                            TextField(i18n.plan("Required reason", "必填原因"), text: $reason, axis: .vertical)
                            if target.group != nil { Toggle(i18n.plan("Active", "启用"), isOn: $active) }
                        }
                    }
                    if target.pair {
                        pairActions
                    } else {
                        Section {
                            Button(i18n.plan("Preview group changes", "预览分组变更")) { Task { await send() } }
                                .disabled(!allowed || !proposal.valid)
                        } footer: {
                            Text(i18n.plan("Choose 2–50 SKUs. A directed group needs explicit directions. Enter valid dates and a reason. To withdraw a group, leave its other fields unchanged.", "选择 2–50 个 SKU，指定方向组须添加方向。请填写有效日期和原因。撤销时请保持其他信息不变。"))
                        }
                    }
                }
            }
            .disabled(busy)
            .navigationTitle(target.pair ? i18n.plan("Substitution", "替代关系") : i18n.plan("Substitute group", "替代组"))
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(busy)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(i18n.plan("Close", "关闭")) { dismiss() }.disabled(busy)
                }
            }
            .onChange(of: proposal) { pairReady = false; reverseVerified = false; confirmed = false; preview = nil; reviewed = nil }
            .onChange(of: bothWays) { reverseVerified = false }
            .onAppear {
                guard session == nil else { return }
                session = AppSessionIdentity(auth)
                if let group = target.group {
                    members = group.memberSkuIds
                    mode = group.mode ?? "DIRECTED"
                    edges = group.compatibility?.map(\.direction) ?? []
                    active = group.confirmed ?? false
                }
            }
        }
    }

    private func label(_ sku: String) -> String { catalog[sku]?.sku ?? sku }
    private var results: [SubstituteCatalog.Item] {
        let terms = search.lowercased().split(whereSeparator: \.isWhitespace)
        guard !terms.isEmpty else { return [] }
        return Array(catalog.values.lazy.filter { item in
            guard item.active && !members.contains(item.id) else { return false }
            let label = item.label.lowercased()
            return terms.allSatisfy { label.contains($0) }
        }.prefix(50)).sorted { $0.sku < $1.sku }
    }

    private func pairRequest(confirm: Bool) -> SubstitutePair? {
        SubstitutePair(proposal: proposal, groups: groups, verified: pairReady, bothWays: bothWays,
                       reverseVerified: reverseVerified, confirm: confirm, canReview: auth.has("replenishment.review"))
    }

    @ViewBuilder private var pairActions: some View {
        if members.count == 2 {
            Section {
                Text(label(members[0]) + " → " + label(members[1])).font(.headline)
                Toggle(i18n.plan("I verified this direction", "我已核对替代方向"), isOn: $pairReady)
                Toggle(i18n.plan("Allow both directions", "允许双向替代"), isOn: $bothWays)
                if bothWays {
                    Text(label(members[1]) + " → " + label(members[0])).font(.headline)
                    Toggle(i18n.plan("I verified the reverse direction", "我已单独核对反向替代"), isOn: $reverseVerified)
                }
            }
            Section {
                if auth.has("replenishment.review") {
                    Button(i18n.plan("Confirm substitution", "确认替代关系")) { Task { await send(pair: true, confirmPair: true) } }
                        .disabled(!allowed || pairRequest(confirm: true) == nil)
                }
                Button(i18n.plan("Save as draft", "保存为草稿")) { Task { await send(pair: true) } }
                    .disabled(!allowed || pairRequest(confirm: false) == nil)
            } footer: {
                if !proposal.validTerms {
                    Text(i18n.plan("Check the dates and remove duplicate or empty conditions.", "请检查日期并删除重复或空白的条件。"))
                } else if pairReady, (!bothWays || reverseVerified), pairRequest(confirm: false) == nil, pairRequest(confirm: true) == nil {
                    Text(i18n.plan("These SKUs are already in a group or have restrictions. Review the existing group first.", "所选 SKU 已在组内或受条件限制，请先复核现有分组。"))
                } else {
                    Text(i18n.plan("Dated or conditional substitutions require a separate review and can only be saved as drafts here.", "有日期或条件限制的替代关系需要另行审核，此处只能保存为草稿。"))
                }
            }
        }
    }

    @ViewBuilder private var selection: some View {
        Section(i18n.plan("Selected SKUs", "已选 SKU") + " · \(members.count)") {
            ForEach(members, id: \.self) { id in
                Button(role: .destructive) {
                    members.removeAll { $0 == id }
                    edges.removeAll { $0.fromSkuId == id || $0.toSkuId == id }
                    from = ""
                    to = ""
                } label: {
                    Label(catalog[id]?.label ?? id, systemImage: "minus.circle")
                }
            }
            if members.count < (target.pair ? 2 : 50) {
                TextField(i18n.plan("Search SKU, size or model", "搜索 SKU、规格或型号"), text: $search).autocorrectionDisabled()
                ForEach(results) { item in
                    Button { members.append(item.id); search = "" } label: { Label(item.label, systemImage: "plus.circle") }
                }
            }
        }
    }

    @ViewBuilder private var directionFields: some View {
        Section {
            Picker(i18n.plan("Mode", "模式"), selection: $mode) {
                Text(i18n.plan("Directed", "指定方向")).tag("DIRECTED")
                Text(i18n.plan("All mutual", "全部互替")).tag("ALL_MUTUAL")
            }
            if mode == "DIRECTED" {
                ForEach(edges, id: \.self) { edge in
                    Button(role: .destructive) { edges.removeAll { $0 == edge } } label: {
                        Label(label(edge.fromSkuId) + " → " + label(edge.toSkuId), systemImage: "minus.circle")
                    }
                }
                skuPicker(i18n.plan("Original", "原 SKU"), $from)
                skuPicker(i18n.plan("Replacement", "替代 SKU"), $to)
                let edge = SubstituteEdge(fromSkuId: from, toSkuId: to)
                Button(i18n.plan("Add direction", "添加方向")) { edges.append(edge); from = ""; to = "" }
                    .disabled(from.isEmpty || to.isEmpty || from == to || edges.contains(edge))
            }
        } footer: {
            Text(i18n.plan("Technical compatibility does not establish customer acceptance.", "技术适配性不能代替客户同意。"))
        }
    }

    private func skuPicker(_ title: String, _ value: Binding<String>) -> some View {
        Picker(title, selection: value) {
            Text("—").tag("")
            ForEach(members, id: \.self) { id in Text(label(id)).tag(id) }
        }
    }

    @ViewBuilder private func review(_ result: SubstitutePreview) -> some View {
        Section(i18n.plan("Preview", "预览") + " · v\(version)") {
            Text(result.memberSkuIds.map(label).joined(separator: " · "))
            Text(result.active ? i18n.plan("Active", "启用") : i18n.plan("Withdrawn", "撤销"))
            Text(proposal.reason)
            SubstituteLinks(title: i18n.plan("Before", "原有方向"), edges: result.previousDirections, catalog: catalog)
            SubstituteLinks(title: i18n.plan("After", "变更后方向"), edges: result.directions, catalog: catalog)
            SubstituteLinks(title: i18n.plan("Added", "新增"), edges: result.addedDirections, catalog: catalog)
            SubstituteLinks(title: i18n.plan("Removed", "移除"), edges: result.removedDirections, catalog: catalog)
            changes(result.detachedMembers ?? [], title: i18n.plan("Detached", "已移出"))
            changes(result.restoredMembers ?? [], title: i18n.plan("Restored", "已恢复"))
            ForEach(result.blockingIssues.indices, id: \.self) { index in
                let issue = result.blockingIssues[index]
                Text(label(issue.fromSkuId) + " → " + label(issue.toSkuId) + " · " + issue.reason).foregroundStyle(Theme.danger)
            }
            Button(i18n.plan("Return to editing", "返回编辑")) { preview = nil; reviewed = nil; confirmed = false }
        }
        if result.blockingIssues.isEmpty {
            Section {
                Toggle(i18n.plan("I confirm this entire scope", "我确认本次完整范围"), isOn: $confirmed)
                Button(i18n.plan("Save reviewed group", "保存经复核的分组")) { Task { await send(save: true) } }
                    .disabled(!allowed || proposal.approved(using: result, acknowledged: confirmed) == nil)
            }
        }
    }

    @ViewBuilder private func changes(_ rows: [SubstitutePreview.Change], title: String) -> some View {
        ForEach(rows, id: \.skuId) { row in
            VStack(alignment: .leading) {
                Text(title + " · " + label(row.skuId))
                if row.retainsOriginalForecast { Text(i18n.plan("Original forecast retained", "保留原预测")) }
                if row.retainsPurchaseStrategy { Text(i18n.plan("Purchase strategy retained", "保留采购策略")) }
            }.font(.footnote)
        }
    }

    @MainActor private func send(save: Bool = false, pair: Bool = false, confirmPair: Bool = false) async {
        guard !busy, allowed, pair == target.pair else { return }
        let request = proposal
        errorText = nil
        busy = true
        defer { busy = false }
        do {
            let result: SubstituteSaved
            if pair {
                guard let body = pairRequest(confirm: confirmPair) else { return }
                result = try await APIClient.shared.request("/replenishment/substitute-group", method: "PUT", body: body, expectedServerURL: session?.server)
            } else if save {
                guard let preview, reviewed == request, let body = request.approved(using: preview, acknowledged: confirmed) else { return }
                result = try await APIClient.shared.request("/replenishment/substitute-group/scope", method: "PUT", body: body, expectedServerURL: session?.server)
            } else {
                guard request.valid else { return }
                let data: SubstitutePreview = try await APIClient.shared.request("/replenishment/substitute-group/scope/preview", method: "POST",
                                                                                 body: request, expectedServerURL: session?.server)
                guard allowed, request == proposal else { return }
                reviewed = request
                preview = data
                return
            }
            guard allowed else { return }
            guard result.configuration.warehouseId == warehouseId, result.configuration.version >= version else { throw URLError(.badServerResponse) }
            onSaved(result)
        } catch {
            guard allowed else { return }
            if (error as? APIError)?.status == 409 {
                preview = nil
                reviewed = nil
                conflicted = true
                errorText = i18n.plan("Configuration changed. Close and refresh before editing again.", "配置已变更，请关闭并刷新后重试。")
            } else { errorText = error.localizedDescription }
        }
    }
}
