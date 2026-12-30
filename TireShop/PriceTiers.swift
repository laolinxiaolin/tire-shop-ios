import SwiftUI

struct TierChange: Encodable {
    let name: String
    let percentOffRetail: Double?
    let active: Bool
    let editing: Bool

    init?(name: String, percent: String, active: Bool, editing: Bool) {
        guard let name = name.nilIfBlank else { return nil }
        self.name = name
        self.active = active
        self.editing = editing
        if let value = percent.nilIfBlank {
            guard let n = Double(value.replacingOccurrences(of: ",", with: ".")), (0...100).contains(n) else { return nil }
            percentOffRetail = n / 100
        } else {
            percentOffRetail = nil
        }
    }

    private enum CodingKeys: String, CodingKey { case name, percentOffRetail, active }
    func encode(to encoder: Encoder) throws {
        var body = encoder.container(keyedBy: CodingKeys.self)
        try body.encode(name, forKey: .name)
        try body.encode(active, forKey: .active)
        if editing || percentOffRetail != nil { try body.encode(percentOffRetail, forKey: .percentOffRetail) }
    }
}

private struct TierDraft: Identifiable {
    let id: String
    let editing: Bool
    var name: String
    var percent: String
    var active: Bool

    init(_ tier: PriceTier? = nil) {
        id = tier?.id ?? UUID().uuidString
        editing = tier != nil
        name = tier?.name ?? ""
        percent = tier?.percentOffRetail.flatMap(Double.init).map { SaleTaxPercentage.text($0 * 100) } ?? ""
        active = tier?.active ?? true
    }
}

struct PriceTiersScreen: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @State private var tiers = [PriceTier]()
    @State private var target: TierDraft?
    @State private var deleting: [PriceTier] = []
    @State private var selected: Set<String> = []
    @State private var loading = false
    @State private var deletingNow = false
    @State private var error: String?

    private var canManage: Bool { auth.has("pricing.manage") && auth.user?.isDemo != true }

    var body: some View {
        List(selection: $selected) {
            if let error { Text(error).foregroundStyle(Theme.danger) }
            if loading { ProgressView() }
            if !loading && tiers.isEmpty && error == nil { Text(i18n.t("tier.empty")) }
            ForEach(tiers) { tier in
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(tier.name).font(.headline)
                        Text(i18n.t("tier.assigned", ["count": String(tier.customerCount ?? 0)]))
                        if !tier.active { Text(i18n.t("tier.inactive")).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    if let percent = TierDraft(tier).percent.nilIfBlank { Text(percent + "%").monospacedDigit() }
                    if canManage {
                        Button { target = TierDraft(tier) } label: {
                            Image(systemName: "pencil").frame(width: 44, height: 44)
                        }.buttonStyle(.borderless).accessibilityLabel(i18n.t("tier.edit"))
                    }
                }
                .tag(tier.id)
                .swipeActions {
                    if canManage && (tier.customerCount ?? 0) == 0 {
                        Button(role: .destructive) { deleting = [tier] } label: { Image(systemName: "trash") }
                    }
                }
            }
        }
        .disabled(deletingNow)
        .refreshable { await load() }
        .task(id: auth.sessionRevision) { await load() }
        .toolbar {
            if canManage {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    EditButton()
                    Button { target = TierDraft() } label: { Label(i18n.t("tier.add"), systemImage: "plus") }
                }
                if !selected.isEmpty {
                    ToolbarItem(placement: .bottomBar) {
                        Button(role: .destructive) {
                            deleting = tiers.filter { selected.contains($0.id) }
                        } label: { Label(i18n.t("tier.remove"), systemImage: "trash") }
                        .disabled(tiers.contains { selected.contains($0.id) && ($0.customerCount ?? 0) != 0 })
                    }
                }
            }
        }
        .sheet(item: $target) { item in
            TierForm(draft: item) { await load() }
        }
        .confirmationDialog(i18n.t("tier.remove"), isPresented: Binding(
            get: { !deleting.isEmpty }, set: { if !$0 { deleting = [] } }
        ), titleVisibility: .visible, presenting: deleting) { rows in
            Button(i18n.t("tier.remove"), role: .destructive) { Task { await remove(rows) } }
        } message: { rows in Text(rows.map(\.name).joined(separator: ", ")) }
    }

    private func load() async {
        guard auth.has("customers.view"), !loading else { return }
        let session = AppSessionIdentity(auth)
        loading = true
        error = nil
        defer { loading = false }
        do {
            let result = try await PriceTiersAPI().list()
            guard session.isCurrent(auth) else { return }
            tiers = result
            selected.formIntersection(result.map(\.id))
        } catch { if session.isCurrent(auth) { self.error = error.localizedDescription } }
    }

    private func remove(_ rows: [PriceTier]) async {
        guard !deletingNow else { return }
        let session = AppSessionIdentity(auth)
        deletingNow = true
        defer { deletingNow = false }
        var failures = [String]()
        for item in rows {
            guard canManage, session.isCurrent(auth), !Task.isCancelled else { return }
            do {
                let _: EmptyResponse = try await APIClient.shared.request("/price-tiers", pathComponent: item.id, method: "DELETE")
            } catch { failures.append(item.name + " · " + error.localizedDescription) }
        }
        guard session.isCurrent(auth) else { return }
        await load()
        if !failures.isEmpty { error = failures.joined(separator: "\n") }
    }
}

private struct TierForm: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss
    @State var draft: TierDraft
    let onSave: () async -> Void
    @State private var working = false
    @State private var error: String?

    private var input: TierChange? {
        TierChange(name: draft.name, percent: draft.percent, active: draft.active, editing: draft.editing)
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField(i18n.t("tier.name"), text: $draft.name)
                TextField(i18n.t("tier.percent"), text: $draft.percent).keyboardType(.decimalPad)
                Toggle(i18n.t("tier.active"), isOn: $draft.active)
                if let error { Text(error).foregroundStyle(Theme.danger) }
            }
            .navigationTitle(i18n.t(draft.editing ? "tier.edit" : "tier.add"))
            .interactiveDismissDisabled(working)
            .disabled(working)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(i18n.t("common.save")) { Task { await save() } }
                        .disabled(input == nil || working || !auth.has("pricing.manage"))
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button(i18n.t("common.cancel")) { dismiss() }.disabled(working)
                }
            }
        }
    }

    private func save() async {
        guard let input, !working, auth.has("pricing.manage"), auth.user?.isDemo != true else { return }
        working = true
        defer { working = false }
        let session = AppSessionIdentity(auth)
        do {
            let path = draft.editing ? "/price-tiers/\(draft.id)" : "/price-tiers"
            let _: EmptyResponse = try await APIClient.shared.request(path, method: draft.editing ? "PATCH" : "POST", body: input)
            guard session.isCurrent(auth) else { return }
            dismiss()
            await onSave()
        } catch { if session.isCurrent(auth) { self.error = error.localizedDescription } }
    }
}
