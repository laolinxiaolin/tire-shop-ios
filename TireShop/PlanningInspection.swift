import SwiftUI

struct PlanningLiveStatus: Decodable {
    let id, warehouseId, snapshotHash, status: String
    let stale: Bool
    let freshness: PlanningRun.Freshness?
    let dataStatus, submittedById, failureCode: String?
    let automaticUpdate: PlanningAutomaticStatus?
    let approvalEligible: Bool?
    let reviewRisks: [PlanningRisk]?
    let reviewEvents: [PlanningRun.Event]
}

struct PlanningCalendar: Decodable {
    let cutoffDate, timezone, capturedAt: String
}

struct CapturedPlanningScope: Decodable {
    struct SKU: Decodable, Identifiable {
        var id: String { skuId }
        let skuId, label: String
        let status, groupId, reason: String?
    }
    let mode: String
    let includedSkuCount: Int
    let excludedSkus: [SKU]
    let catalogCoverage: [SKU]?
}

struct PlanningDay: Decodable, Identifiable {
    var id: String { date }
    let date: String
    let demandQty, confirmedQty, residualForecastQty, arrivingQty, netCoverage: Double?
    let saleableRemaining, uncoveredQty, cumulativeUncoveredQty, retainedQty, lostForecastQty: Double?
}

struct PlanningAllocation: Decodable {
    let demandId, supplyId, skuId, kind, demandDate, saleableDate, fulfillmentDate: String?
    let originalSkuId, sourceRef, relationshipReason: String?
    let sourceDocument: PlanningOriginalDocument?
    let qty: Double?
}

struct PlanningShortage: Decodable {
    let demandId, originalSkuId, demandDate, kind: String?
    let reasonCodes: [String]?
    let qty: Double?
}

struct UnusedPlanningSupply: Decodable {
    let supplyId, skuId, reason: String?
    let qty: Double?
}

struct PlanningHistoryWindow: Decodable {
    struct Sale: Decodable {
        let date, skuId, orderId, exclusionReason: String?
        let qty: Double?
        let excluded: Bool?
    }
    struct Availability: Decodable {
        let skuId: String
        let reconciled: Bool?
        let openingBalanceQty, availableDays: Double?
    }
    let startDate, endDate: String?
    let availableDays: Double?
    let sales: [Sale]?
    let recordedAvailability: [Availability]?
}

extension PlanningRun {
    /// A poll may change review state, never the captured calculation.
    func updating(_ latest: PlanningLiveStatus) -> Self? {
        guard id == latest.id, warehouseId == latest.warehouseId, snapshotHash == latest.snapshotHash else { return nil }
        var copy = self
        copy.status = latest.status
        copy.stale = latest.stale
        copy.freshness = latest.freshness
        copy.dataStatus = latest.dataStatus
        copy.automaticUpdate = latest.automaticUpdate
        copy.approvalEligible = latest.approvalEligible
        copy.reviewRisks = latest.reviewRisks
        copy.reviewEvents = latest.reviewEvents
        copy.submittedById = latest.submittedById
        copy.failureCode = latest.failureCode
        if latest.failureCode == nil { copy.failureReason = nil }
        return copy
    }

    func inspection(for group: String, in overview: PlanningRun) -> (PlanningInput, PlanningRecommendation)? {
        guard id == overview.id, warehouseId == overview.warehouseId,
              snapshotHash == overview.snapshotHash, configurationVersion == overview.configurationVersion,
              readView == nil || (readView == "group" && inspectedGroupId == group),
              let entry = input.first(where: { $0.group.id == group && $0.warehouseId == warehouseId }),
              let result = result.first(where: { $0.groupId == group && $0.warehouseId == warehouseId }) else { return nil }
        return (entry, result)
    }
}

struct PlanningScopeScreen: View {
    @EnvironmentObject private var i18n: I18nStore
    let scope: CapturedPlanningScope
    @State private var search = ""
    @State private var status = ""

    var body: some View {
        let records = (scope.catalogCoverage ?? []) + scope.excludedSkus
        let statuses = Set(records.compactMap { $0.status ?? $0.reason }).sorted()
        List {
            Picker(i18n.plan("Status", "状态"), selection: $status) {
                Text(i18n.plan("All", "全部")).tag("")
                ForEach(statuses, id: \.self) { key in Text(label(key)).tag(key) }
            }
            ForEach(records.filter(matches)) { item in
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text(item.label).font(.headline)
                    Text(label(item.status ?? item.reason ?? "UNKNOWN")).foregroundStyle(Theme.muted)
                    if let group = item.groupId { Text(group).font(.caption.monospaced()) }
                }
            }
        }
        .searchable(text: $search, prompt: i18n.plan("SKU or group", "SKU 或分组"))
        .navigationTitle(i18n.plan("Catalog coverage", "目录范围"))
    }

    private func matches(_ row: CapturedPlanningScope.SKU) -> Bool {
        (status.isEmpty || status == (row.status ?? row.reason)) &&
        (search.isEmpty || [row.label, row.skuId, row.groupId ?? ""].joined(separator: " ").localizedCaseInsensitiveContains(search))
    }

    private func label(_ key: String) -> String {
        switch key {
        case "NO_WAREHOUSE_HISTORY_OR_COMMITMENT": return i18n.plan("Excluded · no warehouse history or commitments", "已排除 · 无仓库历史或采购承诺")
        case "OPERATING": return i18n.plan("Operating", "经营中")
        case "NO_SALES": return i18n.plan("No sales", "无销量")
        case "CONTRACT_ONLY": return i18n.plan("Contract only", "仅有合同")
        case "DEMAND_ONLY": return i18n.plan("Demand only", "仅有需求")
        case "INACTIVE": return i18n.plan("Inactive", "已停用")
        case "NEW": return i18n.plan("New", "新品")
        default: return i18n.planStatus(key)
        }
    }
}

/// The overview deliberately leaves these arrays empty. Only a group inspection
/// can distinguish missing evidence from a day with zero demand.
struct PlanningEvidenceSections: View {
    @EnvironmentObject private var i18n: I18nStore
    @EnvironmentObject private var auth: AuthStore
    let input: PlanningInput?
    let plan: PlanningScenario
    let history: PlanningRecommendation.History?
    @State private var baseline = false
    private var canSeeEvidence: Bool {
        auth.has("replenishment.evidence.view") && auth.has("sales.viewAll") && auth.user?.isDemo != true
    }

    var body: some View {
        Section(i18n.plan("Daily projection", "每日预测")) {
            Picker(i18n.plan("Supply basis", "供应依据"), selection: $baseline) {
                Text(i18n.plan("Planned", "计划")).tag(false)
                Text(i18n.plan("Baseline", "基准")).tag(true)
            }.pickerStyle(.segmented)
            let days = (baseline ? plan.baselineDaily : plan.daily) ?? []
            NavigationLink(i18n.plan("Timeline", "时间线") + " · " + days.count.formatted()) {
                List(days) { day in dayRow(day) }
                    .navigationTitle(i18n.plan("Daily projection", "每日预测"))
            }.disabled(days.isEmpty)
            let allocations = (baseline ? plan.baselineAllocations : plan.allocations) ?? []
            NavigationLink(i18n.plan("Allocations", "分配明细") + " · " + allocations.count.formatted()) {
                List(allocations.indices, id: \.self) { index in allocation(allocations[index]) }
                    .navigationTitle(i18n.plan("Allocations", "分配明细"))
            }.disabled(allocations.isEmpty)
            if baseline, let shortages = plan.baselineShortages, !shortages.isEmpty {
                DisclosureGroup(i18n.plan("Baseline shortages", "基准缺口")) {
                    ForEach(shortages.indices, id: \.self) { index in
                        let row = shortages[index]
                        VStack(alignment: .leading) {
                            Text([row.demandDate, row.kind, row.originalSkuId, canSeeEvidence ? row.demandId : nil].compactMap { $0 }.joined(separator: " · "))
                            Text(planningNumber(row.qty) + " · " + (row.reasonCodes ?? []).joined(separator: ", "))
                                .foregroundStyle(Theme.warning)
                        }
                    }
                }
            } else if !baseline, let unused = plan.unusedSupplies, !unused.isEmpty {
                DisclosureGroup(i18n.plan("Unused supply", "未使用的供应")) {
                    ForEach(unused.indices, id: \.self) { index in
                        let row = unused[index]
                        Text([row.skuId, canSeeEvidence ? row.supplyId : nil, planningNumber(row.qty), row.reason].compactMap { $0 }.joined(separator: " · "))
                    }
                }
            }
        }
        if let history { salesHistory(history) }
    }

    @ViewBuilder private func salesHistory(_ history: PlanningRecommendation.History) -> some View {
        DisclosureGroup(i18n.plan("Sales history", "销售历史")) {
            Text([history.startDate, history.endDate].compactMap { $0 }.joined(separator: " – "))
            if let source = history.source { Text(i18n.planStatus(source)).font(.footnote) }
            metric("Units sold", "销售数量", history.salesQty)
            metric("Average order", "平均每单数量", history.averageOrderQty)
            metric("Sales per available day", "每个有货日销量", history.availableDayRate)
            if let count = history.orderCount { LabeledContent(i18n.plan("Orders", "订单"), value: count.formatted()) }
            if let share = history.largestOrderShare {
                LabeledContent(i18n.plan("Largest order share", "最大订单占比"), value: share.formatted(.percent.precision(.fractionLength(1))))
            }
            if canSeeEvidence {
                let windows = [input?.history].compactMap { $0 } + (input?.historyWindows ?? [])
                ForEach(windows.indices, id: \.self) { index in
                    let window = windows[index]
                    NavigationLink([window.startDate, window.endDate].compactMap { $0 }.joined(separator: " – ")) {
                        historyWindow(window)
                    }
                }
            }
        }
    }

    private func historyWindow(_ window: PlanningHistoryWindow) -> some View {
        List {
            metric("Days in stock", "有货天数", window.availableDays)
            ForEach(window.recordedAvailability ?? [], id: \.skuId) { entry in
                Section(entry.skuId) {
                    metric("Opening stock", "期初库存", entry.openingBalanceQty)
                    metric("Days in stock", "有货天数", entry.availableDays)
                    if entry.reconciled == false { Text(i18n.plan("Unreconciled", "未核对")).foregroundStyle(Theme.warning) }
                }
            }
            let sales = window.sales ?? []
            ForEach(sales.indices, id: \.self) { index in
                let row = sales[index]
                VStack(alignment: .leading) {
                    Text([row.date, row.skuId, row.orderId].compactMap { $0 }.joined(separator: " · "))
                    metric("Units", "数量", row.qty)
                    if row.excluded == true { Text(row.exclusionReason ?? i18n.plan("Excluded", "已排除")).foregroundStyle(Theme.muted) }
                }
            }
        }.navigationTitle(i18n.plan("Sales history", "销售历史"))
    }

    private func dayRow(_ day: PlanningDay) -> some View {
        DisclosureGroup {
            metric("Confirmed", "已确认", day.confirmedQty)
            metric("Residual forecast", "剩余预测量", day.residualForecastQty)
            metric("Net coverage", "净覆盖", day.netCoverage)
            metric("Remaining stock", "剩余库存", day.saleableRemaining)
            metric("Uncovered", "未覆盖", day.uncoveredQty)
            metric("Cumulative shortage", "累计缺口", day.cumulativeUncoveredQty)
            metric("Retained", "保留", day.retainedQty)
            metric("Lost forecast", "损失预测量", day.lostForecastQty)
        } label: {
            VStack(alignment: .leading) {
                Text(day.date).font(.headline)
                metric("Demand", "需求", day.demandQty)
                metric("Arriving", "到货", day.arrivingQty)
            }
        }
    }

    private func allocation(_ row: PlanningAllocation) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text([row.skuId, row.kind, planningNumber(row.qty)].compactMap { $0 }.joined(separator: " · ")).font(.headline)
            Text([row.demandDate, row.saleableDate, row.fulfillmentDate].compactMap { $0 }.joined(separator: " → "))
            if let original = row.originalSkuId { LabeledContent(i18n.plan("Original SKU", "原 SKU"), value: original) }
            if let reason = row.relationshipReason { Text(reason) }
            if canSeeEvidence {
                Text([row.demandId, row.supplyId].compactMap { $0 }.joined(separator: " · ")).font(.footnote)
                PlanningSourceLink(document: row.sourceDocument, reference: row.sourceRef)
            }
        }
    }

    private func metric(_ en: String, _ zh: String, _ value: Double?) -> some View {
        LabeledContent(i18n.plan(en, zh), value: planningNumber(value)).monospacedDigit()
    }
}
