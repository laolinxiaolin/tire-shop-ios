import Foundation

struct PlanningWarehouse: Decodable, Identifiable {
    let id: String
    let code: String
    let name: String
    let active: Bool
}

struct PlanningConfiguration: Decodable {
    let warehouseId: String
    let version: Int
    let data: [String: JSONValue]
}

struct PlanningRevision: Decodable, Identifiable {
    var id: Int { version }
    let version: Int
    let reason: String?
    let createdAt: String?
}

struct PlanningAutomaticStatus: Decodable {
    let status: String
    let lastValidCalculatedAt: String?
    let failureCode: String?
    let nextRetryAt: String?
}

struct PlanningSummary: Codable, Identifiable {
    let id: String
    let warehouseId: String
    let status: String
    let createdAt: String
    let configurationVersion: Int
    let groupCount: Int?
    let purchaseQty: Double?
    let trial: Bool?
    let stale: Bool?
    let failureCode: String?
}

struct PlanningRisk: Decodable {
    let sourceDocument: PlanningOriginalDocument?
    let code: String
    let severity: String
    let message: String?
    let groupId: String?
    let sourceId: String?

    struct Key: Hashable {
        let groupId: String?
        let code: String
        let sourceId: String?
    }
    var key: Key { Key(groupId: groupId, code: code, sourceId: sourceId) }
    var requiresCost: Bool { ["COST_UNKNOWN", "BUDGET_CONFLICT"].contains(code) }
    var requiresHandling: Bool {
        ["PRE_ARRIVAL_GAP", "RESTRICTED_DEMAND_GAP", "DATED_DEMAND_GAP"].contains(code)
    }
}

struct PlanningMember: Decodable, Identifiable {
    var id: String { skuId }
    let skuId: String
    let label: String?
    let brand: String?
    let size: String?
    let pattern: String?
    let active: Bool?
    let purchasingStatus: String?
    let supplierId: String?
    let saleableQty: Double?
}

struct PlanningInput: Decodable {
    let warehouseId: String?
    struct Group: Decodable { let id: String }
    struct Source: Decodable { let supplierId: String? }
    let group: Group
    let members: [PlanningMember]
    let candidates: [Source]?
    let supplies: [PlanningSupplySource]?
    let sourceRisks: [PlanningRisk]?
    let history: PlanningHistoryWindow?
    let historyWindows: [PlanningHistoryWindow]?
}

struct PlanningScenario: Decodable {
    let purchaseCommitments: PlanningCommitments?
    struct Member: Decodable {
        let skuId: String
        let reservedQty, protectedQty, allocatedQty, purchaseQty, remainingQty: Double?
    }
    let members: [Member]?
    struct Purchase: Decodable {
        let skuId: String
        let supplierId: String?
        let qty: Double
        let rawQty: Double?
        let amount: Double?
        let saleableDate: String?
        let reasons: [String]?
    }

    let purchaseQty: Double?
    let purchaseAmount: Double?
    let physicalQty: Double?
    let planStockQty: Double?
    let theoreticalQty: Double?
    let safetyQty: Double?
    let demandQty: Double?
    let timelySupplyQty: Double?
    let purchaseArrivalDate: String?
    let firstGapDate: String?
    let peakGapQty: Double?
    let remainingGapQty: Double?
    let trial: Bool?
    let approvalEligible: Bool?
    let risks: [PlanningRisk]
    let purchases: [Purchase]?
    let daily, baselineDaily: [PlanningDay]?
    let allocations, baselineAllocations: [PlanningAllocation]?
    let baselineShortages: [PlanningShortage]?
    let commitments: [PlanningSupplySource]?
    let unusedSupplies: [UnusedPlanningSupply]?
    let backlogQty, safetyGapQty, preArrivalGapQty, expectedLostQty, dailyRate: Double?
    let leadTimeDays, reviewDays, horizonDays: Int?
    let startDate, endDate, firstSafetyBufferGapDate: String?

    // Incomplete zeroes do not prove the absence of a purchasing need.
    var known: Bool {
        let approvalOnly = ["GROUP_UNCONFIRMED", "PARAMETERS_UNCONFIRMED", "SHORTAGE_TREATMENT_UNCONFIRMED"]
        return physicalQty != nil && planStockQty != nil && theoreticalQty != nil &&
            !risks.contains { $0.code == "ETA_MISSING" || ($0.severity == "BLOCKING" && !approvalOnly.contains($0.code)) }
    }

    func metric(_ value: Double?) -> Double? { value == 0 && !known ? nil : value }
    var riskRank: Int { firstGapDate != nil ? 0 : risks.isEmpty ? 2 : 1 }
}

struct PlanningRecommendation: Decodable, Identifiable {
    let warehouseId: String?
    struct History: Decodable {
        let salesQty, dailyRate, averageOrderQty, largestOrderShare, availableDayRate: Double?
        let orderCount, days: Int?
        let startDate, endDate, source, historicalDataPolicy: String?
    }
    struct Reference: Decodable {
        struct Projection: Decodable {
            let purchaseQty: Double?
            let firstGapDate: String?
        }
        let normal: Projection
        let fastest: Projection
    }

    var id: String { groupId }
    let groupId: String
    let groupName: String
    let normal: PlanningScenario
    let fastest: PlanningScenario
    let history: History?
    let provisional: Reference?
}

struct PlanningRun: Decodable, Identifiable {
    struct Freshness: Decodable {
        let status: String
        let reasonCodes: [String]?
    }
    struct Event: Decodable {
        let action: String
        let reason: String?
        let createdAt: String
        struct Decision: Decodable {
            let groupId: String
            let code: String
            let reason: String?
            let evidence: String?
            let handling: String?
        }
        let acknowledgements: [Decision]?
    }
    let id: String
    let warehouseId: String
    var status: String
    let snapshotHash: String
    let configurationVersion: Int
    let createdAt: String
    var stale: Bool
    var freshness: Freshness?
    var dataStatus: String?
    var failureCode: String?
    var failureReason: String?
    var approvalEligible: Bool?
    var submittedById: String?
    var reviewRisks: [PlanningRisk]?
    var reviewEvents: [Event]?
    var automaticUpdate: PlanningAutomaticStatus?
    let calendar: PlanningCalendar?
    let planningScope: CapturedPlanningScope?
    let readView, inspectedGroupId: String?
    let input: [PlanningInput]
    let result: [PlanningRecommendation]

    var eligible: Bool {
        guard !stale, status != "FAILED", snapshotHash.count == 64,
              freshness == nil || freshness?.status == "CURRENT" else { return false }
        if let approvalEligible { return approvalEligible }
        return !result.isEmpty && result.allSatisfy { $0.normal.trial == false && $0.normal.approvalEligible == true }
    }

    var uniqueRisks: [PlanningRisk] {
        var seen = Set<PlanningRisk.Key>()
        return (reviewRisks ?? []).filter { seen.insert($0.key).inserted }
    }

    func canReview(as user: String?) -> Bool {
        status == "SUBMITTED" && user != nil && submittedById != nil && submittedById != user
    }
}

struct PlanningFilters: Equatable {
    var sku = ""
    var group = ""
    var supplier = ""
    var brand = ""
    var size = ""
    var pattern = ""
    var includeInactive = false
    var hasSales = false
    var purchasingStatus = ""
    var risk = ""
    var sort = "risk"

    var parameters: [String: String] {
        ["sku": sku, "group": group, "supplier": supplier, "brand": brand, "size": size, "pattern": pattern,
         "inactive": includeInactive ? "1" : "", "hasSales": hasSales ? "1" : "",
         "purchasingStatus": purchasingStatus, "risk": risk, "sort": sort].compactMapValues { $0.nilIfBlank }
    }

    static func restored(_ saved: [String: String], canViewCost: Bool) -> Self {
        var value = Self()
        value.sku = saved["sku"] ?? ""
        value.group = saved["group"] ?? ""
        value.supplier = saved["supplier"] ?? ""
        value.brand = saved["brand"] ?? ""
        value.size = saved["size"] ?? ""
        value.pattern = saved["pattern"] ?? ""
        value.includeInactive = saved["inactive"] == "1"
        value.hasSales = saved["hasSales"] == "1"
        if let status = saved["purchasingStatus"], ["NORMAL", "STOPPED"].contains(status) { value.purchasingStatus = status }
        if let risk = saved["risk"], ["gap", "brand", "acceptance", "purchase", "review", "data"].contains(risk) { value.risk = risk }
        if let sort = saved["sort"], ["risk", "quantity", "referenceQuantity", "referenceGap"].contains(sort) || (sort == "amount" && canViewCost) {
            value.sort = sort
        }
        return value
    }

    func preference(warehouseId: String) -> UserPreferences {
        UserPreferences(replenishmentFilters: parameters.merging(["warehouseId": warehouseId]) { _, current in current })
    }

    func filtered(_ run: PlanningRun) -> [PlanningRecommendation] {
        let inputs = Dictionary(run.input.map { ($0.group.id, $0) }, uniquingKeysWith: { first, _ in first })
        func matches(_ value: String?, _ term: String) -> Bool {
            guard let needle = term.nilIfBlank else { return true }
            return value?.localizedCaseInsensitiveContains(needle) == true
        }
        let selected = run.result.filter { item in
            guard let entry = inputs[item.groupId], matches(item.groupId + " " + item.groupName, group),
                  !hasSales || (item.history?.salesQty ?? 0) > 0,
                  entry.members.contains(where: { member in
                      (includeInactive || member.active != false) &&
                      (purchasingStatus.isEmpty || (member.purchasingStatus ?? "NORMAL") == purchasingStatus) &&
                      matches(member.brand, brand) && matches(member.size, size) && matches(member.pattern, pattern) &&
                      matches(member.skuId + " " + (member.label ?? ""), sku)
                  }) else { return false }
            if supplier.nilIfBlank != nil {
                let ids = entry.members.compactMap(\.supplierId) + (entry.candidates ?? []).compactMap(\.supplierId)
                    + (entry.supplies ?? []).compactMap(\.supplierId)
                guard ids.contains(where: { matches($0, supplier) }) else { return false }
            }
            let plan = item.normal
            switch risk {
            case "gap": return (plan.peakGapQty ?? 0) > 0 || (plan.remainingGapQty ?? 0) > 0
            case "brand": return plan.risks.contains { $0.code.contains("RESTRICT") || $0.code.contains("BRAND") || $0.code.contains("ACCEPTANCE_CONFLICT") }
            case "acceptance": return plan.risks.contains { $0.code.contains("ACCEPTANCE") || $0.code.contains("INTENT") }
            case "purchase": return (plan.purchaseQty ?? 0) > 0
            case "data": return plan.risks.contains { $0.severity == "BLOCKING" }
            case "review": return run.status == "SUBMITTED"
            default: return true
            }
        }
        return selected.sorted { a, b in
            let l = a.normal, r = b.normal
            switch sort {
            case "amount": return (l.purchaseAmount ?? -.infinity) > (r.purchaseAmount ?? -.infinity)
            case "quantity": return (l.purchaseQty ?? -.infinity) > (r.purchaseQty ?? -.infinity)
            case "referenceQuantity", "referenceGap":
                let left = a.provisional?.normal, right = b.provisional?.normal
                if sort == "referenceGap", left?.firstGapDate != right?.firstGapDate {
                    return (left?.firstGapDate ?? "9999") < (right?.firstGapDate ?? "9999")
                }
                return (left?.purchaseQty ?? -.infinity) > (right?.purchaseQty ?? -.infinity)
            default:
                if l.riskRank != r.riskRank { return l.riskRank < r.riskRank }
                if l.firstGapDate != r.firstGapDate { return (l.firstGapDate ?? "9999") < (r.firstGapDate ?? "9999") }
                return (l.peakGapQty ?? 0) > (r.peakGapQty ?? 0)
            }
        }
    }
}

struct PlanningAcknowledgement: Codable, Equatable {
    let groupId: String
    let code: String
    let sourceId: String?
    var reason: String
    var evidence: String
    var handling: String?
}

struct PlanningReview: Encodable, Equatable {
    let snapshotHash: String
    let action: String?
    let reason: String
    let acknowledgements: [PlanningAcknowledgement]?
    var idempotencyKey: String

    init?(_ run: PlanningRun, decision: String, reason: String,
          answers: [PlanningRisk.Key: PlanningAcknowledgement]) {
        guard reason.count <= 4000, run.snapshotHash.count == 64 else { return nil }
        self.reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        self.snapshotHash = run.snapshotHash
        self.action = decision == "submit" ? nil : decision
        idempotencyKey = ""
        switch decision {
        case "submit":
            guard run.eligible, ["DRAFT", "RETURNED"].contains(run.status) else { return nil }
            acknowledgements = nil
        case "return":
            guard run.status == "SUBMITTED", !self.reason.isEmpty else { return nil }
            acknowledgements = nil
        case "approve":
            guard run.eligible, run.status == "SUBMITTED", !self.reason.isEmpty else { return nil }
            var rows: [PlanningAcknowledgement] = []
            for risk in run.uniqueRisks {
                guard let answer = answers[risk.key], answer.groupId == risk.groupId,
                      answer.code == risk.code, answer.sourceId == risk.sourceId,
                      answer.reason.nilIfBlank != nil, answer.evidence.nilIfBlank != nil,
                      answer.reason.count <= 4000, answer.evidence.count <= 4000,
                      !risk.requiresHandling || answer.handling != nil else { return nil }
                rows.append(answer)
            }
            acknowledgements = rows
        default: return nil
        }
    }
}

struct PlanningCreate: Encodable {
    let warehouseId: String
    let expectedVersion: Int
    let idempotencyKey: String
}

struct PlanningSave: Encodable {
    let warehouseId: String
    let expectedVersion: Int
    let reason: String
    let data: [String: JSONValue]
}

enum ReplenishmentAPI {
    static func url(_ route: String, _ query: [String: String] = [:]) -> String {
        var components = URLComponents()
        components.queryItems = query.keys.sorted().map { URLQueryItem(name: $0, value: query[$0]) }
        let suffix = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B") ?? ""
        return "/replenishment/" + route + (suffix.isEmpty ? "" : "?" + suffix)
    }

    static func queryValue(_ id: String) -> String {
        id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
    }

    static func load<T: Decodable>(_ route: String, _ parameters: [String: String] = [:]) async throws -> T {
        try await APIClient.shared.request(url(route, parameters), cachePolicy: .reloadIgnoringLocalCacheData)
    }

    static func run(_ id: String) async throws -> PlanningRun {
        try await APIClient.shared.request(url("runs", ["view": "overview"]), pathSegments: [id], cachePolicy: .reloadIgnoringLocalCacheData)
    }

    static func group(runID: String, groupID: String) async throws -> PlanningRun {
        try await APIClient.shared.request(url("runs", ["groupId": groupID]), pathSegments: [runID], cachePolicy: .reloadIgnoringLocalCacheData)
    }

    static func status(_ id: String) async throws -> PlanningLiveStatus {
        try await APIClient.shared.request(url("runs"), pathSegments: [id, "status"], cachePolicy: .reloadIgnoringLocalCacheData)
    }

    static func create(_ body: PlanningCreate) async throws -> PlanningRun {
        try await APIClient.shared.request(url("runs", ["view": "overview"]), method: "POST", body: body)
    }

    static func review(_ id: String, body: PlanningReview) async throws -> PlanningRun {
        let operation = body.action == nil ? "submit" : "review"
        return try await APIClient.shared.request(url("runs", ["view": "overview"]), pathSegments: [id, operation], method: "POST", body: body)
    }
}

struct PlanningOriginalDocument: Decodable, Hashable {
    let type: String
    var id: String
    var number: String?
    var skuId: String?
    var warehouseId: String?
    var updatedAt: String?
    var available: Bool?
    var containerLineId: String?
    var contractLineId: String?

    static func valid(_ id: String) -> Bool {
        !id.isEmpty && id == id.trimmingCharacters(in: .whitespacesAndNewlines) &&
        !id.unicodeScalars.contains { $0.value < 32 || $0.value == 127 } &&
        id.range(of: #"(^|/)\.{1,2}([/?#]|$)"#, options: .regularExpression) == nil
    }
    var valid: Bool {
        ["CONTAINER", "PURCHASE_ORDER"].contains(type) && Self.valid(id) &&
            [containerLineId, contractLineId].compactMap { $0 }.allSatisfy(Self.valid)
    }
    var lineId: String? { type == "CONTAINER" ? containerLineId : contractLineId }
}

struct PlanningSourceResolution: Decodable {
    let status: String
    let document: PlanningOriginalDocument?
}

/// The server alone interprets compound references and checks line ownership.
/// Resolving a destination must not update a captured warehouse or timestamp.
struct PlanningDocumentLookup: Hashable {
    let captured: PlanningOriginalDocument?
    let reference: String?

    init(_ document: PlanningOriginalDocument?, reference: String?) {
        var captured = document
        if captured?.type == "PURCHASE_ORDER", captured?.id == "po-legacy" {
            if let reference, reference.hasPrefix("PurchaseOrder:po-legacy:"),
               reference.count > "PurchaseOrder:po-legacy:".count {
                captured?.id = String(reference.dropFirst("PurchaseOrder:".count))
            } else { captured?.available = false }
        }
        self.captured = captured
        self.reference = reference
    }

    var query: [String: String]? {
        var parameters = [String: String]()
        if let reference, !reference.isEmpty {
            guard reference.utf16.count <= 1000 else { return nil }
            parameters["reference"] = reference
        }
        if let captured {
            guard captured.valid, captured.id.utf16.count <= 200,
                  (captured.containerLineId?.utf16.count ?? 0) <= 200,
                  (captured.contractLineId?.utf16.count ?? 0) <= 200,
                  !(captured.type == "PURCHASE_ORDER" && captured.id == "po-legacy") else { return nil }
            parameters["documentType"] = captured.type
            parameters["documentId"] = captured.id
            parameters["containerLineId"] = captured.containerLineId
            parameters["contractLineId"] = captured.contractLineId
        }
        return parameters.isEmpty ? nil : parameters
    }

    func destination(_ resolution: PlanningSourceResolution?) -> PlanningOriginalDocument? {
        guard query != nil, resolution == nil || resolution?.status == "AVAILABLE" else { return nil }
        guard var result = resolution?.document ?? captured, result.valid, result.available != false,
              !(result.type == "PURCHASE_ORDER" && result.id == "po-legacy") else { return nil }
        if let captured {
            result.updatedAt = captured.updatedAt ?? result.updatedAt
            result.warehouseId = captured.warehouseId ?? result.warehouseId
            if result.type == captured.type && result.id == captured.id {
                result.number = result.number ?? captured.number
                result.skuId = result.skuId ?? captured.skuId
                result.containerLineId = result.containerLineId ?? captured.containerLineId
                result.contractLineId = result.contractLineId ?? captured.contractLineId
            }
        }
        return result
    }
}

struct PlanningSupplySource: Decodable {
    struct DateSource: Decodable {
        let type, id: String
        let updatedAt: String?
        let confirmed: Bool
    }
    let skuId, supplierId, sourceRef, sourceUpdatedAt, saleableDate, status, kind, stage, evidence: String?
    let qty, protectedQty, timelyQty, matchedQty, unmatchedQty, cost: Double?
    let reasons: [String]?
    let sourceDocument: PlanningOriginalDocument?
    let dateSource: DateSource?
}

struct PlanningCommitments: Decodable {
    struct Unknown: Decodable {
        let code: String
        let message, sourceId: String?
        let sourceDocument: PlanningOriginalDocument?
    }
    let unknownSources: [Unknown]?
    let details: [PlanningSupplySource]?
    let totalQty, unshippedQty, inTransitQty, timelyQty, unmatchedQty: Double?
}
