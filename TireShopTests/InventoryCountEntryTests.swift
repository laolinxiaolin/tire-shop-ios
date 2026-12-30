import XCTest
@testable import TireShop

final class InventoryCountEntryTests: XCTestCase {
    func testExpressionsMatchWholeNumberAdditionAndEnforceQuantityLimit() throws {
        XCTAssertEqual(InventoryCountExpression(" 40 + 50 + 10 + 8 ")?.quantity, 108)
        XCTAssertEqual(InventoryCountExpression("0")?.quantity, 0)
        XCTAssertEqual(InventoryCountExpression("01+002")?.quantity, 3)
        XCTAssertEqual(InventoryCountExpression("2147483647")?.quantity, Int(Int32.max))
        for invalid in ["1.5", "-1", "+1", "10+", "1+ +2", "1 2", "1*2", "2147483647+1", "９"] {
            XCTAssertNil(InventoryCountExpression(invalid), invalid)
        }
    }

    func testClearSendsExplicitNullsAndNormalInputOnlySendsExpression() throws {
        let cleared = try XCTUnwrap(InventoryCountExpression(" \n "))
        let body = try JSONDecoder().decode([String: JSONValue].self, from: JSONEncoder().encode(cleared))
        XCTAssertEqual(body, ["countExpr": .null, "countedQty": .null])
        let filled = try XCTUnwrap(InventoryCountExpression(" 4+6 "))
        XCTAssertEqual(try JSONDecoder().decode([String: JSONValue].self, from: JSONEncoder().encode(filled)), ["countExpr": .string("4+6")])
    }

    func testDetailsWithoutCountAndUnenteredLinesDoNotAffectVariance() throws {
        let json = """
        {"id":"count","location":"MAIN","createdAt":"2026-01-10","status":"OPEN","costVariance":"0","lines":[
        {"id":"A","countId":"count","skuId":"sku","expectedQty":10,"unitCost":"12.25",
         "sku":{"id":"sku","sku":"T","brand":"West","model":"U","size":"20","category":"TIRE","position":"ALL"}}]}
        """
        let detail = try JSONDecoder().decode(InventoryCountDetail.self, from: Data(json.utf8))
        XCTAssertEqual(detail.count.lines, 1)
        let empty = InventoryCountProgress(lines: detail.lines, edits: [:])
        XCTAssertEqual(empty.missing, 1)
        XCTAssertEqual(empty.delta, 0)
        let entered = InventoryCountProgress(lines: detail.lines, edits: ["A": "3 + 4"])
        XCTAssertEqual(entered.delta, -3)
        XCTAssertEqual(entered.cost, Decimal(string: "-36.75"))
        XCTAssertEqual(InventoryCountProgress(lines: detail.lines, edits: ["A": "0"]).delta, -10)
        XCTAssertEqual(InventoryCountProgress(lines: detail.lines, edits: ["A": "0-1"]).invalid, 1)
        let committed = json.replacingOccurrences(of: #""expectedQty":10"#, with: #""expectedQty":10,"countExpr":"3+4","countedQty":7"#)
        let saved = try JSONDecoder().decode(InventoryCountDetail.self, from: Data(committed.utf8))
        XCTAssertTrue(saved.matches(detail, edits: ["A": "3+4"], requireSaved: true))
        XCTAssertTrue(detail.matches(detail, edits: ["A": "3+4"], requireSaved: false))
        XCTAssertFalse(detail.matches(detail, edits: ["A": "3+4"], requireSaved: true))
        XCTAssertFalse(saved.matches(detail, edits: ["A": "4+4"], requireSaved: false))
    }

    func testApprovalResponseCanBeReadWithoutFullCount() throws {
        let data = Data(#"{"approvalRequest":{"id":"approval-1"}}"#.utf8)
        let result = try JSONDecoder().decode(ImmediateOrApproval<InventoryCountDetail>.self, from: data)
        guard case .approval(let approval) = result else { return XCTFail() }
        XCTAssertEqual(approval.id, "approval-1")
    }
}
