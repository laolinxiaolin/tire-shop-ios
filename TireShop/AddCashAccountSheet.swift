import SwiftUI

struct AddCashAccountSheet: View {
    @Environment(\.ledgerFilter) private var ledger
    @State private var selected = Set<String>()
    @State private var initialized = false
    let onCreated: (CashAccount) -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @State private var name = ""
    @State private var saving = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(i18n.t("accounting.cash.addAccountHelp"))
                        .font(.subheadline)
                        .foregroundStyle(Theme.muted)
                    AppTextField(
                        label: i18n.t("accounting.cash.accountName"),
                        text: $name,
                        placeholder: i18n.t("accounting.cash.accountNamePlaceholder")
                    )
                }
                .disabled(saving)
                if !ledger.sites.isEmpty {
                    Section(i18n.accounting("Warehouse access", "仓库权限")) {
                        ForEach(ledger.sites.filter { $0.active == true }) { site in
                            Toggle(site.label(i18n), isOn: Binding(
                                get: { selected.contains(site.id) },
                                set: { if $0 { selected.insert(site.id) } else { selected.remove(site.id) } }
                            ))
                        }
                        if selected.isEmpty { Text(i18n.accounting("Company only", "仅限公司")).foregroundStyle(Theme.muted) }
                    }.disabled(saving)
                }
                if let errorMessage {
                    Section { Text(errorMessage).foregroundStyle(Theme.danger) }
                }
            }
            .navigationTitle(i18n.t("accounting.cash.addAccount"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(i18n.t("common.cancel")) { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(i18n.t(saving ? "accounting.cash.adding" : "accounting.cash.addAccount")) {
                        Task { await save() }
                    }
                    .disabled(saving || name.nilIfBlank == nil || name.count > 100 || !auth.administersLedger)
                }
            }
            .interactiveDismissDisabled(saving)
            .onAppear {
                guard !initialized else { return }
                initialized = true
                if let id = ledger.warehouseID, ledger.active { selected.insert(id) }
            }
        }
    }

    @MainActor
    private func save() async {
        guard !saving, auth.administersLedger, let name = name.nilIfBlank, name.count <= 100 else { return }
        saving = true
        errorMessage = nil
        defer { saving = false }
        do {
            let session = AppSessionIdentity(auth)
            let ids = auth.user?.warehouseScope == nil ? nil : selected.sorted()
            let account = try await CashAccountsAPI().createAccount(name: name, warehouseIDs: ids)
            guard session.isCurrent(auth), auth.administersLedger else { return }
            onCreated(account)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
