import XCTest
@testable import TireShop

final class InventoryCountEntryTests: XCTestCase {
    func testVersionedRecountRequiresLiveBookTokenAndServerAcknowledgement() throws {
        let json = """
        {"id":"count","location":"MAIN","createdAt":"2026-01-10","status":"OPEN",
         "sheetRevision":3,"pendingApproval":false,"costVariance":null,
         "lines":[{"id":"A","countId":"count","skuId":"sku","expectedQty":10,"unitCost":null,
         "entryVersion":3,"bookRevision":null,"needsRecount":true,"recountRevision":91,
         "countExpr":"11","countedQty":11,
         "sku":{"id":"sku","sku":"T","brand":"West","model":"U","size":"20","category":"TIRE","position":"ALL"}}]}
        """
        func decode(_ text: String) throws -> InventoryCountDetail {
            try JSONDecoder().decode(InventoryCountDetail.self, from: Data(text.utf8))
        }
        let detail = try decode(json)
        let line = try XCTUnwrap(detail.lines.first)
        XCTAssertFalse(detail.canPost)
        XCTAssertEqual(detail.reviewedRevision, 3)
        XCTAssertNil(InventoryCountProgress(lines: detail.lines, edits: [:]).cost)
        XCTAssertNil(InventoryCountExpression("11", line: line))
        XCTAssertNil(InventoryCountExpression("", line: line, recount: true))
        let recount = try XCTUnwrap(InventoryCountExpression("11", line: line, recount: true))
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(recount)) as? [String: Any])
        XCTAssertTrue(payload["bookRevision"] is NSNull)
        XCTAssertEqual(payload["entryVersion"] as? Int, 3)
        XCTAssertEqual(payload["recountRevision"] as? Int, 91)
        let saved = InventoryCountSaveResult(id: "A", countId: "count", countExpr: "11", countedQty: 11, entryVersion: 4, bookRevision: 91)
        XCTAssertTrue(saved.accepts(recount, count: "count", line: "A"))
        XCTAssertFalse(saved.accepts(recount, count: "other", line: "A"))
        let next = json.replacingOccurrences(of: #""sheetRevision":3"#, with: #""sheetRevision":4"#)
        XCTAssertThrowsError(try decode(next))
        var fresh = try decode(next.replacingOccurrences(of: #""entryVersion":3"#, with: #""entryVersion":4"#)
            .replacingOccurrences(of: #""bookRevision":null"#, with: #""bookRevision":91"#)
            .replacingOccurrences(of: #""needsRecount":true"#, with: #""needsRecount":false"#))
        XCTAssertTrue(fresh.matches(detail, edits: ["A": "11"], requireSaved: true, recount: "A"))
        XCTAssertFalse(fresh.matches(detail, edits: ["A": "11"], requireSaved: true))
        XCTAssertTrue(fresh.canPost)
        fresh.pendingApproval = true
        XCTAssertFalse(fresh.canPost)
    }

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
