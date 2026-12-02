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
                if model.decisionInboxEnabled { WorkerDecisionSection(model: model) }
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
        Section("Worker decisions · " + model.selectedCompany) {
            if let notice = model.decisionNotice { Text(notice).foregroundStyle(.secondary) }
            if model.workerDecisions.isEmpty && model.decisionNotice == nil { Text("No worker decisions").foregroundStyle(.secondary) }
            ForEach(model.workerDecisions) { row in
                DisclosureGroup {
                    Text("Start a disposable PostgreSQL database and run these checks.")
                    ForEach(Array(row.spec.checks.enumerated()), id: \.offset) { item in Text(item.element).font(.body.monospaced()) }
                    Text("Base commit: " + row.spec.base).textSelection(.enabled)
                    Text("Patch SHA-256: " + row.spec.patch_sha256).textSelection(.enabled)
                    Text(Date(timeIntervalSince1970: row.spec.expires_at), style: .relative)
                    if row.needsReview {
                        Link("Review and decide", destination: model.api.baseURL.appending(path: "worker-decisions/\(row.id.uuidString.lowercased())"))
                    }
                } label: {
                    VStack(alignment: .leading) {
                        Text("Job " + row.spec.job_id)
                        Text(row.status.replacingOccurrences(of: "_", with: " ")).font(.caption)
                    }
                }
            }
        }
    }
}
