import XCTest
@testable import TireShop

final class CustomerOperationsTests: XCTestCase {
    func testMissingApprovalIsDistinctFromRevokedApproval() throws {
        let json = """
        {"id":"1","name":"Casey","priceLevel":"RETAIL","taxExempt":false,
         "accountEnabled":true,"createdAt":"2026-12-01"}
        """
        var customer = try JSONDecoder().decode(Customer.self, from: Data(json.utf8))
        XCTAssertNil(customer.retailOnlinePaymentEnabled)
        customer.retailOnlinePaymentEnabled = false
        let saved = try JSONEncoder().encode(customer)
        let updated = try JSONDecoder().decode(Customer.self, from: saved)
        XCTAssertEqual(updated.retailOnlinePaymentEnabled, false)
        XCTAssertEqual(updated.priceLevel, .retail)
    }

    func testCustomerCreationIncludesAssignmentAndExpirationWithoutPaymentApproval() throws {
        let input = NewCustomerInput(name: "Casey", taxExempt: true, taxExemptNumber: "XYZ",
                                     priceLevel: .retail, taxExemptExpiresAt: "2027-01-01T00:00:00.000Z",
                                     salespersonId: "staff")
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(input)) as? [String: Any])
        XCTAssertEqual(fields["taxExemptExpiresAt"] as? String, "2027-01-01T00:00:00.000Z")
        XCTAssertEqual(fields["salespersonId"] as? String, "staff")
        XCTAssertNil(fields["retailOnlinePaymentEnabled"])
    }

    func testDuplicateLookupTrimsFieldsAndPreservesPlusAndAmpersand() throws {
        XCTAssertNil(CustomerDuplicateQuery(name: "", phone: " ", taxId: nil).path)
        let query = CustomerDuplicateQuery(name: " A&B ", phone: " +14045551234 ", taxId: " ")
        XCTAssertEqual(query.path, "/customers/check-duplicate?name=A%26B&phone=%2B14045551234")
    }

    func testApproveAndRevokeRetailCardPaymentUsingDedicatedMutation() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CustomerApprovalProtocol.self]
        let api = CustomersAPI(client: APIClient(session: URLSession(configuration: config)))
        for enabled in [true, false] {
            let value = try await api.setRetailOnlinePayment(customerId: "retail", enabled: enabled, server: Server.baseURLString)
            XCTAssertEqual(value, enabled)
        }
    }

    @MainActor
    func testAtRiskCustomersCanLoadAdditionalPages() async {
        let pages = PaginatedListStore<AtRiskCustomersPage, String>(pageSize: 1) { _, page, size in
            let customer = AtRiskCustomer(id: String(page), ref: nil, name: "Test", company: nil, email: nil,
                                          lastPurchaseAt: nil, lifetimeSpend: 0, saleCount: 0)
            return AtRiskCustomersPage(items: [customer], total: 2, page: page, pageSize: size, lapsedDays: 45)
        }
        await pages.reload(scope: "staff")
        XCTAssertTrue(pages.hasMore)
        await pages.loadMore()
        XCTAssertEqual(pages.items.map(\.id), ["1", "2"])
        XCTAssertEqual(pages.latestPage?.lapsedDays, 45)
        XCTAssertFalse(pages.hasMore)
    }
}

private final class CustomerApprovalProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, url.path == "/api/customers/retail/retail-online-payment",
              request.httpMethod == "PATCH",
              let fields = try? JSONDecoder().decode([String: Bool].self, from: body()),
              fields.count == 1, let enabled = fields["enabled"],
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{\"retailOnlinePaymentEnabled\":\(enabled)}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func body() -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while true {
            let read = stream.read(&buffer, maxLength: buffer.count)
            guard read > 0 else { return data }
            data.append(buffer, count: read)
        }
    }
}
