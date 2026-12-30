import XCTest
@testable import TireShop

final class ReturnPostingTests: XCTestCase {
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
