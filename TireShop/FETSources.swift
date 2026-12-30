import SwiftUI

struct FETStock: Decodable {
    let sku, location, skuId: String
    let unitCost: FETValue
    let onHand, unreviewedMovements, unrecoveredReturns, historicalReturnCount: Int
    let active: Bool
    let qty: [String: Int]
    let difference: Int?
    var identity: String { "\(skuId):\(location)" }
}

struct FETPosition: Decodable {
    struct Opening: Decodable {
        let id, createdAt, approvedById: String
        let evidence: String?
        let bookQty, countDifference: Int
    }
    struct Movement: Decodable {
        struct Provenance: Decodable {
            let movementIds, priorReviewIds: [String]?
            let bookMinusSources: Int?
        }
        let movementId: String
        let refId: String?
        let delta, remainingQty: Int
        let provenance: Provenance?
    }
    struct Credit: Decodable {
        let allocationId, sourceId, invoiceId, returnId, location: String
        let quantity: Int
    }
    struct Basis: Decodable {
        struct ReturnInfo: Decodable { let returnId: String?; let invoiceId: String }
        let returnAllocationId: String
        let recordedBasis, expectedBasis: FETValue
        let supersedingBasis, stockDelta, soldDelta: FETValue?
        let returned: ReturnInfo
        let uncertain: Bool
        let resolvedAt, reviewedById, evidence, location: String?
    }
    struct Source: Decodable, Identifiable {
        struct Correction: Decodable, Identifiable {
            let id, createdAt, userId: String
            let newRate, stockDelta, soldDelta: FETValue
            let reason, evidence: String?
            let impact: FETPreview?
        }
        let id, kind, responsibility, confirmedAt, ruleVersion: String
        let reason, evidence, purchaseOrderId, containerId, receiptEventId: String?
        let originalQty, remainingQty: Int
        let fetPerUnit, remainingFetAmount: FETValue
        let remainingDeferredFetAmount, costFetPerUnit: FETValue?
        let capitalized: Bool
        let returnDerived: Bool?
        let rateCorrections: [Correction]?
        let receiptCostComponents: [String: FETValue?]?
        var deferred: Decimal {
            remainingDeferredFetAmount?.decimal ?? (capitalized ? remainingFetAmount.decimal : 0)
        }
        var canReclass: Bool {
            returnDerived != true && deferred > 0 && ["EXEMPT", "NOT_APPLICABLE"].contains(responsibility)
        }
    }
    struct Review: Decodable, Identifiable {
        struct Snapshot: Decodable {
            let responsibility, costMode: String?
            let impact: FETPreview?
        }
        let id, kind, createdAt, userId: String
        let quantity: Int
        let reason, evidence, sourceId, newSourceId: String?
        let before, after: Snapshot?
    }
    struct Components: Decodable {
        let perUnit, total: [String: FETValue]
        let valuationVersion, roundingVersion: String
    }
    struct Invoices: Decodable { let sold, allocated, accruable: Int }
    let sku, skuId, location: String
    let bookQty, bookRevision, remaining, sourceCount, pageSize: Int
    let unitCost: FETValue
    let cutover: Opening?
    let sources: [Source]
    let pendingMovements: [Movement]
    let pooledReturns: [Credit]
    let historicalReturns: [Basis]
    let reviews: [Review]
    let componentReport: Components?
    let invoiced: Invoices?
    var inventoryValue: Decimal { Decimal(bookQty) * unitCost.decimal }
}

struct FETSourcesScreen: View {
    private struct Stocks: Decodable { let items: [FETStock]; let total, pageSize: Int }
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var lang: I18nStore
    @State private var query = ""
    @State private var location = ""
    @State private var filters: [String: String] = [:]
    @State private var page = 1
    @State private var revision = 0
    static let base = "/accounting/fet/inventory"

    var body: some View {
        List {
            if auth.has("accounting.view") && auth.has("sales.viewAll") {
                Section {
                    TextField(lang.accounting("Search SKU", "搜索 SKU"), text: $query)
                    TextField(lang.accounting("Warehouse code", "仓库编码"), text: $location)
                    Button(lang.accounting("Search", "查询")) {
                        filters = ["q": query, "location": location]; page = 1; revision += 1
                    }
                }.autocorrectionDisabled()
                AccountingRead(path: AccountingRoute.query(Self.base, filters.merging(["page": String(page)]) { _, v in v }), revision: revision) { (stocks: Stocks) in
                    Section(lang.accounting("Stock positions", "库存位置") + " · \(stocks.total)") {
                        if stocks.items.isEmpty { Text(lang.accounting("No matching stock", "无匹配库存")) }
                        ForEach(stocks.items, id: \.identity) { item in
                            NavigationLink {
                                FETStockDetail(item: item) { revision += 1 }
                            } label: { stockRow(item) }
                        }
                    }
                    AccountingPager(page: $page, total: stocks.total, size: stocks.pageSize)
                }
            }
        }
        .refreshable { revision += 1 }
        .navigationTitle(lang.accounting("FET sources", "FET 库存来源"))
    }

    private func stockRow(_ stock: FETStock) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            LabeledContent(stock.sku, value: stock.location).font(.headline)
            Text(lang.accounting("On hand", "库存") + " \(stock.onHand) · " + stock.unitCost.money)
            if stock.active {
                Text(lang.accounting("Exempt / N/A / Accrue / Pending", "免税 / 不适用 / 应计 / 待审"))
                Text(["EXEMPT", "NOT_APPLICABLE", "ACCRUE", "PENDING"].map { String(stock.qty[$0] ?? 0) }.joined(separator: " / ")).monospacedDigit()
            } else { Text(lang.accounting("Opening required", "待初始化")).foregroundStyle(.orange) }
            if let delta = stock.difference, delta != 0 {
                Text(lang.accounting("Difference", "差额") + " \(delta)").foregroundStyle(.red)
            }
            if stock.unreviewedMovements + stock.unrecoveredReturns + stock.historicalReturnCount > 0 {
                Text(lang.accounting("Movements / Returns / Historical", "变动 / 退货 / 历史") + " · \(stock.unreviewedMovements) / \(stock.unrecoveredReturns) / \(stock.historicalReturnCount)")
            }
        }.font(.subheadline)
    }
}

private enum FETStockAction: Identifiable {
    case open, review, correct(FETPosition.Source), recover(FETPosition.Credit), basis(FETPosition.Basis)
    var id: String {
        switch self {
        case .open: return "openings"
        case .review: return "reviews"
        case .correct(let s): return "receipts/" + AccountingRoute.segment(s.id) + "/rate-corrections"
        case .recover(let r): return "pooled-returns/" + AccountingRoute.segment(r.allocationId) + "/recover"
        case .basis(let r): return "historical-returns/" + AccountingRoute.segment(r.returnAllocationId) + "/basis"
        }
    }
    @MainActor func title(_ lang: I18nStore) -> String {
        switch self {
        case .open: return lang.accounting("Approve opening", "批准期初")
        case .review: return lang.accounting("Review quantity", "审核数量")
        case .correct: return lang.accounting("Correct receipt rate", "更正收货税率")
        case .recover: return lang.accounting("Recover return", "恢复退货来源")
        case .basis: return lang.accounting("Review return basis", "复核退货成本")
        }
    }
    var needsPreview: Bool {
        switch self { case .review, .correct: return true; default: return false }
    }
}

private struct FETStockDetail: View {
    let item: FETStock
    let changed: () -> Void
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var lang: I18nStore
    @State private var page = 1
    @State private var revision = 0
    @State private var action: FETStockAction?
    @State private var notice = ""
    private var adjust: Bool { auth.has("fet.adjust") && auth.user?.isDemo != true }
    private var endpoint: String {
        AccountingRoute.query(FETSourcesScreen.base + "/position", ["sku": item.sku, "location": item.location, "page": String(page)])
    }
    var body: some View {
        List {
            if !notice.isEmpty { Text(notice).foregroundStyle(.secondary) }
            if auth.has("sales.viewAll") && auth.has("accounting.view") {
                AccountingRead(path: endpoint, revision: revision) { (pos: FETPosition) in
                    overview(pos)
                        .sheet(item: $action) { choice in
                            FETStockForm(action: choice, position: pos) { text in
                                action = nil
                                notice = text
                                revision += 1
                                changed()
                            }
                        }
                    returns(pos)
                    Section(lang.accounting("Sources", "来源") + " · \(pos.sourceCount)") {
                        ForEach(pos.sources) { source in sourceRow(source) }
                    }
                    AccountingPager(page: $page, total: pos.sourceCount, size: pos.pageSize)
                    if !pos.reviews.isEmpty {
                        Section(lang.accounting("Review history", "审核历史")) {
                            ForEach(pos.reviews) { review in
                                reviewDetails(review)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(item.sku + " · " + item.location)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { revision += 1 }
    }

    private func reviewDetails(_ review: FETPosition.Review) -> some View {
        DisclosureGroup("\(review.kind) × \(review.quantity) · " + AppFormat.shortDate(review.createdAt)) {
            if review.after?.costMode == "RECLASS_DEFERRED" {
                Text(lang.accounting("Deferred FET reclassification", "递延 FET 重分类")).bold()
            }
            LabeledContent(lang.accounting("Review ID", "审核 ID"), value: review.id)
            LabeledContent(lang.accounting("Original source", "原始来源"), value: [review.sourceId, review.before?.responsibility].compactMap { $0 }.joined(separator: " · ").nilIfBlank ?? "—")
            if let source = review.newSourceId {
                LabeledContent(lang.accounting("New source", "新来源"), value: [source, review.after?.responsibility].compactMap { $0 }.joined(separator: " · "))
            }
            Text([AppFormat.dateTime(review.createdAt), review.userId, review.reason, review.evidence].compactMap { $0 }.joined(separator: "\n"))
            if let impact = review.after?.impact { FETPostingDetails(result: impact) }
        }
    }

    private func overview(_ pos: FETPosition) -> some View {
        Section {
            LabeledContent(lang.accounting("Book quantity", "账面数量"), value: "\(pos.bookQty)")
            LabeledContent(lang.accounting("Remaining sources", "剩余来源数量"), value: "\(pos.remaining)")
            LabeledContent(lang.accounting("Unit cost", "单位成本"), value: pos.unitCost.text)
            LabeledContent(lang.accounting("Inventory value", "库存价值"), value: AppFormat.money(NSDecimalNumber(decimal: pos.inventoryValue).doubleValue))
            if let opening = pos.cutover {
                LabeledContent(lang.accounting("Book quantity minus sources", "账面数量与来源差异"), value: String(pos.bookQty - pos.remaining))
                DisclosureGroup(lang.accounting("Opening", "期初") + " · " + AppFormat.shortDate(opening.createdAt)) {
                    Text("\(opening.bookQty) · Δ \(opening.countDifference)")
                    Text([opening.approvedById, opening.evidence].compactMap { $0 }.joined(separator: "\n"))
                }
                if adjust { choose(.review) }
            } else if auth.has("fet.initialize") && auth.user?.isDemo != true { choose(.open) }
            if let invoice = pos.invoiced {
                LabeledContent(lang.accounting("Sold / allocated / accruable", "已售 / 已分配 / 应计"), value: "\(invoice.sold) / \(invoice.allocated) / \(invoice.accruable)")
                LabeledContent(lang.accounting("Unallocated quantity", "未分配数量"), value: String(invoice.sold - invoice.allocated))
            }
            if let cost = pos.componentReport {
                DisclosureGroup(lang.accounting("Costs · unit / total", "成本 · 单位 / 总计")) {
                    ForEach(cost.perUnit.keys.sorted(), id: \.self) { key in
                        LabeledContent(key, value: (cost.perUnit[key]?.text ?? "—") + " / " + (cost.total[key]?.money ?? "—"))
                    }
                    Text(cost.valuationVersion + " · " + cost.roundingVersion).font(.caption)
                }
            }
        }
    }

    @ViewBuilder private func returns(_ pos: FETPosition) -> some View {
        if !pos.pendingMovements.isEmpty {
            Section(lang.accounting("Pending movements", "待审核变动")) {
                ForEach(pos.pendingMovements, id: \.movementId) { row in
                    LabeledContent(row.refId ?? row.movementId, value: "\(row.delta) · \(row.remainingQty)")
                    if let trace = row.provenance {
                        DisclosureGroup(lang.accounting("Movement history", "库存变动历史")) {
                            LabeledContent(lang.accounting("Stock movements", "库存流水"), value: trace.movementIds?.joined(separator: ", ").nilIfBlank ?? "—")
                            LabeledContent(lang.accounting("Past reviews", "历史审核"), value: trace.priorReviewIds?.joined(separator: ", ").nilIfBlank ?? "—")
                            if let delta = trace.bookMinusSources {
                                LabeledContent(lang.accounting("Difference", "差额"), value: String(delta))
                            }
                        }
                    }
                }
            }
        }
        ForEach(pos.pooledReturns, id: \.allocationId) { row in
            Section(row.returnId + " · " + row.location) {
                Text("\(row.invoiceId) × \(row.quantity)")
                LabeledContent(lang.accounting("Source ID", "来源 ID"), value: row.sourceId)
                if adjust { choose(.recover(row)) }
            }
        }
        ForEach(pos.historicalReturns, id: \.returnAllocationId) { row in
            Section(row.returned.returnId ?? row.returned.invoiceId) {
                LabeledContent(lang.accounting("Invoice", "发票"), value: row.returned.invoiceId + " · " + (row.location ?? pos.location))
                LabeledContent(lang.accounting("Recorded basis", "账面成本"), value: row.recordedBasis.money)
                if row.uncertain { Text(lang.accounting("Uncertain basis", "成本依据不确定")) }
                else { LabeledContent(lang.accounting("Expected basis", "预计成本"), value: row.expectedBasis.money) }
                if let next = row.supersedingBasis {
                    LabeledContent(lang.accounting("Corrected basis", "更正成本"), value: next.money)
                    Text(lang.accounting("Offset return credits and reverse subsequent use before voiding and reposting the return.", "冲销退货抵减并撤销后续使用，然后作废原退货并重新过账。"))
                        .font(.footnote).foregroundStyle(.orange)
                }
                if let date = row.resolvedAt {
                    Text([AppFormat.dateTime(date), row.reviewedById, row.evidence].compactMap { $0 }.joined(separator: "\n"))
                    if let stock = row.stockDelta { LabeledContent(lang.accounting("Inventory change", "库存变化"), value: stock.money) }
                    if let sold = row.soldDelta { LabeledContent(lang.accounting("Sold cost change", "销售成本变化"), value: sold.money) }
                }
                else if adjust && !row.uncertain { choose(.basis(row)) }
            }
        }
    }

    private func choose(_ choice: FETStockAction) -> some View {
        Button(choice.title(lang)) { action = choice }.buttonStyle(.borderless)
    }

    private func sourceRow(_ source: FETPosition.Source) -> some View {
        DisclosureGroup {
            Text(source.id).font(.caption.monospaced()).textSelection(.enabled)
            LabeledContent(lang.accounting("FET per tire", "单胎 FET"), value: source.responsibility == "ACCRUE" ? source.fetPerUnit.text : (source.responsibility == "PENDING" ? "—" : "0.00"))
            LabeledContent(lang.accounting("FET in unit cost", "单位成本中的 FET"), value: source.costFetPerUnit?.text ?? "—")
            LabeledContent(lang.accounting("Remaining FET", "剩余 FET"), value: source.remainingFetAmount.money)
            LabeledContent(lang.accounting("Deferred", "递延"), value: AppFormat.money(NSDecimalNumber(decimal: source.deferred).doubleValue))
            Text([AppFormat.dateTime(source.confirmedAt), source.ruleVersion, source.purchaseOrderId, source.containerId, source.receiptEventId, source.reason, source.evidence].compactMap { $0 }.joined(separator: "\n"))
            if let components = source.receiptCostComponents {
                ForEach(components.keys.sorted(), id: \.self) { key in LabeledContent(key, value: (components[key] ?? nil)?.text ?? "—") }
            }
            ForEach(source.rateCorrections ?? []) { correction in
                DisclosureGroup(lang.accounting("Rate correction", "税率更正") + " · " + correction.newRate.text) {
                    Text([AppFormat.dateTime(correction.createdAt), correction.userId, correction.id, correction.reason, correction.evidence].compactMap { $0 }.joined(separator: "\n"))
                    if let impact = correction.impact { FETPostingDetails(result: impact) }
                    else {
                        LabeledContent(lang.accounting("Inventory change", "库存变化"), value: correction.stockDelta.money)
                        LabeledContent(lang.accounting("Sold cost change", "销售成本变化"), value: correction.soldDelta.money)
                    }
                }
            }
            if adjust && source.kind == "RECEIPT" && source.responsibility == "ACCRUE" { choose(.correct(source)) }
        } label: {
            VStack(alignment: .leading) {
                Text(source.kind + " · " + source.responsibility).font(.headline)
                Text("\(source.remainingQty) / \(source.originalQty) · \(source.remainingFetAmount.money)")
            }
        }
    }
}

struct FETStockCommand: Encodable {
    let evidence: String
    var requestId, previewToken, reason, skuId, location, ruleVersion, sourceId, movementId: String?
    var kind, responsibility, reclassAccountCode: String?
    var bookQty, bookRevision, countDifference, exemptQty, accruableQty, pendingQty, quantity: Int?
    var fetPerUnit, targetDeferredFetPerUnit, newRate, totalDelta: Decimal?
    var capitalized: Bool?

    static func validOpening(book: Int, exempt: Int, accrue: Int, pending: Int, rate: Decimal, capitalized: Bool) -> Bool {
        guard [book, exempt, accrue, pending].allSatisfy({ (0...2_147_483_647).contains($0) }),
              exempt + accrue + pending == book else { return false }
        return accrue > 0 ? rate > 0 : (rate == 0 && !capitalized)
    }
}

struct FETPreview: Decodable {
    struct Journal: Decodable {
        let code: String
        let debit, credit: FETValue
    }
    let previewToken: String?
    let quantity: Int
    let stockDelta, soldDelta: FETValue
    let journalLines: [Journal]
}

private struct FETPostingDetails: View {
    @EnvironmentObject private var lang: I18nStore
    let result: FETPreview

    var body: some View {
        LabeledContent(lang.accounting("Quantity", "数量"), value: "\(result.quantity)")
        LabeledContent(lang.accounting("Inventory change", "库存变化"), value: result.stockDelta.money)
        LabeledContent(lang.accounting("Sold cost change", "销售成本变化"), value: result.soldDelta.money)
        if result.journalLines.isEmpty { Text(lang.accounting("No journal entry", "无会计分录")) }
        ForEach(Array(result.journalLines.enumerated()), id: \.offset) { _, line in
            VStack(alignment: .leading) {
                Text(line.code).bold()
                LabeledContent(lang.accounting("Debit", "借方"), value: line.debit.money)
                LabeledContent(lang.accounting("Credit", "贷方"), value: line.credit.money)
            }
        }
    }
}

private struct FETStockForm: View {
    struct Account: Decodable { let code, name: String }
    let action: FETStockAction
    let position: FETPosition
    let completed: (String) -> Void
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var lang: I18nStore
    @Environment(\.dismiss) private var dismiss
    @State private var requestID = UUID().uuidString
    @State private var count = ""
    @State private var exempt = "0"
    @State private var accrue = "0"
    @State private var pending = "0"
    @State private var rate = "0"
    @State private var total = ""
    @State private var quantity = ""
    @State private var target = ""
    @State private var kind = "CLASSIFY"
    @State private var responsibility = "EXEMPT"
    @State private var sourceID = ""
    @State private var movement = ""
    @State private var mode = "identity"
    @State private var account = ""
    @State private var capitalized = false
    @State private var evidence = ""
    @State private var reason = ""
    @State private var busy = false
    @State private var confirming = false
    @State private var preview: FETPreview?
    @State private var problem = ""
    private var source: FETPosition.Source? { position.sources.first { $0.id == sourceID } }
    private var reclass: Bool {
        kind == "CLASSIFY" && source?.canReclass == true && auth.has("accounting.manage")
    }
    private var path: String {
        if case .review = action {
            return FETSourcesScreen.base + "/" + AccountingRoute.segment(position.cutover?.id ?? "") + "/reviews"
        }
        return FETSourcesScreen.base + "/" + action.id
    }
    private var command: FETStockCommand? {
        guard let proof = evidence.nilIfBlank, proof.count <= 2000 else { return nil }
        var value = FETStockCommand(evidence: proof)
        if action.needsPreview {
            guard let reason = reason.nilIfBlank, reason.count <= 2000 else { return nil }
            value.requestId = requestID
            value.previewToken = preview?.previewToken
            value.reason = reason
        }
        let parsed = FETValue.parse(rate, places: 4)
        switch action {
        case .open:
            guard let counted = Int(count), (0...2_147_483_647).contains(counted), let free = Int(exempt),
                  let taxed = Int(accrue), let unknown = Int(pending), let n = parsed,
                  FETStockCommand.validOpening(book: position.bookQty, exempt: free, accrue: taxed, pending: unknown,
                                               rate: n, capitalized: capitalized) else { return nil }
            value.ruleVersion = "V1_OLD_FIRST_INVOICE"
            value.skuId = position.skuId
            value.location = position.location
            value.bookQty = position.bookQty
            value.bookRevision = position.bookRevision
            value.countDifference = counted - position.bookQty
            value.exemptQty = free
            value.accruableQty = taxed
            value.pendingQty = unknown
            value.capitalized = capitalized
            value.fetPerUnit = n
        case .review:
            guard let n = Int(quantity), (1...2_147_483_647).contains(n), position.cutover != nil,
                  kind == "GAIN" || source != nil else { return nil }
            value.quantity = n
            value.kind = kind
            value.sourceId = kind == "GAIN" ? nil : sourceID
            value.movementId = kind == "CLASSIFY" ? nil : movement.nilIfBlank
            value.capitalized = mode == "cost"
            if mode == "reclass" {
                guard reclass, !account.isEmpty else { return nil }
                value.responsibility = source?.responsibility
                value.fetPerUnit = 0
                value.reclassAccountCode = account
            } else {
                guard let rate = parsed, rate >= 0 else { return nil }
                value.responsibility = responsibility
                value.fetPerUnit = rate
                if kind == "CLASSIFY" && mode == "cost" && !target.isEmpty {
                    guard let newCost = FETValue.parse(target, places: 4), newCost >= 0 else { return nil }
                    value.targetDeferredFetPerUnit = newCost
                }
            }
        case .correct:
            guard let n = parsed, n > 0, let delta = FETValue.parse(total) else { return nil }
            value.newRate = n
            value.totalDelta = delta
        case .recover, .basis: break
        }
        return value
    }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section(position.sku + " · " + position.location) {
                        switch action {
                        case .open: openingFields
                        case .review: reviewFields
                        case .correct(let source):
                            Text(source.id + " · " + source.fetPerUnit.text)
                            rateField
                            TextField(lang.accounting("Total correction (+/−)", "更正总额（含正负号）"), text: $total)
                                .keyboardType(.numbersAndPunctuation)
                        case .basis(let row): Text(row.returned.invoiceId + " · " + row.recordedBasis.money + " → " + row.expectedBasis.money)
                        case .recover(let row): Text("\(row.returnId) × \(row.quantity) · \(row.location)")
                        }
                    }
                    Section {
                        if action.needsPreview { TextField(lang.accounting("Reason", "原因"), text: $reason, axis: .vertical) }
                        TextField(lang.accounting("Evidence", "凭证"), text: $evidence, axis: .vertical)
                    }
                }.disabled(preview != nil)
                if let preview {
                    Section(lang.accounting("Posting preview", "入账预览")) {
                        FETPostingDetails(result: preview)
                    }
                    Button(lang.accounting("Edit details", "编辑明细")) {
                        self.preview = nil
                        requestID = UUID().uuidString
                    }
                }
                if !problem.isEmpty { Text(problem).foregroundStyle(.red) }
                if busy { ProgressView() }
                if action.needsPreview && preview == nil {
                    Button(lang.accounting("Preview postings", "预览入账")) { Task { await submit(previewOnly: true) } }
                        .disabled(command == nil)
                } else {
                    Button(action.title(lang), role: .destructive) { confirming = true }.disabled(command == nil)
                }
            }
            .navigationTitle(action.title(lang))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(lang.accounting("Cancel", "取消")) { dismiss() }
                }
            }
            .confirmationDialog(action.title(lang), isPresented: $confirming, titleVisibility: .visible) {
                Button(lang.accounting("Confirm", "确认"), role: .destructive) { Task { await submit(previewOnly: false) } }
            } message: { Text(position.sku + " · " + position.location + "\n" + evidence) }
            .disabled(busy)
            .interactiveDismissDisabled(busy)
        }
    }

    private func field(_ label: String, _ text: Binding<String>, fractional: Bool = false) -> some View {
        LabeledContent(label) {
            TextField(label, text: text).labelsHidden().keyboardType(fractional ? .decimalPad : .numberPad).multilineTextAlignment(.trailing)
        }
    }

    private var rateField: some View {
        field(lang.accounting("FET per tire", "单胎 FET"), $rate, fractional: true)
    }

    @ViewBuilder private var openingFields: some View {
        LabeledContent(lang.accounting("Book quantity", "账面数量"), value: String(position.bookQty))
        field(lang.accounting("Physical count", "实际盘点"), $count)
        Text(lang.accounting("Allocate the full book quantity below.", "请在下方分配全部账面数量。")).font(.caption)
        field(lang.accounting("Exempt", "免税"), $exempt)
        field(lang.accounting("Accruable", "应计"), $accrue)
        field(lang.accounting("Pending", "待审"), $pending)
        rateField
        Toggle(lang.accounting("Capitalized", "资本化"), isOn: $capitalized)
    }

    @ViewBuilder private var reviewFields: some View {
        Picker(lang.accounting("Type", "类型"), selection: $kind) {
            Text(lang.accounting("Classify", "分类")).tag("CLASSIFY")
            Text(lang.accounting("Gain", "盘盈")).tag("GAIN")
            Text(lang.accounting("Loss", "盘亏")).tag("LOSS")
        }.onChange(of: kind) { mode = "identity"; movement = "" }
        if kind != "GAIN" {
            Picker(lang.accounting("Source", "来源"), selection: $sourceID) {
                Text("—").tag("")
                ForEach(position.sources) { source in
                    Text("\(source.id) · \(source.responsibility) (\(source.remainingQty))").tag(source.id)
                }
            }.onChange(of: sourceID) { mode = "identity"; account = "" }
        }
        if kind != "CLASSIFY" && !position.pendingMovements.isEmpty {
            Picker(lang.accounting("Movement", "库存变动"), selection: $movement) {
                Text("—").tag("")
                ForEach(position.pendingMovements, id: \.movementId) { row in
                    Text("\(row.refId ?? row.movementId) · \(row.delta)").tag(row.movementId)
                }
            }
        }
        field(lang.accounting("Quantity", "数量"), $quantity)
        Picker(lang.accounting("Scope", "审核范围"), selection: $mode) {
            Text(lang.accounting("Identity only", "仅修改分类")).tag("identity")
            Text(lang.accounting("Change cost", "调整成本")).tag("cost")
            if reclass { Text(lang.accounting("Reclassify deferred cost", "重分类递延成本")).tag("reclass") }
        }
        if mode == "reclass" && reclass {
            AccountingRead(path: FETSourcesScreen.base + "/reclass-accounts") { (accounts: [Account]) in
                Picker(lang.accounting("Account", "科目"), selection: $account) {
                    Text("—").tag("")
                    ForEach(accounts, id: \.code) { item in Text(item.code + " · " + item.name).tag(item.code) }
                }
            }
        } else {
            Picker(lang.accounting("Responsibility", "税务责任"), selection: $responsibility) {
                Text(lang.accounting("Exempt", "免税")).tag("EXEMPT")
                Text(lang.accounting("Not applicable", "不适用")).tag("NOT_APPLICABLE")
                Text(lang.accounting("Accrue", "应计")).tag("ACCRUE")
                Text(lang.accounting("Pending", "待审核")).tag("PENDING")
            }
            rateField
            if mode == "cost" && kind == "CLASSIFY" {
                TextField(lang.accounting("Deferred FET per tire (optional)", "递延单胎 FET（选填）"), text: $target).keyboardType(.decimalPad)
            }
        }
    }

    @MainActor private func submit(previewOnly: Bool) async {
        guard !busy, let command, auth.has("sales.viewAll"), auth.has("accounting.view"), auth.user?.isDemo != true,
              auth.has(action.id == "openings" ? "fet.initialize" : "fet.adjust"),
              previewOnly || !action.needsPreview || preview != nil else { return }
        let identity = AppSessionIdentity(auth)
        busy = true
        problem = ""
        defer { busy = false }
        do {
            if previewOnly {
                let result: FETPreview = try await APIClient.shared.request(path + "/preview", method: "POST", body: command)
                guard identity.isCurrent(auth) else { return }
                guard result.previewToken?.nilIfBlank != nil else {
                    problem = lang.accounting("Could not verify this preview. Please try again.", "无法验证预览，请重试。")
                    return
                }
                preview = result
            } else {
                let _: EmptyResponse = try await APIClient.shared.request(path, method: "POST", body: command)
                if identity.isCurrent(auth) { completed(lang.accounting("Saved", "已保存")) }
            }
        } catch {
            guard identity.isCurrent(auth) else { return }
            if (error as? APIError)?.status == 409 || (!previewOnly && ReceivingInstruction.retain(error, retry: false)) {
                completed(error.localizedDescription + " " + lang.accounting("Check the refreshed stock before continuing.", "请先核对最新库存。"))
            } else { problem = error.localizedDescription }
        }
    }
}
