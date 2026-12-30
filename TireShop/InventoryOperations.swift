import SwiftUI

/// Match the inventory journal. Resolve each SKU at each site to cents before summing.
enum InventoryValuation {
    static func amount(_ quantity: Int, _ unitCost: String?) -> Decimal? {
        guard let raw = unitCost, let price = Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX")),
              !price.isNaN else { return nil }
        var total = Decimal(quantity) * price
        var rounded = Decimal.zero
        NSDecimalRound(&rounded, &total, 2, .plain)
        return rounded
    }

    static func variance(before: Int, after: Int, unitCost: String?) -> Decimal? {
        guard let from = amount(before, unitCost), let to = amount(after, unitCost) else { return nil }
        return to - from
    }

    static func display(_ amount: Decimal?) -> String {
        guard let amount else { return "—" }
        return AppFormat.money(NSDecimalNumber(decimal: amount).doubleValue)
    }

    static func unit(_ cost: String?) -> String { display(amount(1, cost)) }
}

extension TireSku {
    func unitCost(at warehouse: String?) -> String? {
        guard let warehouse else { return priceCost }
        return inventory.first { $0.location == warehouse }?.unitCost
    }
}

/// Snapshot the rows on demand. The list merges overlapping pages by SKU, so
/// group the displayed rows into ranges without counting duplicate SKUs.
struct InventoryBreakdown: Identifiable {
    struct RangeTotal: Identifiable {
        let id: Int
        let lastRow: Int
        let total: InventoryTotals
    }
    let id = UUID()
    let matching: InventoryTotals?
    let selection: InventoryTotals?
    let ranges: [RangeTotal]

    init(items: [TireSku], pageSize: Int, location: String?, selected: Set<String>, matching: InventoryTotals?) {
        self.matching = matching
        let picked = selected.isEmpty ? [] : items.filter { selected.contains($0.id) }
        selection = picked.isEmpty ? nil : .subtotal(picked, location: location)
        let size = max(1, min(pageSize, items.count))
        ranges = stride(from: 0, to: items.count, by: size).map { index in
            let end = min(index + size, items.count)
            return RangeTotal(id: index + 1, lastRow: end, total: .subtotal(items[index..<end], location: location))
        }
    }
}

struct InventoryBreakdownSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var i18n: I18nStore
    @EnvironmentObject private var auth: AuthStore
    let snapshot: InventoryBreakdown

    var body: some View {
        NavigationStack {
            List {
                if let selection = snapshot.selection {
                    section(i18n.shop("Selected rows in this list", "当前列表中已选的记录"), selection)
                }
                if let matching = snapshot.matching {
                    section(i18n.shop("All matching SKUs", "符合条件的全部 SKU"), matching)
                }
                ForEach(snapshot.ranges) { range in
                    section(i18n.shop("Rows", "行") + " \(range.id)–\(range.lastRow)", range.total)
                }
            }
            .navigationTitle(i18n.shop("Stock subtotals", "库存小计"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(i18n.t("common.done")) { dismiss() } }
            }
        }
    }

    private func section(_ title: String, _ total: InventoryTotals) -> some View {
        Section(title) {
            LabeledContent(total.location ?? i18n.t("inventory.allWarehouses"),
                           value: i18n.t(total.skus == 1 ? "inventory.oneSku" : "inventory.skuCount", ["n": total.skus.formatted()]))
            LabeledContent(i18n.t("inventory.onHand"), value: total.units.formatted())
            if auth.canViewCost, let cost = total.costValue {
                LabeledContent(i18n.t("inventory.costValue"), value: AppFormat.money(cost))
            }
            LabeledContent(i18n.t("inventory.retailValue"), value: AppFormat.money(total.retailValue))
        }.monospacedDigit()
    }
}

/// Keep the combined response only until the first matching list request.
/// A change of filter, warehouse or page invalidates the one-use snapshot.
@MainActor
final class InventoryFirstLoad {
    private let api: InventoryAPI
    private var staged: (InventoryListRequest, InventorySkuPage)?

    init(client: APIClient) { api = InventoryAPI(client: client) }

    func prepare(_ request: InventoryListRequest) async throws -> [Warehouse] {
        let page = try await fetch(request, page: 1, size: 100, initial: true)
        try Task.checkCancellation()
        guard let warehouses = page.warehouses, page.page == 1, page.pageSize > 0 else {
            throw URLError(.badServerResponse)
        }
        let selected = warehouses.first(where: \.isDefault)?.code ?? warehouses.first?.code
        var resolved = request
        resolved.location = selected
        if page.totals?.location == nil || page.totals?.location == selected {
            staged = (resolved, page)
        }
        return warehouses
    }

    func load(_ request: InventoryListRequest, page: Int, size: Int) async throws -> InventorySkuPage {
        let candidate = staged
        staged = nil
        if page == 1, let (scope, data) = candidate, scope == request { return data }
        return try await fetch(request, page: page, size: size, initial: false)
    }

    private func fetch(_ request: InventoryListRequest, page: Int, size: Int, initial: Bool) async throws -> InventorySkuPage {
        try await api.listSkus(
            q: request.q, category: request.category, position: request.position, brand: request.brand,
            sortBy: request.sortBy, sortOrder: request.sortOrder, inStock: request.inStock,
            location: initial ? nil : request.location, page: page, pageSize: size, initial: initial
        )
    }
}

struct SkuPurchasingChange: Encodable {
    let purchasingStatus: String
    let expectedVersion: Int
    let reason: String

    init?(current: String, next: String, version: Int, reason: String) {
        guard current != next, ["NORMAL", "STOPPED"].contains(next), (1...2147483646).contains(version),
              let trimmed = reason.nilIfBlank, trimmed.utf16.count <= 500 else { return nil }
        self.purchasingStatus = next
        self.expectedVersion = version
        self.reason = trimmed
    }
}

struct SkuPurchasingSnapshot: Decodable, Equatable {
    let id: String
    let purchasingStatus: String
    let purchasingStatusVersion: Int

    init(sku: TireSku) {
        id = sku.id
        purchasingStatus = sku.purchasingStatus ?? "NORMAL"
        purchasingStatusVersion = sku.purchasingStatusVersion ?? 1
    }
}

struct SkuDeletionResponse: Decodable {
    struct Blocked: Decodable, Identifiable { let id, sku, reason: String }
    let deleted: Int
    let blocked: [Blocked]
}

extension InventoryAPI {
    func changePurchasing(_ id: String, input: SkuPurchasingChange, server: String) async throws -> SkuPurchasingSnapshot {
        try await client.request("/inventory/skus/\(id)/purchasing-status", method: "PATCH",
                                 body: input, expectedServerURL: server)
    }

    func deleteSkus(ids: Set<String>, server: String) async throws -> SkuDeletionResponse {
        guard !ids.isEmpty else { throw URLError(.badURL) }
        return try await client.request("/inventory/skus/delete", method: "POST",
                                        body: ["ids": ids.sorted()], expectedServerURL: server)
    }
}

struct SkuPurchasingSection: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    let sku: TireSku
    @State private var snapshot: SkuPurchasingSnapshot?
    @State private var editing = false
    @State private var reason = ""
    @State private var busy = false
    @State private var conflict = false
    @State private var error: String?

    private var current: SkuPurchasingSnapshot { snapshot ?? SkuPurchasingSnapshot(sku: sku) }
    private var stopped: Bool { current.purchasingStatus == "STOPPED" }
    private var action: String {
        stopped ? i18n.shop("Resume purchasing", "恢复采购") : i18n.shop("Stop purchasing", "停止采购")
    }
    private var change: SkuPurchasingChange? {
        SkuPurchasingChange(current: current.purchasingStatus, next: stopped ? "NORMAL" : "STOPPED",
                            version: current.purchasingStatusVersion, reason: reason)
    }

    var body: some View {
        Section(i18n.shop("Purchasing", "采购")) {
            LabeledContent(i18n.shop("Status", "状态"), value: stopped ? i18n.shop("Stopped", "已停止") : i18n.shop("Normal", "正常"))
            if auth.has("inventory.manage") {
                if editing {
                    Text(i18n.shop("Version \(current.purchasingStatusVersion) · Recorded in the audit log.",
                                   "版本 \(current.purchasingStatusVersion) · 更改将写入审计日志。"))
                        .font(.footnote).foregroundStyle(.secondary)
                    TextField(i18n.shop("Reason for change", "更改原因"), text: $reason, axis: .vertical)
                        .disabled(busy || conflict)
                    if reason.utf16.count > 500 {
                        Text(i18n.shop("Limit the reason to 500 characters.", "原因不能超过 500 个字符。")).foregroundStyle(.red)
                    }
                    if let error { InlineErrorText(message: error) }
                    if conflict {
                        Button(i18n.shop("Reload status", "重新加载采购状态")) { Task { await refresh() } }
                    } else {
                        Button(action, role: stopped ? nil : .destructive) { Task { await submit() } }
                            .disabled(change == nil)
                    }
                    Button(i18n.shop("Cancel", "取消"), role: .cancel) { reset() }
                } else {
                    Button(action) { editing = true }
                }
                if busy { ProgressView() }
            }
        }
        .disabled(busy)
    }

    private func reset() {
        reason = ""
        error = nil
        conflict = false
        editing = false
    }

    @MainActor private func refresh() async {
        guard !busy, auth.has("inventory.manage") else { return }
        let session = AppSessionIdentity(auth)
        busy = true
        defer { busy = false }
        do {
            let fresh = try await InventoryAPI().getSku(id: sku.id)
            guard session.isCurrent(auth) else { return }
            snapshot = SkuPurchasingSnapshot(sku: fresh)
            reset()
        } catch { self.error = error.localizedDescription }
    }

    @MainActor private func submit() async {
        guard !busy, !conflict, auth.has("inventory.manage"), let change else { return }
        let session = AppSessionIdentity(auth)
        busy = true
        defer { busy = false }
        do {
            let fresh = try await InventoryAPI().changePurchasing(sku.id, input: change, server: session.server)
            guard session.isCurrent(auth), fresh.id == sku.id else { return }
            snapshot = fresh
            reset()
            BrowsingRecords.changed(.inventory, id: sku.id)
        } catch {
            conflict = (error as? APIError)?.code == "INVENTORY_PURCHASING_STATUS_CONFLICT" || (error as? APIError)?.status == 409
            self.error = conflict ? i18n.shop("Purchasing changed. Reload before trying again.", "采购状态已更改，请重新加载。") : error.localizedDescription
        }
    }
}

struct SkuDeletionSelection: Identifiable {
    let id = UUID()
    let items: [TireSku]
    var ids: Set<String> { Set(items.map(\.id)) }
}

struct SkuDeletionReview: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss
    let ids: Set<String>
    let items: [TireSku]
    let client: APIClient
    let onResult: (SkuDeletionResponse) -> Void
    @State private var result: SkuDeletionResponse?
    @State private var confirm = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if let result {
                    Label(i18n.shop("Deleted \(result.deleted) SKUs", "已删除 \(result.deleted) 个 SKU"), systemImage: "checkmark.circle")
                    if !result.blocked.isEmpty {
                        Section(i18n.shop("Kept", "已保留")) {
                            ForEach(result.blocked) { item in
                                LabeledContent(item.sku, value: item.reason == "has stock" ? i18n.shop("In stock", "有库存") :
                                               item.reason == "has history" ? i18n.shop("Has history", "有历史记录") : item.reason)
                            }
                        }
                    }
                } else {
                    if let error { InlineErrorText(message: error) }
                    Text(i18n.shop("Deletion is permanent. SKUs with stock or transaction history will be kept.",
                                   "删除后无法恢复。有库存或历史交易记录的 SKU 将保留。"))
                    ForEach(items) { sku in
                        RowLine(title: sku.sku, subtitle: "\(sku.brand) \(sku.model) · \(sku.size)")
                    }
                    Button(i18n.shop("Delete \(ids.count) selected SKUs", "删除选中的 \(ids.count) 个 SKU"), role: .destructive) {
                        confirm = true
                    }
                    .disabled(!auth.has("inventory.manage") || busy || ids.isEmpty || ids != Set(items.map(\.id)))
                    if busy { ProgressView() }
                }
            }
            .navigationTitle(i18n.shop("Review deletion", "确认删除"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(i18n.t(result == nil ? "common.cancel" : "common.done")) { dismiss() }.disabled(busy)
                }
            }
            .interactiveDismissDisabled(busy)
            .alert(i18n.shop("Permanently delete \(ids.count) SKUs?", "永久删除 \(ids.count) 个 SKU？"), isPresented: $confirm) {
                Button(i18n.shop("Delete", "删除"), role: .destructive) { Task { await remove() } }
                Button(i18n.shop("Cancel", "取消"), role: .cancel) {}
            }
        }
    }

    @MainActor private func remove() async {
        guard auth.has("inventory.manage"), !busy, result == nil, !ids.isEmpty, ids == Set(items.map(\.id)) else { return }
        let session = AppSessionIdentity(auth)
        busy = true
        defer { busy = false }
        do {
            let response = try await InventoryAPI(client: client).deleteSkus(ids: ids, server: session.server)
            guard session.isCurrent(auth) else { return }
            result = response
            onResult(response)
        } catch { self.error = error.localizedDescription }
    }
}
