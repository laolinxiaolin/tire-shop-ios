import SwiftUI

/// The server merges supplied keys. A table edit must leave other tables and planning filters alone.
struct UserPreferences: Codable, Equatable {
    var monthlySalesColumns, monthlySalesHiddenColumns: [String]?
    var inventoryColumns, inventoryHiddenColumns: [String]?
    var skuColumns, skuHiddenColumns: [String]?
    var replenishmentFilters: [String: String]?
}

enum ColumnTable {
    case inventory, sku, monthlySales

    func saved(in settings: UserPreferences) -> (order: [String]?, hidden: [String]?) {
        switch self {
        case .inventory: return (settings.inventoryColumns, settings.inventoryHiddenColumns)
        case .sku: return (settings.skuColumns, settings.skuHiddenColumns)
        case .monthlySales: return (settings.monthlySalesColumns, settings.monthlySalesHiddenColumns)
        }
    }

    func patch(order: [String], hidden: [String]) -> UserPreferences {
        switch self {
        case .inventory: return UserPreferences(inventoryColumns: order, inventoryHiddenColumns: hidden)
        case .sku: return UserPreferences(skuColumns: order, skuHiddenColumns: hidden)
        case .monthlySales: return UserPreferences(monthlySalesColumns: order, monthlySalesHiddenColumns: hidden)
        }
    }
}

protocol TableField: RawRepresentable, Hashable where RawValue == String {
    @MainActor func title(_ i18n: I18nStore) -> String
}

struct TableColumns<Field: TableField>: Equatable {
    let table: ColumnTable
    let defaults: [Field]
    var order: [Field]
    var hidden: Set<Field>

    init(_ table: ColumnTable, defaults: [Field], settings: UserPreferences = .init()) {
        self.table = table
        self.defaults = defaults
        let saved = table.saved(in: settings)
        let known = Set(defaults)
        var seen: Set<Field> = []
        let stored = (saved.order ?? []).compactMap(Field.init(rawValue:)).filter { known.contains($0) && seen.insert($0).inserted }
        let missing = defaults.filter { !seen.contains($0) }
        order = stored + missing
        // Older iOS versions only wrote the visible report keys. Keep that selection
        // until the first edit migrates it to the web's separate order and hidden lists.
        if table == .monthlySales, saved.hidden == nil, !stored.isEmpty {
            hidden = Set(missing)
        } else {
            hidden = Set((saved.hidden ?? []).compactMap(Field.init(rawValue:))).intersection(known)
        }
        if hidden.count == defaults.count, let first = order.first { hidden.remove(first) }
    }

    var visible: [Field] { order.filter { !hidden.contains($0) } }
    var patch: UserPreferences {
        table.patch(order: order.map(\.rawValue), hidden: order.filter(hidden.contains).map(\.rawValue))
    }

    mutating func toggle(_ field: Field) {
        if hidden.contains(field) { hidden.remove(field) }
        else if visible.count > 1 { hidden.insert(field) }
    }

    mutating func reset() {
        order = defaults
        hidden = []
    }
}

struct ColumnEditor<Field: TableField>: View {
    @EnvironmentObject private var i18n: I18nStore
    @EnvironmentObject private var auth: AuthStore
    @Environment(\.dismiss) private var dismiss
    @State private var draft: TableColumns<Field>
    @State private var saving = false
    @State private var error: String?
    let onSave: (TableColumns<Field>) -> Void
    let client: APIClient

    init(_ columns: TableColumns<Field>, client: APIClient = .shared, onSave: @escaping (TableColumns<Field>) -> Void) {
        _draft = State(initialValue: columns)
        self.client = client
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            List {
                if let error { Text(error).foregroundStyle(Theme.danger) }
                Section {
                    ForEach(draft.order, id: \.self) { field in
                        Toggle(field.title(i18n), isOn: Binding(
                            get: { !draft.hidden.contains(field) },
                            set: { _ in draft.toggle(field) }
                        ))
                        .disabled(!draft.hidden.contains(field) && draft.visible.count == 1)
                        .frame(minHeight: 44)
                    }
                    .onMove { draft.order.move(fromOffsets: $0, toOffset: $1) }
                } footer: {
                    Text(i18n.shop("Drag to reorder. Keep at least one column visible. Changes also apply on the web.", "拖动可排序，至少保留一列。更改也会同步到网页版。"))
                }
                Button(i18n.shop("Reset columns", "重置列")) { draft.reset() }
            }
            .environment(\.editMode, .constant(.active))
            .disabled(saving)
            .navigationTitle(i18n.shop("Customize columns", "自定义列"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(i18n.t("common.cancel")) { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(i18n.t("common.save")) { Task { await save() } }.disabled(saving)
                }
            }
            .interactiveDismissDisabled(saving)
        }
    }

    @MainActor private func save() async {
        guard !saving, !draft.visible.isEmpty else { return }
        let session = AppSessionIdentity(auth)
        saving = true
        defer { saving = false }
        do {
            _ = try await UsersAPI(client: client).updatePreferences(draft.patch, server: session.server)
            guard session.isCurrent(auth) else { return }
            onSave(draft)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
