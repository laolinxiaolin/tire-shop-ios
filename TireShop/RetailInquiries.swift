import SwiftUI

struct ShopInquiry: Identifiable, Decodable {
    struct Contact: Decodable { let name, email, phone: String }
    struct Line: Decodable { let skuId: String; let sku: String?; let qty: Int }
    struct Warehouse: Decodable { let code, displayName: String; let pickup, delivery: Bool; let pickupTimeZone: String? }
    struct Converted: Decodable { let id, status: String; let ref: String? }
    struct Receipt: Decodable {
        struct Account: Decodable { let id, code, name: String }
        let ref, status: String
        let retailDepositAmount, retailDepositAppliedPaymentId: String?
        let retailDepositFundingAccount: Account?
    }
    struct Page: Decodable {
        let total, page, pageSize: Int
        let items: [ShopInquiry]
        let orderWarehouses: [Warehouse]?
    }
    struct Quote: Decodable {
        struct Failure: Decodable { let message: String }
        let total, paymentTotal, balanceAfterDeposit: Double
        let quoteVersion: String
        let canOrder: Bool
        let failures: [Failure]
    }
    let id, ref, status, fulfillment, createdAt: String
    let contact: Contact
    let lines: [Line]
    let warehouseCode, notes, postalCode, depositRequiredAmount: String?
    let deliveryAddressData: [String:String?]?
    let depositReceipt: Receipt?
    let convertedOrder: Converted?
    func orderInput(warehouse: Warehouse?, address: [String: String], pickup: Date?) -> [String: JSONValue]? {
        guard let warehouse else { return nil }
        var input: [String: JSONValue] = ["warehouseCode": .string(warehouse.code)]
        if fulfillment == "DELIVERY" {
            guard warehouse.delivery else { return nil }
            var destination = SaleDestinationAddress()
            destination.address = address["address"] ?? ""
            destination.address2 = address["address2"]
            destination.city = address["city"] ?? ""
            destination.state = address["state"] ?? ""
            destination.postalCode = address["postalCode"] ?? ""
            destination = destination.normalized
            guard destination.complete, destination.address.utf16.count <= 200,
                  (destination.address2?.utf16.count ?? 0) <= 100, destination.city.utf16.count <= 100 else { return nil }
            input["deliveryAddress"] = .object([
                "address": .string(destination.address), "address2": .string(destination.address2 ?? ""),
                "city": .string(destination.city), "state": .string(destination.state), "postalCode": .string(destination.postalCode)
            ])
        } else {
            guard warehouse.pickup else { return nil }
            if let pickup {
                guard warehouse.pickupTimeZone.flatMap(TimeZone.init(identifier:)) != nil else { return nil }
                input["pickupAt"] = .string(pickup.ISO8601Format())
            }
        }
        return input
    }

    var paid: Bool { depositReceipt?.status == "POSTED" && depositReceipt?.retailDepositAmount != nil }
    var refunded: Bool { depositReceipt?.status == "REVERSED" && depositReceipt?.retailDepositAmount != nil }
    var collectable: Bool {
        depositRequiredAmount != nil && convertedOrder == nil && status != "CLOSED" && depositReceipt?.status != "POSTED" && !refunded
    }
    var refundable: Bool {
        paid && depositReceipt?.retailDepositAppliedPaymentId == nil && convertedOrder?.status != "CONFIRMED"
    }
    func permits(_ next: String) -> Bool {
        convertedOrder == nil && next != status && !(next == "CONVERTED" && depositRequiredAmount != nil)
            && !(next == "CLOSED" && depositReceipt?.status == "POSTED")
    }
}

struct ShopContactLinks: View {
    let person: ShopInquiry.Contact

    var body: some View {
        let digits = person.phone.filter { $0.isNumber || $0 == "+" }
        Text(person.name).font(.headline)
        if !digits.isEmpty, let phone = URL(string: "tel:" + digits) {
            Link(destination: phone) { Label(person.phone, systemImage: "phone") }
        }
        if !person.email.isEmpty,
           let encoded = person.email.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "@._+-"))),
           let email = URL(string: "mailto:" + encoded) {
            Link(destination: email) { Label(person.email, systemImage: "envelope") }
        }
    }
}

private let inquiryStatuses = ["OPEN","CONTACTED","CONVERTED","CLOSED"]
extension I18nStore {
    func orderLabel(_ code: String) -> String {
        let names = ["OPEN":"待处理","CONTACTED":"已联系","CONVERTED":"已转单","CLOSED":"已关闭","DELIVERY":"配送","PICKUP":"自提",
                     "FREIGHT":"货运","CANCELLED":"已取消","PENDING":"待确认","CONFIRMED":"已确认","ACTIVE":"进行中","FULFILLED":"已完成",
                     "REVIEW":"待核对","ALL":"全部","PARTIAL":"部分交付","LEGACY_COMPLETE":"历史已完成","NEEDS_REVIEW":"待核对",
                     "HANDOFF":"交付","CORRECTION":"更正","RECONCILIATION":"核对","SHIPPED":"已发货","PROCESSING":"备货中",
                     "READY_FOR_PICKUP":"可自提","COMPLETED":"完成","EXPIRED":"已过期","PAYMENT_REQUIRED":"尚未付款","PICKUP_EXPIRED":"自提过期"]
        return shop(code.replacingOccurrences(of: "_", with: " ").capitalized, names[code] ?? code)
    }
}

extension AuthStore {
    var canOperateShopOrders: Bool { has("orders.manage") && has("sales.viewAll") }
    var canManageShopInquiries: Bool { !isLocal && canOperateShopOrders }
}

struct RetailInquiriesView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @State private var status = "OPEN"
    @State private var page = 1
    @State private var data: ShopInquiry.Page?
    @State private var error: String?
    @State private var request = UUID()
    @State private var selection: ShopInquiry?
    @State private var generation = 0

    var body: some View {
        Group {
            if auth.canManageShopInquiries {
                List {
                    Picker(i18n.shop("Status", "状态"), selection: $status) {
                        Text(i18n.orderLabel("ALL")).tag("")
                        ForEach(inquiryStatuses, id: \.self) { Text(i18n.orderLabel($0)).tag($0) }
                    }.onChange(of: status) { _, _ in page = 1 }
                    if let error { InlineErrorText(message: error) }
                    if let data {
                        ForEach(data.items) { inquiry in
                            Button { selection = inquiry } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    LabeledContent(inquiry.ref, value: i18n.orderLabel(inquiry.status)).font(.headline)
                                    Text(inquiry.contact.name)
                                    Text([i18n.orderLabel(inquiry.fulfillment), inquiry.warehouseCode, inquiry.postalCode,
                                          AppFormat.dateTime(inquiry.createdAt)].compactMap { $0 }.joined(separator: " · "))
                                        .foregroundStyle(.secondary).font(.footnote)
                                    if let deposit = inquiry.depositRequiredAmount {
                                        Label(AppFormat.money(deposit), systemImage: inquiry.paid ? "checkmark.seal" : "banknote")
                                    }
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                        if data.items.isEmpty { Text(i18n.shop("No inquiries", "暂无询价")) }
                        HStack {
                            Button(i18n.shop("Previous", "上一页")) { page -= 1 }.disabled(page <= 1)
                            Spacer()
                            Text("\(page) / \(max(1,(data.total+data.pageSize-1)/max(1,data.pageSize)))")
                            Spacer()
                            Button(i18n.shop("Next", "下一页")) { page += 1 }.disabled(page * data.pageSize >= data.total)
                        }.buttonStyle(.borderless)
                    } else if error == nil { ProgressView() }
                }
                .modifier(ShopReadTracking(section: "inquiries", ids: data?.items.map(\.id) ?? []))
                .refreshable { await load() }
                .task(id: "\(status)-\(page)-\(generation)") { await load() }
                .sheet(item: $selection) { item in
                    NavigationStack {
                        InquiryEditor(inquiry: item, warehouses: data?.orderWarehouses ?? []) {
                            selection = nil
                            generation += 1
                        }
                        .navigationDestination(for: AppRoute.self) { AppRouteDestinationView(route: $0) }
                    }
                }
            } else { Text(i18n.shop("Access denied", "无权访问")) }
        }.navigationTitle(i18n.shop("Retail inquiries", "零售询价"))
    }

    private func load() async {
        guard auth.canManageShopInquiries else { return }
        let id = UUID()
        request = id
        data = nil
        error = nil
        do {
            let filter = status.isEmpty ? "" : "&status=\(status)"
            let value: ShopInquiry.Page = try await APIClient.shared.request("/retail/inquiries?page=\(page)&pageSize=30\(filter)", cachePolicy: .reloadIgnoringLocalCacheData)
            guard request == id, !Task.isCancelled else { return }
            data = value
        } catch { if request == id && !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

private struct InquiryEditor: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss
    let inquiry: ShopInquiry
    let warehouses: [ShopInquiry.Warehouse]
    let saved: () -> Void
    struct Tender: Identifiable, Decodable { let id, name: String }
    @State private var paymentMethods: [Tender] = []
    @State private var method = ""
    @State private var reference = ""
    @State private var warehouse = ""
    @State private var address: [String:String] = [:]
    @State private var pickup = Date()
    @State private var schedule = false
    @State private var quote: ShopInquiry.Quote?
    @State private var confirmedAccount = false
    @State private var action: String?
    @State private var busy = false
    @State private var error: String?
    @State private var uncertain = false
    private var delivery: Bool { inquiry.fulfillment == "DELIVERY" }
    private var base: String { "/retail/inquiries/\(inquiry.id)" }
    private var selectedWarehouse: ShopInquiry.Warehouse? { warehouses.first { $0.code == warehouse } }
    private var pickupZone: TimeZone? { selectedWarehouse?.pickupTimeZone.flatMap(TimeZone.init(identifier:)) }
    private var input: [String: JSONValue]? {
        inquiry.orderInput(warehouse: selectedWarehouse, address: address, pickup: schedule ? pickup : nil)
    }
    private var validRef: Bool { reference.nilIfBlank != nil && reference.utf16.count <= 200 }

    var body: some View {
        Form {
            Section {
                ShopContactLinks(person: inquiry.contact)
                LabeledContent(i18n.shop("Received", "收到时间"), value: AppFormat.dateTime(inquiry.createdAt))
                Text(i18n.orderLabel(inquiry.fulfillment))
                if let notes = inquiry.notes { Text(notes) }
                Menu(i18n.orderLabel(inquiry.status)) {
                    ForEach(inquiryStatuses, id: \.self) { status in
                        Button(i18n.orderLabel(status)) { action = status }.disabled(!inquiry.permits(status))
                    }
                }.disabled(inquiry.convertedOrder != nil)
            }
            Section(i18n.shop("Products", "商品")) {
                ForEach(inquiry.lines.indices, id: \.self) { i in
                    let line = inquiry.lines[i]
                    LabeledContent(line.sku ?? line.skuId, value: "× \(line.qty)")
                }
            }
            if let amount = inquiry.depositRequiredAmount { deposit(amount) }
            if let error { InlineErrorText(message: error) }
            if uncertain { Text(i18n.shop("Refresh the inquiry to verify the result before repeating.", "请先刷新询价核对结果，再决定是否重试。")) }
        }
        .navigationTitle(inquiry.ref)
        .navigationBarTitleDisplayMode(.inline)
        .disabled(busy || uncertain || !auth.canManageShopInquiries)
        .interactiveDismissDisabled(busy || uncertain)
        .toolbar { ToolbarItem(placement: .cancellationAction) {
            Button(i18n.shop("Done", "完成")) { if uncertain { saved() } else { dismiss() } }.disabled(busy)
        }}
        .alert(i18n.shop("Confirm change", "确认更改"), isPresented: Binding(get: { action != nil }, set: { if !$0 { action = nil } }), presenting: action) { value in
            Button(i18n.shop("Confirm", "确认")) { Task { await submit(value) } }
            Button(i18n.shop("Cancel", "取消"), role: .cancel) {}
        } message: { value in
            Text(summary(value))
        }
        .task {
            guard auth.canManageShopInquiries else { return }
            warehouse = inquiry.warehouseCode ?? ""
            address = inquiry.deliveryAddressData?.compactMapValues { $0 } ?? [:]
            if address["postalCode"] == nil { address["postalCode"] = inquiry.postalCode }
            if inquiry.collectable && auth.has("payments.collect") {
                do { paymentMethods = try await APIClient.shared.request("/retail/inquiries/deposit-methods") }
                catch { self.error = error.localizedDescription }
            }
        }
    }

    private func summary(_ value: String) -> String {
        let amount = AppFormat.money(value == "refund-deposit" ? inquiry.depositReceipt?.retailDepositAmount : inquiry.depositRequiredAmount)
        if value == "collect-deposit" { return i18n.shop("Record the cleared deposit of \(amount)?", "确认已收到 \(amount) 订金？") }
        if value == "refund-deposit" { return i18n.shop("Record a cleared \(amount) refund and cancel any linked pending order?", "确认已退回 \(amount) 并取消关联的待处理订单？") }
        if value == "deposit-order" { return i18n.shop("Create the order and reserve inventory?", "建立订单并预留库存？") }
        return inquiry.ref + " → " + i18n.orderLabel(value)
    }

    @ViewBuilder private func deposit(_ amount: String) -> some View {
        Section(i18n.shop("Deposit", "订金")) {
            LabeledContent(i18n.shop("Required", "应付"), value: AppFormat.money(amount))
            if let receipt = inquiry.depositReceipt {
                LabeledContent(receipt.ref, value: AppFormat.money(receipt.retailDepositAmount ?? amount))
                if inquiry.refunded { Text(i18n.shop("Refunded", "已退回")) }
                else if inquiry.paid { Text(i18n.shop("Received", "已收款")) }
                else { Text(i18n.shop("Accounting review required", "需要财务核对")) }
                if receipt.retailDepositAppliedPaymentId != nil { Text(i18n.shop("Applied to invoice", "已冲抵发票")) }
            }
            if let order = inquiry.convertedOrder {
                NavigationLink(order.ref ?? i18n.shop("Open order", "查看订单")) { OrderDetailNativeView(id: order.id) }
            }
            if inquiry.collectable && auth.has("payments.collect") {
                Text(i18n.shop("Record only funds that have cleared. This does not charge the customer.", "仅登记已到账的款项，此操作不会向客户扣款。"))
                    .font(.footnote).foregroundStyle(.secondary)
                Picker(i18n.shop("Cleared tender", "已到账付款方式"), selection: $method) {
                    Text(i18n.shop("Choose", "选择")).tag("")
                    ForEach(paymentMethods) { Text($0.name).tag($0.id) }
                }
                TextField(i18n.shop("Payment evidence reference", "付款凭证编号"), text: $reference)
                Button(i18n.shop("Record received deposit", "登记已到账订金")) { action = "collect-deposit" }
                    .disabled(method.isEmpty || !validRef)
            }
        }
        if inquiry.paid && inquiry.convertedOrder == nil && inquiry.status != "CLOSED" { conversion }
        if inquiry.refundable && auth.has("payments.reverse"), let account = inquiry.depositReceipt?.retailDepositFundingAccount {
            Section(i18n.shop("Refund", "退款")) {
                Text(i18n.shop("Confirm the refund has cleared from the original account.", "确认已从原收款账户退回款项。"))
                    .font(.footnote).foregroundStyle(.secondary)
                Toggle("\(account.code) · \(account.name)", isOn: $confirmedAccount)
                TextField(i18n.shop("Cleared refund reference", "已到账退款凭证编号"), text: $reference)
                Button(inquiry.convertedOrder?.status == "PENDING"
                       ? i18n.shop("Record refund and cancel order", "登记退款并取消订单")
                       : i18n.shop("Record refund", "登记退款"), role: .destructive) { action = "refund-deposit" }
                    .disabled(!confirmedAccount || !validRef)
            }
        }
    }

    private var conversion: some View {
        Section(i18n.shop("Deposit order", "订金转订单")) {
            Picker(i18n.shop("Warehouse", "仓库"), selection: $warehouse) {
                Text(i18n.shop("Choose", "选择")).tag("")
                ForEach(warehouses.filter { delivery ? $0.delivery : $0.pickup }, id: \.code) { Text($0.displayName).tag($0.code) }
            }
            if delivery {
                ForEach(["address","address2","city","state","postalCode"], id: \.self) { field in
                    let labels = ["address":"街道地址","address2":"房间号（选填）","city":"城市","state":"州","postalCode":"邮编"]
                    let titles = ["address":"Street address","address2":"Suite or unit (optional)","city":"City","state":"State","postalCode":"ZIP code"]
                    TextField(i18n.shop(titles[field] ?? field, labels[field] ?? field),
                              text: Binding(get: { address[field] ?? "" }, set: { address[field] = field == "state" ? $0.uppercased() : $0 }))
                }
                if input == nil, selectedWarehouse != nil {
                    Text(i18n.shop("Enter a street, city, two-letter state and valid ZIP code.", "请输入街道、城市、两位州代码及有效邮编。"))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else if let pickupZone {
                Toggle(i18n.shop("Schedule pickup", "预约自提"), isOn: $schedule)
                if schedule {
                    AdaptiveDatePicker(i18n.shop("Your local time", "您的当地时间"), selection: $pickup, displayedComponents: [.date, .hourAndMinute])
                        .environment(\.timeZone, TimeZone.current)
                    LabeledContent(pickupZone.identifier, value: AppFormat.dateTime(pickup, locale: .current, timeZone: pickupZone))
                        .font(.footnote)
                }
            }
            Button(i18n.shop("Review price and stock", "核对价格和库存")) { Task { await submit("deposit-order-quote") } }.disabled(input == nil)
            if let quote {
                LabeledContent(i18n.shop("Order total", "订单总额"), value: AppFormat.money(quote.total))
                LabeledContent(i18n.shop("After deposit", "扣除订金后余额"), value: AppFormat.money(quote.balanceAfterDeposit))
                if delivery { LabeledContent(i18n.shop("Including card fee", "含手续费"), value: AppFormat.money(quote.paymentTotal)) }
                ForEach(quote.failures.indices, id: \.self) { i in Text(quote.failures[i].message).foregroundStyle(.red) }
                Button(i18n.shop("Create order and reserve stock", "建立订单并预留库存")) { action = "deposit-order" }.disabled(input == nil || !quote.canOrder)
            }
        }
        .onChange(of: warehouse) { _, _ in schedule = false; quote = nil }
        .onChange(of: input) { _, _ in quote = nil }
    }

    private func submit(_ operation: String) async {
        guard auth.canManageShopInquiries, !busy, !uncertain else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            var body: [String: JSONValue]
            switch operation {
            case "deposit-order-quote":
                guard let input else { return }
                quote = nil
                quote = try await APIClient.shared.request(base + "/" + operation, method: "POST", body: input)
                return
            case "deposit-order":
                guard let input, let quote, quote.canOrder else { return }
                body = input
                body["quoteVersion"] = .string(quote.quoteVersion)
                body["expectedTotal"] = .number(quote.paymentTotal)
            case "collect-deposit":
                guard inquiry.collectable, auth.has("payments.collect"), validRef, !method.isEmpty else { return }
                body = ["paymentMethodId": .string(method)]
            case "refund-deposit":
                guard inquiry.refundable, auth.has("payments.reverse"), validRef, confirmedAccount,
                      let account = inquiry.depositReceipt?.retailDepositFundingAccount else { return }
                body = ["fundingAccountId": .string(account.id)]
            default:
                guard inquiryStatuses.contains(operation), inquiry.permits(operation) else { return }
                let _: EmptyResponse = try await APIClient.shared.request(base, method: "PATCH", body: ["status":operation])
                saved()
                return
            }
            if operation != "deposit-order" { body["tenderReference"] = .string(reference.trimmingCharacters(in: .whitespacesAndNewlines)) }
            let _: EmptyResponse = try await APIClient.shared.request(base + "/" + operation, method: "POST", body: body)
            saved()
        } catch {
            self.error = error.localizedDescription
            let code = (error as? APIError)?.status ?? 0
            uncertain = operation != "deposit-order-quote" && (code < 400 || code == 408 || code >= 500)
        }
    }
}
