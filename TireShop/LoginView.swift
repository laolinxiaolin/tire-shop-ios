import SwiftUI

struct LoginView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @EnvironmentObject private var presentationContext: ScenePresentationContext

    var onBackupCodeUsed: (Int) -> Void = { _ in }

    @State private var showServer = false
    @State private var email = ""
    @State private var password = ""
    @State private var code = ""
    @State private var challenge: Challenge?
    @State private var busy = false
    @State private var alert: AlertState?
    @State private var serverURL = Server.baseURLString
    @FocusState private var focusedField: LoginField?

    private static let serverFieldID = "serverConfig"

    var body: some View {
        GeometryReader { bounds in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.Space.xl) {
                        Spacer(minLength: 0)
                        HStack {
                            Image("ShopMark")
                                .resizable()
                                .frame(width: 62, height: 62)
                                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
                                .accessibilityHidden(true)
                            Spacer()
                            LanguageMenuButton()
                        }

                        VStack(alignment: .leading, spacing: Theme.Space.xs) {
                            Text(i18n.t("app.name"))
                                .font(.largeTitle.bold())
                                .foregroundStyle(Theme.text)
                                .accessibilityAddTraits(.isHeader)
                            Text(i18n.t("login.subtitle"))
                                .foregroundStyle(Theme.muted)
                        }

                        if let challenge {
                            mfaForm(challenge)
                        } else {
                            credentialsForm
                            serverConfigSection
                        }

                        Spacer(minLength: 0)
                        Text(AppVersion.compactDisplayValue)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Theme.muted)
                            .frame(maxWidth: .infinity)
                            .accessibilityLabel(i18n.t("profile.version") + " " + AppVersion.displayValue)
                    }
                    .padding(.horizontal, Theme.Space.xl)
                    .padding(.vertical, Theme.Space.lg)
                    .frame(maxWidth: 480, minHeight: bounds.size.height)
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .task(id: focusedField) {
                    guard focusedField == .server else { return }
                    // Wait for the keyboard to settle. Moving focus cancels the scroll.
                    try? await Task.sleep(for: .milliseconds(350))
                    guard !Task.isCancelled else { return }
                    withAnimation { proxy.scrollTo(Self.serverFieldID, anchor: .bottom) }
                }
            }
        }
        .background(Theme.background)
        .alert(item: $alert) { state in
            Alert(
                title: Text(state.title),
                message: Text(state.message),
                dismissButton: .default(Text(i18n.t("common.ok")))
            )
        }
    }

    private var serverConfigSection: some View {
        DisclosureGroup(isExpanded: $showServer) {
            VStack(alignment: .leading, spacing: Theme.Space.sm) {
                AppTextField(
                    label: i18n.t("login.serverField"),
                    text: $serverURL,
                    placeholder: Server.defaultBaseURLString,
                    keyboardType: .URL,
                    disabled: busy,
                    highlighted: focusedField == .server
                )
                .focused($focusedField, equals: .server)
                .submitLabel(.done)
                .onSubmit { focusedField = nil }

                Text(i18n.t("login.serverNote", ["url": Server.defaultBaseURLString]))
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
            }
            .padding(.top, Theme.Space.sm)
        } label: {
            Label {
                Text(showServer ? i18n.t("login.changeServer") :
                        i18n.t("login.server", ["url": serverURL.nilIfBlank ?? Server.defaultBaseURLString]))
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "server.rack")
            }
            .font(.footnote)
            .foregroundStyle(Theme.muted)
            .frame(minHeight: 44)
        }
        .tint(Theme.muted)
        .disabled(busy)
        .id(Self.serverFieldID)
    }

    private var credentialsForm: some View {
        VStack(spacing: Theme.Space.md) {
            AppTextField(
                label: i18n.t("login.email"),
                text: $email,
                placeholder: "you@tireshop.local",
                keyboardType: .emailAddress,
                textContentType: .emailAddress,
                disabled: busy,
                highlighted: focusedField == .email
            )
            .focused($focusedField, equals: .email)
            .submitLabel(.next)
            .onSubmit {
                focusedField = .password
            }

            AppTextField(
                label: i18n.t("login.password"),
                text: $password,
                placeholder: i18n.t("login.password"),
                textContentType: .password,
                secure: true,
                disabled: busy,
                highlighted: focusedField == .password
            )
            .focused($focusedField, equals: .password)
            .submitLabel(.go)
            .onSubmit(submitCredentials)

            PrimaryButton(
                title: i18n.t("login.signIn"),
                loading: busy,
                disabled: email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty,
                action: submitCredentials
            )
            .padding(.top, Theme.Space.sm)
        }
    }

    private func mfaForm(_ challenge: Challenge) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.md) {
            Text(mfaInstructions(for: challenge))
                .font(.subheadline)
                .foregroundStyle(Theme.muted)

            AppTextField(
                label: i18n.t("login.code"),
                text: $code,
                placeholder: "123456",
                keyboardType: .asciiCapable,
                textContentType: .oneTimeCode,
                disabled: busy,
                highlighted: focusedField == .code
            )
            .focused($focusedField, equals: .code)
            .submitLabel(.go)
            .onSubmit(submitCode)

            PrimaryButton(
                title: i18n.t("login.verify"),
                loading: busy,
                disabled: code.trimmingCharacters(in: .whitespacesAndNewlines).count < 6,
                action: submitCode
            )

            SecondaryButton(title: i18n.t("common.back"), disabled: busy) {
                self.challenge = nil
                self.code = ""
            }
        }
    }

    private func submitCredentials() {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, !trimmedEmail.isEmpty, !password.isEmpty else { return }

        guard Server.setBaseURL(serverURL) else {
            showServer = true
            alert = AlertState(
                title: i18n.t("login.invalidServerTitle"),
                message: i18n.t("login.invalidServerBody", ["url": Server.defaultBaseURLString])
            )
            return
        }
        serverURL = Server.baseURLString
        // Capture this window's origin before scheduling the login task; a
        // different window can change the shared server before that task runs.
        let loginServerURL = Server.baseURL.absoluteString

        focusedField = nil
        KeyboardSession.dismiss(in: presentationContext.window)
        DebugLayoutLog.event("loginSubmit credentials focusCleared")
        busy = true
        Task {
            defer { busy = false }

            do {
                let result = try await auth.signIn(email: trimmedEmail, password: password, expectedServerURL: loginServerURL)
                if case .mfa(let method, let challengeToken) = result {
                    challenge = Challenge(method: method, token: challengeToken)
                    code = ""
                }
            } catch {
                showFailure(error)
            }
        }
    }

    private func submitCode() {
        guard !busy, let challenge else { return }
        let trimmedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedCode.count >= 6 else { return }

        focusedField = nil
        KeyboardSession.dismiss(in: presentationContext.window)
        DebugLayoutLog.event("loginSubmit mfa focusCleared")
        busy = true
        Task {
            defer { busy = false }

            do {
                let result = try await auth.completeMFA(challengeToken: challenge.token, code: trimmedCode)
                if result.usedBackupCode == true {
                    onBackupCodeUsed(result.backupCodesRemaining ?? 0)
                }
            } catch {
                showFailure(error)
            }
        }
    }

    private func showFailure(_ error: Error) {
        alert = AlertState(
            title: i18n.t("login.failedTitle"),
            message: (error as? LocalizedError)?.errorDescription
                ?? i18n.t("login.failedBody")
        )
    }

    private func mfaInstructions(for challenge: Challenge) -> String {
        let methodKey = challenge.method == "EMAIL" ? "login.mfaEmailHint" : "login.mfaTotpHint"
        return "\(i18n.t(methodKey)) \(i18n.t("login.mfaBackupHint"))"
    }

    private struct Challenge: Equatable {
        let method: String
        let token: String
    }

    private enum LoginField: Hashable {
        case email
        case password
        case code
        case server
    }

    private struct AlertState: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }
}
