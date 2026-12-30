import SwiftUI

struct CashBalanceFilter: Equatable {
    let search: String

    init(_ text: String) {
        search = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    var valid: Bool { search.utf16.count <= 200 }

    func matching(_ accounts: [CashAccount]) -> [CashAccount] {
        guard !search.isEmpty else { return accounts }
        return accounts.filter { $0.name.lowercased().contains(search) || $0.code.lowercased().contains(search) }
    }

    var exportPath: String? {
        guard valid else { return nil }
        return AccountingRoute.query("/accounting/cash-accounts/export", ["search": search])
    }
}

/// Every page and its workbook must use the same server-side filter.
struct AccountingRecordFilter: Equatable {
    enum Kind: String {
        case supplier = "/payables/payments"
        case transfers = "/accounting/transfers"
        case expenses = "/accounting/expenses"

        var workbook: String {
            switch self {
            case .supplier: return "supplier-payments.xlsx"
            case .transfers: return "transfers.xlsx"
            case .expenses: return "operating-expenses.xlsx"
            }
        }
    }

    let kind: Kind
    var from, to: Date?
    var search = ""
    var status = ""
    var sort = "paidAt"
    var fromCode = ""
    var toCode = ""

    private var params: [String: String] {
        if kind == .supplier {
            return ["q": search, "status": status, "sort": sort]
        }
        var values = [
            "from": from.map { ShopClock.dayString(from: $0) } ?? "",
            "to": to.map { ShopClock.dayString(from: $0) } ?? ""
        ]
        if kind == .transfers {
            values["fromCode"] = fromCode
            values["toCode"] = toCode
        } else {
            values["paidFromCode"] = fromCode
            values["expenseCode"] = toCode
            values["payee"] = search
        }
        return values
    }

    var valid: Bool {
        guard search.utf16.count <= 200 else { return false }
        if kind == .supplier { return true }
        if let from, let to { return ShopClock.startOfDay(for: from) <= ShopClock.startOfDay(for: to) }
        return true
    }

    var exportPath: String { AccountingRoute.query(kind.rawValue + "/export", params) }

    func pagePath(_ page: Int, _ pageSize: Int) -> String {
        var values = params
        values["page"] = String(page)
        values["pageSize"] = String(pageSize)
        return AccountingRoute.query(kind.rawValue, values)
    }

    func load<T: Codable>(_ type: T.Type, page: Int, size: Int, client: APIClient = .shared) async throws -> Paged<T> {
        try await client.request(pagePath(page, size), cachePolicy: .reloadIgnoringLocalCacheData)
    }
}

struct AccountingRecordControls: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var lang: I18nStore
    let filter: AccountingRecordFilter
    var accounts: [CashAccount] = []
    var showsExport = true
    let apply: (AccountingRecordFilter) -> Void
    @State private var editing = false

    var body: some View {
        HStack {
            Button { editing = true } label: {
                let active = filter != .init(kind: filter.kind)
                Label(lang.accounting("Filters", "筛选"), systemImage: active ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
            }
            Spacer(minLength: 8)
            if showsExport, auth.user?.isDemo != true {
                AccountingDownload(title: lang.accounting("Export XLSX", "导出 XLSX"), path: filter.exportPath, name: filter.kind.workbook)
                    .id(filter.exportPath)
            }
        }
        .buttonStyle(.borderless)
        .frame(minHeight: 44)
        .sheet(isPresented: $editing) {
            AccountingRecordForm(draft: filter, accounts: accounts, apply: apply)
        }
    }
}

private struct AccountingRecordForm: View {
    @EnvironmentObject private var lang: I18nStore
    @Environment(\.dismiss) private var dismiss
    @State var draft: AccountingRecordFilter
    let accounts: [CashAccount]
    let apply: (AccountingRecordFilter) -> Void

    var body: some View {
        NavigationStack {
            Form {
                if draft.kind == .supplier {
                    TextField(lang.accounting("Payment number, vendor or reference", "付款单号、供应商或参考号"), text: $draft.search)
                    Picker(lang.accounting("Status", "状态"), selection: $draft.status) {
                        Text(lang.accounting("All", "全部")).tag("")
                        Text(lang.accounting("Posted", "已过账")).tag("POSTED")
                        Text(lang.accounting("Reversed", "已冲销")).tag("REVERSED")
                    }
                    Picker(lang.accounting("Sort by", "排序依据"), selection: $draft.sort) {
                        Text(lang.accounting("Payment date", "付款日期")).tag("paidAt")
                        Text(lang.accounting("Creation date", "创建日期")).tag("createdAt")
                    }
                } else {
                    Section {
                        dateField(lang.accounting("From", "开始日期"), $draft.from)
                        dateField(lang.accounting("Through", "结束日期"), $draft.to)
                        if let from = draft.from, let to = draft.to, ShopClock.startOfDay(for: from) > ShopClock.startOfDay(for: to) {
                            Text(lang.accounting("End date precedes the start date.", "结束日期早于开始日期。")).foregroundStyle(.red)
                        }
                    }
                    Section {
                        cashPicker(lang.t("accounting.cash.fromAccount"), $draft.fromCode)
                        if draft.kind == .expenses {
                            AccountingRead(path: "/accounting/expense-accounts") { (categories: [ExpenseAccount]) in
                                Picker(lang.accounting("Expense category", "开支类别"), selection: $draft.toCode) {
                                    Text(lang.t("common.all")).tag("")
                                    if !draft.toCode.isEmpty && !categories.contains(where: { $0.code == draft.toCode }) {
                                        Text(draft.toCode).tag(draft.toCode)
                                    }
                                    ForEach(categories) { category in
                                        Text("\(category.code) · \(category.name)").tag(category.code)
                                    }
                                }.pickerStyle(.navigationLink)
                            }
                            TextField(lang.accounting("Payee", "收款人"), text: $draft.search)
                        } else {
                            cashPicker(lang.t("accounting.cash.toAccount"), $draft.toCode)
                        }
                    }
                }
                if draft.search.utf16.count > 200 {
                    Text(lang.accounting("Limit your search to 200 characters.", "搜索文字最多 200 个字符。")).foregroundStyle(.red)
                }
                Button(lang.accounting("Reset filters", "重置筛选")) { draft = .init(kind: draft.kind) }
            }
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .navigationTitle(lang.accounting("Filters", "筛选"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(lang.accounting("Cancel", "取消")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(lang.accounting("Apply", "应用")) { apply(draft); dismiss() }.disabled(!draft.valid)
                }
            }
        }
    }

    private func cashPicker(_ title: String, _ code: Binding<String>) -> some View {
        Picker(title, selection: code) {
            Text(lang.t("common.all")).tag("")
            if !code.wrappedValue.isEmpty && !accounts.contains(where: { $0.code == code.wrappedValue }) {
                Text(code.wrappedValue).tag(code.wrappedValue)
            }
            ForEach(accounts) { account in
                Text("\(account.code) · \(account.name)").tag(account.code)
            }
        }.pickerStyle(.navigationLink)
    }

    @ViewBuilder private func dateField(_ title: String, _ value: Binding<Date?>) -> some View {
        Toggle(title, isOn: Binding(get: { value.wrappedValue != nil }, set: { value.wrappedValue = $0 ? Date() : nil }))
        if value.wrappedValue != nil {
            DatePicker(title, selection: Binding(get: { value.wrappedValue ?? Date() }, set: { value.wrappedValue = $0 }), displayedComponents: .date)
                .environment(\.timeZone, ShopClock.timeZone)
        }
    }
}
