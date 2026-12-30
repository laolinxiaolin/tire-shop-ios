import Charts
import SwiftUI

extension I18nStore {
    func shop(_ english: String, _ chinese: String) -> String { language == .zh ? chinese : english }
}

struct ShopVisitorReport: Decodable {
    struct Day: Decodable { let date: String; let visitors, pageViews: Int }
    struct Page: Decodable { let page: String; let visitors, pageViews: Int }
    let startDate, endDate, timezone: String
    let visitors, pageViews: Int
    let daily: [Day]
    let pages: [Page]
}

struct StorefrontVisitorsView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var days = 30
    @State private var views = false
    @State private var report: ShopVisitorReport?
    @State private var error: String?
    @State private var request = UUID()
    @State private var denied = false
    private var visitors: String { i18n.shop("Visitors", "访客") }
    private var pageViews: String { i18n.shop("Page views", "浏览量") }
    private var sectionTitle: String { i18n.shop("Storefront visitors", "商城访客") }

    var body: some View {
        Group {
            if auth.has("storefront.manage"), !denied {
                List {
                    Picker(i18n.shop("Days", "天数"), selection: $days) {
                        ForEach([7, 30, 90], id: \.self) { n in Text(i18n.shop("\(n) days", "\(n) 天")).tag(n) }
                    }.pickerStyle(.segmented)
                    if let error { InlineErrorText(message: error) }
                    if let report {
                        summary(report)
                    } else if error == nil { ProgressView() }
                }
                .refreshable { await load() }
                .task(id: "\(days)-\(scenePhase == .active)") {
                    guard scenePhase == .active else { return }
                    report = nil
                    repeat {
                        await load()
                        if denied { break }
                        do { try await Task.sleep(for: .seconds(15)) } catch { break }
                    } while !Task.isCancelled
                }
            } else { Text(i18n.shop("Access denied", "无权访问")) }
        }
        .navigationTitle(sectionTitle)
    }

    @ViewBuilder private func summary(_ data: ShopVisitorReport) -> some View {
        Section {
            LabeledContent(visitors, value: data.visitors.formatted())
            LabeledContent(pageViews, value: data.pageViews.formatted())
        } header: {
            Text("\(data.startDate) – \(data.endDate) · \(data.timezone)")
        } footer: { Text(i18n.shop("Refreshes every 15 seconds", "每 15 秒刷新一次")) }
        Section(i18n.shop("Daily traffic", "每日流量")) {
            Picker(i18n.shop("Metric", "统计指标"), selection: $views) {
                Text(visitors).tag(false)
                Text(pageViews).tag(true)
            }.pickerStyle(.segmented)
            if !data.daily.isEmpty {
                Chart(data.daily, id: \.date) { day in
                    BarMark(x: .value(i18n.shop("Date", "日期"), day.date),
                            y: .value(views ? pageViews : visitors, views ? day.pageViews : day.visitors))
                }
                .chartXAxis {
                    AxisMarks(values: Array(Set([0, data.daily.count / 2, data.daily.count - 1])).sorted().map { data.daily[$0].date }) { value in
                        AxisValueLabel { Text(String((value.as(String.self) ?? "").suffix(5))) }
                    }
                }
                .frame(height: 180)
            }
            DisclosureGroup(i18n.shop("Daily counts", "每日统计")) {
                ForEach(data.daily.reversed(), id: \.date) { day in counts(day.date, day.visitors, day.pageViews) }
            }
        }
        Section(i18n.shop("By page", "页面分布")) {
            ForEach(data.pages, id: \.page) { page in
                let names = ["home":"首页", "catalog":"目录", "product":"商品", "cart":"购物车", "checkout":"结算",
                             "orders":"订单", "account":"账户", "payment":"付款", "contact":"联系我们"]
                counts(i18n.shop(page.page.capitalized, names[page.page] ?? page.page), page.visitors, page.pageViews)
            }
        }
    }

    private func counts(_ title: String, _ unique: Int, _ views: Int) -> some View {
        LabeledContent(title) { Text("\(visitors) \(unique) · \(pageViews) \(views)").monospacedDigit() }
    }

    private func load() async {
        guard auth.has("storefront.manage"), !denied else { return }
        let id = UUID()
        request = id
        do {
            let data: ShopVisitorReport = try await APIClient.shared.request("/retail/visitor-statistics?days=\(days)", cachePolicy: .reloadIgnoringLocalCacheData)
            guard request == id, !Task.isCancelled else { return }
            report = data
            error = nil
        } catch {
            guard request == id, !Task.isCancelled else { return }
            self.error = error.localizedDescription
            report = nil
            denied = (error as? APIError)?.status == 403
        }
    }
}

struct ShopDirectory: Decodable {
    static let path = "/settings/contact-directory"
    struct Location: Decodable, Identifiable {
        let id, code, name: String
        let address, address2, city, state, postalCode: String?
        let active, published: Bool
        let salesContactIds: [String]
        var summary: String { [address, address2, city, state, postalCode].compactMap { $0?.nilIfBlank }.joined(separator: ", ") }
    }
    struct Contact: Decodable, Identifiable {
        let id, name, email, phone: String
        let published: Bool
        let warehouseIds: [String]
    }
    let publicContactUrl: String?
    let warehouses: [Location]
    let salesContacts: [Contact]
}

struct DirectoryDraft: Identifiable {
    let id = UUID()
    let warehouse: Bool
    var recordID: String?
    var fields: [String: String]
    var published: Bool
    var assignments: Set<String>
    let previous: [String]
    let originalFields: [String: String]
    let originalPublished: Bool?

    init(warehouse: Bool, location: ShopDirectory.Location? = nil, contact: ShopDirectory.Contact? = nil) {
        self.warehouse = warehouse
        recordID = location?.id ?? contact?.id
        originalPublished = location?.published ?? contact?.published
        published = originalPublished ?? true
        previous = location?.salesContactIds ?? contact?.warehouseIds ?? []
        assignments = Set(previous)
        originalFields = warehouse
            ? ["name": location?.name ?? "", "code": location?.code ?? "", "address": location?.address ?? "",
               "address2": location?.address2 ?? "", "city": location?.city ?? "", "postalCode": location?.postalCode ?? "",
               "state": location?.state ?? ""]
            : ["name": contact?.name ?? "", "email": contact?.email ?? "", "phone": contact?.phone ?? ""]
        fields = originalFields
    }

    var valid: Bool {
        (warehouse ? ["code","name"] : ["name","email","phone"]).allSatisfy { fields[$0]?.nilIfBlank != nil }
    }

    var patch: [String: JSONValue] {
        var body: [String: JSONValue] = [:]
        for (key, raw) in fields where key != "state" {
            if key == "code" && recordID != nil { continue }
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if value != originalFields[key] {
                body[key] = value.isEmpty ? .null : .string(key == "code" ? value.uppercased() : value)
            }
        }
        let keys = ["address", "city", "postalCode"]
        if warehouse, keys.contains(where: { body[$0] != nil }) {
            if keys.allSatisfy({ fields[$0]?.nilIfBlank == nil }) { body["state"] = .null }
            else if originalFields["state"]?.nilIfBlank == nil { body["state"] = .string("GA") }
        }
        if published != originalPublished { body["published"] = .bool(published) }
        if assignments != Set(previous) || (!warehouse && recordID == nil) {
            body[warehouse ? "salesContactIds" : "warehouseIds"] = .array(assignments.sorted().map(JSONValue.string))
            if recordID != nil {
                body[warehouse ? "expectedSalesContactIds" : "expectedWarehouseIds"] = .array(previous.map(JSONValue.string))
            }
        }
        return body
    }
}

struct ContactDirectoryView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @State private var directory: ShopDirectory?
    @State private var draft: DirectoryDraft?
    @State private var error: String?
    @State private var request = UUID()
    var body: some View {
        Group {
            if auth.has("warehouses.manage") {
                List {
                    if let error { InlineErrorText(message: error) }
                    if let directory {
                        if let link = directory.publicContactUrl.flatMap(URL.init(string:)), link.scheme == "https" {
                            Link(i18n.shop("View public page", "查看公开页面"), destination: link)
                        }
                        Section(i18n.shop("Warehouses", "仓库")) {
                            ForEach(directory.warehouses) { row in
                                let contacts = directory.salesContacts.filter { row.salesContactIds.contains($0.id) }.map(\.name)
                                rowButton(row.name, [row.code, row.summary, contacts.joined(separator: ", ")], row.published && row.active) {
                                    draft = DirectoryDraft(warehouse: true, location: row)
                                }
                            }
                            Button(i18n.shop("Add warehouse", "添加仓库"), systemImage: "plus") { draft = DirectoryDraft(warehouse: true) }
                        }
                        Section(i18n.shop("Sales contacts", "销售联系人")) {
                            ForEach(directory.salesContacts) { contact in
                                let locations = directory.warehouses.filter { contact.warehouseIds.contains($0.id) }.map(\.name)
                                rowButton(contact.name, [contact.phone, contact.email, locations.joined(separator: ", ")], contact.published) {
                                    draft = DirectoryDraft(warehouse: false, contact: contact)
                                }
                            }
                            Button(i18n.shop("Add sales contact", "添加销售联系人"), systemImage: "plus") { draft = DirectoryDraft(warehouse: false) }
                        }
                    } else if error == nil { ProgressView() }
                }
                .refreshable { await load() }
                .task { await load() }
                .sheet(item: $draft) { item in
                    if let directory {
                        DirectoryEditor(directory: directory, draft: item) {
                            draft = nil
                            Task { await load() }
                        }
                    }
                }
            } else { Text(i18n.shop("Access denied", "无权访问")) }
        }
        .navigationTitle(i18n.shop("Contact us", "联系我们"))
    }
    private func rowButton(_ name: String, _ lines: [String], _ visible: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.headline)
                Text(lines.filter { !$0.isEmpty }.joined(separator: "\n")).font(.subheadline).foregroundStyle(.secondary)
                Label(visible ? i18n.shop("Public", "公开") : i18n.shop("Hidden", "隐藏"),
                      systemImage: visible ? "eye" : "eye.slash").font(.caption)
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    private func load() async {
        guard auth.has("warehouses.manage") else { return }
        let id = UUID()
        request = id
        do {
            let data: ShopDirectory = try await APIClient.shared.request(ShopDirectory.path, cachePolicy: .reloadIgnoringLocalCacheData)
            guard request == id, !Task.isCancelled else { return }
            directory = data
            error = nil
        } catch {
            if request == id, !Task.isCancelled { self.error = error.localizedDescription; directory = nil }
        }
    }
}

private struct DirectoryEditor: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss
    let directory: ShopDirectory
    @State var draft: DirectoryDraft
    let saved: () -> Void
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                if let error { InlineErrorText(message: error) }
                Section {
                    if draft.warehouse { field("code", "Code", "代码").disabled(draft.recordID != nil) }
                    field("name", "Name", "名称")
                    if draft.warehouse {
                        field("address", "Street", "地址")
                        field("address2", "Unit", "楼号")
                        field("city", "City", "城市")
                        LabeledContent(i18n.shop("State", "州"), value: draft.fields["state"]?.nilIfBlank ?? "GA")
                        field("postalCode", "ZIP", "邮编")
                    } else {
                        field("email", "Email", "邮箱").keyboardType(.emailAddress).textInputAutocapitalization(.never)
                        field("phone", "Phone", "电话").keyboardType(.phonePad)
                    }
                    Toggle(i18n.shop("Publish on contact page", "在联系页面公开"), isOn: $draft.published)
                }
                Section(i18n.shop("Assignments", "关联")) {
                    if draft.warehouse {
                        ForEach(directory.salesContacts) { item in assignment(item.id, item.name, item.published) }
                    } else {
                        ForEach(directory.warehouses) { item in assignment(item.id, item.name, item.active && item.published) }
                    }
                }
            }
            .navigationTitle(draft.warehouse ? i18n.shop("Warehouse", "仓库") : i18n.shop("Sales contact", "销售联系人"))
            .navigationBarTitleDisplayMode(.inline)
            .disabled(busy)
            .interactiveDismissDisabled(busy)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(i18n.shop("Cancel", "取消")) { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(i18n.shop("Save", "保存")) { Task { await save() } }.disabled(!draft.valid || draft.patch.isEmpty || busy)
                }
            }
        }
    }

    private func field(_ key: String, _ en: String, _ zh: String) -> some View {
        LabeledContent(i18n.shop(en, zh)) {
            TextField(i18n.shop(en, zh), text: Binding(get: { draft.fields[key] ?? "" }, set: { draft.fields[key] = $0 }))
                .multilineTextAlignment(.trailing)
        }
    }

    private func assignment(_ id: String, _ title: String, _ published: Bool) -> some View {
        Toggle(published ? title : "\(title) · \(i18n.shop("Hidden", "隐藏"))", isOn: Binding(
            get: { draft.assignments.contains(id) },
            set: { if $0 { draft.assignments.insert(id) } else { draft.assignments.remove(id) } }
        ))
    }

    private func save() async {
        guard auth.has("warehouses.manage"), !busy, draft.valid else { return }
        busy = true
        defer { busy = false }
        let base = draft.warehouse ? "/warehouses" : ShopDirectory.path + "/sales-contacts"
        do {
            let _: EmptyResponse = try await APIClient.shared.request(base + (draft.recordID.map { "/" + $0 } ?? ""),
                method: draft.recordID == nil ? "POST" : "PATCH", body: draft.patch)
            saved()
        } catch { self.error = error.localizedDescription }
    }
}
