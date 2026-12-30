import CoreTransferable
import Foundation
import Security
import UniformTypeIdentifiers
import os

enum Server {
    static let defaultBaseURLString = "https://laolin.net"
    private static let storageKey = "ts_server_url"

    static var baseURL: URL {
        if
            let stored = UserDefaults.standard.string(forKey: storageKey),
            let url = normalized(stored)
        {
            return url
        }
        return URL(string: defaultBaseURLString)!
    }

    static var baseURLString: String {
        guard
            let stored = UserDefaults.standard.string(forKey: storageKey),
            let url = normalized(stored)
        else { return defaultBaseURLString }

        return url.absoluteString
    }

    /// Persist a new server URL. Accepts a bare host ("laolin.net") and adds
    /// https. Returns false without saving when the value is not a usable
    /// HTTPS URL; Debug builds also accept HTTP for local development. An empty
    /// value resets to the default.
    @discardableResult
    static func setBaseURL(_ raw: String) -> Bool {
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            UserDefaults.standard.removeObject(forKey: storageKey)
            return true
        }

        guard let url = normalized(raw) else { return false }
        UserDefaults.standard.set(url.absoluteString, forKey: storageKey)
        return true
    }

    private static func normalized(_ raw: String) -> URL? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if !trimmed.contains("://") {
            trimmed = "https://\(trimmed)"
        }
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }

        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), url.host != nil else {
            return nil
        }

#if DEBUG
        guard scheme == "https" || scheme == "http" else { return nil }
#else
        guard scheme == "https" else { return nil }
#endif

        return url
    }
}

struct APIError: Error, LocalizedError {
    let status: Int
    let message: String
    var code: String? = nil

    var errorDescription: String? { message }
}

struct SessionUser: Codable, Identifiable, Equatable {
    let id: String
    let email: String
    var fullName: String
    let roleId: String
    let roleName: String
    let homeWarehouse: String?
    let isAdmin: Bool
    let permissions: [String]
    let approvalPermissions: [String]?
    var mfaMethod: String?
    var demo: Bool? = nil
    var demoMode: Bool? = nil
    var warehouseScope: String? = nil
    var warehouseId: String? = nil
    var warehouseCode: String? = nil
    var employeeId: String? = nil
    var isDemo: Bool { demo == true || demoMode == true }
}

struct MFALoginChallenge: Decodable, Equatable {
    let method: String
    let challengeToken: String
}

struct LoginSession: Decodable, Equatable {
    let accessToken: String
    let user: SessionUser
    let usedBackupCode: Bool?
    let backupCodesRemaining: Int?
}

enum LoginResult: Equatable {
    case session(LoginSession)
    case mfa(MFALoginChallenge)
}

private struct LoginResultEnvelope: Decodable {
    let mfaRequired: Bool?
    let method: String?
    let challengeToken: String?
    let accessToken: String?
    let user: SessionUser?
    let usedBackupCode: Bool?
    let backupCodesRemaining: Int?
}

enum UploadFilePreparation {
    static let maximumBytes = 50 * 1_024 * 1_024

    static func validate(byteCount: Int) throws {
        guard byteCount <= maximumBytes else {
            throw APIError(status: 0, message: "The selected file is larger than the 50 MB upload limit.")
        }
    }

    static func copySecurityScopedFile(_ sourceURL: URL, prefix: String) async throws -> URL {
        let copyTask = Task.detached(priority: .utility) {
            let scoped = sourceURL.startAccessingSecurityScopedResource()
            defer {
                if scoped {
                    sourceURL.stopAccessingSecurityScopedResource()
                }
            }

            let values = try sourceURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile == true else {
                throw APIError(status: 0, message: "The selected upload is not a regular file.")
            }
            guard let fileSize = values.fileSize else {
                throw APIError(status: 0, message: "Could not determine the selected file's size.")
            }
            try validate(byteCount: fileSize)
            try Task.checkCancellation()

            let safeName = sourceURL.lastPathComponent
                .replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: ":", with: ".")
            let destination = FileManager.default.temporaryDirectory
                .appendingPathComponent("\(prefix)-\(UUID().uuidString)-\(safeName)")

            do {
                try FileManager.default.copyItem(at: sourceURL, to: destination)
                try Task.checkCancellation()
                return destination
            } catch {
                try? FileManager.default.removeItem(at: destination)
                throw error
            }
        }

        return try await withTaskCancellationHandler {
            try await copyTask.value
        } onCancel: {
            copyTask.cancel()
        }
    }

    static func writeTemporaryData(
        _ data: Data,
        filename: String,
        prefix: String
    ) async throws -> URL {
        let writeTask = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            let destination = try writeTemporaryDataSynchronously(
                data,
                filename: filename,
                prefix: prefix
            )

            do {
                try Task.checkCancellation()
                return destination
            } catch {
                try? FileManager.default.removeItem(at: destination)
                throw error
            }
        }

        return try await withTaskCancellationHandler {
            try await writeTask.value
        } onCancel: {
            writeTask.cancel()
        }
    }

    static func writeTemporaryDataSynchronously(
        _ data: Data,
        filename: String,
        prefix: String
    ) throws -> URL {
        try validate(byteCount: data.count)

        let safeName = filename
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: ".")
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)-\(safeName)")

        do {
            try data.write(to: destination, options: .atomic)
            return destination
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }
}

enum TemporaryDownloadStore {
    static let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("TireShopDownloads", isDirectory: true)

    static func move(_ source: URL, fileName: String, preserveFileName: Bool) throws -> URL {
        let id = UUID().uuidString
        let fileManager = FileManager.default
        // Isolate downloads with the same attachment name from each other.
        let parent = preserveFileName ? directory.appendingPathComponent(id, isDirectory: true) : directory
        let destination = parent.appendingPathComponent(preserveFileName ? fileName : "\(id)-\(fileName)")
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        do {
            try fileManager.moveItem(at: source, to: destination)
            return destination
        } catch {
            if preserveFileName { try? fileManager.removeItem(at: parent) }
            throw error
        }
    }

    static func remove(_ url: URL) {
        let parent = url.deletingLastPathComponent()
        if isDownloadDirectory(parent) {
            try? FileManager.default.removeItem(at: parent)
        } else if parent.standardizedFileURL == directory.standardizedFileURL {
            try? FileManager.default.removeItem(at: url)
        }
    }

    static func removeStaleFiles(olderThan cutoff: Date = Date().addingTimeInterval(-86_400)) {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey, .isDirectoryKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        for file in files {
            guard
                let values = try? file.resourceValues(forKeys: keys),
                values.isRegularFile == true || (values.isDirectory == true && isDownloadDirectory(file)),
                let modified = values.contentModificationDate,
                modified < cutoff
            else {
                continue
            }
            remove(file)
        }
    }

    private static func isDownloadDirectory(_ url: URL) -> Bool {
        url.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL
            && UUID(uuidString: url.lastPathComponent) != nil
    }
}

struct UploadPhotoFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            let copiedURL = try await UploadFilePreparation.copySecurityScopedFile(
                received.file,
                prefix: "photo-import"
            )
            return UploadPhotoFile(url: copiedURL)
        }
    }
}

final class APIClient {
    static let shared = APIClient()

    typealias MultipartBodyPreparation = (URL, String, String, String, String, [String: String], Int) async throws -> URL

    /// Requests read the token from the cooperative pool while sign-in and
    /// sign-out write it from the main actor, so it is lock-guarded rather than
    /// a bare stored property.
    private struct TokenState {
        var value: String?
        var revision = UUID()
    }
    private let tokenLock = OSAllocatedUnfairLock(initialState: TokenState())
    private var tokenSnapshot: TokenState { tokenLock.withLock { $0 } }

    var token: String? {
        get { tokenSnapshot.value }
        set {
            tokenLock.withLock {
                $0.value = newValue
                $0.revision = UUID()
            }
        }
    }

    var onUnauthorized: ((String) -> Void)?

    private let session: URLSession
    private let multipartBodyPreparation: MultipartBodyPreparation
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    init(session: URLSession = .shared, multipartBodyPreparation: MultipartBodyPreparation? = nil) {
        self.session = session
        self.multipartBodyPreparation = multipartBodyPreparation ?? Self.makeMultipartBodyFile
        Task.detached(priority: .utility) {
            TemporaryDownloadStore.removeStaleFiles()
        }
    }

    func login(email: String, password: String, expectedServerURL: String? = nil) async throws -> LoginResult {
        let body = ["email": email, "password": password]
        let envelope: LoginResultEnvelope = try await request(
            "/auth/login",
            method: "POST",
            body: body,
            noAuthBounce: true,
            includeAuth: false,
            expectedServerURL: expectedServerURL
        )

        if envelope.mfaRequired == true {
            guard let challengeToken = envelope.challengeToken else {
                throw APIError(status: 0, message: "The server returned an invalid MFA challenge.")
            }

            return .mfa(
                MFALoginChallenge(
                    method: envelope.method ?? "TOTP",
                    challengeToken: challengeToken
                )
            )
        }

        guard let accessToken = envelope.accessToken, let user = envelope.user else {
            throw APIError(status: 0, message: "The server returned an invalid login session.")
        }

        return .session(
            LoginSession(
                accessToken: accessToken,
                user: user,
                usedBackupCode: envelope.usedBackupCode,
                backupCodesRemaining: envelope.backupCodesRemaining
            )
        )
    }

    func verifyMFA(challengeToken: String, code: String, expectedServerURL: String? = nil) async throws -> LoginSession {
        try await request(
            "/auth/mfa/verify",
            method: "POST",
            body: ["challengeToken": challengeToken, "code": code],
            noAuthBounce: true,
            includeAuth: false,
            expectedServerURL: expectedServerURL
        )
    }

    func currentSession() async throws -> SessionUser {
        // AuthStore handles an expired saved session separately from a
        // temporary failure so an outage cannot delete the saved credential.
        try await request("/auth/session", noAuthBounce: true, cachePolicy: .reloadIgnoringLocalCacheData)
    }

    func uploadMultipart<T: Decodable>(
        _ path: String,
        fileURL: URL,
        fieldName: String = "file",
        fileName: String,
        mimeType: String,
        fields: [String: String] = [:],
        maximumFileBytes: Int = UploadFilePreparation.maximumBytes
    ) async throws -> T {
        // File preparation can take seconds for a large tax import. Bind the
        // destination and authorization before it yields to a session change.
        let requestServer = Server.baseURL
        let requestURL = try Self.endpointURL(for: path, server: requestServer)
        let requestSession = tokenSnapshot
        let boundary = "Boundary-\(UUID().uuidString)"
        let multipartURL = try await multipartBodyPreparation(
            fileURL, boundary, fieldName, fileName, mimeType, fields, maximumFileBytes
        )
        defer { try? FileManager.default.removeItem(at: multipartURL) }
        try Task.checkCancellation()
        guard tokenSnapshot.revision == requestSession.revision, Server.baseURLString == requestServer.absoluteString else {
            throw CancellationError()
        }

        var request = URLRequest(url: requestURL)
        request.setValue(UserDefaults.standard.string(forKey: "ts_lang") == "zh" ? "zh" : "en", forHTTPHeaderField: "Accept-Language")
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        if let requestToken = requestSession.value {
            request.setValue("Bearer \(requestToken)", forHTTPHeaderField: "Authorization")
        }

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.upload(for: request, fromFile: multipartURL)
        } catch {
            if Self.isCancellation(error) {
                throw error
            }
            throw APIError(status: 0, message: "Can't reach the server at \(Server.baseURL.absoluteString).")
        }

        try validateResponse(response, data: data, requestSession: requestSession)
        return try decode(data)
    }

    func download(_ path: String, pathSegments: [String] = [], fileName: String, preserveFileName: Bool = false) async throws -> URL {
        try Task.checkCancellation()
        var request = URLRequest(url: try Self.endpointURL(for: path, pathSegments: pathSegments))
        request.setValue(UserDefaults.standard.string(forKey: "ts_lang") == "zh" ? "zh" : "en", forHTTPHeaderField: "Accept-Language")
        let requestSession = tokenSnapshot
        if let requestToken = requestSession.value {
            request.setValue("Bearer \(requestToken)", forHTTPHeaderField: "Authorization")
        }

        let (tempURL, response): (URL, URLResponse)
        do {
            (tempURL, response) = try await session.download(for: request)
        } catch {
            if Self.isCancellation(error) {
                throw error
            }
            throw APIError(status: 0, message: "Can't reach the server at \(Server.baseURL.absoluteString).")
        }

        do {
            try validateResponse(response, requestSession: requestSession)
            try Task.checkCancellation()
            return try TemporaryDownloadStore.move(
                tempURL, fileName: Self.downloadName(fileName), preserveFileName: preserveFileName
            )
        } catch {
            // URLSession's temporary file is outside the directory swept on launch.
            try? FileManager.default.removeItem(at: tempURL)
            throw error
        }
    }

    private static func downloadName(_ fileName: String) -> String {
        let normalizedName = fileName.replacingOccurrences(of: "\\", with: "/")
        let requestedName = normalizedName.split(separator: "/", omittingEmptySubsequences: true).last.map(String.init)
        guard let requestedName, requestedName != ".", requestedName != ".." else { return "download" }
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:"))
        return requestedName.components(separatedBy: forbidden).joined(separator: "_").nilIfBlank ?? "download"
    }

    func data(_ path: String, noAuthBounce: Bool = false) async throws -> Data {
        try Task.checkCancellation()
        var request = URLRequest(url: try Self.endpointURL(for: path))
        request.setValue(UserDefaults.standard.string(forKey: "ts_lang") == "zh" ? "zh" : "en", forHTTPHeaderField: "Accept-Language")
        let requestSession = tokenSnapshot
        if let requestToken = requestSession.value {
            request.setValue("Bearer \(requestToken)", forHTTPHeaderField: "Authorization")
        }

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            if Self.isCancellation(error) {
                throw error
            }
            throw APIError(status: 0, message: "Can't reach the server at \(Server.baseURL.absoluteString).")
        }

        try validateResponse(response, data: data, noAuthBounce: noAuthBounce, requestSession: requestSession)
        try Task.checkCancellation()
        return data
    }

    func request<T: Decodable>(
        _ path: String,
        pathComponent: String? = nil,
        pathSegments: [String] = [],
        method: String = "GET",
        noAuthBounce: Bool = false,
        includeAuth: Bool = true,
        idempotencyKey: String? = nil,
        cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy
    ) async throws -> T {
        try await performRequest(
            path,
            pathComponent: pathComponent,
            pathSegments: pathSegments,
            method: method,
            bodyData: nil,
            noAuthBounce: noAuthBounce,
            includeAuth: includeAuth,
            idempotencyKey: idempotencyKey,
            cachePolicy: cachePolicy
        )
    }

    func request<T: Decodable, Body: Encodable>(
        _ path: String,
        pathSegments: [String] = [],
        method: String = "GET",
        body: Body,
        noAuthBounce: Bool = false,
        includeAuth: Bool = true,
        idempotencyKey: String? = nil,
        expectedServerURL: String? = nil
    ) async throws -> T {
        let bodyData = try encoder.encode(body)
        return try await performRequest(
            path,
            pathSegments: pathSegments,
            method: method,
            bodyData: bodyData,
            noAuthBounce: noAuthBounce,
            includeAuth: includeAuth,
            idempotencyKey: idempotencyKey,
            expectedServerURL: expectedServerURL
        )
    }

    private func performRequest<T: Decodable>(
        _ path: String,
        pathComponent: String? = nil,
        pathSegments: [String] = [],
        method: String,
        bodyData: Data?,
        noAuthBounce: Bool,
        includeAuth: Bool,
        idempotencyKey: String?,
        cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy,
        expectedServerURL: String? = nil
    ) async throws -> T {
        if method == "GET" { try Task.checkCancellation() }
        let requestServer = Server.baseURL
        guard expectedServerURL == nil || expectedServerURL == requestServer.absoluteString else {
            throw CancellationError()
        }
        var request = URLRequest(
            url: try Self.endpointURL(for: path, pathComponent: pathComponent, pathSegments: pathSegments, server: requestServer),
            cachePolicy: cachePolicy
        )
        request.setValue(UserDefaults.standard.string(forKey: "ts_lang") == "zh" ? "zh" : "en", forHTTPHeaderField: "Accept-Language")
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let requestSession = includeAuth ? tokenSnapshot : nil
        if let requestToken = requestSession?.value {
            request.setValue("Bearer \(requestToken)", forHTTPHeaderField: "Authorization")
        }
        if let idempotencyKey = idempotencyKey?.nilIfBlank {
            request.setValue(idempotencyKey, forHTTPHeaderField: "Idempotency-Key")
        }

        request.httpBody = bodyData

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            if Self.isCancellation(error) {
                throw error
            }
            throw APIError(
                status: 0,
                message: "Can't reach the server at \(Server.baseURL.absoluteString). Check the network."
            )
        }

        try validateResponse(response, data: data, noAuthBounce: noAuthBounce, requestSession: requestSession)
        // A search may be superseded while a large page is being decoded.
        // Still deliver confirmed writes, even if their caller has since cancelled.
        if method == "GET" { try Task.checkCancellation() }
        let result: T = try decode(data)
        if method == "GET" {
            try Task.checkCancellation()
        } else if path.hasPrefix("/sales") || path.hasPrefix("/returns") {
            NotificationCenter.default.post(name: .customerSalePricesChanged, object: nil)
        }
        return result
    }

    private func validateResponse(
        _ response: URLResponse,
        data: Data? = nil,
        noAuthBounce: Bool = false,
        requestSession: TokenState?
    ) throws {
        guard let http = response as? HTTPURLResponse else {
            throw APIError(status: 0, message: "The server returned an invalid response.")
        }
        if (200..<300).contains(http.statusCode) { return }

        let sessionExpired = http.statusCode == 401 && !noAuthBounce
        if sessionExpired { invalidateSession(ifCurrent: requestSession) }
        let object = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let code = (object?["code"] as? String)?.nilIfBlank
        let message: String
        if sessionExpired {
            message = "Session expired. Please sign in again."
        } else if data == nil {
            message = "Download failed (\(http.statusCode))."
        } else if let text = object?["message"] as? String {
            message = text
        } else if let messages = object?["message"] as? [String] {
            message = messages.joined(separator: ", ")
        } else {
            message = "Request failed (\(http.statusCode))."
        }
        throw APIError(status: http.statusCode, message: message, code: code)
    }

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        if T.self == EmptyResponse.self {
            guard let empty = EmptyResponse.value as? T else {
                throw APIError(status: 0, message: "The empty response type is invalid.")
            }
            return empty
        }

        return try decoder.decode(T.self, from: data)
    }

    /// Build the absolute URL for an API path, keeping any query string the
    /// caller already percent-encoded into `path`.
    private static func endpointURL(
        for path: String, pathComponent: String? = nil, pathSegments: [String] = [], server: URL = Server.baseURL
    ) throws -> URL {
        var components = URLComponents(url: server, resolvingAgainstBaseURL: false)
        let pieces = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        components?.path = "/api\(pieces.first.map(String.init) ?? path)"
        let segments = (pathComponent.map { [$0] } ?? []) + pathSegments
        for segment in segments {
            // Encode this value as one segment after the route has been escaped.
            // Raw slashes, percent signs, and colons must never alter the route.
            let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
            guard !segment.isEmpty, segment != ".", segment != "..",
                  let encoded = segment.addingPercentEncoding(withAllowedCharacters: unreserved) else {
                throw APIError(status: 0, message: "The request path component is invalid.")
            }
            components?.percentEncodedPath += "/\(encoded)"
        }
        if pieces.count > 1 {
            components?.percentEncodedQuery = String(pieces[1])
        }

        guard let url = components?.url else {
            throw APIError(status: 0, message: "The request URL is invalid.")
        }

        return url
    }

    private func invalidateSession(ifCurrent requestSession: TokenState?) {
        guard let requestSession, let requestToken = requestSession.value else { return }

        // A later sign-in can reissue the same token. Only the session that
        // sent this request may be cleared, once, even with concurrent 401s.
        let didInvalidate = tokenLock.withLock { current -> Bool in
            guard current.revision == requestSession.revision else { return false }
            current.value = nil
            current.revision = UUID()
            return true
        }

        guard didInvalidate else { return }
        onUnauthorized?(requestToken)
    }

    private static func makeMultipartBodyFile(
        sourceURL: URL,
        boundary: String,
        fieldName: String,
        fileName: String,
        mimeType: String,
        fields: [String: String],
        maximumFileBytes: Int
    ) async throws -> URL {
        let task = Task.detached(priority: .utility) {
            let values = try sourceURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile == true else {
                throw APIError(status: 0, message: "The selected upload is not a regular file.")
            }
            guard maximumFileBytes > 0, (values.fileSize ?? 0) <= maximumFileBytes else {
                throw APIError(status: 0, message: "The selected file exceeds the upload limit (\(maximumFileBytes / 1_024 / 1_024) MB).")
            }

            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("TireShopUploads", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let bodyURL = directory.appendingPathComponent(UUID().uuidString)
            guard FileManager.default.createFile(atPath: bodyURL.path, contents: nil) else {
                throw APIError(status: 0, message: "Could not prepare the selected file for upload.")
            }

            do {
                let output = try FileHandle(forWritingTo: bodyURL)
                defer { try? output.close() }

                func write(_ string: String) throws {
                    try output.write(contentsOf: Data(string.utf8))
                }

                for (rawName, value) in fields {
                    let name = Self.multipartHeaderValue(rawName, fallback: "field")
                    try write("--\(boundary)\r\n")
                    try write("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
                    try write("\(value)\r\n")
                }

                let safeFieldName = Self.multipartHeaderValue(fieldName, fallback: "file")
                let safeFileName = Self.multipartHeaderValue(fileName, fallback: "upload")
                let safeMimeType = Self.multipartHeaderValue(mimeType, fallback: "application/octet-stream")
                try write("--\(boundary)\r\n")
                try write("Content-Disposition: form-data; name=\"\(safeFieldName)\"; filename=\"\(safeFileName)\"\r\n")
                try write("Content-Type: \(safeMimeType)\r\n\r\n")

                let input = try FileHandle(forReadingFrom: sourceURL)
                defer { try? input.close() }
                var copiedBytes = 0
                while let chunk = try input.read(upToCount: 64 * 1_024), !chunk.isEmpty {
                    try Task.checkCancellation()
                    copiedBytes += chunk.count
                    guard copiedBytes <= maximumFileBytes else {
                        throw APIError(status: 0, message: "The selected file exceeds the upload limit (\(maximumFileBytes / 1_024 / 1_024) MB).")
                    }
                    try output.write(contentsOf: chunk)
                }
                try write("\r\n--\(boundary)--\r\n")
                return bodyURL
            } catch {
                try? FileManager.default.removeItem(at: bodyURL)
                throw error
            }
        }

        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private static func multipartHeaderValue(_ value: String, fallback: String) -> String {
        let sanitized = value
            .replacingOccurrences(of: "\r", with: "_")
            .replacingOccurrences(of: "\n", with: "_")
            .replacingOccurrences(of: "\"", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
        return sanitized.nilIfBlank ?? fallback
    }

    private static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError {
            return true
        }

        if let urlError = error as? URLError, urlError.code == .cancelled {
            return true
        }

        return false
    }
}

struct EmptyResponse: Decodable {}

extension EmptyResponse {
    static let value = EmptyResponse()
}

enum KeychainStore {
    private static let service = "tire-shop-ios"
    private static let account = "ts_token"

    // Upgrade cleanup for the retired saved-password login. Delete the item
    // directly, without reading its contents or requesting authentication.
    static func deleteLegacySavedLogin() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "ts_face_id_login"
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status == errSecSuccess || status == errSecItemNotFound {
            UserDefaults.standard.removeObject(forKey: "ts_face_id_login_configured")
        }
    }

    static func loadToken() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func saveToken(_ token: String) {
        deleteToken()

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: Data(token.utf8)
        ]

        SecItemAdd(query as CFDictionary, nil)
    }

    static func deleteToken() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        SecItemDelete(query as CFDictionary)
    }
}
