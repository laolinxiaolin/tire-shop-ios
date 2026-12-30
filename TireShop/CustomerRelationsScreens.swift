import SwiftUI

private enum CrmTab: String, CaseIterable, Identifiable {
    case followUps
    case atRisk
    case templates

    var id: String { rawValue }

    @MainActor func title(_ i18n: I18nStore) -> String {
        switch self {
        case .followUps: return i18n.shop("Follow-ups", "跟进")
        case .atRisk: return i18n.shop("At-risk", "流失风险")
        case .templates: return i18n.shop("Templates", "模板")
        }
    }
}

private enum FollowUpFilter: String, CaseIterable, Identifiable {
    case open
    case overdue
    case done

    var id: String { rawValue }

    var title: String {
        switch self {
        case .open: return "Open"
        case .overdue: return "Overdue"
        case .done: return "Done"
        }
    }
}

private enum CrmLabels {
    static let interactionTypes: [(InteractionType, String)] = [
        ("CALL", "Call"),
        ("VISIT", "Visit"),
        ("EMAIL", "Email"),
        ("NOTE", "Note"),
        ("OTHER", "Other")
    ]

    static func status(_ value: FollowUpStatus) -> String {
        value.replacingOccurrences(of: "_", with: " ").capitalized
    }

    static func interaction(_ value: InteractionType) -> String {
        interactionTypes.first { $0.0 == value }?.1 ?? value.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

private enum CrmDate {
    static func date(_ value: String?) -> Date? {
        AppFormat.date(value)
    }

    static func isOverdue(_ value: String?, status: FollowUpStatus) -> Bool {
        guard status == "OPEN", let date = date(value) else { return false }
        return date < Date()
    }
}

private struct TemplateEditorTarget: Identifiable {
    let template: OutreachTemplate?
    let id: String
}

struct CustomerRelationsNativeView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @State private var tab: CrmTab

    init(atRisk: Bool = false) {
        _tab = State(initialValue: atRisk ? .atRisk : .followUps)
    }

    private var canManage: Bool {
        auth.has("crm.manage")
    }

    var body: some View {
        VStack(spacing: 0) {
            SectionTabs(i18n.shop("View", "视图"), selection: $tab, options: CrmTab.allCases, label: { $0.title(i18n) })
                .padding(.horizontal, Theme.Space.lg)
                .padding(.bottom, Theme.Space.sm)
                .background(Theme.background)

            Group {
                switch tab {
                case .followUps:
                    CrmFollowUpsView(canManage: canManage)
                case .atRisk:
                    CrmAtRiskView(canManage: canManage)
                case .templates:
                    CrmTemplatesView(canManage: canManage)
                }
            }
        }
        .background(Theme.background)
    }
}

private struct FollowUpRequest: Equatable {
    let status: FollowUpStatus?
    let assignedToId: String?
    let overdue: Bool?
}

private struct CrmFollowUpsView: View {
    @EnvironmentObject private var auth: AuthStore

    let canManage: Bool

    @State private var filter: FollowUpFilter = .open
    @State private var mine = false
    @StateObject private var followUpPages = PagedListStore<CustomerFollowUp, FollowUpRequest> { request, page, size in
        try await CrmAPI().followUps(status: request.status, assignedToId: request.assignedToId,
                                    overdue: request.overdue, page: page, pageSize: size)
    }
    @State private var errorMessage: String?

    private var items: [CustomerFollowUp] { followUpPages.items }
    private var loading: Bool { followUpPages.loading }

    var body: some View {
        ScrollView {
            controls
            if loading && items.isEmpty {
                LoadingView(label: "Loading...")
            } else if let errorMessage = followUpPages.errorMessage ?? errorMessage, items.isEmpty {
                RetryView(message: errorMessage) { Task { await load() } }
            } else if items.isEmpty {
                EmptyStateView(text: "No follow-ups found.")
            } else {
                LazyVStack(spacing: Theme.Space.sm) {
                    ForEach(items) { followUp in
                        CrmFollowUpRow(followUp: followUp, canManage: canManage) { status in
                            Task { await setStatus(followUp.id, status: status) }
                        }
                    }
                    if let errorMessage {
                        Text(errorMessage).font(.caption).foregroundStyle(Theme.danger)
                    }
                    PagedListFooter(store: followUpPages)
                }
                .padding(.horizontal, Theme.Space.lg)
                .padding(.bottom, Theme.Space.lg)
            }
        }
        .refreshable { await load() }
        .task {
            if items.isEmpty { await load() }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Theme.Space.sm) {
                    ForEach(FollowUpFilter.allCases) { option in
                        CompactFilterChip(title: option.title, selected: filter == option) {
                            guard filter != option else { return }
                            filter = option
                            Task { await load() }
                        }
                    }
                }
            }

            Toggle("Mine", isOn: Binding(
                get: { mine },
                set: { next in
                    mine = next
                    Task { await load() }
                }
            ))
            .font(.subheadline)
        }
        .padding(.horizontal, Theme.Space.lg)
        .padding(.bottom, Theme.Space.md)
        .background(Theme.background)
    }

    @MainActor
    private func load() async {
        errorMessage = nil
        await followUpPages.reload(scope: FollowUpRequest(
            status: filter == .done ? "DONE" : (filter == .open ? "OPEN" : nil),
            assignedToId: mine ? auth.user?.id : nil,
            overdue: filter == .overdue ? true : nil
        ))
    }

    @MainActor
    private func setStatus(_ id: String, status: FollowUpStatus) async {
        do {
            _ = try await CrmAPI().updateFollowUp(
                id: id,
                body: FollowUpPatchInput(title: nil, note: nil, dueAt: nil, assignedToId: nil, status: status)
            )
            await load()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not update follow-up."
        }
    }
}

private struct CrmFollowUpRow: View {
    let followUp: CustomerFollowUp
    let canManage: Bool
    let onStatus: (FollowUpStatus) -> Void

    private var overdue: Bool {
        CrmDate.isOverdue(followUp.dueAt, status: followUp.status)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            AdaptiveStack(alignment: .top, spacing: Theme.Space.md) {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text(followUp.title)
                        .font(.body)
                        .fontWeight(.semibold)
                        .foregroundStyle(Theme.text)

                    if let note = followUp.note, !note.isEmpty {
                        Text(note)
                            .font(.subheadline)
                            .foregroundStyle(Theme.muted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if overdue {
                    Text("Overdue")
                        .font(.caption2)
                        .fontWeight(.bold)
                        .padding(.horizontal, Theme.Space.sm)
                        .padding(.vertical, 4)
                        .foregroundStyle(Theme.danger)
                        .background(Theme.danger.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
                } else if followUp.status != "OPEN" {
                    Text(CrmLabels.status(followUp.status))
                        .font(.caption2)
                        .fontWeight(.bold)
                        .padding(.horizontal, Theme.Space.sm)
                        .padding(.vertical, 4)
                        .foregroundStyle(Theme.muted)
                        .background(Theme.muted.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
                }
            }

            AdaptiveStack {
                Group {
                    if let customer = followUp.customer {
                        NavigationLink(value: AppRoute.customerDetail(id: customer.id, name: customer.name)) {
                            Text(customer.company ?? customer.name)
                        }
                    } else {
                        Text("No customer")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(AppFormat.dateTime(followUp.dueAt))
            }
            .font(.subheadline)
            .foregroundStyle(Theme.muted)

            Text("Assigned to \(followUp.assignedToName ?? "Unassigned")")
                .font(.caption)
                .foregroundStyle(Theme.muted)

            if canManage && followUp.status == "OPEN" {
                AdaptiveStack(spacing: Theme.Space.sm) {
                    Button("Complete") { onStatus("DONE") }
                        .buttonStyle(.borderedProminent)
                    Button("Cancel") { onStatus("CANCELLED") }
                        .buttonStyle(.bordered)
                }
                .font(.caption)
            }
        }
        .padding(Theme.Space.md)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.sm)
                .stroke(Theme.border)
        )
    }
}

extension AtRiskCustomersPage: ListPageResponse {}

private struct CrmAtRiskView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    let canManage: Bool

    @StateObject private var pages = PaginatedListStore<AtRiskCustomersPage, AppSessionIdentity> { _, page, size in
        try await CrmAPI().atRisk(page: page, pageSize: size)
    }
    @State private var logTarget: AtRiskCustomer?
    @State private var emailTarget: AtRiskCustomer?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.Space.md) {
                if let page = pages.latestPage {
                    Text(i18n.shop("\(page.total) customers without a purchase in \(page.lapsedDays) days.",
                                   "过去 \(page.lapsedDays) 天未购买的客户共 \(page.total) 位。"))
                        .font(.subheadline)
                        .foregroundStyle(Theme.muted)
                    ForEach(pages.items) { customer in
                        AtRiskCustomerRow(
                            customer: customer,
                            canManage: canManage,
                            onLogCall: { logTarget = customer },
                            onEmail: customer.email?.nilIfBlank == nil ? nil : { emailTarget = customer }
                        )
                    }
                }
                if pages.loading {
                    ProgressView().frame(maxWidth: .infinity)
                } else if let error = pages.errorMessage {
                    RetryView(message: error) { Task { await pages.retry() } }
                } else if pages.hasMore {
                    Button(i18n.shop("Load more", "加载更多")) { Task { await pages.loadMore() } }
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(Theme.Space.lg)
        }
        .refreshable { await pages.reload(scope: AppSessionIdentity(auth)) }
        .sheet(item: $logTarget) { customer in
            if canManage { LogCallView(customer: customer) { logTarget = nil } }
        }
        .sheet(item: $emailTarget) { customer in
            if canManage {
                EmailComposeNativeView(customerId: customer.id, customerName: customer.name, customerCompany: customer.company) {
                    emailTarget = nil
                }
            }
        }
        .task(id: AppSessionIdentity(auth)) {
            let session = AppSessionIdentity(auth)
            guard !pages.loaded || pages.scope != session else { return }
            logTarget = nil
            emailTarget = nil
            await pages.reload(scope: session)
        }
    }
}

private struct AtRiskCustomerRow: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    let customer: AtRiskCustomer
    let canManage: Bool
    let onLogCall: () -> Void
    let onEmail: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            AdaptiveStack(alignment: .firstTextBaseline) {
                Group {
                    if auth.has("customers.view") {
                        NavigationLink(value: AppRoute.customerDetail(id: customer.id, name: customer.name)) {
                            Text(customer.company ?? customer.name)
                        }
                    } else {
                        Text(customer.company ?? customer.name)
                    }
                }
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(AppFormat.money(customer.lifetimeSpend))
                    .font(.subheadline)
                    .fontWeight(.semibold)
            }

            AdaptiveStack {
                Text(customer.company == nil ? customer.ref ?? i18n.shop("Customer", "客户") : customer.name)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(customer.lastPurchaseAt == nil ? i18n.shop("Never purchased", "从未购买") : AppFormat.shortDate(customer.lastPurchaseAt))
            }
            .font(.subheadline)
            .foregroundStyle(Theme.muted)

            Text(i18n.shop("\(customer.saleCount) sale\(customer.saleCount == 1 ? "" : "s") · lifetime spend",
                           "\(customer.saleCount) 笔交易 · 累计消费"))
                .font(.caption)
                .foregroundStyle(Theme.muted)

            if canManage {
                AdaptiveStack(spacing: Theme.Space.sm) {
                    Button(i18n.shop("Log call", "记录通话")) { onLogCall() }
                        .buttonStyle(.bordered)
                    if let onEmail {
                        Button(i18n.shop("Send email", "发送邮件")) { onEmail() }
                            .buttonStyle(.borderedProminent)
                    }
                }
                .font(.caption)
            }
        }
        .padding(Theme.Space.md)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.sm)
                .stroke(Theme.border)
        )
    }
}

private struct LogCallView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss

    let customer: AtRiskCustomer
    let onSaved: () -> Void

    @State private var summary = ""
    @State private var saving = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section(customer.name) {
                    AppTextField(label: i18n.shop("Summary", "摘要"), text: $summary, placeholder: i18n.shop("Call result", "通话结果"))
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(Theme.danger)
                    }
                }
            }
            .navigationTitle(i18n.shop("Log Call", "记录通话"))
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(i18n.shop("Cancel", "取消")) { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await save() }
                    } label: {
                        if saving {
                            ProgressView()
                        } else {
                            Text(i18n.shop("Save", "保存"))
                        }
                    }
                    .disabled(saving || summary.nilIfBlank == nil)
                }
            }
        }
    }

    @MainActor
    private func save() async {
        guard auth.has("crm.manage"), !saving, let cleanSummary = summary.nilIfBlank else { return }
        saving = true
        errorMessage = nil
        do {
            _ = try await CrmAPI().addInteraction(
                customerId: customer.id,
                body: CustomerInteractionInput(type: "CALL", summary: cleanSummary, body: nil, occurredAt: nil)
            )
            onSaved()
            dismiss()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? i18n.shop("Could not log call.", "无法记录通话。")
        }
        saving = false
    }
}

private struct CrmTemplatesView: View {
    let canManage: Bool

    @State private var templates: [OutreachTemplate] = []
    @State private var loading = false
    @State private var errorMessage: String?
    @State private var editing: TemplateEditorTarget?
    @State private var deleting: OutreachTemplate?

    var body: some View {
        VStack(spacing: 0) {
            if canManage {
                HStack {
                    Spacer()
                    Button {
                        editing = TemplateEditorTarget(template: nil, id: UUID().uuidString)
                    } label: {
                        Label("New", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(Theme.Space.lg)
            }

            Group {
                if loading && templates.isEmpty {
                    LoadingView(label: "Loading...")
                } else if let errorMessage, templates.isEmpty {
                    RetryView(message: errorMessage) { Task { await load() } }
                } else if templates.isEmpty {
                    EmptyStateView(text: "No templates yet.")
                } else {
                    List {
                        ForEach(templates) { template in
                            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                                AdaptiveStack {
                                    Text(template.name)
                                        .font(.body)
                                        .fontWeight(.semibold)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    if !template.active {
                                        Text("Inactive")
                                            .font(.caption2)
                                            .foregroundStyle(Theme.muted)
                                    }
                                }
                                Text(template.subject)
                                    .font(.subheadline)
                                    .foregroundStyle(Theme.muted)

                                if canManage {
                                    AdaptiveStack(spacing: Theme.Space.sm) {
                                        Button("Edit") {
                                            editing = TemplateEditorTarget(template: template, id: template.id)
                                        }
                                        .buttonStyle(.bordered)

                                        Button("Delete", role: .destructive) {
                                            deleting = template
                                        }
                                        .buttonStyle(.bordered)
                                    }
                                    .font(.caption)
                                    .padding(.top, Theme.Space.xs)
                                }
                            }
                            .padding(.vertical, Theme.Space.xs)
                        }
                    }
                    .listStyle(.plain)
                    .refreshable { await load() }
                }
            }
        }
        .sheet(item: $editing) { target in
            TemplateEditorView(template: target.template) {
                editing = nil
                Task { await load() }
            }
        }
        .alert("Delete template?", isPresented: Binding(
            get: { deleting != nil },
            set: { if !$0 { deleting = nil } }
        )) {
            Button("Cancel", role: .cancel) { deleting = nil }
            Button("Delete", role: .destructive) {
                Task { await deleteTemplate() }
            }
        } message: {
            Text("This removes the outreach template.")
        }
        .task {
            if templates.isEmpty { await load() }
        }
    }

    @MainActor
    private func load() async {
        loading = true
        errorMessage = nil
        do {
            templates = try await CrmAPI().templates()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load templates."
        }
        loading = false
    }

    @MainActor
    private func deleteTemplate() async {
        guard let deleting else { return }
        do {
            _ = try await CrmAPI().deleteTemplate(id: deleting.id)
            self.deleting = nil
            await load()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not delete template."
        }
    }
}

private struct TemplateEditorView: View {
    @Environment(\.dismiss) private var dismiss

    let template: OutreachTemplate?
    let onSaved: () -> Void

    @State private var name: String
    @State private var subject: String
    @State private var bodyText: String
    @State private var active: Bool
    @State private var saving = false
    @State private var errorMessage: String?

    init(template: OutreachTemplate?, onSaved: @escaping () -> Void) {
        self.template = template
        self.onSaved = onSaved
        _name = State(initialValue: template?.name ?? "")
        _subject = State(initialValue: template?.subject ?? "")
        _bodyText = State(initialValue: template?.body ?? "")
        _active = State(initialValue: template?.active ?? true)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Template") {
                    AppTextField(label: "Name", text: $name)
                    AppTextField(label: "Subject", text: $subject)
                    Toggle("Active", isOn: $active)
                }

                Section("Body") {
                    TextEditor(text: $bodyText)
                        .frame(minHeight: 180)
                    Text("Use {{name}} and {{company}} placeholders.")
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(Theme.danger)
                    }
                }
            }
            .navigationTitle(template == nil ? "New Template" : "Edit Template")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await save() }
                    } label: {
                        if saving {
                            ProgressView()
                        } else {
                            Text("Save")
                        }
                    }
                    .disabled(saving || name.nilIfBlank == nil || subject.nilIfBlank == nil || bodyText.nilIfBlank == nil)
                }
            }
        }
    }

    @MainActor
    private func save() async {
        guard
            let cleanName = name.nilIfBlank,
            let cleanSubject = subject.nilIfBlank,
            let cleanBody = bodyText.nilIfBlank
        else { return }

        saving = true
        errorMessage = nil
        let input = OutreachTemplateInput(name: cleanName, subject: cleanSubject, body: cleanBody, active: active)
        do {
            if let template {
                _ = try await CrmAPI().updateTemplate(id: template.id, body: input)
            } else {
                _ = try await CrmAPI().createTemplate(input)
            }
            onSaved()
            dismiss()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not save template."
        }
        saving = false
    }
}

struct EmailComposeNativeView: View {
    @Environment(\.dismiss) private var dismiss

    let customerId: String
    let customerName: String
    let customerCompany: String?
    let onSent: () -> Void

    @State private var templates: [OutreachTemplate] = []
    @State private var templateId = ""
    @State private var subject = ""
    @State private var bodyText = ""
    @State private var sending = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section(customerName) {
                    if !templates.isEmpty {
                        Picker("Template", selection: Binding(
                            get: { templateId },
                            set: { applyTemplate($0) }
                        )) {
                            Text("No template").tag("")
                            ForEach(templates) { template in
                                Text(template.name).tag(template.id)
                            }
                        }
                    }

                    AppTextField(label: "Subject", text: $subject)
                }

                Section("Body") {
                    TextEditor(text: $bodyText)
                        .frame(minHeight: 180)
                    Text("Use {{name}} and {{company}} placeholders.")
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(Theme.danger)
                    }
                }
            }
            .navigationTitle("Send Email")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await send() }
                    } label: {
                        if sending {
                            ProgressView()
                        } else {
                            Text("Send")
                        }
                    }
                    .disabled(sending || subject.nilIfBlank == nil || bodyText.nilIfBlank == nil)
                }
            }
            .task {
                if templates.isEmpty { await loadTemplates() }
            }
        }
    }

    @MainActor
    private func loadTemplates() async {
        do {
            let all = try await CrmAPI().templates()
            templates = all.filter { $0.active }
        } catch {
            templates = []
        }
    }

    private func applyTemplate(_ id: String) {
        templateId = id
        guard let template = templates.first(where: { $0.id == id }) else { return }
        subject = render(template.subject)
        bodyText = render(template.body)
    }

    private func render(_ text: String) -> String {
        text
            .replacingOccurrences(of: "{{name}}", with: customerName)
            .replacingOccurrences(of: "{{company}}", with: customerCompany ?? "")
    }

    @MainActor
    private func send() async {
        guard let cleanSubject = subject.nilIfBlank, let cleanBody = bodyText.nilIfBlank else { return }
        sending = true
        errorMessage = nil
        do {
            _ = try await CrmAPI().sendEmail(
                customerId: customerId,
                body: CrmEmailInput(subject: cleanSubject, body: cleanBody, templateId: templateId.nilIfBlank)
            )
            onSent()
            dismiss()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not send email."
        }
        sending = false
    }
}
