import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Users

private struct UserEditTarget: Identifiable {
    let user: UserAccount?
    var id: String { user?.id ?? "new" }
}

struct UsersNativeView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore

    @State private var users: [UserAccount] = []
    @State private var roles: [AssignableRole] = []
    @State private var warehouses: [Warehouse] = []
    @State private var loaded = false
    @State private var errorMessage: String?
    @State private var search = ""
    @State private var editing: UserEditTarget?
    @State private var resetTarget: UserAccount?
    @State private var mfaTarget: UserAccount?
    @State private var actionError: String?

    private var canManage: Bool { auth.canManageStaff && !roles.isEmpty }

    private var filtered: [UserAccount] {
        guard let needle = search.nilIfBlank?.lowercased() else { return users }
        return users.filter {
            $0.fullName.lowercased().contains(needle)
                || $0.email.lowercased().contains(needle)
                || $0.roleName.lowercased().contains(needle)
        }
    }

    var body: some View {
        Group {
            let rows = filtered
            if !loaded {
                LoadingView(label: "Loading...")
            } else if let errorMessage, users.isEmpty {
                RetryView(message: errorMessage) { Task { await load() } }
            } else if rows.isEmpty {
                EmptyStateView(text: search.nilIfBlank == nil ? "No users yet." : "No users match \"\(search)\".")
            } else {
                List(rows) { user in
                    UserRow(user: user)
                        .contentShape(Rectangle())
                        .onTapGesture { if canManage { editing = UserEditTarget(user: user) } }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if canManage && user.id != auth.user?.id { rowActions(user) }
                        }
                }
                .listStyle(.plain)
            }
        }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Search name, email, role")
        .toolbar {
            if canManage {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { editing = UserEditTarget(user: nil) } label: {
                        Label(i18n.t("users.createTitle"), systemImage: "plus")
                    }
                }
            }
        }
        .sheet(item: $editing) { target in
            UserEditorView(user: target.user, roles: roles, warehouses: warehouses) {
                editing = nil
                Task { await load() }
            }
        }
        .sheet(item: $resetTarget) { user in
            ResetPasswordView(user: user) { resetTarget = nil }
        }
        .alert("Reset two-step verification?", isPresented: Binding(get: { mfaTarget != nil }, set: { if !$0 { mfaTarget = nil } })) {
            Button("Cancel", role: .cancel) { mfaTarget = nil }
            Button("Reset", role: .destructive) {
                if let user = mfaTarget { Task { await resetMfa(user) } }
                mfaTarget = nil
            }
        } message: {
            Text("\(mfaTarget?.fullName ?? "This user") will be prompted to set up two-step verification again at next sign-in.")
        }
        .alert("Action failed", isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
            Button("OK", role: .cancel) { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
        .task { if !loaded { await load() } }
    }

    @ViewBuilder
    private func rowActions(_ user: UserAccount) -> some View {
        Button {
            Task { await setActive(user, active: !user.active) }
        } label: {
            Label(user.active ? "Deactivate" : "Activate", systemImage: user.active ? "person.slash" : "person.fill.checkmark")
        }
        .tint(user.active ? Theme.danger : Theme.success)

        if !auth.isLocal {
            Button { resetTarget = user } label: {
                Label("Password", systemImage: "key")
            }
            .tint(Theme.primary)

            Button { mfaTarget = user } label: {
                Label("MFA", systemImage: "lock.rotation")
            }
            .tint(.orange)
        }
    }

    @MainActor
    private func load() async {
        do {
            async let usersTask = UsersAPI().list()
            let directory = try await StaffDirectory.load(admin: auth.user?.isAdmin == true, legacy: auth.user?.warehouseScope == nil)
            users = try await usersTask
            roles = directory.roles
            warehouses = directory.warehouses
            errorMessage = nil
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load users."
        }
        loaded = true
    }

    @MainActor
    private func setActive(_ user: UserAccount, active: Bool) async {
        do {
            _ = try await UsersAPI().update(
                id: user.id,
                body: UserPatchInput(fullName: nil, roleId: nil, active: active, homeWarehouse: nil)
            )
            await load()
        } catch {
            actionError = (error as? LocalizedError)?.errorDescription ?? "Could not update the user."
        }
    }

    @MainActor
    private func resetMfa(_ user: UserAccount) async {
        do {
            _ = try await UsersAPI().resetMfa(id: user.id)
        } catch {
            actionError = (error as? LocalizedError)?.errorDescription ?? "Could not reset two-step verification."
        }
    }
}

private struct UserRow: View {
    @EnvironmentObject private var i18n: I18nStore
    let user: UserAccount

    var body: some View {
        AdaptiveStack(alignment: .firstTextBaseline, spacing: Theme.Space.md) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(user.fullName)
                    .font(.body)
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.text)
                Text(user.email)
                    .font(.subheadline)
                    .foregroundStyle(Theme.muted)
                if let employee = user.employee { Label(employee.fullName, systemImage: "person.badge.key").font(.caption) }
                AdaptiveStack(spacing: Theme.Space.sm) {
                    Text(user.roleName)
                    if user.warehouseScope == "ALL" {
                        Label(i18n.t("inventory.allWarehouses"), systemImage: "globe")
                    } else if let site = user.warehouse, user.warehouseScope == "LOCAL" {
                        Label(site.code + (site.active ? "" : i18n.shop(" · Inactive", " · 已停用")), systemImage: "building.2")
                    } else if user.warehouseScope != nil {
                        Label(i18n.shop("Unassigned · sign-in blocked", "未分配 · 禁止登录"), systemImage: "lock").foregroundStyle(Theme.warning)
                    } else if let warehouse = user.homeWarehouse?.nilIfBlank {
                        Label(warehouse, systemImage: "building.2")
                    }
                    if user.mfaMethod != nil {
                        Label("MFA", systemImage: "lock.fill")
                    }
                    if user.demo == true {
                        Label("Demo", systemImage: "flask")
                            .foregroundStyle(Theme.primary)
                    }
                }
                .font(.caption)
                .foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            StatusPill(text: user.active ? "Active" : "Inactive", color: user.active ? Theme.success : Theme.muted)
        }
        .padding(.vertical, Theme.Space.xs)
    }
}

struct UserEditorView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    let user: UserAccount?
    let roles: [AssignableRole]
    let warehouses: [Warehouse]
    var employee: Employee? = nil
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var fullName = ""
    @State private var email = ""
    @State private var password = ""
    @State private var assignment = StaffAssignment(roleId: "", access: "", home: "")
    @State private var active = true
    @State private var demo = false
    @State private var saving = false
    @State private var errorMessage: String?

    private var isNew: Bool { user == nil }

    private var own: Bool { user?.id == auth.user?.id && user != nil }
    private var bodyToSave: StaffAccessWrite? {
        guard let actor = auth.user else { return nil }
        return assignment.write(actor: actor, target: user, fullName: fullName, email: email, password: password,
                                active: active, demo: demo, employeeID: employee?.id, roles: roles, warehouses: warehouses)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Account") {
                    TextField("Full name", text: $fullName)
                        .textContentType(.name)
                    if isNew {
                        TextField("Email", text: $email)
                            .keyboardType(.emailAddress)
                            .textContentType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } else {
                        LabeledContent("Email", value: email)
                    }
                }

                if isNew {
                    Section {
                        SecureField("Password", text: $password)
                            .textContentType(.newPassword)
                        StaffPasswordActions(password: $password)
                    } header: {
                        Text("Password")
                    } footer: {
                        Text("At least 8 characters. An administrator can reset it later.")
                    }
                }

                Section(i18n.shop("Role and access", "角色与访问范围")) {
                    Picker(i18n.t("profile.role"), selection: Binding(get: { assignment.roleId }, set: { assignment.selectRole($0) })) {
                        Text(i18n.t("common.select")).tag("")
                        ForEach(roles) { Text($0.name).tag($0.id) }
                    }.disabled(own)
                    if auth.isLocal {
                        LabeledContent(i18n.shop("Assigned warehouse", "分配仓库"), value: auth.localWarehouseCode ?? "—")
                        Text(i18n.shop("Only an administrator can move staff or reset their login.", "调仓和重置登录信息请联系管理员。")).font(.footnote)
                    } else if auth.user?.warehouseScope != nil {
                        Picker(i18n.shop("Warehouse access", "仓库访问范围"), selection: $assignment.access) {
                            Text(i18n.t("common.select")).tag("")
                            if assignment.roleId != "role_manager" {
                                Text(i18n.t("inventory.allWarehouses")).tag("ALL")
                                Text(i18n.shop("Unassigned · sign-in blocked", "未分配 · 禁止登录")).tag("UNASSIGNED")
                            }
                            ForEach(warehouses.filter(\.active)) { Text($0.code + " · " + $0.name).tag($0.id) }
                        }.disabled(own || assignment.roleId == "role_admin")
                        if !isNew && !own {
                            Text(i18n.shop("Changing access ends this person’s current sessions.", "更改访问权限后，该用户需要重新登录。")).font(.footnote)
                        }
                    }
                    if !warehouses.isEmpty && (assignment.access == "ALL" || auth.user?.warehouseScope == nil) {
                        WarehousePicker(title: i18n.shop("Sales default", "默认销售仓库"), selection: $assignment.home,
                                        warehouses: warehouses, placeholder: "System default")
                    }
                    if assignment.roleId == "role_sales" && employee == nil && user?.employee == nil {
                        Text(i18n.shop("Link the employee in Employees to see assigned sales and customers.", "请在员工页面关联该登录账号，以查看分配的销售和客户。")).font(.footnote)
                    }
                }
                if !own && !isNew { Toggle("Active", isOn: $active) }
                if !own && auth.user?.isAdmin == true { Toggle("Demo mode", isOn: $demo) }

                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red).font(.subheadline)
                }
            }
            .disabled(saving)
            .interactiveDismissDisabled(saving)
            .navigationTitle(isNew ? "New User" : "Edit User")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                        .disabled(saving || bodyToSave == nil)
                }
            }
            .onAppear(perform: seed)
        }
    }

    private func seed() {
        fullName = user?.fullName ?? employee?.fullName ?? ""
        email = user?.email ?? employee?.email ?? ""
        assignment.roleId = user?.roleId ?? roles.first(where: { $0.id == "role_sales" })?.id ?? ""
        if assignment.roleId == "role_admin" || user?.warehouseScope == "ALL" { assignment.access = "ALL" }
        else if user?.warehouseScope == "UNASSIGNED" { assignment.access = "UNASSIGNED" }
        else { assignment.access = warehouses.first { $0.id == user?.warehouseId && $0.active }?.id ?? "" }
        assignment.home = warehouses.first { $0.code == user?.homeWarehouse && $0.active }?.code ?? ""
        active = user?.active ?? true
        demo = user?.demo ?? false
    }

    @MainActor
    private func save() async {
        guard !saving, let body = bodyToSave else { return }
        let session = AppSessionIdentity(auth)
        saving = true
        defer { saving = false }
        errorMessage = nil
        do {
            let _: EmptyResponse = try await APIClient.shared.request("/users", pathSegments: user.map { [$0.id] } ?? [],
                method: isNew ? "POST" : "PATCH", body: body, expectedServerURL: session.server)
            guard session.isCurrent(auth) else { return }
            onSaved()
            dismiss()
        } catch { if session.isCurrent(auth) { errorMessage = error.localizedDescription } }
    }
}

private struct ResetPasswordView: View {
    let user: UserAccount
    let onDone: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var confirm = ""
    @State private var saving = false
    @State private var errorMessage: String?

    private var canSave: Bool { password.count >= 8 && password == confirm }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("New password", text: $password)
                        .textContentType(.newPassword)
                    SecureField("Confirm password", text: $confirm)
                        .textContentType(.newPassword)
                    StaffPasswordActions(password: $password, confirm: $confirm)
                } header: {
                    Text("Reset password for \(user.fullName)")
                } footer: {
                    Text("At least 8 characters.")
                }

                if password.count > 0, password != confirm {
                    Text("Passwords do not match.").foregroundStyle(.red).font(.subheadline)
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red).font(.subheadline)
                }
            }
            .disabled(saving)
            .interactiveDismissDisabled(saving)
            .navigationTitle("Reset Password")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { onDone(); dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                        .disabled(saving || !canSave)
                }
            }
        }
    }

    @MainActor
    private func save() async {
        saving = true
        errorMessage = nil
        do {
            _ = try await UsersAPI().resetPassword(id: user.id, password: password)
            onDone()
            dismiss()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not reset the password."
        }
        saving = false
    }
}

// MARK: - Roles

enum PermState: String, CaseIterable, Identifiable {
    case off
    case approval
    case granted

    var id: String { rawValue }

    var label: String {
        switch self {
        case .off: return "Off"
        case .approval: return "Approval"
        case .granted: return "Granted"
        }
    }

    static func initialStates(role: Role?, catalog: [PermissionGroup]) -> [String: PermState] {
        // The catalog supplies labels, not the source of truth for saved grants.
        var states: [String: PermState] = [:]
        for key in role?.approvalPermissions ?? [] { states[key] = .approval }
        for key in role?.permissions ?? [] { states[key] = .granted }
        for group in catalog {
            for permission in group.permissions where states[permission.key] == nil {
                states[permission.key] = .off
            }
        }
        return states
    }
}

private struct RoleEditTarget: Identifiable {
    let role: Role?
    var id: String { role?.id ?? "new" }
}

struct RolesNativeView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore

    @State private var roles: [Role] = []
    @State private var catalog: [PermissionGroup] = []
    @State private var catalogLoaded = false
    @State private var loaded = false
    @State private var errorMessage: String?
    @State private var editing: RoleEditTarget?
    @State private var actionError: String?

    private var canManage: Bool { auth.has("users.manage") }

    var body: some View {
        Group {
            if !loaded {
                LoadingView(label: "Loading...")
            } else if let errorMessage, roles.isEmpty {
                RetryView(message: errorMessage) { Task { await load() } }
            } else if roles.isEmpty {
                EmptyStateView(text: i18n.t("roles.empty"))
            } else {
                List {
                    ForEach(roles) { role in
                        RoleRow(role: role)
                            .contentShape(Rectangle())
                            .onTapGesture { if canManage { editing = RoleEditTarget(role: role) } }
                            .swipeActions(edge: .trailing) {
                                if canManage, !role.isSystem {
                                    Button(role: .destructive) {
                                        Task { await remove(role) }
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                            }
                    }
                }
                .listStyle(.plain)
            }
        }
        .toolbar {
            if canManage {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { editing = RoleEditTarget(role: nil) } label: {
                        Label(i18n.t("roles.createTitle"), systemImage: "plus")
                    }
                    .disabled(!catalogLoaded)
                }
            }
        }
        .sheet(item: $editing) { target in
            RoleEditorView(role: target.role, catalog: catalog) {
                editing = nil
                Task { await load() }
            }
        }
        .alert("Action failed", isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
            Button("OK", role: .cancel) { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
        .task { if !loaded { await load() } }
    }

    @MainActor
    private func load() async {
        do {
            async let rolesTask = RolesAPI().list()
            async let catalogTask = RolesAPI().catalog()
            let (loadedRoles, loadedCatalog) = try await (rolesTask, catalogTask)
            roles = loadedRoles
            catalog = loadedCatalog
            catalogLoaded = true
            errorMessage = nil
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load roles."
        }
        loaded = true
    }

    @MainActor
    private func remove(_ role: Role) async {
        do {
            _ = try await RolesAPI().remove(id: role.id)
            await load()
        } catch {
            actionError = (error as? LocalizedError)?.errorDescription ?? "Could not delete the role."
        }
    }
}

private struct RoleRow: View {
    let role: Role

    var body: some View {
        AdaptiveStack(alignment: .firstTextBaseline, spacing: Theme.Space.md) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                AdaptiveStack(spacing: Theme.Space.sm) {
                    Text(role.name)
                        .font(.body)
                        .fontWeight(.semibold)
                        .foregroundStyle(Theme.text)
                    if role.isSystem {
                        StatusPill(text: "System", color: Theme.muted)
                    }
                }
                if let description = role.description?.nilIfBlank {
                    Text(description)
                        .font(.subheadline)
                        .foregroundStyle(Theme.muted)
                }
                Text("\(role.permissions.count) granted · \(role.approvalPermissions.count) approval")
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text("\(role.userCount) users")
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundStyle(Theme.muted)
        }
        .padding(.vertical, Theme.Space.xs)
    }
}

private struct RoleEditorView: View {
    @EnvironmentObject private var i18n: I18nStore
    let role: Role?
    let catalog: [PermissionGroup]
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var description = ""
    @State private var states: [String: PermState] = [:]
    @State private var saving = false
    @State private var errorMessage: String?

    private var isNew: Bool { role == nil }
    private var isSystem: Bool { role?.isSystem ?? false }
    private var isAdmin: Bool { role?.isAdmin == true || (isSystem && role?.name == "Admin") }
    private var nameLocked: Bool { !isNew && isSystem }
    private var permissionsLocked: Bool { isAdmin || (isSystem && role?.id == "role_manager") }
    private var saveDisabled: Bool { saving || (!nameLocked && name.nilIfBlank == nil) }

    var body: some View {
        NavigationStack {
            Form {
                Section("Role") {
                    TextField("Name", text: $name).disabled(nameLocked)
                    TextField("Description", text: $description, axis: .vertical)
                        .lineLimit(1...4)
                }

                if nameLocked {
                    Text("Built-in role names cannot be changed.")
                        .foregroundStyle(Theme.muted)
                        .font(.subheadline)
                }
                if isAdmin {
                    Label("The Admin role always holds every permission.", systemImage: "lock.fill")
                        .foregroundStyle(Theme.muted)
                        .font(.subheadline)
                }

                ForEach(catalog, id: \.group) { group in
                    Section(group.group.capitalized) {
                        ForEach(group.permissions, id: \.key) { permission in
                            permissionRow(permission)
                        }
                    }
                }

                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red).font(.subheadline)
                }
            }
            .navigationTitle(isNew ? "New Role" : (isSystem ? "Role" : "Edit Role"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                        .disabled(saveDisabled)
                }
            }
            .onAppear(perform: seed)
        }
    }

    private func permissionRow(_ permission: PermissionGroup.Permission) -> some View {
        let binding = Binding<PermState>(
            get: { isAdmin ? .granted : (states[permission.key] ?? .off) },
            set: { if !permissionsLocked { states[permission.key] = $0 } }
        )
        let approvable = permission.approvable ?? false
        return VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text(permission.label)
                .font(.subheadline)
                .foregroundStyle(Theme.text)
            Text(permission.key)
                .font(.caption2)
                .foregroundStyle(Theme.muted)
            if permission.reserved == true {
                Text(i18n.shop("Reserved for built-in roles", "仅限内置角色")).font(.caption)
            } else if let mode = permission.localMode {
                Text(mode == "approval" ? i18n.shop("Local staff must request approval", "本仓库员工需申请审批") :
                     i18n.shop("Unavailable to local staff", "本仓库员工不可用")).font(.caption)
            }
            Picker("State", selection: binding) {
                ForEach(PermState.allCases) { state in
                    if state != .approval || approvable {
                        Text(state.label).tag(state)
                    }
                }
            }
            .adaptivePickerStyle()
            .disabled(permissionsLocked || permission.reserved == true)
        }
        .padding(.vertical, Theme.Space.xs)
    }

    private func seed() {
        if let role {
            name = role.name
            description = role.description ?? ""
        }
        states = PermState.initialStates(role: role, catalog: catalog)
    }

    @MainActor
    private func save() async {
        saving = true
        errorMessage = nil
        let reserved = Set(catalog.flatMap(\.permissions).filter { $0.reserved == true }.map(\.key))
        let granted = states.filter { !reserved.contains($0.key) && $0.value == .granted }.map(\.key).sorted()
        let approval = states.filter { !reserved.contains($0.key) && $0.value == .approval }.map(\.key).sorted()
        do {
            if let role {
                let cleanDescription = description.nilIfBlank
                _ = try await RolesAPI().update(
                    id: role.id,
                    body: RolePatchInput(
                        name: nameLocked ? nil : name.nilIfBlank,
                        description: cleanDescription,
                        permissions: permissionsLocked ? nil : granted,
                        approvalPermissions: permissionsLocked ? nil : approval,
                        clearsDescription: cleanDescription == nil
                    )
                )
            } else {
                guard let cleanName = name.nilIfBlank else {
                    saving = false
                    return
                }
                _ = try await RolesAPI().create(
                    RoleCreateInput(name: cleanName, description: description.nilIfBlank, permissions: granted, approvalPermissions: approval)
                )
            }
            onSaved()
            dismiss()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not save the role."
        }
        saving = false
    }
}

// MARK: - API Keys

struct ApiKeysNativeView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore

    @State private var keys: [ApiKey] = []
    @State private var scopes: [AiScopeGroup] = []
    @State private var loaded = false
    @State private var errorMessage: String?
    @State private var creating = false
    @State private var created: ApiKeyCreated?
    @State private var revokeTarget: ApiKey?
    @State private var actionError: String?

    private var canManage: Bool { auth.has("apikeys.manage") }

    var body: some View {
        Group {
            if !loaded {
                LoadingView(label: "Loading...")
            } else if let errorMessage, keys.isEmpty {
                RetryView(message: errorMessage) { Task { await load() } }
            } else if keys.isEmpty {
                EmptyStateView(text: "No API keys yet. Create one with +.")
            } else {
                List {
                    ForEach(keys) { key in
                        ApiKeyRow(key: key)
                            .swipeActions(edge: .trailing) {
                                if canManage, !key.revoked {
                                    Button(role: .destructive) { revokeTarget = key } label: {
                                        Label("Revoke", systemImage: "xmark.circle")
                                    }
                                }
                            }
                    }
                }
                .listStyle(.plain)
            }
        }
        .toolbar {
            if canManage {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { creating = true } label: {
                        Label(i18n.t("apiKeys.createTitle"), systemImage: "plus")
                    }
                }
            }
        }
        .sheet(isPresented: $creating) {
            ApiKeyEditorView(scopes: scopes) { result in
                creating = false
                created = result
                Task { await load() }
            }
        }
        .sheet(item: $created) { result in
            ApiKeyRevealView(created: result) { created = nil }
        }
        .alert("Revoke API key?", isPresented: Binding(get: { revokeTarget != nil }, set: { if !$0 { revokeTarget = nil } })) {
            Button("Cancel", role: .cancel) { revokeTarget = nil }
            Button("Revoke", role: .destructive) {
                if let key = revokeTarget { Task { await revoke(key) } }
                revokeTarget = nil
            }
        } message: {
            Text("\(revokeTarget?.name ?? "This key") will stop working immediately. This cannot be undone.")
        }
        .alert("Action failed", isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
            Button("OK", role: .cancel) { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
        .task { if !loaded { await load() } }
    }

    @MainActor
    private func load() async {
        do {
            async let keysTask = ApiKeysAPI().list()
            async let scopesTask = ApiKeysAPI().scopes()
            keys = try await keysTask
            scopes = try await scopesTask
            errorMessage = nil
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load API keys."
        }
        loaded = true
    }

    @MainActor
    private func revoke(_ key: ApiKey) async {
        do {
            _ = try await ApiKeysAPI().revoke(id: key.id)
            await load()
        } catch {
            actionError = (error as? LocalizedError)?.errorDescription ?? "Could not revoke the key."
        }
    }
}

private struct ApiKeyRow: View {
    let key: ApiKey

    var body: some View {
        AdaptiveStack(alignment: .firstTextBaseline, spacing: Theme.Space.md) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(key.name)
                    .font(.body)
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.text)
                Text("\(key.scopes.count) scope\(key.scopes.count == 1 ? "" : "s")")
                    .font(.subheadline)
                    .foregroundStyle(Theme.muted)
                Text(key.lastUsedAt == nil ? "Never used" : "Last used \(AppFormat.shortDate(key.lastUsedAt))")
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            StatusPill(text: key.revoked ? "Revoked" : "Active", color: key.revoked ? Theme.danger : Theme.success)
        }
        .padding(.vertical, Theme.Space.xs)
    }
}

private struct ApiKeyEditorView: View {
    let scopes: [AiScopeGroup]
    let onCreated: (ApiKeyCreated) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var selected: Set<String> = []
    @State private var saving = false
    @State private var errorMessage: String?

    private var canSave: Bool { name.nilIfBlank != nil && !selected.isEmpty }

    var body: some View {
        NavigationStack {
            Form {
                Section("Key") {
                    TextField("Name", text: $name)
                }

                ForEach(scopes, id: \.group) { group in
                    Section(group.group.capitalized) {
                        ForEach(group.scopes, id: \.key) { scope in
                            Button {
                                toggle(scope.key)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(scope.label).foregroundStyle(Theme.text)
                                        Text(scope.key).font(.caption2).foregroundStyle(Theme.muted)
                                    }
                                    Spacer()
                                    if selected.contains(scope.key) {
                                        Image(systemName: "checkmark").foregroundStyle(Theme.primary)
                                    }
                                }
                            }
                        }
                    }
                }

                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red).font(.subheadline)
                }
            }
            .navigationTitle("New API Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") { Task { await save() } }
                        .disabled(saving || !canSave)
                }
            }
        }
    }

    private func toggle(_ key: String) {
        if selected.contains(key) {
            selected.remove(key)
        } else {
            selected.insert(key)
        }
    }

    @MainActor
    private func save() async {
        saving = true
        errorMessage = nil
        guard let cleanName = name.nilIfBlank else { saving = false; return }
        do {
            let result = try await ApiKeysAPI().create(ApiKeyCreateInput(name: cleanName, scopes: Array(selected).sorted()))
            onCreated(result)
            dismiss()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not create the key."
        }
        saving = false
    }
}

private struct ApiKeyRevealView: View {
    let created: ApiKeyCreated
    let onDone: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(created.plaintext)
                        .font(.system(.body, design: .monospaced))
                        .privacySensitive()
                } header: {
                    Text("Secret for \(created.name)")
                } footer: {
                    Text("Copy this key now — it will not be shown again.")
                }

                Section {
                    Button {
                        UIPasteboard.general.setItems(
                            [[UTType.plainText.identifier: created.plaintext]],
                            options: [
                                .localOnly: true,
                                .expirationDate: Date().addingTimeInterval(300)
                            ]
                        )
                        copied = true
                    } label: {
                        Label(copied ? "Copied" : "Copy key", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                }
            }
            .navigationTitle("API Key Created")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { onDone(); dismiss() }
                }
            }
            .interactiveDismissDisabled()
        }
    }
}

// MARK: - Approvals

@MainActor
enum ApprovalHistoryLoader {
    typealias PageLoader = @MainActor (ApprovalStatus, Int, Int) async throws -> Paged<ApprovalRequest>

    static func load(fetchPage: PageLoader) async throws -> [ApprovalRequest] {
        async let executed = pages(status: "EXECUTED", fetchPage: fetchPage)
        async let denied = pages(status: "DENIED", fetchPage: fetchPage)
        async let cancelled = pages(status: "CANCELLED", fetchPage: fetchPage)
        async let failed = pages(status: "FAILED", fetchPage: fetchPage)
        let batches = try await [executed, denied, cancelled, failed]
        var byID: [String: ApprovalRequest] = [:]
        for request in batches.flatMap({ $0 }) { byID[request.id] = request }
        return byID.values.sorted {
            let lhs = $0.decidedAt ?? $0.requestedAt
            let rhs = $1.decidedAt ?? $1.requestedAt
            if lhs != rhs { return lhs > rhs }
            if $0.requestedAt != $1.requestedAt { return $0.requestedAt > $1.requestedAt }
            return $0.id < $1.id
        }
    }

    private static func pages(status: ApprovalStatus, fetchPage: PageLoader) async throws -> [ApprovalRequest] {
        try await allPages { page, size in try await fetchPage(status, page, size) }
    }

    static func allPages<Row: Identifiable & Codable>(
        _ fetch: @MainActor (Int, Int) async throws -> Paged<Row>
    ) async throws -> [Row] {
        var items: [Row] = []
        var seen = Set<Row.ID>()
        var page = 1
        while true {
            try Task.checkCancellation()
            let result = try await fetch(page, 50)
            try Task.checkCancellation()
            guard result.page == page, result.pageSize > 0 else { throw URLError(.cannotParseResponse) }
            items.append(contentsOf: result.items.filter { seen.insert($0.id).inserted })
            if result.items.isEmpty || page * result.pageSize >= result.total { return items }
            page += 1
        }
    }
}

private enum ApprovalTab: String, CaseIterable, Identifiable {
    case pending
    case mine
    case history

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pending: return "Pending"
        case .mine: return "Mine"
        case .history: return "History"
        }
    }
}

struct ApprovalsNativeView: View {
    @EnvironmentObject private var auth: AuthStore

    @State private var tab: ApprovalTab = .pending
    @State private var renderedTab: ApprovalTab?
    @State private var items: [ApprovalRequest] = []
    @State private var apps: [PaymentApplicationRow] = []
    @State private var loading = false
    @State private var errorMessage: String?
    @State private var appsErrorMessage: String?
    @State private var selected: ApprovalRequest?
    @State private var approveTarget: PaymentApplicationRow?
    @State private var rejectTarget: PaymentApplicationRow?
    @State private var decidingAppID: String?
    @State private var requestID = 0

    /// May this user work the payment-application approval queue?
    ///
    /// The same three grants the server requires of `view=todo`: `view` to list
    /// at all, `viewAll` to see past the owner scope, `approve` to decide.
    /// Anything looser lands on a queue that can only ever render empty — an
    /// owner-scoped caller sees only their own documents, and self-approval is
    /// refused — so the cards are gated on all three, not on `approve` alone.
    private var canDecideApps: Bool {
        auth.has("paymentapps.view")
            && auth.has("paymentapps.viewAll")
            && auth.has("paymentapps.approve")
    }

    private var isEmpty: Bool { items.isEmpty && apps.isEmpty }

    /// Only consulted when nothing rendered at all. With rows on screen the
    /// failures show inline instead, so a queue that did load keeps working.
    private var blockingError: String? {
        errorMessage ?? appsErrorMessage
    }

    var body: some View {
        VStack(spacing: 0) {
            SectionTabs("View", selection: $tab, options: ApprovalTab.allCases, label: \.title)
                .padding(.horizontal, Theme.Space.lg)
                .padding(.bottom, Theme.Space.sm)
                .background(Theme.background)

            Group {
                if renderedTab != tab || (loading && isEmpty) {
                    LoadingView(label: "Loading...")
                } else if isEmpty, let blockingError {
                    RetryView(message: blockingError) { Task { await load() } }
                } else if isEmpty {
                    EmptyStateView(text: emptyText)
                } else {
                    queueList
                }
            }
        }
        .background(Theme.background)
        .sheet(item: $selected) { request in
            ApprovalDetailView(request: request, currentUserId: auth.user?.id) {
                selected = nil
                Task { await load() }
            }
        }
        .sheet(item: $rejectTarget) { row in
            PaymentApplicationRejectSheet(
                id: row.id,
                summary: paymentApplicationSummary(row)
            ) {
                rejectTarget = nil
                Task { await load() }
            }
        }
        .alert(item: $approveTarget) { row in
            Alert(
                title: Text("Approve payment application?"),
                message: Text(paymentApplicationSummary(row)),
                primaryButton: .cancel(),
                secondaryButton: .default(Text("Approve")) {
                    Task { await approveApplication(row) }
                }
            )
        }
        .task(id: tab) { await load() }
        .onChange(of: tab) {
            approveTarget = nil
            rejectTarget = nil
            selected = nil
        }
    }

    private var queueList: some View {
        List {
            if let errorMessage {
                Text(errorMessage).font(.subheadline).foregroundStyle(Theme.danger)
            }
            if let appsErrorMessage {
                Text(appsErrorMessage).font(.subheadline).foregroundStyle(Theme.danger)
            }

            // Headed only when both queues are on screen — a list showing just
            // one of them needs no label to tell them apart.
            if !apps.isEmpty {
                Section {
                    ForEach(apps) { row in
                        PaymentApplicationApprovalCard(
                            row: row,
                            canDecide: tab == .pending && canDecideApps && row.status == "PENDING_APPROVAL" && !loading,
                            deciding: decidingAppID == row.id,
                            onApprove: { approveTarget = row },
                            onReject: { rejectTarget = row }
                        )
                    }
                } header: {
                    if !items.isEmpty { Text("Payment applications") }
                }
            }

            if !items.isEmpty {
                Section {
                    ForEach(items) { request in
                        ApprovalRow(request: request)
                            .contentShape(Rectangle())
                            .onTapGesture { selected = request }
                    }
                } header: {
                    if !apps.isEmpty { Text("Other requests") }
                }
            }
        }
        .listStyle(.plain)
        .refreshable { await load() }
    }

    private var emptyText: String {
        switch tab {
        case .pending: return "No pending approvals."
        case .mine: return "You have not requested any approvals."
        case .history: return "No decided approvals yet."
        }
    }

    @MainActor
    private func load() async {
        requestID += 1
        let current = requestID
        let requestedTab = tab
        if renderedTab != requestedTab {
            items = []
            apps = []
            errorMessage = nil
            appsErrorMessage = nil
            renderedTab = requestedTab
        }
        loading = true

        // Started together but settled independently: either queue failing has
        // to leave the other one rendering and refreshing, and an all-or-nothing
        // await would freeze both lists on the previous tab's data.
        async let requests = loadRequests(requestedTab)
        async let applications = loadApplications(requestedTab)

        do {
            let rows = try await requests
            guard current == requestID else { return }
            items = rows
            errorMessage = nil
        } catch {
            guard current == requestID else { return }
            items = []
            errorMessage = (error as? LocalizedError)?.errorDescription
                ?? "Could not load approvals."
        }

        do {
            let rows = try await applications
            guard current == requestID else { return }
            apps = rows
            appsErrorMessage = nil
        } catch {
            guard current == requestID else { return }
            apps = []
            appsErrorMessage = (error as? LocalizedError)?.errorDescription
                ?? "Could not load payment applications."
        }

        if current == requestID { loading = false }
    }

    @MainActor
    private func loadRequests(_ tab: ApprovalTab) async throws -> [ApprovalRequest] {
        switch tab {
        case .pending:
            return try await ApprovalHistoryLoader.allPages { page, size in
                try await ApprovalsAPI().list(status: "PENDING", page: page, pageSize: size)
            }
        case .mine:
            return try await ApprovalHistoryLoader.allPages { page, size in
                try await ApprovalsAPI().list(mine: true, page: page, pageSize: size)
            }
        case .history:
            return try await ApprovalHistoryLoader.load { status, page, pageSize in
                try await ApprovalsAPI().list(status: status, page: page, pageSize: pageSize)
            }
        }
    }

    /// The payment-application queue. These documents run their own
    /// PENDING_APPROVAL state machine rather than an `ApprovalRequest` row, so
    /// the rows come from their own endpoint and are merged in client-side.
    ///
    /// `todo` is the server's approver queue (PENDING_APPROVAL, minus the
    /// caller's own — self-approval is refused). Approved and paid documents are
    /// deliberately absent: that trail lives on the document itself and under
    /// Money → Payment applications, which is the payment workflow rather than
    /// the approval one.
    @MainActor
    private func loadApplications(_ tab: ApprovalTab) async throws -> [PaymentApplicationRow] {
        let api = PaymentApplicationsAPI()
        switch tab {
        case .history:
            return []
        case .pending:
            guard canDecideApps else { return [] }
            return try await ApprovalHistoryLoader.allPages { page, size in
                try await api.list(view: "todo", page: page, pageSize: size)
            }
        case .mine:
            guard auth.has("paymentapps.view") else { return [] }
            // What "Mine" shows of the caller's own applications: the ones still
            // out for a decision, plus the ones that came back rejected — a
            // rejection is a decision the applicant still has to act on, and
            // without it the document silently leaves the only screen that said
            // it was pending. `status` takes one value per request, so the two
            // are fetched side by side and re-sorted newest-first into one list.
            async let pending = ApprovalHistoryLoader.allPages { page, size in
                try await api.list(view: "mine", status: "PENDING_APPROVAL", page: page, pageSize: size)
            }
            async let rejected = ApprovalHistoryLoader.allPages { page, size in
                try await api.list(view: "mine", status: "REJECTED", page: page, pageSize: size)
            }
            let (pendingPage, rejectedPage) = try await (pending, rejected)
            let rejectedIDs = Set(rejectedPage.map(\.id))
            return (pendingPage.filter { !rejectedIDs.contains($0.id) } + rejectedPage)
                .sorted { $0.requestedAt > $1.requestedAt }
        }
    }

    @MainActor
    private func approveApplication(_ row: PaymentApplicationRow) async {
        guard tab == .pending, renderedTab == tab, canDecideApps, decidingAppID == nil,
              apps.contains(where: { $0.id == row.id && $0.status == "PENDING_APPROVAL" }) else { return }
        decidingAppID = row.id
        defer { decidingAppID = nil }
        do {
            _ = try await PaymentApplicationsAPI().action(id: row.id, name: "approve")
            NotificationCenter.default.post(name: .paymentApplicationsChanged, object: nil)
            await load()
        } catch {
            appsErrorMessage = (error as? LocalizedError)?.errorDescription
                ?? "Could not approve the application."
        }
    }
}

private struct ApprovalRow: View {
    @EnvironmentObject private var i18n: I18nStore

    let request: ApprovalRequest

    var body: some View {
        AdaptiveStack(alignment: .firstTextBaseline, spacing: Theme.Space.md) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(ApprovalFormat.action(request.action))
                    .font(.body)
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.text)
                Text(request.requestedBy.fullName)
                    .font(.subheadline)
                    .foregroundStyle(Theme.muted)
                Text(AppFormat.dateTime(request.requestedAt))
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            StatusPill(text: i18n.t("approvals.status.\(request.status)"), color: ApprovalFormat.color(request.status))
        }
        .padding(.vertical, Theme.Space.xs)
    }
}

private struct ApprovalDetailView: View {
    @EnvironmentObject private var auth: AuthStore
    @State private var confirmingApproval = false
    @EnvironmentObject private var i18n: I18nStore

    let request: ApprovalRequest
    let currentUserId: String?
    let onChanged: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var detail: ApprovalRequest?
    @State private var note = ""
    @State private var working = false
    @State private var errorMessage: String?
    @State private var detailError: String?

    private var current: ApprovalRequest { detail ?? request }
    private var isPending: Bool { current.status == "PENDING" }
    private var isMine: Bool { current.requestedById == currentUserId }

    var body: some View {
        NavigationStack {
            Form {
                Section("Request") {
                    LabeledContent("Action", value: ApprovalFormat.action(current.action))
                    if let site = current.location?.nilIfBlank {
                        LabeledContent(i18n.shop("Warehouse", "仓库"), value: site)
                    }
                    if current.centralReview == true {
                        Label(i18n.shop("Head office approval required", "需要总部审批"), systemImage: "building.2")
                            .foregroundStyle(Theme.warning)
                    }
                    LabeledContent("Status", value: i18n.t("approvals.status.\(current.status)"))
                    if let entity = current.entityType?.nilIfBlank {
                        LabeledContent("Entity", value: [entity, current.entityId].compactMap { $0?.nilIfBlank }.joined(separator: " · "))
                    }
                    LabeledContent("Requested by", value: current.requestedBy.fullName)
                    LabeledContent("Requested", value: AppFormat.dateTime(current.requestedAt))
                }

                if detail == nil, detailError == nil {
                    Section {
                        Label("Loading details...", systemImage: "arrow.clockwise")
                            .foregroundStyle(Theme.muted)
                            .font(.subheadline)
                    }
                }

                if let detailError {
                    Text(detailError).foregroundStyle(.red).font(.subheadline)
                    Button(i18n.t("common.retry")) { Task { await loadDetail() } }
                }

                if current.action == "transfers.post" {
                    TransferApprovalSection(request: current)
                } else if let payload = current.payload, case let rows = ApprovalFormat.rows(payload), !rows.isEmpty {
                    Section("Details") {
                        ForEach(rows, id: \.0) { key, value in
                            LabeledContent(key, value: value)
                        }
                    }
                }

                if current.action != "transfers.post", let context = current.context,
                   let batch = ApprovalFormat.adjustBatchContext(context) {
                    Section("Stock adjustment") {
                        if let location = batch.location {
                            LabeledContent("Warehouse", value: location)
                        }
                        if let reason = batch.reason {
                            LabeledContent("Reason", value: ApprovalFormat.action(reason))
                        }
                        if let note = batch.note {
                            LabeledContent("Note", value: note)
                        }
                        LabeledContent("Tires", value: batch.lines.count.formatted())
                        LabeledContent(
                            "Net change",
                            value: batch.totalDelta > 0 ? "+\(batch.totalDelta)" : "\(batch.totalDelta)"
                        )
                    }

                    Section("Tires") {
                        ForEach(Array(batch.lines.enumerated()), id: \.offset) { _, line in
                            RowLine(
                                title: line.sku,
                                subtitle: line.note,
                                trailing: "\(line.onHand) → \(line.resulting) (\(line.delta > 0 ? "+" : "")\(line.delta))"
                            )
                        }
                    }
                } else if current.action != "transfers.post", let context = current.context,
                          case let rows = ApprovalFormat.rows(context),
                          !rows.isEmpty {
                    Section("Context") {
                        ForEach(rows, id: \.0) { key, value in
                            LabeledContent(key, value: value)
                        }
                    }
                }

                if let note = current.note?.nilIfBlank {
                    Section("Reason") {
                        Text(note).foregroundStyle(Theme.text)
                    }
                }

                if let decidedBy = current.decidedBy {
                    Section("Decision") {
                        LabeledContent("Decided by", value: decidedBy.fullName)
                        if let decidedAt = current.decidedAt {
                            LabeledContent("Decided", value: AppFormat.dateTime(decidedAt))
                        }
                        if let decisionNote = current.decisionNote?.nilIfBlank {
                            LabeledContent("Note", value: decisionNote)
                        }
                    }
                }

                if let error = current.executionError?.nilIfBlank {
                    Section("Execution error") {
                        Text(error).foregroundStyle(Theme.danger).font(.subheadline)
                    }
                }

                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red).font(.subheadline)
                }
                if isPending && detail != nil && (isMine || current.canReview(auth.user)) {
                    Section("Add a note (optional)") {
                        TextField("Note", text: $note, axis: .vertical).lineLimit(1...4)
                    }

                    Section {
                        if isMine {
                            Button(role: .destructive) {
                                Task { await act { try await ApprovalsAPI().cancel(id: current.id) } }
                            } label: {
                                Label("Cancel request", systemImage: "xmark.circle")
                            }
                            .disabled(working)
                        } else {
                            Button {
                                confirmingApproval = true
                            } label: {
                                Label("Approve", systemImage: "checkmark.circle")
                                    .foregroundStyle(Theme.success)
                            }
                            .disabled(working)

                            Button(role: .destructive) {
                                Task { await act { try await ApprovalsAPI().deny(id: current.id, note: note.nilIfBlank) } }
                            } label: {
                                Label("Deny", systemImage: "nosign")
                            }
                            .disabled(working)
                        }
                    }
                }
            }
            .confirmationDialog(ApprovalFormat.action(current.action), isPresented: $confirmingApproval, titleVisibility: .visible) {
                Button(i18n.shop("Approve and execute", "批准并执行"), role: .destructive) {
                    guard current.canReview(auth.user) else { return }
                    Task { await act { try await ApprovalsAPI().approve(id: current.id, note: note.nilIfBlank) } }
                }
            } message: {
                Text(i18n.shop("This will run the requested action immediately.", "此操作将立即执行该请求。"))
            }
            .navigationTitle("Approval")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .task { await loadDetail() }
    }

    @MainActor
    private func loadDetail() async {
        do {
            detail = try await ApprovalsAPI().get(id: request.id)
            detailError = nil
        } catch {
            detailError = (error as? LocalizedError)?.errorDescription ?? "Could not load full approval details."
        }
    }

    @MainActor
    private func act(_ operation: @escaping () async throws -> ApprovalRequest) async {
        guard !working, detail != nil, isPending, isMine || current.canReview(auth.user) else { return }
        working = true
        errorMessage = nil
        do {
            _ = try await operation()
            onChanged()
            dismiss()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not complete the action."
            detail = nil
            await loadDetail()
            onChanged()
        }
        working = false
    }
}

private enum ApprovalFormat {
    static func action(_ value: String) -> String {
        value.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: ".", with: " ").capitalized
    }

    static func status(_ value: ApprovalStatus) -> String {
        value.replacingOccurrences(of: "_", with: " ").capitalized
    }

    static func color(_ value: ApprovalStatus) -> Color {
        switch value {
        case "APPROVED", "EXECUTED": return Theme.success
        case "DENIED", "CANCELLED", "FAILED": return Theme.danger
        case "PENDING", "PROCESSING": return .orange
        default: return Theme.muted
        }
    }

    static func rows(_ value: JSONValue) -> [(String, String)] {
        ApprovalContextFields.rows(value)
    }

    static func adjustBatchContext(_ value: JSONValue) -> ApprovalAdjustBatchContext? {
        guard case let .object(object) = value, string(object["kind"]) == "adjustBatch" else {
            return nil
        }
        guard case let .array(rawLines)? = object["lines"] else { return nil }

        let lines = rawLines.compactMap { value -> ApprovalAdjustBatchLine? in
            guard case let .object(line) = value else { return nil }
            return ApprovalAdjustBatchLine(
                sku: string(line["sku"]) ?? "Unknown tire",
                delta: integer(line["delta"]),
                onHand: integer(line["onHand"]),
                resulting: integer(line["resulting"]),
                note: string(line["note"])
            )
        }

        return ApprovalAdjustBatchContext(
            location: string(object["location"]),
            reason: string(object["reason"]),
            note: string(object["note"]),
            totalDelta: integer(object["totalDelta"]),
            lines: lines
        )
    }

    private static func string(_ value: JSONValue?) -> String? {
        guard case let .string(text)? = value else { return nil }
        return text.nilIfBlank
    }

    private static func integer(_ value: JSONValue?) -> Int {
        guard case let .number(number)? = value else { return 0 }
        return Int(exactly: number) ?? 0
    }
}

enum ApprovalContextFields {
    private static let money = Set(["unitPrice", "lineTotal", "total", "subtotal", "taxAmount", "amount", "paid", "costVariance", "priceCost", "priceRetail"])

    static func rows(_ value: JSONValue, prefix: String = "", key: String = "") -> [(String, String)] {
        switch value {
        case .object(let object):
            return object.keys.sorted().flatMap { child -> [(String, String)] in
                guard let nested = object[child] else { return [] }
                let name = child.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
                let label = [prefix.nilIfBlank, name.capitalized].compactMap { $0 }.joined(separator: " · ")
                return rows(nested, prefix: label, key: child)
            }
        case .array(let array):
            return array.enumerated().flatMap { offset, element in
                rows(element, prefix: "\(prefix) \(offset + 1)", key: key)
            }
        case .string(let text): return [(prefix, text)]
        case .number(let number):
            if money.contains(key) { return [(prefix, AppFormat.money(number))] }
            return [(prefix, Int(exactly: number).map(String.init) ?? String(number))]
        case .bool(let flag): return [(prefix, flag ? "Yes" : "No")]
        case .null: return []
        }
    }
}

private struct ApprovalAdjustBatchContext {
    let location: String?
    let reason: String?
    let note: String?
    let totalDelta: Int
    let lines: [ApprovalAdjustBatchLine]
}

private struct ApprovalAdjustBatchLine {
    let sku: String
    let delta: Int
    let onHand: Int
    let resulting: Int
    let note: String?
}

// MARK: - Shared

private struct StatusPill: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2)
            .fontWeight(.semibold)
            .padding(.horizontal, Theme.Space.sm)
            .padding(.vertical, 3)
            .background(color.opacity(0.14))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }
}
