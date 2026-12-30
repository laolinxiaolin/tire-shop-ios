import SwiftUI

extension I18nStore {
    func accounting(_ english: String, _ chinese: String) -> String {
        language == .zh ? chinese : english
    }
}

enum AccountingRoute {
    static func query(_ path: String, _ values: [String: String]) -> String {
        var components = URLComponents()
        components.queryItems = values.keys.sorted().compactMap { key in
            guard let v = values[key]?.nilIfBlank else { return nil }
            return URLQueryItem(name: key, value: v)
        }
        guard let query = components.percentEncodedQuery, !query.isEmpty else { return path }
        return path + "?" + query.replacingOccurrences(of: "+", with: "%2B")
    }

    static func segment(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "_-"))) ?? ""
    }
}

struct AccountingRead<Value: Decodable & Sendable, Content: View>: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var lang: I18nStore
    let path: String
    var revision = 0
    @ViewBuilder let content: (Value) -> Content
    @State private var value: Value?
    @State private var error: String?
    @State private var taskID = UUID()
    @State private var loadedKey: String?
    private var key: String { "\(auth.sessionRevision):\(revision):\(path)" }

    var body: some View {
        Group {
            if let value, loadedKey == key {
                content(value)
            } else if let error, loadedKey == key {
                ContentUnavailableView {
                    Label(lang.accounting("Couldn’t load report", "无法加载报表"), systemImage: "wifi.exclamationmark")
                } description: {
                    Text(error)
                } actions: {
                    Button(lang.accounting("Try again", "重试")) { Task { await load() } }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .task(id: key) { if loadedKey != key { await load() } }
    }

    @MainActor private func load() async {
        let id = UUID(), current = key
        taskID = id
        error = nil
        do {
            let result: Value = try await APIClient.shared.request(path, cachePolicy: .reloadIgnoringLocalCacheData)
            guard !Task.isCancelled, taskID == id, key == current else { return }
            value = result
        } catch {
            guard !Task.isCancelled, taskID == id, key == current else { return }
            value = nil
            self.error = error.localizedDescription
        }
        loadedKey = current
    }
}

struct AccountingPager: View {
    @Binding var page: Int
    let total: Int
    let size: Int
    @EnvironmentObject private var lang: I18nStore
    var body: some View {
        if total > size && size > 0 {
            HStack {
                Button { page -= 1 } label: {
                    Label(lang.accounting("Previous page", "上一页"), systemImage: "chevron.left").frame(width: 44, height: 44)
                }.disabled(page <= 1)
                Spacer()
                Text("\(page) / \((total + size - 1) / size) · \(total)").monospacedDigit()
                Spacer()
                Button { page += 1 } label: {
                    Label(lang.accounting("Next page", "下一页"), systemImage: "chevron.right").frame(width: 44, height: 44)
                }.disabled(page * size >= total)
            }.buttonStyle(.borderless).labelStyle(.iconOnly)
        }
    }
}

struct WarehousePerformanceReport: Decodable {
    struct Row: Decodable {
        let warehouseCode: String?
        let warehouseName: String?
        let netSales, costOfGoodsSold, grossProfit, containerCosts: Double
    }
    let from, to: String
    let rows: [Row]
    var warehouses: [Row] { rows.filter { $0.warehouseCode != nil && $0.warehouseName != nil } }
    // The web report excludes unassigned activity from the warehouse rollup.
    func total(_ key: KeyPath<Row, Double>) -> Double {
        warehouses.reduce(0) { $0 + ($1[keyPath: key] * 100).rounded() } / 100
    }
}

struct WarehousePerformanceScreen: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var lang: I18nStore
    @State private var from = ShopClock.monthStart()
    @State private var to = ShopClock.startOfDay()
    @State private var applied: [String: String] = [:]
    @State private var code = ""
    @State private var revision = 0
    private let path = "/accounting/reports/warehouse-performance"

    var body: some View {
        List {
            Section {
                DatePicker(lang.accounting("From", "开始日期"), selection: $from, displayedComponents: .date)
                DatePicker(lang.accounting("Through", "结束日期"), selection: $to, displayedComponents: .date)
                Button(lang.accounting("Run report", "生成报表")) {
                    applied = ["from": ShopClock.dayString(from: from), "to": ShopClock.dayString(from: to)]
                    code = ""
                    revision += 1
                }.disabled(from > to)
            }.environment(\.timeZone, ShopClock.timeZone)

            if DestinationRegistry.isVisible("warehousePerformance", auth: auth) {
                AccountingRead(path: AccountingRoute.query(path, applied), revision: revision) { (report: WarehousePerformanceReport) in
                    results(report)
                }
            }
        }
        .navigationTitle(lang.accounting("Warehouse performance", "仓库业绩"))
        .refreshable { revision += 1 }
    }

    @ViewBuilder private func results(_ report: WarehousePerformanceReport) -> some View {
        let selected = report.warehouses.first { $0.warehouseCode == code }
        Section("\(report.from) – \(report.to)") {
            if !report.warehouses.isEmpty {
                Picker(lang.accounting("Warehouse", "仓库"), selection: $code) {
                    Text(lang.accounting("Combined", "合计")).tag("")
                    ForEach(report.warehouses, id: \.warehouseCode) { row in
                        Text(row.warehouseName ?? "").tag(row.warehouseCode ?? "")
                    }
                }
                metrics(selected, report)
            }
            if report.rows.isEmpty {
                Text(lang.accounting("No activity in this period.", "此期间没有交易。"))
            } else if report.warehouses.count != report.rows.count && selected == nil {
                Text(lang.accounting("Combined figures exclude unassigned activity.", "合计不含未分配到仓库的交易。"))
                    .foregroundStyle(.secondary).font(.footnote)
            }
        }.onAppear {
            guard applied.isEmpty else { return }
            from = ShopClock.date(fromDayString: report.from) ?? from
            to = ShopClock.date(fromDayString: report.to) ?? to
        }
        if selected == nil {
            ForEach(report.rows.indices, id: \.self) { index in
                let row = report.rows[index]
                Section(row.warehouseName ?? lang.accounting("Unassigned", "未分配")) {
                    metrics(row, report)
                }
            }
        }
    }

    @ViewBuilder private func metrics(_ row: WarehousePerformanceReport.Row?, _ report: WarehousePerformanceReport) -> some View {
        LabeledContent(lang.accounting("Net sales", "净销售额"), value: AppFormat.money(row?.netSales ?? report.total(\.netSales)))
        LabeledContent(lang.accounting("Cost of goods sold", "销售成本"), value: AppFormat.money(row?.costOfGoodsSold ?? report.total(\.costOfGoodsSold)))
        LabeledContent(lang.accounting("Gross profit", "毛利润"), value: AppFormat.money(row?.grossProfit ?? report.total(\.grossProfit))).bold()
        LabeledContent(lang.accounting("Container costs", "集装箱费用"), value: AppFormat.money(row?.containerCosts ?? report.total(\.containerCosts)))
    }
}

struct StripeClearingReport: Decodable {
    struct Balance: Decodable { let code: String; let balance: Double }
    struct Payout: Decodable, Identifiable {
        let id, status, arrivalDate: String
        let amount: Double
    }
    struct Stripe: Decodable {
        let currency: String
        let available, pending, paidOut: Double
        let payouts: [Payout]
    }
    let glClearing: Balance
    let stripe: Stripe
    let difference: Double
    func amount(_ n: Double) -> String { String(format: "%.2f", n) + " " + stripe.currency.uppercased() }
}

struct StripeClearingScreen: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var lang: I18nStore
    @State private var revision = 0

    var body: some View {
        List {
            if DestinationRegistry.isVisible("stripeClearing", auth: auth) {
                AccountingRead(path: "/payments/gateway/reconciliation", revision: revision) { (data: StripeClearingReport) in
                    Section {
                        LabeledContent(lang.accounting("Clearing", "清算账户") + " · " + data.glClearing.code, value: data.amount(data.glClearing.balance)).bold()
                        LabeledContent(lang.accounting("Available", "可用"), value: data.amount(data.stripe.available))
                        LabeledContent(lang.accounting("Pending", "待结算"), value: data.amount(data.stripe.pending))
                        LabeledContent(lang.accounting("Paid to bank", "已转银行"), value: data.amount(data.stripe.paidOut))
                        LabeledContent(lang.accounting("Difference", "差额"), value: data.amount(data.difference)).bold()
                    }
                    Section(lang.accounting("Recent payouts", "近期转账")) {
                        if data.stripe.payouts.isEmpty { Text(lang.accounting("No payouts yet.", "暂无转账。")) }
                        ForEach(data.stripe.payouts) { payout in
                            VStack(alignment: .leading, spacing: 4) {
                                LabeledContent(payout.status, value: data.amount(payout.amount)).bold()
                                Text(payout.id).font(.caption.monospaced()).textSelection(.enabled)
                                Text(String(payout.arrivalDate.prefix(10))).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(lang.accounting("Stripe clearing", "Stripe 清算"))
        .refreshable { revision += 1 }
    }
}

struct AccountingDownload: View {
    let title, path, name: String
    var pathSegments: [String] = []
    @EnvironmentObject private var auth: AuthStore
    @State private var url: URL?
    @State private var busy = false
    @State private var problem: String?
    @State private var requestID = UUID()
    var body: some View {
        VStack(alignment: .leading) {
            if let url {
                ShareLink(item: url) { Label(title, systemImage: "square.and.arrow.up") }
            } else {
                Button {
                    guard !busy, auth.user != nil, auth.user?.isDemo != true else { return }
                    busy = true
                    let id = UUID()
                    requestID = id
                    let identity = AppSessionIdentity(auth)
                    Task {
                        defer { if id == requestID { busy = false } }
                        do {
                            let file = try await APIClient.shared.download(path, pathSegments: pathSegments, fileName: name, preserveFileName: true)
                            guard id == requestID, identity.isCurrent(auth), auth.user?.isDemo != true else {
                                TemporaryDownloadStore.remove(file)
                                return
                            }
                            url = file
                            problem = nil
                        } catch { if id == requestID { problem = error.localizedDescription } }
                    }
                } label: { Label(title, systemImage: "arrow.down.circle") }.disabled(busy)
            }
            if let problem { Text(problem).font(.caption).foregroundStyle(.red) }
        }
        .onChange(of: [auth.sessionRevision.uuidString, path] + pathSegments) {
            requestID = UUID()
            if let url { TemporaryDownloadStore.remove(url) }
            url = nil
            busy = false
            problem = nil
        }
        .buttonStyle(.borderless)
    }
}
