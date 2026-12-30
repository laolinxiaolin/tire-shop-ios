import PDFKit
import XCTest
@testable import TireShop

final class InventoryCountPrintTests: XCTestCase {
    private func fixture(lines: Int) -> InventoryCountDetail {
        let rows = (1...lines).map { index in
            InventoryCountLine(id: "line-\(index)", countId: "internal-count", skuId: String(index), expectedQty: 992233,
                               unitCost: "89123.48", countExpr: "4623+258", countedQty: 4881,
                               sku: .init(id: String(index), sku: String(format: "ITEM%03d", index),
                                          brand: "Example", model: "Road", size: "295/75R22.5", category: "TBR", position: "STEER"))
        }
        return InventoryCountDetail(id: "internal-count", ref: "CNT451", status: "OPEN", scopeCategory: "TBR",
                                    scopePosition: "STEER", location: "MAIN", notes: "Private note", costVariance: "54431.98",
                                    postedAt: nil, voidedAt: nil, createdAt: "2026-12-19T16:00:00Z",
                                    count: CountLines(lines: lines), lines: rows)
    }

    func testBlindSheetsRepeatHeadersAndPreserveOrderAcrossPageBoundaries() throws {
        let data = InventoryCountSheet(count: fixture(lines: 25), chinese: false).render()
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(pdf.pageCount, 3)
        for index in 0..<pdf.pageCount {
            let page = try XCTUnwrap(pdf.page(at: index))
            XCTAssertEqual(page.bounds(for: .mediaBox).size, CGSize(width: 612, height: 792))
            let text = try XCTUnwrap(page.string)
            XCTAssertTrue(text.contains("CNT451"))
            XCTAssertTrue(text.contains("MAIN"))
            XCTAssertTrue(text.contains("Counted by"))
            XCTAssertTrue(text.contains(String(format: "ITEM%03d", index * 12 + 1)))
        }
        let text = try XCTUnwrap(pdf.string)
        for n in 1...25 { XCTAssertEqual(text.components(separatedBy: String(format: "ITEM%03d", n)).count, 2) }
        for hidden in ["992233", "89123.48", "4623+258", "4881", "Private note", "54431.98", "internal-count"] {
            XCTAssertFalse(text.contains(hidden))
        }
    }

    func testExactPageFitAndChineseHeading() throws {
        let snapshot = InventoryCountSheet(count: fixture(lines: 12), chinese: true)
        XCTAssertEqual(snapshot.title, "库存盘点表 #CNT451")
        XCTAssertEqual(snapshot.scope, "TBR · STEER")
        XCTAssertEqual(snapshot.rows.first?.size, "295/75R22.5")
        XCTAssertEqual(try XCTUnwrap(PDFDocument(data: snapshot.render())).pageCount, 1)
    }
}
