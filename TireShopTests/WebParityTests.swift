import XCTest
@testable import TireShop

@MainActor
final class WebParityTests: XCTestCase {
    func testSalesTaxUsesStoredScalesAndPreservesOriginalTaxOnReturns() throws {
        let cases: [(Double, Double, Double)] = [
            (15, 0.089, 1.34), (105, 0.089, 9.35), (135, 0.089, 12.02),
            (1.15, 0.10, 0.12), (9_999_990_015, 0.089, 889_999_111.34),
            (20, 0.089249, 1.78), (20, 0.08925, 1.79)
        ]
        for (subtotal, rate, expected) in cases {
            XCTAssertEqual(SaleTaxMath.quoteTax(subtotal: subtotal, rate: rate), expected)
        }
        let quote = QuoteStore()
        quote.setCustomer(buyer("tax"))
        quote.addLine(itemType: "SKU", itemId: "tire", description: "Tire", qty: 1, unitPrice: 15)
        quote.setTaxRate(8.9, isAdmin: true)
        XCTAssertEqual(quote.taxAmount, 1.34)
        quote.roundTotal(to: 16.34)
        XCTAssertEqual(quote.total, 16.34)

        let data = """
        {"saleId":"a","saleStatus":"PAID","taxRate":0.089,"lines":[],"remainingDeliveryFee":15,
         "taxBasis":{"subtotal":30,"taxAmount":2.67,"refundedSubtotal":15,"refundedTax":1.34}}
        """
        var sale = try JSONDecoder().decode(Returnable.self, from: Data(data.utf8))
        var options = ReturnOptions()
        options.delivery = "15"
        XCTAssertEqual(options.estimate(for: sale, quantities: [:])?.tax, Decimal(string: "1.33"))
        sale.taxBasis = .init(subtotal: 15, taxAmount: 1.35, refundedSubtotal: 0, refundedTax: 0)
        XCTAssertEqual(options.estimate(for: sale, quantities: [:])?.tax, Decimal(string: "1.35"))
        sale.taxBasis = nil
        XCTAssertEqual(options.estimate(for: sale, quantities: [:])?.tax, Decimal(string: "1.34"))
    }

    private func json(_ input: some Encodable) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(input)) as? [String: Any])
    }

    private func buyer(_ id: String, exempt: Bool = false) -> QuoteCustomer {
        QuoteCustomer(summary: CustomerSummary(id: id, name: id, company: nil), taxExempt: exempt)
    }

    private func shipment() -> SaleShipment {
        var draft = SaleShipment()
        draft.address.address = " 123 Main St  "
        draft.address.address2 = " B "
        draft.address.city = "Nashville"
        draft.address.state = "tn"
        draft.address.postalCode = "37201"
        draft.fee = "10.25"
        draft.reason = "Customer destination reviewed"
        return draft
    }

    func testFreightRequiresReviewAndSendsTaxEvidenceWithoutAnAdminOverride() throws {
        let store = QuoteStore()
        store.setCustomer(buyer("first"))
        store.setFulfillment(.freight)
        store.addLine(itemType: "SKU", itemId: "a", description: "Tire", unitPrice: 100)
        var draft = shipment()
        draft.reason = " "
        store.updateShipment(draft, rate: 8.75)
        XCTAssertEqual(store.shipmentIssue, "shipment.invalidReason")
        XCTAssertThrowsError(try store.saleInput())
        store.updateShipment(shipment(), rate: nil)
        XCTAssertThrowsError(try store.saleInput())
        store.updateShipment(shipment(), rate: 8.75)
        XCTAssertNil(store.shipmentIssue)
        XCTAssertEqual(store.total, 119.90, accuracy: 0.001)
        let payload = try json(store.saleInput())
        XCTAssertEqual(payload["taxRate"] as? Double, 0.0875)
        XCTAssertEqual(payload["deliveryFee"] as? Double, 10.25)
        XCTAssertNil(payload["overrideTaxRate"])
        XCTAssertNil(payload["taxResolutionId"])
        XCTAssertTrue(payload["estimatedDeliveryAt"] is NSNull)
        XCTAssertEqual(payload["manualTaxRateReason"] as? String, shipment().reason)
        let address = try XCTUnwrap(payload["deliveryAddress"] as? [String: String])
        XCTAssertEqual(address["state"], "TN")
        XCTAssertEqual(address["address"], "123 Main St")
        XCTAssertEqual(address["address2"], "B")
        store.setCustomer(buyer("second"))
        XCTAssertTrue(store.taxLookupInProgress)
        XCTAssertFalse(store.overrideTaxRate)
        XCTAssertTrue(store.shipment.reason.isEmpty)
        XCTAssertEqual(store.deliveryFee, 0)
    }

    func testExemptFreightToPickupDropsChargesAndAddress() throws {
        let quote = QuoteStore()
        quote.setCustomer(buyer("exempt", exempt: true))
        quote.setFulfillment(.freight)
        var draft = shipment()
        draft.estimatedDay = "2027-02-28"
        quote.updateShipment(draft, rate: 5)
        let freight = try quote.saleInput()
        XCTAssertEqual(freight.taxRate, 0)
        XCTAssertEqual(freight.estimatedDeliveryAt, draft.estimatedDay)
        quote.setFulfillment(.pickup)
        quote.setTaxRate(0, isAdmin: true)
        let pickup = try json(quote.saleInput())
        XCTAssertEqual(pickup["deliveryFee"] as? Double, 0)
        for key in ["deliveryAddress", "estimatedDeliveryAt", "manualTaxRateReason"] { XCTAssertNil(pickup[key]) }
    }

    func testShipmentValidationAndGeorgiaTax() {
        var draft = shipment()
        draft.address.state = " Georgia "
        XCTAssertFalse(draft.manualTax(for: .freight))
        XCTAssertNil(draft.validation(for: .freight))
        draft.fee = "-1"
        XCTAssertEqual(draft.validation(for: .delivery), "shipment.invalidFee")
        draft.fee = "5.555"
        XCTAssertNil(draft.amount)
        draft.fee = "5"
        draft.estimatedDay = "2027-02-29"
        XCTAssertEqual(draft.validation(for: .delivery), "shipment.invalidDay")
        draft.address.postalCode = "1234"
        XCTAssertEqual(draft.validation(for: .delivery), "shipment.invalidAddress")
    }

    func testRoundingAcrossLinesKeepsFreightAndLimitsEachDiscount() throws {
        let quote = QuoteStore()
        quote.setCustomer(buyer("a"))
        quote.setFulfillment(.freight)
        quote.updateShipment(shipment(), rate: 0)
        for id in ["a", "b", "c"] {
            quote.addLine(itemType: "SKU", itemId: id, description: id, qty: 100, unitPrice: 10)
        }
        quote.roundTotal(to: 10.26)
        XCTAssertEqual(quote.total, 10.26, accuracy: 0.001)
        XCTAssertTrue(quote.lines.allSatisfy { $0.lineTotal >= 0 })
        XCTAssertEqual(quote.deliveryFee, 10.25)
        let id = try XCTUnwrap(quote.lines.first?.id)
        quote.updateQty(id, qty: 1)
        XCTAssertTrue(quote.lines.allSatisfy { $0.lineTotal >= 0 })
        quote.roundTotal(to: 1)
        XCTAssertGreaterThanOrEqual(quote.total, 10.25)
    }

    func testPriceTierClearVersusOmissionAndPercent() throws {
        func change(_ percent: String, editing: Bool) throws -> [String: Any] {
            try json(XCTUnwrap(TierChange(name: " Trade ", percent: percent, active: true, editing: editing)))
        }
        XCTAssertTrue(try change("", editing: true)["percentOffRetail"] is NSNull)
        XCTAssertNil(try change("", editing: false)["percentOffRetail"])
        XCTAssertEqual(try change("12.5", editing: true)["percentOffRetail"] as? Double, 0.125)
        XCTAssertNil(TierChange(name: "Tier", percent: "101", active: true, editing: false))
    }

    func testSalesLineExportUsesSummaryFiltersAndImportUsesTemplates() {
        let request = SalesExportRequest(q: "A+B", fulfillment: .freight, paymentMethodIds: ["one", "two"])
        XCTAssertEqual(request.path(lines: true), request.path.replacingOccurrences(of: "/sales/export", with: "/sales/export-lines"))
        XCTAssertTrue(request.path.contains("A%2BB"))
        XCTAssertEqual(SpreadsheetKind.inventory.template, "/inventory/skus/import/template")
        XCTAssertEqual(SpreadsheetKind.customers.path, "/customers/import")
        XCTAssertEqual(SpreadsheetKind.suppliers.path, "/suppliers/import")
    }

    func testWebPermissionsAndDemoMode() throws {
        let auth = AuthStore(api: APIClient())
        auth.user = SessionUser(id: "staff", email: "staff@example.invalid", fullName: "Staff",
            roleId: "staff", roleName: "Staff", homeWarehouse: nil, isAdmin: false,
            permissions: ["orders.manage", "accounting.manage", "customers.view", "customers.manage", "accounting.view"],
            approvalPermissions: [], mfaMethod: nil)
        XCTAssertTrue(DestinationRegistry.isVisible("accountingPeriods", auth: auth))
        XCTAssertFalse(DestinationRegistry.isVisible("retailInquiries", auth: auth))
        XCTAssertFalse(DestinationRegistry.isVisible("fetLedger", auth: auth))
        XCTAssertFalse(DestinationRegistry.isVisible("taxData", auth: auth))
        XCTAssertTrue(SpreadsheetKind.customers.canImport(auth))
        let demo = try JSONDecoder().decode(SessionUser.self, from: Data("""
            {"id":"d","email":"d@example.invalid","fullName":"Demo","roleId":"demo","roleName":"Demo",
             "isAdmin":true,"permissions":[],"demoMode":true}
            """.utf8))
        auth.user = demo
        XCTAssertTrue(demo.isDemo)
        XCTAssertTrue(DestinationRegistry.isVisible("taxData", auth: auth))
        XCTAssertFalse(SpreadsheetKind.customers.canImport(auth))
        let input = UserPatchInput(fullName: nil, roleId: nil, active: nil, demo: true)
        XCTAssertEqual(try json(input)["demoMode"] as? Bool, true)
    }
}

extension WebParityTests {
    func testCounterReaderRequiresAReviewedAmountAndOnlineDevice() throws {
        let quote = ChargePreflight(balance: 20, applied: 10, surcharge: 0.35, amount: 10.35,
            remaining: 10, remainingGross: nil, warnings: [ChargeWarning(code: "RECENT_PAYMENT")])
        func request(_ text: String = "10.35", ack: Bool = true, online: Bool = true) -> CounterReaderRequest? {
            let device = CounterReader(id: "reader", label: "Front desk", status: online ? "online" : "offline", deviceType: nil)
            return CounterReaderRequest(invoice: "invoice", reader: device, text: text, quote: quote, acknowledged: ack)
        }
        XCTAssertNil(request(ack: false))
        XCTAssertNil(request(online: false))
        XCTAssertNil(request("10.351"))
        XCTAssertNil(request("10.35usd"))
        XCTAssertNil(request("10.36"))
        let command = try json(XCTUnwrap(request("10,35")))
        XCTAssertEqual(command["readerId"] as? String, "reader")
        XCTAssertEqual(command["grossAmount"] as? Double, 10.35)
        XCTAssertNil(command["amount"])
    }

    func testCounterReaderSettlesOnlyMatchingIntent() throws {
        func payment(_ status: String) throws -> InvoicePayment {
            try JSONDecoder().decode(InvoicePayment.self, from: Data("""
                {"id":"payment","externalId":"intent","amount":"10.35","status":"\(status)"}
                """.utf8))
        }
        for status in ["PENDING", "FAILED", "REFUNDED"] {
            XCTAssertFalse(try CounterReaderRequest.isSettled([payment(status)], intent: "intent"))
        }
        XCTAssertFalse(try CounterReaderRequest.isSettled([payment("SETTLED")], intent: "other"))
        XCTAssertTrue(try CounterReaderRequest.isSettled([payment("SETTLED")], intent: "intent"))
    }

    func testGapAssignmentUsesSnapshotAndClearsReviewerExplicitly() throws {
        let gap = try JSONDecoder().decode(ContractGapReport.Gap.self, from: Data("""
            {"sourceType":"CONTRACT_EVENT","sourceId":"a/b","field":"receiptDate","responsibleParty":"Lee"}
            """.utf8))
        var draft = ContractChange(.assignment(gap), version: 6)
        XCTAssertNil(draft.request(order: "order"))
        draft.owner = " "
        draft.evidence = "Reassign to dispatch"
        let request = try XCTUnwrap(draft.request(order: "order"))
        XCTAssertEqual(request.path, ["order", "quantity-ledger", "gap-assignment"])
        XCTAssertEqual(request.body["expectedVersion"], .number(6))
        XCTAssertEqual(request.body["responsibleParty"], .null)
        XCTAssertEqual(request.body["sourceId"], .string("a/b"))
        XCTAssertEqual(request, draft.request(order: "order"))
    }

    func testSourceProtectionCapsUnknownBalanceAndVersionedQCDate() throws {
        let event = try JSONDecoder().decode(PurchaseContractLedger.Event.self, from: Data("""
            {"id":"event/a","kind":"RECEIVE","qty":15,"disposition":"QC","protectedQty":8,
             "protectionAvailabilityKnown":false,"remainingProtectableQty":null}
            """.utf8))
        var draft = ContractChange(.protection(event), version: 7, lineId: "line")
        draft.evidence = "Reviewed"
        draft.quantity = "10"
        XCTAssertNil(draft.request(order: "order"))
        draft.quantity = "5"
        XCTAssertEqual(draft.request(order: "order")?.body["protectedQty"], .number(5))
        var qc = ContractChange(.quality(event), version: 7, lineId: "line")
        qc.evidence = "Checked"
        qc.confirmed = true
        XCTAssertNil(qc.request(order: "order"))
        qc.day = "2027-01-01"
        XCTAssertEqual(qc.request(order: "order")?.path, ["order","contract-lines","line","events","event/a","qc-date"])
        XCTAssertEqual(qc.request(order: "order")?.body["saleableDate"], .string("2027-01-01"))
    }

    func testHistoricalMatchingPinsLiveSourceAndKeepsLockedReceiptDates() throws {
        let line = try JSONDecoder().decode(LegacyContractLine.self, from: Data("""
            {"lineId":"legacy:a","skuId":"tire","skuLabel":"Tire",
             "nativeSources":[{"containerId":"c","containerLineId":"row","expectedContainerUpdatedAt":"now",
               "nativeReceiptTimestamp":"2026-12-11T12:00:00Z"}],
             "mappingPreview":{"shipments":[{"containerLineId":"row","containerUpdatedAt":"now",
               "shippedQty":24,"receivedQty":23,"receiptDate":"2026-12-11"}]},
             "latestDraft":{"mapping":{"sourceEvidence":"Order","shipments":[{"containerLineId":"row",
               "containerUpdatedAt":"then","shippedQty":99,"receivedQty":99,"receiptDate":"2026-11-01",
               "sourceEvidence":"Packing list"}]}}}
            """.utf8))
        let draft = ContractMappingDraft(line: line, targets: [])
        let data = try XCTUnwrap(draft.body(order: "order", version: 10))
        XCTAssertEqual(data["totalQty"], .null)
        XCTAssertEqual(data["cancelledUnshippedQty"], .null)
        guard case .array(let sources) = data["shipments"], case .object(let source) = sources.first else {
            return XCTFail("Missing shipment")
        }
        XCTAssertEqual(source["containerUpdatedAt"], .string("now"))
        XCTAssertEqual(source["receivedQty"], .number(23))
        XCTAssertEqual(source["receiptDate"], .string("2026-12-11"))
        XCTAssertEqual(source["sourceEvidence"], .string("Packing list"))
        XCTAssertEqual(source["shipmentDate"], .null)
    }

    func testMappingPreviewApprovalIsBoundToOrderAndRevision() {
        let preview = MappingPreview(purchaseOrderId: "order", status: "VALID_READ_ONLY_PREVIEW",
            expectedPurchaseOrderVersion: 8, readOnly: true, canApply: true, errors: [], quantities: nil, unknownDates: [])
        XCTAssertFalse(preview.approves(order: "different", version: 8))
        XCTAssertFalse(preview.approves(order: "order", version: 9))
        XCTAssertTrue(preview.approves(order: "order", version: 8))
    }
}

extension WebParityTests {
    private func returnable() -> Returnable {
        .init(saleId: "sale", saleRef: nil, saleStatus: "PAID", taxRate: 0.07, originalPaymentMethodId: nil,
              originalPaymentMethodName: nil, lines: [.init(saleLineId: "item", skuId: "old", description: "Tire",
                  unitPrice: 100, qtySold: 4, qtyAlreadyReturned: 2, qtyRemaining: 2)],
              customerId: "customer", remainingDeliveryFee: 20)
    }

    func testDeliveryOnlyRefundAndRestockingLimits() throws {
        var draft = ReturnOptions()
        func input(_ qty: Int) -> CreateReturnInput? {
            draft.input(for: returnable(), quantities: ["item": qty], refund: "STORE_CREDIT", tender: nil,
                        reason: "Shipping adjustment", notes: nil)
        }
        XCTAssertNil(input(0))
        draft.delivery = "20.01"
        XCTAssertNil(input(0))
        draft.delivery = "20"
        let feeOnly = try XCTUnwrap(input(0))
        XCTAssertEqual(feeOnly.deliveryFeeRefund, 20)
        XCTAssertTrue(feeOnly.lines.isEmpty)
        draft.fees = "21.41"
        XCTAssertNil(input(0))
        XCTAssertNil(input(3))
        draft.scrap = ["item"]
        XCTAssertEqual(input(2)?.lines.first?.inventoryDisposition, "SCRAP")
        draft.type = "EXCHANGE"
        XCTAssertNil(input(0))
        XCTAssertNil(input(1))
    }

    func testWarrantyReplacementAndSupplierClaimSuppressCashAndFees() throws {
        var draft = ReturnOptions()
        draft.type = "WARRANTY"
        draft.disposition = "SUPPLIER_CLAIM"
        draft.warrantyReplace = true
        draft.delivery = "10.00"
        draft.fees = "7.25"
        draft.replacements = [.init(id: "new", title: "Tire", price: "91.25", canEdit: false)]
        func input() -> CreateReturnInput? {
            draft.input(for: returnable(), quantities: ["item": 1], refund: "CASH",
                        tender: "cash", reason: nil, notes: nil)
        }
        XCTAssertNil(input())
        draft.supplier = "warehouse"
        let claim = try XCTUnwrap(input())
        XCTAssertEqual(claim.deliveryFeeRefund, 0)
        XCTAssertEqual(claim.restockingFee, 0)
        XCTAssertEqual(claim.refundMethod, "STORE_CREDIT")
        XCTAssertNil(claim.paymentMethodId)
        XCTAssertNil(claim.replacementLines?.first?.unitPrice)
        XCTAssertEqual(claim.supplierId, "warehouse")
        draft.type = "EXCHANGE"
        XCTAssertNil(input()?.supplierId)
        XCTAssertEqual(input()?.deliveryFeeRefund, 10)
        XCTAssertEqual(input()?.restockingFee, 7.25)
    }
}

extension WebParityTests {
    func testInvoiceCorrectionRequiresDirectAuthorityForCardRefunds() throws {
        let auth = AuthStore(api: APIClient())
        func staff(_ direct: Bool) -> SessionUser {
            SessionUser(id: "staff", email: "staff@example.invalid", fullName: "Staff",
                roleId: "staff", roleName: "Staff", homeWarehouse: nil, isAdmin: false,
                permissions: direct ? ["sales.view", "payments.reverse"] : ["sales.view"],
                approvalPermissions: direct ? [] : ["payments.reverse"], mfaMethod: nil)
        }
        let manual = try JSONDecoder().decode(InvoicePayment.self, from: Data("""
            {"id":"a","amount":"22.50","status":"SETTLED"}
            """.utf8))
        let card = try JSONDecoder().decode(InvoicePayment.self, from: Data("""
            {"id":"b","amount":"20.00","status":"SETTLED","processor":"STRIPE","externalId":"pi_test","surchargeAmount":"0.70"}
            """.utf8))
        auth.user = staff(false)
        XCTAssertEqual(manual.correction(auth, pending: []), .request)
        XCTAssertNil(card.correction(auth, pending: []))
        auth.user = staff(true)
        XCTAssertEqual(manual.correction(auth, pending: []), .reverse)
        XCTAssertEqual(card.correction(auth, pending: []), .refund)
        XCTAssertEqual(card.surchargeAmount, "0.70")
        let incomplete = try JSONDecoder().decode(InvoicePayment.self, from: Data("""
            {"id":"c","amount":"20.00","status":"SETTLED","processor":"STRIPE"}
            """.utf8))
        XCTAssertNil(incomplete.correction(auth, pending: []))
        XCTAssertNil(manual.correction(auth, pending: ["a"]))
        XCTAssertNil(card.correction(auth, pending: ["b"]))
    }

    func testInvoiceCorrectionRejectsUnsettledAndInvalidAmounts() {
        let auth = AuthStore(api: APIClient())
        auth.user = SessionUser(id: "admin", email: "admin@example.invalid", fullName: "Admin",
            roleId: "admin", roleName: "Admin", homeWarehouse: nil, isAdmin: true,
            permissions: [], approvalPermissions: [], mfaMethod: nil)
        for (status, amount) in [("REVERSED", "12"), ("PENDING", "12"), ("SETTLED", "0"), ("SETTLED", "NaN")] {
            let payment = InvoicePayment(id: "p", externalId: nil, amount: amount, status: status,
                createdAt: nil, reference: nil, note: nil, processor: nil, paymentMethod: nil)
            XCTAssertNil(payment.correction(auth, pending: []))
        }
    }
}
