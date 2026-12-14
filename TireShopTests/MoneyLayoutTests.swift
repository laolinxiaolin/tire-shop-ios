import SwiftUI
import UIKit
import XCTest
@testable import TireShop

@MainActor
final class MoneyLayoutTests: XCTestCase {
    func testBalanceAgeMatchesServerBucketsAtBoundaries() throws {
        let json = #"{"current":120.5,"b30":305,"b60":615.25,"b90":918.75}"#
        let buckets = try JSONDecoder().decode(BalanceBuckets.self, from: Data(json.utf8))
        for (days, age, amount) in [
            ([0, 30], BalanceAge.current, 120.5),
            ([31, 60], .days31, 305.0),
            ([61, 90], .days61, 615.25),
            ([91, 365], .days91, 918.75)
        ] {
            XCTAssertEqual(age.amount(in: buckets), amount)
            for day in days { XCTAssertEqual(BalanceAge(days: day), age, "\(day) days") }
        }
    }

    func testBalancesFitAcrossRolesAndTextSizes() async throws {
        let defaults = UserDefaults.standard
        let server = defaults.object(forKey: "ts_server_url")
        let language = defaults.object(forKey: "ts_lang")
        guard URLProtocol.registerClass(MoneyLayoutProtocol.self) else { return XCTFail("Missing balance fixtures") }
        defer {
            URLProtocol.unregisterClass(MoneyLayoutProtocol.self)
            defaults.set(server, forKey: "ts_server_url")
            defaults.set(language, forKey: "ts_lang")
        }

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

        let i18n = I18nStore()
        for (endpoint, permissions) in [
            ("receivables", ["receivables.view", "payments.collect", "payables.view", "paymentapps.view"]),
            ("payables", ["payables.view"])
        ] {
            // The fixture origin identifies the only endpoint this role should load on entry.
            guard Server.setBaseURL("https://\(endpoint).money.invalid") else { return XCTFail("Invalid host") }
            let auth = AuthStore(api: APIClient())
            auth.user = SessionUser(id: "tester", email: "tester@example.invalid", fullName: "Sam Lee",
                                    roleId: "staff", roleName: "Staff", homeWarehouse: nil, isAdmin: false,
                                    permissions: permissions, approvalPermissions: [], mfaMethod: nil)
            auth.ready = true
            for (name, size, type, lang) in [
                ("phone", CGSize(width: 390, height: 844), DynamicTypeSize.large, AppLanguage.en),
                ("zh", CGSize(width: 375, height: 667), .large, .zh),
                ("zoom", CGSize(width: 320, height: 640), .accessibility5, .en),
                ("tablet", CGSize(width: 834, height: 1000), .xxxLarge, .en)
            ] {
                i18n.setLanguage(lang)
                window.overrideUserInterfaceStyle = lang == .zh ? .dark : .light
                let screen = NavigationShell(title: i18n.t("nav.money"), pathOwner: "money") { MoneyNativeView() }
                    .environmentObject(auth)
                    .environmentObject(i18n)
                    .environmentObject(AppNavigationModel())
                    .environmentObject(CheckReminderStore())
                    .environment(\.locale, lang.locale)
                    .environment(\.dynamicTypeSize, type)
                    .environment(\.horizontalSizeClass, size.width >= 700 ? .regular : .compact)
                    .tint(Theme.primary)
                try await check(screen, in: parent, size: size, name: "money-\(name)-\(endpoint)")
            }
        }
    }

    private func check(_ screen: some View, in parent: UIViewController, size: CGSize, name: String) async throws {
        let host = UIHostingController(rootView: screen)
        host.safeAreaRegions = []
        parent.addChild(host)
        let view = try XCTUnwrap(host.view)
        view.frame = CGRect(origin: .zero, size: size)
        parent.view.addSubview(view)
        host.didMove(toParent: parent)
        defer {
            host.willMove(toParent: nil)
            view.removeFromSuperview()
            host.removeFromParent()
        }

        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(50))
            view.layoutIfNeeded()
            guard let list = balanceList(in: view) else { continue }
            let visible = list.convert(list.bounds, to: view).intersection(view.bounds)
            XCTAssertGreaterThanOrEqual(visible.height, 44, name)
            XCTAssertLessThanOrEqual(list.contentSize.width, list.bounds.width + 1, name)
            try capture(view, name: name)
            if list.contentSize.height > list.bounds.height {
                list.setContentOffset(CGPoint(x: 0, y: list.contentSize.height - list.bounds.height), animated: false)
                try await Task.sleep(for: .milliseconds(100))
                view.layoutIfNeeded()
                XCTAssertLessThanOrEqual(list.contentSize.width, list.bounds.width + 1, name)
                try capture(view, name: name + "-rows")
            }
            if name == "money-phone-receivables" {
                try await checkSearch(in: view, list: list)
            }
            return
        }
        XCTFail("Missing populated balance list in \(name)")
    }

    private func checkSearch(in view: UIView, list: UICollectionView) async throws {
        func searchField(_ view: UIView) -> UITextField? {
            if let field = view as? UITextField { return field }
            return view.subviews.lazy.compactMap(searchField).first
        }
        let field = try XCTUnwrap(searchField(view))
        let accounts = try XCTUnwrap((0..<list.numberOfSections).first { list.numberOfItems(inSection: $0) == 4 })
        for (text, expectedCount) in [("  Summit Transport  ", 1), ("", 4)] {
            let requested = expectation(forNotification: MoneyLayoutProtocol.loaded, object: nil) {
                ($0.object as? String) == text.trimmingCharacters(in: .whitespaces)
            }
            field.text = text
            field.sendActions(for: .editingChanged)
            await fulfillment(of: [requested], timeout: 3)
            for _ in 0..<40 {
                try await Task.sleep(for: .milliseconds(50))
                view.layoutIfNeeded()
                if accounts < list.numberOfSections && list.numberOfItems(inSection: accounts) == expectedCount { break }
            }
            XCTAssertTrue(field === searchField(view), "Search field was replaced while loading results")
            guard accounts < list.numberOfSections else { return XCTFail("Missing accounts after searching") }
            XCTAssertEqual(list.numberOfItems(inSection: accounts), expectedCount)
        }
    }

    private func balanceList(in view: UIView) -> UICollectionView? {
        if let list = view as? UICollectionView, !list.isHidden,
           (0..<list.numberOfSections).contains(where: { list.numberOfItems(inSection: $0) >= 4 }) {
            return list
        }
        for child in view.subviews {
            if let list = balanceList(in: child) { return list }
        }
        return nil
    }

    private func capture(_ view: UIView, name: String) throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(bounds: view.bounds, format: format).pngData { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).png")
        try image.write(to: url)
        print("MONEY_SNAPSHOT \(url.path)")
    }
}

private final class MoneyLayoutProtocol: URLProtocol {
    static let loaded = Notification.Name("MoneyLayoutProtocol.loaded")
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host?.hasSuffix(".money.invalid") == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, request.httpMethod == "GET", url.host == "\(url.lastPathComponent).money.invalid",
              ["/api/receivables", "/api/payables"].contains(url.path),
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
        else {
            XCTFail("Unexpected money request for \(request.url?.path ?? "unknown path")")
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let summit = """
        {"customer":{"id":"2","name":"Summit Transport"},"openBalance":36324.74,"openCount":3,"oldestAt":"2026-10-01","ageDays":73}
        """
        let rows = url.path == "/api/receivables" ? """
        {"customer":{"id":"1","name":"Avery Kim","company":"North Coast Commercial Fleet Services and Distribution"},"openBalance":1205381.25,"openCount":126,"oldestAt":"2026-08-31","ageDays":104},
        \(summit),
        {"customer":{"id":"3","name":"Westside Auto"},"openBalance":7932.5,"openCount":2,"oldestAt":"2026-11-01","ageDays":42},
        {"customer":{"id":"4","name":"River Tire"},"openBalance":1530,"openCount":1,"oldestAt":"2026-12-04","ageDays":9}
        """ : """
        {"vendorKey":"1","vendor":"Northern Pacific International Freight and Logistics","totalDue":1205381.25,"count":126,"oldestAt":"2026-08-31","ageDays":104},
        {"vendorKey":"2","vendor":"Harbor Tire","totalDue":36324.74,"count":3,"oldestAt":"2026-10-01","ageDays":73},
        {"vendorKey":"3","vendor":"Metro Freight","totalDue":7932.5,"count":2,"oldestAt":"2026-11-01","ageDays":42},
        {"vendorKey":"4","vendor":null,"totalDue":1530,"count":1,"oldestAt":"2026-12-04","ageDays":9}
        """
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value
        let body = query == "Summit Transport" && url.path == "/api/receivables" ? """
        {"items":[\(summit)],"total":1,"page":1,"pageSize":50,"summary":{"balance":36324.74,
        "buckets":{"current":0,"b30":0,"b60":36324.74,"b90":0}}}
        """ : """
        {"items":[\(rows)],"total":4,"page":1,"pageSize":50,"summary":{"balance":1251168.49,
        "buckets":{"current":1530,"b30":7932.5,"b60":36324.74,"b90":1205381.25}}}
        """
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
        NotificationCenter.default.post(name: Self.loaded, object: query ?? "")
    }

    override func stopLoading() {}
}
