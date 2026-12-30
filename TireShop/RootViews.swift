import SwiftUI
import UIKit

enum AppRoute: Hashable {
    case profile
    case customizeTabs
    case module(String)
    case tapToPayEducation
    case skuDetail(String)
    case skuForm(String?)
    case adjustStock(String)
    case saleDetail(String, warehouseCodes: [String] = [])
    case filteredSales(DashboardSaleStatus)
    case bestSellers(months: Int, warehouse: String?)
    case orderDetail(String)
    case editSale(String)
    case startReturn(saleId: String, saleRef: String?)
    case returnDetail(String)
    case workOrderDetail(String)
    case inventoryCountDetail(String)
    case newInventoryCount
    case transferDetail(String)
    case newTransfer
    case containerDetail(String)
    case purchaseOrderDetail(String)
    case supplierPurchaseOrders(String)
    case supplierDetail(String)
    case vendorDetail(String)
    case paymentApplicationDetail(String)
    case paymentApplicationEditor(id: String?, vendorId: String?)
    case tapToPay(invoiceId: String, amount: Double, saleId: String?, saleRef: String?, customerName: String?)
    case customerDetail(id: String, name: String)
    case customersAtRisk
    case customerAnalyticsDetail(customerId: String, query: CustomerAnalyticsQuery)
    case employeeDetail(String)
    case skuPicker
    case customerPicker
    case newCustomer
}

struct RootGateView: View {
    @Environment(\.scenePhase) private var phase
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @EnvironmentObject private var shopClock: ShopClockStore
    @State private var backupCodesRemaining: Int?

    var body: some View {
        Group {
            if !auth.ready {
                if let error = auth.restoreError {
                    CenteredScrollContent {
                        VStack(spacing: Theme.Space.md) {
                            Text(i18n.t("login.restoreTitle"))
                                .font(.headline)
                            Text(i18n.t(error))
                                .foregroundStyle(Theme.muted)
                                .multilineTextAlignment(.center)
                            PrimaryButton(title: i18n.t("common.retry")) {
                                if error == "login.sessionRemovalFailed" {
                                    auth.signOut()
                                } else {
                                    Task { await auth.restore() }
                                }
                            }
                            SecondaryButton(title: i18n.t("login.signIn")) {
                                auth.signOut()
                            }
                        }
                        .padding(Theme.Space.lg)
                        .frame(maxWidth: 480)
                        .multilineTextAlignment(.center)
                    }
                    .background(Theme.background)
                } else {
                    LoadingView(label: i18n.t("common.loading"))
                }
            } else if let user = auth.user {
                if shopClock.isReady(for: user.id) {
                    RootNavigatorView().id(auth.sessionRevision)
                } else {
                    LoadingView(label: i18n.t("common.loading"))
                }
            } else {
                LoginView { backupCodesRemaining = $0 }
            }
        }
        // LoginView is removed as soon as MFA installs the session.
        .alert(i18n.t("login.backupUsedTitle"), isPresented: Binding(
            get: { backupCodesRemaining != nil },
            set: { if !$0 { backupCodesRemaining = nil } }
        ), presenting: backupCodesRemaining) { _ in
            Button(i18n.t("common.ok")) { backupCodesRemaining = nil }
        } message: { remaining in
            Text(i18n.t("login.backupUsedBody", ["count": remaining]))
        }
        .task {
            if !auth.ready {
                await auth.restore()
            }
        }
        .onChange(of: phase) { _, next in
            if next == .active { Task { await auth.refreshSession() } }
        }
        .task(id: auth.user != nil && phase == .active ? auth.sessionRevision : nil) {
            guard auth.user != nil, phase == .active else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                await auth.refreshSession()
            }
        }
        .task(id: auth.user?.id) {
            if let userID = auth.user?.id {
                await shopClock.refresh(for: userID)
            } else {
                shopClock.resetSession()
            }
        }
        .onChange(of: auth.sessionRevision) { _, _ in
            TapToPayTerminalController.shared.resetForSessionChange()
        }
        .debugLayoutProbe("RootGate")
    }
}

/// App-level keyboard session state.
///
/// Submitting the login form arms iOS's AutoFill "save this password?" flow.
/// Because a successful sign-in immediately swaps `LoginView` for the
/// authenticated hierarchy, AutoFill can end up presenting its hidden save
/// controller into a hierarchy that no longer exists — the console shows
/// "Keyboard cannot present view controllers". The presentation fails, but the
/// keyboard session is left half-open: UIKit posts `keyboardWillShow` with a
/// 320–347pt frame and never posts the matching hide, so SwiftUI's keyboard
/// avoidance shrinks the authenticated root until the app is backgrounded.
///
/// A keyboard that is coming on screen while nothing in the app is first
/// responder is always one of these orphans, which is what `isOrphaned` detects.
enum KeyboardSession {
    /// Resigns first responder app-wide, synchronously.
    ///
    /// SwiftUI's `@FocusState` is only applied on the next update pass, which is
    /// too late to matter here — this lets AutoFill start and finish its
    /// save-password work while the login hierarchy is still mounted.
    @MainActor
    static func dismiss(in window: UIWindow?) {
        window?.endEditing(true)
    }

    /// Closes a keyboard session that has no first responder.
    ///
    /// The orphaned session can't be dismissed with `endEditing` — there is
    /// nothing to resign. Instead, give the keyboard a real responder to attach
    /// to and immediately resign it, which makes UIKit run its normal teardown
    /// and post the `keyboardWillHide` that never arrived. The stand-in field
    /// carries an empty `inputView`, so no keyboard becomes visible.
    @MainActor
    static func dismissOrphanedSession(in window: UIWindow?) {
        guard let window else { return }

        let field = UITextField(frame: .zero)
        field.inputView = UIView()
        field.inputAccessoryView = UIView()
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.isHidden = true
        window.addSubview(field)
        field.becomeFirstResponder()
        field.resignFirstResponder()
        field.removeFromSuperview()
        DebugLayoutLog.event("dismissOrphanedSession ran")
    }

    /// True when a keyboard geometry notification describes a keyboard moving on
    /// screen with no text input focused anywhere in the app.
    @MainActor
    static func isOrphaned(_ notification: Notification, in window: UIWindow?) -> Bool {
        guard
            let endFrame = (notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue,
            let window
        else { return false }

        // A keyboard parked at or below the bottom edge is on its way out.
        guard endFrame.height > 0, endFrame.minY < window.bounds.height else { return false }

        // `sendAction(to: nil)` walks the responder chain from the first
        // responder. Verified on device: with a field focused this captures the
        // `UITextField`; with nothing focused the box stays nil. Testing for
        // `UITextInput` rather than non-nil keeps it failing closed either way.
        return !(window.tireShopFirstResponder is UITextInput)
    }

    #if DEBUG
    /// Names the responder `isOrphaned` resolves to, so the physical-device
    /// console can show whether detection is behaving.
    @MainActor
    static func debugFirstResponderDescription(in window: UIWindow?) -> String {
        guard let responder = window?.tireShopFirstResponder else { return "nil" }
        return "\(type(of: responder))\(responder is UITextInput ? "(textInput)" : "")"
    }
    #endif
}

private extension UIView {
    var tireShopFirstResponder: UIResponder? {
        if isFirstResponder { return self }
        for subview in subviews {
            if let responder = subview.tireShopFirstResponder { return responder }
        }
        return nil
    }
}

struct RootNavigatorView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var tabs: TabsStore
    @EnvironmentObject private var i18n: I18nStore
    @EnvironmentObject private var navigation: AppNavigationModel
    @EnvironmentObject private var presentationContext: ScenePresentationContext
    @State private var showTapToPayAnnouncement = false
    @StateObject private var checkReminders = CheckReminderStore()
    @State private var orderUnread = ShopUnreadCounts.empty
    @State private var feedBadge = FeedBadge()

    private var visiblePinned: [Destination] {
        tabs.visiblePinned(auth: auth)
    }

    private var visibleKeys: [String] {
        DestinationRegistry.visibleDestinations(auth: auth).map(\.key)
    }

    private var canAccessChecks: Bool {
        DestinationRegistry.isVisible("checks", auth: auth)
    }

    private var compactSelection: Binding<String> {
        Binding(
            get: { navigation.compactTab(pinnedKeys: visiblePinned.map(\.key)) },
            set: { navigation.selectCompactTab($0) }
        )
    }

    private var sidebarSelection: Binding<String?> {
        Binding(
            get: {
                DestinationRegistry.destination(for: navigation.activeDestinationKey) == nil
                    ? nil
                    : navigation.activeDestinationKey
            },
            set: { key in
                if let key { navigation.selectDestination(key) }
            }
        )
    }

    var body: some View {
        GeometryReader { proxy in
            Group {
                if BrowsingWorkspaceLayout.usesSidebar(width: proxy.size.width, horizontalSizeClass: horizontalSizeClass) {
                    regularNavigation
                } else {
                    compactNavigation
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { note in
            handleKeyboardGeometry(note)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            handleKeyboardGeometry(note)
        }
        .tint(Theme.primary)
        .environmentObject(checkReminders)
        .modifier(ShopBadgeRefresh(counts: $orderUnread))
        .modifier(FeedBadgeRefresh(badge: $feedBadge))
        .task(id: auth.user?.id) {
            checkReminders.reset(for: auth.user?.id)
            if canAccessChecks {
                await checkReminders.refresh()
            }
        }
        .onChange(of: canAccessChecks) { _, _ in
            checkReminders.reset(for: auth.user?.id)
            refreshCheckReminders()
        }
        .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { _ in
            refreshCheckReminders()
        }
        .onReceive(NotificationCenter.default.publisher(for: .checkRegisterDidChange)) { _ in
            refreshCheckReminders()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refreshCheckReminders() }
        }
        .fullScreenCover(isPresented: $showTapToPayAnnouncement) {
            TapToPayLaunchAnnouncementView(
                canManageSettings: auth.has("settings.manage"),
                onDone: markTapToPayAnnouncementSeen
            )
        }
        .onAppear(perform: maybeShowTapToPayAnnouncement)
        .onChange(of: auth.user?.id) { _, _ in
            maybeShowTapToPayAnnouncement()
        }
        .onChange(of: visibleKeys, initial: true) { _, keys in
            let useInbox = auth.user?.warehouseScope != nil && navigation.selectedDestinationKey == "dashboard"
                && !keys.contains("dashboard") && keys.contains("notifications")
            navigation.sanitize(visibleDestinationKeys: Set(keys), pinnedKeys: tabs.pinned)
            if useInbox { navigation.selectDestination("notifications") }
        }
        .onChange(of: tabs.pinned) { _, keys in
            navigation.sanitize(visibleDestinationKeys: Set(visibleKeys), pinnedKeys: keys)
        }
        .debugLayoutProbe("RootNavigator")
    }

    private var compactNavigation: some View {
        TabView(selection: compactSelection) {
            ForEach(visiblePinned) { destination in
                NavigationShell(
                    title: destination.localizedTitle(using: i18n),
                    pathOwner: destination.key
                ) {
                    DestinationView(destination: destination)
                }
                .tabItem {
                    Label(destination.localizedTitle(using: i18n), systemImage: destination.systemImage)
                }
                .badge(destination.key == "notifications" ? feedBadge.unread : orderUnread.count(for: destination.key))
                .tag(destination.key)
            }

            NavigationShell(title: i18n.t("nav.more"), pathOwner: AppNavigationModel.moreKey) {
                DestinationDirectory()
            }
            .tabItem {
                Label(i18n.t("nav.more"), systemImage: "line.3.horizontal")
            }
            .badge(orderUnread.moreCount(pinned: visiblePinned.map(\.key)))
            .tag(AppNavigationModel.moreKey)
        }
    }

    private var regularNavigation: some View {
        NavigationSplitView(columnVisibility: $navigation.sidebarVisibility) {
            DestinationDirectory(selection: sidebarSelection)
                .navigationTitle("TireShop")
                .listStyle(.sidebar)
                .navigationSplitViewColumnWidth(BrowsingWorkspaceLayout.sidebarWidth)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    Button {
                        navigation.append(.customizeTabs, to: navigation.selectedDestinationKey)
                    } label: {
                        Label(i18n.t("more.customizeTabs"), systemImage: "slider.horizontal.3")
                            .labelStyle(DestinationLabelStyle())
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, Theme.Space.lg)
                            .padding(.vertical, Theme.Space.md)
                    }
                    .buttonStyle(.plain)
                    .background(.bar)
                }
        } detail: {
            if let destination = selectedDestination {
                NavigationShell(
                    title: destination.localizedTitle(using: i18n),
                    pathOwner: destination.key
                ) {
                    DestinationView(destination: destination)
                }
            } else {
                NavigationShell(title: i18n.t("nav.more"), pathOwner: AppNavigationModel.moreKey) {
                    DestinationDirectory()
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
    }

    private var selectedDestination: Destination? {
        DestinationRegistry.destination(for: navigation.activeDestinationKey).flatMap { destination in
            DestinationRegistry.isVisible(destination, auth: auth) ? destination : nil
        }
    }

    private func handleKeyboardGeometry(_ notification: Notification) {
        guard KeyboardSession.isOrphaned(notification, in: presentationContext.window) else { return }
        DebugLayoutLog.event("orphanedKeyboardDetected")
        // Let UIKit finish the in-flight show before reclaiming the session.
        Task { @MainActor in
            KeyboardSession.dismissOrphanedSession(in: presentationContext.window)
        }
    }

    private func refreshCheckReminders() {
        guard scenePhase == .active, canAccessChecks else { return }
        Task { await checkReminders.refresh() }
    }

    private var tapToPayAnnouncementKey: String? {
        guard let userId = auth.user?.id else { return nil }
        return "ttpoiLaunchAnnouncementSeen.v1.\(userId)"
    }

    private func maybeShowTapToPayAnnouncement() {
        guard !auth.isLocal, auth.has("payments.collect") || auth.has("settings.manage"), let key = tapToPayAnnouncementKey else { return }
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        showTapToPayAnnouncement = true
    }

    private func markTapToPayAnnouncementSeen() {
        if let key = tapToPayAnnouncementKey {
            UserDefaults.standard.set(true, forKey: key)
        }
        showTapToPayAnnouncement = false
    }
}

struct NavigationShell<Content: View>: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var navigation: AppNavigationModel

    let title: String
    let pathOwner: String
    let content: Content

    init(title: String, pathOwner: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.pathOwner = pathOwner
        self.content = content()
    }

    var body: some View {
        NavigationStack(path: navigation.path(for: pathOwner)) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaInset(edge: .top, spacing: 0) {
                    if DestinationRegistry.isVisible("checks", auth: auth) {
                        CheckReminderBanner {
                            NotificationCenter.default.post(name: .showCurrentChecks, object: nil)
                            navigation.showChecks()
                        }
                    }
                }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if pathOwner == "dashboard" || pathOwner == AppNavigationModel.moreKey {
                        ToolbarItem(placement: .topBarLeading) {
                            FeedButton { navigation.append(.module("notifications"), to: pathOwner) }
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        AvatarButton(name: auth.user?.fullName) {
                            navigation.append(.profile, to: pathOwner)
                        }
                    }
                }
                .navigationDestination(for: AppRoute.self) { route in
                    AppRouteDestinationView(route: route)
                }
        }
        .debugLayoutProbe("NavigationShell[\(title)]")
    }
}

struct DestinationView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore

    let destination: Destination

    var body: some View {
        switch destination.key {
        case "dashboard":
            DashboardNativeView()
        case "notifications":
            NotificationsNativeView()
        case "newQuote":
            NewQuoteNativeView()
        case "sales":
            SalesListNativeView()
        case "orders":
            OrdersListNativeView()
        case "inventory":
            InventoryListNativeView()
        case "transfers":
            StockTransfersListNativeView()
        case "skuManagement":
            SkuManagementNativeView()
        case "storefrontManage":
            StorefrontManagementNativeView()
        case "tireAttributes":
            TireAttributesNativeView()
        case "brandInfo":
            BrandInfoNativeView()
        case "inventoryCounts":
            InventoryCountsListNativeView()
        case "stockAdjustments":
            StockAdjustmentsLogNativeView()
        case "purchasing":
            if auth.isLocal { WarehouseReceivingScreen() } else { PurchasingNativeView() }
        case "vendors":
            VendorsListNativeView()
        case "customers":
            CustomersListNativeView()
        case "customerAnalytics":
            CustomerAnalyticsNativeView()
        case "customerRelations":
            CustomerRelationsNativeView()
        case "workOrders":
            WorkOrdersListNativeView()
        case "returns":
            ReturnsListNativeView()
        case "money":
            MoneyNativeView()
        case "accounting":
            AccountingNativeView()
        case "cashAccounts":
            CashAccountsNativeView()
        case "checks":
            ChecksNativeView()
        case "fet":
            FetNativeView()
        case "eod":
            EodNativeView()
        case "monthlySales":
            MonthlySalesNativeView()
        case "tapToPay":
            TapToPayEducationView()
        case "employees":
            EmployeesListNativeView()
        case "commissions":
            CommissionsNativeView()
        case "approvals":
            ApprovalsNativeView()
        case "activity":
            ActivityNativeView()
        case "users":
            UsersNativeView()
        case "roles":
            RolesNativeView()
        case "apiKeys":
            ApiKeysNativeView()
        case "warehouses":
            WarehousesNativeView()
        case "retailInquiries":
            RetailInquiriesView()
        case "storefrontSettings":
            StorefrontSettingsView()
        case "storefrontVisitors":
            StorefrontVisitorsView()
        case "replenishment":
            ReplenishmentScreen()
        case "suppliers":
            PurchasingSuppliersListView()
        case "warehouseAccounts":
            WarehouseAccountsScreen()
        case "paymentAccounts":
            PaymentAccountsScreen()
        case "warehousePerformance":
            WarehousePerformanceScreen()
        case "accountingPeriods":
            AccountingPeriodsScreen()
        case "stripeClearing":
            StripeClearingScreen()
        case "fetLedger":
            FETLedgerScreen()
        case "fetSources":
            FETSourcesScreen()
        case "contactDirectory":
            ContactDirectoryView()
        case "tiers":
            PriceTiersScreen()
        case "taxData":
            TaxDataNativeView()
        case "shopSettings":
            ShopSettingsNativeView()
        default:
            PlaceholderScreen(
                title: destination.localizedTitle(using: i18n),
                blurb: destination.blurb ?? i18n.t("placeholder.comingSoon")
            )
        }
    }
}

struct DestinationLabelStyle: LabelStyle {
    @Environment(\.dynamicTypeSize) private var textSize
    @ScaledMetric(relativeTo: .body) private var iconWidth: CGFloat = 26

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: Theme.Space.md) {
            if !textSize.isAccessibilitySize {
                configuration.icon
                    .frame(width: iconWidth)
                    .accessibilityHidden(true)
            }
            configuration.title
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        }
    }
}

struct DestinationDirectory: View {
    @Environment(\.shopUnread) private var orderUnread
    @Environment(\.feedUnread) private var feedUnread
    @Environment(\.dynamicTypeSize) private var textSize
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @EnvironmentObject private var navigation: AppNavigationModel
    @EnvironmentObject private var tabs: TabsStore
    @State private var search = ""

    var selection: Binding<String?>?

    var body: some View {
        let groups = DestinationRegistry.groups(auth: auth, search: search, using: i18n)
        List(selection: selection) {
            if selection == nil && search.nilIfBlank == nil {
                Section {
                    NavigationLink(value: AppRoute.customizeTabs) {
                        Label(i18n.t("more.customizeTabs"), systemImage: "slider.horizontal.3")
                            .labelStyle(DestinationLabelStyle())
                    }
                }
            }
            ForEach(groups, id: \.0) { group, destinations in
                Section {
                    ForEach(destinations) { destination in
                        if selection != nil {
                            label(destination).tag(destination.key)
                        } else {
                            Button {
                                search = ""
                                navigation.selectDestination(destination.key)
                            } label: {
                                AdaptiveStack {
                                    label(destination)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Group {
                                        if tabs.pinned.contains(destination.key) {
                                            if textSize.isAccessibilitySize {
                                                Text(i18n.t("more.onTabBar")).font(.caption)
                                            } else {
                                                Image(systemName: "pin.fill")
                                                    .accessibilityLabel(i18n.t("more.onTabBar"))
                                            }
                                        }
                                        if !textSize.isAccessibilitySize {
                                            Image(systemName: "chevron.forward").accessibilityHidden(true)
                                        }
                                    }
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                }
                                .frame(minHeight: 32)
                                .contentShape(Rectangle())
                            }
                        }
                    }
                } header: {
                    if group != .main { Text(group.localizedTitle(using: i18n)) }
                }
            }
        }
        .overlay {
            if groups.isEmpty { ContentUnavailableView.search(text: search) }
        }
        .searchable(text: $search, prompt: Text(i18n.t("common.search")))
    }

    private func label(_ destination: Destination) -> some View {
        Label {
            HStack(spacing: Theme.Space.sm) {
                Text(destination.localizedTitle(using: i18n)).foregroundStyle(.primary)
                let count = destination.key == "notifications" ? feedUnread : orderUnread.count(for: destination.key)
                if count > 0 {
                    Text(count.formatted()).font(.caption.bold().monospacedDigit())
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .foregroundStyle(.white).background(Color.red, in: Capsule())
                        .accessibilityLabel(i18n.shop("\(count) unread", "\(count) 条未读"))
                }
            }
        } icon: {
            Image(systemName: destination.systemImage)
                .foregroundStyle(Theme.primary)
        }
        .labelStyle(DestinationLabelStyle())
        .font(.body)
    }
}

struct CustomizeTabsView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var tabs: TabsStore
    @EnvironmentObject private var i18n: I18nStore

    var body: some View {
        let pinned = tabs.visiblePinned(auth: auth)
        let full = pinned.count >= DestinationRegistry.maxPinned
        List {
            Section {
                Text(i18n.t("customize.intro", [
                    "max": DestinationRegistry.maxPinned,
                    "count": pinned.count
                ]))
                .font(.subheadline)
                .foregroundStyle(Theme.muted)

                ForEach(pinned) { destination in
                    pinButton(destination, pinned: true)
                }
            } footer: {
                if full {
                    Text(i18n.t("customize.fullBody", ["max": DestinationRegistry.maxPinned]))
                }
            }
            ForEach(DestinationRegistry.groups(auth: auth, search: "", using: i18n), id: \.0) { group, destinations in
                let available = destinations.filter { !tabs.pinned.contains($0.key) }
                if !available.isEmpty {
                    Section {
                        ForEach(available) { destination in
                            pinButton(destination, pinned: false).disabled(full)
                        }
                    } header: {
                        if group != .main { Text(group.localizedTitle(using: i18n)) }
                    }
                }
            }
        }
        .navigationTitle(i18n.t("screen.customizeTabs"))
    }

    private func pinButton(_ destination: Destination, pinned: Bool) -> some View {
        Button {
            tabs.toggle(destination, auth: auth)
        } label: {
            HStack {
                Label(destination.localizedTitle(using: i18n), systemImage: destination.systemImage)
                    .labelStyle(DestinationLabelStyle())
                    .foregroundStyle(.primary)
                Spacer()
                Image(systemName: pinned ? "minus.circle.fill" : "plus.circle")
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 32)
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(pinned ? .isSelected : [])
    }
}

struct ProfileView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore

    var body: some View {
        List {
            if auth.has("customers.analytics.view") {
                Section {
                    NavigationLink(value: AppRoute.module("customerAnalytics")) {
                        Label(i18n.t("nav.customerAnalytics"), systemImage: "chart.bar.xaxis")
                    }
                }
            }
            if let user = auth.user {
                Section(i18n.t("profile.account")) {
                    LabeledContent(i18n.t("profile.displayName"), value: user.fullName)
                    LabeledContent(i18n.t("profile.email"), value: user.email)
                    LabeledContent(i18n.t("profile.role"), value: user.roleName)
                    if let code = auth.localWarehouseCode {
                        LabeledContent(i18n.shop("Assigned warehouse", "分配仓库"), value: code)
                    } else if user.warehouseScope == "ALL" {
                        LabeledContent(i18n.shop("Warehouse access", "仓库访问范围"), value: i18n.t("inventory.allWarehouses"))
                    }
                    if !auth.isLocal, let homeWarehouse = user.homeWarehouse?.nilIfBlank {
                        LabeledContent("Home warehouse", value: homeWarehouse)
                    }
                }

                Section {
                    NavigationLink {
                        PhoneUploadView().id(auth.sessionRevision)
                    } label: {
                        Label(i18n.shop("Upload from phone", "手机上传"), systemImage: "qrcode.viewfinder")
                    }
                }

                Section(i18n.t("profile.mfaTitle")) {
                    NavigationLink {
                        AccountSettingsView(user: user)
                            .id(user.id)
                    } label: {
                        Label(i18n.t("profile.settings"), systemImage: "person.badge.key")
                    }
                    LabeledContent(i18n.t("profile.mfaStatus"), value: mfaStatus(user.mfaMethod))
                }
            }

            Section {
                Picker(i18n.t("profile.language"), selection: Binding(
                    get: { i18n.language },
                    set: { i18n.setLanguage($0) }
                )) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(language.label).tag(language)
                    }
                }
                .wrappingPickerLabel(i18n.t("profile.language"), value: i18n.language.label)
            } header: {
                Text(i18n.t("profile.language"))
            } footer: {
                Text(i18n.t("profile.languageNote"))
            }

            Section(i18n.t("profile.helpLegal")) {
                if let privacyURL = URL(string: "https://laolin.net/privacy") {
                    Link(destination: privacyURL) {
                        Label(i18n.t("profile.privacyPolicy"), systemImage: "hand.raised")
                    }
                }

                if let supportURL = URL(string: "https://laolin.net/support") {
                    Link(destination: supportURL) {
                        Label(i18n.t("profile.support"), systemImage: "questionmark.circle")
                    }
                }

                LabeledContent(i18n.t("profile.version"), value: AppVersion.displayValue)
            }

            Section {
                Button(role: .destructive) {
                    auth.signOut()
                } label: {
                    Text(i18n.t("profile.signOut"))
                }
            }
        }
        .navigationTitle(i18n.t("screen.profile"))
    }

    private func mfaStatus(_ method: String?) -> String {
        switch method {
        case "TOTP": return i18n.t("profile.mfaOnTotp")
        case "EMAIL": return i18n.t("profile.mfaOnEmail")
        default: return i18n.t("profile.mfaOff")
        }
    }
}
