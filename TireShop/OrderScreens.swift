import SwiftUI

// Web Orders — storefront-placed orders an operator confirms into a Sale.
// Ported from apps/web/app/orders/{page.tsx,[id]/page.tsx}.

@MainActor
final class OrdersListStore: PagedListStore<Order, String> {
    override init(pageSize: Int = 50, loader: @escaping Loader = { status, page, size in
        try await OrdersAPI().list(status: status, page: page, pageSize: size)
    }) {
        super.init(pageSize: pageSize, loader: loader)
    }

    func reload(status: String) async {
        await reload(scope: status)
    }
}

private struct StaffOrderSummary: Codable, Identifiable {
    let id, status, fulfillment, createdAt, total, location: String
    let ref, handoffState, paidAt, fulfillmentStatus, retailPickupAt, retailPickupTimeZone: String?
    let customer: OrderCustomerRef?
    let storefrontPrepaid: Bool?
    struct Sale: Codable {
        let id: String
        let ref, status, handoffInvoiceVoidedAt: String?
    }
    let customerUser: OrderUserRef?
    let sale: Sale?
    let remainingQty: Int?
    var closed: Bool {
        status == "CANCELLED" || sale?.handoffInvoiceVoidedAt != nil ||
            (status == "CONFIRMED" && sale == nil) || ["DRAFT", "QUOTE", "CANCELLED"].contains(sale?.status ?? "")
    }
}

private struct StaffOrderQuery: Equatable {
    var queue = "ACTIVE"
    var status = ""
    var method = ""
    var local: String?
}

struct OrdersListNativeView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @State private var filter = StaffOrderQuery()
    @StateObject private var store = PagedListStore<StaffOrderSummary, StaffOrderQuery> { scope, page, size in
        var path = "/orders?queue=\(scope.queue)&page=\(page)&pageSize=\(size)"
        if !scope.status.isEmpty { path += "&status=\(scope.status)" }
        if !scope.method.isEmpty { path += "&method=\(scope.method)" }
        let page: Paged<StaffOrderSummary> = try await APIClient.shared.request(path, cachePolicy: .reloadIgnoringLocalCacheData)
        guard scope.local == nil || page.items.allSatisfy({ $0.location == scope.local }) else {
            throw URLError(.cannotParseResponse)
        }
        return page
    }

    private var scopedFilter: StaffOrderQuery {
        var query = filter
        query.local = auth.localWarehouseCode
        return query
    }

    var body: some View {
        AdaptiveFilterList(onRefresh: {
            if auth.canOperateShopOrders { await store.reload(scope: scopedFilter) }
        }) {
            VStack(alignment: .leading) {
                SectionTabs(i18n.shop("Queue", "队列"), selection: $filter.queue,
                            options: ["ACTIVE","FULFILLED","REVIEW","ALL"], label: { i18n.orderLabel($0) })
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Theme.Space.lg) { filters }
                    VStack(alignment: .leading) { filters }
                }
            }.padding(.horizontal, Theme.Space.lg)
        } rows: {
            if !auth.canOperateShopOrders {
                EmptyStateView(text: i18n.shop("Access denied.", "无权访问。"))
            } else if !store.loaded || store.scope != scopedFilter { LoadingView(label: i18n.t("common.loading")) }
            else {
                ForEach(store.items) { order in
                    NavigationLink(value: AppRoute.orderDetail(order.id)) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(order.ref ?? order.id).font(.headline)
                            Text(order.customer?.company ?? order.customer?.name ?? "")
                            if let user = order.customerUser {
                                Text(user.email).font(.subheadline).foregroundStyle(.secondary)
                            }
                            if auth.has("sales.view"), let ref = order.sale?.ref {
                                Label(ref, systemImage: "doc.text").font(.caption)
                            }
                            LabeledContent(i18n.orderLabel(order.fulfillment), value: AppFormat.money(order.total))
                            if order.fulfillmentStatus == "EXPIRED" {
                                Label(i18n.orderLabel("EXPIRED"), systemImage: "clock.badge.exclamationmark")
                                    .font(.caption).foregroundStyle(.orange)
                            }
                            if !order.closed, let remaining = order.remainingQty {
                                Text(i18n.shop("\(remaining) remaining", "剩余 \(remaining) 件")).font(.caption)
                            }
                            if order.fulfillment == "PICKUP", let date = AppFormat.date(order.retailPickupAt) {
                                let zone = order.retailPickupTimeZone.flatMap(TimeZone.init(identifier:)) ?? ShopClock.timeZone
                                Text(AppFormat.dateTime(date, locale: .current, timeZone: zone) + " · " + zone.identifier)
                                    .font(.footnote)
                            }
                            Text([i18n.orderLabel(order.status), order.handoffState.map { i18n.orderLabel($0) },
                                  AppFormat.dateTime(order.createdAt)].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .contextMenu {
                        if auth.has("sales.view"), let sale = order.sale {
                            NavigationLink(value: AppRoute.saleDetail(sale.id)) {
                                Label(i18n.shop("View sale", "查看销售单"), systemImage: "doc.text")
                            }
                        }
                    }
                }
                if store.items.isEmpty && !store.loading && store.errorMessage == nil {
                    Text(i18n.shop("No orders", "暂无订单")).foregroundStyle(Theme.muted)
                }
                PagedListFooter(store: store)
            }
        }
        .background(Theme.background)
        .onChange(of: filter.queue) { _, _ in filter.status = "" }
        .task(id: scopedFilter) { if auth.canOperateShopOrders { await store.reload(scope: scopedFilter) } }
        .modifier(ShopReadTracking(section: "orders", ids: placedOrderIDs))
    }

    private var placedOrderIDs: [String] {
        guard store.scope == scopedFilter, let latest = store.latestPage else { return [] }
        return latest.items.filter {
            ShopUnreadCounts.isPlaced(prepaid: $0.storefrontPrepaid, paidAt: $0.paidAt)
        }.map(\.id)
    }

    @ViewBuilder private var filters: some View {
        Menu {
            Picker(i18n.shop("Status", "状态"), selection: $filter.status) {
                Text(i18n.orderLabel("ALL")).tag("")
                ForEach(["PENDING","CONFIRMED","CANCELLED"], id: \.self) { Text(i18n.orderLabel($0)).tag($0) }
            }
            Picker(i18n.shop("Method", "方式"), selection: $filter.method) {
                Text(i18n.orderLabel("ALL")).tag("")
                ForEach(["PICKUP","DELIVERY","FREIGHT"], id: \.self) { Text(i18n.orderLabel($0)).tag($0) }
            }
        } label: {
            let active = [filter.status, filter.method].filter { !$0.isEmpty }.map { i18n.orderLabel($0) }
            Label(active.isEmpty ? i18n.shop("Filters", "筛选") : active.joined(separator: " · "), systemImage: "line.3.horizontal.decrease")
        }
        .frame(minHeight: 44)
        if auth.canManageShopInquiries {
            NavigationLink(i18n.shop("Retail inquiries", "零售询价")) { RetailInquiriesView() }
                .frame(minHeight: 44)
        }
    }
}

struct OrderDetailNativeView: View {
    let id: String
    @EnvironmentObject private var auth: AuthStore

    private var order: Order? { operations?.order }
    @State private var operations: ShopOrderOperations?
    @EnvironmentObject private var i18n: I18nStore
    @State private var confirmAction: Bool?
    @State private var loaded = false
    @State private var errorMessage: String?
    @State private var working = false

    var body: some View {
        Group {
            if !auth.canOperateShopOrders {
                EmptyStateView(text: i18n.shop("Access denied.", "无权访问。"))
            } else if !loaded {
                LoadingView(label: i18n.shop("Loading...", "正在加载…"))
            } else if let order, !auth.isLocal || auth.localWarehouseCode == order.location {
                content(order)
            } else {
                RetryView(message: errorMessage ?? i18n.shop("Order not found.", "找不到订单。")) { Task { await load() } }
            }
        }
        .navigationTitle(order?.ref ?? i18n.shop("Order", "订单"))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: auth.sessionRevision) { if !working { await load() } }
    }

    private func content(_ order: Order) -> some View {
        List {
            Section {
                RowLine(title: i18n.shop("Status", "状态"), subtitle: nil, trailing: i18n.orderLabel(order.status))
                RowLine(title: i18n.shop("Placed", "下单时间"), trailing: AppFormat.dateTime(order.createdAt))
                RowLine(title: i18n.shop("Customer", "客户"), subtitle: order.customer.company, trailing: order.customer.name)
                RowLine(title: i18n.shop("Warehouse", "仓库"), subtitle: nil, trailing: order.location)
                if let email = order.customerUser?.email {
                    RowLine(title: i18n.shop("Placed by", "下单人"), subtitle: nil, trailing: email)
                }
                RowLine(title: i18n.shop("Fulfillment", "配送方式"), subtitle: order.deliveryAddress?.nilIfBlank ?? operations?.facts.deliveryAddressData?.display, trailing: i18n.orderLabel(order.fulfillment))
                if let eta = operations?.facts.estimatedDeliveryAt {
                    RowLine(title: i18n.shop("Estimated delivery", "预计送达"), trailing: AppFormat.dateTime(eta))
                }
                if let notes = order.notes, !notes.isEmpty {
                    RowLine(title: i18n.shop("Notes", "备注"), subtitle: notes, trailing: nil)
                }
            }

            if let operations {
                ShopOrderActions(order: order, details: operations, busy: $working) { await load() }
                    .id(operations.handoffVersion)
            }
            if auth.canManageShopInquiries {
                NavigationLink(i18n.shop("Substitution authorization", "替代品授权")) {
                    ShopSubstitutionsView(orderID: order.id, pending: order.status == "PENDING")
                }
            }
            Section(i18n.shop("Lines", "明细")) {
                ForEach(order.lines) { line in
                    RowLine(
                        title: line.description,
                        subtitle: [operations?.lineNames[line.id].flatMap { $0 == line.description ? nil : $0 },
                                   "\(line.qty) × \(AppFormat.money(line.unitPrice))"].compactMap { $0 }.joined(separator: " · "),
                        trailing: AppFormat.money(line.lineTotal)
                    )
                }
                totals(order)
            }

            if order.status == "PENDING", let operations {
                Section {
                    if let block = operations.confirmationBlock {
                        Label(reason(block), systemImage: "info.circle")
                            .foregroundStyle(Theme.muted).font(.subheadline)
                    }
                    PrimaryButton(title: i18n.shop("Confirm into Sale", "确认并转为销售单"),
                                  disabled: working || operations.confirmationBlock != nil) {
                        confirmAction = true
                    }
                    SecondaryButton(title: i18n.shop("Cancel order", "取消订单"), disabled: working) {
                        confirmAction = false
                    }
                }
            } else if auth.has("sales.view"), let sale = order.sale ?? order.saleId.map({ OrderSaleRef(id: $0, ref: nil) }) {
                Section {
                    NavigationLink(value: AppRoute.saleDetail(sale.id)) {
                        let payment = auth.has("payments.collect") && operations?.pickupPayment == true
                        RowLine(title: payment ? i18n.shop("Record payment", "登记收款") : i18n.shop("View Sale", "查看销售单"),
                                subtitle: nil, trailing: sale.ref)
                    }
                }
            }

            if let errorMessage {
                Section {
                    Text(errorMessage).foregroundStyle(Theme.danger).font(.subheadline)
                }
            }
        }
        .listStyle(.insetGrouped)
        .disabled(working)
        .refreshable { if !working { await load() } }
        .modifier(ShopReadTracking(section: "orders", ids: order.id == id && ShopUnreadCounts.isPlaced(
            prepaid: operations?.facts.storefrontPrepaid, paidAt: operations?.facts.paidAt
        ) ? [order.id] : []))
        .alert(confirmAction == true ? i18n.shop("Confirm this order into a sale?", "将订单确认为销售单？") : i18n.shop("Cancel this order?", "取消订单？"),
               isPresented: Binding(get: { confirmAction != nil }, set: { if !$0 { confirmAction = nil } }), presenting: confirmAction) { next in
            Button(i18n.shop("Confirm", "确认")) { Task { await act(confirm: next) } }
            Button(i18n.shop("Back", "返回"), role: .cancel) {}
        }
    }

    @ViewBuilder private func totals(_ order: Order) -> some View {
        if let fee = operations?.deliveryFee {
            RowLine(title: i18n.shop("Delivery fee", "配送费"), trailing: AppFormat.money(fee))
        }
        let subtotal = operations?.deliveryFee == nil
            ? i18n.shop("Subtotal", "小计") : i18n.shop("Subtotal including delivery", "含配送费小计")
        RowLine(title: subtotal, trailing: AppFormat.money(order.subtotal))
        let taxLabel = i18n.shop("Sales tax", "销售税") + (operations?.taxPercentage.map { " (\($0))" } ?? "")
        RowLine(title: taxLabel, trailing: operations?.tax.map { AppFormat.money($0) } ?? "—")
        RowLine(title: i18n.shop("Total", "合计"), trailing: AppFormat.money(order.total))
        if let quoted = operations?.quotedCardFee {
            RowLine(title: i18n.shop("Quoted card fee", "预计刷卡手续费"), trailing: AppFormat.money(quoted))
        }
    }

    private func reason(_ value: ShopOrderOperations.ConfirmationBlock) -> String {
        switch value {
        case .checkout: return i18n.shop("Online checkout confirms this order automatically.", "此订单由线上结账自动确认。")
        case .inactive: return i18n.shop("This warehouse is inactive.", "此仓库已停用。")
        case .expired: return i18n.shop("The reservation has expired.", "预留已过期。")
        }
    }

    @MainActor private func load() async {
        guard auth.canOperateShopOrders else { return }
        let session = AppSessionIdentity(auth)
        let wasWorking = working
        working = true
        defer { working = wasWorking }
        do {
            let data: ShopOrderOperations = try await APIClient.shared.request(
                "/orders", pathSegments: [id], cachePolicy: .reloadIgnoringLocalCacheData)
            guard session.isCurrent(auth), !Task.isCancelled else { return }
            guard data.order.id == id, !auth.isLocal || data.order.location == auth.localWarehouseCode else {
                throw URLError(.badServerResponse)
            }
            operations = data
            errorMessage = nil
        } catch {
            guard session.isCurrent(auth), !Task.isCancelled else { return }
            operations = nil
            errorMessage = (error as? LocalizedError)?.errorDescription ?? i18n.shop("Could not load order.", "无法加载订单。")
        }
        loaded = true
    }

    @MainActor private func act(confirm: Bool) async {
        guard auth.canOperateShopOrders, !working, let operations, operations.order.status == "PENDING",
              !auth.isLocal || operations.order.location == auth.localWarehouseCode,
              !confirm || operations.confirmationBlock == nil else { return }
        let session = AppSessionIdentity(auth)
        working = true
        defer { working = false }
        errorMessage = nil
        do {
            let _: EmptyResponse = try await APIClient.shared.request(
                "/orders", pathSegments: [id, confirm ? "confirm" : "cancel"], method: "POST",
                body: EmptyBody(), expectedServerURL: session.server)
            guard session.isCurrent(auth), !Task.isCancelled else { return }
            NotificationCenter.default.post(name: .shopNotificationsChanged, object: nil)
            await load()
        } catch {
            guard session.isCurrent(auth), !Task.isCancelled else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? i18n.shop("Action failed.", "操作失败。")
        }
    }
}
