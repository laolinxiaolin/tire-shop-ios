import Foundation
import SwiftUI

struct AppSessionIdentity: Equatable, Hashable {
    let revision: UUID
    let userId: String?
    let token: String?
    let server: String

    @MainActor init(_ auth: AuthStore) {
        revision = auth.sessionRevision
        userId = auth.user?.id
        token = APIClient.shared.token
        server = Server.baseURLString
    }

    @MainActor func isCurrent(_ auth: AuthStore) -> Bool {
        self == AppSessionIdentity(auth)
    }
}

@MainActor
final class AuthStore: ObservableObject {
    enum SignInResult: Equatable {
        case ok
        case mfa(method: String, challengeToken: String)
    }

    private let userKey = "ts_user"
    private let api: APIClient
    private let storage: SessionStorage
    @Published private(set) var sessionRevision = UUID()
    private var installedToken: String?
    private var restoring = false
    private var refreshingRevision: UUID?
    private var removalPending = false
    private var pendingMFA: [String: (serverURL: String, revision: UUID)] = [:]

    @Published var ready = false
    @Published private(set) var restoreError: String?
    @Published var user: SessionUser? {
        didSet {
            (permissionSet, approvalPermissionSet) = user?.warehouseGrants() ?? ([], [])
        }
    }

    private var permissionSet: Set<String> = []
    private var approvalPermissionSet: Set<String> = []

    init(api: APIClient = .shared, storage: SessionStorage = KeychainSessionStorage()) {
        self.api = api
        self.storage = storage
        self.api.onUnauthorized = { [weak self] rejectedToken in
            Task { @MainActor in
                // A delayed response from an earlier login must not erase a
                // newer session or its saved credential.
                guard let self, self.api.token == nil, self.installedToken == rejectedToken else { return }
                self.signOut()
            }
        }
    }

    func restore() async {
        // A new window also calls restore. If sign-out could not clear the
        // saved session, keep all windows gated until removal is retried.
        guard !ready, !restoring, !removalPending else { return }
        restoring = true
        defer { restoring = false }
        restoreError = nil
        clearLegacySession()
        let revision = sessionRevision

        let saved: SavedSession
        do {
            guard let session = try storage.load() else {
                ready = true
                return
            }
            // Never send a credential to a different server, or trust cached
            // user permissions. Only the token and its origin are persisted.
            guard session.serverURL == Server.baseURL.absoluteString, !session.token.isEmpty else {
                try storage.clear()
                ready = true
                return
            }
            saved = session
        } catch {
            restoreError = "login.savedSessionUnavailable"
            return
        }

        installedToken = saved.token
        api.token = saved.token
        do {
            let currentUser = try await api.currentSession()
            try Task.checkCancellation()
            guard sessionRevision == revision, api.token == saved.token else { return }
            guard Server.baseURL.absoluteString == saved.serverURL else {
                signOut()
                return
            }
            guard currentUser.hasValidAssignment else { signOut(); return }
            user = currentUser
            ready = true
        } catch {
            guard sessionRevision == revision else { return }
            api.token = nil
            installedToken = nil
            user = nil
            if let error = error as? APIError, error.status == 401 {
                signOut()
            } else {
                // Offline, server failures, and cancelled requests preserve the
                // credential for retry without granting access to cached data.
                restoreError = (error as? APIError)?.status == 404
                    ? "login.sessionServerUpdateRequired"
                    : "login.sessionCheckFailed"
            }
        }
    }

    func signIn(email: String, password: String, expectedServerURL: String? = nil) async throws -> SignInResult {
        let revision = sessionRevision
        let serverURL = expectedServerURL ?? Server.baseURL.absoluteString
        guard serverURL == Server.baseURL.absoluteString else { throw CancellationError() }
        let result = try await api.login(email: email, password: password, expectedServerURL: serverURL)
        guard sessionRevision == revision, Server.baseURL.absoluteString == serverURL else {
            throw CancellationError()
        }
        switch result {
        case .mfa(let challenge):
            // Login forms in separate scenes can each hold a valid challenge.
            // Bind every token to its own origin until one installs a session.
            pendingMFA[challenge.challengeToken] = (serverURL, revision)
            return .mfa(method: challenge.method, challengeToken: challenge.challengeToken)
        case .session(let session):
            try persist(token: session.accessToken, user: session.user, serverURL: serverURL)
            return .ok
        }
    }

    func completeMFA(challengeToken: String, code: String) async throws -> LoginSession {
        guard let challenge = pendingMFA[challengeToken],
              challenge.revision == sessionRevision,
              challenge.serverURL == Server.baseURL.absoluteString else {
            throw CancellationError()
        }
        let revision = sessionRevision
        let serverURL = challenge.serverURL
        let session = try await api.verifyMFA(challengeToken: challengeToken, code: code, expectedServerURL: serverURL)
        guard sessionRevision == revision, Server.baseURL.absoluteString == serverURL else {
            throw CancellationError()
        }
        try persist(token: session.accessToken, user: session.user, serverURL: serverURL)
        return session
    }

    func changePassword(current: String, new: String) async throws {
        struct Result: Decodable { let accessToken: String }
        let identity = AppSessionIdentity(self)
        guard user != nil, current.count >= 6, new.count >= 8 else { throw CancellationError() }
        // The server also returns 401 when the current password was mistyped.
        let reply: Result = try await api.request(
            "/auth/change-password", method: "POST",
            body: ["currentPassword": current, "newPassword": new],
            noAuthBounce: true, expectedServerURL: identity.server
        )
        guard identity.isCurrent(self), let user else { throw CancellationError() }
        do {
            guard !reply.accessToken.isEmpty else { throw URLError(.badServerResponse) }
            try persist(token: reply.accessToken, user: user, serverURL: identity.server)
        } catch {
            // The password was changed and the saved token has been revoked.
            signOut()
            throw error
        }
    }

    /// Recheck the verified identity after a warehouse move or role change. Never
    /// let a delayed response apply to another login or a different server.
    func refreshSession() async {
        let revision = sessionRevision
        guard ready, let original = user, let token = installedToken, api.token == token,
              refreshingRevision != revision else { return }
        let server = Server.baseURL.absoluteString
        refreshingRevision = revision
        defer { if refreshingRevision == revision { refreshingRevision = nil } }
        func current() -> Bool {
            !Task.isCancelled && revision == sessionRevision && token == api.token &&
                server == Server.baseURL.absoluteString && user?.id == original.id
        }
        do {
            let fresh = try await api.currentSession()
            guard current() else { return }
            guard fresh.id == original.id, fresh.hasValidAssignment,
                  original.warehouseScope == nil || fresh.warehouseScope != nil else {
                signOut()
                return
            }
            guard fresh != original else { return }
            if !original.sameAccess(as: fresh) {
                // Rotate both revisions so pending multipart uploads cannot use an earlier assignment.
                api.token = token
                sessionRevision = UUID()
            }
            user = fresh
        } catch let error as APIError where error.status == 401 || error.status == 403 {
            if current() { signOut() }
        } catch {
            // A transient transport failure does not grant new permissions.
        }
    }

    func signOut() {
        sessionRevision = UUID()
        pendingMFA.removeAll()
        api.token = nil
        installedToken = nil
        user = nil
        clearLegacySession()
        do {
            try storage.clear()
            removalPending = false
            restoreError = nil
            ready = true
        } catch {
            // Do not claim sign-out completed while a saved credential remains.
            removalPending = true
            restoreError = "login.sessionRemovalFailed"
            ready = false
        }
    }

    func updateUser(_ patch: (inout SessionUser) -> Void) {
        guard var current = user else { return }
        patch(&current)
        user = current
    }

    func has(_ permission: String) -> Bool {
        guard let user else { return false }
        return user.isAdmin || permissionSet.contains(permission)
    }

    func canActOrRequest(_ permission: String) -> Bool {
        guard let user else { return false }
        return user.isAdmin
            || permissionSet.contains(permission)
            || approvalPermissionSet.contains(permission)
    }

    private func persist(token: String, user: SessionUser, serverURL: String) throws {
        guard user.hasValidAssignment else {
            throw APIError(status: 401, message: "Ask an administrator to assign an active warehouse before signing in.",
                           code: "AUTH_WAREHOUSE_REQUIRED")
        }
        try storage.save(SavedSession(token: token, serverURL: serverURL))
        removalPending = false
        sessionRevision = UUID()
        pendingMFA.removeAll()
        installedToken = token
        api.token = token
        self.user = user
        restoreError = nil
        ready = true
    }

    private func clearLegacySession() {
        KeychainStore.deleteToken()
        KeychainStore.deleteLegacySavedLogin()
        UserDefaults.standard.removeObject(forKey: userKey)
    }
}
