import SwiftUI

struct PlanningReviewScreen: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    let run: PlanningRun
    let onChange: (PlanningRun) -> Void

    @State private var answers: [PlanningRisk.Key: PlanningAcknowledgement] = [:]
    @State private var reason = ""
    @State private var pending: PlanningReview?
    @State private var confirmation: String?
    @State private var error: String?
    @State private var busy = false
    @State private var changed = false

    private var reviewer: Bool {
        auth.has("replenishment.review") && run.canReview(as: auth.user?.id)
    }

    private var canApprove: Bool {
        reviewer && (run.uniqueRisks.isEmpty || auth.has("replenishment.evidence.view")) &&
            (auth.has("replenishment.cost.view") || !run.uniqueRisks.contains(where: \.requiresCost))
    }

    private func title(_ action: String) -> String {
        switch action {
        case "submit": return i18n.plan("Submit for review", "提交复核")
        case "approve": return i18n.plan("Approve snapshot", "批准快照")
        default: return i18n.plan("Return for changes", "退回修改")
        }
    }

    private func draft(_ action: String) -> PlanningReview? {
        guard !changed, auth.has("replenishment.view") else { return nil }
        if action == "submit" && !auth.has("replenishment.submit") { return nil }
        if action == "approve" && !canApprove { return nil }
        if action == "return" && !reviewer { return nil }
        return PlanningReview(run, decision: action, reason: reason, answers: answers)
    }

    var body: some View {
        Form {
            Section {
                Text(run.id).font(.caption.monospaced())
                LabeledContent(i18n.plan("Total groups", "全部分组"), value: String(run.result.count))
                LabeledContent(i18n.plan("Risks to acknowledge", "需确认的风险"), value: String(run.uniqueRisks.count))
                Text(i18n.plan("The decision applies to all groups, including those hidden by filters.",
                               "该决定适用于所有分组，包括被筛选隐藏的分组。")).foregroundStyle(Theme.muted)
                TextField(i18n.plan("Reason", "原因"), text: $reason, axis: .vertical).lineLimit(2...6)
            }
            if reviewer, !run.uniqueRisks.isEmpty {
                if canApprove {
                    ForEach(run.uniqueRisks, id: \.key) { risk in acknowledgement(risk) }
                } else {
                    Text(i18n.plan("Evidence or cost access is required for these exceptions.", "确认这些异常需要凭证或成本查看权限。"))
                }
            }
            if let error { InlineErrorText(message: error) }
            Section {
                if run.status != "SUBMITTED", auth.has("replenishment.submit") { actionButton("submit") }
                if reviewer {
                    actionButton("approve")
                    actionButton("return")
                }
                if busy { ProgressView() }
            }
        }
        .disabled(busy)
        .interactiveDismissDisabled(busy)
        .navigationTitle(i18n.plan("Snapshot review", "快照复核"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(i18n.plan("Close", "关闭")) { dismiss() }.disabled(busy)
            }
        }
        .confirmationDialog(i18n.plan("Apply to the entire snapshot?", "应用于整个快照？"), isPresented: Binding(
            get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
        ), titleVisibility: .visible) {
            if let selection = confirmation {
                Button(title(selection)) { Task { await perform(selection) } }
            }
        }
    }

    private func actionButton(_ action: String) -> some View {
        Button(title(action)) { confirmation = action }.disabled(draft(action) == nil)
    }

    private func answer(_ risk: PlanningRisk) -> Binding<PlanningAcknowledgement> {
        Binding(get: {
            answers[risk.key] ?? PlanningAcknowledgement(groupId: risk.groupId ?? "", code: risk.code,
                                                          sourceId: risk.sourceId, reason: "", evidence: "")
        }, set: { answers[risk.key] = $0 })
    }

    private func acknowledgement(_ risk: PlanningRisk) -> some View {
        let value = answer(risk)
        return Section {
            Text(risk.message ?? risk.code)
            PlanningSourceLink(document: risk.sourceDocument, reference: risk.sourceId)
            TextField(i18n.plan("Decision reason", "处理原因"), text: value.reason, axis: .vertical)
            TextField(i18n.plan("Evidence", "凭证依据"), text: value.evidence, axis: .vertical)
            if risk.requiresHandling {
                Picker(i18n.plan("Shortage handling", "缺货处理"), selection: value.handling) {
                    Text(i18n.plan("Choose", "请选择")).tag(String?.none)
                    Text(i18n.plan("Retain", "保留")).tag(String?("RETAIN"))
                    Text(i18n.plan("Lost forecast", "预测流失")).tag(String?("LOST_FORECAST"))
                    Text(i18n.plan("Approved delivery date", "已批准交期")).tag(String?("APPROVED_DELIVERY"))
                }
            }
        } header: { Text((risk.groupId ?? "") + " · " + risk.code) }
    }

    private func perform(_ action: String) async {
        guard !busy, var body = draft(action) else { return }
        let session = AppSessionIdentity(auth)
        busy = true
        error = nil
        defer { busy = false }
        var previous = pending
        previous?.idempotencyKey = ""
        if previous == body, let pending { body.idempotencyKey = pending.idempotencyKey }
        else { body.idempotencyKey = UUID().uuidString }
        pending = body
        do {
            // Validate the entire snapshot immediately before any side effect.
            let current = try await ReplenishmentAPI.run(run.id)
            guard session.isCurrent(auth), !Task.isCancelled, draft(action) != nil else { return }
            guard current.id == run.id, current.warehouseId == run.warehouseId,
                  current.snapshotHash == run.snapshotHash, current.status == run.status,
                  current.submittedById == run.submittedById, action == "return" || current.eligible else {
                changed = true
                error = i18n.plan("This plan changed. Close and refresh before continuing.", "计划状态已变更，请关闭后刷新。")
                return
            }
            let next = try await ReplenishmentAPI.review(run.id, body: body)
            guard session.isCurrent(auth), !Task.isCancelled else { return }
            guard next.id == run.id, next.warehouseId == run.warehouseId, next.snapshotHash == run.snapshotHash else {
                throw URLError(.cannotParseResponse)
            }
            pending = nil
            onChange(next)
        } catch { if session.isCurrent(auth) { self.error = error.localizedDescription } }
    }
}
