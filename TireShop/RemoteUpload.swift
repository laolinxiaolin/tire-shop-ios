import SwiftUI
import UniformTypeIdentifiers

/// The signed-in device owns the session. The other device sees only the
/// short-lived capability in the QR code, never the signed-in device's token.
struct RemoteUploadRequest: Encodable {
    let target: String
    let targetId: String
    let meta: [String: String]?

    init(target: PhoneUploadSession.Target, recordID: String, metadata: [String: String]) {
        self.target = target.rawValue
        self.targetId = recordID
        let values = metadata.compactMapValues { $0.nilIfBlank }
        self.meta = values.isEmpty ? nil : values
    }

    var mode: PhoneUploadSession.Mode { target == PhoneUploadSession.Target.proof.rawValue ? .stage : .attach }

    func accepts(_ state: RemoteUploadState, sessionID: String) -> Bool {
        state.id == sessionID && state.target.rawValue == target && state.targetId == targetId
            && state.mode == mode && (mode != .stage || state.files.count <= 1)
    }
}

struct RemoteUploadTicket: Decodable {
    let id, label, qrDataUrl, expiresAt: String
    let mode: PhoneUploadSession.Mode
    let maxUploads: Int

    var qrImage: UIImage? {
        let prefix = "data:image/png;base64,"
        guard qrDataUrl.hasPrefix(prefix), qrDataUrl.utf8.count < 2_000_000,
              let data = Data(base64Encoded: String(qrDataUrl.dropFirst(prefix.count))) else { return nil }
        return UIImage(data: data)
    }
}

struct RemoteUploadState: Decodable {
    struct File: Decodable, Identifiable {
        let id, filename, mimeType: String
        let sizeBytes: Int
        let resultId: String?

        var validProof: Bool {
            guard sizeBytes > 0, sizeBytes <= UploadFilePreparation.maximumBytes,
                  !filename.contains("/"), !filename.contains("\\"), filename.rangeOfCharacter(from: .controlCharacters) == nil,
                  mimeType.rangeOfCharacter(from: .controlCharacters) == nil,
                  let type = UTType(filenameExtension: (filename as NSString).pathExtension)
            else { return false }
            return PhoneUploadSession.Target.proof.types.contains(type)
        }
    }
    enum Status: String, Decodable { case open = "OPEN", closed = "CLOSED", expired = "EXPIRED" }
    let id, targetId: String
    let status: Status
    let mode: PhoneUploadSession.Mode
    let target: PhoneUploadSession.Target
    let files: [File]
}

struct RemoteUploadButton: View {
    let target: PhoneUploadSession.Target
    let recordID: String
    var metadata: [String: String] = [:]
    var onAttached: ([String]) -> Void = { _ in }
    var onProof: ((DocumentUploadDraft) -> Void)?

    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var lang: I18nStore
    @State private var showing = false

    var body: some View {
        if auth.user?.isDemo == false, recordID.nilIfBlank != nil {
            Button {
                showing = true
            } label: {
                Label(lang.shop("Upload from another device", "从其他设备上传"), systemImage: "qrcode")
            }
            .buttonStyle(.borderless)
            .sheet(isPresented: $showing) {
                RemoteUploadSheet(request: .init(target: target, recordID: recordID, metadata: metadata),
                                  onAttached: onAttached, onProof: onProof)
            }
        }
    }
}

private struct RemoteUploadSheet: View {
    let request: RemoteUploadRequest
    let onAttached: ([String]) -> Void
    let onProof: ((DocumentUploadDraft) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var lang: I18nStore

    @State private var identity: AppSessionIdentity?
    @State private var ticket: RemoteUploadTicket?
    @State private var state: RemoteUploadState?
    @State private var staged: DocumentUploadDraft?
    @State private var error: String?
    @State private var loading = true
    @State private var reading = false
    @State private var closing = false
    @State private var closed = false
    @State private var image: UIImage?
    @State private var confirmDiscard = false
    private let endpoint = "/mobile-uploads/sessions"

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    if loading || closing { ProgressView() }
                    if let ticket {
                        Text(ticket.label).font(.headline)
                        Text(request.mode == .stage
                             ? lang.shop("The proof stays in this form until you register the payment.", "凭证将保留在表单中，登记付款时才会一起提交。")
                             : lang.shop("Files attach immediately. Only show the code to the person uploading.", "上传后文件将立即保存，只向上传人员展示二维码。"))
                            .font(.subheadline)
                        TimelineView(.periodic(from: .now, by: 1)) { clock in
                            if !closed, phase == .active, let image, state?.status != .closed, state?.status != .expired,
                               (state?.files.count ?? 0) < ticket.maxUploads,
                               let expiry = AppFormat.date(ticket.expiresAt), expiry > clock.date {
                                Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
                                    .frame(maxWidth: 280).privacySensitive()
                                    .accessibilityLabel(lang.shop("Scan this code with the other device", "使用另一台设备扫码"))
                                Text(expiry, style: .timer).monospacedDigit()
                            } else if phase == .active {
                                Text(lang.shop("Code no longer active", "二维码已失效")).foregroundStyle(.secondary)
                            }
                        }
                    }
                    ForEach(state?.files ?? []) { file in
                        Label(file.filename, systemImage: request.mode == .stage && staged == nil ? "arrow.down.doc" : "checkmark.circle")
                    }
                    if let error { InlineErrorText(message: error) }
                    if staged != nil {
                        Button(lang.shop("Use this proof", "使用此凭证")) { Task { await finish() } }
                            .buttonStyle(.borderedProminent)
                            .disabled(closing || reading)
                    }
                }.padding()
            }
            .navigationTitle(lang.shop("Upload by QR code", "扫码上传"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(lang.shop("Close", "关闭")) {
                        if request.mode == .stage, !(state?.files.isEmpty ?? true) { confirmDiscard = true }
                        else { Task { await finish(discard: true) } }
                    }.disabled(loading || reading || closing)
                }
            }
            .confirmationDialog(lang.shop("Discard the uploaded proof?", "放弃已上传的凭证？"),
                                isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button(lang.shop("Discard proof", "放弃凭证"), role: .destructive) {
                    Task { await finish(discard: true) }
                }
            }
        }
        .interactiveDismissDisabled()
        .task { await open() }
        .onChange(of: AppSessionIdentity(auth)) { _, _ in dismiss() }
        .onDisappear {
            guard let ticket, !closed, identity?.isCurrent(auth) == true else { return }
            Task { try? await revoke(ticket.id) }
        }
    }

    @MainActor private func open() async {
        let owner = AppSessionIdentity(auth)
        identity = owner
        defer { loading = false }
        guard auth.user?.isDemo == false, request.mode != .stage || onProof != nil else { return }
        do {
            let created: RemoteUploadTicket = try await APIClient.shared.request(endpoint, method: "POST", body: request)
            guard owner.isCurrent(auth) else { return }
            ticket = created
            guard created.mode == request.mode, let code = created.qrImage,
                  let expiry = AppFormat.date(created.expiresAt) else { throw URLError(.badServerResponse) }
            image = code
            loading = false
            while !Task.isCancelled, !closing, !closed, owner.isCurrent(auth) {
                if phase == .active {
                    reading = true
                    do {
                        try await read(created, owner: owner)
                        error = nil
                    } catch { self.error = error.localizedDescription }
                    reading = false
                    if staged != nil || state?.status == .expired || expiry <= Date()
                        || (state?.status == .closed && request.mode == .attach) { break }
                }
                try await Task.sleep(for: .seconds(2))
            }
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }

    @MainActor private func read(_ session: RemoteUploadTicket, owner: AppSessionIdentity) async throws {
        let next: RemoteUploadState = try await APIClient.shared.request(
            endpoint, pathSegments: [session.id], cachePolicy: .reloadIgnoringLocalCacheData)
        guard owner.isCurrent(auth), request.accepts(next, sessionID: session.id), !Task.isCancelled
        else { throw URLError(.badServerResponse) }
        state = next
        guard next.mode == .stage, staged == nil, let file = next.files.first else { return }
        guard file.validProof else { throw URLError(.cannotDecodeContentData) }
        let url = try await APIClient.shared.download(endpoint, pathSegments: [session.id, "files", file.id, "content"],
                                                      fileName: file.filename)
        let draft = DocumentUploadDraft(url: url, filename: file.filename, mimeType: file.mimeType)
        guard owner.isCurrent(auth), !Task.isCancelled, try url.resourceValues(forKeys: [.fileSizeKey]).fileSize == file.sizeBytes
        else { throw URLError(.badServerResponse) }
        staged = draft
    }

    @MainActor private func revoke(_ id: String) async throws {
        guard identity?.isCurrent(auth) == true else { return }
        let _: EmptyResponse = try await APIClient.shared.request(endpoint, pathSegments: [id], method: "DELETE")
    }

    @MainActor private func finish(discard: Bool = false) async {
        guard !reading, !closing else { return }
        guard let owner = identity, owner.isCurrent(auth), let ticket else { dismiss(); return }
        closing = true
        defer { closing = false }
        do {
            if !closed {
                try await revoke(ticket.id)
                closed = true
                image = nil
            }
            guard owner.isCurrent(auth) else { return }
            if request.mode == .attach {
                // Read after revocation to catch files added between polls.
                try await read(ticket, owner: owner)
                if let files = state?.files, !files.isEmpty { onAttached(files.compactMap(\.resultId)) }
            } else if !discard, let staged {
                onProof?(staged)
            }
            dismiss()
        } catch {
            self.error = error.localizedDescription
            if closed || (AppFormat.date(ticket.expiresAt) ?? .distantPast) <= Date() {
                if request.mode == .attach { onAttached(state?.files.compactMap(\.resultId) ?? []) }
                if request.mode == .stage && !discard, let staged { onProof?(staged) }
                dismiss()
            }
        }
    }
}
