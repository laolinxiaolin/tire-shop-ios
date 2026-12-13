import Foundation

extension BalancePage: ListPageResponse where T: Identifiable {}

/// Totals and aging come from all matching bills, independent of loaded pages.
@MainActor
final class BalanceListStore<Row: Codable & Identifiable>: PaginatedListStore<BalancePage<Row>, String> {
    var summary: BalanceSummary? { latestPage?.summary }

    init(pageSize: Int = 50, loader: @escaping (Int, Int, String?) async throws -> BalancePage<Row>) {
        super.init(pageSize: pageSize) { query, page, size in
            try await loader(page, size, query.nilIfBlank)
        }
    }

    func reload(query: String, debounce: Bool = false) async {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        await reload(scope: search, debounce: debounce && !search.isEmpty)
    }
}
