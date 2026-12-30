import XCTest
@testable import TireShop

@MainActor
final class ApprovalHistoryTests: XCTestCase {
    private func request(_ id: String, status: String, decidedAt: String) throws -> ApprovalRequest {
        try JSONDecoder().decode(ApprovalRequest.self, from: Data("""
        {"id":"\(id)","action":"inventory.adjust","status":"\(status)","requestedById":"user",
         "requestedBy":{"id":"user","fullName":"User","email":"user@example.com"},
         "requestedAt":"2026-09-01T12:00:00Z","decidedAt":"\(decidedAt)"}
        """.utf8))
    }

    func testPendingQueueUsesServerPageSizeAndDeduplicatesOverlappingPages() async throws {
        var visited: [Int] = []
        let rows: [ApprovalRequest] = try await ApprovalHistoryLoader.allPages { page, _ in
            visited.append(page)
            let ids = page == 1 ? ["one", "two"] : ["two", "three"]
            return Paged(items: try ids.map { try self.request($0, status: "PENDING", decidedAt: "") },
                         total: 4, page: page, pageSize: 2)
        }
        XCTAssertEqual(visited, [1, 2])
        XCTAssertEqual(rows.map(\.id), ["one", "two", "three"])
    }

    func testNestedApprovalDetailsShowEachBillAndItsAmount() {
        let rows = ApprovalContextFields.rows(.object(["bills": .array([
            .object(["amount": .number(1.23), "description": .string("Freight")]),
            .object(["amount": .number(50), "description": .string("Supplier")])
        ])]))
        XCTAssertEqual(rows.count, 4)
        XCTAssertEqual(rows.first?.0, "Bills 1 · Amount")
        XCTAssertEqual(rows.first?.1, AppFormat.money(1.23))
        XCTAssertEqual(rows.last?.1, "Supplier")
    }

    func testGeneralSettingsOnlyPatchFieldsChangedByThisOperator() throws {
        let settings = GeneralSettings(timezone: "UTC", defaultTaxRate: 0.08, storefrontLocation: "MAIN", storefrontHideOutOfStock: false)
        let patch = settings.changes(timezone: "UTC", tax: 0.08, location: "MAIN", hideSoldOut: true)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(patch)) as? [String: Bool])
        XCTAssertEqual(payload, ["storefrontHideOutOfStock": true])
    }

    func testHistoryFetchesEveryDecidedStatusAndLaterPagesInDecisionOrder() async throws {
        var requests: [String: [Int]] = [:]
        let rows = try await ApprovalHistoryLoader.load { status, page, size in
            XCTAssertEqual(size, 50)
            XCTAssertNotEqual(status, "PENDING")
            requests[status, default: []].append(page)
            switch status {
            case "EXECUTED":
                let ids = page == 1 ? (0..<50).map { "executed-\($0)" } : ["past-first-page"]
                return Paged(items: try ids.map { try self.request($0, status: status, decidedAt: "2026-09-20T12:00:00Z") },
                    total: 51, page: page, pageSize: size)
            case "DENIED":
                return Paged(items: [try self.request("new-denial", status: status, decidedAt: "2026-09-21T12:00:00Z")],
                    total: 1, page: page, pageSize: size)
            default:
                return Paged(items: [], total: 0, page: page, pageSize: size)
            }
        }
        XCTAssertEqual(Set(requests.keys), ["EXECUTED", "DENIED", "CANCELLED", "FAILED"])
        XCTAssertEqual(requests["EXECUTED"], [1, 2])
        XCTAssertEqual(rows.count, 52)
        XCTAssertEqual(rows.first?.id, "new-denial")
        XCTAssertTrue(rows.contains { $0.id == "past-first-page" })
    }

    func testLaterPageFailureDoesNotSilentlyPresentIncompleteHistory() async throws {
        do {
            _ = try await ApprovalHistoryLoader.load { status, page, size in
                if status == "EXECUTED" {
                    if page == 2 { throw URLError(.notConnectedToInternet) }
                    return Paged(items: [try self.request("first", status: status, decidedAt: "2026-09-20T12:00:00Z")],
                        total: 51, page: page, pageSize: size)
                }
                return Paged(items: [], total: 0, page: page, pageSize: size)
            }
            XCTFail("A failed page must offer retry instead of claiming history is complete")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet)
        }
    }
}
