import SwiftUI

extension Notification.Name {
    static let inventoryCountChanged = Notification.Name("tireShop.inventoryCountChanged")
}

extension InventoryCountDetail {
    // The list includes _count. The detail route includes the actual lines instead.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        ref = try c.decodeIfPresent(String.self, forKey: .ref)
        status = try c.decode(String.self, forKey: .status)
        scopeCategory = try c.decodeIfPresent(String.self, forKey: .scopeCategory)
        scopePosition = try c.decodeIfPresent(String.self, forKey: .scopePosition)
        location = try c.decode(String.self, forKey: .location)
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
        costVariance = try c.decodeIfPresent(String.self, forKey: .costVariance)
        pendingApproval = try c.decodeIfPresent(Bool.self, forKey: .pendingApproval)
        sheetRevision = try c.decodeIfPresent(Int.self, forKey: .sheetRevision)
        postedAt = try c.decodeIfPresent(String.self, forKey: .postedAt)
        voidedAt = try c.decodeIfPresent(String.self, forKey: .voidedAt)
        createdAt = try c.decode(String.self, forKey: .createdAt)
        lines = try c.decode([InventoryCountLine].self, forKey: .lines)
        count = try c.decodeIfPresent(CountLines.self, forKey: .count) ?? CountLines(lines: lines.count)
        guard Set(lines.map(\.id)).count == lines.count,
              lines.allSatisfy({ $0.countId == id }),
              sheetRevision == nil || reviewedRevision == sheetRevision else {
            throw DecodingError.dataCorruptedError(forKey: .lines, in: c, debugDescription: "Inconsistent count revision")
        }
    }

    var reviewedRevision: Int? {
        var result = 0
        for line in lines {
            guard let version = line.entryVersion, version >= 0, version <= Int.max - result else { return nil }
            result += version
        }
        return result
    }

    var canPost: Bool {
        status == "OPEN" && pendingApproval != true && lines.contains { $0.countedQty != nil }
            && !lines.contains { $0.needsRecount == true }
            && (sheetRevision == nil || sheetRevision == reviewedRevision)
    }

    /// A stock movement can require a fresh physical count even if nobody
    /// modified the sheet. Keep other drafts when the issued entries still match.
    func sameEntries(as previous: Self) -> Bool {
        guard id == previous.id, location == previous.location, status == previous.status,
              lines.count == previous.lines.count else { return false }
        let old = Dictionary(previous.lines.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return lines.allSatisfy { line in
            guard let baseline = old[line.id] else { return false }
            return baseline.skuId == line.skuId && baseline.expectedQty == line.expectedQty
                && baseline.bookRevision == line.bookRevision && baseline.entryVersion == line.entryVersion
                && baseline.countedQty == line.countedQty && baseline.countExpr == line.countExpr
        }
    }

    /// A failed batch may already have committed some rows. Accept only the
    /// previous values or the exact edits submitted for those rows.
    func matches(_ previous: InventoryCountDetail, edits: [String: String], requireSaved: Bool,
                 recount: String? = nil) -> Bool {
        guard id == previous.id, status == previous.status, location == previous.location,
              scopeCategory == previous.scopeCategory, scopePosition == previous.scopePosition,
              costVariance == previous.costVariance, lines.count == previous.lines.count,
              pendingApproval != true else { return false }
        let old = Dictionary(previous.lines.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard old.count == lines.count, Set(lines.map(\.id)).count == lines.count,
              edits.keys.allSatisfy({ old[$0] != nil }) else { return false }
        return lines.allSatisfy { row in
            guard let baseline = old[row.id], baseline.countId == row.countId, baseline.skuId == row.skuId else { return false }
            let unchangedBook = baseline.expectedQty == row.expectedQty && baseline.unitCost == row.unitCost
                && baseline.bookRevision == row.bookRevision
            if let raw = edits[row.id], let value = InventoryCountExpression(raw),
               value.expression == row.countExpr, value.quantity == row.countedQty {
                if baseline.entryVersion == nil && row.entryVersion == nil { return unchangedBook }
                if let version = baseline.entryVersion, version < Int.max, row.entryVersion == version + 1 {
                    if row.id == recount {
                        return baseline.needsRecount == true && baseline.recountRevision != nil
                            && row.bookRevision == baseline.recountRevision && row.needsRecount != true
                    }
                    return unchangedBook
                }
            }
            return (!requireSaved || edits[row.id] == nil) && row == baseline
        }
    }
}

struct InventoryCountExpression: Encodable, Equatable {
    let expression: String?
    let quantity: Int?
    let entryVersion, bookRevision, recountRevision: Int?

    init?(_ raw: String, line: InventoryCountLine? = nil, recount: Bool = false) {
        expression = raw.nilIfBlank
        entryVersion = line?.entryVersion
        bookRevision = line?.bookRevision
        recountRevision = recount ? line?.recountRevision : nil
        if recount {
            guard line?.needsRecount == true, expression != nil, entryVersion != nil, recountRevision != nil else { return nil }
        } else if line?.needsRecount == true, expression != nil { return nil }
        guard let expression else { quantity = nil; return }
        var sum = 0
        for term in expression.split(separator: "+", omittingEmptySubsequences: false) {
            let digits = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard digits.utf8.allSatisfy({ (48...57).contains($0) }), let value = Int32(digits),
                  Int(value) <= Int(Int32.max) - sum else { return nil }
            sum += Int(value)
        }
        quantity = sum
    }

    enum CodingKeys: String, CodingKey { case countExpr, countedQty, entryVersion, bookRevision, recountRevision }
    func encode(to encoder: Encoder) throws {
        var body = encoder.container(keyedBy: CodingKeys.self)
        if let entryVersion {
            try body.encode(entryVersion, forKey: .entryVersion)
            try body.encode(bookRevision, forKey: .bookRevision)
            try body.encodeIfPresent(recountRevision, forKey: .recountRevision)
        }
        if let expression { try body.encode(expression, forKey: .countExpr) }
        else {
            try body.encodeNil(forKey: .countExpr)
            try body.encodeNil(forKey: .countedQty)
        }
    }
}

struct InventoryCountProgress {
    var counted = 0
    var missing = 0
    var invalid = 0
    var delta = 0
    var cost: Decimal? = .zero
    var recounts = 0

    init(lines: [InventoryCountLine], edits: [String: String]) {
        for line in lines {
            if line.needsRecount == true { recounts += 1 }
            let value: Int?
            if let raw = edits[line.id] {
                guard let parsed = InventoryCountExpression(raw) else { invalid += 1; continue }
                value = parsed.quantity
            } else { value = line.countedQty }
            guard let value else { missing += 1; continue }
            counted += 1
            let difference = value - line.expectedQty
            delta += difference
            if let total = cost, let variance = InventoryValuation.variance(before: line.expectedQty, after: value, unitCost: line.unitCost) {
                cost = total + variance
            } else {
                cost = nil
            }
        }
    }
}

private extension InventoryCountLine {
    var entry: String { countExpr ?? countedQty.map(String.init) ?? "" }
}

struct InventoryCountSaveResult: Decodable {
    let id, countId: String
    let countExpr: String?
    let countedQty, entryVersion, bookRevision: Int?

    func accepts(_ draft: InventoryCountExpression, count: String, line: String) -> Bool {
        guard id == line, countId == count, countedQty == draft.quantity, countExpr == draft.expression else { return false }
        guard let version = draft.entryVersion else { return entryVersion == nil }
        return version < Int.max && entryVersion == version + 1
            && bookRevision == (draft.recountRevision ?? draft.bookRevision)
    }
}

struct InventoryCountActionResult: Codable { let id, status: String }

struct InventoryCountDetailNativeView: View {
    let id: String
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore

    var body: some View {
        Group {
            if auth.has("inventory.count.view") {
                InventoryCountEditor(id: id).id(AppSessionIdentity(auth))
            } else {
                ContentUnavailableView(i18n.plan("Access required", "无访问权限"), systemImage: "lock")
            }
        }.navigationTitle(i18n.plan("Inventory count", "库存盘点"))
            .navigationBarTitleDisplayMode(.inline)
    }
}

private struct InventoryCountEditor: View {
    let id: String
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss
    @State private var count: InventoryCountDetail?
    @State private var edits = [String: String]()
    @State private var pending: String?
    @State private var search = ""
    @State private var filter = "all"
    @State private var errorText: String?
    @State private var notice: String?
    @State private var busy = false
    @State private var session: AppSessionIdentity?
    @State private var askPost = false
    @State private var askDelete = false
    @State private var askReverse = false
    @State private var askDiscard = false
    @State private var reason = ""

    private var allowed: Bool { session?.isCurrent(auth) == true && auth.has("inventory.count.view") }
    private var manage: Bool { allowed && auth.has("inventory.count.manage") && auth.user?.isDemo != true }
    private var post: Bool { allowed && auth.canActOrRequest("inventory.count.post") && auth.user?.isDemo != true }
    private var editable: Bool { manage && count?.status == "OPEN" && pending == nil }
    private var progress: InventoryCountProgress { .init(lines: count?.lines ?? [], edits: edits) }

    var body: some View {
        List {
            if busy { ProgressView() }
            if let notice { Text(notice).foregroundStyle(Theme.primary) }
            if let errorText {
                InlineErrorText(message: errorText)
                Button(i18n.plan("Reload", "重新加载")) { refresh() }
            }
            if let count {
                summary(count)
                actions(count)
                entries(count)
            }
        }
        .disabled(busy)
        .searchable(text: $search, prompt: i18n.plan("SKU, brand, size or model", "SKU、品牌、规格或型号"))
        .toolbar {
            if let count {
                ToolbarItem(placement: .topBarTrailing) { InventoryCountPrintButton(count: count) }
            }
        }
        .task {
            session = AppSessionIdentity(auth)
            if count == nil { await run(.reload) }
        }
        .refreshable { if edits.isEmpty { await run(.reload) } else { askDiscard = true } }
        .alert(i18n.plan("Post inventory count?", "盘点过账？"), isPresented: $askPost) {
            Button(i18n.plan("Post", "过账")) { Task { await run(.post) } }
            Button(i18n.plan("Cancel", "取消"), role: .cancel) {}
        } message: {
            Text(i18n.plan("Save all entries and reconcile \(progress.counted) lines against current stock. \(progress.missing) blank lines will be skipped.",
                           "保存所有录入并按当前库存调整 \(progress.counted) 行。跳过 \(progress.missing) 个空白行。"))
        }
        .alert(i18n.plan("Reverse this posted count?", "冲正已过账盘点？"), isPresented: $askReverse) {
            TextField(i18n.plan("Reason (optional)", "原因（选填）"), text: $reason)
            Button(i18n.plan("Reverse", "冲正"), role: .destructive) { Task { await run(.reverse) } }
            Button(i18n.plan("Cancel", "取消"), role: .cancel) { reason = "" }
        } message: { Text(i18n.plan("This offsets posted stock movements and journal entries.", "将冲销已过账库存变动和会计分录。")) }
        .alert(i18n.plan("Delete open count and all entries?", "删除未过账盘点及全部明细？"), isPresented: $askDelete) {
            Button(i18n.plan("Delete", "删除"), role: .destructive) { Task { await run(.delete) } }
            Button(i18n.plan("Cancel", "取消"), role: .cancel) {}
        }
        .alert(i18n.plan("Discard unsaved entries and reload?", "放弃未保存的录入并重新加载？"), isPresented: $askDiscard) {
            Button(i18n.plan("Discard", "放弃"), role: .destructive) { Task { await run(.reload) } }
            Button(i18n.plan("Cancel", "取消"), role: .cancel) {}
        }
    }

    private func summary(_ count: InventoryCountDetail) -> some View {
        let summary = progress
        let scope = [count.scopeCategory, count.scopePosition].compactMap { $0 }.joined(separator: " · ")
        return Section {
            LabeledContent(count.ref ?? count.id, value: i18n.planStatus(count.status)).font(.headline)
            LabeledContent(i18n.plan("Warehouse", "仓库"), value: count.location)
            LabeledContent(i18n.plan("Scope", "范围"), value: scope.nilIfBlank ?? i18n.plan("All", "全部"))
            LabeledContent(i18n.plan("Created", "创建时间"), value: AppFormat.dateTime(count.createdAt))
            if let date = count.postedAt { LabeledContent(i18n.plan("Posted", "过账时间"), value: AppFormat.dateTime(date)) }
            if let date = count.voidedAt { LabeledContent(i18n.plan("Reversed", "冲正时间"), value: AppFormat.dateTime(date)) }
            if let notes = count.notes { Text(notes) }
            LabeledContent(i18n.plan("Counted", "已盘点"), value: "\(summary.counted) / \(count.lines.count)")
            LabeledContent(i18n.plan("Uncounted", "未盘点"), value: String(summary.missing))
            LabeledContent(i18n.plan("Unit variance", "数量差异"), value: String(summary.delta))
            if auth.canViewCost, let cost = summary.cost {
                LabeledContent(i18n.plan("Estimated variance", "预计差额"), value: InventoryValuation.display(cost))
            }
            if auth.canViewCost, count.status != "OPEN", let cost = count.costVariance {
                LabeledContent(i18n.plan("Posted variance", "过账差异"), value: AppFormat.money(cost))
            }
            if summary.recounts > 0 {
                Button(i18n.plan("Recount required · \(summary.recounts)", "需重新盘点 · \(summary.recounts)")) {
                    filter = "recount"
                    search = ""
                }.foregroundStyle(Theme.warning)
            }
            if summary.invalid > 0 {
                Text(i18n.plan("\(summary.invalid) invalid entries", "\(summary.invalid) 个无效输入")).foregroundStyle(Theme.danger)
            }
        }
    }

    private func actions(_ count: InventoryCountDetail) -> some View {
        Section {
            if let pending {
                Label(i18n.plan("Pending approval", "等待审批") + (pending.isEmpty ? "" : " · " + pending), systemImage: "clock")
            } else {
                if editable && !edits.isEmpty {
                    Button(i18n.plan("Save \(edits.count) entries", "保存 \(edits.count) 项")) { Task { await run(.save) } }
                        .disabled(progress.invalid > 0 || count.lines.contains { $0.needsRecount == true && edits[$0.id]?.nilIfBlank != nil })
                }
                if post && count.status == "OPEN" {
                    let summary = progress
                    Button(i18n.plan("Post count", "盘点过账")) { askPost = true }
                        .disabled(summary.invalid > 0 || summary.recounts > 0 || summary.counted == 0)
                    if summary.counted == 0 {
                        Text(i18n.plan("Enter at least one quantity before posting.", "请先录入至少一项盘点数量。"))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if post && count.status == "POSTED" {
                    Button(i18n.plan("Reverse count", "冲正盘点"), role: .destructive) { askReverse = true }
                }
                if editable {
                    Button(i18n.plan("Delete open count", "删除未过账盘点"), role: .destructive) { askDelete = true }
                }
            }
        }
    }

    private func entries(_ count: InventoryCountDetail) -> some View {
        let filtered = count.lines.filter { line in
            let label = [line.sku.sku, line.sku.brand, line.sku.model, line.sku.size].joined(separator: " ")
            guard search.isEmpty || label.localizedCaseInsensitiveContains(search) else { return false }
            let parsed = InventoryCountExpression(edits[line.id] ?? line.entry)
            if filter == "recount" { return line.needsRecount == true }
            if filter == "missing" { return line.countedQty == nil || edits[line.id] != nil }
            if filter == "changed" { return edits[line.id] != nil }
            if filter == "variance" { return edits[line.id] != nil || (parsed?.quantity.map { $0 != line.expectedQty } ?? false) }
            return true
        }
        return Section {
            Picker(i18n.plan("Show", "显示"), selection: $filter) {
                Text(i18n.plan("All", "全部")).tag("all")
                Text(i18n.plan("Uncounted", "未盘点")).tag("missing")
                Text(i18n.plan("Unsaved", "未保存")).tag("changed")
                Text(i18n.plan("Variance", "有差异")).tag("variance")
                Text(i18n.plan("Needs recount", "需要复盘")).tag("recount")
            }
            ForEach(filtered) { line in
                InventoryEntryRow(line: line, editable: editable, edited: edits[line.id] != nil,
                    text: Binding(get: { edits[line.id] ?? line.entry }, set: { value in
                        edits[line.id] = value == line.entry ? nil : value
                    }), save: { Task { await run(.line(line.id)) } },
                    recount: { Task { await run(.recount(line.id)) } })
            }
        } header: { Text(i18n.plan("Lines", "明细") + " · \(filtered.count)") }
    }

    private enum Action: Equatable { case reload, save, line(String), recount(String), post, reverse, delete }

    private func fetch() async throws -> InventoryCountDetail {
        let value = try await InventoryCountsAPI().get(id: id)
        guard value.id == id, !auth.isLocal || value.location == auth.localWarehouseCode,
              auth.user?.warehouseScope == nil || value.sheetRevision != nil else { throw URLError(.badServerResponse) }
        return value
    }

    private func pendingId() async -> String? {
        guard let list = try? await ApprovalsAPI().list(status: "PENDING", pageSize: 50) else { return pending }
        return list.items.first { item in
            item.entityId == id && ["inventory.count.post", "inventory.count.reverse"].contains(item.action)
        }?.id
    }

    private func refresh() {
        if edits.isEmpty { Task { await run(.reload) } } else { askDiscard = true }
    }

    @MainActor private func run(_ action: Action) async {
        guard !busy, allowed else { return }
        busy = true
        defer { busy = false }
        errorText = nil
        notice = nil
        do {
            let fresh = try await fetch()
            guard allowed, !Task.isCancelled else { return }
            let outstanding: String?
            if let flag = fresh.pendingApproval { outstanding = flag ? "" : nil }
            else { outstanding = await pendingId() }
            guard allowed, !Task.isCancelled else { return }
            pending = outstanding
            if action == .reload {
                count = fresh
                edits = [:]
                return
            }
            let recountID: String?
            if case .recount(let key) = action { recountID = key } else { recountID = nil }
            var reviewed = action == .delete ? [:] : edits
            if let recountID, reviewed[recountID] == nil {
                reviewed[recountID] = count?.lines.first { $0.id == recountID }?.entry
            }
            guard let current = count, fresh.matches(current, edits: reviewed,
                                                   requireSaved: false, recount: recountID), pending == nil else {
                if let previous = count, fresh.sameEntries(as: previous) { count = fresh }
                errorText = i18n.plan("Count changed or approval pending. Reload before continuing.", "盘点已变更或正在等待审批，请刷新。")
                return
            }
            let api = InventoryCountsAPI()
            count = fresh
            if action == .delete {
                guard editable else { return }
                let result = try await api.remove(id: id, sheetRevision: fresh.reviewedRevision)
                guard allowed, result.ok == true else { return }
                changed()
                dismiss()
                return
            }
            if case .reverse = action {
                guard post, fresh.status == "POSTED" else { return }
            } else {
                guard editable || (action == .post && post && edits.isEmpty && fresh.status == "OPEN") else { return }
                if action == .post && !post { return }
                var changes = edits.filter { key, _ in
                    if case .line(let lineID) = action { return key == lineID }
                    if let recountID { return key == recountID }
                    return true
                }
                let rows = Dictionary(uniqueKeysWithValues: fresh.lines.map { ($0.id, $0) })
                if let recountID, let row = rows[recountID] {
                    if row.needsRecount != true {
                        edits.removeValue(forKey: recountID)
                        notice = i18n.shop("Recount saved", "重新盘点已保存")
                        return
                    }
                    changes[recountID] = edits[recountID] ?? row.entry
                }
                // A previous request may have finished despite a lost response.
                for (key, value) in changes where rows[key]?.entry == value && key != recountID {
                    changes.removeValue(forKey: key)
                    edits.removeValue(forKey: key)
                }
                guard changes.values.allSatisfy({ InventoryCountExpression($0) != nil }) else { return }
                for (key, value) in changes.sorted(by: { $0.key < $1.key }) {
                    guard editable, !Task.isCancelled, let row = rows[key],
                          let body = InventoryCountExpression(value, line: row, recount: key == recountID) else { return }
                    let reply = try await api.updateLine(id: id, lineId: key, body: body, server: session?.server)
                    guard allowed else { return }
                    guard reply.accepts(body, count: id, line: key) else { throw URLError(.badServerResponse) }
                }
                if !changes.isEmpty {
                    let saved = try await fetch()
                    guard allowed, !Task.isCancelled else { return }
                    changed()
                    guard saved.matches(fresh, edits: changes, requireSaved: true, recount: recountID) else {
                        errorText = i18n.plan("Entries changed. Review before posting.", "盘点明细已变更，请重新核对。")
                        return
                    }
                    count = saved
                    for key in changes.keys { edits.removeValue(forKey: key) }
                    notice = i18n.plan("Entries saved", "录入已保存")
                }
                if action != .post { return }
            }
            guard allowed, post, !Task.isCancelled, edits.isEmpty else { return }
            let result: ImmediateOrApproval<InventoryCountActionResult>
            if action == .post {
                guard let count, count.canPost else { return }
                result = try await api.post(id: id, sheetRevision: count.reviewedRevision, server: session?.server)
            } else {
                result = try await api.reverse(id: id, reason: reason.nilIfBlank, server: session?.server)
            }
            guard allowed else { return }
            reason = ""
            changed()
            switch result {
            case .approval(let request): pending = request.id
            case .immediate(let reply):
                guard reply.id == id, reply.status == (action == .post ? "POSTED" : "VOIDED") else { throw URLError(.badServerResponse) }
                let refreshed = try await fetch()
                if allowed { count = refreshed }
            }
        } catch {
            guard allowed, !Task.isCancelled else { return }
            errorText = error.localizedDescription
            if let problem = error as? APIError {
                if [403, 404].contains(problem.status) {
                    count = nil
                    edits = [:]
                } else if problem.code == "COUNT_PENDING_APPROVAL" {
                    pending = ""
                } else if problem.code == "COUNT_RECOUNT_REQUIRED", let current = count,
                          let fresh = try? await fetch(), allowed, fresh.sameEntries(as: current) {
                    count = fresh
                }
            }
        }
    }

    private func changed() { NotificationCenter.default.post(name: .inventoryCountChanged, object: nil) }
}

private struct InventoryEntryRow: View {
    let line: InventoryCountLine
    let editable, edited: Bool
    @Binding var text: String
    let save: () -> Void
    let recount: () -> Void
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(line.sku.sku).font(.headline)
            Text([line.sku.brand, line.sku.model, line.sku.size].joined(separator: " · ")).font(.subheadline)
            LabeledContent(i18n.plan("Expected", "账面数量"), value: String(line.expectedQty))
            if line.needsRecount == true {
                Label(i18n.plan("Stock changed. Recount this item before posting.", "库存已变化。请重新盘点后再过账。"), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Theme.warning)
            }
            if editable {
                TextField(i18n.plan("Count or sum, e.g. 12+5", "实盘数量或加法，如 12+5"), text: $text)
                    .keyboardType(.numbersAndPunctuation).textFieldStyle(.roundedBorder)
                    .accessibilityLabel(line.sku.sku + " " + i18n.plan("Count", "实盘数"))
            }
            if let parsed = InventoryCountExpression(text) {
                if let value = parsed.quantity {
                    LabeledContent(i18n.plan("Counted", "实盘数量"), value: String(value))
                    LabeledContent(i18n.plan("Variance", "差异"), value: String(value - line.expectedQty))
                    if auth.canViewCost, let cost = InventoryValuation.variance(before: line.expectedQty, after: value, unitCost: line.unitCost) {
                        LabeledContent(i18n.plan("Cost variance", "成本差异"), value: InventoryValuation.display(cost))
                    }
                } else { Text(i18n.plan("Uncounted", "未盘点")).foregroundStyle(.secondary) }
                if editable, line.needsRecount == true, parsed.quantity != nil {
                    Button(i18n.plan("Confirm physical recount", "确认已重新盘点"), action: recount)
                        .buttonStyle(.bordered).disabled(line.recountRevision == nil)
                } else if editable && edited {
                    Button(i18n.plan("Save line", "保存此行"), action: save).buttonStyle(.borderless)
                }
            } else {
                Text(i18n.plan("Use whole numbers joined by +.", "请输入以 + 相连的非负整数。")).foregroundStyle(Theme.danger)
            }
        }
    }
}
