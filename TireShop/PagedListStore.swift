import Combine
import Foundation
import SwiftUI

protocol ListPageResponse {
    associatedtype Row: Identifiable
    var items: [Row] { get }
    var total: Int { get }
    var page: Int { get }
    var pageSize: Int { get }
}

extension Paged: ListPageResponse where T: Identifiable {}

typealias PagedListStore<Row: Codable & Identifiable, Scope: Equatable> = PaginatedListStore<Paged<Row>, Scope>

/// Keeps pagination tied to the filter that produced the first page.
@MainActor
class PaginatedListStore<Response: ListPageResponse, Scope: Equatable>: ObservableObject {
    typealias Loader = (Scope, Int, Int) async throws -> Response

    // Publish once at each loading transition. All row and metadata changes
    // happen synchronously with a transition, never while awaiting the loader.
    @Published private(set) var loading = false
    private(set) var items: [Response.Row] = []
    private(set) var latestPage: Response?
    private(set) var scope: Scope?

    private let loader: Loader
    private let pageSize: Int
    private var generation = 0
    private var positions: [Response.Row.ID: Int] = [:]
    private var failure: (page: Int, message: String)?

    var loaded: Bool { latestPage != nil || failure != nil }
    var errorMessage: String? { loading ? nil : failure?.message }
    var failedPage: Int? { loading ? nil : failure?.page }
    var total: Int { latestPage?.total ?? 0 }
    var hasMore: Bool {
        guard let latestPage, !latestPage.items.isEmpty, total > 0 else { return false }
        // Use the effective server limit and avoid overflowing page * pageSize.
        return latestPage.page <= (total - 1) / latestPage.pageSize
    }

    init(pageSize: Int = 50, loader: @escaping Loader) {
        self.pageSize = pageSize
        self.loader = loader
    }

    func reload(scope: Scope, debounce: Bool = false) async {
        guard !Task.isCancelled else { return }
        generation += 1
        if self.scope != scope {
            items = []
            positions = [:]
            latestPage = nil
            failure = nil
        }
        self.scope = scope
        await request(scope: scope, page: 1, debounce: debounce)
    }

    func loadMore() async {
        // A failed refresh must be retried before extending the old snapshot.
        guard !loading, hasMore, failure?.page != 1, let latestPage, let scope else { return }
        await request(scope: scope, page: latestPage.page + 1)
    }

    func retry() async {
        guard !loading, let scope else { return }
        if let failure, failure.page > 1 { await loadMore() }
        else { await reload(scope: scope) }
    }

    private func request(scope: Scope, page: Int, debounce: Bool = false) async {
        let request = generation
        loading = true
        defer { if request == generation { loading = false } }
        do {
            if debounce { try await Task.sleep(for: .milliseconds(300)) }
            guard request == generation, !Task.isCancelled else { return }
            let result = try await loader(scope, page, pageSize)
            guard request == generation, !Task.isCancelled else { return }
            guard result.page == page, result.pageSize > 0 else { throw URLError(.badServerResponse) }
            accept(result)
            failure = nil
            didAccept(result, scope: scope)
        } catch {
            guard request == generation, !Task.isCancelled, !(error is CancellationError),
                  (error as? URLError)?.code != .cancelled else { return }
            failure = (page, error.localizedDescription)
        }
    }

    /// Update derived summaries from the merged rows before publishing the result.
    func didAccept(_ result: Response, scope: Scope) {}

    private func accept(_ result: Response) {
        if result.page == 1 {
            items = []
            positions = [:]
        }
        // Keep the ID index across pages so only incoming rows are visited.
        for row in result.items {
            let id = row.id
            if let index = positions[id] {
                items[index] = row
            } else {
                positions[id] = items.count
                items.append(row)
            }
        }
        latestPage = result
    }
}

struct PagedListFooter<Row: Codable & Identifiable, Scope: Equatable>: View {
    @ObservedObject var store: PagedListStore<Row, Scope>

    var body: some View {
        if store.loading {
            ProgressView("Loading...")
                .frame(maxWidth: .infinity)
        } else if let error = store.errorMessage {
            VStack(spacing: Theme.Space.xs) {
                Text(error).font(.caption).foregroundStyle(Theme.danger)
                Button("Retry") { Task { await store.retry() } }
            }
            .frame(maxWidth: .infinity)
        } else if store.hasMore {
            Button("Load more (\(store.items.count) of \(store.total))") {
                Task { await store.loadMore() }
            }
            .frame(maxWidth: .infinity)
        }
    }
}
