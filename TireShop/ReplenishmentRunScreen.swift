import SwiftUI

struct PlanningRunScreen: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.scenePhase) private var phase
    let id: String
    let warehouseId: String
    let onChange: () -> Void

    @State private var run: PlanningRun?
    @State private var filters = PlanningFilters()
    @State private var checkedDefaults = false
    @State private var savingFilters = false
    @State private var savedFilters: PlanningFilters?
    @State private var filterError: String?
    @State private var suppliers: [PlanningSetupCatalog.Supplier] = []
    private struct SupplierDirectory: Decodable { let suppliers: [PlanningSetupCatalog.Supplier] }
    @State private var error: String?
    @State private var preview: PreviewFile?
    @State private var loading = false
    @State private var busy = false
    @State private var generation = 0
    @State private var reviewing = false
    @State private var trusted = false
    @State private var needsOverviewRefresh = false

    var body: some View {
        List {
            if let error {
                InlineErrorText(message: error)
                Button(i18n.t("common.retry")) { Task { await load() } }.disabled(loading)
            }
            if loading { ProgressView() }
            if let run, auth.has("replenishment.view") {
                summary(run)
                if run.status != "FAILED" {
                    NavigationLink {
                        PlanningRunComparison(primary: run)
                    } label: {
                        Label(i18n.plan("Compare snapshots", "比较快照"), systemImage: "rectangle.split.2x1")
                    }
                    controls
                    groups(run)
                }
            }
        }
        .navigationTitle(i18n.plan("Plan details", "计划详情"))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: id) { await load() }
        .task(id: phase == .active && !reviewing) {
            guard phase == .active, !reviewing else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                await refreshStatus()
            }
        }
        .task(id: warehouseId) {
            guard !checkedDefaults else { return }
            let session = AppSessionIdentity(auth)
            let prefs = try? await UsersAPI().preferences()
            guard !Task.isCancelled, session.isCurrent(auth), auth.has("replenishment.view") else { return }
            checkedDefaults = true
            if let saved = prefs?.replenishmentFilters, filters == PlanningFilters() {
                filters = .restored(saved, canViewCost: auth.has("replenishment.cost.view"))
                if saved["warehouseId"] == warehouseId { savedFilters = filters }
            }
        }
        .refreshable { await load() }
        .onChange(of: phase) { _, value in
            if value == .active && !reviewing { Task { await load() } }
        }
        .toolbar {
            if busy {
                ToolbarItem(placement: .topBarTrailing) { ProgressView() }
            } else if let run, auth.has("replenishment.export"), run.status != "FAILED" {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        ForEach(["xlsx", "csv", "json"], id: \.self) { format in
                            Button(format.uppercased()) { Task { await export(run, format: format) } }
                        }
                    } label: { Label(i18n.plan("Export filtered groups", "导出筛选结果"), systemImage: "square.and.arrow.up") }
                    .disabled(loading || !trusted)
                }
            }
        }
        .sheet(item: $preview) { QuickLookSheet(url: $0.url) }
        .sheet(isPresented: $reviewing) {
            if let run {
                NavigationStack {
                    PlanningReviewScreen(run: run) { updated in
                        generation += 1
                        self.run = updated
                        reviewing = false
                        onChange()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func summary(_ run: PlanningRun) -> some View {
        Section {
            LabeledContent(i18n.plan("Snapshot", "快照"), value: i18n.planStatus(run.status))
            LabeledContent(i18n.plan("Calculated", "计算时间"), value: AppFormat.dateTime(run.createdAt))
            LabeledContent(i18n.plan("Configuration", "配置版本"), value: "v\(run.configurationVersion)")
            if let calendar = run.calendar {
                LabeledContent(i18n.plan("Cutoff", "截止日"), value: calendar.cutoffDate + " · " + calendar.timezone)
            }
            if let status = run.automaticUpdate {
                LabeledContent(i18n.plan("Automatic updates", "自动更新"), value: i18n.planStatus(status.status))
            }
            if let scope = run.planningScope {
                NavigationLink { PlanningScopeScreen(scope: scope) } label: {
                    VStack(alignment: .leading) {
                        Text(scope.mode == "ALL_CATALOG" ? i18n.plan("Full catalog", "完整目录") : i18n.plan("Warehouse activity", "仓库活动"))
                        Text(i18n.plan("\(scope.includedSkuCount) included · \(scope.excludedSkus.count) excluded",
                                       "已纳入 \(scope.includedSkuCount) · 已排除 \(scope.excludedSkus.count)"))
                            .font(.footnote).foregroundStyle(Theme.muted)
                    }
                }
            }
            if let status = run.dataStatus { LabeledContent(i18n.plan("Data", "数据"), value: i18n.planStatus(status)) }
            if let code = run.failureReason ?? run.failureCode {
                Text(code).foregroundStyle(Theme.danger)
            } else if !trusted || run.stale || run.freshness?.status == "UNKNOWN" {
                Label(i18n.plan("Refresh or recalculate before approval", "批准前请刷新或重新计算"), systemImage: "clock.badge.exclamationmark")
                    .foregroundStyle(Theme.warning)
                if let codes = run.freshness?.reasonCodes, !codes.isEmpty {
                    Text(codes.joined(separator: " · ")).font(.footnote)
                }
            } else if !run.eligible {
                Label(i18n.plan("Trial or blocked plan", "试算或不可批准的计划"), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Theme.warning)
            }
            if run.status == "SUBMITTED" && run.submittedById == auth.user?.id {
                Text(i18n.plan("Another reviewer must decide your submission.", "提交人不能复核自己的计划。"))
            }
            if (auth.has("replenishment.submit") && ["DRAFT", "RETURNED"].contains(run.status)) ||
                (auth.has("replenishment.review") && run.canReview(as: auth.user?.id)) {
                Button {
                    reviewing = true
                } label: {
                    Label(i18n.plan("Review entire snapshot", "复核完整快照"), systemImage: "checklist")
                }.disabled(loading || busy || !trusted)
            }
        }
        if let events = run.reviewEvents, !events.isEmpty {
            DisclosureGroup(i18n.plan("Review history", "复核历史")) {
                ForEach(Array(events.enumerated()), id: \.offset) { _, event in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(i18n.planStatus(event.action) + " · " + AppFormat.dateTime(event.createdAt)).font(.subheadline.bold())
                        if let reason = event.reason { Text(reason) }
                        if auth.has("replenishment.evidence.view") {
                            ForEach(Array((event.acknowledgements ?? []).enumerated()), id: \.offset) { _, row in
                                Text([row.groupId, row.code, row.reason, row.evidence, row.handling].compactMap { $0 }.joined(separator: " · "))
                                    .font(.footnote).foregroundStyle(Theme.muted)
                            }
                        }
                    }
                }
            }
        }
    }

    private var controls: some View {
        Section {
            TextField(i18n.plan("Search SKU", "搜索 SKU"), text: $filters.sku)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            DisclosureGroup(i18n.plan("Filter and sort", "筛选与排序")) {
                TextField(i18n.plan("Group", "分组"), text: $filters.group)
                Picker(i18n.plan("Supplier", "供应商"), selection: $filters.supplier) {
                    Text(i18n.plan("All suppliers", "全部供应商")).tag("")
                    if !filters.supplier.isEmpty, !suppliers.contains(where: { $0.id == filters.supplier }) {
                        Text(filters.supplier).tag(filters.supplier)
                    }
                    ForEach(suppliers) { item in Text(item.name).tag(item.id) }
                }
                .task(id: warehouseId) {
                    guard suppliers.isEmpty else { return }
                    let session = AppSessionIdentity(auth)
                    let result: SupplierDirectory? = try? await ReplenishmentAPI.load("catalog", ["warehouseId": warehouseId])
                    if !Task.isCancelled, session.isCurrent(auth) { suppliers = result?.suppliers ?? [] }
                }
                if suppliers.isEmpty { TextField(i18n.plan("Supplier ID", "供应商 ID"), text: $filters.supplier) }
                TextField(i18n.plan("Brand", "品牌"), text: $filters.brand)
                TextField(i18n.plan("Size", "规格"), text: $filters.size)
                TextField(i18n.plan("Pattern", "花纹"), text: $filters.pattern)
                Toggle(i18n.plan("Include inactive", "包含已停用"), isOn: $filters.includeInactive)
                Toggle(i18n.plan("Has sales", "有销量"), isOn: $filters.hasSales)
                Picker(i18n.plan("Purchasing", "采购"), selection: $filters.purchasingStatus) {
                    Text(i18n.plan("All", "全部")).tag("")
                    Text(i18n.plan("Normal", "正常")).tag("NORMAL")
                    Text(i18n.plan("Stopped", "停止采购")).tag("STOPPED")
                }
                Picker(i18n.plan("Risk", "风险"), selection: $filters.risk) {
                    Text(i18n.plan("All", "全部")).tag("")
                    Text(i18n.plan("Shortage", "缺口")).tag("gap")
                    Text(i18n.plan("Brand restrictions", "品牌限制")).tag("brand")
                    Text(i18n.plan("Acceptance", "接受条件")).tag("acceptance")
                    Text(i18n.plan("Purchase needed", "需要采购")).tag("purchase")
                    Text(i18n.plan("Awaiting review", "待复核")).tag("review")
                    Text(i18n.plan("Blocking data", "数据问题")).tag("data")
                }
                Picker(i18n.plan("Sort", "排序"), selection: $filters.sort) {
                    Text(i18n.plan("Risk", "风险")).tag("risk")
                    Text(i18n.plan("Quantity", "数量")).tag("quantity")
                    if auth.has("replenishment.cost.view") { Text(i18n.plan("Amount", "金额")).tag("amount") }
                    Text(i18n.plan("Reference quantity", "参考数量")).tag("referenceQuantity")
                    Text(i18n.plan("Reference shortage", "参考缺货时间")).tag("referenceGap")
                }
                if let filterError { InlineErrorText(message: filterError) }
                Button { Task { await saveFilters() } } label: {
                    if savedFilters == filters {
                        Label(i18n.plan("Filters saved", "筛选已保存"), systemImage: "checkmark")
                    } else {
                        Label(i18n.plan("Save filters and warehouse", "保存筛选和仓库"), systemImage: "bookmark")
                    }
                }
                .disabled(savingFilters)
                Button(i18n.plan("Clear filters", "重置筛选")) { filters = PlanningFilters() }
            }
        }.disabled(busy || savingFilters || !checkedDefaults)
    }

    private func saveFilters() async {
        guard !savingFilters, checkedDefaults, auth.has("replenishment.view") else { return }
        let session = AppSessionIdentity(auth)
        let requested = filters
        savingFilters = true
        filterError = nil
        defer { savingFilters = false }
        do {
            _ = try await UsersAPI().updatePreferences(requested.preference(warehouseId: warehouseId), server: session.server)
            if session.isCurrent(auth) { savedFilters = requested }
        } catch { if session.isCurrent(auth) { filterError = error.localizedDescription } }
    }

    private func groups(_ run: PlanningRun) -> some View {
        let results = filters.filtered(run)
        return Section {
            if results.isEmpty { Text(i18n.plan("No matching groups", "没有符合条件的分组")).foregroundStyle(Theme.muted) }
            ForEach(results) { row in
                NavigationLink {
                    PlanningGroupInspection(overview: run, row: row)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(row.groupName).font(.headline)
                        Text(i18n.plan("Buy ", "建议采购 ") + planningNumber(row.normal.metric(row.normal.purchaseQty)) +
                             " · " + i18n.plan("Demand ", "需求 ") + planningNumber(row.normal.demandQty))
                            .font(.subheadline).monospacedDigit()
                        if let gap = row.normal.firstGapDate {
                            Text(i18n.plan("Shortage from ", "缺货日期 ") + gap).foregroundStyle(Theme.danger)
                        }
                        if row.normal.trial == true || !row.normal.risks.isEmpty {
                            Text((row.normal.trial == true ? i18n.plan("Trial · ", "试算 · ") : "") +
                                 i18n.plan("\(row.normal.risks.count) risks", "\(row.normal.risks.count) 项风险"))
                                .font(.footnote).foregroundStyle(Theme.warning)
                        }
                    }
                }
            }
        } header: { Text(i18n.plan("Groups", "分组") + "  \(results.count) / \(run.result.count)") }
    }

    private func refreshStatus() async {
        guard !busy, !reviewing, !loading, let captured = run, auth.has("replenishment.view") else { return }
        if needsOverviewRefresh { await load(); return }
        let sequence = generation
        let session = AppSessionIdentity(auth)
        func current() -> Bool {
            sequence == generation && !Task.isCancelled && session.isCurrent(auth) && !reviewing && !busy && !loading
        }
        do {
            let live = try await ReplenishmentAPI.status(id)
            guard current() else { return }
            guard let updated = captured.updating(live) else { trusted = false; return }
            run = updated
            trusted = true
        } catch {
            guard current() else { return }
            if (error as? APIError)?.status == 404 {
                // Older deployments only support the full overview.
                needsOverviewRefresh = true
                await load()
                return
            }
            trusted = false
            if [401, 403].contains((error as? APIError)?.status ?? 0) { run = nil; self.error = error.localizedDescription }
        }
    }

    private func load() async {
        guard !busy, !reviewing, auth.has("replenishment.view") else { return }
        generation += 1
        let sequence = generation
        let session = AppSessionIdentity(auth)
        loading = true; error = nil; trusted = false
        defer { if generation == sequence { loading = false } }
        do {
            let result = try await ReplenishmentAPI.run(id)
            guard sequence == generation, session.isCurrent(auth), !Task.isCancelled else { return }
            guard result.id == id, result.warehouseId == warehouseId else { throw URLError(.cannotParseResponse) }
            run = result
            trusted = true
        } catch {
            guard sequence == generation, session.isCurrent(auth), !Task.isCancelled else { return }
            self.error = error.localizedDescription
            if [401, 403].contains((error as? APIError)?.status ?? 0) { run = nil }
        }
    }

    private func export(_ run: PlanningRun, format: String) async {
        guard !busy, !loading, trusted, auth.has("replenishment.export") else { return }
        let session = AppSessionIdentity(auth)
        busy = true
        defer { busy = false }
        var query = filters.parameters
        query["warehouseId"] = warehouseId
        query["format"] = format
        query["lang"] = i18n.language.rawValue
        let path = ReplenishmentAPI.url("runs", query)
        do {
            let file = try await APIClient.shared.download(path, pathSegments: [id, "export"], fileName: "replenishment-\(id).\(format)")
            guard session.isCurrent(auth), !Task.isCancelled, auth.has("replenishment.export") else {
                TemporaryDownloadStore.remove(file)
                return
            }
            preview = PreviewFile(url: file)
        } catch { if session.isCurrent(auth) { self.error = error.localizedDescription } }
    }
}

private struct PlanningGroupInspection: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    let overview: PlanningRun
    let row: PlanningRecommendation
    @State private var details: PlanningRun?
    @State private var error: String?
    @State private var retry = 0

    var body: some View {
        Group {
            if let pair = (details ?? overview).inspection(for: row.groupId, in: overview), auth.has("replenishment.view") {
                PlanningGroupScreen(result: pair.1, input: pair.0, warehouseId: overview.warehouseId)
            } else if let error {
                RetryView(message: error) { retry += 1 }
            } else {
                ProgressView()
            }
        }
        .navigationTitle(row.groupName)
        .task(id: retry) {
            guard auth.has("replenishment.view"), details == nil,
                  overview.inspection(for: row.groupId, in: overview) == nil else { return }
            let session = AppSessionIdentity(auth)
            error = nil
            do {
                let data = try await ReplenishmentAPI.group(runID: overview.id, groupID: row.groupId)
                guard session.isCurrent(auth), !Task.isCancelled else { return }
                guard data.inspection(for: row.groupId, in: overview) != nil else {
                    error = i18n.plan("Group details do not match this warehouse and snapshot. Refresh the plan.", "明细与当前仓库或计划快照不符，请刷新计划。")
                    return
                }
                details = data
            } catch { if session.isCurrent(auth), !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

private struct PlanningGroupScreen: View {
    @EnvironmentObject var auth: AuthStore
    @EnvironmentObject var i18n: I18nStore
    let result: PlanningRecommendation
    let input: PlanningInput?
    let warehouseId: String
    @State private var fastest = false

    var body: some View {
        let plan = fastest ? result.fastest : result.normal
        List {
            Picker(i18n.plan("Scenario", "方案"), selection: $fastest) {
                Text(i18n.plan("Normal", "常规")).tag(false)
                Text(i18n.plan("Fastest", "最快")).tag(true)
            }.pickerStyle(.segmented)
            NavigationLink {
                PlanningBacktestScreen(warehouseId: warehouseId, groupId: result.groupId)
            } label: {
                Label(i18n.plan("Safety stock backtest", "安全库存回测"), systemImage: "chart.bar.xaxis")
            }
            Section(i18n.plan("Recommendation", "补货建议")) {
                if plan.trial == true { Text(i18n.plan("Trial only", "仅供试算")).foregroundStyle(Theme.warning) }
                LabeledContent(i18n.plan("Purchase quantity", "建议采购量"), value: planningNumber(plan.metric(plan.purchaseQty)))
                if auth.has("replenishment.cost.view") {
                    LabeledContent(i18n.plan("Amount", "金额"), value: AppFormat.money(plan.metric(plan.purchaseAmount)))
                }
                LabeledContent(i18n.plan("Arrival", "预计到货"), value: plan.purchaseArrivalDate ?? "—")
                LabeledContent(i18n.plan("First shortage", "首次缺口"), value: plan.firstGapDate ?? "—")
                LabeledContent(i18n.plan("Peak shortage", "最大缺口"), value: planningNumber(plan.metric(plan.peakGapQty)))
                LabeledContent(i18n.plan("Remaining shortage", "剩余缺口"), value: planningNumber(plan.metric(plan.remainingGapQty)))
            }
            Section(i18n.plan("Stock and demand", "库存与需求")) {
                LabeledContent(i18n.plan("On hand", "实物库存"), value: planningNumber(plan.physicalQty))
                LabeledContent(i18n.plan("Planning stock", "计划库存"), value: planningNumber(plan.planStockQty))
                LabeledContent(i18n.plan("On-time supply", "按时到货"), value: planningNumber(plan.timelySupplyQty))
                LabeledContent(i18n.plan("Demand", "需求量"), value: planningNumber(plan.demandQty))
                LabeledContent(i18n.plan("Safety stock", "安全库存"), value: planningNumber(plan.safetyQty))
                LabeledContent(i18n.plan("Sales per day", "日均销量"), value: planningNumber(plan.dailyRate ?? result.history?.dailyRate))
                LabeledContent(i18n.plan("Backlog", "积压量"), value: planningNumber(plan.backlogQty))
                LabeledContent(i18n.plan("Before arrival", "到货前缺口"), value: planningNumber(plan.preArrivalGapQty))
                LabeledContent(i18n.plan("Safety stock shortage", "安全库存缺口"), value: planningNumber(plan.safetyGapQty))
                LabeledContent(i18n.plan("Expected lost sales", "预计损失销量"), value: planningNumber(plan.expectedLostQty))
                if let start = plan.startDate, let end = plan.endDate { LabeledContent(i18n.plan("Planning window", "计划区间"), value: start + " – " + end) }
                if let days = plan.leadTimeDays { LabeledContent(i18n.plan("Lead time in days", "交货天数"), value: days.formatted()) }
                if let days = plan.reviewDays { LabeledContent(i18n.plan("Review interval in days", "复核周期天数"), value: days.formatted()) }
            }
            if let provisional = result.provisional {
                let ref = fastest ? provisional.fastest : provisional.normal
                Section(i18n.plan("Reference only", "仅供参考")) {
                    LabeledContent(i18n.plan("Purchase quantity", "采购量"), value: planningNumber(ref.purchaseQty))
                    LabeledContent(i18n.plan("First shortage", "首次缺口"), value: ref.firstGapDate ?? "—")
                }
            }
            PlanningEvidenceSections(input: input, plan: plan, history: result.history)
            PlanningPurchaseSources(plan: plan, input: input)
            details(plan)
        }
        .navigationTitle(result.groupName).navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func details(_ plan: PlanningScenario) -> some View {
        if let purchases = plan.purchases, !purchases.isEmpty {
            Section(i18n.plan("Suggested purchases", "建议采购明细")) {
                ForEach(Array(purchases.enumerated()), id: \.offset) { _, row in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(input?.members.first(where: { $0.id == row.skuId })?.label ?? row.skuId).font(.headline)
                        LabeledContent(i18n.plan("Before rounding", "取整前"), value: planningNumber(row.rawQty))
                        LabeledContent(i18n.plan("Buy", "采购量"), value: planningNumber(row.qty))
                        if auth.has("replenishment.cost.view") {
                            LabeledContent(i18n.plan("Amount", "金额"), value: AppFormat.money(row.amount))
                        }
                        if let date = row.saleableDate { Text(date).foregroundStyle(Theme.muted) }
                        if let reasons = row.reasons { Text(reasons.joined(separator: " · ")).font(.caption) }
                    }
                }
            }
        }
        if !plan.risks.isEmpty {
            Section(i18n.plan("Risks", "风险")) {
                ForEach(Array(plan.risks.enumerated()), id: \.offset) { _, row in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.code).foregroundStyle(row.severity == "BLOCKING" ? Theme.danger : Theme.warning)
                        if let message = row.message { Text(message).font(.subheadline) }
                        PlanningSourceLink(document: row.sourceDocument, reference: row.sourceId)
                    }
                }
            }
        }
        Section(i18n.plan("Group members", "组内商品")) {
            ForEach(input?.members ?? []) { member in
                VStack(alignment: .leading, spacing: 4) {
                    Text(member.label ?? member.id).font(.headline)
                    Text([member.brand, member.size, member.pattern].compactMap { $0 }.joined(separator: " · ")).font(.footnote)
                    LabeledContent(i18n.plan("Available", "可售库存"), value: planningNumber(member.saleableQty))
                    if let stats = plan.members?.first(where: { $0.skuId == member.id }) {
                        LabeledContent(i18n.plan("Reserved", "预留"), value: planningNumber(stats.reservedQty))
                        LabeledContent(i18n.plan("Protected", "保护数量"), value: planningNumber(stats.protectedQty))
                        LabeledContent(i18n.plan("Allocated", "已分配"), value: planningNumber(stats.allocatedQty))
                        LabeledContent(i18n.plan("Buy", "采购量"), value: planningNumber(stats.purchaseQty))
                        LabeledContent(i18n.plan("Remaining", "剩余"), value: planningNumber(stats.remainingQty))
                    }
                    if member.purchasingStatus == "STOPPED" {
                        Label(i18n.plan("Purchasing stopped", "已停止采购"), systemImage: "pause.circle").foregroundStyle(Theme.warning)
                    }
                }
            }
        }
    }
}

private struct PlanningPurchaseSources: View {
    let plan: PlanningScenario
    let input: PlanningInput?
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    private var evidence: Bool {
        auth.has("replenishment.evidence.view") && auth.has("sales.viewAll") && auth.user?.isDemo != true
    }

    var body: some View {
        if let summary = plan.purchaseCommitments {
            Section(i18n.plan("Purchase commitments", "采购承诺")) {
                LabeledContent(i18n.plan("Total", "总计"), value: planningNumber(summary.totalQty))
                LabeledContent(i18n.plan("Unshipped", "未发货"), value: planningNumber(summary.unshippedQty))
                LabeledContent(i18n.plan("In transit", "运输中"), value: planningNumber(summary.inTransitQty))
                LabeledContent(i18n.plan("On time", "按时到货"), value: planningNumber(summary.timelyQty))
                LabeledContent(i18n.plan("Unmatched", "未匹配"), value: planningNumber(summary.unmatchedQty))
                if let unknown = summary.unknownSources {
                    ForEach(unknown.indices, id: \.self) { index in
                        let item = unknown[index]
                        VStack(alignment: .leading) {
                            Text(item.message ?? i18n.planStatus(item.code)).foregroundStyle(Theme.warning)
                            PlanningSourceLink(document: item.sourceDocument, reference: item.sourceId)
                        }
                    }
                }
                items(summary.details ?? [])
            }
        }
        if let commitments = plan.commitments, !commitments.isEmpty {
            Section(i18n.plan("Committed supply", "已承诺供应")) { items(commitments) }
        }
        if let supplies = input?.supplies, !supplies.isEmpty {
            Section(i18n.plan("Supply sources", "供应来源")) { items(supplies) }
        }
        if let risks = input?.sourceRisks, !risks.isEmpty {
            DisclosureGroup(i18n.plan("Source issues", "来源异常")) {
                ForEach(risks.indices, id: \.self) { index in
                    let item = risks[index]
                    Text(item.message ?? i18n.planStatus(item.code))
                    PlanningSourceLink(document: item.sourceDocument, reference: item.sourceId)
                }
            }
        }
    }

    @ViewBuilder private func items(_ values: [PlanningSupplySource]) -> some View {
        ForEach(values.indices, id: \.self) { index in
            let row = values[index]
            let sku = input?.members.first(where: { $0.id == row.skuId })?.label ?? row.skuId ?? "—"
            DisclosureGroup {
                details(row)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(sku + " × " + planningNumber(row.qty)).font(.headline)
                    Text([row.stage ?? row.kind, row.status, row.saleableDate].compactMap { $0 }.joined(separator: " · "))
                        .foregroundStyle(Theme.muted).font(.footnote)
                }
            }
        }
    }

    @ViewBuilder private func details(_ row: PlanningSupplySource) -> some View {
        if let value = row.protectedQty { LabeledContent(i18n.plan("Protected", "保护数量"), value: planningNumber(value)) }
        if let value = row.timelyQty { LabeledContent(i18n.plan("On time", "按时到货"), value: planningNumber(value)) }
        if let value = row.matchedQty { LabeledContent(i18n.plan("Matched", "已匹配"), value: planningNumber(value)) }
        if let value = row.unmatchedQty { LabeledContent(i18n.plan("Unmatched", "未匹配"), value: planningNumber(value)) }
        if let cost = row.cost, auth.has("replenishment.cost.view") {
            LabeledContent(i18n.plan("Cost", "成本"), value: AppFormat.money(cost))
        }
        if let reasons = row.reasons, !reasons.isEmpty { Text(reasons.joined(separator: " · ")).font(.footnote) }
        if evidence, let text = row.evidence { Text(text).font(.footnote) }
        PlanningSourceLink(document: row.sourceDocument, reference: row.sourceRef)
        if let date = row.dateSource, evidence, auth.has("purchasing.view") {
            Text(i18n.plan("Date source", "日期来源") + " · " +
                 (date.confirmed ? i18n.plan("Confirmed", "已确认") : i18n.plan("Unconfirmed", "待确认")))
            if date.type == "CONTAINER" {
                PlanningSourceLink(document: PlanningOriginalDocument(type: date.type, id: date.id, updatedAt: date.updatedAt), reference: nil)
            } else {
                Text(date.id).font(.caption.monospaced())
                if let stamped = date.updatedAt { Text(AppFormat.dateTime(stamped)).font(.footnote) }
            }
        }
    }
}

struct PlanningSourceLink: View {
    let document: PlanningOriginalDocument?
    let reference: String?
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore

    var body: some View {
        let evidence = auth.has("replenishment.evidence.view") && auth.has("sales.viewAll") && auth.user?.isDemo != true
        let lookup = PlanningDocumentLookup(document, reference: evidence ? reference : nil)
        if document != nil || reference != nil {
            if auth.has("purchasing.view"), auth.has("replenishment.view") {
                if lookup.query != nil {
                    NavigationLink {
                        PlanningSourceDestination(lookup: lookup)
                            .id(lookup)
                    } label: {
                        Label(lookup.captured?.number ?? i18n.plan("View original source", "查看原始单据"), systemImage: "doc.text.magnifyingglass")
                            .font(.subheadline)
                    }
                } else {
                    Text(i18n.plan("Source incomplete", "来源信息不完整")).foregroundStyle(.secondary)
                }
                if evidence, let reference {
                    Text(reference).font(.caption.monospaced()).foregroundStyle(Theme.muted).textSelection(.enabled)
                }
            } else {
                Label(i18n.plan("Source access restricted", "原始单据访问受限"), systemImage: "lock").font(.footnote)
            }
        }
    }
}

private struct PlanningSourceDestination: View {
    let lookup: PlanningDocumentLookup
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @State private var resolution: PlanningSourceResolution?
    @State private var offline = false
    @State private var loading = true
    @State private var line: SourceLine?
    @State private var lineError = false

    private var allowed: Bool {
        auth.has("purchasing.view") && auth.has("replenishment.view") &&
        (lookup.reference == nil || (auth.has("replenishment.evidence.view") && auth.has("sales.viewAll") && auth.user?.isDemo != true))
    }
    private struct SourceLine {
        let label: String
        let qty: Int?
        let location: String?
    }

    var body: some View {
        List {
            if !allowed { Text(i18n.plan("Access restricted", "访问受限")) }
            else if loading { ProgressView() }
            else {
                if offline {
                    Text(i18n.plan("Could not verify this source. The captured document is shown if available.",
                                   "暂时无法核实来源。如有快照中的原单据，将保留其链接。")).foregroundStyle(Theme.warning)
                }
                if let document = lookup.destination(resolution) {
                    details(document)
                } else {
                    switch resolution?.status {
                    case "FORBIDDEN": Text(i18n.plan("Source access restricted", "原始单据访问受限"))
                    case "MISSING": Text(i18n.plan("Original document not found", "未找到原始单据"))
                    case "INCOMPLETE": Text(i18n.plan("Source details are incomplete", "来源信息不完整"))
                    default: Text(i18n.plan("Source unavailable", "来源暂不可用"))
                    }
                }
                if offline || lineError { Button(i18n.plan("Retry", "重试")) { Task { await load() } } }
            }
        }
        .navigationTitle(i18n.plan("Original source", "原始来源"))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: AppSessionIdentity(auth)) { await load() }
        .refreshable { await load() }
    }

    @ViewBuilder private func details(_ document: PlanningOriginalDocument) -> some View {
        Section {
            if document.type == "CONTAINER" {
                NavigationLink { ContainerDetailNativeView(id: document.id) } label: {
                    Label(i18n.plan("Container", "集装箱") + " · " + (document.number ?? document.id), systemImage: "shippingbox")
                }
            } else {
                NavigationLink { PurchaseOrderDetailNativeView(id: document.id) } label: {
                    Label(i18n.plan("Purchase order", "采购单") + " · " + (document.number ?? document.id), systemImage: "doc.text")
                }
            }
            if let sku = document.skuId { LabeledContent("SKU", value: sku) }
            if let warehouse = document.warehouseId { LabeledContent(i18n.plan("Warehouse", "仓库"), value: warehouse) }
            if let date = document.updatedAt {
                LabeledContent(i18n.plan("Captured update time", "快照更新时刻"), value: AppFormat.dateTime(date))
            }
        } footer: {
            Text(i18n.plan("Opening the current document leaves the planning snapshot unchanged.", "查看当前单据不会更改补货快照。"))
        }
        if let id = document.lineId {
            Section(i18n.plan("Current source line", "当前来源行")) {
                Text(id).font(.caption.monospaced()).textSelection(.enabled)
                if let line {
                    Text(line.label).font(.headline)
                    LabeledContent(i18n.plan("Quantity", "数量"), value: line.qty.map(String.init) ?? "—")
                    if let location = line.location { LabeledContent(i18n.plan("Location", "地点"), value: location) }
                } else { Text(i18n.plan("Unable to verify the selected line", "无法核实所选行")).foregroundStyle(Theme.warning) }
            }
        }
    }

    @MainActor private func load() async {
        guard allowed, let query = lookup.query else { return }
        let session = AppSessionIdentity(auth)
        loading = true
        resolution = nil
        offline = false
        line = nil
        lineError = false
        defer { if session.isCurrent(auth) { loading = false } }
        do {
            let resolved: PlanningSourceResolution = try await ReplenishmentAPI.load("source-reference", query)
            guard allowed, !Task.isCancelled, session.isCurrent(auth) else { return }
            resolution = resolved
        } catch {
            guard allowed, !Task.isCancelled, session.isCurrent(auth) else { return }
            if let api = error as? APIError, [401, 403].contains(api.status) {
                resolution = PlanningSourceResolution(status: "FORBIDDEN", document: nil)
            } else { offline = true }
            return
        }
        guard let document = lookup.destination(resolution), let id = document.lineId else { return }
        do {
            let value: SourceLine
            if document.type == "CONTAINER" {
                let detail: Container = try await APIClient.shared.request("/containers", pathSegments: [document.id], cachePolicy: .reloadIgnoringLocalCacheData)
                guard detail.id == document.id, let row = detail.lines.first(where: { $0.id == id }),
                      document.skuId == nil || document.skuId == row.skuId else { throw URLError(.badServerResponse) }
                value = SourceLine(label: row.sku.sku, qty: row.qty, location: detail.location)
            } else {
                let detail: PurchaseContractLedger = try await APIClient.shared.request("/purchase-orders",
                    pathSegments: [document.id, "quantity-ledger"], cachePolicy: .reloadIgnoringLocalCacheData)
                guard let row = detail.lines.first(where: { $0.id == id }),
                      document.skuId == nil || document.skuId == row.skuId else { throw URLError(.badServerResponse) }
                value = SourceLine(label: row.skuLabel, qty: row.totalQty, location: row.warehouseLabel)
            }
            if allowed, session.isCurrent(auth), !Task.isCancelled { line = value }
        } catch { if allowed, session.isCurrent(auth), !Task.isCancelled { lineError = true } }
    }
}
