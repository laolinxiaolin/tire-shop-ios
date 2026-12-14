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

    var body: some View {
        AsyncContentView(load: loadAndMark) { page in
            notificationList(items: notifications(for: page))
        }
    }

    @ViewBuilder
    private func notificationList(items: [AppNotification]) -> some View {
        if items.isEmpty {
            EmptyStateView(text: "No notifications yet.")
        } else {
            List(items) { note in
                NotificationRow(note: note)
            }
            .listStyle(.plain)
        }
    }

    private func notifications(for page: NotificationsPage) -> [AppNotification] {
        guard let launchNotification else { return page.items }
        guard !page.items.contains(where: { $0.id == launchNotification.id }) else { return page.items }
        return [launchNotification] + page.items
    }

    private var launchNotification: AppNotification? {
        guard auth.has("payments.collect") || auth.has("settings.manage") else { return nil }
        return AppNotification(
            id: "local-tap-to-pay-on-iphone-launch",
            type: "tap_to_pay_on_iphone_launch",
            title: "Tap to Pay on iPhone is available",
            body: "Open an unpaid invoice to accept Apple Pay, contactless cards, and other contactless digital wallets on an eligible iPhone. Use Card / manual payment as the fallback.",
            entityType: "tap_to_pay_on_iphone",
            entityId: nil,
            readAt: nil,
            createdAt: "2026-07-02T00:00:00Z"
        )
    }

    private func loadAndMark() async throws -> NotificationsPage {
        let api = NotificationsAPI()
        let page = try await api.list(pageSize: 50)
        if page.unread > 0 {
            _ = try? await api.markAllRead()
        }
        return page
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
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @State private var from = DayFormat.monthStart
    @State private var to = DayFormat.today
    @State private var snapshot: MonthlySalesSnapshot?
    @State private var activeRequest: UUID?
    @State private var errorMessage: String?
    @State private var showingColumns = false
    @State private var selectedColumns: [MonthlySalesColumnKey] = []
    @State private var activeExport: UUID?
    @State private var exportTarget: ExportTarget?

    private var period: SalesDateWindow { SalesDateWindow(from: from, to: to) }
    private var canView: Bool { auth.has("accounting.view") && auth.has("sales.viewAll") }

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
                        }
                    }
                    .disabled(activeRequest != nil || activeExport != nil || selectedColumns.isEmpty)
                    .font(.subheadline)

                    StatGrid(stats: [
                        ("Tires sold", trimmed(report.summary.qty)),
                        ("Amount", AppFormat.money(report.summary.amount)),
                        ("Sales tax", AppFormat.money(report.summary.salesTax)),
                        ("Total FET", AppFormat.money(report.summary.totalFet)),
                        ("Gross profit", AppFormat.money(report.summary.amount - report.summary.totalCost))
                    ])

                    SectionHeader("\(report.summary.lineCount) lines")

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
        .task { if selectedColumns.isEmpty { await loadPreferences() } }
        .sheet(isPresented: $showingColumns) {
            MonthlySalesColumnsSheet(columns: $selectedColumns)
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
            let report = try await MonthlySalesAPI().report(from: selection.from, to: selection.to)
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
    private func loadPreferences() async {
        guard let prefs = try? await UsersAPI().preferences(),
              let keys = prefs.monthlySalesColumns, !keys.isEmpty else {
            selectedColumns = MonthlySalesColumnKey.defaults
            return
        }
        selectedColumns = keys.compactMap { MonthlySalesColumnKey(rawValue: $0) }
        if selectedColumns.isEmpty {
            selectedColumns = MonthlySalesColumnKey.defaults
        }
    }

    @MainActor
    private func export(_ mode: ExportMode) async {
        guard canView, let snapshot, snapshot.data(for: period) != nil, !selectedColumns.isEmpty,
              activeRequest == nil, activeExport == nil, !Task.isCancelled else { return }
        let session = AppSessionIdentity(auth)
        let request = UUID()
        activeExport = request
        defer { if activeExport == request { activeExport = nil } }
        errorMessage = nil
        do {
            let url = try await MonthlySalesAPI().export(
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

enum MonthlySalesColumnKey: String, CaseIterable, Identifiable {
    case date = "date"
    case itemCode = "itemCode"
    case productCode = "productCode"
    case invoiceNo = "invoiceNo"
    case fulfillment = "fulfillment"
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

    var id: String { rawValue }

    var key: String { rawValue }

    var label: String {
        switch self {
        case .date: return "Date"
        case .itemCode: return "Item"
        case .productCode: return "Product"
        case .invoiceNo: return "Invoice #"
        case .fulfillment: return "Fulfillment"
        case .brand: return "Brand"
        case .pattern: return "Pattern"
        case .size: return "Size"
        case .pr: return "PR"
        case .loadIndex: return "Load index"
        case .salesPrice: return "Sales price"
        case .qty: return "Qty"
        case .amount: return "Amount"
        case .taxRate: return "Tax rate"
        case .salesTax: return "Sales tax"
        case .unitCost: return "Unit cost"
        case .totalCost: return "Total cost"
        case .paymentMethod: return "Payment"
        case .unitFet: return "Unit FET"
        case .totalFet: return "Total FET"
        }
    }

    func value(_ row: MonthlySalesRow) -> String {
        switch self {
        case .date: return AppFormat.shortDate(row.date)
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
        case .unitCost: return AppFormat.money(row.unitCost)
        case .totalCost: return AppFormat.money(row.totalCost)
        case .paymentMethod: return row.paymentMethod
        case .unitFet: return AppFormat.money(row.unitFet)
        case .totalFet: return AppFormat.money(row.totalFet)
        }
    }

    static var defaults: [MonthlySalesColumnKey] {
        [.date, .invoiceNo, .fulfillment, .brand, .size, .pattern, .amount, .paymentMethod]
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
            AdaptiveStack {
                Text(row.invoiceNo)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(AppFormat.money(row.amount))
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.text)
            }
            Text("\(row.brand) \(row.size) \(row.pattern)".trimmingCharacters(in: .whitespaces))
                .font(.footnote)
                .foregroundStyle(Theme.muted)
            EvenColumnGrid(minimumColumnWidth: 130, horizontalSpacing: Theme.Space.sm, verticalSpacing: Theme.Space.sm) {
                ForEach(columns) { column in
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        Text(column == .fulfillment ? i18n.t("accounting.monthlySales.fulfillment") : column.label)
                            .font(.caption2)
                            .foregroundStyle(Theme.muted)
                        if column == .fulfillment {
                            SaleFulfillmentBadge(fulfillment: row.fulfillment)
                        } else {
                            Text(column.value(row))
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

private struct MonthlySalesColumnsSheet: View {
    @EnvironmentObject private var i18n: I18nStore
    @Binding var columns: [MonthlySalesColumnKey]

    @Environment(\.dismiss) private var dismiss
    @State private var snapshot: [MonthlySalesColumnKey] = []
    @State private var saving = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Columns render in the order listed. The last visible column can't be hidden.")
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                }
                ForEach(columns) { column in
                    HStack {
                        Image(systemName: "line.3.horizontal")
                            .foregroundStyle(Theme.muted)
                        Text(column == .fulfillment ? i18n.t("accounting.monthlySales.fulfillment") : column.label)
                        Spacer()
                        Button {
                            remove(column)
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .foregroundStyle(canRemove ? Theme.danger : Theme.muted)
                        }
                        .disabled(!canRemove)
                    }
                }
                .onMove(perform: move)
                Section("Add column") {
                    let available = MonthlySalesColumnKey.allCases.filter { !columns.contains($0) }
                    if available.isEmpty {
                        Text("All columns are shown.").foregroundStyle(Theme.muted)
                    }
                    ForEach(available) { column in
                        Button {
                            columns.append(column)
                        } label: {
                            Label(column == .fulfillment ? i18n.t("accounting.monthlySales.fulfillment") : column.label, systemImage: "plus")
                        }
                    }
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(.red).font(.subheadline)
                    }
                }
            }
            .navigationTitle("Columns")
            .navigationBarTitleDisplayMode(.inline)
            .environment(\.editMode, .constant(.active))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        // Revert local edits; only Done persists.
                        columns = snapshot
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Saving..." : "Done") {
                        Task { await save() }
                    }
                    .disabled(saving || columns.isEmpty)
                }
            }
            .onAppear {
                snapshot = columns
            }
        }
    }

    private var canRemove: Bool {
        columns.count > 1
    }

    private func remove(_ column: MonthlySalesColumnKey) {
        guard canRemove else { return }
        columns.removeAll { $0 == column }
    }

    private func move(from source: IndexSet, to destination: Int) {
        columns.move(fromOffsets: source, toOffset: destination)
    }

    @MainActor
    private func save() async {
        saving = true
        errorMessage = nil
        do {
            _ = try await UsersAPI().updatePreferences(
                UserPreferencesPatch(monthlySalesColumns: columns.map(\.key))
            )
            snapshot = columns
            dismiss()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not save column preferences."
        }
        saving = false
    }
}

// MARK: - Commissions

struct CommissionsNativeView: View {
    @EnvironmentObject private var i18n: I18nStore
    private let pageSize = 25
    private let statuses: [(String, String)] = [
        ("", "common.all"),
        ("ACCRUED", "commission.accrued"),
        ("PAID", "status.PAID"),
        ("VOID", "commission.void")
    ]

    @State private var status = ""
    @State private var page = 1
    @State private var data: Paged<CommissionEntry>?
    @State private var loading = false
    @State private var requestID = 0
    @State private var errorMessage: String?

    private var totalPages: Int {
        guard let data, data.pageSize > 0 else { return 1 }
        return max(1, (data.total + data.pageSize - 1) / data.pageSize)
    }

    var body: some View {
        AdaptiveFilterList(page: data?.page, onRefresh: { await load() }) {
            statusFilter
        } rows: {
            if loading && data == nil {
                LoadingView(label: "Loading...")
            } else if let errorMessage, data == nil {
                RetryView(message: errorMessage) { Task { await load() } }
            } else if let data {
                if let errorMessage { InlineErrorText(message: errorMessage) }
                if data.items.isEmpty {
                    EmptyStateView(text: "No commissions found.")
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
                    page = max(1, data.page - 1)
                    Task { await load() }
                } onNext: {
                    page = min(totalPages, data.page + 1)
                    Task { await load() }
                }
            }
        }
        .background(Theme.background)
        .task {
            if data == nil { await load() }
        }
    }

    private var statusFilter: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Space.sm) {
                ForEach(statuses, id: \.0) { option in
                    CompactFilterChip(title: i18n.t(option.1), selected: status == option.0) {
                        guard status != option.0 else { return }
                        status = option.0
                        page = 1
                        Task { await load() }
                    }
                }
            }
            .padding(.horizontal, Theme.Space.lg)
            .padding(.vertical, Theme.Space.sm)
        }
        .background(Theme.background)
    }

    @MainActor
    private func load() async {
        requestID += 1
        let request = requestID
        loading = true
        errorMessage = nil
        do {
            let result = try await CommissionsAPI().list(
                status: status.nilIfBlank,
                page: page,
                pageSize: pageSize
            )
            guard request == requestID else { return }
            data = result
        } catch {
            guard request == requestID else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load commissions."
        }
        loading = false
    }
}

private struct CommissionRow: View {
    let entry: CommissionEntry

    var body: some View {
        Group {
            if let sale = entry.sale {
                NavigationLink(value: AppRoute.saleDetail(sale.id)) {
                    content(saleLabel: sale.ref ?? "Sale")
                }
            } else {
                content(saleLabel: entry.note?.isEmpty == false ? "Rollover" : "-")
            }
        }
        .padding(.vertical, Theme.Space.xs)
    }

    private func content(saleLabel: String) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            AdaptiveStack(alignment: .firstTextBaseline) {
                Text(entry.employee?.fullName ?? "Unknown employee")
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
                Text("\(AppFormat.shortDate(entry.createdAt)) · \(saleLabel)")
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
        case "GROSS_PROFIT": return "Gross profit"
        case "REVENUE": return "Revenue"
        default: return basis.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    private func statusLabel(_ status: String) -> String {
        status.replacingOccurrences(of: "_", with: " ").capitalized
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
                    .onDelete(perform: delete)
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

    private func delete(_ offsets: IndexSet) {
        let targets = offsets.map { brands[$0] }
        Task {
            for brand in targets {
                _ = try? await BrandsAPI().remove(id: brand.id)
            }
            await load()
        }
    }
}

private struct BrandEditorView: View {
    let brand: BrandInfo?
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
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
                        .disabled(saving || name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear(perform: seed)
        }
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
    @State private var attributes: [TireAttribute] = []
    @State private var loaded = false
    @State private var errorMessage: String?
    @State private var addingKind: String?
    @State private var renameTarget: TireAttribute?
    @State private var renameText = ""

    private let kinds: [(String, String)] = [
        ("CATEGORY", "Category"),
        ("POSITION", "Position"),
        ("SEGMENT", "Segment")
    ]

    var body: some View {
        Group {
            if !loaded {
                LoadingView(label: "Loading...")
            } else if let errorMessage, attributes.isEmpty {
                RetryView(message: errorMessage) { Task { await load() } }
            } else {
                List {
                    ForEach(kinds, id: \.0) { kind, title in
                        Section {
                            ForEach(attributes.filter { $0.kind == kind }) { attr in
                                attributeRow(attr)
                            }
                            Button {
                                addingKind = kind
                            } label: {
                                Label("Add \(title.lowercased())", systemImage: "plus.circle")
                            }
                        } header: {
                            Text(title)
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .task { if !loaded { await load() } }
        .sheet(item: Binding(get: { addingKind.map { KindBox(kind: $0) } }, set: { addingKind = $0?.kind })) { box in
            TireAttributeEditorView(kind: box.kind) {
                addingKind = nil
                Task { await load() }
            }
        }
        .alert("Rename label", isPresented: Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } })) {
            TextField("Label", text: $renameText)
            Button("Cancel", role: .cancel) { renameTarget = nil }
            Button("Save") { Task { await commitRename() } }
        }
    }

    private func attributeRow(_ attr: TireAttribute) -> some View {
        AdaptiveStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(attr.label).foregroundStyle(Theme.text)
                Text(attr.value).font(.caption).foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text("\(attr.usageCount)").font(.caption).foregroundStyle(Theme.muted)
            Button {
                Task { await toggle(attr) }
            } label: {
                Text(attr.active ? "Active" : "Off")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(attr.active ? Theme.primary : Theme.muted)
            }
            .buttonStyle(.borderless)
        }
        .swipeActions {
            Button("Delete", role: .destructive) { Task { await remove(attr) } }
            Button("Rename") {
                renameText = attr.label
                renameTarget = attr
            }
            .tint(Theme.primary)
        }
    }

    @MainActor
    private func load() async {
        do {
            attributes = try await TireAttributesAPI().list()
            errorMessage = nil
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load attributes."
        }
        loaded = true
    }

    @MainActor
    private func toggle(_ attr: TireAttribute) async {
        _ = try? await TireAttributesAPI().update(id: attr.id, body: TireAttributePatchInput(label: nil, active: !attr.active))
        await load()
    }

    @MainActor
    private func remove(_ attr: TireAttribute) async {
        _ = try? await TireAttributesAPI().remove(id: attr.id)
        await load()
    }

    @MainActor
    private func commitRename() async {
        guard let target = renameTarget else { return }
        let label = renameText.trimmingCharacters(in: .whitespaces)
        renameTarget = nil
        _ = try? await TireAttributesAPI().update(id: target.id, body: TireAttributePatchInput(label: label.isEmpty ? target.value : label, active: nil))
        await load()
    }
}

private struct KindBox: Identifiable {
    let kind: String
    var id: String { kind }
}

private struct TireAttributeEditorView: View {
    let kind: String
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var value = ""
    @State private var label = ""
    @State private var saving = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Value (e.g. LONG_HAUL)", text: $value).textInputAutocapitalization(.characters)
                    TextField("Label (e.g. Long Haul)", text: $label)
                } header: {
                    Text(kind.capitalized)
                } footer: {
                    Text("Value is the stored code; label is shown in the app.")
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red).font(.subheadline)
                }
            }
            .navigationTitle("New \(kind.capitalized)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                        .disabled(saving || value.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    @MainActor
    private func save() async {
        saving = true
        errorMessage = nil
        let trimmedValue = value.trimmingCharacters(in: .whitespaces)
        let trimmedLabel = label.trimmingCharacters(in: .whitespaces)
        do {
            _ = try await TireAttributesAPI().create(
                TireAttributeCreateInput(kind: kind, value: trimmedValue, label: trimmedLabel.isEmpty ? trimmedValue : trimmedLabel)
            )
            onSaved()
            dismiss()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not save."
        }
        saving = false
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
