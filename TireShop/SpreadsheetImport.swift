import SwiftUI
import UniformTypeIdentifiers

enum SpreadsheetKind: String, CaseIterable {
    case customers, suppliers, inventory
    var base: String { self == .inventory ? "/inventory/skus" : "/\(rawValue)" }
    var path: String { base + "/import" }
    var template: String { path + "/template" }
    var titleKey: String { "nav.\(rawValue)" }

    @MainActor func canImport(_ auth: AuthStore) -> Bool {
        guard auth.user?.isDemo != true else { return false }
        switch self {
        case .customers: return !auth.isLocal && auth.has("customers.manage") && auth.has("customers.view")
        case .suppliers: return auth.has("purchasing.manage") && auth.has("purchasing.view")
        case .inventory: return auth.has("inventory.manage") && auth.has("pricing.manage") && auth.has("inventory.view")
        }
    }
}

struct SpreadsheetImportResult: Decodable {
    struct Issue: Decodable { let row: Int; let message: String }
    let total, created, updated, errorCount: Int
    let errors: [Issue]
}

extension View {
    func spreadsheetImport(_ kind: SpreadsheetKind, enabled: Bool = true, reload: @escaping () async -> Void) -> some View {
        modifier(ImportAction(kind: kind, enabled: enabled, reload: reload))
    }
}

private struct ImportAction: ViewModifier {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    let kind: SpreadsheetKind
    let enabled: Bool
    let reload: () async -> Void
    @State private var open = false

    func body(content: Content) -> some View {
        content
            .toolbar {
                if enabled && kind.canImport(auth) {
                    ToolbarItem(placement: .secondaryAction) {
                        Button { open = true } label: { Label(i18n.t("sheet.import"), systemImage: "square.and.arrow.down") }
                    }
                }
            }
            .sheet(isPresented: $open) {
                NavigationStack { SpreadsheetImportView(kind: kind, reload: reload) }
            }
    }
}

private struct TemplateFile: Identifiable {
    let url: URL
    var id: URL { url }
}

private struct SpreadsheetImportView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss
    let kind: SpreadsheetKind
    let reload: () async -> Void
    @State private var choose = false
    @State private var template: TemplateFile?
    @State private var pending: URL?
    @State private var confirm = false
    @State private var busy = false
    @State private var result: SpreadsheetImportResult?
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                Button { Task { await downloadTemplate() } } label: {
                    Label(i18n.t("sheet.template"), systemImage: "tablecells")
                }
                Button { choose = true } label: {
                    Label(i18n.t("sheet.choose"), systemImage: "doc.badge.plus")
                }
                if busy { ProgressView() }
                if let error { Text(error).foregroundStyle(Theme.danger) }
            } header: {
                Text(i18n.t(kind.titleKey))
            } footer: {
                Text(i18n.t("sheet.importHelp"))
            }
            if let result {
                Section {
                    LabeledContent(i18n.t("sheet.total"), value: String(result.total))
                    LabeledContent(i18n.t("sheet.created"), value: String(result.created))
                    LabeledContent(i18n.t("sheet.updated"), value: String(result.updated))
                    LabeledContent(i18n.t("sheet.errors"), value: String(result.errorCount))
                }
                if !result.errors.isEmpty {
                    Section(i18n.t("sheet.errors")) {
                        ForEach(Array(result.errors.enumerated()), id: \.offset) { _, issue in
                            Text("#\(issue.row) · \(issue.message)").textSelection(.enabled)
                        }
                    }
                }
            }
        }
        .disabled(busy || !kind.canImport(auth))
        .interactiveDismissDisabled(busy)
        .navigationTitle(i18n.t("sheet.import"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(i18n.t("common.done")) { dismiss() }.disabled(busy)
            }
        }
        .fileImporter(isPresented: $choose, allowedContentTypes: [UTType(filenameExtension: "xlsx") ?? .spreadsheet]) { selection in
            switch selection {
            case .success(let url): pending = url; confirm = true
            case .failure(let issue): error = issue.localizedDescription
            }
        }
        .sheet(item: $template) { QuickLookSheet(url: $0.url) }
        .confirmationDialog(i18n.t("sheet.confirm"), isPresented: $confirm, titleVisibility: .visible, presenting: pending) { file in
            Button(i18n.t("sheet.import")) { Task { await upload(file) } }
            Button(i18n.t("common.cancel"), role: .cancel) { pending = nil }
        } message: { file in Text(file.lastPathComponent + " · " + i18n.t(kind.titleKey)) }
    }

    private func downloadTemplate() async {
        guard !busy, kind.canImport(auth) else { return }
        let session = AppSessionIdentity(auth)
        busy = true; error = nil
        defer { busy = false }
        do {
            let url = try await APIClient.shared.download(kind.template, fileName: "\(kind.rawValue)-template.xlsx")
            guard session.isCurrent(auth) else { return }
            template = TemplateFile(url: url)
        } catch { if session.isCurrent(auth) { self.error = error.localizedDescription } }
    }

    private func upload(_ url: URL) async {
        guard !busy, kind.canImport(auth) else { return }
        let session = AppSessionIdentity(auth)
        busy = true; error = nil; result = nil
        defer { busy = false; pending = nil }
        guard url.pathExtension.lowercased() == "xlsx" else { error = i18n.t("sheet.choose"); return }
        do {
            let copy = try await UploadFilePreparation.copySecurityScopedFile(url, prefix: "spreadsheet")
            defer { try? FileManager.default.removeItem(at: copy) }
            guard session.isCurrent(auth), kind.canImport(auth) else { return }
            let output: SpreadsheetImportResult = try await APIClient.shared.uploadMultipart(
                kind.path, fileURL: copy, fileName: "import.xlsx",
                mimeType: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet")
            guard session.isCurrent(auth) else { return }
            result = output
            await reload()
        } catch { if session.isCurrent(auth) { self.error = error.localizedDescription } }
    }
}
