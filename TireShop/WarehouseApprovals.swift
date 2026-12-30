import SwiftUI

struct SiteApprovalLimits {
    enum Policy { case office, full, custom }
    var amount: String
    var policy: Policy = .office
    var custom = ""
    let original: JSONValue?

    init(_ warehouse: Warehouse?) {
        amount = warehouse?.localApprovalLimit ?? ""
        original = warehouse?.testRefundLimit
        switch original {
        case .number(let limit):
            policy = .custom
            custom = String(format: "%.2f", limit)
        case .string("full"): policy = .full
        default: break
        }
    }

    static func parse(_ text: String) -> Double? {
        guard let input = text.nilIfBlank,
              input.range(of: #"^[0-9]{1,10}(\.[0-9]{1,2})?$"#, options: .regularExpression) != nil
        else { return nil }
        return Double(input)
    }

    var value: Double? { Self.parse(amount) }
    var valid: Bool {
        (amount.nilIfBlank == nil || value != nil) &&
            (policy != .custom || (Self.parse(custom) ?? 0) > 0)
    }
    var refundPatch: JSONValue? {
        guard let original, valid else { return nil }
        let next: JSONValue
        switch policy {
        case .office: next = .null
        case .full: next = .string("full")
        case .custom:
            guard let limit = Self.parse(custom) else { return nil }
            next = .number(limit)
        }
        return next == original ? nil : next
    }
}

struct SiteLimitFields: View {
    @Binding var limits: SiteApprovalLimits
    @EnvironmentObject private var i18n: I18nStore

    var body: some View {
        Section {
            TextField(i18n.shop("Manager limit (USD)", "经理审批限额（美元）"), text: $limits.amount)
                .keyboardType(.decimalPad)
            if limits.original != nil {
                Picker(i18n.shop("Test card refunds", "测试银行卡退款"), selection: $limits.policy) {
                    Text(i18n.shop("Head office only", "仅总部")).tag(SiteApprovalLimits.Policy.office)
                    Text(i18n.shop("Remaining payment", "剩余付款金额")).tag(SiteApprovalLimits.Policy.full)
                    Text(i18n.shop("Custom limit", "自定义限额")).tag(SiteApprovalLimits.Policy.custom)
                }
                if limits.policy == .custom {
                    TextField(i18n.shop("Refund limit (USD)", "退款限额（美元）"), text: $limits.custom)
                        .keyboardType(.decimalPad)
                }
            }
            if !limits.valid {
                Text(i18n.shop("Use up to ten digits and two decimal places. Custom refunds must be at least $0.01.",
                               "最多十位整数和两位小数。自定义退款限额至少为 0.01 美元。"))
                    .foregroundStyle(Theme.danger)
            }
        } header: {
            Text(i18n.shop("Warehouse approvals", "仓库审批"))
        } footer: {
            Text(i18n.shop("Leave the manager limit blank to send requests to head office. Managers cannot approve their own requests.",
                           "经理审批限额留空时，请求交由总部审批。经理不能审批自己的请求。"))
        }
    }
}

extension ApprovalRequest {
    private static let reviewKeys = [
        "commission-payout.void": "employees.commissions.pay",
        "return.post": "returns.post", "sale.void": "sales.void",
        "payable.pay": "payables.pay", "payable.cost.reverse": "payables.pay",
        "supplier-payment.reverse": "payables.pay", "inventory.adjust": "inventory.adjust",
        "inventory.adjust.batch": "inventory.adjust", "inventory.count.post": "inventory.count.post",
        "inventory.count.reverse": "inventory.count.post", "transfers.post": "transfers.post",
        "payment.reverse": "payments.reverse", "receipt.reverse": "payments.reverse", "payment.refund": "payments.reverse"
    ]

    var centralReview: Bool? {
        guard case .object(let fields) = payload, case .bool(let flag) = fields["centralReview"] else { return nil }
        return flag
    }

    func canReview(_ actor: SessionUser?) -> Bool {
        guard let actor, actor.hasValidAssignment, actor.id != requestedById, status == "PENDING",
              action != "payment.refund" || !actor.isDemo else { return false }
        if actor.isAdmin { return true }
        let grants = actor.warehouseGrants().direct
        guard let key = Self.reviewKeys[action], grants.contains(key + ".approve") else { return false }
        if ["sales.void", "payments.reverse", "returns.post"].contains(key) && !grants.contains("sales.viewAll") {
            return false
        }
        if actor.isLocal {
            return location == actor.warehouseCode && centralReview == false &&
                (action != "payment.refund" || actor.roleId == "role_manager")
        }
        return action != "payment.refund" || actor.warehouseScope == "ALL"
    }
}
