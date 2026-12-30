import SwiftUI

enum AccountingDocumentSource: Equatable {
    case vendor(String)
    case payment(String)
    case customer(String)

    struct File: Decodable, Identifiable {
        let id, filename: String
        let containerId, applicationId, reference: String?
    }

    struct Listing: Decodable {
        let files: [File]
        let restricted: Bool

        init(from decoder: Decoder) throws {
            if var list = try? decoder.unkeyedContainer() {
                var entries = [File]()
                while !list.isAtEnd { entries.append(try list.decode(File.self)) }
                files = entries
                restricted = false
            } else {
                let keyed = try decoder.container(keyedBy: Keys.self)
                files = try keyed.decode([File].self, forKey: .files)
                restricted = try keyed.decode(Bool.self, forKey: .restricted)
            }
        }

        private enum Keys: CodingKey { case files, restricted }
    }

    var route: (path: String, segments: [String]) {
        switch self {
        case .customer(let id): return ("/customers", [id, "documents"])
        case .vendor(let key): return ("/payables", [key, "attachments"])
        case .payment(let id): return ("/payables/payments", [id, "attachments"])
        }
    }

    func download(_ file: File) -> (path: String, segments: [String]) {
        if let id = file.containerId { return ("/containers", [id, "attachments", file.id, "download"]) }
        if let id = file.applicationId { return ("/payment-applications", [id, "attachments", file.id]) }
        return (route.path, route.segments + [file.id])
    }

    @MainActor func canRead(_ auth: AuthStore) -> Bool {
        guard auth.user != nil, auth.user?.isDemo != true else { return false }
        switch self {
        case .customer: return auth.has("receivables.view") && auth.has("customers.view")
        case .vendor: return auth.has("payables.view") && auth.has("purchasing.view")
        case .payment: return auth.has("payables.view")
        }
    }
}

struct AccountingDocuments: View {
    let source: AccountingDocumentSource
    let title: String
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var lang: I18nStore
    @Environment(\.dismiss) private var dismiss
    @State private var result: AccountingDocumentSource.Listing?
    @State private var restricted = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if restricted || !source.canRead(auth) {
                    restrictedMessage(false)
                } else if let result {
                    if result.restricted { restrictedMessage(!result.files.isEmpty) }
                    if result.files.isEmpty && !result.restricted {
                        Text(lang.accounting("No documents attached.", "暂无附件。"))
                    }
                    ForEach(result.files) { file in
                        let destination = source.download(file)
                        VStack(alignment: .leading, spacing: 5) {
                            AccountingDownload(title: file.filename, path: destination.path, name: file.filename, pathSegments: destination.segments)
                            if let reference = file.reference { Text(reference).foregroundStyle(.secondary).font(.caption) }
                        }
                    }
                } else if let error {
                    Text(error).foregroundStyle(.red)
                    Button(lang.accounting("Retry", "重试")) { Task { await load() } }
                } else {
                    ProgressView()
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(lang.accounting("Done", "完成")) { dismiss() } } }
        }
        .task(id: auth.sessionRevision) { await load() }
    }

    private func restrictedMessage(_ partial: Bool) -> some View {
        Text(partial ? lang.accounting("Some documents require additional access.", "部分附件需要额外权限。")
             : lang.accounting("You don’t have access to these documents.", "你没有查看这些附件的权限。"))
            .foregroundStyle(.secondary)
    }

    @MainActor private func load() async {
        result = nil
        restricted = false
        error = nil
        guard source.canRead(auth) else { return }
        let request = AppSessionIdentity(auth)
        do {
            let records: AccountingDocumentSource.Listing = try await APIClient.shared.request(
                source.route.path, pathSegments: source.route.segments, cachePolicy: .reloadIgnoringLocalCacheData
            )
            guard request.isCurrent(auth), source.canRead(auth) else { return }
            result = records
        } catch {
            guard request.isCurrent(auth) else { return }
            if (error as? APIError)?.status == 403 {
                restricted = true
            } else if case .customer = source, (error as? APIError)?.status == 404 {
                restricted = true
            } else {
                self.error = error.localizedDescription
            }
        }
    }
}

struct AccountingEmailDocuments: Decodable {
    let documents: [PaymentApplicationEmailDocument]
    let truncated: Bool
}
