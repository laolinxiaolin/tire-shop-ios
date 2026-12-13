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

enum BrowsingWorkspaceLayout {
    /// Leaves enough room for a useful scan column and a readable detail pane.
    /// The outer app sidebar can collapse independently before this workspace
    /// falls back to the compact push-navigation workflow.
    static func usesSplitView(
        width: CGFloat,
        horizontalSizeClass: UserInterfaceSizeClass?,
        textSize: DynamicTypeSize = .large
    ) -> Bool {
        horizontalSizeClass == .regular && width >= 760 && !textSize.isAccessibilitySize
    }
}

/// The app shell already owns navigation. These panes share that stack so a
/// second split-view toolbar doesn't consume another row above the filters.
struct BrowsingWorkspaceColumns<ListPane: View, DetailPane: View>: View {
    let width: CGFloat
    @ViewBuilder let list: () -> ListPane
    @ViewBuilder let detail: () -> DetailPane

    var body: some View {
        HStack(spacing: 0) {
            list()
                .frame(width: min(420, max(320, width * 0.38)))
                .frame(maxHeight: .infinity, alignment: .top)
            Divider()
            detail()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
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
