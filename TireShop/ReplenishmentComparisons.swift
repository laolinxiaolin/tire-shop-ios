import SwiftUI

struct PlanningBacktest: Decodable {
    struct Scenario: Decodable {
        struct Group: Decodable {
            let groupId: String
            let report: Report
        }
        let groups: [Group]
    }
    struct Report: Decodable {
        struct Cycle: Decodable { let cutoffDate: String; let reason: String? }
        let cycleCount, stockoutCycleCount: Int
        let cycleNoStockoutRate, quantityFillRate, averageInventoryQty, peakInventoryQty, averageCapital, peakCapital: Double?
        let calibrated: Bool
        let excludedCycles: [Cycle]
    }
    let warehouseId, groupId, evaluationCutoffDate: String
    let normal, fastest: Scenario

    func report(warehouse: String, group: String, expedited: Bool) -> Report? {
        guard warehouse == warehouseId, group == groupId else { return nil }
        return (expedited ? fastest : normal).groups.first { $0.groupId == group }?.report
    }
}

struct PlanningBacktestScreen: View {
    let warehouseId, groupId: String
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @State private var data: PlanningBacktest?
    @State private var errorText: String?

    var body: some View {
        List {
            if let errorText { InlineErrorText(message: errorText) }
            else if let data, auth.has("replenishment.view") {
                LabeledContent(i18n.plan("Evaluated through", "评估截至"), value: data.evaluationCutoffDate)
                ForEach([false, true], id: \.self) { fastest in
                    Section(fastest ? i18n.plan("Fastest", "最快") : i18n.plan("Normal", "常规")) {
                        if let report = data.report(warehouse: warehouseId, group: groupId, expedited: fastest) {
                            metrics(report)
                        } else { Text(i18n.planStatus("INSUFFICIENT")) }
                    }
                }
            } else { ProgressView() }
        }
        .navigationTitle(i18n.plan("Safety stock backtest", "安全库存回测"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    @ViewBuilder private func metrics(_ report: PlanningBacktest.Report) -> some View {
        LabeledContent(i18n.plan("Cycles", "周期数"), value: String(report.cycleCount))
        LabeledContent(i18n.plan("Stockout cycles", "缺货周期"), value: String(report.stockoutCycleCount))
        LabeledContent(i18n.plan("No-stockout rate", "未缺货周期比例"), value: rate(report.cycleNoStockoutRate))
        LabeledContent(i18n.plan("Fill rate", "数量满足率"), value: rate(report.quantityFillRate))
        LabeledContent(i18n.plan("Average inventory", "平均库存"), value: planningNumber(report.averageInventoryQty))
        LabeledContent(i18n.plan("Peak inventory", "峰值库存"), value: planningNumber(report.peakInventoryQty))
        if auth.has("replenishment.cost.view") {
            LabeledContent(i18n.plan("Average capital", "平均资金占用"), value: report.averageCapital.map { AppFormat.money($0) } ?? "—")
            LabeledContent(i18n.plan("Peak capital", "峰值资金占用"), value: report.peakCapital.map { AppFormat.money($0) } ?? "—")
        }
        if !report.excludedCycles.isEmpty {
            DisclosureGroup(i18n.plan("Excluded cycles", "剔除周期") + " · \(report.excludedCycles.count)") {
                ForEach(report.excludedCycles.indices, id: \.self) { index in
                    let cycle = report.excludedCycles[index]
                    Text(cycle.cutoffDate + " · " + (cycle.reason ?? i18n.plan("Restricted", "受限")))
                }
            }
        }
        if !report.calibrated { Text(i18n.plan("Uncalibrated", "尚未校准")).foregroundStyle(Theme.warning) }
    }

    private func rate(_ value: Double?) -> String { value?.formatted(.percent.precision(.fractionLength(1))) ?? "—" }

    @MainActor private func load() async {
        guard auth.has("replenishment.view") else { return }
        let session = AppSessionIdentity(auth)
        errorText = nil
        do {
            let response: PlanningBacktest = try await ReplenishmentAPI.load("automatic-backtest", ["warehouseId": warehouseId, "groupId": groupId])
            guard session.isCurrent(auth), !Task.isCancelled else { return }
            guard response.warehouseId == warehouseId, response.groupId == groupId else { throw URLError(.badServerResponse) }
            data = response
        } catch { if session.isCurrent(auth) && !Task.isCancelled { errorText = error.localizedDescription } }
    }
}

struct SubstituteComparison: Decodable {
    struct Scenario: Decodable {
        struct Side: Decodable {
            let purchaseQty: Double?
            let outputKind: String
            let groupCount: Int
            let riskCodes: [String]
        }
        let before, after: Side
        let delta: Double?
        var partial: Bool {
            [before, after].contains { $0.purchaseQty == nil || $0.outputKind == "PARTIAL_TRIAL" }
        }
    }
    let warehouseId, groupId, capturedAt, sourceIdentity: String
    let baselineVersion, configurationVersion: Int
    let normal, fastest: Scenario
}

struct SubstituteComparisonScreen: View {
    let warehouseId: String
    let version: Int
    let groupId: String
    let prior: Int
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @State private var report: SubstituteComparison?
    @State private var errorText: String?
    private var allowed: Bool { auth.has("replenishment.view") && auth.has("replenishment.manage") }

    var body: some View {
        List {
            if let errorText { InlineErrorText(message: errorText) }
            else if let report, allowed {
                LabeledContent(i18n.plan("Configuration", "配置版本"), value: "v\(prior) → v\(version)")
                Text(AppFormat.dateTime(report.capturedAt)).foregroundStyle(.secondary)
                ForEach([false, true], id: \.self) { fastest in
                    let row = fastest ? report.fastest : report.normal
                    Section(fastest ? i18n.plan("Fastest", "最快") : i18n.plan("Normal", "常规")) {
                        if row.partial {
                            Text(i18n.plan("Partial trial", "部分试算")).foregroundStyle(Theme.warning)
                        } else if row.before.outputKind != "REVIEW_READY" || row.after.outputKind != "REVIEW_READY" {
                            Text(i18n.plan("Trial only", "仅供试算")).foregroundStyle(Theme.warning)
                        }
                        LabeledContent(i18n.plan("Before", "变更前"), value: planningNumber(row.before.purchaseQty))
                        LabeledContent(i18n.plan("After", "变更后"), value: planningNumber(row.after.purchaseQty))
                        LabeledContent(i18n.plan("Change", "变化"), value: planningNumber(row.partial ? nil : row.delta))
                        if !row.after.riskCodes.isEmpty { Text(row.after.riskCodes.joined(separator: " · ")).font(.footnote) }
                    }
                }
            } else { ProgressView() }
        }
        .navigationTitle(i18n.plan("Purchase quantities", "采购量"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    @MainActor private func load() async {
        struct Request: Encodable {
            let warehouseId: String
            let expectedVersion, baselineVersion: Int
            let groupId: String
        }
        guard allowed else { return }
        let session = AppSessionIdentity(auth)
        errorText = nil
        do {
            let body = Request(warehouseId: warehouseId, expectedVersion: version, baselineVersion: prior, groupId: groupId)
            let value: SubstituteComparison = try await APIClient.shared.request("/replenishment/substitute-group/compare", method: "POST", body: body,
                                                                                 expectedServerURL: session.server)
            guard session.isCurrent(auth), allowed, !Task.isCancelled else { return }
            guard value.warehouseId == warehouseId, value.groupId == groupId, value.configurationVersion == version,
                  value.baselineVersion == prior, !value.sourceIdentity.isEmpty else { throw URLError(.badServerResponse) }
            report = value
        } catch { if session.isCurrent(auth) && !Task.isCancelled { errorText = error.localizedDescription } }
    }
}

extension PlanningRun {
    // A renamed group can still match. Duplicate, incomplete or mixed-warehouse
    // member sets cannot support a defensible quantity comparison.
    func comparableGroups(to reference: PlanningRun) -> [String: PlanningRecommendation] {
        guard warehouseId == reference.warehouseId, id != reference.id, reference.status != "FAILED" else { return [:] }
        func keys(_ run: PlanningRun) -> [String: [String]] {
            let inputs = Dictionary(grouping: run.input, by: { $0.group.id })
            var keys = [String: [String]]()
            for row in run.result {
                guard let items = inputs[row.id], items.count == 1, let input = items.first,
                      input.warehouseId == warehouseId, row.warehouseId == warehouseId else { continue }
                let ids = input.members.map(\.skuId).sorted()
                guard !ids.isEmpty, Set(ids).count == ids.count,
                      row.normal.members?.map(\.skuId).sorted() == ids,
                      row.fastest.members?.map(\.skuId).sorted() == ids else { continue }
                keys[row.id] = ids
            }
            return keys
        }
        let otherKeys = keys(reference)
        let matches = Dictionary(grouping: reference.result, by: { otherKeys[$0.id] ?? [] })
        return keys(self).compactMapValues { ids in
            guard let candidates = matches[ids], candidates.count == 1 else { return nil }
            return candidates.first
        }
    }
}

struct PlanningRunComparison: View {
    let primary: PlanningRun
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @State private var reference: PlanningRun?
    @State private var summaries: Paged<PlanningSummary>?
    @State private var matches = [String: PlanningRecommendation]()
    @State private var page = 1
    @State private var loading = false
    @State private var errorText: String?
    @State private var expedited = false
    @State private var search = ""

    var body: some View {
        List {
            if let errorText { InlineErrorText(message: errorText) }
            if loading { ProgressView() }
            if auth.has("replenishment.view") {
                if let reference {
                    Section {
                        Text(AppFormat.dateTime(reference.createdAt) + " → " + AppFormat.dateTime(primary.createdAt))
                        Text(i18n.plan("Captured values only. The reference does not change this plan.", "仅比较快照记录值，参考快照不会更改当前计划。"))
                            .font(.footnote).foregroundStyle(.secondary)
                        if primary.stale || reference.stale { Text(i18n.planStatus("STALE")).foregroundStyle(Theme.warning) }
                        Button(i18n.plan("Change reference", "更换参考快照")) { self.reference = nil }
                        Picker(i18n.plan("Scenario", "方案"), selection: $expedited) {
                            Text(i18n.plan("Normal", "常规")).tag(false)
                            Text(i18n.plan("Fastest", "最快")).tag(true)
                        }.pickerStyle(.segmented)
                    }
                    ForEach(primary.result.filter { search.isEmpty || $0.groupName.localizedCaseInsensitiveContains(search) }) { row in
                        Section(row.groupName) {
                            if let other = matches[row.id] {
                                comparison(before: expedited ? other.fastest : other.normal, after: expedited ? row.fastest : row.normal)
                            } else { Text(i18n.plan("No unique match for all SKUs", "无唯一的完整 SKU 匹配组")) }
                        }
                    }
                } else if let summaries {
                    Section(i18n.plan("Select reference", "选择参考快照")) {
                        ForEach(summaries.items.filter { $0.id != primary.id }) { item in
                            Button { Task { await load(item.id) } } label: {
                                VStack(alignment: .leading) {
                                    Text(AppFormat.dateTime(item.createdAt) + " · v\(item.configurationVersion)")
                                    Text(item.id).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        if summaries.total <= 1 { Text(i18n.plan("No other snapshots", "暂无其他快照")) }
                        if page > 1 { Button(i18n.plan("Previous", "上一页")) { page -= 1 } }
                        if page * summaries.pageSize < summaries.total { Button(i18n.plan("Next", "下一页")) { page += 1 } }
                    }
                }
            }
        }
        .disabled(loading)
        .navigationTitle(i18n.plan("Compare snapshots", "比较快照"))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: i18n.plan("Group", "分组"))
        .task(id: page) { await load(nil) }
        .refreshable { await load(reference?.id) }
    }

    @ViewBuilder private func comparison(before: PlanningScenario, after: PlanningScenario) -> some View {
        LabeledContent(i18n.plan("Buy", "采购量"), value: planningNumber(before.metric(before.purchaseQty)) + " → " + planningNumber(after.metric(after.purchaseQty)))
        LabeledContent(i18n.plan("Demand", "需求"), value: planningNumber(before.demandQty) + " → " + planningNumber(after.demandQty))
        LabeledContent(i18n.plan("Safety stock", "安全库存"), value: planningNumber(before.safetyQty) + " → " + planningNumber(after.safetyQty))
        LabeledContent(i18n.plan("First shortage", "首次缺货"), value: (before.firstGapDate ?? "—") + " → " + (after.firstGapDate ?? "—"))
        LabeledContent(i18n.plan("Risks", "风险"), value: "\(before.risks.count) → \(after.risks.count)")
    }

    @MainActor private func load(_ id: String?) async {
        guard auth.has("replenishment.view"), !loading else { return }
        let session = AppSessionIdentity(auth)
        loading = true
        errorText = nil
        defer { loading = false }
        do {
            if let id {
                let reference: PlanningRun = try await APIClient.shared.request("/replenishment/runs", pathSegments: [id], cachePolicy: .reloadIgnoringLocalCacheData)
                guard session.isCurrent(auth), !Task.isCancelled else { return }
                guard reference.id == id, primary.id != id, reference.warehouseId == primary.warehouseId,
                      reference.status != "FAILED" else { throw URLError(.badServerResponse) }
                matches = primary.comparableGroups(to: reference)
                self.reference = reference
            } else {
                let values: Paged<PlanningSummary> = try await ReplenishmentAPI.load("runs", [
                    "warehouseId": primary.warehouseId, "page": String(page), "pageSize": "100", "status": "SUCCESS"])
                guard session.isCurrent(auth), !Task.isCancelled else { return }
                guard values.items.allSatisfy({ $0.warehouseId == primary.warehouseId }) else { throw URLError(.badServerResponse) }
                summaries = values
            }
        } catch { if session.isCurrent(auth) && !Task.isCancelled { errorText = error.localizedDescription } }
    }
}
