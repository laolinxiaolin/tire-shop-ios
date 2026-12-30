import SwiftUI

struct ReceivingPeriod: Decodable, Identifiable {
    let id, fromDate, toDate, timezone, closedReason, closedAt, closedById: String
    let reopenedAt, reopenedReason, reopenedById: String?
    var range: String { "\(fromDate.prefix(10)) – \(toDate.prefix(10))" }
}

struct ReceivingInstruction: Codable, Equatable {
    struct Body: Codable, Equatable {
        let requestId: String
        let expectedVersion: Int
        let reason: String
        let fromDate, toDate: String?
    }
    let periodID: String?
    let range: String
    let body: Body
    var path: String {
        let root = "/accounting/periods/"
        return root + (periodID.map { AccountingRoute.segment($0) + "/reopen" } ?? "close")
    }

    static func retain(_ error: Error, retry: Bool) -> Bool {
        guard let e = error as? APIError, (400..<500).contains(e.status), e.status != 408 else { return true }
        return retry && ([401, 403, 404, 429].contains(e.status) ||
            e.code?.contains("IDEMPOTENCY") == true || e.code?.contains("REQUEST_CHANGED") == true)
    }
}

struct AccountingPeriodsScreen: View {
    private struct History: Decodable {
        let version: Int
        let periods: [ReceivingPeriod]
    }
    private struct Receipt: Decodable {
        struct Period: Decodable { let id: String }
        let requestId: String
        let period: Period
    }
    private struct Lookup: Decodable { let status: String; let result: Receipt? }
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var lang: I18nStore
    @State private var from = ShopClock.monthStart()
    @State private var to = ShopClock.startOfDay()
    @State private var reason = ""
    @State private var target: ReceivingPeriod?
    @State private var reviewed = false
    @State private var pending: ReceivingInstruction?
    @State private var message: String?
    @State private var busy = false
    @State private var revision = 0
    @State private var restored = false
    private var manage: Bool { auth.has("accounting.manage") && auth.user?.isDemo != true }
    private var storageKey: String { "receiving-period:\(Server.baseURLString):\(auth.user?.id ?? "")" }

    var body: some View {
        List {
            Section {
                Text(lang.accounting("These dates apply to receiving, receipt corrections and container costs across all warehouses. Other sales and cash activity stays open.", "日期锁定对所有仓库的收货、收货更正和集装箱费用生效，不影响其他销售及现金业务。"))
                    .font(.subheadline)
                if let message { Text(message).foregroundStyle(.secondary).textSelection(.enabled) }
                if busy { ProgressView() }
            }
            if auth.has("accounting.manage") || auth.has("accounting.view") {
                if let pending { recovery(pending) }
                AccountingRead(path: "/accounting/periods", revision: revision) { (history: History) in
                    if manage && restored && pending == nil { form(history.version) }
                    Section(lang.accounting("Period history", "期间历史")) {
                        if history.periods.isEmpty { Text(lang.accounting("All dates open", "所有日期均开放")) }
                        ForEach(history.periods) { item in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(item.range).bold()
                                Text(item.timezone).font(.caption).foregroundStyle(.secondary)
                                Label(AppFormat.dateTime(item.closedAt) + " · " + item.closedReason, systemImage: "lock.fill")
                                if let reopened = item.reopenedAt {
                                    Label(AppFormat.dateTime(reopened) + " · " + (item.reopenedReason ?? ""), systemImage: "lock.open")
                                } else if manage && pending == nil {
                                    Button(lang.accounting("Reopen dates…", "重新开放日期…")) {
                                        target = item
                                        reason = ""
                                        reviewed = false
                                        message = nil
                                    }.buttonStyle(.borderless)
                                }
                            }
                        }
                    }
                }
            }
        }
        .disabled(busy)
        .environment(\.timeZone, ShopClock.timeZone)
        .navigationTitle(lang.accounting("Receiving periods", "收货会计期间"))
        .task(id: storageKey) {
            restored = false
            target = nil
            pending = nil
            reason = ""
            reviewed = false
            message = nil
            if let data = UserDefaults.standard.data(forKey: storageKey) {
                do { pending = try JSONDecoder().decode(ReceivingInstruction.self, from: data) }
                catch { message = lang.accounting("Check the saved request with accounting before continuing.", "请核对已保存的会计操作。"); return }
            }
            restored = true
        }
        .refreshable { if !busy { reviewed = false; target = nil; revision += 1 } }
    }

    private func form(_ version: Int) -> some View {
        let title = target == nil ? lang.accounting("Lock dates", "锁定日期") : lang.accounting("Reopen dates", "重新开放日期")
        return Section(title) {
            if let target {
                Text(target.range).bold()
                Button(lang.accounting("Cancel reopening", "取消重新开放")) {
                    self.target = nil
                    reason = ""
                    reviewed = false
                }
            } else {
                DatePicker(lang.accounting("From", "开始日期"), selection: $from, displayedComponents: .date)
                DatePicker(lang.accounting("Through", "结束日期"), selection: $to, displayedComponents: .date)
            }
            TextField(lang.accounting("Reason", "原因"), text: $reason, axis: .vertical)
            Toggle(lang.accounting("I reviewed the dates and effects on all warehouses.", "我已核对日期及对所有仓库的影响。"), isOn: $reviewed)
            Button(title, role: .destructive) {
                let start = ShopClock.dayString(from: from), end = ShopClock.dayString(from: to)
                let command = ReceivingInstruction(periodID: target?.id, range: target?.range ?? "\(start) – \(end)",
                    body: .init(requestId: UUID().uuidString, expectedVersion: version,
                                reason: reason.trimmingCharacters(in: .whitespacesAndNewlines),
                                fromDate: target == nil ? start : nil, toDate: target == nil ? end : nil))
                Task { await send(command, retry: false) }
            }.disabled(!reviewed || reason.nilIfBlank == nil || reason.count > 2000 || (target == nil && from > to))
        }
        .onChange(of: from) { reviewed = false }
        .onChange(of: to) { reviewed = false }
        .onChange(of: reason) { reviewed = false }
        .onChange(of: version) { reviewed = false; target = nil }
    }

    private func recovery(_ request: ReceivingInstruction) -> some View {
        Section(lang.accounting("Unconfirmed request", "待确认的请求")) {
            Text((request.periodID == nil ? lang.accounting("Lock", "锁定") : lang.accounting("Reopen", "重新开放")) + " · " + request.range)
            Text(request.body.reason)
            Text(request.body.requestId).font(.caption.monospaced()).textSelection(.enabled)
            Button(lang.accounting("Check original result", "查询原结果")) { Task { await send(request, retry: true, query: true) } }
                .buttonStyle(.borderless)
            if manage {
                Button(lang.accounting("Retry unchanged", "原样重试")) { Task { await send(request, retry: true) } }
                    .buttonStyle(.borderless)
            }
        }
    }

    @MainActor private func send(_ request: ReceivingInstruction, retry: Bool, query: Bool = false) async {
        guard !busy, auth.user != nil, manage || (query && auth.has("accounting.view")),
              retry ? pending == request : pending == nil else { return }
        let identity = AppSessionIdentity(auth)
        let key = storageKey
        busy = true
        defer { busy = false }
        message = nil
        if !retry {
            guard let data = try? JSONEncoder().encode(request) else { return }
            UserDefaults.standard.set(data, forKey: key)
            guard UserDefaults.standard.data(forKey: key) == data else {
                message = lang.accounting("Couldn’t save the request. Nothing sent.", "无法保存请求，未提交。")
                return
            }
            pending = request
        }
        do {
            let receipt: Receipt
            if query {
                let path = "/accounting/periods/submissions/" + AccountingRoute.segment(request.body.requestId)
                let lookup: Lookup = try await APIClient.shared.request(path, cachePolicy: .reloadIgnoringLocalCacheData)
                guard identity.isCurrent(auth) else { return }
                guard lookup.status == "CONFIRMED", let result = lookup.result else {
                    message = lang.accounting("No confirmed result yet.", "暂未找到确认记录。")
                    return
                }
                receipt = result
            } else {
                receipt = try await APIClient.shared.request(request.path, method: "POST", body: request.body, expectedServerURL: identity.server)
            }
            guard identity.isCurrent(auth), receipt.requestId == request.body.requestId else { return }
            UserDefaults.standard.removeObject(forKey: key)
            pending = nil
            reviewed = false
            reason = ""
            target = nil
            message = lang.accounting("Confirmed", "已确认") + " · " + receipt.period.id
            revision += 1
        } catch {
            guard identity.isCurrent(auth) else { return }
            message = error.localizedDescription
            if !query && !ReceivingInstruction.retain(error, retry: retry) {
                UserDefaults.standard.removeObject(forKey: key)
                pending = nil
                reviewed = false
                target = nil
                revision += 1
            }
        }
    }
}
