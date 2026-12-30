import CryptoKit
import SwiftUI

struct PurchaseSkuChoice: Codable, Identifiable {
    let id, sku, brand, model, size: String
    var label: String { "\(sku) - \(brand) \(model) \(size)" }
}

struct PurchaseSkuPreview: Decodable {
    struct Blocker: Decodable { let code, message: String }
    struct SKU: Decodable { let id, sku: String }
    let expectedVersion: String
    let canCorrect: Bool
    let blockers: [Blocker]
    let containerId, containerLineId: String
    let previousSku: SKU
    let nextSku: SKU?
    let shipmentIds, planIds: [String]
    let qty, containerQty: Int
    let lineAmount, containerAmount, unitCost: String
    let warehouseSaleableDate, expectedWarehouseArrivalDate: String?

    func request(container: String, line: String, source: String, target: String, reason: String) -> PurchaseSkuRequest? {
        let note = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canCorrect, blockers.isEmpty, containerId == container, containerLineId == line,
              previousSku.id == source, nextSku?.id == target, source != target,
              expectedVersion.count == 64, expectedVersion.allSatisfy(\.isHexDigit),
              !note.isEmpty, note.utf16.count <= 4000 else { return nil }
        return PurchaseSkuRequest(skuId: target, reason: note, requestId: UUID().uuidString, expectedVersion: expectedVersion)
    }
}

struct PurchaseSkuRequest: Codable {
    let skuId, reason, requestId, expectedVersion: String

    static func rejected(_ error: Error, replaying: Bool) -> Bool {
        guard let failure = error as? APIError, (400..<500).contains(failure.status),
              ![401, 403, 408, 429].contains(failure.status) else { return false }
        return !replaying || ["CONTAINER_SKU_CORRECTION_VERSION", "CONTAINER_SKU_CORRECTION_BLOCKED"].contains(failure.code ?? "")
    }
}

// One outstanding request per server, operator and container. A lost reply must
// replay the identical preview version and request ID, even after relaunch.
private struct PendingSkuCorrection: Codable {
    let lineId, originalSku: String
    let target: PurchaseSkuChoice
    let body: PurchaseSkuRequest

    static func location(server: String, user: String, container: String) throws -> URL {
        var folder = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("SkuCorrections", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        let scope = try JSONEncoder().encode([server, user, container])
        let digest = SHA256.hash(data: scope).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(digest)
    }

    static func read(_ url: URL) throws -> Self? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }
}

struct PurchaseSkuCorrectionSheet: View {
    let containerId: String
    let line: ContainerLine
    let onDone: (PurchaseSkuChoice) -> Void
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var choices = [PurchaseSkuChoice]()
    @State private var selected: PurchaseSkuChoice?
    @State private var preview: PurchaseSkuPreview?
    @State private var reason = ""
    @State private var errorText: String?
    @State private var busy = false
    @State private var searching = false
    @State private var pending: PendingSkuCorrection?
    @State private var location: URL?
    @State private var source: AppSessionIdentity?

    private var endpoint: [String] { [containerId, "lines", line.id, "sku-correction"] }
    private var allowed: Bool { source?.isCurrent(auth) == true && auth.has("purchasing.manage") }
    private var request: PurchaseSkuRequest? {
        guard let selected else { return nil }
        return preview?.request(container: containerId, line: line.id, source: line.skuId, target: selected.id, reason: reason)
    }

    var body: some View {
        NavigationStack {
            Form {
                if let errorText { InlineErrorText(message: errorText) }
                if let pending {
                    Section(i18n.plan("Unconfirmed correction", "待确认的更正")) {
                        Text("\(pending.originalSku) → \(pending.target.label)")
                        Text(pending.body.reason)
                        if pending.lineId == line.id {
                            Button(i18n.plan("Retry original request", "重试原请求")) { Task { await submit() } }
                                .disabled(!allowed)
                        } else {
                            Text(i18n.plan("Resolve this correction on its original line first.", "请先在原行确认此更正。"))
                        }
                    }
                } else if location != nil && allowed {
                    Section(i18n.plan("Replace SKU", "替换 SKU")) {
                        Text(line.sku.sku).font(.headline)
                        if let selected {
                            Text(selected.label)
                            Button(i18n.plan("Choose another SKU", "选择其他 SKU")) {
                                self.selected = nil
                                preview = nil
                                errorText = nil
                            }
                            if preview == nil && !busy {
                                Button(i18n.plan("Review changes", "预览变更")) { Task { await review(selected) } }
                            }
                        } else {
                            TextField(i18n.plan("Search SKU or size", "搜索 SKU 或规格"), text: $query)
                                .autocorrectionDisabled()
                            if searching {
                                ProgressView()
                            } else if query.nilIfBlank != nil && choices.isEmpty {
                                Text(i18n.plan("No matching replacement", "无匹配的替换项")).foregroundStyle(.secondary)
                            }
                            ForEach(choices) { item in
                                Button(item.label) {
                                    selected = item
                                    Task { await review(item) }
                                }
                            }
                        }
                    }
                    if let preview { impact(preview) }
                }
                if busy { ProgressView() }
            }
            .disabled(busy)
            .navigationTitle(i18n.plan("Correct SKU", "更正 SKU"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(i18n.plan("Close", "关闭")) { dismiss() }.disabled(busy)
                }
            }
            .interactiveDismissDisabled(busy)
            .task(id: AppSessionIdentity(auth)) {
                if source != nil && !allowed { dismiss(); return }
                guard let user = auth.user?.id, auth.has("purchasing.manage") else { dismiss(); return }
                let identity = AppSessionIdentity(auth)
                source = identity
                do {
                    let file = try PendingSkuCorrection.location(server: identity.server, user: user, container: containerId)
                    pending = try PendingSkuCorrection.read(file)
                    location = file
                } catch { errorText = error.localizedDescription }
            }
            .task(id: query) { await search(query) }
        }
    }

    @ViewBuilder private func impact(_ data: PurchaseSkuPreview) -> some View {
        Section(i18n.plan("Impact", "影响范围")) {
            Text("\(data.previousSku.sku) → \(data.nextSku?.sku ?? "—")").font(.headline)
            LabeledContent(i18n.plan("Line", "此行"), value: "\(data.qty) × \(data.unitCost) = \(data.lineAmount)")
            LabeledContent(i18n.plan("Container total", "整柜合计"), value: "\(data.containerQty) · \(data.containerAmount)")
            LabeledContent(i18n.plan("Shipments / plans", "发货 / 计划"), value: "\(data.shipmentIds.count) / \(data.planIds.count)")
            if let arrival = data.expectedWarehouseArrivalDate {
                LabeledContent(i18n.plan("Arrival", "预计到仓"), value: arrival)
            }
            if let date = data.warehouseSaleableDate {
                LabeledContent(i18n.plan("Saleable", "可售日期"), value: date)
            }
            ForEach(data.blockers.indices, id: \.self) { index in
                Text(data.blockers[index].message).foregroundStyle(Theme.danger)
            }
        }
        if data.canCorrect && data.blockers.isEmpty {
            Section {
                TextField(i18n.plan("Required reason", "必填原因"), text: $reason, axis: .vertical)
                Button(i18n.plan("Confirm correction", "确认更正")) { Task { await submit() } }
                    .disabled(request == nil)
            }
        }
    }

    @MainActor private func search(_ term: String) async {
        choices = []
        searching = false
        guard let value = term.nilIfBlank, allowed, pending == nil else { return }
        searching = true
        defer { if query == term && !Task.isCancelled { searching = false } }
        do {
            try await Task.sleep(for: .milliseconds(250))
            guard allowed, selected == nil else { return }
            let path = "/containers?q=" + ReplenishmentAPI.queryValue(value)
            let page: Paged<PurchaseSkuChoice> = try await APIClient.shared.request(path, pathSegments: [containerId, "sku-correction-skus"], cachePolicy: .reloadIgnoringLocalCacheData)
            guard !Task.isCancelled, query == term, allowed, selected == nil else { return }
            choices = page.items.filter { $0.id != line.skuId }
            errorText = nil
        } catch {
            if !Task.isCancelled, allowed, query == term { errorText = error.localizedDescription }
        }
    }

    @MainActor private func review(_ choice: PurchaseSkuChoice) async {
        guard !busy, allowed, pending == nil, selected?.id == choice.id else { return }
        busy = true
        defer { busy = false }
        errorText = nil
        do {
            let route = "/containers?skuId=" + ReplenishmentAPI.queryValue(choice.id)
            let data: PurchaseSkuPreview = try await APIClient.shared.request(route, pathSegments: endpoint + ["preview"], cachePolicy: .reloadIgnoringLocalCacheData)
            if allowed, selected?.id == choice.id { preview = data }
        } catch { if allowed { errorText = error.localizedDescription } }
    }

    @MainActor private func submit() async {
        struct Result: Decodable { let correctionId, containerLineId: String }
        guard !busy, allowed, let location else { return }
        busy = true
        defer { busy = false }
        errorText = nil
        let replay = pending != nil
        do {
            let item: PendingSkuCorrection
            if let stored = try PendingSkuCorrection.read(location) {
                guard stored.body.requestId == pending?.body.requestId, stored.lineId == line.id else {
                    pending = stored
                    return
                }
                item = stored
            } else {
                guard !replay, let selected, let request else { dismiss(); return }
                item = PendingSkuCorrection(lineId: line.id, originalSku: line.sku.sku, target: selected, body: request)
                try JSONEncoder().encode(item).write(to: location, options: [.atomic, .completeFileProtection])
                pending = item
            }
            let result: Result = try await APIClient.shared.request("/containers", pathSegments: endpoint, method: "POST", body: item.body, expectedServerURL: source?.server)
            guard allowed else { return }
            guard result.containerLineId == line.id, !result.correctionId.isEmpty else { throw URLError(.badServerResponse) }
            try FileManager.default.removeItem(at: location)
            onDone(item.target)
        } catch {
            guard allowed else { return }
            if PurchaseSkuRequest.rejected(error, replaying: replay),
               (try? FileManager.default.removeItem(at: location)) != nil {
                pending = nil
                preview = nil
            }
            errorText = error.localizedDescription
        }
    }
}
