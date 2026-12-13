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

struct DashboardNativeView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @EnvironmentObject private var navigation: AppNavigationModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var textSize
    @StateObject private var store: DashboardStore
    @State private var months = 1

    init(loader: @escaping DashboardStore.Loader = { try await DashboardAPI().summary(months: $0) }) {
        _store = StateObject(wrappedValue: DashboardStore(loader: loader))
    }

    private var rankingsAreCurrent: Bool { store.snapshot?.months == months }

    var body: some View {
        Group {
            if let snapshot = store.snapshot {
                ScrollView {
                    dashboard(snapshot.summary)
                }
                .refreshable { await store.load(months: months, ifIdle: true) }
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
                    metric("money", icon: "banknote", title: "dashboard.openAR",
                           detail: i18n.t("dashboard.unpaid", ["n": summary.openAR.invoiceCount.formatted()]),
                           value: AppFormat.money(summary.openAR.total), color: summary.openAR.total > 0 ? Theme.warning : Theme.text)
                    Divider()
                    metric("sales", icon: "doc.text", title: "dashboard.openQuotes",
                           detail: i18n.t("dashboard.awaitingConfirm"), value: summary.openQuotes.formatted())
                    Divider()
                    metric("sales", icon: "checkmark.seal", title: "dashboard.paidInvoices",
                           detail: i18n.t("dashboard.lifetime"), value: summary.paidInvoiceCount.formatted())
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
                           color: summary.atRiskCount > 0 ? Theme.danger : Theme.text)
                }
                lowStockSection(summary.lowStock)
                purchaseContractsSection(summary.purchaseContracts)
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

    private func metric(_ destination: String, icon: String, title: String, detail: String, value: String, color: Color = Theme.text) -> some View {
        let stacked = textSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Space.xs))
            : AnyLayout(HStackLayout(spacing: Theme.Space.sm))
        return shortcut(destination) { enabled in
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
    private func shortcut<Content: View>(_ key: String, @ViewBuilder content: (Bool) -> Content) -> some View {
        if DestinationRegistry.isVisible(key, auth: auth) {
            Button { navigation.selectDestination(key) } label: { content(true) }
                .buttonStyle(.plain)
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
        Picker(i18n.t("dashboard.topSellerPeriod"), selection: $months) {
            ForEach([1, 3, 6, 12], id: \.self) { period in
                Text(i18n.t(period == 12 ? "dashboard.period.1y" : "dashboard.period.\(period)m")).tag(period)
            }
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

            periodPicker.adaptivePickerStyle()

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

private struct InventoryExportSheet: View {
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

                    if warehouses.count > 1 {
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
                location: location.nilIfBlank
            )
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
    let location: String?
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

    convenience init(forQuote: Bool, client: APIClient) {
        self.init(forQuote: forQuote) { request, page, pageSize in
            try await InventoryAPI(client: client).listSkus(
                q: request.q,
                category: request.category,
                position: request.position,
                brand: request.brand,
                sortBy: request.sortBy,
                sortOrder: request.sortOrder,
                inStock: request.inStock,
                location: request.location,
                page: page,
                pageSize: pageSize
            )
        }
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
            totals = serverTotals ?? loadedTotals(location: scope.location)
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

    private func loadedTotals(location selectedWarehouse: String?) -> InventoryTotals {
        // One pass over `items`, and one pass over each SKU's inventory rows:
        // on-hand feeds three of the four totals, so it is resolved once per SKU
        // rather than recomputed for units, cost value, and retail value.
        var units = 0
        var reserved = 0
        var costValue = 0.0
        var retailValue = 0.0

        for sku in items {
            let skuOnHand: Int
            if let selectedWarehouse {
                let row = sku.inventory.first { $0.location == selectedWarehouse }
                skuOnHand = row?.qtyOnHand ?? 0
                reserved += row?.qtyReserved ?? 0
            } else {
                var allOnHand = 0
                for row in sku.inventory {
                    allOnHand += row.qtyOnHand
                    reserved += row.qtyReserved
                }
                skuOnHand = allOnHand
            }

            units += skuOnHand
            costValue += Double(skuOnHand) * (Double(sku.priceCost) ?? 0)
            retailValue += Double(skuOnHand) * (Double(sku.priceRetail) ?? 0)
        }

        return InventoryTotals(
            skus: items.count,
            units: units,
            reserved: reserved,
            available: units - reserved,
            costValue: costValue,
            retailValue: retailValue,
            location: selectedWarehouse
        )
    }
}

struct InventoryListNativeView: View {
    var selectForQuote = false
    var dismissAfterSelection = true

    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @EnvironmentObject private var navigation: AppNavigationModel
    @EnvironmentObject private var quote: QuoteStore

    @StateObject private var store: InventoryListStore
    private let client: APIClient
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.scrollListControls) private var scrollControls

    init(selectForQuote: Bool = false, dismissAfterSelection: Bool = true, client: APIClient = .shared) {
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
    @State private var selectingRows = false
    @State private var selectedSkuIDs: Set<String> = []
    @State private var showingExportOptions = false
    @State private var scrollSkuID: String?
    @State private var inventoryDetailRevision = 0

    private var selectedLocation: String {
        selectForQuote ? quote.location : location
    }

    private var items: [TireSku] { store.items }
    private var total: Int { store.total }
    private var hasLoaded: Bool { store.latestPage != nil }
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
        InventoryListRequest(
            q: q.nilIfBlank,
            category: category.nilIfBlank,
            position: position.nilIfBlank,
            brand: brand.nilIfBlank,
            sortBy: sortBy.nilIfBlank,
            sortOrder: sortBy.isEmpty ? nil : sortOrder,
            inStock: showZeroStock ? nil : true,
            location: selectedLocation.nilIfBlank
        )
    }

    private var readyRequest: InventoryListRequest? {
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
        GeometryReader { proxy in
            let usesSplit = !selectForQuote && BrowsingWorkspaceLayout.usesSplitView(
                width: proxy.size.width,
                horizontalSizeClass: horizontalSizeClass,
                textSize: textSize
            )

            Group {
                if usesSplit {
                    BrowsingWorkspaceColumns(width: proxy.size.width) {
                        inventoryListPane(usesSplitView: true)
                    } detail: {
                        selectedInventoryDetail
                    }
                } else {
                    inventoryListPane(usesSplitView: false)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .background(Theme.background)
        .task { if warehouses.isEmpty { await loadWarehouses() } }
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
        .debugLayoutProbe("InventoryScreen")
        .toolbar {
            if !selectForQuote {
                if selectingRows {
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
        .sheet(isPresented: $showingExportOptions) {
            InventoryExportSheet(configuration: exportConfiguration, warehouses: warehouses)
        }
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
        return AdaptiveFilterList {
            VStack(spacing: 0) {
                filters
                if scrollControls, hasLoaded, !items.isEmpty || store.hasMore {
                    inventoryTotal
                }
            }
        } rows: {
            if let errorMessage, items.isEmpty {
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
        .refreshable {
            guard warehouseLookupFinished, readyRequest != nil else { return }
            await reload()
            // A changed candidate set starts its own task.
            if selectForQuote, request == priceRequest { await priceHistory.load(request) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var selectedInventoryDetail: some View {
        if let id = navigation.selectedInventoryID {
            SkuLookupNativeView(idOrSku: id, initialLocation: selectedLocation.nilIfBlank)
                .id("\(id)-\(inventoryDetailRevision)")
        } else {
            BrowsingSelectionPrompt(
                title: "Select a tire",
                message: "Choose a SKU to review stock by warehouse, pricing, and product actions.",
                systemImage: "circle.grid.3x3"
            )
        }
    }

    private var inventoryActions: some View {
        Group {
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
            Button {
                showingExportOptions = true
            } label: {
                Label(i18n.t("common.export"), systemImage: "square.and.arrow.up")
            }
            .disabled(!hasLoaded || store.scope != currentRequest)
            Button {
                selectingRows = true
            } label: {
                Label(i18n.t("common.select"), systemImage: "checkmark.circle")
            }
        }
    }

    private var inventoryTotal: some View {
        Group {
            if let summary = store.quoteAvailability {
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
                        InventoryLedgerMetric(
                            label: i18n.t("inventory.costValue"),
                            value: AppFormat.money(totals.costValue)
                        )

                        Divider()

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
        ForEach(items) { sku in
            skuRow(sku, usesSplitView: usesSplitView, priceRequest: request)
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
    private func skuRow(_ sku: TireSku, usesSplitView: Bool, priceRequest: SalePriceRequest) -> some View {
        if selectForQuote {
            let canAdd = canAddToQuote(sku)
            VStack(alignment: .leading, spacing: Theme.Space.sm) {
                InventorySkuRow(
                    sku: sku,
                    location: selectedLocation.nilIfBlank,
                    showsUnitCost: false,
                    showsAvailableQuantity: true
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

                    InventorySkuRow(sku: sku, location: selectedLocation.nilIfBlank)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selectedSkuIDs.contains(sku.id) ? .isSelected : [])
        } else if usesSplitView {
            Button {
                navigation.rememberInventoryItem(sku.id)
            } label: {
                InventorySkuRow(sku: sku, location: selectedLocation.nilIfBlank)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(navigation.selectedInventoryID == sku.id ? .isSelected : [])
        } else {
            NavigationLink {
                SkuDetailNativeView(sku: sku, initialLocation: selectedLocation.nilIfBlank)
            } label: {
                InventorySkuRow(sku: sku, location: selectedLocation.nilIfBlank)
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

            warehouseFilter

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
        } else if textSize.isAccessibilitySize && !selectForQuote {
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
        } else if selectForQuote {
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

    private var filterMenu: some View {
        Menu {
            Section("Category") {
                ForEach(TireFilterOptions.categories) { option in
                    Button {
                        updateFilter($category, option.value)
                    } label: {
                        menuLabel(i18n.t(option.labelKey), selected: category == option.value)
                    }
                }
            }

            Section("Position") {
                ForEach(TireFilterOptions.positions) { option in
                    Button {
                        updateFilter($position, option.value)
                    } label: {
                        menuLabel(i18n.t(option.labelKey), selected: position == option.value)
                    }
                }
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
                ForEach(InventoryLabels.sortOptions) { option in
                    Button {
                        updateSort(option.id)
                    } label: {
                        menuLabel(option.id == "priceFleet" ? i18n.t("sku.fleetPrice") : option.label, selected: sortBy == option.id)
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
        showZeroStock = false
    }

    private func availableToAdd(_ sku: TireSku) -> Int {
        let inCart = quote.lines.reduce(into: 0) { count, line in
            if line.itemType == "SKU" && line.itemId == sku.id { count += line.qty }
        }
        return max(0, InventoryAvailability.quantity(for: sku, location: selectedLocation.nilIfBlank) - inCart)
    }

    private func canAddToQuote(_ sku: TireSku) -> Bool {
        auth.has("sales.manage") && selectedLocation.nilIfBlank != nil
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
            let active = try await WarehousesAPI(client: client).list(activeOnly: true)
            guard !Task.isCancelled else { return }
            warehouses = active
            if selectForQuote {
                if quote.location.nilIfBlank == nil {
                    quote.setLocation(defaultSaleLocation())
                }
            } else if !didChooseInitialLocation {
                location = defaultInventoryLocation()
                didChooseInitialLocation = true
            }
        } catch {
            guard !Task.isCancelled else { return }
            warehouses = []
            warehouseError = (error as? LocalizedError)?.errorDescription ?? "Could not load warehouses."
        }
        warehouseLookupFinished = true
    }

    private func defaultInventoryLocation() -> String {
        warehouses.first(where: { $0.code == "MAIN" })?.code
            ?? warehouses.first(where: \.isDefault)?.code
            ?? warehouses.first?.code
            ?? ""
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
            let cost = selectedInventory.map { AppFormat.money($0.unitCost) } ?? "—"
            return showsUnitCost
                ? "\(location) · \(i18n.t("inventory.unitCost", ["cost": cost]))"
                : location
        }

        let rows = sku.inventory
            .sorted { $0.location < $1.location }
            .map { row in
                showsUnitCost
                    ? "\(row.location) \(row.qtyOnHand) · \(AppFormat.money(row.unitCost)) cost"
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

            Text("\(InventoryLabels.label(sku.category, in: TireFilterOptions.categories, using: i18n)) · \(InventoryLabels.label(sku.position, in: TireFilterOptions.positions, using: i18n))")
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
    var body: some View {
        InventoryListNativeView()
    }
}

private struct SalesSortOption: Identifiable {
    let id: String
    let label: String
}

private enum SalesDateRange: String, CaseIterable, Identifiable {
    case all
    case today
    case yesterday
    case threeDays = "3days"
    case week
    case month
    case year
    case custom

    var id: String { rawValue }

    var followsCalendarDay: Bool { self != .all && self != .custom }

    /// The quick time-range chips on the sales list, matching the mobile app's
    /// All / Today / 7 days / 30 days presets.
    static let chipRanges: [SalesDateRange] = [.all, .today, .week, .month]

    var label: String {
        switch self {
        case .all: return "All dates"
        case .today: return "Today"
        case .yesterday: return "Yesterday"
        case .threeDays: return "Last 3 days"
        case .week: return "7 days"
        case .month: return "30 days"
        case .year: return "This year"
        case .custom: return "Custom range"
        }
    }

    private static let isoFormatter = ISO8601DateFormatter()

    func params() -> (from: String?, to: String?) {
        guard self != .all else { return (nil, nil) }

        let calendar = ShopClock.calendar
        let now = Date()
        let startToday = calendar.startOfDay(for: now)
        let startTomorrow = calendar.date(byAdding: .day, value: 1, to: startToday) ?? startToday

        func iso(_ date: Date) -> String {
            Self.isoFormatter.string(from: date)
        }

        switch self {
        case .all, .custom:
            return (nil, nil)
        case .today:
            return (iso(startToday), iso(startTomorrow))
        case .yesterday:
            let startYesterday = calendar.date(byAdding: .day, value: -1, to: startToday) ?? startToday
            return (iso(startYesterday), iso(startToday))
        case .threeDays:
            let start = calendar.date(byAdding: .day, value: -2, to: startToday) ?? startToday
            return (iso(start), iso(startTomorrow))
        case .week:
            // Rolling 7 days, matching the mobile sales list chips.
            let start = calendar.date(byAdding: .day, value: -6, to: startToday) ?? startToday
            return (iso(start), iso(startTomorrow))
        case .month:
            // Rolling 30 days, matching the mobile sales list chips.
            let start = calendar.date(byAdding: .day, value: -29, to: startToday) ?? startToday
            return (iso(start), iso(startTomorrow))
        case .year:
            let components = calendar.dateComponents([.year], from: now)
            let start = calendar.date(from: components) ?? startToday
            return (iso(start), iso(startTomorrow))
        }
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

private struct BestSellerRequestKey: Hashable {
    let months: Int?
    let from: String?
    let to: String?
    let location: String?
    let sortBy: String
    let sortOrder: String
}

/// Re-runs the report task when either the request inputs change or the
/// warehouse fetch settles (the default scope is decided only then).
private struct BestSellersLoadGate: Hashable {
    let request: BestSellerRequestKey
    let warehousesResolved: Bool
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
    @State private var data: BestSellersResponse?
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

    private var requestKey: BestSellerRequestKey {
        BestSellerRequestKey(
            months: usesCustomRange ? nil : months,
            from: usesCustomRange ? fromDay : nil,
            to: usesCustomRange ? toDay : nil,
            location: selectedWarehouse,
            sortBy: sortBy,
            sortOrder: sortOrder
        )
    }

    var body: some View {
        List {
            controls
                .buttonStyle(.borderless)
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Theme.background)

            if invalidRange {
                EmptyStateView(text: i18n.t("bestSellers.rangeInvalid"))
            } else if let data {
                if data.items.isEmpty {
                    EmptyStateView(text: i18n.t("bestSellers.empty"))
                } else {
                    BestSellersSummaryFooter(summary: data.summary)
                        .listRowInsets(EdgeInsets())
                    ForEach(Array(data.items.enumerated()), id: \.element.id) { index, row in
                        NavigationLink(value: AppRoute.skuDetail(row.id)) {
                            BestSellerNativeRow(rank: index + 1, row: row)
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
            guard !invalidRange, warehousesResolved || userPickedWarehouse else { return }
            await load()
        }
        .task(id: BestSellersLoadGate(request: requestKey, warehousesResolved: warehousesResolved)) {
            guard !invalidRange else { return }
            // Wait for the warehouse fetch to resolve the default scope (the
            // route pin bypasses the wait: its scope is already decided).
            guard warehousesResolved || userPickedWarehouse else { return }
            await load()
        }
        .task {
            await loadWarehouses()
        }
        .sheet(item: $exportFile) { file in
            InventoryExportShareSheet(url: file.url)
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            HStack(spacing: Theme.Space.sm) {
                Picker(i18n.t("bestSellers.periodLabel"), selection: $months) {
                    ForEach(Self.periods, id: \.self) { period in
                        Text(i18n.t(period == 12 ? "dashboard.period.1y" : "dashboard.period.\(period)m"))
                            .tag(period)
                    }
                }
                .adaptivePickerStyle()
                .disabled(usesCustomRange)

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

            warehouseMenu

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
                ForEach(Self.sortOptions) { option in
                    Button {
                        if sortBy == option.id {
                            sortOrder = sortOrder == "asc" ? "desc" : "asc"
                        } else {
                            sortBy = option.id
                            sortOrder = "desc"
                        }
                    } label: {
                        if sortBy == option.id {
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
            Label(i18n.t("bestSellers.sort"), systemImage: sortOrder == "asc" ? "arrow.up.arrow.down.circle" : "arrow.down.arrow.up.circle")
                .font(.caption.weight(.semibold))
        }
        .buttonStyle(.bordered)
    }

    @MainActor
    private func load() async {
        let key = requestKey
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
            data = response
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
            guard !Task.isCancelled else { return }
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
            // Degrade to the combined all-warehouse view.
            warehouses = []
            warehousesFailed = true
            warehousesResolved = true
        }
    }

    @MainActor
    private func export() async {
        guard let period = data?.period else { return }
        let key = requestKey
        exporting = true
        exportError = nil
        defer { exporting = false }

        do {
            let fileName = "best-sellers-\(selectedWarehouse ?? "ALL")-\(period.from ?? "all")_\(period.to).xlsx"
            let url = try await SalesAPI().exportBestSellers(
                months: key.months,
                from: key.from,
                to: key.to,
                location: key.location,
                sortBy: key.sortBy,
                sortOrder: key.sortOrder,
                fileName: fileName
            )
            guard key == requestKey else { return }
            exportFile = InventoryExportFile(url: url)
        } catch {
            exportError = (error as? LocalizedError)?.errorDescription
                ?? i18n.t("inventory.exportFailedBody")
        }
    }
}

private struct BestSellerNativeRow: View {
    @EnvironmentObject private var i18n: I18nStore

    let rank: Int
    let row: BestSellerRow

    private var profit: Double {
        Double(row.grossProfit) ?? 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            AdaptiveStack(alignment: .firstTextBaseline, spacing: Theme.Space.xs) {
                Text("#\(rank)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Theme.muted)

                Text([row.size, row.model, row.position, row.brand].filter { !$0.isEmpty }.joined(separator: " · "))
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
                BestSellerMetric(
                    label: i18n.t("bestSellers.col.grossProfit"),
                    value: AppFormat.money(row.grossProfit),
                    color: profit < 0 ? Theme.danger : Theme.success
                )
                BestSellerMetric(
                    label: i18n.t("bestSellers.col.margin"),
                    value: row.margin.map { "\($0.formatted())%" } ?? "—"
                )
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

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Space.sm) {
                summaryItem(i18n.t("bestSellers.total", ["n": summary.skuCount]), "\(summary.qty)")
                summaryItem(i18n.t("bestSellers.col.sales"), "\(summary.saleCount)")
                summaryItem(i18n.t("bestSellers.col.revenue"), AppFormat.money(summary.revenue))
                summaryItem(
                    i18n.t("bestSellers.col.grossProfit"),
                    AppFormat.money(summary.grossProfit),
                    color: (Double(summary.grossProfit) ?? 0) < 0 ? Theme.danger : Theme.success
                )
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
    @EnvironmentObject private var i18n: I18nStore
    @EnvironmentObject private var navigation: AppNavigationModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.scrollListControls) private var scrollControls

    private let pageSize = 50

    @State private var selectedView: SalesViewTab
    private let initialBestSellerMonths: Int
    /// Warehouse pin from the route: nil = default selection, "" = combined
    /// all-warehouses view, otherwise a specific code.
    private let initialBestSellerWarehouse: String?

    @State private var q = ""
    @State private var status = ""
    @State private var fulfillment: SaleFulfillment?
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

    init(showBestSellers: Bool = false, initialBestSellerMonths: Int = 3, initialBestSellerWarehouse: String? = nil) {
        _selectedView = State(initialValue: showBestSellers ? .bestSellers : .sales)
        self.initialBestSellerMonths = initialBestSellerMonths
        self.initialBestSellerWarehouse = initialBestSellerWarehouse
    }

    private var hasActiveFilters: Bool {
        !status.isEmpty || fulfillment != nil || !paymentMethodIds.isEmpty || range != .all || !sortBy.isEmpty
    }

    private var activeFilterCount: Int {
        [
            status.isEmpty ? nil : status,
            fulfillment?.rawValue,
            paymentMethodIds.isEmpty ? nil : "paymentMethods",
            range == .all ? nil : range.rawValue,
            sortBy.isEmpty ? nil : sortBy
        ].compactMap { $0 }.count
    }

    private var activeSummary: String? {
        var parts: [String] = []
        if !status.isEmpty { parts.append(SalesLabels.status(status)) }
        if let fulfillment { parts.append(i18n.t("sales.fulfillment.\(fulfillment.rawValue)")) }
        let selectedMethods = paymentMethods.filter { paymentMethodIds.contains($0.id) }.map(\.name)
        if !selectedMethods.isEmpty { parts.append(selectedMethods.joined(separator: " + ")) }
        if range == .custom {
            parts.append("\(dateParams.from ?? "") – \(dateParams.to ?? "")")
        } else if range != .all {
            parts.append(range.label)
        }
        if !sortBy.isEmpty { parts.append("\(SalesLabels.sort(sortBy)) \(sortOrder.uppercased())") }
        return parts.isEmpty ? nil : parts.joined(separator: " - ")
    }

    private var exportRequest: SalesExportRequest {
        SalesExportRequest(
            q: q.nilIfBlank, status: status.nilIfBlank, fulfillment: fulfillment,
            paymentMethodIds: paymentMethodIds.sorted(), from: dateParams.from, to: dateParams.to,
            sortBy: sortBy.nilIfBlank, sortOrder: sortBy.isEmpty ? nil : sortOrder
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker(i18n.t("salesList.viewLabel"), selection: $selectedView) {
                Text(i18n.t("salesList.tab.sales")).tag(SalesViewTab.sales)
                Text(i18n.t("salesList.tab.bestSellers")).tag(SalesViewTab.bestSellers)
            }
            .adaptivePickerStyle()
            .padding(.horizontal, Theme.Space.lg)
            .padding(.vertical, Theme.Space.sm)
            .background(Theme.background)

            if selectedView == .bestSellers {
                BestSellersNativeView(initialMonths: initialBestSellerMonths, initialWarehouse: initialBestSellerWarehouse)
            } else {
                GeometryReader { proxy in
                    let usesSplit = BrowsingWorkspaceLayout.usesSplitView(
                        width: proxy.size.width,
                        horizontalSizeClass: horizontalSizeClass,
                        textSize: textSize
                    )

                    Group {
                        if usesSplit {
                            BrowsingWorkspaceColumns(width: proxy.size.width) {
                                salesListPane(usesSplitView: true)
                            } detail: {
                                selectedSaleDetail
                            }
                        } else {
                            salesListPane(usesSplitView: false)
                        }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.background)
        .task { await loadPaymentMethods() }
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
        .sheet(isPresented: $showingCustomDates) { customDatesSheet }
        .sheet(item: $exportFile) { file in
            InventoryExportShareSheet(url: file.url)
        }
        .onReceive(NotificationCenter.default.publisher(for: .browsingRecordDidChange)) { note in
            guard let change = note.object as? BrowsingRecordChange, change.kind == .sale else { return }
            if change.deleted {
                navigation.clearSale(ifSelected: change.id)
            } else if navigation.selectedSaleID == change.id {
                saleDetailRevision &+= 1
            }
            Task { await load() }
        }
    }

    private func salesListPane(usesSplitView: Bool) -> some View {
        AdaptiveFilterList {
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
        .refreshable { await load() }
        .debugLayoutProbe("SalesContent")
    }

    @ViewBuilder
    private var selectedSaleDetail: some View {
        if let id = navigation.selectedSaleID {
            SaleDetailNativeView(id: id)
                .id("\(id)-\(saleDetailRevision)")
        } else {
            BrowsingSelectionPrompt(
                title: "Select a sale",
                message: "Choose a sale to review its lines, invoice, payments, and actions.",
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
            if usesSplitView {
                Button {
                    navigation.rememberSale(sale.id)
                } label: {
                    saleRow(sale)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(
                    navigation.selectedSaleID == sale.id
                        ? Theme.primary.opacity(0.12)
                        : Theme.background
                )
                .accessibilityAddTraits(navigation.selectedSaleID == sale.id ? .isSelected : [])
            } else {
                NavigationLink(value: AppRoute.saleDetail(sale.id)) {
                    saleRow(sale)
                }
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

    private func saleRow(_ sale: SaleListItem) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            AdaptiveStack(alignment: .firstTextBaseline, spacing: Theme.Space.xs) {
                Text(invoiceLabel(sale))
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(AppFormat.dateTime(sale.createdAt))
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
            }

            AdaptiveStack(alignment: .firstTextBaseline, spacing: Theme.Space.xs) {
                Text(sale.customer.name)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(AppFormat.money(sale.total))
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(Theme.text)
                    .layoutPriority(1)
            }

            AdaptiveStack {
                SalesStatusBadge(status: sale.status)
                SalesPaymentMethodBadge(methods: displayedPaymentMethods(sale))
            }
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

    private func displayedPaymentMethods(_ sale: SaleListItem) -> [String] {
        guard (Double(sale.invoice?.paidTotal ?? "") ?? 0) > 0 else { return [] }
        return sale.paymentMethods
    }

    private var salesHeader: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            HStack(spacing: Theme.Space.sm) {
                searchBar
                filterMenu
            }

            HStack(spacing: Theme.Space.sm) {
                fulfillmentChips
                Button {
                    Task { await exportSales() }
                } label: {
                    if exporting {
                        ProgressView()
                    } else {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
                .frame(minWidth: 44, minHeight: 44)
                .disabled(exporting || loading || !hasLoaded)
                .accessibilityLabel(i18n.t("common.export"))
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

    private var rangeChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Space.xs) {
                ForEach(SalesDateRange.chipRanges) { option in
                    let active = range == option
                    Button {
                        updateRange(option)
                    } label: {
                        Text(i18n.t("sales.range.\(option.rawValue)"))
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, Theme.Space.md)
                            .padding(.vertical, 6)
                            .background(active ? Theme.primary : Theme.card)
                            .foregroundStyle(active ? Theme.primaryText : Theme.text)
                            .clipShape(Capsule())
                            .overlay(
                                Capsule().stroke(active ? Theme.primary : Theme.border)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private var fulfillmentChips: some View {
        if textSize.isAccessibilitySize {
            Menu {
                ForEach([nil, SaleFulfillment.pickup, .delivery, .freight], id: \.self) { method in
                    Button {
                        updateFulfillment(method)
                    } label: {
                        Text(i18n.t("sales.fulfillment.\(method?.rawValue ?? "ALL")"))
                        if fulfillment == method { Image(systemName: "checkmark") }
                    }
                }
            } label: {
                HStack {
                    Text(i18n.t("sales.fulfillment.\(fulfillment?.rawValue ?? "ALL")"))
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "chevron.down")
                }
                .font(.caption.weight(.semibold))
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.primary)
        } else {
            fulfillmentOptions
        }
    }

    private var fulfillmentOptions: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Space.xs) {
                ForEach([nil, SaleFulfillment.pickup, .delivery, .freight], id: \.self) { method in
                    let active = fulfillment == method
                    Button {
                        updateFulfillment(method)
                    } label: {
                        Text(i18n.t("sales.fulfillment.\(method?.rawValue ?? "ALL")"))
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, Theme.Space.md)
                            .padding(.vertical, 6)
                            .background(active ? (method?.badgeForeground ?? Theme.primary) : (method?.badgeBackground ?? Theme.card))
                            .foregroundStyle(active ? (method == nil ? Theme.primaryText : Theme.card) : (method?.badgeForeground ?? Theme.text))
                            .clipShape(Capsule())
                            .overlay(Capsule().stroke(active ? (method?.badgeForeground ?? Theme.primary) : (method?.badgeBorder ?? Theme.border)))
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }
            .padding(.vertical, 2)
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
                        menuLabel(option.label, selected: range == option)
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

    private func summaryFooter(_ summary: SalesSummary) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Space.sm) {
                summaryPill(title: "Sales", value: "\(summary.count)")
                summaryPill(title: "Tires", value: "\(summary.tireQty)")
                summaryPill(title: "Tax", value: AppFormat.money(summary.taxAmount))
                summaryPill(
                    title: "Gross profit",
                    value: AppFormat.money(summary.grossProfit),
                    valueColor: (Double(summary.grossProfit) ?? 0) < 0 ? Theme.danger : Theme.success
                )
                summaryPill(title: "Total", value: AppFormat.money(summary.total))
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
        reloadForChangedFilters()
    }

    private func updateSortOrder(_ value: String) {
        guard sortOrder != value else { return }
        sortOrder = value
        reloadForChangedFilters()
    }

    private func resetFilters(includeSearch: Bool) {
        if includeSearch {
            q = ""
        }
        status = ""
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
    private func invalidateFilteredResults() {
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

    private func reloadForChangedFilters() {
        searchTask?.cancel()
        invalidateFilteredResults()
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
    private func exportSales() async {
        guard !exporting else { return }
        let requested = exportRequest
        exporting = true
        exportError = nil
        defer { exporting = false }
        do {
            let url = try await SalesAPI().export(requested)
            let file = InventoryExportFile(url: url)
            guard requested == exportRequest, !Task.isCancelled else { return }
            exportFile = file
        } catch {
            guard requested == exportRequest, !Task.isCancelled else { return }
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
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var textSize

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
        GeometryReader { proxy in
            let usesSplit = BrowsingWorkspaceLayout.usesSplitView(
                width: proxy.size.width,
                horizontalSizeClass: horizontalSizeClass,
                textSize: textSize
            )

            Group {
                if usesSplit {
                    BrowsingWorkspaceColumns(width: proxy.size.width) {
                        customerListPane(usesSplitView: true)
                    } detail: {
                        selectedCustomerDetail
                    }
                } else {
                    customerListPane(usesSplitView: false)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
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
        AdaptiveFilterList {
            BrowsingSearchField(prompt: "Search name, company, phone…", query: $q)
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
        .refreshable { await load() }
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
                title: "Select a customer",
                message: "Choose a customer to review profile, account, sales, and relationship history.",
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
        AdaptiveFilterList {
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
        .refreshable { await load() }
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
    @State private var status = ""
    @StateObject private var returnPages = PagedListStore<ReturnRecord, String> { status, page, size in
        try await ReturnsAPI().list(status: status.nilIfBlank, page: page, pageSize: size)
    }

    var body: some View {
        AdaptiveFilterList {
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
        .refreshable { await load() }
        .task(id: status) {
            await load()
        }
    }

    private var statusFilter: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Space.sm) {
                ForEach(ReturnLabels.statuses, id: \.0) { option in
                    CompactFilterChip(title: option.1, selected: status == option.0) {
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
        return [
            ReturnLabels.status(record.status),
            customer,
            AppFormat.dateTime(record.createdAt)
        ].joined(separator: " - ")
    }

    @MainActor
    private func load() async {
        await returnPages.reload(scope: status)
    }
}

struct ReturnDetailNativeView: View {
    @EnvironmentObject private var auth: AuthStore

    let id: String

    @State private var record: ReturnRecord?
    @State private var loading = false
    @State private var errorMessage: String?
    @State private var showVoidPrompt = false
    @State private var voidReason = ""
    @State private var voiding = false

    private var canVoid: Bool {
        auth.has("returns.void") && record?.status == "POSTED"
    }

    var body: some View {
        Group {
            if loading && record == nil {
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
                    .disabled(voiding)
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
        .task {
            if record == nil { await load() }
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

            Section("Refund") {
                RowLine(title: "Subtotal", trailing: AppFormat.money(record.refundSubtotal))
                RowLine(title: "Tax", trailing: AppFormat.money(record.refundTax))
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
            return "\(sku.brand) \(sku.model) \(sku.size)"
        }
        return line.skuId
    }

    @MainActor
    private func load() async {
        loading = true
        errorMessage = nil
        do {
            record = try await ReturnsAPI().get(id: id)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load return."
        }
        loading = false
    }

    @MainActor
    private func voidReturn() async {
        guard record?.status == "POSTED" else { return }
        voiding = true
        errorMessage = nil
        do {
            record = try await ReturnsAPI().void(id: id, reason: voidReason.nilIfBlank)
            voidReason = ""
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not void return."
        }
        voiding = false
    }
}

struct InventoryCountsListNativeView: View {
    @EnvironmentObject private var i18n: I18nStore

    var body: some View {
        AsyncContentView(load: { try await InventoryCountsAPI().list(pageSize: 50) }) { page in
            List(page.items) { count in
                NavigationLink(value: AppRoute.inventoryCountDetail(count.id)) {
                    RowLine(
                        title: count.ref ?? "Inventory count",
                        subtitle: "\(count.status) - \(count.location)",
                        trailing: "\(count.count.lines) lines"
                    )
                }
            }
            .listStyle(.plain)
            .overlay {
                if page.items.isEmpty {
                    EmptyStateView(text: i18n.t("inventoryCount.empty"))
                        .allowsHitTesting(false)
                }
            }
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
            Picker(i18n.t("nav.purchasing"), selection: $tab) {
                ForEach(PurchasingTab.allCases) { tab in
                    Text(tabTitle(tab)).tag(tab)
                }
            }
            .adaptivePickerStyle(compact: true)
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity)
            .padding(.horizontal, Theme.Space.lg)
            .padding(.vertical, height == .compact ? 0 : Theme.Space.sm)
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
        case .purchaseOrders: i18n.t("purchasing.purchaseOrders")
        case .containers: i18n.t("purchasing.containers")
        case .incoming: i18n.t("purchasing.incoming")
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

    private let pageSize = 100

    @State private var mode: IncomingInventoryViewMode = .purchaseOrder
    @State private var purchaseOrderItems: [IncomingInventoryLine] = []
    @State private var combinedItems: [IncomingInventoryCombined] = []
    @State private var nextPage = 1
    @State private var total = 0
    @State private var loading = false
    @State private var loadingMore = false
    @State private var errorMessage: String?
    @State private var requestGeneration = 0

    private var itemCount: Int {
        mode == .purchaseOrder ? purchaseOrderItems.count : combinedItems.count
    }

    private var canLoadMore: Bool {
        itemCount < total
    }

    var body: some View {
        AdaptiveFilterList {
            Picker(i18n.t("purchasing.incomingView"), selection: $mode) {
                Text(i18n.t("purchasing.po.byContainer")).tag(IncomingInventoryViewMode.purchaseOrder)
                Text(i18n.t("purchasing.viewCombined")).tag(IncomingInventoryViewMode.combined)
            }
            .adaptivePickerStyle()
            .padding(.horizontal, Theme.Space.lg)
            .padding(.bottom, Theme.Space.sm)
            .background(Theme.background)
        } rows: {
            if loading && itemCount == 0 {
                LoadingView(label: i18n.t("common.loading"))
            } else if let errorMessage, itemCount == 0 {
                RetryView(message: errorMessage) { Task { await reload() } }
            } else if itemCount == 0 {
                EmptyStateView(text: i18n.t("purchasing.noIncoming"))
            } else if mode == .purchaseOrder {
                purchaseOrderList
            } else {
                combinedList
            }
            loadMoreFooter
        }
        .refreshable { await reload() }
        .task(id: mode) {
            await reload()
        }
    }

    private var purchaseOrderList: some View {
        ForEach(purchaseOrderItems) { item in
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
            .onAppear { loadMoreIfNeeded(currentId: item.id) }
            if let order = item.container.purchaseOrder {
                NavigationLink(value: AppRoute.purchaseOrderDetail(order.id)) {
                    RowLine(title: i18n.t("purchasing.po.currentOrder"), trailing: order.ref)
                }
                .font(.caption)
            }
        }
    }

    private var combinedList: some View {
        ForEach(combinedItems) { item in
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
            .onAppear { loadMoreIfNeeded(currentId: item.id) }
        }
    }

    @ViewBuilder
    private var loadMoreFooter: some View {
        if loadingMore {
            HStack(spacing: Theme.Space.sm) {
                ProgressView()
                Text(i18n.t("purchasing.loadingMore"))
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity)
            .padding(Theme.Space.sm)
            .background(.bar)
        } else if let errorMessage, itemCount > 0 {
            AdaptiveStack {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(Theme.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(i18n.t("common.retry")) {
                    Task { await loadNextPage() }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity)
            .padding(Theme.Space.sm)
            .background(.bar)
        }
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

    private func loadMoreIfNeeded(currentId: String) {
        let lastId = mode == .purchaseOrder ? purchaseOrderItems.last?.id : combinedItems.last?.id
        guard currentId == lastId, canLoadMore, !loading, !loadingMore, errorMessage == nil else { return }
        Task { await loadNextPage() }
    }

    @MainActor
    private func reload() async {
        requestGeneration += 1
        let generation = requestGeneration
        let requestedMode = mode

        loading = true
        loadingMore = false
        errorMessage = nil
        nextPage = 1
        total = 0
        purchaseOrderItems = []
        combinedItems = []
        await requestPage(mode: requestedMode, page: 1, generation: generation, reset: true)
        guard generation == requestGeneration, requestedMode == mode, !Task.isCancelled else { return }
        loading = false
    }

    @MainActor
    private func loadNextPage() async {
        guard canLoadMore, !loading, !loadingMore else { return }
        let generation = requestGeneration
        let requestedMode = mode
        let requestedPage = nextPage

        loadingMore = true
        errorMessage = nil
        await requestPage(mode: requestedMode, page: requestedPage, generation: generation, reset: false)
        guard generation == requestGeneration, requestedMode == mode, !Task.isCancelled else { return }
        loadingMore = false
    }

    @MainActor
    private func requestPage(
        mode requestedMode: IncomingInventoryViewMode,
        page requestedPage: Int,
        generation: Int,
        reset: Bool
    ) async {
        do {
            if requestedMode == .purchaseOrder {
                let response = try await ContainersAPI().incoming(page: requestedPage, pageSize: pageSize)
                guard generation == requestGeneration, requestedMode == mode, !Task.isCancelled else { return }
                purchaseOrderItems = reset ? response.items : purchaseOrderItems + response.items
                total = response.total
            } else {
                let response = try await ContainersAPI().incomingCombined(page: requestedPage, pageSize: pageSize)
                guard generation == requestGeneration, requestedMode == mode, !Task.isCancelled else { return }
                combinedItems = reset ? response.items : combinedItems + response.items
                total = response.total
            }
            nextPage = requestedPage + 1
            errorMessage = nil
        } catch {
            guard generation == requestGeneration, requestedMode == mode, !Task.isCancelled, !isCancelledRequest(error) else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

private struct PurchasingContainersListView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore

    private let pageSize = 50

    @State private var q = ""
    @State private var status = ""
    @State private var sortBy = ""
    @State private var sortOrder = "asc"
    @State private var page: Paged<ContainerListItem>?
    @State private var loading = false
    @State private var errorMessage: String?
    @State private var actionError: String?
    @State private var showingNewContainer = false
    @State private var cancelTarget: ContainerListItem?
    @State private var searchTask: Task<Void, Never>?
    @State private var loadID = UUID()

    private var canManage: Bool {
        auth.has("purchasing.manage")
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
        AdaptiveFilterList {
            filters
        } rows: {
            if let actionError {
                Text(actionError)
                    .font(.caption)
                    .foregroundStyle(Theme.danger)
            }
            if loading && page == nil {
                LoadingView(label: "Loading...")
            } else if let errorMessage, page == nil {
                RetryView(message: errorMessage) { Task { await load() } }
            } else if let page, page.items.isEmpty {
                EmptyStateView(text: hasFilters ? "No containers match the current filters." : "No containers found.")
            } else if let page {
                ForEach(page.items) { container in
                    NavigationLink(value: AppRoute.containerDetail(container.id)) {
                        RowLine(
                            title: container.ref ?? container.reference ?? "Container",
                            subtitle: subtitle(container),
                            trailing: "\(container.totalTires ?? 0) tires"
                        )
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if canManage && container.status != "RECEIVED" && container.status != "CANCELLED" {
                            Button("Cancel", role: .destructive) {
                                cancelTarget = container
                            }
                        }
                    }
                }
            } else {
                LoadingView(label: "Loading...")
            }
        }
        .refreshable { await load() }
        .task {
            if page == nil { await load() }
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
        .alert("Cancel container?", isPresented: Binding(
            get: { cancelTarget != nil },
            set: { if !$0 { cancelTarget = nil } }
        )) {
            Button("Keep", role: .cancel) { cancelTarget = nil }
            Button("Cancel container", role: .destructive) {
                Task { await cancelContainer() }
            }
        } message: {
            Text("This marks the container as cancelled. Received containers cannot be cancelled.")
        }
        .onDisappear {
            searchTask?.cancel()
        }
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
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
            searchTask?.cancel()
            Task { await load() }
        }
        .onChange(of: q) { _, _ in scheduleSearch() }
    }

    private var filterMenu: some View {
        Menu {
            Section("Status") {
                ForEach(ContainerLabels.statusOptions, id: \.0) { option in
                    Button {
                        status = option.0
                        Task { await load() }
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
                            sortOrder = "asc"
                        }
                        Task { await load() }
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
                        Task { await load() }
                    } label: {
                        sortOrder == "asc"
                            ? Label(i18n.t("bestSellers.ascending"), systemImage: "checkmark")
                            : Label(i18n.t("bestSellers.ascending"), systemImage: "arrow.up")
                    }
                    Button {
                        sortOrder = "desc"
                        Task { await load() }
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
        var parts = [ContainerLabels.status(container.status), container.location, container.supplier.name]
        if let country = container.supplier.country?.nilIfBlank {
            parts.append(country)
        }
        parts.append(paymentLabel(container))
        return parts.joined(separator: " - ")
    }

    private func paymentLabel(_ container: ContainerListItem) -> String {
        PurchasePaymentStatus.from(costs: container.costs).label(using: i18n)
    }

    private func scheduleSearch() {
        searchTask?.cancel()
        searchTask = Task {
            if !q.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
            guard !Task.isCancelled else { return }
            await load()
        }
    }

    private func resetFilters() {
        let hadQuery = !q.isEmpty
        q = ""
        searchTask?.cancel()
        status = ""
        sortBy = ""
        sortOrder = "asc"
        if !hadQuery { Task { await load() } }
    }

    @MainActor
    private func load() async {
        let id = UUID()
        loadID = id
        loading = true
        errorMessage = nil
        defer { if loadID == id { loading = false } }
        do {
            let result = try await ContainersAPI().list(
                status: status.nilIfBlank,
                q: q.nilIfBlank,
                sortBy: sortBy.nilIfBlank,
                sortOrder: sortBy.isEmpty ? nil : sortOrder,
                pageSize: pageSize
            )
            guard loadID == id, !Task.isCancelled else { return }
            page = result
        } catch {
            guard loadID == id, !Task.isCancelled else { return }
            page = nil
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load containers."
        }
    }

    @MainActor
    private func cancelContainer() async {
        guard let target = cancelTarget else { return }
        cancelTarget = nil
        actionError = nil
        do {
            _ = try await ContainersAPI().cancel(id: target.id)
            await load()
        } catch {
            actionError = (error as? LocalizedError)?.errorDescription ?? "Could not cancel container."
        }
    }
}

private struct PurchasingSuppliersListView: View {
    @EnvironmentObject private var auth: AuthStore

    private let pageSize = 50

    @State private var q = ""
    @State private var page: Paged<Supplier>?
    @State private var loading = false
    @State private var errorMessage: String?
    @State private var actionError: String?
    @State private var editing: SupplierEditorTarget?
    @State private var deleteTarget: Supplier?
    @State private var searchTask: Task<Void, Never>?
    @State private var loadID = UUID()

    private var canManage: Bool {
        auth.has("purchasing.manage")
    }

    var body: some View {
        AdaptiveFilterList {
            searchBar
        } rows: {
            if let actionError {
                Text(actionError)
                    .font(.caption)
                    .foregroundStyle(Theme.danger)
            }
            if loading && page == nil {
                LoadingView(label: "Loading...")
            } else if let errorMessage, page == nil {
                RetryView(message: errorMessage) { Task { await load() } }
            } else if let page, page.items.isEmpty {
                EmptyStateView(text: q.nilIfBlank == nil ? "No suppliers found." : "No suppliers match this search.")
            } else if let page {
                ForEach(page.items) { supplier in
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
            } else {
                LoadingView(label: "Loading...")
            }
        }
        .refreshable { await load() }
        .task {
            if page == nil { await load() }
        }
        .toolbar {
            if canManage {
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
        .sheet(item: $editing) { target in
            SupplierEditorView(supplier: target.supplier) {
                editing = nil
                Task { await load() }
            }
        }
        .alert("Delete supplier?", isPresented: Binding(
            get: { deleteTarget != nil },
            set: { if !$0 { deleteTarget = nil } }
        )) {
            Button("Cancel", role: .cancel) { deleteTarget = nil }
            Button("Delete", role: .destructive) {
                Task { await deleteSupplier() }
            }
        } message: {
            Text("Suppliers with containers cannot be deleted.")
        }
        .onDisappear {
            searchTask?.cancel()
        }
    }

    private var searchBar: some View {
        BrowsingSearchField(prompt: "Search supplier, country, contact...", query: $q) {
            searchTask?.cancel()
            Task { await load() }
        }
        .onChange(of: q) { _, _ in scheduleSearch() }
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

    private func scheduleSearch() {
        searchTask?.cancel()
        searchTask = Task {
            if !q.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
            guard !Task.isCancelled else { return }
            await load()
        }
    }

    @MainActor
    private func load() async {
        let id = UUID()
        loadID = id
        loading = true
        errorMessage = nil
        defer { if loadID == id { loading = false } }
        do {
            let result = try await SuppliersAPI().list(q: q.nilIfBlank, pageSize: pageSize)
            guard loadID == id, !Task.isCancelled else { return }
            page = result
        } catch {
            guard loadID == id, !Task.isCancelled else { return }
            page = nil
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load suppliers."
        }
    }

    @MainActor
    private func deleteSupplier() async {
        guard let supplier = deleteTarget else { return }
        deleteTarget = nil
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

struct ActivityNativeView: View {
    @EnvironmentObject private var i18n: I18nStore

    var body: some View {
        AsyncContentView(load: { try await ActivityAPI().list(pageSize: 50) }) { page in
            List(page.items) { log in
                RowLine(
                    title: activityTitle(log),
                    subtitle: activitySubtitle(log),
                    trailing: log.entityId
                )
            }
            .listStyle(.plain)
            .overlay {
                if page.items.isEmpty {
                    EmptyStateView(text: i18n.t("activity.empty"))
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private func activityTitle(_ log: AuditLog) -> String {
        if log.action == "container.supplier.change" {
            return i18n.t("activity.containerSupplierChanged")
        }
        if log.action == "inventory.adjust.batch" {
            return i18n.t("activity.stockAdjustedBatch")
        }
        return "\(log.action) \(log.entity)"
    }

    private func activitySubtitle(_ log: AuditLog) -> String {
        var parts = [log.user?.fullName ?? "System", AppFormat.dateTime(log.createdAt)]
        if log.action == "container.supplier.change", let data = log.data {
            if case let .object(oldSupplier)? = data["oldSupplier"],
               case let .string(oldName)? = oldSupplier["name"],
               case let .object(newSupplier)? = data["newSupplier"],
               case let .string(newName)? = newSupplier["name"] {
                parts.append("\(oldName) → \(newName)")
            }
            if case let .number(total)? = data["affectedTotal"] {
                parts.append(AppFormat.money(total))
            }
            if case let .string(reason)? = data["reason"], !reason.isEmpty {
                parts.append(reason)
            }
        }
        return parts.joined(separator: " · ")
    }
}

// Approvals, Users, Roles, and API Keys now have full action flows in AdminScreens.swift.
