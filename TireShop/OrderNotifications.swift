import SwiftUI

struct ShopUnreadCounts: Decodable, Equatable {
    let orders, inquiries: Int
    static let empty = Self(orders: 0, inquiries: 0)

    func count(for destination: String) -> Int {
        switch destination {
        case "orders": return orders
        case "retailInquiries": return inquiries
        default: return 0
        }
    }

    func moreCount(pinned: [String]) -> Int {
        ["orders", "retailInquiries"].filter { !pinned.contains($0) }.reduce(0) { $0 + count(for: $1) }
    }

    static func isPlaced(prepaid: Bool?, paidAt: String?) -> Bool {
        prepaid != true || paidAt != nil
    }
}

private enum ShopUnreadKey: EnvironmentKey {
    static let defaultValue = ShopUnreadCounts.empty
}

extension EnvironmentValues {
    var shopUnread: ShopUnreadCounts {
        get { self[ShopUnreadKey.self] }
        set { self[ShopUnreadKey.self] = newValue }
    }
}

extension Notification.Name {
    static let shopNotificationsChanged = Notification.Name("tireShop.shopNotificationsChanged")
}

struct ShopBadgeRefresh: ViewModifier {
    @EnvironmentObject private var auth: AuthStore
    @Environment(\.scenePhase) private var phase
    @Binding var counts: ShopUnreadCounts
    @State private var refresh = 0
    @State private var owner: AppSessionIdentity?

    private struct Watch: Equatable {
        let session: AppSessionIdentity?
        let active: Bool
        let revision: Int
    }

    func body(content: Content) -> some View {
        let watch = Watch(session: !auth.isLocal && auth.canOperateShopOrders ? AppSessionIdentity(auth) : nil,
                          active: phase == .active, revision: refresh)
        content
            .environment(\.shopUnread, counts)
            .onReceive(NotificationCenter.default.publisher(for: .shopNotificationsChanged)) { _ in refresh &+= 1 }
            .task(id: watch) {
                if owner != watch.session {
                    counts = .empty
                    owner = watch.session
                }
                guard watch.active, let session = watch.session else { return }
                while !Task.isCancelled, session.isCurrent(auth), auth.canOperateShopOrders {
                    do {
                        let latest: ShopUnreadCounts = try await APIClient.shared.request(
                            "/notifications/operations-unread", cachePolicy: .reloadIgnoringLocalCacheData
                        )
                        guard !Task.isCancelled, session.isCurrent(auth) else { return }
                        counts = latest
                    } catch let error as APIError where error.status == 403 {
                        if !Task.isCancelled { counts = .empty }
                        return
                    } catch {
                        // Keep the last count on transient failures.
                    }
                    do { try await Task.sleep(for: .seconds(30)) } catch { return }
                }
            }
    }
}

struct ShopReadTracking: ViewModifier {
    @EnvironmentObject private var auth: AuthStore
    @Environment(\.scenePhase) private var phase
    let section: String
    let ids: [String]

    func body(content: Content) -> some View {
        let visible = !auth.isLocal && auth.canOperateShopOrders && phase == .active ? ids : []
        content.task(id: visible) {
            guard !visible.isEmpty, !Task.isCancelled else { return }
            let session = AppSessionIdentity(auth)
            let payload: [String: JSONValue] = ["section": .string(section), "ids": .array(visible.map(JSONValue.string))]
            do {
                let _: EmptyResponse = try await APIClient.shared.request(
                    "/notifications/operations-read", method: "POST", body: payload, expectedServerURL: session.server
                )
                if session.isCurrent(auth) { NotificationCenter.default.post(name: .shopNotificationsChanged, object: nil) }
            } catch {
                // Leave unread on failure and retry when the app becomes active again.
            }
        }
    }
}

/// General notifications have a shared read flag. Order and inquiry counters
/// remain per user and must not be cleared when the general feed is opened.
struct FeedBadge: Equatable {
    private(set) var unread = 0
    private(set) var latest: Date?
    private(set) var alertSequence = 0
    private var seeded = false

    mutating func accept(_ page: NotificationsPage) {
        unread = max(0, page.unread)
        defer { seeded = true }
        guard let note = page.items.first, let date = AppFormat.date(note.createdAt),
              latest.map({ date > $0 }) ?? true else { return }
        if seeded && note.readAt == nil && unread > 0 { alertSequence += 1 }
        latest = date
    }

    mutating func clear() { unread = 0 }
}

extension AppNotification {
    func destination(canViewOrders: Bool) -> AppRoute? {
        guard canViewOrders, let id = entityId?.nilIfBlank else { return nil }
        if entityType == "Order" { return .orderDetail(id) }
        if entityType == "RetailInquiry" { return .module("retailInquiries") }
        return nil
    }
}

private enum FeedUnreadKey: EnvironmentKey {
    static let defaultValue = 0
}

extension EnvironmentValues {
    var feedUnread: Int {
        get { self[FeedUnreadKey.self] }
        set { self[FeedUnreadKey.self] = newValue }
    }
}

extension Notification.Name {
    static let feedMarkedRead = Notification.Name("tireShop.feedMarkedRead")
}

struct FeedBadgeRefresh: ViewModifier {
    @EnvironmentObject private var auth: AuthStore
    @Environment(\.scenePhase) private var phase
    @Binding var badge: FeedBadge
    @State private var owner: AppSessionIdentity?
    @State private var revision = 0

    private struct Watch: Equatable {
        let owner: AppSessionIdentity
        let active: Bool
        let revision: Int
    }

    func body(content: Content) -> some View {
        let watch = Watch(owner: AppSessionIdentity(auth), active: phase == .active, revision: revision)
        content
            .environment(\.feedUnread, owner == watch.owner ? badge.unread : 0)
            .sensoryFeedback(.success, trigger: badge.alertSequence) { old, new in new > old }
            .onReceive(NotificationCenter.default.publisher(for: .feedMarkedRead)) { notification in
                guard notification.object as? AppSessionIdentity == watch.owner else { return }
                badge.clear()
                revision &+= 1
            }
            .task(id: watch) {
                if owner != watch.owner {
                    badge = FeedBadge()
                    owner = watch.owner
                }
                guard watch.active, watch.owner.userId != nil else { return }
                while !Task.isCancelled && watch.owner.isCurrent(auth) {
                    if let page = try? await NotificationsAPI().list(page: 1, pageSize: 1) {
                        guard !Task.isCancelled, watch.owner.isCurrent(auth), watch.revision == revision else { return }
                        badge.accept(page)
                    }
                    do { try await Task.sleep(for: .seconds(30)) } catch { return }
                }
            }
    }
}

struct FeedButton: View {
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.feedUnread) private var unread
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: unread > 0 ? "bell.badge.fill" : "bell")
                .symbolRenderingMode(.palette)
                .foregroundStyle(unread > 0 ? Color.red : Theme.primary, Theme.primary)
                .frame(minWidth: 36, minHeight: 44)
        }
        .accessibilityLabel(i18n.t("nav.notifications"))
        .accessibilityValue(i18n.shop("\(unread) unread", "\(unread) 条未读"))
    }
}
