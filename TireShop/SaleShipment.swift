import SwiftUI

struct SaleDestinationAddress: Codable, Equatable {
    var address = ""
    var address2: String?
    var city = ""
    var state = ""
    var postalCode = ""

    init(customer: QuoteCustomer? = nil) {
        address = customer?.address ?? ""
        address2 = customer?.address2
        city = customer?.city ?? ""
        state = customer?.state ?? ""
        postalCode = customer?.postalCode ?? ""
    }

    var normalized: Self {
        var copy = self
        copy.address = address.nilIfBlank ?? ""
        copy.address2 = address2?.nilIfBlank
        copy.city = city.nilIfBlank ?? ""
        let region = state.nilIfBlank?.uppercased() ?? ""
        copy.state = region == "GEORGIA" ? "GA" : region
        copy.postalCode = postalCode.nilIfBlank ?? ""
        return copy
    }

    var complete: Bool {
        !address.isEmpty && address.count <= 300 && (address2?.count ?? 0) <= 100 &&
            !city.isEmpty && city.count <= 100 &&
            state.range(of: #"^[A-Z]{2}$"#, options: .regularExpression) != nil &&
            postalCode.range(of: #"^[0-9]{5}(-[0-9]{4})?$"#, options: .regularExpression) != nil
    }

    var display: String {
        [address.nilIfBlank, address2?.nilIfBlank, city.nilIfBlank,
         [state, postalCode].filter { !$0.isEmpty }.joined(separator: " ").nilIfBlank]
            .compactMap { $0 }.joined(separator: ", ")
    }
}

struct SaleShipment: Equatable {
    var address = SaleDestinationAddress()
    var fee = "0"
    var estimatedDay = ""
    var reason = ""

    var amount: Double? {
        let text = fee.replacingOccurrences(of: ",", with: ".")
        guard text.range(of: #"^[0-9]+(\.[0-9]{0,2})?$"#, options: .regularExpression) != nil,
              let value = Double(text), value <= 9_999_999_999.99 else { return nil }
        return value
    }

    func manualTax(for method: SaleFulfillment) -> Bool {
        let region = address.normalized.state
        return method == .freight && !region.isEmpty && region != "GA"
    }

    func validation(for method: SaleFulfillment, requireAddress: Bool = true) -> String? {
        guard method != .pickup else { return nil }
        guard let amount else { return "shipment.invalidFee" }
        if requireAddress || method == .freight || amount > 0 || !estimatedDay.isEmpty {
            guard address.normalized.complete else { return "shipment.invalidAddress" }
        }
        if !estimatedDay.isEmpty && !CheckDates.isValid(estimatedDay) { return "shipment.invalidDay" }
        if manualTax(for: method) && (reason.nilIfBlank == nil || reason.count > 1000) { return "shipment.invalidReason" }
        return nil
    }
}

struct SaleTaxPreviewInput: Encodable {
    let customerId: String
    let fulfillment: SaleFulfillment
    let location: String?
    let deliveryAddress: SaleDestinationAddress?
}

struct SaleShipmentEditor: View {
    @EnvironmentObject private var i18n: I18nStore
    @ObservedObject var quote: QuoteStore
    @State private var editing = false

    var body: some View {
        let shipment = quote.shipment
        Button {
            editing = true
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Label(i18n.t("shipment.destination"), systemImage: "mappin.and.ellipse")
                        .font(.subheadline.weight(.semibold))
                    Text(shipment.address.display.nilIfBlank ?? i18n.t("shipment.enterAddress"))
                        .foregroundStyle(.secondary).multilineTextAlignment(.leading)
                    if !shipment.estimatedDay.isEmpty {
                        Text(i18n.t("shipment.estimated") + " · " + shipment.estimatedDay)
                    }
                    if quote.deliveryFee > 0 { Text(i18n.t("shipment.fee") + " · " + AppFormat.money(quote.deliveryFee)) }
                }
                Spacer()
                Image(systemName: "chevron.right")
            }
            .font(.footnote)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        if let message = quote.shipmentIssue {
            Text(i18n.t(message)).font(.footnote).foregroundStyle(Theme.danger)
        }
        if quote.manualFreight && quote.shipment.reason.nilIfBlank != nil {
            Text(shipment.reason).font(.footnote).foregroundStyle(.secondary)
        }
        Color.clear.frame(height: 0).sheet(isPresented: $editing) {
            SaleShipmentForm(quote: quote, draft: shipment)
        }
    }
}

private struct SaleShipmentForm: View {
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var quote: QuoteStore
    @State var draft: SaleShipment
    @State private var manualPercent = ""

    var body: some View {
        NavigationStack {
            Form {
                Section(i18n.t("shipment.destination")) {
                    Button(i18n.t("shipment.customerAddress")) {
                        draft.address = SaleDestinationAddress(customer: quote.customer)
                    }.disabled(quote.customer == nil)
                    TextField(i18n.t("shipment.street"), text: $draft.address.address)
                        .textContentType(.streetAddressLine1)
                    TextField(i18n.t("shipment.unit"), text: Binding(
                        get: { draft.address.address2 ?? "" }, set: { draft.address.address2 = $0 }
                    )).textContentType(.streetAddressLine2)
                    TextField(i18n.t("shipment.city"), text: $draft.address.city).textContentType(.addressCity)
                    TextField(i18n.t("shipment.state"), text: $draft.address.state)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                    TextField(i18n.t("shipment.zip"), text: $draft.address.postalCode)
                        .textContentType(.postalCode).keyboardType(.numbersAndPunctuation)
                }
                Section {
                    LabeledContent(i18n.t("shipment.fee")) {
                        TextField("0.00", text: $draft.fee).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    }
                    LabeledContent(i18n.t("shipment.estimated")) {
                        TextField("YYYY-MM-DD", text: $draft.estimatedDay)
                            .keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing)
                    }
                }
                if draft.manualTax(for: quote.fulfillment) {
                    Section(i18n.t("shipment.manual")) {
                        if quote.customer?.taxExempt != true {
                            TextField(i18n.t("newQuote.taxRateLabel") + " (%)", text: $manualPercent)
                                .keyboardType(.decimalPad)
                        }
                        TextField(i18n.t("shipment.reason"), text: $draft.reason, axis: .vertical)
                            .lineLimit(2...6)
                    }
                }
                if let error = issue {
                    Text(i18n.t(error)).font(.footnote).foregroundStyle(Theme.danger)
                }
            }
            .navigationTitle(i18n.t("shipment.destination"))
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if quote.manualFreight && quote.overrideTaxRate { manualPercent = SaleTaxPercentage.text(quote.taxRate) }
            }
            .onChange(of: draft.address) { _, _ in
                manualPercent = ""
                draft.reason = ""
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(i18n.t("common.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(i18n.t("common.save")) {
                        guard issue == nil else { return }
                        quote.updateShipment(draft, rate: SaleTaxPercentage.parseInput(manualPercent))
                        dismiss()
                    }.disabled(issue != nil)
                }
            }
        }
    }

    private var issue: String? {
        if let error = draft.validation(for: quote.fulfillment) { return error }
        if draft.manualTax(for: quote.fulfillment), quote.customer?.taxExempt != true,
           (Double(manualPercent.replacingOccurrences(of: ",", with: ".")) == nil ||
            SaleTaxPercentage.parseInput(manualPercent) == nil) { return "shipment.invalidRate" }
        return nil
    }
}
