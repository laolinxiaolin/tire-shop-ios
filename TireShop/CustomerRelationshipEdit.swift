import SwiftUI

enum CustomerFollowUpFilter: String, CaseIterable {
    case open, overdue, done, cancelled

    var status: String? { self == .overdue ? nil : rawValue.uppercased() }
    var overdueOnly: Bool? { self == .overdue ? true : nil }

    @MainActor func title(_ i18n: I18nStore) -> String {
        switch self {
        case .open: return i18n.shop("Open", "待办")
        case .overdue: return i18n.shop("Overdue", "已逾期")
        case .done: return i18n.shop("Done", "已完成")
        case .cancelled: return i18n.shop("Cancelled", "已取消")
        }
    }
}

struct CustomerFollowUpQuery: Equatable {
    let customerId: String
    let filter: CustomerFollowUpFilter
}

enum CustomerRelationshipRecord: Identifiable {
    case interaction(CustomerInteraction)
    case followUp(CustomerFollowUp)

    var id: String {
        switch self {
        case .interaction(let record): return record.id
        case .followUp(let record): return record.id
        }
    }

    var path: String {
        switch self {
        case .interaction: return "/crm/interactions"
        case .followUp: return "/crm/follow-ups"
        }
    }

    var timestamp: String {
        switch self {
        case .interaction(let record): return record.occurredAt
        case .followUp(let record): return record.dueAt
        }
    }

    // PATCH requires explicit nulls for cleared notes, bodies and assignments.
    // Omit the status so a concurrent completion cannot be undone by editing.
    func patch(title: String, details: String, date: Date, option: String) -> [String: JSONValue]? {
        guard let title = title.nilIfBlank else { return nil }
        let stamp = AppFormat.date(timestamp) == date ? timestamp : ISO8601DateFormatter().string(from: date)
        let note = details.nilIfBlank.map(JSONValue.string) ?? .null
        switch self {
        case .interaction:
            guard CustomerCrmLabels.interactionTypes.contains(where: { $0.0 == option }) else { return nil }
            return ["type": .string(option), "summary": .string(title), "body": note, "occurredAt": .string(stamp)]
        case .followUp:
            return ["title": .string(title), "note": note, "dueAt": .string(stamp),
                    "assignedToId": option.nilIfBlank.map(JSONValue.string) ?? .null]
        }
    }
}

struct CustomerRelationshipEditor: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss

    let record: CustomerRelationshipRecord
    let staff: [AssignableUser]
    let onSaved: () -> Void
    @State private var session: AppSessionIdentity?
    @State private var title: String
    @State private var details: String
    @State private var date: Date
    @State private var option: String
    @State private var saving = false
    @State private var problem: String?

    init(record: CustomerRelationshipRecord, staff: [AssignableUser], onSaved: @escaping () -> Void) {
        self.record = record
        self.onSaved = onSaved
        _date = State(initialValue: AppFormat.date(record.timestamp) ?? Date())
        var options = staff
        switch record {
        case .interaction(let entry):
            _title = State(initialValue: entry.summary)
            _details = State(initialValue: entry.body ?? "")
            _option = State(initialValue: entry.type)
        case .followUp(let entry):
            _title = State(initialValue: entry.title)
            _details = State(initialValue: entry.note ?? "")
            _option = State(initialValue: entry.assignedToId ?? "")
            if let id = entry.assignedToId, !options.contains(where: { $0.id == id }) {
                options.append(AssignableUser(id: id, fullName: entry.assignedToName ?? id))
            }
        }
        self.staff = options
    }

    private var interaction: Bool {
        if case .interaction = record { return true }
        return false
    }

    var body: some View {
        NavigationStack {
            Form {
                if let problem { InlineErrorText(message: problem) }
                Section {
                    TextField(interaction ? i18n.shop("Summary", "摘要") : i18n.shop("Title", "标题"),
                              text: $title, axis: .vertical)
                    TextField(interaction ? i18n.shop("Details", "详情") : i18n.shop("Note", "备注"),
                              text: $details, axis: .vertical)
                        .lineLimit(2...8)
                    AdaptiveDatePicker(interaction ? i18n.shop("Occurred", "发生时间") : i18n.shop("Due", "截止时间"),
                                       selection: $date, displayedComponents: [.date, .hourAndMinute])
                    if interaction {
                        Picker(i18n.shop("Type", "类型"), selection: $option) {
                            ForEach(CustomerCrmLabels.interactionTypes, id: \.0) { value, name in
                                Text(LocalizedStringKey(name)).tag(value)
                            }
                        }
                    } else {
                        FormOptionPicker(title: "Assignee", selection: $option, options: staff,
                                         id: \.id, placeholder: "Unassigned") { $0.fullName }
                    }
                }
            }
            .navigationTitle(interaction ? i18n.shop("Edit interaction", "编辑互动记录") : i18n.shop("Edit follow-up", "编辑跟进"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(i18n.t("common.cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView() }
                    else {
                        Button(i18n.shop("Save", "保存")) { Task { await save() } }
                            .disabled(title.nilIfBlank == nil || !auth.has("crm.manage"))
                    }
                }
            }
            .disabled(saving)
            .interactiveDismissDisabled(saving)
            .onAppear { session = AppSessionIdentity(auth) }
            .onChange(of: AppSessionIdentity(auth)) { dismiss() }
        }
    }

    private func save() async {
        guard !saving, let session, session.isCurrent(auth), auth.has("crm.manage"), auth.has("crm.view"),
              let patch = record.patch(title: title, details: details, date: date, option: option) else { return }
        saving = true
        problem = nil
        defer { saving = false }
        do {
            let _: EmptyResponse = try await APIClient.shared.request(record.path, pathSegments: [record.id],
                method: "PATCH", body: patch, expectedServerURL: session.server)
            guard session.isCurrent(auth) else { return }
            dismiss()
            onSaved()
        } catch {
            if session.isCurrent(auth) { problem = error.localizedDescription }
        }
    }
}
