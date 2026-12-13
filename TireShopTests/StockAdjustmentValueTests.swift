import XCTest
@testable import TireShop

final class StockAdjustmentValueTests: XCTestCase {
    func testSingleItemPreviewAppliesDirectionAndAllowsBlankDraft() throws {
        let blank = try XCTUnwrap(StockAdjustmentValue.preview(quantity: "", adding: true, onHand: 5))
        XCTAssertEqual(blank.delta, 0)
        XCTAssertEqual(blank.resulting, 5)
        let removal = try XCTUnwrap(StockAdjustmentValue.preview(quantity: "3", adding: false, onHand: 5))
        XCTAssertEqual(removal.delta, -3)
        XCTAssertEqual(removal.resulting, 2)
        let addition = StockAdjustmentValue.preview(quantity: "1", adding: true, onHand: Int.max - 1)
        XCTAssertEqual(addition?.resulting, Int.max)
    }

    func testSingleItemPreviewRejectsInvalidQuantitiesAndOverflow() {
        for invalid in ["0", "-2", "1.5", "abc", String(Int.max) + "0"] {
            XCTAssertNil(StockAdjustmentValue.preview(quantity: invalid, adding: false, onHand: 10))
        }
        XCTAssertNil(StockAdjustmentValue.preview(quantity: String(Int.max), adding: true, onHand: 1))
        XCTAssertNil(StockAdjustmentValue.preview(quantity: "1", adding: false, onHand: Int.min))
    }

    func testInvalidNonblankQuantityCannotBecomeANoChangeAdjustment() {
        for value in ["12.5", "abc", "1,000", "9223372036854775808"] {
            XCTAssertThrowsError(try StockAdjustmentValue.delta(value, counted: false, onHand: 10))
            XCTAssertThrowsError(try StockAdjustmentValue.delta(value, counted: true, onHand: 10))
        }
    }

    func testZeroPhysicalCountIsDistinctFromUntouchedBlankRow() throws {
        XCTAssertEqual(try StockAdjustmentValue.delta("0", counted: true, onHand: 10), -10)
        XCTAssertEqual(try StockAdjustmentValue.delta("  ", counted: true, onHand: 10), 0)
        XCTAssertEqual(try StockAdjustmentValue.delta("12", counted: true, onHand: 10), 2)
        XCTAssertThrowsError(try StockAdjustmentValue.delta("-1", counted: true, onHand: 10))
    }

    func testSignedStockChangesAndQuantityOverflowAreHandled() throws {
        XCTAssertEqual(try StockAdjustmentValue.delta(" -2 ", counted: false, onHand: 10), -2)
        XCTAssertEqual(try StockAdjustmentValue.delta("+3", counted: false, onHand: 10), 3)
        XCTAssertThrowsError(try StockAdjustmentValue.delta(String(Int.max), counted: false, onHand: 1))
        XCTAssertThrowsError(try StockAdjustmentValue.delta(String(Int.max), counted: true, onHand: -1))
    }
}
