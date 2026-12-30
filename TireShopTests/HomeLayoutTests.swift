import SwiftUI
import UIKit
import XCTest
@testable import TireShop

@MainActor
final class HomeLayoutTests: XCTestCase {
    func testDashboardSalesLinksUseWebStatusFilters() {
        XCTAssertEqual(DashboardSaleStatus.openInvoices.rawValue, "INVOICED")
        XCTAssertEqual(DashboardSaleStatus.quotes.rawValue, "QUOTE")
        XCTAssertEqual(DashboardSaleStatus.paid.rawValue, "PAID")
        XCTAssertNotEqual(AppRoute.filteredSales(.paid), AppRoute.filteredSales(.quotes))
    }

    func testActivitySummariesShowQuantitiesAndLimitNavigationToAuthorizedUsers() {
        let entry = ActivityEntry(log: AuditLog(id: "A", action: "sale.void", entity: "Sale", entityId: "S",
            data: ["restocked": .array([.object(["qty": .number(2)]), .object(["qty": .number(3)])]),
                   "reason": .string("Duplicate"), "saleRef": .string("SALE-101")],
            createdAt: "2026-12-25T12:00:00Z", user: nil))
        XCTAssertTrue(entry.reversal)
        XCTAssertEqual(entry.summary(chinese: false), "5 restocked · Duplicate")
        XCTAssertEqual(entry.summary(chinese: true), "5 条轮胎已回库 · Duplicate")
        XCTAssertTrue(entry.record.contains("SALE-101"))
        XCTAssertNil(entry.destination(has: { _ in false }))
        XCTAssertEqual(entry.destination(has: { $0 == "sales.view" }), .saleDetail("S"))
    }

    func testActivityLinksPaymentToSaleAndPreservesUnknownActions() {
        let entry = ActivityEntry(log: AuditLog(id: "A", action: "payment.record", entity: "Payment", entityId: "P",
            data: ["saleId": .string("S"), "amount": .string("28.30"), "paymentMethodName": .string("Card")],
            createdAt: "2026-12-25T12:00:00Z", user: nil))
        XCTAssertEqual(entry.destination(has: { _ in true }), .saleDetail("S"))
        XCTAssertTrue(entry.summary(chinese: false).contains("Card"))
        let unknown = ActivityEntry(log: AuditLog(id: "B", action: "other.action", entity: "Other", entityId: nil,
            data: ["method": .string("POST"), "path": .string("/other")], createdAt: "2026-12-25", user: nil))
        XCTAssertEqual(unknown.summary(chinese: false), "POST /other")
        XCTAssertNil(unknown.destination(has: { _ in true }))
    }

    func testBackgroundRefreshSkipsBusyDashboardAndOldResponseCannotReplaceNewPeriod() async {
        let started = expectation(description: "First request started")
        var suspended: CheckedContinuation<DashboardSummary, Error>?
        var requests: [Int] = []
        let summary = makeSummary()
        let store = DashboardStore { months in
            requests.append(months)
            if requests.count == 1 {
                return try await withCheckedThrowingContinuation { continuation in
                    suspended = continuation
                    started.fulfill()
                }
            }
            return summary
        }
        let original = Task { await store.load(months: 1) }
        await fulfillment(of: [started], timeout: 2)
        await store.load(months: 1, ifIdle: true)
        await store.load(months: 3)
        suspended?.resume(throwing: URLError(.timedOut))
        await original.value

        XCTAssertEqual(requests, [1, 3])
        XCTAssertNil(store.errorMessage)
        XCTAssertEqual(store.snapshot, .init(months: 3, summary: summary))
    }

    func testDashboardKeepsPreviousPeriodOnFailureAndSkipsPublishingUnchangedData() async {
        let summary = makeSummary()
        var fail = false
        let store = DashboardStore { _ in
            if fail { throw URLError(.notConnectedToInternet) }
            return summary
        }
        var updates = 0
        let observer = store.$snapshot.dropFirst().sink { _ in updates += 1 }
        defer { observer.cancel() }
        await store.load(months: 1)
        await store.load(months: 1, ifIdle: true)
        XCTAssertEqual(updates, 1)

        fail = true
        await store.load(months: 12)
        XCTAssertNotNil(store.errorMessage)
        XCTAssertEqual(store.snapshot?.months, 1)
        fail = false
        await store.load(months: 12)
        XCTAssertEqual(store.snapshot?.months, 12)
        XCTAssertNil(store.errorMessage)
        XCTAssertEqual(updates, 2)
    }

    func testLoginAndDashboardLayouts() async throws {
        let previousLanguage = UserDefaults.standard.object(forKey: "ts_lang")
        defer { UserDefaults.standard.set(previousLanguage, forKey: "ts_lang") }
        let cases: [(String, CGSize, AppLanguage, ColorScheme, DynamicTypeSize)] = [
            ("phone", CGSize(width: 390, height: 844), .en, .light, .large),
            ("narrow-zh-dark", CGSize(width: 320, height: 812), .zh, .dark, .accessibility2),
            ("maximum", CGSize(width: 320, height: 640), .en, .light, .accessibility5),
            ("landscape", CGSize(width: 568, height: 288), .en, .dark, .accessibility2),
            ("ipad", CGSize(width: 1180, height: 820), .en, .light, .large)
        ]
        for (label, size, language, scheme, textSize) in cases {
            let i18n = I18nStore()
            i18n.setLanguage(language)
            for login in [true, false] {
                let loaded = XCTestExpectation(description: "Loaded dashboard fixture")
                let summary = makeSummary()
                let screen = Group {
                    if login {
                        LoginView()
                    } else {
                        NavigationStack {
                            DashboardNativeView(loader: { months in
                                XCTAssertEqual(months, 1)
                                loaded.fulfill()
                                return summary
                            }, warehouseLoader: {
                                WarehousePerformanceReport(from: "2026-12-01", to: "2026-12-28", rows: [
                                    .init(warehouseCode: "MAIN", warehouseName: "Central", netSales: 12985.23,
                                          costOfGoodsSold: 9251.98, grossProfit: 3733.25, containerCosts: 1000)
                                ])
                            })
                            .navigationTitle(i18n.t("nav.dashboard"))
                            .navigationBarTitleDisplayMode(.inline)
                        }
                    }
                }
                .environmentObject(makeAuth())
                .environmentObject(i18n)
                .environmentObject(AppNavigationModel())
                .environmentObject(ScenePresentationContext())
                .environment(\.scenePhase, .active)
                .environment(\.locale, language.locale)
                .environment(\.horizontalSizeClass, size.width >= 700 ? .regular : .compact)
                .environment(\.verticalSizeClass, size.height < 400 ? .compact : .regular)
                .environment(\.dynamicTypeSize, textSize)
                .environment(\.colorScheme, scheme)
                try await capture(screen, name: (login ? "login-" : "dashboard-") + label,
                                  size: size, scheme: scheme, dashboardLoad: login ? nil : loaded)
            }
        }
    }

    func testInventoryLayoutAndSearch() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HomeInventoryProtocol.self]
        let client = APIClient(session: URLSession(configuration: config))
        let i18n = I18nStore()
        let previous = UserDefaults.standard.object(forKey: "ts_lang")
        defer { UserDefaults.standard.set(previous, forKey: "ts_lang") }
        for (language, scheme, width, textSize) in [
            (AppLanguage.en, ColorScheme.light, 390.0, DynamicTypeSize.large),
            (.zh, .dark, 320.0, .accessibility2)
        ] {
            i18n.setLanguage(language)
            let screen = NavigationStack {
                InventoryListNativeView(client: client)
                    .navigationTitle(i18n.t("nav.inventory"))
                    .navigationBarTitleDisplayMode(.inline)
            }
            .environmentObject(makeAuth())
            .environmentObject(i18n)
            .environmentObject(AppNavigationModel())
            .environmentObject(QuoteStore())
            .environment(\.locale, language.locale)
            .environment(\.dynamicTypeSize, textSize)
            .environment(\.colorScheme, scheme)
            try await capture(screen, name: "inventory-\(language.rawValue)", size: CGSize(width: width, height: 844),
                              scheme: scheme, dashboardLoad: nil, inventory: true)
        }
    }

    private func capture(_ content: some View, name: String, size: CGSize, scheme: ColorScheme,
                         dashboardLoad: XCTestExpectation?, inventory: Bool = false) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let container = UIViewController()
        window.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
        window.rootViewController = container
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }

        let host = UIHostingController(rootView: content)
        host.safeAreaRegions = []
        container.addChild(host)
        let view = try XCTUnwrap(host.view)
        view.frame = CGRect(origin: .zero, size: size)
        container.view.addSubview(view)
        host.didMove(toParent: container)
        view.layoutIfNeeded()
        if let dashboardLoad { await fulfillment(of: [dashboardLoad], timeout: 3) }
        try await Task.sleep(for: .milliseconds(250))
        view.layoutIfNeeded()
        XCTAssertEqual(view.bounds.size, size)
        if inventory {
            let initial = try await inventoryList(in: view, count: 2)
            XCTAssertLessThanOrEqual(initial.contentSize.width, size.width + 1)
            try snapshot(view, name: name)
            let field = try XCTUnwrap(descendants(view, UITextField.self).first)
            for search in ["s", "st", "steer", ""] {
                field.text = search
                field.sendActions(for: .editingChanged)
                if search == "steer" || search.isEmpty {
                    _ = try await inventoryList(in: view, count: search.isEmpty ? 2 : 1)
                }
            }
            return
        }
        let scroll = try XCTUnwrap(descendants(view, UIScrollView.self).first {
            $0.bounds.width >= size.width - 1 && $0.contentSize.height > 0
        }, "Missing populated scroll view in \(name)")
        XCTAssertLessThanOrEqual(scroll.contentSize.width, scroll.bounds.width + 1, name)
        try snapshot(view, name: name)
        if dashboardLoad == nil {
            let fields = descendants(view, UITextField.self).filter {
                $0.isEnabled && !$0.isHidden
            }
            XCTAssertTrue(fields.contains { $0.keyboardType == .emailAddress }, name)
            XCTAssertTrue(fields.contains { $0.isSecureTextEntry }, name)
            for field in fields {
                if size.height < 800 {
                    scroll.scrollRectToVisible(field.convert(field.bounds, to: scroll), animated: false)
                    view.layoutIfNeeded()
                }
                XCTAssertTrue(view.bounds.insetBy(dx: 0, dy: -1).contains(field.convert(field.bounds, to: view)),
                              "Sign-in field is unreachable in \(name)")
            }
            if size.height < 800 { try snapshot(view, name: name + "-fields") }
        }

        let bottom = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
        if dashboardLoad != nil, bottom > scroll.contentOffset.y + 1 {
            scroll.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
            try await Task.sleep(for: .milliseconds(200))
            view.layoutIfNeeded()
            XCTAssertLessThanOrEqual(scroll.contentSize.width, scroll.bounds.width + 1, name)
            try snapshot(view, name: name + "-rankings")
        }
    }

    private func inventoryList(in view: UIView, count: Int) async throws -> UICollectionView {
        for _ in 0..<50 {
            view.layoutIfNeeded()
            if let list = descendants(view, UICollectionView.self).first(where: { list in
                // The summary and pagination footer each occupy a row.
                (0..<list.numberOfSections).reduce(0) { $0 + list.numberOfItems(inSection: $1) } == count + 2
            }) {
                return list
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("No inventory list with \(count) matching tires")
        throw URLError(.timedOut)
    }

    private func descendants<T: UIView>(_ view: UIView, _ type: T.Type) -> [T] {
        view.subviews.compactMap { $0 as? T } + view.subviews.flatMap { descendants($0, type) }
    }

    private func snapshot(_ view: UIView, name: String) throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("home-\(name).png")
        try XCTUnwrap(image.pngData()).write(to: file)
        print("HOME_SNAPSHOT \(file.path)")
    }

    private func makeAuth() -> AuthStore {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HomeNoNetworkProtocol.self]
        let auth = AuthStore(api: APIClient(session: URLSession(configuration: config)), storage: HomeStorage())
        auth.user = SessionUser(id: "fixture", email: "staff@example.invalid", fullName: "Taylor Lee",
            roleId: "admin", roleName: "Admin", homeWarehouse: nil, isAdmin: true,
            permissions: [], approvalPermissions: [], mfaMethod: nil)
        auth.ready = true
        return auth
    }

    private func makeSummary() -> DashboardSummary {
        let tire = DashboardSummary.TopSku(id: "1", sku: "LTR-29575R225-16PLY", brand: "North Coast Commercial",
            model: "Long Haul All-Position Steer Plus", size: "295/75R22.5", qty: 1_280)
        return DashboardSummary(
            today: .init(revenue: 128_950.75, saleCount: 83), month: .init(revenue: 12_346_750.25, saleCount: 1_873),
            openAR: .init(total: 2_574_235.35, invoiceCount: 247), paidInvoiceCount: 14_370, openQuotes: 18,
            lowStockCount: 1, lowStock: [.init(id: "2", sku: "REG-22570R195", brand: "Western Ridge",
                model: "Regional All-Weather Drive", size: "225/70R19.5", reorderPoint: 24, onHand: 3)],
            topSkus: [tire], mostOrderedSkus: [tire],
            purchaseContracts: .init(contractCount: 3, totalQty: 720, skus: [
                .init(id: tire.id, sku: tire.sku, brand: tire.brand, model: tire.model, size: tire.size, qty: 720)
            ]), followUpsDue: 6, atRiskCount: 12
        )
    }
}

private struct HomeStorage: SessionStorage {
    func load() throws -> SavedSession? { nil }
    func save(_ session: SavedSession) throws { XCTFail("Unexpected sign-in") }
    func clear() throws {}
}

private final class HomeNoNetworkProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        XCTFail("Home layout tests must use local fixtures")
        client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
    }
    override func stopLoading() {}
}

private final class HomeInventoryProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        let body: String
        switch url.path {
        case "/api/warehouses":
            body = """
            [{"id":"1","code":"MAIN","name":"Central","isDefault":true,"active":true,"createdAt":"","updatedAt":""}]
            """
        case "/api/tire-attributes":
            body = #"[{"id":"c","kind":"CATEGORY","value":"TBR","label":"Truck","sortOrder":0,"usageCount":1,"active":true},{"id":"p","kind":"POSITION","value":"ALL_POSITION","label":"All positions","labelZh":"全轮位","sortOrder":0,"usageCount":1,"active":true}]"#
        case "/api/users/me/preferences":
            body = "{}"
        case "/api/inventory/brands":
            body = #"["Western Ridge","North Coast"]"#
        case "/api/inventory/skus", "/api/inventory/skus/initial":
            let initial = url.path.hasSuffix("/initial")
            let params = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let query = params.first { $0.name == "q" }?.value
            XCTAssertTrue(query == nil || query == "steer", "Intermediate keystroke escaped the debounce")
            XCTAssertEqual(params.first { $0.name == "location" }?.value, initial ? nil : "MAIN")
            let tires = query == nil ? [("North Coast", "Long Haul Steer"), ("Western Ridge", "Regional Drive")] :
                [("North Coast", "Long Haul Steer")]
            let rows = tires.enumerated().map { index, tire in
                """
                {"id":"\(index)","sku":"LTR-29575R225-\(index)","brand":"\(tire.0)","model":"\(tire.1)",
                 "size":"295/75R22.5","category":"TBR","position":"ALL_POSITION",
                 "priceRetail":"480.00","priceWholesale":"420.00","priceFleet":"400.00","priceCost":"349.00",
                 "reorderPoint":5,"active":true,"inventory":[{"id":"\(index)","location":"MAIN",
                 "qtyOnHand":\(index == 0 ? 115 : 4),"qtyReserved":2,"unitCost":"349.00"}]}
                """
            }.joined(separator: ",")
            body = """
            {"items":[\(rows)],"total":\(tires.count),"page":1,"pageSize":100,
             "warehouses":[{"id":"1","code":"MAIN","name":"Central","isDefault":true,"active":true,"createdAt":"","updatedAt":""}]}
            """
        default:
            XCTFail("Unexpected inventory request")
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
