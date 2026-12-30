import SwiftUI

enum CatalogField: String, TableField, CaseIterable {
    case sku, itemCode, productCode, brand, model, size, category, position, segment, loadIndex
    case treadDepth, maxLoad, weight, plyRating, priceCost, priceRetail, priceWholesale, priceFleet
    case reorderPoint, notes, purchasingStatus, stock

    static let inventory: [Self] = [.sku, .brand, .model, .size, .category, .position, .segment, .loadIndex,
                                     .priceCost, .priceRetail, .priceWholesale, .priceFleet, .stock]
    static let management = allCases.filter { $0 != .stock }

    var requiresCostAccess: Bool { self == .priceCost || self == .notes }

    @MainActor func title(_ i18n: I18nStore) -> String {
        switch self {
        case .sku: return "SKU"
        case .itemCode: return i18n.shop("Item code", "货号")
        case .productCode: return i18n.shop("Product code", "产品代码")
        case .brand: return i18n.shop("Brand", "品牌")
        case .model: return i18n.shop("Model / Pattern", "型号 / 花纹")
        case .size: return i18n.shop("Size", "规格")
        case .category: return i18n.shop("Category", "类别")
        case .position: return i18n.shop("Position", "轮位")
        case .segment: return i18n.shop("Segment", "细分市场")
        case .loadIndex: return i18n.shop("Load index / speed", "载重指数 / 速度级别")
        case .treadDepth: return i18n.shop("Tread depth (32nds)", "胎纹深度 (1/32 英寸)")
        case .maxLoad: return i18n.shop("Max load (lb)", "最大载重 (磅)")
        case .weight: return i18n.shop("Weight (lb)", "重量 (磅)")
        case .plyRating: return i18n.shop("Ply rating", "层级")
        case .priceCost: return i18n.shop("Cost", "成本")
        case .priceRetail: return i18n.t("sku.retail")
        case .priceWholesale: return i18n.t("sku.wholesale")
        case .priceFleet: return i18n.t("sku.fleet")
        case .reorderPoint: return i18n.shop("Reorder point", "补货点")
        case .notes: return i18n.shop("Notes", "备注")
        case .purchasingStatus: return i18n.shop("Purchasing", "采购状态")
        case .stock: return i18n.t("inventory.onHand")
        }
    }

    @MainActor func value(for item: TireSku, at location: String?, attributes: [TireAttribute], i18n: I18nStore) -> String? {
        switch self {
        case .sku: return item.sku
        case .itemCode: return item.itemCode
        case .productCode: return item.productCode
        case .brand: return item.brand
        case .model: return item.model
        case .size: return item.size
        case .category, .position, .segment:
            let value = self == .category ? item.category : self == .position ? item.position : item.segment
            if let option = attributes.first(where: { $0.kind == rawValue.uppercased() && $0.value == value }) {
                return option.displayLabel(i18n.language)
            }
            let defaults = self == .position ? TireFilterOptions.positions : self == .category ? TireFilterOptions.categories : []
            if let option = defaults.first(where: { $0.value == value }) { return i18n.t(option.labelKey) }
            return value
        case .loadIndex: return item.loadIndex
        case .treadDepth: return item.treadDepth32
        case .maxLoad: return item.maxLoadSingleLb?.formatted()
        case .weight: return item.weightLb
        case .plyRating: return item.plyRating
        case .priceCost: return InventoryValuation.unit(item.unitCost(at: location))
        case .priceRetail: return AppFormat.money(item.priceRetail)
        case .priceWholesale: return item.priceWholesale.map(AppFormat.money)
        case .priceFleet: return item.priceFleet.map(AppFormat.money)
        case .reorderPoint: return item.reorderPoint.formatted()
        case .notes: return item.notes
        case .purchasingStatus:
            return item.purchasingStatus == "STOPPED" ? i18n.shop("Stopped", "已停止") : i18n.shop("Normal", "正常")
        case .stock:
            if let location {
                return (item.inventory.first { $0.location == location }?.qtyOnHand ?? 0).formatted() + " · " + location
            }
            let rows = item.inventory.filter { $0.qtyOnHand != 0 }
            let total = rows.reduce(0) { $0 + $1.qtyOnHand }.formatted()
            return rows.count < 2 ? total : total + " · " + rows.map { "\($0.location) \($0.qtyOnHand)" }.joined(separator: " · ")
        }
    }
}

struct CatalogFieldsRow: View {
    @EnvironmentObject private var i18n: I18nStore
    let item: TireSku
    let columns: [CatalogField]
    let location: String?
    let attributes: [TireAttribute]

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            if !item.active {
                Label(i18n.t("skuManagement.inactive"), systemImage: "pause.circle")
                    .font(.caption.bold()).foregroundStyle(Theme.warning)
            }
            EvenColumnGrid(minimumColumnWidth: 128, maximumColumns: 4) {
                ForEach(columns, id: \.self) { field in
                    let value = field.value(for: item, at: location, attributes: attributes, i18n: i18n)
                    let low = field == .stock && item.isLowStock(at: location)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(field.title(i18n)).font(.caption).foregroundStyle(Theme.muted)
                        Text(value?.nilIfBlank ?? "—")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(field == .purchasingStatus && item.purchasingStatus == "STOPPED" ? Theme.warning : Theme.text)
                            .fixedSize(horizontal: false, vertical: true)
                        if low {
                            Label(i18n.shop("Low stock", "库存不足"), systemImage: "arrow.down.circle")
                                .font(.caption.bold()).foregroundStyle(Theme.danger)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Theme.Space.md)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
    }
}

extension TireSku {
    func isLowStock(at location: String?) -> Bool {
        guard reorderPoint > 0 else { return false }
        let quantity = inventory.reduce(0) { $0 + (location == nil || $1.location == location ? $1.qtyOnHand : 0) }
        return quantity <= reorderPoint
    }
}

enum SkuPreview {
    // This is a preview only. The server assigns the final code and any collision suffix.
    static func code(size: String, ply: String, model: String, brand: String, position: String) -> String {
        func token(_ text: String, size: Bool = false) -> String {
            let allowed = size ? "[^A-Z0-9.-]+" : "[^A-Z0-9.]+"
            return text.uppercased().replacingOccurrences(of: "/", with: size ? "-" : "")
                .replacingOccurrences(of: allowed, with: "", options: .regularExpression)
        }
        var tireSize = size.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        var rating = token(ply).replacingOccurrences(of: #"^(\d+)(?:PR|PLY)$"#, with: "$1", options: .regularExpression)
        if let suffix = tireSize.range(of: #"[-\s]+\d+\s*(?:PR)?$"#, options: .regularExpression) {
            let prefix = String(tireSize[..<suffix.lowerBound])
            let number = String(tireSize[suffix].filter(\.isNumber))
            let marked = tireSize.hasSuffix("PR")
            if (marked || prefix.range(of: #"R\d+(?:\.\d+)?(?:LT)?$"#, options: .regularExpression) != nil)
                && (rating == number || (rating.isEmpty && marked)) {
                rating = number
                tireSize = prefix
            }
        }
        let initials = position.uppercased().split { !$0.isASCII || !($0.isLetter || $0.isNumber) }.compactMap(\.first)
        return [token(tireSize, size: true), rating, token(model), token(brand), String(initials)]
            .filter { !$0.isEmpty }.joined(separator: "-")
    }
}
