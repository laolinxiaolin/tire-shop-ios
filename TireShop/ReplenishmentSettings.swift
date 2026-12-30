import SwiftUI

struct PlanningPolicy {
    enum Safety: String { case none, days, quantity, automatic }
    var lead: String
    var fastest: String
    var review: String
    var window: Int
    var mode: Safety
    var safetyDays: String
    var safetyQty: String
    var target: String
    var shortage: String

    init(_ data: [String: JSONValue]) {
        let parameters = data["parameters"]?.planObject ?? [:]
        func number(_ key: String) -> String {
            guard case .number(let value) = parameters[key] else { return "" }
            return String(value).replacingOccurrences(of: #"\.0$"#, with: "", options: .regularExpression)
        }
        lead = number("leadTimeDays")
        fastest = number("fastestLeadTimeDays")
        review = number("reviewDays")
        window = Int(number("forecastWindowDays")) ?? 90
        safetyDays = number("safetyDays")
        safetyQty = number("safetyQty")
        if parameters["safetyPolicy"] == .string("AUTO") { mode = .automatic }
        else if !safetyQty.isEmpty { mode = .quantity }
        else if !safetyDays.isEmpty { mode = .days }
        else { mode = .none }
        target = String((Double(number("cycleServiceLevel")) ?? 0.95) * 100)
        if case .string(let value) = parameters["shortageTreatment"] { shortage = value }
        else { shortage = "" }
    }

    func apply(to original: [String: JSONValue]) -> [String: JSONValue]? {
        guard var params = original["parameters"]?.planObject,
              let lead = Int(lead), (1...3660).contains(lead),
              let fastest = Int(fastest), (1...3660).contains(fastest),
              let review = Int(review), (0...3660).contains(review),
              [30, 60, 90].contains(window) else { return nil }
        let start = params
        let initial = PlanningPolicy(original)
        var result = original
        params["leadTimeDays"] = .number(Double(lead))
        params["fastestLeadTimeDays"] = .number(Double(fastest))
        params["reviewDays"] = .number(Double(review))
        if initial.window != window { params["forecastWindowDays"] = .number(Double(window)) }
        if initial.shortage != shortage { params["shortageTreatment"] = shortage.isEmpty ? nil : .string(shortage) }
        if mode != initial.mode || (mode == .automatic && initial.target != target) ||
            (mode == .days && initial.safetyDays != safetyDays) || (mode == .quantity && initial.safetyQty != safetyQty) {
            params["safetyPolicy"] = nil
            params["cycleServiceLevel"] = nil
            params["safetyDays"] = nil
            params["safetyQty"] = .null
            switch mode {
            case .none: break
            case .days:
                guard let days = Int(safetyDays), (0...1_000_000_000).contains(days) else { return nil }
                params["safetyDays"] = .number(Double(days))
            case .quantity:
                guard let qty = Double(safetyQty), qty.isFinite, (0...1e9).contains(qty) else { return nil }
                params["safetyQty"] = .number(qty)
            case .automatic:
                guard let level = Double(target), level.isFinite, (0.01...99.99).contains(level) else { return nil }
                params["safetyPolicy"] = .string("AUTO")
                params["cycleServiceLevel"] = .number(level / 100)
            }
        }
        if params != start {
            result["confirmed"] = .bool(false)
            params["confirmed"] = .bool(false)
            params["shortageTreatmentConfirmed"] = .bool(false)
            result["parameters"] = .object(params)
        }
        return result
    }
}

extension JSONValue {
    var planObject: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }
}

struct PlanningSettingsScreen: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var auth: AuthStore
    @EnvironmentObject var i18n: I18nStore
    let configuration: PlanningConfiguration
    let onSave: (PlanningConfiguration) -> Void
    @State private var policy: PlanningPolicy
    @State private var staged: [String: JSONValue]
    @State private var reason = ""
    @State private var history: [PlanningRevision] = []
    @State private var error: String?
    @State private var saving = false
    @State private var confirm = false
    @State private var proof = false
    @State private var source = ""
    @State private var owner = ""
    @State private var evidence = ""
    @State private var from = Date()
    @State private var through = Date()
    @State private var advanced = false
    @State private var advancedText = ""

    init(configuration: PlanningConfiguration, onSave: @escaping (PlanningConfiguration) -> Void) {
        self.configuration = configuration
        self.onSave = onSave
        _policy = State(initialValue: PlanningPolicy(configuration.data))
        _staged = State(initialValue: configuration.data)
    }

    private var canManage: Bool {
        auth.has("replenishment.view") && auth.has("replenishment.manage") && auth.has("replenishment.evidence.view") &&
        auth.user?.isDemo != true
    }

    private var proofValid: Bool {
        !proof || (auth.has("replenishment.review") && CheckDates.string(from) <= CheckDates.string(through) &&
                    [source, owner, evidence].allSatisfy { $0.nilIfBlank != nil && $0.count <= 4000 })
    }

    var body: some View {
        Form {
            if canManage {
                Section {
                    LabeledContent(i18n.plan("Warehouse", "仓库"), value: configuration.warehouseId)
                    LabeledContent(i18n.plan("Version", "版本"), value: String(configuration.version))
                    if auth.has("replenishment.review") {
                        Toggle(i18n.plan("Advanced JSON editor", "高级 JSON 编辑器"), isOn: $advanced)
                            .disabled(!advanced && policy.apply(to: staged) == nil)
                            .onChange(of: advanced) { _, active in
                                if active {
                                    proof = false
                                    advancedText = formatted(policy.apply(to: staged) ?? staged)
                                }
                            }
                    }
                }
                if advanced {
                    Section {
                        TextEditor(text: $advancedText)
                            .font(.system(.footnote, design: .monospaced)).frame(minHeight: 320)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    } header: { Text(i18n.plan("Complete configuration", "完整配置")) }
                    footer: {
                        Text(i18n.plan("Save to apply the full document. Turning off this editor discards JSON edits.",
                                       "保存会应用完整配置。关闭高级编辑会放弃 JSON 更改。"))
                    }
                } else {
                    Section {
                        NavigationLink {
                            PlanningSetupScreen(warehouseId: configuration.warehouseId, data: $staged)
                        } label: {
                            Label(i18n.plan("SKU offers and source evidence", "SKU 报价和来源凭证"), systemImage: "doc.text.magnifyingglass")
                        }
                    } footer: {
                        if staged != configuration.data {
                            Text(i18n.plan("Edits are pending. Save a new version to apply them.", "变更待保存，请保存新版本以应用。"))
                        }
                    }
                    settings
                    if auth.has("replenishment.review") { confirmationFields }
                }
                Section {
                    TextField(i18n.plan("Reason for change", "修改原因"), text: $reason, axis: .vertical).lineLimit(2...5)
                    if let error { InlineErrorText(message: error) }
                    if saving { ProgressView() }
                    Button(i18n.plan("Save new version", "保存新版本")) { confirm = true }
                        .disabled(reason.nilIfBlank == nil || reason.count > 4000 || !proofValid ||
                                  (!advanced && policy.apply(to: staged) == nil))
                }
                if !history.isEmpty {
                    Section(i18n.plan("Revision history", "修改历史")) {
                        ForEach(history) { revision in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("v\(revision.version) · " + AppFormat.dateTime(revision.createdAt)).font(.subheadline.bold())
                                if let reason = revision.reason { Text(reason).font(.footnote) }
                            }
                        }
                    }
                }
            }
        }
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .navigationTitle(i18n.plan("Planning settings", "计划设置"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(i18n.plan("Cancel", "取消")) { dismiss() }.disabled(saving)
            }
        }
        .confirmationDialog(i18n.plan("Apply this policy to future calculations?", "将此策略应用于后续计算？"),
                            isPresented: $confirm, titleVisibility: .visible) {
            Button(i18n.plan("Save", "保存")) { Task { await save() } }
        }
        .task {
            guard canManage else { return }
            let session = AppSessionIdentity(auth)
            do {
                let revisions: [PlanningRevision] = try await ReplenishmentAPI.load("configuration/history", ["warehouseId": configuration.warehouseId])
                if !Task.isCancelled, session.isCurrent(auth) { history = revisions }
            } catch { if !Task.isCancelled, session.isCurrent(auth) { self.error = error.localizedDescription } }
        }
    }

    private var settings: some View {
        Section {
            LabeledContent(i18n.plan("Lead time (days)", "常规交期（天）")) { numberField($policy.lead) }
            LabeledContent(i18n.plan("Fastest (days)", "最快交期（天）")) { numberField($policy.fastest) }
            LabeledContent(i18n.plan("Review cycle (days)", "复核周期（天）")) { numberField($policy.review) }
            Picker(i18n.plan("Forecast window (days)", "预测窗口（天）"), selection: $policy.window) {
                ForEach([30, 60, 90], id: \.self) { Text(String($0)).tag($0) }
            }
            Picker(i18n.plan("Safety stock", "安全库存"), selection: $policy.mode) {
                Text(i18n.plan("Unset", "未设置")).tag(PlanningPolicy.Safety.none)
                Text(i18n.plan("Days", "天数")).tag(PlanningPolicy.Safety.days)
                Text(i18n.plan("Quantity", "固定数量")).tag(PlanningPolicy.Safety.quantity)
                Text(i18n.plan("Automatic", "自动")).tag(PlanningPolicy.Safety.automatic)
            }
            switch policy.mode {
            case .none: EmptyView()
            case .days: LabeledContent(i18n.plan("Safety days", "安全天数")) { numberField($policy.safetyDays) }
            case .quantity: LabeledContent(i18n.plan("Quantity", "数量")) { numberField($policy.safetyQty, decimal: true) }
            case .automatic: LabeledContent(i18n.plan("Service target (%)", "服务目标（%）")) { numberField($policy.target, decimal: true) }
            }
            Picker(i18n.plan("Shortage handling", "缺货处理"), selection: $policy.shortage) {
                Text(i18n.plan("Unset", "未设置")).tag("")
                Text(i18n.plan("Retain", "保留")).tag("RETAIN")
                Text(i18n.plan("Lost forecast", "预测流失")).tag("LOST_FORECAST")
            }
            if policy.apply(to: staged) == nil {
                Text(i18n.plan("Check lead times (1–3660), review days (0–3660) and safety values.",
                               "请检查交期（1–3660）、复核周期（0–3660）与安全库存数值。")).foregroundStyle(Theme.danger)
            }
        } footer: {
            Text(i18n.plan("Changing planning parameters clears the previous confirmation.", "更改计划参数会撤销此前确认。"))
        }
    }

    private func numberField(_ binding: Binding<String>, decimal: Bool = false) -> some View {
        TextField("—", text: binding).multilineTextAlignment(.trailing)
            .keyboardType(decimal ? .decimalPad : .numberPad).frame(maxWidth: 120)
    }

    private var confirmationFields: some View {
        Section {
            Toggle(i18n.plan("Confirm policy with evidence", "凭证确认策略"), isOn: $proof)
            if proof {
                TextField(i18n.plan("Source ID", "来源 ID"), text: $source)
                TextField(i18n.plan("Owner ID", "责任人 ID"), text: $owner)
                DatePicker(i18n.plan("Effective from", "生效日期"), selection: $from, displayedComponents: .date)
                DatePicker(i18n.plan("Effective through", "截止日期"), selection: $through, displayedComponents: .date)
                TextField(i18n.plan("Evidence", "凭证依据"), text: $evidence, axis: .vertical)
            }
        }.environment(\.timeZone, ShopClock.calendar.timeZone)
    }

    private func formatted(_ data: [String: JSONValue]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let json = try? encoder.encode(data) else { return "" }
        return String(decoding: json, as: UTF8.self)
    }

    private func save() async {
        guard !saving, canManage, let reason = reason.nilIfBlank, reason.count <= 4000, proofValid else { return }
        let session = AppSessionIdentity(auth)
        saving = true
        defer { saving = false }
        do {
            var data: [String: JSONValue]
            if advanced, auth.has("replenishment.review") {
                data = try JSONDecoder().decode([String: JSONValue].self, from: Data(advancedText.utf8))
            } else if let edited = policy.apply(to: staged) {
                data = edited
            } else { return }
            data["planningScope"] = .object([
                "mode": .string("ALL_CATALOG"),
                "includeSkuIds": data["planningScope"]?.planObject?["includeSkuIds"] ?? .array([])
            ])
            if proof, !advanced, var parameters = data["parameters"]?.planObject {
                var confirmations = data["confirmations"]?.planObject ?? [:]
                for key in ["configuration", "parameters"] {
                    var version = 1.0
                    if case .number(let old) = confirmations[key]?.planObject?["version"] { version += old }
                    confirmations[key] = .object([
                        "sourceId": .string(source.trimmingCharacters(in: .whitespacesAndNewlines)),
                        "ownerId": .string(owner.trimmingCharacters(in: .whitespacesAndNewlines)),
                        "evidence": .string(evidence.trimmingCharacters(in: .whitespacesAndNewlines)),
                        "effectiveFrom": .string(CheckDates.string(from)), "effectiveTo": .string(CheckDates.string(through)),
                        "version": .number(version), "confirmed": .bool(true)
                    ])
                }
                data["confirmations"] = .object(confirmations)
                data["confirmed"] = .bool(true)
                parameters["confirmed"] = .bool(true)
                parameters["shortageTreatmentConfirmed"] = .bool(!policy.shortage.isEmpty)
                data["parameters"] = .object(parameters)
            }
            let body = PlanningSave(warehouseId: configuration.warehouseId, expectedVersion: configuration.version,
                                    reason: reason, data: data)
            let response: PlanningConfiguration = try await APIClient.shared.request("/replenishment/configuration", method: "PUT", body: body,
                                                                                     expectedServerURL: session.server)
            guard session.isCurrent(auth), canManage, !Task.isCancelled else { return }
            guard response.warehouseId == configuration.warehouseId, response.version > configuration.version else {
                throw URLError(.cannotParseResponse)
            }
            onSave(response)
            dismiss()
        } catch { if session.isCurrent(auth) { self.error = error.localizedDescription } }
    }
}
