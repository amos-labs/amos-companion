import XCTest
@testable import AMOSMeetingCompanion

final class OperatorContextTests: XCTestCase {
    static func fixture(company: String = "company-a", schema: String = "amos.operator_context.v1", workspaceCompany: String? = nil) throws -> OperatorContext {
        let object: [String: Any] = ["schema": schema, "tenant_id": company,
            "workspace": ["schema":"amos.workflow_workspace.v1", "tenant_id":workspaceCompany ?? company,
                "mode":"focused", "revision":2, "package_keys":["rfp-capture"],
                "catalog":[["key":"rfp-capture","title":"RFP & capture","description":"Find opportunities.","readiness":"guided_setup"],
                           ["key":"finance-operations","title":"Finance operations","description":"Review finance.","readiness":"guided_setup"]]],
            "specialists":[["id":"mission-a","resource_kind":"mission","workflow_key":"rfp-capture","name":"Review RFP","status":"waiting_decision"],
                           ["id":"mission-b","resource_kind":"mission","workflow_key":"finance-operations","name":"Review invoices","status":"running"]],
            "truncated":false]
        return try JSONDecoder().decode(OperatorContext.self, from: JSONSerialization.data(withJSONObject: object))
    }
    func testContextRejectsWrongCompanyAndUnknownSchema() throws {
        XCTAssertThrowsError(try Self.fixture().validate(company: "company-b"))
        XCTAssertThrowsError(try Self.fixture(workspaceCompany: "company-b").validate(company: "company-a"))
        XCTAssertThrowsError(try Self.fixture(schema: "future.v2").validate(company: "company-a"))
    }
    func testProjectionRejectsLateResponseAfterCompanySwitchOrSignOut() throws {
        var projection = OperatorProjection()
        let old = projection.begin(company: "company-a")
        let current = projection.begin(company: "company-b")
        try projection.accept(Self.fixture(), request: old)
        if case .loaded = projection.state { XCTFail("Old company must never be rendered") }
        try projection.accept(Self.fixture(company: "company-b"), request: current)
        if case .loaded(let context) = projection.state { XCTAssertEqual(context.tenantID, "company-b") }
        else { XCTFail("Expected current company") }
        projection.clear()
        try projection.accept(Self.fixture(company: "company-b"), request: current)
        if case .idle = projection.state {} else { XCTFail("Sign out must invalidate all requests") }
    }
    func testOnlySelectedWorkflowAndItsWorkAreShown() throws {
        let context = try Self.fixture()
        XCTAssertEqual(context.selectedPackages.map(\.key), ["rfp-capture"])
        XCTAssertEqual(context.visibleWork.map(\.resourceID), ["mission-a"])
        XCTAssertEqual(context.visibleWork.first?.statusLabel, "Needs a decision")
    }
    func testNetworkFailureIsNotAnEmptyWorkList() {
        var projection = OperatorProjection()
        let request = projection.begin(company: "company-a")
        projection.fail("Network unavailable", request: request)
        if case .failed(let message) = projection.state { XCTAssertEqual(message, "Network unavailable") }
        else { XCTFail("Must display failure, not no work") }
    }
    func testViewerRejectsCrossOriginCredentialsAndPlainHTTP() throws {
        let base = URL(string: "https://app.amoslabs.com")!
        for unsafe in ["http://app.amoslabs.com/report", "https://other.example/report", "https://user:secret@app.amoslabs.com/report", "https://app.amoslabs.com:8443/report"] {
            XCTAssertThrowsError(try ViewerReference(url: URL(string: unsafe)!, platform: base))
        }
        let reference = try ViewerReference(url: URL(string: "https://app.amoslabs.com/report?reference=test")!, platform: base)
        XCTAssertFalse(reference.allowsNavigation(to: URL(string: "https://other.example/redirect")!))
        XCTAssertTrue(reference.allowsNavigation(to: base.appending(path: "report/page2")))
    }
}
