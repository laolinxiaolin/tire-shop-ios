import SwiftUI

struct ShopRetailOptions: Decodable {
    struct SKU: Decodable, Identifiable {
        let id, sku, brand, model, size, priceRetail: String
        let active, storefrontVisible: Bool
        var buyable: Bool { active && storefrontVisible && (Double(priceRetail) ?? 0) > 0 }
    }
    struct Warehouse: Decodable { let code, name: String }
    struct Customer: Decodable, Identifiable { let id, name: String; let company, priceLevel: String? }
    let skus: [SKU]
    let warehouses: [Warehouse]
    let customers: [Customer]
    let onlinePaymentReady: Bool
}

struct ShopRetailConfig: Codable, Equatable {
    struct Calendar: Codable, Equatable {
        var timeZone = "America/New_York"
        var weeklyOpening: [String:String]?
        var weeklyClosing = ["1":"17:00","2":"17:00","3":"17:00","4":"17:00","5":"17:00"]
        var dateOpeningOverrides: [String:String]?
        var dateOverrides: [String:String?]?
        var requiresConfirmation: Bool?
    }
    struct Location: Codable, Equatable {
        let code: String
        var displayName: String
        var pickup = true
        var pickupCalendar: Calendar?
        var delivery = false
        var deliveryZipCodes: [String] = []
        // The API distinguishes a missing key from an explicit null fee.
        var deliveryFee: JSONValue = .null
    }
    struct Product: Codable, Equatable { let skuId: String; var salesStatus: String }
    struct Deposit: Codable, Equatable { var skuId: String?; var minQty = 1; var amount: Double = 0 }
    struct Tier: Codable, Equatable { var minQty = 1; var unitPrice: Double = 0 }
    struct Rule: Codable, Identifiable, Equatable {
        var id = UUID().uuidString
        var skuId = ""
        var customerType = "RETAIL"
        var customerId: String?
        var agreementPrice: Double?
        var minQty = 1
        var quantityPrices: [Tier] = []
    }
    struct Promo: Codable, Identifiable, Equatable {
        var id = UUID().uuidString
        var title = ""
        var skuId = ""
        var unitPrice: Double = 0
        var startsAt = Date().ISO8601Format()
        var endsAt = Date().addingTimeInterval(7 * 86400).ISO8601Format()
        var customerTypes = ["RETAIL"]
        var minQty = 1
        var warehouseCodes: [String] = []
        var fulfillmentMethods = ["PICKUP"]
        var homepage = false
    }
    struct Ad: Codable, Identifiable, Equatable {
        var id = UUID().uuidString
        var title = ""
        var href = "/shop"
        var imageUrl: String?
    }
    var version = 0
    var enabled = false
    var reservationMinutes = 60
    var paymentMethods = ["PAY_ON_FULFILLMENT"]
    var warehouses: [Location] = []
    var products: [Product] = []
    var depositRules: [Deposit]?
    var priceRules: [Rule] = []
    var promotions: [Promo] = []
    var ads: [Ad] = []

    mutating func setStatus(_ status: String, for ids: Set<String>) {
        products.removeAll { ids.contains($0.skuId) }
        products += ids.sorted().map { Product(skuId: $0, salesStatus: status) }
    }

    func blockedProducts(in options: ShopRetailOptions) -> Set<String> {
        guard enabled else { return [] }
        let eligible = Set(options.skus.filter(\.buyable).map(\.id))
        return Set(products.filter { $0.salesStatus == "BUY" && !eligible.contains($0.skuId) }.map(\.skuId))
    }
}

private func selected(_ key: String, in values: Binding<[String]>) -> Binding<Bool> {
    Binding(get: { values.wrappedValue.contains(key) }, set: { on in
        values.wrappedValue.removeAll { $0 == key }
        if on { values.wrappedValue.append(key) }
    })
}

private func optionalText(_ value: Binding<String?>) -> Binding<String> {
    Binding(get: { value.wrappedValue ?? "" }, set: { value.wrappedValue = $0.nilIfBlank })
}

private func priceInput(_ title: String, _ price: Binding<Double?>) -> some View {
    LabeledContent(title) {
        TextField("0.00", value: price, format: .number.precision(.fractionLength(0...2)))
            .multilineTextAlignment(.trailing).keyboardType(.decimalPad)
    }
}

private func minInput(_ title: String, _ qty: Binding<Int>) -> some View {
    LabeledContent(title) {
        TextField("1", value: qty, format: .number.grouping(.never))
            .multilineTextAlignment(.trailing).keyboardType(.numberPad)
    }
}

private func price(_ amount: Binding<Double>) -> Binding<Double?> {
    Binding(get: { amount.wrappedValue }, set: { amount.wrappedValue = $0 ?? 0 })
}

struct StorefrontSettingsView: View {
    @EnvironmentObject private var i18n: I18nStore
    @EnvironmentObject private var auth: AuthStore
    @State private var config = ShopRetailConfig()
    @State private var original: ShopRetailConfig?
    @State private var options: ShopRetailOptions?
    @State private var error: String?
    @State private var saved = false
    @State private var busy = false
    @State private var confirm = false
    @State private var reset = false
    private var allowed: Bool { auth.has("storefront.manage") && auth.has("pricing.manage") }

    var body: some View {
        Group {
            if !allowed { Text(i18n.shop("Access denied", "无权访问")) }
            else if let options {
                Form {
                    if let error { InlineErrorText(message: error) }
                    if saved && original == config { Label(i18n.shop("Settings saved", "设置已保存"), systemImage: "checkmark.circle") }
                    Section(i18n.shop("Public storefront", "公开商城")) {
                        Toggle(i18n.shop("Enable retail orders", "开放零售下单"), isOn: $config.enabled)
                        minInput(i18n.shop("Reservation minutes", "库存预留分钟数"), $config.reservationMinutes)
                        if !(5...10080).contains(config.reservationMinutes) { Text("5 – 10080").foregroundStyle(.red) }
                    }
                    Section(i18n.shop("Payment methods", "支付方式")) {
                        Toggle(i18n.shop("Pay on fulfillment", "交货付款"), isOn: selected("PAY_ON_FULFILLMENT", in: $config.paymentMethods))
                        Toggle(i18n.shop("Account", "账期"), isOn: selected("ACCOUNT", in: $config.paymentMethods))
                        Toggle(i18n.shop("Online", "在线支付"), isOn: selected("ONLINE", in: $config.paymentMethods))
                        if !options.onlinePaymentReady {
                            Text(i18n.shop("Online payments are not configured.", "在线支付尚未配置。")).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    Section {
                        NavigationLink { ShopLocations(locations: $config.warehouses, options: options) } label: {
                            LabeledContent(i18n.shop("Fulfillment", "履约仓库"), value: config.warehouses.count.formatted())
                        }
                        NavigationLink { ShopProductPolicies(config: $config, options: options) } label: {
                            LabeledContent(i18n.shop("Products", "商品"), value: options.skus.count.formatted())
                        }
                        let blocked = config.blockedProducts(in: options)
                        if !blocked.isEmpty {
                            Text(i18n.shop("\(blocked.count) products cannot be bought online. Review Products before saving.",
                                           "\(blocked.count) 件商品不符合购买条件，请先检查商品。")).foregroundStyle(.red)
                        }
                        NavigationLink(i18n.shop("Pricing and deposits", "定价与订金")) {
                            ShopOffers(config: $config, options: options, promotions: false)
                        }
                        NavigationLink(i18n.shop("Promotions and ads", "促销与广告")) {
                            ShopOffers(config: $config, options: options, promotions: true)
                        }
                    }
                    Button(i18n.shop("Reload from server", "从服务器重新加载")) { reset = true }
                }
                .disabled(busy)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(i18n.shop("Save", "保存")) { confirm = true }
                            .disabled(busy || original == config || !config.blockedProducts(in: options).isEmpty ||
                                      config.paymentMethods.isEmpty || !(5...10080).contains(config.reservationMinutes))
                    }
                }
                .alert(i18n.shop("Publish these storefront changes?", "发布商城设置更改？"), isPresented: $confirm) {
                    Button(i18n.shop("Publish", "发布")) { Task { await save() } }
                    Button(i18n.shop("Cancel", "取消"), role: .cancel) {}
                }
                .alert(i18n.shop("Discard unsaved changes?", "放弃未保存的更改？"), isPresented: $reset) {
                    Button(i18n.shop("Reload", "重新加载"), role: .destructive) { Task { await load() } }
                    Button(i18n.shop("Cancel", "取消"), role: .cancel) {}
                }
            } else if let error { RetryView(message: error) { Task { await load() } } }
            else { ProgressView() }
        }
        .navigationTitle(i18n.shop("Storefront settings", "商城设置"))
        .task { if options == nil { await load() } }
    }

    private func load() async {
        guard allowed, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            async let data: ShopRetailConfig = APIClient.shared.request("/retail/configuration", cachePolicy: .reloadIgnoringLocalCacheData)
            async let choices: ShopRetailOptions = APIClient.shared.request("/retail/options", cachePolicy: .reloadIgnoringLocalCacheData)
            let (current, available) = try await (data, choices)
            guard !Task.isCancelled else { return }
            config = current
            original = current
            options = available
            error = nil
            saved = false
        } catch { self.error = error.localizedDescription }
    }

    private func save() async {
        guard allowed, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            var draft = config
            for index in draft.warehouses.indices {
                let location = draft.warehouses[index]
                draft.warehouses[index].deliveryZipCodes = location.deliveryZipCodes.compactMap(\.nilIfBlank)
                if let zone = location.pickupCalendar?.timeZone.nilIfBlank {
                    draft.warehouses[index].pickupCalendar?.timeZone = zone
                }
            }
            let updated: ShopRetailConfig = try await APIClient.shared.request("/retail/configuration", method: "PUT", body: ["configuration": draft])
            original = updated
            config = updated
            saved = true
            error = nil
        } catch {
            self.error = error.localizedDescription
            if let fresh: ShopRetailOptions = try? await APIClient.shared.request("/retail/options", cachePolicy: .reloadIgnoringLocalCacheData) {
                options = fresh
            }
        }
    }
}

private struct ShopProductPolicies: View {
    @EnvironmentObject private var i18n: I18nStore
    @Binding var config: ShopRetailConfig
    let options: ShopRetailOptions
    @State private var search = ""
    @State private var selectedIDs: Set<String> = []
    @State private var blockedOnly = false

    var body: some View {
        let states = Dictionary(uniqueKeysWithValues: config.products.map { ($0.skuId, $0.salesStatus) })
        let blocked = config.blockedProducts(in: options)
        let matches = options.skus.filter {
            (!blockedOnly || blocked.contains($0.id)) &&
                (search.isEmpty || [$0.sku, $0.size, $0.brand, $0.model].joined(separator: " ").localizedCaseInsensitiveContains(search))
        }
        List {
            Toggle(i18n.shop("Blocked only", "仅显示不可购买商品"), isOn: $blockedOnly)
            Button(i18n.shop("Select filtered products", "全选筛选结果")) { selectedIDs = Set(matches.map(\.id)) }
            if !selectedIDs.isEmpty {
                Menu(i18n.shop("Change \(selectedIDs.count) selected", "修改选中 \(selectedIDs.count) 件")) {
                    choices { config.setStatus($0, for: selectedIDs); selectedIDs.removeAll() }
                }
                Button(i18n.shop("Clear selection", "清空选择")) { selectedIDs.removeAll() }
            }
            ForEach(matches) { sku in
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        if !selectedIDs.insert(sku.id).inserted { selectedIDs.remove(sku.id) }
                    } label: {
                        Label(sku.sku, systemImage: selectedIDs.contains(sku.id) ? "checkmark.circle.fill" : "circle")
                    }.buttonStyle(.borderless)
                    Text("\(sku.brand) \(sku.model) · \(sku.size) · \(AppFormat.money(sku.priceRetail))").font(.footnote)
                    if !sku.buyable {
                        Text(!sku.active ? i18n.shop("Inactive", "已停用") :
                             !sku.storefrontVisible ? i18n.shop("Hidden in inventory", "已在库存隐藏") :
                             i18n.shop("Retail price required", "需要零售价")).foregroundStyle(.red).font(.caption)
                    }
                    Menu(status(states[sku.id] ?? "INQUIRY")) { choices { config.setStatus($0, for: [sku.id]) } }
                }
            }
        }
        .searchable(text: $search)
        .navigationTitle(i18n.shop("Products", "商品"))
    }

    private func status(_ value: String) -> String {
        switch value {
        case "BUY": return i18n.shop("Buy online", "可在线购买")
        case "HIDDEN": return i18n.shop("Hidden", "隐藏")
        default: return i18n.shop("Inquiry only", "仅询价")
        }
    }
    private func choices(_ action: @escaping (String) -> Void) -> some View {
        ForEach(["BUY","INQUIRY","HIDDEN"], id: \.self) { value in Button(status(value)) { action(value) } }
    }
}

private struct ShopLocations: View {
    @EnvironmentObject private var i18n: I18nStore
    @Binding var locations: [ShopRetailConfig.Location]
    let options: ShopRetailOptions
    var body: some View {
        Form {
            ForEach($locations, id: \.code) { $location in
                DisclosureGroup(location.displayName) {
                    Text(location.code).font(.caption)
                    TextField(i18n.shop("Public name", "公开名称"), text: $location.displayName)
                    Toggle(i18n.shop("Pickup", "自提"), isOn: $location.pickup)
                    if location.pickup { ShopPickupHours(calendar: $location.pickupCalendar) }
                    Toggle(i18n.shop("Delivery", "配送"), isOn: $location.delivery)
                    if location.delivery {
                        Text(i18n.shop("Delivery ZIP codes, separated by commas", "配送邮编，用逗号分隔")).font(.caption)
                        TextField("30354, 30337", text: Binding(get: { location.deliveryZipCodes.joined(separator: ",") },
                            set: { location.deliveryZipCodes = $0.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) } }), axis: .vertical)
                        priceInput(i18n.shop("Delivery fee", "配送费"), Binding(get: {
                            if case .number(let value) = location.deliveryFee { return value }
                            return nil
                        }, set: { location.deliveryFee = $0.map(JSONValue.number) ?? .null }))
                    }
                }
            }.onDelete { locations.remove(atOffsets: $0) }
            Menu(i18n.shop("Add warehouse", "添加仓库")) {
                ForEach(options.warehouses.filter { option in !locations.contains { $0.code == option.code } }, id: \.code) { warehouse in
                    Button(warehouse.name) { locations.append(.init(code: warehouse.code, displayName: warehouse.name)) }
                }
            }
        }.navigationTitle(i18n.shop("Fulfillment", "履约仓库"))
    }
}

private struct ShopPickupHours: View {
    @EnvironmentObject private var i18n: I18nStore
    @Binding var calendar: ShopRetailConfig.Calendar?
    @State private var date = Date()
    @State private var paused: ShopRetailConfig.Calendar?

    var body: some View {
        Toggle(i18n.shop("Use pickup calendar", "启用自提日历"), isOn: Binding(get: { calendar != nil }, set: { on in
            if on { calendar = paused ?? .init() } else { paused = calendar; calendar = nil }
        }))
        if let active = Binding($calendar) {
            TextField(i18n.shop("Time zone", "时区"), text: active.timeZone)
            Toggle(i18n.shop("Confirm appointments", "需要确认预约"), isOn: Binding(
                get: { active.wrappedValue.requiresConfirmation ?? false },
                set: { active.wrappedValue.requiresConfirmation = $0 }))
            Text(i18n.shop("Local hours in 24-hour time", "当地营业时间（24 小时制）")).font(.footnote)
            ForEach(1...7, id: \.self) { day in
                let key = String(day)
                let names = i18n.language == .zh ? ["周一","周二","周三","周四","周五","周六","周日"] : ["Mon","Tue","Wed","Thu","Fri","Sat","Sun"]
                Toggle(names[day-1], isOn: Binding(get: { calendar?.weeklyClosing[key] != nil }, set: { on in
                    calendar?.weeklyClosing[key] = on ? "17:00" : nil
                    if !on { calendar?.weeklyOpening?[key] = nil }
                }))
                if calendar?.weeklyClosing[key] != nil {
                    hours(key, weekly: true)
                }
            }
            DatePicker(i18n.shop("Exception", "特殊日期"), selection: $date, displayedComponents: .date)
            Button(i18n.shop("Add date override", "添加特殊日期")) {
                let parts = Calendar(identifier: .gregorian).dateComponents([.year,.month,.day], from: date)
                let key = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
                if calendar?.dateOverrides == nil { calendar?.dateOverrides = [:] }
                if calendar?.dateOverrides?[key] == nil { calendar?.dateOverrides?.updateValue(nil, forKey: key) }
            }
            ForEach((calendar?.dateOverrides ?? [:]).keys.sorted(), id: \.self) { key in
                Toggle(key, isOn: Binding(get: { (calendar?.dateOverrides?[key] ?? nil) != nil }, set: { on in
                    calendar?.dateOverrides?.updateValue(on ? "17:00" : nil, forKey: key)
                    if !on { calendar?.dateOpeningOverrides?[key] = nil }
                }))
                if (calendar?.dateOverrides?[key] ?? nil) != nil { hours(key, weekly: false) }
                Button(i18n.shop("Remove exception", "删除特殊日期"), role: .destructive) {
                    calendar?.dateOverrides?.removeValue(forKey: key)
                    calendar?.dateOpeningOverrides?[key] = nil
                }
            }
        }
    }

    private func hours(_ key: String, weekly: Bool) -> some View {
        HStack {
            TextField(i18n.shop("Opening", "开门时间"), text: Binding(get: {
                (weekly ? calendar?.weeklyOpening?[key] : calendar?.dateOpeningOverrides?[key]) ?? ""
            }, set: { text in
                if weekly {
                    if calendar?.weeklyOpening == nil { calendar?.weeklyOpening = [:] }
                    calendar?.weeklyOpening?[key] = text.nilIfBlank
                } else {
                    if calendar?.dateOpeningOverrides == nil { calendar?.dateOpeningOverrides = [:] }
                    calendar?.dateOpeningOverrides?[key] = text.nilIfBlank
                }
            }))
            Text("–")
            TextField(i18n.shop("Closing", "关门时间"), text: Binding(get: {
                (weekly ? calendar?.weeklyClosing[key] : calendar?.dateOverrides?[key] ?? nil) ?? ""
            }, set: { text in
                if weekly { calendar?.weeklyClosing[key] = text }
                else { calendar?.dateOverrides?.updateValue(text, forKey: key) }
            }))
        }.textFieldStyle(.roundedBorder)
    }
}

private struct ShopOffers: View {
    @EnvironmentObject private var i18n: I18nStore
    @Binding var config: ShopRetailConfig
    let options: ShopRetailOptions
    let promotions: Bool
    private let types = ["RETAIL", "FLEET", "WHOLESALE"]
    private var minimum: String { i18n.shop("Minimum quantity", "最低数量") }
    private var deposits: Binding<[ShopRetailConfig.Deposit]> {
        Binding(get: { config.depositRules ?? [] }, set: { config.depositRules = $0 })
    }
    private func sku(_ id: Binding<String>, optional: Bool = false) -> some View {
        Picker("SKU", selection: id) {
            Text(optional ? i18n.shop("Whole order", "整单") : i18n.shop("Choose", "选择")).tag("")
            ForEach(options.skus) { s in Text(s.sku).tag(s.id) }
        }.pickerStyle(.navigationLink)
    }
    private func skuName(_ id: String?) -> String {
        options.skus.first { $0.id == id }?.sku ?? i18n.shop("Choose SKU", "选择 SKU")
    }
    private func typeLabel(_ type: String) -> String {
        i18n.shop(type.capitalized, ["RETAIL":"零售","FLEET":"车队","WHOLESALE":"批发"][type] ?? type)
    }
    var body: some View {
        Form {
            if promotions {
                promos
                ads
            } else {
                Section(i18n.shop("Deposit rules", "订金规则")) {
                    ForEach(deposits.indices, id: \.self) { index in
                        let item = deposits[index]
                        DisclosureGroup(item.skuId.wrappedValue == nil ? i18n.shop("Whole order", "整单") : skuName(item.skuId.wrappedValue)) {
                            sku(optionalText(item.skuId), optional: true)
                            minInput(minimum, item.minQty)
                            priceInput(i18n.shop("Deposit", "订金"), price(item.amount))
                        }
                    }.onDelete { deposits.wrappedValue.remove(atOffsets: $0) }
                    Button(i18n.shop("Add deposit rule", "添加订金规则")) { deposits.wrappedValue.append(.init()) }
                }
                rules
            }
        }
        .navigationTitle(promotions ? i18n.shop("Promotions and ads", "促销与广告") : i18n.shop("Pricing and deposits", "定价与订金"))
    }

    private var rules: some View {
        Section(i18n.shop("Price rules", "定价规则")) {
            ForEach($config.priceRules) { $rule in
                DisclosureGroup(skuName(rule.skuId)) {
                    sku($rule.skuId)
                    Picker(i18n.shop("Customer type", "客户类型"), selection: $rule.customerType) {
                        ForEach(types, id: \.self) { Text(typeLabel($0)).tag($0) }
                    }.onChange(of: rule.customerType) { _, _ in rule.customerId = nil }
                    if rule.customerType != "RETAIL" {
                        Picker(i18n.shop("Customer", "客户"), selection: optionalText($rule.customerId)) {
                            Text(i18n.shop("All", "全部")).tag("")
                            ForEach(options.customers.filter { $0.priceLevel == rule.customerType }) { client in
                                Text(client.company ?? client.name).tag(client.id)
                            }
                        }.pickerStyle(.navigationLink)
                    }
                    minInput(minimum, $rule.minQty)
                    priceInput(i18n.shop("Agreement price", "协议价"), $rule.agreementPrice)
                    ForEach(rule.quantityPrices.indices, id: \.self) { i in
                        VStack {
                            minInput(minimum, $rule.quantityPrices[i].minQty)
                            priceInput(i18n.shop("Unit price", "单价"), price($rule.quantityPrices[i].unitPrice))
                            Button(i18n.shop("Remove tier", "删除阶梯价"), role: .destructive) {
                                rule.quantityPrices.remove(at: i)
                            }.buttonStyle(.borderless)
                        }
                    }
                    Button(i18n.shop("Add quantity tier", "添加阶梯价")) { rule.quantityPrices.append(.init()) }.buttonStyle(.borderless)
                }
            }.onDelete { config.priceRules.remove(atOffsets: $0) }
            Button(i18n.shop("Add price rule", "添加定价规则")) { config.priceRules.append(.init()) }
        }
    }

    private func moment(_ value: Binding<String>) -> Binding<Date> {
        Binding(get: { AppFormat.date(value.wrappedValue) ?? Date() }, set: { value.wrappedValue = $0.ISO8601Format() })
    }

    private var promos: some View {
        Section(i18n.shop("Promotions", "促销")) {
            ForEach($config.promotions) { $promo in
                DisclosureGroup(promo.title.nilIfBlank ?? i18n.shop("New promotion", "新促销")) {
                    TextField(i18n.shop("Title", "标题"), text: $promo.title)
                    sku($promo.skuId)
                    priceInput(i18n.shop("Unit price", "单价"), price($promo.unitPrice))
                    minInput(minimum, $promo.minQty)
                    DatePicker(i18n.shop("Starts", "开始"), selection: moment($promo.startsAt))
                    DatePicker(i18n.shop("Ends", "结束"), selection: moment($promo.endsAt))
                    ForEach(types, id: \.self) { type in
                        Toggle(typeLabel(type), isOn: selected(type, in: $promo.customerTypes))
                    }
                    ForEach(config.warehouses, id: \.code) { warehouse in
                        Toggle(warehouse.displayName, isOn: selected(warehouse.code, in: $promo.warehouseCodes))
                    }
                    Toggle(i18n.shop("Pickup", "自提"), isOn: selected("PICKUP", in: $promo.fulfillmentMethods))
                    Toggle(i18n.shop("Delivery", "配送"), isOn: selected("DELIVERY", in: $promo.fulfillmentMethods))
                    Toggle(i18n.shop("Show on homepage", "在首页显示"), isOn: $promo.homepage)
                }
            }.onDelete { config.promotions.remove(atOffsets: $0) }
            Button(i18n.shop("Add promotion", "添加促销")) { config.promotions.append(.init()) }
        }
    }

    private var ads: some View {
        Section(i18n.shop("Ads", "广告")) {
            ForEach($config.ads) { $ad in
                DisclosureGroup(ad.title.nilIfBlank ?? i18n.shop("New ad", "新广告")) {
                    TextField(i18n.shop("Title", "标题"), text: $ad.title)
                    TextField("/shop", text: $ad.href).textInputAutocapitalization(.never)
                    TextField(i18n.shop("Image URL (HTTPS)", "图片链接 (HTTPS)"), text: optionalText($ad.imageUrl))
                        .keyboardType(.URL).textInputAutocapitalization(.never)
                }
            }.onDelete { config.ads.remove(atOffsets: $0) }
            Button(i18n.shop("Add ad", "添加广告")) { config.ads.append(.init()) }
        }
    }
}
