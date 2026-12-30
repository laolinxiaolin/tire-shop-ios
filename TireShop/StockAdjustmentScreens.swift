import SwiftUI

private enum StockAdjustEntryMode: String, CaseIterable, Identifiable {
    case delta
    case counted

    var id: String { rawValue }
}

private struct StockAdjustDraftLine: Identifiable {
    var sku: TireSku
    var value = ""
    var note = ""

    var id: String { sku.id }

    func onHand(at location: String) -> Int {
        sku.inventory.first { $0.location == location }?.qtyOnHand ?? 0
    }

    func delta(mode: StockAdjustEntryMode, location: String) -> Int {
        (try? StockAdjustmentValue.delta(value, counted: mode == .counted, onHand: onHand(at: location))) ?? 0
    }

    func validationError(mode: StockAdjustEntryMode, location: String) -> String? {
        do {
            _ = try StockAdjustmentValue.delta(value, counted: mode == .counted, onHand: onHand(at: location))
            return nil
        } catch { return error.localizedDescription }
    }
}

struct StockAdjustBatchNativeView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore

    let initialSkuIDs: [String]
    let initialLocation: String?

    @State private var warehouses: [Warehouse] = []
    @State private var location: String
    @State private var reason: StockAdjustReason = "ADJUSTMENT"
    @State private var mode: StockAdjustEntryMode = .delta
    @State private var batchNote = ""
    @State private var lines: [StockAdjustDraftLine] = []
    @State private var q = ""
    @State private var searchResults: [TireSku] = []
    @State private var searchTask: Task<Void, Never>?
    @State private var loading = true
    @State private var searching = false
    @State private var saving = false
    @State private var errorMessage: String?
    @State private var posted: StockAdjustBatchResult?
    @State private var submittedForApproval = false

    init(initialSkuIDs: [String] = [], initialLocation: String? = nil) {
        self.initialSkuIDs = initialSkuIDs
        self.initialLocation = initialLocation
        _location = State(initialValue: initialLocation ?? "")
    }

    /// The lines that actually move stock, plus what they add up to. Resolved
    /// in one pass: the editor read the changed set, the net change, and the
    /// first short line separately, rebuilding the tuple array each time.
    private struct BatchSummary {
        var changed: [(line: StockAdjustDraftLine, delta: Int)] = []
        var totalDelta = 0
        var shortLine: StockAdjustDraftLine?
        var invalidLine: StockAdjustDraftLine?
    }

    private var batchSummary: BatchSummary {
        var summary = BatchSummary()
        for line in lines {
            if line.validationError(mode: mode, location: location) != nil {
                summary.invalidLine = summary.invalidLine ?? line
                continue
            }
            let delta = line.delta(mode: mode, location: location)
            guard delta != 0 else { continue }

            summary.changed.append((line, delta))
            let total = summary.totalDelta.addingReportingOverflow(delta)
            if total.overflow {
                summary.invalidLine = summary.invalidLine ?? line
                continue
            }
            summary.totalDelta = total.partialValue
            let reserved = line.sku.inventory.first { $0.location == location }?.qtyReserved ?? 0
            if summary.shortLine == nil, line.onHand(at: location) + delta < reserved {
                summary.shortLine = line
            }
        }
        return summary
    }

    var body: some View {
        Group {
            if loading {
                LoadingView(label: i18n.t("common.loading"))
            } else if let posted {
                postedView(posted)
            } else if submittedForApproval {
                approvalView
            } else {
                editor
            }
        }
        .navigationTitle(i18n.t("stockAdjust.title"))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if loading { await loadSetup() }
        }
        .onChange(of: location) { _, _ in
            searchResults = []
            scheduleSearch()
        }
        .onDisappear {
            searchTask?.cancel()
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    StockAdjustmentsLogNativeView()
                } label: {
                    Label(i18n.t("stockAdjust.viewLog"), systemImage: "clock.arrow.circlepath")
                }
            }
        }
    }

    private var editor: some View {
        let summary = batchSummary
        return List {
            Section {
                Text(i18n.t("stockAdjust.description"))
                    .font(.subheadline)
                    .foregroundStyle(Theme.muted)
            }

            Section(i18n.t("stockAdjust.batch")) {
                if warehouses.isEmpty {
                    Text(i18n.t("stockAdjust.noWarehouses"))
                        .foregroundStyle(Theme.danger)
                } else {
                    WarehousePicker(title: i18n.t("inventory.warehouse"), selection: $location,
                                    warehouses: warehouses)
                        .disabled(!lines.isEmpty || saving)
                    if !lines.isEmpty, warehouses.count > 1 {
                        Text(i18n.shop("Remove all lines to change warehouses.", "请先清空明细再更换仓库。"))
                            .font(.footnote).foregroundStyle(Theme.muted)
                    }
                }

                Picker(i18n.t("inventory.reason"), selection: $reason) {
                    Text(i18n.t("adjust.reason.ADJUSTMENT")).tag("ADJUSTMENT")
                    Text(i18n.t("adjust.reason.PURCHASE")).tag("PURCHASE")
                    Text(i18n.t("adjust.reason.RETURN")).tag("RETURN")
                }

                Picker(i18n.t("stockAdjust.entryMode"), selection: $mode) {
                    Text(i18n.t("stockAdjust.modeDelta")).tag(StockAdjustEntryMode.delta)
                    Text(i18n.t("stockAdjust.modeCount")).tag(StockAdjustEntryMode.counted)
                }
                .adaptivePickerStyle()

                Text(
                    mode == .delta
                        ? i18n.t("stockAdjust.modeDeltaHint")
                        : i18n.t("stockAdjust.modeCountHint")
                )
                .font(.caption)
                .foregroundStyle(Theme.muted)

                TextField(
                    i18n.t("stockAdjust.batchNotePlaceholder"),
                    text: $batchNote,
                    axis: .vertical
                )
            }

            Section {
                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(Theme.muted)
                    TextField(i18n.t("stockAdjust.addSku"), text: $q)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: q) { _, _ in scheduleSearch() }
                    if searching {
                        ProgressView()
                    }
                }

                ForEach(searchResults) { sku in
                    Button {
                        add(sku)
                    } label: {
                        AdaptiveStack {
                            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                                Text("\(sku.brand) \(sku.model) · \(sku.size)")
                                    .foregroundStyle(Theme.text)
                                Text(sku.sku)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(Theme.muted)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Text(i18n.t("stockAdjust.atWarehouse", [
                                "n": onHand(sku, at: location),
                                "wh": location
                            ]))
                            .font(.caption)
                            .foregroundStyle(Theme.muted)
                            Image(systemName: "plus.circle.fill")
                                .foregroundStyle(Theme.primary)
                        }
                    }
                    .disabled(lines.contains { $0.id == sku.id })
                }
            } header: {
                Text(i18n.t("stockAdjust.addTires"))
            }

            Section {
                if lines.isEmpty {
                    Text(i18n.t("stockAdjust.noLines"))
                        .foregroundStyle(Theme.muted)
                } else {
                    ForEach($lines) { $line in
                        StockAdjustDraftLineEditor(
                            line: $line,
                            mode: mode,
                            location: location,
                            onRemove: {
                                lines.removeAll { $0.id == line.id }
                            }
                        )
                    }
                }
            } header: {
                Text(i18n.t("stockAdjust.totals", ["n": summary.changed.count]))
            } footer: {
                if let shortLine = summary.shortLine {
                    Text(i18n.t("stockAdjust.short", [
                        "sku": shortLine.sku.sku,
                        "wh": location
                    ]))
                    .foregroundStyle(Theme.danger)
                } else if !lines.isEmpty {
                    Text(i18n.t("stockAdjust.netChange", ["n": signed(summary.totalDelta)]))
                }
            }

            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .foregroundStyle(Theme.danger)
                }
            }

            Section {
                Button {
                    Task { await submit() }
                } label: {
                    HStack {
                        Spacer()
                        if saving {
                            ProgressView()
                        } else {
                            Label(
                                i18n.t("stockAdjust.post", ["n": summary.changed.count]),
                                systemImage: "checkmark.circle.fill"
                            )
                        }
                        Spacer()
                    }
                }
                .disabled(
                    saving || !auth.canActOrRequest("inventory.adjust")
                        || summary.changed.isEmpty
                        || summary.shortLine != nil
                        || summary.invalidLine != nil
                        || !warehouses.contains(where: { $0.code == location })
                )
            }
        }
    }

    private func postedView(_ result: StockAdjustBatchResult) -> some View {
        List {
            Section {
                Label(
                    i18n.t("stockAdjust.posted", [
                        "ref": result.ref,
                        "n": result.skus,
                        "wh": result.location
                    ]),
                    systemImage: "checkmark.circle.fill"
                )
                .foregroundStyle(Theme.success)
            }

            Section(result.ref) {
                ForEach(result.lines, id: \.skuId) { line in
                    RowLine(
                        title: line.sku ?? line.skuId,
                        subtitle: line.note,
                        trailing: "\(line.qtyBefore) → \(line.qtyAfter)"
                    )
                }
            }

            Section {
                Button(i18n.t("stockAdjust.another")) {
                    reset()
                }

                NavigationLink {
                    StockAdjustmentsLogNativeView()
                } label: {
                    Label(i18n.t("stockAdjust.viewLog"), systemImage: "clock.arrow.circlepath")
                }
            }
        }
    }

    private var approvalView: some View {
        List {
            Section {
                Label(
                    i18n.t("adjust.submittedForApproval"),
                    systemImage: "hourglass.circle.fill"
                )
                .foregroundStyle(Theme.primary)
                Text(i18n.t("adjust.approvalBody"))
                    .font(.subheadline)
                    .foregroundStyle(Theme.muted)
            }

            Section {
                Button(i18n.t("stockAdjust.another")) {
                    reset()
                }
            }
        }
    }

    private func signed(_ value: Int) -> String {
        value > 0 ? "+\(value)" : "\(value)"
    }

    private func onHand(_ sku: TireSku, at location: String) -> Int {
        sku.inventory.first { $0.location == location }?.qtyOnHand ?? 0
    }

    private func add(_ sku: TireSku) {
        guard !lines.contains(where: { $0.id == sku.id }) else { return }
        lines.append(StockAdjustDraftLine(sku: sku))
        q = ""
        searchResults = []
        searchTask?.cancel()
    }

    private func scheduleSearch() {
        searchTask?.cancel()
        guard q.nilIfBlank != nil else {
            searchResults = []
            searching = false
            return
        }
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await search()
        }
    }

    @MainActor
    private func loadSetup() async {
        loading = true
        errorMessage = nil
        defer { loading = false }

        do {
            let active = try await WarehousesAPI().list(activeOnly: true)
            guard !Task.isCancelled else { return }
            warehouses = active.filter { !auth.isLocal || $0.code == auth.localWarehouseCode }
            if let initialLocation, !warehouses.contains(where: { $0.code == initialLocation }) {
                warehouses = []
                errorMessage = i18n.shop("The selected warehouse is unavailable.", "所选仓库不可用。")
                return
            }
            let home = auth.localWarehouseCode ?? auth.user?.homeWarehouse
            location = initialLocation ?? warehouses.first { $0.code == home }?.code
                ?? warehouses.first(where: \.isDefault)?.code ?? warehouses.first?.code ?? ""

            if !initialSkuIDs.isEmpty, !location.isEmpty {
                let page = try await InventoryAPI().listSkus(
                    ids: initialSkuIDs,
                    location: location,
                    page: 1,
                    pageSize: 1000
                )
                guard !Task.isCancelled else { return }
                guard Set(page.items.map(\.id)) == Set(initialSkuIDs) else {
                    errorMessage = i18n.shop("Some selected tires are unavailable. Review the selection.", "部分所选轮胎不可用，请检查选择。")
                    return
                }
                lines = page.items.map { StockAdjustDraftLine(sku: $0) }
            }
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription
                ?? "Could not prepare the stock adjustment."
        }
    }

    @MainActor
    private func search() async {
        guard let query = q.nilIfBlank, let warehouse = location.nilIfBlank else {
            searchResults = []
            return
        }
        searching = true
        defer { searching = false }

        do {
            let page = try await InventoryAPI().listSkus(q: query, location: warehouse, page: 1, pageSize: 30)
            guard !Task.isCancelled, warehouse == location, query == q.nilIfBlank else { return }
            searchResults = page.items
        } catch {
            guard !Task.isCancelled else { return }
            searchResults = []
        }
    }

    @MainActor
    private func submit() async {
        let summary = batchSummary
        guard !saving, auth.canActOrRequest("inventory.adjust"), warehouses.contains(where: { $0.code == location }),
              !auth.isLocal || location == auth.localWarehouseCode, !summary.changed.isEmpty, summary.shortLine == nil, summary.invalidLine == nil else { return }
        saving = true
        errorMessage = nil
        defer { saving = false }

        do {
            let outcome = try await InventoryAPI().adjustBatch(StockAdjustBatchInput(
                lines: summary.changed.map {
                    StockAdjustBatchLineInput(
                        skuId: $0.line.sku.id,
                        delta: $0.delta,
                        note: $0.line.note.nilIfBlank
                    )
                },
                reason: reason,
                location: location.nilIfBlank,
                note: batchNote.nilIfBlank
            ))

            switch outcome {
            case .immediate(let result):
                posted = result
            case .approval:
                submittedForApproval = true
            }
            lines = []
            batchNote = ""
            q = ""
            searchResults = []
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription
                ?? "Could not post the stock adjustment."
        }
    }

    private func reset() {
        posted = nil
        submittedForApproval = false
        errorMessage = nil
        lines = []
        batchNote = ""
    }
}

private struct StockAdjustDraftLineEditor: View {
    @EnvironmentObject private var i18n: I18nStore
    @Binding var line: StockAdjustDraftLine
    let mode: StockAdjustEntryMode
    let location: String
    let onRemove: () -> Void

    private var onHand: Int {
        line.onHand(at: location)
    }

    private var delta: Int {
        line.delta(mode: mode, location: location)
    }

    private var resulting: Int {
        onHand + delta
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            AdaptiveStack(alignment: .top) {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text("\(line.sku.brand) \(line.sku.model) · \(line.sku.size)")
                        .font(.subheadline.weight(.semibold))
                    Text(line.sku.sku)
                        .font(.caption.monospaced())
                        .foregroundStyle(Theme.muted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button(role: .destructive, action: onRemove) {
                    Image(systemName: "trash")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(i18n.t("common.delete"))
                .buttonStyle(.borderless)
            }

            LabeledContent(i18n.t("stockAdjust.onHand"), value: onHand.formatted())

            let quantityLabel = i18n.t(mode == .delta ? "stockAdjust.change" : "stockAdjust.counted")
            AdaptiveStack {
                Text(quantityLabel)
                    .foregroundStyle(Theme.muted)
                    .accessibilityHidden(true)
                TextField(quantityLabel, text: $line.value)
                    .keyboardType(.numbersAndPunctuation)
                    .multilineTextAlignment(.trailing)
                    .textFieldStyle(.roundedBorder)
                    .frame(minHeight: 44)
            }

            AdaptiveStack {
                Text(i18n.t("stockAdjust.newQty"))
                    .foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(line.value.nilIfBlank == nil || line.validationError(mode: mode, location: location) != nil
                     ? "—" : "\(resulting) (\(signed(delta)))")
                    .font(.subheadline.monospacedDigit())
                    .fontWeight(.semibold)
                    .foregroundStyle(resulting < 0 ? Theme.danger : Theme.text)
            }

            if let error = line.validationError(mode: mode, location: location) {
                Text(error).font(.caption).foregroundStyle(Theme.danger)
            }

            TextField(
                i18n.t("stockAdjust.lineNotePlaceholder"),
                text: $line.note,
                axis: .vertical
            )
            .font(.subheadline)
        }
        .padding(.vertical, Theme.Space.xs)
    }

    private func signed(_ value: Int) -> String {
        value > 0 ? "+\(value)" : "\(value)"
    }
}

struct SkuHistoryNativeView: View {
    @EnvironmentObject private var auth: AuthStore
    @State private var page = 1
    @EnvironmentObject private var i18n: I18nStore
    let skuId: String
    var location: String? = nil

    var body: some View {
        AsyncContentView(load: load) { history in
            List {
                Section {
                    RowLine(
                        title: "\(history.sku.brand) \(history.sku.model)",
                        subtitle: "\(history.sku.size) · \(history.sku.sku)",
                        trailing: "\(history.onHand) \(i18n.t("inventory.onHand"))"
                    )
                }

                if history.items.isEmpty {
                    Section {
                        Text(i18n.t("inventory.history.none"))
                            .foregroundStyle(Theme.muted)
                    }
                } else {
                    Section(i18n.t("inventory.history.movements")) {
                        ForEach(history.items) { movement in
                            movementRow(movement)
                        }
                    }
                }
                AccountingPager(page: $page, total: history.total, size: history.pageSize)
            }
            .navigationTitle(i18n.t("inventory.history.title"))
            .navigationBarTitleDisplayMode(.inline)
        }
        .id(page)
    }

    @ViewBuilder
    private func movementRow(_ movement: SkuMovement) -> some View {
        if movement.refType == "stock-adjust-batch" {
            NavigationLink {
                StockAdjustmentsLogNativeView()
            } label: {
                SkuMovementRow(movement: movement, reason: reason(movement))
            }
        } else if let route = referenceRoute(movement) {
            NavigationLink(value: route) {
                SkuMovementRow(movement: movement, reason: reason(movement))
            }
        } else {
            SkuMovementRow(movement: movement, reason: reason(movement))
        }
    }

    private func load() async throws -> SkuHistory {
        try await InventoryAPI().skuHistory(id: skuId, location: auth.localWarehouseCode ?? location, page: page, pageSize: 50)
    }

    private func reason(_ movement: SkuMovement) -> String {
        let normalizedType = movement.refType?.replacingOccurrences(of: "reversal:", with: "") ?? ""
        if movement.reason == "RETURN", normalizedType == "sale-void" || normalizedType == "sale-reverse" {
            return i18n.t("adjust.reason.SALE_REVERSAL")
        }
        switch movement.reason {
        case "PURCHASE": return i18n.t("adjust.reason.PURCHASE")
        case "ADJUSTMENT": return i18n.t("adjust.reason.ADJUSTMENT")
        case "RETURN": return i18n.t("adjust.reason.RETURN")
        case "SALE": return i18n.t("adjust.reason.SALE")
        case "TRANSFER": return i18n.shop("Transfer", "调拨")
        default: return movement.reason.capitalized
        }
    }

    private func referenceRoute(_ movement: SkuMovement) -> AppRoute? {
        guard
            let refType = movement.refType?.replacingOccurrences(of: "reversal:", with: ""),
            let rawId = movement.refId?.nilIfBlank
        else { return nil }

        let id = String(rawId.split(separator: ":").first ?? Substring(rawId))
        if auth.has("sales.view"), refType.hasPrefix("sale") { return .saleDetail(id) }
        if auth.has("purchasing.view"), refType == "Container" || refType.hasPrefix("container") { return .containerDetail(id) }
        if auth.has("returns.view"), refType.hasPrefix("return") { return .returnDetail(id) }
        if auth.has("inventory.count.view"), refType == "inventory-count" { return .inventoryCountDetail(id) }
        if auth.has("transfers.view"), refType == "stock-transfer" { return .transferDetail(id) }
        return nil
    }
}

private struct SkuMovementRow: View {
    let movement: SkuMovement
    let reason: String

    var body: some View {
        AdaptiveStack(alignment: .top, spacing: Theme.Space.md) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                AdaptiveStack {
                    Text(reason)
                        .font(.subheadline.weight(.semibold))
                    if let reference = movement.refLabel?.nilIfBlank {
                        Text(reference)
                            .font(.caption.monospaced())
                            .foregroundStyle(Theme.primary)
                    }
                }

                Text(AppFormat.dateTime(movement.date))
                    .font(.caption)
                    .foregroundStyle(Theme.muted)

                if let note = movement.note?.nilIfBlank {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                }

                if let user = movement.user?.nilIfBlank {
                    Text(user)
                        .font(.caption2)
                        .foregroundStyle(Theme.muted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            DeltaText(value: movement.delta)
        }
        .padding(.vertical, Theme.Space.xs)
    }
}

struct StockAdjustmentsLogNativeView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore

    @State private var q = ""
    @State private var location = ""
    @State private var warehouses: [Warehouse] = []
    @State private var items: [StockAdjustBatch] = []
    @State private var page = 1
    @State private var generation = UUID()
    private let pageSize = 50
    @State private var total = 0
    @State private var expandedRefs: Set<String> = []
    @State private var loaded = false
    @State private var loading = false
    @State private var errorMessage: String?
    @State private var searchTask: Task<Void, Never>?

    var body: some View {
        Group {
            if loading && !loaded {
                LoadingView(label: i18n.t("common.loading"))
            } else if let errorMessage, !loaded {
                RetryView(message: errorMessage) { Task { await load() } }
            } else {
                list
            }
        }
        .navigationTitle(i18n.t("adjustLog.title"))
        .navigationBarTitleDisplayMode(.inline)
        .task { if !loaded { await loadSetup() } }
        .onChange(of: page) { _, _ in Task { await load() } }
        .onDisappear {
            searchTask?.cancel()
        }
        .toolbar {
            if auth.canActOrRequest("inventory.adjust") {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        StockAdjustBatchNativeView()
                    } label: {
                        Label(i18n.t("inventory.stockAdjust"), systemImage: "plus.forwardslash.minus")
                    }
                }
            }
        }
    }

    private var list: some View {
        List {
            Section {
                Text(i18n.t("adjustLog.description"))
                    .font(.subheadline)
                    .foregroundStyle(Theme.muted)

                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(Theme.muted)
                    TextField(i18n.t("adjustLog.search"), text: $q)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: q) { _, _ in scheduleSearch() }
                }

                if !auth.isLocal, warehouses.count > 1 {
                    WarehousePicker(title: i18n.t("inventory.warehouse"), selection: $location,
                                    warehouses: warehouses, placeholder: i18n.t("inventory.allWarehouses"))
                    .onChange(of: location) { _, _ in
                        if page == 1 { Task { await load() } } else { page = 1 }
                    }
                }

                Text(i18n.t("stockAdjust.batchCount", ["n": total]))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Theme.muted)
            }

            if items.isEmpty && loaded {
                Section {
                    Text(i18n.t("adjustLog.empty"))
                        .foregroundStyle(Theme.muted)
                }
            } else {
                ForEach(items) { batch in
                    Section {
                        DisclosureGroup(
                            isExpanded: Binding(
                                get: { expandedRefs.contains(batch.ref) },
                                set: { expanded in
                                    if expanded {
                                        expandedRefs.insert(batch.ref)
                                    } else {
                                        expandedRefs.remove(batch.ref)
                                    }
                                }
                            )
                        ) {
                            ForEach(batch.lines) { line in
                                NavigationLink {
                                    SkuHistoryNativeView(skuId: line.skuId, location: batch.location)
                                } label: {
                                    AdaptiveStack(alignment: .top) {
                                        VStack(alignment: .leading, spacing: Theme.Space.xs) {
                                            Text("\(line.brand) \(line.model) · \(line.size)")
                                                .font(.subheadline.weight(.semibold))
                                            Text(line.sku)
                                                .font(.caption.monospaced())
                                                .foregroundStyle(Theme.muted)
                                            if let note = line.note?.nilIfBlank {
                                                Text(note)
                                                    .font(.caption)
                                                    .foregroundStyle(Theme.muted)
                                            }
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        DeltaText(value: line.delta)
                                    }
                                }
                            }
                        } label: {
                            StockAdjustBatchSummary(batch: batch)
                        }
                    }
                }
            }

            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .foregroundStyle(Theme.danger)
                }
            }
            AccountingPager(page: $page, total: total, size: pageSize)
        }
        .refreshable { await load() }
    }

    private func scheduleSearch() {
        searchTask?.cancel()
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            if page == 1 { await load() } else { page = 1 }
        }
    }

    @MainActor
    private func loadSetup() async {
        warehouses = (try? await WarehousesAPI().list(activeOnly: true)) ?? []
        await load()
    }

    @MainActor
    private func load() async {
        let token = UUID()
        generation = token
        let warehouse = auth.localWarehouseCode ?? location.nilIfBlank
        let requestedPage = page
        let query = q.nilIfBlank
        loading = true
        errorMessage = nil
        items = []
        defer { if generation == token { loading = false } }

        do {
            let page = try await InventoryAPI().listAdjustmentBatches(
                q: query,
                location: warehouse,
                page: requestedPage,
                pageSize: pageSize
            )
            guard !Task.isCancelled, generation == token, requestedPage == self.page,
                  query == q.nilIfBlank, warehouse == (auth.localWarehouseCode ?? location.nilIfBlank) else { return }
            items = page.items
            total = page.total
            expandedRefs.formIntersection(Set(page.items.map(\.ref)))
            loaded = true
        } catch {
            guard !Task.isCancelled, generation == token else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription
                ?? "Could not load stock adjustments."
            loaded = !items.isEmpty
        }
    }
}

private struct StockAdjustBatchSummary: View {
    @EnvironmentObject private var i18n: I18nStore
    let batch: StockAdjustBatch

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            AdaptiveStack {
                Text(batch.ref)
                    .font(.subheadline.monospaced().weight(.semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                DeltaText(value: batch.totalDelta)
            }

            Text(AppFormat.dateTime(batch.at))
                .font(.caption)
                .foregroundStyle(Theme.muted)

            AdaptiveStack {
                Text([batch.user ?? "—", batch.location ?? "—", reasonLabel(batch.reason)].joined(separator: " · "))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(i18n.t("stockAdjust.tireCount", ["n": batch.skus]))
            }
            .font(.caption)
            .foregroundStyle(Theme.muted)
        }
        .padding(.vertical, Theme.Space.xs)
    }

    private func reasonLabel(_ reason: String?) -> String {
        guard let reason else { return "—" }
        return i18n.t("adjust.reason.\(reason)")
    }
}

private struct DeltaText: View {
    let value: Int

    var body: some View {
        Text(value > 0 ? "+\(value)" : "\(value)")
            .font(.subheadline.monospacedDigit().weight(.semibold))
            .foregroundStyle(value > 0 ? Theme.success : value < 0 ? Theme.danger : Theme.muted)
    }
}
