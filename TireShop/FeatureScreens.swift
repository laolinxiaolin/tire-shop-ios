import Foundation
import SwiftUI
import UIKit

private func isCancelledRequest(_ error: Error) -> Bool {
    if error is CancellationError {
        return true
    }

    return (error as? URLError)?.code == .cancelled
}

@MainActor
final class DashboardStore: ObservableObject {
    typealias Loader = (Int) async throws -> DashboardSummary
    struct Snapshot: Equatable {
        let months: Int
        let summary: DashboardSummary
    }

    @Published private(set) var snapshot: Snapshot?
    @Published private(set) var errorMessage: String?

    private let loader: Loader
    private var activeRequest: UUID?

    init(loader: @escaping Loader) {
        self.loader = loader
    }

    func load(months: Int, ifIdle: Bool = false) async {
        guard !Task.isCancelled, !ifIdle || activeRequest == nil else { return }
        let request = UUID()
        activeRequest = request
        defer { if activeRequest == request { activeRequest = nil } }

        if errorMessage != nil { errorMessage = nil }
        do {
            let summary = try await loader(months)
            guard request == activeRequest, !Task.isCancelled else { return }
            let result = Snapshot(months: months, summary: summary)
            if snapshot != result { snapshot = result }
        } catch {
            guard request == activeRequest, !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }
}

/// Keep monetary amounts intact where possible. Extremely long values may
/// wrap at the smaller semantic style so every digit remains visible.
private struct MetricValue: View {
    let value: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text(value).fixedSize()
            Text(value)
                .font(.caption.weight(.semibold).monospacedDigit())
                .fixedSize()
            Text(value)
                .font(.caption2.weight(.semibold).width(.compressed))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

enum DashboardSaleStatus: String, Hashable {
    case openInvoices = "INVOICED"
    case quotes = "QUOTE"
    case paid = "PAID"
}

struct DashboardNativeView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @EnvironmentObject private var navigation: AppNavigationModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var textSize
    @StateObject private var store: DashboardStore
    @State private var months = 1

    typealias WarehouseLoader = () async throws -> WarehousePerformanceReport
    private let warehouseLoader: WarehouseLoader
    @State private var warehouseRefresh = 0

    init(loader: @escaping DashboardStore.Loader = { try await DashboardAPI().summary(months: $0) },
         warehouseLoader: @escaping WarehouseLoader = {
             try await APIClient.shared.request("/accounting/reports/warehouse-performance", cachePolicy: .reloadIgnoringLocalCacheData)
         }) {
        _store = StateObject(wrappedValue: DashboardStore(loader: loader))
        self.warehouseLoader = warehouseLoader
    }

    private var rankingsAreCurrent: Bool { store.snapshot?.months == months }

    var body: some View {
        Group {
            if let snapshot = store.snapshot {
                ScrollView {
                    dashboard(snapshot.summary)
                }
                .refreshable {
                    warehouseRefresh &+= 1
                    await store.load(months: months, ifIdle: true)
                }
            } else if let error = store.errorMessage {
                ContentUnavailableView {
                    Label(i18n.t("dashboard.loadFailed"), systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button(i18n.t("common.retry")) {
                        Task { await store.load(months: months, ifIdle: true) }
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else {
                LoadingView(label: i18n.t("common.loading"))
            }
        }
        .background(Theme.background)
        .task(id: scenePhase == .active ? months : nil) {
            guard scenePhase == .active else { return }
            await store.load(months: months)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { break }
                warehouseRefresh &+= 1
                await store.load(months: months, ifIdle: true)
            }
        }
    }

    private func dashboard(_ summary: DashboardSummary) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.lg) {
            if let errorMessage = store.errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(Theme.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Theme.Space.md)
                    .background(Theme.danger.opacity(0.08), in: RoundedRectangle(cornerRadius: Theme.Radius.md))
            }

            ViewThatFits(in: .horizontal) {
                revenuePair(summary, stacked: false)
                revenuePair(summary, stacked: true)
            }
            .padding(Theme.Space.lg)
            .foregroundStyle(.white)
            .background(Theme.navy, in: RoundedRectangle(cornerRadius: Theme.Radius.lg))

            EvenColumnGrid(minimumColumnWidth: 320, maximumColumns: 2, verticalSpacing: Theme.Space.lg) {
                dashboardCard {
                    metric("sales", icon: "banknote", title: "dashboard.openAR",
                           detail: i18n.t("dashboard.unpaid", ["n": summary.openAR.invoiceCount.formatted()]),
                           value: AppFormat.money(summary.openAR.total), color: summary.openAR.total > 0 ? Theme.warning : Theme.text, route: .filteredSales(.openInvoices))
                    Divider()
                    metric("sales", icon: "doc.text", title: "dashboard.openQuotes",
                           detail: i18n.t("dashboard.awaitingConfirm"), value: summary.openQuotes.formatted(), route: .filteredSales(.quotes))
                    Divider()
                    metric("sales", icon: "checkmark.seal", title: "dashboard.paidInvoices",
                           detail: i18n.t("dashboard.lifetime"), value: summary.paidInvoiceCount.formatted(), route: .filteredSales(.paid))
                }
                dashboardCard {
                    metric("inventory", icon: "shippingbox", title: "dashboard.lowStock",
                           detail: i18n.t("dashboard.reorderSub"), value: summary.lowStockCount.formatted(),
                           color: summary.lowStockCount > 0 ? Theme.danger : Theme.text)
                    Divider()
                    metric("customerRelations", icon: "calendar.badge.clock", title: "dashboard.followUpsDue",
                           detail: i18n.t("dashboard.followUpsDueSub"), value: summary.followUpsDue.formatted(),
                           color: summary.followUpsDue > 0 ? Theme.warning : Theme.text)
                    Divider()
                    metric("customerRelations", icon: "person.2", title: "dashboard.atRisk",
                           detail: i18n.t("dashboard.atRiskSub"), value: summary.atRiskCount.formatted(),
                           color: summary.atRiskCount > 0 ? Theme.danger : Theme.text, route: .customersAtRisk)
                }
                if DestinationRegistry.isVisible("warehousePerformance", auth: auth) {
                    dashboardCard {
                        DashboardWarehouseCard(revision: warehouseRefresh, loader: warehouseLoader)
                            .id(auth.sessionRevision)
                    }
                }
                lowStockSection(summary.lowStock)
                if auth.has("purchasing.view") { purchaseContractsSection(summary.purchaseContracts) }
                topSellerSection(summary.topSkus)
                mostOrderedSection(summary.mostOrderedSkus)
            }
        }
        .padding(.horizontal, Theme.Space.lg)
        .padding(.top, Theme.Space.sm)
        .padding(.bottom, Theme.Space.xl)
    }

    private func revenuePair(_ summary: DashboardSummary, stacked: Bool) -> some View {
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Space.md))
            : AnyLayout(HStackLayout(alignment: .top, spacing: Theme.Space.md))
        return layout {
            revenue(summary.today, title: "dashboard.todaySales", destination: "sales", stacked: stacked)
            Color.white.opacity(0.25)
                .frame(width: stacked ? nil : 1, height: stacked ? 1 : nil)
                .accessibilityHidden(true)
            revenue(summary.month, title: "dashboard.mtd", destination: "accounting", stacked: stacked)
        }
    }

    private func revenue(_ metric: DashboardSummary.Metric, title: String, destination: String, stacked: Bool) -> some View {
        shortcut(destination) { enabled in
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                HStack(spacing: Theme.Space.xs) {
                    Text(i18n.t(title)).font(.subheadline.weight(.medium))
                    if enabled { chevron }
                }
                MetricValue(value: AppFormat.money(metric.revenue))
                    .font(.title2.bold().monospacedDigit())
                    .fixedSize(horizontal: !stacked, vertical: true)
                Text(invoiceText(metric.saleCount))
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.8))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
    }

    private func metric(_ destination: String, icon: String, title: String, detail: String, value: String,
                        color: Color = Theme.text, route: AppRoute? = nil) -> some View {
        let stacked = textSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Space.xs))
            : AnyLayout(HStackLayout(spacing: Theme.Space.sm))
        return shortcut(destination, route: route) { enabled in
            HStack(spacing: Theme.Space.md) {
                if !stacked {
                    Image(systemName: icon)
                        .foregroundStyle(Theme.primary)
                        .frame(width: 24)
                        .accessibilityHidden(true)
                }
                layout {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(i18n.t(title)).font(.subheadline.weight(.medium)).foregroundStyle(Theme.text)
                        Text(detail).font(.caption).foregroundStyle(Theme.muted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    MetricValue(value: value)
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(color)
                        .multilineTextAlignment(stacked ? .leading : .trailing)
                }
                if enabled { chevron.foregroundStyle(Theme.muted) }
            }
            .padding(.vertical, Theme.Space.sm)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder
    private func shortcut<Content: View>(_ key: String, route: AppRoute? = nil, @ViewBuilder content: (Bool) -> Content) -> some View {
        if DestinationRegistry.isVisible(key, auth: auth) && (key != "accounting" || auth.has("sales.viewAll")) {
            if let route {
                NavigationLink(value: route) { content(true) }.buttonStyle(.plain)
            } else {
                Button { navigation.selectDestination(key) } label: { content(true) }
                    .buttonStyle(.plain)
            }
        } else {
            content(false)
        }
    }

    private var chevron: some View {
        Image(systemName: "chevron.forward")
            .font(.caption2.bold())
            .accessibilityHidden(true)
    }

    private var sectionHeading: AnyLayout {
        textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Space.xs))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Theme.Space.sm))
    }

    private func purchaseContractsSection(_ contracts: DashboardSummary.PurchaseContracts) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            sectionHeading {
                SectionHeader(i18n.t("dashboard.purchaseContracts"))
                if auth.has("purchasing.view") {
                    Button {
                        navigation.selectDestination("purchasing")
                    } label: {
                        Text(i18n.t("dashboard.viewPurchasing"))
                            .font(.footnote.weight(.semibold))
                    }
                }
            }

            dashboardCard {
                if contracts.skus.isEmpty {
                    DashboardEmptyRow(text: i18n.t("dashboard.noPurchaseContracts"), embedded: true)
                } else {
                    sectionHeading {
                        DashboardBadge(text: i18n.t(contracts.contractCount == 1 ? "dashboard.activeContract" : "dashboard.activeContracts", ["n": contracts.contractCount.formatted()]), color: Theme.primary)
                        DashboardBadge(text: i18n.t(contracts.totalQty == 1 ? "dashboard.tireInbound" : "dashboard.tiresInbound", ["n": contracts.totalQty.formatted()]), color: Theme.muted)
                    }
                    .padding(.vertical, Theme.Space.sm)

                    ForEach(contracts.skus.prefix(8)) { item in
                        Divider()
                        RowLine(title: "\(item.brand) \(item.model)", subtitle: "\(item.size) · \(item.sku)", trailing: i18n.t("dashboard.onOrder", ["n": item.qty.formatted()]))
                    }
                }
            }
        }
    }

    private func lowStockSection(_ items: [DashboardSummary.LowStockSku]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            sectionHeading {
                SectionHeader(i18n.t("dashboard.lowStockTitle"))
                if !items.isEmpty {
                    Text(i18n.t("inventory.onHandAndReorder"))
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: !textSize.isAccessibilitySize, vertical: true)
                }
            }

            if items.isEmpty {
                DashboardEmptyRow(text: i18n.t("dashboard.aboveReorder"))
            } else {
                dashboardCard {
                    ForEach(items) { item in
                        if item.id != items.first?.id { Divider() }
                        let row = RowLine(
                            title: "\(item.brand) \(item.model)",
                            subtitle: "\(item.size) · \(item.sku)",
                            trailing: "\(item.onHand) / \(item.reorderPoint)"
                        )
                        .padding(.vertical, Theme.Space.xs)
                        if auth.has("inventory.view") {
                            NavigationLink(value: AppRoute.skuDetail(item.id)) {
                                HStack {
                                    row
                                    chevron.foregroundStyle(Theme.muted)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        } else {
                            row
                        }
                    }
                }
            }
        }
    }

    private var periodPicker: some View {
        SectionTabs(i18n.t("dashboard.topSellerPeriod"), selection: $months, options: [1, 3, 6, 12], style: .filter) { period in
            i18n.t(period == 12 ? "dashboard.period.1y" : "dashboard.period.\(period)m")
        }
    }

    private func topSellerSection(_ items: [DashboardSummary.TopSku]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            sectionHeading {
                SectionHeader(i18n.t("dashboard.topSellers"))
                if auth.has("sales.view") {
                    NavigationLink(value: AppRoute.bestSellers(months: months, warehouse: "")) {
                        Text(i18n.t("bestSellers.viewAll"))
                            .font(.caption.weight(.semibold))
                    }
                }
            }

            periodPicker

            if !rankingsAreCurrent && store.errorMessage == nil {
                DashboardLoadingRow(text: i18n.t("dashboard.loadingRankings"))
            } else if !rankingsAreCurrent {
                DashboardEmptyRow(text: i18n.t("dashboard.rankingsUnavailable"))
            } else if items.isEmpty {
                DashboardEmptyRow(text: i18n.t("dashboard.noTopSellers"))
            } else {
                dashboardCard {
                    ForEach(items) { item in
                        if item.id != items.first?.id { Divider() }
                        RowLine(
                            title: "\(item.brand) \(item.model)",
                            subtitle: "\(item.size) · \(item.sku)",
                            trailing: i18n.t("dashboard.sold", ["n": item.qty.formatted()])
                        )
                    }
                }
            }
        }
    }

    private func mostOrderedSection(_ items: [DashboardSummary.TopSku]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            SectionHeader(i18n.t("dashboard.mostOrdered"))

            if !rankingsAreCurrent && store.errorMessage == nil {
                DashboardLoadingRow(text: i18n.t("dashboard.loadingRankings"))
            } else if !rankingsAreCurrent {
                DashboardEmptyRow(text: i18n.t("dashboard.rankingsUnavailable"))
            } else if items.isEmpty {
                DashboardEmptyRow(text: i18n.t("dashboard.noMostOrdered"))
            } else {
                dashboardCard {
                    ForEach(items) { item in
                        if item.id != items.first?.id { Divider() }
                        RowLine(
                            title: "\(item.brand) \(item.model)",
                            subtitle: "\(item.size) · \(item.sku)",
                            trailing: i18n.t("dashboard.ordered", ["n": item.qty.formatted()])
                        )
                    }
                }
            }
        }
    }

    private func invoiceText(_ count: Int) -> String {
        i18n.t(count == 1 ? "dashboard.invoice" : "dashboard.invoices", ["n": count.formatted()])
    }

    private func dashboardCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            content()
        }
        .padding(.horizontal, Theme.Space.md)
        .padding(.vertical, Theme.Space.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.md)
                .stroke(Theme.border)
        )
    }
}

private struct DashboardWarehouseCard: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.scenePhase) private var phase
    let revision: Int
    let loader: DashboardNativeView.WarehouseLoader
    @State private var report: WarehousePerformanceReport?
    @State private var code = ""
    @State private var error: String?
    @State private var request = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            NavigationLink(value: AppRoute.module("warehousePerformance")) {
                AdaptiveStack {
                    Text(i18n.shop("Warehouse performance", "仓库业绩")).font(.headline).foregroundStyle(Theme.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Label(i18n.shop("Report", "报表"), systemImage: "arrow.up.forward.square")
                        .font(.subheadline)
                }.frame(minHeight: 44)
            }
            if let error {
                InlineErrorText(message: error)
                Button(i18n.t("common.retry")) { Task { await load() } }
            } else if let report {
                Text("\(report.from) – \(report.to)").font(.caption).foregroundStyle(Theme.muted)
                if report.warehouses.isEmpty {
                    Text(i18n.shop("No warehouse activity in this period.", "此期间没有仓库交易。"))
                } else {
                    Picker(i18n.shop("Warehouse", "仓库"), selection: $code) {
                        Text(i18n.shop("Combined", "合计")).tag("")
                        ForEach(report.warehouses, id: \.warehouseCode) { row in
                            Text(row.warehouseName ?? "").tag(row.warehouseCode ?? "")
                        }
                    }.pickerStyle(.menu)
                    let row = report.warehouses.first { $0.warehouseCode == code }
                    amount(i18n.shop("Net sales", "净销售额"), row?.netSales ?? report.total(\.netSales))
                    amount(i18n.shop("Cost of goods sold", "销售成本"), row?.costOfGoodsSold ?? report.total(\.costOfGoodsSold))
                    amount(i18n.shop("Gross profit", "毛利润"), row?.grossProfit ?? report.total(\.grossProfit)).bold()
                    amount(i18n.shop("Container costs", "集装箱费用"), row?.containerCosts ?? report.total(\.containerCosts))
                    if row == nil, report.warehouses.count != report.rows.count {
                        Text(i18n.shop("Combined figures exclude unassigned activity.", "合计不含未分配到仓库的交易。"))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .padding(.vertical, Theme.Space.sm)
        .task(id: phase == .active ? revision : nil) { if phase == .active { await load() } }
    }

    private func amount(_ title: String, _ number: Double) -> some View {
        AdaptiveStack(alignment: .firstTextBaseline) {
            Text(title).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
            MetricValue(value: AppFormat.money(number)).font(.body.monospacedDigit())
        }
    }

    @MainActor private func load() async {
        guard DestinationRegistry.isVisible("warehousePerformance", auth: auth) else { return }
        let ticket = UUID()
        request = ticket
        do {
            let response = try await loader()
            guard !Task.isCancelled, request == ticket else { return }
            if !response.warehouses.contains(where: { $0.warehouseCode == code }) { code = "" }
            report = response
            error = nil
        } catch {
            if !Task.isCancelled, request == ticket { self.error = error.localizedDescription }
        }
    }
}

private struct DashboardLoadingRow: View {
    let text: String

    var body: some View {
        HStack(spacing: Theme.Space.sm) {
            ProgressView()
            Text(text)
                .font(.subheadline)
                .foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Theme.Space.md)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).stroke(Theme.border))
    }
}

private struct DashboardEmptyRow: View {
    let text: String
    var embedded = false

    var body: some View {
        Text(LocalizedStringKey(text))
            .font(.subheadline)
            .foregroundStyle(Theme.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Theme.Space.md)
            .background(embedded ? Color.clear : Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.md)
                    .stroke(embedded ? Color.clear : Theme.border)
            )
    }
}

private struct DashboardBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, Theme.Space.sm)
            .padding(.vertical, Theme.Space.xs)
            .background(color.opacity(0.1))
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
    }
}

private struct InventorySortOption: Identifiable {
    let id: String
    let label: String
}

private enum InventoryLabels {
    static let sortOptions: [InventorySortOption] = [
        InventorySortOption(id: "", label: "Default"),
        InventorySortOption(id: "sku", label: "SKU"),
        InventorySortOption(id: "itemCode", label: "Item code"),
        InventorySortOption(id: "productCode", label: "Product code"),
        InventorySortOption(id: "priceWholesale", label: "Wholesale price"),
        InventorySortOption(id: "brand", label: "Brand"),
        InventorySortOption(id: "model", label: "Model"),
        InventorySortOption(id: "size", label: "Size"),
        InventorySortOption(id: "category", label: "Category"),
        InventorySortOption(id: "position", label: "Position"),
        InventorySortOption(id: "priceRetail", label: "Retail price"),
        InventorySortOption(id: "priceFleet", label: "Fleet price"),
        InventorySortOption(id: "priceCost", label: "Cost"),
        InventorySortOption(id: "reorderPoint", label: "Reorder point"),
        InventorySortOption(id: "createdAt", label: "Created")
    ]

    @MainActor
    static func label(_ value: String, in options: [TireFilterOption], using i18n: I18nStore) -> String {
        guard let match = options.first(where: { $0.value == value }) else {
            return value.replacingOccurrences(of: "_", with: " ")
        }
        return i18n.t(match.labelKey)
    }

    static func sort(_ value: String) -> String {
        sortOptions.first { $0.id == value }?.label ?? "Default"
    }
}

private struct InventoryExportConfiguration {
    let selectedIDs: [String]
    let q: String?
    let category: TireCategory?
    let position: TirePosition?
    let brand: String?
    let hideZeroStock: Bool
    let location: String?
    let matchCount: Int
}

private enum InventoryExportScope: String, Identifiable {
    case filters
    case all
    case selected

    var id: String { rawValue }
}

private final class InventoryExportFile: Identifiable {
    let id = UUID()
    let url: URL

    init(url: URL) {
        self.url = url
    }

    deinit {
        TemporaryDownloadStore.remove(url)
    }
}

private struct InventoryExportShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

private extension AuthStore {
    var mayExportInventory: Bool {
        has("inventory.view") && (has("inventory.export") || user?.warehouseScope == nil)
    }
}

private struct InventoryExportSheet: View {
    @EnvironmentObject private var auth: AuthStore
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var i18n: I18nStore

    let configuration: InventoryExportConfiguration
    let warehouses: [Warehouse]

    @State private var scope: InventoryExportScope
    @State private var hideZeroStock: Bool
    @State private var location: String
    @State private var exporting = false
    @State private var errorMessage: String?
    @State private var exportFile: InventoryExportFile?

    init(configuration: InventoryExportConfiguration, warehouses: [Warehouse]) {
        self.configuration = configuration
        self.warehouses = warehouses
        _scope = State(initialValue: configuration.selectedIDs.isEmpty ? .filters : .selected)
        _hideZeroStock = State(initialValue: configuration.hideZeroStock)
        _location = State(initialValue: configuration.location ?? "")
    }

    private var scopes: [InventoryExportScope] {
        configuration.selectedIDs.isEmpty ? [.filters, .all] : [.filters, .all, .selected]
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(i18n.t("inventory.export.scope")) {
                    Picker(i18n.t("inventory.export.scope"), selection: $scope) {
                        ForEach(scopes) { option in
                            Text(scopeLabel(option)).tag(option)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }

                Section {
                    Toggle(i18n.t("inventory.export.hideZero"), isOn: $hideZeroStock)
                        .disabled(scope == .selected)

                    if !auth.isLocal, warehouses.count > 1 {
                        Picker(i18n.t("inventory.export.warehouse"), selection: $location) {
                            Text(i18n.t("inventory.allWarehouses")).tag("")
                            ForEach(warehouses) { warehouse in
                                Text("\(warehouse.code) — \(warehouse.name)").tag(warehouse.code)
                            }
                        }
                    }
                }

                Section {
                    Text(i18n.t("inventory.export.totalNote"))
                        .font(.footnote)
                        .foregroundStyle(Theme.muted)
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline)
                            .foregroundStyle(Theme.danger)
                    }
                }
            }
            .navigationTitle(i18n.t("inventory.export.title"))
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(exporting)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(i18n.t("common.cancel")) {
                        dismiss()
                    }
                    .disabled(exporting)
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button(exporting ? i18n.t("common.exporting") : i18n.t("common.export")) {
                        Task { await export() }
                    }
                    .disabled(exporting)
                }
            }
        }
        .sheet(item: $exportFile, onDismiss: {
            dismiss()
        }) { file in
            InventoryExportShareSheet(url: file.url)
        }
    }

    private func scopeLabel(_ option: InventoryExportScope) -> String {
        switch option {
        case .filters:
            i18n.t("inventory.export.scopeFilters", ["n": configuration.matchCount])
        case .all:
            i18n.t("inventory.export.scopeAll")
        case .selected:
            i18n.t("inventory.export.scopeSelected", ["n": configuration.selectedIDs.count])
        }
    }

    @MainActor
    private func export() async {
        guard !exporting, auth.mayExportInventory, !auth.isLocal || auth.localWarehouseCode != nil else { return }
        let session = AppSessionIdentity(auth)
        exporting = true
        errorMessage = nil
        defer { exporting = false }

        do {
            let usesFilters = scope == .filters
            let url = try await InventoryAPI().exportSkus(
                ids: scope == .selected ? configuration.selectedIDs : nil,
                q: usesFilters ? configuration.q : nil,
                category: usesFilters ? configuration.category : nil,
                position: usesFilters ? configuration.position : nil,
                brand: usesFilters ? configuration.brand : nil,
                inStock: scope == .selected ? false : hideZeroStock,
                location: auth.localWarehouseCode ?? location.nilIfBlank
            )
            guard session.isCurrent(auth), auth.mayExportInventory, !Task.isCancelled else {
                TemporaryDownloadStore.remove(url)
                return
            }
            exportFile = InventoryExportFile(url: url)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription
                ?? i18n.t("inventory.exportFailedBody")
        }
    }
}

struct InventoryListRequest: Equatable {
    let q: String?
    let category: String?
    let position: String?
    let brand: String?
    let sortBy: String?
    let sortOrder: String?
    let inStock: Bool?
    var location: String?
}

extension InventorySkuPage: ListPageResponse {}

/// Derive the header when a page arrives instead of rescanning stock as the user types.
@MainActor
final class InventoryListStore: PaginatedListStore<InventorySkuPage, InventoryListRequest> {
    private let forQuote: Bool
    private var cachedPriceRequest: SalePriceRequest?
    private(set) var serverTotals: InventoryTotals?
    private(set) var totals: InventoryTotals?
    private(set) var quoteAvailability: InventoryAvailability.Summary?

    private(set) var firstLoad: InventoryFirstLoad?

    convenience init(forQuote: Bool, client: APIClient) {
        let catalog = InventoryFirstLoad(client: client)
        self.init(forQuote: forQuote) { request, page, pageSize in
            try await catalog.load(request, page: page, size: pageSize)
        }
        if !forQuote { firstLoad = catalog }
    }

    init(forQuote: Bool, loader: @escaping Loader) {
        self.forQuote = forQuote
        // The quote picker refreshes history for all candidates per page.
        // Retain its larger batch to avoid repeated price requests.
        super.init(pageSize: forQuote ? 1000 : 100, loader: loader)
    }

    override func didAccept(_ result: InventorySkuPage, scope: InventoryListRequest) {
        if forQuote {
            cachedPriceRequest = nil
            quoteAvailability = InventoryAvailability.summary(items: items, location: scope.location, hasMorePages: hasMore)
        } else {
            serverTotals = result.page == 1 ? result.totals : (result.totals ?? serverTotals)
            totals = serverTotals ?? InventoryTotals.subtotal(items, location: scope.location)
        }
    }

    /// Normalization deduplicates and sorts every loaded ID. Reuse it across
    /// row renders, cart edits and typing while the customer and pages match.
    func priceRequest(customerID: String?) -> SalePriceRequest {
        guard forQuote, latestPage != nil, let customerID = customerID?.nilIfBlank else {
            return SalePriceRequest(customerId: nil, skuIds: [])
        }
        if let cachedPriceRequest, cachedPriceRequest.customerId == customerID {
            return cachedPriceRequest
        }
        let request = SalePriceRequest(customerId: customerID, skuIds: items.map(\.id))
        cachedPriceRequest = request
        return request
    }
}

extension InventoryTotals {
    static func subtotal<Rows: Collection>(_ items: Rows, location selectedWarehouse: String?) -> Self where Rows.Element == TireSku {
        var units = 0
        var reserved = 0
        var costValue: Decimal? = .zero
        var retailValue: Decimal = .zero

        for sku in items {
            // Book value is rounded for each stock row. A missing cost is never zero.
            for row in sku.inventory where selectedWarehouse == nil || row.location == selectedWarehouse {
                units += row.qtyOnHand
                reserved += row.qtyReserved
                guard row.qtyOnHand != 0 else { continue }
                if let total = costValue, let amount = InventoryValuation.amount(row.qtyOnHand, row.unitCost) {
                    costValue = total + amount
                } else {
                    costValue = nil
                }
                retailValue += InventoryValuation.amount(row.qtyOnHand, sku.priceRetail) ?? 0
            }
        }

        return InventoryTotals(
            skus: items.count,
            units: units,
            reserved: reserved,
            available: units - reserved,
            costValue: costValue.map { NSDecimalNumber(decimal: $0).doubleValue },
            retailValue: NSDecimalNumber(decimal: retailValue).doubleValue,
            location: selectedWarehouse
        )
    }
}

struct InventoryListNativeView: View {
    var selectForQuote = false
    var dismissAfterSelection = true

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @EnvironmentObject private var navigation: AppNavigationModel
    @EnvironmentObject private var quote: QuoteStore

    @StateObject private var store: InventoryListStore
    private let client: APIClient
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.scrollListControls) private var scrollControls

    private let management: Bool
    @State private var attributes: [TireAttribute]?
    @State private var layout: TableColumns<CatalogField>?
    @State private var editingColumns = false
    @State private var creatingSku = false
    @State private var photos: TireSku?

    private var columnTable: ColumnTable { management ? .sku : .inventory }
    private var defaultFields: [CatalogField] {
        (management ? CatalogField.management : CatalogField.inventory).filter { auth.canViewCost || !$0.requiresCostAccess }
    }

    init(selectForQuote: Bool = false, dismissAfterSelection: Bool = true, management: Bool = false, client: APIClient = .shared) {
        self.management = management
        _showZeroStock = State(initialValue: management)
        self.selectForQuote = selectForQuote
        self.dismissAfterSelection = dismissAfterSelection
        self.client = client
        _store = StateObject(wrappedValue: InventoryListStore(forQuote: selectForQuote, client: client))
    }

    @StateObject private var priceHistory = SalePriceHistoryStore()
    private var priceRequest: SalePriceRequest {
        store.priceRequest(customerID: selectForQuote ? quote.customer?.id : nil)
    }

    @State private var q = ""
    @State private var committedQuery: String?
    @State private var category = ""
    @State private var position = ""
    @State private var brand = ""
    @State private var brands: [String] = []
    @State private var sortBy = ""
    @State private var sortOrder = "asc"
    // Out-of-stock rows are hidden by default; this opts back into them.
    @State private var showZeroStock = false
    @State private var warehouses: [Warehouse] = []
    @State private var location = ""
    @State private var didChooseInitialLocation = false
    @State private var loadingWarehouses = false
    @State private var warehouseLookupFinished = false
    @State private var warehouseError: String?
    @State private var addingSkuID: String?
    @State private var salePriceError: String?
    @State private var deletion: SkuDeletionSelection?
    @State private var selectingRows = false
    @State private var selectedSkuIDs: Set<String> = []
    @State private var showingExportOptions = false
    @State private var scrollSkuID: String?
    @State private var inventoryDetailRevision = 0
    @State private var breakdown: InventoryBreakdown?

    private var selectedLocation: String {
        auth.localWarehouseCode ?? (selectForQuote ? quote.location : location)
    }

    private var allowsCostSort: Bool {
        auth.canViewCost && selectedLocation.isEmpty
    }

    private var items: [TireSku] { store.items }
    private var total: Int { store.total }
    private var hasLoaded: Bool { store.latestPage != nil && store.scope == currentRequest && store.failedPage != 1 }
    private var errorMessage: String? { store.failedPage == 1 ? store.errorMessage : nil }

    private var exportConfiguration: InventoryExportConfiguration {
        InventoryExportConfiguration(
            selectedIDs: selectedSkuIDs.sorted(),
            q: q.nilIfBlank,
            category: category.nilIfBlank,
            position: position.nilIfBlank,
            brand: brand.nilIfBlank,
            hideZeroStock: !showZeroStock,
            location: selectedLocation.nilIfBlank,
            matchCount: total
        )
    }

    private var hasActiveFilters: Bool {
        !category.isEmpty || !position.isEmpty || !brand.isEmpty || !sortBy.isEmpty
    }

    private var currentRequest: InventoryListRequest {
        let sort = sortBy == "priceCost" && !allowsCostSort ? nil : sortBy.nilIfBlank
        return InventoryListRequest(
            q: q.nilIfBlank,
            category: category.nilIfBlank,
            position: position.nilIfBlank,
            brand: brand.nilIfBlank,
            sortBy: sort,
            sortOrder: sort == nil ? nil : sortOrder,
            inStock: showZeroStock ? nil : true,
            location: selectedLocation.nilIfBlank
        )
    }

    private var readyRequest: InventoryListRequest? {
        guard management || !warehouses.isEmpty, !auth.isLocal || auth.localWarehouseCode != nil,
              !selectForQuote || quote.location == selectedLocation else { return nil }
        let request = currentRequest
        return warehouseLookupFinished && request.q == committedQuery ? request : nil
    }

    private var activeFilterCount: Int {
        [category, position, brand, sortBy].filter { !$0.isEmpty }.count
    }

    private var activeSummary: String? {
        var parts: [String] = []
        if !category.isEmpty { parts.append(InventoryLabels.label(category, in: TireFilterOptions.categories, using: i18n)) }
        if !position.isEmpty { parts.append(InventoryLabels.label(position, in: TireFilterOptions.positions, using: i18n)) }
        if !brand.isEmpty { parts.append(brand) }
        if !sortBy.isEmpty {
            let label = sortBy == "priceFleet" ? i18n.t("sku.fleetPrice") : InventoryLabels.sort(sortBy)
            parts.append("\(label) \(sortOrder.uppercased())")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " • ")
    }

    var body: some View {
        BrowsingWorkspaceColumns(
            selectionID: navigation.selectedInventoryID,
            allowsSplit: !selectForQuote,
            clearSelection: navigation.clearInventoryItem(ifSelected:)
        ) { usesSplit in
            inventoryListPane(usesSplitView: usesSplit)
        } detail: {
            selectedInventoryDetail
        }
        .background(Theme.background)
        .task {
            if management { warehouseLookupFinished = true }
            else if warehouses.isEmpty { await loadWarehouses() }
        }
        .task {
            if let values = try? await TireAttributesAPI(client: client).list(), !Task.isCancelled {
                attributes = values
            }
        }
        .task(id: auth.sessionRevision) {
            guard !selectForQuote, layout == nil else { return }
            let session = AppSessionIdentity(auth)
            guard let settings = try? await UsersAPI(client: client).preferences(),
                  session.isCurrent(auth), !Task.isCancelled, layout == nil, !editingColumns else { return }
            let saved = columnTable.saved(in: settings)
            if saved.order != nil || saved.hidden != nil {
                layout = TableColumns(columnTable, defaults: defaultFields, settings: settings)
            }
        }
        .task { if brands.isEmpty { await loadBrands() } }
        .task(id: q.nilIfBlank) { [query = q.nilIfBlank] in
            guard query != committedQuery else { return }
            if query != nil { try? await Task.sleep(for: .milliseconds(300)) }
            guard !Task.isCancelled else { return }
            committedQuery = query
        }
        .task(id: readyRequest) { [request = readyRequest] in
            guard let request, !Task.isCancelled, request == currentRequest,
                  store.scope != request || !hasLoaded else { return }
            await reload()
        }
        .onChange(of: selectedLocation) { _, _ in
            selectedSkuIDs.removeAll()
            if !allowsCostSort, sortBy == "priceCost" { sortBy = "" }
        }
        .task(id: priceRequest) { [request = priceRequest] in
            if selectForQuote { await priceHistory.load(request) }
        }
        .task {
            guard selectForQuote else { return }
            do {
                try await quote.loadPricingPolicy()
            } catch {
                salePriceError = (error as? LocalizedError)?.errorDescription ?? i18n.t("salePrice.resolveError")
            }
        }
        .spreadsheetImport(.inventory, enabled: !selectForQuote && !selectingRows) { await reload() }
        .debugLayoutProbe("InventoryScreen")
        .toolbar {
            if !selectForQuote {
                if selectingRows {
                    if auth.has("inventory.manage") {
                        ToolbarItem(placement: .topBarLeading) {
                            Button(role: .destructive) {
                                let snapshot = SkuDeletionSelection(items: items.filter { selectedSkuIDs.contains($0.id) })
                                if snapshot.ids == selectedSkuIDs { deletion = snapshot }
                            } label: {
                                Label(i18n.shop("Delete selected SKUs", "删除选中的 SKU"), systemImage: "trash")
                            }
                            .disabled(selectedSkuIDs.isEmpty || store.scope != currentRequest || store.loading
                                      || !selectedSkuIDs.isSubset(of: Set(items.map(\.id))))
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button {
                            selectingRows = false
                        } label: {
                            Label(i18n.t("common.done"), systemImage: "checkmark")
                        }
                    }
                } else {
                    AppOverflowMenu(title: i18n.t("common.actions")) {
                        inventoryActions
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if selectingRows && !selectForQuote {
                selectionBar
                    .disabled(store.scope != currentRequest)
            }
        }
        .navigationDestination(isPresented: $creatingSku) {
            if auth.has("inventory.manage"), auth.has("pricing.manage") { SkuFormNativeView(editing: nil) }
        }
        .sheet(isPresented: $editingColumns) {
            ColumnEditor(layout ?? TableColumns(columnTable, defaults: defaultFields), client: client) { layout = $0 }
        }
        .sheet(item: $photos) { item in
            SkuImagesManagementSheet(skuId: item.id, skuLabel: item.sku)
        }
        .sheet(item: $deletion) { selection in
            SkuDeletionReview(ids: selection.ids, items: selection.items, client: client) { result in
                let kept = Set(result.blocked.map(\.id))
                selectedSkuIDs = kept
                if kept.isEmpty { selectingRows = false }
                if let id = navigation.selectedInventoryID, selection.ids.contains(id), !kept.contains(id) {
                    navigation.clearInventoryItem(ifSelected: id)
                }
                Task { await reload() }
            }
        }
        .sheet(isPresented: $showingExportOptions) {
            InventoryExportSheet(configuration: exportConfiguration, warehouses: warehouses)
        }
        .sheet(item: $breakdown) { InventoryBreakdownSheet(snapshot: $0) }
        .onReceive(NotificationCenter.default.publisher(for: .browsingRecordDidChange)) { note in
            guard let change = note.object as? BrowsingRecordChange, change.kind == .inventory else { return }
            if change.deleted {
                selectedSkuIDs.remove(change.id)
                navigation.clearInventoryItem(ifSelected: change.id)
            } else if navigation.selectedInventoryID == change.id {
                inventoryDetailRevision &+= 1
            }
            Task { await reload() }
        }
    }

    private func inventoryListPane(usesSplitView: Bool) -> some View {
        let request = priceRequest
        return AdaptiveFilterList(onRefresh: {
            guard warehouseLookupFinished, readyRequest != nil else { return }
            await reload()
            // A changed candidate set starts its own task.
            if selectForQuote, request == priceRequest { await priceHistory.load(request) }
        }) {
            VStack(spacing: 0) {
                filters
                if scrollControls, hasLoaded, !items.isEmpty || store.hasMore {
                    inventoryTotal
                }
            }
        } rows: {
            if selectForQuote, auth.isLocal, warehouseLookupFinished, quote.location != selectedLocation {
                InlineErrorText(message: i18n.shop("Check the warehouse on this sale first.", "请先检查销售单的仓库。"))
            } else if let errorMessage, store.scope == currentRequest {
                RetryView(message: errorMessage) { Task { await reload() } }
            } else if hasLoaded && items.isEmpty && !store.hasMore {
                emptyInventory
            } else if hasLoaded {
                if !scrollControls {
                    inventoryTotal
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Theme.background)
                }
                inventoryRows(usesSplitView: usesSplitView, request: request)
                    .disabled(store.scope != currentRequest)
            } else {
                LoadingView(label: i18n.t("common.loading"))
            }
        }
        .scrollPosition(id: $scrollSkuID)
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var selectedInventoryDetail: some View {
        if let id = navigation.selectedInventoryID {
            SkuLookupNativeView(idOrSku: id, initialLocation: selectedLocation.nilIfBlank)
                .id("\(id)-\(selectedLocation)-\(inventoryDetailRevision)")
        } else {
            BrowsingSelectionPrompt(
                title: i18n.t("browse.inventory"),
                message: i18n.t("browse.inventoryHint"),
                systemImage: "circle.grid.3x3"
            )
        }
    }

    private var inventoryActions: some View {
        Group {
            if !management, auth.has("inventory.manage"), auth.has("pricing.manage") {
                Button { creatingSku = true } label: {
                    Label(i18n.t("skuManagement.newSku"), systemImage: "plus.circle")
                }
            }
            if !management {
                Button { editingColumns = true } label: {
                    Label(i18n.shop("Customize columns", "自定义列"), systemImage: "rectangle.split.3x1")
                }
                subtotalButton
            }
            if !management, (auth.isLocal || warehouses.count > 1), auth.has("transfers.manage") {
                NavigationLink(value: AppRoute.newTransfer) {
                    Label(i18n.shop("New transfer", "新建调拨"), systemImage: "arrow.left.arrow.right")
                }
            }
            if auth.canActOrRequest("inventory.adjust") {
                NavigationLink {
                    StockAdjustBatchNativeView(
                        initialSkuIDs: [],
                        initialLocation: selectedLocation.nilIfBlank
                    )
                } label: {
                    Label(i18n.t("inventory.stockAdjust"), systemImage: "plus.forwardslash.minus")
                }
            }
            if auth.mayExportInventory {
                Button {
                    showingExportOptions = true
                } label: {
                    Label(i18n.t("common.export"), systemImage: "square.and.arrow.up")
                }
                .disabled(!hasLoaded || store.scope != currentRequest)
            }
            Button {
                selectingRows = true
            } label: {
                Label(i18n.t("common.select"), systemImage: "checkmark.circle")
            }
        }
    }

    private var inventoryTotal: some View {
        Group {
            if management {
                Text(i18n.t(total == 1 ? "inventory.oneSku" : "inventory.skuCount", ["n": total.formatted()]))
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if let summary = store.quoteAvailability {
                AdaptiveStack {
                    Image(systemName: "shippingbox.fill")
                        .foregroundStyle(Theme.primary)

                    let quantity = summary.quantity
                    VStack(alignment: .leading, spacing: 1) {
                        Text(summary.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.muted)

                        Text("\(quantity.formatted()) \(quantity == 1 ? "tire" : "tires")")
                            .font(.headline.monospacedDigit())
                            .foregroundStyle(Theme.text)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Text(i18n.t(total == 1 ? "inventory.oneSku" : "inventory.skuCount", ["n": total.formatted()]))
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Theme.muted)
                }
            } else if let totals = store.totals {
                VStack(alignment: .leading, spacing: Theme.Space.sm) {
                    if store.serverTotals == nil && store.hasMore {
                        Text(i18n.t("inventory.loadedTotals"))
                            .font(.caption).foregroundStyle(Theme.muted)
                    }
                    inventorySummaryLayout {
                        VStack(alignment: .leading, spacing: 2) {
                            Text((totals.location ?? i18n.t("inventory.allWarehouses")).uppercased())
                                .font(.caption2.weight(.bold))
                                .tracking(0.7)
                                .foregroundStyle(Theme.primary)

                            HStack(alignment: .firstTextBaseline, spacing: 5) {
                                Text(totals.units.formatted())
                                    .font(.title2.weight(.bold).monospacedDigit())
                                    .foregroundStyle(Theme.text)
                                Text(i18n.t("inventory.onHand"))
                                    .font(.caption)
                                    .foregroundStyle(Theme.muted)
                            }
                        }

                        if !textSize.isAccessibilitySize { Spacer(minLength: Theme.Space.md) }

                        VStack(alignment: textSize.isAccessibilitySize ? .leading : .trailing, spacing: 3) {
                            Text(i18n.t(totals.skus == 1 ? "inventory.oneSku" : "inventory.skuCount", ["n": totals.skus.formatted()]))
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .foregroundStyle(Theme.text)
                            Text(i18n.t("inventory.availability", [
                                "available": totals.available.formatted(), "reserved": totals.reserved.formatted()
                            ]))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(Theme.muted)
                        }
                    }

                    inventorySummaryLayout {
                        if auth.canViewCost, let cost = totals.costValue {
                            InventoryLedgerMetric(label: i18n.t("inventory.costValue"), value: AppFormat.money(cost))
                            Divider()
                        }

                        InventoryLedgerMetric(
                            label: i18n.t("inventory.retailValue"),
                            value: AppFormat.money(totals.retailValue)
                        )
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, Theme.Space.lg)
        .padding(.vertical, Theme.Space.sm)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.md)
                .stroke(Theme.border)
        }
        .padding(.horizontal, Theme.Space.lg)
        .padding(.top, Theme.Space.xs)
        .padding(.bottom, Theme.Space.sm)
        .accessibilityElement(children: .combine)
    }

    private var subtotalButton: some View {
        Button {
            guard let page = store.latestPage, store.scope == currentRequest else { return }
            breakdown = InventoryBreakdown(items: items, pageSize: page.pageSize, location: store.scope?.location,
                                           selected: selectingRows ? selectedSkuIDs : [], matching: store.serverTotals)
        } label: {
            Label(i18n.shop("Stock subtotals", "库存小计"), systemImage: "sum")
        }
        .disabled(items.isEmpty || store.scope != currentRequest || store.failedPage == 1)
    }

    private var inventorySummaryLayout: AnyLayout {
        textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Space.sm))
            : AnyLayout(HStackLayout(alignment: .top, spacing: Theme.Space.sm))
    }

    @ViewBuilder
    private func inventoryRows(usesSplitView: Bool, request: SalePriceRequest) -> some View {
        if let errorMessage {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(errorMessage).font(.caption).foregroundStyle(Theme.danger)
                Button(i18n.t("common.retry")) { Task { await reload() } }
                    .buttonStyle(.borderless)
            }
        }
        if selectForQuote {
            SalePriceHistoryStatusView(history: priceHistory, request: request)
            if let salePriceError {
                Text(salePriceError)
                    .font(.caption)
                    .foregroundStyle(Theme.danger)
            }
        }
        if selectingRows, !items.isEmpty {
            AdaptiveStack {
                Button(i18n.t("workbook.selectLoaded")) { selectedSkuIDs.formUnion(items.map(\.id)) }
                if !management { subtotalButton }
            }
            .buttonStyle(.borderless)
            .disabled(store.failedPage == 1)
            .listRowSeparator(.hidden)
        }

        ForEach(items) { sku in
            skuRow(sku, usesSplitView: usesSplitView, priceRequest: request)
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if !selectForQuote, auth.has("inventory.manage") {
                        Button { photos = sku } label: { Label(i18n.t("skuImages.action"), systemImage: "photo") }
                        .tint(Theme.primary)
                        NavigationLink(value: AppRoute.skuForm(sku.id)) {
                            Label(i18n.shop("Edit", "编辑"), systemImage: "pencil")
                        }
                    }
                }
                .listRowInsets(EdgeInsets(
                    top: Theme.Space.xs,
                    leading: Theme.Space.lg,
                    bottom: Theme.Space.xs,
                    trailing: Theme.Space.lg
                ))
                .listRowSeparator(.hidden)
                .listRowBackground(
                    usesSplitView && navigation.selectedInventoryID == sku.id
                        ? Theme.primary.opacity(0.12)
                        : Theme.background
                )
        }

        loadMoreRow
            .listRowBackground(Theme.background)
            .listRowSeparator(.hidden)
    }

    @ViewBuilder
    private func catalogRow(_ sku: TireSku) -> some View {
        if let layout {
            CatalogFieldsRow(item: sku, columns: layout.visible.filter { auth.canViewCost || !$0.requiresCostAccess }, location: selectedLocation.nilIfBlank, attributes: attributes ?? [])
        } else if management {
            CatalogFieldsRow(item: sku, columns: [.sku, .size, .brand, .model, .itemCode, .productCode, .priceRetail, .purchasingStatus],
                             location: nil, attributes: attributes ?? [])
        } else {
            InventorySkuRow(sku: sku, location: selectedLocation.nilIfBlank, showsUnitCost: auth.canViewCost, attributes: attributes ?? [])
        }
    }

    @ViewBuilder
    private func skuRow(_ sku: TireSku, usesSplitView: Bool, priceRequest: SalePriceRequest) -> some View {
        if selectForQuote {
            let canAdd = canAddToQuote(sku)
            VStack(alignment: .leading, spacing: Theme.Space.sm) {
                InventorySkuRow(
                    sku: sku,
                    location: selectedLocation.nilIfBlank,
                    showsUnitCost: false,
                    showsAvailableQuantity: true, attributes: attributes ?? []
                )
                Button {
                    Task { await addToQuote(sku) }
                } label: {
                    Label(i18n.t(addingSkuID == sku.id ? "salePrice.adding" : "salePrice.addStandard"), systemImage: "plus.circle")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canAdd)
                SkuSalePriceChoices(
                    sku: sku,
                    history: priceHistory,
                    request: priceRequest,
                    disabled: !canAdd
                ) { chosenPrice in
                    Task { await addToQuote(sku, overridePrice: chosenPrice) }
                }
            }
        } else if selectingRows {
            Button {
                if selectedSkuIDs.contains(sku.id) {
                    selectedSkuIDs.remove(sku.id)
                } else {
                    selectedSkuIDs.insert(sku.id)
                }
            } label: {
                HStack(spacing: Theme.Space.md) {
                    Image(systemName: selectedSkuIDs.contains(sku.id) ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(selectedSkuIDs.contains(sku.id) ? Theme.primary : Theme.muted)

                    catalogRow(sku)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selectedSkuIDs.contains(sku.id) ? .isSelected : [])
        } else if usesSplitView {
            Button {
                navigation.rememberInventoryItem(sku.id)
            } label: {
                catalogRow(sku)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(navigation.selectedInventoryID == sku.id ? .isSelected : [])
        } else {
            NavigationLink {
                SkuDetailNativeView(sku: sku, initialLocation: selectedLocation.nilIfBlank)
            } label: {
                catalogRow(sku)
            }
        }
    }

    private var selectionBar: some View {
        HStack(spacing: Theme.Space.sm) {
            let selected = i18n.t("inventory.export.scopeSelected", ["n": selectedSkuIDs.count])
            Text(textSize.isAccessibilitySize ? selectedSkuIDs.count.formatted() : selected)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .accessibilityLabel(selected)

            Spacer(minLength: Theme.Space.sm)

            if !selectedSkuIDs.isEmpty {
                Button {
                    selectedSkuIDs.removeAll()
                } label: {
                    Image(systemName: "xmark")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.plain)
                .background(Theme.card)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
                .overlay {
                    RoundedRectangle(cornerRadius: Theme.Radius.sm)
                        .stroke(Theme.border)
                }
                .accessibilityLabel(i18n.t("common.clear"))
            }

            if auth.canActOrRequest("inventory.adjust") {
                NavigationLink {
                    StockAdjustBatchNativeView(
                        initialSkuIDs: selectedSkuIDs.sorted(),
                        initialLocation: selectedLocation.nilIfBlank
                    )
                } label: {
                    Image(systemName: "plus.forwardslash.minus")
                        .frame(minWidth: 44, minHeight: 44)
                        .background(Theme.card)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
                        .overlay {
                            RoundedRectangle(cornerRadius: Theme.Radius.sm)
                                .stroke(Theme.border)
                        }
                }
                .buttonStyle(.plain)
                .disabled(selectedSkuIDs.isEmpty)
                .accessibilityLabel(i18n.t("inventory.stockAdjustSelected", ["n": selectedSkuIDs.count]))
            }

            if auth.mayExportInventory {
                Button {
                    showingExportOptions = true
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .frame(minWidth: 44, minHeight: 44)
                        .background(Theme.primary)
                        .foregroundStyle(Theme.primaryText)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
                }
                .buttonStyle(.plain)
                .disabled(selectedSkuIDs.isEmpty)
                .accessibilityLabel(i18n.t("common.export"))
            }
        }
        .padding(.horizontal, Theme.Space.lg)
        .padding(.vertical, Theme.Space.sm)
        .background(.bar)
        .overlay(Rectangle().frame(height: 1).foregroundStyle(Theme.border), alignment: .top)
    }

    @ViewBuilder
    private var loadMoreRow: some View {
        if let loadMoreError = store.errorMessage, store.failedPage != 1 {
            Button {
                Task { await loadMoreIfNeeded() }
            } label: {
                VStack(spacing: 2) {
                    Text("Retry loading more")
                        .font(.caption)
                        .fontWeight(.semibold)
                    Text(loadMoreError)
                        .font(.caption2)
                        .foregroundStyle(Theme.muted)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, Theme.Space.sm)
            }
        } else if store.hasMore && errorMessage == nil {
            HStack(spacing: Theme.Space.sm) {
                Spacer()
                ProgressView()
                Text("Loading more...")
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
                Spacer()
            }
            .padding(.vertical, Theme.Space.md)
            .task(id: store.latestPage?.page) { await loadMoreIfNeeded() }
        } else if hasLoaded && !items.isEmpty {
            Text(i18n.t("inventory.rowsShown", ["n": items.count.formatted()]))
                .font(.caption)
                .foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity)
                .padding(.vertical, Theme.Space.md)
        }
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            HStack(spacing: Theme.Space.sm) {
                compactSearchField
                filterMenu
            }

            if management {
                AdaptiveStack {
                    catalogAction(i18n.shop("Columns", "自定义列"), icon: "rectangle.split.3x1", primary: false) {
                        editingColumns = true
                    }
                    if auth.has("inventory.manage"), auth.has("pricing.manage") {
                        catalogAction(i18n.t("skuManagement.newSku"), icon: "plus", primary: true) { creatingSku = true }
                    }
                }
            } else {
                warehouseFilter
            }

            if let activeSummary {
                BrowsingActiveFilters(summary: activeSummary) {
                    resetFilters(includeSearch: false)
                }
            }
        }
        .padding(.horizontal, Theme.Space.lg)
        .padding(.vertical, Theme.Space.sm)
        .background(Theme.background)
        .overlay(Rectangle().frame(height: 1).foregroundStyle(Theme.border), alignment: .bottom)
    }

    private func catalogAction(_ title: String, icon: String, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Theme.Space.sm) {
                if !textSize.isAccessibilitySize { Image(systemName: icon).accessibilityHidden(true) }
                Text(title).fixedSize(horizontal: false, vertical: true)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(primary ? Theme.primaryText : Theme.primary)
            .padding(.horizontal, Theme.Space.sm)
            .padding(.vertical, Theme.Space.xs)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(primary ? Theme.primary : Theme.primary.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.Radius.md))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var warehouseFilter: some View {
        if !warehouseLookupFinished || loadingWarehouses {
            HStack(spacing: Theme.Space.sm) {
                ProgressView()
                    .tint(Theme.primary)
                Text("Loading warehouses...")
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
            }
            .frame(minHeight: 32)
        } else if warehouses.isEmpty {
            AdaptiveStack {
                Label(
                    warehouseError ?? i18n.t("stockAdjust.noWarehouses"),
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(warehouseError == nil ? Theme.muted : Theme.danger)
                if warehouseError != nil {
                    Button(i18n.t("common.retry")) { Task { await loadWarehouses() } }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
            .frame(minHeight: 32)
        } else if textSize.isAccessibilitySize && !selectForQuote && !auth.isLocal {
            Menu {
                Toggle(i18n.t("inventory.hideOutOfStock"), isOn: Binding(
                    get: { !showZeroStock }, set: { showZeroStock = !$0 }
                ))
                Picker(i18n.t("inventory.warehouse"), selection: $location) {
                    Text(i18n.t("inventory.allWarehouses")).tag("")
                    ForEach(warehouses) { warehouse in
                        Text(warehouseLabel(warehouse.code)).tag(warehouse.code)
                    }
                }
            } label: {
                let stock = i18n.t(showZeroStock ? "inventory.allStock" : "inventory.inStock")
                let warehouse = location.nilIfBlank ?? i18n.t("inventory.allWarehouses")
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.sm) {
                    Image(systemName: "building.2")
                    ViewThatFits(in: .horizontal) {
                        Text("\(warehouse) · \(stock)").fixedSize()
                        VStack(alignment: .leading, spacing: Theme.Space.xs) {
                            Text(warehouse)
                            Text(stock)
                        }
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.primary)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
                .accessibilityLabel("\(warehouse) · \(stock)")
            }
            .buttonStyle(.plain)
        } else if selectForQuote || auth.isLocal {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Theme.Space.sm) {
                    stockScopeChip

                    Divider()
                        .frame(height: 20)

                    Image(systemName: "building.2")
                        .font(.caption)
                        .foregroundStyle(Theme.muted)

                    CompactFilterChip(
                        title: selectedLocation.isEmpty ? i18n.t("inventory.allWarehouses") : selectedLocation,
                        selected: true,
                        accessibilityLabel: warehouseLabel(selectedLocation),
                        minimumHeight: 44
                    )
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Theme.Space.sm) {
                    stockScopeChip

                    Divider()
                        .frame(height: 20)

                    Image(systemName: "building.2")
                        .font(.caption)
                        .foregroundStyle(Theme.muted)

                    CompactFilterChip(
                        title: i18n.t("inventory.allWarehouses"),
                        selected: location.isEmpty,
                        accessibilityLabel: i18n.t("inventory.allWarehouses"),
                        minimumHeight: 44
                    ) {
                        selectWarehouse("")
                    }

                    ForEach(warehouses) { warehouse in
                        CompactFilterChip(
                            title: warehouse.code,
                            selected: location == warehouse.code,
                            accessibilityLabel: "\(warehouse.code) — \(warehouse.name)",
                            minimumHeight: 44
                        ) {
                            selectWarehouse(warehouse.code)
                        }
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var stockScopeChip: some View {
        Button {
            showZeroStock.toggle()
        } label: {
            Label(
                i18n.t(showZeroStock ? "inventory.allStock" : "inventory.inStock"),
                systemImage: showZeroStock ? "shippingbox" : "shippingbox.fill"
            )
            .font(.caption.weight(.semibold))
            .padding(.horizontal, Theme.Space.md)
            .frame(minHeight: 44)
            .background(showZeroStock ? Theme.card : Theme.primary.opacity(0.12))
            .foregroundStyle(showZeroStock ? Theme.text : Theme.primary)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.sm)
                    .stroke(showZeroStock ? Theme.border : Theme.primary.opacity(0.35))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Stock visibility")
        .accessibilityValue(showZeroStock ? "All stock" : "In-stock items only")
    }

    private var compactSearchField: some View {
        BrowsingSearchField(prompt: i18n.t("inventory.search"), query: $q) {
            committedQuery = q.nilIfBlank
        }
    }

    private func attributeFilters(_ kind: String, selection: Binding<String>, fallback: [TireFilterOption]) -> some View {
        Group {
            if let attributes {
                Button { selection.wrappedValue = "" } label: {
                    menuLabel(i18n.t("status.ALL"), selected: selection.wrappedValue.isEmpty)
                }
                ForEach(attributes.filter { $0.kind == kind && $0.active }) { item in
                    Button { selection.wrappedValue = item.value } label: {
                        menuLabel(item.displayLabel(i18n.language), selected: selection.wrappedValue == item.value)
                    }
                }
            } else {
                ForEach(fallback) { option in
                    Button { selection.wrappedValue = option.value } label: {
                        menuLabel(i18n.t(option.labelKey), selected: selection.wrappedValue == option.value)
                    }
                }
            }
        }
    }

    private var filterMenu: some View {
        Menu {
            Section("Category") {
                attributeFilters("CATEGORY", selection: $category, fallback: TireFilterOptions.categories)
            }
            Section("Position") {
                attributeFilters("POSITION", selection: $position, fallback: TireFilterOptions.positions)
            }

            if !brands.isEmpty {
                Section("Brand") {
                    Button {
                        updateFilter($brand, "")
                    } label: {
                        menuLabel("All brands", selected: brand.isEmpty)
                    }

                    ForEach(brands, id: \.self) { option in
                        Button {
                            updateFilter($brand, option)
                        } label: {
                            menuLabel(option, selected: brand == option)
                        }
                    }
                }
            }

            Section("Sort") {
                ForEach(InventoryLabels.sortOptions.filter { $0.id != "priceCost" || allowsCostSort }) { option in
                    Button {
                        updateSort(option.id)
                    } label: {
                        menuLabel(CatalogField(rawValue: option.id)?.title(i18n) ?? option.label, selected: sortBy == option.id)
                    }
                }
            }

            Section("Direction") {
                Button {
                    updateSortOrder("asc")
                } label: {
                    menuLabel("Ascending", selected: sortOrder == "asc")
                }
                .disabled(sortBy.isEmpty)

                Button {
                    updateSortOrder("desc")
                } label: {
                    menuLabel("Descending", selected: sortOrder == "desc")
                }
                .disabled(sortBy.isEmpty)
            }

            Button("Reset filters") {
                resetFilters(includeSearch: false)
            }
            .disabled(!hasActiveFilters && !showZeroStock)
        } label: {
            BrowsingFilterIcon(count: activeFilterCount)
        }
        .accessibilityLabel("Inventory filters")
        .accessibilityValue(activeSummary ?? "")
    }

    private func menuLabel(_ title: String, selected: Bool) -> some View {
        Group {
            if selected {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    private var emptyInventory: some View {
        ContentUnavailableView {
            Label(i18n.t("inventory.empty"), systemImage: "magnifyingglass")
        } actions: {
            if !showZeroStock {
                Button(i18n.t("inventory.allStock")) { showZeroStock = true }
                    .buttonStyle(.borderedProminent)
            }
            if q.nilIfBlank != nil || hasActiveFilters {
                Button("Reset filters") { resetFilters(includeSearch: true) }
                    .buttonStyle(.bordered)
            }
        }
    }

    private func updateFilter(_ selected: Binding<String>, _ value: String) {
        guard selected.wrappedValue != value else { return }
        selected.wrappedValue = value
    }

    private func selectWarehouse(_ code: String) {
        guard location != code else { return }
        location = code
    }

    private func updateSort(_ value: String) {
        guard sortBy != value else { return }
        sortBy = value
        if value.isEmpty {
            sortOrder = "asc"
        }
    }

    private func updateSortOrder(_ value: String) {
        guard sortOrder != value else { return }
        sortOrder = value
    }

    private func resetFilters(includeSearch: Bool) {
        if includeSearch {
            q = ""
        }
        category = ""
        position = ""
        brand = ""
        sortBy = ""
        sortOrder = "asc"
        showZeroStock = management
    }

    private func availableToAdd(_ sku: TireSku) -> Int {
        let inCart = quote.lines.reduce(into: 0) { count, line in
            if line.itemType == "SKU" && line.itemId == sku.id { count += line.qty }
        }
        return max(0, InventoryAvailability.quantity(for: sku, location: selectedLocation.nilIfBlank) - inCart)
    }

    private func canAddToQuote(_ sku: TireSku) -> Bool {
        auth.has("sales.manage") && selectedLocation.nilIfBlank != nil && selectedLocation == quote.location
            && (quote.pricingEnabled == false || quote.customer != nil) && addingSkuID == nil
            && !loadingWarehouses && warehouseError == nil
            && warehouses.contains { $0.code == selectedLocation }
            && availableToAdd(sku) > 0
    }

    @MainActor
    private func addToQuote(_ sku: TireSku, overridePrice: Double? = nil) async {
        guard canAddToQuote(sku) else { return }
        if overridePrice != nil {
            do {
                let enabled = try await quote.loadPricingPolicy()
                guard !enabled || auth.has("sales.price.override"), canAddToQuote(sku) else { return }
            } catch {
                salePriceError = (error as? LocalizedError)?.errorDescription ?? i18n.t("salePrice.resolveError")
                return
            }
        }
        addingSkuID = sku.id
        salePriceError = nil
        defer { addingSkuID = nil }
        do {
            try await quote.addSku(sku, overridePrice: overridePrice)
            if dismissAfterSelection { dismiss() }
        } catch {
            salePriceError = (error as? LocalizedError)?.errorDescription ?? i18n.t("salePrice.resolveError")
        }
    }

    @MainActor
    private func reload() async {
        guard let request = readyRequest, !Task.isCancelled else { return }
        if store.scope != request { selectedSkuIDs.removeAll() }
        await store.reload(scope: request)
        reconcileSelection()
    }

    @MainActor
    private func loadMoreIfNeeded() async {
        guard store.hasMore, !store.loading, store.scope == readyRequest else { return }
        await store.loadMore()
        reconcileSelection()
    }

    private func reconcileSelection() {
        guard !selectedSkuIDs.isEmpty, !store.loading, store.errorMessage == nil,
              hasLoaded, !store.hasMore else { return }
        selectedSkuIDs = PagedSelection.reconciled(selectedSkuIDs, loadedIDs: Set(items.map(\.id)), complete: true)
    }

    @MainActor
    private func loadBrands() async {
        do {
            brands = try await InventoryAPI(client: client).listBrands()
        } catch {
            brands = []
        }
    }

    @MainActor
    private func loadWarehouses() async {
        loadingWarehouses = true
        warehouseError = nil
        defer { loadingWarehouses = false }

        do {
            let active: [Warehouse]
            if !auth.isLocal, !didChooseInitialLocation, let firstLoad = store.firstLoad,
               let combined = try? await firstLoad.prepare(currentRequest) {
                active = combined
            } else {
                guard !Task.isCancelled else { return }
                active = try await WarehousesAPI(client: client).list(activeOnly: true)
            }
            guard !Task.isCancelled else { return }
            warehouses = active.filter { !auth.isLocal || $0.code == auth.localWarehouseCode }
            if selectForQuote {
                if quote.location.nilIfBlank == nil || (auth.isLocal && quote.lines.isEmpty && quote.editingSaleId == nil) {
                    quote.setLocation(defaultSaleLocation())
                }
            } else if !didChooseInitialLocation {
                location = defaultSaleLocation()
                didChooseInitialLocation = true
            }
        } catch {
            guard !Task.isCancelled else { return }
            warehouses = []
            warehouseError = (error as? LocalizedError)?.errorDescription ?? "Could not load warehouses."
        }
        warehouseLookupFinished = true
    }

    private func defaultSaleLocation() -> String {
        auth.user?.homeWarehouse?.nilIfBlank.flatMap { home in
            warehouses.first { $0.code == home }?.code
        }
            ?? warehouses.first(where: \.isDefault)?.code
            ?? warehouses.first?.code
            ?? ""
    }

    private func warehouseLabel(_ code: String) -> String {
        guard let warehouse = warehouses.first(where: { $0.code == code }) else {
            return code.isEmpty ? i18n.t("inventory.allWarehouses") : code
        }
        return "\(warehouse.code) — \(warehouse.name)"
    }
}

private struct InventoryLedgerMetric: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(Theme.muted)

            MetricValue(value: value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(Theme.text)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct InventorySkuRow: View {
    let sku: TireSku
    var location: String? = nil
    var showsUnitCost = true
    var showsAvailableQuantity = false
    var attributes: [TireAttribute] = []

    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var selectedInventory: TireSkuInventory? {
        guard let location else { return nil }
        return sku.inventory.first { $0.location == location }
    }

    private var onHand: Int {
        if location != nil {
            return selectedInventory?.qtyOnHand ?? 0
        }
        return sku.inventory.reduce(0) { $0 + $1.qtyOnHand }
    }

    private var available: Int {
        InventoryAvailability.quantity(for: sku, location: location)
    }

    private var displayedQuantity: Int {
        showsAvailableQuantity ? available : onHand
    }

    private var displayName: String {
        let brand = sku.brand.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = sku.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !brand.isEmpty else { return model }
        guard !model.isEmpty else { return brand }

        let brandPrefix = brand.lowercased() + " "
        if model.lowercased().hasPrefix(brandPrefix) || model.caseInsensitiveCompare(brand) == .orderedSame {
            return model
        }
        return "\(brand) \(model)"
    }

    private func stockColor(_ quantity: Int) -> Color {
        if quantity == 0 {
            return Theme.muted
        }
        if quantity <= sku.reorderPoint {
            return Theme.danger
        }
        return Theme.success
    }

    private var classification: String {
        let category = attributes.first { $0.kind == "CATEGORY" && $0.value == sku.category }?.displayLabel(i18n.language)
            ?? InventoryLabels.label(sku.category, in: TireFilterOptions.categories, using: i18n)
        let position = attributes.first { $0.kind == "POSITION" && $0.value == sku.position }?.displayLabel(i18n.language)
            ?? InventoryLabels.label(sku.position, in: TireFilterOptions.positions, using: i18n)
        return [category, position, sku.segment?.nilIfBlank, sku.loadIndex?.nilIfBlank].compactMap { $0 }.joined(separator: " · ")
    }

    private var quantityLabel: String {
        i18n.t(showsAvailableQuantity ? "inventory.available" : "inventory.onHand")
    }

    private var inventoryDetail: String {
        if showsAvailableQuantity {
            if let location {
                let reserved = selectedInventory?.qtyReserved ?? 0
                return "\(location) · \(i18n.t("inventory.reserved", ["n": reserved]))"
            }
            return sku.inventory.isEmpty
                ? i18n.t("inventory.noStock")
                : "\(sku.inventory.count) \(sku.inventory.count == 1 ? "warehouse" : "warehouses")"
        }

        if let location {
            let cost = InventoryValuation.unit(selectedInventory?.unitCost)
            return showsUnitCost && selectedInventory?.unitCost != nil
                ? "\(location) · \(i18n.t("inventory.unitCost", ["cost": cost]))"
                : location
        }

        let rows = sku.inventory
            .sorted { $0.location < $1.location }
            .map { row in
                showsUnitCost && row.unitCost != nil
                    ? "\(row.location) \(row.qtyOnHand) · \(InventoryValuation.unit(row.unitCost)) cost"
                    : "\(row.location) \(row.qtyOnHand)"
            }
        return rows.isEmpty ? i18n.t("inventory.noStock") : rows.joined(separator: "  |  ")
    }

    private var stockBadge: some View {
        let quantity = displayedQuantity
        let color = stockColor(quantity)
        return HStack(alignment: .firstTextBaseline, spacing: Theme.Space.xs) {
            Text(quantity.formatted())
                .font(.subheadline.weight(.bold).monospacedDigit())
            Text(quantityLabel)
                .font(.caption2.weight(.semibold))
        }
        .foregroundStyle(color)
        .padding(.horizontal, Theme.Space.sm)
        .padding(.vertical, Theme.Space.xs)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: Theme.Radius.sm))
        .layoutPriority(1)
    }

    private func price(_ label: String, amount: String?, unset: String? = nil) -> some View {
        let formatted = amount.map { AppFormat.money($0) }
        return VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(Theme.muted)
            Text(formatted ?? "—")
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(Theme.text)
                .accessibilityLabel(formatted ?? unset ?? "—")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var prices: some View {
        Group {
            price(i18n.t("sku.retail"), amount: sku.priceRetail)
            price(i18n.t("sku.wholesale"), amount: sku.priceWholesale, unset: i18n.t("salePrice.wholesaleUnset"))
            price(i18n.t("sku.fleet"), amount: sku.priceFleet, unset: i18n.t("salePrice.fleetUnset"))
        }
    }

    var body: some View {
        let heading = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Space.xs))
            : AnyLayout(HStackLayout(alignment: .top, spacing: Theme.Space.sm))
        let priceViews = prices
        VStack(alignment: .leading, spacing: 6) {
            heading {
                Text(displayName)
                    .font(.headline)
                    .foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                stockBadge
            }

            if sku.purchasingStatus == "STOPPED" {
                Label(i18n.shop("Purchasing stopped", "已停止采购"), systemImage: "pause.circle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Theme.warning)
            }

            ViewThatFits(in: .horizontal) {
                Text("\(sku.size) · \(sku.sku)")
                VStack(alignment: .leading, spacing: 2) {
                    Text(sku.size)
                    Text(sku.sku)
                }
            }
            .font(.subheadline.monospaced())
            .foregroundStyle(Theme.text)
            .fixedSize(horizontal: false, vertical: true)

            Text(classification)
                .font(.caption.weight(.medium))
                .foregroundStyle(Theme.muted)

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: Theme.Space.md) { priceViews }
                VStack(alignment: .leading, spacing: Theme.Space.sm) { priceViews }
            }

            HStack(spacing: 6) {
                Image(systemName: "building.2")
                    .font(.caption2)
                Text(inventoryDetail)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.caption2)
            .foregroundStyle(Theme.muted)
        }
        .padding(.horizontal, Theme.Space.md)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.md)
                .stroke(Theme.border)
        }
        .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.md))
        .accessibilityElement(children: .combine)
    }
}

struct SkuManagementNativeView: View {
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        InventoryListNativeView(management: true)
            .navigationTitle(textSize.isAccessibilitySize ? i18n.shop("SKUs", "商品管理") : i18n.t("nav.skuManagement"))
    }
}

private struct SalesSortOption: Identifiable {
    let id: String
    let label: String
}

enum SalesDateRange: String, CaseIterable, Identifiable {
    case all, today, yesterday, threeDays = "3days", weekToDate, monthToDate, year, week, month, custom

    var id: String { rawValue }
    var followsCalendarDay: Bool { self != .all && self != .custom }

    @MainActor func label(_ i18n: I18nStore) -> String {
        switch self {
        case .weekToDate: return i18n.shop("This week", "本周")
        case .monthToDate: return i18n.shop("This month", "本月")
        default: return i18n.t("salesList.range.\(rawValue)")
        }
    }

    // Like the web UI, "This week" begins Sunday in the shop's time zone.
    // Keep the native rolling 7-day and 30-day choices separately.
    func params(now: Date = Date(), timeZone: TimeZone = ShopClock.timeZone) -> (from: String?, to: String?) {
        let calendar = ShopClock.calendar(in: timeZone)
        let today = calendar.startOfDay(for: now)
        let days: Int
        switch self {
        case .all, .custom: return (nil, nil)
        case .today: days = 0
        case .yesterday: days = 1
        case .threeDays: days = 2
        case .weekToDate: days = calendar.component(.weekday, from: today) - 1
        case .monthToDate: days = calendar.component(.day, from: today) - 1
        case .year: days = (calendar.ordinality(of: .day, in: .year, for: today) ?? 1) - 1
        case .week: days = 6
        case .month: days = 29
        }
        let start = calendar.date(byAdding: .day, value: -days, to: today) ?? today
        let window = SalesDateWindow(from: start, to: self == .yesterday ? start : today, timeZone: timeZone)
        return (window.from, window.to)
    }
}

/// Keyset cursor for the sales list's infinite scroll: the exclusive
/// `createdAt` bound plus the id tiebreak, matched against the server's
/// (createdAt desc, id desc) ordering.
struct SalesCursor: Equatable {
    let before: String
    let beforeId: String
}

/// The continuation parameters for one sales-list page. The server's keyset
/// ordering is fixed at (createdAt desc, id desc), so a cursor is only valid
/// for the default Newest-first order; a custom sort must page by offset or
/// every continuation would silently reorder. The offset page is always sent
/// so a pre-cursor server can advance by page instead of repeating page 1.
struct SalesContinuationRequest: Equatable {
    let page: Int
    let before: String?
    let beforeId: String?
    let sortBy: String?
    let sortOrder: String?

    init(sortBy: String?, sortOrder: String?, page: Int, cursor: SalesCursor?) {
        self.page = page
        if sortBy == nil, let cursor {
            self.before = cursor.before
            self.beforeId = cursor.beforeId
            self.sortBy = nil
            self.sortOrder = nil
        } else {
            self.before = nil
            self.beforeId = nil
            self.sortBy = sortBy
            self.sortOrder = sortOrder
        }
    }
}

private enum SalesLabels {
    static let statusOptions: [(String, String)] = [
        ("", "All statuses"),
        ("DRAFT", "Draft"),
        ("QUOTE", "Quote"),
        ("CONFIRMED", "Confirmed"),
        ("INVOICED", "Invoiced"),
        ("PAID", "Paid"),
        ("CANCELLED", "Cancelled")
    ]

    static let sortOptions: [SalesSortOption] = [
        SalesSortOption(id: "", label: "Newest first"),
        SalesSortOption(id: "ref", label: "Sale #"),
        SalesSortOption(id: "status", label: "Status"),
        SalesSortOption(id: "subtotal", label: "Subtotal"),
        SalesSortOption(id: "taxAmount", label: "Tax"),
        SalesSortOption(id: "total", label: "Total"),
        SalesSortOption(id: "createdAt", label: "Date")
    ]

    static func status(_ value: SaleStatus) -> String {
        statusOptions.first { $0.0 == value }?.1 ?? value.replacingOccurrences(of: "_", with: " ").capitalized
    }

    static func sort(_ value: String) -> String {
        sortOptions.first { $0.id == value }?.label ?? "Newest first"
    }
}

struct SalesStatusBadge: View {
    let status: SaleStatus

    private var label: String {
        SalesLabels.status(status)
    }

    private var foreground: Color {
        switch status {
        case "PAID": return Color(lightHex: 0x0757b7, darkHex: 0x8fc5ff)
        case "INVOICED": return Color(lightHex: 0x8a4b00, darkHex: 0xffc266)
        default: return Theme.muted
        }
    }

    private var background: Color {
        switch status {
        case "PAID": return Theme.salesPaidBackground
        case "INVOICED": return Theme.salesInvoicedBackground
        default: return Theme.background
        }
    }

    private var border: Color {
        switch status {
        case "PAID": return Color(lightHex: 0x78afea, darkHex: 0x4389d0)
        case "INVOICED": return Color(lightHex: 0xd69a3d, darkHex: 0xc9821e)
        default: return Theme.border
        }
    }

    var body: some View {
        Text(label)
            .font(.caption.weight(.bold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(background)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.sm).stroke(border, lineWidth: status == "INVOICED" ? 2 : 1))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Status: \(label)")
    }
}

struct SalesPaymentMethodBadge: View {
    let methods: [String]

    private var label: String? {
        var seen = Set<String>()
        let names = methods.compactMap { method -> String? in
            guard let name = method.nilIfBlank,
                  seen.insert(name.lowercased()).inserted
            else { return nil }
            return name
        }
        return names.isEmpty ? nil : names.joined(separator: " + ")
    }

    @ViewBuilder
    var body: some View {
        if let label {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.primary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Theme.primary.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.sm).stroke(Theme.primary.opacity(0.35)))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Payment method: \(label)")
        }
    }
}

private enum SalesViewTab: String, CaseIterable, Identifiable {
    case sales
    case bestSellers

    var id: String { rawValue }
}

private struct BestSellerSortOption: Identifiable {
    let id: String
    let labelKey: String
}

struct BestSellerAccess: Hashable {
    let local: Bool
    let warehouseCode: String?
    let canViewCost: Bool
    let exportGranted: Bool

    var canExport: Bool { canViewCost && exportGranted && ready }
    var ready: Bool { !local || warehouseCode?.nilIfBlank != nil }

    func location(_ selection: String?) -> String? {
        local ? warehouseCode?.nilIfBlank : selection
    }

    func allowsSort(_ id: String) -> Bool {
        canViewCost || (id != "grossProfit" && id != "margin")
    }
}

struct BestSellerRequestKey: Hashable {
    let months: Int?
    let from: String?
    let to: String?
    let location: String?
    let sortBy: String
    let sortOrder: String
    var access: BestSellerAccess? = nil
    var session: UUID? = nil
}

/// Only reuse results for a refresh of the same report. The summary,
/// warehouse label and exported date range all come from this response.
struct BestSellerSnapshot {
    let request: BestSellerRequestKey
    let response: BestSellersResponse

    func data(for key: BestSellerRequestKey) -> BestSellersResponse? {
        request == key ? response : nil
    }
}

private struct BestSellersNativeView: View {
    @EnvironmentObject private var i18n: I18nStore
    @EnvironmentObject private var auth: AuthStore

    private static let periods = [1, 3, 6, 12]
    private static let sortOptions = [
        BestSellerSortOption(id: "qty", labelKey: "bestSellers.col.sold"),
        BestSellerSortOption(id: "saleCount", labelKey: "bestSellers.col.sales"),
        BestSellerSortOption(id: "revenue", labelKey: "bestSellers.col.revenue"),
        BestSellerSortOption(id: "grossProfit", labelKey: "bestSellers.col.grossProfit"),
        BestSellerSortOption(id: "margin", labelKey: "bestSellers.col.margin"),
        BestSellerSortOption(id: "onHand", labelKey: "bestSellers.col.onHand"),
        BestSellerSortOption(id: "lastSoldAt", labelKey: "bestSellers.col.lastSold")
    ]
    @State private var months: Int
    @State private var usesCustomRange = false
    @State private var fromDate: Date
    @State private var toDate: Date
    @State private var sortBy = "qty"
    @State private var sortOrder = "desc"
    @State private var warehouses: [Warehouse] = []
    /// Warehouse.code to rank independently; nil = all warehouses combined.
    @State private var selectedWarehouse: String?
    /// Set once the operator picks a scope, so the async warehouse fetch's
    /// default-selection logic can't override an explicit choice.
    @State private var userPickedWarehouse = false
    @State private var warehousesLoaded = false
    @State private var warehousesFailed = false
    /// Set when the warehouse fetch finishes (success or failure). The report
    /// load waits on this unless the route pins a scope, so the first ranking
    /// never briefly shows the all-warehouses view when a default applies.
    @State private var warehousesResolved = false
    @State private var snapshot: BestSellerSnapshot?
    @State private var loading = false
    @State private var errorMessage: String?
    @State private var exporting = false
    @State private var exportError: String?
    @State private var exportFile: InventoryExportFile?

    init(initialMonths: Int, initialWarehouse: String? = nil) {
        let period = Self.periods.contains(initialMonths) ? initialMonths : 3
        let calendar = ShopClock.calendar
        let today = calendar.startOfDay(for: Date())
        _months = State(initialValue: period)
        _fromDate = State(
            initialValue: calendar.date(byAdding: .month, value: -period, to: today) ?? today
        )
        _toDate = State(initialValue: today)
        // A route pin (e.g. the dashboard's "View all", which must agree with
        // the shop-wide card) wins over the default-selection logic. "" pins
        // the combined all-warehouses view; a code pins that warehouse.
        if let initialWarehouse {
            _userPickedWarehouse = State(initialValue: true)
            _selectedWarehouse = State(initialValue: initialWarehouse.isEmpty ? nil : initialWarehouse)
        }
    }

    private var fromDay: String {
        ShopClock.dayString(from: fromDate)
    }

    private var toDay: String {
        ShopClock.dayString(from: toDate)
    }

    private var invalidRange: Bool {
        usesCustomRange && fromDay > toDay
    }

    private var access: BestSellerAccess {
        let legacy = auth.user?.warehouseScope == nil
        return BestSellerAccess(local: auth.isLocal, warehouseCode: auth.localWarehouseCode,
                                canViewCost: legacy || auth.canViewCost,
                                exportGranted: auth.user != nil && auth.user?.isDemo != true && (legacy || auth.has("inventory.export")))
    }

    private var requestKey: BestSellerRequestKey {
        BestSellerRequestKey(
            months: usesCustomRange ? nil : months,
            from: usesCustomRange ? fromDay : nil,
            to: usesCustomRange ? toDay : nil,
            location: access.location(selectedWarehouse),
            sortBy: access.allowsSort(sortBy) ? sortBy : "qty",
            sortOrder: access.allowsSort(sortBy) ? sortOrder : "desc",
            access: access,
            session: auth.sessionRevision
        )
    }

    private var data: BestSellersResponse? { snapshot?.data(for: requestKey) }

    // An explicit warehouse (including "all") is ready immediately. Resolving
    // the default later shouldn't cancel and repeat the same report request.
    private var readyRequest: BestSellerRequestKey? {
        access.ready && !invalidRange && (access.local || warehousesResolved || userPickedWarehouse) ? requestKey : nil
    }

    var body: some View {
        List {
            controls
                .buttonStyle(.borderless)
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Theme.background)

            if !access.ready {
                EmptyStateView(text: i18n.shop("Warehouse unavailable", "仓库不可用"))
            } else if invalidRange {
                EmptyStateView(text: i18n.t("bestSellers.rangeInvalid"))
            } else if let data {
                if data.items.isEmpty {
                    EmptyStateView(text: i18n.t("bestSellers.empty"))
                } else {
                    BestSellersSummaryFooter(summary: data.summary, showCost: access.canViewCost)
                        .listRowInsets(EdgeInsets())
                    ForEach(Array(data.items.enumerated()), id: \.element.id) { index, row in
                        NavigationLink(value: AppRoute.skuDetail(row.id)) {
                            BestSellerNativeRow(rank: index + 1, row: row, showCost: access.canViewCost)
                        }
                    }
                }
            } else if let errorMessage, !loading {
                RetryView(message: errorMessage) { Task { await load() } }
            } else {
                LoadingView(label: i18n.t("common.loading"))
            }
        }
        .listStyle(.plain)
        .background(Theme.background)
        .refreshable {
            guard readyRequest != nil else { return }
            await load()
        }
        .task(id: readyRequest) {
            guard readyRequest != nil, !Task.isCancelled else { return }
            await load()
        }
        .onChange(of: requestKey) {
            exportError = nil
            exportFile = nil
        }
        .onChange(of: access.canViewCost) {
            if !access.allowsSort(sortBy) { sortBy = "qty"; sortOrder = "desc" }
        }
        .task(id: auth.sessionRevision) {
            if !access.local { await loadWarehouses() }
        }
        .sheet(item: $exportFile) { file in
            InventoryExportShareSheet(url: file.url)
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            HStack(spacing: Theme.Space.sm) {
                SectionTabs(i18n.t("bestSellers.periodLabel"), selection: $months, options: Self.periods, style: .filter) { period in
                    i18n.t(period == 12 ? "dashboard.period.1y" : "dashboard.period.\(period)m")
                }
                .disabled(usesCustomRange)

                if access.canExport {
                    Button {
                        Task { await export() }
                    } label: {
                        if exporting {
                            ProgressView()
                        } else {
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(exporting || invalidRange || data == nil)
                    .accessibilityLabel(i18n.t("common.export"))
                }
            }

            if !access.local { warehouseMenu }

            Toggle(i18n.t("bestSellers.customRange"), isOn: $usesCustomRange)
                .font(.subheadline)

            if usesCustomRange {
                VStack(alignment: .leading, spacing: Theme.Space.sm) {
                    AdaptiveDatePicker(
                        i18n.t("bestSellers.from"),
                        selection: $fromDate,
                        in: ...toDate,
                        displayedComponents: .date
                    )
                    AdaptiveDatePicker(
                        i18n.t("bestSellers.to"),
                        selection: $toDate,
                        in: fromDate...Date(),
                        displayedComponents: .date
                    )
                }
                .font(.caption)
            }

            AdaptiveStack {
                if let period = data?.period, !invalidRange {
                    Text(i18n.t("bestSellers.window", [
                        "warehouse": warehouseLabel,
                        "from": period.from.map { AppFormat.calendarDate($0) } ?? i18n.t("bestSellers.allTime"),
                        "to": AppFormat.calendarDate(period.to)
                    ]))
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                sortMenu
            }

            if let exportError {
                Label(exportError, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(Theme.danger)
            } else if let errorMessage, data != nil {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(Theme.danger)
            }
        }
        .padding(.horizontal, Theme.Space.lg)
        .padding(.vertical, Theme.Space.sm)
        .background(Theme.background)
        .overlay(Rectangle().frame(height: 1).foregroundStyle(Theme.border), alignment: .bottom)
    }

    private var warehouseLabel: String {
        // Prefer the server's echo of the resolved scope, matching the web
        // console's "CODE — NAME" label.
        if let warehouse = data?.warehouse {
            return "\(warehouse.code) — \(warehouse.name)"
        }
        if access.local { return access.warehouseCode ?? "—" }
        if let selectedWarehouse,
           let warehouse = warehouses.first(where: { $0.code == selectedWarehouse }) {
            return warehouse.name
        }
        return i18n.t("bestSellers.allWarehouses")
    }

    private var warehouseMenu: some View {
        Menu {
            Section(i18n.t("bestSellers.warehouse")) {
                Button {
                    userPickedWarehouse = true
                    selectedWarehouse = nil
                } label: {
                    if selectedWarehouse == nil {
                        Label(i18n.t("bestSellers.allWarehouses"), systemImage: "checkmark")
                    } else {
                        Text(i18n.t("bestSellers.allWarehouses"))
                    }
                }

                if warehouses.isEmpty {
                    if warehousesFailed {
                        Text(i18n.t("bestSellers.warehousesFailed"))
                            .disabled(true)
                    } else if !warehousesLoaded {
                        Text(i18n.t("common.loading"))
                            .disabled(true)
                    } else {
                        Text(i18n.t("bestSellers.noWarehouses"))
                            .disabled(true)
                    }
                } else {
                    ForEach(warehouses) { warehouse in
                        Button {
                            userPickedWarehouse = true
                            selectedWarehouse = warehouse.code
                        } label: {
                            let title = warehouse.active
                                ? warehouse.name
                                : "\(warehouse.name) (\(i18n.t("warehouses.inactive")))"
                            if selectedWarehouse == warehouse.code {
                                Label(title, systemImage: "checkmark")
                            } else {
                                Text(title)
                            }
                        }
                    }
                }
            }
        } label: {
            Label(warehouseLabel, systemImage: "building.2")
                .font(.caption.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(.bordered)
    }

    private var sortMenu: some View {
        Menu {
            Section(i18n.t("bestSellers.sortBy")) {
                ForEach(Self.sortOptions.filter { access.allowsSort($0.id) }) { option in
                    Button {
                        if requestKey.sortBy == option.id {
                            sortOrder = sortOrder == "asc" ? "desc" : "asc"
                        } else {
                            sortBy = option.id
                            sortOrder = "desc"
                        }
                    } label: {
                        if requestKey.sortBy == option.id {
                            Label(i18n.t(option.labelKey), systemImage: sortOrder == "asc" ? "arrow.up" : "arrow.down")
                        } else {
                            Text(i18n.t(option.labelKey))
                        }
                    }
                }
            }

            Section(i18n.t("bestSellers.direction")) {
                Button {
                    sortOrder = "desc"
                } label: {
                    sortOrder == "desc"
                        ? Label(i18n.t("bestSellers.descending"), systemImage: "checkmark")
                        : Label(i18n.t("bestSellers.descending"), systemImage: "arrow.down")
                }
                Button {
                    sortOrder = "asc"
                } label: {
                    sortOrder == "asc"
                        ? Label(i18n.t("bestSellers.ascending"), systemImage: "checkmark")
                        : Label(i18n.t("bestSellers.ascending"), systemImage: "arrow.up")
                }
            }
        } label: {
            Label(i18n.t("bestSellers.sort"), systemImage: sortOrder == "asc" ? "arrow.up.circle" : "arrow.down.circle")
                .font(.caption.weight(.semibold))
        }
        .buttonStyle(.bordered)
    }

    @MainActor
    private func load() async {
        guard let key = readyRequest else { return }
        loading = true
        errorMessage = nil
        defer {
            if key == requestKey {
                loading = false
            }
        }

        do {
            let response = try await SalesAPI().bestSellers(
                months: key.months,
                from: key.from,
                to: key.to,
                location: key.location,
                sortBy: key.sortBy,
                sortOrder: key.sortOrder,
                pageSize: 1000
            )
            guard key == requestKey, !Task.isCancelled else { return }
            guard !access.local || response.warehouse?.code == key.location else {
                snapshot = nil
                errorMessage = i18n.shop("This ranking does not match your warehouse.", "畅销排名与当前仓库不符。")
                return
            }
            snapshot = BestSellerSnapshot(request: key, response: response)
        } catch {
            guard key == requestKey, !Task.isCancelled, !isCancelledRequest(error) else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription
                ?? i18n.t("bestSellers.loadFailed")
        }
    }

    @MainActor
    private func loadWarehouses() async {
        do {
            // All warehouses, not just active ones: the backend deliberately
            // keeps inactive locations reportable (historical rankings), so
            // they must be selectable. Only the automatic fallback below
            // prefers active locations.
            let list = try await WarehousesAPI().list()
            guard !Task.isCancelled, !access.local else { return }
            warehouses = list
            warehousesLoaded = true
            warehousesFailed = false
            warehousesResolved = true
            // Default to the operator's home warehouse, then the system default,
            // then the first active warehouse, matching the web console. A
            // failed fetch degrades to the combined view rather than blocking
            // the report.
            if selectedWarehouse == nil, !userPickedWarehouse {
                let home = auth.user?.homeWarehouse
                if let home, list.contains(where: { $0.code == home && $0.active }) {
                    selectedWarehouse = home
                } else if let defaultWarehouse = list.first(where: { $0.isDefault && $0.active }) {
                    selectedWarehouse = defaultWarehouse.code
                } else if let firstActive = list.first(where: { $0.active }) {
                    selectedWarehouse = firstActive.code
                } else if let first = list.first {
                    selectedWarehouse = first.code
                }
            } else if userPickedWarehouse, let pinned = selectedWarehouse,
                      !list.contains(where: { $0.code == pinned }) {
                // The pinned warehouse is gone (deactivated or renamed): fall
                // back to the combined view rather than showing a phantom scope.
                selectedWarehouse = nil
            }
        } catch {
            guard !Task.isCancelled, !access.local else { return }
            // Degrade to the combined all-warehouse view.
            warehouses = []
            warehousesFailed = true
            warehousesResolved = true
        }
    }

    @MainActor
    private func export() async {
        guard access.canExport, !exporting, let period = data?.period, let key = readyRequest else { return }
        exporting = true
        exportError = nil
        defer { exporting = false }

        do {
            let fileName = "best-sellers-\(key.location ?? "ALL")-\(period.from ?? "all")_\(period.to).xlsx"
            let url = try await SalesAPI().exportBestSellers(
                months: key.months,
                from: key.from,
                to: key.to,
                location: key.location,
                sortBy: key.sortBy,
                sortOrder: key.sortOrder,
                fileName: fileName
            )
            let file = InventoryExportFile(url: url)
            guard key == readyRequest, access.canExport, !Task.isCancelled else { return }
            exportFile = file
        } catch {
            guard key == requestKey, !Task.isCancelled, !isCancelledRequest(error) else { return }
            exportError = (error as? LocalizedError)?.errorDescription
                ?? i18n.t("inventory.exportFailedBody")
        }
    }
}

private struct BestSellerNativeRow: View {
    @EnvironmentObject private var i18n: I18nStore

    let rank: Int
    let row: BestSellerRow
    let showCost: Bool

    private var profit: Double {
        row.grossProfit.flatMap(Double.init) ?? 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            AdaptiveStack(alignment: .firstTextBaseline, spacing: Theme.Space.xs) {
                Text("#\(rank)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Theme.muted)

                let position = row.position.isEmpty ? "" : InventoryLabels.label(row.position, in: TireFilterOptions.positions, using: i18n)
                Text([row.size, row.model, position, row.brand].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Text(i18n.t("bestSellers.soldCount", ["n": row.qty]))
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Theme.primary)
            }

            AdaptiveStack(alignment: .firstTextBaseline, spacing: Theme.Space.xs) {
                Text(row.sku)
                    .font(.caption.monospaced())
                    .foregroundStyle(Theme.muted)

                Text(i18n.t("bestSellers.salesCount", ["n": row.saleCount]))
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Text(i18n.t("bestSellers.stockCount", ["n": row.onHand]))
                    .font(.caption.weight(row.onHand == 0 ? .bold : .regular))
                    .foregroundStyle(row.onHand == 0 ? Theme.danger : Theme.muted)
            }

            EvenColumnGrid(minimumColumnWidth: 120, maximumColumns: 4, verticalSpacing: Theme.Space.sm) {
                BestSellerMetric(
                    label: i18n.t("bestSellers.col.revenue"),
                    value: AppFormat.money(row.revenue)
                )
                if showCost {
                    BestSellerMetric(
                        label: i18n.t("bestSellers.col.grossProfit"),
                        value: row.grossProfit.map { AppFormat.money($0) } ?? "—",
                        color: profit < 0 ? Theme.danger : Theme.success
                    )
                    BestSellerMetric(
                        label: i18n.t("bestSellers.col.margin"),
                        value: row.margin.map { "\($0.formatted())%" } ?? "—"
                    )
                }
                BestSellerMetric(
                    label: i18n.t("bestSellers.col.lastSold"),
                    value: AppFormat.shortDate(row.lastSoldAt)
                )
            }
        }
        .padding(.vertical, Theme.Space.xs)
    }
}

private struct BestSellerMetric: View {
    let label: String
    let value: String
    var color: Color = Theme.text

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(Theme.muted)
            Text(value)
                .font(.caption.monospacedDigit())
                .foregroundStyle(color)
        }
    }
}

private struct BestSellersSummaryFooter: View {
    @EnvironmentObject private var i18n: I18nStore
    let summary: BestSellersSummary
    let showCost: Bool

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Space.sm) {
                summaryItem(i18n.t("bestSellers.total"), "\(summary.qty)")
                summaryItem(i18n.t("bestSellers.col.sales"), "\(summary.saleCount)")
                summaryItem(i18n.t("bestSellers.col.revenue"), AppFormat.money(summary.revenue))
                if showCost {
                    summaryItem(
                        i18n.t("bestSellers.col.grossProfit"),
                        summary.grossProfit.map { AppFormat.money($0) } ?? "—",
                        color: (summary.grossProfit.flatMap(Double.init) ?? 0) < 0 ? Theme.danger : Theme.success
                    )
                }
                summaryItem(i18n.t("bestSellers.skuCount"), "\(summary.skuCount)")
            }
            .padding(.horizontal, Theme.Space.lg)
            .padding(.vertical, Theme.Space.sm)
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(.bar)
        .overlay(Rectangle().frame(height: 1).foregroundStyle(Theme.border), alignment: .top)
    }

    private func summaryItem(_ label: String, _ value: String, color: Color = Theme.text) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(Theme.muted)
            Text(value)
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(color)
        }
        .frame(minWidth: 90, alignment: .leading)
    }
}

struct SalesListNativeView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @EnvironmentObject private var navigation: AppNavigationModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.scrollListControls) private var scrollControls

    @EnvironmentObject private var presentation: ScenePresentationContext
    @State private var selecting = false
    @State private var selection = SalesSelection()
    @State private var previewCustomer: CustomerSummary?
    @State private var printSale: SaleListItem?
    @State private var expandedRows = false
    private let pageSize = 50

    @State private var selectedView: SalesViewTab
    private let initialBestSellerMonths: Int
    /// Warehouse pin from the route: nil = default selection, "" = combined
    /// all-warehouses view, otherwise a specific code.
    private let initialBestSellerWarehouse: String?

    @State private var q = ""
    @State private var status = ""
    @State private var fulfillment: SaleFulfillment?
    @State private var warehouseFilter: SalesWarehouseFilter = .all
    @State private var warehouses: [Warehouse] = []
    @State private var loadingWarehouses = false
    @State private var warehouseLoadFailed = false
    @State private var paymentMethods: [PaymentMethod] = []
    @State private var paymentMethodIds = Set<String>()
    @State private var paymentMethodsLoading = false
    @State private var paymentMethodsError: String?
    @State private var showingCustomDates = false
    @State private var customFrom = ShopClock.monthStart()
    @State private var customTo = Date()
    @State private var exporting = false
    @State private var exportError: String?
    @State private var exportFile: InventoryExportFile?
    @State private var range: SalesDateRange = .all
    @State private var sortBy = ""
    @State private var sortOrder = "asc"
    @State private var items: [SaleListItem] = []
    @State private var summary: SalesSummary?
    @State private var hasMore = false
    @State private var nextCursor: SalesCursor?
    /// Next offset page. Sent alongside the cursor so a pre-cursor server can
    /// advance by offset, and used alone while a custom sort is active (the
    /// cursor ordering is fixed at createdAt desc, so a keyset continuation
    /// would silently drop the sort).
    @State private var nextPage = 1
    /// Concrete window bounds, fixed when the range is picked so a midnight
    /// rollover mid-scroll can't shift the window between pages.
    @State private var dateParams: (from: String?, to: String?) = (nil, nil)
    /// The local day the fixed bounds were computed for; a later load on a new
    /// day re-derives them so "Today" advances at midnight like the mobile app.
    @State private var dateParamsDay: Date?
    @State private var loading = false
    @State private var loadingMore = false
    @State private var errorMessage: String?
    @State private var loadMoreError: String?
    /// True once the first load attempt has finished, so the initial state
    /// shows the spinner instead of flashing the empty state.
    @State private var hasLoaded = false
    @State private var searchTask: Task<Void, Never>?
    @State private var loadRequestID = UUID()
    @State private var appendRequestID = UUID()
    @State private var scrollSaleID: String?
    @State private var saleDetailRevision = 0

    init(showBestSellers: Bool = false, initialBestSellerMonths: Int = 3, initialBestSellerWarehouse: String? = nil,
         initialStatus: DashboardSaleStatus? = nil) {
        _status = State(initialValue: initialStatus?.rawValue ?? "")
        _selectedView = State(initialValue: showBestSellers ? .bestSellers : .sales)
        self.initialBestSellerMonths = initialBestSellerMonths
        self.initialBestSellerWarehouse = initialBestSellerWarehouse
    }

    private var location: String? {
        warehouseFilter.location(localCode: auth.localWarehouseCode)
    }

    private var hasActiveFilters: Bool {
        activeFilterCount > 0
    }

    private var activeFilterCount: Int {
        [
            warehouseFilter == .all ? nil : location,
            status.isEmpty ? nil : status,
            fulfillment?.rawValue,
            paymentMethodIds.isEmpty ? nil : "paymentMethods",
            range == .all ? nil : range.rawValue,
            sortBy.isEmpty ? nil : sortBy
        ].compactMap { $0 }.count
    }

    private var activeSummary: String? {
        var parts: [String] = []
        switch warehouseFilter {
        case .all: break
        case .warehouse(let code):
            let name = warehouses.first { $0.code == code }?.name
            parts.append(name.map { "\(code) · \($0)" } ?? code)
        case .mixed: parts.append(i18n.t("salesList.mixedWarehouses"))
        }
        if !status.isEmpty { parts.append(SalesLabels.status(status)) }
        if let fulfillment { parts.append(i18n.t("sales.fulfillment.\(fulfillment.rawValue)")) }
        let selectedMethods = paymentMethods.filter { paymentMethodIds.contains($0.id) }.map(\.name)
        if !selectedMethods.isEmpty { parts.append(selectedMethods.joined(separator: " + ")) }
        if range == .custom {
            parts.append("\(dateParams.from ?? "") – \(dateParams.to ?? "")")
        } else if range != .all {
            parts.append(range.label(i18n))
        }
        if !sortBy.isEmpty { parts.append("\(SalesLabels.sort(sortBy)) \(sortOrder.uppercased())") }
        return parts.isEmpty ? nil : parts.joined(separator: " - ")
    }

    private var exportRequest: SalesExportRequest {
        SalesExportRequest(
            q: q.nilIfBlank, status: status.nilIfBlank, fulfillment: fulfillment, location: location,
            paymentMethodIds: paymentMethodIds.sorted(), from: dateParams.from, to: dateParams.to,
            sortBy: sortBy.nilIfBlank, sortOrder: sortBy.isEmpty ? nil : sortOrder,
            ids: selecting ? selection.ids : nil
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            SectionTabs(i18n.t("salesList.viewLabel"), selection: $selectedView, options: SalesViewTab.allCases) {
                i18n.t($0 == .sales ? "salesList.tab.sales" : "salesList.tab.bestSellers")
            }
            .padding(.horizontal, Theme.Space.lg)
            .padding(.bottom, Theme.Space.sm)
            .background(Theme.background)

            if selectedView == .bestSellers {
                BestSellersNativeView(initialMonths: initialBestSellerMonths, initialWarehouse: initialBestSellerWarehouse)
            } else {
                BrowsingWorkspaceColumns(
                    selectionID: navigation.selectedSaleID,
                    clearSelection: navigation.clearSale(ifSelected:)
                ) { usesSplit in
                    salesListPane(usesSplitView: usesSplit)
                } detail: {
                    selectedSaleDetail
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.background)
        .task { await loadPaymentMethods() }
        .task(id: selectedView) {
            if selectedView == .sales && warehouses.isEmpty { await loadWarehouses() }
        }
        .task(id: selectedView) {
            guard selectedView == .sales else { return }
            if items.isEmpty {
                await load()
            } else if range.followsCalendarDay,
                      dateParamsDay != ShopClock.calendar.startOfDay(for: Date()) {
                // The day rolled over while the tab was hidden or the view
                // was dismissed; a mounted list must advance its rolling
                // range instead of keeping yesterday's window.
                await load()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            // Returning to the foreground after midnight must advance a
            // rolling range even when rows are already on screen (the
            // selected-view task does not re-fire for a mounted view).
            if phase == .active, range.followsCalendarDay,
               dateParamsDay != ShopClock.calendar.startOfDay(for: Date()) {
                Task { await load() }
            }
        }
        .task {
            // A mounted screen's rolling range advances at the local midnight
            // without user interaction, matching the mobile app's day-key
            // timer. load() re-derives the bounds only when the day changed,
            // so in-flight continuation bounds stay stable.
            let calendar = ShopClock.calendar
            while !Task.isCancelled {
                let now = Date()
                guard let nextMidnight = calendar.date(
                    byAdding: .day, value: 1, to: calendar.startOfDay(for: now)
                ) else { return }
                let delay = max(nextMidnight.timeIntervalSince(now) + 1, 1)
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                if Task.isCancelled { return }
                if selectedView == .sales, range.followsCalendarDay,
                   dateParamsDay != calendar.startOfDay(for: Date()) {
                    await load()
                }
            }
        }
        .onDisappear {
            searchTask?.cancel()
        }
        .sheet(item: $previewCustomer) { customer in SalesCustomerPreview(customer: customer) }
        .task(id: printSale?.id) {
            if let printSale { await printInvoice(printSale) }
        }
        .onChange(of: AppSessionIdentity(auth)) {
            stopSelecting()
            previewCustomer = nil
            printSale = nil
            exportFile = nil
        }
        .sheet(isPresented: $showingCustomDates) { customDatesSheet }
        .sheet(item: $exportFile) { file in
            InventoryExportShareSheet(url: file.url)
        }
        .onReceive(NotificationCenter.default.publisher(for: .browsingRecordDidChange)) { note in
            guard let change = note.object as? BrowsingRecordChange, change.kind == .sale else { return }
            if selection.contains(change.id) { stopSelecting() }
            if change.deleted {
                navigation.clearSale(ifSelected: change.id)
            } else if navigation.selectedSaleID == change.id {
                saleDetailRevision &+= 1
            }
            Task { await load() }
        }
    }

    private func salesListPane(usesSplitView: Bool) -> some View {
        AdaptiveFilterList(onRefresh: { await load() }) {
            VStack(spacing: 0) {
                salesHeader
                // Keep totals within reach even on long, paginated lists.
                if scrollControls, let summary, !items.isEmpty {
                    summaryFooter(summary)
                }
            }
        } rows: {
            if items.isEmpty {
                if loading || !hasLoaded {
                    LoadingView(label: "Loading...")
                } else if let errorMessage {
                    RetryView(message: errorMessage) { Task { await load() } }
                } else {
                    EmptyStateView(text: emptyMessage)
                }
            } else {
                salesRows(usesSplitView: usesSplitView)
            }
        } footer: {
            if !scrollControls, let summary, !items.isEmpty {
                summaryFooter(summary)
                    .debugLayoutProbe("SalesFooter")
            }
        }
        .scrollPosition(id: $scrollSaleID)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .debugLayoutProbe("SalesContent")
    }

    @ViewBuilder
    private var selectedSaleDetail: some View {
        if let id = navigation.selectedSaleID {
            SaleDetailNativeView(id: id, warehouseCodes: items.first { $0.id == id }?.warehouseCodes ?? [])
                .id("\(id)-\(saleDetailRevision)")
        } else {
            BrowsingSelectionPrompt(
                title: i18n.t("browse.sale"),
                message: i18n.t("browse.saleHint"),
                systemImage: "creditcard"
            )
        }
    }

    @ViewBuilder
    private func salesRows(usesSplitView: Bool) -> some View {
        if let errorMessage {
            AdaptiveStack {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(Theme.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Retry") { Task { await load() } }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.primary)
                    .buttonStyle(.borderless)
            }
        }
        ForEach(items) { sale in
            if selecting {
                Button { selection.toggle(sale) } label: {
                    HStack {
                        Image(systemName: selection.contains(sale.id) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(Theme.primary).accessibilityHidden(true)
                        saleRow(sale)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection.contains(sale.id) ? .isSelected : [])
            } else {
                Group {
                    if usesSplitView {
                        Button { navigation.rememberSale(sale.id) } label: {
                            saleRow(sale).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(navigation.selectedSaleID == sale.id ? Theme.primary.opacity(0.12) : Theme.background)
                        .accessibilityAddTraits(navigation.selectedSaleID == sale.id ? .isSelected : [])
                    } else {
                        NavigationLink(value: AppRoute.saleDetail(sale.id, warehouseCodes: sale.warehouseCodes)) {
                            saleRow(sale)
                        }
                    }
                }
                .contextMenu { saleActions(sale) }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) { saleActions(sale) }
            }
        }

        if hasMore {
            VStack(spacing: Theme.Space.xs) {
                if let loadMoreError {
                    Text(loadMoreError)
                        .font(.caption)
                        .foregroundStyle(Theme.danger)
                        .multilineTextAlignment(.center)
                }
                HStack {
                    Spacer()
                    if loadingMore {
                        ProgressView()
                    } else if loadMoreError != nil {
                        Button("Retry") { Task { await loadMore() } }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.primary)
                    } else {
                        ProgressView()
                    }
                    Spacer()
                }
            }
            .padding(.vertical, Theme.Space.lg)
            .onAppear {
                // Auto-load only when healthy: an error state must
                // wait for the explicit Retry, not loop on re-appear.
                if !loadingMore, !loading, loadMoreError == nil {
                    Task { await loadMore() }
                }
            }
        }
    }

    @ViewBuilder private func saleActions(_ sale: SaleListItem) -> some View {
        if auth.has("customers.view") {
            Button { previewCustomer = sale.customer } label: {
                Label(i18n.t("saleDetail.customer"), systemImage: "person.crop.circle")
            }.tint(Theme.primary)
        }
        if sale.invoice != nil {
            Button { printSale = sale } label: {
                Label(i18n.t("salesList.print"), systemImage: "printer")
            }.disabled(printSale != nil)
        }
    }

    private func printInvoice(_ sale: SaleListItem) async {
        guard let invoice = sale.invoice, auth.has("sales.view") else { return }
        let session = AppSessionIdentity(auth)
        defer { if printSale?.id == sale.id { printSale = nil } }
        exportError = nil
        do {
            let url = try await InvoicesAPI().downloadPDF(invoice: invoice, saleRef: sale.ref)
            guard session.isCurrent(auth), auth.has("sales.view"), !Task.isCancelled else { return }
            DocumentPrinter.print(url: url, jobName: invoiceLabel(sale), from: presentation.topViewController)
        } catch {
            if session.isCurrent(auth), !Task.isCancelled { exportError = error.localizedDescription }
        }
    }

    private func saleRow(_ sale: SaleListItem) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            AdaptiveStack(alignment: .firstTextBaseline, spacing: Theme.Space.xs) {
                Text(invoiceLabel(sale) + (sale.channel == "ONLINE" ? " · " + i18n.t("salesList.online") : ""))
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(AppFormat.dateTime(sale.createdAt))
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
            }

            AdaptiveStack(alignment: .firstTextBaseline, spacing: Theme.Space.xs) {
                Text(sale.customer.company?.nilIfBlank ?? sale.customer.name)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(AppFormat.money(sale.chargedTotal ?? sale.total))
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(Theme.text)
                    .layoutPriority(1)
            }

            if let fee = sale.surchargeTotal, (Double(fee) ?? 0) > 0 {
                Text(i18n.t("salesList.inclFee", ["fee": fee]))
                    .font(.caption).foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            if expandedRows {
                if let sample = sale.sampleDescription?.nilIfBlank {
                    Text(sample + (sale.extraLineCount > 0 ? " " + i18n.t("salesList.moreLines", ["n": sale.extraLineCount]) : ""))
                        .font(.subheadline).foregroundStyle(Theme.muted)
                }
                AdaptiveStack {
                    Text(i18n.t("salesList.col.tax") + " " + AppFormat.money(sale.taxAmount))
                    if auth.canViewCost, let profit = sale.grossProfit {
                        Text(i18n.t("salesList.col.grossProfit") + " " + AppFormat.money(profit))
                    }
                }.font(.caption.monospacedDigit())
            }

            SalesRowBadges(codes: sale.warehouseCodes, status: sale.status, methods: sale.paymentMethods)
            AdaptiveStack {
                SaleFulfillmentBadge(fulfillment: sale.fulfillment)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Label(tireSummaryLabel(sale), systemImage: "tire")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Theme.muted)
            }
        }
        .padding(.vertical, Theme.Space.xs)
    }

    private func invoiceLabel(_ sale: SaleListItem) -> String {
        if let invoiceRef = sale.invoice?.ref?.nilIfBlank {
            return "Invoice \(invoiceRef)"
        }
        if let saleRef = sale.ref?.nilIfBlank {
            return "Sale \(saleRef)"
        }
        return "Sale"
    }

    private func tireSummaryLabel(_ sale: SaleListItem) -> String {
        let skuCount = Set(sale.lines.compactMap { line -> String? in
            guard line.itemType.uppercased() == "SKU" else { return nil }
            return line.itemId.nilIfBlank
                ?? line.sku?.id?.nilIfBlank
                ?? line.skuCode?.nilIfBlank
                ?? line.id
        }).count
        let tireLabel = "\(sale.tireQty) tire\(sale.tireQty == 1 ? "" : "s")"
        let skuLabel = "\(skuCount) SKU\(skuCount == 1 ? "" : "s")"
        return "\(tireLabel) · \(skuLabel)"
    }

    private var salesHeader: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            HStack(spacing: Theme.Space.sm) {
                searchBar
                filterMenu
                if auth.canExportRecords {
                    Button {
                        if selecting { stopSelecting() } else { selecting = true }
                    } label: {
                        Image(systemName: selecting ? "xmark.circle.fill" : "checklist")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel(selecting ? i18n.t("common.cancel") : i18n.shop("Select sales", "选择销售单"))
                }
            }
            if selecting {
                AdaptiveStack {
                    Text(i18n.t("selection.nSelected", ["n": selection.count]))
                        .fontWeight(.semibold)
                    Button(i18n.t("workbook.selectLoaded")) { selection.select(items) }
                    Button(i18n.t("selection.clear")) { selection = SalesSelection() }
                        .disabled(selection.count == 0)
                }
                .font(.subheadline)
                if selection.count > 0 && !exportRequest.canExport(lines: true) {
                    InlineErrorText(message: i18n.t("workbook.smallerSelection"))
                }
            }

            SalesWarehouseBar(selection: warehouseFilter, localCode: auth.localWarehouseCode,
                              warehouses: warehouses, loading: loadingWarehouses, select: updateWarehouse)
            if warehouseLoadFailed {
                AdaptiveStack {
                    Text(i18n.t("bestSellers.warehousesFailed")).foregroundStyle(Theme.danger)
                    Button(i18n.t("common.retry")) { Task { await loadWarehouses() } }
                }
                .font(.caption)
            }

            HStack(spacing: Theme.Space.sm) {
                fulfillmentChips
                if printSale != nil { ProgressView() }
                if auth.canExportRecords {
                    Menu {
                        if selecting { Text(i18n.t("salesList.totalSelected", ["n": selection.count])) }
                        Button(i18n.t("sales.exportSummary")) { Task { await exportSales() } }
                        Button(i18n.t("sales.exportLines")) { Task { await exportSales(lines: true) } }
                    } label: {
                        if exporting {
                            ProgressView()
                        } else {
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(exporting || loading || !hasLoaded || auth.user?.isDemo == true ||
                              (selecting && !exportRequest.canExport(lines: true)))
                    .accessibilityLabel(i18n.t("common.export"))
                }
            }

            if let exportError {
                Text(exportError).font(.caption).foregroundStyle(Theme.danger)
            }

            if let activeSummary {
                BrowsingActiveFilters(summary: activeSummary) {
                    resetFilters(includeSearch: false)
                }
            }
        }
        .padding(.horizontal, Theme.Space.lg)
        .padding(.vertical, Theme.Space.sm)
        .background(Theme.background)
        .overlay(Rectangle().frame(height: 1).foregroundStyle(Theme.border), alignment: .bottom)
    }

    private func stopSelecting() {
        selecting = false
        selection = SalesSelection()
    }

    private var fulfillmentChips: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Theme.Space.xs) {
                    ForEach([nil, SaleFulfillment.pickup, .delivery, .freight], id: \.self) { method in
                        let active = fulfillment == method
                        let id = method?.rawValue ?? "ALL"
                        let title = i18n.t("sales.fulfillment.\(id)")
                        let chipTitle = method == .freight ? i18n.shop("Freight", "货运") : title
                        Button {
                            updateFulfillment(method)
                        } label: {
                            Text(textSize.isAccessibilitySize && method == nil ? i18n.t("common.all") : chipTitle)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 6)
                                .background(active ? (method?.badgeForeground ?? Theme.primary) : (method?.badgeBackground ?? Theme.card))
                                .foregroundStyle(active ? (method == nil ? Theme.primaryText : Theme.card) : (method?.badgeForeground ?? Theme.text))
                                .clipShape(Capsule())
                                .overlay(Capsule().stroke(active ? (method?.badgeForeground ?? Theme.primary) : (method?.badgeBorder ?? Theme.border)))
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(id)
                        .accessibilityLabel(title)
                        .accessibilityAddTraits(active ? .isSelected : [])
                    }
                }
                .padding(.vertical, 2)
            }
            .onChange(of: fulfillment, initial: true) { _, value in
                proxy.scrollTo(value?.rawValue ?? "ALL", anchor: .center)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var customDatesSheet: some View {
        let window = SalesDateWindow(from: customFrom, to: customTo)
        let invalid = !window.isValid
        return NavigationStack {
            Form {
                AdaptiveDatePicker(i18n.t("salesList.from"), selection: $customFrom, displayedComponents: .date)
                AdaptiveDatePicker(i18n.t("salesList.to"), selection: $customTo, displayedComponents: .date)
                if invalid {
                    Text(i18n.t("salesList.rangeInvalid"))
                        .font(.subheadline)
                        .foregroundStyle(Theme.danger)
                }
            }
            .environment(\.calendar, ShopClock.calendar)
            .environment(\.timeZone, ShopClock.timeZone)
            .navigationTitle(i18n.t("salesList.range.custom"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(i18n.t("common.cancel")) { showingCustomDates = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(i18n.t("common.done")) {
                        guard !invalid else { return }
                        range = .custom
                        // Date-only values are inclusive shop-local days on the
                        // server, including a range whose start and end match.
                        dateParams = (window.from, window.to)
                        showingCustomDates = false
                        reloadForChangedFilters()
                    }
                    .disabled(invalid)
                }
            }
        }
    }

    private var searchBar: some View {
        BrowsingSearchField(prompt: i18n.t("salesList.search"), query: $q) {
            searchTask?.cancel()
            Task { await load() }
        }
        .onChange(of: q) { _, _ in scheduleSearch() }
    }

    private var filterMenu: some View {
        Menu {
            Toggle(auth.canViewCost
                   ? i18n.shop("Show tire, tax and profit details", "显示轮胎、税额和毛利")
                   : i18n.shop("Show tire and tax details", "显示轮胎和税额"), isOn: $expandedRows)
            Menu(i18n.t("saleForm.warehouse")) {
                Text(i18n.t("salesList.warehouseHint"))
                Button { updateWarehouse(.all) } label: {
                    menuLabel(auth.localWarehouseCode ?? i18n.t("inventory.allWarehouses"), selected: warehouseFilter == .all)
                }
                if !auth.isLocal {
                    ForEach(warehouses) { site in
                        Button { updateWarehouse(.warehouse(site.code)) } label: {
                            let inactive = site.active ? "" : " (\(i18n.t("warehouses.inactive")))"
                            menuLabel("\(site.code) · \(site.name)\(inactive)", selected: warehouseFilter == .warehouse(site.code))
                        }
                    }
                }
                Button { updateWarehouse(.mixed) } label: {
                    menuLabel(i18n.t("salesList.mixedWarehouses"), selected: warehouseFilter == .mixed)
                }
            }
            Menu(i18n.t("salesList.paymentMethods")) {
                ForEach(paymentMethods) { method in
                    Button {
                        togglePaymentMethod(method.id)
                    } label: {
                        menuLabel(method.name, selected: paymentMethodIds.contains(method.id))
                    }
                }
                if paymentMethodsLoading {
                    Text(i18n.t("common.loading"))
                } else if let paymentMethodsError {
                    Text(paymentMethodsError)
                    Button(i18n.t("common.retry")) { Task { await loadPaymentMethods() } }
                } else if paymentMethods.isEmpty {
                    Text(i18n.t("salesList.noPaymentMethods"))
                }
                if !paymentMethodIds.isEmpty {
                    Button(i18n.t("common.clear")) {
                        paymentMethodIds.removeAll()
                        reloadForChangedFilters()
                    }
                }
            }

            Section("Status") {
                ForEach(SalesLabels.statusOptions, id: \.0) { option in
                    Button {
                        updateStatus(option.0)
                    } label: {
                        menuLabel(option.1, selected: status == option.0)
                    }
                }
            }

            Section("Date range") {
                ForEach(SalesDateRange.allCases) { option in
                    Button {
                        updateRange(option)
                    } label: {
                        menuLabel(option.label(i18n), selected: range == option)
                    }
                }
            }

            Section("Sort") {
                ForEach(SalesLabels.sortOptions) { option in
                    Button {
                        updateSort(option.id)
                    } label: {
                        menuLabel(option.label, selected: sortBy == option.id)
                    }
                }
            }

            Section("Direction") {
                Button {
                    updateSortOrder("asc")
                } label: {
                    menuLabel("Ascending", selected: sortOrder == "asc")
                }
                .disabled(sortBy.isEmpty)

                Button {
                    updateSortOrder("desc")
                } label: {
                    menuLabel("Descending", selected: sortOrder == "desc")
                }
                .disabled(sortBy.isEmpty)
            }

            Button("Reset filters") {
                resetFilters(includeSearch: false)
            }
            .disabled(!hasActiveFilters)
        } label: {
            BrowsingFilterIcon(count: activeFilterCount)
        }
        .accessibilityLabel("Sales filters")
        .accessibilityValue(activeSummary ?? "")
    }

    private func menuLabel(_ title: String, selected: Bool) -> some View {
        Group {
            if selected {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    private func summaryFooter(_ allSales: SalesSummary) -> some View {
        let summary = selection.summary ?? allSales
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Space.sm) {
                summaryPill(title: selection.count > 0 ? i18n.shop("Selected", "已选") : i18n.t("salesList.title"), value: "\(summary.count)")
                summaryPill(title: i18n.t("salesList.col.tiresSold"), value: "\(summary.tireQty)")
                summaryPill(title: i18n.t("salesList.col.tax"), value: AppFormat.money(summary.taxAmount))
                if auth.canViewCost, let profit = summary.grossProfit {
                    summaryPill(
                        title: i18n.t("salesList.col.grossProfit"),
                        value: AppFormat.money(profit),
                        valueColor: (Double(profit) ?? 0) < 0 ? Theme.danger : Theme.success
                    )
                }
                summaryPill(title: i18n.t("salesList.col.total"), value: AppFormat.money(summary.chargedTotal ?? summary.total))
                if let fee = summary.surchargeTotal, (Double(fee) ?? 0) > 0 {
                    summaryPill(title: i18n.shop("Included card fees", "含刷卡费"), value: AppFormat.money(fee))
                }
            }
            .padding(.horizontal, Theme.Space.lg)
            .padding(.vertical, Theme.Space.sm)
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.card)
        .overlay(Rectangle().frame(height: 1).foregroundStyle(Theme.border), alignment: .top)
    }

    private func summaryPill(title: String, value: String, valueColor: Color = Theme.text) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(Theme.muted)

            Text(value)
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundStyle(valueColor)
        }
        .frame(minWidth: 86, alignment: .leading)
        .padding(.horizontal, Theme.Space.md)
        .padding(.vertical, Theme.Space.xs)
        .background(Theme.background)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
    }

    private var emptyMessage: String {
        if q.nilIfBlank != nil || hasActiveFilters {
            return "No sales match the current filters."
        }
        return "No sales found."
    }

    private func updateStatus(_ value: String) {
        guard status != value else { return }
        status = value
        reloadForChangedFilters()
    }

    private func updateWarehouse(_ value: SalesWarehouseFilter) {
        guard value != warehouseFilter else { return }
        setWarehouse(value)
        reloadForChangedFilters()
    }

    private func setWarehouse(_ value: SalesWarehouseFilter) {
        warehouseFilter = value
        scrollSaleID = nil
        if let id = navigation.selectedSaleID { navigation.clearSale(ifSelected: id) }
    }

    private func updateFulfillment(_ value: SaleFulfillment?) {
        guard fulfillment != value else { return }
        fulfillment = value
        reloadForChangedFilters()
    }

    private func togglePaymentMethod(_ id: String) {
        if !paymentMethodIds.insert(id).inserted {
            paymentMethodIds.remove(id)
        }
        reloadForChangedFilters()
    }

    private func updateRange(_ value: SalesDateRange) {
        if value == .custom {
            showingCustomDates = true
            return
        }
        guard range != value else { return }
        range = value
        dateParams = value.params()
        reloadForChangedFilters()
    }

    private func updateSort(_ value: String) {
        guard sortBy != value else { return }
        sortBy = value
        if value.isEmpty {
            sortOrder = "asc"
        }
        reloadForChangedFilters(keepSelection: true)
    }

    private func updateSortOrder(_ value: String) {
        guard sortOrder != value else { return }
        sortOrder = value
        reloadForChangedFilters(keepSelection: true)
    }

    private func resetFilters(includeSearch: Bool) {
        if includeSearch {
            q = ""
        }
        status = ""
        if warehouseFilter != .all { setWarehouse(.all) }
        fulfillment = nil
        paymentMethodIds.removeAll()
        range = .all
        dateParams = (nil, nil)
        sortBy = ""
        sortOrder = "asc"
        reloadForChangedFilters()
    }

    /// A different filter starts a new result set. Clear the old totals and
    /// cursor immediately so a failed request cannot show unrelated sales or
    /// append a page from the previously selected fulfillment/payment methods.
    private func invalidateFilteredResults(keepSelection: Bool = false) {
        if !keepSelection { stopSelecting() }
        loadRequestID = UUID()
        appendRequestID = UUID()
        loadingMore = false
        items = []
        summary = nil
        nextCursor = nil
        nextPage = 1
        hasMore = false
        errorMessage = nil
        loadMoreError = nil
        exportError = nil
        hasLoaded = false
    }

    private func reloadForChangedFilters(keepSelection: Bool = false) {
        searchTask?.cancel()
        invalidateFilteredResults(keepSelection: keepSelection)
        Task { await load() }
    }

    private func scheduleSearch() {
        searchTask?.cancel()
        invalidateFilteredResults()
        searchTask = Task {
            if !q.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
            guard !Task.isCancelled else { return }
            await load()
        }
    }

    @MainActor
    private func loadWarehouses() async {
        guard !auth.isLocal, !loadingWarehouses else { return }
        let identity = AppSessionIdentity(auth)
        loadingWarehouses = true
        warehouseLoadFailed = false
        defer { loadingWarehouses = false }
        do {
            // Keep inactive sites available for historical invoices.
            let sites = try await WarehousesAPI().list()
            guard identity.isCurrent(auth), !Task.isCancelled else { return }
            warehouses = sites
        } catch {
            guard identity.isCurrent(auth), !Task.isCancelled else { return }
            warehouseLoadFailed = true
        }
    }

    @MainActor
    private func loadPaymentMethods() async {
        guard !paymentMethodsLoading else { return }
        paymentMethodsLoading = true
        paymentMethodsError = nil
        defer { paymentMethodsLoading = false }
        do {
            // Inactive methods remain useful when filtering historical sales.
            paymentMethods = try await CashAccountsAPI().methods()
        } catch {
            if !Task.isCancelled {
                paymentMethodsError = (error as? LocalizedError)?.errorDescription ?? "Could not load payment methods."
            }
        }
    }

    @MainActor
    private func exportSales(lines: Bool = false) async {
        guard !exporting, auth.has("sales.view"), auth.canExportRecords else { return }
        let identity = AppSessionIdentity(auth)
        let requested = exportRequest
        guard requested.canExport(lines: lines) else {
            exportError = i18n.t("workbook.smallerSelection")
            return
        }
        exporting = true
        exportError = nil
        defer { exporting = false }
        do {
            let url = try await SalesAPI().export(requested, lines: lines)
            let file = InventoryExportFile(url: url)
            guard identity.isCurrent(auth), auth.user?.isDemo != true, requested == exportRequest, !Task.isCancelled else { return }
            exportFile = file
        } catch {
            guard identity.isCurrent(auth), auth.user?.isDemo != true, requested == exportRequest, !Task.isCancelled else { return }
            exportError = (error as? LocalizedError)?.errorDescription ?? i18n.t("inventory.exportFailedBody")
        }
    }

    @MainActor
    private func load() async {
        let requestID = UUID()
        loadRequestID = requestID
        // A window picked before midnight must advance on the next load after
        // midnight ("Today" means the new day), while pages within one scroll
        // session keep the bounds they started with.
        if range.followsCalendarDay {
            let today = ShopClock.calendar.startOfDay(for: Date())
            if dateParamsDay != today {
                if dateParamsDay != nil { stopSelecting() }
                dateParams = range.params()
                dateParamsDay = today
            }
        }
        let query = q.nilIfBlank
        let requestedStatus = status.nilIfBlank
        let requestedSortBy = sortBy.nilIfBlank
        let requestedSortOrder = sortBy.isEmpty ? nil : sortOrder
        loading = true
        errorMessage = nil
        loadMoreError = nil
        defer {
            if loadRequestID == requestID {
                loading = false
                hasLoaded = true
            }
        }
        do {
            // First page: full mode (summary + total) so the footer totals are
            // correct over the whole filtered set.
            let response = try await SalesAPI().list(
                q: query,
                status: requestedStatus,
                fulfillment: fulfillment,
                location: location,
                paymentMethodIds: paymentMethodIds.sorted(),
                from: dateParams.from,
                to: dateParams.to,
                sortBy: requestedSortBy,
                sortOrder: requestedSortOrder,
                page: 1,
                pageSize: pageSize
            )
            guard loadRequestID == requestID else { return }
            items = response.items
            selection.refresh(response.items, complete: response.items.count < pageSize)
            summary = response.summary
            hasMore = response.items.count >= pageSize
            nextPage = response.page + 1
            nextCursor = response.items.last.map { SalesCursor(before: $0.createdAt, beforeId: $0.id) }
        } catch {
            guard loadRequestID == requestID, !Task.isCancelled else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load sales."
        }
    }

    @MainActor
    private func loadMore() async {
        guard hasMore, !loadingMore, !loading else { return }
        // A filter change mid-flight must invalidate the append: the response
        // belongs to the previous window and would pollute the new list.
        let requestID = loadRequestID
        let appendID = UUID()
        appendRequestID = appendID
        loadingMore = true
        loadMoreError = nil
        defer {
            if appendRequestID == appendID { loadingMore = false }
        }
        let query = q.nilIfBlank
        let requestedStatus = status.nilIfBlank
        let requestedSortBy = sortBy.nilIfBlank
        let requestedSortOrder = sortBy.isEmpty ? nil : sortOrder
        do {
            // Continuation: keyset cursor for the default order (window only
            // ever shrinks), offset for custom sorts (a cursor would drop the
            // sort). The page always rides along so a pre-cursor server can
            // advance by offset instead of repeating page 1.
            let continuation = SalesContinuationRequest(
                sortBy: requestedSortBy,
                sortOrder: requestedSortOrder,
                page: nextPage,
                cursor: nextCursor
            )
            let response = try await SalesAPI().list(
                q: query,
                status: requestedStatus,
                fulfillment: fulfillment,
                location: location,
                paymentMethodIds: paymentMethodIds.sorted(),
                from: dateParams.from,
                to: dateParams.to,
                sortBy: continuation.sortBy,
                sortOrder: continuation.sortOrder,
                page: continuation.page,
                pageSize: pageSize,
                before: continuation.before,
                beforeId: continuation.beforeId,
                summary: false
            )
            // A filter change, search, or refresh mid-flight must invalidate
            // the append: the response belongs to the previous window and
            // would pollute the new list's state.
            guard !Task.isCancelled, loadRequestID == requestID else { return }
            // Dedupe by id: the keyset window can hand back a row the previous
            // page already delivered when the live list shifts.
            var seen = Set(items.map(\.id))
            let newItems = response.items.filter { seen.insert($0.id).inserted }
            items.append(contentsOf: newItems)
            hasMore = response.items.count >= pageSize
            selection.refresh(hasMore ? newItems : items, complete: !hasMore)
            nextPage = response.page + 1
            nextCursor = response.items.last.map { SalesCursor(before: $0.createdAt, beforeId: $0.id) }
        } catch {
            guard !Task.isCancelled, loadRequestID == requestID else { return }
            loadMoreError = (error as? LocalizedError)?.errorDescription ?? "Could not load more sales."
        }
    }
}

struct CustomersListNativeView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @EnvironmentObject private var navigation: AppNavigationModel

    @State private var q = ""
    @StateObject private var customerPages = PagedListStore<Customer, String> { query, page, size in
        try await CustomersAPI().list(q: query.nilIfBlank, page: page, pageSize: size)
    }
    @State private var scrollCustomerID: String?

    private var customers: [Customer] { customerPages.items }
    private var loading: Bool { customerPages.loading }
    private var errorMessage: String? { customerPages.errorMessage }

    private var canManageCustomers: Bool {
        auth.has("customers.manage")
    }

    var body: some View {
        BrowsingWorkspaceColumns(
            selectionID: navigation.selectedCustomerID,
            clearSelection: navigation.clearCustomer(ifSelected:)
        ) { usesSplit in
            customerListPane(usesSplitView: usesSplit)
        } detail: {
            selectedCustomerDetail
        }
        .toolbar {
            if auth.has("customers.analytics.view") {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink(value: AppRoute.module("customerAnalytics")) {
                        Label(i18n.t("nav.customerAnalytics"), systemImage: "chart.bar.xaxis")
                    }
                }
            }
            if canManageCustomers {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink(value: AppRoute.newCustomer) {
                        Label("New customer", systemImage: "plus")
                    }
                    .accessibilityLabel("New customer")
                }
            }
        }
        .spreadsheetImport(.customers) { await load() }
        .recordWorkbookExport(.customers, rows: customerPages.scope == q.trimmingCharacters(in: .whitespacesAndNewlines)
            ? customers.map {
                ExportRow(id: $0.id, title: $0.company?.nilIfBlank ?? $0.name,
                          subtitle: [$0.company == nil ? nil : $0.name, AppFormat.phone($0.phone), $0.email]
                            .compactMap { $0?.nilIfBlank }.joined(separator: " · "))
            } : [])
        .task(id: q) {
            await customerPages.reload(scope: q.trimmingCharacters(in: .whitespacesAndNewlines), debounce: !q.isEmpty)
        }
        .onReceive(NotificationCenter.default.publisher(for: .browsingRecordDidChange)) { note in
            guard let change = note.object as? BrowsingRecordChange, change.kind == .customer else { return }
            if change.deleted {
                navigation.clearCustomer(ifSelected: change.id)
            }
            Task { await load() }
        }
    }

    private func customerListPane(usesSplitView: Bool) -> some View {
        AdaptiveFilterList(onRefresh: { await load() }) {
            BrowsingSearchField(prompt: i18n.t("customers.search"), query: $q)
                .padding(.horizontal, Theme.Space.lg)
                .padding(.vertical, Theme.Space.sm)
        } rows: {
            if loading && customers.isEmpty {
                LoadingView(label: "Loading...")
            } else if let errorMessage, customers.isEmpty {
                RetryView(message: errorMessage) { Task { await load() } }
            } else if customers.isEmpty {
                customerEmptyState
            } else {
                ForEach(customers) { customer in
                    if usesSplitView {
                        Button {
                            navigation.rememberCustomer(customer.id)
                        } label: {
                            customerRow(customer)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(
                            navigation.selectedCustomerID == customer.id
                                ? Theme.primary.opacity(0.12)
                                : Theme.background
                        )
                        .accessibilityAddTraits(navigation.selectedCustomerID == customer.id ? .isSelected : [])
                    } else {
                        NavigationLink(value: AppRoute.customerDetail(id: customer.id, name: customer.name)) {
                            customerRow(customer)
                        }
                    }
                }
                PagedListFooter(store: customerPages)
            }
        }
        .scrollPosition(id: $scrollCustomerID)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
    }

    private func customerRow(_ customer: Customer) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            RowLine(
                title: customer.company ?? customer.name,
                subtitle: [customer.company == nil ? nil : customer.name, AppFormat.phone(customer.phone), customer.email]
                    .compactMap { text in
                        guard let text, !text.isEmpty else { return nil }
                        return text
                    }
                    .joined(separator: " - "),
                trailing: customer.taxExempt ? "Tax exempt" : nil
            )
            Label(
                i18n.t(customer.priceLevel.map { "customers.level.\($0.rawValue)" } ?? "customers.level.unassigned"),
                systemImage: "tag"
            )
            .font(.caption)
            .foregroundStyle(customer.priceLevel == nil ? Theme.warning : Theme.muted)
        }
    }

    @ViewBuilder
    private var selectedCustomerDetail: some View {
        if let id = navigation.selectedCustomerID {
            let fallbackName = customers.first(where: { $0.id == id })?.name ?? "Customer"
            CustomerDetailNativeView(id: id, fallbackName: fallbackName)
                .id(id)
        } else {
            BrowsingSelectionPrompt(
                title: i18n.t("browse.customer"),
                message: i18n.t("browse.customerHint"),
                systemImage: "person.crop.circle"
            )
        }
    }

    @ViewBuilder
    private var customerEmptyState: some View {
        VStack(spacing: Theme.Space.md) {
            Image(systemName: "person.crop.circle.badge.plus")
                .font(.largeTitle.weight(.semibold))
                .foregroundStyle(Theme.muted)
            Text(q.nilIfBlank == nil ? "No customers found." : "No customers match that search.")
                .font(.body)
                .multilineTextAlignment(.center)
                .foregroundStyle(Theme.muted)
                .padding(.horizontal, Theme.Space.xl)
            if canManageCustomers {
                NavigationLink(value: AppRoute.newCustomer) {
                    Label("New customer", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.primary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
    }

    @MainActor
    private func load() async {
        await customerPages.reload(scope: q.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

enum WorkOrderLabels {
    static let statuses: [(WorkOrderStatus, String)] = [
        ("OPEN", "Open"),
        ("IN_PROGRESS", "In Progress"),
        ("DONE", "Done"),
        ("CANCELLED", "Cancelled")
    ]

    static let filterOptions: [TireFilterOption] = [
        TireFilterOption(value: "", labelKey: "status.ALL"),
        TireFilterOption(value: "OPEN", labelKey: "workOrder.status.OPEN"),
        TireFilterOption(value: "IN_PROGRESS", labelKey: "workOrder.status.IN_PROGRESS"),
        TireFilterOption(value: "DONE", labelKey: "workOrder.status.DONE"),
        TireFilterOption(value: "CANCELLED", labelKey: "workOrder.status.CANCELLED")
    ]

    static func title(_ status: WorkOrderStatus) -> String {
        statuses.first { $0.0 == status }?.1 ?? status.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

struct WorkOrdersListNativeView: View {
    @State private var status = ""
    @State private var items: [WorkOrder] = []
    @State private var loading = false
    @State private var requestID = UUID()
    @State private var errorMessage: String?

    var body: some View {
        AdaptiveFilterList(onRefresh: { await load() }) {
            FilterChips(value: $status, options: WorkOrderLabels.filterOptions)
        } rows: {
            if loading && items.isEmpty {
                LoadingView(label: "Loading...")
            } else if let errorMessage, items.isEmpty {
                RetryView(message: errorMessage) { Task { await load() } }
            } else if items.isEmpty {
                EmptyStateView(text: "No work orders have been started yet.")
            } else {
                ForEach(items) { order in
                    NavigationLink(value: AppRoute.workOrderDetail(order.id)) {
                        RowLine(
                            title: "\(order.sale.customer.name) - \(order.sale.ref ?? "Sale")",
                            subtitle: "\(WorkOrderLabels.title(order.status)) - \(order.tasks.filter(\.done).count)/\(order.tasks.count) tasks",
                            trailing: order.bay
                        )
                    }
                }
            }
        }
        .background(Theme.background)
        .task(id: status) {
            await load()
        }
    }

    @MainActor
    private func load() async {
        let id = UUID()
        requestID = id
        loading = true
        errorMessage = nil
        defer { if requestID == id { loading = false } }
        do {
            let result = try await WorkOrdersAPI().list(status: status.nilIfBlank)
            guard requestID == id, !Task.isCancelled else { return }
            items = result.filter(\.hasVisibleWorkContent)
        } catch {
            guard requestID == id, !Task.isCancelled else { return }
            items = []
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load work orders."
        }
    }
}

private enum ReturnLabels {
    static let statuses: [(String, String)] = [
        ("", "All"),
        ("DRAFT", "Draft"),
        ("POSTED", "Posted"),
        ("VOIDED", "Voided")
    ]

    static func status(_ value: ReturnStatus) -> String {
        statuses.first { $0.0 == value }?.1 ?? title(value)
    }

    static func type(_ value: ReturnType) -> String {
        switch value {
        case "RETURN": return "Return"
        case "EXCHANGE": return "Exchange"
        case "WARRANTY": return "Warranty"
        default: return title(value)
        }
    }

    static func refundMethod(_ value: RefundMethod, paymentMethod: InvoicePayment.Method?) -> String {
        switch value {
        case "ORIGINAL": return paymentMethod?.name ?? "Original tender"
        case "STORE_CREDIT": return "Store credit"
        default: return paymentMethod?.name ?? title(value)
        }
    }

    static func disposition(_ value: InventoryDisposition) -> String {
        switch value {
        case "RESTOCK": return "Restock"
        case "SCRAP": return "Scrap"
        default: return title(value)
        }
    }

    private static func title(_ value: String) -> String {
        value.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

struct ReturnsListNativeView: View {
    @EnvironmentObject private var i18n: I18nStore
    @State private var status = ""
    @StateObject private var returnPages = PagedListStore<ReturnRecord, String> { status, page, size in
        try await ReturnsAPI().list(status: status.nilIfBlank, page: page, pageSize: size)
    }

    var body: some View {
        AdaptiveFilterList(onRefresh: { await load() }) {
            statusFilter
        } rows: {
            if returnPages.loading && returnPages.items.isEmpty {
                LoadingView(label: "Loading...")
            } else if let errorMessage = returnPages.errorMessage, returnPages.items.isEmpty {
                RetryView(message: errorMessage) { Task { await load() } }
            } else if returnPages.loaded && returnPages.items.isEmpty {
                EmptyStateView(text: status.isEmpty ? "No returns found." : "No returns match this status.")
            } else if returnPages.loaded {
                ForEach(returnPages.items) { record in
                    NavigationLink(value: AppRoute.returnDetail(record.id)) {
                        RowLine(
                            title: "\(record.ref ?? "Return") - \(ReturnLabels.type(record.type))",
                            subtitle: returnSubtitle(record),
                            trailing: AppFormat.money(record.refundTotal)
                        )
                    }
                }
                PagedListFooter(store: returnPages)
            } else {
                LoadingView(label: "Loading...")
            }
        }
        .background(Theme.background)
        .onReceive(NotificationCenter.default.publisher(for: .returnDraftDidChange)) { _ in
            Task { await load() }
        }
        .task(id: status) {
            await load()
        }
    }

    private var statusFilter: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Space.sm) {
                ForEach(ReturnLabels.statuses, id: \.0) { option in
                    let title = i18n.t(option.0.isEmpty ? "common.all" : "return.status.\(option.0)")
                    CompactFilterChip(title: title, selected: status == option.0) {
                        status = option.0
                    }
                }
            }
            .padding(.horizontal, Theme.Space.lg)
            .padding(.vertical, Theme.Space.xs)
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.background)
        .overlay(Rectangle().frame(height: 1).foregroundStyle(Theme.border), alignment: .bottom)
    }

    private func returnSubtitle(_ record: ReturnRecord) -> String {
        let customer = record.sale?.customer?.company ?? record.sale?.customer?.name ?? "Unknown customer"
        var parts = [ReturnLabels.status(record.status), customer]
        if record.pendingApproval == true { parts.append(i18n.shop("Pending approval", "等待审批")) }
        else if record.draftBlock == "REVIEW_PRICES" { parts.append(i18n.shop("Review prices", "复核价格")) }
        if let reference = record.sale?.ref { parts.append(reference) }
        parts.append(ReturnLabels.refundMethod(record.refundMethod, paymentMethod: record.paymentMethod))
        if let delivery = record.deliveryFeeRefund, (Double(delivery) ?? 0) > 0 {
            parts.append(i18n.plan("Delivery", "运费") + " " + AppFormat.money(delivery))
        }
        parts.append(AppFormat.dateTime(record.createdAt))
        return parts.joined(separator: " · ")
    }

    @MainActor
    private func load() async {
        await returnPages.reload(scope: status)
    }
}

struct ReturnDetailNativeView: View {
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss
    @State private var draftBusy = false
    @State private var loadToken = UUID()
    @EnvironmentObject private var auth: AuthStore

    let id: String
    @State private var rebuiltID: String?
    private var currentID: String { rebuiltID ?? id }

    @State private var record: ReturnRecord?
    @State private var loading = false
    @State private var errorMessage: String?
    @State private var showVoidPrompt = false
    @State private var voidReason = ""
    @State private var voiding = false

    private var canVoid: Bool {
        auth.has("returns.view") && auth.has("returns.void") && auth.user?.isDemo != true && record?.status == "POSTED"
            && !auth.isLocal && (record?.warrantyDisposition != "SUPPLIER_CLAIM" || auth.canReviewReturnSupplier)
    }

    var body: some View {
        Group {
            if !auth.has("returns.view") {
                ContentUnavailableView(i18n.plan("Access required", "无访问权限"), systemImage: "lock")
            } else if loading && record == nil {
                LoadingView(label: "Loading...")
            } else if let record {
                content(record)
            } else if let errorMessage {
                RetryView(message: errorMessage) { Task { await load() } }
            } else {
                LoadingView(label: "Loading...")
            }
        }
        .navigationTitle("Return")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if canVoid {
                    Button(role: .destructive) {
                        showVoidPrompt = true
                    } label: {
                        if voiding {
                            ProgressView()
                        } else {
                            Label("Void", systemImage: "xmark.circle")
                        }
                    }
                    .disabled(voiding || loading || draftBusy)
                }
            }
        }
        .alert("Void return?", isPresented: $showVoidPrompt) {
            TextField("Reason", text: $voidReason)
            Button("Cancel", role: .cancel) {
                voidReason = ""
            }
            Button("Void", role: .destructive) {
                Task { await voidReturn() }
            }
        } message: {
            Text("This reverses a posted return and its accounting entries.")
        }
        .task(id: AppSessionIdentity(auth)) {
            record = nil
            errorMessage = nil
            await load()
        }
    }

    private func content(_ record: ReturnRecord) -> some View {
        List {
            Section {
                RowLine(title: record.ref ?? "Return", subtitle: ReturnLabels.type(record.type), trailing: ReturnLabels.status(record.status))
                RowLine(title: "Warehouse", subtitle: record.location)

                if let sale = record.sale {
                    NavigationLink(value: AppRoute.saleDetail(sale.id)) {
                        RowLine(
                            title: sale.ref ?? "Sale",
                            subtitle: sale.customer?.company ?? sale.customer?.name ?? "Unknown customer"
                        )
                    }
                }

                if let replacement = record.replacementSale {
                    NavigationLink(value: AppRoute.saleDetail(replacement.id)) {
                        RowLine(
                            title: replacement.ref ?? "Replacement sale",
                            subtitle: replacement.status,
                            trailing: AppFormat.money(replacement.total)
                        )
                    }
                }

                RowLine(title: "Created", subtitle: AppFormat.dateTime(record.createdAt))
                if let postedAt = record.postedAt {
                    RowLine(title: "Posted", subtitle: AppFormat.dateTime(postedAt))
                }
                if let voidedAt = record.voidedAt {
                    RowLine(title: "Voided", subtitle: AppFormat.dateTime(voidedAt))
                }
                if let reason = record.reason?.nilIfBlank {
                    RowLine(title: "Reason", subtitle: reason)
                }
                if let notes = record.notes?.nilIfBlank {
                    RowLine(title: "Notes", subtitle: notes)
                }
            }

            ReturnReviewSections(record: record)
            if record.status == "DRAFT", auth.user?.isDemo != true, auth.canActOrRequest("returns.post") || auth.has("returns.void") {
                ReturnDraftActions(record: record, busy: $draftBusy) { updated in
                    guard updated.id == currentID else { return }
                    loadToken = UUID()
                    self.record = updated
                    errorMessage = nil
                } onDeleted: { dismiss() } onRebuilt: { next in
                    rebuiltID = next.id
                    self.record = nil
                    Task { await load() }
                }
                .disabled(loading || voiding)
            }

            Section("Refund") {
                RowLine(title: "Subtotal", trailing: AppFormat.money(record.refundSubtotal))
                RowLine(title: "Tax", trailing: AppFormat.money(record.refundTax))
                if let delivery = record.deliveryFeeRefund {
                    RowLine(title: i18n.plan("Delivery fee refund", "配送费退款"), trailing: AppFormat.money(delivery))
                }
                RowLine(title: "Restocking fee", trailing: AppFormat.money(record.restockingFee))
                RowLine(title: "Total", trailing: AppFormat.money(record.refundTotal))
                RowLine(title: "Method", subtitle: ReturnLabels.refundMethod(record.refundMethod, paymentMethod: record.paymentMethod))
            }

            Section("Lines") {
                if record.lines.isEmpty {
                    Text("No return lines.")
                        .foregroundStyle(Theme.muted)
                } else {
                    ForEach(record.lines) { line in
                        RowLine(
                            title: lineTitle(line),
                            subtitle: "Qty \(line.qty) - \(ReturnLabels.disposition(line.inventoryDisposition))",
                            trailing: AppFormat.money(line.unitRefund)
                        )
                    }
                }
            }

            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .foregroundStyle(Theme.danger)
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable {
            await load()
        }
    }

    private func lineTitle(_ line: ReturnLine) -> String {
        if let saleLine = line.saleLine {
            return saleLine.description
        }
        if let sku = line.sku {
            return sku.sku
        }
        return line.skuId
    }

    @MainActor
    private func load() async {
        guard auth.has("returns.view"), !draftBusy, !voiding else { return }
        let session = AppSessionIdentity(auth)
        let token = UUID()
        loadToken = token
        loading = true
        errorMessage = nil
        defer { if loadToken == token { loading = false } }
        do {
            let result: ReturnRecord = try await APIClient.shared.request("/returns", pathSegments: [currentID], cachePolicy: .reloadIgnoringLocalCacheData)
            guard loadToken == token, !Task.isCancelled, session.isCurrent(auth), auth.has("returns.view") else { return }
            guard result.id == currentID, !auth.isLocal || result.location == auth.localWarehouseCode else { throw URLError(.badServerResponse) }
            record = result
        } catch {
            if loadToken == token, session.isCurrent(auth), !Task.isCancelled {
                self.record = nil
                errorMessage = error.localizedDescription
            }
        }
    }

    @MainActor
    private func voidReturn() async {
        guard canVoid, !draftBusy, !loading, !voiding else { return }
        let session = AppSessionIdentity(auth)
        voiding = true
        errorMessage = nil
        defer { voiding = false }
        do {
            let result = try await ReturnsAPI().void(id: currentID, reason: voidReason.nilIfBlank)
            guard session.isCurrent(auth), auth.has("returns.view"), result.id == currentID else { return }
            record = result
            voidReason = ""
            NotificationCenter.default.post(name: .returnDraftDidChange, object: nil)
        } catch {
            if session.isCurrent(auth) { errorMessage = error.localizedDescription }
        }
    }
}

struct InventoryCountsListNativeView: View {
    @EnvironmentObject private var i18n: I18nStore
    @EnvironmentObject private var auth: AuthStore
    @State private var filter = ""
    @State private var page = 1
    @State private var size = 25
    @State private var data: Paged<InventoryCountListItem>?
    @State private var generation = UUID()
    @State private var revision = UUID()
    @State private var loading = false
    @State private var failure: String?

    private struct Query: Equatable {
        let session: AppSessionIdentity
        let revision: UUID
        let status: String
        let page, size: Int
    }

    private var query: Query {
        Query(session: AppSessionIdentity(auth), revision: revision, status: filter, page: page, size: size)
    }

    var body: some View {
        List {
            Section {
                if auth.has("inventory.count.manage") && auth.user?.isDemo != true {
                    NavigationLink(value: AppRoute.newInventoryCount) {
                        Label(i18n.t("inventoryCount.newCount"), systemImage: "plus.circle")
                    }
                }
                Picker(i18n.plan("Status", "状态"), selection: Binding(get: { filter }, set: { filter = $0; page = 1 })) {
                    ForEach(["", "OPEN", "POSTED", "VOIDED"], id: \.self) { Text(label($0)).tag($0) }
                }
                Picker(i18n.plan("Per page", "每页条数"), selection: Binding(get: { size }, set: { size = $0; page = 1 })) {
                    ForEach([25, 50, 100], id: \.self) { Text(String($0)).tag($0) }
                }
            }
            if loading { ProgressView() }
            if let failure {
                InlineErrorText(message: failure)
                Button(i18n.t("common.retry")) { revision = UUID() }
            } else if let data {
                if data.items.isEmpty { Text(i18n.t("inventoryCount.empty")) }
                ForEach(data.items) { count in
                    NavigationLink(value: AppRoute.inventoryCountDetail(count.id)) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(count.ref ?? i18n.t("nav.inventoryCounts")).font(.headline)
                            Text([label(count.status), count.location, count.scopeCategory, count.scopePosition]
                                .compactMap { $0 }.joined(separator: " · "))
                            Text(AppFormat.shortDate(count.createdAt) + " · \(count.count.lines) SKU")
                                .foregroundStyle(.secondary).font(.subheadline)
                            if count.status == "POSTED", auth.canViewCost, let cost = count.costVariance {
                                Text(i18n.plan("Cost variance", "成本差异") + " · " + AppFormat.money(cost))
                                    .monospacedDigit()
                            }
                        }
                    }
                }
                AccountingPager(page: $page, total: data.total, size: size)
            }
        }
        .task(id: query) { await load(query) }
        .refreshable { await load(query) }
        .onReceive(NotificationCenter.default.publisher(for: .inventoryCountChanged)) { _ in revision = UUID() }
    }

    private func label(_ status: String) -> String {
        switch status {
        case "OPEN": return i18n.plan("Open", "盘点中")
        case "POSTED": return i18n.plan("Posted", "已过账")
        case "VOIDED": return i18n.plan("Voided", "已作废")
        default: return i18n.t("status.ALL")
        }
    }

    private func load(_ request: Query) async {
        let token = UUID()
        generation = token
        loading = true
        data = nil
        failure = nil
        defer { if generation == token { loading = false } }
        guard auth.has("inventory.count.view") else { return }
        do {
            let result = try await InventoryCountsAPI().list(status: request.status.nilIfBlank, page: request.page, pageSize: request.size)
            guard query == request, token == generation, !Task.isCancelled else { return }
            if auth.isLocal, result.items.contains(where: { $0.location != auth.localWarehouseCode }) {
                failure = i18n.shop("Warehouse access has changed. Refresh and try again.", "仓库权限已变更，请刷新重试。")
            } else if result.items.isEmpty && page > 1 { page = max(1, (result.total + size - 1) / size) }
            else { data = result }
        } catch {
            if query == request && generation == token && !Task.isCancelled { failure = error.localizedDescription }
        }
    }
}

private enum PurchasingTab: String, CaseIterable, Identifiable {
    case purchaseOrders
    case containers
    case incoming
    case suppliers

    var id: String { rawValue }
}

private enum ContainerLabels {
    static let statusFlow: [ContainerStatus] = ["DRAFT", "ORDERED", "IN_TRANSIT", "ARRIVED", "RECEIVED"]

    static let statusOptions: [(String, String)] = [
        ("", "All statuses"),
        ("DRAFT", "Draft"),
        ("ORDERED", "Ordered"),
        ("IN_TRANSIT", "In transit"),
        ("ARRIVED", "Arrived"),
        ("RECEIVED", "Received"),
        ("CANCELLED", "Cancelled")
    ]

    static let sortOptions: [(String, String)] = [
        ("", "Default order"),
        ("ref", "Order number"),
        ("status", "Status"),
        ("createdAt", "Created")
    ]

    static func status(_ value: ContainerStatus) -> String {
        statusOptions.first { $0.0 == value }?.1 ?? value.replacingOccurrences(of: "_", with: " ").capitalized
    }

    static func sort(_ value: String) -> String {
        sortOptions.first { $0.0 == value }?.1 ?? "Default order"
    }
}

private struct SupplierEditorTarget: Identifiable {
    let supplier: Supplier?
    let id: String
}

struct PurchasingNativeView: View {
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.verticalSizeClass) private var height
    @State private var tab: PurchasingTab = .purchaseOrders

    var body: some View {
        VStack(spacing: 0) {
            SectionTabs(i18n.t("nav.purchasing"), selection: $tab, options: PurchasingTab.allCases, label: tabTitle)
                .padding(.horizontal, Theme.Space.lg)
                .padding(.bottom, height == .compact ? 0 : Theme.Space.sm)
                .background(Theme.background)

            switch tab {
            case .purchaseOrders:
                PurchaseOrdersListNativeView()
            case .containers:
                PurchasingContainersListView()
            case .incoming:
                PurchasingIncomingInventoryView()
            case .suppliers:
                PurchasingSuppliersListView()
            }
        }
        .background(Theme.background)
    }

    private func tabTitle(_ tab: PurchasingTab) -> String {
        switch tab {
        case .purchaseOrders: i18n.t("purchasing.tab.orders")
        case .containers: i18n.t("purchasing.containers")
        case .incoming: i18n.t("purchasing.tab.incoming")
        case .suppliers: i18n.t("purchasing.suppliers")
        }
    }
}

private enum IncomingInventoryViewMode: String, CaseIterable, Identifiable {
    case purchaseOrder
    case combined

    var id: String { rawValue }
}

private struct PurchasingIncomingInventoryView: View {
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dynamicTypeSize) private var textSize

    @State private var mode: IncomingInventoryViewMode = .purchaseOrder
    @State private var containerSearch = ""
    @State private var skuSearch = ""
    @StateObject private var lines = PagedListStore<IncomingInventoryLine, String>(pageSize: 100) { q, page, size in
        try await ContainersAPI().incoming(q: q, page: page, pageSize: size)
    }
    @StateObject private var combined = PagedListStore<IncomingInventoryCombined, String>(pageSize: 100) { q, page, size in
        try await ContainersAPI().incomingCombined(q: q, page: page, pageSize: size)
    }

    var body: some View {
        switch mode {
        case .purchaseOrder:
            incomingList(pages: lines, search: $containerSearch, row: purchaseOrderRow)
        case .combined:
            incomingList(pages: combined, search: $skuSearch, row: combinedRow)
        }
    }

    private func incomingList<Row: Codable & Identifiable, Content: View>(
        pages: PagedListStore<Row, String>,
        search: Binding<String>,
        row: @escaping (Row) -> Content
    ) -> some View {
        let query = search.wrappedValue.nilIfBlank ?? ""
        let byContainer = mode == .purchaseOrder
        let prompt = i18n.t(byContainer ? "purchasing.searchIncoming" : "purchasing.searchCombined")
        let noMatch = i18n.t(byContainer ? "purchasing.noIncomingMatch" : "purchasing.noCombinedMatch")
        return AdaptiveFilterList(onRefresh: { await pages.reload(scope: query) }) {
            VStack(spacing: Theme.Space.sm) {
                SectionTabs(i18n.t("purchasing.incomingView"), selection: $mode,
                            options: IncomingInventoryViewMode.allCases, style: .filter) {
                    i18n.t($0 == .purchaseOrder ? "purchasing.po.byContainer" : "purchasing.viewCombined")
                }
                BrowsingSearchField(prompt: prompt, query: search) {
                    Task { await pages.reload(scope: query) }
                }
            }
            .padding(.horizontal, Theme.Space.lg)
            .padding(.bottom, Theme.Space.sm)
            .background(Theme.background)
        } rows: {
            if pages.scope != query || !pages.loaded || (pages.loading && pages.items.isEmpty) {
                LoadingView(label: i18n.t("common.loading"))
            } else if let message = pages.errorMessage, pages.items.isEmpty {
                RetryView(message: message) { Task { await pages.retry() } }
            } else if pages.items.isEmpty {
                EmptyStateView(text: query.isEmpty ? i18n.t("purchasing.noIncoming") : noMatch)
            } else {
                Text(i18n.t(byContainer ? "purchasing.incomingLineCount" : "purchasing.incomingSkuCount", ["n": pages.total]))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.muted)
                ForEach(pages.items, content: row)
                PagedListFooter(store: pages)
                    .task(id: pages.latestPage?.page) {
                        guard pages.scope == query, pages.errorMessage == nil else { return }
                        await pages.loadMore()
                    }
            }
        }
        .task(id: query) {
            guard pages.scope != query || !pages.loaded else { return }
            await pages.reload(scope: query, debounce: !query.isEmpty)
        }
    }

    @ViewBuilder
    private func purchaseOrderRow(_ item: IncomingInventoryLine) -> some View {
        NavigationLink(value: AppRoute.containerDetail(item.container.id)) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                AdaptiveStack(alignment: .firstTextBaseline) {
                    Text("\(item.sku.brand) \(item.sku.model) · \(item.sku.size)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(i18n.t("purchasing.incomingQty", ["n": item.qty]))
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Theme.primary)
                }

                Text(purchaseOrderSubtitle(item))
                    .font(.caption)
                    .foregroundStyle(Theme.muted)

                AdaptiveStack {
                    DashboardBadge(text: i18n.t("container.status.\(item.container.status)"), color: incomingStatusColor(item.container.status))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(item.container.etaAt.map { i18n.t("purchasing.etaValue", ["date": AppFormat.shortDate($0)]) } ?? i18n.t("purchasing.etaUnknown"))
                        .font(.caption2)
                        .foregroundStyle(Theme.muted)
                }
            }
            .padding(.vertical, Theme.Space.xs)
        }
        if let order = item.container.purchaseOrder {
            NavigationLink(value: AppRoute.purchaseOrderDetail(order.id)) {
                RowLine(title: i18n.t("purchasing.po.currentOrder"), trailing: order.ref)
            }
            .font(.caption)
        }
    }

    private func combinedRow(_ item: IncomingInventoryCombined) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            AdaptiveStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(item.sku.brand) \(item.sku.model) · \(item.sku.size)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.text)
                    Text(item.sku.sku)
                        .font(.caption.monospaced())
                        .foregroundStyle(Theme.muted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: textSize.isAccessibilitySize ? .leading : .trailing, spacing: 2) {
                    Text(i18n.t("purchasing.totalIncomingQty", ["n": item.totalQty]))
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Theme.primary)
                    Text(i18n.t("purchasing.purchaseOrderCount", ["n": item.distinctPurchaseOrderCount.map(String.init) ?? "—"]))
                        .font(.caption2)
                        .foregroundStyle(Theme.muted)
                    Text("\(i18n.t("purchasing.containers")): \(item.containerCount ?? item.purchaseOrderCount)")
                        .font(.caption2)
                        .foregroundStyle(Theme.muted)
                }
            }

            AdaptiveStack(spacing: Theme.Space.xs) {
                incomingCountBadge("ORDERED", count: item.orderedQty)
                incomingCountBadge("IN_TRANSIT", count: item.inTransitQty)
                incomingCountBadge("ARRIVED", count: item.arrivedQty)
            }
        }
        .padding(.vertical, Theme.Space.xs)
    }

    private func incomingCountBadge(_ status: ContainerStatus, count: Int) -> some View {
        Text("\(i18n.t("container.status.\(status)")): \(count)")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(incomingStatusColor(status))
            .padding(.horizontal, Theme.Space.sm)
            .padding(.vertical, Theme.Space.xs)
            .background(incomingStatusColor(status).opacity(0.1))
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
    }

    private func purchaseOrderSubtitle(_ item: IncomingInventoryLine) -> String {
        let reference = item.container.ref ?? item.container.reference ?? i18n.t("container.noRef")
        return [item.sku.sku, item.container.supplier.name, reference, item.container.location].joined(separator: " · ")
    }

    private func incomingStatusColor(_ status: ContainerStatus) -> Color {
        switch status {
        case "ORDERED": return Theme.primary
        case "IN_TRANSIT", "ARRIVED": return Theme.warning
        default: return Theme.muted
        }
    }
}

private struct PurchasingContainersListView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore

    @State private var view: PurchaseOrderListView = .pending
    @State private var q = ""
    @State private var status = ""
    @State private var sortBy = ""
    @State private var sortOrder = "asc"
    @StateObject private var pages = PagedListStore<ContainerListItem, ContainerRegisterFilter> { filter, page, size in
        try await ContainersAPI().register(filter, page: page, pageSize: size)
    }
    @State private var showingNewContainer = false
    @State private var cancelTarget: ContainerCancellationTarget?

    private var query: ContainerRegisterFilter {
        ContainerRegisterFilter(search: q, view: view, stage: status, sortBy: sortBy, sortOrder: sortOrder)
    }

    private var containers: [ContainerListItem] {
        pages.scope == query ? pages.items : []
    }

    private var canManage: Bool {
        auth.has("purchasing.manage") && auth.user?.isDemo != true
    }

    private var hasFilters: Bool {
        q.nilIfBlank != nil || !status.isEmpty || !sortBy.isEmpty
    }

    private var activeFilterSummary: String? {
        var parts: [String] = []
        if !status.isEmpty {
            parts.append(ContainerLabels.status(status))
        }
        if !sortBy.isEmpty {
            parts.append("\(ContainerLabels.sort(sortBy)) \(sortOrder.uppercased())")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        AdaptiveFilterList(onRefresh: { await load() }) {
            filters
        } rows: {
            if pages.scope != query || !pages.loaded || (pages.loading && containers.isEmpty) {
                LoadingView(label: "Loading...")
            } else if let message = pages.errorMessage, containers.isEmpty {
                RetryView(message: message) { Task { await pages.retry() } }
            } else if containers.isEmpty {
                EmptyStateView(text: hasFilters ? "No containers match the current filters." : "No containers found.")
            } else {
                ForEach(containers) { container in
                    NavigationLink(value: AppRoute.containerDetail(container.id)) {
                        VStack(alignment: .leading, spacing: Theme.Space.xs) {
                            RowLine(title: container.ref ?? container.reference ?? container.id, subtitle: subtitle(container),
                                    trailing: container.totalTires.map { i18n.plan("\($0) tires", "\($0) 条") })
                            if let facts = container.execution ?? container.logistics {
                                ContainerLogisticsSummary(value: facts)
                            }
                            Text([container.reference, container.count.map { i18n.plan("\($0.lines) lines", "\($0.lines) 行") },
                                  AppFormat.shortDate(container.createdAt)].compactMap { $0?.nilIfBlank }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(Theme.muted)
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if canManage, let target = ContainerCancellationTarget(
                            id: container.id, ref: container.ref, status: container.status, arrivedAt: container.arrivedAt,
                            receivedAt: container.receivedAt, updatedAt: container.updatedAt
                        ) {
                            Button(i18n.plan("Cancel container", "取消货柜"), role: .destructive) { cancelTarget = target }
                        }
                    }
                    if let order = container.purchaseOrder {
                        NavigationLink(value: AppRoute.purchaseOrderDetail(order.id)) {
                            RowLine(title: i18n.t("purchasing.po.currentOrder"), trailing: order.ref)
                        }
                    }
                }
                PagedListFooter(store: pages)
            }
        }
        .recordWorkbookExport(.containerRegister(query), rows: containers.map {
            ExportRow(id: $0.id, title: $0.ref ?? $0.reference ?? $0.id, subtitle: $0.supplier.name)
        })
        .task(id: query) { [query] in
            guard pages.scope != query || !pages.loaded else { return }
            let typing = query.search != nil && pages.scope?.search != query.search
            await pages.reload(scope: query, debounce: typing)
        }
        .toolbar {
            if canManage {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingNewContainer = true
                    } label: {
                        Label(i18n.t("purchasing.newContainer"), systemImage: "plus")
                    }
                    .accessibilityLabel("New container")
                }
            }
        }
        .sheet(isPresented: $showingNewContainer) {
            NewContainerNativeView {
                showingNewContainer = false
                Task { await load() }
            }
        }
        .sheet(item: $cancelTarget) { target in
            ContainerCancellationSheet(target: target) { _ in
                cancelTarget = nil
                Task { await load() }
            }
        }
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            SectionTabs(i18n.t("purchasing.po.view.label"), selection: Binding(
                get: { view }, set: { view = $0; status = "" }
            ), options: PurchaseOrderListView.allCases, style: .filter) { $0.label(i18n) }
            HStack(spacing: Theme.Space.sm) {
                searchBar
                filterMenu
            }

            if let activeFilterSummary {
                BrowsingActiveFilters(summary: activeFilterSummary, reset: resetFilters)
            }
        }
        .padding(.horizontal, Theme.Space.lg)
        .padding(.bottom, Theme.Space.sm)
        .background(Theme.background)
        .overlay(Rectangle().frame(height: 1).foregroundStyle(Theme.border), alignment: .bottom)
    }

    private var searchBar: some View {
        BrowsingSearchField(prompt: i18n.t("purchasing.searchOrders"), query: $q) {
            Task { await load() }
        }
    }

    private var filterMenu: some View {
        Menu {
            Section("Status") {
                ForEach(ContainerLabels.statusOptions, id: \.0) { option in
                    Button {
                        status = option.0
                        view = view.including(stage: status)
                    } label: {
                        if status == option.0 {
                            Label(option.1, systemImage: "checkmark")
                        } else {
                            Text(option.1)
                        }
                    }
                }
            }

            Section(i18n.t("purchasing.sort")) {
                ForEach(ContainerLabels.sortOptions, id: \.0) { option in
                    Button {
                        if sortBy == option.0, !sortBy.isEmpty {
                            sortOrder = sortOrder == "asc" ? "desc" : "asc"
                        } else {
                            sortBy = option.0
                            sortOrder = sortBy == "createdAt" ? "desc" : "asc"
                        }
                    } label: {
                        if sortBy == option.0 {
                            Label(option.1, systemImage: sortBy.isEmpty ? "checkmark" : (sortOrder == "asc" ? "arrow.up" : "arrow.down"))
                        } else {
                            Text(option.1)
                        }
                    }
                }
            }

            if !sortBy.isEmpty {
                Section(i18n.t("bestSellers.direction")) {
                    Button {
                        sortOrder = "asc"
                    } label: {
                        sortOrder == "asc"
                            ? Label(i18n.t("bestSellers.ascending"), systemImage: "checkmark")
                            : Label(i18n.t("bestSellers.ascending"), systemImage: "arrow.up")
                    }
                    Button {
                        sortOrder = "desc"
                    } label: {
                        sortOrder == "desc"
                            ? Label(i18n.t("bestSellers.descending"), systemImage: "checkmark")
                            : Label(i18n.t("bestSellers.descending"), systemImage: "arrow.down")
                    }
                }
            }

            Button(i18n.t("purchasing.resetFilters")) {
                resetFilters()
            }
            .disabled(!hasFilters)
        } label: {
            BrowsingFilterIcon(count: [status, sortBy].filter { !$0.isEmpty }.count)
        }
        .accessibilityLabel(i18n.t("purchasing.filters"))
        .accessibilityValue(activeFilterSummary ?? "")
    }

    private func subtitle(_ container: ContainerListItem) -> String {
        let stage = container.execution?.stage ?? container.logistics?.stage ?? container.status
        var parts = [i18n.t("container.status.\(stage)"), container.location, container.supplier.name]
        if let country = container.supplier.country?.nilIfBlank {
            parts.append(country)
        }
        parts.append(paymentLabel(container))
        return parts.joined(separator: " - ")
    }

    private func paymentLabel(_ container: ContainerListItem) -> String {
        PurchasePaymentStatus.from(costs: container.costs).label(using: i18n)
    }

    private func resetFilters() {
        q = ""
        status = ""
        sortBy = ""
        sortOrder = "asc"
    }

    @MainActor
    private func load() async {
        await pages.reload(scope: query)
    }
}

struct PurchasingSuppliersListView: View {
    @EnvironmentObject private var auth: AuthStore

    @EnvironmentObject private var i18n: I18nStore
    @State private var q = ""
    @State private var deletion: SupplierSelection?
    @StateObject private var pages = PagedListStore<Supplier, String> { query, page, size in
        try await SuppliersAPI().list(q: query.nilIfBlank, page: page, pageSize: size)
    }
    @State private var actionError: String?
    @State private var editing: SupplierEditorTarget?
    @State private var deleteTarget: Supplier?

    private var query: String { q.nilIfBlank ?? "" }

    private var suppliers: [Supplier] {
        pages.scope == query ? pages.items : []
    }

    private var canManage: Bool {
        auth.has("purchasing.manage") && auth.user?.isDemo != true
    }

    var body: some View {
        AdaptiveFilterList(onRefresh: { await load() }) {
            searchBar
        } rows: {
            if let actionError {
                Text(actionError)
                    .font(.caption)
                    .foregroundStyle(Theme.danger)
            }
            if pages.scope != query || !pages.loaded || (pages.loading && suppliers.isEmpty) {
                LoadingView(label: "Loading...")
            } else if let message = pages.errorMessage, suppliers.isEmpty {
                RetryView(message: message) { Task { await pages.retry() } }
            } else if suppliers.isEmpty {
                EmptyStateView(text: query.isEmpty ? i18n.plan("No suppliers found.", "未找到供应商。") : i18n.plan("No suppliers match this search.", "未找到匹配的供应商。"))
            } else {
                ForEach(suppliers) { supplier in
                    NavigationLink(value: AppRoute.supplierDetail(supplier.id)) {
                        SupplierListRow(supplier: supplier, subtitle: supplierSubtitle(supplier))
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if canManage {
                            Button("Delete", role: .destructive) {
                                deleteTarget = supplier
                            }
                            Button("Edit") {
                                editing = SupplierEditorTarget(supplier: supplier, id: supplier.id)
                            }
                            .tint(Theme.primary)
                        }
                    }
                }
                PagedListFooter(store: pages)
            }
        }
        .spreadsheetImport(.suppliers) { await load() }
        .recordWorkbookExport(.suppliers, rows: suppliers.map {
            ExportRow(id: $0.id, title: $0.name, subtitle: supplierSubtitle($0))
        })
        .task(id: query) { [query] in
            guard pages.scope != query || !pages.loaded else { return }
            await pages.reload(scope: query, debounce: !query.isEmpty)
        }
        .toolbar {
            if canManage {
                ToolbarItem(placement: .secondaryAction) {
                    Button(role: .destructive) { deletion = SupplierSelection(items: suppliers) } label: {
                        Label(i18n.plan("Delete suppliers", "批量删除供应商"), systemImage: "trash")
                    }.disabled(suppliers.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        editing = SupplierEditorTarget(supplier: nil, id: UUID().uuidString)
                    } label: {
                        Label("New supplier", systemImage: "plus")
                    }
                    .accessibilityLabel("New supplier")
                }
            }
        }
        .sheet(item: $deletion) { selection in
            SupplierDeletionSheet(items: selection.items) {
                Task { await load() }
            }
        }
        .sheet(item: $editing) { target in
            SupplierEditorView(supplier: target.supplier) {
                editing = nil
                Task { await load() }
            }
        }
        .alert("Delete supplier?", isPresented: Binding(
            get: { deleteTarget != nil },
            set: { if !$0 { deleteTarget = nil } }
        ), presenting: deleteTarget) { supplier in
            Button("Cancel", role: .cancel) { deleteTarget = nil }
            Button("Delete", role: .destructive) {
                Task { await deleteSupplier(supplier) }
            }
        } message: { _ in
            Text(i18n.plan("Suppliers with containers or purchase orders cannot be deleted.", "包含货柜或采购订单的供应商不能删除。"))
        }
    }

    private var searchBar: some View {
        BrowsingSearchField(prompt: i18n.plan("Search supplier, country, contact…", "搜索供应商、国家、联系人…"), query: $q) {
            Task { await load() }
        }
        .padding(.horizontal, Theme.Space.lg)
        .padding(.bottom, Theme.Space.sm)
        .background(Theme.background)
        .overlay(Rectangle().frame(height: 1).foregroundStyle(Theme.border), alignment: .bottom)
    }

    private func supplierSubtitle(_ supplier: Supplier) -> String {
        [
            supplier.contactName,
            supplier.country,
            supplier.email,
            supplier.currency
        ].compactMap { $0?.nilIfBlank }.joined(separator: " - ")
    }

    @MainActor
    private func load() async {
        await pages.reload(scope: query)
    }

    @MainActor
    private func deleteSupplier(_ supplier: Supplier) async {
        actionError = nil
        do {
            _ = try await SuppliersAPI().remove(id: supplier.id)
            await load()
        } catch {
            actionError = (error as? LocalizedError)?.errorDescription ?? "Could not delete supplier."
        }
    }
}

private struct SupplierListRow: View {
    let supplier: Supplier
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            AdaptiveStack(alignment: .firstTextBaseline) {
                Text(supplier.name)
                    .font(.body)
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if supplier.defaultDDP == true {
                    Text("DDP")
                        .font(.caption2)
                        .fontWeight(.bold)
                        .padding(.horizontal, Theme.Space.sm)
                        .padding(.vertical, 4)
                        .foregroundStyle(Theme.primary)
                        .background(Theme.primary.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
                }
            }

            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(Theme.muted)
            }

            Text("\(supplier.count?.containers ?? 0) containers")
                .font(.caption)
                .foregroundStyle(Theme.muted)
        }
        .padding(.vertical, Theme.Space.xs)
    }
}

struct SupplierEditorView: View {
    @Environment(\.dismiss) private var dismiss

    let supplier: Supplier?
    let onSaved: () -> Void

    @State private var name: String
    @State private var country: String
    @State private var contactName: String
    @State private var phone: String
    @State private var email: String
    @State private var currency: String
    @State private var defaultDDP: Bool
    @State private var address: String
    @State private var notes: String
    @State private var saving = false
    @State private var errorMessage: String?

    private var isEditing: Bool {
        supplier != nil
    }

    init(supplier: Supplier?, onSaved: @escaping () -> Void) {
        self.supplier = supplier
        self.onSaved = onSaved
        _name = State(initialValue: supplier?.name ?? "")
        _country = State(initialValue: supplier?.country ?? "")
        _contactName = State(initialValue: supplier?.contactName ?? "")
        _phone = State(initialValue: supplier?.phone ?? "")
        _email = State(initialValue: supplier?.email ?? "")
        _currency = State(initialValue: supplier?.currency ?? "USD")
        _defaultDDP = State(initialValue: supplier?.defaultDDP ?? false)
        _address = State(initialValue: supplier?.address ?? "")
        _notes = State(initialValue: supplier?.notes ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Supplier") {
                    AppTextField(label: "Name", text: $name, placeholder: "Supplier name")
                    AppTextField(label: "Country", text: $country, placeholder: "China")
                    AppTextField(label: "Contact", text: $contactName, textContentType: .name)
                    AppTextField(label: "Phone", text: $phone, keyboardType: .phonePad, textContentType: .telephoneNumber)
                    AppTextField(label: "Email", text: $email, keyboardType: .emailAddress, textContentType: .emailAddress)
                    AppTextField(label: "Currency", text: $currency, placeholder: "USD")
                        .onChange(of: currency) { _, value in
                            currency = String(value.uppercased().prefix(8))
                        }
                    Toggle("Default DDP pricing", isOn: $defaultDDP)
                }

                Section("Address") {
                    TextField("Address", text: $address, axis: .vertical)
                        .lineLimit(2...4)
                }

                Section("Notes") {
                    TextField("Notes", text: $notes, axis: .vertical)
                        .lineLimit(2...5)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundStyle(Theme.danger)
                    }
                }
            }
            .navigationTitle(isEditing ? "Edit Supplier" : "New Supplier")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await save() }
                    } label: {
                        if saving {
                            ProgressView()
                        } else {
                            Text("Save")
                        }
                    }
                    .disabled(saving || name.nilIfBlank == nil)
                }
            }
        }
    }

    @MainActor
    private func save() async {
        guard let cleanName = name.nilIfBlank else { return }
        saving = true
        errorMessage = nil
        let body = SupplierSaveInput(
            name: cleanName,
            contactName: contactName.nilIfBlank,
            phone: phone.nilIfBlank,
            email: email.nilIfBlank,
            country: country.nilIfBlank,
            address: address.nilIfBlank,
            currency: currency.nilIfBlank ?? "USD",
            defaultDDP: defaultDDP,
            notes: notes.nilIfBlank,
            encodeNulls: isEditing
        )

        do {
            if let supplier {
                _ = try await SuppliersAPI().update(id: supplier.id, body: body)
            } else {
                _ = try await SuppliersAPI().create(body)
            }
            onSaved()
            dismiss()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not save supplier."
        }
        saving = false
    }
}

private struct NewContainerNativeView: View {
    @Environment(\.dismiss) private var dismiss

    let onCreated: () -> Void

    @State private var suppliers: [Supplier] = []
    @State private var supplierId = ""
    @State private var reference = ""
    @State private var loading = false
    @State private var saving = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Container") {
                    FormOptionPicker(title: "Supplier", selection: $supplierId,
                                     options: suppliers, id: \.id, placeholder: "Pick supplier") {
                        supplierLabel($0)
                    }
                    AppTextField(label: "Reference / BOL", text: $reference, placeholder: "BOL-2026-04-001")
                }

                if suppliers.isEmpty && !loading {
                    Section {
                        Text("Add a supplier first, then create a container.")
                            .foregroundStyle(Theme.muted)
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundStyle(Theme.danger)
                    }
                }
            }
            .navigationTitle("New Container")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await create() }
                    } label: {
                        if saving {
                            ProgressView()
                        } else {
                            Text("Create")
                        }
                    }
                    .disabled(saving || supplierId.isEmpty)
                }
            }
            .task {
                if suppliers.isEmpty { await loadSuppliers() }
            }
        }
    }

    private func supplierLabel(_ supplier: Supplier) -> String {
        var label = supplier.name
        if let country = supplier.country?.nilIfBlank {
            label += " (\(country))"
        }
        if supplier.defaultDDP == true {
            label += " - DDP"
        }
        return label
    }

    @MainActor
    private func loadSuppliers() async {
        loading = true
        errorMessage = nil
        do {
            let page = try await SuppliersAPI().list(pageSize: 1000)
            suppliers = page.items
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load suppliers."
        }
        loading = false
    }

    @MainActor
    private func create() async {
        guard !supplierId.isEmpty else { return }
        saving = true
        errorMessage = nil
        do {
            _ = try await ContainersAPI().create(ContainerCreateInput(supplierId: supplierId, reference: reference.nilIfBlank))
            onCreated()
            dismiss()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not create container."
        }
        saving = false
    }
}

// Money, Accounting, Cash Accounts, FET, and End of Day now live in
// FinanceScreens.swift with full action flows.

struct ActivityEntry {
    struct Action {
        let key, en, zh: String
        init(_ key: String, _ en: String, _ zh: String) {
            self.key = key
            self.en = en
            self.zh = zh
        }
    }

    static let actions = [
        Action("sale.confirm", "Sale confirmed", "已确认销售单"),
        Action("sale.void", "Sale voided", "已作废销售单"),
        Action("payment.record", "Payment recorded", "已登记收款"),
        Action("payment.reverse", "Payment reversed", "已冲销收款"),
        Action("container.receive", "Container received", "集装箱已收货"),
        Action("container.supplier.change", "Purchase supplier corrected", "采购供应商已更正"),
        Action("container.unreceive", "Receipt undone", "集装箱已撤销收货"),
        Action("payable.pay", "Supplier paid", "已付款给供应商"),
        Action("payable.reverse", "Supplier payment reversed", "已冲销供应商付款"),
        Action("inventory.adjust", "Stock adjusted", "库存已调整"),
        Action("inventory.adjust.batch", "Batch adjustment", "批量调整库存"),
        Action("inventory.sku.purchasing-status", "Purchasing status changed", "采购状态已更改"),
        Action("auth.login", "Signed in", "已登录"),
        Action("customers.create", "Customer created", "已创建客户"),
        Action("customers.update", "Customer updated", "已更新客户"),
        Action("inventory.skus.create", "SKU created", "已创建 SKU"),
        Action("inventory.skus.update", "SKU updated", "已更新 SKU"),
        Action("users.create", "User created", "已创建用户"),
        Action("users.update", "User updated", "已更新用户"),
        Action("roles.create", "Role created", "已创建角色"),
        Action("roles.update", "Role updated", "已更新角色")
    ]

    let log: AuditLog
    var reversal: Bool { ["sale.void", "payment.reverse", "container.unreceive", "payable.reverse"].contains(log.action) }
    var label: Action? { Self.actions.first { $0.key == log.action } }
    var record: String { [log.entity, text("saleRef") ?? text("containerRef") ?? log.entityId].compactMap { $0 }.joined(separator: " · ") }

    func destination(has: (String) -> Bool) -> AppRoute? {
        switch log.entity {
        case "Sale" where has("sales.view"): return log.entityId?.nilIfBlank.map { AppRoute.saleDetail($0) }
        case "Payment" where has("sales.view"): return text("saleId").map { AppRoute.saleDetail($0) }
        case "Container" where has("purchasing.view"): return log.entityId?.nilIfBlank.map(AppRoute.containerDetail)
        case "ContainerCost" where has("purchasing.view"): return text("containerId").map(AppRoute.containerDetail)
        case "TireSku" where has("inventory.view"): return log.entityId?.nilIfBlank.map(AppRoute.skuDetail)
        default: return nil
        }
    }

    private func text(_ key: String) -> String? {
        switch log.data?[key] {
        case .string(let value): return value.nilIfBlank
        case .number(let value): return value.formatted(.number.grouping(.never))
        default: return nil
        }
    }

    private func number(_ key: String) -> Double? {
        switch log.data?[key] {
        case .string(let raw): return Double(raw)
        case .number(let value): return value
        default: return nil
        }
    }

    private func quantity(_ key: String) -> Int {
        guard case .array(let rows) = log.data?[key] else { return 0 }
        return rows.reduce(0) { sum, row in
            guard case .object(let fields) = row, case .number(let qty) = fields["qty"],
                  let count = Int(exactly: qty), count > 0, count <= Int.max - sum else { return sum }
            return sum + count
        }
    }

    func summary(chinese: Bool) -> String {
        var parts: [String] = []
        func money(_ key: String) {
            if let value = number(key), value.isFinite { parts.append(AppFormat.money(value)) }
        }
        func append(_ key: String) {
            if let value = text(key) { parts.append(value) }
        }
        func delta(_ key: String) {
            if let amount = number(key), let value = text(key) {
                parts.append((amount > 0 ? "+" : "") + value)
            }
        }
        switch log.action {
        case "sale.confirm", "sale.void":
            money("total")
            let count = quantity("restocked")
            if count > 0 { parts.append(chinese ? "\(count) 条轮胎已回库" : "\(count) restocked") }
        case "payment.record", "payment.reverse":
            if let method = text("paymentMethodName") ?? text("method"), number("amount") != nil { parts.append(method) }
            money("amount")
        case "container.receive": money("grandLanded")
        case "container.supplier.change":
            if case .object(let old) = log.data?["oldSupplier"], case .string(let before) = old["name"],
               case .object(let new) = log.data?["newSupplier"], case .string(let after) = new["name"] {
                parts.append("\(before) → \(after)")
            }
            money("affectedTotal")
        case "container.unreceive":
            let count = quantity("pulled")
            if count > 0 { parts.append(chinese ? "已移出 \(count) 条轮胎" : "\(count) removed from stock") }
        case "payable.pay": money("paidTotal")
        case "payable.reverse": money("amountReversed")
        case "inventory.adjust":
            append("sku")
            delta("delta")
            if let before = text("qtyBefore"), let after = text("qtyAfter") { parts.append("\(before) → \(after)") }
            append("note")
        case "inventory.adjust.batch":
            append("ref")
            if let count = text("skus") { parts.append(chinese ? "\(count) 个 SKU" : "\(count) SKUs") }
            delta("totalDelta")
            append("location")
            append("note")
        case "inventory.sku.purchasing-status":
            append("sku")
            if let before = text("previousStatus"), let after = text("purchasingStatus") { parts.append("\(before) → \(after)") }
        default: break
        }
        if parts.isEmpty, let method = text("method"), let path = text("path") {
            parts.append("\(method) \(path)")
        }
        append("reason")
        return parts.joined(separator: " · ")
    }
}

private struct ActivityFilter: Equatable {
    let action: String
    let session: UUID
}

struct ActivityNativeView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @State private var action = ""
    @StateObject private var pages = PagedListStore<AuditLog, ActivityFilter> { filter, page, size in
        try await ActivityAPI().list(action: filter.action, page: page, pageSize: size)
    }

    private var filter: ActivityFilter { .init(action: action.nilIfBlank ?? "", session: auth.sessionRevision) }

    var body: some View {
        Group {
            if auth.has("activity.view"), auth.has("sales.viewAll") {
                List {
                    Menu {
                        Button(i18n.shop("All actions", "全部操作")) { action = "" }
                        ForEach(ActivityEntry.actions, id: \.key) { item in
                            Button(i18n.shop(item.en, item.zh)) { action = item.key }
                        }
                    } label: {
                        let selected = ActivityEntry.actions.first { $0.key == action }
                        let title = selected.map { i18n.shop($0.en, $0.zh) } ?? action.nilIfBlank ?? i18n.shop("All actions", "全部操作")
                        Label(title, systemImage: "line.3.horizontal.decrease.circle")
                    }
                    if pages.scope == filter {
                        ForEach(pages.items) { log in
                            let entry = ActivityEntry(log: log)
                            if let route = entry.destination(has: { auth.has($0) }) {
                                NavigationLink(value: route) { row(entry) }
                            } else {
                                row(entry)
                            }
                        }
                        if pages.items.isEmpty, pages.latestPage != nil, !pages.loading {
                            EmptyStateView(text: i18n.t("activity.empty"))
                        }
                        PagedListFooter(store: pages)
                    } else { ProgressView() }
                }
                .listStyle(.plain)
                .searchable(text: $action, prompt: Text(i18n.shop("Search action", "搜索操作")))
                .refreshable { await pages.reload(scope: filter) }
                .task(id: filter) { [filter] in
                    let typed = !filter.action.isEmpty && !ActivityEntry.actions.contains { $0.key == filter.action }
                    await pages.reload(scope: filter, debounce: typed)
                }
            } else {
                EmptyStateView(text: i18n.shop("Access denied", "无权访问"))
            }
        }
    }

    private func row(_ entry: ActivityEntry) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text(entry.label.map { i18n.shop($0.en, $0.zh) } ?? entry.log.action)
                .font(.headline).foregroundStyle(entry.reversal ? Theme.danger : Theme.text)
            Text([entry.log.user?.fullName ?? i18n.t("activity.system"), AppFormat.dateTime(entry.log.createdAt)]
                .joined(separator: " · ")).font(.subheadline)
            let summary = entry.summary(chinese: i18n.language == .zh)
            if !summary.isEmpty { Text(summary).font(.subheadline) }
            Text(entry.record).font(.caption).foregroundStyle(Theme.muted)
        }.padding(.vertical, Theme.Space.xs)
    }
}

// Approvals, Users, Roles, and API Keys now have full action flows in AdminScreens.swift.
