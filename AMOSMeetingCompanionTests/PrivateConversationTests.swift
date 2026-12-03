import XCTest
@testable import AMOSMeetingCompanion

@MainActor private final class PrivateFixtureEngine: PrivateConversationEngine {
    var available = true
    var resets = 0
    func respond(_ text: String, partial: @escaping @MainActor (String) -> Void) async throws { partial("Private answer") }
    func reset() { resets += 1 }
}
final class PrivateConversationTests: XCTestCase {
    @MainActor func testAnOldDraftCannotCrossCompaniesWhileWaitingForHistory() async throws {
        let f = ContinuityFixture()
        defer { ContinuityHTTPRegistry.shared.remove(f.host) }
        let model = ConversationModel(api:f.client(),token:{ _ in XCTFail("Stale input must not request access"); return "fixture" })
        model.configure(company:f.account.tenant,user:f.account.user); model.connected = true
        var waiting: CheckedContinuation<Bool,Never>?
        model.beforeInput = { await withCheckedContinuation { waiting = $0 } }
        let sending = Task { await model.send("Only for the old company") }
        while waiting == nil { await Task.yield() }
        model.configure(company:UUID().uuidString,user:UUID().uuidString); model.connected = true
        waiting?.resume(returning:true)
        let accepted = await sending.value
        XCTAssertFalse(accepted); XCTAssertTrue(model.state.messages.isEmpty)
        XCTAssertTrue(ContinuityHTTPRegistry.shared.requests(f.host).isEmpty)
        model.disconnect()
    }
    @MainActor func testPrivateConversationUsesOnlyTheInjectedLocalEngineAndPersistsNothing() async throws {
        let f = ContinuityFixture(), local = PrivateFixtureEngine()
        defer { ContinuityHTTPRegistry.shared.remove(f.host) }
        let directory = URL.temporaryDirectory.appending(path:UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let model = ConversationModel(api:f.client(),token:{ _ in XCTFail("Private mode requested hosted access"); return "fixture" },store:.init(directory:directory),privateEngine:local)
        model.configure(company:f.account.tenant,user:f.account.user)
        model.setContinuityContext(nil,managed:true,privateMode:true); model.speak = false
        await model.send("Keep this on the phone")
        for _ in 0..<20 { if !model.state.isBusy { break }; await Task.yield() }
        XCTAssertEqual(model.state.messages.map(\.text),["Keep this on the phone","Private answer"])
        XCTAssertTrue(ContinuityHTTPRegistry.shared.requests(f.host).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath:directory.path))
        model.newConversation(); XCTAssertTrue(model.state.messages.isEmpty)
        model.setContinuityContext(nil,managed:false,privateMode:false)
        XCTAssertTrue(model.state.messages.isEmpty); XCTAssertGreaterThan(local.resets,0)
        model.disconnect()
    }
    @MainActor func testUnavailablePrivateModelCannotFallBackToHostedChat() async {
        let f = ContinuityFixture(), local = PrivateFixtureEngine(); local.available = false
        defer { ContinuityHTTPRegistry.shared.remove(f.host) }
        let model = ConversationModel(api:f.client(),token:{ _ in XCTFail("No cloud fallback allowed"); return "fixture" },privateEngine:local)
        model.configure(company:f.account.tenant,user:f.account.user)
        model.setContinuityContext(nil,managed:true,privateMode:true)
        await model.send("Do not upload this")
        XCTAssertNotNil(model.error); XCTAssertTrue(model.state.messages.isEmpty)
        XCTAssertTrue(ContinuityHTTPRegistry.shared.requests(f.host).isEmpty)
        model.disconnect()
    }
}
