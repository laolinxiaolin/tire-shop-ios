import Foundation

struct Paged<T: Codable>: Codable {
    let items: [T]
    let total: Int
    let page: Int
    let pageSize: Int
}

struct CustomerLastSalePrice: Codable, Equatable {
    let skuId: String
    let unitPrice: String
    let discount: String
    let lineTotal: String
    let effectiveUnitPrice: String
    let qty: Int
    let saleId: String
    let saleRef: String?
    let soldAt: String
}

struct BalanceBuckets: Codable, Equatable {
    var current: Double = 0
    var b30: Double = 0
    var b60: Double = 0
    var b90: Double = 0
}

struct BalanceSummary: Codable, Equatable {
    let balance: Double
    let buckets: BalanceBuckets
}

struct BalancePage<T: Codable>: Codable {
    let items: [T]
    let total: Int
    let page: Int
    let pageSize: Int
    let summary: BalanceSummary
}

struct ApprovalRequestRef: Codable, Equatable {
    let id: String
    var payload: JSONValue? = nil
}

enum ImmediateOrApproval<T: Codable>: Codable {
    case immediate(T)
    case approval(ApprovalRequestRef)

    private enum CodingKeys: String, CodingKey {
        case approvalRequest
    }

    init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        if let approval = try container?.decodeIfPresent(ApprovalRequestRef.self, forKey: .approvalRequest) {
            self = .approval(approval)
            return
        }

        self = .immediate(try T(from: decoder))
    }

    func encode(to encoder: Encoder) throws {
        switch self {
        case .immediate(let value):
            try value.encode(to: encoder)
        case .approval(let request):
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(request, forKey: .approvalRequest)
        }
    }
}

enum JSONValue: Codable, Equatable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value):
            try container.encode(value)
        case .number(let value):
            try container.encode(value)
        case .bool(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .null:
            try container.encodeNil()
        }
    }
}

typealias TireCategory = String
typealias TirePosition = String
typealias TireAttributeKind = String
typealias SaleStatus = String
enum SaleFulfillment: String, Codable, CaseIterable, Identifiable {
    case delivery = "DELIVERY"
    case pickup = "PICKUP"
    case freight = "FREIGHT"

    static let editableCases = allCases

    var reportingLabel: String {
        switch self {
        case .delivery: return "Delivery"
        case .pickup: return "Pickup"
        case .freight: return "Freight / LTL"
        }
    }

    var id: String { rawValue }
}
typealias CustomerDocumentKind = String
typealias StockAdjustReason = String
typealias WorkOrderStatus = String
typealias ReturnType = String
typealias ReturnStatus = String
typealias RefundMethod = String
typealias InventoryDisposition = String
typealias WarrantyDisposition = String
typealias InventoryCountStatus = String
typealias StockTransferStatus = String
typealias ContainerStatus = String
typealias CostSpreadMethod = String
typealias ContainerCostCategory = String
typealias ContainerCostStatus = String
typealias ContainerAttachmentKind = String
typealias AccountType = String
typealias ApprovalStatus = String
typealias InteractionType = String
typealias FollowUpStatus = String
typealias VendorCategory = String
typealias EmployeeStatus = String
typealias PayType = String
typealias CommissionBasis = String
typealias CommissionStatus = String

struct TireAttribute: Codable, Identifiable, Equatable {
    let id: String
    let kind: TireAttributeKind
    let value: String
    let label: String
    let sortOrder: Int
    let active: Bool
    let usageCount: Int
    var labelEn: String? = nil
    var labelZh: String? = nil

    func displayLabel(_ language: AppLanguage) -> String {
        (language == .zh ? labelZh : labelEn)?.nilIfBlank ?? label
    }
}

struct TireSkuInventory: Codable, Identifiable, Equatable {
    let id: String
    let location: String
    let qtyOnHand: Int
    let qtyReserved: Int
    let unitCost: String?
}

struct TireSku: Codable, Identifiable, Equatable {
    let id: String
    let sku: String
    let brand: String
    let model: String
    let size: String
    let category: TireCategory
    let position: TirePosition
    let segment: String?
    let loadIndex: String?
    let pattern: String?
    let treadDepth32: String?
    let maxLoadSingleLb: Int?
    let weightLb: String?
    let plyRating: String?
    let priceRetail: String
    var priceWholesale: String? = nil
    var priceFleet: String? = nil
    let priceCost: String?
    let reorderPoint: Int
    let active: Bool
    let storefrontVisible: Bool?
    let descriptionEn: String?
    let descriptionZh: String?
    let inventory: [TireSkuInventory]
    var purchasingStatus: String? = nil
    var purchasingStatusVersion: Int? = nil
    var itemCode: String? = nil
    var productCode: String? = nil
    var notes: String? = nil
    var _count: Counts? = nil

    struct Counts: Codable, Equatable { let images: Int }
}

/// POST and PATCH return the catalog record, without the list's warehouse joins.
struct SavedSku: Decodable {
    let id, sku, size, model: String
    let plyRating: String?
}

struct StorefrontSkuInventory: Codable, Equatable {
    let qtyOnHand: Int
}

struct StorefrontSkuImageCount: Codable, Equatable {
    let images: Int
}

struct StorefrontSku: Codable, Identifiable, Equatable {
    let id: String
    let sku: String
    let brand: String
    let model: String
    let size: String
    let priceRetail: String
    let storefrontVisible: Bool
    let descriptionEn: String?
    let descriptionZh: String?
    let inventory: [StorefrontSkuInventory]
    let imageCount: StorefrontSkuImageCount

    private enum CodingKeys: String, CodingKey {
        case id
        case sku
        case brand
        case model
        case size
        case priceRetail
        case storefrontVisible
        case descriptionEn
        case descriptionZh
        case inventory
        case imageCount = "_count"
    }

    var qtyOnHand: Int {
        inventory.reduce(0) { $0 + $1.qtyOnHand }
    }
}

struct StorefrontSkuPage: Codable {
    let items: [StorefrontSku]
    let total: Int
    let page: Int
    let pageSize: Int
}

struct InventoryTotals: Codable, Equatable {
    let skus: Int
    let units: Int
    let reserved: Int
    let available: Int
    let costValue: Double?
    let retailValue: Double
    let location: String?
}

struct InventorySkuPage: Codable {
    let items: [TireSku]
    let total: Int
    let page: Int
    let pageSize: Int
    let totals: InventoryTotals?
    var warehouses: [Warehouse]? = nil
}

struct SkuInput: Codable {
    // Omit on creation so the API generates the canonical code and collision suffix.
    var sku: String? = nil
    var brand: String
    var model: String
    var size: String
    var category: TireCategory
    var position: TirePosition
    var segment: String?
    var loadIndex: String?
    var treadDepth32: Double?
    var maxLoadSingleLb: Int?
    var weightLb: Double?
    var plyRating: String?
    var priceRetail: Double
    var priceWholesale: Double? = nil
    var priceFleet: Double? = nil
    var priceCost: Double?
    var reorderPoint: Int?
    var active: Bool?
    var itemCode: String?
    var productCode: String?
    var notes: String?
}

struct InventoryItem: Codable, Identifiable, Equatable {
    let id: String
    let location: String
    let qtyOnHand: Int
    let qtyReserved: Int
    let unitCost: String?
}

struct StockAdjustmentInput: Codable {
    let delta: Int
    let reason: StockAdjustReason
    let location: String?
    let note: String?
}

struct StockAdjustBatchLineInput: Codable, Equatable {
    let skuId: String
    let delta: Int
    let note: String?
}

struct StockAdjustBatchInput: Codable, Equatable {
    let lines: [StockAdjustBatchLineInput]
    let reason: StockAdjustReason
    let location: String?
    let note: String?
}

struct StockAdjustBatchResultLine: Codable, Equatable {
    let skuId: String
    let sku: String?
    let delta: Int
    let qtyBefore: Int
    let qtyAfter: Int
    let note: String?
}

struct StockAdjustBatchResult: Codable, Equatable {
    let ref: String
    let location: String
    let reason: String
    let note: String?
    let skus: Int
    let totalDelta: Int
    let lines: [StockAdjustBatchResultLine]
}

struct StockAdjustBatchLine: Codable, Identifiable, Equatable {
    let id: String
    let skuId: String
    let sku: String
    let brand: String
    let model: String
    let size: String
    let delta: Int
    let note: String?
}

struct StockAdjustBatch: Codable, Identifiable, Equatable {
    let ref: String
    let at: String?
    let user: String?
    let location: String?
    let reason: String?
    let skus: Int
    let totalDelta: Int
    let lines: [StockAdjustBatchLine]

    var id: String { ref }
}

struct SkuHistorySku: Codable, Identifiable, Equatable {
    let id: String
    let sku: String
    let brand: String
    let model: String
    let size: String
}

struct SkuMovement: Codable, Identifiable, Equatable {
    let id: String
    let date: String
    let delta: Int
    let reason: String
    let note: String?
    let refType: String?
    let refId: String?
    let refLabel: String?
    let user: String?
}

struct SkuHistory: Codable, Equatable {
    let sku: SkuHistorySku
    let onHand: Int
    let items: [SkuMovement]
    let total: Int
    let page: Int
    let pageSize: Int
}

struct StorefrontSkuPatchInput: Codable, Equatable {
    let storefrontVisible: Bool?
    let descriptionEn: String?
    let descriptionZh: String?

    private enum CodingKeys: String, CodingKey {
        case storefrontVisible
        case descriptionEn
        case descriptionZh
    }

    init(
        storefrontVisible: Bool? = nil,
        descriptionEn: String? = nil,
        descriptionZh: String? = nil
    ) {
        self.storefrontVisible = storefrontVisible
        self.descriptionEn = descriptionEn
        self.descriptionZh = descriptionZh
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(storefrontVisible, forKey: .storefrontVisible)
        if storefrontVisible == nil {
            try container.encode(descriptionEn, forKey: .descriptionEn)
            try container.encode(descriptionZh, forKey: .descriptionZh)
        }
    }
}

struct StorefrontSkuPatchResult: Codable, Equatable {
    let id: String
    let storefrontVisible: Bool
    let descriptionEn: String?
    let descriptionZh: String?
}

struct StorefrontVisibilityInput: Codable, Equatable {
    let ids: [String]
    let visible: Bool
}

struct StorefrontVisibilityResult: Codable, Equatable {
    let updated: Int
    let visible: Bool
}

struct SkuImage: Codable, Identifiable, Equatable {
    let id: String
    let mimeType: String?
    let sortOrder: Int
    let externalUrl: String?
}

struct SkuImageLinkInput: Codable, Equatable {
    let url: String
}

struct SkuImageReorderInput: Codable, Equatable {
    let ids: [String]
}

struct SkuImageLinkCheckInput: Codable, Equatable {
    let skuId: String?
}

struct BrokenSkuImageLinkSku: Codable, Equatable {
    let id: String
    let sku: String
    let brand: String
    let model: String
    let size: String
}

struct BrokenSkuImageLink: Codable, Identifiable, Equatable {
    let id: String
    let url: String
    let reason: String
    let sku: BrokenSkuImageLinkSku
}

struct SkuImageLinkReport: Codable, Equatable {
    let checked: Int
    let broken: [BrokenSkuImageLink]
}

struct Warehouse: Codable, Identifiable, Equatable {
    let id: String
    let code: String
    let name: String
    let active: Bool
    let isDefault: Bool
    let notes: String?
    let address: String?
    let address2: String?
    let city: String?
    let state: String?
    let postalCode: String?
    let createdAt: String
    let updatedAt: String
    let qtyOnHand: Int
    let qtyReserved: Int
    let localApprovalLimit: String?
    let testRefundLimit: JSONValue?

    private enum CodingKeys: String, CodingKey {
        case id
        case code
        case name
        case active
        case isDefault
        case notes
        case address
        case address2
        case city
        case state
        case postalCode
        case createdAt
        case updatedAt
        case qtyOnHand
        case qtyReserved, localApprovalLimit, testRefundLimit
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        code = try container.decode(String.self, forKey: .code)
        name = try container.decode(String.self, forKey: .name)
        active = try container.decode(Bool.self, forKey: .active)
        isDefault = try container.decode(Bool.self, forKey: .isDefault)
        notes = try container.decodeIfPresent(String.self, forKey: .notes)
        address = try container.decodeIfPresent(String.self, forKey: .address)
        address2 = try container.decodeIfPresent(String.self, forKey: .address2)
        city = try container.decodeIfPresent(String.self, forKey: .city)
        state = try container.decodeIfPresent(String.self, forKey: .state)
        postalCode = try container.decodeIfPresent(String.self, forKey: .postalCode)
        createdAt = try container.decode(String.self, forKey: .createdAt)
        updatedAt = try container.decode(String.self, forKey: .updatedAt)
        qtyOnHand = try container.decodeIfPresent(Int.self, forKey: .qtyOnHand) ?? 0
        qtyReserved = try container.decodeIfPresent(Int.self, forKey: .qtyReserved) ?? 0
        localApprovalLimit = try container.decodeIfPresent(String.self, forKey: .localApprovalLimit)
        // Missing means live mode. An explicit null enables the test-only office policy.
        testRefundLimit = container.contains(.testRefundLimit)
            ? try container.decode(JSONValue.self, forKey: .testRefundLimit) : nil
    }
}

struct StockTransferSku: Codable, Identifiable, Equatable {
    let id: String
    let sku: String
    let brand: String
    let model: String
    let size: String
}

struct StockTransferLine: Codable, Identifiable, Equatable {
    let id: String
    let skuId: String
    let sku: StockTransferSku
    let qty: Int
    let unitCostFrom: String?
    let freightPerUnit: String?
    let landedUnitCost: String?
    var receivedQty: Int? = nil
    var shortageQty: Int? = nil
}

struct StockTransferVendor: Codable, Identifiable, Equatable {
    let id: String
    let name: String
}

struct StockTransferCost: Codable, Identifiable, Equatable {
    let id: String
    let status: ContainerCostStatus
    let amount: String
    let amountPaid: String
}

struct StockTransfer: Codable, Identifiable, Equatable {
    let id: String
    let ref: String?
    let status: StockTransferStatus
    let fromLocation: String
    let toLocation: String
    let costSpread: CostSpreadMethod
    let freightAmount: String?
    let freightVendorId: String?
    let freightVendorName: String?
    let freightVendor: StockTransferVendor?
    let freightDueAt: String?
    let notes: String?
    let postedAt: String?
    let voidedAt: String?
    let createdAt: String
    let updatedAt: String?
    let lines: [StockTransferLine]
    let costs: [StockTransferCost]?
    var closedAt: String? = nil
    var freightLocked: Bool? = nil
}

struct ImportSummary: Codable, Equatable {
    struct RowError: Codable, Equatable {
        let row: Int
        let message: String
    }

    let total: Int
    let created: Int
    let updated: Int
    let errorCount: Int
    let errors: [RowError]
}

struct CustomerSummary: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let company: String?
    var email: String? = nil
}

struct SaleLineSku: Codable, Equatable {
    let id: String?
    let sku: String?
    let brand: String?
    let model: String?
    let size: String?
    let position: TirePosition?
    let pattern: String?
    let plyRating: String?

    private enum CodingKeys: String, CodingKey {
        case id
        case sku
        case brand
        case model
        case size
        case position
        case pattern
        case plyRating
        case ply
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id)
        sku = try container.decodeIfPresent(String.self, forKey: .sku)
        brand = try container.decodeIfPresent(String.self, forKey: .brand)
        model = try container.decodeIfPresent(String.self, forKey: .model)
        size = try container.decodeIfPresent(String.self, forKey: .size)
        position = try container.decodeIfPresent(TirePosition.self, forKey: .position)
        pattern = try container.decodeIfPresent(String.self, forKey: .pattern)
        plyRating = try container.decodeIfPresent(String.self, forKey: .plyRating)
            ?? container.decodeIfPresent(String.self, forKey: .ply)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(id, forKey: .id)
        try container.encodeIfPresent(sku, forKey: .sku)
        try container.encodeIfPresent(brand, forKey: .brand)
        try container.encodeIfPresent(model, forKey: .model)
        try container.encodeIfPresent(size, forKey: .size)
        try container.encodeIfPresent(position, forKey: .position)
        try container.encodeIfPresent(pattern, forKey: .pattern)
        try container.encodeIfPresent(plyRating, forKey: .plyRating)
    }
}

struct SaleLine: Codable, Identifiable, Equatable {
    let id: String
    let itemType: String
    let itemId: String
    let description: String
    let qty: Int
    let unitPrice: String
    let standardUnitPrice: String?
    let priceSource: String?
    let priceOverrideById: String?
    let priceOverrideAt: String?
    let discount: String
    let lineTotal: String
    let customerFetPerUnit: String?
    let sku: SaleLineSku?
    let skuCode: String?
    let brand: String?
    let model: String?
    let size: String?
    let position: TirePosition?
    let pattern: String?
    let plyRating: String?

    private enum CodingKeys: String, CodingKey {
        case id
        case itemType
        case itemId
        case description
        case qty
        case unitPrice
        case standardUnitPrice
        case priceSource
        case priceOverrideById
        case priceOverrideAt
        case discount
        case lineTotal
        case customerFetPerUnit
        case sku
        case skuCode
        case tireSku
        case item
        case brand
        case model
        case size
        case position
        case pattern
        case plyRating
        case ply
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        itemType = try container.decode(String.self, forKey: .itemType)
        itemId = try container.decode(String.self, forKey: .itemId)
        description = try container.decode(String.self, forKey: .description)
        qty = try container.decode(Int.self, forKey: .qty)
        unitPrice = try container.decode(String.self, forKey: .unitPrice)
        standardUnitPrice = try container.decodeIfPresent(String.self, forKey: .standardUnitPrice)
        priceSource = try container.decodeIfPresent(String.self, forKey: .priceSource)
        priceOverrideById = try container.decodeIfPresent(String.self, forKey: .priceOverrideById)
        priceOverrideAt = try container.decodeIfPresent(String.self, forKey: .priceOverrideAt)
        discount = try container.decode(String.self, forKey: .discount)
        lineTotal = try container.decode(String.self, forKey: .lineTotal)
        customerFetPerUnit = try container.decodeIfPresent(String.self, forKey: .customerFetPerUnit)

        let embeddedSku = Self.decodeSku(from: container, forKey: .sku)
            ?? Self.decodeSku(from: container, forKey: .tireSku)
        if embeddedSku == nil && itemType.uppercased() == "SKU" {
            sku = Self.decodeSku(from: container, forKey: .item)
        } else {
            sku = embeddedSku
        }

        skuCode = Self.decodeString(from: container, forKey: .sku)
            ?? Self.decodeString(from: container, forKey: .skuCode)
        brand = try container.decodeIfPresent(String.self, forKey: .brand)
        model = try container.decodeIfPresent(String.self, forKey: .model)
        size = try container.decodeIfPresent(String.self, forKey: .size)
        position = try container.decodeIfPresent(TirePosition.self, forKey: .position)
        pattern = try container.decodeIfPresent(String.self, forKey: .pattern)
        plyRating = try container.decodeIfPresent(String.self, forKey: .plyRating)
            ?? container.decodeIfPresent(String.self, forKey: .ply)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(itemType, forKey: .itemType)
        try container.encode(itemId, forKey: .itemId)
        try container.encode(description, forKey: .description)
        try container.encode(qty, forKey: .qty)
        try container.encode(unitPrice, forKey: .unitPrice)
        try container.encodeIfPresent(standardUnitPrice, forKey: .standardUnitPrice)
        try container.encodeIfPresent(priceSource, forKey: .priceSource)
        try container.encodeIfPresent(priceOverrideById, forKey: .priceOverrideById)
        try container.encodeIfPresent(priceOverrideAt, forKey: .priceOverrideAt)
        try container.encode(discount, forKey: .discount)
        try container.encode(lineTotal, forKey: .lineTotal)
        try container.encodeIfPresent(customerFetPerUnit, forKey: .customerFetPerUnit)
        try container.encodeIfPresent(sku, forKey: .sku)
        try container.encodeIfPresent(skuCode, forKey: .skuCode)
        try container.encodeIfPresent(brand, forKey: .brand)
        try container.encodeIfPresent(model, forKey: .model)
        try container.encodeIfPresent(size, forKey: .size)
        try container.encodeIfPresent(position, forKey: .position)
        try container.encodeIfPresent(pattern, forKey: .pattern)
        try container.encodeIfPresent(plyRating, forKey: .plyRating)
    }

    private static func decodeSku(from container: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys) -> SaleLineSku? {
        do {
            return try container.decodeIfPresent(SaleLineSku.self, forKey: key)
        } catch {
            return nil
        }
    }

    private static func decodeString(from container: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys) -> String? {
        do {
            return try container.decodeIfPresent(String.self, forKey: key)
        } catch {
            return nil
        }
    }
}

struct SaleInvoice: Codable, Identifiable, Equatable {
    let id: String
    let ref: String?
    let amountDue: String
    let paidTotal: String
}

/// New servers return the persisted sale with pricing evidence. Older servers
/// may return only its identity; both responses can still be confirmed safely.
struct SaleCreateResult: Codable, Identifiable, Equatable {
    let id: String
    let ref: String?
    let status: SaleStatus
    let savedSale: Sale?
    var updatedAt: String? = nil

    private enum CodingKeys: String, CodingKey {
        case id, ref, status, customer, lines, updatedAt
    }

    init(id: String, ref: String?, status: SaleStatus, savedSale: Sale? = nil) {
        self.id = id
        self.ref = ref
        self.status = status
        self.savedSale = savedSale
        updatedAt = savedSale?.updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        ref = try container.decodeIfPresent(String.self, forKey: .ref)
        status = try container.decode(SaleStatus.self, forKey: .status)
        updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt)
        if container.contains(.customer), container.contains(.lines) {
            savedSale = try Sale(from: decoder)
        } else {
            savedSale = nil
        }
    }

    func encode(to encoder: Encoder) throws {
        if let savedSale {
            // Keep the backend's flat sale payload rather than inventing a
            // nested savedSale field in caches or test fixtures.
            try savedSale.encode(to: encoder)
        } else {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)
            try container.encodeIfPresent(ref, forKey: .ref)
            try container.encode(status, forKey: .status)
            try container.encodeIfPresent(updatedAt, forKey: .updatedAt)
        }
    }
}

struct SaleTaxEvidence: Codable, Equatable {
    let type: String?
}

struct Sale: Codable, Identifiable, Equatable {
    let id: String
    let ref: String?
    let status: SaleStatus
    let location: String
    var channel: String? = nil
    let customer: CustomerSummary
    let customerId: String
    let priceLevelAtQuote: PriceLevel?
    let subtotal: String
    let taxRate: String
    let fulfillment: SaleFulfillment?
    let taxResolutionId: String?
    var deliveryAddressData: SaleDestinationAddress? = nil
    var deliveryFee: String? = nil
    var estimatedDeliveryAt: String? = nil
    var manualTaxRateReason: String? = nil
    let taxEvidence: SaleTaxEvidence?
    let taxRateSource: String?
    let taxAmount: String
    let total: String
    let createdAt: String
    var updatedAt: String? = nil
    struct SourceReturn: Codable, Equatable { let id: String }
    var replacementForReturn: SourceReturn? = nil
    var draftRetention: String? = nil

    var requiresReturnWorkflow: Bool { replacementForReturn != nil || draftRetention == "RETURN" }
    var canEditOrdinaryDraft: Bool { status == "DRAFT" && invoice == nil && !requiresReturnWorkflow }
    var canDeleteOrdinaryDraft: Bool { canEditOrdinaryDraft && draftRetention == nil }
    let lines: [SaleLine]
    let invoice: SaleInvoice?
    let salespersonId: String?
    let salesperson: CustomerSalesperson?

    private enum CodingKeys: String, CodingKey {
        case id
        case ref
        case status
        case location
        case channel
        case customer
        case customerId
        case priceLevelAtQuote
        case subtotal
        case taxRate
        case fulfillment
        case taxResolutionId
        case deliveryAddressData
        case deliveryFee
        case estimatedDeliveryAt
        case manualTaxRateReason
        case taxEvidence
        case taxRateSource
        case taxAmount
        case total
        case createdAt, updatedAt, replacementForReturn, draftRetention
        case lines
        case invoice
        case salespersonId
        case salesperson
        case soldBy
    }

    init(
        id: String,
        ref: String?,
        status: SaleStatus,
        location: String,
        customer: CustomerSummary,
        customerId: String,
        priceLevelAtQuote: PriceLevel? = nil,
        subtotal: String,
        taxRate: String,
        fulfillment: SaleFulfillment? = nil,
        taxResolutionId: String? = nil,
        taxEvidence: SaleTaxEvidence? = nil,
        taxRateSource: String? = nil,
        taxAmount: String,
        total: String,
        createdAt: String,
        lines: [SaleLine],
        invoice: SaleInvoice?,
        salespersonId: String? = nil,
        salesperson: CustomerSalesperson? = nil
    ) {
        self.id = id
        self.ref = ref
        self.status = status
        self.location = location
        self.customer = customer
        self.customerId = customerId
        self.priceLevelAtQuote = priceLevelAtQuote
        self.subtotal = subtotal
        self.taxRate = taxRate
        self.fulfillment = fulfillment
        self.taxResolutionId = taxResolutionId
        self.taxEvidence = taxEvidence
        self.taxRateSource = taxRateSource
        self.taxAmount = taxAmount
        self.total = total
        self.createdAt = createdAt
        self.lines = lines
        self.invoice = invoice
        self.salespersonId = salespersonId
        self.salesperson = salesperson
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        ref = try container.decodeIfPresent(String.self, forKey: .ref)
        status = try container.decode(SaleStatus.self, forKey: .status)
        location = try container.decode(String.self, forKey: .location)
        channel = try container.decodeIfPresent(String.self, forKey: .channel)
        customer = try container.decode(CustomerSummary.self, forKey: .customer)
        customerId = try container.decode(String.self, forKey: .customerId)
        priceLevelAtQuote = try container.decodeIfPresent(PriceLevel.self, forKey: .priceLevelAtQuote)
        subtotal = try container.decode(String.self, forKey: .subtotal)
        taxRate = try container.decode(String.self, forKey: .taxRate)
        fulfillment = try container.decodeIfPresent(SaleFulfillment.self, forKey: .fulfillment)
        taxResolutionId = try container.decodeIfPresent(String.self, forKey: .taxResolutionId)
        deliveryAddressData = try container.decodeIfPresent(SaleDestinationAddress.self, forKey: .deliveryAddressData)
        deliveryFee = try container.decodeIfPresent(String.self, forKey: .deliveryFee)
        estimatedDeliveryAt = try container.decodeIfPresent(String.self, forKey: .estimatedDeliveryAt)
        manualTaxRateReason = try container.decodeIfPresent(String.self, forKey: .manualTaxRateReason)
        taxEvidence = try container.decodeIfPresent(SaleTaxEvidence.self, forKey: .taxEvidence)
        taxRateSource = try container.decodeIfPresent(String.self, forKey: .taxRateSource)
        taxAmount = try container.decode(String.self, forKey: .taxAmount)
        total = try container.decode(String.self, forKey: .total)
        createdAt = try container.decode(String.self, forKey: .createdAt)
        updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt)
        replacementForReturn = try container.decodeIfPresent(SourceReturn.self, forKey: .replacementForReturn)
        draftRetention = try container.decodeIfPresent(String.self, forKey: .draftRetention)
        lines = try container.decode([SaleLine].self, forKey: .lines)
        invoice = try container.decodeIfPresent(SaleInvoice.self, forKey: .invoice)
        salespersonId = try container.decodeIfPresent(String.self, forKey: .salespersonId)
        // Some servers nest the salesperson under `soldBy` with the same shape.
        if let salesperson = try? container.decodeIfPresent(CustomerSalesperson.self, forKey: .salesperson) {
            self.salesperson = salesperson
        } else if let soldBy = try? container.decodeIfPresent(CustomerSalesperson.self, forKey: .soldBy) {
            self.salesperson = soldBy
        } else {
            self.salesperson = nil
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(ref, forKey: .ref)
        try container.encode(status, forKey: .status)
        try container.encode(location, forKey: .location)
        try container.encodeIfPresent(channel, forKey: .channel)
        try container.encode(customer, forKey: .customer)
        try container.encode(customerId, forKey: .customerId)
        try container.encodeIfPresent(priceLevelAtQuote, forKey: .priceLevelAtQuote)
        try container.encode(subtotal, forKey: .subtotal)
        try container.encode(taxRate, forKey: .taxRate)
        try container.encodeIfPresent(fulfillment, forKey: .fulfillment)
        try container.encodeIfPresent(taxResolutionId, forKey: .taxResolutionId)
        try container.encodeIfPresent(deliveryAddressData, forKey: .deliveryAddressData)
        try container.encodeIfPresent(deliveryFee, forKey: .deliveryFee)
        try container.encodeIfPresent(estimatedDeliveryAt, forKey: .estimatedDeliveryAt)
        try container.encodeIfPresent(manualTaxRateReason, forKey: .manualTaxRateReason)
        try container.encodeIfPresent(taxEvidence, forKey: .taxEvidence)
        try container.encodeIfPresent(taxRateSource, forKey: .taxRateSource)
        try container.encode(taxAmount, forKey: .taxAmount)
        try container.encode(total, forKey: .total)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encodeIfPresent(updatedAt, forKey: .updatedAt)
        try container.encodeIfPresent(replacementForReturn, forKey: .replacementForReturn)
        try container.encodeIfPresent(draftRetention, forKey: .draftRetention)
        try container.encode(lines, forKey: .lines)
        try container.encodeIfPresent(invoice, forKey: .invoice)
        try container.encodeIfPresent(salespersonId, forKey: .salespersonId)
        try container.encodeIfPresent(salesperson, forKey: .salesperson)
    }
}

struct SaleListItem: Codable, Identifiable, Equatable {
    let id: String
    let ref: String?
    let status: SaleStatus
    let location: String
    let warehouseCodes: [String]
    let channel: String?
    let customer: CustomerSummary
    let customerId: String
    let subtotal: String
    let taxRate: String
    let fulfillment: SaleFulfillment?
    let taxAmount: String
    let total: String
    let surchargeTotal: String?
    let chargedTotal: String?
    let createdAt: String
    let lines: [SaleLine]
    let invoice: SaleInvoice?
    let tireQty: Int
    let sampleDescription: String?
    let extraLineCount: Int
    let grossProfit: String?
    let paymentMethods: [String]
    let salespersonId: String?
    let salesperson: CustomerSalesperson?

    private enum CodingKeys: String, CodingKey {
        case id
        case ref
        case status
        case location
        case warehouseCodes
        case channel
        case customer
        case customerId
        case subtotal
        case taxRate
        case fulfillment
        case taxAmount
        case total
        case surchargeTotal
        case chargedTotal
        case createdAt
        case lines
        case invoice
        case tireQty
        case sampleDescription
        case extraLineCount
        case grossProfit
        case paymentMethods
        case salespersonId
        case salesperson
        case soldBy
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        ref = try container.decodeIfPresent(String.self, forKey: .ref)
        status = try container.decode(SaleStatus.self, forKey: .status)
        location = try container.decode(String.self, forKey: .location)
        // Older servers only send the primary warehouse. Keep it first even
        // when the list is empty or contains only additional stock sources.
        let codes = try container.decodeIfPresent([String].self, forKey: .warehouseCodes) ?? []
        var seen = Set<String>()
        warehouseCodes = ([location] + codes).compactMap(\.nilIfBlank).filter { seen.insert($0).inserted }
        channel = try container.decodeIfPresent(String.self, forKey: .channel)
        customer = try container.decode(CustomerSummary.self, forKey: .customer)
        customerId = try container.decode(String.self, forKey: .customerId)
        subtotal = try container.decode(String.self, forKey: .subtotal)
        taxRate = try container.decode(String.self, forKey: .taxRate)
        fulfillment = try container.decodeIfPresent(SaleFulfillment.self, forKey: .fulfillment)
        taxAmount = try container.decode(String.self, forKey: .taxAmount)
        total = try container.decode(String.self, forKey: .total)
        surchargeTotal = try container.decodeIfPresent(String.self, forKey: .surchargeTotal)
        chargedTotal = try container.decodeIfPresent(String.self, forKey: .chargedTotal)
        createdAt = try container.decode(String.self, forKey: .createdAt)
        lines = try container.decode([SaleLine].self, forKey: .lines)
        invoice = try container.decodeIfPresent(SaleInvoice.self, forKey: .invoice)
        tireQty = try container.decode(Int.self, forKey: .tireQty)
        sampleDescription = try container.decodeIfPresent(String.self, forKey: .sampleDescription)
        extraLineCount = try container.decode(Int.self, forKey: .extraLineCount)
        grossProfit = try container.decodeIfPresent(String.self, forKey: .grossProfit)
        paymentMethods = try container.decodeIfPresent([String].self, forKey: .paymentMethods) ?? []
        salespersonId = try container.decodeIfPresent(String.self, forKey: .salespersonId)
        if let salesperson = try? container.decodeIfPresent(CustomerSalesperson.self, forKey: .salesperson) {
            self.salesperson = salesperson
        } else if let soldBy = try? container.decodeIfPresent(CustomerSalesperson.self, forKey: .soldBy) {
            self.salesperson = soldBy
        } else {
            self.salesperson = nil
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(ref, forKey: .ref)
        try container.encode(status, forKey: .status)
        try container.encode(location, forKey: .location)
        try container.encode(warehouseCodes, forKey: .warehouseCodes)
        try container.encodeIfPresent(channel, forKey: .channel)
        try container.encode(customer, forKey: .customer)
        try container.encode(customerId, forKey: .customerId)
        try container.encode(subtotal, forKey: .subtotal)
        try container.encode(taxRate, forKey: .taxRate)
        try container.encodeIfPresent(fulfillment, forKey: .fulfillment)
        try container.encode(taxAmount, forKey: .taxAmount)
        try container.encode(total, forKey: .total)
        try container.encodeIfPresent(surchargeTotal, forKey: .surchargeTotal)
        try container.encodeIfPresent(chargedTotal, forKey: .chargedTotal)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(lines, forKey: .lines)
        try container.encodeIfPresent(invoice, forKey: .invoice)
        try container.encode(tireQty, forKey: .tireQty)
        try container.encodeIfPresent(sampleDescription, forKey: .sampleDescription)
        try container.encode(extraLineCount, forKey: .extraLineCount)
        try container.encodeIfPresent(grossProfit, forKey: .grossProfit)
        try container.encode(paymentMethods, forKey: .paymentMethods)
        try container.encodeIfPresent(salespersonId, forKey: .salespersonId)
        try container.encodeIfPresent(salesperson, forKey: .salesperson)
    }
}

struct SalesSummary: Codable, Equatable {
    let count: Int
    let tireQty: Int
    let taxAmount: String
    let grossProfit: String?
    let total: String
    var chargedTotal: String? = nil
    var surchargeTotal: String? = nil
}

struct SalesListResponse: Codable, Equatable {
    let items: [SaleListItem]
    /// Null in light mode (`summary=false`), where the server skips the
    /// whole-set count.
    let total: Int?
    let page: Int
    let pageSize: Int
    /// Absent in light mode (`summary=false`), where the server skips the
    /// financial aggregates.
    let summary: SalesSummary?
}

struct BestSellerRow: Codable, Identifiable, Equatable {
    let id: String
    let sku: String
    let brand: String
    let model: String
    let size: String
    let category: String
    let position: String
    let qty: Int
    let saleCount: Int
    let revenue: String
    let grossProfit: String?
    let margin: Double?
    let lastSoldAt: String?
    let onHand: Int
}

struct BestSellersSummary: Codable, Equatable {
    let skuCount: Int
    let qty: Int
    let saleCount: Int
    let revenue: String
    let grossProfit: String?
}

struct BestSellersPeriod: Codable, Equatable {
    let months: Int?
    let from: String?
    let to: String
    let timezone: String
}

/// The warehouse a Best Sellers ranking is scoped to. Null in the response
/// identifies the combined all-warehouse view.
struct BestSellerWarehouse: Codable, Equatable {
    let code: String
    let name: String
}

struct BestSellersResponse: Codable, Equatable {
    let items: [BestSellerRow]
    let total: Int
    let page: Int
    let pageSize: Int
    let summary: BestSellersSummary
    let period: BestSellersPeriod
    /// Null identifies the combined all-warehouse view.
    let warehouse: BestSellerWarehouse?
}

struct CustomerSaleSummary: Codable, Identifiable, Equatable {
    let id: String
    let ref: String?
    let channel: String?
    let status: SaleStatus
    let subtotal: String
    let taxRate: String
    let taxAmount: String
    let total: String
    let createdAt: String
    let lines: [SaleLine]
}

struct CustomerDocument: Codable, Identifiable, Equatable {
    let id: String
    let kind: CustomerDocumentKind
    let filename: String
    let mimeType: String
    let sizeBytes: Int
    let note: String?
    let createdAt: String
}

struct Customer: Codable, Identifiable, Equatable {
    let id: String
    let ref: String?
    let name: String
    let tags: [String]?
    let company: String?
    let phone: String?
    let email: String?
    let address: String?
    let address2: String?
    let state: String?
    let county: String?
    let city: String?
    let postalCode: String?
    let notes: String?
    let taxExempt: Bool
    let taxExemptNumber: String?
    let taxExemptExpiresAt: String?
    let taxRateOverride: String?
    let accountEnabled: Bool
    let creditLimit: String?
    var priceLevel: PriceLevel? = nil
    var retailOnlinePaymentEnabled: Bool? = nil
    let priceTierId: String?
    let priceTier: PriceTier?
    let salespersonId: String?
    let salesperson: CustomerSalesperson?
    let sales: [CustomerSaleSummary]?
    var reviewedWarehouse: String? = nil
    var sharedIdentity: Bool? = nil
    let documents: [CustomerDocument]?
    let createdAt: String
}

struct NewCustomerInput: Codable {
    var name: String
    var company: String?
    var phone: String?
    var email: String?
    var address: String?
    var address2: String?
    var state: String?
    var county: String?
    var city: String?
    var postalCode: String?
    var notes: String?
    var taxExempt: Bool?
    var taxExemptNumber: String?
    var priceLevel: PriceLevel? = nil
    var taxExemptExpiresAt: String? = nil
    var salespersonId: String? = nil
    var expectedWarehouse: String? = nil
}

struct CustomerProfilePatch: Encodable {
    let name: String
    let company: String?
    let phone: String?
    let email: String?
    let address: String?
    let address2: String?
    let state: String?
    let county: String?
    let city: String?
    let postalCode: String?
    let notes: String?
    var expectedWarehouse: String? = nil
    var notesOnly = false

    private enum CodingKeys: String, CodingKey {
        case name
        case company
        case phone
        case email
        case address
        case address2
        case state
        case county
        case city
        case postalCode
        case notes, expectedWarehouse
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(expectedWarehouse, forKey: .expectedWarehouse)
        if notesOnly {
            try container.encodeNullable(notes, forKey: .notes)
            return
        }
        try container.encode(name, forKey: .name)
        try container.encodeNullable(company, forKey: .company)
        try container.encodeNullable(phone, forKey: .phone)
        try container.encodeNullable(email, forKey: .email)
        try container.encodeNullable(address, forKey: .address)
        try container.encodeNullable(address2, forKey: .address2)
        try container.encodeNullable(state, forKey: .state)
        try container.encodeNullable(county, forKey: .county)
        try container.encodeNullable(city, forKey: .city)
        try container.encodeNullable(postalCode, forKey: .postalCode)
        try container.encodeNullable(notes, forKey: .notes)
    }
}

struct ZipCandidate: Codable, Identifiable, Equatable {
    var id: String { "\(postalCode)-\(county)-\(city)" }

    let state: String
    let postalCode: String
    let city: String
    let county: String
    let primary: Bool
    let sharePct: Double
}

struct ZipLookupResult: Codable, Equatable {
    let state: String
    let postalCode: String
    let candidates: [ZipCandidate]
}

struct SalesTaxRate: Codable, Identifiable, Equatable {
    let id: String
    let state: String
    let county: String?
    let city: String?
    let postalCode: String?
    let rate: Double
    let source: String?

    private enum CodingKeys: String, CodingKey {
        case id
        case state
        case county
        case city
        case postalCode
        case rate
        case source
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        state = try container.decode(String.self, forKey: .state)
        county = try container.decodeIfPresent(String.self, forKey: .county)
        city = try container.decodeIfPresent(String.self, forKey: .city)
        postalCode = try container.decodeIfPresent(String.self, forKey: .postalCode)
        source = try container.decodeIfPresent(String.self, forKey: .source)

        if let numericRate = try? container.decode(Double.self, forKey: .rate) {
            rate = numericRate
        } else {
            let stringRate = try container.decode(String.self, forKey: .rate)
            rate = Double(stringRate) ?? 0
        }
    }
}

struct CustomerTagsPatch: Encodable {
    let tags: [String]
}

struct CustomerAccountPatch: Encodable {
    let accountEnabled: Bool
    let creditLimit: Double?

    private enum CodingKeys: String, CodingKey {
        case accountEnabled
        case creditLimit
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(accountEnabled, forKey: .accountEnabled)
        try container.encodeNullable(creditLimit, forKey: .creditLimit)
    }
}

struct CustomerPriceTierPatch: Encodable {
    let priceTierId: String?

    private enum CodingKeys: String, CodingKey {
        case priceTierId
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeNullable(priceTierId, forKey: .priceTierId)
    }
}

struct CustomerSalespersonPatch: Encodable {
    let salespersonId: String?

    private enum CodingKeys: String, CodingKey {
        case salespersonId
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeNullable(salespersonId, forKey: .salespersonId)
    }
}

struct PriceTier: Codable, Identifiable, Equatable {
    var customerCount: Int? = nil
    let id: String
    let name: String
    let percentOffRetail: String?
    let active: Bool
    let createdAt: String
    let updatedAt: String
}

struct CustomerSalesperson: Codable, Identifiable, Equatable {
    let id: String
    let fullName: String
    let status: EmployeeStatus?
}

struct CustomerAccount: Codable, Equatable {
    struct SummaryCustomer: Codable, Equatable {
        let id: String
        let name: String
        let company: String?
        let accountEnabled: Bool
        let creditLimit: Double?
    }

    struct OpenInvoice: Codable, Identifiable, Equatable {
        struct SaleRef: Codable, Equatable {
            let id: String
            let ref: String?
            let status: String
            let createdAt: String
        }

        let id: String
        let ref: String?
        let amountDue: String
        let paidTotal: String
        let balance: Double
        let sale: SaleRef
        let createdAt: String
    }

    let customer: SummaryCustomer
    let totalBalance: Double
    let openInvoices: [OpenInvoice]
}

struct CustomerUser: Codable, Identifiable, Equatable {
    let id: String
    let email: String
    let active: Bool
    let lastLoginAt: String?
    let lockedUntil: String?
    let createdAt: String
}

struct CustomerUserCreateInput: Encodable {
    let email: String
    let password: String
}

struct CustomerUserActiveInput: Encodable {
    let active: Bool
}

extension KeyedEncodingContainer {
    mutating func encodeNullable<T: Encodable>(_ value: T?, forKey key: Key) throws {
        if let value {
            try encode(value, forKey: key)
        } else {
            try encodeNil(forKey: key)
        }
    }
}

// MARK: - Customer relations

struct CustomerInteraction: Codable, Identifiable, Equatable {
    let id: String
    let customerId: String
    let type: InteractionType
    let summary: String
    let body: String?
    let occurredAt: String
    let createdById: String?
    let createdByName: String?
    let createdAt: String
}

struct CrmCustomerRef: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let company: String?
}

struct CustomerFollowUp: Codable, Identifiable, Equatable {
    let id: String
    let customerId: String
    let title: String
    let note: String?
    let dueAt: String
    let status: FollowUpStatus
    let assignedToId: String?
    let assignedToName: String?
    let createdById: String?
    let createdByName: String?
    let completedAt: String?
    let completedById: String?
    let completedByName: String?
    let createdAt: String
    let updatedAt: String
    let customer: CrmCustomerRef?
}

struct OutreachTemplate: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let subject: String
    let body: String
    let active: Bool
    let createdAt: String
    let updatedAt: String
}

struct RelationshipSummary: Codable, Equatable {
    let lastPurchaseAt: String?
    let lifetimeSpend: Double
    let saleCount: Int
    let openFollowUpCount: Int
    let lapsedDays: Int
    let atRisk: Bool
}

struct AtRiskCustomer: Codable, Identifiable, Equatable {
    let id: String
    let ref: String?
    let name: String
    let company: String?
    let email: String?
    let lastPurchaseAt: String?
    let lifetimeSpend: Double
    let saleCount: Int
}

struct AtRiskCustomersPage: Codable, Equatable {
    let items: [AtRiskCustomer]
    let total: Int
    let page: Int
    let pageSize: Int
    let lapsedDays: Int
}

struct AssignableUser: Codable, Identifiable, Equatable {
    let id: String
    let fullName: String
}

struct ServiceItem: Codable, Identifiable, Equatable {
    let id: String
    let code: String
    let name: String
    let price: String
    let defaultMinutes: Int
    let active: Bool
}

struct NewSaleLine: Codable, Equatable {
    var id: String? = nil
    var priceVersion: String? = nil
    let itemType: String
    let itemId: String
    let description: String
    let qty: Int
    let unitPrice: Double
    let discount: Double?
    var customerFetPerUnit: Decimal? = nil
}

struct SaleUpsertInput: Encodable {
    let customerId: String
    let taxRate: Double?
    let taxAmount: Double?
    let location: String?
    let fulfillment: SaleFulfillment
    let taxResolutionId: String?
    let overrideTaxRate: Bool
    let lines: [NewSaleLine]
    var deliveryAddress: SaleDestinationAddress?
    var deliveryFee: Double?
    var estimatedDeliveryAt: String?
    var manualTaxRateReason: String?
    var expectedUpdatedAt: String? = nil

    private enum CodingKeys: String, CodingKey {
        case expectedUpdatedAt, customerId, taxRate, taxAmount, location, fulfillment, taxResolutionId, overrideTaxRate, lines
        case deliveryAddress, deliveryFee, estimatedDeliveryAt, manualTaxRateReason
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(customerId, forKey: .customerId)
        try values.encodeIfPresent(expectedUpdatedAt, forKey: .expectedUpdatedAt)
        try values.encodeIfPresent(taxRate, forKey: .taxRate)
        try values.encodeIfPresent(taxAmount, forKey: .taxAmount)
        try values.encodeIfPresent(location, forKey: .location)
        try values.encode(fulfillment, forKey: .fulfillment)
        try values.encodeIfPresent(taxResolutionId, forKey: .taxResolutionId)
        if manualTaxRateReason == nil { try values.encode(overrideTaxRate, forKey: .overrideTaxRate) }
        try values.encode(lines, forKey: .lines)
        try values.encodeIfPresent(deliveryFee, forKey: .deliveryFee)
        if fulfillment != .pickup {
            try values.encodeIfPresent(deliveryAddress, forKey: .deliveryAddress)
            if deliveryAddress != nil {
                // A JSON null clears a previously scheduled date on a draft.
                try values.encode(estimatedDeliveryAt, forKey: .estimatedDeliveryAt)
            }
            try values.encodeIfPresent(manualTaxRateReason, forKey: .manualTaxRateReason)
        }
    }

    init(
        customerId: String,
        taxRate: Double?,
        taxAmount: Double?,
        location: String? = nil,
        fulfillment: SaleFulfillment = .delivery,
        taxResolutionId: String? = nil,
        overrideTaxRate: Bool = false,
        lines: [NewSaleLine]
    ) {
        self.customerId = customerId
        self.taxRate = taxRate
        self.taxAmount = taxAmount
        self.location = location
        self.fulfillment = fulfillment
        self.taxResolutionId = taxResolutionId
        self.overrideTaxRate = overrideTaxRate
        self.lines = lines
    }
}

struct CustomerTaxRateResponse: Codable, Equatable {
    struct Resolution: Codable, Equatable {
        let problemCode: String?
    }

    struct Automatic: Codable, Equatable {
        let status: String
        let resolutionId: String?
        let rate: Double?
        let code: String?
    }

    let rate: Double?
    let source: String
    let resolution: Resolution?
    let automatic: Automatic?
}

struct DashboardSummary: Codable, Equatable {
    struct Metric: Codable, Equatable {
        let revenue: Double
        let saleCount: Int
    }

    struct OpenAR: Codable, Equatable {
        let total: Double
        let invoiceCount: Int
    }

    struct LowStockSku: Codable, Identifiable, Equatable {
        let id: String
        let sku: String
        let brand: String
        let model: String
        let size: String
        let reorderPoint: Int
        let onHand: Int
    }

    struct TopSku: Codable, Identifiable, Equatable {
        let id: String
        let sku: String
        let brand: String
        let model: String
        let size: String
        let qty: Int
    }

    struct PurchaseContracts: Codable, Equatable {
        struct Sku: Codable, Identifiable, Equatable {
            let id: String
            let sku: String
            let brand: String
            let model: String
            let size: String
            let qty: Int
        }

        let contractCount: Int
        let totalQty: Int
        let skus: [Sku]
    }

    let today: Metric
    let month: Metric
    let openAR: OpenAR
    let paidInvoiceCount: Int
    let openQuotes: Int
    let lowStockCount: Int
    let lowStock: [LowStockSku]
    let topSkus: [TopSku]
    let mostOrderedSkus: [TopSku]
    let purchaseContracts: PurchaseContracts
    let followUpsDue: Int
    let atRiskCount: Int
}

struct GatewayStatus: Codable, Equatable {
    let enabled: Bool
    let provider: String
    let publishableKey: String?
    var canKeyIn: Bool? = nil
}

struct TerminalIntent: Codable, Equatable {
    let paymentIntentId: String
    let clientSecret: String?
    let balance: Double
    let surcharge: Double
    let amount: Double
    let readerId: String?
    let readerStatus: String?
}

struct CardPaymentIntent: Codable, Equatable {
    let paymentIntentId: String?
    let clientSecret: String?
    let balance: Double?
    let surcharge: Double?
    let amount: Double?

    private enum CodingKeys: String, CodingKey {
        case paymentIntentId
        case clientSecret
        case paymentIntent
        case balance
        case surcharge
        case amount
    }

    init(
        paymentIntentId: String?,
        clientSecret: String?,
        balance: Double?,
        surcharge: Double?,
        amount: Double?
    ) {
        self.paymentIntentId = paymentIntentId
        self.clientSecret = clientSecret
        self.balance = balance
        self.surcharge = surcharge
        self.amount = amount
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        paymentIntentId = try container.decodeIfPresent(String.self, forKey: .paymentIntentId)
        clientSecret = try container.decodeIfPresent(String.self, forKey: .clientSecret)
            ?? container.decodeIfPresent(String.self, forKey: .paymentIntent)
        balance = try container.decodeIfPresent(Double.self, forKey: .balance)
        surcharge = try container.decodeIfPresent(Double.self, forKey: .surcharge)
        amount = try container.decodeIfPresent(Double.self, forKey: .amount)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(paymentIntentId, forKey: .paymentIntentId)
        try container.encodeIfPresent(clientSecret, forKey: .clientSecret)
        try container.encodeIfPresent(balance, forKey: .balance)
        try container.encodeIfPresent(surcharge, forKey: .surcharge)
        try container.encodeIfPresent(amount, forKey: .amount)
    }
}

struct InvoicePayment: Codable, Identifiable, Equatable {
    struct Method: Codable, Equatable {
        let name: String
    }

    let id: String
    let externalId: String?
    let amount: String
    let status: String
    let createdAt: String?
    let reference: String?
    let note: String?
    let processor: String?
    let paymentMethod: Method?
    var plannedDepositDate: String? = nil
    var surchargeAmount: String? = nil
    var hasDepositedCheck: Bool? = nil
}

struct ReverseResult: Codable, Equatable {
    let approvalRequest: ApprovalRequestRef?
    var status: String? = nil
}

struct WorkOrderTask: Codable, Identifiable, Equatable {
    let id: String
    let description: String
    let done: Bool
    let doneAt: String?
}

struct WorkOrder: Codable, Identifiable, Equatable {
    struct SaleInfo: Codable, Identifiable, Equatable {
        struct Line: Codable, Identifiable, Equatable {
            let id: String
            let description: String
            let qty: Int
            let itemType: String
        }

        let id: String
        let ref: String?
        let total: String
        let customer: CustomerSummary
        let lines: [Line]
    }

    let id: String
    let status: WorkOrderStatus
    let bay: String?
    let notes: String?
    let createdAt: String
    let updatedAt: String
    let tasks: [WorkOrderTask]
    let sale: SaleInfo

    var hasVisibleWorkContent: Bool {
        status != "OPEN"
            || !tasks.isEmpty
            || bay?.nilIfBlank != nil
            || notes?.nilIfBlank != nil
    }
}

struct Returnable: Codable, Equatable {
    struct TaxBasis: Codable, Equatable {
        let subtotal, taxAmount, refundedSubtotal, refundedTax: Decimal
    }

    struct Line: Codable, Equatable {
        let saleLineId: String
        let skuId: String
        let description: String
        let unitPrice: Double
        let qtySold: Int
        let qtyAlreadyReturned: Int
        let qtyRemaining: Int
    }

    let saleId: String
    let saleRef: String?
    let saleStatus: String
    let taxRate: Double
    let originalPaymentMethodId: String?
    let originalPaymentMethodName: String?
    let lines: [Line]
    var customerId: String? = nil
    var remainingDeliveryFee: Double? = nil
    var taxBasis: TaxBasis? = nil
    var location: String? = nil
}

struct ReturnLine: Codable, Identifiable, Equatable {
    struct Sku: Codable, Equatable { let sku: String }
    struct SourceLine: Codable, Equatable { let description: String }

    let id: String
    let saleLineId: String
    let skuId: String
    let qty: Int
    let unitRefund: String
    let inventoryDisposition: InventoryDisposition
    let saleLine: SourceLine?
    let sku: Sku?
}

struct ReturnRecord: Codable, Identifiable, Equatable {
    struct SaleInfo: Codable, Identifiable, Equatable {
        let id: String
        let ref: String?
        let customer: CustomerSummary?
    }

    struct ReplacementLine: Codable, Identifiable, Equatable {
        let id, sku, description, unitPrice: String
        let qty: Int
        var priceSource: String?
        var proposedUnitPrice: String?
    }

    struct SupplierInfo: Codable, Equatable { let id, name: String }

    struct ReplacementSale: Codable, Identifiable, Equatable {
        let id: String
        let ref: String?
        let total: String
        let status: String
        var lines: [ReplacementLine]? = nil
    }

    let id: String
    let ref: String?
    let saleId: String
    let type: ReturnType
    let status: ReturnStatus
    let location: String
    let reason: String?
    let notes: String?
    let restockingFee: String
    let refundSubtotal: String
    let refundTax: String
    let refundTotal: String
    let refundMethod: RefundMethod
    let paymentMethod: InvoicePayment.Method?
    let postedAt: String?
    let voidedAt: String?
    let createdAt: String
    let sale: SaleInfo?
    let replacementSale: ReplacementSale?
    let lines: [ReturnLine]
    var deliveryFeeRefund: String? = nil
    var pendingApproval: Bool? = nil
    var draftBlock: String? = nil
    var unknownPrices: [ReplacementLine]? = nil
    var warrantyDisposition: WarrantyDisposition? = nil
    var supplier: SupplierInfo? = nil
    var supplierId: String? = nil
}

struct ReturnReplacementSku: Codable, Identifiable, Equatable {
    let id, sku, brand, model, size, position, priceRetail: String
    let available: Int
}

struct ExchangePriceRequest: Encodable, Equatable {
    let saleId: String
    let skuIds: [String]
}

struct ExchangePricePreview: Decodable {
    struct Price: Decodable { let skuId, unitPrice: String }
    let enabled: Bool
    let prices: [Price]
}

struct RebuildReturnInput: Encodable, Equatable {
    struct Decision: Encodable, Equatable {
        let lineId: String
        let unitPrice: Double
        let keep: Bool
    }
    let reviewedPrices: [Decision]
}

struct ReturnLineInput: Codable, Equatable {
    let saleLineId: String
    let qty: Int
    let inventoryDisposition: InventoryDisposition?
}

struct ReplacementLineInput: Codable, Equatable {
    let skuId: String
    let qty: Int
    let unitPrice: Double?
}

struct CreateReturnInput: Codable, Equatable {
    let type: ReturnType
    let reason: String?
    let restockingFee: Double?
    let refundMethod: RefundMethod
    let paymentMethodId: String?
    let notes: String?
    let lines: [ReturnLineInput]
    let replacementLines: [ReplacementLineInput]?
    let warrantyDisposition: WarrantyDisposition?
    let supplierId: String?
    var deliveryFeeRefund: Double? = nil
}

struct PostReturnInput: Codable, Equatable {
    struct NetPayment: Codable, Equatable {
        let paymentMethodId: String
        let amount: Double
        let reference: String?
        let note: String?
        var plannedDepositDate: String? = nil
        var expectedFeeRate: Double? = nil
    }

    struct NetRefund: Codable, Equatable {
        let paymentMethodId: String
        let reference: String?
        let note: String?
    }

    let netPayment: NetPayment?
    let netRefund: NetRefund?
}

struct Supplier: Codable, Identifiable, Equatable {
    struct Counts: Codable, Equatable {
        let containers: Int
        var purchaseOrders: Int? = nil
    }

    let id: String
    let name: String
    let contactName: String?
    let phone: String?
    let email: String?
    let country: String?
    let address: String?
    let currency: String?
    let defaultDDP: Bool?
    let notes: String?
    let createdAt: String?
    let updatedAt: String?
    let count: Counts?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case contactName
        case phone
        case email
        case country
        case address
        case currency
        case defaultDDP
        case notes
        case createdAt
        case updatedAt
        case count = "_count"
    }
}

struct ReceivableCustomer: Codable, Equatable {
    let customer: CustomerSummary
    let openBalance: Double
    let openCount: Int
    let oldestAt: String
    let ageDays: Int
}

struct PayableVendor: Codable, Equatable {
    let vendor: String?
    let vendorId: String?
    let vendorKey: String
    let totalDue: Double
    let count: Int
    let oldestAt: String
    let ageDays: Int
}

struct ReceivableCustomerDetail: Codable, Equatable {
    struct Customer: Codable, Identifiable, Equatable {
        let id: String
        let name: String
        let company: String?
        let phone: String?
        let email: String?
    }

    struct OpenInvoice: Codable, Identifiable, Equatable {
        struct SaleRef: Codable, Equatable {
            let id: String
            let ref: String?
            let status: String
            var location: String? = nil
        }

        let id: String
        let ref: String?
        let amountDue: Double
        let paidTotal: Double
        let balance: Double
        let createdAt: String
        let ageDays: Int
        let sale: SaleRef
    }

    let customer: Customer
    let totalBalance: Double
    let openInvoices: [OpenInvoice]
    var storeCredit: Double? = nil
    var storeCreditByLocation: [String: Double]? = nil
}

struct PayableVendorDetail: Codable, Equatable {
    struct Item: Codable, Identifiable, Equatable {
        struct ContainerRef: Codable, Equatable {
            struct SupplierRef: Codable, Equatable {
                let id: String
                let name: String
            }

            let id: String
            let ref: String?
            let supplier: SupplierRef
            var location: String? = nil
        }

        struct TransferRef: Codable, Equatable {
            let id: String
            let ref: String?
            let status: StockTransferStatus
            let fromLocation: String
            let toLocation: String
        }

        let id: String
        let category: String
        let amount: Double
        let amountPaid: Double
        let remaining: Double
        var committed: Double? = nil
        var available: Double? = nil
        var availableForDirectPayment: Double {
            max(0, available ?? ((remaining - (committed ?? 0)) * 100).rounded() / 100)
        }
        let description: String?
        let reference: String?
        let createdAt: String
        let ageDays: Int
        let container: ContainerRef?
        let transfer: TransferRef?
    }

    let vendor: String?
    let vendorId: String?
    let vendorKey: String
    let totalDue: Double
    let items: [Item]
}

// Numbered settlement documents: AR receipts (rc-...) and AP supplier payments (pmt-...).
struct CustomerReceipt: Codable, Identifiable, Equatable {
    let id: String
    let ref: String
    let customer: CustomerSummary?
    let paymentMethod: String?
    let total: Double
    let surchargeTotal: Double
    let reference: String?
    let status: String
    let lineCount: Int
    let createdAt: String
}

struct CustomerReceiptDetail: Codable, Identifiable, Equatable {
    struct Line: Codable, Identifiable, Equatable {
        let id: String
        let invoiceId: String
        let invoiceRef: String?
        let paymentMethod: String?
        let amount: Double
        let surchargeAmount: Double
        var plannedDepositDate: String? = nil
        var overpaymentAmount: Double? = nil
    }

    let id: String
    let ref: String
    let customer: CustomerSummary?
    let paymentMethod: String?
    let total: Double
    let reference: String?
    let status: String
    let note: String?
    let reversedAt: String?
    let lines: [Line]

    /// Only report credit confirmed by the posted receipt's payment rows.
    /// Older servers can omit the field; missing data must remain unknown.
    var createdStoreCredit: Double? {
        guard status == "POSTED", !lines.isEmpty else { return nil }
        var total = 0.0
        for line in lines {
            guard let amount = line.overpaymentAmount, amount.isFinite, amount >= 0 else { return nil }
            total += amount
        }
        return (total * 100).rounded() / 100
    }
}

struct SupplierPayment: Codable, Identifiable, Equatable {
    let id: String
    let ref: String
    let vendor: String?
    let vendorKey: String
    let total: Double
    let reference: String?
    let status: String
    let lineCount: Int
    let paidAt: String
    let createdAt: String
}

struct SupplierPaymentDetail: Codable, Identifiable, Equatable {
    struct FundingAccount: Codable, Equatable {
        let id: String
        let code: String
        let name: String
    }

    struct Line: Codable, Identifiable, Equatable {
        struct ContainerRef: Codable, Equatable {
            let id: String
            let ref: String?
        }

        struct TransferRef: Codable, Equatable {
            let id: String
            let ref: String?
        }

        let id: String
        let costId: String
        let category: String
        let description: String?
        let container: ContainerRef?
        let transfer: TransferRef?
        let amount: Double
    }

    let id: String
    let ref: String
    let vendor: String?
    let total: Double
    let reference: String?
    let status: String
    let note: String?
    let reversedAt: String?
    let fundingAccount: FundingAccount?
    let lines: [Line]
}

/// Result of the AR/AP settlement endpoints: either a posted document ref or a queued approval.
struct SettlementResult: Codable, Equatable {
    let ref: String?
    let approvalRequest: ApprovalRequestRef?
    var receiptId: String? = nil
}

struct ReceivablePaymentConfirmation: Equatable {
    let result: SettlementResult
    let createdStoreCredit: Double?
}

struct VendorCounts: Codable, Equatable {
    let costs: Int
    let expenses: Int
    let refunds: Int
}

struct Vendor: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let category: VendorCategory?
    let contactName: String?
    let phone: String?
    let email: String?
    let address: String?
    let notes: String?
    let active: Bool
    let counts: VendorCounts?
    let createdAt: String
    let updatedAt: String
}

struct VendorSpendSummary: Codable, Equatable {
    let openAP: Double
    let paidOut: Double
    let refunds: Double
    let netSpend: Double
}

struct VendorContainerRef: Codable, Identifiable, Equatable {
    let id: String
    let ref: String?
    var reference: String? = nil
}

struct VendorRecentCost: Codable, Identifiable, Equatable {
    var reference: String? = nil
    let id: String
    let category: String
    let status: String
    let amount: Double
    let amountPaid: Double
    let description: String?
    let container: VendorContainerRef?
    let createdAt: String
}

struct VendorRecentExpense: Codable, Identifiable, Equatable {
    let id: String
    let amount: Double
    let expenseCode: String
    let paidFromCode: String
    let reference: String?
    let reversedAt: String?
    let date: String
}

struct VendorRefundRecord: Codable, Identifiable, Equatable {
    let id: String
    let ref: String
    let amount: Double
    let depositToCode: String
    let creditCode: String
    let reference: String?
    let reversedAt: String?
    let date: String
}

struct VendorDetail: Codable, Identifiable, Equatable {
    struct SupplierInfo: Codable, Equatable {
        let id: String
        let name: String
    }

    var supplier: SupplierInfo? = nil
    let id: String
    let name: String
    let category: VendorCategory?
    let contactName: String?
    let phone: String?
    let email: String?
    let address: String?
    let notes: String?
    let active: Bool
    let counts: VendorCounts?
    let createdAt: String
    let updatedAt: String
    let summary: VendorSpendSummary
}

/// Aggregates returned by `GET /api/suppliers/:id` (PR #407).
struct SupplierSummary: Codable, Equatable {
    let supplierOpenAP: Double
    let supplierBilled: Double
    let supplierPaid: Double
    let otherOpenAP: Double
    let otherBilled: Double
    let otherPaid: Double
    let landedValue: Double
    let tiresReceived: Int
    let containerCount: Int
    var purchaseOrderCount: Int? = nil
    var unlinkedContainerCount: Int? = nil
    let openContainerCount: Int
    let receivedContainerCount: Int
    let firstOrderAt: String?
    let lastOrderAt: String?
}

struct SupplierDetail: Codable, Identifiable, Equatable {
    struct PayeeVendor: Codable, Identifiable, Equatable {
        let id: String
        let name: String
        let active: Bool
    }

    let id: String
    let name: String
    let contactName: String?
    let phone: String?
    let email: String?
    let country: String?
    let address: String?
    let currency: String?
    let defaultDDP: Bool?
    let notes: String?
    let createdAt: String?
    let updatedAt: String?
    let payeeVendor: PayeeVendor?
    let summary: SupplierSummary
}

/// Row from `GET /api/suppliers/:id/containers`.
struct SupplierContainerRow: Codable, Identifiable, Equatable {
    struct Counts: Codable, Equatable {
        let lines: Int
        let costs: Int
    }

    let id: String
    let ref: String?
    let reference: String?
    var purchaseOrderId: String? = nil
    var purchaseOrder: PurchaseOrderReference? = nil
    let status: ContainerStatus
    let bolNumber: String?
    let location: String
    let isDDP: Bool
    let orderedAt: String?
    let etaAt: String?
    let arrivedAt: String?
    let receivedAt: String?
    let createdAt: String
    let tireQty: Int
    var costs: [PurchasePaymentCost]? = nil
    let count: Counts?

    enum CodingKeys: String, CodingKey {
        case id
        case ref
        case reference
        case purchaseOrderId
        case purchaseOrder
        case status
        case bolNumber
        case location
        case isDDP
        case orderedAt
        case etaAt
        case arrivedAt
        case receivedAt
        case createdAt
        case costs
        case tireQty
        case count = "_count"
    }
}

/// Row from `GET /api/suppliers/:id/costs`.
struct SupplierCostRow: Codable, Identifiable, Equatable {
    struct ContainerRef: Codable, Identifiable, Equatable {
        let id: String
        let ref: String?
    }

    let id: String
    let category: String
    let status: ContainerCostStatus
    let description: String?
    let amount: Double
    let amountPaid: Double
    let vendor: String?
    let vendorId: String?
    let occurredAt: String?
    let dueAt: String?
    let paidAt: String?
    let reference: String?
    let createdAt: String
    let container: ContainerRef?
}

/// Row from `GET /api/suppliers/:id/payments`.
struct SupplierPaymentRow: Codable, Identifiable, Equatable {
    struct FundingAccount: Codable, Equatable {
        let code: String
        let name: String
    }

    struct Line: Codable, Identifiable, Equatable {
        struct CostRef: Codable, Equatable {
            let id: String
            let category: String
            let container: SupplierCostRow.ContainerRef?
        }

        let id: String
        let amount: Double
        let containerCost: CostRef
    }

    let id: String
    let ref: String
    let vendor: String?
    let total: Double
    let appliedToSupplier: Double
    let status: String
    let reference: String?
    let paidBy: String?
    let paidAt: String
    var createdAt: String?
    let fundingAccount: FundingAccount?
    let lines: [Line]
}

/// Row from `GET /api/suppliers/:id/returns`.
struct SupplierReturnRow: Codable, Identifiable, Equatable {
    struct SaleRef: Codable, Equatable {
        let id: String
        let ref: String?
    }

    struct Counts: Codable, Equatable {
        let lines: Int
    }

    let id: String
    let ref: String?
    let type: ReturnType
    let status: ReturnStatus
    let refundTotal: Double
    let warrantyDisposition: String?
    let createdAt: String
    let postedAt: String?
    let sale: SaleRef
    let count: Counts?

    enum CodingKeys: String, CodingKey {
        case id
        case ref
        case type
        case status
        case refundTotal
        case warrantyDisposition
        case createdAt
        case postedAt
        case sale
        case count = "_count"
    }
}

struct VendorRefundResult: Codable, Identifiable, Equatable {
    let id: String
    let ref: String
    let vendorId: String?
    let amount: Double
    let depositToCode: String
    let creditCode: String
    let date: String
}

struct CountLines: Codable, Equatable {
    let lines: Int
}

struct InventoryCountListItem: Codable, Identifiable, Equatable {
    let id: String
    let ref: String?
    let status: InventoryCountStatus
    let scopeCategory: TireCategory?
    let scopePosition: TirePosition?
    let location: String
    let notes: String?
    let costVariance: String?
    let postedAt: String?
    let voidedAt: String?
    let createdAt: String
    let count: CountLines

    enum CodingKeys: String, CodingKey {
        case id
        case ref
        case status
        case scopeCategory
        case scopePosition
        case location
        case notes
        case costVariance
        case postedAt
        case voidedAt
        case createdAt
        case count = "_count"
    }
}

struct InventoryCountLine: Codable, Identifiable, Equatable {
    struct Sku: Codable, Identifiable, Equatable {
        let id: String
        let sku: String
        let brand: String
        let model: String
        let size: String
        let category: TireCategory
        let position: TirePosition
    }

    let id: String
    let countId: String
    let skuId: String
    let expectedQty: Int
    let unitCost: String?
    let countExpr: String?
    let countedQty: Int?
    let sku: Sku
    var entryVersion: Int? = nil
    var bookRevision: Int? = nil
    var needsRecount: Bool? = nil
    var recountRevision: Int? = nil
}

struct InventoryCountDetail: Codable, Identifiable, Equatable {
    let id: String
    let ref: String?
    let status: InventoryCountStatus
    let scopeCategory: TireCategory?
    let scopePosition: TirePosition?
    let location: String
    let notes: String?
    let costVariance: String?
    let postedAt: String?
    let voidedAt: String?
    let createdAt: String
    let count: CountLines
    let lines: [InventoryCountLine]
    var pendingApproval: Bool? = nil
    var sheetRevision: Int? = nil

    enum CodingKeys: String, CodingKey {
        case id
        case ref
        case status
        case scopeCategory
        case scopePosition
        case location
        case notes
        case costVariance
        case postedAt
        case voidedAt
        case createdAt
        case count = "_count"
        case lines
        case pendingApproval, sheetRevision
    }
}

struct ContainerLine: Codable, Identifiable, Equatable {
    struct Sku: Codable, Identifiable, Equatable {
        let id: String
        let sku: String
        let brand: String
        let model: String
        let size: String
        let category: String
        let position: String
        let priceCost: String?
        let fetPerUnit: String?
    }

    let id: String
    let skuId: String
    let qty: Int
    let unitCost: String
    let fetPerUnit: String
    let landedUnitCost: String?
    let landedTotal: String?
    let prevPriceCost: String?
    let sku: Sku
    var fetQuoteBasis, fetResponsibility, fetReason, fetEvidence, fetAttachmentId: String?
    var fetConfirmedAt, fetConfirmedBy: String?
    struct BookedReceipt: Codable, Equatable {
        let qty: Int
        let landed, supplierGoods, deferred: Double
    }
    var bookedReceipt: BookedReceipt? = nil
    var feeWeightUnitCost: String? = nil
    var contractLineId: String? = nil
    var contractPlanId: String? = nil
    var actualReceivedQty: Int? = nil
}

struct ContainerAttachment: Codable, Identifiable, Equatable {
    let id: String
    let containerId: String
    let kind: ContainerAttachmentKind
    let filename: String
    let mimeType: String
    let sizeBytes: Int
    let note: String?
    let uploadedById: String?
    let createdAt: String
}

struct ContainerCost: Codable, Identifiable, Equatable {
    let id: String
    let containerId: String
    let category: ContainerCostCategory
    let status: ContainerCostStatus
    let description: String?
    let amount: String
    let amountPaid: String
    let vendor: String?
    let vendorId: String?
    let occurredAt: String?
    let dueAt: String?
    let paidAt: String?
    let reference: String?
    let attachmentId: String?
    let attachment: ContainerAttachment?
    let createdAt: String
    struct OpeningReview: Codable, Equatable { let evidence, reviewedAt: String }
    var openingCostReviewable: Bool?
    var openingCostReview: OpeningReview?
    var costTreatment, allocationMethod: String?
    var cleanupVersion, requestId: String?

    var isEditableBill: Bool {
        status != "VOID" && requestId == nil && costTreatment == nil
    }
}

struct ContainerCostCleanupResult: Decodable {
    let ok: Bool
    let outcome: String?
}

struct ContainerListItem: Codable, Identifiable, Equatable {
    struct SupplierInfo: Codable, Identifiable, Equatable {
        let id: String
        let name: String
        let country: String?
    }

    struct Counts: Codable, Equatable {
        let lines: Int
        let costs: Int
        let attachments: Int?
    }

    let id: String
    let ref: String?
    let reference: String?
    let bolNumber: String?
    let supplier: SupplierInfo
    var purchaseOrderId: String? = nil
    var purchaseOrder: PurchaseOrderReference? = nil
    let status: ContainerStatus
    let isDDP: Bool
    let location: String
    let costSpread: String
    let orderedAt: String?
    let etaAt: String?
    let arrivedAt: String?
    let receivedAt: String?
    let notes: String?
    let costs: [ContainerCost]
    let totalTires: Int?
    let createdAt: String
    let count: Counts?
    var execution, logistics: ContainerLogistics?
    var updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case ref
        case reference
        case bolNumber
        case supplier
        case purchaseOrderId
        case purchaseOrder
        case status
        case isDDP
        case location
        case costSpread
        case orderedAt
        case etaAt
        case arrivedAt
        case receivedAt
        case notes
        case costs
        case totalTires
        case createdAt, updatedAt, execution, logistics
        case count = "_count"
    }
}

struct Container: Codable, Identifiable, Equatable {
    struct SupplierInfo: Codable, Identifiable, Equatable {
        let id: String
        let name: String
        let country: String?
    }

    struct Counts: Codable, Equatable {
        let lines: Int
        let costs: Int
        let attachments: Int?
    }

    let id: String
    let ref: String?
    let reference: String?
    let bolNumber: String?
    let supplierId: String?
    let supplier: SupplierInfo
    var purchaseOrderId: String? = nil
    var purchaseOrder: PurchaseOrderReference? = nil
    let status: ContainerStatus
    let isDDP: Bool
    let location: String
    let costSpread: CostSpreadMethod
    let orderedAt: String?
    let etaAt: String?
    let arrivedAt: String?
    /// Due date stamped onto the supplier balance bill generated at receive.
    let balanceDueAt: String?
    let receivedAt: String?
    let notes: String?
    let lines: [ContainerLine]
    let costs: [ContainerCost]
    let attachments: [ContainerAttachment]?
    let createdAt: String
    let updatedAt: String?
    let count: Counts?
    var logistics: ContainerLogistics?
    var cancellation: ContainerCancellation?
    var bookingNumber, containerNumber, expectedDepartureDate, expectedWarehouseArrivalDate: String?
    var portEtaConfirmed, actualPortArrivalConfirmed: Bool?
    var warehouseSaleableDate, warehouseSaleableEvidence: String?
    var warehouseSaleableVersion: Int?
    var warehouseSaleableConfirmed: Bool?

    enum CodingKeys: String, CodingKey {
        case id
        case ref
        case reference
        case bolNumber
        case supplierId
        case supplier
        case purchaseOrderId
        case purchaseOrder
        case status
        case isDDP
        case location
        case costSpread
        case orderedAt
        case etaAt
        case arrivedAt
        case balanceDueAt
        case receivedAt
        case notes
        case lines
        case costs
        case attachments
        case createdAt, logistics, cancellation
        case updatedAt
        case bookingNumber, containerNumber, expectedDepartureDate, expectedWarehouseArrivalDate
        case warehouseSaleableVersion, warehouseSaleableDate, warehouseSaleableConfirmed, warehouseSaleableEvidence
        case portEtaConfirmed, actualPortArrivalConfirmed
        case count = "_count"
    }
}

struct IncomingInventoryLine: Codable, Identifiable, Equatable {
    struct Sku: Codable, Identifiable, Equatable {
        let id: String
        let sku: String
        let brand: String
        let model: String
        let size: String
    }

    struct ContainerInfo: Codable, Identifiable, Equatable {
        struct Supplier: Codable, Identifiable, Equatable {
            let id: String
            let name: String
        }

        let id: String
        let ref: String?
        let reference: String?
        let status: ContainerStatus
        let etaAt: String?
        let location: String
        let supplier: Supplier
        var purchaseOrder: PurchaseOrderReference? = nil
    }

    let id: String
    let qty: Int
    let sku: Sku
    let container: ContainerInfo
}

struct IncomingInventoryCombined: Codable, Identifiable, Equatable {
    struct Sku: Codable, Identifiable, Equatable {
        let id: String
        let sku: String
        let brand: String
        let model: String
        let size: String
    }

    let sku: Sku
    let totalQty: Int
    let purchaseOrderCount: Int
    var distinctPurchaseOrderCount: Int? = nil
    var containerCount: Int? = nil
    let orderedQty: Int
    let inTransitQty: Int
    let arrivedQty: Int

    var id: String { sku.id }
}

struct Account: Codable, Identifiable, Equatable {
    let id: String
    let code: String
    let name: String
    let type: AccountType
    let balance: Double
    var warehouseId: String? = nil
    var warehouseAccess: [LedgerSite]? = nil
    var cashReadOnly: Bool? = nil
}

struct JournalLine: Codable, Identifiable, Equatable {
    struct AccountInfo: Codable, Equatable {
        let code: String
        let name: String
    }

    let id: String
    let debit: String
    let credit: String
    let account: AccountInfo
    struct Site: Codable, Equatable { let code: String }
    var warehouse: Site? = nil
}

struct JournalEntry: Codable, Identifiable, Equatable {
    let id: String
    let date: String
    let memo: String?
    let refType: String?
    let refId: String?
    let lines: [JournalLine]
    var saleId: String? = nil
}

struct Pnl: Codable, Equatable {
    struct Line: Codable, Equatable {
        let code: String
        let name: String
        let total: Double
    }

    let from: String
    let to: String
    let revenue: [Line]
    let revenueTotal: Double
    let expenses: [Line]
    let expensesTotal: Double
    let netIncome: Double
}

struct CashAccount: Codable, Identifiable, Equatable {
    let id: String
    let code: String
    let name: String
    let type: String
    let balance: Double
    var warehouseId: String? = nil
    var warehouseCode: String? = nil
    var sourceCode: String? = nil
    var warehouseAccess: [LedgerSite]? = nil
    var cashReadOnly: Bool? = nil
    var mainCash: Bool? = nil
    var sharedSites: [LedgerSite]? = nil
    var canFundPayouts: Bool? = nil
}

struct ExpenseAccount: Codable, Identifiable, Equatable {
    let id: String
    let code: String
    let name: String
}

// MARK: - Payment applications

typealias PaymentApplicationStatus = String
typealias PaymentApplicationPurpose = String
typealias PaymentApplicationAttachmentKind = String

struct VendorBankAccount: Codable, Identifiable, Equatable {
    let id: String
    let vendorId: String
    let label: String?
    let beneficiaryName: String
    let bankName: String
    let accountLast4: String
    let accountMasked: String
    let accountNumber: String?
    let bankCountry: String?
    let currency: String
    let routingNumber: String?
    let swift: String?
    let bankAddress: String?
    let intermediaryBankName: String?
    let intermediarySwift: String?
    let intermediaryAccountMasked: String?
    let intermediaryAccount: String?
    let financeContactName: String?
    let financeContactEmail: String?
    let isDefault: Bool
    let active: Bool
    let note: String?
    let createdAt: String
    let updatedAt: String
}

struct PaymentApplicationBankOption: Codable, Identifiable, Equatable {
    let id: String
    let label: String?
    let beneficiaryName: String
    let bankName: String
    let accountLast4: String
    let accountMasked: String
    let currency: String
    let isDefault: Bool
}

struct PaymentApplicationRow: Codable, Identifiable, Equatable {
    let id: String
    let ref: String
    let status: PaymentApplicationStatus
    let vendor: String
    let vendorId: String
    let currency: String
    let purpose: PaymentApplicationPurpose
    let requestedAt: String
    let plannedPayAt: String?
    let totalAmount: Double
    let paidAmount: Double
    let requestedBy: String
    let approvedBy: String?
    let decidedAt: String?
    let lineCount: Int
    let attachmentCount: Int
}

struct PaymentApplicationOpenBill: Codable, Identifiable, Equatable {
    let id: String
    let vendor: String?
    let vendorId: String?
    let category: String
    let description: String?
    let reference: String?
    let poReference: String?
    var purchaseOrderRef: String? = nil
    let amount: Double
    let amountPaid: Double
    let committed: Double
    let applicable: Double
    let occurredAt: String
    let dueAt: String?
    let createdAt: String
}

struct PaymentApplicationOpenBillVendor: Codable, Identifiable, Equatable {
    let vendorId: String
    let vendor: String?
    let billCount: Int
    let applicable: Double

    var id: String { vendorId }
}

struct PaymentApplicationPerson: Codable, Identifiable, Equatable {
    let id: String
    let fullName: String
}

struct PaymentApplicationVendorRef: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let email: String?
}

struct PaymentApplicationBankSnapshot: Codable, Equatable {
    let accountId: String?
    let snapshotAt: String?
    let beneficiaryName: String?
    let bankName: String?
    let accountLast4: String?
    let accountMasked: String?
    let accountNumber: String?
    let bankCountry: String?
    let routingNumber: String?
    let swift: String?
    let bankAddress: String?
    let intermediary: String?
    let intermediaryAccountLast4: String?
    let intermediaryAccountMasked: String?
    let intermediaryAccount: String?
    let financeEmail: String?
}

struct PaymentApplicationLine: Codable, Identifiable, Equatable {
    struct Source: Codable, Identifiable, Equatable {
        let id: String
        let ref: String?
        var location: String? = nil
        var toLocation: String? = nil
    }

    struct Cost: Codable, Equatable {
        let amount: Double
        let amountPaid: Double
        let status: String
        let description: String?
        let reference: String?
        let container: Source?
        let transfer: Source?
        var createdAt: String? = nil
    }

    let id: String
    let containerCostId: String
    let amount: Double
    let paidAmount: Double
    let billAmount: Double
    let category: String
    let companyRef: String?
    let poReference: String?
    var purchaseOrderRef: String? = nil
    let vendorRef: String?
    let description: String?
    let note: String?
    let cost: Cost
}

struct PaymentApplicationApproval: Codable, Identifiable, Equatable {
    let id: String
    let round: Int
    let decision: String
    let comment: String?
    let amountAtDecision: Double
    let decidedBy: String
    let decidedAt: String
}

struct PaymentApplicationAttachment: Codable, Identifiable, Equatable {
    let id: String
    let kind: PaymentApplicationAttachmentKind
    let filename: String
    let mimeType: String
    let sizeBytes: Int
    let note: String?
    let supplierPaymentId: String?
    let sourceContainerAttachmentId: String?
    var sourcePurchaseOrderAttachmentId: String? = nil
    let createdAt: String
}

struct PaymentApplicationEmailAttachment: Codable, Identifiable, Equatable {
    let id: String
    let attachmentId: String?
    let kind: PaymentApplicationAttachmentKind
    let filename: String
    let mimeType: String
    let sizeBytes: Int
    let sha256: String
}

struct PaymentApplicationEmail: Codable, Identifiable, Equatable {
    let id: String
    let toAddress: String
    let ccAddresses: String?
    let subject: String
    let bodyPreview: String
    let variant: String
    let attachmentFilename: String
    let attachmentSha256: String
    let extraAttachments: [PaymentApplicationEmailAttachment]?
    let docStatusAtSend: String
    let paidAmountAtSend: Double
    let status: String
    let errorMessage: String?
    let messageId: String?
    let sentAt: String
}

struct PaymentApplicationSupplierPayment: Codable, Identifiable, Equatable {
    struct FundingAccount: Codable, Identifiable, Equatable {
        let id: String?
        let code: String
        let name: String
    }

    let id: String?
    let ref: String
    let total: Double
    let paidAt: String
    let method: String?
    let reference: String?
    let status: String?
    let fundingAccount: FundingAccount?

    var stableID: String { id ?? ref }
}

struct PaymentApplicationDetail: Codable, Identifiable, Equatable {
    let id: String
    let ref: String
    let status: PaymentApplicationStatus
    let vendor: PaymentApplicationVendorRef
    let vendorKey: String
    let payerName: String
    let currency: String
    let purpose: PaymentApplicationPurpose
    let requestedAt: String
    let plannedPayAt: String?
    let note: String?
    let totalAmount: Double
    let paidAmount: Double
    let remaining: Double
    let requestedBy: PaymentApplicationPerson
    let submittedAt: String?
    let approvedBy: PaymentApplicationPerson?
    let decidedAt: String?
    let decisionNote: String?
    let remainingCancelledAt: String?
    let remainingCancelledBy: PaymentApplicationPerson?
    let voidedAt: String?
    let voidedBy: PaymentApplicationPerson?
    let bank: PaymentApplicationBankSnapshot
    let lines: [PaymentApplicationLine]
    let approvals: [PaymentApplicationApproval]
    let attachments: [PaymentApplicationAttachment]
    let emails: [PaymentApplicationEmail]
    let supplierPayments: [PaymentApplicationSupplierPayment]?
}

struct PaymentFundingAccount: Codable, Identifiable, Equatable {
    let id: String
    let code: String
    let name: String
    let type: String?
    var warehouseId: String? = nil
    var warehouseCode: String? = nil
    var payoutSites: [String]? = nil
}

struct PaymentApplicationEmailDocument: Codable, Identifiable, Equatable {
    let id: String
    let kind: PaymentApplicationAttachmentKind
    let filename: String
    let mimeType: String
    let sizeBytes: Int
    let note: String?
    let createdAt: String
}

struct PaymentApplicationEmailPreview: Codable, Equatable {
    let to: String
    let cc: String?
    let variant: String
    let subject: String
    let body: String
    let filename: String
    let status: String
    let amount: Double
    let currency: String
    let documents: [PaymentApplicationEmailDocument]?
    let documentsTruncated: Bool?
    let maxAttachments: Int?
    let maxAttachmentBytes: Int?
}

struct PaymentApplicationEmailResult: Codable, Equatable {
    let id: String
    let toAddress: String
    let subject: String
    let status: String
    let messageId: String?
    let sentAt: String
    let warning: String?
}

struct CashTransfer: Codable, Identifiable, Equatable {
    struct Counts: Codable, Equatable {
        let depositChecks: Int
    }

    let id: String
    let ref: String
    let fromAccount: JournalLine.AccountInfo
    let toAccount: JournalLine.AccountInfo
    let amount: String
    let fee: String
    let note: String?
    let reference: String?
    let reversedAt: String?
    let createdAt: String
    let counts: Counts

    private enum CodingKeys: String, CodingKey {
        case id
        case ref
        case fromAccount
        case toAccount
        case amount
        case fee
        case note
        case reference
        case reversedAt
        case createdAt
        case counts = "_count"
    }
}

struct PaymentMethod: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let feeRate: String?
    let isActive: Bool
    var canRefund: Bool? = nil
    let processor: String?
    let account: JournalLine.AccountInfo
    let payoutAccount: JournalLine.AccountInfo?

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case feeRate
        case isActive
        case canRefund
        case processor
        case account
        case payoutAccount
        case payoutAccountId
    }

    init(
        id: String,
        name: String,
        feeRate: String?,
        isActive: Bool,
        processor: String?,
        account: JournalLine.AccountInfo,
        payoutAccount: JournalLine.AccountInfo? = nil
    ) {
        self.id = id
        self.name = name
        self.feeRate = feeRate
        self.isActive = isActive
        self.processor = processor
        self.account = account
        self.payoutAccount = payoutAccount
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        feeRate = try container.decodeIfPresent(String.self, forKey: .feeRate)
        isActive = try container.decode(Bool.self, forKey: .isActive)
        processor = try container.decodeIfPresent(String.self, forKey: .processor)
        canRefund = try container.decodeIfPresent(Bool.self, forKey: .canRefund)
        // Local tender references expose a purpose code without a funding account name.
        struct TenderAccount: Decodable { let code: String; let name: String? }
        let tender = try container.decode(TenderAccount.self, forKey: .account)
        account = .init(code: tender.code, name: tender.name ?? name)
        // The outgoing payout account is optional and only present on newer
        // servers; decoding is kept at the field layer so an unset value stays
        // nil (callers fall back to the deposit account for display only).
        payoutAccount = try container.decodeIfPresent(JournalLine.AccountInfo.self, forKey: .payoutAccount)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(feeRate, forKey: .feeRate)
        try container.encode(isActive, forKey: .isActive)
        try container.encodeIfPresent(canRefund, forKey: .canRefund)
        try container.encodeIfPresent(processor, forKey: .processor)
        try container.encode(account, forKey: .account)
        try container.encodeIfPresent(payoutAccount, forKey: .payoutAccount)
    }
}

struct UndepositedCheck: Codable, Identifiable, Equatable {
    let id: String
    let amount: Double
    let reference: String?
    let note: String?
    let createdAt: String
    let methodName: String
    let invoiceRef: String?
    let customerName: String
    var plannedDepositDate: String? = nil
    var receiptRef: String? = nil
    var location: String? = nil
}

struct UndepositedChecks: Codable, Equatable {
    let accountCode: String
    let items: [UndepositedCheck]
}

/// Permanent received-check identity. Historical rows can outlive their payment.
struct CheckRegisterItem: Codable, Identifiable, Equatable {
    let id: String
    let paymentId: String?
    let amount: Double
    let reference: String?
    let note: String?
    let createdAt: String
    var plannedDepositDate: String?
    let receiptRef: String?
    let invoiceRef: String?
    let customerName: String?
    let methodName: String?
    var status: CheckDepositStatus?

    init(
        id: String,
        paymentId: String?,
        amount: Double,
        reference: String?,
        note: String?,
        createdAt: String,
        plannedDepositDate: String?,
        receiptRef: String?,
        invoiceRef: String?,
        customerName: String?,
        methodName: String?,
        status: CheckDepositStatus? = nil
    ) {
        self.id = id
        self.paymentId = paymentId
        self.amount = amount
        self.reference = reference
        self.note = note
        self.createdAt = createdAt
        self.plannedDepositDate = plannedDepositDate
        self.receiptRef = receiptRef
        self.invoiceRef = invoiceRef
        self.customerName = customerName
        self.methodName = methodName
        self.status = status
    }

    init(_ current: UndepositedCheck) {
        self.init(
            id: current.id,
            paymentId: current.id,
            amount: current.amount,
            reference: current.reference,
            note: current.note,
            createdAt: current.createdAt,
            plannedDepositDate: current.plannedDepositDate,
            receiptRef: current.receiptRef,
            invoiceRef: current.invoiceRef,
            customerName: current.customerName,
            methodName: current.methodName
        )
    }
}

struct UndepositedCheckReport: Codable, Equatable {
    let asOf: String
    let timezone: String
    let totalAmount: Double
    let count: Int
    let items: [CheckRegisterItem]
}

struct CheckReminderSummary: Codable, Equatable {
    let asOf: String
    let timezone: String
    let dueTodayCount: Int
    let overdueCount: Int
    let unscheduledCount: Int
    let totalAmount: Double
    let items: [CheckRegisterItem]
}

struct CheckPlannedDateResult: Codable, Equatable {
    let id: String
    let plannedDepositDate: String
}

struct CashTransferCheck: Codable, Identifiable, Equatable {
    let id: String
    let amount: Double
    let checkNumber: String?
    let receiptRef: String?
    let invoiceRef: String?
    let customerName: String?
    let methodName: String?
    let note: String?
}

/// Full transfer detail uses numeric amounts and permanent check snapshots;
/// the general transfer list uses decimal strings and only a membership count.
struct CashTransferDetail: Codable, Identifiable, Equatable {
    let id: String
    let ref: String
    let reference: String?
    let note: String?
    let amount: Double
    let fee: Double
    let netAmount: Double
    let reversedAt: String?
    let createdAt: String
    let fromAccount: JournalLine.AccountInfo
    let toAccount: JournalLine.AccountInfo
    let createdByName: String?
    let checkCount: Int
    let checks: [CashTransferCheck]
}

struct ExpensePayment: Codable, Identifiable, Equatable {
    let id: String
    let date: String
    let amount: Double
    let expenseCode: String
    let expenseName: String
    let paidFromCode: String
    let paidFromName: String
    let payee: String?
    let reference: String?
    let note: String?
    let reversedAt: String?
    let receiptCount: Int
}

/// A receipt (PDF or image) attached to an operating-expense payment.
struct ExpenseReceipt: Codable, Identifiable, Equatable {
    let id: String
    let filename: String
    let mimeType: String
    let size: Int
    let createdAt: String
}

struct AccountHistory: Codable, Equatable {
    struct Item: Codable, Identifiable, Equatable {
        let id: String
        let date: String
        let memo: String?
        let refType: String?
        let refId: String?
        let debit: Double
        let credit: Double
        var saleId: String? = nil
        var warehouseCode: String? = nil
        var mainCash: Bool? = nil
    }

    let account: Account
    let items: [Item]
    let total: Int
    let page: Int
    let pageSize: Int
}

struct FetQuarter: Codable, Equatable {
    let key: String
    let label: String
    let year: Int
    let quarter: Int
    let periodStart: String
    let periodEnd: String
    let formDueDate: String
    let fetDue: Double
    let depositRequired: Bool
    var needsFiling: Bool? = nil
}

struct FetStatus: Codable, Equatable {
    struct Payment: Codable, Identifiable, Equatable {
        let id: String
        let refId: String
        let date: String
        let memo: String?
        let amount: Double
    }

    let payable: Double
    let quarters: [FetQuarter]
    let payments: [Payment]
    let paidPerQuarter: [String: Double]
    var legacyPayable: Double? = nil
    var hasSourceLedger: Bool? = nil
    var timezone: String? = nil

    var directPaymentBalance: Double {
        hasSourceLedger == true ? (legacyPayable ?? 0) : payable
    }

    var allowsDirectPayment: Bool {
        hasSourceLedger != true || directPaymentBalance > 0
    }
}

struct EodReport: Codable, Equatable {
    struct Sales: Codable, Equatable {
        struct Item: Codable, Equatable {
            let saleRef: String?
            let customer: String
            let soldBy: String
            let status: String
            var fulfillment: SaleFulfillment? = nil
            let subtotal: Double
            let tax: Double
            let total: Double
            let at: String
        }

        struct Summary: Codable, Equatable {
            let count: Int
            let subtotal: Double
            let tax: Double
            let total: Double
        }

        let items: [Item]
        let summary: Summary
    }

    struct Payments: Codable, Equatable {
        struct Item: Codable, Equatable {
            let method: String
            let amount: Double
            let surcharge: Double
            let reference: String?
            let at: String
        }

        struct MethodTotal: Codable, Equatable {
            let method: String
            let count: Int
            let amount: Double
        }

        struct Summary: Codable, Equatable {
            let count: Int
            let total: Double
        }

        let items: [Item]
        let byMethod: [MethodTotal]
        let summary: Summary
    }

    struct Expenses: Codable, Equatable {
        struct Item: Codable, Equatable {
            let memo: String?
            let amount: Double
            let at: String
        }

        let items: [Item]
        let total: Double
    }

    struct CashMovement: Codable, Equatable {
        let code: String
        let name: String
        let incoming: Double
        let out: Double
        let net: Double

        enum CodingKeys: String, CodingKey {
            case code
            case name
            case incoming = "in"
            case out
            case net
        }
    }

    struct ReportPnl: Codable, Equatable {
        let revenue: [Pnl.Line]
        let revenueTotal: Double
        let expenses: [Pnl.Line]
        let expensesTotal: Double
        let netIncome: Double
    }

    let date: String
    let sales: Sales
    let payments: Payments
    let expenses: Expenses
    let pnl: ReportPnl
    let cashMovement: [CashMovement]
}

struct AuditLog: Codable, Identifiable, Equatable {
    struct UserInfo: Codable, Identifiable, Equatable {
        let id: String
        let fullName: String
        let email: String
    }

    let id: String
    let action: String
    let entity: String
    let entityId: String?
    let data: [String: JSONValue]?
    let createdAt: String
    let user: UserInfo?
}

struct ApprovalSale: Codable, Equatable {
    struct Customer: Codable, Equatable {
        let name: String
        let company: String?
        let phone: String?
    }

    struct Line: Codable, Equatable {
        let description: String
        let itemType: String
        let qty: Int
        let unitPrice: Double
        let lineTotal: Double
    }

    struct Payment: Codable, Equatable {
        let amount: Double
        let method: String?
        let reference: String?
        let createdAt: String
    }

    let ref: String?
    let status: String
    let createdAt: String
    let customer: Customer?
    let lines: [Line]
    let subtotal: Double
    let taxAmount: Double
    let total: Double
    let paid: Double
    let payments: [Payment]
}

struct ApprovalRequest: Codable, Identifiable, Equatable {
    let id: String
    let action: String
    let entityType: String?
    let entityId: String?
    let payload: JSONValue?
    let status: ApprovalStatus
    let note: String?
    let requestedById: String
    let requestedBy: AuditLog.UserInfo
    let requestedAt: String
    let decidedById: String?
    let decidedBy: AuditLog.UserInfo?
    let decidedAt: String?
    let decisionNote: String?
    let executedAt: String?
    let executionError: String?
    let context: JSONValue?
    var location: String? = nil
}

struct UserAccount: Codable, Identifiable, Equatable {
    let id: String
    let email: String
    let fullName: String
    let roleId: String
    let roleName: String
    let active: Bool
    let homeWarehouse: String?
    let mfaMethod: String?
    let demo: Bool?
    let createdAt: String

    struct Site: Codable, Equatable { let code: String; let active: Bool }
    struct LinkedEmployee: Codable, Equatable { let id, fullName: String }
    var warehouseScope: String?
    var warehouseId: String?
    var warehouse: Site?
    var employee: LinkedEmployee?

    private struct RoleRef: Codable, Equatable {
        let id: String
        let name: String
    }

    enum CodingKeys: String, CodingKey {
        case id
        case email
        case fullName
        case roleId
        case roleName
        case role
        case active
        case homeWarehouse
        case mfaMethod
        case demo, demoMode, warehouseScope, warehouseId, warehouse, employee
        case createdAt
    }

    init(
        id: String,
        email: String,
        fullName: String,
        roleId: String,
        roleName: String,
        active: Bool,
        mfaMethod: String?,
        createdAt: String,
        homeWarehouse: String? = nil,
        demo: Bool? = nil
    ) {
        self.id = id
        self.email = email
        self.fullName = fullName
        self.roleId = roleId
        self.roleName = roleName
        self.active = active
        self.homeWarehouse = homeWarehouse
        self.mfaMethod = mfaMethod
        self.demo = demo
        self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let role = try container.decodeIfPresent(RoleRef.self, forKey: .role)
        id = try container.decode(String.self, forKey: .id)
        email = try container.decode(String.self, forKey: .email)
        fullName = try container.decode(String.self, forKey: .fullName)
        roleId = try container.decodeIfPresent(String.self, forKey: .roleId) ?? role?.id ?? ""
        roleName = try container.decodeIfPresent(String.self, forKey: .roleName) ?? role?.name ?? "Unassigned"
        active = try container.decode(Bool.self, forKey: .active)
        homeWarehouse = try container.decodeIfPresent(String.self, forKey: .homeWarehouse)
        mfaMethod = try container.decodeIfPresent(String.self, forKey: .mfaMethod)
        demo = try container.decodeIfPresent(Bool.self, forKey: .demoMode)
            ?? container.decodeIfPresent(Bool.self, forKey: .demo)
        warehouseScope = try container.decodeIfPresent(String.self, forKey: .warehouseScope)
        warehouseId = try container.decodeIfPresent(String.self, forKey: .warehouseId)
        warehouse = try container.decodeIfPresent(Site.self, forKey: .warehouse)
        employee = try container.decodeIfPresent(LinkedEmployee.self, forKey: .employee)
        createdAt = try container.decode(String.self, forKey: .createdAt)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(email, forKey: .email)
        try container.encode(fullName, forKey: .fullName)
        try container.encode(roleId, forKey: .roleId)
        try container.encode(roleName, forKey: .roleName)
        try container.encode(active, forKey: .active)
        try container.encodeIfPresent(homeWarehouse, forKey: .homeWarehouse)
        try container.encodeIfPresent(mfaMethod, forKey: .mfaMethod)
        try container.encodeIfPresent(demo, forKey: .demoMode)
        try container.encodeIfPresent(warehouseScope, forKey: .warehouseScope)
        try container.encodeIfPresent(warehouseId, forKey: .warehouseId)
        try container.encodeIfPresent(warehouse, forKey: .warehouse)
        try container.encodeIfPresent(employee, forKey: .employee)
        try container.encode(createdAt, forKey: .createdAt)
    }
}

struct Role: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let description: String?
    let permissions: [String]
    let approvalPermissions: [String]
    let isSystem: Bool
    let isAdmin: Bool?
    let userCount: Int
    let createdAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case description
        case permissions
        case approvalPermissions
        case isSystem
        case isAdmin
        case userCount
        case createdAt
    }

    init(
        id: String,
        name: String,
        description: String?,
        permissions: [String],
        approvalPermissions: [String],
        isSystem: Bool,
        isAdmin: Bool?,
        userCount: Int,
        createdAt: String
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.permissions = permissions
        self.approvalPermissions = approvalPermissions
        self.isSystem = isSystem
        self.isAdmin = isAdmin
        self.userCount = userCount
        self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        permissions = try container.decodeIfPresent([String].self, forKey: .permissions) ?? []
        approvalPermissions = try container.decodeIfPresent([String].self, forKey: .approvalPermissions) ?? []
        isSystem = try container.decodeIfPresent(Bool.self, forKey: .isSystem) ?? false
        isAdmin = try container.decodeIfPresent(Bool.self, forKey: .isAdmin)
        userCount = try container.decodeIfPresent(Int.self, forKey: .userCount) ?? 0
        createdAt = try container.decode(String.self, forKey: .createdAt)
    }
}

struct PermissionGroup: Codable, Equatable {
    struct Permission: Codable, Equatable {
        let key: String
        let label: String
        let approvable: Bool?
        var reserved: Bool? = nil
        var localMode: String? = nil
    }

    let group: String
    let permissions: [Permission]
}

struct ApiKey: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let scopes: [String]
    let lastUsedAt: String?
    let revokedAt: String?
    let revoked: Bool
    let createdAt: String
}

struct ApiKeyCreated: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let scopes: [String]
    let lastUsedAt: String?
    let revokedAt: String?
    let revoked: Bool
    let createdAt: String
    let plaintext: String
}

struct AiScopeGroup: Codable, Equatable {
    struct Scope: Codable, Equatable {
        let key: String
        let label: String
    }

    let group: String
    let scopes: [Scope]
}

struct GeneralSettings: Codable, Equatable {
    let timezone: String
    let defaultTaxRate: Double
    let storefrontLocation: String
    let storefrontHideOutOfStock: Bool?
}

struct BrandingSettings: Codable, Equatable {
    struct Logo: Codable, Equatable {
        let exists: Bool
        let ext: String?
        let size: Int?
    }

    let shopName: String?
    let shopAddress: String?
    let shopPhone: String?
    let shopEmail: String?
    let logoUrl: String?
    let logo: Logo?

    var hasLogo: Bool {
        logo?.exists == true || logoUrl?.nilIfBlank != nil
    }
}

struct MailConfig: Codable, Equatable {
    let provider: String?
    let host: String
    let port: Int
    let secure: Bool
    let user: String
    let from: String
    let fromName: String
    let hasPassword: Bool
    let hasResendKey: Bool?
}

struct InvoiceEmailTemplate: Codable, Equatable {
    let subject: String
    let body: String
    let placeholders: [String]
}

struct OkResponse: Codable, Equatable {
    let ok: Bool?
    let deleted: Bool?
}

/// `GET /approvals/pending-count`.
///
/// `count` sums every queue; `requests` is the generic `ApprovalRequest` queue
/// minus the caller's own rows, and each remaining field is a domain queue that
/// registered itself server-side. A client that renders only some of the queues
/// must badge off those queues' own fields rather than off `count`.
struct ApprovalPendingCount: Codable, Equatable {
    let count: Int
    let requests: Int
    let paymentApplications: Int
}

struct CreditBalance: Codable, Equatable {
    let balance: Double
}

struct ConnectionToken: Codable, Equatable {
    let secret: String
    let locationId: String?
}

struct InvoiceEmailResult: Codable, Equatable {
    let ok: Bool
    let to: String
    let messageId: String?
}

// MARK: - Notifications

struct AppNotification: Codable, Identifiable, Equatable {
    let id: String
    let type: String
    let title: String
    let body: String?
    let entityType: String?
    let entityId: String?
    var readAt: String?
    let createdAt: String
}

struct NotificationsPage: Codable, Equatable {
    let items: [AppNotification]
    let total: Int
    let page: Int
    let pageSize: Int
    let unread: Int
}

// MARK: - Web Orders

typealias OrderStatus = String
typealias OrderFulfillment = String

struct OrderCustomerRef: Codable, Equatable {
    let id: String
    let name: String
    let company: String?
}

struct OrderUserRef: Codable, Equatable {
    let id: String
    let email: String
}

struct OrderLine: Codable, Identifiable, Equatable {
    let id: String
    let skuId: String
    let description: String
    let qty: Int
    let unitPrice: String
    let lineTotal: String
}

struct OrderSaleRef: Codable, Equatable {
    let id: String
    let ref: String?
}

struct Order: Codable, Identifiable, Equatable {
    let id: String
    let ref: String?
    let customerId: String
    let customer: OrderCustomerRef
    let customerUser: OrderUserRef?
    let status: OrderStatus
    let location: String
    let fulfillment: OrderFulfillment
    let deliveryAddress: String?
    let notes: String?
    let subtotal: String
    let total: String
    let saleId: String?
    let sale: OrderSaleRef?
    let createdAt: String
    let lines: [OrderLine]
}

// MARK: - Brand Info

struct BrandInfo: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let key: String
    let introEn: String
    let introZh: String
    let country: String?
    let foundedYear: Int?
    let website: String?
    let active: Bool
    let usageCount: Int
}

// MARK: - Monthly Sales report

struct MonthlySalesRow: Codable, Identifiable, Equatable {
    let date: String
    var fulfillment: SaleFulfillment? = nil
    let itemCode: String
    let productCode: String
    let invoiceNo: String
    let brand: String
    let pattern: String
    let size: String
    let pr: String
    let loadIndex: String
    let salesPrice: Double
    let qty: Double
    let amount: Double
    let taxRate: Double
    let salesTax: Double
    let unitCost: Double?
    let totalCost: Double?
    let paymentMethod: String
    let unitFet: Double
    let totalFet: Double
    var salesperson: String? = nil
    var address: String? = nil
    var rateSource: String? = nil

    var id: String { "\(invoiceNo)-\(itemCode)-\(date)" }
}

struct MonthlySalesSummary: Codable, Equatable {
    let lineCount: Int
    let qty: Double
    let amount: Double
    let salesTax: Double
    let totalCost: Double?
    let totalFet: Double
    var unvaluedLineCount: Int? = nil
}

struct MonthlySalesReport: Codable, Equatable {
    let from: String
    let to: String
    let rows: [MonthlySalesRow]
    let summary: MonthlySalesSummary
}

// MARK: - Employees & commissions

struct EmployeeUserRef: Codable, Identifiable, Equatable {
    let id: String
    let email: String
    let active: Bool?
}

struct EmployeeCommissionSummary: Codable, Equatable {
    let accrued: Double
    let paid: Double
    let total: Double
}

struct Employee: Codable, Identifiable, Equatable {
    let id: String
    let employeeNo: String?
    let userId: String?
    let user: EmployeeUserRef?
    let fullName: String
    let phone: String?
    let email: String?
    let address: String?
    let position: String?
    let department: String?
    let status: EmployeeStatus
    let hireDate: String?
    let endDate: String?
    let payType: PayType
    let payRate: Double
    let commissionRate: Double
    let commissionBasis: CommissionBasis
    let notes: String?
    let commissions: EmployeeCommissionSummary?
    let createdAt: String
    let updatedAt: String
}

struct CommissionEmployeeRef: Codable, Identifiable, Equatable {
    let id: String
    let fullName: String
}

struct CommissionSaleRef: Codable, Identifiable, Equatable {
    let id: String
    let ref: String?
    let total: Double
}

struct CommissionEntry: Codable, Identifiable, Equatable {
    let id: String
    let employeeId: String
    let saleId: String?
    let basis: CommissionBasis
    let basisAmount: Double
    let rate: Double
    let amount: Double
    let status: CommissionStatus
    let note: String?
    let payoutId: String?
    let paidAt: String?
    let createdAt: String
    var saleDate: String? = nil
    let employee: CommissionEmployeeRef?
    let sale: CommissionSaleRef?

    var ledgerDate: String { saleDate ?? createdAt }
}

// MARK: - Numbered commission payouts

/// `DRAFT` reserves its lines while the document is open, `PAID` has posted its
/// journal, `VOID` has released or reversed it.
typealias CommissionPayoutStatus = String

/// A numbered commission payout (`cp-YYMMDD###`).
///
/// Created as a draft that reserves the selected commission lines and the
/// mandatory rollover adjustments, then either marked paid — which posts the
/// journal atomically — or voided, which releases draft lines or reverses the
/// accounting and re-accrues the eligible ones.
struct CommissionPayout: Codable, Identifiable, Equatable {
    struct MethodRef: Codable, Identifiable, Equatable {
        let id: String
        let name: String
    }

    struct AccountRef: Codable, Identifiable, Equatable {
        let id: String
        let code: String
        let name: String
    }

    let id: String
    let ref: String
    let status: CommissionPayoutStatus
    let amount: Double
    let entryCount: Int
    let periodFrom: String?
    let periodTo: String?
    let paymentMethod: MethodRef?
    /// Snapshotted at payout so an incoming Check/Card clearing account is never
    /// silently reused for outgoing commission cash. Detail endpoint only.
    let fundingAccount: AccountRef?
    let employee: CommissionEmployeeRef?
    /// Detail endpoint only — the lines the payout reserved.
    let entries: [CommissionEntry]?
    let paidAt: String?
    let voidedAt: String?
    let voidReason: String?
    let createdAt: String
    let updatedAt: String?
}

/// `GET /employees/:id/payout-preview` — every commission entry whose sale falls
/// in the period, plus the outstanding negative rollovers that ride along with
/// any payout regardless of the period.
struct CommissionPayoutPreview: Codable, Equatable {
    let sales: [CommissionEntry]
    let rollovers: [CommissionEntry]
    let rolloverTotal: Double
}

struct CommissionPayoutCreateInput: Codable, Equatable {
    let entryIds: [String]
    let paymentMethodId: String
    /// Checked server-side against what the selection actually totals, so a
    /// stale screen cannot post an amount the operator never saw.
    let expectedAmount: Double
    let from: String
    let to: String
    var expectedFundingAccountId: String? = nil
}

struct CommissionFundingReview: Equatable {
    let selection: CommissionPayoutCreateInput
    let account: CommissionPayout.AccountRef

    func confirmed(_ current: CommissionPayoutCreateInput) -> CommissionPayoutCreateInput? {
        guard current == selection, let id = account.id.nilIfBlank else { return nil }
        var input = current
        input.expectedFundingAccountId = id
        return input
    }
}

struct CommissionPayoutVoidInput: Codable, Equatable {
    let reason: String?
}


// MARK: - Charge preflights

/// Which Stripe flow a quote is for. The surcharge is priced off the payment
/// method configured for that processor, so this has to match the intent route
/// the charge will actually go through.
enum ChargeProcessor: String {
    case terminal = "stripe_terminal"
    case keyedCard = "stripe_manual"
    case payLink = "stripe_link"
}

/// Quote plus risk check from `GET /payments/stripe/preflight/:invoiceId`, run
/// before a split (partial) card / Tap to Pay charge creates a Stripe intent.
/// Warnings must be acknowledged first.
///
/// Quoted with no amount, `amount` is the fee-inclusive ceiling: the most a
/// card can be charged against this invoice, and the default the entry field
/// starts on.
struct ChargePreflight: Codable, Equatable {
    /// The invoice's full open balance.
    let balance: Double
    /// The part of that balance this charge settles.
    let applied: Double
    /// Card surcharge, taken out of `amount` rather than added to it.
    let surcharge: Double
    /// What the card is charged — `applied` + `surcharge`, and exactly the
    /// `grossAmount` that was asked for.
    let amount: Double
    /// What stays open on the invoice once this charge books.
    let remaining: Double
    /// What a next full-balance card charge would cost, fee included. The
    /// server quotes it so the client never has to know the fee rate; nil only
    /// against a server too old to send it.
    let remainingGross: Double?
    let warnings: [ChargeWarning]

    private enum CodingKeys: String, CodingKey {
        case balance, applied, surcharge, amount, remaining, remainingGross, warnings
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        balance = try container.decode(Double.self, forKey: .balance)
        applied = try container.decode(Double.self, forKey: .applied)
        surcharge = try container.decode(Double.self, forKey: .surcharge)
        amount = try container.decode(Double.self, forKey: .amount)
        // Derivable without the fee rate, so an older server just loses the
        // fee-inclusive figure, not the plain one.
        remaining = try container.decodeIfPresent(Double.self, forKey: .remaining)
            ?? ((balance - applied) * 100).rounded() / 100
        remainingGross = try container.decodeIfPresent(Double.self, forKey: .remainingGross)
        warnings = try container.decodeIfPresent([ChargeWarning].self, forKey: .warnings) ?? []
    }

    init(
        balance: Double,
        applied: Double,
        surcharge: Double,
        amount: Double,
        remaining: Double,
        remainingGross: Double?,
        warnings: [ChargeWarning]
    ) {
        self.balance = balance
        self.applied = applied
        self.surcharge = surcharge
        self.amount = amount
        self.remaining = remaining
        self.remainingGross = remainingGross
        self.warnings = warnings
    }

    /// True when this charge leaves part of the invoice open.
    var isPartial: Bool { remaining > 0.005 }
}

/// A pre-charge risk warning. The server sends a code and params rather than
/// prose so the client owns the wording.
struct ChargeWarning: Codable, Equatable {
    let code: String
    let params: [String: String]

    private enum CodingKeys: String, CodingKey {
        case code
        case params
    }

    init(code: String, params: [String: String] = [:]) {
        self.code = code
        self.params = params
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        code = try container.decode(String.self, forKey: .code)
        params = try container.decodeIfPresent([String: String].self, forKey: .params) ?? [:]
    }

    /// Wording kept in step with the web console's `payWarn.*` strings.
    var message: String {
        let amount = params["amount"] ?? "0.00"
        let minutes = params["minutes"] ?? "?"
        switch code {
        case "recentPayment":
            return "A payment of $\(amount) was already recorded on this invoice \(minutes) min ago. Make sure this charge is not a duplicate."
        case "recentReversal":
            return "A payment of $\(amount) on this invoice was reversed \(minutes) min ago. Re-charging may be intentional — confirm you are not charging the customer twice."
        case "partiallyPaid":
            let methods = params["methods"]?.nilIfBlank.map { " (\($0))" } ?? ""
            return "This invoice already has $\(amount) in payments\(methods). You are charging only the remaining balance."
        default:
            return "Check this payment carefully before charging."
        }
    }
}

// MARK: - Pay links

/// A Stripe-hosted Checkout link covering an invoice's balance — or, with an
/// amount, part of it — from `POST /invoices/:id/payment-link`.
struct PayLink: Codable, Equatable {
    /// Stripe occasionally returns a session without a URL; there is no link to
    /// share when that happens.
    let url: String?
    let sessionId: String
    /// The invoice's full open balance.
    let balance: Double
    /// The part of that balance this link settles.
    let applied: Double
    /// Card surcharge added on top of `applied`.
    let surcharge: Double
    /// Gross the customer pays: `applied` + `surcharge`.
    let amount: Double
    /// Whether the link was actually emailed. False when the customer has no
    /// address on file, even if emailing was asked for.
    let emailed: Bool

    /// What stays open on the invoice once this link is paid.
    var remaining: Double { ((balance - applied) * 100).rounded() / 100 }
}

struct PayLinkCreateInput: Codable, Equatable {
    /// Email the link to the customer's address on file. The recipient is the
    /// server's to decide — it is not a free-text address.
    let email: Bool
    /// What the customer's card is charged, fee included. Omitted bills the
    /// whole balance plus its fee.
    let grossAmount: Double?
}

// MARK: - Sale salesperson assignment

struct SaleSalespersonPatch: Encodable {
    let salespersonId: String?

    private enum CodingKeys: String, CodingKey {
        case salespersonId
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        // Deliberate `null` clears the assigned salesperson.
        try container.encodeNullable(salespersonId, forKey: .salespersonId)
    }
}

extension Array where Element: Identifiable {
    /// Append only the elements whose id is not already present.
    ///
    /// Offset pagination can hand back a row that is already loaded when the
    /// underlying data shifts between page fetches. Duplicate ids break the
    /// diffing in SwiftUI `List`/`ForEach`, so paginated screens append through
    /// here instead of `append(contentsOf:)`.
    mutating func appendNewElements(from newElements: [Element]) {
        guard !newElements.isEmpty else { return }

        var seen = Set(map(\.id))
        for element in newElements where seen.insert(element.id).inserted {
            append(element)
        }
    }
}
