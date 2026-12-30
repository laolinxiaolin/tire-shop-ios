import SwiftUI
import UniformTypeIdentifiers

struct FETValue: Decodable {
    let decimal: Decimal
    init(from decoder: Decoder) throws {
        let box = try decoder.singleValueContainer()
        if let n = try? box.decode(Decimal.self) { decimal = n }
        else if let n = Decimal(string: try box.decode(String.self), locale: Locale(identifier: "en_US_POSIX")) { decimal = n }
        else { throw DecodingError.dataCorruptedError(in: box, debugDescription: "Invalid FET amount") }
    }
    var money: String { AppFormat.money(NSDecimalNumber(decimal: decimal).doubleValue) }
    var text: String { NSDecimalNumber(decimal: decimal).stringValue }
    static func parse(_ text: String, places: Int = 2) -> Decimal? {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard input.range(of: "^-?[0-9]{1,12}(\\.[0-9]{1,\(places)})?$", options: .regularExpression) != nil else { return nil }
        return Decimal(string: input, locale: Locale(identifier: "en_US_POSIX"))
    }
}

struct FETLedger: Decodable {
    struct Row: Decodable, Identifiable {
        let id, kind, period, location, status, responsibility, postedAt: String
        let skuId, saleId, sourceId, sourceKey: String
        let skuCode, saleRef, saleLineId, purchaseRef, customerId, invoiceId, returnId, purchaseOrderId, containerId, receiptLineId: String?
        let testInvalid: Bool?
        let evidence, reason, declarationId, originalSaleAllocationId, filingPeriod: String?
        let ruleVersion, valuationVersion, roundingVersion: String?
        let testInvalidEligible, currentAllocationVoided: Bool
        let quantity: Int
        let unitFet, amount, adjustment, effectiveAmount, filedAmount, paid, outstanding: Double
        let customerFetPerUnit: Double?
        let availableToFile, availableToSettle, correctionAmount: Decimal
        let currentSourceEffectiveAmount, currentSourcePaid, currentWaivedAdjustmentBalance: Decimal?
        var adjustable: Bool {
            !currentAllocationVoided && ["SALE", "RETURN"].contains(kind)
                && (responsibility == "ACCRUE" || (kind == "SALE" && (currentWaivedAdjustmentBalance ?? 0) > 0))
        }
        var summary: String { "\(skuCode ?? skuId) · \(saleRef ?? saleId)" }
    }
    struct Entry: Decodable, Identifiable {
        struct Attachment: Decodable, Identifiable { let id, filename: String }
        struct Event: Decodable { let operation, date, period: String; let sign: Int }
        struct Match: Decodable { let allocationId: String; let amount: FETValue }
        struct Line: Decodable, Identifiable { let id: String; let amount: FETValue }
        let id, period, createdAt: String
        let reference, evidence, reverseReason, correctionReason, reversedAt, postingPeriod: String?
        let currentlyReversed, testInvalid: Bool?
        let amount: FETValue
        let selectedAmount: FETValue?
        let lines: [Line]?
        let attachments: [Attachment]
        let events: [Event]?
        let matches: [Match]?
        var reversed: Bool { currentlyReversed == true || reversedAt != nil }
    }
    struct HistoryItem: Identifiable {
        let entry: Entry
        let event: Entry.Event?
        var id: String { entry.id + ":" + (event?.operation ?? "") }
        var period: String { event?.period ?? entry.period }
        var date: String { event?.date ?? entry.createdAt }
        var reversal: Bool { event?.operation == "REVERSAL" }
        var amount: Decimal { signed(entry.selectedAmount ?? entry.amount) }
        func signed(_ value: FETValue) -> Decimal {
            value.decimal * Decimal(event?.sign ?? 1)
        }
    }
    struct Close: Decodable {
        let period, closedAt, closedById: String
        let reason, evidence: String?
    }
    let timezone: String?
    let total: Int
    let rows: [Row]
    let reconciliation: [String: Double?]
    let declarations, payments: [Entry]
    let closedPeriods: [Close]

    // The server scopes events to the selected quarter. A reversal may be the
    // only event for a payment originally matched in an earlier quarter.
    func history(payments showPayments: Bool) -> [HistoryItem] {
        guard showPayments else { return declarations.map { HistoryItem(entry: $0, event: nil) } }
        return payments.flatMap { entry -> [HistoryItem] in
            guard let events = entry.events else { return [HistoryItem(entry: entry, event: nil)] }
            return events.map { HistoryItem(entry: entry, event: $0) }
        }.sorted { $0.date > $1.date }
    }

    static func exportPath(kind: String, filters: [String: String]) -> String {
        var values = kind == "inventory-exceptions"
            ? filters.filter { $0.key == "skuId" || $0.key == "location" }
            : filters
        values["kind"] = kind
        return AccountingRoute.query("/accounting/fet/ledger/export", values)
    }
}

struct FETMatchAllowance: Equatable {
    let limit, suggested: Decimal

    static func withinBalances(rows: [FETLedger.Row], matches: [FETInstruction.Match]) -> Bool {
        guard matches.count == rows.count else { return false }
        var net: [String: Decimal] = [:]
        for (row, match) in zip(rows, matches) {
            guard match.allocationId == row.id else { return false }
            net[row.originalSaleAllocationId ?? row.id, default: 0] += match.amount
        }
        return rows.allSatisfy { row in
            let balance = (row.currentSourceEffectiveAmount ?? 0) - (row.currentSourcePaid ?? 0)
            let matched = net[row.originalSaleAllocationId ?? row.id] ?? 0
            return matched >= min(0, balance) && matched <= max(0, balance)
        }
    }

    // Credits and payments from the same original sale share a single available balance.
    static func forRows(_ rows: [FETLedger.Row]) -> [String: Self] {
        let groups = Dictionary(grouping: rows.filter { $0.availableToSettle != 0 }) { $0.originalSaleAllocationId ?? $0.id }
        var result: [String: Self] = [:]
        for group in groups.values {
            guard let first = group.first else { continue }
            let due = (first.currentSourceEffectiveAmount ?? 0) - (first.currentSourcePaid ?? 0)
            let positive = group.filter { $0.availableToSettle > 0 }
            let credit = positive.reduce(max(0, -due)) { $0 + $1.availableToSettle }
            var used: Decimal = 0
            for row in group where row.availableToSettle < 0 {
                let limit = min(-row.availableToSettle, credit)
                let suggested = min(limit, credit - used)
                used += suggested
                result[row.id] = Self(limit: -limit, suggested: -suggested)
            }
            let payment = max(0, due) + used
            var matched: Decimal = 0
            for row in positive {
                let limit = min(row.availableToSettle, payment)
                let suggested = min(limit, payment - matched)
                matched += suggested
                result[row.id] = Self(limit: limit, suggested: suggested)
            }
        }
        return result
    }
}

enum FETAction: String, Identifiable, CaseIterable {
    case declare = "declarations", correct = "declaration-corrections", pay = "settlements"
    case offset = "offsets", adjust = "adjustments", close = "periods/close"
    var id: String { rawValue }
    var filing: Bool { self == .declare || self == .correct }
    var matching: Bool { self == .pay || self == .offset }
    var permission: String {
        switch self {
        case .declare, .correct: return "fet.confirm"
        case .pay, .offset: return "accounting.manage"
        case .adjust: return "fet.adjust"
        case .close: return "fet.close"
        }
    }
    @MainActor func title(_ l: I18nStore) -> String {
        switch self {
        case .declare: return l.accounting("Record filing", "登记申报")
        case .correct: return l.accounting("Correct filing", "更正申报")
        case .pay: return l.accounting("Record payment", "登记缴款")
        case .offset: return l.accounting("Offset credits", "抵扣贷项")
        case .adjust: return l.accounting("Adjust allocation", "调整分配")
        case .close: return l.accounting("Close quarter", "关闭季度")
        }
    }
    func allows(_ rows: [FETLedger.Row]) -> Bool {
        if self == .close { return true }
        guard let first = rows.first, rows.count <= 1_000 else { return false }
        switch self {
        case .adjust: return rows.count == 1 && first.adjustable
        case .declare: return rows.allSatisfy { $0.period == first.period && $0.availableToFile != 0 }
        case .correct: return rows.allSatisfy { $0.correctionAmount != 0 && $0.testInvalidEligible == first.testInvalidEligible }
        case .pay, .offset:
            let limits = FETMatchAllowance.forRows(rows)
            guard rows.allSatisfy({ (limits[$0.id]?.limit ?? 0) != 0 }) else { return false }
            if self == .offset {
                return rows.contains { $0.availableToSettle < 0 } && rows.contains { $0.availableToSettle > 0 }
            }
            return rows.contains { $0.availableToSettle > 0 && ($0.currentSourceEffectiveAmount ?? 0) > ($0.currentSourcePaid ?? 0) }
        case .close: return true
        }
    }
}

struct FETInstruction: Encodable {
    struct Match: Encodable {
        let allocationId: String
        let amount: Decimal
    }
    let evidence: String
    var requestId, period, reason, reference, date, allocationId: String?
    var amount: Decimal?
    var allocationIds: [String]?
    var expectedAmounts, matches: [Match]?
    var testInvalid: Bool?
}

struct FETLedgerScreen: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var lang: I18nStore
    @State private var filters: [String: String]
    @State private var draft: [String: String]
    @State private var page = 1
    @State private var revision = 0
    @State private var selected: [FETLedger.Row] = []
    @State private var action: FETAction?
    @State private var closedPeriods = Set<String>()
    @State private var ledgerTimeZone = ShopClock.timeZone
    @State private var optionsOpen = false
    @State private var notice = ""
    @State private var tab = 0
    private static let statuses = ["UNFILED", "FILED", "PARTIALLY_PAID", "PAID", "ADJUSTED", "EXEMPT", "PENDING_REVIEW", "NO_BALANCE", "REVERSED", "CORRECTION_REVIEW"]
    init(period: String? = nil, saleID: String? = nil) {
        let initial = ["period": period ?? "", "saleId": saleID ?? ""]
        _filters = State(initialValue: initial)
        _draft = State(initialValue: initial)
    }
    private var path: String {
        var params = filters
        params["page"] = String(page)
        params["pageSize"] = "50"
        return AccountingRoute.query("/accounting/fet/ledger", params)
    }

    private var availableActions: [FETAction] {
        guard auth.has("accounting.view"), auth.has("sales.viewAll"), auth.user?.isDemo != true else { return [] }
        return FETAction.allCases.filter { auth.has($0.permission) }
    }

    var body: some View {
        List {
            if auth.has("accounting.view") && auth.has("sales.viewAll") {
                filterForm
                if !notice.isEmpty { Text(notice).foregroundStyle(.secondary) }
                AccountingRead(path: path, revision: revision) { (report: FETLedger) in
                    summary(report)
                        .onAppear {
                            closedPeriods = Set(report.closedPeriods.map(\.period))
                            ledgerTimeZone = report.timezone.flatMap(TimeZone.init(identifier:)) ?? ShopClock.timeZone
                        }
                    Picker(lang.accounting("View", "查看"), selection: $tab) {
                        Text(lang.accounting("Entries", "明细")).tag(0)
                        Text(lang.accounting("Filings", "申报")).tag(1)
                        Text(lang.accounting("Payments", "缴款")).tag(2)
                    }.pickerStyle(.segmented)
                    if tab == 0 {
                        Section(lang.accounting("Allocations", "税额分配") + " · \(report.total)") {
                            if report.rows.isEmpty { Text(lang.accounting("No matching allocations", "无匹配记录")) }
                            ForEach(report.rows) { row in allocation(row) }
                        }
                        AccountingPager(page: $page, total: report.total, size: 50)
                    } else {
                        history(report, payments: tab == 2)
                    }
                    if auth.user?.isDemo != true {
                        Section {
                            DisclosureGroup(lang.accounting("Export CSV", "导出 CSV")) {
                                ForEach(["details", "summary", "exceptions", "inventory-exceptions", "payments"], id: \.self) { kind in
                                    AccountingDownload(title: exportTitle(kind),
                                                path: FETLedger.exportPath(kind: kind, filters: filters),
                                                name: "fet-\(kind).csv")
                                }
                            }
                        }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !availableActions.isEmpty {
                HStack {
                    if !selected.isEmpty {
                        Button(lang.accounting("Clear", "清空") + " (\(selected.count))") { selected = [] }
                    }
                    Spacer()
                    Menu {
                        ForEach(availableActions) { choice in
                            Button(choice.title(lang)) { action = choice }.disabled(!choice.allows(selected))
                        }
                    } label: {
                        Label(lang.accounting("Actions", "操作"), systemImage: "ellipsis.circle")
                    }.buttonStyle(.borderedProminent)
                }.padding(.horizontal).padding(.vertical, 8).background(.bar)
            }
        }
        .sheet(item: $action) { action in
            FETActionForm(action: action, rows: selected, filterPeriod: filters["period"] ?? "",
                          closedPeriods: closedPeriods, timeZone: ledgerTimeZone) { result in
                self.action = nil
                notice = result
                refresh()
            }
        }
        .refreshable { refresh() }
        .navigationTitle(lang.accounting("FET ledger", "FET 明细账"))
    }

    private func refresh() { selected = []; revision += 1 }

    private var filterForm: some View {
        Section {
            DisclosureGroup(isExpanded: $optionsOpen) {
                ForEach(["period", "location", "skuId", "saleId", "sourceId", "purchaseOrderId"], id: \.self) { key in
                    TextField(label(key), text: Binding(get: { draft[key] ?? "" }, set: { draft[key] = $0 }))
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                }
                Picker(lang.accounting("Status", "状态"), selection: Binding(get: { draft["status"] ?? "" }, set: { draft["status"] = $0 })) {
                    Text(lang.accounting("All", "全部")).tag("")
                    ForEach(Self.statuses, id: \.self) { Text($0.replacingOccurrences(of: "_", with: " ")).tag($0) }
                }
                Button(lang.accounting("Apply filters", "应用筛选")) {
                    filters = draft; page = 1; optionsOpen = false; refresh()
                }.buttonStyle(.borderless)
                Button(lang.accounting("Reset filters", "重置筛选")) {
                    draft = [:]; filters = [:]; page = 1; optionsOpen = false; refresh()
                }.buttonStyle(.borderless)
            } label: {
                Label(lang.accounting("Filters", "筛选"), systemImage: "line.3.horizontal.decrease.circle")
            }
            if let active = filters.values.filter({ $0.nilIfBlank != nil }).sorted().joined(separator: " · ").nilIfBlank {
                Text(active).font(.caption)
            }
        }
    }

    private func label(_ key: String) -> String {
        switch key {
        case "period": return lang.accounting("Quarter (2026-Q4)", "季度 (2026-Q4)")
        case "location": return lang.accounting("Warehouse", "仓库")
        case "skuId": return "SKU ID"
        case "saleId": return lang.accounting("Sale ID", "销售单 ID")
        case "sourceId": return lang.accounting("Source ID", "来源 ID")
        default: return lang.accounting("Purchase order ID", "采购单 ID")
        }
    }
    private func exportTitle(_ kind: String) -> String {
        switch kind {
        case "details": return lang.accounting("Details", "明细")
        case "summary": return lang.accounting("Summary", "汇总")
        case "exceptions": return lang.accounting("Exceptions", "异常")
        case "inventory-exceptions": return lang.accounting("Inventory exceptions", "库存异常")
        default: return lang.accounting("Payments", "缴款")
        }
    }

    private func balanceLabel(_ key: String) -> String {
        switch key {
        case "opening": return lang.accounting("Opening balance", "期初余额")
        case "accrued": return lang.accounting("Accrued", "已计提")
        case "adjustments": return lang.accounting("Adjustments", "调整金额")
        case "paid": return lang.accounting("Paid", "已缴纳")
        case "closing": return lang.accounting("Closing balance", "期末余额")
        case "glClosing": return lang.accounting("Tracked in general ledger", "总账跟踪余额")
        case "glTotalClosing": return lang.accounting("General ledger total", "总账总余额")
        case "legacyClosing": return lang.accounting("Legacy balance", "历史余额")
        case "difference": return lang.accounting("Difference", "差额")
        case "effectiveAmount": return lang.accounting("Effective amount", "有效金额")
        case "filedAmount": return lang.accounting("Filed", "已申报")
        case "availableToFile": return lang.accounting("Available to file", "可申报金额")
        case "correctionAmount": return lang.accounting("Filing correction", "申报更正金额")
        case "availableToSettle": return lang.accounting("Available to settle", "可结算金额")
        default: return key
        }
    }

    private func summary(_ report: FETLedger) -> some View {
        Section {
            LabeledContent(lang.accounting("Closing FET balance", "期末 FET 余额"), value: AppFormat.money(report.reconciliation["closing"] ?? nil)).bold()
            DisclosureGroup(lang.accounting("Reconciliation", "对账")) {
                if filters["period"]?.nilIfBlank != nil {
                    Text(lang.accounting("Balances and payments are shown at quarter end. Amounts available to file or settle use current balances.", "余额和缴款记录按季度末列示。可申报与可核销金额使用当前余额。"))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if (report.reconciliation["glClosing"] ?? nil) == nil {
                    Text(lang.accounting("Clear detail filters to compare the company ledger.", "清除明细筛选条件以查看全公司总账对账。"))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(report.reconciliation.keys.sorted(), id: \.self) { key in
                    if let amount = report.reconciliation[key] ?? nil {
                        LabeledContent(balanceLabel(key), value: AppFormat.money(amount))
                    }
                }
            }
            ForEach(report.closedPeriods, id: \.period) { period in
                DisclosureGroup(lang.accounting("Closed", "已关闭") + " · " + period.period) {
                    Text(AppFormat.dateTime(period.closedAt) + " · " + period.closedById)
                    Text([period.reason, period.evidence].compactMap { $0 }.joined(separator: "\n"))
                }
            }
        }
    }

    private func allocation(_ row: FETLedger.Row) -> some View {
        let chosen = selected.contains { $0.id == row.id }
        return DisclosureGroup {
            LabeledContent(lang.accounting("Posted", "过账日期"), value: AppFormat.dateTime(row.postedAt))
            if let filing = row.filingPeriod, filing != row.period {
                LabeledContent(lang.accounting("Filing quarter", "申报季度"), value: filing)
            }
            if row.testInvalid == true {
                Text(lang.accounting("Invalid test filing", "测试申报无效")).foregroundStyle(.orange)
            }
            LabeledContent(lang.accounting("FET per tire", "单胎 FET"), value: AppFormat.money(row.unitFet))
            if let customerFet = row.customerFetPerUnit {
                LabeledContent(lang.accounting("Customer FET per tire", "客户单胎 FET"), value: AppFormat.money(customerFet))
            }
            LabeledContent(lang.accounting("Adjusted amount", "调整后金额"), value: AppFormat.money(row.amount + row.adjustment))
            LabeledContent(balanceLabel("adjustments"), value: AppFormat.money(row.adjustment))
            LabeledContent(lang.accounting("Effective", "有效金额"), value: AppFormat.money(row.effectiveAmount))
            LabeledContent(lang.accounting("Filed", "已申报"), value: AppFormat.money(row.filedAmount))
            LabeledContent(lang.accounting("Paid", "已缴纳"), value: AppFormat.money(row.paid))
            LabeledContent(balanceLabel("availableToFile"), value: AppFormat.money(NSDecimalNumber(decimal: row.availableToFile).doubleValue))
            LabeledContent(balanceLabel("availableToSettle"), value: AppFormat.money(NSDecimalNumber(decimal: row.availableToSettle).doubleValue))
            if row.correctionAmount != 0 {
                LabeledContent(balanceLabel("correctionAmount"), value: AppFormat.money(NSDecimalNumber(decimal: row.correctionAmount).doubleValue))
            }
            sourceDetails(row)
        } label: {
            HStack {
                if availableActions.contains(where: { $0 != .close }) {
                    Button {
                        if chosen { selected.removeAll { $0.id == row.id } } else { selected.append(row) }
                    } label: {
                        Image(systemName: chosen ? "checkmark.circle.fill" : "circle").font(.title2).frame(width: 38, height: 44)
                    }.buttonStyle(.borderless).accessibilityLabel(lang.accounting("Select allocation", "选择分配") + " " + row.id)
                        .disabled(!chosen && (selected.count >= 1000 || (!row.adjustable && row.availableToFile == 0 && row.correctionAmount == 0 && row.availableToSettle == 0)))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.summary).font(.subheadline.bold())
                    Text("\(row.location) · \(row.period) · \(row.kind) × \(row.quantity)").font(.caption)
                    Text(row.status + " · " + AppFormat.money(row.outstanding)).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private func sourceDetails(_ row: FETLedger.Row) -> some View {
        if auth.has("sales.view") {
            NavigationLink(value: AppRoute.saleDetail(row.saleId)) {
                LabeledContent(lang.accounting("Sale", "销售单"), value: row.saleRef ?? row.saleId)
            }
        }
        if auth.has("purchasing.view") {
            if let order = row.purchaseOrderId {
                NavigationLink(value: AppRoute.purchaseOrderDetail(order)) {
                    LabeledContent(lang.accounting("Purchase order", "采购单"), value: row.purchaseRef ?? order)
                }
            }
            if let container = row.containerId {
                NavigationLink(value: AppRoute.containerDetail(container)) {
                    LabeledContent(lang.accounting("Container", "集装箱"), value: container)
                }
            }
        }
        Group {
            LabeledContent(lang.accounting("Source ID", "来源 ID"), value: row.sourceId)
            LabeledContent(lang.accounting("Source", "来源"), value: row.sourceKey)
            LabeledContent(lang.accounting("Allocation ID", "分配 ID"), value: row.id)
            if let original = row.originalSaleAllocationId {
                LabeledContent(lang.accounting("Original accrual", "原始计提"), value: original)
            }
            if let line = row.saleLineId { LabeledContent(lang.accounting("Sale line", "销售明细"), value: line) }
            if let customer = row.customerId { LabeledContent(lang.accounting("Customer", "客户"), value: customer) }
            if let receipt = row.receiptLineId { LabeledContent(lang.accounting("Receipt line", "收货明细"), value: receipt) }
            if let reason = row.reason { LabeledContent(lang.accounting("Reason", "原因"), value: reason) }
            if let evidence = row.evidence { LabeledContent(lang.accounting("Evidence", "凭证"), value: evidence) }
            Text([row.returnId, row.declarationId, row.ruleVersion, row.valuationVersion, row.roundingVersion].compactMap { $0 }.joined(separator: " · "))
        }.font(.caption).textSelection(.enabled)
    }

    private func history(_ report: FETLedger, payments: Bool) -> some View {
        let entries = report.history(payments: payments)
        return Section {
            if entries.isEmpty { Text(lang.accounting("No records", "暂无记录")) }
            ForEach(entries) { item in
                FETEntryView(item: item, payment: payments, closed: report.closedPeriods.contains { $0.period == (item.entry.postingPeriod ?? item.entry.period) },
                             timeZone: report.timezone.flatMap(TimeZone.init(identifier:)) ?? ShopClock.timeZone, refresh: refresh)
            }
        }
    }
}

private struct FETEntryView: View {
    let item: FETLedger.HistoryItem
    let payment, closed: Bool
    let timeZone: TimeZone
    let refresh: () -> Void
    private var entry: FETLedger.Entry { item.entry }
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var lang: I18nStore
    @State private var picking = false
    @State private var reversing = false
    @State private var reason = ""
    @State private var busy = false
    @State private var problem = ""

    private var base: String { "/accounting/fet/" }
    var body: some View {
        DisclosureGroup {
            if let date = AppFormat.date(item.date) {
                Text(AppFormat.dateTime(date, locale: lang.language.locale, timeZone: timeZone)).foregroundStyle(.secondary)
            }
            Text([entry.evidence, item.reversal ? entry.reverseReason : nil, entry.correctionReason].compactMap { $0 }.joined(separator: "\n"))
            ForEach(entry.lines ?? []) { line in
                LabeledContent(line.id, value: line.amount.money).font(.caption)
            }
            ForEach(entry.matches ?? [], id: \.allocationId) { match in
                LabeledContent(match.allocationId, value: AppFormat.money(NSDecimalNumber(decimal: item.signed(match.amount)).doubleValue)).font(.caption)
            }
            ForEach(entry.attachments) { file in
                AccountingDownload(title: file.filename, path: base + "evidence/" + AccountingRoute.segment(file.id), name: file.filename)
            }
            if auth.has(payment ? "accounting.manage" : "fet.confirm") && auth.user?.isDemo != true {
                if !closed && !item.reversal {
                    Button(lang.accounting("Attach evidence", "上传凭证")) { picking = true }.buttonStyle(.borderless)
                }
                if payment && !item.reversal && !entry.reversed {
                    Button(lang.accounting("Reverse payment…", "冲销付款…"), role: .destructive) {
                        reason = ""
                        reversing = true
                    }.buttonStyle(.borderless)
                }
            }
            if !problem.isEmpty { Text(problem).foregroundStyle(.red) }
            if busy { ProgressView() }
        } label: {
            VStack(alignment: .leading) {
                Text(entry.reference ?? entry.id).bold()
                Text(item.period + " · " + AppFormat.money(NSDecimalNumber(decimal: item.amount).doubleValue))
                    .monospacedDigit()
                if item.reversal { Text(lang.accounting("Reversal", "冲销")).foregroundStyle(.orange) }
                if payment && entry.amount.decimal == 0 { Text(lang.accounting("Noncash offset", "非现金抵扣")) }
                if entry.testInvalid == true { Text(lang.accounting("Invalid test filing", "测试申报无效")).foregroundStyle(.orange) }
                if entry.correctionReason != nil { Text(lang.accounting("Filing correction", "申报更正")) }
            }
        }.disabled(busy)
        .alert(lang.accounting("Reverse this payment?", "冲销此付款？"), isPresented: $reversing) {
            TextField(lang.accounting("Reason", "原因"), text: $reason)
            Button(lang.accounting("Cancel", "取消"), role: .cancel) {}
            Button(lang.accounting("Reverse", "冲销"), role: .destructive) {
                Task { await change(file: nil) }
            }.disabled(reason.nilIfBlank == nil)
        } message: {
            Text(lang.accounting("Full payment", "整笔付款") + " · " + entry.amount.money + " · " + (entry.reference ?? entry.id))
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.pdf, .jpeg, .png, .webP]) { result in
            do {
                let url = try result.get()
                Task { await change(file: url) }
            } catch { problem = error.localizedDescription }
        }
    }

    @MainActor private func change(file: URL?) async {
        guard !busy, auth.has("sales.viewAll"), auth.has(payment ? "accounting.manage" : "fet.confirm"),
              auth.has("accounting.view"), auth.user?.isDemo != true else { return }
        let identity = AppSessionIdentity(auth)
        busy = true
        defer { busy = false }
        let id = AccountingRoute.segment(entry.id)
        do {
            if let file, !closed, !item.reversal {
                let copy = try await UploadFilePreparation.copySecurityScopedFile(file, prefix: "fet")
                defer { try? FileManager.default.removeItem(at: copy) }
                guard identity.isCurrent(auth) else { return }
                let path = base + (payment ? "settlements/" : "declarations/") + id + "/evidence"
                let mime = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                let _: EmptyResponse = try await APIClient.shared.uploadMultipart(path, fileURL: copy, fileName: file.lastPathComponent, mimeType: mime,
                                                                                 maximumFileBytes: 5 * 1024 * 1024)
            } else if file == nil && payment && !item.reversal && !entry.reversed, let why = reason.nilIfBlank {
                let _: EmptyResponse = try await APIClient.shared.request(base + "pay/" + id + "/reverse", method: "POST", body: ["reason": why])
            }
            if identity.isCurrent(auth) { refresh() }
        } catch { problem = error.localizedDescription }
    }
}

private struct FETActionForm: View {
    let action: FETAction
    let rows: [FETLedger.Row]
    let filterPeriod: String
    let closedPeriods: Set<String>
    let timeZone: TimeZone
    let completed: (String) -> Void
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var lang: I18nStore
    @Environment(\.dismiss) private var dismiss
    @State private var period = ""
    @State private var reference = ""
    @State private var reason = ""
    @State private var evidence = ""
    @State private var amount = ""
    @State private var matched: [String: String] = [:]
    @State private var date = Date()
    @State private var invalid = false
    @State private var confirming = false
    @State private var busy = false
    @State private var requestID = UUID().uuidString
    @State private var error = ""
    @State private var limits: [String: FETMatchAllowance] = [:]
    private var waived: Decimal { rows.first?.currentWaivedAdjustmentBalance ?? 0 }
    private var needsReason: Bool { action == .adjust || action == .correct || action == .close }
    private var requiredInvalid: Bool { action == .correct && rows.allSatisfy(\.testInvalidEligible) }

    private var instruction: FETInstruction? {
        guard let proof = evidence.nilIfBlank, evidence.count <= 2000, action.allows(rows) else { return nil }
        var result = FETInstruction(evidence: proof)
        if action != .close { result.requestId = requestID }
        if action != .adjust {
            guard period.range(of: "^[0-9]{4}-Q[1-4]$", options: .regularExpression) != nil else { return nil }
            if action == .correct && closedPeriods.contains(period) { return nil }
            result.period = period
        }
        if action.filing || action.matching {
            guard let ref = reference.nilIfBlank, ref.count <= 200 else { return nil }
            result.reference = ref
        }
        if needsReason {
            guard let why = reason.nilIfBlank, why.count <= 2000 else { return nil }
            result.reason = why
        }
        if action.filing {
            result.allocationIds = rows.map(\.id)
            result.expectedAmounts = rows.map {
                .init(allocationId: $0.id, amount: action == .correct ? $0.correctionAmount : $0.availableToFile)
            }
            if action == .correct {
                guard !requiredInvalid || invalid else { return nil }
                result.testInvalid = invalid
            }
        }
        if action == .adjust || action.matching { result.date = ShopClock.dayString(from: date, in: timeZone) }
        if action == .adjust {
            guard let n = FETValue.parse(amount), n != 0, waived <= 0 || (n < 0 && n >= -waived) else { return nil }
            result.amount = n
            result.allocationId = rows.first?.id
        }
        if action.matching {
            var matches: [FETInstruction.Match] = []
            for row in rows {
                guard let n = FETValue.parse(matched[row.id] ?? ""), let limit = limits[row.id]?.limit,
                      limit < 0 ? (n < 0 && n >= limit) : (n > 0 && n <= limit) else { return nil }
                matches.append(.init(allocationId: row.id, amount: n))
            }
            let total = matches.reduce(Decimal.zero) { $0 + $1.amount }
            guard FETMatchAllowance.withinBalances(rows: rows, matches: matches),
                  action == .offset ? total == 0 : total > 0 else { return nil }
            result.matches = matches
        }
        return result
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if action == .correct || action == .close {
                        TextField(lang.accounting("Quarter (2026-Q4)", "季度 (2026-Q4)"), text: $period).textInputAutocapitalization(.characters)
                    } else if action != .adjust { LabeledContent(lang.accounting("Quarter", "季度"), value: period) }
                    if action.matching || action == .adjust {
                        DatePicker(lang.accounting("Date", "日期"), selection: $date, displayedComponents: .date).environment(\.timeZone, timeZone)
                    }
                    if action.matching || action.filing {
                        TextField(lang.accounting("Reference", "参考编号"), text: $reference)
                    }
                    if needsReason { TextField(lang.accounting("Reason", "原因"), text: $reason, axis: .vertical) }
                    TextField(lang.accounting("Evidence", "凭证"), text: $evidence, axis: .vertical)
                    if requiredInvalid { Toggle(lang.accounting("Mark invalid test filing", "标记为无效测试申报"), isOn: $invalid) }
                    if action == .adjust { TextField(lang.accounting("Signed amount", "调整金额（含正负号）"), text: $amount).keyboardType(.numbersAndPunctuation) }
                }
                if action != .close {
                    Section(lang.accounting("Selected entries", "已选记录")) {
                        ForEach(rows) { row in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(row.summary).font(.subheadline.bold())
                                Text(row.id).font(.caption)
                                if action.matching, let limit = limits[row.id] {
                                    Text(lang.accounting("Limit", "上限") + " · " + NSDecimalNumber(decimal: limit.limit).stringValue)
                                    TextField(lang.accounting("Match", "匹配金额"), text: Binding(get: { matched[row.id] ?? "" }, set: { matched[row.id] = $0 }))
                                        .keyboardType(.numbersAndPunctuation).textFieldStyle(.roundedBorder)
                                } else if action.filing {
                                    Text(AppFormat.money(NSDecimalNumber(decimal: action == .correct ? row.correctionAmount : row.availableToFile).doubleValue))
                                }
                            }
                        }
                    }
                }
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
                Button(action.title(lang)) { confirming = true }.disabled(instruction == nil)
            }
            .navigationTitle(action.title(lang))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(lang.accounting("Cancel", "取消")) { dismiss() } }
            }
            .disabled(busy)
            .interactiveDismissDisabled(busy)
            .confirmationDialog(action.title(lang), isPresented: $confirming, titleVisibility: .visible) {
                Button(lang.accounting("Confirm", "确认"), role: .destructive) { Task { await save() } }
            } message: { Text(confirmation) }
        }.task {
            period = action == .close ? filterPeriod : rows.map { action.matching ? ($0.filingPeriod ?? $0.period) : $0.period }.max() ?? ""
            if action == .correct && closedPeriods.contains(period) {
                let calendar = ShopClock.calendar(in: timeZone)
                let current = "\(calendar.component(.year, from: date))-Q\((calendar.component(.month, from: date) + 2) / 3)"
                period = current >= period && !closedPeriods.contains(current) ? current : ""
            }
            if action == .adjust && waived > 0 { amount = NSDecimalNumber(decimal: -waived).stringValue }
            limits = FETMatchAllowance.forRows(rows)
            matched = limits.mapValues { NSDecimalNumber(decimal: $0.suggested).stringValue }
        }
    }

    private var confirmation: String {
        let command = instruction
        let amounts = command?.matches ?? command?.expectedAmounts ?? []
        let total = amounts.reduce(Decimal.zero) { $0 + $1.amount }
        let sum = amounts.isEmpty ? amount : AppFormat.money(NSDecimalNumber(decimal: total).doubleValue)
        return [period, command?.date ?? "", reference, sum, reason, evidence].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    @MainActor private func save() async {
        guard !busy, auth.has(action.permission), auth.has("accounting.view"), auth.has("sales.viewAll"),
              auth.user?.isDemo != true, let body = instruction else { return }
        busy = true
        defer { busy = false }
        let identity = AppSessionIdentity(auth)
        do {
            let _: EmptyResponse = try await APIClient.shared.request("/accounting/fet/" + action.rawValue, method: "POST", body: body)
            if identity.isCurrent(auth) { completed(lang.accounting("Saved", "已保存")) }
        } catch {
            guard identity.isCurrent(auth) else { return }
            if (error as? APIError)?.status == 409 || ReceivingInstruction.retain(error, retry: false) {
                completed(error.localizedDescription + " " + lang.accounting("Check the refreshed ledger before proceeding.", "请先核对最新明细。"))
            } else { self.error = error.localizedDescription }
        }
    }
}
