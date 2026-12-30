import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

struct PhoneUploadSession: Decodable {
    enum Target: String, Decodable {
        case customer = "CUSTOMER_DOCUMENT", container = "CONTAINER_ATTACHMENT"
        case purchase = "PURCHASE_ORDER_ATTACHMENT", application = "PAYMENT_APPLICATION_ATTACHMENT"
        case proof = "PAYMENT_APPLICATION_PROOF", receipt = "EXPENSE_RECEIPT"

        var types: [UTType] {
            var types: [UTType] = [.pdf, .jpeg, .png, .heic, .heif]
            if self != .customer && self != .container { types.append(.webP) }
            if [.purchase, .application, .proof].contains(self) {
                types += ["docx", "xlsx"].compactMap { UTType(filenameExtension: $0) }
            }
            return types
        }

        @MainActor func title(_ lang: I18nStore) -> String {
            switch self {
            case .customer: return lang.shop("Customer document", "客户文件")
            case .container: return lang.shop("Container document", "集装箱文件")
            case .purchase: return lang.shop("Purchase order document", "采购订单文件")
            case .application: return lang.shop("Payment application", "付款申请")
            case .proof: return lang.shop("Payment proof", "付款凭证")
            case .receipt: return lang.shop("Expense receipt", "费用收据")
            }
        }
    }
    enum Mode: String, Decodable { case attach = "ATTACH", stage = "STAGE" }
    let label: String
    let target: Target
    let mode: Mode
    let expiresAt: String
    let uploadCount, remaining: Int
}

struct PhoneUploadLink {
    let origin: URL
    private let token: String

    init?(_ raw: String, configured: URL) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let base = URLComponents(url: configured, resolvingAgainstBaseURL: false),
              base.scheme?.lowercased() == "https", base.user == nil, base.password == nil,
              let host = base.host, !host.isEmpty, base.query == nil, base.fragment == nil,
              ["", "/"].contains(base.percentEncodedPath),
              let link = URLComponents(string: text), link.scheme?.lowercased() == "https",
              link.host?.lowercased() == host.lowercased(), (link.port ?? 443) == (base.port ?? 443),
              link.user == nil, link.password == nil, link.query == nil,
              link.percentEncodedPath == "/m/upload",
              let fragment = link.percentEncodedFragment, fragment.utf8.count == 43,
              fragment.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                  (97...122).contains($0) || $0 == 45 || $0 == 95 }) else { return nil }
        origin = configured
        token = fragment
    }

    enum Action: String { case session, files, done }

    func request(_ action: Action, language: String) -> URLRequest {
        let url = origin.appendingPathComponent("api/phone-upload").appendingPathComponent(action.rawValue)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = action == .session ? "GET" : "POST"
        request.setValue(token, forHTTPHeaderField: "X-Upload-Token")
        request.setValue(language, forHTTPHeaderField: "Accept-Language")
        request.httpShouldHandleCookies = false
        return request
    }
}

final class PhoneUploadTransport: NSObject, URLSessionTaskDelegate {
    // This client deliberately has no reference to staff login or session tokens.
    static let byteLimit = min(UploadFilePreparation.maximumBytes, 20 * 1024 * 1024)
    private static let configuration: URLSessionConfiguration = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        return config
    }()
    private let link: PhoneUploadLink
    private let language: String
    private let session: URLSession

    init(link: PhoneUploadLink, language: String) {
        self.link = link
        self.language = language
        self.session = URLSession(configuration: Self.configuration)
    }

    deinit { session.invalidateAndCancel() }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func cancel() { session.invalidateAndCancel() }

    enum Failure: Error { case invalid, rejected, oversized, unexpected, throttled }

    private func send<T: Decodable>(_ request: URLRequest) async throws -> T {
        guard link.origin == Server.baseURL else { throw Failure.invalid }
        let (data, response) = try await session.data(for: request, delegate: self)
        guard let http = response as? HTTPURLResponse, response.url == request.url else { throw Failure.unexpected }
        switch http.statusCode {
        case 200..<300: return try JSONDecoder().decode(T.self, from: data)
        case 401, 403, 404, 410: throw Failure.invalid
        case 413: throw Failure.oversized
        case 429: throw Failure.throttled
        case 400..<500: throw Failure.rejected
        default: throw Failure.unexpected
        }
    }

    func describe() async throws -> PhoneUploadSession {
        try await send(link.request(.session, language: language))
    }

    struct Receipt: Decodable { let filename: String; let staged: Bool }

    func upload(_ file: DocumentUploadDraft, target: PhoneUploadSession.Target) async throws -> Receipt {
        let boundary = UUID().uuidString
        var request = link.request(.files, language: language)
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = try Self.multipart(file, target: target, boundary: boundary)
        return try await send(request)
    }

    static func multipart(_ file: DocumentUploadDraft, target: PhoneUploadSession.Target, boundary: String) throws -> Data {
        let filename = (file.filename as NSString).lastPathComponent
        let ext = (filename as NSString).pathExtension.lowercased()
        guard let type = UTType(filenameExtension: ext), target.types.contains(type),
              let mime = type.preferredMIMEType, !filename.contains("\""), !filename.contains("\\"),
              filename.rangeOfCharacter(from: .controlCharacters) == nil else { throw Failure.rejected }
        let info = try file.url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard info.isRegularFile == true, let size = info.fileSize, size > 0 else { throw Failure.rejected }
        guard size <= byteLimit else { throw Failure.oversized }
        let input = try FileHandle(forReadingFrom: file.url)
        defer { try? input.close() }
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\nContent-Type: \(mime)\r\n\r\n".utf8)
        var read = 0
        while let chunk = try input.read(upToCount: 65536), !chunk.isEmpty {
            try Task.checkCancellation()
            read += chunk.count
            guard read <= byteLimit else { throw Failure.oversized }
            body.append(chunk)
        }
        guard read == size else { throw Failure.rejected }
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return body
    }

    func finish() async throws {
        struct Done: Decodable { let ok: Bool }
        let result: Done = try await send(link.request(.done, language: language))
        guard result.ok else { throw Failure.unexpected }
    }
}

private struct PhoneQRScanner: UIViewControllerRepresentable {
    let receive: (String?) -> Void
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var receive: ((String?) -> Void)?
        init(_ receive: @escaping (String?) -> Void) { self.receive = receive }
        func dataScanner(_ scanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in addedItems {
                if case .barcode(let code) = item, let value = code.payloadStringValue {
                    scanner.stopScanning()
                    receive?(value)
                    receive = nil
                    break
                }
            }
        }
        func dataScanner(_ scanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            receive?(nil)
            receive = nil
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(receive) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        DispatchQueue.main.async {
            do { try scanner.startScanning() } catch { receive(nil) }
        }
        return scanner
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}
    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        coordinator.receive = nil
        controller.stopScanning()
    }
}

struct PhoneUploadView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var lang: I18nStore
    @Environment(\.scenePhase) private var phase
    @State private var transport: PhoneUploadTransport?
    @State private var session: PhoneUploadSession?
    @State private var activeID = UUID()
    @State private var busy = false
    @State private var scanning = false
    @State private var preparing = false
    @State private var confirmed = false
    @State private var draft: DocumentUploadDraft?
    @State private var results: [ResultRow] = []
    @State private var error: String?
    @State private var finished = false
    @State private var refreshNeeded = false
    private struct ResultRow: Identifiable {
        let id = UUID()
        let name, status: String
        let success: Bool
    }

    var body: some View {
        Form {
            if let error { InlineErrorText(message: error) }
            if finished {
                Label(lang.shop("Upload session finished", "上传已完成"), systemImage: "checkmark.circle")
                Button(lang.shop("Scan another code", "扫描其他二维码")) { reset() }
            } else if let session {
                record(session)
            } else if !busy {
                Section {
                    Button { Task { await showScanner() } } label: {
                        Label(lang.shop("Scan QR code", "扫描二维码"), systemImage: "qrcode.viewfinder")
                    }
                    PasteButton(payloadType: String.self) { values in
                        if let raw = values.first { open(raw) }
                    }
                } footer: {
                    Text(lang.shop("Scan the code on the desktop uploader or paste its link for \(Server.baseURL.host ?? "").",
                                   "扫描电脑上传窗口中的二维码，或粘贴 \(Server.baseURL.host ?? "") 的上传链接。"))
                }
            }
            if busy { ProgressView() }
            if !results.isEmpty {
                Section(lang.shop("Files", "文件")) {
                    ForEach(results) { item in
                        VStack(alignment: .leading) {
                            Label(item.name, systemImage: item.success ? "checkmark.circle" : "exclamationmark.triangle")
                            Text(item.status).font(.footnote).foregroundStyle(item.success ? Theme.success : Theme.danger)
                        }
                    }
                }
            }
        }
        .disabled(busy)
        .navigationTitle(lang.shop("Upload from phone", "手机上传"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $scanning) {
            NavigationStack {
                PhoneQRScanner { value in
                    scanning = false
                    if let value { open(value) } else { cameraError() }
                }
                .navigationTitle(lang.shop("Scan upload code", "扫描上传二维码"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(lang.t("common.cancel")) { scanning = false }
                    }
                }
            }
        }
        .onChange(of: auth.sessionRevision) { _, _ in reset() }
        .onChange(of: phase) { _, value in
            if value == .active, let session, !valid(session) { expire() }
        }
        .task(id: session?.expiresAt) {
            guard let value = session, let deadline = AppFormat.date(value.expiresAt) else { return }
            do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) } catch { return }
            if !Task.isCancelled { expire() }
        }
        // A full-screen camera temporarily hides this form. SwiftUI releases
        // the in-memory transport on pop, and explicit disconnect invalidates it.
        .navigationBarBackButtonHidden(busy || preparing)
    }

    @ViewBuilder private func record(_ info: PhoneUploadSession) -> some View {
        Section(info.target.title(lang)) {
            Text(info.label).font(.headline)
            Text(info.mode == .stage ? lang.shop("Files are staged for the desktop form.", "文件暂存，需在电脑端提交。")
                 : lang.shop("Files attach directly to this record.", "文件会直接附加到这条记录。"))
            LabeledContent(lang.shop("Expires", "到期"), value: AppFormat.dateTime(info.expiresAt))
            LabeledContent(lang.shop("Uploads left", "剩余上传次数"), value: String(info.remaining))
            if !confirmed {
                Button(lang.shop("Confirm this record", "确认此记录")) { confirmed = true }
            }
        }
        if confirmed {
            Section {
                if refreshNeeded {
                    Button(lang.shop("Refresh upload limit", "刷新剩余次数")) { Task { await refresh() } }
                } else if info.remaining <= 0 {
                    Text(lang.shop("Upload limit reached", "上传次数已用完"))
                } else if let draft {
                    Text(draft.filename)
                    Button(lang.shop("Upload file", "上传文件")) { Task { await upload(draft) } }
                    Button(lang.t("documentUpload.discard"), role: .destructive) { self.draft = nil }
                } else {
                    DocumentUploadSourcePicker(
                        disabled: busy, preparing: $preparing,
                        onPrepared: { draft = $0; error = nil },
                        onError: { error = $0 },
                        titleKey: lang.shop("Choose document or take photo", "选择文件或拍照"),
                        filenamePrefix: "Document", allowedContentTypes: info.target.types
                    )
                }
            } footer: {
                Text(info.target.types.compactMap(\.preferredFilenameExtension).joined(separator: ", ").uppercased() + " · 20 MB")
            }
            Button(lang.shop("Finish upload", "结束上传")) { Task { await finish() } }
                .disabled(preparing || draft != nil)
        }
        Button(lang.shop("Disconnect", "断开连接"), role: .cancel) { reset() }.disabled(preparing)
    }

    private func cameraError() {
        error = lang.shop("Camera unavailable. Allow camera access or paste the upload link.",
                          "相机不可用。请允许使用相机或粘贴上传链接。")
    }

    @MainActor private func showScanner() async {
        guard DataScannerViewController.isSupported, await AVCaptureDevice.requestAccess(for: .video),
              DataScannerViewController.isAvailable else { cameraError(); return }
        error = nil
        scanning = true
    }

    private func valid(_ info: PhoneUploadSession) -> Bool {
        (AppFormat.date(info.expiresAt) ?? .distantPast) > Date()
    }

    private func expire() {
        reset(keepResults: true)
        error = lang.shop("Link expired or invalid. Request a new QR code.", "链接已失效，请重新生成二维码。")
    }

    private func reset(keepResults: Bool = false) {
        activeID = UUID()
        transport?.cancel()
        transport = nil
        session = nil
        draft = nil
        error = nil
        confirmed = false
        finished = false
        busy = false
        preparing = false
        refreshNeeded = false
        if !keepResults { results = [] }
    }

    private func open(_ text: String) {
        guard !busy, session == nil else { return }
        reset()
        guard let link = PhoneUploadLink(text, configured: Server.baseURL) else { expire(); return }
        transport = PhoneUploadTransport(link: link, language: lang.language == .zh ? "zh-CN" : "en-US")
        Task { await refresh() }
    }

    @MainActor private func refresh() async {
        guard let transport, !busy else { return }
        let id = activeID
        busy = true
        defer { if activeID == id { busy = false } }
        do {
            let response = try await transport.describe()
            guard activeID == id, !Task.isCancelled else { return }
            guard valid(response) else { expire(); return }
            session = response
            error = nil
            refreshNeeded = false
        } catch {
            guard activeID == id else { return }
            if error as? PhoneUploadTransport.Failure == .invalid { expire(); return }
            refreshNeeded = true
            self.error = message(error)
            if session == nil { transport.cancel(); self.transport = nil }
        }
    }

    @MainActor private func upload(_ file: DocumentUploadDraft) async {
        guard let transport, let session, confirmed, !busy, valid(session), !refreshNeeded,
              session.remaining > 0, file.id == draft?.id else { return }
        let id = activeID
        busy = true
        do {
            let receipt = try await transport.upload(file, target: session.target)
            guard activeID == id else { return }
            let status = receipt.staged ? lang.shop("Staged for desktop", "已暂存，待电脑端提交") : lang.shop("Attached", "已附加")
            results.append(.init(name: receipt.filename, status: status, success: true))
        } catch {
            guard activeID == id else { return }
            results.append(.init(name: file.filename, status: message(error), success: false))
        }
        draft = nil
        busy = false
        await refresh()
    }

    @MainActor private func finish() async {
        guard let transport, !busy, confirmed, draft == nil else { return }
        let id = activeID
        busy = true
        defer { if activeID == id { busy = false } }
        do {
            try await transport.finish()
            guard activeID == id else { return }
            reset(keepResults: true)
            finished = true
        } catch {
            guard activeID == id else { return }
            if error as? PhoneUploadTransport.Failure == .invalid { expire() }
            else { self.error = message(error) }
        }
    }

    private func message(_ error: Error) -> String {
        switch error as? PhoneUploadTransport.Failure {
        case .oversized: return lang.shop("The file exceeds the upload limit.", "文件超过上传上限。")
        case .rejected: return lang.shop("The file or request was rejected.", "文件或请求被拒绝。")
        case .invalid: return lang.shop("This link has expired.", "链接已失效。")
        case .throttled: return lang.shop("Too many requests. Try again shortly.", "操作过于频繁，请稍后重试。")
        default: return lang.shop("Unable to confirm. Check the desktop before retrying.", "未能确认。重试前请先检查电脑端。")
        }
    }
}
