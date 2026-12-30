import SwiftUI
import CoreImage.CIFilterBuiltins

struct AccountMFAStatus: Decodable {
    var enabled: Bool
    var method: String?
    var backupCodesRemaining: Int
}

private struct AuthenticatorSetup: Decodable {
    let secret: String
    let otpauthUrl: String

    var image: UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(otpauthUrl.utf8)
        guard let output = filter.outputImage,
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: image)
    }
}

private struct RecoveryCodes: Decodable {
    let method: String?
    let backupCodes: [String]
}

struct AccountSettingsView: View {
    @EnvironmentObject private var i18n: I18nStore
    @EnvironmentObject private var auth: AuthStore
    @Environment(\.scenePhase) private var phase
    @State private var name: String
    @State private var current = ""
    @State private var replacement = ""
    @State private var confirmation = ""
    @State private var status: AccountMFAStatus?
    @State private var setup: AuthenticatorSetup?
    @State private var enlargedCode = false
    @State private var step: Step?
    @State private var password = ""
    @State private var code = ""
    @State private var codes: [String] = []
    @State private var working = false
    @State private var notice: String?
    @State private var problem: String?

    private enum Step { case authenticator, email, disable, regenerate }
    private let account: String

    init(user: SessionUser) {
        account = user.id
        _name = State(initialValue: user.fullName)
    }

    var body: some View {
        Form {
            if !codes.isEmpty {
                Section(i18n.t("profile.mfaBackupTitle")) {
                    Text(i18n.t("profile.mfaBackupNote"))
                    Text(codes.joined(separator: "\n"))
                        .font(.body.monospaced()).textSelection(.enabled).privacySensitive()
                    CopyPrivateValue(text: codes.joined(separator: "\n"))
                    RecoveryCodePrintButton(codes: codes)
                    Button(i18n.t("profile.mfaSaved")) { codes.removeAll() }
                }
            } else {
                Section(i18n.t("profile.account")) {
                    TextField(i18n.t("profile.displayName"), text: $name).textContentType(.name)
                    Button(i18n.t("common.saveChanges")) {
                        guard let value = name.nilIfBlank else { return }
                        perform { session in
                            let _: EmptyResponse = try await APIClient.shared.request(
                                "/users/me", method: "PATCH", body: ["fullName": value],
                                expectedServerURL: session.server
                            )
                            guard session.isCurrent(auth) else { return }
                            auth.updateUser { $0.fullName = value }
                            name = value
                            notice = i18n.t("profile.saved")
                        }
                    }
                    .disabled(name.nilIfBlank == nil || name.nilIfBlank == auth.user?.fullName || name.count > 120)
                }
                if step == nil { passwordSection }
                Section(i18n.t("profile.mfaTitle")) {
                    if let status {
                        if let step {
                            verification(step)
                            Button(i18n.t("common.cancel")) { reset() }
                        } else {
                            securityControls(status)
                        }
                    } else if !working {
                        Button(i18n.t("common.retry")) { load() }
                    }
                }
            }
        }
        .disabled(working)
        .privacySensitive()
        .redacted(reason: phase == .active ? [] : .privacy)
        .safeAreaInset(edge: .bottom) {
            if working || problem != nil || notice != nil {
                HStack {
                    if working { ProgressView() }
                    if let problem { Text(problem).foregroundStyle(.red) }
                    if let notice { Text(notice) }
                }
                .font(.callout).padding().frame(maxWidth: .infinity).background(.regularMaterial)
            }
        }
        .navigationTitle(i18n.t("profile.settings"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if status == nil { load() } }
        .onDisappear { reset(); clearPasswords(); codes.removeAll() }
    }

    private var passwordSection: some View {
        Section {
            SecureField(i18n.t("profile.pwCurrent"), text: $current).textContentType(.password)
            SecureField(i18n.t("profile.pwNew"), text: $replacement).textContentType(.newPassword)
            SecureField(i18n.t("profile.pwConfirm"), text: $confirmation).textContentType(.newPassword)
            if !confirmation.isEmpty && replacement != confirmation {
                Text(i18n.t("profile.pwMismatch")).foregroundStyle(.red)
            }
            Button(i18n.t("profile.pwChangeBtn")) {
                perform { _ in
                    try await auth.changePassword(current: current, new: replacement)
                    clearPasswords()
                    notice = i18n.t("profile.pwChanged")
                }
            }
            .disabled(current.count < 6 || replacement.count < 8 || replacement != confirmation)
        } header: {
            Text(i18n.t("profile.pwTitle"))
        } footer: {
            Text(i18n.t("profile.pwNote"))
        }
    }

    @ViewBuilder private func securityControls(_ status: AccountMFAStatus) -> some View {
        if status.enabled {
            Text(i18n.t(status.method == "TOTP" ? "profile.mfaOnTotp" : "profile.mfaOnEmail"))
            Text(i18n.t("profile.mfaBackupRemaining", ["count": status.backupCodesRemaining]))
            Button(i18n.t("profile.mfaRegenerateBackup")) { reset(); step = .regenerate }
            Button(i18n.t("profile.mfaDisable"), role: .destructive) { reset(); step = .disable }
        } else {
            Button(i18n.t("profile.mfaSetUpTotp")) {
                perform { session in
                    let result: AuthenticatorSetup = try await post("totp/init", [:], session)
                    guard session.isCurrent(auth) else { return }
                    setup = result
                    step = .authenticator
                }
            }
            Button(i18n.t("profile.mfaSetUpEmail")) { sendEmail() }
        }
    }

    @ViewBuilder private func verification(_ step: Step) -> some View {
        switch step {
        case .authenticator, .email:
            if let setup {
                Text(i18n.t("profile.mfaTotpInstructions"))
                if let image = setup.image {
                    Button { enlargedCode = true } label: {
                        Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
                            .frame(maxWidth: 240).padding(16).background(.white)
                    }
                    .accessibilityLabel(i18n.t("profile.mfaScanAlt"))
                    .sheet(isPresented: $enlargedCode) {
                        NavigationStack {
                            if phase == .active {
                                Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
                                    .padding(24).background(.white).padding()
                                    .privacySensitive().accessibilityLabel(i18n.t("profile.mfaScanAlt"))
                                    .toolbar {
                                        ToolbarItem(placement: .confirmationAction) {
                                            Button(i18n.t("common.done")) { enlargedCode = false }
                                        }
                                    }
                            }
                        }
                    }
                }
                Text(i18n.t("profile.mfaSecretLabel")).font(.caption)
                Text(setup.secret).font(.body.monospaced()).textSelection(.enabled)
            } else {
                Text(i18n.t("profile.mfaEmailInstructions"))
                Button(i18n.t("profile.mfaResendEmail")) { sendEmail() }
            }
            TextField(i18n.t("profile.mfaEnterCode"), text: $code)
                .keyboardType(.numberPad).textContentType(.oneTimeCode)
            Button(i18n.t("profile.mfaEnable")) {
                perform { session in
                    let kind = step == .authenticator ? "totp" : "email"
                    let reply: RecoveryCodes = try await post(kind + "/enable", ["code": code], session)
                    guard session.isCurrent(auth) else { return }
                    saveCodes(reply, method: reply.method ?? kind.uppercased())
                }
            }
            .disabled(code.range(of: #"^[0-9]{6}$"#, options: .regularExpression) == nil)
        case .disable, .regenerate:
            Text(i18n.t(step == .disable ? "profile.mfaDisableConfirmPw" : "profile.mfaRegenerateNote"))
            SecureField(i18n.t("profile.pwCurrent"), text: $password).textContentType(.password)
            Button(i18n.t(step == .disable ? "profile.mfaDisable" : "profile.mfaRegenerateBackup"),
                   role: .destructive) {
                perform { session in
                    let body = ["password": password]
                    if step == .disable {
                        let _: EmptyResponse = try await post("disable", body, session)
                        guard session.isCurrent(auth) else { return }
                        reset()
                        setStatus(AccountMFAStatus(enabled: false, method: nil, backupCodesRemaining: 0))
                        notice = i18n.t("profile.mfaDisabled")
                    } else {
                        let reply: RecoveryCodes = try await post("backup/regenerate", body, session)
                        guard session.isCurrent(auth) else { return }
                        saveCodes(reply, method: status?.method)
                    }
                }
            }
            .disabled(password.count < 6)
        }
    }

    private func saveCodes(_ reply: RecoveryCodes, method: String?) {
        reset()
        codes = reply.backupCodes
        setStatus(AccountMFAStatus(enabled: true, method: method, backupCodesRemaining: codes.count))
    }

    private func setStatus(_ result: AccountMFAStatus) {
        status = result
        auth.updateUser { $0.mfaMethod = result.method }
    }

    private func clearPasswords() {
        current = ""
        replacement = ""
        confirmation = ""
    }

    private func reset() {
        step = nil
        setup = nil
        code = ""
        password = ""
        notice = nil
        problem = nil
    }

    private func sendEmail() {
        perform { session in
            let _: EmptyResponse = try await post("email/init", [:], session)
            guard session.isCurrent(auth) else { return }
            reset()
            step = .email
        }
    }

    private func load() {
        perform { session in
            let reply: AccountMFAStatus = try await APIClient.shared.request(
                "/auth/mfa/status", cachePolicy: .reloadIgnoringLocalCacheData
            )
            guard session.isCurrent(auth) else { return }
            setStatus(reply)
        }
    }

    private func post<T: Decodable & Sendable>(_ action: String, _ body: [String: String],
                                    _ session: AppSessionIdentity) async throws -> T {
        try await APIClient.shared.request("/auth/mfa/" + action, method: "POST", body: body,
                                           noAuthBounce: true, expectedServerURL: session.server)
    }

    private func perform(_ action: @escaping @MainActor (AppSessionIdentity) async throws -> Void) {
        guard !working, auth.user?.id == account else { return }
        let session = AppSessionIdentity(auth)
        working = true
        notice = nil
        problem = nil
        Task { @MainActor in
            defer { working = false }
            guard session.isCurrent(auth) else { return }
            do {
                try await action(session)
            } catch {
                guard session.isCurrent(auth) else { return }
                problem = (error as? APIError)?.message ?? i18n.t("profile.saveFailed")
            }
        }
    }
}
