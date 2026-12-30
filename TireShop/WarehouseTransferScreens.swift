import Foundation
import SwiftUI

// MARK: - Warehouses

struct WarehousesNativeView: View {
    @EnvironmentObject private var auth: AuthStore

    @State private var warehouses: [Warehouse] = []
    @State private var loaded = false
    @State private var loading = false
    @State private var errorMessage: String?
    @State private var editorTarget: WarehouseEditorTarget?
    @State private var warehouseToDeactivate: Warehouse?
    @State private var workingWarehouseId: String?

    private var canManage: Bool { auth.has("warehouses.manage") }

    var body: some View {
        Group {
            if !loaded {
                LoadingView(label: "Loading warehouses...")
            } else if let errorMessage, warehouses.isEmpty {
                RetryView(message: errorMessage) { Task { await load() } }
            } else {
                List {
                    Section {
                        Text("Warehouses are the stock locations used by sales, counts, purchasing, and transfers. The default is used when no location is selected.")
                            .font(.subheadline)
                            .foregroundStyle(Theme.muted)
                    }

                    if let errorMessage {
                        Section {
                            Label(errorMessage, systemImage: "exclamationmark.triangle")
                                .font(.subheadline)
                                .foregroundStyle(Theme.danger)
                        }
                    }

                    if warehouses.isEmpty {
                        Section {
                            Text("No warehouses found.")
                                .foregroundStyle(Theme.muted)
                        }
                    } else {
                        Section("Locations") {
                            ForEach(warehouses) { warehouse in
                                WarehouseRow(
                                    warehouse: warehouse,
                                    working: workingWarehouseId == warehouse.id
                                )
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    guard canManage else { return }
                                    editorTarget = WarehouseEditorTarget(warehouse: warehouse)
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    if canManage {
                                        Button {
                                            editorTarget = WarehouseEditorTarget(warehouse: warehouse)
                                        } label: {
                                            Label("Edit", systemImage: "pencil")
                                        }
                                        .tint(Theme.primary)

                                        if !warehouse.isDefault {
                                            Button {
                                                if warehouse.active {
                                                    warehouseToDeactivate = warehouse
                                                } else {
                                                    Task { await setActive(warehouse, active: true) }
                                                }
                                            } label: {
                                                Label(
                                                    warehouse.active ? "Deactivate" : "Reactivate",
                                                    systemImage: warehouse.active ? "pause.circle" : "play.circle"
                                                )
                                            }
                                            .tint(warehouse.active ? Theme.danger : Theme.success)
                                        }
                                    }
                                }
                                .swipeActions(edge: .leading, allowsFullSwipe: false) {
                                    if canManage, warehouse.active, !warehouse.isDefault {
                                        Button {
                                            Task { await makeDefault(warehouse) }
                                        } label: {
                                            Label("Make default", systemImage: "star")
                                        }
                                        .tint(Theme.success)
                                    }
                                }
                            }
                        }

                        Section("Inventory totals") {
                            LabeledContent("On hand", value: warehouses.reduce(0) { $0 + $1.qtyOnHand }.formatted())
                            LabeledContent("Reserved", value: warehouses.reduce(0) { $0 + $1.qtyReserved }.formatted())
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .refreshable { await load() }
            }
        }
        .background(Theme.background)
        .toolbar {
            if canManage {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        editorTarget = WarehouseEditorTarget(warehouse: nil)
                    } label: {
                        Label("New warehouse", systemImage: "plus")
                    }
                }
            }
        }
        .sheet(item: $editorTarget) { target in
            WarehouseEditorNativeView(warehouse: target.warehouse) {
                Task { await load() }
            }
        }
        .alert(
            "Deactivate warehouse?",
            isPresented: Binding(
                get: { warehouseToDeactivate != nil },
                set: { if !$0 { warehouseToDeactivate = nil } }
            ),
            presenting: warehouseToDeactivate
        ) { warehouse in
            Button("Deactivate", role: .destructive) {
                warehouseToDeactivate = nil
                Task { await setActive(warehouse, active: false) }
            }
            Button("Cancel", role: .cancel) {
                warehouseToDeactivate = nil
            }
        } message: { warehouse in
            Text("\(warehouse.code) will disappear from pickers. Existing history will be kept.")
        }
        .task {
            if !loaded { await load() }
        }
    }

    @MainActor
    private func load() async {
        guard !loading else { return }
        loading = true
        defer {
            loaded = true
            loading = false
        }

        do {
            warehouses = try await WarehousesAPI().list()
            errorMessage = nil
        } catch {
            errorMessage = transferErrorMessage(error, fallback: "Could not load warehouses.")
        }
    }

    @MainActor
    private func makeDefault(_ warehouse: Warehouse) async {
        workingWarehouseId = warehouse.id
        errorMessage = nil
        defer { workingWarehouseId = nil }

        do {
            _ = try await WarehousesAPI().setDefault(id: warehouse.id)
            await load()
        } catch {
            errorMessage = transferErrorMessage(error, fallback: "Could not change the default warehouse.")
        }
    }

    @MainActor
    private func setActive(_ warehouse: Warehouse, active: Bool) async {
        workingWarehouseId = warehouse.id
        errorMessage = nil
        defer { workingWarehouseId = nil }

        do {
            _ = try await WarehousesAPI().update(
                id: warehouse.id,
                body: WarehousePatchInput(name: nil, notes: nil, active: active)
            )
            await load()
        } catch {
            errorMessage = transferErrorMessage(error, fallback: "Could not update the warehouse.")
        }
    }
}

private struct WarehouseEditorTarget: Identifiable {
    let id: String
    let warehouse: Warehouse?

    init(warehouse: Warehouse?) {
        self.warehouse = warehouse
        id = warehouse?.id ?? "new"
    }
}

private struct WarehouseRow: View {
    @EnvironmentObject private var i18n: I18nStore
    let warehouse: Warehouse
    let working: Bool

    var body: some View {
        AdaptiveStack(alignment: .top, spacing: Theme.Space.md) {
            Image(systemName: warehouse.isDefault ? "building.2.fill" : "building.2")
                .font(.title3)
                .foregroundStyle(warehouse.active ? Theme.primary : Theme.muted)
                .frame(minWidth: 28)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                AdaptiveStack(spacing: Theme.Space.sm) {
                    Text(warehouse.code)
                        .font(.body.monospaced().weight(.semibold))
                        .foregroundStyle(Theme.text)

                    if warehouse.isDefault {
                        TransferBadge(text: "Default", color: Theme.success)
                    }

                    if !warehouse.active {
                        TransferBadge(text: "Inactive", color: Theme.muted)
                    }
                }

                Text(warehouse.name)
                    .font(.subheadline)
                    .foregroundStyle(Theme.text)

                if let address = warehouse.address?.nilIfBlank {
                    Text([address, warehouse.address2?.nilIfBlank,
                          [warehouse.city, warehouse.state, warehouse.postalCode]
                            .compactMap { $0?.nilIfBlank }.joined(separator: " ")]
                        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", "))
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                } else if !warehouse.isDefault {
                    Text(i18n.t("warehouses.addressMissing"))
                        .font(.caption)
                        .foregroundStyle(Theme.danger)
                }

                if let limit = warehouse.localApprovalLimit, let value = Double(limit) {
                    Text(i18n.shop("Manager limit", "经理审批限额") + " · " + AppFormat.money(value))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Theme.muted)
                }
                if let notes = warehouse.notes?.nilIfBlank {
                    Text(notes)
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if working {
                ProgressView()
            } else {
                VStack(alignment: .trailing, spacing: Theme.Space.xs) {
                    Text("\(warehouse.qtyOnHand) on hand")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.text)
                    Text("\(warehouse.qtyReserved) reserved")
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                }
            }
        }
        .padding(.vertical, Theme.Space.xs)
    }
}

private struct WarehouseEditorNativeView: View {
    let warehouse: Warehouse?
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var i18n: I18nStore
    @State private var code: String
    @State private var name: String
    @State private var notes: String
    @State private var address: String
    @State private var address2: String
    @State private var city: String
    @State private var postalCode: String
    @EnvironmentObject private var auth: AuthStore
    @State private var limits: SiteApprovalLimits
    @State private var saving = false
    @State private var errorMessage: String?

    init(warehouse: Warehouse?, onSaved: @escaping () -> Void) {
        self.warehouse = warehouse
        self.onSaved = onSaved
        _code = State(initialValue: warehouse?.code ?? "")
        _name = State(initialValue: warehouse?.name ?? "")
        _notes = State(initialValue: warehouse?.notes ?? "")
        _address = State(initialValue: warehouse?.address ?? "")
        _address2 = State(initialValue: warehouse?.address2 ?? "")
        _city = State(initialValue: warehouse?.city ?? "")
        _postalCode = State(initialValue: warehouse?.postalCode ?? "")
        _limits = State(initialValue: SiteApprovalLimits(warehouse))
    }

    private var editing: Bool { warehouse != nil }
    private var cleanCode: String {
        code.uppercased().filter { "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_".contains($0) }
    }
    private var cleanName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private var canSave: Bool {
        !cleanName.isEmpty && cleanName.count <= 120 && (editing || (2...16).contains(cleanCode.count))
            && address.count <= 200 && address2.count <= 100 && city.count <= 100 && validPostalCode && limits.valid
    }
    private var validPostalCode: Bool {
        guard let value = postalCode.nilIfBlank else { return true }
        return value.range(of: "^[0-9]{5}(-[0-9]{4})?$", options: .regularExpression) != nil
    }
    private var hasAddress: Bool {
        [address, city, postalCode].contains { $0.nilIfBlank != nil }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Code", text: $code)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .disabled(editing)
                        .onChange(of: code) { _, value in
                            let sanitized = String(value.uppercased().filter {
                                "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_".contains($0)
                            }.prefix(16))
                            if sanitized != value { code = sanitized }
                        }

                    TextField("Name", text: $name)
                        .textInputAutocapitalization(.words)

                    TextField("Notes", text: $notes, axis: .vertical)
                        .lineLimit(2...5)
                } footer: {
                    Text(editing
                         ? "The warehouse code is permanent because inventory history uses it."
                         : "Use 2–16 letters, numbers, hyphens, or underscores. The code cannot be changed after creation.")
                }

                Section {
                    TextField(i18n.t("warehouses.addressField"), text: $address)
                        .textContentType(.streetAddressLine1)
                    TextField(i18n.t("customers.address2Field"), text: $address2)
                        .textContentType(.streetAddressLine2)
                    TextField(i18n.t("warehouses.cityField"), text: $city)
                        .textContentType(.addressCity)
                    LabeledContent(i18n.t("customers.stateField"), value: warehouse?.state?.nilIfBlank ?? "GA")
                    TextField(i18n.t("warehouses.postalCodeField"), text: $postalCode)
                        .textContentType(.postalCode)
                        .keyboardType(.numbersAndPunctuation)
                    if !validPostalCode {
                        Text("Enter a 5-digit ZIP code or ZIP+4 (12345-6789).")
                            .font(.caption)
                            .foregroundStyle(Theme.danger)
                    }
                } header: {
                    Text(i18n.t("warehouses.col.address"))
                }

                if auth.user?.isAdmin == true && auth.user?.warehouseScope != nil {
                    SiteLimitFields(limits: $limits)
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle")
                            .font(.subheadline)
                            .foregroundStyle(Theme.danger)
                    }
                }
            }
            .disabled(saving)
            .navigationTitle(editing ? "Edit warehouse" : "New warehouse")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(saving)
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                        .disabled(!canSave || saving)
                }
            }
            .interactiveDismissDisabled(saving)
        }
    }

    @MainActor
    private func save() async {
        guard canSave else { return }
        saving = true
        errorMessage = nil
        defer { saving = false }

        do {
            if let warehouse {
                let changed = address.nilIfBlank != warehouse.address?.nilIfBlank
                    || address2.nilIfBlank != warehouse.address2?.nilIfBlank
                    || city.nilIfBlank != warehouse.city?.nilIfBlank || postalCode.nilIfBlank != warehouse.postalCode?.nilIfBlank
                _ = try await WarehousesAPI().update(
                    id: warehouse.id,
                    body: WarehousePatchInput(
                        name: cleanName,
                        notes: notes.trimmingCharacters(in: .whitespacesAndNewlines),
                        active: nil,
                        address: changed ? address.nilIfBlank : nil,
                        address2: changed ? address2.nilIfBlank : nil,
                        city: changed ? city.nilIfBlank : nil,
                        state: changed && hasAddress && warehouse.state?.nilIfBlank == nil ? "GA" : nil,
                        postalCode: changed ? postalCode.nilIfBlank : nil,
                        replaceAddress: changed,
                        preserveState: hasAddress && warehouse.state?.nilIfBlank != nil,
                        localApprovalLimit: limits.value,
                        replaceApprovalLimit: limits.amount.nilIfBlank != warehouse.localApprovalLimit?.nilIfBlank,
                        testRefundLimit: limits.refundPatch
                    )
                )
            } else {
                _ = try await WarehousesAPI().create(
                    WarehouseCreateInput(
                        code: cleanCode,
                        name: cleanName,
                        notes: notes.nilIfBlank,
                        address: address.nilIfBlank,
                        address2: address2.nilIfBlank,
                        city: city.nilIfBlank,
                        state: hasAddress ? "GA" : nil,
                        postalCode: postalCode.nilIfBlank,
                        localApprovalLimit: limits.value
                    )
                )
            }
            onSaved()
            dismiss()
        } catch {
            errorMessage = transferErrorMessage(error, fallback: "Could not save the warehouse.")
        }
    }
}

// MARK: - Stock transfer list

struct StockTransfersListNativeView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore

    @State private var status = ""
    @State private var currentPage = 1
    @State private var data: Paged<StockTransfer>?
    @State private var loading = false
    @State private var errorMessage: String?
    @State private var loadGeneration = 0

    private let pageSize = 50

    private var canCreate: Bool { auth.has("transfers.manage") }
    private var totalPages: Int {
        guard let data, data.pageSize > 0 else { return 1 }
        return max(1, Int(ceil(Double(data.total) / Double(data.pageSize))))
    }

    var body: some View {
        AdaptiveFilterList(page: data?.page, onRefresh: { await load() }) {
            SectionTabs(i18n.shop("Status", "状态"), selection: Binding(
                get: { status },
                set: { next in
                    guard next != status else { return }
                    status = next
                    currentPage = 1
                    data = nil
                    errorMessage = nil
                }
            ), options: ["", "DRAFT", "IN_TRANSIT", "RECEIVED", "POSTED", "VOIDED"]) { value in
                transferStatusName(value, using: i18n)
            }
            .padding(.horizontal, Theme.Space.lg)
            .padding(.vertical, Theme.Space.xs)
            .background(Theme.card)
        } rows: {
            if let data {
                if let errorMessage {
                    InlineErrorText(message: errorMessage)
                    Button("Retry") { Task { await load() } }
                        .disabled(loading)
                }
                if data.items.isEmpty {
                    EmptyStateView(text: i18n.shop("No transfers found.", "暂无调拨记录。"))
                }
                ForEach(data.items) { transfer in
                    NavigationLink(value: AppRoute.transferDetail(transfer.id)) {
                        StockTransferRow(transfer: transfer)
                    }
                }
            } else if let errorMessage {
                RetryView(message: errorMessage) { Task { await load() } }
            } else {
                LoadingView(label: "Loading transfers...")
            }
        } footer: {
            if let data, totalPages > 1 {
                PagedFooter(
                    page: data.page,
                    totalPages: totalPages,
                    total: data.total,
                    label: "transfers",
                    singularLabel: "transfer",
                    loading: loading
                ) {
                    currentPage = max(1, data.page - 1)
                } onNext: {
                    currentPage = min(totalPages, data.page + 1)
                }
            }
        }
        .background(Theme.background)
        .toolbar {
            if canCreate, data != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink(value: AppRoute.newTransfer) {
                        Label("New transfer", systemImage: "plus")
                    }
                }
            }
        }
        .task(id: "\(status):\(currentPage)") {
            await load()
        }
    }

    @MainActor
    private func load() async {
        guard auth.has("transfers.view") else {
            data = nil
            errorMessage = i18n.shop("Access denied.", "无权访问。")
            return
        }
        let session = AppSessionIdentity(auth)
        loadGeneration += 1
        let generation = loadGeneration
        let requestedStatus = status
        let requestedPage = currentPage

        loading = true
        defer {
            if loadGeneration == generation {
                loading = false
            }
        }

        do {
            let response = try await TransfersAPI().list(
                status: requestedStatus.nilIfBlank,
                page: requestedPage,
                pageSize: pageSize
            )
            guard
                !Task.isCancelled,
                session.isCurrent(auth),
                loadGeneration == generation,
                status == requestedStatus,
                currentPage == requestedPage
            else { return }

            let rights = TransferRights.current(auth)
            guard response.items.allSatisfy(rights.canRead) else {
                data = nil
                throw URLError(.cannotParseResponse)
            }
            data = response
            errorMessage = nil
        } catch {
            guard !Task.isCancelled, session.isCurrent(auth), loadGeneration == generation else { return }
            if [401, 403].contains((error as? APIError)?.status ?? 0) { data = nil }
            errorMessage = transferErrorMessage(error, fallback: "Could not load transfers.")
        }
    }
}

private struct StockTransferRow: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    let transfer: StockTransfer

    private var totalQuantity: Int {
        transfer.lines.reduce(0) { $0 + $1.qty }
    }

    private var summary: String {
        let tires = i18n.shop("\(totalQuantity) tire\(totalQuantity == 1 ? "" : "s")", "\(totalQuantity) 条轮胎")
        if TransferRights.current(auth).costs, let freight = transfer.freightAmount {
            return tires + i18n.shop(" · Freight ", " · 运费 ") + AppFormat.money(freight)
        }
        return tires
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            AdaptiveStack(alignment: .firstTextBaseline) {
                Text(transfer.ref ?? String(transfer.id.prefix(8)))
                    .font(.body.monospaced().weight(.semibold))
                    .foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity, alignment: .leading)

                TransferStatusBadge(status: transfer.status)
            }

            Label("\(transfer.fromLocation)  →  \(transfer.toLocation)", systemImage: "arrow.right")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.text)

            AdaptiveStack {
                Text(summary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(AppFormat.dateTime(transfer.createdAt))
            }
            .font(.caption)
            .foregroundStyle(Theme.muted)
        }
        .padding(.vertical, Theme.Space.xs)
    }
}

// MARK: - Stock transfer detail

struct StockTransferDetailNativeView: View {
    let id: String

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore

    @State private var transfer: StockTransfer?
    @State private var loaded = false
    @State private var loading = false
    @State private var working = false
    @State private var errorMessage: String?
    @State private var statusMessage: String?
    @State private var editingTransfer: StockTransfer?
    @State private var deletion: StockTransfer?
    @State private var showingVoidSheet = false
    @State private var receiptAction: ReceiptAction?
    @State private var submittedRevision: String?

    private enum ReceiptAction: String, Identifiable {
        case receive, shortage
        var id: String { rawValue }
    }

    private var rights: TransferRights { .current(auth) }
    private var busy: Bool { working || loading }
    private var submitted: Bool { submittedRevision != nil && submittedRevision == transfer?.updatedAt }

    var body: some View {
        Group {
            if !loaded {
                LoadingView(label: i18n.shop("Loading transfer…", "正在加载调拨…"))
            } else if let transfer, rights.canRead(transfer) {
                content(transfer)
            } else {
                RetryView(message: errorMessage ?? i18n.shop("Transfer not found.", "找不到调拨记录。")) { Task { await load() } }
            }
        }
        .navigationTitle(transfer?.ref ?? i18n.shop("Transfer", "调拨"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let transfer, rights.canEdit(transfer), !submitted {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { editingTransfer = transfer } label: {
                        Label(i18n.shop("Edit", "编辑"), systemImage: "pencil")
                    }
                    .disabled(busy)
                }
            }
        }
        .sheet(item: $editingTransfer) { current in
            NavigationStack {
                StockTransferFormNativeView(transfer: current) { saved in
                    transfer = saved
                    errorMessage = nil
                    statusMessage = saved.status == "DRAFT" ? i18n.shop("Draft saved.", "草稿已保存。") : nil
                }
            }
        }
        .sheet(isPresented: $showingVoidSheet) {
            TransferVoidNativeView { reason in Task { await voidTransfer(reason: reason) } }
        }
        .sheet(item: $receiptAction) { action in
            if let transfer {
                TransferReceiptSheet(transfer: transfer, shortage: action == .shortage) { saved in
                    self.transfer = saved
                    errorMessage = nil
                    statusMessage = action == .shortage
                        ? i18n.shop("Shortage recorded.", "已登记短缺。")
                        : i18n.shop("Stock received at \(saved.toLocation).", "\(saved.toLocation) 已收货。")
                }
            }
        }
        .alert(item: $deletion) { draft in
            Alert(title: Text(i18n.shop("Delete draft?", "删除草稿？")),
                  message: Text(i18n.shop("This transfer draft will be permanently deleted.", "此调拨草稿将被永久删除。")),
                  primaryButton: .destructive(Text(i18n.shop("Delete", "删除"))) { Task { await deleteDraft(draft) } },
                  secondaryButton: .cancel())
        }
        .task(id: auth.sessionRevision) { await load() }
    }

    private func content(_ transfer: StockTransfer) -> some View {
        List {
            Section {
                AdaptiveStack {
                    Text(transfer.ref ?? String(transfer.id.prefix(8)))
                        .font(.headline.monospaced())
                        .frame(maxWidth: .infinity, alignment: .leading)
                    TransferStatusBadge(status: transfer.status)
                }
                LabeledContent(i18n.shop("Route", "路线"), value: "\(transfer.fromLocation) → \(transfer.toLocation)")
                LabeledContent(i18n.shop("Created", "创建时间"), value: AppFormat.dateTime(transfer.createdAt))
                if let postedAt = transfer.postedAt {
                    let label = transfer.status == "POSTED" || transfer.status == "VOIDED"
                        ? i18n.shop("Posted", "过账时间") : i18n.shop("Dispatched", "发货时间")
                    LabeledContent(label, value: AppFormat.dateTime(postedAt))
                }
                if let closed = transfer.closedAt {
                    LabeledContent(i18n.shop("Closed", "完成时间"), value: AppFormat.dateTime(closed))
                }
                if let voidedAt = transfer.voidedAt {
                    LabeledContent(i18n.shop("Voided", "作废时间"), value: AppFormat.dateTime(voidedAt))
                }
                if let notes = transfer.notes?.nilIfBlank, rights.local == nil || rights.local == transfer.fromLocation {
                    LabeledContent(i18n.shop("Notes", "备注"), value: notes)
                }
            }
            if let statusMessage {
                Label(statusMessage, systemImage: "checkmark.circle")
                    .font(.subheadline).foregroundStyle(Theme.success)
            }
            if let errorMessage { InlineErrorText(message: errorMessage) }
            if busy { ProgressView() }

            if rights.canReceive(transfer) {
                receiving(transfer)
            } else if transfer.status == "IN_TRANSIT" {
                Text(i18n.shop("Awaiting receipt at \(transfer.toLocation).", "等待 \(transfer.toLocation) 收货。"))
                    .foregroundStyle(Theme.muted)
            }
            if rights.costs, let amount = transfer.freightAmount { freight(transfer, amount: amount) }
            if transfer.freightLocked == true && transfer.status == "DRAFT" {
                Text(i18n.shop("Only head office can edit this draft’s freight terms or delete it.",
                               "此单含运费条款，仅总部可以编辑或删除。"))
                    .foregroundStyle(Theme.muted)
            }

            let total = transfer.lines.reduce(0) { $0 + $1.qty }
            Section(i18n.shop("Tires · \(total)", "轮胎 · \(total) 条")) {
                ForEach(transfer.lines) { line in
                    StockTransferLineRow(line: line, showCosts: rights.costs && transfer.status != "DRAFT",
                                         showReceipt: ["IN_TRANSIT", "RECEIVED"].contains(transfer.status))
                }
            }
            actions(transfer, total: total)
        }
        .listStyle(.insetGrouped)
        .refreshable { await load() }
    }

    private func receiving(_ transfer: StockTransfer) -> some View {
        let due = transfer.lines.compactMap(\.outstanding)
        return Section(i18n.shop("Receive at \(transfer.toLocation)", "\(transfer.toLocation) 收货")) {
            if due.count == transfer.lines.count && due.contains(where: { $0 > 0 }) {
                LabeledContent(i18n.shop("Outstanding tires", "待收轮胎"), value: due.reduce(0, +).formatted())
                Button {
                    receiptAction = .receive
                } label: {
                    Label(i18n.shop("Receive stock", "登记收货"), systemImage: "shippingbox.and.arrow.backward")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).disabled(busy)
                if rights.local == nil {
                    Button(i18n.shop("Record shortage", "登记短缺"), role: .destructive) { receiptAction = .shortage }
                        .disabled(busy)
                }
            } else {
                InlineErrorText(message: i18n.shop("Refresh to verify outstanding quantities.", "请刷新确认待收数量。"))
            }
        }
    }

    private func freight(_ transfer: StockTransfer, amount: String) -> some View {
        Section(i18n.shop("Freight", "运费")) {
            LabeledContent(i18n.shop("Amount", "金额"), value: AppFormat.money(amount))
            LabeledContent(i18n.shop("Spread", "分摊方式"), value: transferSpreadLabel(transfer.costSpread, using: i18n))
            if let vendor = transfer.freightVendor?.name.nilIfBlank ?? transfer.freightVendorName?.nilIfBlank {
                LabeledContent(i18n.shop("Trucking vendor", "承运商"), value: vendor)
            }
            if let dueAt = transfer.freightDueAt {
                LabeledContent(i18n.shop("Due", "到期日"), value: AppFormat.shortDate(dueAt))
            }
            ForEach(transfer.costs ?? []) { cost in
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    AdaptiveStack {
                        Text(i18n.shop("Payable", "应付账款"))
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        TransferBadge(text: cost.status.capitalized, color: transferCostColor(cost.status))
                    }
                    Text(AppFormat.money(cost.amount) + " · " + i18n.shop("Paid ", "已付 ") + AppFormat.money(cost.amountPaid))
                        .font(.caption).foregroundStyle(Theme.muted)
                }
            }
        }
    }

    @ViewBuilder private func actions(_ transfer: StockTransfer, total: Int) -> some View {
        if transfer.status == "DRAFT", !submitted {
            if let route = TransferRoute(from: transfer.fromLocation, to: transfer.toLocation, draft: transfer,
                                         skuIDs: transfer.lines.map(\.skuId), rights: rights) {
                TransferDispatchSection(route: route, total: total, enabled: !loading, busy: $working) { immediate in
                    await post(transfer, immediate: immediate)
                }
                .id(transfer.updatedAt)
            }
            if rights.canEdit(transfer) {
                Button(i18n.shop("Delete draft", "删除草稿"), role: .destructive) { deletion = transfer }
                    .disabled(busy)
            }
        } else if rights.canVoid(transfer) {
            Section {
                Button(i18n.shop("Void transfer", "作废调拨"), role: .destructive) { showingVoidSheet = true }
                    .disabled(busy)
            } footer: {
                Text(i18n.shop("Voiding returns stock to the source warehouse and reverses freight.",
                               "作废后库存将退回原仓库，并冲销运费。"))
            }
        }
    }

    @MainActor private func load() async {
        guard !busy, auth.has("transfers.view") else { return }
        let session = AppSessionIdentity(auth)
        loading = true
        defer { loaded = true; loading = false }
        do {
            let updated = try await TransfersAPI().get(id: id)
            guard session.isCurrent(auth), !Task.isCancelled else { return }
            guard updated.id == id, rights.canRead(updated) else { throw URLError(.cannotParseResponse) }
            if updated.updatedAt != transfer?.updatedAt || updated.status != "DRAFT" {
                submittedRevision = nil
                statusMessage = nil
            }
            transfer = updated
            errorMessage = nil
        } catch {
            guard session.isCurrent(auth), !Task.isCancelled else { return }
            transfer = nil
            errorMessage = error.localizedDescription
        }
    }

    @MainActor private func post(_ draft: StockTransfer, immediate: Bool) async {
        guard transfer == draft, rights.dispatch, rights.canDraft(draft), !submitted,
              let dispatch = TransferDispatch(draft: draft, scoped: rights.scoped, immediate: immediate) else { return }
        let session = AppSessionIdentity(auth)
        errorMessage = nil
        statusMessage = nil
        do {
            let result = try await TransfersAPI().post(id: id, dispatch: dispatch, server: session.server)
            guard session.isCurrent(auth), !Task.isCancelled else { return }
            switch result {
            case .immediate(let posted):
                guard posted.id == id, rights.canRead(posted) else { throw URLError(.cannotParseResponse) }
                transfer = posted
                statusMessage = posted.status == "IN_TRANSIT"
                    ? i18n.shop("Dispatched. Waiting for receipt.", "已发货，等待收货。")
                    : i18n.shop("Stock transferred.", "调拨已完成。")
            case .approval:
                submittedRevision = draft.updatedAt
                statusMessage = i18n.shop("Approval requested. Stock will move after approval.", "已提交审批，通过后将调拨库存。")
            }
        } catch {
            if session.isCurrent(auth) { errorMessage = error.localizedDescription }
        }
    }

    @MainActor private func deleteDraft(_ draft: StockTransfer) async {
        guard !busy, draft == transfer, rights.canEdit(draft), !submitted else { return }
        let session = AppSessionIdentity(auth)
        working = true
        errorMessage = nil
        defer { working = false }
        do {
            _ = try await TransfersAPI().deleteDraft(id: id, revision: rights.scoped ? draft.updatedAt : nil)
            if session.isCurrent(auth) { dismiss() }
        } catch {
            if session.isCurrent(auth) { errorMessage = error.localizedDescription }
        }
    }

    @MainActor private func voidTransfer(reason: String?) async {
        guard !busy, let current = transfer, rights.canVoid(current) else { return }
        let session = AppSessionIdentity(auth)
        working = true
        errorMessage = nil
        statusMessage = nil
        defer { working = false }
        do {
            let updated = try await TransfersAPI().void(id: id, reason: reason, server: session.server)
            guard session.isCurrent(auth), !Task.isCancelled else { return }
            guard updated.id == id, rights.canRead(updated) else { throw URLError(.cannotParseResponse) }
            transfer = updated
            statusMessage = i18n.shop("Transfer voided. Stock returned to the source warehouse.", "调拨已作废，库存已退回原仓库。")
        } catch {
            if session.isCurrent(auth) { errorMessage = error.localizedDescription }
        }
    }
}

private struct StockTransferLineRow: View {
    @EnvironmentObject private var i18n: I18nStore
    let line: StockTransferLine
    let showCosts: Bool
    let showReceipt: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            AdaptiveStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(line.sku.sku)
                        .font(.subheadline.monospaced().weight(.semibold))
                        .foregroundStyle(Theme.text)
                    Text("\(line.sku.brand) \(line.sku.model) · \(line.sku.size)")
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Text("× \(line.qty)")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.text)
            }

            if showReceipt, let received = line.receivedQty, let shortage = line.shortageQty, let due = line.outstanding {
                Text(i18n.shop("Received \(received) · Missing \(shortage) · Outstanding \(due)",
                               "已收 \(received) · 短缺 \(shortage) · 待收 \(due)"))
                    .font(.caption.monospacedDigit()).foregroundStyle(Theme.muted)
            }
            if showCosts {
                AdaptiveStack(spacing: Theme.Space.md) {
                    TransferCostLabel(title: i18n.shop("Cost out", "出库成本"), value: transferDecimal(line.unitCostFrom))
                    TransferCostLabel(title: i18n.shop("Freight/unit", "每条运费"), value: transferDecimal(line.freightPerUnit))
                    TransferCostLabel(title: i18n.shop("Landed", "到岸成本"), value: transferDecimal(line.landedUnitCost))
                }
            }
        }
        .padding(.vertical, Theme.Space.xs)
    }
}

private struct TransferCostLabel: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(Theme.muted)
            Text(value)
                .font(.caption.monospacedDigit())
                .foregroundStyle(Theme.text)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct TransferVoidNativeView: View {
    @EnvironmentObject private var i18n: I18nStore
    let onConfirm: (String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var reason = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(i18n.shop("Stock will return to the source warehouse. Any freight payable and landed-cost effects will be reversed.", "库存将退回原仓库，相关应付运费和到岸成本调整将被冲销。"))
                        .font(.subheadline)
                        .foregroundStyle(Theme.muted)
                }

                Section(i18n.shop("Reason (optional)", "原因（选填）")) {
                    TextField(i18n.shop("Why is this transfer being voided?", "作废此次调拨的原因？"), text: $reason, axis: .vertical)
                        .lineLimit(2...5)
                }
            }
            .navigationTitle(i18n.shop("Void transfer", "作废调拨"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(i18n.shop("Cancel", "取消")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(i18n.shop("Void", "作废"), role: .destructive) {
                        onConfirm(reason.nilIfBlank)
                        dismiss()
                    }
                }
            }
        }
    }
}

// MARK: - Stock transfer create/edit

struct NewStockTransferNativeView: View {
    var body: some View {
        StockTransferFormNativeView(transfer: nil) { _ in }
    }
}

private struct TransferLineDraft: Identifiable {
    let id: UUID
    let skuId: String
    let sku: String
    let description: String
    var quantityText: String
    var quantity: Int {
        get {
            guard quantityText.utf8.allSatisfy({ (48...57).contains($0) }),
                  let value = Int(quantityText), value <= Int32.max else { return 0 }
            return value
        }
        set { quantityText = String(newValue) }
    }
    let available: Int?

    init(
        id: UUID = UUID(),
        skuId: String,
        sku: String,
        description: String,
        quantity: Int,
        available: Int?
    ) {
        self.id = id
        self.skuId = skuId
        self.sku = sku
        self.description = description
        self.quantityText = String(quantity)
        self.available = available
    }
}

struct StockTransferFormNativeView: View {
    let transfer: StockTransfer?
    let onSaved: (StockTransfer) -> Void

    @Environment(\.dismiss) private var dismiss

    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @State private var destinations: [TransferDestination] = []
    @State private var savedDocument: StockTransfer?
    @State private var dispatchMessage: String?
    @State private var warehouses: [Warehouse] = []
    @State private var vendors: [Vendor] = []
    @State private var fromLocation: String
    @State private var toLocation: String
    @State private var lines: [TransferLineDraft]
    @State private var freightAmount: String
    @State private var freightVendorId: String
    @State private var freightVendorName: String
    @State private var freightDueAt: String
    @State private var costSpread: String
    @State private var notes: String
    @State private var loaded = false
    @State private var saving = false
    @State private var errorMessage: String?
    @State private var showingSkuPicker = false

    init(transfer: StockTransfer?, onSaved: @escaping (StockTransfer) -> Void) {
        self.transfer = transfer
        self.onSaved = onSaved
        _fromLocation = State(initialValue: transfer?.fromLocation ?? "")
        _toLocation = State(initialValue: transfer?.toLocation ?? "")
        _lines = State(initialValue: (transfer?.lines ?? []).map { line in
            TransferLineDraft(
                skuId: line.skuId,
                sku: line.sku.sku,
                description: "\(line.sku.brand) \(line.sku.model) · \(line.sku.size)",
                quantity: line.qty,
                available: nil
            )
        })

        if let amount = transfer?.freightAmount, Double(amount) ?? 0 > 0 {
            _freightAmount = State(initialValue: String(Double(amount) ?? 0))
        } else {
            _freightAmount = State(initialValue: "")
        }
        _freightVendorId = State(initialValue: transfer?.freightVendorId ?? "")
        _freightVendorName = State(initialValue: transfer?.freightVendorId == nil ? transfer?.freightVendorName ?? "" : "")
        _freightDueAt = State(initialValue: TransferTerms.day(transfer?.freightDueAt))
        _costSpread = State(initialValue: transfer?.costSpread == "VALUE" ? "VALUE" : "QUANTITY")
        _notes = State(initialValue: transfer?.notes ?? "")
    }

    private var editing: Bool { transfer != nil }
    private var freight: Double? {
        let trimmed = freightAmount.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }
        let decimal = Locale.current.decimalSeparator ?? "."
        return Double(trimmed.replacingOccurrences(of: decimal, with: "."))
    }
    private var totalQuantity: Int {
        lines.reduce(0) { $0 + $1.quantity }
    }
    private var rights: TransferRights { .current(auth) }
    private var routeUsesActiveWarehouses: Bool {
        warehouses.contains { $0.code == fromLocation }
            && destinations.contains { $0.code == toLocation }
            && (rights.local == nil || rights.local == fromLocation)
    }
    private var canSave: Bool {
        guard loaded, savedDocument == nil, rights.manage, transfer.map(rights.canEdit) ?? true,
              fromLocation != toLocation, routeUsesActiveWarehouses,
              !lines.isEmpty, lines.allSatisfy({ $0.quantity > 0 }),
              Set(lines.map(\.skuId)).count == lines.count else { return false }
        if !rights.costs { return true }
        guard let freight, freight.isFinite, freight >= 0, transferDayIsValid(freightDueAt) else { return false }
        return freight <= 0.005 || !freightVendorId.isEmpty || freightVendorName.nilIfBlank != nil
    }

    var body: some View {
        Group {
            if let savedDocument {
                List {
                    if saving {
                        ProgressView(i18n.shop("Submitting…", "正在提交…"))
                    } else {
                        if let dispatchMessage {
                            Label(dispatchMessage, systemImage: "checkmark.circle").foregroundStyle(Theme.success)
                        }
                        if let errorMessage {
                            InlineErrorText(message: errorMessage)
                            Text(i18n.shop("The draft was saved. Check the transfer before attempting to dispatch again.",
                                           "草稿已保存，请核对调拨记录后再尝试发货。"))
                        }
                        if !editing, rights.canRead(savedDocument) {
                            NavigationLink {
                                StockTransferDetailNativeView(id: savedDocument.id)
                            } label: {
                                Label(savedDocument.ref ?? i18n.shop("View transfer", "查看调拨记录"), systemImage: "doc.text")
                            }
                        }
                        Button(i18n.shop("Done", "完成")) { dismiss() }
                    }
                }
            } else if !loaded {
                if let errorMessage {
                    RetryView(message: errorMessage) { Task { await loadOptions() } }
                } else {
                    LoadingView(label: i18n.shop("Loading warehouses…", "正在加载仓库…"))
                }
            } else {
                draftForm
            }
        }
        .navigationTitle(editing ? i18n.shop("Edit transfer", "编辑调拨") : i18n.shop("New transfer", "新建调拨"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if savedDocument == nil {
                ToolbarItem(placement: .cancellationAction) {
                    Button(i18n.t("common.cancel")) { dismiss() }.disabled(saving)
                }
            }
        }
        .navigationBarBackButtonHidden(saving)
        .interactiveDismissDisabled(saving)
        .task { if !loaded { await loadOptions() } }
    }

    private var draftForm: some View {
        Form {
            Section {
                WarehousePicker(title: i18n.shop("From warehouse", "调出仓库"), selection: $fromLocation,
                                warehouses: warehouses, placeholder: i18n.shop("Choose source", "选择调出仓库"))
                    .disabled(rights.local != nil)

                FormOptionPicker(title: i18n.shop("To warehouse", "目标仓库"), selection: $toLocation,
                                 options: destinations.filter { $0.code != fromLocation }, id: \.code,
                                 placeholder: i18n.shop("Choose destination", "选择目标仓库")) {
                    "\($0.code) — \($0.name)"
                }
            } header: {
                Text(i18n.shop("Route", "路线"))
            } footer: {
                if fromLocation == toLocation, !fromLocation.isEmpty {
                    Text(i18n.shop("Source and destination must be different.", "调出仓库与目标仓库必须不同。"))
                        .foregroundStyle(Theme.danger)
                } else if !fromLocation.isEmpty, !toLocation.isEmpty, !routeUsesActiveWarehouses {
                    Text(i18n.shop("Choose active source and destination warehouses before saving.", "请在保存前选择已启用的调出仓库和目标仓库。"))
                        .foregroundStyle(Theme.danger)
                }
            }

            Section {
                if lines.isEmpty {
                    Text(fromLocation.isEmpty
                         ? i18n.shop("Choose the source warehouse before adding tires.", "添加轮胎前请先选择调出仓库。")
                         : i18n.shop("No tires added yet.", "尚未添加轮胎。"))
                        .foregroundStyle(Theme.muted)
                }

                ForEach($lines) { $line in
                    VStack(alignment: .leading, spacing: Theme.Space.sm) {
                        AdaptiveStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(line.sku)
                                    .font(.subheadline.monospaced().weight(.semibold))
                                Text(line.description)
                                    .font(.caption)
                                    .foregroundStyle(Theme.muted)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            Button(role: .destructive) {
                                lines.removeAll { $0.id == line.id }
                            } label: {
                                Image(systemName: "trash")
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel(i18n.shop("Remove tire", "移除轮胎"))
                            .buttonStyle(.borderless)
                        }

                        AdaptiveStack {
                            HStack {
                                Text(i18n.shop("Quantity", "数量"))
                                TextField("0", text: $line.quantityText)
                                    .multilineTextAlignment(.trailing)
                                    .textFieldStyle(.roundedBorder)
                                    .keyboardType(.numberPad)
                                    .monospacedDigit()
                                    .accessibilityLabel(i18n.shop("Quantity for \(line.sku)", "\(line.sku) 的数量"))
                            }
                            Stepper(i18n.shop("Quantity", "数量"), value: $line.quantity, in: 1...Int(Int32.max))
                                .labelsHidden()
                                .accessibilityValue(line.quantityText)
                        }
                        if line.quantity == 0 {
                            InlineErrorText(message: i18n.shop("Enter a positive whole number.", "请输入正整数。"))
                        }

                        if let available = line.available {
                            Text(i18n.shop("\(available) available at \(fromLocation)", "\(fromLocation) 可用 \(available) 条"))
                                .font(.caption)
                                .foregroundStyle(line.quantity > available ? Theme.danger : Theme.muted)
                        }
                    }
                    .padding(.vertical, Theme.Space.xs)
                }

                Button {
                    showingSkuPicker = true
                } label: {
                    Label(i18n.shop("Add tire", "添加轮胎"), systemImage: "plus.circle")
                }
                .disabled(fromLocation.isEmpty || !loaded || !auth.has("inventory.view"))

                if !lines.isEmpty {
                    LabeledContent(i18n.shop("Total tires", "轮胎总数"), value: totalQuantity.formatted())
                }
            } header: {
                Text(i18n.shop("Tires", "轮胎"))
            } footer: {
                Text(i18n.shop("Availability is shown for the source warehouse. Posting performs a final stock check.", "显示调出仓库的可用数量，过账时将再次核查库存。"))
            }

            if rights.costs {
                Section {
                    TextField(i18n.shop("Amount", "金额"), text: $freightAmount)
                        .keyboardType(.decimalPad)

                    FormOptionPicker(title: i18n.shop("Trucking vendor", "承运商"), selection: $freightVendorId,
                                     options: vendors, id: \.id, placeholder: i18n.shop("No linked vendor", "未关联承运商")) {
                        $0.name
                    }

                    if freightVendorId.isEmpty {
                        TextField(i18n.shop("Vendor name", "承运商名称"), text: $freightVendorName)
                            .textInputAutocapitalization(.words)
                    }

                    TextField(i18n.shop("Due date (YYYY-MM-DD)", "到期日（YYYY-MM-DD）"), text: $freightDueAt)
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: freightDueAt) { _, value in
                            let sanitized = String(value.filter { $0.isNumber || $0 == "-" }.prefix(10))
                            if sanitized != value { freightDueAt = sanitized }
                        }

                    Picker(i18n.shop("Spread freight", "运费分摊"), selection: $costSpread) {
                        Text(i18n.shop("By quantity", "按数量")).tag("QUANTITY")
                        Text(i18n.shop("By value", "按价值")).tag("VALUE")
                    }
                } header: {
                    Text(i18n.shop("Freight", "运费"))
                } footer: {
                    if !transferDayIsValid(freightDueAt) {
                        Text(i18n.shop("Enter the due date as YYYY-MM-DD, or leave it blank.", "请按 YYYY-MM-DD 格式输入到期日，也可留空。"))
                            .foregroundStyle(Theme.danger)
                    } else if (freight ?? 0) > 0.005, freightVendorId.isEmpty, freightVendorName.nilIfBlank == nil {
                        Text(i18n.shop("Choose or enter the vendor who will be owed the freight amount.", "请选择或输入收取运费的承运商。"))
                            .foregroundStyle(Theme.danger)
                    } else {
                        Text(i18n.shop("Freight is added to receiving cost and booked as a payable to the selected vendor.", "运费计入收货成本，并记为对应承运商的应付款。"))
                    }
                }
            }

            Section {
                TextField(i18n.shop("Notes", "备注"), text: $notes, axis: .vertical)
                    .lineLimit(2...5)
            }

            if let errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .font(.subheadline)
                        .foregroundStyle(Theme.danger)
                }
            }

            Section {
                Button {
                    Task { await save() }
                } label: {
                    HStack {
                        Spacer()
                        if saving { ProgressView() }
                        Text(editing ? i18n.shop("Save draft", "保存草稿") : i18n.shop("Create draft", "创建草稿"))
                            .fontWeight(.semibold)
                        Spacer()
                    }
                }
                .disabled(!canSave || saving)
            }
            if let route = TransferRoute(from: fromLocation, to: toLocation, draft: transfer,
                                         skuIDs: lines.map(\.skuId), rights: rights) {
                TransferDispatchSection(route: route, total: totalQuantity, enabled: canSave, busy: $saving) { immediate in
                    await save(immediate: immediate)
                }
            }
        }
        .disabled(saving)
        .sheet(isPresented: $showingSkuPicker) {
            TransferSkuPickerNativeView(
                sourceLocation: fromLocation,
                excluding: Set(lines.map(\.skuId))
            ) { line in
                lines.append(line)
            }
        }
        .onChange(of: fromLocation) { _, _ in
            if toLocation == fromLocation { toLocation = "" }
            if !lines.isEmpty {
                lines = lines.map {
                    TransferLineDraft(
                        id: $0.id,
                        skuId: $0.skuId,
                        sku: $0.sku,
                        description: $0.description,
                        quantity: $0.quantity,
                        available: nil
                    )
                }
            }
        }
        .onChange(of: freightVendorId) { _, value in
            if !value.isEmpty { freightVendorName = "" }
        }
    }

    @MainActor private func loadOptions() async {
        let session = AppSessionIdentity(auth)
        errorMessage = nil
        guard rights.manage, transfer.map(rights.canEdit) ?? true else {
            errorMessage = i18n.shop("Access denied.", "无权访问。")
            return
        }
        do {
            let sources = try await WarehousesAPI().list(activeOnly: true)
            let targets = rights.scoped ? try await TransfersAPI().destinations()
                : sources.map { TransferDestination(code: $0.code, name: $0.name) }
            guard session.isCurrent(auth), !Task.isCancelled else { return }
            warehouses = sources.filter { rights.local == nil || $0.code == rights.local }
            destinations = targets
            if fromLocation.isEmpty {
                fromLocation = rights.local ?? warehouses.first(where: \.isDefault)?.code ?? ""
            }
            loaded = true
            if rights.costs && auth.has("vendors.view") {
                // A linked vendor is optional. A free-text freight vendor remains valid.
                let choices = try? await VendorsAPI().list(active: true, pageSize: 1_000).items
                guard session.isCurrent(auth), !Task.isCancelled else { return }
                vendors = choices ?? []
            }
        } catch {
            if session.isCurrent(auth), !Task.isCancelled { errorMessage = error.localizedDescription }
        }
    }

    @MainActor private func save(immediate: Bool? = nil) async {
        guard canSave, immediate != nil || !saving else { return }
        let session = AppSessionIdentity(auth)
        saving = true
        errorMessage = nil
        defer { saving = false }

        let input = StockTransferInput(
            fromLocation: fromLocation,
            toLocation: toLocation,
            lines: lines.map { StockTransferLineInput(skuId: $0.skuId, qty: $0.quantity) },
            costSpread: costSpread,
            freightAmount: rights.costs ? freight : nil,
            freightVendorId: freightVendorId.nilIfBlank,
            freightVendorName: freightVendorName.nilIfBlank,
            freightDueAt: freightDueAt.nilIfBlank,
            notes: notes == (transfer?.notes ?? "") ? nil : notes.trimmingCharacters(in: .whitespacesAndNewlines),
            expectedUpdatedAt: rights.scoped ? transfer?.updatedAt : nil
        )

        do {
            let saved: StockTransfer
            if let transfer {
                saved = try await TransfersAPI().update(id: transfer.id, body: input, server: session.server)
            } else {
                saved = try await TransfersAPI().create(input, server: session.server)
            }
            guard session.isCurrent(auth), !Task.isCancelled else { return }
            onSaved(saved)
            guard let immediate else { dismiss(); return }
            // Keep the saved identity even on an uncertain dispatch. Never retry the creation.
            savedDocument = saved
            guard saved.fromLocation == input.fromLocation, saved.toLocation == input.toLocation,
                  rights.dispatch, rights.canDraft(saved),
                  let dispatch = TransferDispatch(draft: saved, scoped: rights.scoped, immediate: immediate) else {
                throw URLError(.cannotParseResponse)
            }
            let result = try await TransfersAPI().post(id: saved.id, dispatch: dispatch, server: session.server)
            guard session.isCurrent(auth), !Task.isCancelled else { return }
            switch result {
            case .immediate(let posted):
                guard posted.id == saved.id else { throw URLError(.cannotParseResponse) }
                savedDocument = posted
                onSaved(posted)
                dispatchMessage = posted.status == "IN_TRANSIT"
                    ? i18n.shop("Dispatched. Waiting for receipt.", "已发货，等待收货。")
                    : i18n.shop("Stock transferred.", "调拨已完成。")
            case .approval:
                dispatchMessage = i18n.shop("Approval requested. Stock will move after approval.", "已提交审批，通过后将调拨库存。")
            }
        } catch {
            if session.isCurrent(auth) { errorMessage = error.localizedDescription }
        }
    }
}

private struct TransferSkuPickerNativeView: View {
    @EnvironmentObject private var i18n: I18nStore
    let sourceLocation: String
    let excluding: Set<String>
    let onSelect: (TransferLineDraft) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [TransferPickerSku] = []
    @State private var loading = false
    @State private var loaded = false
    @State private var errorMessage: String?
    @State private var searchGeneration = 0

    var body: some View {
        NavigationStack {
            Group {
                if loading, !loaded {
                    LoadingView(label: i18n.shop("Loading tires...", "正在加载轮胎…"))
                } else if let errorMessage, results.isEmpty {
                    RetryView(message: errorMessage) { Task { await search(query: query) } }
                } else if results.isEmpty {
                    EmptyStateView(text: query.isEmpty ? i18n.shop("No tires found.", "暂无轮胎。") : i18n.shop("No tires match your search.", "没有匹配的轮胎。"))
                } else {
                    List(results) { sku in
                        let available = availability(for: sku)
                        let alreadyAdded = excluding.contains(sku.id)

                        Button {
                            guard !alreadyAdded else { return }
                            onSelect(TransferLineDraft(
                                skuId: sku.id,
                                sku: sku.sku,
                                description: "\(sku.brand) \(sku.model) · \(sku.size)",
                                quantity: 1,
                                available: available
                            ))
                            dismiss()
                        } label: {
                            AdaptiveStack(alignment: .firstTextBaseline) {
                                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                                    Text(sku.sku)
                                        .font(.subheadline.monospaced().weight(.semibold))
                                        .foregroundStyle(Theme.text)
                                    Text("\(sku.brand) \(sku.model) · \(sku.size)")
                                        .font(.caption)
                                        .foregroundStyle(Theme.muted)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)

                                if alreadyAdded {
                                    Text(i18n.shop("Added", "已添加"))
                                        .font(.caption)
                                        .foregroundStyle(Theme.muted)
                                } else {
                                    Text(i18n.shop("\(available) at \(sourceLocation)", "\(sourceLocation) 可用 \(available) 条"))
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(available > 0 ? Theme.success : Theme.danger)
                                }
                            }
                            .padding(.vertical, Theme.Space.xs)
                        }
                        .disabled(alreadyAdded)
                    }
                    .listStyle(.plain)
                    .refreshable { await search(query: query) }
                }
            }
            .navigationTitle(i18n.shop("Add tire", "添加轮胎"))
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: i18n.shop("SKU, brand, model, or size", "SKU、品牌、型号或规格"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(i18n.shop("Cancel", "取消")) { dismiss() }
                }
            }
            .task(id: query) {
                results = []
                errorMessage = nil
                loaded = false
                loading = true
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled else { return }
                await search(query: query)
            }
        }
    }

    private func availability(for sku: TransferPickerSku) -> Int {
        sku.available(at: sourceLocation)
    }

    @MainActor
    private func search(query requestedQuery: String) async {
        searchGeneration += 1
        let generation = searchGeneration
        loading = true
        defer {
            if generation == searchGeneration {
                loading = false
                loaded = true
            }
        }

        do {
            let page = try await TransfersAPI().picker(requestedQuery.nilIfBlank)
            guard generation == searchGeneration, requestedQuery == query, !Task.isCancelled else { return }
            results = page.sorted {
                let lhs = availability(for: $0)
                let rhs = availability(for: $1)
                if (lhs > 0) != (rhs > 0) { return lhs > 0 }
                return $0.sku.localizedCaseInsensitiveCompare($1.sku) == .orderedAscending
            }
            errorMessage = nil
        } catch {
            guard generation == searchGeneration, requestedQuery == query, !isTransferSearchCancellation(error) else {
                return
            }
            results = []
            errorMessage = transferErrorMessage(error, fallback: i18n.shop("Could not search inventory.", "无法搜索库存。"))
        }
    }
}

private func isTransferSearchCancellation(_ error: Error) -> Bool {
    if error is CancellationError {
        return true
    }

    return (error as? URLError)?.code == .cancelled
}

// MARK: - Shared transfer presentation helpers

@MainActor private func transferStatusName(_ status: String, using i18n: I18nStore) -> String {
    switch status {
    case "": return i18n.shop("All", "全部")
    case "DRAFT": return i18n.shop("Draft", "草稿")
    case "IN_TRANSIT": return i18n.shop("In transit", "在途")
    case "RECEIVED": return i18n.shop("Received", "已收货")
    case "POSTED": return i18n.shop("Posted", "已过账")
    case "VOIDED": return i18n.shop("Voided", "已作废")
    default: return status
    }
}

private struct TransferStatusBadge: View {
    @EnvironmentObject private var i18n: I18nStore
    let status: String

    var body: some View {
        TransferBadge(text: transferStatusName(status, using: i18n), color: transferStatusColor(status))
    }
}

private struct TransferBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color.opacity(0.12))
            .clipShape(Capsule())
    }
}

private func transferStatusColor(_ status: String) -> Color {
    switch status {
    case "POSTED", "RECEIVED": return Theme.success
    case "IN_TRANSIT": return Theme.primary
    case "VOIDED": return Theme.danger
    default: return Theme.muted
    }
}

private func transferCostColor(_ status: String) -> Color {
    switch status {
    case "PAID": return Theme.success
    case "VOID": return Theme.muted
    default: return Theme.primary
    }
}

@MainActor func transferSpreadLabel(_ spread: String, using i18n: I18nStore) -> String {
    switch spread {
    case "VALUE": return i18n.shop("By value", "按价值")
    case "NONE": return i18n.shop("Not spread", "不分摊")
    default: return i18n.shop("By quantity", "按数量")
    }
}

private func transferDecimal(_ value: String?) -> String {
    guard let value, let number = Double(value) else { return "—" }
    return String(format: "$%.4f", number)
}

private func transferDayIsValid(_ value: String) -> Bool {
    guard let value = value.nilIfBlank else { return true }
    return CheckDates.isValid(value)
}

private func transferErrorMessage(_ error: Error, fallback: String) -> String {
    (error as? LocalizedError)?.errorDescription ?? fallback
}
