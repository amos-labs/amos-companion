import SwiftUI

struct CodingJobsView: View {
    let model: CompanionModel
    @State private var jobs: [CodingJobSummary] = []
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("Worker decisions for this company", isOn: Binding(
                        get: { model.decisionInboxEnabled }, set: { model.setDecisionInbox($0) }))
                }
                if model.decisionInboxEnabled { WorkerDecisionSection(model: model); WorkerReportSection(model:model) }
                Section {
                    Text("Review coding jobs shared from your computer. No meeting or microphone is needed.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if loading && jobs.isEmpty { ProgressView("Loading jobs…") }
                if let error { Section { Text(error).foregroundStyle(.red) } }
                if !loading && jobs.isEmpty && error == nil {
                    ContentUnavailableView("No coding jobs yet", systemImage: "chevron.left.forwardslash.chevron.right",
                        description: Text("Connect phone review in AMOS on your computer, then sync a job to this account and company."))
                }
                ForEach(jobs) { job in
                    NavigationLink {
                        CodingJobDetailView(model: model, id: job.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 7) {
                            Text(job.title).font(.headline).lineLimit(3)
                            Text("\(job.providerLabel) · \(job.status)").font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 5)
                    }
                }
            }
            .navigationTitle("Coding")
            .toolbar { ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await refresh() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }.disabled(loading)
            } }
            .refreshable { await refresh() }
            .task { await refresh() }
        }
    }

    @MainActor private func refresh() async {
        guard !loading else { return }
        loading = true; error = nil
        defer { loading = false }
        do { jobs = try await model.codingJobs() }
        catch is CancellationError { }
        catch {
            if let failure = error as? APIError, [401, 403, 404].contains(failure.status) { jobs = [] }
            self.error = codingReviewError(error)
        }
    }
}

private struct CodingJobDetailView: View {
    let model: CompanionModel
    let id: String
    @State private var review: CodingJobReview?
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        List {
            if loading && review == nil { ProgressView("Loading review…") }
            if let error { Section { Text(error).foregroundStyle(.red) } }
            if let review {
                Section {
                    Text(review.title).font(.headline).textSelection(.enabled)
                    LabeledContent("Provider", value: review.providerLabel)
                    LabeledContent("Status", value: review.status)
                }
                Section("Summary") { Text(review.summary.isEmpty ? "No summary yet." : review.summary).textSelection(.enabled) }
                Section("Checks") {
                    if review.checks.isEmpty { Text("No check results recorded.").foregroundStyle(.secondary) }
                    ForEach(Array(review.checks.enumerated()), id: \.offset) { _, check in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(check.command).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                            Text(check.status).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Section("Patch") {
                    if let patch = review.patch, !patch.isEmpty {
                        ScrollView(.horizontal) {
                            Text(verbatim: patch).font(.system(.caption2, design: .monospaced))
                                .fixedSize(horizontal: true, vertical: false).textSelection(.enabled)
                        }
                    } else {
                        Text("No patch was shared for this job. Review any local changes on the computer.").foregroundStyle(.secondary)
                    }
                }
                Section { Text("This is a saved review from your computer. Its summary and checks are reported by the computer. Reviewing here does not run commands, apply changes, or approve work.").font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Job review").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) {
            Button { Task { await refresh() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }.disabled(loading)
        } }
        .refreshable { await refresh() }
        .task(id: id) { await refresh() }
    }

    @MainActor private func refresh() async {
        guard !loading else { return }
        loading = true; error = nil
        defer { loading = false }
        do { review = try await model.codingJob(id: id) }
        catch is CancellationError { }
        catch {
            if let failure = error as? APIError, [401, 403, 404].contains(failure.status) { review = nil }
            self.error = codingReviewError(error)
        }
    }
}

private func codingReviewError(_ error: Error) -> String {
    if let failure = error as? APIError {
        switch failure.status {
        case 401: return "Your AMOS sign-in expired. Sign out and sign in again."
        case 403: return "This account cannot access this coding review."
        case 404: return "This review is unavailable. It may not have synced to this company yet."
        default: break
        }
    }
    return "Could not load the coding review. Check your connection and try again."
}

struct WorkerDecisionSection: View {
    let model: CompanionModel
    var body: some View {
        Section("Worker decisions · " + (model.continuity.personal ? "Personal" : model.selectedCompany)) {
            if let notice = model.decisionNotice { Text(notice).foregroundStyle(.secondary) }
            if model.workerDecisions.isEmpty && model.decisionNotice == nil { Text("No worker decisions").foregroundStyle(.secondary) }
            ForEach(model.workerDecisions) { row in WorkerDecisionCard(model:model,row:row) }
        }
    }
}

struct WorkerDecisionCard: View {
    let model: CompanionModel
    let row: WorkerDecision
    @State private var expanded = false
    init(model: CompanionModel, row: WorkerDecision, expanded: Bool = false) {
        self.model = model; self.row = row; _expanded = State(initialValue:expanded)
    }
    private var reviewing: Bool { model.workerDecisionsModel.review?.decision.id == row.id }
    var body: some View {
        DisclosureGroup(isExpanded:Binding(get:{ expanded },set:{ value in
            if value, let active = model.workerDecisionsModel.review, active.decision.id != row.id { model.workerDecisionsModel.cancel() }
            expanded = value
        })) {
            VStack(alignment:.leading,spacing:12) {
                Text(model.continuity.personal ? "Personal — linked to " + model.selectedCompany : model.selectedCompany).font(.headline)
                Text("Allow an isolated disposable PostgreSQL test database to run these exact checks.")
                ForEach(Array(row.spec.checks.enumerated()),id:\.offset) { item in Text(item.element).font(.body.monospaced()).textSelection(.enabled) }
                LabeledContent("Base commit",value:String(row.spec.base.prefix(12)))
                Text("Patch fingerprint: " + String(row.spec.patch_sha256.prefix(12))).font(.caption.monospaced())
                Text(row.spec.patch_sha256).font(.caption2.monospaced()).textSelection(.enabled)
                Text("Expires ") + Text(Date(timeIntervalSince1970:row.spec.expires_at),style:.relative)
                if reviewing {
                    Label(model.workerDecisionsModel.review?.phase == .awaiting ? "Listening for your decision" : "Reading the exact request",systemImage:"mic.fill")
                    Button("Cancel voice review",role:.cancel) { model.workerDecisionsModel.cancel() }
                } else if row.needsReview {
                    HStack {
                        Button("Approve (Face ID)",systemImage:"faceid") {
                            Task { await model.workerDecisionsModel.decideSilently(row,approve:true) }
                        }.buttonStyle(.borderedProminent)
                        Button("Decline",role:.destructive) {
                            Task { await model.workerDecisionsModel.decideSilently(row,approve:false) }
                        }.buttonStyle(.bordered)
                    }.disabled(!model.workerDecisionsModel.canDecideSilently(row))
                    Button("Review by voice") {
                        Task { await model.workerDecisionsModel.begin(row,company:model.continuity.personal ? "Personal linked to " + model.selectedCompany : model.selectedCompany) }
                    }.disabled(!model.workerDecisionsModel.handsFree || model.workerDecisionsModel.busy || model.conversation.state.isBusy || !model.continuity.ready)
                    if model.workerDecisionsModel.primaryKeyID?() == nil {
                        Text("Use Sign in with AMOS to approve or decline on this iPhone.").font(.footnote).foregroundStyle(.secondary)
                    }
                    Link("Review on AMOS Web",destination:model.api.baseURL.appending(path:"worker-decisions/\(row.id.uuidString.lowercased())"))
                        .simultaneousGesture(TapGesture().onEnded { model.workerDecisionsModel.cancel() })
                }
            }.padding(.vertical,8)
        } label: {
            VStack(alignment:.leading,spacing:5) {
                Text("Job " + row.spec.job_id)
                Text(row.statusLabel).font(.caption)
            }
        }.onDisappear { if reviewing { model.workerDecisionsModel.cancel() } }
    }
}

struct WorkerReportSection: View {
    let model: CompanionModel
    var body: some View {
        Section("Worker-reported activity") {
            if model.continuity.jobs.isEmpty { Text("No workstation reports in this conversation.").foregroundStyle(.secondary) }
            ForEach(model.continuity.jobs) { report in
                VStack(alignment:.leading,spacing:8) {
                    Text("Job " + report.job_id).font(.headline)
                    Text(report.summary)
                    Text("Worker reports: " + report.status.replacingOccurrences(of:"_",with:" ") + " · " + report.stage).font(.caption)
                    if let date = report.reportDate { Text("Last workstation report: ") + Text(date,style:.relative) }
                    else { Text("Report time unavailable").font(.caption).foregroundStyle(.secondary) }
                    if let instruction = report.last_instruction {
                        Text(instruction == "queued" ? "Your instruction is saved for the workstation." : instruction == "received" ? "The existing worker received your instruction." : instruction == "closed" ? "The worker has finished accepting guidance." : "Instruction status is unavailable. Refresh for the latest receipt.")
                            .font(.footnote)
                    }
                    Text("This is a workstation report, not an independent code review or delivery receipt.").font(.caption).foregroundStyle(.secondary)
                    ForEach(Array(report.checks.enumerated()),id:\.offset) { item in
                        VStack(alignment:.leading) {
                            Text(item.element.command).font(.caption.monospaced())
                            Text(item.element.status + (item.element.exit_code.map { " · exit \($0)" } ?? "")).font(.caption)
                        }
                    }
                }.padding(.vertical,8)
            }
        }
    }
}
