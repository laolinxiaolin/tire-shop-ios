import SwiftUI

/// The local manifest excludes purchasing and settlement details. Never fall back to a full container.
struct WarehouseDelivery: Codable, Identifiable, Equatable {
    struct Supplier: Codable, Equatable { let name: String }
    struct Attachment: Codable, Identifiable, Equatable {
        let id, filename: String
    }
    struct Line: Codable, Identifiable, Equatable {
        struct Tire: Codable, Equatable { let sku, size: String }
        let id: String
        let sku: Tire
        let qty: Int
        let legacyReceivedQty: Int?
        let unitCost, landedUnitCost: String?

        // A full correction reopens the original packing list.
        func units(received: Bool) -> Int {
            received ? legacyReceivedQty ?? qty : qty
        }

        func cost(received: Bool, visible: Bool) -> String? {
            guard visible else { return nil }
            return received ? landedUnitCost ?? unitCost : unitCost
        }
    }

    let id, location, status, updatedAt: String
    let ref, containerNumber, expectedWarehouseArrivalDate, receivedAt: String?
    let supplier: Supplier
    let contractLinked: Bool
    let attachments: [Attachment]
    let lines: [Line]

    var label: String { ref?.nilIfBlank ?? String(id.prefix(8)) }
    var received: Bool { status == "RECEIVED" }
    var total: Int { lines.reduce(0) { $0 + $1.units(received: received) } }

    func belongs(to warehouse: String?) -> Bool {
        warehouse?.nilIfBlank == location && ["ORDERED", "IN_TRANSIT", "ARRIVED", "RECEIVED"].contains(status)
    }

    func receipt(warehouse: String?, permitted: Bool) -> WarehouseDeliveryReceipt? {
        guard permitted, belongs(to: warehouse), status == "ARRIVED", !contractLinked, !lines.isEmpty,
              lines.allSatisfy({ $0.qty > 0 }), id.nilIfBlank != nil, updatedAt.nilIfBlank != nil else { return nil }
        return WarehouseDeliveryReceipt(requestId: "warehouse-\(id)-\(updatedAt)", expectedContainerUpdatedAt: updatedAt)
    }
}

struct WarehouseDeliveryReceipt: Encodable, Equatable {
    let requestId: String
    let expectedContainerUpdatedAt: String
}

private struct WarehouseManifestAPI {
    var client = APIClient.shared

    func load(id: String?, page: Int, pageSize: Int) async throws -> Paged<WarehouseDelivery> {
        if let id {
            let row: WarehouseDelivery = try await client.request("/containers", pathSegments: [id],
                                                                  cachePolicy: .reloadIgnoringLocalCacheData)
            guard row.id == id else { throw URLError(.cannotParseResponse) }
            return Paged(items: [row], total: 1, page: 1, pageSize: 1)
        }
        return try await client.request("/containers?page=\(page)&pageSize=\(pageSize)",
                                        cachePolicy: .reloadIgnoringLocalCacheData)
    }

    func receive(id: String, receipt: WarehouseDeliveryReceipt, server: String) async throws -> WarehouseDelivery {
        try await client.request("/containers", pathSegments: [id, "receive"], method: "POST", body: receipt,
                                 expectedServerURL: server)
    }

    func download(id: String, file: WarehouseDelivery.Attachment) async throws -> URL {
        try await client.download("/containers", pathSegments: [id, "attachments", file.id, "download"],
                                  fileName: file.filename, preserveFileName: true)
    }
}

struct WarehouseReceivingScreen: View {
    var containerID: String? = nil
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore

    private struct Preview: Identifiable {
        let id = UUID()
        let url: URL
    }
    private struct Query: Equatable {
        let revision: UUID
        let id: String?
        let page, pageSize: Int
    }

    @State private var page = 1
    @State private var pageSize = 25
    @State private var result: Paged<WarehouseDelivery>?
    @State private var errorMessage: String?
    @State private var preview: Preview?
    @State private var confirmation: WarehouseDelivery?
    @State private var working = false
    @State private var loading = false
    @State private var generation = 0

    private var query: Query {
        Query(revision: auth.sessionRevision, id: containerID, page: page, pageSize: pageSize)
    }
    private var busy: Bool { loading || working }
    private var authorized: Bool {
        auth.isLocal && auth.localWarehouseCode != nil && auth.has("purchasing.view")
    }

    var body: some View {
        Group {
            if !authorized {
                EmptyStateView(text: i18n.shop("Access denied.", "无权访问。"))
            } else if let result {
                content(result)
            } else if let errorMessage {
                RetryView(message: errorMessage) { Task { await load() } }
            } else {
                LoadingView(label: i18n.shop("Loading deliveries…", "正在加载到货记录…"))
            }
        }
        .navigationTitle(containerID == nil ? i18n.shop("Warehouse receiving", "本仓收货")
                         : result?.items.first?.label ?? i18n.shop("Delivery", "到货"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(working)
        .task(id: query) { await load() }
        .sheet(item: $preview) { file in
            QuickLookSheet(url: file.url)
                .onDisappear { TemporaryDownloadStore.remove(file.url) }
        }
        .alert(item: $confirmation) { row in
            Alert(title: Text(i18n.shop("Receive all \(row.total) tires?", "确认收到全部 \(row.total) 条轮胎？")),
                  message: Text(row.label + " · " + row.location + "\n" + i18n.shop(
                    "Confirm every quantity matches the manifest. Contact head office about any differences.",
                    "请核对清单，确认全部数量相符。如有差异，请联系总部。")),
                  primaryButton: .default(Text(i18n.shop("Receive", "确认收货"))) { Task { await receive(row) } },
                  secondaryButton: .cancel())
        }
    }

    private func content(_ data: Paged<WarehouseDelivery>) -> some View {
        List {
            if let errorMessage {
                Section {
                    InlineErrorText(message: errorMessage)
                    Button(i18n.shop("Refresh", "刷新")) { Task { await load() } }.disabled(busy)
                }
            }
            if working { ProgressView() }
            if containerID != nil, let row = data.items.first {
                manifest(row)
            } else {
                Section {
                    Text(i18n.shop("Check each delivery against its manifest. Contact head office about contract batches or differences.",
                                   "请按清单核对到货。合同批次和数量差异由总部处理。"))
                        .foregroundStyle(Theme.muted).font(.subheadline)
                    Picker(i18n.shop("Per page", "每页显示"), selection: $pageSize) {
                        ForEach([25, 50, 100], id: \.self) { count in Text(count.formatted()).tag(count) }
                    }
                    .onChange(of: pageSize) { _, _ in
                        page = 1
                        result = nil
                    }
                }
                if data.items.isEmpty {
                    EmptyStateView(text: i18n.shop("No deliveries found.", "暂无到货记录。"))
                }
                ForEach(data.items) { row in
                    NavigationLink(value: AppRoute.containerDetail(row.id)) {
                        summary(row)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { await load() }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if containerID == nil, data.pageSize > 0, data.total > data.pageSize {
                PagedFooter(page: data.page, totalPages: (data.total - 1) / data.pageSize + 1, total: data.total,
                            label: i18n.shop("deliveries", "批到货"), singularLabel: i18n.shop("delivery", "批到货"),
                            loading: busy) {
                    page = max(1, data.page - 1)
                    result = nil
                } onNext: {
                    page = data.page + 1
                    result = nil
                }
            }
        }
    }

    private func summary(_ row: WarehouseDelivery) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            AdaptiveStack(alignment: .firstTextBaseline) {
                Text(row.label)
                    .font(.body.monospaced().weight(.semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(status(row.status))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(row.received ? Theme.success : row.status == "ARRIVED" ? Theme.primary : Theme.muted)
            }
            Text([row.containerNumber?.nilIfBlank, row.supplier.name, row.location].compactMap { $0 }.joined(separator: " · "))
                .font(.subheadline)
            AdaptiveStack {
                Text(i18n.shop("\(row.total) tires", "\(row.total) 条轮胎"))
                    .frame(maxWidth: .infinity, alignment: .leading)
                if row.received, let receivedAt = row.receivedAt {
                    Text(AppFormat.dateTime(receivedAt))
                } else if let day = row.expectedWarehouseArrivalDate {
                    Text(i18n.shop("Expected ", "预计到仓 ") + AppFormat.calendarDate(day))
                }
            }
            .font(.caption).foregroundStyle(Theme.muted)
        }
        .padding(.vertical, Theme.Space.xs)
    }

    @ViewBuilder private func manifest(_ row: WarehouseDelivery) -> some View {
        Section { summary(row) }
        Section(i18n.shop("Manifest", "到货清单")) {
            ForEach(row.lines) { line in
                AdaptiveStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        Text(line.sku.sku).font(.subheadline.monospaced().weight(.semibold))
                        Text(line.sku.size).font(.caption).foregroundStyle(Theme.muted)
                        if let amount = line.cost(received: row.received, visible: auth.canViewCost) {
                            Text(i18n.shop("Unit cost ", "单位成本 ") + amount)
                                .font(.caption.monospacedDigit()).foregroundStyle(Theme.muted)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text("× \(line.units(received: row.received))").fontWeight(.semibold).monospacedDigit()
                }
            }
            LabeledContent(i18n.shop("Total tires", "轮胎总数"), value: row.total.formatted())
        }

        if !row.attachments.isEmpty {
            Section(i18n.shop("Documents", "单据")) {
                ForEach(row.attachments) { file in
                    Button {
                        Task { await download(file, for: row) }
                    } label: {
                        Label(file.filename, systemImage: "paperclip")
                    }
                    .disabled(busy)
                }
            }
        }

        if row.contractLinked {
            Text(i18n.shop("Contract batch handled by head office.", "合同批次，请联系总部。"))
                .foregroundStyle(Theme.muted)
        } else if row.status == "ARRIVED", auth.has("purchasing.receive") {
            Section {
                Button {
                    confirmation = row
                } label: {
                    Label(i18n.shop("Receive complete shipment", "确认全部收货"), systemImage: "shippingbox")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(busy || receipt(for: row) == nil)
            } footer: {
                Text(i18n.shop("If any quantities differ, contact head office before receiving.",
                               "如有数量差异，请先联系总部。"))
            }
        }
    }

    private func status(_ value: String) -> String {
        switch value {
        case "ORDERED": return i18n.shop("Ordered", "已订购")
        case "IN_TRANSIT": return i18n.shop("In transit", "在途")
        case "ARRIVED": return i18n.shop("Arrived", "已到仓")
        case "RECEIVED": return i18n.shop("Received", "已收货")
        default: return value
        }
    }

    private func receipt(for row: WarehouseDelivery) -> WarehouseDeliveryReceipt? {
        row.receipt(warehouse: auth.localWarehouseCode, permitted: authorized && auth.has("purchasing.receive"))
    }

    @MainActor private func load() async {
        guard authorized, !working else { return }
        let session = AppSessionIdentity(auth)
        let request = query
        generation += 1
        let token = generation
        loading = true
        errorMessage = nil
        defer { if token == generation { loading = false } }
        do {
            let data = try await WarehouseManifestAPI().load(id: containerID, page: page, pageSize: pageSize)
            guard session.isCurrent(auth), !Task.isCancelled, token == generation, query == request else { return }
            guard data.items.allSatisfy({ $0.belongs(to: auth.localWarehouseCode) }) else {
                result = nil
                throw URLError(.cannotParseResponse)
            }
            if containerID == nil, data.items.isEmpty, page > 1 {
                page = max(1, (data.total - 1) / max(data.pageSize, 1) + 1)
                if page != request.page { result = nil; return }
            }
            result = data
        } catch {
            guard session.isCurrent(auth), !Task.isCancelled, token == generation, query == request else { return }
            if [401, 403, 404].contains((error as? APIError)?.status ?? 0) { result = nil }
            errorMessage = error.localizedDescription
        }
    }

    @MainActor private func receive(_ row: WarehouseDelivery) async {
        guard !busy, row.id == containerID, result?.items.first == row, let input = receipt(for: row) else { return }
        let session = AppSessionIdentity(auth)
        working = true
        errorMessage = nil
        defer { working = false }
        do {
            let updated = try await WarehouseManifestAPI().receive(id: row.id, receipt: input, server: session.server)
            guard session.isCurrent(auth), !Task.isCancelled else { return }
            guard updated.id == row.id, updated.received, updated.belongs(to: auth.localWarehouseCode) else {
                throw URLError(.cannotParseResponse)
            }
            result = Paged(items: [updated], total: 1, page: 1, pageSize: 1)
        } catch {
            guard session.isCurrent(auth), !Task.isCancelled else { return }
            // Always reload the manifest after an uncertain write before taking another receipt.
            result = nil
            errorMessage = error.localizedDescription
        }
    }

    @MainActor private func download(_ file: WarehouseDelivery.Attachment, for row: WarehouseDelivery) async {
        guard !busy, authorized, result?.items.first == row, row.belongs(to: auth.localWarehouseCode),
              row.attachments.contains(file) else { return }
        let session = AppSessionIdentity(auth)
        working = true
        errorMessage = nil
        defer { working = false }
        do {
            let url = try await WarehouseManifestAPI().download(id: row.id, file: file)
            guard session.isCurrent(auth), !Task.isCancelled else { TemporaryDownloadStore.remove(url); return }
            preview = Preview(url: url)
        } catch {
            if session.isCurrent(auth) { errorMessage = error.localizedDescription }
        }
    }
}
