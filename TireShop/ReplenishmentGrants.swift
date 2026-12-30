import SwiftUI

struct PlanningGrant: Decodable {
    let userId, warehouseId: String
    let grantedById, createdAt: String?
}

struct PlanningGrantUpdate: Encodable, Equatable {
    let userId: String
    let warehouseIds: [String]
    let reason: String

    init?(user: String, original: Set<String>, selected: Set<String>, reason: String) {
        guard let user = user.nilIfBlank, user.utf16.count <= 100, !user.contains(where: \.isWhitespace),
              let reason = reason.nilIfBlank, reason.utf16.count <= 4000,
              selected != original, selected.count <= 1000,
              selected.allSatisfy({ $0.nilIfBlank != nil && $0.utf16.count <= 100 && !$0.contains(where: \.isWhitespace) }) else { return nil }
        userId = user
        warehouseIds = selected.sorted()
        self.reason = reason
    }

    func stillCurrent(_ rows: [PlanningGrant], original: Set<String>) -> Bool {
        rows.allSatisfy { $0.userId == userId } && Set(rows.map(\.warehouseId)) == original
    }
}

struct PlanningGrantsScreen: View {
    let warehouses: [PlanningWarehouse]
    let onSave: () -> Void
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @State private var users = [UserAccount]()
    @State private var user = ""
    @State private var search = ""
    @State private var loaded: String?
    @State private var grants = [PlanningGrant]()
    @State private var selected = Set<String>()
    @State private var additional = ""
    @State private var reason = ""
    @State private var busy = false
    @State private var confirm = false
    @State private var errorText: String?
    @State private var saved = false
    @State private var session: AppSessionIdentity?

    private var allowed: Bool {
        auth.has("replenishment.scope.manage") && auth.user?.isDemo != true && session?.isCurrent(auth) == true
    }
    private var original: Set<String> { Set(grants.map(\.warehouseId)) }
    private var update: PlanningGrantUpdate? {
        guard loaded == user.nilIfBlank, additional.nilIfBlank == nil else { return nil }
        return PlanningGrantUpdate(user: user, original: original, selected: selected, reason: reason)
    }
    private var extra: [String] {
        original.union(selected).subtracting(warehouses.map(\.id)).sorted()
    }

    var body: some View {
        Form {
            if allowed {
                Section(i18n.plan("Operator", "操作员")) {
                    if auth.has("users.manage"), !users.isEmpty {
                        DisclosureGroup(i18n.plan("Find a user", "查找用户")) {
                            TextField(i18n.plan("Name or email", "姓名或邮箱"), text: $search).autocorrectionDisabled()
                            ForEach(users.filter { search.isEmpty || ($0.fullName + " " + $0.email).localizedCaseInsensitiveContains(search) }.prefix(30)) { item in
                                Button(item.fullName + " · " + item.email) { user = item.id }
                            }
                        }
                    }
                    TextField(i18n.plan("User ID", "用户 ID"), text: $user)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onChange(of: user) { clear() }
                    Button(i18n.plan("Load existing access", "加载现有权限")) { Task { await load() } }
                        .disabled(user.nilIfBlank == nil || user.utf16.count > 100)
                }
                if busy { ProgressView() }
                if let errorText { InlineErrorText(message: errorText) }
                if saved { Label(i18n.plan("Access saved", "权限已保存"), systemImage: "checkmark.circle") }
                if let loaded, loaded == user.nilIfBlank {
                    Section {
                        ForEach(warehouses) { warehouse in
                            toggle(warehouse.id, warehouse.code + " · " + warehouse.name)
                        }
                        ForEach(extra, id: \.self) { id in toggle(id, id) }
                        TextField(i18n.plan("Other warehouse ID", "其他仓库 ID"), text: $additional)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button(i18n.plan("Include warehouse", "加入仓库")) {
                            if let id = additional.nilIfBlank { selected.insert(id); additional = "" }
                        }.disabled(additional.nilIfBlank == nil || additional.utf16.count > 100 || additional.contains(where: \.isWhitespace))
                    } header: { Text(i18n.plan("Warehouse access", "仓库权限")) }
                    footer: { Text(i18n.plan("Saving replaces this user’s complete warehouse list. Other current IDs stay selected unless you remove them.",
                                              "保存将替换该用户的全部仓库授权，未手动取消的其他仓库 ID 将保留。")) }
                    Section {
                        TextField(i18n.plan("Reason for access change", "授权变更原因"), text: $reason, axis: .vertical)
                        Text(summary).font(.footnote)
                        Button(i18n.plan("Review access changes", "复核权限变更")) { confirm = true }.disabled(update == nil)
                    }
                    .onChange(of: selected) { saved = false }
                }
            }
        }
        .navigationTitle(i18n.plan("Warehouse grants", "仓库授权"))
        .navigationBarTitleDisplayMode(.inline)
        .disabled(busy)
        .confirmationDialog(i18n.plan("Replace grants for ", "替换用户权限 ") + user + "?", isPresented: $confirm, titleVisibility: .visible) {
            Button(i18n.plan("Apply access changes", "应用权限变更"), role: original.subtracting(selected).isEmpty ? nil : .destructive) {
                Task { await save() }
            }
            Button(i18n.plan("Cancel", "取消"), role: .cancel) {}
        } message: { Text(summary) }
        .task {
            session = AppSessionIdentity(auth)
            guard allowed, auth.has("users.manage") else { return }
            let accounts = try? await UsersAPI().list()
            if allowed, auth.has("users.manage"), !Task.isCancelled { users = accounts ?? [] }
        }
    }

    private var summary: String {
        let additions = selected.subtracting(original).sorted().joined(separator: ", ")
        let removals = original.subtracting(selected).sorted().joined(separator: ", ")
        return i18n.plan("Add ", "新增 ") + (additions.nilIfBlank ?? "—") + "\n" +
            i18n.plan("Remove ", "移除 ") + (removals.nilIfBlank ?? "—")
    }

    private func toggle(_ id: String, _ label: String) -> some View {
        Toggle(isOn: Binding(get: { selected.contains(id) }, set: { on in
            if on { selected.insert(id) } else { selected.remove(id) }
        })) {
            VStack(alignment: .leading) {
                Text(label)
                if let grant = grants.first(where: { $0.warehouseId == id }), let date = grant.createdAt {
                    Text(AppFormat.dateTime(date)).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func clear() {
        loaded = nil
        selected = []
        grants = []
        additional = ""
        reason = ""
        saved = false
        errorText = nil
    }

    @MainActor private func load() async {
        guard allowed, !busy, let id = user.nilIfBlank else { return }
        busy = true
        defer { busy = false }
        clear()
        do {
            let entries: [PlanningGrant] = try await ReplenishmentAPI.load("warehouse-grants", ["userId": id])
            guard allowed, id == user.nilIfBlank, entries.allSatisfy({ $0.userId == id }) else { return }
            grants = entries
            selected = Set(entries.map(\.warehouseId))
            loaded = id
        } catch { if allowed { errorText = error.localizedDescription } }
    }

    @MainActor private func save() async {
        struct Result: Decodable { let userId: String; let warehouseIds: [String] }
        guard allowed, !busy, let request = update else { return }
        busy = true
        defer { busy = false }
        errorText = nil
        do {
            // The endpoint replaces the full list without an expectedVersion.
            // Check again after confirmation to detect concurrent changes.
            let entries: [PlanningGrant] = try await ReplenishmentAPI.load("warehouse-grants", ["userId": request.userId])
            guard allowed, update == request else { return }
            guard request.stillCurrent(entries, original: original) else {
                clear()
                errorText = i18n.plan("Access changed elsewhere. Reload and review the current grants.", "权限已被其他人修改，请重新加载并复核。")
                return
            }
            let result: Result = try await APIClient.shared.request("/replenishment/warehouse-grants", method: "PUT",
                                                                    body: request, expectedServerURL: session?.server)
            guard allowed else { return }
            guard result.userId == request.userId, result.warehouseIds.sorted() == request.warehouseIds else { throw URLError(.badServerResponse) }
            onSave()
            grants = result.warehouseIds.map { PlanningGrant(userId: result.userId, warehouseId: $0, grantedById: auth.user?.id, createdAt: nil) }
            reason = ""
            saved = true
        } catch { if allowed { errorText = error.localizedDescription } }
    }
}
