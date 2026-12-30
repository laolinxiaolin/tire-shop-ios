import SwiftUI

struct CustomerDuplicate: Decodable, Identifiable {
    let id, name: String
    let ref, company, phone: String?
    let matchedOn: [String]
}

struct CustomerDuplicateQuery: Equatable {
    let name, phone, taxId: String?

    init(name: String, phone: String, taxId: String?) {
        self.name = name.nilIfBlank
        self.phone = phone.nilIfBlank
        self.taxId = taxId?.nilIfBlank
    }

    var path: String? {
        var parts = URLComponents()
        let fields = [("name", name), ("phone", phone), ("taxId", taxId)]
        let items = fields.compactMap { key, value in value.map { URLQueryItem(name: key, value: $0) } }
        guard !items.isEmpty else { return nil }
        parts.queryItems = items
        // Preserve country codes for servers that decode '+' as a space.
        return parts.percentEncodedQuery.map {
            "/customers/check-duplicate?" + $0.replacingOccurrences(of: "+", with: "%2B")
        }
    }
}

extension CustomersAPI {
    func checkDuplicates(_ query: CustomerDuplicateQuery) async throws -> [CustomerDuplicate] {
        guard let path = query.path else { return [] }
        return try await client.request(path, cachePolicy: .reloadIgnoringLocalCacheData)
    }

    func setRetailOnlinePayment(customerId: String, enabled: Bool, server: String) async throws -> Bool {
        struct Approval: Decodable { let retailOnlinePaymentEnabled: Bool }
        let result: Approval = try await client.request(
            "/customers/\(customerId)/retail-online-payment", method: "PATCH",
            body: ["enabled": enabled], expectedServerURL: server
        )
        return result.retailOnlinePaymentEnabled
    }
}

struct CustomerRetailPaymentSection: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    let customer: Customer
    let onSaved: (Bool) -> Void
    @State private var showingConfirmation = false
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        if customer.priceLevel == .retail {
            Section(i18n.shop("Online card payments", "在线刷卡支付")) {
                if let approved = customer.retailOnlinePaymentEnabled {
                    Label(
                        approved ? i18n.shop("Approved", "已批准") : i18n.shop("Approval required", "需要批准"),
                        systemImage: approved ? "checkmark.circle.fill" : "lock.fill"
                    )
                    .foregroundStyle(approved ? Theme.success : Theme.muted)
                    if auth.has("customers.manage") {
                        let action = approved ? i18n.shop("Revoke approval", "撤销批准") : i18n.shop("Approve payments", "批准支付")
                        Button(action, role: approved ? .destructive : nil) { showingConfirmation = true }
                            .disabled(saving)
                            .confirmationDialog(action, isPresented: $showingConfirmation, titleVisibility: .visible) {
                                Button(action, role: approved ? .destructive : nil) {
                                    Task { await save(enabled: !approved) }
                                }
                                Button(i18n.shop("Cancel", "取消"), role: .cancel) {}
                            } message: {
                                Text(approved
                                     ? i18n.shop("Stop \(customer.name) from paying by card online?", "禁止 \(customer.name) 在线刷卡支付？")
                                     : i18n.shop("Allow \(customer.name) to pay by card online?", "允许 \(customer.name) 在线刷卡支付？"))
                            }
                    }
                    if saving { ProgressView() }
                } else {
                    Text(i18n.shop("Approval status unavailable", "无法获取批准状态")).foregroundStyle(Theme.muted)
                }
                if let error { InlineErrorText(message: error) }
            }
        }
    }

    @MainActor private func save(enabled: Bool) async {
        guard !saving, auth.has("customers.manage"), customer.priceLevel == .retail,
              customer.retailOnlinePaymentEnabled == !enabled else { return }
        let session = AppSessionIdentity(auth)
        saving = true
        error = nil
        defer { saving = false }
        do {
            let actual = try await CustomersAPI().setRetailOnlinePayment(customerId: customer.id, enabled: enabled, server: session.server)
            guard session.isCurrent(auth) else { return }
            onSaved(actual)
            BrowsingRecords.changed(.customer, id: customer.id)
        } catch {
            if session.isCurrent(auth) { self.error = error.localizedDescription }
        }
    }
}

struct CustomerDuplicateSection: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    let matches: [CustomerDuplicate]

    var body: some View {
        Section {
            ForEach(matches) { match in
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    if auth.has("customers.view") {
                        NavigationLink(value: AppRoute.customerDetail(id: match.id, name: match.name)) {
                            Text(match.name).bold()
                        }
                    } else {
                        Text(match.name).bold()
                    }
                    Text([match.ref, match.company, match.phone].compactMap { $0?.nilIfBlank }.joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(Theme.muted)
                    let fields = match.matchedOn.map { field in
                        switch field {
                        case "phone": return i18n.shop("phone", "电话")
                        case "taxId": return i18n.shop("tax ID", "税号")
                        default: return i18n.shop("name", "姓名")
                        }
                    }.joined(separator: ", ")
                    Text(i18n.shop("Matching \(fields)", "匹配字段：\(fields)")).font(.caption)
                }
            }
        } header: {
            Label(i18n.shop("Customer already exists", "客户已存在"), systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.warning)
        }
    }
}
