import SwiftUI

enum BrowsingRecordKind: String, Sendable {
    case sale
    case inventory
    case customer
}

struct BrowsingRecordChange: Sendable {
    let kind: BrowsingRecordKind
    let id: String
    let deleted: Bool
}

extension Notification.Name {
    static let browsingRecordDidChange = Notification.Name("tireShop.browsingRecordDidChange")
}

@MainActor
enum BrowsingRecords {
    static func changed(_ kind: BrowsingRecordKind, id: String, deleted: Bool = false) {
        NotificationCenter.default.post(
            name: .browsingRecordDidChange,
            object: BrowsingRecordChange(kind: kind, id: id, deleted: deleted)
        )
    }
}

extension GeometryProxy {
    /// The SDK adds this query in iOS 27.1. Xcode 27.0 ships SwiftUI 8.0.84.
    var activeDivision: CGRect? {
        #if canImport(SwiftUI, _version: 8.0.85)
        if #available(iOS 27.1, *) {
            return reservedRegions(kind: .division).first?.frame
        }
        #endif
        return nil
    }
}

enum BrowsingWorkspaceLayout {
    static let minimumSplitWidth: CGFloat = 760
    static let sidebarWidth: CGFloat = 280

    /// Keep the same tab shell when a phone opens, closes or enters side-by-side
    /// multitasking. A persistent sidebar must leave both working panes usable.
    static func usesSidebar(width: CGFloat, horizontalSizeClass: UserInterfaceSizeClass?) -> Bool {
        horizontalSizeClass == .regular && width >= minimumSplitWidth + sidebarWidth + 1
    }

    static func usesSplitView(
        width: CGFloat,
        horizontalSizeClass: UserInterfaceSizeClass?,
        textSize: DynamicTypeSize = .large
    ) -> Bool {
        horizontalSizeClass == .regular && width >= minimumSplitWidth && !textSize.isAccessibilitySize
    }

    struct Split: Equatable {
        let axis: Axis
        let listLength: CGFloat
        let gap: CGFloat
    }

    static func split(
        size: CGSize,
        division: CGRect?,
        horizontalSizeClass: UserInterfaceSizeClass?,
        textSize: DynamicTypeSize
    ) -> Split? {
        guard horizontalSizeClass == .regular, !textSize.isAccessibilitySize else { return nil }
        if let division, !division.isEmpty, division.intersects(CGRect(origin: .zero, size: size)) {
            // The fold can be off center because a vertical system bar occupies
            // just one side. Its coordinates are local to the working area.
            if division.height > division.width {
                guard division.minX >= 320, size.width - division.maxX >= 320 else { return nil }
                return Split(axis: .horizontal, listLength: division.minX, gap: division.width)
            }
            guard size.width >= 320, division.minY >= 320, size.height - division.maxY >= 320 else { return nil }
            return Split(axis: .vertical, listLength: division.minY, gap: division.height)
        }
        guard usesSplitView(width: size.width, horizontalSizeClass: horizontalSizeClass, textSize: textSize)
        else { return nil }
        return Split(axis: .horizontal, listLength: min(420, max(320, size.width * 0.38)), gap: 0)
    }
}

/// Keep an active detail and its sheets mounted through a fold. A compact
/// launch still uses the list's native NavigationLinks. Only an inline selection
/// that was visible in a split is retained when that split collapses.
struct BrowsingWorkspaceColumns<ListPane: View, DetailPane: View>: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var retainedID: String?

    let selectionID: String?
    var allowsSplit = true
    let clearSelection: (String) -> Void
    @ViewBuilder let list: (Bool) -> ListPane
    @ViewBuilder let detail: () -> DetailPane

    var body: some View {
        GeometryReader { proxy in
            let split = allowsSplit ? BrowsingWorkspaceLayout.split(
                size: proxy.size,
                division: proxy.activeDivision,
                horizontalSizeClass: sizeClass,
                textSize: textSize
            ) : nil
            let detailOnly = split == nil && retainedID != nil && retainedID == selectionID
            let vertical = split?.axis == .vertical
            let layout = vertical
                ? AnyLayout(VStackLayout(spacing: 0))
                : AnyLayout(HStackLayout(spacing: 0))

            layout {
                if !detailOnly {
                    list(split != nil)
                        .frame(width: vertical ? nil : split?.listLength, height: vertical ? split?.listLength : nil)
                }
                if let split {
                    if split.gap > 0 {
                        Color.clear
                            .frame(width: vertical ? nil : split.gap, height: vertical ? split.gap : nil)
                    } else {
                        Divider()
                    }
                }
                if split != nil || detailOnly {
                    detail()
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .onChange(of: split != nil, initial: true) { _, expanded in
                if expanded { retainedID = selectionID }
            }
            .onChange(of: selectionID) { _, selection in
                retainedID = split == nil ? nil : selection
            }
            .navigationBarBackButtonHidden(detailOnly)
            .toolbar {
                if detailOnly, let retainedID {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            clearSelection(retainedID)
                        } label: {
                            Label("Back", systemImage: "chevron.backward")
                        }
                    }
                }
            }
        }
    }
}

struct BrowsingSelectionPrompt: View {
    let title: String
    let message: String
    let systemImage: String

    var body: some View {
        ContentUnavailableView(title, systemImage: systemImage, description: Text(message))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.background)
    }
}

/// Keep the full search description available to VoiceOver even when the
/// larger text sizes leave room for only a short prompt.
struct BrowsingSearchField: View {
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dynamicTypeSize) private var textSize
    @FocusState private var focused: Bool
    let prompt: String
    @Binding var query: String
    var submit: () -> Void = {}

    var body: some View {
        HStack(spacing: Theme.Space.sm) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Theme.muted)
                .accessibilityHidden(true)

            TextField(textSize.isAccessibilitySize ? i18n.t("common.search") : prompt, text: $query)
                .focused($focused)
                .accessibilityLabel(prompt)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit(submit)

            if !query.isEmpty {
                Button {
                    query = ""
                    focused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Theme.muted)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, Theme.Space.md)
        .frame(maxWidth: .infinity, minHeight: 44)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.sm))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.sm).stroke(Theme.border)
        }
    }
}

struct BrowsingFilterIcon: View {
    let count: Int

    var body: some View {
        Image(systemName: count > 0 ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
            .font(.title3)
            .frame(minWidth: 44, minHeight: 44)
            .foregroundStyle(count > 0 ? Theme.primary : Theme.text)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.sm))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.sm).stroke(Theme.border)
            }
            .overlay(alignment: .topTrailing) {
                if count > 0 {
                    Text(count.formatted())
                        .font(.caption2.bold().monospacedDigit())
                        .padding(.horizontal, 4)
                        .frame(minWidth: 17, minHeight: 17)
                        .foregroundStyle(Theme.primaryText)
                        .background(Theme.primary, in: Capsule())
                        .offset(x: 4, y: -4)
                }
            }
    }
}

struct BrowsingActiveFilters: View {
    let summary: String
    let reset: () -> Void

    var body: some View {
        HStack(spacing: Theme.Space.sm) {
            ScrollView(.horizontal, showsIndicators: false) {
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
            }
            .fixedSize(horizontal: false, vertical: true)

            Button("Reset", action: reset)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.primary)
                .buttonStyle(.borderless)
                .fixedSize()
        }
        .frame(minHeight: 32)
    }
}
