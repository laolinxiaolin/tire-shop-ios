import SwiftUI

struct ReturnOptions {
    struct Replacement: Identifiable {
        let id: String
        let title: String
        var qty = 1
        var price: String
        var canEdit: Bool
        var retail: String?
        var quoted: String?
    }

    var type = "RETURN"
    var warrantyReplace = false
    var disposition = "WRITE_OFF"
    var supplier = ""
    var fees = "0"
    var delivery = "0"
    var replacements = [Replacement]()
    var scrap = Set<String>()

    var freeReplacement: Bool { type == "WARRANTY" && warrantyReplace }
    var replacing: Bool { type == "EXCHANGE" || freeReplacement }
    var claim: Bool { type == "WARRANTY" && disposition == "SUPPLIER_CLAIM" }
    var fee: Double? { type == "WARRANTY" ? 0 : Self.amount(fees) }
    var deliveryRefund: Double? { freeReplacement ? 0 : Self.amount(delivery) }

    static func amount(_ text: String) -> Double? {
        let normalized = text.replacingOccurrences(of: ",", with: ".")
        guard normalized.range(of: #"^[0-9]{1,10}(\.[0-9]{0,2})?$"#, options: .regularExpression) != nil else { return nil }
        return Double(normalized)
    }

    struct Estimate {
        let subtotal, tax, fee, replacement: Decimal
        var refund: Decimal { subtotal + tax - fee }
        var net: Decimal { replacement - refund }
    }

    /// Allocate refund tax against earlier returns. The saved draft confirms replacement rates.
    func estimate(for sale: Returnable, quantities: [String: Int]) -> Estimate? {
        func cents(_ amount: Decimal) -> Decimal {
            var value = amount
            var result = Decimal()
            NSDecimalRound(&result, &value, 2, .plain)
            return result
        }
        func number(_ value: Double) -> Decimal? {
            Decimal(string: String(value), locale: Locale(identifier: "en_US_POSIX"))
        }
        guard let fee, let cost = number(fee), let deliveryRefund, deliveryRefund <= (sale.remainingDeliveryFee ?? 0),
              var subtotal = number(deliveryRefund), let rate = number(sale.taxRate) else { return nil }
        for line in sale.lines {
            let qty = quantities[line.saleLineId] ?? 0
            guard qty >= 0, qty <= line.qtyRemaining, let price = number(line.unitPrice) else { return nil }
            subtotal += Decimal(qty) * price
        }
        subtotal = freeReplacement ? 0 : cents(subtotal)
        var outgoing: Decimal = 0
        if type == "EXCHANGE" {
            for item in replacements {
                guard let amount = Self.amount(item.price), let price = number(amount), item.qty > 0 else { return nil }
                outgoing += Decimal(item.qty) * price
            }
            outgoing = cents(outgoing)
        }
        let refundTax = SaleTaxMath.refund(subtotal: subtotal, rate: rate, basis: sale.taxBasis)
        let replacementTax = SaleTaxMath.amount(subtotal: outgoing, rate: rate)
        return Estimate(subtotal: subtotal, tax: refundTax, fee: cost, replacement: outgoing + replacementTax)
    }

    func input(for sale: Returnable, quantities: [String: Int], refund: String, tender: String?,
               reason: String?, notes: String?) -> CreateReturnInput? {
        guard let fee, let deliveryRefund, let estimate = estimate(for: sale, quantities: quantities), estimate.refund >= 0,
              !claim || supplier.nilIfBlank != nil else { return nil }
        var items = [ReturnLineInput]()
        for line in sale.lines {
            let qty = quantities[line.saleLineId] ?? 0
            if qty == 0 { continue }
            items.append(ReturnLineInput(saleLineId: line.saleLineId, qty: qty,
                inventoryDisposition: type == "WARRANTY" || scrap.contains(line.saleLineId) ? "SCRAP" : "RESTOCK"))
        }
        guard !items.isEmpty || (type == "RETURN" && deliveryRefund > 0) else { return nil }
        var outgoing = [ReplacementLineInput]()
        if replacing {
            guard !replacements.isEmpty else { return nil }
            for item in replacements {
                guard let amount = Self.amount(item.price) ?? (freeReplacement ? 0 : nil), item.qty > 0 else { return nil }
                // Supplying an automatic price as an override changes its authorization and audit trail.
                let edited = item.canEdit && item.quoted.flatMap(Self.amount) != amount
                guard freeReplacement || item.retail == nil || item.quoted != nil else { return nil }
                outgoing.append(ReplacementLineInput(skuId: item.id, qty: item.qty,
                                                     unitPrice: !freeReplacement && edited ? amount : nil))
            }
        }
        return CreateReturnInput(type: type, reason: reason?.nilIfBlank, restockingFee: fee,
            refundMethod: replacing ? "STORE_CREDIT" : refund, paymentMethodId: replacing ? nil : (refund == "ORIGINAL" ? sale.originalPaymentMethodId : tender),
            notes: notes?.nilIfBlank, lines: items, replacementLines: replacing ? outgoing : nil,
            warrantyDisposition: type == "WARRANTY" ? disposition : nil, supplierId: claim ? supplier : nil,
            deliveryFeeRefund: deliveryRefund)
    }
}

struct ReturnEstimateSection: View {
    @EnvironmentObject private var i18n: I18nStore
    let sale: Returnable
    let options: ReturnOptions
    let quantities: [String: Int]

    private func money(_ amount: Decimal) -> String {
        AppFormat.money(NSDecimalNumber(decimal: amount).stringValue)
    }

    var body: some View {
        Section(i18n.plan("Estimated totals", "预计金额")) {
            if let estimate = options.estimate(for: sale, quantities: quantities) {
                if options.freeReplacement {
                    Label(i18n.plan("Free warranty replacement", "质保免费换货"), systemImage: "checkmark.seal")
                } else {
                    LabeledContent(i18n.plan("Refund subtotal", "退款小计"), value: money(estimate.subtotal))
                    LabeledContent(i18n.plan("Tax", "税额"), value: money(estimate.tax))
                    if estimate.fee > 0 {
                        LabeledContent(i18n.plan("Restocking fee", "重新入库费"), value: money(-estimate.fee))
                    }
                }
                if estimate.refund < 0 {
                    InlineErrorText(message: i18n.plan("The restocking fee exceeds the refund.", "重新入库费超过可退款金额。"))
                } else {
                    LabeledContent(options.type == "EXCHANGE" ? i18n.plan("Store credit", "店内余额") : i18n.plan("Refund", "退款"),
                                   value: money(estimate.refund)).font(.headline)
                    if options.type == "EXCHANGE" {
                        LabeledContent(i18n.plan("Replacement total", "替换商品总额"), value: money(estimate.replacement))
                        let label = estimate.net > 0 ? i18n.plan("Customer owes", "客户应付差价")
                            : estimate.net < 0 ? i18n.plan("Credit remaining", "剩余店内余额") : i18n.plan("No difference", "无差价")
                        LabeledContent(label, value: money(abs(estimate.net))).font(.headline)
                    }
                }
                Text(i18n.plan("Review final tax and rounding on the saved draft.", "请在保存草稿后核对最终税额和舍入差额。"))
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                InlineErrorText(message: i18n.plan("Check quantities and amounts.", "请检查数量和金额。"))
            }
        }
    }
}

struct ReturnOptionsFields: View {
    let sale: Returnable
    @Binding var options: ReturnOptions
    @Binding var pricing: Bool
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @State private var suppliers: [Supplier] = []
    @State private var picking = false
    @State private var problem: String?
    @State private var priceError: String?
    @State private var retry = 0

    private var priceRequest: ExchangePriceRequest? {
        guard options.type == "EXCHANGE", sale.location != nil, !options.replacements.isEmpty else { return nil }
        return .init(saleId: sale.saleId, skuIds: options.replacements.map(\.id))
    }

    var body: some View {
        Section(i18n.plan("Return type", "退换货类型")) {
            Picker(i18n.plan("Type", "类型"), selection: $options.type) {
                Text(i18n.plan("Return", "退货")).tag("RETURN")
                Text(i18n.plan("Exchange", "换货")).tag("EXCHANGE")
                Text(i18n.plan("Warranty", "质保")).tag("WARRANTY")
            }
            if options.type == "WARRANTY" {
                Toggle(i18n.plan("Provide a replacement", "提供替换商品"), isOn: $options.warrantyReplace)
                Picker(i18n.plan("Warranty disposition", "质保处理"), selection: $options.disposition) {
                    Text(i18n.plan("Write off", "核销")).tag("WRITE_OFF")
                    if auth.canReviewReturnSupplier {
                        Text(i18n.plan("Supplier claim", "向供应商索赔")).tag("SUPPLIER_CLAIM")
                    }
                }
                if options.claim, auth.canReviewReturnSupplier {
                    Picker(i18n.plan("Supplier", "供应商"), selection: $options.supplier) {
                        Text(i18n.plan("Choose supplier", "选择供应商")).tag("")
                        ForEach(suppliers) { Text($0.name).tag($0.id) }
                    }
                    .task { await loadSuppliers() }
                }
            } else {
                AppTextField(label: i18n.plan("Restocking fee", "重新入库费"), text: $options.fees,
                             keyboardType: .decimalPad)
            }
            if let remaining = sale.remainingDeliveryFee, remaining > 0,
               !(options.type == "WARRANTY" && options.warrantyReplace) {
                AppTextField(label: i18n.plan("Delivery refund, up to ", "退还运费，上限 ") + AppFormat.money(remaining),
                             text: $options.delivery, keyboardType: .decimalPad)
                if (options.deliveryRefund ?? .infinity) > remaining {
                    InlineErrorText(message: i18n.plan("Enter a valid delivery refund.", "请输入有效运费退款。"))
                }
            }
            if let problem { InlineErrorText(message: problem) }
        }
        if options.replacing {
            Section(i18n.plan("Replacement tires", "替换轮胎")) {
                ForEach($options.replacements) { $row in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(row.title).font(.headline)
                        Stepper(i18n.plan("Quantity", "数量") + " · \(row.qty)", value: $row.qty, in: 1...999999)
                        if options.freeReplacement {
                            LabeledContent(i18n.plan("Warranty replacement", "质保换货"), value: AppFormat.money(0))
                        } else {
                            AppTextField(label: i18n.plan("Unit price", "单价"), text: $row.price,
                                         keyboardType: .decimalPad, disabled: !row.canEdit || pricing)
                        }
                        Button(i18n.plan("Remove", "移除"), role: .destructive) {
                            let id = row.id
                            options.replacements.removeAll { $0.id == id }
                        }.buttonStyle(.borderless)
                    }
                }
                if pricing { ProgressView() }
                if let priceError, priceRequest != nil {
                    InlineErrorText(message: priceError)
                    Button(i18n.t("common.retry")) { retry += 1 }
                }
                Button(i18n.plan("Add replacement", "添加替换轮胎")) { picking = true }.disabled(pricing)
            }
            .sheet(isPresented: $picking) {
                if let warehouse = sale.location {
                    ReturnReplacementPicker(saleID: sale.saleId, warehouse: warehouse) { item in
                        if let index = options.replacements.firstIndex(where: { $0.id == item.id }) {
                            options.replacements[index].qty += 1
                        } else {
                            options.replacements.append(.init(id: item.id, title: item.sku + " · " + item.size,
                                                              price: item.priceRetail, canEdit: false, retail: item.priceRetail))
                        }
                    }
                } else {
                    SkuSearchSheet { sku in Task { await add(sku) } }
                }
            }
            .task(id: priceRequest) { await refreshPrices() }
            .task(id: retry) { if retry > 0 { await refreshPrices() } }
            .onDisappear { pricing = false }
        }
    }

    private func refreshPrices() async {
        guard let request = priceRequest else { pricing = false; return }
        let session = AppSessionIdentity(auth)
        pricing = true
        priceError = nil
        defer { if !Task.isCancelled, request == priceRequest { pricing = false } }
        do {
            let response = try await ReturnsAPI().preview(request)
            guard session.isCurrent(auth), !Task.isCancelled, request == priceRequest else { return }
            var rows = options.replacements
            for index in rows.indices {
                let row = rows[index]
                let price = response.enabled ? response.prices.first(where: { $0.skuId == row.id })?.unitPrice : row.retail
                guard let price, let amount = Double(price), amount.isFinite, amount >= 0, !response.enabled || amount > 0 else {
                    throw URLError(.badServerResponse)
                }
                let quoted = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), amount)
                let canEdit = !response.enabled || auth.has("sales.price.override")
                if !canEdit || row.quoted == nil || row.price == row.quoted { rows[index].price = quoted }
                rows[index].quoted = quoted
                rows[index].canEdit = canEdit
            }
            options.replacements = rows
        } catch {
            guard session.isCurrent(auth), !Task.isCancelled, request == priceRequest else { return }
            for index in options.replacements.indices { options.replacements[index].quoted = nil }
            priceError = error.localizedDescription
        }
    }

    private func loadSuppliers() async {
        let session = AppSessionIdentity(auth)
        do {
            let result = try await SuppliersAPI().list()
            guard session.isCurrent(auth), !Task.isCancelled else { return }
            suppliers = result.items
        } catch { if session.isCurrent(auth), !Task.isCancelled { problem = error.localizedDescription } }
    }

    private func add(_ sku: TireSku) async {
        guard !pricing, options.replacing, auth.has("returns.create") else { return }
        if let index = options.replacements.firstIndex(where: { $0.id == sku.id }) {
            options.replacements[index].qty += 1
            return
        }
        let session = AppSessionIdentity(auth)
        pricing = true
        defer { pricing = false }
        problem = nil
        do {
            let policy = try await FleetPricingAPI().policy()
            guard session.isCurrent(auth) else { return }
            var price = sku.priceRetail
            if policy.enabled {
                guard let customer = sale.customerId else { throw URLError(.badServerResponse) }
                let response = try await FleetPricingAPI().preview(customerId: customer, skuIds: [sku.id])
                guard response.count == 1, let item = response.first, item.skuId == sku.id else {
                    throw URLError(.badServerResponse)
                }
                price = item.unitPrice
            }
            guard session.isCurrent(auth), options.replacing, !Task.isCancelled else { return }
            guard let amount = Double(price), amount.isFinite, amount >= 0 else { throw URLError(.badServerResponse) }
            options.replacements.append(.init(id: sku.id, title: sku.sku + " · " + sku.size,
                price: String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), amount),
                canEdit: !policy.enabled || auth.has("sales.price.override")))
        } catch { if session.isCurrent(auth) { problem = error.localizedDescription } }
    }
}


private struct ReturnReplacementPicker: View {
    let saleID: String
    let warehouse: String
    let select: (ReturnReplacementSku) -> Void
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var i18n: I18nStore
    @State private var query = ""
    @State private var page = 1
    @State private var data: Paged<ReturnReplacementSku>?
    @State private var error: String?
    @State private var retry = 0

    var body: some View {
        NavigationStack {
            List {
                if let error {
                    InlineErrorText(message: error)
                    Button(i18n.t("common.retry")) { retry += 1 }
                } else if let data {
                    if data.items.isEmpty { Text(i18n.t("inventory.noStock")) }
                    ForEach(data.items) { item in
                        Button {
                            select(item)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.sku + " · " + item.size).font(.headline)
                                Text(item.brand + " " + item.model).foregroundStyle(.secondary)
                                Text(warehouse + " · " + i18n.t("inventory.available") + " " + item.available.formatted())
                                    .font(.subheadline.monospacedDigit())
                            }
                        }
                    }
                    AccountingPager(page: $page, total: data.total, size: data.pageSize)
                } else {
                    ProgressView()
                }
            }
            .navigationTitle(i18n.plan("Replacement tires", "替换轮胎"))
            .searchable(text: $query)
            .onChange(of: query) { _, _ in page = 1 }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(i18n.plan("Cancel", "取消")) { dismiss() } } }
            .task(id: "\(page)-\(retry)-\(query)") {
                data = nil
                error = nil
                do {
                    if !query.isEmpty { try await Task.sleep(for: .milliseconds(250)) }
                    let result = try await ReturnsAPI().replacements(saleId: saleID, q: String(query.prefix(120)).nilIfBlank, page: page)
                    if !Task.isCancelled { data = result }
                } catch {
                    if !Task.isCancelled { self.error = error.localizedDescription }
                }
            }
        }
    }
}
