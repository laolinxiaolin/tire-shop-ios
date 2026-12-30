import SwiftUI

struct CommissionFilter: Equatable {
    let period: SalesDateWindow
    let status: CommissionStatus?
}

enum WorkbookRecords: Equatable {
    case customers, containers, suppliers
    case containerRegister(ContainerRegisterFilter)

    var rawValue: String {
        switch self {
        case .customers: return "customers"
        case .containers, .containerRegister: return "containers"
        case .suppliers: return "suppliers"
        }
    }
}

enum WorkbookExport: Equatable {
    case records(WorkbookRecords, ids: Set<String>?)
    case receivables, payables, trialBalance
    case cashBalances(CashBalanceFilter)
    static let cashAccounts = Self.cashBalances(CashBalanceFilter(""))
    case eod(String)
    case commissions(CommissionFilter)

    var filename: String {
        switch self {
        case let .records(kind, _): return "\(kind.rawValue).xlsx"
        case .receivables: return "receivables.xlsx"
        case .payables: return "payables.xlsx"
        case .trialBalance: return "trial-balance.xlsx"
        case .cashBalances: return "cash-accounts.xlsx"
        case let .eod(day): return "eod-report-\(day).xlsx"
        case let .commissions(filter): return "commissions-\(filter.period.from)_\(filter.period.to).xlsx"
        }
    }

    var titleKey: String {
        switch self {
        case .records: "workbook.records"
        case .receivables: "workbook.receivables"
        case .payables: "workbook.payables"
        case .trialBalance: "workbook.trialBalance"
        case .cashBalances: "workbook.cashAccounts"
        case .eod: "workbook.eod"
        case .commissions: "workbook.commissions"
        }
    }

    @MainActor
    func isAllowed(_ auth: AuthStore) -> Bool {
        guard auth.user != nil, auth.user?.isDemo != true else { return false }
        switch self {
        case .records(.customers, _): return auth.has("customers.view") && auth.canExportRecords
        case .records: return auth.has("purchasing.view")
        case .receivables: return auth.has("receivables.view") && auth.canExportRecords
        case .payables: return auth.has("payables.view")
        case .trialBalance, .cashBalances: return auth.has("accounting.view") && auth.canExportLedger
        case .eod: return DestinationRegistry.isVisible("eod", auth: auth) && auth.canExportLedger
        case .commissions: return DestinationRegistry.isVisible("commissions", auth: auth)
        }
    }
}

struct ExportRow: Identifiable {
    let id: String
    let title: String
    let subtitle: String?
}

extension View {
    func workbookExport(_ report: WorkbookExport, enabled: Bool = true) -> some View {
        modifier(WorkbookExportModifier(report: report, enabled: enabled))
    }

    func recordWorkbookExport(_ kind: WorkbookRecords, rows: @autoclosure @escaping () -> [ExportRow]) -> some View {
        modifier(RecordExportModifier(kind: kind, rows: rows))
    }
}

private struct RecordExportModifier: ViewModifier {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    let kind: WorkbookRecords
    let rows: () -> [ExportRow]
    @State private var selection: ExportSelection?

    private struct ExportSelection: Identifiable {
        let id = UUID()
        let rows: [ExportRow]
    }

    func body(content: Content) -> some View {
        let allowed = WorkbookExport.records(kind, ids: nil).isAllowed(auth)
        content
            .toolbar {
                if allowed {
                    ToolbarItem(placement: .secondaryAction) {
                        Button {
                            selection = ExportSelection(rows: rows())
                        } label: {
                            Label(i18n.t("workbook.records"), systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
            .sheet(item: $selection) { snapshot in
                RecordExportSheet(kind: kind, rows: snapshot.rows)
            }
            .onChange(of: AppSessionIdentity(auth)) { selection = nil }
            .onChange(of: allowed) { selection = nil }
            .onChange(of: kind) { selection = nil }
    }
}

private struct RecordExportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var i18n: I18nStore
    let kind: WorkbookRecords
    let rows: [ExportRow]
    @State private var selected = Set<String>()
    @State private var allRecords = false

    var body: some View {
        let report = WorkbookExport.records(kind, ids: allRecords ? nil : selected)
        NavigationStack {
            List {
                Section {
                    if case .containerRegister = kind {
                        Toggle(i18n.plan("All matching containers", "全部匹配货柜"), isOn: $allRecords)
                    } else {
                        Toggle(i18n.t("workbook.all"), isOn: $allRecords)
                    }
                } footer: {
                    if case .containerRegister = kind, allRecords {
                        Text(i18n.plan("Includes every page with the current filters and sort order.",
                                       "按当前筛选和排序导出所有页面。"))
                    } else {
                        Text(i18n.t(allRecords ? "workbook.allHint" : "workbook.loadedHint"))
                    }
                }
                if !allRecords {
                    Section {
                        if !rows.isEmpty {
                            Button(i18n.t(selected.count == rows.count ? "common.clear" : "workbook.selectLoaded")) {
                                selected = selected.count == rows.count ? [] : Set(rows.map(\.id))
                            }
                        }
                        ForEach(rows) { row in
                            Button {
                                if !selected.insert(row.id).inserted { selected.remove(row.id) }
                            } label: {
                                HStack(spacing: Theme.Space.md) {
                                    Image(systemName: selected.contains(row.id) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(Theme.primary)
                                        .accessibilityHidden(true)
                                    VStack(alignment: .leading) {
                                        Text(row.title).fontWeight(.medium)
                                        if let subtitle = row.subtitle?.nilIfBlank {
                                            Text(subtitle).font(.caption).foregroundStyle(Theme.muted)
                                        }
                                    }
                                }
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected.contains(row.id) ? .isSelected : [])
                        }
                    } header: {
                        Text(i18n.t("salesList.totalSelected", ["n": selected.count]))
                    }
                }
            }
            .navigationTitle(i18n.t("workbook.records"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(i18n.t("common.done")) { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !selected.isEmpty && report.path == nil {
                    Text(i18n.t("workbook.smallerSelection"))
                        .font(.footnote)
                        .foregroundStyle(Theme.danger)
                        .padding()
                        .frame(maxWidth: .infinity)
                        .background(.bar)
                }
            }
            .workbookExport(report)
        }
    }
}

private struct WorkbookExportModifier: ViewModifier {
    @Environment(\.ledgerFilter) private var ledger
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    let report: WorkbookExport
    let enabled: Bool
    @State private var preview: PreviewFile?
    @State private var request: UUID?
    @State private var errorMessage: String?

    func body(content: Content) -> some View {
        let allowed = report.isAllowed(auth)
        content
            .toolbar {
                if allowed {
                    ToolbarItem(placement: .primaryAction) {
                        if request != nil {
                            ProgressView().accessibilityLabel(i18n.t("common.exporting"))
                        } else if case .records = report {
                            Button(i18n.t("common.export")) { request = UUID() }
                                .disabled(!enabled || report.path == nil)
                        } else {
                            Menu {
                                Button(i18n.t(report.titleKey)) { request = UUID() }
                            } label: {
                                Label(i18n.t(report.titleKey), systemImage: "square.and.arrow.up")
                            }
                            .disabled(!enabled || report.path == nil)
                        }
                    }
                }
            }
            .task(id: request) {
                guard let request else { return }
                await download(request)
            }
            .sheet(item: $preview) { file in QuickLookSheet(url: file.url) }
            .alert(i18n.t("inventory.exportFailed"), isPresented: Binding(
                get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
            )) {
                Button(i18n.t("common.retry")) { request = UUID() }
                    .disabled(!enabled || !allowed)
                Button(i18n.t("common.cancel"), role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
            .onChange(of: report) { reset() }
            .onChange(of: allowed) { reset() }
            .onChange(of: enabled) { if !enabled { reset() } }
            .onChange(of: AppSessionIdentity(auth)) { reset() }
    }

    private func reset() {
        request = nil
        preview = nil
        errorMessage = nil
    }

    @MainActor
    private func download(_ id: UUID) async {
        defer { if request == id { request = nil } }
        guard let path = ledger.exportPath(report), enabled, report.isAllowed(auth), request == id else { return }
        let session = AppSessionIdentity(auth)
        do {
            let url = try await APIClient.shared.download(path, fileName: report.filename, preserveFileName: true)
            let file = PreviewFile(url: url)
            guard !Task.isCancelled, request == id, session.isCurrent(auth), report.isAllowed(auth) else { return }
            preview = file
        } catch {
            guard !Task.isCancelled, request == id, session.isCurrent(auth), report.isAllowed(auth),
                  !(error is CancellationError), (error as? URLError)?.code != .cancelled else { return }
            errorMessage = error.localizedDescription
        }
    }
}
