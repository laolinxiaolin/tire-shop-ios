import SwiftUI

enum BalanceKind {
    case receivables, payables
}

/// Use the same age intervals for individual invoices, the oldest open
/// item in each account, and the legend for the server's balance totals.
enum BalanceAge: CaseIterable {
    case current, days31, days61, days91

    init(days: Int) {
        switch days {
        case ..<31: self = .current
        case ..<61: self = .days31
        case ..<91: self = .days61
        default: self = .days91
        }
    }

    var tint: Color {
        switch self {
        case .current: Color(lightHex: 0x087768, darkHex: 0x50dbbc)
        case .days31: Theme.primary
        case .days61: Theme.warning
        case .days91: Theme.danger
        }
    }

    var titleKey: String {
        switch self {
        case .current: "money.days0to30"
        case .days31: "money.days31to60"
        case .days61: "money.days61to90"
        case .days91: "money.days91plus"
        }
    }

    func amount(in buckets: BalanceBuckets) -> Double {
        switch self {
        case .current: buckets.current
        case .days31: buckets.b30
        case .days61: buckets.b60
        case .days91: buckets.b90
        }
    }
}

struct AgeBadge: View {
    @EnvironmentObject private var i18n: I18nStore
    let days: Int
    var oldest = false

    var body: some View {
        let color = BalanceAge(days: days).tint
        Text(i18n.t(oldest ? "money.oldest" : "money.age", ["n": days]))
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .padding(.horizontal, Theme.Space.sm)
            .padding(.vertical, 3)
            .background(color.opacity(0.10), in: Capsule())
    }
}

private struct BalanceOverview: View {
    @EnvironmentObject private var i18n: I18nStore
    let kind: BalanceKind
    let summary: BalanceSummary
    let count: Int
    let filtered: Bool

    private var titleKey: String {
        switch kind {
        case .receivables: filtered ? "money.filteredReceivables" : "money.openReceivables"
        case .payables: filtered ? "money.filteredPayables" : "money.openPayables"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.md) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                HStack(spacing: Theme.Space.sm) {
                    Image(systemName: kind == .receivables ? "arrow.down.left.circle.fill" : "arrow.up.right.circle.fill")
                        .foregroundStyle(kind == .receivables ? BalanceAge.current.tint : Theme.primary)
                        .accessibilityHidden(true)
                    ViewThatFits(in: .horizontal) {
                        Text(i18n.t(titleKey)).fixedSize()
                        Text(i18n.t(filtered ? "money.filteredTotal" : "money.total"))
                    }
                    .accessibilityLabel(i18n.t(titleKey))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.muted)
                }
                Text(AppFormat.money(summary.balance))
                    .font(.largeTitle.bold().monospacedDigit())
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
            .accessibilityElement(children: .combine)

            if count == 0 && summary.balance == 0 {
                Label(i18n.t(kind == .receivables ? "money.noOpenReceivables" : "money.noOpenPayables"),
                      systemImage: "checkmark.circle")
                    .font(.subheadline)
                    .foregroundStyle(Theme.success)
            } else {
                agingBreakdown
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Theme.Space.sm)
    }

    private var agingBreakdown: some View {
        let ages = BalanceAge.allCases
        let amounts = ages.map { $0.amount(in: summary.buckets) }
        let total = amounts.reduce(0, +)
        return VStack(alignment: .leading, spacing: Theme.Space.md) {
            // Only nonnegative buckets have a meaningful share of a whole.
            if total > 0 && amounts.allSatisfy({ $0 >= 0 }) {
                GeometryReader { geometry in
                    HStack(spacing: 0) {
                        ForEach(ages, id: \.self) { age in
                            age.tint.frame(width: geometry.size.width * (age.amount(in: summary.buckets) / total))
                        }
                    }
                }
                .frame(height: 8)
                .clipShape(Capsule())
                .accessibilityHidden(true)
            }

            EvenColumnGrid(minimumColumnWidth: 122, maximumColumns: 4) {
                ForEach(ages, id: \.self) { age in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Circle().fill(age.tint).frame(width: 8, height: 8)
                            Text(i18n.t(age.titleKey))
                                .font(.caption)
                                .foregroundStyle(Theme.muted)
                        }
                        Text(AppFormat.money(age.amount(in: summary.buckets)))
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                            .minimumScaleFactor(0.65)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

struct MoneyBalanceRow: View {
    @EnvironmentObject private var i18n: I18nStore
    @ScaledMetric(relativeTo: .body) private var minimumNameWidth: CGFloat = 120
    let kind: BalanceKind
    let name: String
    let amount: Double
    let itemCount: Int
    let ageDays: Int
    var showsDetail = true

    var body: some View {
        let title = Text(name)
            .font(.body.weight(.semibold))
            .fixedSize(horizontal: false, vertical: true)
        let balance = Text(AppFormat.money(amount))
            .font(.body.weight(.semibold).monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(0.45)

        HStack(spacing: Theme.Space.sm) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                ViewThatFits(in: .horizontal) {
                    // Let names wrap before moving the balance onto its own line.
                    HStack(alignment: .firstTextBaseline, spacing: Theme.Space.md) {
                        title.frame(minWidth: minimumNameWidth, idealWidth: minimumNameWidth,
                                    maxWidth: .infinity, alignment: .leading)
                        balance.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        title
                        balance.frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                AdaptiveStack {
                    Text(i18n.t(kind == .receivables ? "money.invoices" : "money.items",
                                ["n": itemCount, "plural": itemCount == 1 ? "" : "s"]))
                        .font(.subheadline)
                        .foregroundStyle(Theme.muted)
                    AgeBadge(days: ageDays, oldest: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if showsDetail {
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Theme.muted)
                    .accessibilityHidden(true)
            }
        }
        .foregroundStyle(Theme.text)
        .padding(.vertical, Theme.Space.xs)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Both ledgers use the server's summary and account count, including when
/// only the first page is visible. Keep the search field mounted as results change.
struct MoneyBalanceList<Row: Codable & Identifiable, RowContent: View>: View {
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.scrollListControls) private var scrollControls
    let kind: BalanceKind
    @ObservedObject var balances: BalanceListStore<Row>
    @Binding var query: String
    @ViewBuilder let rowContent: (Row) -> RowContent

    private var searchField: some View {
        BrowsingSearchField(prompt: i18n.t(kind == .receivables ? "money.searchCustomers" : "money.searchVendors"),
                             query: $query)
    }

    var body: some View {
        VStack(spacing: 0) {
            if !scrollControls {
                searchField.padding(.horizontal, Theme.Space.lg)
            }
            List {
                if scrollControls {
                    Section { searchField }
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
                if let error = balances.errorMessage, balances.failedPage == 1 {
                    retry(error)
                }
                if let summary = balances.summary {
                    if balances.total == 0 && query.nilIfBlank != nil {
                        VStack(spacing: Theme.Space.sm) {
                            Text(i18n.t(kind == .receivables ? "money.noCustomers" : "money.noVendors"))
                                .foregroundStyle(Theme.muted)
                            Button(i18n.t("money.clearSearch")) { query = "" }
                                .frame(minHeight: 44)
                        }
                        .frame(maxWidth: .infinity)
                    } else {
                        Section {
                            BalanceOverview(kind: kind, summary: summary, count: balances.total,
                                            filtered: query.nilIfBlank != nil)
                        }
                        .listRowBackground(Theme.card)
                    }
                    if !balances.items.isEmpty {
                        accounts
                    }
                }
                if balances.loading && (balances.summary == nil || balances.hasMore) {
                    ProgressView(i18n.t("common.loading"))
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                } else if let error = balances.errorMessage, let page = balances.failedPage, page > 1 {
                    retry(error)
                } else if balances.hasMore && balances.errorMessage == nil {
                    Button(i18n.t("money.loadMore")) { Task { await balances.loadMore() } }
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(Theme.Space.md)
            .contentMargins(.top, Theme.Space.md, for: .scrollContent)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await balances.reload(query: query) }
        }
        .task(id: query) { await balances.reload(query: query, debounce: true) }
    }

    private var accounts: some View {
        Section {
            ForEach(balances.items) { row in
                rowContent(row)
                    .onAppear {
                        if row.id == balances.items.last?.id, balances.errorMessage == nil {
                            Task { await balances.loadMore() }
                        }
                    }
            }
        } header: {
            Text(i18n.t(kind == .receivables ? "money.customers" : "money.vendors",
                        ["n": balances.total, "plural": balances.total == 1 ? "" : "s"]))
                .font(.subheadline.weight(.semibold))
                .textCase(nil)
                .foregroundStyle(Theme.muted)
        }
        .listRowBackground(Theme.card)
    }

    private func retry(_ message: String) -> some View {
        VStack(alignment: .leading) {
            Text(message).foregroundStyle(Theme.danger)
            Button(i18n.t("common.retry")) { Task { await balances.retry() } }
                .frame(minHeight: 44)
        }
    }
}
