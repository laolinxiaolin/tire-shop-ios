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

struct OrdersListNativeView: View {
    @State private var status = "PENDING"
    @StateObject private var store = OrdersListStore()
    private let statuses = ["PENDING", "CONFIRMED", "CANCELLED"]

    var body: some View {
        AdaptiveFilterList {
            Picker("Status", selection: $status) {
                ForEach(statuses, id: \.self) { Text($0.capitalized).tag($0) }
            }
            .adaptivePickerStyle()
            .padding(.horizontal, Theme.Space.lg)
            .padding(.vertical, Theme.Space.sm)
        } rows: {
            if !store.loaded {
                LoadingView(label: "Loading...")
            } else {
                ForEach(store.items) { order in
                    NavigationLink(value: AppRoute.orderDetail(order.id)) {
                        RowLine(
                            title: "\(order.ref ?? "Order") - \(order.customer.company ?? order.customer.name)",
                            subtitle: "\(order.fulfillment.capitalized) - \(AppFormat.dateTime(order.createdAt))",
                            trailing: AppFormat.money(order.total)
                        )
                    }
                }
                if store.items.isEmpty && !store.loading && store.errorMessage == nil {
                    Text("No \(status.lowercased()) orders.").foregroundStyle(Theme.muted)
                }
                PagedListFooter(store: store)
            }
        }
        .refreshable { await store.reload(status: status) }
        .background(Theme.background)
        .task(id: status) { await store.reload(status: status) }
    }
}

struct OrderDetailNativeView: View {
    let id: String

    @State private var order: Order?
    @State private var loaded = false
    @State private var errorMessage: String?
    @State private var working = false

    var body: some View {
        Group {
            if !loaded {
                LoadingView(label: "Loading...")
            } else if let order {
                content(order)
            } else {
                RetryView(message: errorMessage ?? "Order not found.") { Task { await load() } }
            }
        }
        .navigationTitle(order?.ref ?? "Order")
        .navigationBarTitleDisplayMode(.inline)
        .task { if !loaded { await load() } }
    }

    private func content(_ order: Order) -> some View {
        List {
            Section {
                RowLine(title: "Status", subtitle: nil, trailing: order.status.capitalized)
                RowLine(title: "Customer", subtitle: order.customer.company, trailing: order.customer.name)
                RowLine(title: "Warehouse", subtitle: nil, trailing: order.location)
                if let email = order.customerUser?.email {
                    RowLine(title: "Placed by", subtitle: nil, trailing: email)
                }
                RowLine(title: "Fulfillment", subtitle: order.deliveryAddress, trailing: order.fulfillment.capitalized)
                if let notes = order.notes, !notes.isEmpty {
                    RowLine(title: "Notes", subtitle: notes, trailing: nil)
                }
            }

            Section("Lines") {
                ForEach(order.lines) { line in
                    RowLine(
                        title: line.description,
                        subtitle: "Qty \(line.qty) @ \(AppFormat.money(line.unitPrice))",
                        trailing: AppFormat.money(line.lineTotal)
                    )
                }
                RowLine(title: "Subtotal", subtitle: nil, trailing: AppFormat.money(order.subtotal))
                RowLine(title: "Total", subtitle: nil, trailing: AppFormat.money(order.total))
            }

            if order.status == "PENDING" {
                Section {
                    PrimaryButton(title: "Confirm into Sale", loading: working) {
                        Task { await act(confirm: true) }
                    }
                    SecondaryButton(title: "Cancel order", disabled: working) {
                        Task { await act(confirm: false) }
                    }
                }
            } else if let sale = order.sale ?? order.saleId.map({ OrderSaleRef(id: $0, ref: nil) }) {
                Section {
                    NavigationLink(value: AppRoute.saleDetail(sale.id)) {
                        RowLine(title: "View Sale", subtitle: nil, trailing: sale.ref)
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
    }

    @MainActor
    private func load() async {
        do {
            order = try await OrdersAPI().get(id: id)
            errorMessage = nil
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load order."
        }
        loaded = true
    }

    @MainActor
    private func act(confirm: Bool) async {
        guard !working, order?.status == "PENDING" else { return }
        working = true
        defer { working = false }
        errorMessage = nil
        do {
            order = confirm ? try await OrdersAPI().confirm(id: id) : try await OrdersAPI().cancel(id: id)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Action failed."
        }
    }
}
