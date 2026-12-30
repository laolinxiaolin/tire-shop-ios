import Combine
import Foundation

enum ContractReceiptDisposition: String, CaseIterable, Identifiable {
    case saleable = "SALEABLE"
    case qc = "QC"
    case damaged = "DAMAGED"

    var id: String { rawValue }
}

struct ContractReceiptShipment: Identifiable, Equatable {
    let id: String
    let contractLineID: String
    let containerLineID: String
    let label: String
    let remainingQty: Int
    let businessDate: String
    let currentBusinessDate: String
}

struct ContractReceiptRequest: Encodable, Equatable {
    let expectedVersion: Int
    let kind = "RECEIVE"
    let qty: Int
    let sourceEventId: String
    let shipmentId: String
    let containerLineId: String
    let businessDate: String
    let disposition: ContractReceiptDisposition
}

extension ContractReceiptDisposition: Codable {}

struct ContractReceiptPendingRequest: Equatable {
    let orderID: String
    let contractLineID: String
    let body: ContractReceiptRequest
}

struct ContractReceiptLedger: Decodable {
    let version: Int
    let lines: [Line]

    struct Line: Decodable {
        let id: String
        let purchaseOrderId: String?
        let skuLabel: String?
        let currentBusinessDate: String?
        let legacyMappingArchivedAt: String?
        let events: [ContractReceiptEvent]
    }
}

struct ContractReceiptEvent: Decodable {
    struct SourceDocument: Decodable {
        let type: String
        let id: String
    }

    let id: String
    let kind: String
    let qty: Int
    let sourceEventId: String?
    let shipmentId: String?
    let originalEventId: String?
    let containerLineId: String?
    let businessDate: String?
    let currentBusinessDate: String?
    let disposition: ContractReceiptDisposition?
    let reversedAt: String?
    let legacyMappingArchivedAt: String?
    let remainingProtectableQty: Double?
    let sourceDocument: SourceDocument?

    func matches(_ request: ContractReceiptRequest) -> Bool {
        kind == request.kind && sourceEventId == request.sourceEventId && qty == request.qty
            && shipmentId == request.shipmentId && containerLineId == request.containerLineId
            && businessDate == request.businessDate && disposition == request.disposition
    }
}

struct ContractReceivingAPI {
    let loadLedger: (String) async throws -> ContractReceiptLedger
    let recordReceipt: (String, String, ContractReceiptRequest) async throws -> ContractReceiptEvent

    init(client: APIClient = .shared) {
        loadLedger = { orderID in
            try await client.request("/purchase-orders/\(orderID)/quantity-ledger")
        }
        recordReceipt = { orderID, lineID, body in
            try await client.request("/purchase-orders/\(orderID)/contract-lines/\(lineID)/receipts", method: "POST", body: body)
        }
    }

    init(
        loadLedger: @escaping (String) async throws -> ContractReceiptLedger,
        recordReceipt: @escaping (String, String, ContractReceiptRequest) async throws -> ContractReceiptEvent
    ) {
        self.loadLedger = loadLedger
        self.recordReceipt = recordReceipt
    }
}

/// A receipt's request identity survives an uncertain write and subsequent reads.
/// The backend checks that identity before checking the captured parent version.
@MainActor
final class ContractReceivingStore: ObservableObject {
    @Published private(set) var shipments: [ContractReceiptShipment] = []
    @Published private(set) var loading = false
    @Published private(set) var saving = false
    @Published private(set) var saved = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var pendingRequest: ContractReceiptPendingRequest?
    @Published private(set) var requiresRefresh = true

    private let container: Container
    private let api: ContractReceivingAPI
    private(set) var version: Int?

    init(container: Container, api: ContractReceivingAPI = .init()) {
        self.container = container
        self.api = api
    }

    func load() async {
        guard !loading, !saving, !saved else { return }
        guard let orderID = container.purchaseOrderId ?? container.purchaseOrder?.id else {
            errorMessage = "purchasing.receipt.missingOrder"
            return
        }
        loading = true
        errorMessage = nil
        defer { loading = false }
        do {
            let ledger = try await api.loadLedger(orderID)
            try Task.checkCancellation()
            guard ledger.version > 0 else {
                throw APIError(status: 400, message: "purchasing.receipt.refreshRequired")
            }
            if let pendingRequest,
               ledger.lines.contains(where: { line in
                   line.id == pendingRequest.contractLineID && line.purchaseOrderId == orderID
                       && line.events.contains(where: { $0.matches(pendingRequest.body) })
               }) {
                saved = true
                self.pendingRequest = nil
                requiresRefresh = false
                return
            }
            shipments = Self.shipments(from: ledger, for: container, orderID: orderID)
            version = ledger.version
            requiresRefresh = false
        } catch {
            errorMessage = error.localizedDescription
            requiresRefresh = true
        }
    }

    func submit(shipment: ContractReceiptShipment, quantity: String, businessDate: String, disposition: ContractReceiptDisposition) async {
        guard !saving, !loading, !saved, pendingRequest == nil else { return }
        guard !requiresRefresh, let version,
              let orderID = container.purchaseOrderId ?? container.purchaseOrder?.id else {
            errorMessage = "purchasing.receipt.refreshRequired"
            return
        }
        guard shipments.contains(shipment) else {
            errorMessage = "purchasing.receipt.unavailableShipment"
            return
        }
        let text = quantity.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.range(of: #"^[0-9]+$"#, options: .regularExpression) != nil,
              let qty = Int(text), qty > 0, qty <= Int32.max, qty <= shipment.remainingQty else {
            errorMessage = "purchasing.receipt.invalidQuantity"
            return
        }
        guard CheckDates.isValid(businessDate), CheckDates.isValid(shipment.businessDate),
              CheckDates.isValid(shipment.currentBusinessDate) else {
            errorMessage = "purchasing.receipt.invalidDate"
            return
        }
        guard businessDate >= shipment.businessDate else {
            errorMessage = "purchasing.receipt.beforeShipment"
            return
        }
        guard businessDate <= shipment.currentBusinessDate else {
            errorMessage = "purchasing.receipt.futureDate"
            return
        }
        pendingRequest = ContractReceiptPendingRequest(orderID: orderID, contractLineID: shipment.contractLineID,
            body: ContractReceiptRequest(expectedVersion: version, qty: qty, sourceEventId: UUID().uuidString,
                shipmentId: shipment.id, containerLineId: shipment.containerLineID,
                businessDate: businessDate, disposition: disposition))
        await retry()
    }

    func retry() async {
        guard !saving, !loading, !saved, let pendingRequest else { return }
        saving = true
        errorMessage = nil
        defer { saving = false }
        do {
            let event = try await api.recordReceipt(pendingRequest.orderID, pendingRequest.contractLineID, pendingRequest.body)
            guard event.matches(pendingRequest.body) else {
                errorMessage = "purchasing.receipt.uncertain"
                return
            }
            // A later parent-screen refresh cannot make this write repeatable.
            saved = true
            self.pendingRequest = nil
            requiresRefresh = false
        } catch {
            if let status = (error as? APIError)?.status,
               (400..<500).contains(status), ![408, 429].contains(status) {
                self.pendingRequest = nil
                requiresRefresh = true
            }
            errorMessage = error.localizedDescription
        }
    }

    private static func shipments(from ledger: ContractReceiptLedger, for container: Container, orderID: String) -> [ContractReceiptShipment] {
        let nativeLines = Dictionary(uniqueKeysWithValues: container.lines.map { ($0.id, $0) })
        return ledger.lines.flatMap { line -> [ContractReceiptShipment] in
            guard line.purchaseOrderId == orderID, line.legacyMappingArchivedAt == nil else { return [] }
            let reversed = Set(line.events.filter {
                $0.kind == "REVERSE" && $0.reversedAt == nil && $0.legacyMappingArchivedAt == nil
            }.compactMap(\.originalEventId))
            return line.events.compactMap { event in
                guard event.kind == "SHIP", event.reversedAt == nil, event.legacyMappingArchivedAt == nil,
                      !reversed.contains(event.id), let nativeID = event.containerLineId,
                      let native = nativeLines[nativeID], native.contractLineId == line.id,
                      event.sourceDocument?.type == "CONTAINER", event.sourceDocument?.id == container.id,
                      let remaining = event.remainingProtectableQty, remaining.isFinite, remaining > 0,
                      remaining.rounded() == remaining, remaining <= Double(Int32.max),
                      let day = event.businessDate, CheckDates.isValid(day),
                      let today = event.currentBusinessDate ?? line.currentBusinessDate, CheckDates.isValid(today),
                      day <= today else { return nil }
                return ContractReceiptShipment(id: event.id, contractLineID: line.id, containerLineID: nativeID,
                    label: line.skuLabel ?? native.sku.sku, remainingQty: Int(remaining),
                    businessDate: day, currentBusinessDate: today)
            }
        }
    }
}

struct ContractBatchRow: Codable, Equatable {
    let lineId, shipmentId, containerLineId: String
    let saleableQty, qcQty, damagedQty: Int
    let cutoverDecision: String?
    var total: Int { saleableQty + qcQty + damagedQty }
}

struct ContractBatchDraft: Identifiable, Equatable {
    let source: ContractReceiptShipment
    var id: String { source.id }
    var saleable: String
    var qc = "0"
    var damaged = "0"
    var decision = ""

    init(_ shipment: ContractReceiptShipment) {
        source = shipment
        saleable = String(shipment.remainingQty)
    }

    var row: ContractBatchRow? {
        guard let good = Int32(saleable), good >= 0, let held = Int32(qc), held >= 0,
              let loss = Int32(damaged), loss >= 0, ["", "INCLUDED", "EXCLUDED"].contains(decision) else { return nil }
        let row = ContractBatchRow(lineId: source.contractLineID, shipmentId: id, containerLineId: source.containerLineID,
                                   saleableQty: Int(good), qcQty: Int(held), damagedQty: Int(loss),
                                   cutoverDecision: decision.nilIfBlank)
        return row.total <= source.remainingQty ? row : nil
    }
}

struct ContractBatchSubmission: ContainerSubmissionPayload {
    struct Body: Codable, Equatable {
        let requestId: String
        let expectedVersion: Int
        let warehouseId, businessDate: String
        let sourceEvidence: String?
        let rows: [ContractBatchRow]
        var previewHash: String?
        var totalQty: Int { rows.reduce(0) { $0 + $1.total } }

        static func preview(version: Int?, warehouse: String, day: String, evidence: String, drafts: [ContractBatchDraft],
                            canConfirm: Bool) -> Self? {
            guard let version, version > 0, let warehouse = warehouse.nilIfBlank, CheckDates.isValid(day),
                  evidence.utf16.count <= 4000, Set(drafts.map(\.id)).count == drafts.count else { return nil }
            var rows: [ContractBatchRow] = []
            for draft in drafts {
                guard let row = draft.row else { return nil }
                if row.total == 0 { continue }
                guard day >= draft.source.businessDate, day <= draft.source.currentBusinessDate,
                      row.cutoverDecision == nil || (canConfirm && evidence.nilIfBlank != nil) else { return nil }
                rows.append(row)
            }
            guard (1...200).contains(rows.count) else { return nil }
            return Self(requestId: "receipt-impact-preview", expectedVersion: version, warehouseId: warehouse,
                        businessDate: day, sourceEvidence: evidence.nilIfBlank, rows: rows)
        }
    }

    struct Impact: Decodable {
        struct Row: Decodable {
            struct Bill: Decodable { let amount: Double; let vendor: String? }
            let shipmentId, disposition: String
            let qty: Int
            let bill: Bill?
        }
        let allowed: Bool
        let reasons: [String]
        let previewHash, businessDate: String?
        let totalQty, saleableQty, qcQty, damagedQty: Int?
        let newPayableAmount, landedAmount: Double?
        let rows: [Row]?

        func authorizes(_ draft: Body) -> Bool {
            guard allowed, reasons.isEmpty, previewHash?.nilIfBlank != nil, draft.businessDate == businessDate,
                  draft.totalQty == totalQty, landedAmount != nil, newPayableAmount != nil else { return false }
            return draft.rows.reduce(0) { $0 + $1.saleableQty } == saleableQty &&
                draft.rows.reduce(0) { $0 + $1.qcQty } == qcQty &&
                draft.rows.reduce(0) { $0 + $1.damagedQty } == damagedQty
        }
    }
    struct Result: Decodable {
        let requestId, containerId: String
        let totalQty, version: Int
    }
    struct Lookup: Decodable {
        let status: String
        let result: Result?
    }
    static let storageName = "ContractBatchReceipts"
    let orderId, containerId: String
    let body: Body
    var requestId: String { body.requestId }
    var path: [String] { [orderId, "containers", containerId, "receipts"] }

    init?(order: String, container: String, draft: Body, impact: Impact) {
        guard impact.authorizes(draft) else { return nil }
        orderId = order
        containerId = container
        body = Body(requestId: UUID().uuidString, expectedVersion: draft.expectedVersion,
                    warehouseId: draft.warehouseId, businessDate: draft.businessDate,
                    sourceEvidence: draft.sourceEvidence, rows: draft.rows, previewHash: impact.previewHash)
    }

    func confirms(_ result: Result) -> Bool {
        result.containerId == containerId && result.requestId == body.requestId &&
            result.totalQty == body.totalQty && result.version > body.expectedVersion
    }
}

typealias ContractBatchJournal = ContainerSubmissionJournal<ContractBatchSubmission>
