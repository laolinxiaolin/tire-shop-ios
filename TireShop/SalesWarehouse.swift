import SwiftUI

enum SalesWarehouseFilter: Hashable {
    case all
    case warehouse(String)
    case mixed

    /// "All" is the current user's scope. Only the server can match additional
    /// shipping sites and count a mixed invoice exactly once across all pages.
    func location(localCode: String?) -> String? {
        switch self {
        case .all: return localCode
        case .warehouse(let code): return localCode ?? code
        case .mixed: return "@mixed"
        }
    }
}

private enum WarehouseTint {
    static let palette: [Color] = [
        Color(lightHex: 0x2452A2, darkHex: 0xA4C6FF),
        Color(lightHex: 0x6840A0, darkHex: 0xD2B7FF),
        Color(lightHex: 0x17634C, darkHex: 0x81DEBE),
        Color(lightHex: 0x964715, darkHex: 0xFFB88A),
        Color(lightHex: 0x096681, darkHex: 0x8ADEFA),
        Color(lightHex: 0x94335C, darkHex: 0xFBAECC),
        Color(lightHex: 0x5046A3, darkHex: 0xBBB7FF)
    ]

    // Stable across launches, sort orders and users with different site access.
    static func color(_ code: String) -> Color {
        palette[code.utf8.reduce(0) { ($0 * 29 + Int($1)) % palette.count }]
    }
}

struct SaleWarehouseBadges: View {
    @EnvironmentObject private var i18n: I18nStore
    let codes: [String]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Theme.Space.xs) { badges }
                .fixedSize()
            VStack(alignment: .leading, spacing: Theme.Space.xs) { badges }
        }
    }

    private var badges: some View {
        ForEach(codes, id: \.self) { code in
            let tint = WarehouseTint.color(code)
            HStack(spacing: Theme.Space.xs) {
                Image(systemName: "building.2.fill")
                Text(code).fixedSize(horizontal: false, vertical: true)
            }
            .font(.caption.weight(.bold))
            .foregroundStyle(tint)
            .padding(.horizontal, Theme.Space.sm)
            .padding(.vertical, 5)
            .background(tint.opacity(0.11), in: RoundedRectangle(cornerRadius: Theme.Radius.sm))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(i18n.t("saleForm.warehouse")) \(code)")
        }
    }
}

struct SalesRowBadges: View {
    let codes: [String]
    let status: SaleStatus
    let methods: [String]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Theme.Space.sm) {
                SaleWarehouseBadges(codes: codes)
                SalesStatusBadge(status: status)
                SalesPaymentMethodBadge(methods: methods)
            }
            .fixedSize()
            VStack(alignment: .leading, spacing: Theme.Space.sm) {
                SaleWarehouseBadges(codes: codes)
                AdaptiveStack {
                    SalesStatusBadge(status: status)
                    SalesPaymentMethodBadge(methods: methods)
                }
            }
        }
    }
}

struct SalesWarehouseBar: View {
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dynamicTypeSize) private var textSize
    let selection: SalesWarehouseFilter
    let localCode: String?
    let warehouses: [Warehouse]
    let loading: Bool
    let select: (SalesWarehouseFilter) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Theme.Space.xs) {
                    let all = i18n.t("inventory.allWarehouses")
                    chip(.all, title: localCode ?? (textSize.isAccessibilitySize ? i18n.t("common.all") : all),
                         label: localCode.map { "\(i18n.t("saleForm.warehouse")) \($0)" } ?? all)
                    if localCode == nil {
                        ForEach(warehouses) { site in
                            let inactive = site.active ? "" : " (\(i18n.t("warehouses.inactive")))"
                            chip(.warehouse(site.code), title: site.code + inactive,
                                 label: "\(site.code) · \(site.name)\(inactive)")
                        }
                        if loading { ProgressView().controlSize(.small).padding(.horizontal, Theme.Space.sm) }
                    }
                    chip(.mixed, title: i18n.t("salesList.mixed"), label: i18n.t("salesList.mixedWarehouses"))
                }
                .padding(.vertical, 2)
            }
            .onChange(of: selection, initial: true) { _, value in
                proxy.scrollTo(value, anchor: .center)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func chip(_ value: SalesWarehouseFilter, title: String, label: String) -> some View {
        let active = selection == value
        return Button {
            select(value)
        } label: {
            HStack(spacing: Theme.Space.xs) {
                switch value {
                case .all: Image(systemName: "building.2.fill")
                case .warehouse(let code):
                    Circle().fill(active ? Theme.primaryText : WarehouseTint.color(code)).frame(width: 7, height: 7)
                case .mixed: Image(systemName: "square.stack.3d.up")
                }
                Text(title)
            }
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .foregroundStyle(active ? Theme.primaryText : Theme.text)
            .background(active ? Theme.primary : Theme.card, in: Capsule())
            .overlay(Capsule().stroke(active ? Theme.primary : Theme.border))
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(value)
        .accessibilityLabel(label)
        .accessibilityHint(value == .mixed ? i18n.t("salesList.warehouseHint") : "")
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}
