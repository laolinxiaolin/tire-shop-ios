import PhotosUI
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

private enum CustomerDetailTab: String, CaseIterable, Identifiable {
    case profile
    case account
    case sales
    case relationship

    var id: String { rawValue }

    var title: String {
        switch self {
        case .profile: return "Profile"
        case .account: return "Account"
        case .sales: return "Sales"
        case .relationship: return "Relationship"
        }
    }
}

private enum CustomerDocumentKinds {
    static let all: [(CustomerDocumentKind, String)] = [
        ("ST5_EXEMPTION", "ST5 exemption"),
        ("RESALE_CERT", "Resale certificate"),
        ("OTHER", "Document")
    ]

    static func label(_ value: CustomerDocumentKind) -> String {
        all.first { $0.0 == value }?.1 ?? value.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

enum CustomerCrmLabels {
    static let interactionTypes: [(InteractionType, String)] = [
        ("CALL", "Call"),
        ("VISIT", "Visit"),
        ("EMAIL", "Email"),
        ("NOTE", "Note"),
        ("OTHER", "Other")
    ]

    static func interaction(_ value: InteractionType) -> String {
        interactionTypes.first { $0.0 == value }?.1 ?? value.replacingOccurrences(of: "_", with: " ").capitalized
    }

    static func status(_ value: FollowUpStatus) -> String {
        value.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

private struct CustomerPaymentContext: Identifiable {
    let invoice: CustomerAccount.OpenInvoice
    let customerId: String

    var id: String { invoice.id }
}

private struct CustomerDocumentPreview: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

private struct CustomerDocumentDeleteTarget: Identifiable {
    let document: CustomerDocument
    var id: String { document.id }
}

private struct CustomerPasswordResetTarget: Identifiable {
    let user: CustomerUser
    var id: String { user.id }
}

struct CustomerDetailNativeView: View {
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var textSize

    let id: String
    let fallbackName: String

    @State private var tab: CustomerDetailTab = .profile
    @State private var customer: Customer?
    @State private var account: CustomerAccount?
    @State private var storeCreditBalance: Double?
    @State private var storefrontUsers: [CustomerUser] = []
    @State private var priceTiers: [PriceTier] = []
    @State private var salespersonOptions: [CustomerSalesperson] = []
    @State private var relationship: RelationshipSummary?
    @State private var interactions: [CustomerInteraction] = []
    @State private var followUpFilter = CustomerFollowUpFilter.open
    @StateObject private var followUpPages = PagedListStore<CustomerFollowUp, CustomerFollowUpQuery> { query, page, size in
        try await CrmAPI().followUps(status: query.filter.status, overdue: query.filter.overdueOnly,
                                     customerId: query.customerId, page: page, pageSize: size)
    }
    @State private var editingRecord: CustomerRelationshipRecord?
    @State private var interactionToDelete: CustomerInteraction?
    @State private var relationshipProblem: String?
    @State private var relationshipRequest = UUID()
    @State private var assignableUsers: [AssignableUser] = []

    @State private var loading = false
    @State private var errorMessage: String?
    @State private var statusMessage: String?
    @State private var hasAppeared = false

    @State private var editingProfile = false
    @State private var documentPreview: CustomerDocumentPreview?
    @State private var deleteDocumentTarget: CustomerDocumentDeleteTarget?
    @State private var choosingDocumentSource = false
    @State private var importingDocument = false
    @State private var selectingDocumentPhoto = false
    @State private var documentPhotoSelection: PhotosPickerItem?
    @State private var capturingDocumentPhoto = false
    @State private var uploadKind: CustomerDocumentKind = "ST5_EXEMPTION"
    @State private var uploadingDocument = false
    @State private var deletingCustomer = false
    @State private var deleteCustomerPending = false

    @State private var tags: [String] = []
    @State private var newTag = ""
    @State private var savingTags = false

    @State private var taxExempt = false
    @State private var taxNumber = ""
    @State private var taxExpires = ""
    @State private var savingTax = false

    @State private var accountEnabled = false
    @State private var creditLimit = ""
    @State private var savingAccount = false
    @State private var selectedPriceLevel: PriceLevel?
    @State private var savingPriceLevel = false
    @State private var selectedTier = ""
    @State private var savingTier = false
    @State private var selectedSalesperson = ""
    @State private var savingSalesperson = false
    @State private var paymentContext: CustomerPaymentContext?

    @State private var newUserEmail = ""
    @State private var newUserPassword = ""
    @State private var creatingUser = false
    @State private var passwordResetTarget: CustomerPasswordResetTarget?

    @State private var interactionType: InteractionType = "CALL"
    @State private var interactionSummary = ""
    @State private var interactionBody = ""
    @State private var savingInteraction = false
    @State private var deletingInteractionId: String?
    @State private var emailing = false

    @State private var followUpTitle = ""
    @State private var followUpDueAt = Date().addingTimeInterval(86_400)
    @State private var followUpNote = ""
    @State private var followUpAssignee = ""
    @State private var savingFollowUp = false
    @State private var busyFollowUpId: String?

    private var canManageCustomers: Bool {
        guard auth.has("customers.manage") else { return false }
        if let reviewed = customer?.reviewedWarehouse { return reviewed == (auth.localWarehouseCode ?? "") }
        return !auth.isLocal
    }
    private var canManagePriceLevel: Bool { canManageCustomers && auth.has("customers.priceLevel.manage") }
    private var canDeleteCustomers: Bool { auth.has("customers.delete") }
    private var canCollectPayments: Bool { auth.has("payments.collect") }
    private var canViewEmployees: Bool {
        auth.has("employees.view") && (auth.user?.warehouseScope == nil || auth.has("customers.viewAll"))
    }
    private var canViewCrm: Bool { auth.has("crm.view") }
    private var canManageCrm: Bool { auth.has("crm.manage") }

    private var visibleTabs: [CustomerDetailTab] {
        CustomerDetailTab.allCases.filter { $0 != .relationship || canViewCrm }
    }

    var body: some View {
        Group {
            if loading && customer == nil {
                LoadingView(label: "Loading...")
            } else if let customer {
                VStack(spacing: 0) {
                    SectionTabs("View", selection: $tab, options: visibleTabs, label: \.title)
                        .padding(.horizontal, Theme.Space.lg)
                        .padding(.bottom, Theme.Space.sm)
                        .background(Theme.background)

                    tabContent(customer)
                        .refreshable { await load() }
                }
            } else if let errorMessage {
                RetryView(message: errorMessage) { Task { await load() } }
            } else {
                LoadingView(label: "Loading...")
            }
        }
        .navigationTitle(customer?.name ?? fallbackName)
        .toolbar {
            if auth.has("customers.analytics.view") {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink(value: AppRoute.customerAnalyticsDetail(customerId: id, query: .init())) {
                        Label(i18n.t("nav.customerAnalytics"), systemImage: "chart.bar.xaxis")
                    }
                }
            }
        }
        .task {
            if customer == nil { await load() }
        }
        .onAppear {
            if hasAppeared {
                Task { await loadAccount() }
            } else {
                hasAppeared = true
            }
        }
        .sheet(isPresented: $editingProfile) {
            if let customer {
                CustomerProfileEditorView(customer: customer) { updated in
                    applyCustomer(updated)
                    Task { await loadSupportingData(for: updated) }
                }
            }
        }
        .sheet(item: $documentPreview) { preview in
            QuickLookSheet(url: preview.url)
        }
        .sheet(item: $paymentContext) { context in
            PaymentSheetNativeView(invoiceId: context.invoice.id, balance: context.invoice.balance, customerId: context.customerId) {
                let session = AppSessionIdentity(auth)
                async let accountRequest = CustomersAPI().account(id: id)
                async let creditRequest = CustomersAPI().creditBalance(id: id)
                async let paymentsRequest = PaymentsAPI().invoicePayments(invoiceId: context.invoice.id)
                let (loadedAccount, loadedCredit, _) = try await (accountRequest, creditRequest, paymentsRequest)
                guard session.isCurrent(auth) else { throw CancellationError() }
                account = loadedAccount
                storeCreditBalance = loadedCredit.balance
            }
        }
        .sheet(item: $passwordResetTarget) { target in
            CustomerPasswordResetView(user: target.user) { password in
                _ = try await CustomersAPI().resetUserPassword(id: id, userId: target.user.id, password: password)
                await loadStorefrontUsers()
            }
        }
        .sheet(isPresented: $emailing) {
            if let customer {
                EmailComposeNativeView(customerId: customer.id, customerName: customer.name, customerCompany: customer.company) {
                    Task { await loadRelationshipData() }
                }
            }
        }
        .fileImporter(
            isPresented: $importingDocument,
            allowedContentTypes: [.pdf, .jpeg, .png, .heic, .heif],
            allowsMultipleSelection: false
        ) { result in
            Task { await handleDocumentImport(result) }
        }
        .photosPicker(
            isPresented: $selectingDocumentPhoto,
            selection: $documentPhotoSelection,
            matching: .images,
            preferredItemEncoding: .current
        )
        .onChange(of: documentPhotoSelection) { _, item in
            guard let item else { return }
            Task { await handleDocumentPhoto(item) }
        }
        .fullScreenCover(isPresented: $capturingDocumentPhoto) {
            CameraUploadPicker(
                temporaryPrefix: "customer-doc-camera",
                fallbackFilenamePrefix: "Customer document"
            ) { result in
                Task { await handleDocumentCameraCapture(result) }
            }
            .ignoresSafeArea()
        }
        .confirmationDialog(
            "Add customer document",
            isPresented: $choosingDocumentSource,
            titleVisibility: .visible
        ) {
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button {
                    capturingDocumentPhoto = true
                } label: {
                    Label("Take Photo", systemImage: "camera")
                }
            }

            Button {
                selectingDocumentPhoto = true
            } label: {
                Label("Choose from Photos", systemImage: "photo.on.rectangle")
            }

            Button {
                importingDocument = true
            } label: {
                Label("Browse Files", systemImage: "folder")
            }
        } message: {
            Text("Choose where to get the document.")
        }
        .alert("Delete document?", isPresented: Binding(
            get: { deleteDocumentTarget != nil },
            set: { if !$0 { deleteDocumentTarget = nil } }
        ), presenting: deleteDocumentTarget) { target in
            Button("Cancel", role: .cancel) { deleteDocumentTarget = nil }
            Button("Delete", role: .destructive) {
                Task { await deleteDocument(target) }
            }
        } message: { _ in
            Text("This removes the file from the customer profile.")
        }
        .alert("Delete customer?", isPresented: $deleteCustomerPending) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                Task { await deleteCustomer() }
            }
        } message: {
            Text("This permanently removes the customer and their documents. The server will refuse if the account has sales, orders or store-credit history.")
        }
    }

    @ViewBuilder
    private func tabContent(_ customer: Customer) -> some View {
        switch tab {
        case .profile:
            profileForm(customer)
        case .account:
            accountForm(customer)
        case .sales:
            salesForm(customer)
        case .relationship:
            relationshipForm(customer)
        }
    }

    private func profileForm(_ customer: Customer) -> some View {
        Form {
            messageSections

            Section {
                RowLine(title: customer.name, subtitle: customer.company, trailing: customer.taxExempt ? "Tax exempt" : nil)
                RowLine(title: "Phone", subtitle: AppFormat.phone(customer.phone).nilIfBlank ?? "-")
                RowLine(title: "Email", subtitle: customer.email ?? "-")
                RowLine(title: "Address", subtitle: customer.address ?? "-")
                if let address2 = customer.address2?.nilIfBlank {
                    RowLine(title: "Address 2", subtitle: address2)
                }
                if let city = customer.city?.nilIfBlank {
                    RowLine(title: "City", subtitle: city)
                }
                if let county = customer.county?.nilIfBlank {
                    RowLine(title: "County", subtitle: county)
                }
                if customer.postalCode?.nilIfBlank != nil || customer.state?.nilIfBlank != nil {
                    RowLine(
                        title: "ZIP / State",
                        subtitle: [customer.postalCode, customer.state].compactMap { $0?.nilIfBlank }.joined(separator: " - ")
                    )
                }
                if let notes = customer.notes?.nilIfBlank {
                    RowLine(title: "Notes", subtitle: notes)
                }
                if canManageCustomers {
                    Button {
                        editingProfile = true
                    } label: {
                        Label("Edit profile", systemImage: "square.and.pencil")
                    }
                }
            } header: {
                Text("Profile")
            } footer: {
                if let ref = customer.ref {
                    Text(ref)
                }
            }

            priceLevelSection(customer)
            if !auth.isLocal {
                tagsSection
                taxSection
                CustomerTaxRateCard(customer: customer, onChange: applyCustomer)
            }
            documentsSection(customer)

            if canManageCustomers && !auth.isLocal {
                storefrontSection(customer)
            }

            if canDeleteCustomers {
                Section("Danger Zone") {
                    Button(role: .destructive) {
                        deleteCustomerPending = true
                    } label: {
                        Label(deletingCustomer ? "Deleting..." : "Delete customer", systemImage: "trash")
                    }
                    .disabled(deletingCustomer)
                }
            }
        }
    }

    private var tagsSection: some View {
        Section("Tags") {
            if tags.isEmpty {
                Text("No tags yet.")
                    .foregroundStyle(Theme.muted)
            } else {
                ForEach(tags, id: \.self) { tag in
                    HStack {
                        Text(tag)
                        Spacer()
                        if canManageCustomers {
                            Button(role: .destructive) {
                                Task { await saveTags(tags.filter { $0 != tag }) }
                            } label: {
                                Image(systemName: "xmark.circle")
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Remove \(tag)")
                            .disabled(savingTags)
                        }
                    }
                }
            }

            if canManageCustomers {
                AdaptiveStack {
                    TextField("Add tag", text: $newTag)
                        .textInputAutocapitalization(.never)
                    Button {
                        let tag = newTag.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !tag.isEmpty else { return }
                        Task { await saveTags(Array(Set(tags + [tag])).sorted()) }
                    } label: {
                        Label("Add", systemImage: "plus")
                    }
                    .disabled(savingTags || newTag.nilIfBlank == nil)
                }
            }
        }
    }

    private var taxSection: some View {
        Section {
            Toggle("Tax exempt", isOn: $taxExempt)
                .disabled(!canManageCustomers || savingTax)

            if taxExempt {
                TextField("Certificate number", text: $taxNumber)
                    .disabled(!canManageCustomers || savingTax)
                TextField("Expires YYYY-MM-DD", text: $taxExpires)
                    .keyboardType(.numbersAndPunctuation)
                    .disabled(!canManageCustomers || savingTax)
            }

            if canManageCustomers {
                Button {
                    Task { await saveTaxStatus() }
                } label: {
                    Label(savingTax ? "Saving..." : "Save tax status", systemImage: "checkmark.seal")
                }
                .disabled(savingTax)
            }
        } header: {
            Text("Tax Status")
        } footer: {
            Text("Leave expiration blank when the exemption has no known end date.")
        }
    }

    private func documentsSection(_ customer: Customer) -> some View {
        Section {
            Picker("Upload as", selection: $uploadKind) {
                ForEach(CustomerDocumentKinds.all, id: \.0) { kind, label in
                    Text(label).tag(kind)
                }
            }
            .disabled(!canManageCustomers || uploadingDocument)

            if canManageCustomers {
                Button {
                    choosingDocumentSource = true
                } label: {
                    Label(uploadingDocument ? "Uploading..." : "Upload document", systemImage: "doc.badge.plus")
                }
                .disabled(uploadingDocument)

                if !auth.isLocal {
                    RemoteUploadButton(target: .customer, recordID: customer.id, metadata: ["kind": uploadKind], onAttached: { ids in
                        guard !ids.isEmpty, canManageCustomers else { return }
                        Task { await reloadCustomer() }
                    })
                    .disabled(uploadingDocument)
                }
            }

            let docs = customer.documents ?? []
            if docs.isEmpty {
                Text("No documents on file.")
                    .foregroundStyle(Theme.muted)
            } else {
                ForEach(docs) { document in
                    AdaptiveStack(alignment: .top) {
                        Button {
                            Task { await openDocument(document) }
                        } label: {
                            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                                Text(document.filename)
                                Text("\(CustomerDocumentKinds.label(document.kind)) · \(ByteCountFormatter.string(fromByteCount: Int64(document.sizeBytes), countStyle: .file)) · \(AppFormat.dateTime(document.createdAt))")
                                    .font(.caption)
                                    .foregroundStyle(Theme.muted)
                            }
                        }
                        .buttonStyle(.plain)
                        .frame(maxWidth: .infinity, alignment: .leading)

                        if canDeleteCustomers {
                            Button(role: .destructive) {
                                deleteDocumentTarget = CustomerDocumentDeleteTarget(document: document)
                            } label: {
                                Image(systemName: "trash")
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Delete \(document.filename)")
                        }
                    }
                }
            }
        } header: {
            Text("Documents")
        } footer: {
            Text("Take a photo or choose a PDF, JPEG, PNG, HEIC or HEIF file.")
        }
    }

    private func storefrontSection(_ customer: Customer) -> some View {
        Section {
            if !customer.accountEnabled {
                Text("Account billing is disabled. Enable it on the Account tab before creating storefront logins.")
                    .foregroundStyle(.orange)
            }

            if customer.accountEnabled {
                TextField("Email", text: $newUserEmail)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Temporary password", text: $newUserPassword)
                    .textContentType(.newPassword)
                Button {
                    Task { await createStorefrontUser() }
                } label: {
                    Label(creatingUser ? "Creating..." : "Create login", systemImage: "person.badge.plus")
                }
                .disabled(creatingUser || newUserEmail.nilIfBlank == nil || newUserPassword.count < 8)
            }

            if storefrontUsers.isEmpty {
                Text("No storefront users.")
                    .foregroundStyle(Theme.muted)
            } else {
                ForEach(storefrontUsers) { user in
                    VStack(alignment: .leading, spacing: Theme.Space.sm) {
                        AdaptiveStack {
                            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                                Text(user.email)
                                    .fontWeight(.semibold)
                                Text(user.lastLoginAt.map { "Last login \((AppFormat.dateTime($0)))" } ?? "Never logged in")
                                    .font(.caption)
                                    .foregroundStyle(Theme.muted)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Text(user.active ? "Active" : "Inactive")
                                .font(.caption)
                                .fontWeight(.semibold)
                                .foregroundStyle(user.active ? Theme.success : Theme.danger)
                        }

                        AdaptiveStack {
                            if isLocked(user) {
                                Button("Unlock") {
                                    Task { await unlockStorefrontUser(user) }
                                }
                                .buttonStyle(.bordered)
                            }
                            Button("Reset password") {
                                passwordResetTarget = CustomerPasswordResetTarget(user: user)
                            }
                            .buttonStyle(.bordered)
                            Button(user.active ? "Deactivate" : "Activate") {
                                Task { await setStorefrontUser(user, active: !user.active) }
                            }
                            .buttonStyle(.bordered)
                        }
                        .font(.caption)
                    }
                    .padding(.vertical, Theme.Space.xs)
                }
            }
        } header: {
            Text("Storefront Access")
        } footer: {
            Text("Passwords must be at least 8 characters.")
        }
    }

    private func accountForm(_ customer: Customer) -> some View {
        Form {
            messageSections

            if auth.user?.isAdmin == true && auth.user?.warehouseScope != nil {
                NavigationLink {
                    CustomerWarehousePricing(customer: customer)
                } label: {
                    Label(i18n.shop("Warehouse pricing", "仓库定价"), systemImage: "building.2")
                }
            }
            Section("Account Billing") {
                if !auth.isLocal {
                    Toggle("Allow paying on account", isOn: $accountEnabled)
                        .disabled(!canManageCustomers || savingAccount)
                    if accountEnabled {
                        TextField("Credit limit", text: $creditLimit)
                            .keyboardType(.decimalPad)
                            .disabled(!canManageCustomers || savingAccount)
                    }
                }
                if let account {
                    RowLine(title: "Open balance", trailing: AppFormat.money(account.totalBalance))
                    if let limit = account.customer.creditLimit {
                        RowLine(title: "Credit limit", trailing: AppFormat.money(limit))
                    }
                }
                if let storeCreditBalance {
                    RowLine(
                        title: i18n.t("payment.storeCredit"),
                        trailing: AppFormat.money(storeCreditBalance)
                    )
                }
                if canManageCustomers && !auth.isLocal {
                    Button {
                        Task { await saveAccountSettings() }
                    } label: {
                        Label(savingAccount ? "Saving..." : "Save account", systemImage: "creditcard")
                    }
                    .disabled(savingAccount)
                }
            }

            if let account, !account.openInvoices.isEmpty {
                Section("Open Invoices") {
                    ForEach(account.openInvoices) { invoice in
                        AdaptiveStack {
                            NavigationLink(value: AppRoute.saleDetail(invoice.sale.id)) {
                                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                                    Text(invoice.ref ?? invoice.sale.ref ?? "Invoice")
                                    Text(AppFormat.shortDate(invoice.createdAt))
                                        .font(.caption)
                                        .foregroundStyle(Theme.muted)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            VStack(alignment: textSize.isAccessibilitySize ? .leading : .trailing, spacing: Theme.Space.xs) {
                                Text(AppFormat.money(invoice.balance))
                                    .fontWeight(.semibold)
                                if canCollectPayments && invoice.balance > 0 {
                                    if !auth.isLocal {
                                        NavigationLink(value: AppRoute.tapToPay(
                                            invoiceId: invoice.id,
                                            amount: invoice.balance,
                                            saleId: invoice.sale.id,
                                            saleRef: invoice.sale.ref,
                                            customerName: customer.company ?? customer.name
                                        )) {
                                            Label("Tap to Pay on iPhone", systemImage: "wave.3.right.circle")
                                                .font(.caption)
                                        }
                                    }
                                    CounterReaderLink(invoice: invoice.id, reference: invoice.sale.ref,
                                                      customer: customer.company ?? customer.name).font(.caption)
                                    Button {
                                        paymentContext = CustomerPaymentContext(invoice: invoice, customerId: customer.id)
                                    } label: {
                                        Label("Card / manual", systemImage: "creditcard")
                                            .font(.caption)
                                    }
                                }
                            }
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }

            if !auth.isLocal {
                CustomerRetailPaymentSection(customer: customer) { approved in
                    guard self.customer?.id == customer.id else { return }
                    self.customer?.retailOnlinePaymentEnabled = approved
                }
                priceTierSection(customer)
            }

            if canViewEmployees {
                salespersonSection(customer)
            }
        }
    }

    private func priceLevelSection(_ customer: Customer) -> some View {
        Section {
            if let site = auth.localWarehouseCode {
                LabeledContent(i18n.shop("Warehouse", "仓库"), value: site)
            }
            Picker(i18n.t("customers.priceLevel"), selection: $selectedPriceLevel) {
                Text(i18n.t("customers.level.unassigned")).tag(Optional<PriceLevel>.none)
                ForEach([PriceLevel.retail, .fleet, .wholesale], id: \.self) { level in
                    Text(i18n.t("customers.level.\(level.rawValue)")).tag(Optional(level))
                }
            }
            .disabled(!canManagePriceLevel || savingPriceLevel)

            if canManagePriceLevel {
                Button {
                    Task { await savePriceLevel() }
                } label: {
                    Label(i18n.t(savingPriceLevel ? "common.saving" : "common.save"), systemImage: "tag")
                }
                .disabled(savingPriceLevel || selectedPriceLevel == nil || selectedPriceLevel == customer.priceLevel)
            }
        } header: {
            Text(i18n.t("customers.priceLevel"))
        } footer: {
            Text(i18n.t(customer.priceLevel == nil ? "customers.priceLevelPending" : "customers.priceLevelDescription"))
        }
    }

    private func priceTierSection(_ customer: Customer) -> some View {
        Section {
            FormOptionPicker(title: "Price tier", selection: $selectedTier,
                             options: priceTierOptions(for: customer), id: \.id, placeholder: "No tier") {
                priceTierLabel($0)
            }
            .disabled(!canManagePriceLevel || savingTier || priceTiers.isEmpty)

            if let tier = customer.priceTier {
                RowLine(title: "Current", subtitle: priceTierLabel(tier))
            }

            if canManagePriceLevel {
                Button {
                    Task { await savePriceTier() }
                } label: {
                    Label(savingTier ? "Saving..." : "Save price tier", systemImage: "tag")
                }
                .disabled(savingTier || selectedTier == (customer.priceTierId ?? ""))
            }
        } header: {
            Text(i18n.t("customers.legacyPriceTierTitle"))
        } footer: {
            Text(i18n.t("customers.legacyPriceTierDesc"))
        }
    }

    private func salespersonSection(_ customer: Customer) -> some View {
        Section {
            FormOptionPicker(title: "Salesperson", selection: $selectedSalesperson,
                             options: salespersonOptionsForCustomer(customer), id: \.id, placeholder: "Unassigned") {
                salespersonLabel($0)
            }
            .disabled(!canManageCustomers || savingSalesperson || salespersonOptions.isEmpty)

            if let salesperson = customer.salesperson {
                RowLine(title: "Current", subtitle: salespersonLabel(salesperson))
            }

            if canManageCustomers {
                Button {
                    Task { await saveSalesperson() }
                } label: {
                    Label(savingSalesperson ? "Saving..." : "Save salesperson", systemImage: "person.crop.circle")
                }
                .disabled(savingSalesperson)
            }
        } header: {
            Text("Salesperson")
        } footer: {
            Text("Commissions are attributed to the assigned salesperson.")
        }
    }

    private func salesForm(_ customer: Customer) -> some View {
        Form {
            let sales = customer.sales ?? []
            if sales.isEmpty {
                Section {
                    Text("No past sales for this customer.")
                        .foregroundStyle(Theme.muted)
                }
            } else {
                Section("Past Sales") {
                    ForEach(sales) { sale in
                        NavigationLink(value: AppRoute.saleDetail(sale.id)) {
                            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                                AdaptiveStack {
                                    AdaptiveStack(spacing: Theme.Space.xs) {
                                        Text(sale.ref ?? "Sale")
                                            .fontWeight(.semibold)
                                        if sale.channel == "ONLINE" {
                                            Text("online")
                                                .font(.caption2)
                                                .fontWeight(.semibold)
                                                .padding(.horizontal, Theme.Space.xs)
                                                .padding(.vertical, 2)
                                                .background(Theme.primary.opacity(0.12))
                                                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    Text(AppFormat.money(sale.total))
                                }
                                AdaptiveStack {
                                    Text(sale.status.capitalized)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Text(AppFormat.shortDate(sale.createdAt))
                                }
                                .font(.caption)
                                .foregroundStyle(Theme.muted)
                            }
                        }
                    }
                }
            }
        }
    }

    private func relationshipForm(_ customer: Customer) -> some View {
        Form {
            messageSections

            if let relationshipProblem {
                InlineErrorText(message: relationshipProblem)
                Button(i18n.t("common.retry")) { Task { await loadRelationshipData() } }
            }
            if let relationship {
                Section {
                    RowLine(title: "Last purchase", subtitle: relationship.lastPurchaseAt.map(AppFormat.shortDate) ?? "Never")
                    RowLine(title: "Lifetime spend", trailing: AppFormat.money(relationship.lifetimeSpend))
                    RowLine(title: "Sales", trailing: "\(relationship.saleCount)")
                    RowLine(title: "Open follow-ups", trailing: "\(relationship.openFollowUpCount)")
                    if relationship.atRisk {
                        Label("At risk after \(relationship.lapsedDays) days without a purchase.", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                } header: {
                    Text("Relationship")
                }
            }

            interactionsSection(customer)
            followUpsSection(customer)
        }
        .sheet(item: $editingRecord) { entry in
            CustomerRelationshipEditor(record: entry, staff: assignableUsers) {
                Task { await loadRelationshipData() }
            }
        }
        .alert(i18n.shop("Delete interaction?", "删除互动记录？"), isPresented: Binding(
            get: { interactionToDelete != nil }, set: { if !$0 { interactionToDelete = nil } }
        ), presenting: interactionToDelete) { record in
            Button(i18n.t("common.cancel"), role: .cancel) {}
            Button(i18n.shop("Delete", "删除"), role: .destructive) { Task { await deleteInteraction(record) } }
        } message: { Text($0.summary) }
        .onChange(of: followUpFilter) { Task { await loadFollowUps() } }
    }

    private func interactionsSection(_ customer: Customer) -> some View {
        Section {
            if canManageCrm {
                Picker("Type", selection: $interactionType) {
                    ForEach(CustomerCrmLabels.interactionTypes, id: \.0) { value, label in
                        Text(label).tag(value)
                    }
                }
                TextField("Summary", text: $interactionSummary)
                TextField("Details", text: $interactionBody, axis: .vertical)
                    .lineLimit(1...3)
                Button {
                    Task { await addInteraction() }
                } label: {
                    Label(savingInteraction ? "Saving..." : "Log interaction", systemImage: "bubble.left.and.bubble.right")
                }
                .disabled(savingInteraction || interactionSummary.nilIfBlank == nil)

                if customer.email?.nilIfBlank != nil {
                    Button {
                        emailing = true
                    } label: {
                        Label("Send email", systemImage: "envelope")
                    }
                }
            }

            if interactions.isEmpty {
                Text("No interactions yet.")
                    .foregroundStyle(Theme.muted)
            } else {
                ForEach(interactions) { interaction in
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        AdaptiveStack {
                            Text(CustomerCrmLabels.interaction(interaction.type))
                                .font(.caption)
                                .fontWeight(.semibold)
                                .foregroundStyle(Theme.primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(AppFormat.dateTime(interaction.occurredAt))
                                .font(.caption)
                                .foregroundStyle(Theme.muted)
                        }
                        Text(interaction.summary)
                            .fontWeight(.semibold)
                        if let body = interaction.body?.nilIfBlank {
                            Text(body)
                                .font(.subheadline)
                                .foregroundStyle(Theme.muted)
                        }
                        if let createdBy = interaction.createdByName?.nilIfBlank {
                            Text(createdBy)
                                .font(.caption)
                                .foregroundStyle(Theme.muted)
                        }
                        if canManageCrm {
                            AdaptiveStack {
                                Button { editingRecord = .interaction(interaction) } label: {
                                    Label(i18n.shop("Edit", "编辑"), systemImage: "pencil")
                                }
                                Button(role: .destructive) { interactionToDelete = interaction } label: {
                                    Label(i18n.shop("Delete", "删除"), systemImage: "trash")
                                }
                            }
                            .buttonStyle(.bordered)
                            .font(.caption)
                            .disabled(deletingInteractionId != nil)
                        }
                    }
                    .padding(.vertical, Theme.Space.xs)
                }
            }
        } header: {
            Text("Interactions")
        }
    }

    private func followUpsSection(_ customer: Customer) -> some View {
        Section {
            if canManageCrm {
                TextField("Title", text: $followUpTitle)
                AdaptiveDatePicker("Due", selection: $followUpDueAt, displayedComponents: [.date, .hourAndMinute])
                TextField("Note", text: $followUpNote, axis: .vertical)
                    .lineLimit(1...3)

                if !assignableUsers.isEmpty {
                    FormOptionPicker(title: "Assignee", selection: $followUpAssignee,
                                     options: assignableUsers, id: \.id, placeholder: "Unassigned") {
                        $0.fullName
                    }
                }

                Button {
                    Task { await addFollowUp() }
                } label: {
                    Label(savingFollowUp ? "Saving..." : "Add follow-up", systemImage: "calendar.badge.plus")
                }
                .disabled(savingFollowUp || followUpTitle.nilIfBlank == nil)
            }

            SectionTabs(i18n.shop("Follow-ups", "跟进"), selection: $followUpFilter,
                        options: CustomerFollowUpFilter.allCases, style: .filter) { $0.title(i18n) }
            if followUpPages.items.isEmpty && !followUpPages.loading && followUpPages.errorMessage == nil {
                Text("No follow-ups.")
                    .foregroundStyle(Theme.muted)
            } else {
                ForEach(followUpPages.items) { followUp in
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        AdaptiveStack {
                            Text(followUp.title)
                                .fontWeight(.semibold)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(CustomerCrmLabels.status(followUp.status))
                                .font(.caption)
                                .foregroundStyle(followUp.status == "OPEN" ? Color.orange : Theme.muted)
                        }
                        Text(AppFormat.dateTime(followUp.dueAt))
                            .font(.caption)
                            .foregroundStyle(Theme.muted)
                        if let note = followUp.note?.nilIfBlank {
                            Text(note)
                                .font(.subheadline)
                                .foregroundStyle(Theme.muted)
                        }
                        if let assigned = followUp.assignedToName?.nilIfBlank {
                            Text("Assigned to \(assigned)")
                                .font(.caption)
                                .foregroundStyle(Theme.muted)
                        }
                        if canManageCrm {
                            AdaptiveStack {
                                Button(i18n.shop("Edit", "编辑")) { editingRecord = .followUp(followUp) }
                                    .buttonStyle(.bordered)
                                if followUp.status == "OPEN" {
                                    Button("Complete") {
                                        Task { await setFollowUp(followUp, status: "DONE") }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    Button("Cancel") {
                                        Task { await setFollowUp(followUp, status: "CANCELLED") }
                                    }
                                    .buttonStyle(.bordered)
                                } else {
                                    Button("Reopen") {
                                        Task { await setFollowUp(followUp, status: "OPEN") }
                                    }
                                    .buttonStyle(.bordered)
                                }
                            }
                            .font(.caption)
                            .disabled(busyFollowUpId == followUp.id)
                        }
                    }
                    .padding(.vertical, Theme.Space.xs)
                }
            }
            PagedListFooter(store: followUpPages)
        } header: {
            Text("Follow-Ups")
        }
    }

    @ViewBuilder
    private var messageSections: some View {
        if let errorMessage {
            Section {
                Text(errorMessage)
                    .foregroundStyle(Theme.danger)
                    .font(.subheadline)
            }
        }
        if let statusMessage {
            Section {
                Label(statusMessage, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Theme.success)
                    .font(.subheadline)
            }
        }
    }

    @MainActor
    private func load() async {
        loading = true
        errorMessage = nil
        statusMessage = nil

        do {
            let loaded = try await CustomersAPI().get(id: id)
            applyCustomer(loaded)
            await loadSupportingData(for: loaded)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not load customer."
        }

        loading = false
    }

    @MainActor
    private func loadSupportingData(for customer: Customer) async {
        await loadAccount()
        guard !auth.isLocal else { return }

        if canManageCustomers {
            await loadStorefrontUsers()
        }

        do {
            let tiers = try await PriceTiersAPI().list()
            priceTiers = tiers.filter { $0.active || $0.id == customer.priceTierId }
        } catch {
            priceTiers = []
        }

        if canViewEmployees {
            await loadSalespeople(current: customer.salesperson)
        }

        if canViewCrm {
            await loadRelationshipData()
        }
    }

    @MainActor
    private func applyCustomer(_ customer: Customer) {
        self.customer = customer
        tags = customer.tags ?? []
        taxExempt = customer.taxExempt
        taxNumber = customer.taxExemptNumber ?? ""
        taxExpires = customer.taxExemptExpiresAt.map { String($0.prefix(10)) } ?? ""
        accountEnabled = customer.accountEnabled
        creditLimit = customer.creditLimit ?? ""
        selectedPriceLevel = customer.priceLevel
        selectedTier = customer.priceTierId ?? ""
        selectedSalesperson = customer.salespersonId ?? ""
    }

    @MainActor
    private func reloadCustomer() async {
        do {
            let updated = try await CustomersAPI().get(id: id)
            applyCustomer(updated)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not refresh customer."
        }
    }

    @MainActor
    private func loadAccount() async {
        async let accountRequest = try? CustomersAPI().account(id: id)
        async let storeCreditRequest = try? CustomersAPI().creditBalance(id: id)
        let (loadedAccount, loadedStoreCredit) = await (accountRequest, storeCreditRequest)
        account = loadedAccount
        storeCreditBalance = loadedStoreCredit?.balance
    }

    @MainActor
    private func loadStorefrontUsers() async {
        do {
            storefrontUsers = try await CustomersAPI().users(id: id)
        } catch {
            storefrontUsers = []
        }
    }

    @MainActor
    private func loadSalespeople(current: CustomerSalesperson?) async {
        do {
            var options = try await CustomersAPI().availableSalespeople(legacy: auth.user?.warehouseScope == nil)
            if let current, !options.contains(where: { $0.id == current.id }) {
                options.append(current)
            }
            salespersonOptions = options.sorted { $0.fullName.localizedCaseInsensitiveCompare($1.fullName) == .orderedAscending }
        } catch {
            salespersonOptions = current.map { [$0] } ?? []
        }
    }

    @MainActor
    private func loadFollowUps() async {
        guard canViewCrm else { return }
        await followUpPages.reload(scope: CustomerFollowUpQuery(customerId: id, filter: followUpFilter))
    }

    @MainActor
    private func loadRelationshipData() async {
        guard canViewCrm else { return }
        let request = UUID()
        relationshipRequest = request
        relationshipProblem = nil
        let session = AppSessionIdentity(auth)
        async let page: Void = loadFollowUps()
        do {
            async let summaryTask = CrmAPI().relationshipSummary(customerId: id)
            async let interactionsTask = CrmAPI().interactions(customerId: id)
            let staff = canManageCrm ? (try? await CrmAPI().assignableUsers()) ?? [] : []
            let (summary, entries) = try await (summaryTask, interactionsTask)
            guard session.isCurrent(auth), relationshipRequest == request, !Task.isCancelled else { return }
            relationship = summary
            interactions = entries
            assignableUsers = staff
        } catch {
            guard session.isCurrent(auth), relationshipRequest == request, !Task.isCancelled else { return }
            relationshipProblem = error.localizedDescription
        }
        await page
    }

    @MainActor
    private func saveTags(_ next: [String]) async {
        savingTags = true
        clearMessages()
        do {
            let unique = Array(NSOrderedSet(array: next.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })) as? [String] ?? next
            let updated = try await CustomersAPI().updateTags(id: id, body: CustomerTagsPatch(tags: unique))
            newTag = ""
            applyCustomer(updated)
            statusMessage = "Tags saved."
            BrowsingRecords.changed(.customer, id: id)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not save tags."
        }
        savingTags = false
    }

    @MainActor
    private func saveTaxStatus() async {
        savingTax = true
        clearMessages()
        do {
            let expires = try taxExpiresIso()
            let updated = try await CustomersAPI().setTaxStatus(
                id: id,
                body: CustomerTaxStatusInput(
                    taxExempt: taxExempt,
                    taxExemptNumber: taxExempt ? taxNumber.nilIfBlank : nil,
                    taxExemptExpiresAt: taxExempt ? expires : nil
                )
            )
            applyCustomer(updated)
            statusMessage = "Tax status saved."
            BrowsingRecords.changed(.customer, id: id)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not save tax status."
        }
        savingTax = false
    }

    @MainActor
    private func openDocument(_ document: CustomerDocument) async {
        clearMessages()
        do {
            let url = try await CustomersAPI().downloadDocument(id: id, document: document)
            documentPreview = CustomerDocumentPreview(url: url)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not open document."
        }
    }

    @MainActor
    private func handleDocumentImport(_ result: Result<[URL], Error>) async {
        guard canManageCustomers else { return }
        uploadingDocument = true
        clearMessages()
        var tempURL: URL?
        defer {
            if let tempURL {
                try? FileManager.default.removeItem(at: tempURL)
            }
            uploadingDocument = false
        }

        do {
            let source = try result.get().first
            guard let source else { return }
            let copied = try await UploadFilePreparation.copySecurityScopedFile(
                source,
                prefix: "customer-doc"
            )
            tempURL = copied
            try await uploadCustomerDocument(
                fileURL: copied,
                fileName: source.lastPathComponent,
                mimeType: mimeType(for: source)
            )
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not upload document."
        }
    }

    @MainActor
    private func handleDocumentPhoto(_ item: PhotosPickerItem) async {
        guard canManageCustomers else { return }
        uploadingDocument = true
        clearMessages()
        var tempURL: URL?
        defer {
            if let tempURL {
                try? FileManager.default.removeItem(at: tempURL)
            }
            documentPhotoSelection = nil
            uploadingDocument = false
        }

        do {
            guard let photo = try await item.loadTransferable(type: UploadPhotoFile.self) else {
                throw APIError(status: 0, message: "Could not read the selected photo.")
            }
            tempURL = photo.url

            let contentType = item.supportedContentTypes.first(where: { $0.conforms(to: .image) })
                ?? UTType(filenameExtension: photo.url.pathExtension)
                ?? .jpeg
            let fileExtension = contentType.preferredFilenameExtension ?? "jpg"
            let filename = Self.capturedDocumentFilename(fileExtension: fileExtension)

            try await uploadCustomerDocument(
                fileURL: photo.url,
                fileName: filename,
                mimeType: contentType.preferredMIMEType ?? "application/octet-stream"
            )
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not upload photo."
        }
    }

    @MainActor
    private func handleDocumentCameraCapture(
        _ result: Result<PreparedCameraUpload, Error>
    ) async {
        let capture: PreparedCameraUpload
        do {
            capture = try result.get()
        } catch {
            clearMessages()
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not prepare photo."
            return
        }
        defer {
            try? FileManager.default.removeItem(at: capture.url)
        }

        guard canManageCustomers else { return }
        uploadingDocument = true
        clearMessages()
        defer { uploadingDocument = false }

        do {
            try await uploadCustomerDocument(
                fileURL: capture.url,
                fileName: capture.filename,
                mimeType: capture.mimeType
            )
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not upload photo."
        }
    }

    @MainActor
    private func uploadCustomerDocument(fileURL: URL, fileName: String, mimeType: String) async throws {
        _ = try await CustomersAPI().uploadDocument(
            id: id,
            fileURL: fileURL,
            fileName: fileName,
            mimeType: mimeType,
            kind: uploadKind,
            expectedWarehouse: customer?.reviewedWarehouse
        )
        await reloadCustomer()
        statusMessage = "Document uploaded."
    }

    @MainActor
    private func deleteDocument(_ target: CustomerDocumentDeleteTarget) async {
        clearMessages()
        do {
            _ = try await CustomersAPI().deleteDocument(id: id, documentId: target.document.id)
            deleteDocumentTarget = nil
            await reloadCustomer()
            statusMessage = "Document deleted."
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not delete document."
        }
    }

    @MainActor
    private func createStorefrontUser() async {
        guard let email = newUserEmail.nilIfBlank, !newUserPassword.isEmpty else { return }
        creatingUser = true
        clearMessages()
        do {
            _ = try await CustomersAPI().createUser(id: id, body: CustomerUserCreateInput(email: email, password: newUserPassword))
            newUserEmail = ""
            newUserPassword = ""
            await loadStorefrontUsers()
            statusMessage = "Storefront login created."
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not create storefront login."
        }
        creatingUser = false
    }

    @MainActor
    private func setStorefrontUser(_ user: CustomerUser, active: Bool) async {
        clearMessages()
        do {
            _ = try await CustomersAPI().setUserActive(id: id, userId: user.id, body: CustomerUserActiveInput(active: active))
            await loadStorefrontUsers()
            statusMessage = active ? "Storefront login activated." : "Storefront login deactivated."
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not update storefront login."
        }
    }

    @MainActor
    private func unlockStorefrontUser(_ user: CustomerUser) async {
        clearMessages()
        do {
            _ = try await CustomersAPI().unlockUser(id: id, userId: user.id)
            await loadStorefrontUsers()
            statusMessage = "Storefront login unlocked."
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not unlock storefront login."
        }
    }

    @MainActor
    private func saveAccountSettings() async {
        savingAccount = true
        clearMessages()
        do {
            let limit: Double?
            if accountEnabled, let raw = creditLimit.nilIfBlank {
                guard let parsed = Double(raw), parsed >= 0 else {
                    throw APIError(status: 0, message: "Credit limit must be zero or greater.")
                }
                limit = parsed
            } else {
                limit = nil
            }

            let updated = try await CustomersAPI().updateAccount(id: id, body: CustomerAccountPatch(accountEnabled: accountEnabled, creditLimit: limit))
            applyCustomer(updated)
            await loadAccount()
            statusMessage = "Account settings saved."
            BrowsingRecords.changed(.customer, id: id)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not save account settings."
        }
        savingAccount = false
    }

    @MainActor
    private func savePriceLevel() async {
        guard canManagePriceLevel, let selectedPriceLevel,
              selectedPriceLevel != customer?.priceLevel, !savingPriceLevel else { return }
        savingPriceLevel = true
        clearMessages()
        defer { savingPriceLevel = false }
        do {
            let updated = try await CustomersAPI().updatePriceLevel(
                id: id, body: CustomerPriceLevelPatch(priceLevel: selectedPriceLevel)
            )
            applyCustomer(updated)
            statusMessage = i18n.t("customers.priceLevelSaved")
            BrowsingRecords.changed(.customer, id: id)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? i18n.t("customers.priceLevelSaveFailed")
        }
    }

    @MainActor
    private func savePriceTier() async {
        guard canManagePriceLevel, !savingTier,
              selectedTier != (customer?.priceTierId ?? "") else { return }
        savingTier = true
        clearMessages()
        do {
            let updated = try await CustomersAPI().updatePriceTier(id: id, body: CustomerPriceTierPatch(priceTierId: selectedTier.nilIfBlank))
            applyCustomer(updated)
            statusMessage = "Price tier saved."
            BrowsingRecords.changed(.customer, id: id)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not save price tier."
        }
        savingTier = false
    }

    @MainActor
    private func saveSalesperson() async {
        savingSalesperson = true
        clearMessages()
        do {
            let updated = try await CustomersAPI().updateSalesperson(id: id, body: CustomerSalespersonPatch(salespersonId: selectedSalesperson.nilIfBlank))
            applyCustomer(updated)
            await loadSalespeople(current: updated.salesperson)
            statusMessage = "Salesperson saved."
            BrowsingRecords.changed(.customer, id: id)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not save salesperson."
        }
        savingSalesperson = false
    }

    @MainActor
    private func addInteraction() async {
        guard let summary = interactionSummary.nilIfBlank else { return }
        savingInteraction = true
        clearMessages()
        do {
            _ = try await CrmAPI().addInteraction(
                customerId: id,
                body: CustomerInteractionInput(type: interactionType, summary: summary, body: interactionBody.nilIfBlank, occurredAt: nil)
            )
            interactionSummary = ""
            interactionBody = ""
            interactionType = "CALL"
            await loadRelationshipData()
            statusMessage = "Interaction logged."
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not log interaction."
        }
        savingInteraction = false
    }

    @MainActor
    private func deleteInteraction(_ interaction: CustomerInteraction) async {
        guard canManageCrm, deletingInteractionId == nil, interaction.customerId == id else { return }
        deletingInteractionId = interaction.id
        clearMessages()
        do {
            _ = try await CrmAPI().deleteInteraction(id: interaction.id)
            await loadRelationshipData()
            statusMessage = "Interaction deleted."
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not delete interaction."
        }
        deletingInteractionId = nil
    }

    @MainActor
    private func addFollowUp() async {
        guard let title = followUpTitle.nilIfBlank else { return }
        savingFollowUp = true
        clearMessages()
        do {
            _ = try await CrmAPI().addFollowUp(
                customerId: id,
                body: FollowUpCreateInput(
                    title: title,
                    note: followUpNote.nilIfBlank,
                    dueAt: Self.isoFormatter.string(from: followUpDueAt),
                    assignedToId: followUpAssignee.nilIfBlank
                )
            )
            followUpTitle = ""
            followUpNote = ""
            followUpDueAt = Date().addingTimeInterval(86_400)
            await loadRelationshipData()
            statusMessage = "Follow-up added."
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not add follow-up."
        }
        savingFollowUp = false
    }

    @MainActor
    private func setFollowUp(_ followUp: CustomerFollowUp, status: FollowUpStatus) async {
        busyFollowUpId = followUp.id
        clearMessages()
        do {
            _ = try await CrmAPI().updateFollowUp(
                id: followUp.id,
                body: FollowUpPatchInput(title: nil, note: nil, dueAt: nil, assignedToId: nil, status: status)
            )
            await loadRelationshipData()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not update follow-up."
        }
        busyFollowUpId = nil
    }

    @MainActor
    private func deleteCustomer() async {
        deletingCustomer = true
        clearMessages()
        do {
            _ = try await CustomersAPI().remove(id: id)
            BrowsingRecords.changed(.customer, id: id, deleted: true)
            dismiss()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not delete customer."
        }
        deletingCustomer = false
    }

    private func clearMessages() {
        errorMessage = nil
        statusMessage = nil
    }

    private func taxExpiresIso() throws -> String? {
        try CalendarDateInput.serverValue(taxExpires, label: "Expiration")
    }

    private func priceTierOptions(for customer: Customer) -> [PriceTier] {
        var options = priceTiers
        if let tier = customer.priceTier, !options.contains(where: { $0.id == tier.id }) {
            options.append(tier)
        }
        return options.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func priceTierLabel(_ tier: PriceTier) -> String {
        guard let raw = tier.percentOffRetail, let fraction = Double(raw) else { return tier.name }
        let percent = String(format: "%.1f", fraction * 100)
        return "\(tier.name) - \(percent)% off retail"
    }

    private func salespersonOptionsForCustomer(_ customer: Customer) -> [CustomerSalesperson] {
        var options = salespersonOptions
        if let salesperson = customer.salesperson, !options.contains(where: { $0.id == salesperson.id }) {
            options.append(salesperson)
        }
        return options.sorted { $0.fullName.localizedCaseInsensitiveCompare($1.fullName) == .orderedAscending }
    }

    private func salespersonLabel(_ person: CustomerSalesperson) -> String {
        guard let status = person.status, status != "ACTIVE" else { return person.fullName }
        return "\(person.fullName) (\(status.capitalized))"
    }

    private func isLocked(_ user: CustomerUser) -> Bool {
        guard let date = AppFormat.date(user.lockedUntil) else { return false }
        return date > Date()
    }

    private func mimeType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "pdf": return "application/pdf"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "heic": return "image/heic"
        case "heif": return "image/heif"
        default: return "application/octet-stream"
        }
    }

    private static func capturedDocumentFilename(fileExtension: String) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm"
        return "Customer document \(formatter.string(from: Date())).\(fileExtension)"
    }

    private static let isoFormatter = ISO8601DateFormatter()
}

private struct CustomerProfileEditorView: View {
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss

    let customer: Customer
    let onSaved: (Customer) -> Void

    @State private var name: String
    @State private var company: String
    @State private var phone: String
    @State private var email: String
    @State private var address: String
    @State private var address2: String
    @State private var state: String
    @State private var county: String
    @State private var city: String
    @State private var postalCode: String
    @State private var notes: String
    @State private var saving = false
    @State private var errorMessage: String?

    init(customer: Customer, onSaved: @escaping (Customer) -> Void) {
        self.customer = customer
        self.onSaved = onSaved
        _name = State(initialValue: customer.name)
        _company = State(initialValue: customer.company ?? "")
        _phone = State(initialValue: AppFormat.phone(customer.phone))
        _email = State(initialValue: customer.email ?? "")
        _address = State(initialValue: customer.address ?? "")
        _address2 = State(initialValue: customer.address2 ?? "")
        _state = State(initialValue: customer.state ?? "GA")
        _county = State(initialValue: customer.county ?? "")
        _city = State(initialValue: customer.city ?? "")
        _postalCode = State(initialValue: customer.postalCode ?? "")
        _notes = State(initialValue: customer.notes ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Profile") {
                    if customer.sharedIdentity == true {
                        Text(i18n.shop("This profile is shared. You can edit notes for this warehouse.",
                                       "此客户资料由多个仓库共享，您可以修改本仓库的备注。"))
                    } else {
                        AppTextField(label: "Name", text: $name)
                        AppTextField(label: "Company", text: $company)
                        AppTextField(label: "Phone", text: $phone)
                        AppTextField(label: "Email", text: $email)
                        TextField("Address", text: $address, axis: .vertical)
                            .lineLimit(1...3)
                        TextField("Address 2", text: $address2)
                        AddressLookupFields(
                            postalCode: $postalCode,
                            state: $state,
                            city: $city,
                            county: $county
                        )
                    }
                    TextEditor(text: $notes)
                        .frame(minHeight: 120)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(Theme.danger)
                    }
                }
            }
            .navigationTitle("Edit Profile")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await save() }
                    } label: {
                        if saving {
                            ProgressView()
                        } else {
                            Text("Save")
                        }
                    }
                    .disabled(saving || name.nilIfBlank == nil)
                }
            }
        }
    }

    @MainActor
    private func save() async {
        guard let cleanName = name.nilIfBlank else { return }
        saving = true
        errorMessage = nil

        do {
            let normalizedPhone = customer.sharedIdentity == true ? nil : try AppFormat.normalizeUSPhone(phone)
            let updated = try await CustomersAPI().update(
                id: customer.id,
                body: CustomerProfilePatch(
                    name: cleanName,
                    company: company.nilIfBlank,
                    phone: normalizedPhone,
                    email: email.nilIfBlank,
                    address: address.nilIfBlank,
                    address2: address2.nilIfBlank,
                    state: state.nilIfBlank,
                    county: county.nilIfBlank,
                    city: city.nilIfBlank,
                    postalCode: postalCode.nilIfBlank,
                    notes: notes.nilIfBlank,
                    expectedWarehouse: customer.reviewedWarehouse,
                    notesOnly: customer.sharedIdentity == true
                )
            )
            onSaved(updated)
            BrowsingRecords.changed(.customer, id: customer.id)
            dismiss()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not save profile."
        }

        saving = false
    }
}

private struct CustomerPasswordResetView: View {
    @Environment(\.dismiss) private var dismiss

    let user: CustomerUser
    let onSave: (String) async throws -> Void

    @State private var password = ""
    @State private var saving = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section(user.email) {
                    SecureField("New password", text: $password)
                        .textContentType(.newPassword)
                    Text("Minimum 8 characters.")
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(Theme.danger)
                    }
                }
            }
            .navigationTitle("Reset Password")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await save() }
                    } label: {
                        if saving {
                            ProgressView()
                        } else {
                            Text("Save")
                        }
                    }
                    .disabled(saving || password.count < 8)
                }
            }
        }
    }

    @MainActor
    private func save() async {
        saving = true
        errorMessage = nil
        do {
            try await onSave(password)
            dismiss()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Could not reset password."
        }
        saving = false
    }
}
