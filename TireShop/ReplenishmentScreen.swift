import SwiftUI

extension I18nStore {
    func plan(_ en: String, _ zh: String) -> String { language == .zh ? zh : en }

    func planStatus(_ status: String) -> String {
        switch status {
        case "DRAFT": return plan("Draft", "草稿")
        case "SUBMITTED", "submit": return plan("Submitted", "已提交")
        case "RETURNED", "return": return plan("Returned", "已退回")
        case "APPROVED", "approve": return plan("Approved", "已批准")
        case "FAILED": return plan("Failed", "失败")
        case "CURRENT": return plan("Current", "最新")
        case "CALCULATING": return plan("Calculating", "计算中")
        case "STALE": return plan("Out of date", "已过期")
        case "DISABLED": return plan("Off", "未开启")
        case "INSUFFICIENT": return plan("Insufficient data", "数据不足")
        case "SUFFICIENT": return plan("Sufficient data", "数据充足")
        case "CATEGORY_ESTIMATE": return plan("Category estimate", "品类估算")
        case "NOT_APPLICABLE": return plan("Not applicable", "不适用")
        case "UNKNOWN": return plan("Unknown", "未知")
        default: return status.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}

func planningNumber(_ number: Double?) -> String {
    number?.formatted(.number.precision(.fractionLength(0...3))) ?? "—"
}

struct ReplenishmentScreen: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore

    var body: some View {
        Group {
            if auth.has("replenishment.view") {
                PlanningWorkspace().id(AppSessionIdentity(auth))
            } else {
                ContentUnavailableView(i18n.plan("Access required", "无访问权限"), systemImage: "lock")
            }
        }
        .navigationTitle(i18n.plan("Replenishment", "补货计划"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct PlanningWorkspace: View {
    @EnvironmentObject var auth: AuthStore
    @EnvironmentObject var i18n: I18nStore

    @State private var warehouses: [PlanningWarehouse] = []
    @State private var warehouseId = ""
    @State private var queue = "runs"
    @State private var page = 1
    @State private var runs: Paged<PlanningSummary>?
    @State private var configuration: PlanningConfiguration?
    @State private var automatic: PlanningAutomaticStatus?
    @State private var error: String?
    @State private var loading = false
    @State private var busy = false
    @State private var retryCreate: PlanningCreate?
    @State private var generation = 0
    @State private var created: String?
    @State private var showingSettings = false
    @State private var checkedDefaults = false

    var body: some View {
        List {
            if auth.has("replenishment.scope.manage"), auth.user?.isDemo != true {
                NavigationLink {
                    PlanningGrantsScreen(warehouses: warehouses, onSave: refresh)
                } label: {
                    Label(i18n.plan("Warehouse grants", "仓库授权"), systemImage: "person.badge.key")
                }
            }
            if !warehouses.isEmpty { scope }
            if let error {
                InlineErrorText(message: error)
                Button(i18n.t("common.retry")) { refresh() }
            }
            if loading { ProgressView() }
            if !warehouseId.isEmpty { history }
            else if !loading, error == nil {
                ContentUnavailableView(i18n.plan("No assigned warehouses", "暂无授权仓库"), systemImage: "building.2")
            }
        }
        .task { await reload() }
        .refreshable { await reload() }
        .navigationDestination(isPresented: Binding(
            get: { created != nil }, set: { if !$0 { created = nil } }
        )) {
            if let created { PlanningRunScreen(id: created, warehouseId: warehouseId, onChange: refresh) }
        }
        .sheet(isPresented: $showingSettings) {
            if let configuration {
                NavigationStack { PlanningSettingsScreen(configuration: configuration) { saved in
                    self.configuration = saved
                    retryCreate = nil
                    refresh()
                } }
            }
        }
    }

    private var scope: some View {
        Section {
            Picker(i18n.plan("Warehouse", "仓库"), selection: $warehouseId) {
                ForEach(warehouses) { w in Text(w.code + " · " + w.name).tag(w.id) }
            }
            .onChange(of: warehouseId) { previous, _ in
                guard !previous.isEmpty else { return }
                automatic = nil
                configuration = nil
                retryCreate = nil
                page = 1
                refresh()
            }
            if let automatic {
                LabeledContent(i18n.plan("Automatic updates", "自动更新"), value: i18n.planStatus(automatic.status))
                if let date = automatic.lastValidCalculatedAt {
                    LabeledContent(i18n.plan("Last calculation", "上次计算"), value: AppFormat.dateTime(date))
                        .font(.footnote).foregroundStyle(Theme.muted)
                }
                if let failure = automatic.failureCode {
                    Text(failure).font(.caption).foregroundStyle(Theme.warning)
                }
                if let retry = automatic.nextRetryAt {
                    LabeledContent(i18n.plan("Next retry", "下次重试"), value: AppFormat.dateTime(retry))
                }
            }
            if !warehouseId.isEmpty {
                NavigationLink {
                    PlanningSubstitutes(warehouseId: warehouseId, onChange: refresh)
                } label: {
                    Label(i18n.plan("Substitute groups", "替代组"), systemImage: "arrow.left.arrow.right")
                }
            }
            if auth.has("replenishment.manage"), let configuration, configuration.warehouseId == warehouseId {
                if auth.has("replenishment.evidence.view") {
                    Button { showingSettings = true } label: {
                        Label(i18n.plan("Planning settings", "计划设置") + " · v\(configuration.version)", systemImage: "slider.horizontal.3")
                    }
                }
                Button { Task { await calculate(configuration) } } label: {
                    if busy { ProgressView() }
                    else { Label(i18n.plan("Calculate new plan", "生成补货计划"), systemImage: "function") }
                }.disabled(loading)
            }
        } footer: {
            Text(i18n.plan("A calculation creates a snapshot for review. Purchase orders stay unchanged.",
                           "计算只生成待复核的计划快照，不会更改采购单。"))
        }.disabled(busy)
    }

    private var history: some View {
        Section {
            Picker(i18n.plan("Show", "显示"), selection: $queue) {
                Text(i18n.plan("All runs", "全部计划")).tag("runs")
                Text(i18n.plan("My submissions", "我提交的")).tag("mine")
                if auth.has("replenishment.review") {
                    Text(i18n.plan("Awaiting review", "待我复核")).tag("todo")
                    Text(i18n.plan("Review history", "复核历史")).tag("history")
                }
            }.onChange(of: queue) { page = 1; refresh() }.disabled(busy)
            if let runs {
                if runs.items.isEmpty {
                    Text(i18n.plan("No matching plans", "没有符合条件的计划")).foregroundStyle(Theme.muted)
                }
                ForEach(runs.items) { row in
                    NavigationLink {
                        PlanningRunScreen(id: row.id, warehouseId: row.warehouseId, onChange: refresh)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(AppFormat.dateTime(row.createdAt)).font(.headline)
                            Text(i18n.planStatus(row.status) + " · v\(row.configurationVersion)")
                                .foregroundStyle(row.stale == true ? Theme.warning : Theme.primary)
                            if row.trial == true { Text(i18n.plan("Trial only", "仅供试算")).foregroundStyle(Theme.warning) }
                            if row.stale == true { Text(i18n.planStatus("STALE")).foregroundStyle(Theme.warning) }
                            if let count = row.groupCount {
                                Text(i18n.plan("\(count) groups", "\(count) 组") + " · " +
                                     i18n.plan("Buy ", "建议采购 ") + planningNumber(row.purchaseQty))
                            }
                            if let code = row.failureCode { Text(code).foregroundStyle(Theme.danger) }
                            Text(row.id).font(.caption.monospaced()).foregroundStyle(Theme.muted)
                        }.font(.subheadline)
                    }.disabled(busy)
                }
                if runs.total > runs.pageSize {
                    let pages = max(1, (runs.total + runs.pageSize - 1) / max(1, runs.pageSize))
                    HStack {
                        Button(i18n.plan("Previous", "上一页")) { page -= 1; refresh() }.disabled(page <= 1)
                        Spacer()
                        Text("\(page) / \(pages)").monospacedDigit()
                        Spacer()
                        Button(i18n.plan("Next", "下一页")) { page += 1; refresh() }.disabled(page >= pages)
                    }.buttonStyle(.borderless).disabled(loading || busy)
                }
            }
        } header: { Text(i18n.plan("Calculations", "计算记录")) }
    }

    private func refresh() {
        generation += 1
        runs = nil
        Task { await reload() }
    }

    private func reload() async {
        guard !busy, auth.has("replenishment.view") else { return }
        generation += 1
        let sequence = generation
        let session = AppSessionIdentity(auth)
        func current() -> Bool { generation == sequence && !Task.isCancelled && session.isCurrent(auth) }
        loading = true
        error = nil
        defer { if generation == sequence { loading = false } }
        do {
            let list: [PlanningWarehouse] = try await ReplenishmentAPI.load("warehouses")
            guard current() else { return }
            if !checkedDefaults {
                let settings = try? await UsersAPI().preferences()
                guard current() else { return }
                checkedDefaults = true
                if warehouseId.isEmpty, let saved = settings?.replenishmentFilters?["warehouseId"],
                   list.contains(where: { $0.id == saved && $0.active }) { warehouseId = saved }
            }
            warehouses = list
            if !list.contains(where: { $0.id == warehouseId }) {
                configuration = nil; automatic = nil; runs = nil
                warehouseId = list.first(where: \.active)?.id ?? list.first?.id ?? ""
            }
            guard !warehouseId.isEmpty else { return }
            let scope = ["warehouseId": warehouseId]
            var request = scope
            request["page"] = String(page)
            request["pageSize"] = "25"
            if queue != "runs" { request["view"] = queue }
            let result: Paged<PlanningSummary> = try await ReplenishmentAPI.load(queue == "runs" ? "runs" : "review-queue", request)
            guard current(), result.items.allSatisfy({ $0.warehouseId == warehouseId }) else { return }
            runs = result
            if auth.has("replenishment.manage") {
                let config: PlanningConfiguration = try await ReplenishmentAPI.load("configuration", scope)
                guard current(), config.warehouseId == warehouseId else { return }
                configuration = config
            }
            let status: PlanningAutomaticStatus = try await ReplenishmentAPI.load("automatic-status", scope)
            guard current() else { return }
            automatic = status
        } catch {
            guard current() else { return }
            if [401, 403].contains((error as? APIError)?.status ?? 0) {
                runs = nil; configuration = nil; automatic = nil; warehouses = []
            }
            self.error = error.localizedDescription
        }
    }

    private func calculate(_ config: PlanningConfiguration) async {
        guard !busy, !loading, config.warehouseId == warehouseId, auth.has("replenishment.manage") else { return }
        busy = true
        let session = AppSessionIdentity(auth)
        let request = retryCreate.flatMap { $0.warehouseId == warehouseId && $0.expectedVersion == config.version ? $0 : nil }
            ?? PlanningCreate(warehouseId: warehouseId, expectedVersion: config.version, idempotencyKey: UUID().uuidString)
        retryCreate = request
        defer { busy = false }
        do {
            let response = try await ReplenishmentAPI.create(request)
            guard session.isCurrent(auth), !Task.isCancelled else { return }
            retryCreate = nil
            guard response.warehouseId == warehouseId, response.configurationVersion == config.version else {
                error = i18n.plan("Warehouse or configuration changed. Refresh this list.", "仓库或配置已变更，请刷新。")
                return
            }
            created = response.id
            page = 1
            refresh()
        } catch { if session.isCurrent(auth) { self.error = error.localizedDescription } }
    }
}
