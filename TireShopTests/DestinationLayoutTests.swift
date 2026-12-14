import SwiftUI
import UIKit
import XCTest
@testable import TireShop

/// Exercise each registered screen in its real navigation shell, including
/// forms, list chrome and the recovery path for reports without local data.
@MainActor
final class DestinationLayoutTests: XCTestCase {
    private struct Layout {
        let name: String
        let size: CGSize
        let type: DynamicTypeSize
        let language: AppLanguage
    }

    func testDestinationLayouts() async throws {
        let defaults = UserDefaults.standard
        let language = defaults.object(forKey: "ts_lang")
        let server = defaults.object(forKey: "ts_server_url")
        let timeZone = defaults.object(forKey: "tireShop.shopTimeZone")
        guard URLProtocol.registerClass(LayoutProtocol.self) else { return XCTFail("Could not install fixtures") }
        defer {
            URLProtocol.unregisterClass(LayoutProtocol.self)
            defaults.set(language, forKey: "ts_lang")
            defaults.set(server, forKey: "ts_server_url")
            defaults.set(timeZone, forKey: "tireShop.shopTimeZone")
        }
        guard Server.setBaseURL("https://layout.invalid") else { return XCTFail("Invalid fixture host") }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let parent = UIViewController()
        window.rootViewController = parent
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LayoutProtocol.self]
        let auth = AuthStore(api: APIClient(session: URLSession(configuration: config)), storage: LayoutStorage())
        auth.user = SessionUser(id: "layout", email: "user@example.invalid", fullName: "Taylor Lee",
            roleId: "admin", roleName: "Admin", homeWarehouse: "MAIN", isAdmin: true,
            permissions: [], approvalPermissions: [], mfaMethod: nil)
        auth.ready = true

        let routes: [(String, AppRoute)] = [
            ("profile", .profile), ("customizeTabs", .customizeTabs), ("skuPicker", .skuPicker),
            ("customerPicker", .customerPicker), ("newCustomer", .newCustomer), ("newSku", .skuForm(nil)),
            ("skuDetail", .skuDetail("fixture")), ("adjustStock", .adjustStock("fixture")),
            ("newCount", .newInventoryCount), ("newTransfer", .newTransfer),
            ("newPayment", .paymentApplicationEditor(id: nil, vendorId: nil)),
            ("bestSellers", .bestSellers(months: 1, warehouse: nil)),
            ("customerDetail", .customerDetail(id: "fixture", name: "Fleet customer"))
        ]
        let layouts = [
            Layout(name: "small", size: .init(width: 375, height: 667), type: .xSmall, language: .zh),
            Layout(name: "phone", size: .init(width: 390, height: 844), type: .large, language: .en),
            Layout(name: "zoom", size: .init(width: 320, height: 640), type: .accessibility5, language: .en),
            Layout(name: "landscape", size: .init(width: 568, height: 288), type: .accessibility2, language: .zh),
            Layout(name: "tablet", size: .init(width: 834, height: 1000), type: .xxxLarge, language: .en)
        ]
        let i18n = I18nStore()
        for layout in layouts {
            i18n.setLanguage(layout.language)
            window.overrideUserInterfaceStyle = layout.language == .zh ? .dark : .light
            let directory = NavigationShell(title: i18n.t("nav.more"), pathOwner: AppNavigationModel.moreKey) {
                DestinationDirectory()
            }
            try await check(directory, in: parent, key: "more", auth: auth, i18n: i18n, layout: layout)
            for destination in DestinationRegistry.all {
                let screen = NavigationShell(title: destination.localizedTitle(using: i18n), pathOwner: destination.key) {
                    DestinationView(destination: destination)
                }
                try await check(screen, in: parent, key: destination.key, auth: auth, i18n: i18n, layout: layout)
            }
            for (key, route) in routes {
                let screen = NavigationStack {
                    AppRouteDestinationView(route: route).navigationBarTitleDisplayMode(.inline)
                }
                try await check(screen, in: parent, key: key, auth: auth, i18n: i18n, layout: layout)
            }
        }
    }

    private func check(_ screen: some View, in parent: UIViewController, key: String, auth: AuthStore,
                       i18n: I18nStore, layout: Layout) async throws {
        let name = "\(layout.name)-\(key)"
        let content = screen
            .environmentObject(auth)
            .environmentObject(i18n)
            .environmentObject(AppNavigationModel())
            .environmentObject(TabsStore())
            .environmentObject(ShopClockStore())
            .environmentObject(CheckReminderStore())
            .environmentObject(QuoteStore(pricingPolicyLoader: { FleetPricingPolicy(enabled: true) }))
            .environmentObject(ScenePresentationContext())
            .environment(\.locale, layout.language.locale)
            .environment(\.scenePhase, .active)
            .environment(\.dynamicTypeSize, layout.type)
            .environment(\.horizontalSizeClass, layout.size.width >= 700 ? .regular : .compact)
            .environment(\.verticalSizeClass, layout.size.height < 400 ? .compact : .regular)
            .tint(Theme.primary)
        let host = UIHostingController(rootView: content)
        host.safeAreaRegions = []
        parent.addChild(host)
        let view = try XCTUnwrap(host.view)
        view.frame = CGRect(origin: .zero, size: layout.size)
        parent.view.addSubview(view)
        host.didMove(toParent: parent)
        defer {
            host.willMove(toParent: nil)
            view.removeFromSuperview()
            host.removeFromParent()
        }
        view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(140))
        view.layoutIfNeeded()
        XCTAssertEqual(view.bounds.size, layout.size, name)
        let lists = descendants(view).compactMap { $0 as? UIScrollView }.filter {
            $0.bounds.width >= layout.size.width * 0.75 && !$0.isHidden && !($0 is UITextView)
        }
        if ["orders", "returns", "commissions", "workOrders"].contains(key), layout.type < .xxLarge {
            // A refresh control on the pinned horizontal bar can move its
            // buttons behind the navigation bar even when the list fits.
            let filters = try XCTUnwrap(lists.first { !($0 is UICollectionView) }, name)
            XCTAssertNil(filters.refreshControl, "Only the results should pull to refresh: \(name)")
            XCTAssertGreaterThanOrEqual(filters.contentSize.height, 44, name)
            let results = try XCTUnwrap(lists.first { $0 is UICollectionView }, name)
            XCTAssertNotNil(results.refreshControl, "Missing pull-to-refresh: \(name)")
        }
        for list in lists where list is UICollectionView || list.contentSize.height > list.bounds.height + 1 {
            let frame = list.convert(list.bounds, to: view)
            XCTAssertGreaterThanOrEqual(frame.intersection(view.bounds).height, 44, "Unreachable list: \(name)")
            XCTAssertLessThanOrEqual(list.contentSize.width, list.bounds.width + 1, "Horizontal spill: \(name)")
        }
        if ["profile", "customizeTabs", "more", "newCustomer", "newSku", "dashboard", "tapToPay", "purchasing",
            "monthlySales", "eod", "shopSettings", "customerAnalytics", "newTransfer"].contains(key) {
            XCTAssertFalse(lists.isEmpty, "Missing scrollable content: \(name)")
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let capture = UIGraphicsImageRenderer(bounds: view.bounds, format: format).pngData { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("layout-\(name).png")
        try capture.write(to: url)
        print("DESTINATION_SNAPSHOT \(url.path)")
    }

    private func descendants(_ root: UIView) -> [UIView] {
        root.subviews.flatMap { [$0] + descendants($0) }
    }
}

private struct LayoutStorage: SessionStorage {
    func load() throws -> SavedSession? { nil }
    func save(_ session: SavedSession) throws { XCTFail("Unexpected sign-in") }
    func clear() throws {}
}

private final class LayoutProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, url.host == "layout.invalid", request.httpMethod == "GET",
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let customer = """
        {"id":"fixture","name":"North Coast Commercial Fleet Services","company":"Regional transport",
        "phone":"555-0100","taxExempt":false,"accountEnabled":true,"createdAt":"2026-01-01T00:00:00Z"}
        """
        let body: String
        switch url.path {
        case "/api/dashboard/summary":
            body = """
            {"today":{"revenue":128950.75,"saleCount":83},"month":{"revenue":12346750.25,"saleCount":1873},
            "openAR":{"total":2574235.35,"invoiceCount":247},"paidInvoiceCount":14370,"openQuotes":18,
            "lowStockCount":0,"lowStock":[],"topSkus":[],"mostOrderedSkus":[],
            "purchaseContracts":{"contractCount":0,"totalQty":0,"skus":[]},"followUpsDue":6,"atRiskCount":12}
            """
        case "/api/warehouses":
            body = """
            [{"id":"1","code":"MAIN","name":"Central distribution center","isDefault":true,"active":true,"createdAt":"","updatedAt":""}]
            """
        case "/api/inventory/skus":
            body = """
            {"items":[{"id":"fixture","sku":"LTR-29575R225-16PLY","brand":"North Coast","model":"Long Haul Steer",
            "size":"295/75R22.5","category":"TBR","position":"ALL_POSITION","priceRetail":"480.00",
            "priceWholesale":"420.00","priceFleet":"400.00","priceCost":"349.00","reorderPoint":5,"active":true,
            "inventory":[{"id":"1","location":"MAIN","qtyOnHand":115,"qtyReserved":2,"unitCost":"349.00"}]}],
            "total":1,"page":1,"pageSize":100}
            """
        case "/api/customers":
            body = #"{"items":[\#(customer)],"total":1,"page":1,"pageSize":100}"#
        case "/api/customers/fixture":
            body = customer
        case "/api/orders":
            body = """
            {"items":[{"id":"fixture","ref":"ORD-12345678","customerId":"fixture","customer":\(customer),
            "status":"PENDING","location":"MAIN","fulfillment":"PICKUP","subtotal":"128950.75",
            "total":"128950.75","createdAt":"2026-01-01T00:00:00Z","lines":[]}],"total":1,"page":1,"pageSize":50}
            """
        case "/api/sales/best-sellers":
            body = """
            {"items":[{"id":"fixture","sku":"LTR-29575R225-16PLY","brand":"North Coast","model":"Long Haul Steer",
            "size":"295/75R22.5","category":"TBR","position":"ALL_POSITION","qty":128,"saleCount":83,
            "revenue":"128950.75","grossProfit":"8000","onHand":115}],"total":1,"page":1,"pageSize":1000,
            "summary":{"skuCount":1,"qty":128,"saleCount":83,"revenue":"128950.75","grossProfit":"8000"},
            "period":{"months":1,"from":"2026-01-01","to":"2026-01-31","timezone":"America/New_York"},
            "warehouse":{"code":"MAIN","name":"Central distribution center"}}
            """
        case "/api/sales":
            body = """
            {"items":[{"id":"fixture","ref":"INV-12345678","status":"PAID","location":"MAIN","customer":\(customer),
            "customerId":"fixture","subtotal":"128950.75","taxRate":"0","taxAmount":"0","total":"128950.75",
            "createdAt":"2026-01-01T00:00:00Z","lines":[],"tireQty":128,"extraLineCount":0,"grossProfit":"8000",
            "paymentMethods":["CASH"]}],"total":1,"page":1,"pageSize":100}
            """
        case "/api/receivables", "/api/payables":
            body = """
            {"items":[],"total":0,"page":1,"pageSize":25,
            "summary":{"balance":0,"buckets":{"current":0,"b30":0,"b60":0,"b90":0}}}
            """
        case "/api/accounting/reports/undeposited-checks":
            body = #"{"asOf":"2026-01-01","timezone":"America/New_York","items":[],"count":0,"totalAmount":0}"#
        case "/api/accounting/undeposited-checks":
            body = #"{"accountCode":"1000","items":[]}"#
        case "/api/accounting/fet":
            body = #"{"payable":123456.75,"quarters":[],"payments":[],"paidPerQuarter":{}}"#
        case "/api/accounting/reports/eod":
            body = """
            {"date":"2026-01-01","sales":{"items":[],"summary":{"count":0,"subtotal":0,"tax":0,"total":0}},
            "payments":{"items":[],"byMethod":[],"summary":{"count":0,"total":0}},
            "expenses":{"items":[],"total":0},"cashMovement":[],
            "pnl":{"revenue":[],"revenueTotal":0,"expenses":[],"expensesTotal":0,"netIncome":0}}
            """
        case "/api/accounting/reports/pnl":
            body = """
            {"from":"2026-01-01","to":"2026-01-31","revenue":[],"revenueTotal":0,
            "expenses":[],"expensesTotal":0,"netIncome":0}
            """
        case "/api/accounting/reports/monthly-sales":
            body = """
            {"from":"2026-01-01","to":"2026-01-31","rows":[],
            "summary":{"lineCount":0,"qty":0,"amount":0,"salesTax":0,"totalCost":0,"totalFet":0}}
            """
        case "/api/settings/general":
            body = #"{"timezone":"America/New_York","defaultTaxRate":0.07,"storefrontLocation":"MAIN"}"#
        case "/api/settings/branding":
            body = #"{"shopName":"North Coast Commercial"}"#
        case "/api/settings/mail":
            body = #"{"host":"","port":587,"secure":false,"user":"","from":"","fromName":"","hasPassword":false}"#
        case "/api/settings/invoice-template":
            body = #"{"subject":"Invoice","body":"Invoice attached","placeholders":[]}"#
        case "/api/accounting/payment-methods" where url.query == nil:
            body = "[]"
        case "/api/inventory/brands", "/api/brands", "/api/tire-attributes", "/api/users", "/api/roles",
             "/api/permissions", "/api/api-keys", "/api/api-keys/scopes", "/api/services", "/api/work-orders",
             "/api/price-tiers", "/api/customers/fixture/users", "/api/accounting/accounts",
             "/api/accounting/cash-accounts", "/api/accounting/expense-accounts", "/api/crm/assignable-users",
             "/api/payment-applications/open-bill-vendors":
            body = "[]"
        default:
            body = #"{"items":[],"total":0,"page":1,"pageSize":50,"unread":0}"#
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
