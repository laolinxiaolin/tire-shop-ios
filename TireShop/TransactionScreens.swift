import ProximityReader
import SwiftUI
import StripeTerminal
import UIKit

struct NewQuoteNativeView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var quote: QuoteStore
    @EnvironmentObject private var i18n: I18nStore
    @EnvironmentObject private var navigation: AppNavigationModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private enum PickerDestination: String, Identifiable {
        case customer
        case tire
        case service

        var id: String { rawValue }
    }

    private enum FocusField: Hashable {
        case price(String)
        case customerFet(String)
        case roundTarget
        case taxRate
    }

    private var saving: Bool { quote.submission != nil }
    @State private var errorMessage: String?
    @State private var roundTarget = ""
    @State private var taxRateDraft: String?
    @State private var warehouses: [Warehouse] = []
    @State private var loadingWarehouses = true
    @State private var warehouseError: String?
    @State private var availabilityBySku: [String: Int] = [:]
    @State private var availabilityLocation = ""
    @State private var loadingAvailability = false
    @State private var availabilityRequestID = UUID()
    @State private var priceDrafts: [String: String] = [:]
    @StateObject private var priceHistory = SalePriceHistoryStore()
    @State private var catalogBySku: [String: TireSku] = [:]
    @State private var pricingProposal: QuotePricingProposal?
    @State private var loadingPricePreview = false
    @State private var confirmingStartOver = false
    @State private var pickerDestination: PickerDestination?
    @FocusState private var focusedField: FocusField?
    @ScaledMetric(relativeTo: .body) private var minimumDetailsWidth: CGFloat = 288
    @ScaledMetric(relativeTo: .body) private var minimumCartWidth: CGFloat = 420
    @ScaledMetric(relativeTo: .body) private var minimumItemDescriptionWidth: CGFloat = 160
    @ScaledMetric(relativeTo: .body) private var minimumItemPriceWidth: CGFloat = 120

    private var priceRequest: SalePriceRequest {
        SalePriceRequest(customerId: quote.customer?.id, skuIds: quote.lines.filter { $0.itemType == "SKU" }.map(\.itemId))
    }

    private var canAdjustPrices: Bool {
        quote.pricingEnabled == false || (quote.pricingEnabled == true && auth.has("sales.price.override"))
    }

    private var availabilityContext: SaleCartInventoryContext {
        SaleCartInventoryContext(location: quote.location,
            skuIds: Set(quote.lines.filter { $0.itemType == "SKU" }.map(\.itemId)))
    }

    var body: some View {
        checkout
        .disabled(saving)
        .navigationTitle(quote.editingSaleId == nil ? "New Sale" : "Edit sale")
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if focusedField != nil {
                HStack {
                    Spacer()
                    Button("Done") {
                        focusedField = nil
                    }
                    .fontWeight(.semibold)
                }
                .padding(.horizontal, Theme.Space.lg)
                .padding(.vertical, Theme.Space.sm)
                .background(.bar)
            }
        }
        .task {
            await loadWarehouses()
            await quote.restoreDefaultTaxRate()
        }
        .task(id: availabilityContext) { await loadAvailability() }
        .task(id: auth.user?.id) {
            guard auth.has("sales.manage"), !saving else { return }
            do { try await quote.loadPricingPolicy(force: true) }
            catch { if !(error is CancellationError) { errorMessage = pricingMessage(error) } }
        }
        .sheet(item: $pricingProposal) { proposal in
            FleetPricingReviewView(proposal: proposal) {
                do {
                    try quote.acceptPrices(proposal)
                    priceDrafts = [:]
                    return true
                } catch {
                    errorMessage = pricingMessage(error)
                    pricingProposal = nil
                    return false
                }
            }
        }
        .sheet(item: $pickerDestination) { destination in
            NavigationStack {
                Group {
                    switch destination {
                    case .customer:
                        CustomerPickerNativeView(selectForQuote: true)
                    case .tire:
                        InventoryListNativeView(selectForQuote: true)
                            .navigationTitle("Add a tire")
                    case .service:
                        ServicePickerNativeView()
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { pickerDestination = nil }
                    }
                }
            }
            .tint(Theme.primary)
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .alert(i18n.t("pricing.startOverTitle"), isPresented: $confirmingStartOver) {
            Button(i18n.t("common.cancel"), role: .cancel) {}
            Button(i18n.t("pricing.startOver"), role: .destructive) {
                quote.clear()
                applyDefaultWarehouse()
                errorMessage = nil
                Task {
                    do { try await quote.loadPricingPolicy() }
                    catch { errorMessage = pricingMessage(error) }
                }
            }
        } message: {
            Text(i18n.t("pricing.startOverDescription"))
        }
        .task(id: priceRequest) {
            await priceHistory.load(priceRequest)
        }
        .task(id: quote.taxContextRevision) {
            if quote.taxLookupInProgress {
                await quote.applyCustomerTaxRate()
            }
        }
        .onChange(of: quote.customer?.id) { _, _ in
            taxRateDraft = nil
            priceDrafts.removeAll()
            focusedField = nil
        }
        .onChange(of: quote.location) { _, _ in
            taxRateDraft = nil
        }
        .onChange(of: quote.fulfillment) { _, _ in
            taxRateDraft = nil
        }
        .onChange(of: quote.editingSaleId) { _, _ in taxRateDraft = nil }
        .onChange(of: quote.overrideTaxRate) { _, overridden in
            if !overridden { taxRateDraft = nil }
        }
        .onChange(of: focusedField) { oldField, newField in
            if oldField == .taxRate { taxRateDraft = nil }
            if case let .price(lineID)? = oldField {
                finishPriceEditing(lineID)
            }

            if case let .price(lineID)? = newField,
               let line = quote.lines.first(where: { $0.id == lineID }) {
                priceDrafts[lineID] = editablePriceText(line.unitPrice)
            }
        }
    }

    private var checkout: some View {
        GeometryReader { proxy in
            let inset = max(Theme.Space.lg, (proxy.size.width - SaleCheckoutLayout.maximumWidth) / 2)
            checkoutContent(division: proxy.activeDivision?.offsetBy(dx: -inset, dy: 0))
        }
    }

    private func checkoutContent(division: CGRect?) -> some View {
        ScrollView {
            if !auth.has("sales.manage") {
                Text("You do not have permission to manage sales.")
                    .foregroundStyle(Theme.muted)
                    .padding(Theme.Space.xl)
            } else {
                SaleCheckoutLayout(
                    spacing: Theme.Space.xl,
                    minimumDetailsWidth: minimumDetailsWidth,
                    minimumCartWidth: minimumCartWidth,
                    forceStack: dynamicTypeSize.isAccessibilitySize,
                    division: division
                ) {
                    VStack(alignment: .leading, spacing: Theme.Space.xl) {
                        customerSection
                        SaleCheckoutSection(i18n.t("newQuote.fulfillmentWarehouse")) {
                            fulfillmentSection
                            Divider()
                            warehouseSection
                        }
                        pricingSection
                    }

                    VStack(alignment: .leading, spacing: Theme.Space.xl) {
                        linesSection
                        totalsSection
                    }
                }
                .frame(maxWidth: SaleCheckoutLayout.maximumWidth)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, Theme.Space.lg)
                .padding(.vertical, Theme.Space.xl)
            }
        }
        .background(Theme.background)
    }

    private var customerSection: some View {
        SaleCheckoutSection(i18n.t("newQuote.customer")) {
            if let customer = quote.customer {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text(customer.name)
                        .font(.headline)
                        .foregroundStyle(Theme.text)
                    if let company = customer.company?.nilIfBlank {
                        Text(company)
                            .font(.subheadline)
                            .foregroundStyle(Theme.muted)
                    }
                    if customer.taxExempt && !quote.overrideTaxRate {
                        Text("Tax exempt")
                            .font(.subheadline)
                            .foregroundStyle(Theme.muted)
                    }
                }
                RowLine(title: i18n.t("customers.priceLevel"),
                        trailing: i18n.t((quote.priceLevelAtQuote ?? customer.priceLevel)?.localizationKey ?? "customers.level.unassigned"))
                Divider()
            }

            Button {
                openPicker(.customer)
            } label: {
                HStack {
                    Text("Select customer")
                        .multilineTextAlignment(.leading)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                }
                .frame(minHeight: 44)
            }
        }
    }

    private var pricingSection: some View {
        SaleCheckoutSection(i18n.t("pricing.title")) {
            if quote.hasUnconfirmedCreation && !saving {
                Text(i18n.t("pricing.unconfirmedCreation")).foregroundStyle(Theme.danger)
                if auth.has("sales.view") {
                    NavigationLink(i18n.t("pricing.checkSales")) { SalesListNativeView() }
                }
                Button(i18n.t("pricing.startOver")) { confirmingStartOver = true }
            }
            if quote.pricingLoading || quote.pricingEnabled == nil {
                HStack { ProgressView(); Text(i18n.t("pricing.loading")) }
            }
            if let error = quote.pricingError {
                Text(error).foregroundStyle(Theme.danger)
                Button(i18n.t("common.retry")) {
                    Task {
                        do { try await quote.loadPricingPolicy(force: true) }
                        catch { errorMessage = pricingMessage(error) }
                    }
                }
            } else if quote.pricingEnabled == false {
                Text(i18n.t("pricing.legacyPolicy"))
                    .font(.footnote).foregroundStyle(Theme.muted)
            } else if quote.pricingEnabled == true {
                Text(i18n.t("pricing.customerPolicy"))
                    .font(.footnote).foregroundStyle(Theme.muted)
                if quote.hasUnresolvedPrices {
                    Text(i18n.t("pricing.reviewRequired")).foregroundStyle(Theme.danger)
                }
                if quote.lines.contains(where: { $0.itemType == "SKU" }) {
                    Button(i18n.t("pricing.refresh")) { Task { await reviewCurrentPrices() } }
                        .disabled(loadingPricePreview || saving)
                }
            }
        }
    }

    @MainActor
    private func reviewCurrentPrices() async {
        loadingPricePreview = true
        defer { loadingPricePreview = false }
        do { pricingProposal = try await quote.preparePriceRefresh() }
        catch { if !(error is CancellationError) { errorMessage = pricingMessage(error) } }
    }

    private func pricingMessage(_ error: Error) -> String {
        if let pricing = error as? QuotePricingError { return i18n.t(pricing.localizationKey) }
        return i18n.t((error as? LocalizedError)?.errorDescription ?? "salePrice.resolveError")
    }

    private var fulfillmentSection: some View {
        VStack(alignment: .leading, spacing: Theme.Space.md) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { fulfillmentButtons }
                    .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 12) { fulfillmentButtons }
            }

            if quote.fulfillment != .pickup { SaleShipmentEditor(quote: quote) }
            Text(i18n.t(quote.manualFreight ? "shipment.manual" : fulfillmentTaxHint))
                .font(.footnote)
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var fulfillmentButtons: some View {
        ForEach(SaleFulfillment.editableCases) { method in
            Button {
                quote.setFulfillment(method)
            } label: {
                fulfillmentChoice(method)
                .padding(8)
                .background(quote.fulfillment == method ? method.badgeBackground : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(
                    quote.fulfillment == method ? method.badgeForeground : Theme.border,
                    lineWidth: quote.fulfillment == method ? 2 : 1
                ))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(i18n.t(method.titleKey))
            .accessibilityAddTraits(quote.fulfillment == method ? .isSelected : [])
        }
    }

    @ViewBuilder
    private func fulfillmentChoice(_ method: SaleFulfillment) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                HStack {
                    Image(systemName: method.symbol)
                    Spacer()
                    if quote.fulfillment == method { Image(systemName: "checkmark.circle.fill") }
                }
                Text(i18n.t(method.titleKey))
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(method.badgeForeground)
        } else {
            HStack(spacing: Theme.Space.sm) {
                SaleFulfillmentBadge(fulfillment: method)
                if quote.fulfillment == method {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(method.badgeForeground)
                }
            }
        }
    }

    private var fulfillmentTaxHint: String {
        guard quote.fulfillment == .pickup else { return "newQuote.taxDeliveryHint" }
        return warehouses.first(where: { $0.code == quote.location })?.isDefault == true
            ? "newQuote.taxMainPickupHint"
            : "newQuote.taxPickupHint"
    }

    private var warehouseSection: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            Text("Warehouse")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.text)
            if loadingWarehouses {
                HStack(spacing: Theme.Space.sm) {
                    ProgressView()
                    Text("Loading warehouses...")
                        .foregroundStyle(Theme.muted)
                }
            } else if warehouses.isEmpty {
                Text(warehouseError ?? "No active warehouses are available.")
                    .foregroundStyle(Theme.danger)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Theme.Space.sm) {
                        if quote.location.nilIfBlank != nil,
                           !warehouses.contains(where: { $0.code == quote.location }) {
                            Text(quote.location)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.danger)
                                .padding(Theme.Space.sm)
                                .accessibilityLabel("\(quote.location) — inactive")
                        }

                        ForEach(warehouses) { warehouse in
                            Button {
                                quote.setLocation(warehouse.code)
                            } label: {
                                Text(warehouse.code)
                                    .font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, Theme.Space.md)
                                    .frame(minHeight: 44)
                                    .background(
                                        quote.location == warehouse.code ? Theme.primary : Theme.background,
                                        in: RoundedRectangle(cornerRadius: Theme.Radius.md)
                                    )
                                    .foregroundStyle(quote.location == warehouse.code ? Theme.primaryText : Theme.text)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(warehouse.code) — \(warehouse.name)")
                            .accessibilityAddTraits(quote.location == warehouse.code ? .isSelected : [])
                        }
                    }
                }

                Text(i18n.t("newQuote.warehouseHint"))
                    .font(.footnote)
                    .foregroundStyle(
                        warehouses.contains(where: { $0.code == quote.location }) ? Theme.muted : Theme.danger
                    )

                if loadingAvailability && quote.lines.contains(where: { $0.itemType == "SKU" }) {
                    HStack(spacing: Theme.Space.sm) {
                        ProgressView()
                        Text("Checking tire availability...")
                            .font(.footnote)
                            .foregroundStyle(Theme.muted)
                    }
                }
            }
        }
    }

    private var linesSection: some View {
        SaleCheckoutSection(i18n.t("newQuote.items")) {
            if !priceRequest.skuIds.isEmpty {
                SalePriceHistoryStatusView(history: priceHistory, request: priceRequest)
            }
            if quote.lines.isEmpty {
                Text(i18n.t("newQuote.noItems"))
                    .foregroundStyle(Theme.muted)
            }

            ForEach(quote.lines) { line in
                VStack(alignment: .leading, spacing: Theme.Space.sm) {
                    SaleItemHeaderLayout(
                        spacing: Theme.Space.md,
                        minimumDescriptionWidth: minimumItemDescriptionWidth,
                        minimumPriceWidth: minimumItemPriceWidth
                    ) {
                        VStack(alignment: .leading, spacing: Theme.Space.xs) {
                            Text(line.description)
                                .font(.body)
                                .fontWeight(.semibold)
                                .foregroundStyle(Theme.text)

                            Text(line.itemType == "SERVICE" ? "Service" : "Tire")
                                .font(.subheadline)
                                .foregroundStyle(Theme.muted)
                        }

                        HStack(spacing: 2) {
                            Text("$")
                                .foregroundStyle(Theme.muted)

                            // Measure the current value while keeping a single editor
                            // mounted as the header changes between a row and a stack.
                            Text(priceBinding(for: line).wrappedValue.nilIfBlank ?? "0")
                                .font(.body.monospacedDigit().weight(.semibold))
                                .lineLimit(1)
                                .hidden()
                                .frame(maxWidth: .infinity, alignment: .trailing)
                                .overlay {
                                    TextField("0", text: priceBinding(for: line))
                                        .keyboardType(.decimalPad)
                                        .focused($focusedField, equals: .price(line.id))
                                        .multilineTextAlignment(.trailing)
                                        .font(.body.monospacedDigit().weight(.semibold))
                                        .accessibilityLabel("Unit price for \(line.description)")
                                        .disabled(!canAdjustPrices)
                                }
                        }
                        .padding(.horizontal, Theme.Space.sm)
                        .padding(.vertical, Theme.Space.sm)
                        .frame(minHeight: 44)
                        .background(Theme.background, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                        .overlay {
                            RoundedRectangle(cornerRadius: Theme.Radius.md)
                                .stroke(
                                    focusedField == .price(line.id) ? Theme.primary : Theme.border,
                                    lineWidth: focusedField == .price(line.id) ? 2 : 1
                                )
                        }
                    }

                    if let available = availableQuantity(for: line) {
                        Text("\(available) available at \(quote.location)")
                            .font(.caption)
                            .foregroundStyle(line.qty > available ? Theme.danger : Theme.muted)
                    }

                    if line.itemType == "SKU" {
                        VStack(alignment: .leading, spacing: Theme.Space.xs) {
                            RowLine(title: i18n.t("pricing.standard"), trailing: line.standardUnitPrice.map(AppFormat.money) ?? "—")
                            RowLine(title: i18n.t("pricing.actual"), trailing: AppFormat.money(line.unitPrice))
                            if let standard = line.standardUnitPrice {
                                let difference = line.unitPrice - standard
                                RowLine(title: i18n.t("pricing.difference"), trailing: "\(difference > 0 ? "+" : difference < 0 ? "−" : "")\(AppFormat.money(abs(difference)))")
                            }
                            if let source = line.priceSource {
                                Text(i18n.t("pricing.source.\(source)"))
                                    .font(.caption).foregroundStyle(Theme.muted)
                            }
                            if (line.discount ?? 0) > 0 {
                                RowLine(title: i18n.t("pricing.additionalAdjustment"), trailing: AppFormat.money(line.discount ?? 0))
                            }
                            customerFetField(line)
                        }
                    }

                    if line.itemType == "SKU" {
                        if let sku = catalogBySku[line.itemId] {
                            SkuSalePriceChoices(sku: sku, history: priceHistory, request: priceRequest, disabled: saving) { price in
                                applyPrice(price, to: line)
                            }
                        } else if canAdjustPrices, let previous = priceHistory.price(for: line.itemId, request: priceRequest) {
                            LastSalePriceChoice(price: previous, apply: true, disabled: saving) { price in
                                applyPrice(price, to: line)
                            }
                        }
                    }

                    if canAdjustPrices, line.unitPrice != line.listPrice {
                        Button(i18n.t("newQuote.listReset", ["price": AppFormat.money(line.listPrice)])) {
                            applyPrice(line.listPrice, to: line)
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                    }

                    RowLine(title: i18n.t("saleForm.lineTotal"), trailing: AppFormat.money(line.lineTotal))
                    AdaptiveStack(spacing: Theme.Space.md, stacked: dynamicTypeSize >= .xxLarge) {
                        Text("Qty \(line.qty)")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityHidden(true)
                        HStack(spacing: Theme.Space.md) {
                            Stepper("Qty \(line.qty)", value: Binding(
                                get: { line.qty },
                                set: { quote.updateQty(line.id, qty: $0) }
                            ), in: 1...maximumQuantity(for: line))
                            .labelsHidden()

                            Divider()
                                .frame(height: 28)

                            Button(role: .destructive) {
                                priceDrafts.removeValue(forKey: line.id)
                                quote.removeLine(line.id)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.body.weight(.semibold))
                                    .frame(minWidth: 44, minHeight: 44)
                                    .background(Theme.danger.opacity(0.1), in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(Theme.danger)
                            .accessibilityLabel("Remove \(line.description)")
                        }
                    }

                }
                .padding(.vertical, Theme.Space.xs)

                Divider()
            }

            AdaptiveStack(spacing: Theme.Space.md, stacked: dynamicTypeSize >= .xLarge) {
                Button {
                    openPicker(.tire)
                } label: {
                    Label(i18n.t("newQuote.tireButton"), systemImage: "plus")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                .disabled(quote.location.nilIfBlank == nil)

                Button {
                    openPicker(.service)
                } label: {
                    Label(i18n.t("newQuote.serviceButton"), systemImage: "plus")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
            }
        }
    }

    private func openPicker(_ destination: PickerDestination) {
        focusedField = nil
        pickerDestination = destination
    }

    @ViewBuilder
    private func customerFetField(_ line: QuoteLine) -> some View {
        let label = i18n.t("saleForm.customerFet")
        AdaptiveStack {
            Text(label)
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
            TextField("0.00", text: Binding(
                get: { line.customerFetText ?? "" },
                set: { quote.updateCustomerFet(line.id, text: $0) }
            ))
            .keyboardType(.decimalPad)
            .textFieldStyle(.roundedBorder)
            .focused($focusedField, equals: .customerFet(line.id))
            .multilineTextAlignment(.trailing)
            .monospacedDigit()
            .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : 130, minHeight: 44)
            .accessibilityLabel("\(label) · \(line.description)")
        }
        if !line.hasValidCustomerFet {
            InlineErrorText(message: i18n.t("saleForm.invalidCustomerFet"))
        }
    }

    private var totalsSection: some View {
        SaleCheckoutSection(i18n.t("newQuote.totals")) {
            if quote.deliveryFee > 0 { RowLine(title: i18n.t("shipment.fee"), trailing: AppFormat.money(quote.deliveryFee)) }
            RowLine(title: i18n.t("newQuote.subtotal"), trailing: AppFormat.money(quote.subtotal))

            if quote.taxLookupInProgress {
                HStack(spacing: Theme.Space.sm) {
                    ProgressView()
                    Text(i18n.t("newQuote.taxLoading"))
                        .font(.footnote)
                        .foregroundStyle(Theme.muted)
                }
            } else if let error = quote.taxLookupError {
                VStack(alignment: .leading, spacing: Theme.Space.sm) {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(Theme.danger)
                    Button(i18n.t("newQuote.taxRetry")) {
                        Task { await quote.applyCustomerTaxRate() }
                    }
                }
            }

            if quote.overrideTaxRate && !quote.manualFreight {
                Text(i18n.t("newQuote.taxRateOverride"))
                    .font(.footnote)
                    .foregroundStyle(Theme.muted)
                Button(i18n.t("newQuote.useAutomaticTax")) {
                    focusedField = nil
                    taxRateDraft = nil
                    Task { await quote.useAutomaticTaxRate() }
                }
            } else if let message = quote.taxLookupMessage, quote.taxLookupError == nil {
                Text(i18n.t(message))
                    .font(.footnote)
                    .foregroundStyle(Theme.muted)
            }

            if auth.user?.isAdmin == true && !quote.manualFreight {
                AdaptiveStack {
                    Text(i18n.t("newQuote.taxRateLabel"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: Theme.Space.xs) {
                        TextField(i18n.t("newQuote.taxRateLabel"), text: Binding(
                            get: { taxRateDraft ?? SaleTaxPercentage.text(quote.effectiveTaxRate) },
                            set: { text in
                                guard let percent = SaleTaxPercentage.parseInput(text) else { return }
                                taxRateDraft = text
                                quote.setTaxRate(percent, isAdmin: auth.user?.isAdmin == true)
                            }
                        ))
                        .keyboardType(.decimalPad)
                        .focused($focusedField, equals: .taxRate)
                        .multilineTextAlignment(.trailing)
                        .accessibilityLabel(i18n.t("newQuote.taxRateLabel"))
                        Text("%")
                    }
                }
            } else {
                RowLine(title: i18n.t("newQuote.taxRate", [
                    "rate": SaleTaxPercentage.text(quote.effectiveTaxRate)
                ]))
            }

            RowLine(
                title: quote.customer?.taxExempt == true && !quote.overrideTaxRate ? "Tax exempt" : "Tax",
                trailing: AppFormat.money(quote.taxAmount)
            )

            Divider()

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Total").font(.headline)
                    Spacer()
                    Text(AppFormat.money(quote.total))
                        .font(.title2.weight(.semibold))
                        .monospacedDigit()
                }
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text("Total").font(.headline)
                    Text(AppFormat.money(quote.total))
                        .font(.title2.weight(.semibold))
                        .monospacedDigit()
                }
            }
            .foregroundStyle(Theme.text)
            .accessibilityElement(children: .combine)

            AdaptiveStack {
                TextField(i18n.t("newQuote.roundTotal"), text: $roundTarget)
                    .keyboardType(.decimalPad)
                    .focused($focusedField, equals: .roundTarget)
                Button(i18n.t("newQuote.roundApply")) {
                    if let target = Double(roundTarget) {
                        quote.roundTotal(to: target)
                        priceDrafts.removeAll()
                        roundTarget = ""
                    }
                }
                .disabled(
                    Double(roundTarget) == nil
                        || !canAdjustPrices
                        || quote.taxLookupInProgress
                        || quote.taxLookupError != nil
                )
            }

            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(Theme.danger)
            }

            PrimaryButton(title: buttonTitle, loading: quote.submission == .primary, disabled: !canSubmit) {
                Task { await submit(.primary) }
            }
            if auth.has("sales.view") && (quote.canSaveNewDraft || quote.submission == .saveDraft) {
                SecondaryButton(
                    title: i18n.t(quote.submission == .saveDraft ? "newQuote.savingDraft" : "newQuote.saveDraft"),
                    disabled: !canSubmit
                ) {
                    Task { await submit(.saveDraft) }
                }
            }
        }
    }

    private func priceBinding(for line: QuoteLine) -> Binding<String> {
        Binding(
            get: {
                priceDrafts[line.id] ?? formattedPriceText(line.unitPrice)
            },
            set: { input in
                guard canAdjustPrices else { return }
                let sanitized = sanitizePriceInput(input)
                priceDrafts[line.id] = sanitized

                if let value = Double(sanitized) {
                    quote.updatePrice(line.id, unitPrice: value)
                }
            }
        )
    }

    private func applyPrice(_ price: Double, to line: QuoteLine) {
        guard canAdjustPrices else { return }
        // Commit the selected value into the text draft as well so losing
        // focus cannot restore the price that preceded this choice.
        priceDrafts[line.id] = formattedPriceText(price)
        quote.applyPrice(line.id, unitPrice: price)
        focusedField = nil
    }

    private func finishPriceEditing(_ lineID: String) {
        guard let line = quote.lines.first(where: { $0.id == lineID }) else {
            priceDrafts.removeValue(forKey: lineID)
            return
        }

        if canAdjustPrices, let draft = priceDrafts[lineID], let value = Double(draft) {
            quote.updatePrice(lineID, unitPrice: value)
            priceDrafts[lineID] = formattedPriceText(value)
        } else {
            priceDrafts[lineID] = formattedPriceText(line.unitPrice)
        }
    }

    private func sanitizePriceInput(_ input: String) -> String {
        var result = ""
        var hasDecimal = false
        var fractionalDigits = 0

        for character in input {
            if character.isNumber {
                if !hasDecimal || fractionalDigits < 2 {
                    result.append(character)
                    if hasDecimal { fractionalDigits += 1 }
                }
            } else if (character == "." || character == ",") && !hasDecimal {
                result.append(".")
                hasDecimal = true
            }
        }

        return result
    }

    private func editablePriceText(_ value: Double) -> String {
        var result = formattedPriceText(value)
        while result.last == "0" { result.removeLast() }
        if result.last == "." { result.removeLast() }
        return result
    }

    private func formattedPriceText(_ value: Double) -> String {
        String(format: "%.2f", value)
    }

    private var canSubmit: Bool {
        auth.has("sales.manage")
            && quote.customer != nil
            && quote.location.nilIfBlank != nil
            && warehouses.contains(where: { $0.code == quote.location })
            && !quote.lines.isEmpty
            && !quote.taxLookupInProgress
            && quote.taxLookupError == nil
            && quote.shipmentIssue == nil
            && quote.pricingEnabled != nil
            && quote.pricingError == nil
            && !quote.pricingLoading
            && !quote.hasUnresolvedPrices
            && quote.lines.allSatisfy(\.hasValidCustomerFet)
            && !loadingPricePreview
            && !quote.hasUnconfirmedCreation
            && !(loadingAvailability && quote.lines.contains(where: { $0.itemType == "SKU" }))
            && !hasStockShortage
            && !saving
    }

    private var hasStockShortage: Bool {
        guard availabilityLocation == quote.location else { return false }
        return quote.lines.contains { line in
            line.itemType == "SKU" && line.qty > (availableQuantity(for: line) ?? 0)
        }
    }

    private var buttonTitle: String {
        if quote.submission == .primary { return quote.editingSaleId == nil ? "Confirming..." : "Saving..." }
        if quote.pendingConfirmationSaleId != nil { return "Retry confirmation" }
        if !saving && quote.hasUnconfirmedCreation { return i18n.t("pricing.checkSales") }
        return quote.editingSaleId == nil ? "Confirm & invoice" : "Save changes"
    }

    @MainActor
    private func submit(_ intent: QuoteStore.Submission) async {
        guard canSubmit, intent != .saveDraft || auth.has("sales.view"),
              quote.beginSubmission(intent) else { return }
        let generation = quote.generation
        let session = AppSessionIdentity(auth)
        errorMessage = nil
        defer { quote.endSubmission(for: generation) }

        do {
            try await quote.loadPricingPolicy(force: true)
            guard quote.isCurrent(generation), session.isCurrent(auth), auth.has("sales.manage"),
                  intent != .saveDraft || quote.canSaveNewDraft else { return }
            let scoped = auth.user?.warehouseScope != nil
            let input = try quote.saleInput(includeRevision: scoped)
            if let editingId = quote.editingSaleId {
                _ = try await SalesAPI().update(id: editingId, body: input)
                guard quote.isCurrent(generation), session.isCurrent(auth) else { return }
                BrowsingRecords.changed(.sale, id: editingId)
                quote.clear()
                dismiss()
            } else {
                let saleID: String
                if let pendingID = quote.pendingConfirmationSaleId {
                    let pendingSale = try await SalesAPI().get(id: pendingID)
                    guard quote.isCurrent(generation), session.isCurrent(auth) else { return }
                    if ["CONFIRMED", "INVOICED", "PAID"].contains(pendingSale.status) {
                        BrowsingRecords.changed(.sale, id: pendingID)
                        quote.clear()
                        applyDefaultWarehouse()
                        return
                    }
                    guard pendingSale.id == pendingID, pendingSale.canEditOrdinaryDraft else {
                        throw APIError(status: 400, message: "This sale is no longer editable (\(pendingSale.status)).")
                    }
                    if scoped, let reviewed = quote.reviewedSaleRevision, pendingSale.updatedAt != reviewed {
                        throw APIError(status: 409, message: "The draft has changed. Open it in Sales and review the updated lines.")
                    }
                    quote.adoptSavedPricing(from: pendingSale)
                    let updated = try await SalesAPI().update(id: pendingID, body: quote.saleInput(includeRevision: scoped))
                    guard quote.isCurrent(generation), session.isCurrent(auth) else { return }
                    quote.adoptSavedPricing(from: updated)
                    quote.reviewedSaleRevision = updated.updatedAt
                    saleID = pendingID
                } else {
                    quote.pendingCreationInput = input
                    quote.pendingCreationIdempotencyKey = UUID().uuidString

                    let sale: SaleCreateResult
                    do {
                        sale = try await SalesAPI().create(input, idempotencyKey: quote.pendingCreationIdempotencyKey)
                    } catch {
                        guard quote.isCurrent(generation), session.isCurrent(auth) else { return }
                        if let apiError = error as? APIError,
                           (400..<500).contains(apiError.status), apiError.status != 408 {
                            quote.pendingCreationInput = nil
                            quote.pendingCreationIdempotencyKey = nil
                        }
                        throw error
                    }
                    guard quote.isCurrent(generation), session.isCurrent(auth) else { return }
                    if intent == .saveDraft {
                        // A saved draft ends here, even if a later detail load
                        // fails. It must never fall into confirmation retries.
                        quote.clear()
                        applyDefaultWarehouse()
                        BrowsingRecords.changed(.sale, id: sale.id)
                        if auth.has("sales.view") && navigation.activeDestinationKey == "newQuote" {
                            navigation.append(.saleDetail(sale.id), to: "newQuote")
                        }
                        return
                    }
                    if sale.savedSale?.requiresReturnWorkflow == true {
                        throw APIError(status: 409, message: i18n.shop("Review this sale in Returns.", "请在退货中复核此销售单。"))
                    }
                    quote.pendingConfirmationSaleId = sale.id
                    quote.reviewedSaleRevision = sale.updatedAt
                    quote.pendingCreationInput = nil
                    quote.pendingCreationIdempotencyKey = nil
                    if let saved = sale.savedSale { quote.adoptSavedPricing(from: saved) }
                    saleID = sale.id
                }

                _ = try await SalesAPI().confirm(id: saleID, expectedUpdatedAt: scoped ? quote.reviewedSaleRevision : nil)
                guard quote.isCurrent(generation), session.isCurrent(auth) else { return }
                BrowsingRecords.changed(.sale, id: saleID)
                quote.clear()
                applyDefaultWarehouse()
            }
        } catch {
            guard quote.isCurrent(generation), session.isCurrent(auth) else { return }
            errorMessage = pricingMessage(error)
        }
    }

    private func availableQuantity(for line: QuoteLine) -> Int? {
        guard line.itemType == "SKU", availabilityLocation == quote.location else { return nil }
        let otherLinesQuantity = quote.lines.filter {
            $0.itemType == "SKU" && $0.itemId == line.itemId && $0.id != line.id
        }.reduce(0) { $0 + $1.qty }
        return max(0, (availabilityBySku[line.itemId] ?? 0) - otherLinesQuantity)
    }

    private func maximumQuantity(for line: QuoteLine) -> Int {
        guard let available = availableQuantity(for: line) else { return 999 }
        return max(line.qty, max(available, 1))
    }

    @MainActor
    private func loadWarehouses() async {
        loadingWarehouses = true
        warehouseError = nil
        defer { loadingWarehouses = false }

        do {
            let active = try await WarehousesAPI().list(activeOnly: true)
            guard !Task.isCancelled else { return }
            warehouses = active.filter { $0.active && (!auth.isLocal || $0.code == auth.localWarehouseCode) }
            applyDefaultWarehouse()
        } catch {
            warehouses = []
            warehouseError = (error as? LocalizedError)?.errorDescription ?? "Could not load warehouses."
        }
    }

    private func applyDefaultWarehouse() {
        guard quote.location.nilIfBlank == nil || (quote.editingSaleId == nil && quote.lines.isEmpty &&
            !warehouses.contains(where: { $0.code == quote.location })) else { return }
        let home = auth.localWarehouseCode ?? auth.user?.homeWarehouse?.nilIfBlank
        let selected = home.flatMap { code in warehouses.first { $0.code == code }?.code }
            ?? warehouses.first(where: \.isDefault)?.code
            ?? warehouses.first?.code
        if let selected {
            quote.setLocation(selected)
        }
    }

    @MainActor
    private func loadAvailability() async {
        let requestID = UUID()
        availabilityRequestID = requestID

        guard let location = quote.location.nilIfBlank else {
            availabilityBySku = [:]
            catalogBySku = [:]
            availabilityLocation = ""
            loadingAvailability = false
            return
        }

        let skuIds = Set(quote.lines.filter { $0.itemType == "SKU" }.map(\.itemId))
        guard !skuIds.isEmpty else {
            availabilityBySku = [:]
            catalogBySku = [:]
            availabilityLocation = location
            loadingAvailability = false
            return
        }

        loadingAvailability = true
        availabilityLocation = ""
        defer {
            if quote.location == location && availabilityRequestID == requestID {
                loadingAvailability = false
            }
        }

        do {
            let matching = try await SaleCartInventoryLoader().load(skuIds: skuIds)
            guard quote.location == location, availabilityRequestID == requestID else { return }
            catalogBySku = matching
            availabilityBySku = Dictionary(uniqueKeysWithValues: skuIds.map { id in
                let inventory = matching[id]?.inventory.first { $0.location == location }
                let quantity = max(0, (inventory?.qtyOnHand ?? 0) - (inventory?.qtyReserved ?? 0))
                return (id, quantity)
            })
            availabilityLocation = location
        } catch {
            guard quote.location == location, availabilityRequestID == requestID, !Task.isCancelled else { return }
            availabilityBySku = [:]
            catalogBySku = [:]
            availabilityLocation = ""
        }
    }
}

private struct SaleCheckoutSection<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(Theme.muted)
                .padding(.horizontal, Theme.Space.xs)
                .accessibilityAddTraits(.isHeader)

            VStack(alignment: .leading, spacing: Theme.Space.md) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Theme.Space.lg)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.lg))
            .buttonStyle(.borderless)
        }
    }
}

/// Keeps both checkout columns mounted while the available width changes.
struct SaleCheckoutLayout: Layout {
    static let maximumWidth: CGFloat = 1040

    let spacing: CGFloat
    let minimumDetailsWidth: CGFloat
    let minimumCartWidth: CGFloat
    let forceStack: Bool
    let division: CGRect?

    private var splitWidth: CGFloat {
        max(BrowsingWorkspaceLayout.minimumSplitWidth, minimumDetailsWidth + spacing + minimumCartWidth)
    }

    /// Column positions are relative to the inset scroll content. On a partial
    /// fold each column can use the same narrow layout supported on a phone.
    func columns(width: CGFloat) -> (details: Range<CGFloat>, cart: Range<CGFloat>, stacked: Bool) {
        if let division, division.height > division.width, division.width > 0,
           division.minX > 0, division.maxX < width {
            let margin = max(0, (spacing - division.width) / 2)
            let leading = CGFloat.zero..<max(0, division.minX - margin)
            let trailing = min(width, division.maxX + margin)..<width
            if !forceStack, leading.upperBound >= 288, width - trailing.lowerBound >= 288 {
                return (leading, trailing, false)
            }
            let wider = leading.upperBound >= width - trailing.lowerBound ? leading : trailing
            return (wider, wider, true)
        }
        guard !forceStack, width >= splitWidth else {
            let inset = max(0, (width - 720) / 2)
            let single = inset..<(width - inset)
            return (single, single, true)
        }
        let details = min(max(minimumDetailsWidth, width * 0.31), max(minimumDetailsWidth, 320))
        return (0..<details, (details + spacing)..<width, false)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let width = max(0, proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? splitWidth)
        let layout = columns(width: width)
        let details = subviews[0].sizeThatFits(self.proposal(for: layout.details))
        let cart = subviews[1].sizeThatFits(self.proposal(for: layout.cart))
        let height = layout.stacked ? details.height + spacing + cart.height : max(details.height, cart.height)
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let layout = columns(width: bounds.width)
        let details = self.proposal(for: layout.details)
        let cartY = layout.stacked ? subviews[0].sizeThatFits(details).height + spacing : 0
        subviews[0].place(
            at: CGPoint(x: bounds.minX + layout.details.lowerBound, y: bounds.minY),
            anchor: .topLeading,
            proposal: details
        )
        subviews[1].place(
            at: CGPoint(x: bounds.minX + layout.cart.lowerBound, y: bounds.minY + cartY),
            anchor: .topLeading,
            proposal: self.proposal(for: layout.cart)
        )
    }

    private func proposal(for column: Range<CGFloat>) -> ProposedViewSize {
        ProposedViewSize(width: column.upperBound - column.lowerBound, height: nil)
    }
}

/// Repositions the same two subviews so resizing never replaces a focused price editor.
struct SaleItemHeaderLayout: Layout {
    let spacing: CGFloat
    let minimumDescriptionWidth: CGFloat
    let minimumPriceWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        return measurements(proposal: proposal, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let measured = measurements(proposal: ProposedViewSize(width: bounds.width, height: nil), subviews: subviews)
        subviews[0].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(measured.description)
        )
        let priceX = measured.stacked ? bounds.minX : bounds.maxX - measured.price.width
        let priceY = measured.stacked ? bounds.minY + measured.description.height + spacing : bounds.minY
        subviews[1].place(
            at: CGPoint(x: priceX, y: priceY),
            anchor: .topLeading,
            proposal: ProposedViewSize(measured.price)
        )
    }

    private func measurements(
        proposal: ProposedViewSize,
        subviews: Subviews
    ) -> (size: CGSize, description: CGSize, price: CGSize, stacked: Bool) {
        let idealDescription = subviews[0].sizeThatFits(.unspecified)
        let idealPriceWidth = max(minimumPriceWidth, subviews[1].sizeThatFits(.unspecified).width)
        let idealWidth = idealDescription.width + spacing + idealPriceWidth
        let width = max(0, proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? idealWidth)
        let stacked = width < min(idealDescription.width, minimumDescriptionWidth) + spacing + idealPriceWidth
        let priceWidth = stacked ? width : min(width, idealPriceWidth)
        let descriptionWidth = stacked ? width : max(0, width - spacing - priceWidth)
        let description = subviews[0].sizeThatFits(ProposedViewSize(width: descriptionWidth, height: nil))
        let price = subviews[1].sizeThatFits(ProposedViewSize(width: priceWidth, height: nil))
        let height = stacked ? description.height + spacing + price.height : max(description.height, price.height)
        return (
            CGSize(width: width, height: height),
            CGSize(width: descriptionWidth, height: description.height),
            CGSize(width: priceWidth, height: price.height),
            stacked
        )
    }
}

struct EditSaleNativeView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var quote: QuoteStore
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    let id: String

    @State private var loadedSale: Sale?
    @State private var loadedCustomer: QuoteCustomer?
    @State private var ready = false
    @State private var loading = true
    @State private var errorMessage: String?
    @State private var confirmingDraftReplacement = false
    @State private var loadedGeneration: UUID?
    @State private var loadedSession: AppSessionIdentity?

    var body: some View {
        Group {
            if ready {
                NewQuoteNativeView()
            } else if loading {
                LoadingView(label: "Loading sale...")
            } else if let errorMessage {
                RetryView(message: errorMessage) { Task { await loadSale() } }
            } else {
                EmptyStateView(text: "The sale could not be prepared for editing.")
            }
        }
        .navigationTitle("Edit sale")
        .task { await loadSale() }
        .confirmationDialog(
            "Replace the unfinished sale?",
            isPresented: $confirmingDraftReplacement,
            titleVisibility: .visible
        ) {
            Button("Discard draft and edit sale", role: .destructive) {
                seedLoadedSale()
            }
            Button("Keep current draft", role: .cancel) {
                dismiss()
            }
        } message: {
            Text("You already have an unfinished sale. Editing this sale will discard that cart and customer selection.")
        }
    }

    @MainActor
    private func loadSale() async {
        guard !ready else { return }
        let generation = quote.generation
        let session = AppSessionIdentity(auth)
        loading = true
        errorMessage = nil
        defer { loading = false }

        do {
            let sale = try await SalesAPI().get(id: id)
            guard !Task.isCancelled, quote.isCurrent(generation), session.isCurrent(auth) else { return }
            guard !sale.requiresReturnWorkflow else {
                throw APIError(status: 409, message: i18n.shop("Review this sale in Returns.", "请在退货中复核此销售单。"))
            }
            guard sale.id == id, sale.canEditOrdinaryDraft else {
                throw APIError(status: 400, message: "This sale is no longer editable (\(sale.status)).")
            }
            let customer = try await CustomersAPI().get(id: sale.customerId)
            guard !Task.isCancelled, quote.isCurrent(generation), session.isCurrent(auth) else { return }
            loadedGeneration = generation
            loadedSession = session
            loadedSale = sale
            loadedCustomer = QuoteCustomer(customer: customer)

            if quote.editingSaleId == id {
                ready = true
            } else if quote.hasDraft {
                confirmingDraftReplacement = true
            } else {
                seedLoadedSale()
            }
        } catch {
            guard !Task.isCancelled, quote.isCurrent(generation), session.isCurrent(auth) else { return }
            errorMessage = i18n.t((error as? LocalizedError)?.errorDescription ?? "Could not load the sale.")
        }
    }

    private func seedLoadedSale() {
        guard let loadedSale, let loadedCustomer, let loadedGeneration, let loadedSession,
              quote.isCurrent(loadedGeneration), loadedSession.isCurrent(auth) else { return }
        quote.seed(from: loadedSale, customer: loadedCustomer)
        ready = true
    }
}

struct ServicePickerNativeView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var quote: QuoteStore

    var dismissAfterSelection = true

    var body: some View {
        AsyncContentView(load: ServicesAPI().list) { services in
            List(services) { service in
                Button {
                    quote.addLine(
                        itemType: "SERVICE",
                        itemId: service.id,
                        description: service.name,
                        unitPrice: Double(service.price) ?? 0
                    )
                    if dismissAfterSelection {
                        dismiss()
                    }
                } label: {
                    RowLine(title: service.name, subtitle: service.code, trailing: AppFormat.money(service.price))
                }
            }
            .listStyle(.plain)
        }
        .navigationTitle("Add service")
    }
}

struct SkuDetailNativeView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore

    @State private var showingPhotos = false
    @State private var refreshed: TireSku?
    @State private var needsReload = false
    @State private var reloading = false
    @State private var reloadError: String?
    private let original: TireSku
    private let initialLocation: String?

    init(sku: TireSku, initialLocation: String? = nil) {
        self.original = sku
        self.initialLocation = initialLocation
    }

    private var sku: TireSku { refreshed ?? original }

    private var stockLocation: String? { auth.localWarehouseCode ?? initialLocation }

    private var stock: [TireSkuInventory] {
        guard let stockLocation else { return sku.inventory }
        return sku.inventory.filter { $0.location == stockLocation }
    }

    private var onHand: Int {
        stock.reduce(0) { $0 + $1.qtyOnHand }
    }

    var body: some View {
        List {
            if let reloadError {
                InlineErrorText(message: reloadError)
                Button(i18n.t("common.retry")) { Task { await reload() } }
            } else if needsReload {
                ProgressView()
            }
            Section {
                RowLine(title: "\(sku.size) - \(sku.brand)", subtitle: "\(sku.model) - \(sku.sku)", trailing: sku.active ? "Active" : "Inactive")
                RowLine(title: "On hand", trailing: String(onHand))
                RowLine(title: "Retail", trailing: AppFormat.money(sku.priceRetail))
                RowLine(title: i18n.t("sku.wholesale"), trailing: sku.priceWholesale.map(AppFormat.money) ?? "—")
                RowLine(title: i18n.t("sku.fleet"), trailing: sku.priceFleet.map(AppFormat.money) ?? i18n.t("salePrice.fleetUnset"))
                if auth.canViewCost, let cost = sku.unitCost(at: stockLocation) {
                    RowLine(title: CatalogField.priceCost.title(i18n), trailing: InventoryValuation.unit(cost))
                }
            }

            SkuPurchasingSection(sku: sku).id(sku.id)

            Section("Inventory") {
                if stock.isEmpty { Text(i18n.t("inventory.noStock")).foregroundStyle(Theme.muted) }
                ForEach(stock) { item in
                    let reserved = i18n.t("inventory.reserved", ["n": item.qtyReserved])
                    let cost = auth.canViewCost ? item.unitCost.map { i18n.t("inventory.unitCost", ["cost": InventoryValuation.unit($0)]) } : nil
                    RowLine(
                        title: item.location,
                        subtitle: [reserved, cost].compactMap { $0 }.joined(separator: " · "),
                        trailing: "\(item.qtyOnHand)"
                    )
                }
            }

            Section(i18n.shop("Specifications", "规格参数")) {
                if let code = sku.itemCode?.nilIfBlank { RowLine(title: CatalogField.itemCode.title(i18n), trailing: code) }
                if let code = sku.productCode?.nilIfBlank { RowLine(title: CatalogField.productCode.title(i18n), trailing: code) }
                if auth.canViewCost, let notes = sku.notes?.nilIfBlank { Text(notes).textSelection(.enabled) }
                ForEach([CatalogField.category, .position, .segment], id: \.self) { field in
                    RowLine(title: field.title(i18n), trailing: field.value(for: sku, at: nil, attributes: [], i18n: i18n) ?? "—")
                }
                RowLine(title: "Reorder point", trailing: "\(sku.reorderPoint)")
                RowLine(title: "LI & SR", trailing: sku.loadIndex ?? "-")
                RowLine(title: "Tread depth", trailing: sku.treadDepth32 ?? "-")
                RowLine(title: "Max load", trailing: sku.maxLoadSingleLb.map(String.init) ?? "-")
                RowLine(title: "Weight", trailing: sku.weightLb ?? "-")
                RowLine(title: "Ply rating", trailing: sku.plyRating ?? "-")
            }

            Section {
                if auth.has("inventory.manage") {
                    Button { showingPhotos = true } label: {
                        Label(i18n.t("skuImages.title"), systemImage: "photo.on.rectangle")
                    }
                    NavigationLink("Edit tire") {
                        SkuFormNativeView(editing: sku, allowsCatalogCost: stockLocation == nil, onSaved: { needsReload = true })
                    }
                }
                if auth.canActOrRequest("inventory.adjust") {
                    NavigationLink("Adjust stock") {
                        AdjustStockNativeView(sku: sku, initialLocation: stockLocation, onSaved: { needsReload = true })
                    }
                }
                NavigationLink("Stock history") {
                    SkuHistoryNativeView(skuId: sku.id, location: stockLocation)
                }
                if auth.has("sales.manage") {
                    NavigationLink("Add to sale") {
                        SkuAddToQuoteView(sku: sku, stockLocation: stockLocation)
                    }
                }
            }
            .disabled(needsReload || reloading)
        }
        .navigationTitle("Tire")
        .refreshable { await reload() }
        .task(id: needsReload) { if needsReload { await reload() } }
        .sheet(isPresented: $showingPhotos) {
            SkuImagesManagementSheet(skuId: sku.id, skuLabel: sku.sku)
        }
    }

    @MainActor private func reload() async {
        guard !reloading else { return }
        let session = AppSessionIdentity(auth)
        reloading = true
        reloadError = nil
        defer { reloading = false }
        do {
            let updated = try await InventoryAPI().getSku(id: original.id, location: stockLocation)
            guard !Task.isCancelled, session.isCurrent(auth) else { return }
            refreshed = updated
            needsReload = false
        } catch {
            if !Task.isCancelled, session.isCurrent(auth) { reloadError = error.localizedDescription }
        }
    }
}

struct SkuLookupNativeView: View {
    @EnvironmentObject private var auth: AuthStore
    let idOrSku: String
    var initialLocation: String? = nil

    var body: some View {
        AsyncContentView(load: loadSku) { sku in
            SkuDetailNativeView(sku: sku, initialLocation: initialLocation)
        }
    }

    private func loadSku() async throws -> TireSku {
        try await InventoryAPI().resolveSku(idOrSku: idOrSku, location: auth.localWarehouseCode ?? initialLocation)
    }
}

struct SkuLookupEditNativeView: View {
    @EnvironmentObject private var auth: AuthStore
    let idOrSku: String

    var body: some View {
        AsyncContentView(load: loadSku) { sku in
            SkuFormNativeView(editing: sku)
        }
    }

    private func loadSku() async throws -> TireSku {
        try await InventoryAPI().resolveSku(idOrSku: idOrSku, location: auth.localWarehouseCode)
    }
}

struct SkuAddToQuoteView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var quote: QuoteStore
    @EnvironmentObject private var i18n: I18nStore
    let sku: TireSku
    var stockLocation: String? = nil

    @State private var loadingWarehouse = true
    @State private var warehouseError: String?
    @State private var validatedWarehouse: String?
    @State private var adding = false
    @State private var salePriceError: String?
    @StateObject private var priceHistory = SalePriceHistoryStore()

    private var priceRequest: SalePriceRequest {
        SalePriceRequest(customerId: quote.customer?.id, skuIds: [sku.id])
    }

    private var canAdd: Bool {
        auth.has("sales.manage") && quote.location.nilIfBlank != nil
            && (quote.pricingEnabled == false || quote.customer != nil) && !adding
            && available > 0 && !loadingWarehouse && warehouseError == nil
            && validatedWarehouse == quote.location
            && (stockLocation == nil || stockLocation == quote.location)
    }

    private var available: Int {
        guard let location = quote.location.nilIfBlank, stockLocation == nil || stockLocation == location else { return 0 }
        guard let inventory = sku.inventory.first(where: { $0.location == location }) else { return 0 }
        let quantityInSale = quote.lines.filter { $0.itemType == "SKU" && $0.itemId == sku.id }
            .reduce(0) { $0 + $1.qty }
        return max(0, inventory.qtyOnHand - inventory.qtyReserved - quantityInSale)
    }

    private var availabilityText: String {
        guard let location = quote.location.nilIfBlank else {
            return loadingWarehouse ? "Loading sale warehouse..." : "Select a sale warehouse first."
        }
        if let stockLocation, stockLocation != location {
            return i18n.shop("This tire is shown for \(stockLocation). Select it from the sale warehouse \(location).",
                             "当前轮胎来自 \(stockLocation)，请从销售仓库 \(location) 选择。")
        }
        return "\(available) available at \(location)"
    }

    var body: some View {
        VStack(spacing: Theme.Space.lg) {
            Text("\(sku.brand) \(sku.model)")
                .font(.title3)
                .fontWeight(.bold)
            Text("\(sku.size) - \(sku.sku)")
                .foregroundStyle(Theme.muted)
            Text(warehouseError ?? availabilityText)
                .font(.subheadline)
                .foregroundStyle(available > 0 && warehouseError == nil ? Theme.muted : Theme.danger)
            SalePriceHistoryStatusView(history: priceHistory, request: priceRequest)
            if let salePriceError {
                Text(salePriceError)
                    .font(.caption)
                    .foregroundStyle(Theme.danger)
            }
            Button {
                Task { await addSku() }
            } label: {
                Label(i18n.t(adding ? "salePrice.adding" : "salePrice.addStandard"), systemImage: "plus.circle")
            }
            .buttonStyle(.borderedProminent)
            .disabled(!canAdd)
            SkuSalePriceChoices(sku: sku, history: priceHistory, request: priceRequest, disabled: !canAdd) { price in
                Task { await addSku(overridePrice: price) }
            }
        }
        .padding(Theme.Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
        .task {
            await ensureSaleWarehouse()
        }
        .task(id: priceRequest) {
            await priceHistory.load(priceRequest)
        }
        .task {
            do {
                try await quote.loadPricingPolicy()
            } catch {
                salePriceError = (error as? LocalizedError)?.errorDescription ?? i18n.t("salePrice.resolveError")
            }
        }
    }

    @MainActor
    private func addSku(overridePrice: Double? = nil) async {
        guard canAdd else { return }
        if overridePrice != nil {
            do {
                let enabled = try await quote.loadPricingPolicy()
                guard !enabled || auth.has("sales.price.override"), canAdd else { return }
            } catch {
                salePriceError = (error as? LocalizedError)?.errorDescription ?? i18n.t("salePrice.resolveError")
                return
            }
        }
        adding = true
        salePriceError = nil
        defer { adding = false }
        do {
            try await quote.addSku(sku, overridePrice: overridePrice)
            dismiss()
        } catch {
            salePriceError = (error as? LocalizedError)?.errorDescription ?? i18n.t("salePrice.resolveError")
        }
    }

    @MainActor
    private func ensureSaleWarehouse() async {
        loadingWarehouse = true
        warehouseError = nil
        validatedWarehouse = nil
        defer { loadingWarehouse = false }

        do {
            let warehouses = try await WarehousesAPI().list(activeOnly: true)
            guard !warehouses.isEmpty else {
                warehouseError = "No active warehouses are available."
                return
            }
            if !warehouses.contains(where: { $0.code == quote.location }) {
                guard quote.lines.isEmpty, quote.editingSaleId == nil else {
                    warehouseError = i18n.shop("Check the warehouse on this sale first.", "请先检查销售单的仓库。")
                    return
                }
                let home = auth.localWarehouseCode ?? stockLocation ?? auth.user?.homeWarehouse?.nilIfBlank
                let selected = home.flatMap { code in warehouses.first { $0.code == code }?.code }
                    ?? warehouses.first(where: \.isDefault)?.code
                    ?? warehouses[0].code
                quote.setLocation(selected)
            }
            validatedWarehouse = quote.location
        } catch {
            warehouseError = (error as? LocalizedError)?.errorDescription ?? "Could not load warehouses."
        }
    }
}

struct SkuFormNativeView: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore

    let editing: TireSku?
    // A warehouse projection contains the site's cost, not the editable catalog value.
    var allowsCatalogCost = true
    private var canEditCost: Bool { auth.canViewCost && allowsCatalogCost && !auth.isLocal }
    var onSaved: (() -> Void)? = nil

    @State private var sku = ""
    @State private var itemCode = ""
    @State private var productCode = ""
    @State private var notes = ""
    @State private var attributes: [TireAttribute]?
    @State private var attributeError: String?
    @State private var seeded = false
    @State private var brand = ""
    @State private var model = ""
    @State private var size = ""
    @State private var category = ""
    @State private var position = ""
    @State private var segment = ""
    @State private var loadIndex = ""
    @State private var treadDepth32 = ""
    @State private var maxLoadSingleLb = ""
    @State private var weightLb = ""
    @State private var plyRating = ""
    @State private var priceRetail = ""
    @State private var priceWholesale = ""
    @State private var priceFleet = ""
    @State private var priceCost = ""
    @State private var reorderPoint = ""
    @State private var active = true
    @State private var saving = false
    @State private var errorMessage: String?

    var body: some View {
        Form {
            Section("Tire") {
                if editing != nil {
                    catalogField(.sku, $sku, required: true)
                } else {
                    let preview = SkuPreview.code(size: size, ply: plyRating, model: model, brand: brand, position: position)
                    if !preview.isEmpty {
                        Text(preview).font(.subheadline.monospaced().bold()).textSelection(.enabled)
                    }
                    Text(i18n.t("sku.autoGenerated"))
                        .font(.footnote)
                        .foregroundStyle(Theme.muted)
                }
                catalogField(.itemCode, $itemCode)
                catalogField(.productCode, $productCode)
                catalogField(.brand, $brand, required: true)
                catalogField(.model, $model, required: true)
                catalogField(.size, $size, required: true)
                if let attributes {
                    attributePicker(.category, $category, attributes)
                    attributePicker(.position, $position, attributes)
                    attributePicker(.segment, $segment, attributes)
                } else if let attributeError {
                    InlineErrorText(message: attributeError)
                    Button(i18n.t("common.retry")) { Task { await loadAttributes() } }
                } else {
                    ProgressView()
                }
                if auth.canViewCost { catalogField(.notes, $notes) }
            }

            Section(i18n.shop("Specifications", "规格参数")) {
                catalogField(.loadIndex, $loadIndex)
                catalogField(.treadDepth, $treadDepth32, keyboard: .decimalPad)
                catalogField(.maxLoad, $maxLoadSingleLb, keyboard: .numberPad)
                catalogField(.weight, $weightLb, keyboard: .decimalPad)
                catalogField(.plyRating, $plyRating)
            }

            Section("Pricing") {
                if canManagePrices {
                    standardPriceField(i18n.t("sku.retail"), text: $priceRetail)
                    standardPriceField(i18n.t("sku.wholesale"), text: $priceWholesale)
                    Text(i18n.t("sku.wholesaleHint"))
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                    standardPriceField(i18n.t("sku.fleet"), text: $priceFleet)
                    Text(i18n.t("sku.fleetHint"))
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                } else if let editing {
                    RowLine(title: i18n.t("sku.retail"), trailing: AppFormat.money(editing.priceRetail))
                    RowLine(title: i18n.t("sku.wholesale"), trailing: editing.priceWholesale.map(AppFormat.money) ?? "—")
                    RowLine(title: i18n.t("sku.fleet"), trailing: editing.priceFleet.map(AppFormat.money) ?? i18n.t("salePrice.fleetUnset"))
                } else {
                    Text(i18n.t("sku.pricingPermissionRequired"))
                        .foregroundStyle(Theme.muted)
                }
                switch StandardSkuPrice.readiness(wholesale: priceWholesale, fleet: priceFleet, retail: priceRetail) {
                case .incomplete:
                    Text(i18n.shop("Set all three prices above zero before enabling the new pricing policy.", "启用新定价政策前，请填写三个正数价格。"))
                        .font(.footnote).foregroundStyle(Theme.muted)
                case .unusualOrder:
                    Label(i18n.shop("Check the price order with an administrator. Wholesale should be below fleet, and fleet below retail.", "价格顺序不常见，请与管理员确认批发价 < 车队价 < 零售价。"), systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(Theme.warning)
                case .ready: EmptyView()
                }
                if canEditCost { catalogField(.priceCost, $priceCost, keyboard: .decimalPad) }
                catalogField(.reorderPoint, $reorderPoint, keyboard: .numberPad)
                if editing != nil {
                    Toggle("Active", isOn: $active)
                }
            }

            if !validSpecs {
                InlineErrorText(message: i18n.shop("Enter nonnegative numbers. Max load and reorder point must be whole numbers.", "请输入非负数。最大载重和补货点必须为整数。"))
            }
            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .foregroundStyle(Theme.danger)
                }
            }

            Section {
                Button(saving ? "Saving..." : editing == nil ? "Create tire" : "Save changes") {
                    Task { await save() }
                }
                .disabled(!auth.has("inventory.manage") || (editing == nil && !canManagePrices) || !isValid || saving)
            }
        }
        .navigationTitle(editing == nil ? "New tire" : "Edit tire")
        .onAppear(perform: seed)
        .task { if attributes == nil { await loadAttributes() } }
        .disabled(saving)
    }

    private func catalogField(_ field: CatalogField, _ value: Binding<String>,
                              required: Bool = false, keyboard: UIKeyboardType = .default) -> some View {
        let title = field.title(i18n) + (required ? " *" : "")
        return AdaptiveStack {
            Text(title)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
                .accessibilityHidden(true)
            TextField(title, text: value, prompt: Text("—"), axis: .vertical)
                .lineLimit(field == .notes ? 2...6 : 1...3)
                .multilineTextAlignment(textSize.isAccessibilitySize ? .leading : .trailing)
                .keyboardType(keyboard)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .frame(minWidth: 90, maxWidth: .infinity)
                .accessibilityLabel(title)
        }
    }

    private func attributePicker(_ field: CatalogField, _ value: Binding<String>, _ list: [TireAttribute]) -> some View {
        let options = list.filter { $0.kind == field.rawValue.uppercased() && $0.active }
        return Picker(field.title(i18n) + (field == .segment ? "" : " *"), selection: value) {
            Text(field == .segment ? "—" : i18n.t("common.select")).tag("")
            if !value.wrappedValue.isEmpty, !options.contains(where: { $0.value == value.wrappedValue }) {
                Text(value.wrappedValue).tag(value.wrappedValue)
            }
            ForEach(options) { option in
                Text(option.displayLabel(i18n.language)).tag(option.value)
            }
        }
    }

    @MainActor private func loadAttributes() async {
        attributeError = nil
        do { attributes = try await TireAttributesAPI().list() }
        catch { attributeError = error.localizedDescription }
    }

    private var validSpecs: Bool {
        let decimals = [treadDepth32, weightLb, priceCost].compactMap { $0.nilIfBlank }
        let integers = [maxLoadSingleLb, reorderPoint].compactMap { $0.nilIfBlank }
        return decimals.allSatisfy { Double($0).map { $0.isFinite && $0 >= 0 } == true }
            && integers.allSatisfy { Int32($0).map { $0 >= 0 } == true }
    }

    private var canManagePrices: Bool { auth.has("pricing.manage") }

    private func standardPriceField(_ title: String, text: Binding<String>) -> some View {
        LabeledContent(title) {
            TextField("0.00", text: text)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(textSize.isAccessibilitySize ? .leading : .trailing)
                .accessibilityLabel(title)
                .frame(minWidth: 90)
        }
    }

    private var isValid: Bool {
        attributes != nil && validSpecs && (editing == nil || sku.nilIfBlank != nil)
            && brand.nilIfBlank != nil && model.nilIfBlank != nil && size.nilIfBlank != nil
            && category.nilIfBlank != nil && position.nilIfBlank != nil
            && (!canManagePrices || validStandardPrices)
    }

    private var validStandardPrices: Bool {
        let retailChanged = editing.map { priceRetail != $0.priceRetail } ?? true
        let wholesaleChanged = editing.map { priceWholesale != ($0.priceWholesale ?? "") } ?? true
        let fleetChanged = editing.map { priceFleet != ($0.priceFleet ?? "") } ?? true
        return (!retailChanged || StandardSkuPrice.parse(priceRetail) != nil)
            && (!wholesaleChanged || priceWholesale.nilIfBlank == nil || StandardSkuPrice.parse(priceWholesale) != nil)
            && (!fleetChanged || priceFleet.nilIfBlank == nil || StandardSkuPrice.parse(priceFleet) != nil)
    }

    private func seed() {
        guard let editing, !seeded else { return }
        seeded = true
        itemCode = editing.itemCode ?? ""
        productCode = editing.productCode ?? ""
        notes = auth.canViewCost ? (editing.notes ?? "") : ""
        sku = editing.sku
        brand = editing.brand
        model = editing.model
        size = editing.size
        category = editing.category
        position = editing.position
        segment = editing.segment ?? ""
        loadIndex = editing.loadIndex ?? ""
        treadDepth32 = editing.treadDepth32 ?? ""
        maxLoadSingleLb = editing.maxLoadSingleLb.map(String.init) ?? ""
        weightLb = editing.weightLb ?? ""
        plyRating = editing.plyRating ?? ""
        priceRetail = editing.priceRetail
        priceWholesale = editing.priceWholesale ?? ""
        priceFleet = editing.priceFleet ?? ""
        priceCost = canEditCost ? (editing.priceCost ?? "") : ""
        reorderPoint = String(editing.reorderPoint)
        active = editing.active
    }

    @MainActor
    private func save() async {
        guard auth.has("inventory.manage") else {
            errorMessage = "You do not have permission to manage inventory."
            return
        }
        guard editing != nil || canManagePrices else {
            errorMessage = i18n.t("sku.pricingPermissionRequired")
            return
        }
        guard isValid, !saving else { return }
        saving = true
        errorMessage = nil

        do {
            if let editing {
                let updated = try await InventoryAPI().updateSku(id: editing.id, body: TireSkuPatchInput(
                    sku: sku.trimmingCharacters(in: .whitespacesAndNewlines),
                    brand: brand.trimmingCharacters(in: .whitespacesAndNewlines),
                    model: model.trimmingCharacters(in: .whitespacesAndNewlines),
                    size: size.trimmingCharacters(in: .whitespacesAndNewlines),
                    category: category,
                    position: position,
                    segment: segment.nilIfBlank,
                    loadIndex: loadIndex.nilIfBlank,
                    treadDepth32: treadDepth32.nilIfBlank.flatMap(Double.init),
                    maxLoadSingleLb: maxLoadSingleLb.nilIfBlank.flatMap(Int.init),
                    weightLb: weightLb.nilIfBlank.flatMap(Double.init),
                    plyRating: plyRating.nilIfBlank,
                    priceWholesale: canManagePrices && priceWholesale != (editing.priceWholesale ?? "") ? priceWholesale.nilIfBlank.flatMap(StandardSkuPrice.parse) : nil,
                    clearPriceWholesale: canManagePrices && priceWholesale != (editing.priceWholesale ?? "") && priceWholesale.nilIfBlank == nil,
                    priceFleet: canManagePrices && priceFleet != (editing.priceFleet ?? "") ? priceFleet.nilIfBlank.flatMap(StandardSkuPrice.parse) : nil,
                    clearPriceFleet: canManagePrices && priceFleet != (editing.priceFleet ?? "") && priceFleet.nilIfBlank == nil,
                    priceRetail: canManagePrices && priceRetail != editing.priceRetail ? StandardSkuPrice.parse(priceRetail) : nil,
                    priceCost: canEditCost && priceCost != (editing.priceCost ?? "") ? priceCost.nilIfBlank.flatMap(Double.init) : nil,
                    reorderPoint: reorderPoint.nilIfBlank.flatMap(Int.init),
                    active: active,
                    itemCode: itemCode == (editing.itemCode ?? "") ? nil : itemCode.trimmingCharacters(in: .whitespacesAndNewlines),
                    productCode: productCode == (editing.productCode ?? "") ? nil : productCode.trimmingCharacters(in: .whitespacesAndNewlines),
                    notes: !auth.canViewCost || notes == (editing.notes ?? "") ? nil : notes.trimmingCharacters(in: .whitespacesAndNewlines)
                ))
                BrowsingRecords.changed(.inventory, id: updated.id)
            } else {
                let created = try await InventoryAPI().createSku(SkuInput(
                    brand: brand.trimmingCharacters(in: .whitespacesAndNewlines),
                    model: model.trimmingCharacters(in: .whitespacesAndNewlines),
                    size: size.trimmingCharacters(in: .whitespacesAndNewlines),
                    category: category,
                    position: position,
                    segment: segment.nilIfBlank,
                    loadIndex: loadIndex.nilIfBlank,
                    treadDepth32: treadDepth32.nilIfBlank.flatMap(Double.init),
                    maxLoadSingleLb: maxLoadSingleLb.nilIfBlank.flatMap(Int.init),
                    weightLb: weightLb.nilIfBlank.flatMap(Double.init),
                    plyRating: plyRating.nilIfBlank,
                    priceRetail: StandardSkuPrice.parse(priceRetail) ?? 0,
                    priceWholesale: priceWholesale.nilIfBlank.flatMap(StandardSkuPrice.parse),
                    priceFleet: priceFleet.nilIfBlank.flatMap(StandardSkuPrice.parse),
                    priceCost: canEditCost ? priceCost.nilIfBlank.flatMap(Double.init) : nil,
                    reorderPoint: reorderPoint.nilIfBlank.flatMap(Int.init),
                    active: active,
                    itemCode: itemCode.nilIfBlank,
                    productCode: productCode.nilIfBlank,
                    notes: auth.canViewCost ? notes.nilIfBlank : nil
                ))
                BrowsingRecords.changed(.inventory, id: created.id)
            }
            onSaved?()
            dismiss()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Something went wrong."
        }

        saving = false
    }
}

extension StockAdjustmentValue {
    /// The single-item form takes a positive magnitude and a separate direction.
    static func preview(quantity: String, adding: Bool, onHand: Int) -> (delta: Int, resulting: Int)? {
        if quantity.isEmpty { return (0, onHand) }
        guard let units = Int(quantity), units > 0 else { return nil }
        let delta = adding ? units : -units
        let result = onHand.addingReportingOverflow(delta)
        return result.overflow ? nil : (delta, result.partialValue)
    }
}

struct AdjustStockNativeView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var auth: AuthStore

    let sku: TireSku
    let initialLocation: String?
    private let onSaved: (() -> Void)?

    @State private var sign = 1
    @State private var quantity = ""
    @State private var reason = "PURCHASE"
    @State private var note = ""
    @State private var warehouses: [Warehouse] = []
    @State private var location: String
    @State private var loadingWarehouses = true
    @State private var warehouseError: String?
    @State private var saving = false
    @State private var errorMessage: String?
    @State private var approvalRequestId: String?

    init(sku: TireSku, initialLocation: String? = nil, onSaved: (() -> Void)? = nil) {
        self.sku = sku
        self.initialLocation = initialLocation
        self.onSaved = onSaved
        let seedLocation = initialLocation?.nilIfBlank
            ?? sku.inventory.first(where: { $0.qtyOnHand > 0 })?.location
            ?? sku.inventory.first?.location
            ?? ""
        _location = State(initialValue: seedLocation)
    }

    private var currentInventory: TireSkuInventory? {
        sku.inventory.first { $0.location == location }
    }

    private var current: Int {
        currentInventory?.qtyOnHand ?? 0
    }

    private var reserved: Int {
        currentInventory?.qtyReserved ?? 0
    }

    private var preview: (delta: Int, resulting: Int)? {
        StockAdjustmentValue.preview(quantity: quantity, adding: sign == 1, onHand: current)
    }

    var body: some View {
        let adjustment = preview
        let validAdjustment = adjustment.map { $0.delta != 0 && $0.resulting >= reserved } ?? false
        Form {
            Section {
                RowLine(title: "\(sku.brand) \(sku.model)", subtitle: "\(sku.size) - \(sku.sku)")
                RowLine(title: "On hand", trailing: "\(current)")
                RowLine(title: "Reserved", trailing: "\(reserved)")
                if auth.canViewCost, let cost = currentInventory?.unitCost {
                    RowLine(title: "Unit cost", trailing: InventoryValuation.unit(cost))
                }
                RowLine(title: "Change", trailing: adjustment.map { $0.delta > 0 ? "+\($0.delta)" : "\($0.delta)" } ?? "—")
                RowLine(title: "Resulting", trailing: adjustment.map { String($0.resulting) } ?? "—")
                if adjustment == nil {
                    Text("Enter a valid positive whole quantity.")
                        .font(.footnote)
                        .foregroundStyle(Theme.danger)
                } else if let adjustment, adjustment.resulting < reserved {
                    Text("\(reserved) reserved units must remain at this warehouse.")
                        .font(.footnote)
                        .foregroundStyle(Theme.danger)
                }
            }

            Section("Warehouse") {
                if loadingWarehouses {
                    HStack(spacing: Theme.Space.sm) {
                        ProgressView()
                        Text("Loading warehouses...")
                            .foregroundStyle(Theme.muted)
                    }
                } else if warehouses.isEmpty {
                    Text(warehouseError ?? "No active warehouses are available.")
                        .foregroundStyle(Theme.danger)
                } else {
                    FormOptionPicker(title: "Location", selection: $location, options: warehouses, id: \.code) {
                        "\($0.code) — \($0.name)"
                    }
                }
            }

            Section("Adjustment") {
                Picker("Direction", selection: $sign) {
                    Text("Add").tag(1)
                    Text("Remove").tag(-1)
                }
                .adaptivePickerStyle()

                TextField("Quantity", text: $quantity)
                    .keyboardType(.numberPad)

                Picker("Reason", selection: $reason) {
                    Text("Purchase").tag("PURCHASE")
                    Text("Adjustment").tag("ADJUSTMENT")
                    Text("Return").tag("RETURN")
                }

                TextField("Note", text: $note, axis: .vertical)
            }

            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .foregroundStyle(Theme.danger)
                }
            }

            Section {
                Button(saving ? "Applying..." : "Apply") {
                    Task { await apply() }
                }
                .disabled(
                    !validAdjustment
                        || !warehouses.contains(where: { $0.code == location })
                        || !auth.canActOrRequest("inventory.adjust")
                        || saving
                )
            }
        }
        .navigationTitle("Adjust stock")
        .task {
            await loadWarehouses()
        }
        .alert(
            "Approval requested",
            isPresented: Binding(
                get: { approvalRequestId != nil },
                set: { if !$0 { approvalRequestId = nil } }
            )
        ) {
            Button("Done") {
                dismiss()
            }
        } message: {
            Text("Stock was not changed yet. Request \(approvalRequestId ?? "") is waiting for approval.")
        }
    }

    @MainActor
    private func apply() async {
        guard !saving, !auth.isLocal || auth.localWarehouseCode == location else { return }
        guard auth.canActOrRequest("inventory.adjust") else {
            errorMessage = "You do not have permission to adjust inventory."
            return
        }
        saving = true
        errorMessage = nil

        do {
            guard let location = location.nilIfBlank else {
                throw APIError(status: 0, message: "Select a warehouse first.")
            }
            guard warehouses.contains(where: { $0.code == location }) else {
                throw APIError(status: 0, message: "Select an active warehouse first.")
            }
            guard let adjustment = preview, adjustment.delta != 0 else {
                throw APIError(status: 0, message: "Enter a valid positive whole quantity.")
            }
            guard adjustment.resulting >= reserved else {
                throw APIError(status: 0, message: "Reserved units cannot be removed.")
            }
            let result = try await InventoryAPI().adjust(
                id: sku.id,
                delta: adjustment.delta,
                reason: reason,
                location: location,
                note: note.nilIfBlank
            )
            switch result {
            case .immediate:
                BrowsingRecords.changed(.inventory, id: sku.id)
                onSaved?()
                dismiss()
            case .approval(let request):
                approvalRequestId = request.id
            }
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Something went wrong."
        }

        saving = false
    }

    @MainActor
    private func loadWarehouses() async {
        loadingWarehouses = true
        warehouseError = nil
        defer { loadingWarehouses = false }

        do {
            let active = try await WarehousesAPI().list(activeOnly: true)
            guard !Task.isCancelled else { return }
            warehouses = active.filter { warehouse in
                (!auth.isLocal || auth.localWarehouseCode == warehouse.code)
                    && (initialLocation == nil || initialLocation == warehouse.code)
            }
            if !warehouses.contains(where: { $0.code == location }) {
                location = initialLocation.flatMap { preferred in
                    warehouses.first { $0.code == preferred }?.code
                } ?? sku.inventory.first(where: { inventory in
                    inventory.qtyOnHand > 0 && warehouses.contains { $0.code == inventory.location }
                })?.location
                    ?? warehouses.first(where: \.isDefault)?.code
                    ?? warehouses.first?.code
                    ?? ""
            }
        } catch {
            warehouses = []
            warehouseError = (error as? LocalizedError)?.errorDescription ?? "Could not load warehouses."
        }
    }
}

struct AdjustStockLookupNativeView: View {
    @EnvironmentObject private var auth: AuthStore
    let idOrSku: String

    var body: some View {
        AsyncContentView(load: loadSku) { sku in
            AdjustStockNativeView(sku: sku)
        }
    }

    private func loadSku() async throws -> TireSku {
        try await InventoryAPI().resolveSku(idOrSku: idOrSku, location: auth.localWarehouseCode)
    }
}

struct TapToPayLaunchAnnouncementView: View {
    let canManageSettings: Bool
    let onDone: () -> Void

    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.verticalSizeClass) private var height
    private var scrollActions: Bool { textSize.isAccessibilitySize || height == .compact }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.xl) {
                    VStack(alignment: .leading, spacing: Theme.Space.md) {
                        Image(systemName: "wave.3.right.circle.fill")
                            .font(.largeTitle.weight(.semibold))
                            .imageScale(.large)
                            .foregroundStyle(Theme.primary)

                        Text("Tap to Pay on iPhone is available for checkout")
                            .font(.largeTitle)
                            .fontWeight(.bold)
                            .foregroundStyle(Theme.text)

                        Text("On an eligible iPhone, Tire Force US can accept Apple Pay, contactless cards, and other contactless digital wallets directly from an invoice checkout.")
                            .font(.body)
                            .foregroundStyle(Theme.muted)
                    }

                    VStack(alignment: .leading, spacing: Theme.Space.sm) {
                        ProximityReaderDiscoveryButton(title: "Show Apple Tap to Pay guide")
                        Text("This opens Apple's merchant education for how customers should tap cards and devices on iPhone.")
                            .font(.caption)
                            .foregroundStyle(Theme.muted)
                    }

                    VStack(alignment: .leading, spacing: Theme.Space.md) {
                        TapToPayInfoRow(
                            title: "Use it at invoice checkout",
                            detail: "Open an unpaid invoice, choose Tap to Pay on iPhone, confirm your identity, then ask the customer to hold their card or device near the top of the iPhone.",
                            systemImage: "iphone.gen3"
                        )
                        TapToPayInfoRow(
                            title: "Keep a fallback ready",
                            detail: "If the iPhone, account, or network is not ready, use Card / manual payment from the same invoice.",
                            systemImage: "creditcard"
                        )
                        TapToPayInfoRow(
                            title: "Offer a receipt",
                            detail: "After payment, offer to email the invoice or receipt from the success screen or invoice detail.",
                            systemImage: "envelope"
                        )

                        if canManageSettings {
                            TapToPayInfoRow(
                                title: "Admin setup only",
                                detail: "If Stripe or Apple asks to enable Tap to Pay on iPhone or accept terms, an authorized admin should complete that step.",
                                systemImage: "person.badge.shield.checkmark"
                            )
                        }
                    }
                }
                .padding(Theme.Space.xl)
                if scrollActions { acknowledgment }
            }
            .background(Theme.background)
            .safeAreaInset(edge: .bottom) {
                if !scrollActions { acknowledgment }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close", action: onDone)
                }
            }
        }
    }

    private var acknowledgment: some View {
        VStack(spacing: Theme.Space.sm) {
            PrimaryButton(title: "I understand", action: onDone)
            Text("This message appears once for payment-enabled users.")
                .font(.caption)
                .foregroundStyle(Theme.muted)
        }
        .padding(Theme.Space.lg)
        .background(.ultraThinMaterial)
    }
}

struct TapToPayEducationView: View {
    @EnvironmentObject private var auth: AuthStore
    @AppStorage("ttpoiAdminSetupReviewed.v1") private var adminSetupReviewed = false

    private var canCollect: Bool { !auth.isLocal && auth.has("payments.collect") }
    private var canManageSettings: Bool { auth.has("settings.manage") }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: Theme.Space.md) {
                    Image(systemName: "wave.3.right.circle.fill")
                        .font(.largeTitle.weight(.semibold))
                        .imageScale(.large)
                        .foregroundStyle(Theme.primary)

                    Text("Tap to Pay on iPhone")
                        .font(.title2)
                        .fontWeight(.bold)

                    Text("Use an eligible iPhone to accept Apple Pay, contactless cards, and other contactless digital wallets from unpaid invoices.")
                        .foregroundStyle(Theme.muted)
                }
                .padding(.vertical, Theme.Space.sm)
            }

            Section {
                RowLine(title: "Signed-in role", trailing: auth.user?.roleName ?? "Unknown")
                TapToPayInfoRow(
                    title: canCollect ? "Payment access is enabled" : "Payment access is not enabled",
                    detail: canCollect
                        ? "This account can start Tap to Pay on iPhone checkout when the device and Stripe account are eligible."
                        : "Ask an admin to grant payment collection access before using Tap to Pay on iPhone.",
                    systemImage: canCollect ? "checkmark.seal.fill" : "lock.fill",
                    tint: canCollect ? Theme.success : Theme.danger
                )

                if canManageSettings {
                    Toggle("Admin reviewed setup guidance", isOn: $adminSetupReviewed)
                } else {
                    Text("If setup prompts or terms appear, ask an authorized admin to complete them.")
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                }
            } header: {
                Text("Setup status")
            } footer: {
                Text("Stripe or Apple setup prompts should be completed by an authorized admin, not by a cashier account.")
            }

            Section("Apple Merchant Education") {
                ProximityReaderDiscoveryButton(title: "Show Apple Tap to Pay guide")
                TapToPayInfoRow(
                    title: "Customer tap guidance",
                    detail: "Use Apple's guide to show where the customer should hold a contactless card, iPhone, Apple Watch, or other NFC wallet during checkout.",
                    systemImage: "iphone.radiowaves.left.and.right"
                )
                TapToPayInfoRow(
                    title: "Record this for review",
                    detail: "Open this guide before checkout in the App Review screen recording so merchant education is visible.",
                    systemImage: "video"
                )
            }

            Section("New User Flow") {
                TapToPayInfoRow(
                    title: "Before the first payment",
                    detail: "Show the user this guide, explain compatible iPhone requirements, and keep Card / manual payment available as fallback.",
                    systemImage: "1.circle"
                )
                TapToPayInfoRow(
                    title: "First checkout",
                    detail: "The app checks device support, initializes the reader, and shows any reader setup progress before collecting payment.",
                    systemImage: "2.circle"
                )
                TapToPayInfoRow(
                    title: "After payment",
                    detail: "Confirm the captured payment and offer to send the invoice or receipt to the customer.",
                    systemImage: "3.circle"
                )
            }

            Section("Checkout Flow") {
                TapToPayInfoRow(
                    title: "Start from an unpaid invoice",
                    detail: "Choose Tap to Pay on iPhone from the invoice actions. The amount, balance, surcharge, and payment intent stay visible before charging.",
                    systemImage: "doc.text"
                )
                TapToPayInfoRow(
                    title: "Customer-present collection",
                    detail: "When prompted, ask the customer to hold their contactless card or device near the top of the iPhone until the reader confirms the result.",
                    systemImage: "person.crop.circle.badge.checkmark"
                )
                TapToPayInfoRow(
                    title: "Fallback path",
                    detail: "If Tap to Pay on iPhone is not available, return to the invoice and use Card / manual payment.",
                    systemImage: "arrow.uturn.backward.circle"
                )
            }

            Section("Apple Review Evidence") {
                TapToPayInfoRow(
                    title: "Record these flows",
                    detail: "New user education, existing user returning to checkout, and the full checkout path from invoice to receipt offer.",
                    systemImage: "video"
                )
                TapToPayInfoRow(
                    title: "Show unsupported handling",
                    detail: "If a device is not eligible, the checkout screen explains the issue and keeps the fallback payment path available.",
                    systemImage: "exclamationmark.triangle"
                )
            }
        }
        .navigationTitle("Tap to Pay on iPhone")
    }
}

private struct TapToPayInfoRow: View {
    let title: String
    let detail: String
    let systemImage: String
    var tint = Theme.primary

    var body: some View {
        AdaptiveStack(alignment: .top, spacing: Theme.Space.md) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(tint)
                .frame(minWidth: 28)

            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(title)
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.text)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
            }
        }
        .padding(.vertical, Theme.Space.xs)
    }
}

private struct ProximityReaderDiscoveryButton: View {
    let title: String

    @EnvironmentObject private var presentationContext: ScenePresentationContext
    @State private var presenting = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Button {
                Task { await presentAppleGuide() }
            } label: {
                HStack {
                    Label(presenting ? "Opening Apple guide..." : title, systemImage: "questionmark.circle")
                    if presenting {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(presenting)

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(Theme.danger)
            }
        }
    }

    @MainActor
    private func presentAppleGuide() async {
        guard #available(iOS 18.0, *) else {
            errorMessage = "Apple's in-app Tap to Pay guide requires iOS 18 or later. Use the checklist below on this device."
            return
        }

        presenting = true
        defer { presenting = false }

        do {
            let discovery = ProximityReaderDiscovery()
            let content = try await discovery.content(for: .payment(.howToTap))
            guard let viewController = presentationContext.topViewController else {
                throw APIError(status: 0, message: "Could not open the Apple guide from this screen.")
            }
            try await discovery.presentContent(content, from: viewController)
            errorMessage = nil
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not open the Apple guide."
        }
    }
}

enum TapToPayOutcomeStatus: Equatable {
    case approved
    case declined
    case timedOut
    case failed

    var title: String {
        switch self {
        case .approved: return "Approved"
        case .declined: return "Declined"
        case .timedOut: return "Timed out"
        case .failed: return "Not completed"
        }
    }

    var systemImage: String {
        switch self {
        case .approved: return "checkmark.circle.fill"
        case .declined: return "xmark.octagon.fill"
        case .timedOut: return "clock.badge.exclamationmark.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .approved: return Theme.success
        case .declined, .timedOut, .failed: return Theme.danger
        }
    }
}

struct TapToPayOutcome: Equatable {
    let status: TapToPayOutcomeStatus
    let detail: String
    let amount: Double
    let invoiceId: String
    let paymentIntentId: String
    let happenedAt: Date

    func isSuperseded(by intent: TerminalIntent, invoiceId: String, recordedPaymentIntentId: String?) -> Bool {
        status == .approved && self.invoiceId == invoiceId
            && recordedPaymentIntentId == paymentIntentId
            && intent.paymentIntentId != paymentIntentId
            && intent.balance > 0 && intent.amount > 0
            && intent.clientSecret?.nilIfBlank != nil
    }
}

struct TapToPayChargeContext: Equatable {
    let invoiceId: String
    let baselineIntentId: String

    func accepts(invoiceId: String, baselineIntentId: String) -> Bool {
        self.invoiceId == invoiceId && self.baselineIntentId == baselineIntentId
    }
}

private struct TapToPayReceiptShare: Identifiable {
    let text: String
    let id = UUID()
}

private struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

/// A preflight belongs to one applied amount. Editing or choosing the full
/// balance invalidates both its eventual response and its charge authorization.
struct TapToPayChargeSelection {
    struct Request: Equatable {
        fileprivate let id = UUID()
        let grossAmount: Double
    }

    struct Authorization: Equatable {
        let grossAmount: Double
        let usesFullBalanceIntent: Bool

        func acceptsIntentAmount(_ amount: Double) -> Bool {
            amount.isFinite && abs(amount - grossAmount) < 0.005
        }
    }

    private(set) var amountText = ""
    private(set) var isFullBalance = true
    private(set) var preflight: ChargePreflight?
    private(set) var acknowledgedWarnings = false
    private(set) var errorMessage: String?
    private var request: Request?

    mutating func editAmount(_ text: String) {
        amountText = text
        isFullBalance = text.nilIfBlank == nil
        invalidatePreflight()
    }

    mutating func useFullBalance() {
        editAmount("")
    }

    mutating func beginPreflight(grossAmount: Double) -> Request {
        invalidatePreflight()
        isFullBalance = false
        let next = Request(grossAmount: grossAmount)
        request = next
        return next
    }

    mutating func completePreflight(_ result: ChargePreflight, for request: Request) {
        guard self.request == request else { return }
        self.request = nil
        guard result.amount.isFinite, abs(result.amount - request.grossAmount) < 0.005 else {
            errorMessage = "The quoted amount changed. Apply this amount again before charging."
            return
        }
        preflight = result
    }

    mutating func failPreflight(_ message: String, for request: Request) {
        guard self.request == request else { return }
        self.request = nil
        errorMessage = message
    }

    mutating func acknowledgeWarnings() {
        guard preflight != nil else { return }
        acknowledgedWarnings = true
    }

    func authorization(fullBalanceAmount: Double) -> Authorization? {
        guard fullBalanceAmount.isFinite, fullBalanceAmount > 0 else { return nil }
        if isFullBalance {
            return Authorization(grossAmount: fullBalanceAmount, usesFullBalanceIntent: true)
        }
        guard let preflight, preflight.amount > 0,
              preflight.amount <= fullBalanceAmount + 0.005,
              preflight.warnings.isEmpty || acknowledgedWarnings else { return nil }
        return Authorization(grossAmount: preflight.amount, usesFullBalanceIntent: false)
    }

    func displayedAmount(fullBalanceAmount: Double) -> Double {
        if isFullBalance { return fullBalanceAmount }
        return preflight?.amount ?? request?.grossAmount ?? AppFormat.parseAmount(amountText) ?? 0
    }

    private mutating func invalidatePreflight() {
        request = nil
        preflight = nil
        acknowledgedWarnings = false
        errorMessage = nil
    }
}

struct TapToPayNativeView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.verticalSizeClass) private var height
    @EnvironmentObject private var auth: AuthStore
    @ObservedObject private var terminal = TapToPayTerminalController.shared
    @State private var emailInvoice: SaleInvoice?
    @State private var receiptShare: TapToPayReceiptShare?
    @State private var chargeSelection = TapToPayChargeSelection()
    @State private var splitMessage: String?
    @State private var charging = false
    @State private var balanceReload = 0

    let invoiceId: String
    let amount: Double
    let saleId: String?
    let saleRef: String?
    let customerName: String?

    private var canCollect: Bool { !auth.isLocal && auth.has("payments.collect") }
    private var invoiceOutcome: TapToPayOutcome? { terminal.outcome(for: invoiceId) }
    private var invoiceSucceeded: Bool { terminal.succeeded(for: invoiceId) }
    private var invoiceIsProcessing: Bool { terminal.isProcessing(invoiceId: invoiceId) }
    private var preflight: ChargePreflight? { chargeSelection.preflight }
    private var hasWarnings: Bool { (preflight?.warnings.isEmpty ?? true) == false }
    private var scrollActions: Bool { textSize.isAccessibilitySize || height == .compact }

    var body: some View {
        AsyncContentView(load: loadIntent) { intent in
            List {
                Section("Payment") {
                    RowLine(title: "Invoice", trailing: invoiceId)
                    if let saleRef = saleRef?.nilIfBlank {
                        RowLine(title: "Sale", trailing: saleRef)
                    } else if let saleId = saleId?.nilIfBlank {
                        RowLine(title: "Sale", trailing: saleId)
                    }
                    if let customerName = customerName?.nilIfBlank {
                        RowLine(title: "Customer", trailing: customerName)
                    }
                    RowLine(title: "Invoice balance", trailing: AppFormat.money(intent.balance))
                    if let preflight {
                        RowLine(title: "Card fee", trailing: AppFormat.money(preflight.surcharge))
                    } else if chargeSelection.isFullBalance {
                        RowLine(title: "Card fee", trailing: AppFormat.money(intent.surcharge))
                    }
                    RowLine(title: "Customer pays", trailing: AppFormat.money(chargeAmount(intent)))
                }

                splitSection(intent: intent)

                if !invoiceSucceeded && !terminal.isPrepared(invoiceId: invoiceId, baselineIntentId: intent.paymentIntentId) {
                    Section {
                        Button("Refresh invoice balance") {
                            chargeSelection.useFullBalance()
                            balanceReload += 1
                        }
                        .disabled(terminal.isBusy)
                        Text("Refresh the balance before starting another payment from this screen.")
                            .font(.caption)
                            .foregroundStyle(Theme.muted)
                    }
                }

                Section("Before charging") {
                    ProximityReaderDiscoveryButton(title: "Show Apple Tap to Pay guide")

                    if !canCollect {
                        TapToPayInfoRow(
                            title: "Payment permission required",
                            detail: "This account cannot take payments. Ask an admin to grant payment collection access.",
                            systemImage: "lock.fill",
                            tint: Theme.danger
                        )
                    }

                    TapToPayInfoRow(
                        title: "Fallback available",
                        detail: "If this iPhone, account, or network cannot use Tap to Pay on iPhone, return to the invoice and choose Card / manual payment.",
                        systemImage: "creditcard"
                    )
                }

                Section("Transaction outcome") {
                    if let outcome = invoiceOutcome {
                        TapToPayOutcomeView(outcome: outcome)
                    } else if invoiceIsProcessing {
                        TapToPayInfoRow(
                            title: "Processing",
                            detail: "Keep this screen open until the transaction is approved, declined, or timed out.",
                            systemImage: "hourglass",
                            tint: Theme.primary
                        )
                    } else {
                        TapToPayInfoRow(
                            title: "Ready",
                            detail: "No transaction has been processed yet.",
                            systemImage: "circle",
                            tint: Theme.muted
                        )
                    }
                }

                Section("Terminal") {
                    RowLine(title: "Payment intent", subtitle: intent.paymentIntentId)
                    RowLine(title: "Reader", subtitle: intent.readerId ?? "-", trailing: intent.readerStatus)
                }

                Section("Status") {
                    AdaptiveStack(alignment: .top, spacing: Theme.Space.md) {
                        if invoiceIsProcessing {
                            ProgressView()
                        } else {
                            Image(systemName: invoiceSucceeded ? "checkmark.circle.fill" : "iphone.gen3")
                                .foregroundStyle(invoiceSucceeded ? Theme.success : Theme.primary)
                        }

                        VStack(alignment: .leading, spacing: Theme.Space.xs) {
                            Text(terminal.statusMessage(for: invoiceId))
                                .foregroundStyle(Theme.text)
                            if let readerMessage = terminal.readerMessage(for: invoiceId) {
                                Text(readerMessage)
                                    .font(.caption)
                                    .foregroundStyle(Theme.muted)
                            }
                        }
                    }

                    RowLine(title: "Connection", trailing: terminal.connectionStatusText)
                    RowLine(title: "Payment", trailing: terminal.paymentStatusText)

                    if let readerName = terminal.readerName {
                        RowLine(title: "Connected reader", subtitle: readerName)
                    }

                    if let intentStatus = terminal.paymentIntentStatusText {
                        RowLine(title: "Intent status", trailing: intentStatus)
                    }
                }

                if terminal.isCurrent(invoiceId: invoiceId), let updateProgress = terminal.updateProgress {
                    Section("Reader setup") {
                        ProgressView(value: updateProgress)
                        Text("\(Int(updateProgress * 100))%")
                            .font(.caption)
                            .foregroundStyle(Theme.muted)
                    }
                }

                if let errorMessage = terminal.errorMessage(for: invoiceId) {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(Theme.danger)
                    }
                }

                if let outcome = invoiceOutcome {
                    Section(outcome.status == .approved ? "Receipt" : "Transaction Result") {
                        TapToPayInfoRow(
                            title: outcome.status == .approved ? "Send a digital receipt" : "Share the result privately",
                            detail: outcome.status == .approved
                                ? "Send the receipt by email, or use the private share sheet for Messages, Mail, AirDrop, or other approved destinations."
                                : "If the customer wants confirmation, use the private share sheet to send the declined or timed-out result by Messages, Mail, AirDrop, or another approved destination.",
                            systemImage: "square.and.arrow.up",
                            tint: outcome.status == .approved ? Theme.success : Theme.primary
                        )

                        if outcome.status == .approved {
                            Button {
                                emailInvoice = SaleInvoice(
                                    id: invoiceId,
                                    ref: nil,
                                    amountDue: "0.00",
                                    paidTotal: String(format: "%.2f", outcome.amount)
                                )
                            } label: {
                                Label("Email invoice / receipt", systemImage: "envelope")
                            }
                        }

                        Button {
                            receiptShare = TapToPayReceiptShare(text: shareText(for: outcome))
                        } label: {
                            Label("Share digital receipt / result", systemImage: "square.and.arrow.up")
                        }
                    }
                }
                if scrollActions {
                    Section {
                        chargeBar(intent: intent)
                            .buttonStyle(.plain)
                            .listRowInsets(EdgeInsets())
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) {
                if !scrollActions {
                    chargeBar(intent: intent)
                } else if invoiceIsProcessing {
                    cancelPayment
                        .padding(Theme.Space.sm)
                        .frame(maxWidth: .infinity)
                        .background(.ultraThinMaterial)
                }
            }
        }
        .id(balanceReload)
        .navigationTitle("Tap to Pay on iPhone")
        .navigationBarBackButtonHidden(invoiceIsProcessing)
        .onAppear {
            terminal.prepare(invoiceId: invoiceId)
        }
        .onDisappear {
            if invoiceIsProcessing {
                terminal.cancelActiveCharge(invoiceId: invoiceId)
            }
        }
        .sheet(item: $emailInvoice) { invoice in
            InvoiceEmailView(invoice: invoice)
        }
        .sheet(item: $receiptShare) { share in
            ActivityShareSheet(items: [share.text])
        }
    }

    @MainActor
    private func loadIntent() async throws -> TerminalIntent {
        // This intent always represents the full balance, including on refresh.
        // Split intents are minted only from a reviewed authorization at charge time.
        let approved = terminal.latestApproval(for: invoiceId)
        if let approved {
            let payments = try await PaymentsAPI().invoicePayments(invoiceId: invoiceId)
            guard payments.contains(where: { $0.externalId == approved.paymentIntentId }) else {
                throw APIError(status: 0, message: "The previous payment is still being recorded. Retry shortly to collect the remaining balance.")
            }
        }
        let intent = try await PaymentsAPI().terminalIntent(invoiceId: invoiceId)
        try Task.checkCancellation()
        terminal.prepare(invoiceId: invoiceId, intent: intent, recordedPaymentIntentId: approved?.paymentIntentId)
        return intent
    }

    private func splitSection(intent: TerminalIntent) -> some View {
        let ceiling = intent.amount

        return Section("Amount charged to the card") {
            TextField("Amount", text: Binding(
                get: { chargeSelection.amountText },
                set: {
                    chargeSelection.editAmount($0)
                    splitMessage = nil
                }
            ))
                .keyboardType(.decimalPad)
            Button("Charge the full balance") {
                chargeSelection.useFullBalance()
                splitMessage = nil
            }
            Button("Apply this amount") {
                let value = AppFormat.parseAmount(chargeSelection.amountText)
                guard let value, value > 0, value <= ceiling + 0.005 else {
                    splitMessage = "More than \(AppFormat.money(ceiling)) (balance plus card fee) can't be charged to the card."
                    return
                }
                splitMessage = nil
                let request = chargeSelection.beginPreflight(grossAmount: (value * 100).rounded() / 100)
                Task { await checkPreflight(request) }
            }
            Text("Leave blank for the full balance. The amount includes the card fee. Up to \(AppFormat.money(ceiling)).")
                .font(.caption)
                .foregroundStyle(Theme.muted)
            if let splitMessage = splitMessage ?? chargeSelection.errorMessage {
                Text(splitMessage)
                    .font(.caption)
                    .foregroundStyle(Theme.danger)
            }

            if let preflight {
                RowLine(title: "Charged to the card", trailing: AppFormat.money(preflight.amount))
                RowLine(title: "Applied to invoice", trailing: AppFormat.money(preflight.applied))
                if preflight.surcharge > 0 {
                    RowLine(title: "Card fee", trailing: AppFormat.money(preflight.surcharge))
                }
                if preflight.isPartial {
                    RowLine(title: "Balance left open", trailing: AppFormat.money(preflight.remaining))
                    if let remainingGross = preflight.remainingGross {
                        RowLine(title: "Next full card charge", trailing: AppFormat.money(remainingGross))
                    }
                }
            }

            if hasWarnings {
                ForEach(preflight?.warnings ?? [], id: \.code) { warning in
                    Label(warning.message, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.danger)
                }
                Button(chargeSelection.acknowledgedWarnings ? "Warnings acknowledged" : "Acknowledge warnings") {
                    chargeSelection.acknowledgeWarnings()
                }
                .disabled(chargeSelection.acknowledgedWarnings)
            }
        }
        .disabled(charging || invoiceIsProcessing)
    }

    @MainActor
    private func checkPreflight(_ request: TapToPayChargeSelection.Request) async {
        do {
            let result = try await PaymentsAPI().chargePreflight(
                invoiceId: invoiceId,
                processor: .terminal,
                grossAmount: request.grossAmount
            )
            chargeSelection.completePreflight(result, for: request)
        } catch {
            chargeSelection.failPreflight(
                (error as? LocalizedError)?.errorDescription ?? "Could not check this amount.",
                for: request
            )
        }
    }

    private var cancelPayment: some View {
        Button("Cancel payment", role: .destructive) {
            terminal.cancelActiveCharge(invoiceId: invoiceId)
        }
        .frame(minHeight: 44)
    }

    private func chargeBar(intent: TerminalIntent) -> some View {
        VStack(spacing: Theme.Space.sm) {
            if invoiceSucceeded {
                PrimaryButton(title: "Done") {
                    dismiss()
                }
            } else {
                Button {
                    Task { await chargeWithIntent(intent: intent) }
                } label: {
                    HStack {
                        if invoiceIsProcessing || charging {
                            ProgressView()
                                .tint(Theme.primaryText)
                        }
                        Text(invoiceIsProcessing ? "Processing..." : "Charge \(AppFormat.money(chargeAmount(intent)))")
                            .fontWeight(.semibold)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(canCharge(intent) ? Theme.primary : Theme.border)
                    .foregroundStyle(canCharge(intent) ? Theme.primaryText : Theme.muted)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
                }
                .disabled(!canCharge(intent) || charging)

                if invoiceIsProcessing && !scrollActions { cancelPayment }
            }
        }
        .padding(.horizontal, Theme.Space.lg)
        .padding(.vertical, Theme.Space.md)
        .background(.ultraThinMaterial)
    }

    private func canCharge(_ intent: TerminalIntent) -> Bool {
        guard canCollect && terminal.canCharge(invoiceId: invoiceId, intent: intent) else { return false }
        return chargeSelection.authorization(fullBalanceAmount: intent.amount) != nil
    }

    /// The amount the charge button should show. Once a preflight has confirmed
    /// a split, that quote's gross (applied + surcharge) is what the customer
    /// pays; otherwise the loaded intent's amount, which is already gross.
    private func chargeAmount(_ intent: TerminalIntent) -> Double {
        chargeSelection.displayedAmount(fullBalanceAmount: intent.amount)
    }

    /// Starts the terminal charge. For a plain full-balance charge the already-
    /// loaded intent is reused; a split amount creates a fresh intent at charge
    /// time (so adjusting a split doesn't orphan a PaymentIntent per apply).
    @MainActor
    private func chargeWithIntent(intent: TerminalIntent) async {
        guard !charging, canCharge(intent),
              let authorization = chargeSelection.authorization(fullBalanceAmount: intent.amount) else { return }
        charging = true
        splitMessage = nil
        defer { charging = false }
        do {
            let chargeIntent: TerminalIntent
            if authorization.usesFullBalanceIntent {
                chargeIntent = intent
            } else {
                chargeIntent = try await PaymentsAPI().terminalIntent(
                    invoiceId: invoiceId,
                    grossAmount: authorization.grossAmount
                )
            }
            guard chargeIntent.clientSecret?.nilIfBlank != nil, chargeIntent.amount > 0 else {
                splitMessage = "The server did not return a chargeable payment intent."
                return
            }
            guard authorization.acceptsIntentAmount(chargeIntent.amount) else {
                chargeSelection.editAmount(chargeSelection.amountText)
                splitMessage = "The charge amount changed. Apply this amount again before charging."
                return
            }
            terminal.startCharge(invoiceId: invoiceId, intent: chargeIntent, baselineIntentId: intent.paymentIntentId)
        } catch {
            splitMessage = (error as? LocalizedError)?.errorDescription ?? "Could not start the charge."
        }
    }

    private func shareText(for outcome: TapToPayOutcome) -> String {
        let saleText = saleRef?.nilIfBlank.map { "\nSale: \($0)" } ?? ""
        let customerText = customerName?.nilIfBlank.map { "\nCustomer: \($0)" } ?? ""
        return """
        Tire Force US Tap to Pay on iPhone
        Result: \(outcome.status.title)
        Amount: \(AppFormat.money(outcome.amount))
        Invoice: \(outcome.invoiceId)\(saleText)\(customerText)
        Payment intent: \(outcome.paymentIntentId)
        Time: \(AppFormat.dateTime(outcome.happenedAt))
        Note: \(outcome.detail)
        """
    }
}

private struct TapToPayOutcomeView: View {
    let outcome: TapToPayOutcome

    var body: some View {
        AdaptiveStack(alignment: .top, spacing: Theme.Space.md) {
            Image(systemName: outcome.status.systemImage)
                .font(.title2)
                .foregroundStyle(outcome.status.tint)
                .frame(minWidth: 32)

            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(outcome.status.title)
                    .font(.title3)
                    .fontWeight(.bold)
                    .foregroundStyle(outcome.status.tint)
                Text(outcome.detail)
                    .font(.subheadline)
                    .foregroundStyle(Theme.text)
                Text("Amount \(AppFormat.money(outcome.amount))")
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
            }
        }
        .padding(.vertical, Theme.Space.sm)
    }
}

final class TapToPayTerminalController: NSObject, ObservableObject {
    static let shared = TapToPayTerminalController()

    @Published private(set) var isBusy = false
    @Published private(set) var succeeded = false
    @Published private(set) var statusMessage = "Reader ready. Tap Charge, then have the customer hold their card to the phone."
    @Published private(set) var readerMessage: String?
    @Published private(set) var errorMessage: String?
    @Published private(set) var outcome: TapToPayOutcome?
    @Published private(set) var readerName: String?
    @Published private(set) var connectionStatusText = "Not connected"
    @Published private(set) var paymentStatusText = "Not ready"
    @Published private(set) var paymentIntentStatusText: String?
    @Published private(set) var updateProgress: Double?
    @Published private var invoiceOutcomes: [String: TapToPayOutcome] = [:]

    private var invoiceApprovals: [String: TapToPayOutcome] = [:]
    private var currentInvoiceId: String?
    @Published private var chargeContext: TapToPayChargeContext?
    private var pendingPreparation: (invoiceId: String, intent: TerminalIntent?, recordedPaymentIntentId: String?)?
    private var resetWhenIdle = false
    private var lastLocationId: String?
    private var paymentsAPI = PaymentsAPI()
    private var chargeTask: Task<Void, Never>?
    private var activePaymentCancelable: Cancelable?

    private override init() {
        super.init()
    }

    @MainActor
    func prepare(invoiceId: String, intent: TerminalIntent? = nil, recordedPaymentIntentId: String? = nil) {
        if currentInvoiceId == invoiceId && (isBusy || intent == nil) { return }
        if isBusy {
            pendingPreparation = (invoiceId, intent, recordedPaymentIntentId)
            return
        }
        activate(invoiceId: invoiceId, intent: intent, recordedPaymentIntentId: recordedPaymentIntentId)
    }

    @MainActor
    func resetForSessionChange() {
        invoiceOutcomes.removeAll()
        invoiceApprovals.removeAll()
        pendingPreparation = nil
        lastLocationId = nil
        if isBusy {
            resetWhenIdle = true
            chargeTask?.cancel()
            cancelTerminalOperation()
        } else {
            clearActiveInvoice()
        }
    }

    @MainActor
    func latestApproval(for invoiceId: String) -> TapToPayOutcome? {
        invoiceApprovals[invoiceId]
    }

    @MainActor
    func outcome(for invoiceId: String) -> TapToPayOutcome? {
        invoiceOutcomes[invoiceId]
    }

    @MainActor
    func succeeded(for invoiceId: String) -> Bool {
        invoiceOutcomes[invoiceId]?.status == .approved
    }

    @MainActor
    func isCurrent(invoiceId: String) -> Bool {
        currentInvoiceId == invoiceId
    }

    @MainActor
    func isProcessing(invoiceId: String) -> Bool {
        currentInvoiceId == invoiceId && isBusy
    }

    @MainActor
    func statusMessage(for invoiceId: String) -> String {
        guard currentInvoiceId == invoiceId else {
            return isBusy
                ? "Another invoice is currently using Tap to Pay on this iPhone."
                : "Open this invoice again to prepare Tap to Pay."
        }
        return statusMessage
    }

    @MainActor
    func readerMessage(for invoiceId: String) -> String? {
        currentInvoiceId == invoiceId ? readerMessage : nil
    }

    @MainActor
    func errorMessage(for invoiceId: String) -> String? {
        currentInvoiceId == invoiceId ? errorMessage : nil
    }

    @MainActor
    private func activate(invoiceId: String, intent: TerminalIntent? = nil, recordedPaymentIntentId: String? = nil) {
        currentInvoiceId = invoiceId
        if let previous = invoiceApprovals[invoiceId] {
            guard let intent, previous.isSuperseded(by: intent, invoiceId: invoiceId,
                recordedPaymentIntentId: recordedPaymentIntentId) else {
                chargeContext = nil
                invoiceOutcomes[invoiceId] = previous
                succeeded = true
                outcome = previous
                return
            }
        }
        chargeContext = intent.map { TapToPayChargeContext(invoiceId: invoiceId, baselineIntentId: $0.paymentIntentId) }
        invoiceOutcomes.removeValue(forKey: invoiceId)
        succeeded = false
        errorMessage = nil
        outcome = nil
        readerMessage = nil
        paymentIntentStatusText = nil
        updateProgress = nil
        statusMessage = "Checking this iPhone for Tap to Pay on iPhone..."
        Task { await warmUpForForeground() }
    }

    @MainActor
    private func clearActiveInvoice() {
        currentInvoiceId = nil
        chargeContext = nil
        succeeded = false
        errorMessage = nil
        outcome = nil
        readerMessage = nil
        paymentIntentStatusText = nil
        updateProgress = nil
        paymentStatusText = "Not ready"
        statusMessage = "Reader ready. Tap Charge, then have the customer hold their card to the phone."
    }

    @MainActor
    func warmUpForForeground() async {
        guard !isBusy else { return }

        ensureTerminalInitialized()

        if #unavailable(iOS 17.0) {
            errorMessage = tapToPayUnsupportedMessage("Tap to Pay on iPhone requires iOS 17 or later.")
            statusMessage = "Tap to Pay on iPhone is not available on this iPhone."
            paymentStatusText = "Unsupported"
            return
        }

        let support = Terminal.shared.supportsReaders(
            of: .tapToPay,
            discoveryMethod: .tapToPay,
            simulated: false
        )

        switch support {
        case .success:
            if errorMessage?.contains("Tap to Pay on iPhone is not available") == true {
                errorMessage = nil
            }
            paymentStatusText = currentInvoiceId == nil ? "Ready when checkout starts" : "Ready to charge"
            statusMessage = currentInvoiceId == nil
                ? "Tap to Pay on iPhone is available from unpaid invoice checkout."
                : "Reader ready. Tap Charge, then have the customer hold their card or device near the top of the iPhone."
        case .failure(let error):
            errorMessage = paymentErrorMessage(error)
            paymentStatusText = "Unsupported"
            statusMessage = "Tap to Pay on iPhone is not available on this iPhone."
        }
    }

    @MainActor
    func isPrepared(invoiceId: String, baselineIntentId: String) -> Bool {
        chargeContext?.accepts(invoiceId: invoiceId, baselineIntentId: baselineIntentId) == true
    }

    @MainActor
    func canCharge(invoiceId: String, intent: TerminalIntent, baselineIntentId: String? = nil) -> Bool {
        currentInvoiceId == invoiceId
            && chargeContext?.accepts(invoiceId: invoiceId, baselineIntentId: baselineIntentId ?? intent.paymentIntentId) == true
            && !isBusy
            && !succeeded(for: invoiceId)
            && intent.clientSecret?.nilIfBlank != nil
            && intent.amount > 0
    }

    @MainActor
    func startCharge(invoiceId: String, intent: TerminalIntent, baselineIntentId: String) {
        guard chargeTask == nil, canCharge(invoiceId: invoiceId, intent: intent, baselineIntentId: baselineIntentId) else { return }
        chargeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.charge(invoiceId: invoiceId, intent: intent, baselineIntentId: baselineIntentId)
            self.chargeTask = nil
        }
    }

    @MainActor
    func cancelActiveCharge(invoiceId: String) {
        guard currentInvoiceId == invoiceId, isBusy else { return }
        statusMessage = "Canceling payment and checking its final status..."
        chargeTask?.cancel()
        cancelTerminalOperation()
    }

    @MainActor
    private func charge(invoiceId: String, intent serverIntent: TerminalIntent, baselineIntentId: String) async {
        guard canCharge(invoiceId: invoiceId, intent: serverIntent, baselineIntentId: baselineIntentId) else { return }

        isBusy = true
        succeeded = false
        errorMessage = nil
        outcome = nil
        invoiceOutcomes.removeValue(forKey: invoiceId)
        readerMessage = nil
        updateProgress = nil
        paymentIntentStatusText = nil
        currentInvoiceId = invoiceId
        var clientSecretForReconciliation: String?

        do {
            guard let clientSecret = serverIntent.clientSecret?.nilIfBlank else {
                throw APIError(status: 0, message: "Server did not return a payment to collect.")
            }
            clientSecretForReconciliation = clientSecret

            try Task.checkCancellation()

            statusMessage = "Creating the charge..."
            let locationId = try await terminalLocationId()
            try Task.checkCancellation()
            ensureTerminalInitialized()
            try validateTapToPaySupport()

            let reader = try await connectTapToPayReader(locationId: locationId)
            try Task.checkCancellation()
            readerName = readerDisplayName(reader)

            statusMessage = "Loading the payment..."
            var paymentIntent = try await retrievePaymentIntent(clientSecret: clientSecret)
            try Task.checkCancellation()
            paymentIntentStatusText = paymentIntentStatusLabel(paymentIntent.status)

            statusMessage = "Hold the customer's card or device near the top of the iPhone..."
            paymentIntent = try await collectPaymentMethod(paymentIntent)
            try Task.checkCancellation()
            paymentIntentStatusText = paymentIntentStatusLabel(paymentIntent.status)

            statusMessage = "Confirming payment..."
            let confirmedIntent = try await confirmPaymentIntent(paymentIntent)
            paymentIntentStatusText = paymentIntentStatusLabel(confirmedIntent.status)

            succeeded = confirmedIntent.status == .succeeded || confirmedIntent.status == .requiresCapture
            if succeeded {
                let detail = confirmedIntent.status == .requiresCapture
                    ? "Approved. The server is capturing this payment."
                    : "Approved. Payment captured."
                outcome = TapToPayOutcome(
                    status: .approved,
                    detail: detail,
                    amount: serverIntent.amount,
                    invoiceId: invoiceId,
                    paymentIntentId: serverIntent.paymentIntentId,
                    happenedAt: Date()
                )
                statusMessage = detail
            } else {
                let status = confirmedIntent.status == .canceled ? TapToPayOutcomeStatus.timedOut : .declined
                let detail = status == .timedOut
                    ? "Timed out before approval. Try again or use Card / manual payment."
                    : "Declined. Ask the customer for another card or use Card / manual payment."
                outcome = TapToPayOutcome(
                    status: status,
                    detail: detail,
                    amount: serverIntent.amount,
                    invoiceId: invoiceId,
                    paymentIntentId: serverIntent.paymentIntentId,
                    happenedAt: Date()
                )
                statusMessage = detail
            }
        } catch {
            activePaymentCancelable = nil

            if
                let clientSecretForReconciliation,
                let reconciledIntent = try? await retrievePaymentIntent(clientSecret: clientSecretForReconciliation),
                reconciledIntent.status == .succeeded || reconciledIntent.status == .requiresCapture
            {
                succeeded = true
                paymentIntentStatusText = paymentIntentStatusLabel(reconciledIntent.status)
                let detail = reconciledIntent.status == .requiresCapture
                    ? "Approved. The server is capturing this payment."
                    : "Approved. Payment captured."
                outcome = TapToPayOutcome(
                    status: .approved,
                    detail: detail,
                    amount: serverIntent.amount,
                    invoiceId: invoiceId,
                    paymentIntentId: serverIntent.paymentIntentId,
                    happenedAt: Date()
                )
                errorMessage = nil
                statusMessage = detail
            } else if Task.isCancelled {
                succeeded = false
                errorMessage = nil
                outcome = TapToPayOutcome(
                    status: .timedOut,
                    detail: "Canceled before approval. Reopen the invoice and verify its balance before using another payment method.",
                    amount: serverIntent.amount,
                    invoiceId: invoiceId,
                    paymentIntentId: serverIntent.paymentIntentId,
                    happenedAt: Date()
                )
                statusMessage = outcome?.detail ?? "Payment canceled."
            } else {
                let message = paymentErrorMessage(error)
                let status = outcomeStatus(for: message)
                errorMessage = message
                outcome = TapToPayOutcome(
                    status: status,
                    detail: outcomeDetail(for: status, message: message),
                    amount: serverIntent.amount,
                    invoiceId: invoiceId,
                    paymentIntentId: serverIntent.paymentIntentId,
                    happenedAt: Date()
                )
                statusMessage = outcome?.detail ?? "Payment could not be completed."
            }
        }

        activePaymentCancelable = nil
        isBusy = false
        if let outcome, outcome.invoiceId == invoiceId {
            invoiceOutcomes[invoiceId] = outcome
            if outcome.status == .approved {
                invoiceApprovals[invoiceId] = outcome
            }
        }

        if resetWhenIdle {
            resetWhenIdle = false
            invoiceOutcomes.removeAll()
            invoiceApprovals.removeAll()
            lastLocationId = nil
            let next = pendingPreparation
            pendingPreparation = nil
            clearActiveInvoice()
            if let next {
                activate(invoiceId: next.invoiceId, intent: next.intent, recordedPaymentIntentId: next.recordedPaymentIntentId)
            }
        } else if let next = pendingPreparation {
            pendingPreparation = nil
            activate(invoiceId: next.invoiceId, intent: next.intent, recordedPaymentIntentId: next.recordedPaymentIntentId)
        }
    }

    @MainActor
    private func collectPaymentMethod(_ paymentIntent: PaymentIntent) async throws -> PaymentIntent {
        defer { activePaymentCancelable = nil }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                activePaymentCancelable = Terminal.shared.collectPaymentMethod(paymentIntent) { intent, error in
                    if let intent {
                        continuation.resume(returning: intent)
                    } else if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(throwing: APIError(status: 0, message: "Card collection ended without a result."))
                    }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelTerminalOperation()
            }
        }
    }

    @MainActor
    private func confirmPaymentIntent(_ paymentIntent: PaymentIntent) async throws -> PaymentIntent {
        defer { activePaymentCancelable = nil }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                activePaymentCancelable = Terminal.shared.confirmPaymentIntent(paymentIntent) { intent, error in
                    if let intent {
                        continuation.resume(returning: intent)
                    } else if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(throwing: APIError(status: 0, message: "Payment confirmation ended without a result."))
                    }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelTerminalOperation()
            }
        }
    }

    @MainActor
    private func cancelTerminalOperation() {
        guard let activePaymentCancelable, !activePaymentCancelable.completed else { return }
        activePaymentCancelable.cancel { _ in }
    }

    private func ensureTerminalInitialized() {
        if Terminal.isInitialized() {
            Terminal.shared.delegate = self
        } else {
            Terminal.initWithTokenProvider(self, delegate: self)
        }
    }

    private func terminalLocationId() async throws -> String {
        if let locationId = lastLocationId?.nilIfBlank {
            return locationId
        }

        let token = try await paymentsAPI.connectionToken()
        await MainActor.run {
            lastLocationId = token.locationId
        }

        guard let locationId = token.locationId?.nilIfBlank else {
            throw APIError(status: 0, message: "No Stripe Terminal location is configured on the server.")
        }

        return locationId
    }

    private func validateTapToPaySupport() throws {
        let support = Terminal.shared.supportsReaders(
            of: .tapToPay,
            discoveryMethod: .tapToPay,
            simulated: false
        )

        if case .failure(let error) = support {
            throw error
        }
    }

    private func connectTapToPayReader(locationId: String) async throws -> Reader {
        if let connectedReader = Terminal.shared.connectedReader {
            if connectedReader.deviceType == .tapToPay, connectedReader.locationId == locationId {
                return connectedReader
            }

            try await disconnectReader()
        }

        await MainActor.run {
            statusMessage = "Looking for the Tap to Pay on iPhone reader..."
        }

        let discoveryConfig = try TapToPayDiscoveryConfigurationBuilder()
            .setSimulated(false)
            .build()

        let reader = try await discoverReader(configuration: discoveryConfig)

        await MainActor.run {
            statusMessage = "Connecting to the reader..."
        }

        let connectionConfig = try TapToPayConnectionConfigurationBuilder(
            delegate: self,
            locationId: locationId
        )
        .setMerchantDisplayName("Tire Force US")
        .setAutoReconnectOnUnexpectedDisconnect(true)
        .build()

        return try await withCheckedThrowingContinuation { continuation in
            Terminal.shared.connectReader(reader, connectionConfig: connectionConfig) { connectedReader, error in
                if let connectedReader {
                    continuation.resume(returning: connectedReader)
                } else if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(throwing: APIError(status: 0, message: "Tap to Pay on iPhone reader did not connect."))
                }
            }
        }
    }

    private func discoverReader(configuration: TapToPayDiscoveryConfiguration) async throws -> Reader {
        let stream = Terminal.shared.discoverReaders(configuration)
        for try await readers in stream {
            if let reader = readers.first {
                return reader
            }
        }

        throw APIError(status: 0, message: "Tap to Pay on iPhone reader was not found on this device.")
    }

    private func retrievePaymentIntent(clientSecret: String) async throws -> PaymentIntent {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<PaymentIntent, Error>) in
            Terminal.shared.retrievePaymentIntent(clientSecret: clientSecret) { paymentIntent, error in
                if let paymentIntent {
                    continuation.resume(returning: paymentIntent)
                } else if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(throwing: APIError(status: 0, message: "Server did not return a payment to collect."))
                }
            }
        }
    }

    private func disconnectReader() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            Terminal.shared.disconnectReader { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    private func readerDisplayName(_ reader: Reader) -> String {
        if let label = reader.label?.nilIfBlank {
            return label
        }
        if let stripeId = reader.stripeId?.nilIfBlank {
            return stripeId
        }
        return reader.serialNumber
    }

    private func paymentIntentStatusLabel(_ status: PaymentIntentStatus) -> String {
        switch status {
        case .requiresPaymentMethod:
            return "Needs payment method"
        case .requiresConfirmation:
            return "Needs confirmation"
        case .requiresAction:
            return "Needs action"
        case .requiresCapture:
            return "Needs capture"
        case .processing:
            return "Processing"
        case .canceled:
            return "Canceled"
        case .succeeded:
            return "Succeeded"
        case .requiresReauthorization:
            return "Needs reauthorization"
        @unknown default:
            return "Unknown"
        }
    }

    private func paymentErrorMessage(_ error: Error) -> String {
        let fallback = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        let lowercased = fallback.lowercased()

        if lowercased.contains("not support")
            || lowercased.contains("unsupported")
            || lowercased.contains("not available")
            || lowercased.contains("eligible")
            || lowercased.contains("entitlement")
            || lowercased.contains("proximity reader") {
            return tapToPayUnsupportedMessage(fallback)
        }

        guard fallback != "The operation couldn't be completed." else {
            return "Something went wrong while taking the payment."
        }
        return fallback
    }

    private func outcomeStatus(for message: String) -> TapToPayOutcomeStatus {
        let lowercased = message.lowercased()
        if lowercased.contains("declined") || lowercased.contains("decline") {
            return .declined
        }
        if lowercased.contains("timed out") || lowercased.contains("timeout") || lowercased.contains("time out") {
            return .timedOut
        }
        return .failed
    }

    private func outcomeDetail(for status: TapToPayOutcomeStatus, message: String) -> String {
        switch status {
        case .approved:
            return "Approved. Payment captured."
        case .declined:
            return "Declined. Ask the customer for another card or use Card / manual payment. Details: \(message)"
        case .timedOut:
            return "Timed out before approval. Try again or use Card / manual payment. Details: \(message)"
        case .failed:
            return "Not completed. Try again or use Card / manual payment. Details: \(message)"
        }
    }

    private func tapToPayUnsupportedMessage(_ detail: String) -> String {
        if #unavailable(iOS 17.0) {
            return "Tap to Pay on iPhone requires iOS 17 or later. Update iOS or use Card / manual payment for this invoice."
        }

        return "Tap to Pay on iPhone is not available on this device or account. Use an eligible iPhone with Tap to Pay on iPhone enabled for this app and Stripe account, or use Card / manual payment for this invoice. Details: \(detail)"
    }

    private func updateOnMain(_ apply: @escaping () -> Void) {
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }
}

extension TapToPayTerminalController: ConnectionTokenProvider {
    func fetchConnectionToken(_ completion: @escaping ConnectionTokenCompletionBlock) {
        Task {
            do {
                let token = try await paymentsAPI.connectionToken()
                updateOnMain {
                    self.lastLocationId = token.locationId
                }
                completion(token.secret, nil)
            } catch {
                completion(nil, error as NSError)
            }
        }
    }
}

extension TapToPayTerminalController: TerminalDelegate {
    func terminal(_ terminal: Terminal, didChangeConnectionStatus status: ConnectionStatus) {
        updateOnMain {
            self.connectionStatusText = Terminal.stringFromConnectionStatus(status)
        }
    }

    func terminal(_ terminal: Terminal, didChangePaymentStatus status: PaymentStatus) {
        updateOnMain {
            self.paymentStatusText = Terminal.stringFromPaymentStatus(status)
        }
    }
}

extension TapToPayTerminalController: TapToPayReaderDelegate {
    func tapToPayReader(
        _ reader: Reader,
        didStartInstallingUpdate update: ReaderSoftwareUpdate,
        cancelable: Cancelable?
    ) {
        updateOnMain {
            self.statusMessage = "Initializing reader..."
            self.updateProgress = 0
        }
    }

    func tapToPayReader(_ reader: Reader, didReportReaderSoftwareUpdateProgress progress: Float) {
        updateOnMain {
            self.updateProgress = Double(progress)
        }
    }

    func tapToPayReader(
        _ reader: Reader,
        didFinishInstallingUpdate update: ReaderSoftwareUpdate?,
        error: Error?
    ) {
        updateOnMain {
            self.updateProgress = nil
            if let error {
                self.errorMessage = self.paymentErrorMessage(error)
            } else {
                self.statusMessage = "Reader ready."
            }
        }
    }

    func tapToPayReader(_ reader: Reader, didRequestReaderInput inputOptions: ReaderInputOptions) {
        updateOnMain {
            self.readerMessage = Terminal.stringFromReaderInputOptions(inputOptions)
        }
    }

    func tapToPayReader(_ reader: Reader, didRequestReaderDisplayMessage displayMessage: ReaderDisplayMessage) {
        updateOnMain {
            self.readerMessage = Terminal.stringFromReaderDisplayMessage(displayMessage)
        }
    }

    func reader(_ reader: Reader, didDisconnect reason: DisconnectReason) {
        updateOnMain {
            self.readerName = nil
            self.connectionStatusText = "Not connected"
            self.readerMessage = nil
            if !self.succeeded {
                self.statusMessage = "Reader disconnected."
            }
        }
    }

    func reader(_ reader: Reader, didStartReconnect cancelable: Cancelable, disconnectReason: DisconnectReason) {
        updateOnMain {
            self.statusMessage = "Reader disconnected. Reconnecting..."
        }
    }

    func readerDidSucceedReconnect(_ reader: Reader) {
        updateOnMain {
            self.readerName = self.readerDisplayName(reader)
            self.statusMessage = "Reader reconnected."
        }
    }

    func readerDidFailReconnect(_ reader: Reader) {
        updateOnMain {
            self.readerName = nil
            self.statusMessage = "Reader could not reconnect."
        }
    }
}

struct ReturnRefundSelection {
    private(set) var method = "STORE_CREDIT"
    var paymentMethodId = ""

    var requiresPaymentMethod: Bool { ["CASH", "CHECK", "CARD"].contains(method) }

    mutating func selectMethod(_ method: String) {
        guard self.method != method else { return }
        self.method = method
        paymentMethodId = ""
    }

    static func refundable(_ method: PaymentMethod) -> Bool {
        method.isActive && method.processor?.nilIfBlank == nil && method.canRefund != false
    }

    static func availableMethods(_ methods: [PaymentMethod]) -> [PaymentMethod] {
        methods.filter { refundable($0) && $0.account.code != "2400" }
    }

    func resolvedPaymentMethodId(methods: [PaymentMethod]) throws -> String? {
        if method == "ORIGINAL" || method == "STORE_CREDIT" { return nil }
        guard requiresPaymentMethod,
              Self.availableMethods(methods).contains(where: { $0.id == paymentMethodId }) else {
            throw APIError(status: 0, message: "Choose an active payment method for this refund.")
        }
        return paymentMethodId
    }
}

struct StartReturnNativeView: View {
    @EnvironmentObject private var i18n: I18nStore
    @State private var options = ReturnOptions()
    @State private var pricing = false
    @State private var createdId: String?
    @State private var uncertain = false
    @EnvironmentObject private var auth: AuthStore

    let saleId: String
    let saleRef: String?

    @State private var reason = ""
    @State private var notes = ""
    @State private var refundSelection = ReturnRefundSelection()
    @State private var refundMethods: [PaymentMethod] = []
    @State private var loadingRefundMethods = false
    @State private var refundMethodsError: String?
    @State private var saving = false
    @State private var errorMessage: String?
    @State private var selectedQuantities: [String: Int] = [:]

    var body: some View {
        if let createdId {
            ReturnDetailNativeView(id: createdId)
        } else {
            form
        }
    }

    private var form: some View {
        AsyncContentView(load: { try await ReturnsAPI().returnable(saleId: saleId) }) { returnable in
            Form {
                Section(i18n.plan("Sale", "销售单")) {
                    RowLine(title: saleRef ?? returnable.saleRef ?? i18n.plan("Sale", "销售单"), subtitle: i18n.t("status.\(returnable.saleStatus)"))
                    if let location = returnable.location { LabeledContent(i18n.t("inventory.warehouse"), value: location) }
                    RowLine(title: i18n.plan("Returnable lines", "可退货明细"), trailing: "\(returnable.lines.count)")
                }

                ReturnOptionsFields(sale: returnable, options: $options, pricing: $pricing)
                Section(i18n.plan("Refund", "退款")) {
                    if !options.replacing {
                        Picker(i18n.plan("Refund method", "退款方式"), selection: Binding(
                            get: { refundSelection.method },
                            set: { refundSelection.selectMethod($0) }
                        )) {
                            Text(i18n.plan("Store credit", "店内余额")).tag("STORE_CREDIT")
                            if refundMethods.contains(where: { $0.id == returnable.originalPaymentMethodId && ReturnRefundSelection.refundable($0) }) {
                                Text(returnable.originalPaymentMethodName?.nilIfBlank ?? i18n.plan("Original tender", "原付款方式")).tag("ORIGINAL")
                            }
                            Text(i18n.plan("Cash", "现金")).tag("CASH")
                            Text(i18n.plan("Check", "支票")).tag("CHECK")
                            Text(i18n.plan("Card", "银行卡")).tag("CARD")
                        }
                        if refundSelection.requiresPaymentMethod {
                            if loadingRefundMethods {
                                ProgressView(i18n.plan("Loading payment methods...", "正在加载付款方式…"))
                            } else if let refundMethodsError {
                                Text(refundMethodsError).foregroundStyle(Theme.danger)
                                Button(i18n.plan("Retry payment methods", "重新加载付款方式")) { Task { await loadRefundMethods() } }
                            } else {
                                Picker(i18n.plan("Payment method", "付款方式"), selection: $refundSelection.paymentMethodId) {
                                    Text(i18n.plan("Choose payment method", "请选择付款方式")).tag("")
                                    ForEach(ReturnRefundSelection.availableMethods(refundMethods)) { method in
                                        Text(method.name == method.account.name ? method.name : "\(method.name) — \(method.account.name) (\(method.account.code))")
                                            .tag(method.id)
                                    }
                                }
                                if ReturnRefundSelection.availableMethods(refundMethods).isEmpty {
                                    Text(i18n.plan("No active refund payment methods are available.", "暂无可用的退款方式。"))
                                        .foregroundStyle(Theme.muted)
                                }
                            }
                        }
                    }
                    TextField(i18n.plan("Reason", "原因"), text: $reason)
                    TextField(i18n.plan("Notes", "备注"), text: $notes, axis: .vertical)
                }

                Section(i18n.plan("Lines", "明细")) {
                    ForEach(returnable.lines, id: \.saleLineId) { line in
                        VStack(alignment: .leading, spacing: Theme.Space.sm) {
                            Toggle(isOn: includedBinding(lineId: line.saleLineId, maximum: line.qtyRemaining)) {
                                RowLine(
                                    title: line.description,
                                    subtitle: i18n.plan("\(line.qtyRemaining) remaining of \(line.qtySold)", "共售 \(line.qtySold) 件，可退 \(line.qtyRemaining) 件"),
                                    trailing: AppFormat.money(line.unitPrice)
                                )
                            }
                            .disabled(line.qtyRemaining <= 0)

                            if selectedQuantity(for: line.saleLineId) > 0 {
                                Stepper(
                                    i18n.plan("Quantity", "数量") + " · \(selectedQuantity(for: line.saleLineId))",
                                    value: quantityBinding(lineId: line.saleLineId, maximum: line.qtyRemaining),
                                    in: 1...max(1, line.qtyRemaining)
                                )
                                .font(.subheadline)
                                if options.type == "WARRANTY" {
                                    Label(i18n.plan("Defective tires are scrapped.", "质保退回的故障轮胎将报废。"), systemImage: "trash")
                                        .font(.footnote).foregroundStyle(.secondary)
                                } else {
                                    Picker(i18n.plan("Inventory", "库存处理"), selection: Binding(
                                        get: { options.scrap.contains(line.saleLineId) },
                                        set: { scrap in
                                            if scrap { options.scrap.insert(line.saleLineId) }
                                            else { options.scrap.remove(line.saleLineId) }
                                        })) {
                                        Text(i18n.plan("Restock", "重新入库")).tag(false)
                                        Text(i18n.plan("Scrap", "报废")).tag(true)
                                    }
                                }
                            }
                        }
                        .padding(.vertical, Theme.Space.xs)
                    }
                }

                ReturnEstimateSection(sale: returnable, options: options, quantities: selectedQuantities)
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(Theme.danger)
                    }
                }

                Section {
                    Button(saving ? i18n.plan("Creating...", "正在创建…") : i18n.plan("Create draft return", "创建退货草稿")) {
                        Task { await create(returnable: returnable) }
                    }
                    .disabled(
                        !auth.has("returns.create") || !auth.has("returns.view") || auth.user?.isDemo == true
                            || uncertain || pricing || (options.claim && !auth.canReviewReturnSupplier)
                            || options.input(for: returnable, quantities: selectedQuantities, refund: refundSelection.method,
                                             tender: nil, reason: reason, notes: notes) == nil
                            || (!options.replacing && refundSelection.requiresPaymentMethod &&
                                (loadingRefundMethods || (try? refundSelection.resolvedPaymentMethodId(methods: refundMethods)) == nil))
                            || saving
                    )
                }
            }
            .disabled(saving)
        }
        .navigationTitle(i18n.plan("Return", "退货"))
        .task { await loadRefundMethods() }
    }

    @MainActor
    private func loadRefundMethods() async {
        guard !loadingRefundMethods else { return }
        loadingRefundMethods = true
        refundMethodsError = nil
        defer { loadingRefundMethods = false }
        do {
            refundMethods = try await CashAccountsAPI().methods()
        } catch {
            refundMethods = []
            refundMethodsError = error.localizedDescription
        }
    }

    @MainActor
    private func create(returnable: Returnable) async {
        guard !saving, !uncertain, !pricing, returnable.saleId == saleId,
              !options.claim || auth.canReviewReturnSupplier, !auth.isLocal || returnable.location == auth.localWarehouseCode,
              auth.has("returns.create"), auth.has("returns.view"), auth.user?.isDemo != true else { return }
        let session = AppSessionIdentity(auth)
        saving = true
        errorMessage = nil
        defer { saving = false }
        do {
            if !options.replacing, refundSelection.method == "ORIGINAL",
               !refundMethods.contains(where: { $0.id == returnable.originalPaymentMethodId && ReturnRefundSelection.refundable($0) }) {
                errorMessage = i18n.shop("Select an available refund method.", "请选择可用退款方式。")
                return
            }
            let method = options.replacing ? nil : try refundSelection.resolvedPaymentMethodId(methods: refundMethods)
            guard let body = options.input(for: returnable, quantities: selectedQuantities, refund: refundSelection.method,
                                           tender: method, reason: reason, notes: notes) else { return }
            let draft = try await ReturnsAPI().create(saleId: saleId, body: body, server: session.server)
            guard session.isCurrent(auth) else { return }
            guard draft.saleId == saleId, draft.status == "DRAFT", ReturnDraftSettlement.validIdentity(draft) else { throw URLError(.badServerResponse) }
            createdId = draft.id
            NotificationCenter.default.post(name: .returnDraftDidChange, object: nil)
        } catch {
            guard session.isCurrent(auth) else { return }
            let status = (error as? APIError)?.status
            uncertain = (status ?? 0) < 400 || status == 408 || (status ?? 0) >= 500
            errorMessage = uncertain
                ? i18n.plan("Unable to confirm creation. Check the returns list before creating another draft.",
                            "无法确认是否已创建，请先查看退货列表。")
                : error.localizedDescription
        }
    }

    private func selectedQuantity(for lineId: String) -> Int {
        selectedQuantities[lineId] ?? 0
    }

    private func includedBinding(lineId: String, maximum: Int) -> Binding<Bool> {
        Binding(
            get: { selectedQuantity(for: lineId) > 0 },
            set: { included in
                selectedQuantities[lineId] = included ? min(maximum, max(1, selectedQuantity(for: lineId))) : 0
            }
        )
    }

    private func quantityBinding(lineId: String, maximum: Int) -> Binding<Int> {
        Binding(
            get: { min(maximum, max(1, selectedQuantity(for: lineId))) },
            set: { selectedQuantities[lineId] = min(maximum, max(1, $0)) }
        )
    }
}
