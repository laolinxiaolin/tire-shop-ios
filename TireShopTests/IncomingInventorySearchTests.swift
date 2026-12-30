import XCTest
@testable import TireShop

final class IncomingInventorySearchTests: XCTestCase {
    func testContainerSearchKeepsSupplierReferenceAndPage() async throws {
        let result = try await api().incoming(q: "  LR+A & 轮胎  ", page: 3, pageSize: 25)
        XCTAssertEqual(result.page, 3)
        XCTAssertEqual(result.pageSize, 25)
        XCTAssertEqual(result.items.first?.container.reference, "LR+A & 轮胎")
    }

    @MainActor
    func testCombinedSearchKeepsQueryOnNextPageAndResetsWhenCleared() async throws {
        let api = self.api()
        let pages = PagedListStore<IncomingInventoryCombined, String>(pageSize: 1) { q, page, size in
            try await api.incomingCombined(q: q, page: page, pageSize: size)
        }
        await pages.reload(scope: "  295/75R22.5 +  ")
        XCTAssertTrue(pages.hasMore)
        await pages.loadMore()
        XCTAssertEqual(pages.items.map(\.id), ["sku-1", "sku-2"])
        XCTAssertEqual(pages.items.map(\.sku.sku), ["295/75R22.5 +", "295/75R22.5 +"])
        XCTAssertFalse(pages.hasMore)
        await pages.reload(scope: " \n ")
        XCTAssertEqual(pages.items.map(\.id), ["sku-1"])
        XCTAssertEqual(pages.items.first?.sku.sku, "unfiltered")
    }

    func testBlankContainerSearchOmitsQuery() async throws {
        let result = try await api().incoming(q: " \t ", page: 1, pageSize: 100)
        XCTAssertEqual(result.items.first?.container.reference, "unfiltered")
    }

    private func api() -> ContainersAPI {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [IncomingSearchProtocol.self]
        return ContainersAPI(client: APIClient(session: URLSession(configuration: configuration)))
    }
}

private final class IncomingSearchProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(request.httpMethod, "GET")
            // Match the server's form-style query parsing, including literal plus signs.
            var components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%20")
            func value(_ key: String) -> String? {
                components.queryItems?.first { $0.name == key }?.value
            }
            let page = try XCTUnwrap(value("page").flatMap(Int.init))
            let size = try XCTUnwrap(value("pageSize").flatMap(Int.init))
            let query = value("q") ?? "unfiltered"
            let sku = ["id": "sku-\(page)", "sku": query, "brand": "Road", "model": "A", "size": "11R22.5"]
            let row: [String: Any]
            let total: Int
            switch url.path {
            case "/api/containers/incoming":
                row = [
                    "id": "line", "qty": 8, "sku": sku,
                    "container": [
                        "id": "container", "reference": query, "status": "ORDERED", "location": "MAIN",
                        "supplier": ["id": "supplier", "name": "Factory"]
                    ] as [String: Any]
                ]
                total = (page - 1) * size + 1
            case "/api/containers/incoming/combined":
                row = [
                    "sku": sku, "totalQty": 8, "purchaseOrderCount": 1,
                    "orderedQty": 8, "inTransitQty": 0, "arrivedQty": 0
                ]
                total = 2
            default:
                throw URLError(.unsupportedURL)
            }
            let data = try JSONSerialization.data(withJSONObject: [
                "items": [row], "total": total, "page": page, "pageSize": size
            ] as [String: Any])
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
