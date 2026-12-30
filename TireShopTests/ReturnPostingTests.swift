import XCTest
@testable import TireShop

final class ReturnPostingTests: XCTestCase {
    func testLocalMethodWithoutAccountNameCanCollectButCannotRefund() throws {
        let data = Data(#"{"id":"m","name":"Local card","isActive":true,"canRefund":false,"account":{"code":"1000","type":"ASSET"}}"#.utf8)
        let tender = try JSONDecoder().decode(PaymentMethod.self, from: data)
        XCTAssertEqual(tender.account.code, "1000")
        XCTAssertEqual(tender.account.name, tender.name)
        XCTAssertTrue(ReturnRefundSelection.availableMethods([tender]).isEmpty)
        let settlement = try XCTUnwrap(ReturnDraftSettlement(record: draft(replacement: "105")))
        XCTAssertEqual(settlement.eligible([tender], for: .collect), [tender])
    }

    func testReviewBlocksPendingAndIncompleteExchangeDrafts() throws {
        var exchange = draft()
        exchange.pendingApproval = false
        XCTAssertEqual(exchange.reviewBlock, "MISSING_LINES")
        XCTAssertNil(ReturnDraftSettlement(record: exchange))
        var sale = draft("RETURN")
        sale.pendingApproval = true
        XCTAssertNil(ReturnDraftSettlement(record: sale))
        sale.pendingApproval = false
        sale.draftBlock = "SUPPLIER_CLAIM"
        XCTAssertNil(ReturnDraftSettlement(record: sale))
        let payload = Data(#"{"approvalRequest":{"id":"request"}}"#.utf8)
        let response = try JSONDecoder().decode(ImmediateOrApproval<ReturnRecord>.self, from: payload)
        guard case .approval(let reference) = response else { return XCTFail("Expected an approval request") }
        XCTAssertEqual(reference.id, "request")
    }

    func testCompactReturnDraftAndReplacementPriceDecisions() throws {
        let data = """
        {"id":"draft","saleId":"sale","type":"EXCHANGE","status":"DRAFT","location":"MAIN",
         "restockingFee":"0","refundSubtotal":"15","refundTax":"1.34","refundTotal":"16.34","refundMethod":"STORE_CREDIT",
         "createdAt":"2026-12-30","pendingApproval":false,"draftBlock":"REVIEW_PRICES",
         "lines":[{"id":"A","saleLineId":"B","skuId":"sku","qty":1,"unitRefund":"15","inventoryDisposition":"RESTOCK",
                   "sku":{"sku":"OLD"},"saleLine":{"description":"Old tire"}}],
         "replacementSale":{"id":"new","total":"20","status":"DRAFT","lines":[
            {"id":"line","description":"New tire","sku":"NEXT","qty":1,"unitPrice":"19.00","priceSource":null}]}}
        """
        let record = try JSONDecoder().decode(ReturnRecord.self, from: Data(data.utf8))
        XCTAssertEqual(record.lines.first?.saleLine?.description, "Old tire")
        XCTAssertNil(ReturnDraftSettlement(record: record))
        var price = try XCTUnwrap(record.replacementSale?.lines?.first)
        price.proposedUnitPrice = "18.50"
        XCTAssertNil(record.rebuildInput(prices: [], choices: [:], canOverride: true))
        XCTAssertNil(record.rebuildInput(prices: [price], choices: [:], canOverride: true))
        XCTAssertNil(record.rebuildInput(prices: [price], choices: ["line": true], canOverride: false))
        let input = try XCTUnwrap(record.rebuildInput(prices: [price], choices: ["line": false], canOverride: false))
        XCTAssertEqual(input.reviewedPrices, [.init(lineId: "line", unitPrice: 19, keep: false)])
        price.proposedUnitPrice = nil
        XCTAssertNil(record.rebuildInput(prices: [price], choices: ["line": false], canOverride: false))
    }

    func testExchangeTenderPinsReviewedFeeAndExcludesPaymentGateways() throws {
        let settlement = try XCTUnwrap(ReturnDraftSettlement(record: draft(replacement: "120")))
        let manual = PaymentMethod(id: "card", name: "Manual", feeRate: "0.029", isActive: true,
                                   processor: nil, account: .init(code: "1011", name: "Bank"))
        let choices = [manual, method("gateway", processor: "stripe")]
        XCTAssertEqual(settlement.eligible(choices, for: .collect).map(\.id), ["card"])
        let input = try XCTUnwrap(settlement.input(mode: .collect, methods: choices, selected: "card", depositDay: ""))
        XCTAssertEqual(input.netPayment?.expectedFeeRate, 0.029)
        XCTAssertEqual(input.netPayment?.amount, 20)
    }

    func testAutomaticReplacementPriceAndOriginalTenderArePreserved() throws {
        let sale = Returnable(saleId: "s", saleRef: nil, saleStatus: "PAID", taxRate: 0.09,
            originalPaymentMethodId: "orig", originalPaymentMethodName: "Original",
            lines: [.init(saleLineId: "one", skuId: "old", description: "Old", unitPrice: 20,
                          qtySold: 1, qtyAlreadyReturned: 0, qtyRemaining: 1)])
        var options = ReturnOptions()
        func input() -> CreateReturnInput? {
            options.input(for: sale, quantities: ["one": 1], refund: "ORIGINAL", tender: nil, reason: nil, notes: nil)
        }
        XCTAssertEqual(input()?.paymentMethodId, "orig")
        options.type = "EXCHANGE"
        options.replacements = [.init(id: "new", title: "New", price: "11.50", canEdit: true, retail: "14.00", quoted: "11.50")]
        XCTAssertNil(input()?.replacementLines?.first?.unitPrice)
        options.replacements[0].price = "12"
        XCTAssertEqual(input()?.replacementLines?.first?.unitPrice, 12)
        options.replacements[0].quoted = nil
        XCTAssertNil(input())
    }

    private func draft(_ type: String = "EXCHANGE", replacement: String = "100.00", refund: String = "100.00",
                       delivery: String? = nil, empty: Bool = false, saleId: String = "sale", status: String = "DRAFT") -> ReturnRecord {
        let line = ReturnLine(id: "line", saleLineId: "original", skuId: "sku", qty: 1, unitRefund: refund,
                              inventoryDisposition: "RESTOCK", saleLine: nil, sku: nil)
        return ReturnRecord(id: "draft", ref: nil, saleId: saleId, type: type, status: status, location: "MAIN", reason: nil,
                            notes: nil, restockingFee: "0", refundSubtotal: refund, refundTax: "0", refundTotal: refund,
                            refundMethod: "STORE_CREDIT", paymentMethod: nil, postedAt: nil, voidedAt: nil, createdAt: "2026-01-01",
                            sale: .init(id: "sale", ref: nil, customer: nil),
                            replacementSale: type == "EXCHANGE" ? .init(id: "new", ref: nil, total: replacement, status: "DRAFT") : nil,
                            lines: empty ? [] : [line], deliveryFeeRefund: delivery)
    }

    private func method(_ code: String, active: Bool = true, processor: String? = nil) -> PaymentMethod {
        PaymentMethod(id: code, name: code, feeRate: nil, isActive: active, processor: processor,
                      account: .init(code: code, name: code))
    }

    func testDeliveryOnlyDraftCanPostButOtherEmptyDraftsCannot() {
        let valid = draft("RETURN", refund: "12.50", delivery: "12.50", empty: true)
        XCTAssertEqual(ReturnDraftSettlement(record: valid)?.modes, [.standard])
        XCTAssertNil(ReturnDraftSettlement(record: draft("RETURN", delivery: "0", empty: true)))
        XCTAssertNil(ReturnDraftSettlement(record: draft("EXCHANGE", delivery: "10", empty: true)))
        XCTAssertNil(ReturnDraftSettlement(record: draft("WARRANTY", delivery: "10", empty: true)))
        XCTAssertNil(ReturnDraftSettlement(record: draft("RETURN", delivery: "12.501", empty: true)))
    }

    func testOneCentExchangeRequiresCheckDateOrCanRemainOnInvoice() throws {
        let settlement = try XCTUnwrap(ReturnDraftSettlement(record: draft(replacement: "100.01")))
        let checks = [method("1010")]
        XCTAssertEqual(settlement.modes, [.collect, .invoice])
        XCTAssertNil(settlement.input(mode: .collect, methods: checks, selected: "1010", depositDay: "2026-02-29"))
        let input = try XCTUnwrap(settlement.input(mode: .collect, methods: checks, selected: "1010", depositDay: "2028-02-29"))
        XCTAssertEqual(input.netPayment?.amount, 0.01)
        XCTAssertEqual(input.netPayment?.plannedDepositDate, "2028-02-29")
        XCTAssertNil(input.netRefund)
        let invoice = try XCTUnwrap(settlement.input(mode: .invoice, methods: checks, selected: "1010", depositDay: ""))
        XCTAssertEqual(invoice, PostReturnInput(netPayment: nil, netRefund: nil))
        XCTAssertNil(settlement.input(mode: .refund, methods: checks, selected: "1010", depositDay: ""))
    }

    func testManualRefundExcludesGatewayDisabledAndStoreCredit() throws {
        let settlement = try XCTUnwrap(ReturnDraftSettlement(record: draft(replacement: "90")))
        let methods = [method("2400"), method("1020", processor: "gateway"), method("1005", active: false), method("1000")]
        XCTAssertEqual(settlement.modes, [.refund, .credit])
        XCTAssertEqual(settlement.eligible(methods, for: .refund).map(\.id), ["1000"])
        let input = try XCTUnwrap(settlement.input(mode: .refund, methods: methods, selected: "1000", depositDay: ""))
        XCTAssertNil(input.netPayment)
        XCTAssertEqual(input.netRefund?.paymentMethodId, "1000")
        let credit = try XCTUnwrap(settlement.input(mode: .credit, methods: [], selected: "", depositDay: ""))
        XCTAssertEqual(credit, PostReturnInput(netPayment: nil, netRefund: nil))
    }

    func testStaleOrWrongSaleCannotBePosted() {
        let before = draft()
        XCTAssertEqual(ReturnDraftSettlement(record: before)?.modes, [.even])
        XCTAssertTrue(ReturnDraftSettlement.stillDraft(before, comparedWith: before))
        XCTAssertFalse(ReturnDraftSettlement.stillDraft(draft(replacement: "101"), comparedWith: before))
        XCTAssertFalse(ReturnDraftSettlement.stillDraft(draft(status: "POSTED"), comparedWith: before))
        XCTAssertNil(ReturnDraftSettlement(record: draft(saleId: "another-sale")))
        XCTAssertNil(ReturnDraftSettlement(record: draft(status: "VOID")))
    }
}
