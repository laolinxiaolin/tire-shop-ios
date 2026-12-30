import SwiftUI

struct ContainerSchedule {
    var booking = ""
    var number = ""
    var departure = ""
    var warehouseArrival = ""
    var savedETA = ""
    var savedArrival = ""
    var unverifiedETA: String?
    var unverifiedArrival: String?
    var clearETA = false
    var clearArrival = false

    /// Actual arrival is a timestamp. The other freight fields are calendar days.
    static func arrivalDay(_ raw: String?) -> String {
        guard let raw = raw?.nilIfBlank else { return "" }
        if raw.count == 10 { return CheckDates.isValid(raw) ? raw : "" }
        guard let instant = AppFormat.date(raw), let zone = TimeZone(identifier: "America/New_York") else { return "" }
        return ShopClock.dayString(from: instant, in: zone)
    }

    init(container: Container? = nil) {
        guard let container else { return }
        func day(_ value: String?) -> String { String((value ?? "").prefix(10)) }
        booking = container.bookingNumber ?? ""
        number = container.containerNumber ?? ""
        departure = day(container.expectedDepartureDate)
        warehouseArrival = day(container.expectedWarehouseArrivalDate)
        if container.portEtaConfirmed == false {
            unverifiedETA = day(container.etaAt).nilIfBlank
        } else { savedETA = day(container.etaAt) }
        if container.actualPortArrivalConfirmed == false {
            unverifiedArrival = Self.arrivalDay(container.arrivedAt).nilIfBlank
        } else { savedArrival = Self.arrivalDay(container.arrivedAt) }
    }

    var valid: Bool {
        [departure, warehouseArrival].allSatisfy { $0.isEmpty || CheckDates.isValid($0) }
    }
}

struct ContainerFETPrice {
    let gross, deferred, supplier: Double
    let valid: Bool

    init(quoted: Double, rate: Double, basis: String?, responsibility: String?) {
        let known = basis == "INCLUDED" || basis == "EXCLUDED"
        let net = basis == "INCLUDED" ? quoted - rate : quoted
        gross = known ? ((net + rate) * 10_000).rounded() / 10_000 : quoted
        deferred = known && responsibility == "ACCRUE" ? rate : 0
        supplier = ((gross - deferred) * 10_000).rounded() / 10_000
        valid = quoted.isFinite && rate.isFinite && net >= 0 && rate >= 0
            && (responsibility != "NOT_APPLICABLE" || rate == 0)
            && (responsibility != "ACCRUE" || rate > 0)
    }
}

struct ContainerFETReview: Equatable {
    var basis, responsibility: String
    var reason, proof, attachment: String?

    init(line: ContainerLine) {
        basis = line.fetQuoteBasis ?? "PENDING"
        responsibility = line.fetResponsibility ?? "PENDING"
        reason = line.fetReason?.nilIfBlank
        proof = line.fetEvidence?.nilIfBlank
        attachment = line.fetAttachmentId?.nilIfBlank
    }

    enum Issue { case unchanged, invalidPrice, evidence, length }
    func issue(for line: ContainerLine) -> Issue? {
        let original = ContainerFETReview(line: line)
        guard self != original else { return .unchanged }
        guard let quote = Double(line.unitCost), let rate = Double(line.fetPerUnit),
              ContainerFETPrice(quoted: quote, rate: rate, basis: basis, responsibility: responsibility).valid else {
            return .invalidPrice
        }
        guard (reason?.count ?? 0) <= 2000, (proof?.count ?? 0) <= 2000,
              (attachment?.count ?? 0) <= 160 else { return .length }
        if original.responsibility != "PENDING" || responsibility != "PENDING" {
            if reason?.nilIfBlank == nil || (proof?.nilIfBlank == nil && attachment?.nilIfBlank == nil) { return .evidence }
        }
        return nil
    }
}

struct ContainerScheduleFields: View {
    @EnvironmentObject private var i18n: I18nStore
    @Binding var schedule: ContainerSchedule

    var body: some View {
        AppTextField(label: i18n.plan("Booking number", "订舱号"), text: $schedule.booking)
        AppTextField(label: i18n.plan("Container number", "柜号"), text: $schedule.number)
        AppTextField(label: i18n.plan("Expected departure (YYYY-MM-DD)", "预计离港日期 (YYYY-MM-DD)"),
                     text: $schedule.departure, keyboardType: .numbersAndPunctuation)
        AppTextField(label: i18n.plan("Warehouse arrival (YYYY-MM-DD)", "预计到仓日期 (YYYY-MM-DD)"),
                     text: $schedule.warehouseArrival, keyboardType: .numbersAndPunctuation)
        if let eta = schedule.unverifiedETA {
            Toggle(i18n.plan("Clear unconfirmed port ETA", "清除未确认的预计到港日期") + " · " + eta,
                   isOn: $schedule.clearETA)
        }
        if let arrival = schedule.unverifiedArrival {
            Toggle(i18n.plan("Clear unconfirmed arrival", "清除未确认的实际到港日期") + " · " + arrival,
                   isOn: $schedule.clearArrival)
        }
        if !schedule.valid { InlineErrorText(message: i18n.t("shipment.invalidDay")) }
    }
}

struct ContainerReviewSheet: View {
    let container: Container
    let completed: () -> Void
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @Environment(\.dismiss) private var dismiss
    @State private var availability = ""
    @State private var confirmed = false
    @State private var evidence = ""
    @State private var lineId = ""
    @State private var basis = "PENDING"
    @State private var responsibility = "PENDING"
    @State private var reason = ""
    @State private var proof = ""
    @State private var attachment = ""
    @State private var billId = ""
    @State private var billEvidence = ""
    @State private var retire = false
    @State private var message: String?
    @State private var busy = false
    @State private var reload = false
    @State private var session: AppSessionIdentity?

    private var bills: [ContainerCost] {
        container.costs.filter { $0.openingCostReviewable == true && $0.status != "VOID" }
    }

    private var canManage: Bool { auth.has("purchasing.manage") }
    private var canConfirm: Bool { auth.has("fet.confirm") }
    private var line: ContainerLine? { container.lines.first { $0.id == lineId } }
    private var reviewIssue: ContainerFETReview.Issue? {
        guard let line else { return .unchanged }
        var proposal = ContainerFETReview(line: line)
        proposal.basis = basis
        proposal.responsibility = responsibility
        proposal.reason = reason.nilIfBlank
        proposal.proof = proof.nilIfBlank
        proposal.attachment = attachment.nilIfBlank
        return proposal.issue(for: line)
    }

    var body: some View {
        NavigationStack {
            Form {
                if container.status != "CANCELLED", auth.has("purchasing.view"), auth.user?.isDemo != true {
                    if canManage && container.status != "RECEIVED" {
                        availabilitySection
                    } else {
                        Section(i18n.plan("Warehouse availability", "仓库可售日期")) {
                            LabeledContent(i18n.plan("Saleable date", "可售日期"), value: container.warehouseSaleableDate ?? "—")
                            LabeledContent(i18n.plan("Confirmed", "已确认"), value: confirmed ? i18n.plan("Yes", "是") : i18n.plan("No", "否"))
                            if let evidence = container.warehouseSaleableEvidence { Text(evidence).font(.caption) }
                        }
                    }
                    if canConfirm && container.status != "RECEIVED" && !container.lines.isEmpty { taxSection }
                    if canConfirm && canManage && !bills.isEmpty { billSection }
                    ForEach(container.costs) { cost in
                        if let review = cost.openingCostReview {
                            Section(cost.description ?? cost.category) {
                                Text(review.evidence)
                                Text(AppFormat.shortDate(review.reviewedAt)).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .disabled(busy || reload)
            .safeAreaInset(edge: .bottom) {
                if busy { ProgressView() }
                if let message {
                    VStack {
                        InlineErrorText(message: message)
                        if reload { Button(i18n.plan("Refresh container", "刷新货柜"), action: completed) }
                    }.padding().background(.regularMaterial)
                }
            }
            .navigationTitle(container.ref ?? i18n.plan("Review", "复核"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(i18n.t("common.cancel")) {
                        if reload { completed() } else { dismiss() }
                    }.disabled(busy)
                }
            }
            .interactiveDismissDisabled(busy || reload)
        }
        .onAppear {
            guard session == nil else { return }
            session = AppSessionIdentity(auth)
            availability = String((container.warehouseSaleableDate ?? "").prefix(10))
            confirmed = container.warehouseSaleableConfirmed == true
            lineId = container.lines.first?.id ?? ""
            billId = bills.first?.id ?? ""
        }
        .onChange(of: lineId, initial: true) {
            basis = line?.fetQuoteBasis ?? "PENDING"
            responsibility = line?.fetResponsibility ?? "PENDING"
            reason = line?.fetReason ?? ""
            proof = line?.fetEvidence ?? ""
            attachment = line?.fetAttachmentId ?? ""
        }
        .onChange(of: billId) { billEvidence = ""; retire = false }
    }

    private var availabilitySection: some View {
        Section(i18n.plan("Warehouse availability", "仓库可售日期")) {
            if let date = container.expectedWarehouseArrivalDate {
                LabeledContent(i18n.plan("Expected arrival", "预计到仓"), value: String(date.prefix(10)))
            }
            if let note = container.warehouseSaleableEvidence { Text(note).foregroundStyle(.secondary) }
            TextField(i18n.plan("Saleable date (YYYY-MM-DD)", "可售日期 (YYYY-MM-DD)"), text: $availability)
                .keyboardType(.numbersAndPunctuation)
                .onChange(of: availability) { if availability.nilIfBlank == nil { confirmed = false } }
            Toggle(i18n.plan("Confirmed", "已确认"), isOn: $confirmed)
                .disabled(!CheckDates.isValid(availability))
            TextField(i18n.plan("Evidence", "凭证"), text: $evidence, axis: .vertical)
            Button(i18n.plan("Update availability", "更新可售日期")) {
                guard container.status != "RECEIVED" else { return }
                submit(["saleable-date"], method: "PATCH", permission: "purchasing.manage", body: [
                    "expectedVersion": .number(Double(container.warehouseSaleableVersion ?? 1)),
                    "saleableDate": availability.nilIfBlank.map(JSONValue.string) ?? .null,
                    "confirmed": .bool(confirmed), "evidence": .string(evidence.nilIfBlank ?? "")
                ])
            }
            .disabled(evidence.nilIfBlank == nil || evidence.count > 4000 ||
                (!availability.isEmpty && !CheckDates.isValid(availability)) ||
                (confirmed && availability.isEmpty && container.expectedWarehouseArrivalDate == nil))
        }
    }

    private var taxSection: some View {
        Section(i18n.plan("Purchase FET", "采购联邦消费税")) {
            Picker("SKU", selection: $lineId) {
                ForEach(container.lines) { row in
                    Text(row.sku.sku + " · \(row.qty) × " + row.unitCost).tag(row.id)
                }
            }
            if let line {
                LabeledContent(i18n.plan("FET per unit", "单件 FET"), value: line.fetPerUnit)
                if let confirmed = line.fetConfirmedAt { Text(AppFormat.shortDate(confirmed)) }
            }
            Picker(i18n.plan("Quote basis", "报价依据"), selection: $basis) {
                ForEach(["PENDING", "INCLUDED", "EXCLUDED"], id: \.self) { Text($0) }
            }
            Picker(i18n.plan("Responsibility", "税务处理"), selection: $responsibility) {
                ForEach(["PENDING", "EXEMPT", "ACCRUE", "NOT_APPLICABLE"], id: \.self) { Text($0) }
            }
            TextField(i18n.plan("Reason", "原因"), text: $reason, axis: .vertical)
            TextField(i18n.plan("Evidence", "凭证"), text: $proof, axis: .vertical)
            Picker(i18n.plan("Attachment", "附件"), selection: $attachment) {
                Text("—").tag("")
                ForEach(container.attachments ?? []) { Text($0.filename).tag($0.id) }
            }
            switch reviewIssue {
            case .invalidPrice:
                InlineErrorText(message: i18n.plan("Included FET cannot exceed the quote. Accrual requires a positive rate. Not applicable requires zero.", "含税报价不得低于税额。计提税率须为正，不适用时须为零。"))
            case .evidence:
                InlineErrorText(message: i18n.plan("Enter a reason and add evidence or select an attachment.", "请输入原因，并填写凭证或选择附件。"))
            case .length:
                InlineErrorText(message: i18n.plan("Limit reason and evidence to 2,000 characters each.", "原因和凭证各不超过 2,000 个字符。"))
            default: EmptyView()
            }
            Button(i18n.plan("Confirm FET treatment", "确认 FET 处理")) {
                guard let line, let updated = container.updatedAt, container.status != "RECEIVED", reviewIssue == nil else { return }
                submit(["lines", line.id, "fet"], method: "PATCH", permission: "fet.confirm", body: [
                    "expectedContainerUpdatedAt": .string(updated), "fetQuoteBasis": .string(basis),
                    "fetResponsibility": .string(responsibility), "fetReason": .string(reason.nilIfBlank ?? ""),
                    "fetEvidence": .string(proof.nilIfBlank ?? ""), "fetAttachmentId": attachment.nilIfBlank.map(JSONValue.string) ?? .null
                ])
            }.disabled(reviewIssue != nil || container.updatedAt == nil)
        }
    }

    private var billSection: some View {
        Section(i18n.plan("Opening invoice review", "期初账单复核")) {
            Picker(i18n.plan("Bill", "账单"), selection: $billId) {
                ForEach(bills) { bill in
                    Text([bill.vendor, bill.description, bill.category, bill.amount].compactMap { $0 }.joined(separator: " · "))
                        .tag(bill.id)
                }
            }
            TextField(i18n.plan("Supporting evidence", "证明材料"), text: $billEvidence, axis: .vertical)
            Toggle(i18n.plan("Retire this opening bill", "停用此期初账单"), isOn: $retire)
            Button(retire ? i18n.plan("Retire bill", "停用账单") : i18n.plan("Confirm bill", "确认账单"),
                   role: retire ? .destructive : nil) {
                guard canManage && bills.contains(where: { $0.id == billId }) else { return }
                submit(["costs", billId, "opening-review"], method: "POST", permission: "fet.confirm",
                       body: ["action": .string(retire ? "RETIRE" : "CONFIRM"), "evidence": .string(billEvidence)])
            }.disabled(billEvidence.nilIfBlank == nil || billEvidence.count > 2000 || billId.isEmpty)
        }
    }

    private func submit(_ path: [String], method: String, permission: String, body: [String: JSONValue]) {
        guard !busy, !reload, let session, session.isCurrent(auth), auth.user?.isDemo != true,
              auth.has(permission), auth.has("purchasing.view"), container.status != "CANCELLED" else { return }
        busy = true
        message = nil
        Task {
            defer { busy = false }
            guard session.isCurrent(auth) else { return }
            do {
                let _: EmptyResponse = try await APIClient.shared.request("/containers", pathSegments: [container.id] + path,
                    method: method, body: body, expectedServerURL: session.server)
                if session.isCurrent(auth) { completed() }
            } catch {
                guard session.isCurrent(auth) else { return }
                let status = (error as? APIError)?.status ?? 0
                reload = status == 0 || status == 409 || status == 408 || status >= 500
                message = error.localizedDescription
            }
        }
    }
}
