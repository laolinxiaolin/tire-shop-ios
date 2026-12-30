import Foundation

/// Inclusive dates in the shop's calendar; the API applies the correct local
/// midnight boundaries, including daylight-saving days.
struct SalesDateWindow: Equatable {
    let from: String
    let to: String

    init(from: Date, to: Date, timeZone: TimeZone = ShopClock.timeZone) {
        self.from = ShopClock.dayString(from: from, in: timeZone)
        self.to = ShopClock.dayString(from: to, in: timeZone)
    }

    var isValid: Bool { from <= to }
}

/// Without IDs the export covers the complete filtered result, without cursor bounds.
struct SalesExportRequest: Equatable {
    var q: String?
    var status: SaleStatus?
    var fulfillment: SaleFulfillment?
    var location: String?
    var paymentMethodIds: [String] = []
    var from: String?
    var to: String?
    var sortBy: String?
    var sortOrder: String?
    var ids: Set<String>?

    var path: String { path(lines: false) }

    func path(lines: Bool) -> String {
        var components = URLComponents()
        components.path = lines ? "/sales/export-lines" : "/sales/export"
        let parameters: [(String, String?)] = [
            ("q", q?.nilIfBlank), ("status", status?.nilIfBlank),
            ("fulfillment", fulfillment?.rawValue), ("location", location?.nilIfBlank),
            ("paymentMethodIds", paymentMethodIds.isEmpty ? nil : paymentMethodIds.joined(separator: ",")),
            ("from", from), ("to", to), ("sortBy", sortBy?.nilIfBlank),
            ("sortOrder", sortBy?.nilIfBlank == nil ? nil : sortOrder),
            ("ids", ids?.sorted().joined(separator: ","))
        ]
        let items = parameters.compactMap { name, value in
            value.map { URLQueryItem(name: name, value: $0) }
        }
        components.queryItems = items.isEmpty ? nil : items
        components.percentEncodedQuery = components.percentEncodedQuery?
            .replacingOccurrences(of: "+", with: "%2B")
        return components.string ?? components.path
    }

    // An empty IDs parameter is treated as "export every matching sale".
    func canExport(lines: Bool) -> Bool {
        if let ids, ids.isEmpty || !ids.allSatisfy({ $0.nilIfBlank == $0 && !$0.contains(",") }) { return false }
        return "GET /api\(path(lines: lines)) HTTP/1.1\r\n".utf8.count <= 8 * 1024
    }
}

extension SalesAPI {
    func export(_ request: SalesExportRequest, lines: Bool = false) async throws -> URL {
        guard request.canExport(lines: lines) else { throw URLError(.badURL) }
        return try await client.download(request.path(lines: lines), fileName: lines ? "sales-lines.xlsx" : "sales.xlsx")
    }
}
