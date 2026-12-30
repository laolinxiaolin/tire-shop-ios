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
        var horizontalClass: UserInterfaceSizeClass? = nil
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
            ("skuDetail", .skuDetail("fixture")), ("editSku", .skuForm("fixture")), ("adjustStock", .adjustStock("fixture")),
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

        let local = AuthStore(api: APIClient(session: URLSession(configuration: config)), storage: LayoutStorage())
        local.user = SessionUser(id: "local", email: "staff@example.invalid", fullName: "Site manager",
            roleId: "role_manager", roleName: "Manager", homeWarehouse: "NORTH", isAdmin: false,
            permissions: ["inventory.view", "purchasing.view", "purchasing.receive", "customers.manage",
                          "customers.view", "customers.viewAll", "users.manageLocal", "transfers.view", "payments.collect",
                          "sales.view", "sales.viewAll"],
            approvalPermissions: ["inventory.adjust"], mfaMethod: nil,
            warehouseScope: "LOCAL", warehouseId: "2", warehouseCode: "NORTH")
        local.ready = true
        let sales = try XCTUnwrap(DestinationRegistry.destination(for: "sales"))
        let fixture: Customer = try await CustomersAPI(client: APIClient(session: URLSession(configuration: config))).get(id: "fixture")
        for layout in layouts {
            i18n.setLanguage(layout.language)
            window.overrideUserInterfaceStyle = layout.language == .zh ? .dark : .light
            let localSales = NavigationShell(title: sales.localizedTitle(using: i18n), pathOwner: sales.key) {
                DestinationView(destination: sales)
            }
            try await check(localSales, in: parent, key: "localSales", auth: local, i18n: i18n, layout: layout)
            try await check(NavigationStack { WarehouseReceivingScreen() }, in: parent, key: "localReceiving",
                            auth: local, i18n: i18n, layout: layout)
            try await check(NavigationStack { CustomerWarehousePricing(customer: fixture) }, in: parent, key: "warehousePricing",
                            auth: auth, i18n: i18n, layout: layout)
            try await check(UserEditorView(user: nil, roles: [.init(id: "staff", name: "Counter staff", description: nil)],
                                          warehouses: [], onSaved: {}), in: parent, key: "localUser",
                            auth: local, i18n: i18n, layout: layout)
            try await check(NavigationStack { NewCustomerNativeView() }, in: parent, key: "localCustomer",
                            auth: local, i18n: i18n, layout: layout)
        }

        // Exercise the same workflows at the Duo's outer, inner and shared-window
        // sizes. The inner display can be regular even in the taller orientation.
        let duoLayouts = [
            Layout(name: "duo-outer", size: .init(width: 466, height: 678), type: .large, language: .en, horizontalClass: .compact),
            Layout(name: "duo-wide", size: .init(width: 951, height: 669), type: .large, language: .zh, horizontalClass: .regular),
            Layout(name: "duo-tall", size: .init(width: 669, height: 951), type: .large, language: .en, horizontalClass: .regular),
            Layout(name: "duo-shared", size: .init(width: 360, height: 620), type: .accessibility2, language: .zh, horizontalClass: .compact)
        ]
        let quote = try JSONDecoder().decode(Sale.self, from: QuoteDocumentStub.fixture(
            status: "QUOTE", total: "120.00", empty: false, invoiced: false
        ))
        let sample = try await InventoryAPI(client: APIClient(session: URLSession(configuration: config))).getSku(id: "fixture")
        let inventory = InventoryBreakdown(items: [sample], pageSize: 100, location: "MAIN",
                                           selected: [sample.id], matching: nil)
        for layout in duoLayouts {
            i18n.setLanguage(layout.language)
            window.overrideUserInterfaceStyle = layout.language == .zh ? .dark : .light
            for key in ["sales", "newQuote", "inventory", "customers", "purchasing", "commissions", "eod",
                        "retailInquiries", "storefrontSettings", "storefrontVisitors", "replenishment", "suppliers",
                        "warehousePerformance", "accountingPeriods", "stripeClearing", "fetLedger", "fetSources",
                        "contactDirectory", "tiers", "taxData"] {
                let destination = try XCTUnwrap(DestinationRegistry.destination(for: key))
                let screen = NavigationShell(title: destination.localizedTitle(using: i18n), pathOwner: key) {
                    DestinationView(destination: destination)
                }
                try await check(screen, in: parent, key: key, auth: auth, i18n: i18n, layout: layout)
            }
            let columns = TableColumns(.sku, defaults: CatalogField.management)
            try await check(ColumnEditor(columns) { _ in XCTFail("Unexpected preference write") }, in: parent,
                            key: "columnEditor", auth: auth, i18n: i18n, layout: layout)
            try await check(InventoryBreakdownSheet(snapshot: inventory), in: parent, key: "stockSubtotals",
                            auth: auth, i18n: i18n, layout: layout)
            let user = try XCTUnwrap(auth.user)
            try await check(NavigationStack { AccountSettingsView(user: user) }, in: parent, key: "accountSettings",
                            auth: auth, i18n: i18n, layout: layout)
            try await check(NavigationStack { InventoryCountDetailNativeView(id: "count") }, in: parent, key: "countEntry",
                            auth: auth, i18n: i18n, layout: layout)
            try await check(NavigationStack { InvoicePaymentsView(invoiceId: "invoice", reference: "INV-12345") },
                            in: parent, key: "invoiceHistory", auth: auth, i18n: i18n, layout: layout)
            try await check(NavigationStack { PhoneUploadView() }, in: parent, key: "phoneUpload",
                            auth: auth, i18n: i18n, layout: layout)
            try await check(NavigationStack { StartReturnNativeView(saleId: "fixture", saleRef: "INV-10001") },
                            in: parent, key: "returnOptions", auth: auth, i18n: i18n, layout: layout)
            let details = NavigationStack {
                SaleDetailNativeView(id: quote.id, saleLoader: { _ in quote }, skuDetailsLoader: { _ in [:] })
            }
            try await check(details, in: parent, key: "quoteDetail", auth: auth, i18n: i18n, layout: layout)
            try await check(QuoteEmailView(sale: quote), in: parent, key: "quoteEmail", auth: auth, i18n: i18n, layout: layout)
        }
    }

    private func check(_ screen: some View, in parent: UIViewController, key: String, auth: AuthStore,
                       i18n: I18nStore, layout: Layout) async throws {
        let name = "\(layout.name)-\(key)"
        let horizontalClass = layout.horizontalClass ?? (layout.size.width >= 700 ? .regular : .compact)
        let compactHeight = layout.size.height < 400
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
            .environment(\.horizontalSizeClass, horizontalClass)
            .environment(\.verticalSizeClass, compactHeight ? .compact : .regular)
            .tint(Theme.primary)
        let host = UIHostingController(rootView: content)
        host.safeAreaRegions = []
        parent.addChild(host)
        // Navigation bars use UIKit traits even when the SwiftUI environment
        // has already been overridden for an outer-screen or shared window.
        host.traitOverrides.horizontalSizeClass = horizontalClass == .regular ? .regular : .compact
        host.traitOverrides.verticalSizeClass = compactHeight ? .compact : .regular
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
        let scrollViews = descendants(view).compactMap { $0 as? UIScrollView }.filter {
            !$0.isHidden && !($0 is UITextView)
        }
        // Results can extend under the Duo toolbar while the pinned filters
        // stop at the safe area. Compare their widths to the usable window.
        let safeArea = view.window?.safeAreaInsets ?? .zero
        let usableWidth = layout.size.width - safeArea.left - safeArea.right
        // The Sales results occupy only the leading pane on wide screens.
        let isSales = key == "sales" || key == "localSales"
        let lists = scrollViews.filter { $0.bounds.width >= usableWidth * 0.75 || (isSales && $0 is UICollectionView) }
        if isSales {
            let results = try XCTUnwrap(lists.compactMap { $0 as? UICollectionView }.first, "Missing sales results: \(name)")
            if layout.name == "phone" {
                // Phone filters and totals are pinned outside the list. A scope
                // mismatch or decoding error must not pass as a valid empty view.
                let rowCount = (0..<results.numberOfSections).reduce(0) { $0 + results.numberOfItems(inSection: $1) }
                XCTAssertEqual(rowCount, key == "localSales" ? 2 : 3, name)
            }
        }
        if ["orders", "returns", "commissions", "workOrders"].contains(key), layout.type < .xxLarge {
            // A refresh control on the pinned horizontal bar can move its
            // buttons behind the navigation bar even when the list fits.
            let filters = lists.first { !($0 is UICollectionView) }
            XCTAssertNotNil(filters, "Missing pinned filter: \(name), scroll sizes: \(scrollViews.map { $0.bounds.size })")
            if let filters {
                XCTAssertNil(filters.refreshControl, "Only the results should pull to refresh: \(name)")
                XCTAssertGreaterThanOrEqual(filters.contentSize.height, 44, name)
            }
            let results = lists.first { $0 is UICollectionView }
            XCTAssertNotNil(results?.refreshControl, "Missing pull-to-refresh: \(name)")
        }
        for list in lists where list is UICollectionView || list.contentSize.height > list.bounds.height + 1 {
            let frame = list.convert(list.bounds, to: view)
            XCTAssertGreaterThanOrEqual(frame.intersection(view.bounds).height, 44, "Unreachable list: \(name)")
            XCTAssertLessThanOrEqual(list.contentSize.width, list.bounds.width + 1, "Horizontal spill: \(name)")
        }
        if ["profile", "customizeTabs", "more", "newCustomer", "newSku", "dashboard", "tapToPay", "purchasing",
            "warehousePricing", "localUser", "localCustomer", "monthlySales", "eod", "shopSettings", "customerAnalytics", "newTransfer", "quoteDetail", "quoteEmail"].contains(key) {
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
        case "/api/auth/mfa/status":
            body = #"{"enabled":true,"method":"EMAIL","backupCodesRemaining":3}"#
        case "/api/price-tiers":
            body = #"[{"id":"tier","name":"Southeast independent repair shops and fleets","percentOffRetail":"0.125","active":true,"customerCount":125,"createdAt":"","updatedAt":""}]"#
        case "/api/settings/contact-directory":
            body = #"{"warehouses":[{"id":"main","name":"Metro distribution center","code":"MAIN","salesContactIds":[],"active":true,"published":true}],"salesContacts":[]}"#
        case "/api/retail/configuration":
            body = (try? String(decoding: JSONEncoder().encode(ShopRetailConfig()), as: UTF8.self)) ?? "{}"
        case "/api/retail/options":
            body = #"{"skus":[],"warehouses":[{"code":"MAIN","name":"Distribution"}],"customers":[],"onlinePaymentReady":false}"#
        case "/api/inventory-counts/count":
            body = """
            {"id":"count","location":"MAIN","createdAt":"2026-12-28","status":"OPEN","costVariance":"0","lines":[
            {"id":"entry","countId":"count","skuId":"sku","expectedQty":10,"unitCost":"120.25",
            "sku":{"id":"sku","sku":"ST-1145","brand":"Western","model":"High Mileage Regional",
            "size":"295/75R22.5","category":"TIRE","position":"ALL"}}]}
            """
        case "/api/invoices/invoice/payments":
            body = """
            [{"id":"payment","amount":"100.00","status":"SETTLED","paymentMethod":{"name":"Company check"},
            "plannedDepositDate":"2026-12-30","reference":"ABC-12345"},
            {"id":"card","amount":"10.75","status":"SETTLED","processor":"STRIPE","externalId":"pi_test",
            "surchargeAmount":"0.38","note":"Remaining balance paid by card"}]
            """
        case "/api/sales/fixture/returnable":
            body = """
            {"saleId":"fixture","saleStatus":"PAID","remainingDeliveryFee":70,"taxRate":0.07,"customerId":"customer",
            "lines":[{"saleLineId":"line","skuId":"sku","description":"Long haul regional all position tire 295/75R22.5",
            "unitPrice":150,"qtySold":16,"qtyAlreadyReturned":2,"qtyRemaining":14}]}
            """
        case "/api/payments/gateway/reconciliation":
            body = """
            {"glClearing":{"code":"1020","balance":935.25},"difference":0,
            "stripe":{"currency":"usd","available":835.25,"pending":100,"paidOut":525,
            "payouts":[{"id":"payout","status":"paid","arrivalDate":"2026-12-09","amount":525}]}}
            """
        case "/api/accounting/periods":
            body = #"{"version":1,"periods":[]}"#
        case "/api/dashboard/summary":
            body = """
            {"today":{"revenue":128950.75,"saleCount":83},"month":{"revenue":12346750.25,"saleCount":1873},
            "openAR":{"total":2574235.35,"invoiceCount":247},"paidInvoiceCount":14370,"openQuotes":18,
            "lowStockCount":0,"lowStock":[],"topSkus":[],"mostOrderedSkus":[],
            "purchaseContracts":{"contractCount":0,"totalQty":0,"skus":[]},"followUpsDue":6,"atRiskCount":12}
            """
        case "/api/containers" where url.query?.contains("pageSize=25") == true:
            body = """
            {"items":[{"id":"delivery","ref":"PO-12853","location":"NORTH","status":"ARRIVED","updatedAt":"2026-12-29T01:00:00Z",
              "supplier":{"name":"Tire supplies"},"contractLinked":false,"attachments":[],
              "lines":[{"id":"line","qty":60,"sku":{"sku":"TS-2380","size":"235/65R17"}}]}],"page":1,"pageSize":25,"total":1}
            """
        case "/api/customers/fixture/warehouses":
            body = #"[{"warehouseId":"2","priceLevel":"FLEET"}]"#
        case "/api/customers/salespeople":
            body = #"[{"id":"s1","fullName":"Local sales staff"}]"#
        case "/api/accounting/warehouse-accounts":
            body = """
            {"sites":[{"id":"1","code":"MAIN","name":"Central distribution center","accountRoutes":[]}],
             "assets":[{"id":"c","code":"1000","name":"Cash","shareable":false},{"id":"s","code":"1031","name":"Stripe clearing","shareable":true}],
             "settlementSites":[{"id":"1","code":"MAIN"}]}
            """
        case "/api/accounting/payment-accounts":
            body = """
            {"configured":false,"methods":[{"id":"cash","name":"Cash","sourceCode":"1000","accountId":"d"}],
             "accounts":[{"id":"d","code":"1040","name":"Drawer","canFundPayouts":true}]}
            """
        case "/api/warehouses":
            body = """
            [{"id":"1","code":"MAIN","name":"Central distribution center","isDefault":true,"active":true,"createdAt":"","updatedAt":""},
             {"id":"2","code":"NORTH","name":"Northern warehouse","isDefault":false,"active":true,"createdAt":"","updatedAt":""}]
            """
        case "/api/accounting/reports/warehouse-performance":
            body = #"{"from":"2026-12-01","to":"2026-12-28","rows":[]}"#
        case "/api/tire-attributes":
            body = #"[{"id":"c","kind":"CATEGORY","value":"TBR","label":"Truck","sortOrder":0,"usageCount":1,"active":true},{"id":"p","kind":"POSITION","value":"ALL_POSITION","label":"All positions","labelZh":"全轮位","sortOrder":0,"usageCount":1,"active":true}]"#
        case "/api/users/me/preferences":
            body = #"{"skuColumns":["sku","size","itemCode","productCode","purchasingStatus","notes"],"skuHiddenColumns":["segment","maxLoad","treadDepth","weight","plyRating","loadIndex"]}"#
        case "/api/notifications":
            body = #"{"items":[{"id":"notice","title":"New wholesale order","type":"order.new","entityType":"Order","entityId":"fixture","createdAt":"2026-12-12T00:00:00Z","readAt":"2026-12-13T00:00:00Z"}],"page":1,"pageSize":50,"total":1,"unread":0}"#
        case "/api/notifications/operations-unread":
            body = #"{"orders":2,"inquiries":3}"#
        case "/api/inventory/skus", "/api/inventory/skus/initial":
            body = """
            {"items":[{"id":"fixture","sku":"LTR-29575R225-16PLY","brand":"North Coast","model":"Long Haul Steer","itemCode":"LH114","productCode":"SKU-0057","notes":"Prefer pallet shipment",
            "size":"295/75R22.5","category":"TBR","position":"ALL_POSITION","priceRetail":"480.00",
            "priceWholesale":"420.00","priceFleet":"400.00","priceCost":"349.00","reorderPoint":5,"active":true,
            "inventory":[{"id":"1","location":"MAIN","qtyOnHand":115,"qtyReserved":2,"unitCost":"349.00"}]}],
            "total":1,"page":1,"pageSize":100,
            "warehouses":[{"id":"1","code":"MAIN","name":"Central","isDefault":true,"active":true,"createdAt":"","updatedAt":""}]}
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
            let location = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first(where: { $0.name == "location" })?.value
            // The NORTH manager lacks cost access, so the API withholds profit.
            func profit(_ value: String) -> String {
                location == "NORTH" ? "" : #","grossProfit":"\#(value)""#
            }
            let main = """
            {"id":"fixture","ref":"INV-12345678","status":"PAID","location":"MAIN","warehouseCodes":["MAIN"],"customer":\(customer),
            "customerId":"fixture","subtotal":"128950.75","taxRate":"0","taxAmount":"0","total":"128950.75",
            "createdAt":"2026-01-01T00:00:00Z","lines":[],"tireQty":128,"extraLineCount":0,"grossProfit":"8000",
            "paymentMethods":["CASH"]}
            """
            let north = """
            {"id":"north-order","ref":"INV-12345679","status":"PAID","location":"NORTH","warehouseCodes":["NORTH"],"channel":"ONLINE",
            "customer":{"id":"fleet","name":"Northern Commercial Fleet Maintenance and Distribution Services"},
            "customerId":"fleet","subtotal":"900.00","taxRate":"0.07","taxAmount":"63.00","total":"963.00",
            "createdAt":"2026-01-02T00:00:00Z","lines":[],"tireQty":4,"extraLineCount":0\(profit("185")),
            "paymentMethods":["CARD"]}
            """
            let mixed = """
            {"id":"mixed-order","ref":"INV-12345680","status":"PAID","location":"NORTH","warehouseCodes":["NORTH","MAIN"],
            "customer":\(customer),"customerId":"fixture","subtotal":"500.00","taxRate":"0.07","taxAmount":"35.00","total":"535.00",
            "createdAt":"2026-01-03T00:00:00Z","lines":[],"tireQty":2,"extraLineCount":0\(profit("150")),
            "paymentMethods":["CASH","CARD"]}
            """
            switch location {
            case "@mixed":
                body = """
                {"items":[\(mixed)],"total":1,"page":1,"pageSize":50,
                "summary":{"count":1,"tireQty":2,"taxAmount":"35.00","grossProfit":"150","total":"535.00"}}
                """
            case "NORTH":
                body = """
                {"items":[\(mixed),\(north)],"total":2,"page":1,"pageSize":50,
                "summary":{"count":2,"tireQty":6,"taxAmount":"98.00","total":"1498.00"}}
                """
            case "MAIN":
                body = """
                {"items":[\(mixed),\(main)],"total":2,"page":1,"pageSize":50,
                "summary":{"count":2,"tireQty":130,"taxAmount":"35.00","grossProfit":"8150","total":"129485.75"}}
                """
            default:
                body = """
                {"items":[\(mixed),\(north),\(main)],"total":3,"page":1,"pageSize":50,
                "summary":{"count":3,"tireQty":134,"taxAmount":"98.00","grossProfit":"8335","total":"130448.75"}}
                """
            }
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
            let date = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first(where: { $0.name == "date" })?.value ?? "2026-01-01"
            body = """
            {"date":"\(date)","sales":{"items":[],"summary":{"count":0,"subtotal":0,"tax":0,"total":0}},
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
            {"from":"2026-01-01","to":"2026-01-31","rows":[
            {"date":"2026-01-02","itemCode":"LH114","productCode":"SKU-0057","invoiceNo":"INV-1024","fulfillment":"PICKUP",
             "salesperson":"Shop manager","brand":"North Coast","pattern":"Long Haul Steer","size":"295/75R22.5","pr":"16",
             "loadIndex":"144","salesPrice":480,"qty":2,"amount":960,"taxRate":0.07,"salesTax":67.2,"unitCost":349,"totalCost":698,
             "paymentMethod":"Card","unitFet":12,"totalFet":24,"address":"100 Example Lane, Atlanta, GA","rateSource":"LOCATION"}],
            "summary":{"lineCount":1,"qty":2,"amount":960,"salesTax":67.2,"totalCost":698,"totalFet":24}}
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
        case "/api/inventory/brands", "/api/brands", "/api/users", "/api/roles",
             "/api/permissions", "/api/api-keys", "/api/api-keys/scopes", "/api/services", "/api/work-orders",
             "/api/replenishment/warehouses", "/api/customers/fixture/users", "/api/accounting/accounts",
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
