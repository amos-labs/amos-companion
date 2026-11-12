import Foundation

struct OperatorContext: Decodable, Sendable {
    let schema: String
    let tenantID: String
    let workspace: WorkflowWorkspace
    let specialists: [WorkflowWorkItem]
    let truncated: Bool
    enum CodingKeys: String, CodingKey { case schema, workspace, specialists, truncated; case tenantID = "tenant_id" }
    func validate(company: String) throws {
        guard tenantID == company, workspace.tenantID == company else { throw APIError(status: 0, code: "company_mismatch") }
        guard schema == "amos.operator_context.v1", workspace.schema == "amos.workflow_workspace.v1" else {
            throw APIError(status: 0, code: "unsupported_context")
        }
    }
    var selectedPackages: [WorkflowPackage] { workspace.catalog.filter { workspace.packageKeys.contains($0.key) } }
    var visibleWork: [WorkflowWorkItem] { specialists.filter { workspace.packageKeys.contains($0.workflowKey) } }
}
struct WorkflowWorkspace: Decodable, Sendable {
    let schema: String
    let tenantID: String
    let mode: String
    let revision: Int
    let packageKeys: [String]
    let catalog: [WorkflowPackage]
    let requiresReview: Bool?
    enum CodingKeys: String, CodingKey {
        case schema, mode, revision, catalog
        case tenantID = "tenant_id", packageKeys = "package_keys", requiresReview = "requires_review"
    }
}
struct WorkflowPackage: Decodable, Sendable, Identifiable {
    let key: String
    let title: String
    let description: String
    let readiness: String
    var id: String { key }
}
struct WorkflowWorkItem: Decodable, Sendable, Identifiable {
    let resourceKind: String
    let resourceID: String
    let workflowKey: String
    let name: String
    let status: String
    let requiresWorkflowReview: Bool?
    var id: String { "\(resourceKind):\(resourceID)" }
    var statusLabel: String {
        switch status {
        case "waiting_decision": return "Needs a decision"
        case "running", "executing": return "In progress"
        case "completed", "succeeded", "done": return "Done"
        case "blocked": return "Blocked"
        case "paused": return "Paused"
        case "draft": return "Draft"
        case "cancelled", "canceled": return "Cancelled"
        default: return status.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
    enum CodingKeys: String, CodingKey {
        case name, status
        case resourceKind = "resource_kind", resourceID = "id", workflowKey = "workflow_key"
        case requiresWorkflowReview = "requires_workflow_review"
    }
}

/// Request epochs stop late responses from a previous company reappearing.
struct OperatorProjection {
    enum State { case idle, loading, loaded(OperatorContext), failed(String) }
    private(set) var state: State = .idle
    private(set) var company: String?
    private var requestID = UUID()
    mutating func begin(company: String) -> UUID {
        self.company = company; requestID = UUID(); state = .loading
        return requestID
    }
    mutating func accept(_ context: OperatorContext, request: UUID) throws {
        guard request == requestID, let company else { return }
        try context.validate(company: company)
        state = .loaded(context)
    }
    mutating func fail(_ message: String, request: UUID) {
        guard request == requestID else { return }; state = .failed(message)
    }
    mutating func clear() { company = nil; requestID = UUID(); state = .idle }
}
