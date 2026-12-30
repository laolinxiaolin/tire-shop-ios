import Foundation

/// The receiving directory is intentionally smaller than the list of sites a person can operate.
struct TransferDestination: Decodable, Equatable {
    let code: String
    let name: String
}

struct TransferPickerSku: Decodable, Identifiable {
    struct Stock: Decodable {
        let location: String
        let qtyOnHand: Int
        let qtyReserved: Int?
    }
    let id, sku, brand, model, size: String
    let inventory: [Stock]

    func available(at source: String) -> Int {
        guard let stock = inventory.first(where: { $0.location == source }) else { return 0 }
        return max(0, stock.qtyOnHand - (stock.qtyReserved ?? 0))
    }
}

struct TransferRights: Equatable {
    let local: String?
    let scoped: Bool
    let view, manage, directPost, dispatch, costs: Bool

    @MainActor static func current(_ auth: AuthStore) -> Self {
        Self(local: auth.localWarehouseCode, scoped: auth.user?.warehouseScope != nil,
             view: auth.has("transfers.view"), manage: auth.has("transfers.manage"),
             directPost: auth.has("transfers.post"), dispatch: auth.canActOrRequest("transfers.post"),
             costs: !auth.isLocal && auth.canViewCost)
    }

    func canRead(_ transfer: StockTransfer) -> Bool {
        guard view else { return false }
        guard let local else { return true }
        return local == transfer.fromLocation || (local == transfer.toLocation && transfer.status != "DRAFT")
    }

    func canDraft(_ transfer: StockTransfer) -> Bool {
        transfer.status == "DRAFT" && (local == nil || local == transfer.fromLocation)
            && (!scoped || transfer.updatedAt?.nilIfBlank != nil)
    }

    func canEdit(_ transfer: StockTransfer) -> Bool {
        manage && canDraft(transfer) && transfer.freightLocked != true
    }

    func canReceive(_ transfer: StockTransfer) -> Bool {
        scoped && directPost && transfer.status == "IN_TRANSIT" && (local == nil || transfer.toLocation == local)
    }

    func canVoid(_ transfer: StockTransfer) -> Bool {
        local == nil && directPost && transfer.status == "POSTED"
    }
}

struct TransferDispatch: Encodable, Equatable {
    let expectedUpdatedAt: String?
    let expectedImmediate: Bool?

    init?(draft: StockTransfer, scoped: Bool, immediate: Bool) {
        guard draft.status == "DRAFT", !scoped || draft.updatedAt?.nilIfBlank != nil else { return nil }
        expectedUpdatedAt = scoped ? draft.updatedAt : nil
        expectedImmediate = scoped ? immediate : nil
    }
}

struct TransferRoute: Equatable {
    let from, to: String
    let id, revision: String?
    let skuIDs: [String]
    let scoped: Bool

    init?(from: String, to: String, draft: StockTransfer?, skuIDs: [String], rights: TransferRights) {
        guard rights.dispatch, from.nilIfBlank != nil, to.nilIfBlank != nil, from != to,
              rights.local == nil || rights.local == from, draft.map(rights.canDraft) ?? true,
              skuIDs.allSatisfy({ $0.nilIfBlank != nil && $0.utf16.count <= 128 }) else { return nil }
        self.from = from
        self.to = to
        self.id = draft?.id
        self.revision = draft?.updatedAt
        self.skuIDs = Set(skuIDs).sorted()
        self.scoped = rights.scoped
    }

    /// One request per 50 distinct tire codes, even if the user is only previewing an empty route.
    var paths: [String] {
        guard scoped else { return [] }
        var common = [URLQueryItem(name: "fromLocation", value: from), URLQueryItem(name: "toLocation", value: to)]
        if let id, let revision {
            common.append(URLQueryItem(name: "id", value: id))
            common.append(URLQueryItem(name: "expectedUpdatedAt", value: revision))
        }
        return stride(from: 0, to: max(1, skuIDs.count), by: 50).map { start in
            var components = URLComponents()
            components.queryItems = common + skuIDs.dropFirst(start).prefix(50).map { URLQueryItem(name: "skuId", value: $0) }
            let query = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B") ?? ""
            return "/transfers/dispatch-readiness?" + query
        }
    }
}

enum TransferReadiness: Equatable {
    case blockedByFET, missingAccounts, ready(immediate: Bool)
}

extension TransfersAPI {
    func readiness(for route: TransferRoute) async throws -> TransferReadiness {
        struct Reply: Decodable { let ready: Bool; let immediate, fetBlocked: Bool? }
        guard route.scoped else { return .ready(immediate: true) }
        var checkedTransit = false
        for path in route.paths {
            try Task.checkCancellation()
            let reply: Reply = try await client.request(path, cachePolicy: .reloadIgnoringLocalCacheData)
            if reply.fetBlocked == true { return .blockedByFET }
            if !reply.ready { return .missingAccounts }
            if reply.immediate == true {
                // Never join decisions from two different warehouse configurations.
                guard !checkedTransit else { throw URLError(.cannotParseResponse) }
                return .ready(immediate: true)
            }
            checkedTransit = true
        }
        return .ready(immediate: false)
    }
}

extension StockTransferLine {
    /// Missing settlement counters are legacy data, never a fresh outstanding balance.
    var outstanding: Int? {
        guard let receivedQty, let shortageQty, qty > 0, qty <= Int32.max,
              receivedQty >= 0, receivedQty <= qty, shortageQty >= 0, shortageQty <= qty - receivedQty else { return nil }
        return qty - receivedQty - shortageQty
    }
}

struct TransferReceipt: Encodable, Equatable {
    let requestId: String
    let lines: [StockTransferLineInput]
    let reason: String?
    var total: Int { lines.reduce(0) { $0 + $1.qty } }

    init?(transfer: StockTransfer, rights: TransferRights, quantities: [String: String], shortage: Bool, explanation: String = "") {
        let reason = explanation.nilIfBlank
        guard rights.canReceive(transfer),
              !shortage || (rights.local == nil && reason != nil && (reason?.utf16.count ?? 0) <= 500) else { return nil }
        var settled = 0
        var seen = Set<String>()
        var entries: [StockTransferLineInput] = []
        for line in transfer.lines {
            guard let remaining = line.outstanding, seen.insert(line.skuId).inserted else { return nil }
            settled += line.qty - remaining
            guard let value = quantities[line.skuId]?.nilIfBlank else { continue }
            guard value.utf8.allSatisfy({ (48...57).contains($0) }), let qty = Int(value), qty <= remaining else { return nil }
            if qty > 0 { entries.append(.init(skuId: line.skuId, qty: qty)) }
        }
        guard !entries.isEmpty, Set(quantities.keys).isSubset(of: seen) else { return nil }
        // The API deduplicates by transfer and key. Match web so a retry from
        // another device cannot accidentally receive a second partial delivery.
        requestId = "web-\(settled)"
        lines = entries
        self.reason = shortage ? reason : nil
    }

    func matches(_ updated: StockTransfer, after original: StockTransfer) -> Bool {
        guard original.id == updated.id, original.fromLocation == updated.fromLocation,
              original.toLocation == updated.toLocation, ["IN_TRANSIT", "RECEIVED"].contains(updated.status),
              original.lines.count == updated.lines.count else { return false }
        let byID = Dictionary(grouping: updated.lines, by: \.skuId)
        let quantities = Dictionary(uniqueKeysWithValues: lines.map { ($0.skuId, $0.qty) })
        return original.lines.allSatisfy { before in
            guard let after = byID[before.skuId]?.first, after.qty == before.qty, after.outstanding != nil,
                  let received = after.receivedQty, let short = after.shortageQty else { return false }
            let qty = quantities[before.skuId] ?? 0
            return received >= (before.receivedQty ?? 0) + (reason == nil ? qty : 0)
                && short >= (before.shortageQty ?? 0) + (reason == nil ? 0 : qty)
        }
    }
}

enum TransferTerms {
    static func day(_ value: String?, timeZone: TimeZone? = nil) -> String {
        guard let value else { return "" }
        if CheckDates.isValid(value) { return value }
        guard let date = AppFormat.date(value) else { return value }
        return ShopClock.dayString(from: date, in: timeZone)
    }
}

/// Render only reviewed transfer fields. Old requests stored hidden freight as zero,
/// so a genuine zero is visible only when the server explicitly marks it as such.
struct TransferApprovalSnapshot {
    struct Freight {
        let amount: Double
        let vendor, dueAt, spread: String?
    }

    let reference, updatedAt, route, lines: String?
    let units: Int?
    let immediate: Bool?
    let freight: Freight?

    init(_ payload: JSONValue?, rights: TransferRights) {
        let fields: [String: JSONValue]
        if case let .object(values) = payload { fields = values } else { fields = [:] }
        func text(_ key: String) -> String? {
            guard case .string(let string) = fields[key] else { return nil }
            return string.nilIfBlank
        }

        reference = text("ref")
        updatedAt = text("updatedAt")
        route = text("route")
        lines = text("lines")
        if case .number(let count) = fields["totalQty"] { units = Int(exactly: count) } else { units = nil }
        if case .bool(let flag) = fields["expectedImmediate"] { immediate = flag } else { immediate = nil }

        let hidden = fields["freightRedacted"]
        let legacy = hidden == nil || hidden == .null
        if rights.local == nil, rights.costs,
           case .number(let amount) = fields["freightAmount"], amount.isFinite, amount >= 0,
           hidden == .bool(false) || (legacy && amount > 0) {
            freight = Freight(amount: amount, vendor: text("freightVendor"), dueAt: text("freightDueAt"), spread: text("costSpread"))
        } else {
            freight = nil
        }
    }
}
