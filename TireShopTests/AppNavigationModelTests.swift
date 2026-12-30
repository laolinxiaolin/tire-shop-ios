import XCTest
@testable import TireShop

@MainActor
final class AppNavigationModelTests: XCTestCase {
    func testHiddenPinDoesNotConsumeTheLastVisibleSlot() throws {
        let defaults = try tabDefaults()
        let tabs = TabsStore(defaults: defaults)
        let auth = makeAuth(permissions: ["dashboard.view", "sales.view", "inventory.view", "customers.view"])
        tabs.setPinned(["dashboard", "sales", "employees", "inventory"])
        XCTAssertEqual(tabs.visiblePinned(auth: auth).map(\.key), ["dashboard", "sales", "inventory"])

        tabs.toggle(try XCTUnwrap(DestinationRegistry.destination(for: "users")), auth: auth)
        XCTAssertEqual(tabs.pinned, ["dashboard", "sales", "employees", "inventory"])
        tabs.toggle(try XCTUnwrap(DestinationRegistry.destination(for: "customers")), auth: auth)
        let expected = ["dashboard", "sales", "inventory", "customers"]
        XCTAssertEqual(tabs.pinned, expected)

        tabs.toggle(try XCTUnwrap(DestinationRegistry.destination(for: "notifications")), auth: auth)
        XCTAssertEqual(tabs.pinned, expected, "A full, visible tab bar must keep its existing pins.")
        XCTAssertEqual(TabsStore(defaults: defaults).pinned, expected)
    }

    func testUnpinningLastTabPersistsAnEmptyTabBar() throws {
        let defaults = try tabDefaults()
        let tabs = TabsStore(defaults: defaults)
        let auth = makeAuth(permissions: [])
        tabs.setPinned(["notifications"])
        tabs.toggle(try XCTUnwrap(DestinationRegistry.destination(for: "notifications")), auth: auth)

        XCTAssertTrue(TabsStore(defaults: defaults).pinned.isEmpty)
        defaults.set(try JSONEncoder().encode(["retired-module"]), forKey: "ts_tabs")
        XCTAssertEqual(TabsStore(defaults: defaults).pinned, DestinationRegistry.defaultPinned)
    }

    func testDirectorySearchUsesLocalizedGroupsAndTitlesWithinPermissions() {
        let savedLanguage = UserDefaults.standard.object(forKey: "ts_lang")
        defer { UserDefaults.standard.set(savedLanguage, forKey: "ts_lang") }
        let i18n = I18nStore()
        i18n.setLanguage(.zh)
        let auth = makeAuth(permissions: ["customers.view", "orders.manage", "paymentapps.view", "inventory.view"])
        func keys(_ search: String) -> [String] {
            DestinationRegistry.groups(auth: auth, search: search, using: i18n).flatMap { $0.1.map(\.key) }
        }

        XCTAssertEqual(keys("  客户  "), ["customers"])
        XCTAssertEqual(keys("CuSTomER"), ["customers"])
        XCTAssertEqual(keys("业务"), ["inventory", "stockAdjustments", "customers"])
        XCTAssertEqual(keys("财务"), ["money"])
        XCTAssertEqual(keys("Finance"), ["money"])
        XCTAssertTrue(keys("Web Orders").isEmpty, "Orders also require the all-sales permission.")
        XCTAssertEqual(keys("  "), DestinationRegistry.visibleDestinations(auth: auth).map(\.key))
    }

    func testProgrammaticJumpToCustomPinPreservesMoreDetail() {
        let navigation = AppNavigationModel()
        let pins = ["sales", "checks"]
        navigation.sanitize(visibleDestinationKeys: ["sales", "checks", "employees"], pinnedKeys: pins)
        navigation.selectDestination("employees")
        navigation.append(.employeeDetail("employee-1"), to: AppNavigationModel.moreKey)

        navigation.showChecks()
        XCTAssertEqual(navigation.compactTab(pinnedKeys: pins), "checks")
        navigation.selectCompactTab(AppNavigationModel.moreKey)
        XCTAssertEqual(navigation.activeDestinationKey, "employees")
        XCTAssertEqual(navigation.path(for: AppNavigationModel.moreKey).wrappedValue,
                       [.module("employees"), .employeeDetail("employee-1")])
    }

    func testPinningAndUnpinningActiveMoreModuleKeepsOneDetailStack() {
        let navigation = AppNavigationModel()
        let visible: Set<String> = ["sales", "employees"]
        let more = navigation.path(for: AppNavigationModel.moreKey)
        navigation.sanitize(visibleDestinationKeys: visible, pinnedKeys: ["sales"])
        navigation.selectDestination("employees")
        navigation.append(.employeeDetail("employee-1"), to: "employees")
        navigation.selectCompactTab("sales")
        navigation.selectCompactTab(AppNavigationModel.moreKey)

        navigation.sanitize(visibleDestinationKeys: visible, pinnedKeys: ["sales", "employees"])
        XCTAssertEqual(navigation.selectedDestinationKey, "employees")
        XCTAssertTrue(more.wrappedValue.isEmpty)
        XCTAssertEqual(navigation.path(for: "employees").wrappedValue, [.employeeDetail("employee-1")])

        navigation.sanitize(visibleDestinationKeys: visible, pinnedKeys: ["sales"])
        XCTAssertEqual(navigation.compactTab(pinnedKeys: ["sales"]), AppNavigationModel.moreKey)
        XCTAssertEqual(more.wrappedValue, [.module("employees"), .employeeDetail("employee-1")])
        more.wrappedValue.removeLast()
        XCTAssertTrue(navigation.path(for: "employees").wrappedValue.isEmpty)
    }

    func testPermissionLossSelectsFirstVisiblePinThenFirstAvailableModule() {
        let navigation = AppNavigationModel(selectedDestinationKey: "inventory")
        let pins = ["users", "customers", "sales"]
        navigation.rememberInventoryItem("sku-1")
        navigation.append(.skuDetail("sku-1"), to: "inventory")

        navigation.sanitize(visibleDestinationKeys: ["dashboard", "sales", "customers"], pinnedKeys: pins)
        XCTAssertEqual(navigation.activeDestinationKey, "customers")
        XCTAssertNil(navigation.selectedInventoryID)
        XCTAssertTrue(navigation.path(for: "inventory").wrappedValue.isEmpty)

        navigation.sanitize(visibleDestinationKeys: ["approvals", "notifications"], pinnedKeys: pins)
        XCTAssertEqual(navigation.activeDestinationKey, "notifications")
        XCTAssertEqual(navigation.path(for: AppNavigationModel.moreKey).wrappedValue, [.module("notifications")])
    }

    func testPermissionLossPopsNestedModuleAndItsDetailsBackToProfile() {
        let navigation = AppNavigationModel(selectedDestinationKey: "sales")
        let path = navigation.path(for: "sales")
        let original: [AppRoute] = [
            .profile,
            .module("customerAnalytics"),
            .customerAnalyticsDetail(customerId: "customer-1", query: .init())
        ]
        path.wrappedValue = original
        navigation.sanitize(visibleDestinationKeys: ["sales", "customerAnalytics"])
        XCTAssertEqual(path.wrappedValue, original)

        navigation.sanitize(visibleDestinationKeys: ["sales"])
        XCTAssertEqual(path.wrappedValue, [.profile])
        XCTAssertEqual(navigation.activeDestinationKey, "sales")
    }

    func testSwitchingPinnedTabsPreservesMoreWorkflow() {
        let navigation = AppNavigationModel()
        navigation.selectDestination("employees")
        navigation.append(.employeeDetail("employee-1"), to: AppNavigationModel.moreKey)
        let originalPath = navigation.path(for: AppNavigationModel.moreKey).wrappedValue

        navigation.selectCompactTab("sales")
        XCTAssertEqual(navigation.selectedDestinationKey, "sales")
        XCTAssertEqual(navigation.path(for: AppNavigationModel.moreKey).wrappedValue, originalPath)
        navigation.selectCompactTab("inventory")
        navigation.selectCompactTab(AppNavigationModel.moreKey)
        XCTAssertEqual(navigation.compactTab(pinnedKeys: ["sales", "inventory"]), AppNavigationModel.moreKey)
        XCTAssertEqual(navigation.path(for: AppNavigationModel.moreKey).wrappedValue, originalPath)
    }

    func testMoreAndSidebarShareDetailPathAcrossResizingAndBackNavigation() {
        let navigation = AppNavigationModel()
        navigation.selectDestination("employees")
        let more = navigation.path(for: AppNavigationModel.moreKey)
        more.wrappedValue = [.module("employees"), .employeeDetail("employee-1")]
        XCTAssertEqual(navigation.path(for: "employees").wrappedValue, [.employeeDetail("employee-1")])

        navigation.selectCompactTab("sales")
        navigation.selectCompactTab(AppNavigationModel.moreKey)
        XCTAssertEqual(navigation.activeDestinationKey, "employees")
        XCTAssertEqual(navigation.compactTab(pinnedKeys: ["sales"]), AppNavigationModel.moreKey)

        // The regular sidebar stack pops the detail; compact More sees it too.
        navigation.path(for: "employees").wrappedValue = []
        XCTAssertEqual(more.wrappedValue, [.module("employees")])
        navigation.append(.employeeDetail("employee-2"), to: "employees")
        XCTAssertEqual(more.wrappedValue, [.module("employees"), .employeeDetail("employee-2")])
        more.wrappedValue = []
        XCTAssertTrue(navigation.path(for: "employees").wrappedValue.isEmpty)
        XCTAssertEqual(navigation.activeDestinationKey, AppNavigationModel.moreKey)
    }

    func testSidebarDestinationReusesItsOwnPathWhenReturningToCompact() {
        let navigation = AppNavigationModel()
        navigation.selectDestination("employees")
        navigation.append(.employeeDetail("employee-1"), to: "employees")
        navigation.selectDestination("sales")
        navigation.selectDestination("employees")
        XCTAssertEqual(navigation.path(for: AppNavigationModel.moreKey).wrappedValue,
            [.module("employees"), .employeeDetail("employee-1")])
        navigation.sanitize(visibleDestinationKeys: ["sales"])
        XCTAssertTrue(navigation.path(for: "employees").wrappedValue.isEmpty)
        XCTAssertTrue(navigation.path(for: AppNavigationModel.moreKey).wrappedValue.isEmpty)
    }

    func testDestinationSelectionAdaptsBetweenSidebarAndCompactMore() {
        let navigation = AppNavigationModel()

        navigation.selectDestination("customers")

        XCTAssertEqual(navigation.selectedDestinationKey, "customers")
        XCTAssertEqual(
            navigation.compactTab(pinnedKeys: DestinationRegistry.defaultPinned),
            AppNavigationModel.moreKey
        )
        XCTAssertEqual(
            navigation.path(for: AppNavigationModel.moreKey).wrappedValue,
            [.module("customers")]
        )
    }

    func testDestinationPathsAndRecordSelectionsSurvivePresentationChanges() {
        let navigation = AppNavigationModel()

        navigation.selectDestination("sales")
        navigation.append(.saleDetail("sale-1"), to: "sales")
        navigation.rememberSale("sale-1")
        navigation.selectDestination("inventory")
        navigation.append(.skuDetail("sku-1"), to: "inventory")
        navigation.rememberInventoryItem("sku-1")

        XCTAssertEqual(navigation.path(for: "sales").wrappedValue, [.saleDetail("sale-1")])
        XCTAssertEqual(navigation.path(for: "inventory").wrappedValue, [.skuDetail("sku-1")])
        XCTAssertEqual(navigation.selectedSaleID, "sale-1")
        XCTAssertEqual(navigation.selectedInventoryID, "sku-1")
    }

    func testSanitizeClearsInaccessibleDestinationAndRecordSelection() {
        let navigation = AppNavigationModel(selectedDestinationKey: "sales")
        navigation.rememberSale("sale-1")
        navigation.rememberCustomer("customer-1")
        navigation.append(.module("sales"), to: AppNavigationModel.moreKey)

        navigation.sanitize(visibleDestinationKeys: ["dashboard", "customers"])

        XCTAssertEqual(navigation.selectedDestinationKey, "dashboard")
        XCTAssertNil(navigation.selectedSaleID)
        XCTAssertEqual(navigation.selectedCustomerID, "customer-1")
        XCTAssertTrue(navigation.path(for: AppNavigationModel.moreKey).wrappedValue.isEmpty)
    }

    func testSessionResetClearsSceneNavigationState() {
        let navigation = AppNavigationModel(selectedDestinationKey: "customers")
        navigation.rememberCustomer("customer-1")
        navigation.append(.customerDetail(id: "customer-1", name: "Acme"), to: "customers")

        navigation.resetForSessionChange()

        XCTAssertEqual(navigation.selectedDestinationKey, DestinationRegistry.defaultPinned.first)
        XCTAssertNil(navigation.selectedCustomerID)
        XCTAssertTrue(navigation.path(for: "customers").wrappedValue.isEmpty)
    }

    func testDeletingRecordsOnlyClearsTheMatchingSelection() {
        let navigation = AppNavigationModel()
        navigation.rememberSale("sale-1")
        navigation.rememberInventoryItem("sku-1")
        navigation.rememberCustomer("customer-1")

        navigation.clearSale(ifSelected: "sale-2")
        navigation.clearInventoryItem(ifSelected: "sku-1")
        navigation.clearCustomer(ifSelected: "customer-2")

        XCTAssertEqual(navigation.selectedSaleID, "sale-1")
        XCTAssertNil(navigation.selectedInventoryID)
        XCTAssertEqual(navigation.selectedCustomerID, "customer-1")
    }

    func testBrowsingWorkspaceOnlySplitsWhenBothPanesRemainUseful() {
        XCTAssertTrue(BrowsingWorkspaceLayout.usesSplitView(width: 760, horizontalSizeClass: .regular))
        XCTAssertFalse(BrowsingWorkspaceLayout.usesSplitView(width: 759, horizontalSizeClass: .regular))
        XCTAssertFalse(BrowsingWorkspaceLayout.usesSplitView(width: 1_200, horizontalSizeClass: .compact))
    }

    func testSidebarReservesRoomForBothWorkingPanes() {
        XCTAssertFalse(BrowsingWorkspaceLayout.usesSidebar(width: 382, horizontalSizeClass: .compact))
        XCTAssertFalse(BrowsingWorkspaceLayout.usesSidebar(width: 867, horizontalSizeClass: .regular))
        XCTAssertFalse(BrowsingWorkspaceLayout.usesSidebar(width: 951, horizontalSizeClass: .regular))
        XCTAssertFalse(BrowsingWorkspaceLayout.usesSidebar(width: 1_200, horizontalSizeClass: .compact))
        XCTAssertTrue(BrowsingWorkspaceLayout.usesSidebar(width: 1_200, horizontalSizeClass: .regular))
    }

    func testSplitUsesLocalDivisionAndReturnsToNormalWhenFlat() {
        let size = CGSize(width: 867, height: 560)
        let fold = CGRect(x: 457, y: 0, width: 36, height: size.height)
        let folded = BrowsingWorkspaceLayout.split(
            size: size, division: fold, horizontalSizeClass: .regular, textSize: .large
        )
        XCTAssertEqual(folded, .init(axis: .horizontal, listLength: 457, gap: 36))

        let flat = BrowsingWorkspaceLayout.split(
            size: size, division: nil, horizontalSizeClass: .regular, textSize: .large
        )
        XCTAssertEqual(flat?.gap, 0)
        XCTAssertEqual(flat?.listLength, size.width * 0.38)
        XCTAssertNil(BrowsingWorkspaceLayout.split(
            size: size, division: fold, horizontalSizeClass: .regular, textSize: .accessibility3
        ))
        XCTAssertNil(BrowsingWorkspaceLayout.split(
            size: size, division: fold, horizontalSizeClass: .compact, textSize: .large
        ))
    }

    func testHorizontalFoldOnlyStacksWhenBothPanesFit() {
        let fold = CGRect(x: 0, y: 376, width: 669, height: 40)
        let result = BrowsingWorkspaceLayout.split(
            size: CGSize(width: 669, height: 800), division: fold, horizontalSizeClass: .regular, textSize: .large
        )
        XCTAssertEqual(result, .init(axis: .vertical, listLength: 376, gap: 40))
        XCTAssertNil(BrowsingWorkspaceLayout.split(
            size: CGSize(width: 669, height: 620), division: fold, horizontalSizeClass: .regular, textSize: .large
        ), "The keyboard can leave too little room for the lower pane")
    }

    func testCheckoutKeepsEditorsClearOfTheFold() {
        let fold = CGRect(x: 441, y: 0, width: 36, height: 560)
        let layout = SaleCheckoutLayout(
            spacing: 24, minimumDetailsWidth: 260, minimumCartWidth: 420, forceStack: false, division: fold
        )
        let columns = layout.columns(width: 835)
        XCTAssertFalse(columns.stacked)
        XCTAssertEqual(columns.details, 0..<441)
        XCTAssertEqual(columns.cart, 477..<835)

        let largeText = SaleCheckoutLayout(
            spacing: 24, minimumDetailsWidth: 460, minimumCartWidth: 640, forceStack: true, division: fold
        ).columns(width: 835)
        XCTAssertTrue(largeText.stacked)
        XCTAssertEqual(largeText.details, largeText.cart)
        XCTAssertEqual(largeText.cart, 0..<441)

        let ordinary = SaleCheckoutLayout(
            spacing: 24, minimumDetailsWidth: 260, minimumCartWidth: 420, forceStack: false, division: nil
        )
        XCTAssertTrue(ordinary.columns(width: 350).stacked)
        XCTAssertFalse(ordinary.columns(width: 835).stacked)
        XCTAssertEqual(ordinary.columns(width: 835).cart.lowerBound, 284)
    }

    private func tabDefaults() throws -> UserDefaults {
        let suite = "AppNavigationModelTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func makeAuth(permissions: [String]) -> AuthStore {
        let auth = AuthStore(api: APIClient(session: URLSession(configuration: .ephemeral)))
        auth.user = SessionUser(
            id: "staff", email: "staff@example.invalid", fullName: "Staff", roleId: "staff", roleName: "Staff",
            homeWarehouse: nil, isAdmin: false, permissions: permissions, approvalPermissions: [], mfaMethod: nil
        )
        return auth
    }
}
