import XCTest
@testable import TireShop

final class WorkbookExportTests: XCTestCase {
    func testExplicitSelectionCannotBecomeAnUnfilteredExport() throws {
        for kind in [WorkbookRecords.customers, .suppliers, .containers] {
            let all = WorkbookExport.records(kind, ids: nil)
            XCTAssertEqual(all.path, "/\(kind.rawValue)/export")
            XCTAssertEqual(all.filename, "\(kind.rawValue).xlsx")
            for invalid: Set<String> in [[], [""], ["  "], ["id", "no,commas"], [" leading-space"]] {
                XCTAssertNil(WorkbookExport.records(kind, ids: invalid).path)
            }
            let selected = WorkbookExport.records(kind, ids: ["car+1", "a&b"])
            XCTAssertEqual(selected.path, "/\(kind.rawValue)/export?ids=a%26b,car%2B1")
        }
    }

    func testFinancialExportsUseTheirOwnReportAndShopDay() {
        XCTAssertEqual(WorkbookExport.receivables.path, "/receivables/export")
        XCTAssertEqual(WorkbookExport.payables.path, "/payables/export")
        XCTAssertEqual(WorkbookExport.trialBalance.path, "/accounting/export")
        XCTAssertEqual(WorkbookExport.cashAccounts.path, "/accounting/cash-accounts/export")
        XCTAssertEqual(WorkbookExport.eod("2026-03-08").path, "/accounting/reports/eod/export?date=2026-03-08")
        XCTAssertEqual(WorkbookExport.eod("2026-03-08").filename, "eod-report-2026-03-08.xlsx")
        XCTAssertNil(WorkbookExport.eod("2026-02-29").path)
        XCTAssertNil(WorkbookExport.eod("").path)
    }

    func testSelectedExportFitsRequestLineAfterPercentEncoding() {
        let ids = (0..<350).map { String(format: "c%024d", $0) }
        XCTAssertNotNil(WorkbookExport.records(.customers, ids: Set(ids.prefix(300))).path)
        XCTAssertNil(WorkbookExport.records(.customers, ids: Set(ids)).path)
        XCTAssertNil(WorkbookExport.records(.containers, ids: [String(repeating: "+", count: 3_000)]).path)
        XCTAssertEqual(WorkbookExport.records(.customers, ids: nil).path, "/customers/export")
    }

    func testCommissionDatesAndStatusMatchAcrossListAndExport() async throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let start = try XCTUnwrap(ShopClock.date(fromDayString: "2026-03-01", in: zone))
        let end = try XCTUnwrap(ShopClock.date(fromDayString: "2026-03-08", in: zone))
        let period = SalesDateWindow(from: start, to: end, timeZone: zone)
        let request = WorkbookExport.commissions(.init(period: period, status: "PAID"))
        XCTAssertEqual(request.filename, "commissions-2026-03-01_2026-03-08.xlsx")
        let components = try XCTUnwrap(request.path.flatMap { URLComponents(string: $0) })
        XCTAssertEqual(components.path, "/employees/commissions/export")
        XCTAssertEqual(Set(components.queryItems ?? []), Set(CommissionListStub.filters))
        let all = WorkbookExport.commissions(.init(period: period, status: nil))
        XCTAssertFalse(try XCTUnwrap(all.path).contains("status"))
        let reversed = SalesDateWindow(from: end, to: start, timeZone: zone)
        XCTAssertNil(WorkbookExport.commissions(.init(period: reversed, status: nil)).path)

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CommissionListStub.self]
        let api = CommissionsAPI(client: APIClient(session: URLSession(configuration: config)))
        let page = try await api.list(status: "PAID", period: period, page: 2, pageSize: 25)
        XCTAssertEqual(page.items.map(\.ledgerDate), ["2026-03-02T15:00:00Z", "2026-03-08T16:00:00Z"])
        let history = try await api.list(employeeId: "emp", pageSize: 50)
        XCTAssertTrue(history.items.isEmpty, "An employee's recent history must not inherit the ledger's filters")
    }

    @MainActor
    func testExportsObserveCurrentPermissionsAndRejectDemoSessions() {
        let auth = AuthStore(api: APIClient(session: URLSession(configuration: .ephemeral)))
        let selected = WorkbookExport.records(.customers, ids: ["a"])
        let ledger = WorkbookExport.commissions(.init(period: .init(from: Date(), to: Date()), status: nil))
        XCTAssertFalse(selected.isAllowed(auth))
        func setUser(_ permissions: [String], demo: Bool = false) {
            auth.user = SessionUser(id: "u", email: "u@example.invalid", fullName: "User", roleId: "r",
                                    roleName: "Staff", homeWarehouse: nil, isAdmin: false, permissions: permissions,
                                    approvalPermissions: [], mfaMethod: nil, demo: demo)
        }
        setUser(["customers.view", "accounting.view", "employees.view", "payables.view"])
        XCTAssertTrue(selected.isAllowed(auth))
        XCTAssertFalse(WorkbookExport.records(.containers, ids: nil).isAllowed(auth))
        XCTAssertTrue(WorkbookExport.cashAccounts.isAllowed(auth))
        XCTAssertTrue(WorkbookExport.trialBalance.isAllowed(auth))
        XCTAssertFalse(WorkbookExport.eod("2026-10-01").isAllowed(auth))
        XCTAssertTrue(WorkbookExport.payables.isAllowed(auth))
        XCTAssertFalse(WorkbookExport.receivables.isAllowed(auth))
        XCTAssertFalse(ledger.isAllowed(auth))

        let global = ["sales.viewAll", "accounting.view", "employees.view", "purchasing.view", "receivables.view"]
        setUser(global)
        XCTAssertFalse(selected.isAllowed(auth))
        XCTAssertTrue(WorkbookExport.records(.suppliers, ids: nil).isAllowed(auth))
        XCTAssertTrue(WorkbookExport.eod("2026-10-01").isAllowed(auth))
        XCTAssertTrue(ledger.isAllowed(auth))
        XCTAssertTrue(WorkbookExport.receivables.isAllowed(auth))
        setUser(global, demo: true)
        XCTAssertFalse(ledger.isAllowed(auth))
        XCTAssertFalse(WorkbookExport.receivables.isAllowed(auth))
    }
}

private final class CommissionListStub: URLProtocol {
    static let filters = [
        URLQueryItem(name: "from", value: "2026-03-01"),
        URLQueryItem(name: "to", value: "2026-03-08"),
        URLQueryItem(name: "status", value: "PAID")
    ]

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, url.path == "/api/employees/commissions", request.httpMethod == "GET",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let result: String
        if items.contains(URLQueryItem(name: "employeeId", value: "emp")) {
            XCTAssertEqual(items.count, 2)
            result = #"{"items":[],"total":0,"page":1,"pageSize":50}"#
        } else {
            XCTAssertEqual(Set(items), Set(Self.filters + [
                URLQueryItem(name: "page", value: "2"), URLQueryItem(name: "pageSize", value: "25")
            ]))
            let fields = #""employeeId":"emp","status":"PAID","basis":"REVENUE","amount":5,"rate":0.05,"basisAmount":100,"createdAt":"2026-03-08T16:00:00Z""#
            result = """
            {"page":2,"pageSize":25,"total":27,"items":[
                {"id":"sale","saleDate":"2026-03-02T15:00:00Z",\(fields)},
                {"id":"rollover",\(fields)}
            ]}
            """
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(result.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
