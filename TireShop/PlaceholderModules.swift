import SwiftUI

// Screens that fill in formerly placeholder-only destinations, ported from the
// web UI (apps/web/app/{notifications,accounting/monthly-sales,settings/brand-info,
// settings/tire-attributes}).

private enum DayFormat {
    static func string(_ date: Date) -> String { ShopClock.dayString(from: date) }

    static var today: Date { Date() }

    static var monthStart: Date {
        ShopClock.monthStart()
    }
}

// MARK: - Notifications

struct NotificationsNativeView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @StateObject private var pages = PagedListStore<AppNotification, AppSessionIdentity> { session, page, size in
        let api = NotificationsAPI()
        let result = try await api.list(page: page, pageSize: size)
        try Task.checkCancellation()
        let markedRead: Bool
        if page == 1, result.unread > 0, session.token == APIClient.shared.token,
           (try? await api.markAllRead(server: session.server)) != nil {
            NotificationCenter.default.post(name: .feedMarkedRead, object: session)
            markedRead = true
        } else {
            markedRead = false
        }
        let items = markedRead ? result.items.map { $0.markingRead() } : result.items
        return Paged(items: items, total: result.total, page: result.page, pageSize: result.pageSize)
    }

    var body: some View {
        let session = AppSessionIdentity(auth)
        List {
            if pages.scope == session {
                ForEach(pages.items) { note in
                    if let destination = note.destination(canViewOrders: auth.canOperateShopOrders) {
                        NavigationLink(value: destination) { NotificationRow(note: note) }
                    } else {
                        NotificationRow(note: note)
                    }
                }
                if pages.items.isEmpty && pages.latestPage != nil {
                    EmptyStateView(text: i18n.shop("No notifications yet.", "暂无通知。"))
                }
                PagedListFooter(store: pages)
            }
            if !auth.isLocal && (auth.has("payments.collect") || auth.has("settings.manage")) {
                NavigationLink(value: AppRoute.tapToPayEducation) {
                    Label(i18n.shop("Learn about Tap to Pay on iPhone", "了解 iPhone 轻触收款"), systemImage: "wave.3.right.circle")
                }
            }
        }
        .listStyle(.plain)
        .task(id: session) { await pages.reload(scope: session) }
        .refreshable { await pages.reload(scope: session) }
    }
}

private extension AppNotification {
    func markingRead() -> Self {
        var copy = self
        if copy.readAt == nil { copy.readAt = Date().ISO8601Format() }
        return copy
    }
}

private struct NotificationRow: View {
    let note: AppNotification

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.md) {
            Circle()
                .fill(note.readAt == nil ? Theme.primary : Color.clear)
                .frame(width: 8, height: 8)
                .padding(.top, 6)

            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(note.title)
                    .font(.body)
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.text)

                if let body = note.body, !body.isEmpty {
                    Text(body)
                        .font(.subheadline)
                        .foregroundStyle(Theme.muted)
                }

                Text(AppFormat.dateTime(note.createdAt))
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
            }

            Spacer()
        }
        .padding(.vertical, Theme.Space.xs)
    }
}

// MARK: - Monthly Sales

struct MonthlySalesSnapshot {
    let period: SalesDateWindow
    let report: MonthlySalesReport

    func data(for selection: SalesDateWindow) -> MonthlySalesReport? {
        selection.isValid && selection == period ? report : nil
    }
}

struct MonthlySalesNativeView: View {
    var body: some View {
        LedgerScopeView { _ in MonthlySalesScopedContent() }
    }
}

private struct MonthlySalesScopedContent: View {
    @Environment(\.ledgerFilter) private var ledger
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @State private var from = DayFormat.monthStart
    @State private var to = DayFormat.today
    @State private var snapshot: MonthlySalesSnapshot?
    @State private var activeRequest: UUID?
    @State private var errorMessage: String?
    @State private var showingColumns = false
    @State private var layout = TableColumns(.monthlySales, defaults: MonthlySalesColumnKey.allCases)
    @State private var columnsReady = false
    private var selectedColumns: [MonthlySalesColumnKey] { layout.visible }
    @State private var activeExport: UUID?
    @State private var exportTarget: ExportTarget?

    private var period: SalesDateWindow { SalesDateWindow(from: from, to: to) }
    private var canView: Bool { DestinationRegistry.isVisible("monthlySales", auth: auth) }
    private var unavailable: String { i18n.shop("Unavailable", "暂无成本") }

    private enum ExportMode: String {
        case all = "All columns"
        case asShown = "As shown"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.lg) {
                AdaptiveDatePicker("Start date", selection: $from, displayedComponents: .date)
                AdaptiveDatePicker("End date", selection: $to, displayedComponents: .date)

                PrimaryButton(title: "Run report", loading: activeRequest != nil,
                              disabled: !period.isValid || activeExport != nil || !canView) {
                    Task { await load() }
                }

                if let message = period.isValid ? errorMessage : i18n.t("salesList.rangeInvalid") {
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(.red)
                }

                if canView, let report = snapshot?.data(for: period) {
                    AdaptiveStack {
                        Button("Customize columns") { showingColumns = true }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Menu {
                            Button("All columns") { Task { await export(.all) } }
                            Button("As shown") { Task { await export(.asShown) } }
                        } label: {
                            Label(activeExport != nil ? "Exporting..." : "Export", systemImage: "square.and.arrow.up")
                        }.disabled(!auth.canExportLedger)
                    }
                    .disabled(activeRequest != nil || activeExport != nil || !columnsReady)
                    .font(.subheadline)

                    StatGrid(stats: [
                        ("Tires sold", trimmed(report.summary.qty)),
                        ("Amount", AppFormat.money(report.summary.amount)),
                        ("Sales tax", AppFormat.money(report.summary.salesTax)),
                        ("Total FET", AppFormat.money(report.summary.totalFet)),
                        (i18n.shop("Total cost", "总成本"), report.summary.totalCost.map { AppFormat.money($0) } ?? unavailable),
                        (i18n.shop("Gross profit", "毛利润"), report.summary.totalCost.map { AppFormat.money(report.summary.amount - $0) } ?? unavailable)
                    ])

                    if report.summary.totalCost == nil {
                        let missing = report.summary.unvaluedLineCount ?? report.rows.filter { $0.totalCost == nil }.count
                        Text(i18n.shop("Cost and gross profit are unavailable. Missing costs on \(missing) lines.", "有 \(missing) 条明细缺少成本，无法汇总成本和毛利润。"))
                            .font(.subheadline).foregroundStyle(Theme.warning)
                    }
                    let count = report.summary.lineCount
                    SectionHeader(i18n.shop(count == 1 ? "1 line" : "\(count) lines", "共 \(count) 条明细"))

                    LazyVStack(spacing: 0) {
                        ForEach(report.rows.indices, id: \.self) { index in
                            MonthlySalesRowView(row: report.rows[index], columns: selectedColumns)
                            Divider()
                        }
                    }
                }
            }
            .padding(Theme.Space.lg)
        }
        .background(Theme.background)
        .onChange(of: period) {
            activeRequest = nil
            activeExport = nil
            errorMessage = nil
            exportTarget = nil
        }
        .task { if snapshot == nil { await load() } }
        .task(id: auth.sessionRevision) {
            guard canView, !columnsReady else { return }
            let session = AppSessionIdentity(auth)
            let prefs = try? await UsersAPI().preferences()
            guard session.isCurrent(auth), !Task.isCancelled else { return }
            layout = TableColumns(.monthlySales, defaults: MonthlySalesColumnKey.allCases, settings: prefs ?? .init())
            columnsReady = true
        }
        .sheet(isPresented: $showingColumns) {
            ColumnEditor(layout) { layout = $0 }
        }
        .sheet(item: $exportTarget) { target in
            QuickLookSheet(url: target.url)
        }
    }

    private func trimmed(_ value: Double) -> String {
        String(format: value == value.rounded() ? "%.0f" : "%.2f", value)
    }

    private func exportColumns(includeAll: Bool) -> [String] {
        guard !includeAll else { return [] }
        return selectedColumns.map(\.key)
    }

    @MainActor
    private func load() async {
        let selection = period
        guard canView, selection.isValid, activeRequest == nil, activeExport == nil, !Task.isCancelled else { return }
        let session = AppSessionIdentity(auth)
        let request = UUID()
        activeRequest = request
        defer { if activeRequest == request { activeRequest = nil } }
        errorMessage = nil
        do {
            let report = try await MonthlySalesAPI(warehouseID: ledger.warehouseID).report(from: selection.from, to: selection.to)
            guard activeRequest == request, selection == period, !Task.isCancelled,
                  session.isCurrent(auth), canView else { return }
            snapshot = MonthlySalesSnapshot(period: selection, report: report)
        } catch {
            guard activeRequest == request, selection == period, !Task.isCancelled, session.isCurrent(auth),
                  canView, !(error is CancellationError), (error as? URLError)?.code != .cancelled else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load report."
        }
    }

    @MainActor
    private func export(_ mode: ExportMode) async {
        guard canView, auth.canExportLedger, let snapshot, snapshot.data(for: period) != nil, !selectedColumns.isEmpty,
              activeRequest == nil, activeExport == nil, !Task.isCancelled else { return }
        let session = AppSessionIdentity(auth)
        let request = UUID()
        activeExport = request
        defer { if activeExport == request { activeExport = nil } }
        errorMessage = nil
        do {
            let url = try await MonthlySalesAPI(warehouseID: ledger.warehouseID).export(
                from: snapshot.period.from,
                to: snapshot.period.to,
                columns: exportColumns(includeAll: mode == .all)
            )
            guard activeExport == request, snapshot.period == period, !Task.isCancelled,
                  session.isCurrent(auth), canView else { return }
            exportTarget = ExportTarget(url: url)
        } catch {
            guard activeExport == request, snapshot.period == period, !Task.isCancelled, session.isCurrent(auth),
                  canView, !(error is CancellationError), (error as? URLError)?.code != .cancelled else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not export the report."
        }
    }
}

private struct ExportTarget: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

enum MonthlySalesColumnKey: String, CaseIterable, Identifiable, TableField {
    case date = "date"
    case itemCode = "itemCode"
    case productCode = "productCode"
    case invoiceNo = "invoiceNo"
    case fulfillment = "fulfillment"
    case salesperson
    case brand = "brand"
    case pattern = "pattern"
    case size = "size"
    case pr = "pr"
    case loadIndex = "loadIndex"
    case salesPrice = "salesPrice"
    case qty = "qty"
    case amount = "amount"
    case taxRate = "taxRate"
    case salesTax = "salesTax"
    case unitCost = "unitCost"
    case totalCost = "totalCost"
    case paymentMethod = "paymentMethod"
    case unitFet = "unitFet"
    case totalFet = "totalFet"
    case address, rateSource

    var id: String { rawValue }

    var key: String { rawValue }

    @MainActor func title(_ i18n: I18nStore) -> String {
        switch self {
        case .date: return i18n.shop("Date", "日期")
        case .itemCode: return i18n.shop("Item code", "货号")
        case .productCode: return i18n.shop("Product code", "产品代码")
        case .invoiceNo: return i18n.shop("Invoice #", "发票号")
        case .fulfillment: return i18n.t("accounting.monthlySales.fulfillment")
        case .salesperson: return i18n.shop("Salesperson", "销售员")
        case .brand: return i18n.shop("Brand", "品牌")
        case .pattern: return i18n.shop("Pattern", "花纹")
        case .size: return i18n.shop("Size", "规格")
        case .pr: return i18n.shop("PR", "层级")
        case .loadIndex: return i18n.shop("Load index", "载重指数")
        case .salesPrice: return i18n.shop("Sales price", "销售单价")
        case .qty: return i18n.shop("Qty", "数量")
        case .amount: return i18n.shop("Amount", "金额")
        case .taxRate: return i18n.shop("Tax rate", "税率")
        case .salesTax: return i18n.shop("Sales tax", "销售税")
        case .unitCost: return i18n.shop("Unit cost", "单位成本")
        case .totalCost: return i18n.shop("Total cost", "总成本")
        case .paymentMethod: return i18n.shop("Payment", "付款方式")
        case .unitFet: return i18n.shop("Unit FET", "单条联邦消费税")
        case .totalFet: return i18n.shop("Total FET", "联邦消费税总额")
        case .address: return i18n.shop("Address", "地址")
        case .rateSource: return i18n.shop("Tax rate source", "税率来源")
        }
    }

    func value(_ row: MonthlySalesRow, language: AppLanguage = .en) -> String {
        switch self {
        case .salesperson: return row.salesperson?.nilIfBlank ?? "—"
        case .address: return row.address?.nilIfBlank ?? "—"
        case .rateSource:
            guard let source = row.rateSource?.nilIfBlank else { return "—" }
            if language == .zh {
                let names = ["LOCATION": "地址", "OVERRIDE": "手动指定", "EXEMPT": "免税",
                             "DEFAULT": "默认", "CHANNEL": "销售渠道", "BACKFILLED": "历史补录"]
                return names[source] ?? source
            }
            return source.capitalized
        case .date: return AppFormat.calendarDate(row.date, locale: language.locale, timeZone: ShopClock.timeZone)
        case .itemCode: return row.itemCode
        case .productCode: return row.productCode
        case .invoiceNo: return row.invoiceNo
        case .fulfillment: return (row.fulfillment ?? .delivery).reportingLabel
        case .brand: return row.brand
        case .pattern: return row.pattern
        case .size: return row.size
        case .pr: return row.pr
        case .loadIndex: return row.loadIndex
        case .salesPrice: return AppFormat.money(row.salesPrice)
        case .qty: return Self.trimmedNum(row.qty)
        case .amount: return AppFormat.money(row.amount)
        case .taxRate: return String(format: "%.2f%%", row.taxRate * 100)
        case .salesTax: return AppFormat.money(row.salesTax)
        case .unitCost: return row.unitCost.map { AppFormat.money($0) } ?? (language == .zh ? "暂无成本" : "Unavailable")
        case .totalCost: return row.totalCost.map { AppFormat.money($0) } ?? (language == .zh ? "暂无成本" : "Unavailable")
        case .paymentMethod: return row.paymentMethod
        case .unitFet: return AppFormat.money(row.unitFet)
        case .totalFet: return AppFormat.money(row.totalFet)
        }
    }

    private static func trimmedNum(_ value: Double) -> String {
        String(format: value == value.rounded() ? "%.0f" : "%.2f", value)
    }
}

private struct MonthlySalesRowView: View {
    @EnvironmentObject private var i18n: I18nStore
    let row: MonthlySalesRow
    let columns: [MonthlySalesColumnKey]

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            EvenColumnGrid(minimumColumnWidth: 130, horizontalSpacing: Theme.Space.sm, verticalSpacing: Theme.Space.sm) {
                ForEach(columns) { column in
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        Text(column.title(i18n))
                            .font(.caption2)
                            .foregroundStyle(Theme.muted)
                        if column == .fulfillment {
                            SaleFulfillmentBadge(fulfillment: row.fulfillment)
                        } else {
                            Text(column.value(row, language: i18n.language).nilIfBlank ?? "—")
                                .font(.caption)
                                .foregroundStyle(Theme.text)
                        }
                    }
                }
            }
            .padding(.top, 2)
        }
        .padding(.vertical, Theme.Space.sm)
    }
}

// MARK: - Commissions

struct CommissionsNativeView: View {
    @EnvironmentObject private var i18n: I18nStore
    @EnvironmentObject private var auth: AuthStore
    private let pageSize = 25
    private let statuses: [(String, String)] = [
        ("", "common.all"),
        ("ACCRUED", "commission.accrued"),
        ("PAID", "status.PAID"),
        ("VOID", "commission.void")
    ]

    @State private var status = ""
    @State private var from = DayFormat.monthStart
    @State private var to = DayFormat.today
    @State private var showingDates = false
    @State private var loadedFilter: CommissionFilter?
    @State private var requestFilter: CommissionFilter?
    @State private var page: Paged<CommissionEntry>?
    @State private var loading = false
    @State private var requestID = 0
    @State private var errorMessage: String?

    private var filter: CommissionFilter {
        CommissionFilter(period: SalesDateWindow(from: from, to: to), status: status.nilIfBlank)
    }

    private var data: Paged<CommissionEntry>? { loadedFilter == filter ? page : nil }

    private var totalPages: Int {
        guard let data, data.pageSize > 0 else { return 1 }
        return max(1, (data.total + data.pageSize - 1) / data.pageSize)
    }

    var body: some View {
        AdaptiveFilterList(page: data?.page, onRefresh: { await load() }) {
            VStack(spacing: 0) {
                Button { showingDates = true } label: {
                    Label {
                        Text("\(AppFormat.shortDate(from)) – \(AppFormat.shortDate(to))")
                            .font(.subheadline.weight(.medium))
                            .multilineTextAlignment(.leading)
                    } icon: {
                        Image(systemName: "calendar")
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .padding(.horizontal, Theme.Space.lg)
                .accessibilityHint(i18n.t("salesList.range.custom"))
                statusFilter
            }
        } rows: {
            if (loading || requestFilter != filter) && data == nil {
                LoadingView(label: "Loading...")
            } else if let errorMessage, data == nil {
                RetryView(message: errorMessage) { Task { await load() } }
            } else if let data {
                if let errorMessage { InlineErrorText(message: errorMessage) }
                if data.items.isEmpty {
                    EmptyStateView(text: i18n.t("commission.noEntries"))
                }
                ForEach(data.items) { entry in
                    CommissionRow(entry: entry)
                }
            } else {
                LoadingView(label: "Loading...")
            }
        } footer: {
            if let data, data.total > 0 {
                PagedFooter(
                    page: data.page,
                    totalPages: totalPages,
                    total: data.total,
                    label: "entries",
                    singularLabel: "entry",
                    loading: loading
                ) {
                    Task { await load(page: max(1, data.page - 1)) }
                } onNext: {
                    Task { await load(page: min(totalPages, data.page + 1)) }
                }
            }
        }
        .background(Theme.background)
        .workbookExport(.commissions(filter), enabled: !loading && data != nil)
        .sheet(isPresented: $showingDates) {
            CommissionDatesSheet(from: from, to: to) { start, end in
                from = start
                to = end
            }
        }
        .task(id: filter) {
            await load()
        }
    }

    private var statusFilter: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Space.sm) {
                ForEach(statuses, id: \.0) { option in
                    CompactFilterChip(title: i18n.t(option.1), selected: status == option.0) {
                        guard status != option.0 else { return }
                        status = option.0
                    }
                }
            }
            .padding(.horizontal, Theme.Space.lg)
            .padding(.vertical, Theme.Space.sm)
        }
        .background(Theme.background)
    }

    @MainActor
    private func load(page requestedPage: Int = 1) async {
        let selection = filter
        guard selection.period.isValid, !Task.isCancelled,
              DestinationRegistry.isVisible("commissions", auth: auth) else { return }
        let session = AppSessionIdentity(auth)
        requestID += 1
        let request = requestID
        requestFilter = selection
        loading = true
        defer { if request == requestID { loading = false } }
        errorMessage = nil
        do {
            let result = try await CommissionsAPI().list(
                status: selection.status, period: selection.period,
                page: requestedPage, pageSize: pageSize
            )
            guard request == requestID, selection == filter, !Task.isCancelled, session.isCurrent(auth) else { return }
            loadedFilter = selection
            page = result
        } catch {
            guard request == requestID, selection == filter, !Task.isCancelled, session.isCurrent(auth),
                  !(error is CancellationError), (error as? URLError)?.code != .cancelled else { return }
            errorMessage = error.localizedDescription
        }
    }
}

private struct CommissionDatesSheet: View {
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss
    @State var from: Date
    @State var to: Date
    let apply: (Date, Date) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    AdaptiveDatePicker(i18n.t("salesList.from"), selection: $from, in: ...Date(), displayedComponents: .date)
                    AdaptiveDatePicker(i18n.t("salesList.to"), selection: $to, in: ...Date(), displayedComponents: .date)
                    if !SalesDateWindow(from: from, to: to).isValid {
                        Text(i18n.t("salesList.rangeInvalid")).foregroundStyle(Theme.danger)
                    }
                } footer: {
                    Text(i18n.t("commission.ledgerHint"))
                }
                Button(i18n.t("salesList.range.month")) {
                    from = DayFormat.monthStart
                    to = DayFormat.today
                }
            }
            .navigationTitle(i18n.t("salesList.range.custom"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(i18n.t("common.cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(i18n.t("common.done")) {
                        apply(from, to)
                        dismiss()
                    }
                    .disabled(!SalesDateWindow(from: from, to: to).isValid)
                }
            }
        }
    }
}

private struct CommissionRow: View {
    @EnvironmentObject private var i18n: I18nStore
    let entry: CommissionEntry

    var body: some View {
        Group {
            if let sale = entry.sale {
                NavigationLink(value: AppRoute.saleDetail(sale.id)) {
                    content(saleLabel: sale.ref ?? i18n.t("screen.saleDetail"))
                }
            } else {
                content(saleLabel: entry.note?.isEmpty == false ? i18n.t("commission.rollover") : "-")
            }
        }
        .padding(.vertical, Theme.Space.xs)
    }

    private func content(saleLabel: String) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            AdaptiveStack(alignment: .firstTextBaseline) {
                Text(entry.employee?.fullName ?? i18n.t("commission.unknown"))
                    .font(.body)
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(AppFormat.money(entry.amount))
                    .font(.body)
                    .fontWeight(.semibold)
                    .foregroundStyle(entry.amount < 0 ? .red : Theme.text)
            }

            AdaptiveStack {
                Text("\(AppFormat.shortDate(entry.ledgerDate)) · \(saleLabel)")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(statusLabel(entry.status))
            }
            .font(.subheadline)
            .foregroundStyle(Theme.muted)

            AdaptiveStack {
                Text(basisLabel(entry.basis))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("\(AppFormat.money(entry.basisAmount)) x \(String(format: "%.2f", entry.rate * 100))%")
            }
            .font(.caption)
            .foregroundStyle(Theme.muted)
        }
    }

    private func basisLabel(_ basis: String) -> String {
        switch basis {
        case "GROSS_PROFIT": return i18n.t("commission.profit")
        case "REVENUE": return i18n.t("commission.revenue")
        default: return basis.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    private func statusLabel(_ status: String) -> String {
        switch status {
        case "ACCRUED": return i18n.t("commission.accrued")
        case "PAID": return i18n.t("status.PAID")
        case "VOID": return i18n.t("commission.void")
        default: return status.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}

// MARK: - Brand Info

private struct BrandEditTarget: Identifiable {
    let brand: BrandInfo?
    let id: String
}

struct BrandInfoNativeView: View {
    @State private var brands: [BrandInfo] = []
    @State private var loaded = false
    @State private var errorMessage: String?
    @State private var editing: BrandEditTarget?
    @State private var deleting: BrandInfo?
    @EnvironmentObject private var i18n: I18nStore

    var body: some View {
        Group {
            if !loaded {
                LoadingView(label: "Loading...")
            } else if let errorMessage, brands.isEmpty {
                RetryView(message: errorMessage) { Task { await load() } }
            } else if brands.isEmpty {
                EmptyStateView(text: "No brands yet. Add one with +.")
            } else {
                List {
                    if let errorMessage { InlineErrorText(message: errorMessage) }
                    ForEach(brands) { brand in
                        Button { editing = BrandEditTarget(brand: brand, id: brand.id) } label: {
                            RowLine(
                                title: brand.name,
                                subtitle: [brand.country, brand.foundedYear.map(String.init)].compactMap { $0 }.joined(separator: " · "),
                                trailing: brand.active ? "\(brand.usageCount) SKUs" : "Inactive"
                            )
                        }
                        .tint(Theme.text)
                    }
                    .onDelete { offsets in
                        if let index = offsets.first { deleting = brands[index] }
                    }
                }
                .listStyle(.plain)
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { editing = BrandEditTarget(brand: nil, id: "new") } label: {
                    Label("New brand", systemImage: "plus")
                }
            }
        }
        .confirmationDialog(i18n.shop("Delete this brand?", "删除该品牌？"), isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible, presenting: deleting) { brand in
            Button(brand.name, role: .destructive) {
                Task {
                    do {
                        _ = try await BrandsAPI().remove(id: brand.id)
                        await load()
                    } catch { errorMessage = error.localizedDescription }
                }
            }
        }
        .sheet(item: $editing) { target in
            BrandEditorView(brand: target.brand) {
                editing = nil
                Task { await load() }
            }
        }
        .task { if !loaded { await load() } }
    }

    @MainActor
    private func load() async {
        do {
            brands = try await BrandsAPI().list()
            errorMessage = nil
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load brands."
        }
        loaded = true
    }

}

private struct BrandEditorView: View {
    let brand: BrandInfo?
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @EnvironmentObject private var i18n: I18nStore
    @State private var introEn = ""
    @State private var introZh = ""
    @State private var country = ""
    @State private var foundedYear = ""
    @State private var website = ""
    @State private var active = true
    @State private var saving = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Brand") {
                    TextField("Name", text: $name)
                    TextField("Country", text: $country)
                    TextField("Founded year", text: $foundedYear).keyboardType(.numberPad)
                    if !validYear {
                        InlineErrorText(message: i18n.shop("Enter a year from 1800 to 2200.", "请输入 1800 至 2200 年之间的年份。"))
                    }
                    TextField("Website", text: $website).keyboardType(.URL).textInputAutocapitalization(.never)
                    Toggle("Active", isOn: $active)
                }
                Section("Intro (English)") {
                    TextField("English intro", text: $introEn, axis: .vertical).lineLimit(3...8)
                }
                Section("Intro (中文)") {
                    TextField("Chinese intro", text: $introZh, axis: .vertical).lineLimit(3...8)
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red).font(.subheadline)
                }
            }
            .navigationTitle(brand == nil ? "New Brand" : "Edit Brand")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                        .disabled(saving || name.nilIfBlank == nil || introEn.nilIfBlank == nil || introZh.nilIfBlank == nil || !validYear)
                }
            }
            .onAppear(perform: seed)
        }
    }

    private var validYear: Bool {
        guard let text = foundedYear.nilIfBlank else { return true }
        return Int(text).map { (1800...2200).contains($0) } == true
    }

    private func seed() {
        guard let brand else { return }
        name = brand.name
        introEn = brand.introEn
        introZh = brand.introZh
        country = brand.country ?? ""
        foundedYear = brand.foundedYear.map(String.init) ?? ""
        website = brand.website ?? ""
        active = brand.active
    }

    @MainActor
    private func save() async {
        saving = true
        errorMessage = nil
        let body = BrandCreateInput(
            name: name.trimmingCharacters(in: .whitespaces),
            introEn: introEn.trimmingCharacters(in: .whitespaces),
            introZh: introZh.trimmingCharacters(in: .whitespaces),
            country: country.nilIfBlank,
            foundedYear: Int(foundedYear.trimmingCharacters(in: .whitespaces)),
            website: website.nilIfBlank,
            active: active
        )
        do {
            if let brand {
                _ = try await BrandsAPI().update(id: brand.id, body: body)
            } else {
                _ = try await BrandsAPI().create(body)
            }
            onSaved()
            dismiss()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not save."
        }
        saving = false
    }
}

// MARK: - Tire Attributes

struct TireAttributesNativeView: View {
    @EnvironmentObject private var i18n: I18nStore
    @EnvironmentObject private var auth: AuthStore
    @State private var attributes: [TireAttribute] = []
    @State private var loaded = false
    @State private var busy = false
    @State private var errorMessage: String?
    @State private var editor: AttributeDraft?
    @State private var deleting: TireAttribute?

    var body: some View {
        List {
            if let errorMessage { RetryView(message: errorMessage) { Task { await load() } } }
            if !loaded { ProgressView() }
            if loaded {
                ForEach([CatalogField.category, .position, .segment], id: \.self) { field in
                    let kind = field.rawValue.uppercased()
                    Section(field.title(i18n)) {
                        ForEach(attributes.filter { $0.kind == kind }) { item in
                            attributeRow(item)
                        }
                        if auth.has("inventory.config") {
                            Button { editor = AttributeDraft(kind: kind) } label: {
                                Label(i18n.shop("Add", "添加"), systemImage: "plus.circle")
                            }
                        }
                    }
                }
            }
        }
        .disabled(busy)
        .task { if !loaded { await load() } }
        .refreshable { await load() }
        .sheet(item: $editor) { draft in
            TireAttributeEditorView(draft: draft) { Task { await load() } }
        }
        .confirmationDialog(i18n.shop("Delete this attribute?", "删除此属性？"), isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible, presenting: deleting) { item in
            Button(item.label, role: .destructive) { Task { await change(item, remove: true) } }
        }
    }

    private func attributeRow(_ item: TireAttribute) -> some View {
        AdaptiveStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.label).font(.headline)
                Text(item.value + " · " + item.usageCount.formatted() + " SKU").font(.caption.monospaced())
                if let en = item.labelEn { Text(en).font(.subheadline) }
                if let zh = item.labelZh { Text(zh).font(.subheadline) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if auth.has("inventory.config") {
                Menu {
                    Button(i18n.shop("Edit labels", "编辑名称")) { editor = AttributeDraft(kind: item.kind, original: item) }
                    Button(item.active ? i18n.shop("Deactivate", "停用") : i18n.shop("Activate", "启用")) {
                        Task { await change(item, remove: false) }
                    }
                    Button(i18n.shop("Delete", "删除"), role: .destructive) { deleting = item }
                        .disabled(item.usageCount > 0)
                } label: {
                    Label(item.active ? i18n.shop("Active", "已启用") : i18n.shop("Off", "已停用"), systemImage: "ellipsis.circle")
                        .foregroundStyle(item.active ? Theme.primary : Theme.muted)
                        .frame(minHeight: 44)
                }
            }
        }
    }

    @MainActor private func load() async {
        do {
            attributes = try await TireAttributesAPI().list()
            errorMessage = nil
            loaded = true
        } catch { if !Task.isCancelled { errorMessage = error.localizedDescription; loaded = true } }
    }

    @MainActor private func change(_ item: TireAttribute, remove: Bool) async {
        guard !busy, auth.has("inventory.config") else { return }
        busy = true
        defer { busy = false }
        do {
            if remove { _ = try await TireAttributesAPI().remove(id: item.id) }
            else { _ = try await TireAttributesAPI().update(id: item.id, body: .init(active: !item.active)) }
            await load()
        } catch { errorMessage = error.localizedDescription }
    }
}

struct AttributeDraft: Identifiable {
    let kind: String
    let original: TireAttribute?
    var value, label, english, chinese: String
    var id: String { original?.id ?? kind }

    init(kind: String, original: TireAttribute? = nil) {
        self.kind = kind
        self.original = original
        value = original?.value ?? ""
        label = original?.label ?? ""
        english = original?.labelEn ?? ""
        chinese = original?.labelZh ?? ""
    }

    var displayName: String { label.nilIfBlank ?? english.nilIfBlank ?? chinese.nilIfBlank ?? value }
    var patch: TireAttributePatchInput {
        // Empty strings explicitly clear translations. Omitted fields stay unchanged.
        TireAttributePatchInput(label: displayName == original?.label ? nil : displayName,
                                labelEn: english.nilIfBlank == original?.labelEn ? nil : (english.nilIfBlank ?? ""),
                                labelZh: chinese.nilIfBlank == original?.labelZh ? nil : (chinese.nilIfBlank ?? ""))
    }
}

private struct TireAttributeEditorView: View {
    @State var draft: AttributeDraft
    let onSaved: () -> Void
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss
    @State private var saving = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                if let errorMessage { InlineErrorText(message: errorMessage) }
                TextField(i18n.shop("Stored code", "属性代码"), text: $draft.value)
                    .textInputAutocapitalization(.characters).autocorrectionDisabled().disabled(draft.original != nil)
                Section(i18n.shop("Default label", "默认名称")) {
                    TextField(draft.value, text: $draft.label)
                }
                Section(i18n.shop("Storefront labels", "商城名称")) {
                    TextField("English", text: $draft.english)
                    TextField("简体中文", text: $draft.chinese)
                }
            }
            .disabled(saving)
            .interactiveDismissDisabled(saving)
            .navigationTitle(i18n.shop("Tire attribute", "轮胎属性"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(i18n.t("common.cancel")) { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(i18n.t("common.save")) { Task { await save() } }
                        .disabled(saving || draft.value.nilIfBlank == nil)
                }
            }
        }
    }

    @MainActor private func save() async {
        guard let code = draft.value.nilIfBlank, auth.has("inventory.config"), !saving else { return }
        saving = true
        defer { saving = false }
        do {
            if let item = draft.original {
                _ = try await TireAttributesAPI().update(id: item.id, body: draft.patch)
            } else {
                _ = try await TireAttributesAPI().create(.init(kind: draft.kind, value: code, label: draft.displayName,
                                                               labelEn: draft.english.nilIfBlank, labelZh: draft.chinese.nilIfBlank))
            }
            onSaved()
            dismiss()
        } catch { errorMessage = error.localizedDescription }
    }
}

// MARK: - Shared small views

struct ProfileInfoSection: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let title: String
    let rows: [(String, String)]

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            SectionHeader(title)
            VStack(spacing: 0) {
                ForEach(rows, id: \.0) { row in
                    AdaptiveStack(alignment: .firstTextBaseline) {
                        Text(row.0)
                            .font(.subheadline)
                            .foregroundStyle(Theme.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(row.1)
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .foregroundStyle(Theme.text)
                            .multilineTextAlignment(textSize.isAccessibilitySize ? .leading : .trailing)
                    }
                    .accessibilityElement(children: .combine)
                    .padding(.vertical, Theme.Space.sm)
                    Divider()
                }
            }
            .padding(.horizontal, Theme.Space.md)
            .background(Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
        }
    }
}

struct ProfileEmptyRow: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(Theme.muted)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(Theme.Space.lg)
            .background(Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
    }
}

struct EmptyStateView: View {
    let text: String

    var body: some View {
        CenteredScrollContent {
            VStack(spacing: Theme.Space.md) {
                Image(systemName: "tray")
                    .font(.largeTitle.weight(.semibold))
                    .accessibilityHidden(true)
                    .foregroundStyle(Theme.muted)
                Text(LocalizedStringKey(text))
                    .font(.body)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Theme.muted)
                    .padding(.horizontal, Theme.Space.xl)
            }
        }
        .background(Theme.background)
    }
}

struct RetryView: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        CenteredScrollContent {
            VStack(spacing: Theme.Space.md) {
                Text(message)
                    .foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center)
                PrimaryButton(title: "Retry", action: retry)
                    .frame(maxWidth: 360)
            }
            .padding(Theme.Space.xl)
        }
        .background(Theme.background)
    }
}
