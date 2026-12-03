import XCTest
import SwiftUI
import UIKit
@testable import AMOSMeetingCompanion

private final class PreviewLoginStorage: LoginStorage, @unchecked Sendable {
    private let lock = NSLock(); private var value: StoredLogin?
    init(_ value: StoredLogin) { self.value = value }
    func read() throws -> StoredLogin? { lock.lock(); defer { lock.unlock() }; return value }
    func save(_ login: StoredLogin) throws { lock.lock(); defer { lock.unlock() }; value = login }
    func clear() { lock.lock(); defer { lock.unlock() }; value = nil }
}

final class ContinuityViewTests: XCTestCase {
    @MainActor func testSharedConversationAndRecoveryCardRenderWithSyntheticData() async throws {
        let f = ContinuityFixture(), decision = f.decision()
        let directory = URL.temporaryDirectory.appending(path:UUID().uuidString)
        defer { ContinuityHTTPRegistry.shared.remove(f.host); try? FileManager.default.removeItem(at:directory) }
        let rows: [ContinuityRow] = [
            .init(seq:1,event:f.event(text:"Keep the handoff draft for Tuesday.")),
            .init(seq:2,event:f.event(text:"The draft is set for Tuesday. The workstation is checking the risks section.",kind:"assistant"))]
        let card = try JSONSerialization.jsonObject(with:f.decisionData(decision))
        let api = f.client { request in
            switch request.url!.path {
            case "/api/v1/continuity/identity": return .init(data:f.identity)
            case "/api/v1/continuity/events": return .init(data:f.page(rows))
            case "/api/v1/worker-decisions": return .init(data:f.json(["decisions":[card]]))
            case "/api/v1/continuity/jobs": return .init(data:f.json(["jobs":[[
                "device_id":f.device.uuidString,"conversation_id":f.company.uuidString,"job_id":decision.spec.job_id,"revision":3,
                "status":"awaiting_decision","stage":"verification","summary":"The draft is ready. Verification needs an isolated test database.",
                "checks":[],"reported_at":ISO8601DateFormatter().string(from:Date().addingTimeInterval(-30)),"last_instruction":"queued"]]]))
            default: return .init(status:404,data:Data())
            }
        }
        let membership = CompanyMembership(userID:f.user.uuidString,tenantID:f.tenant.uuidString,tenantName:"AMOS Demo",tenantSlug:"amos-demo",role:"owner",isActive:true)
        let login = LoginResponse(userID:f.user.uuidString,tenantID:f.tenant.uuidString,tenantSlug:"amos-demo",role:"owner",tenants:[membership],accessToken:"disposable-preview",refreshToken:"disposable-preview",expiresIn:3600)
        let storage = PreviewLoginStorage(.init(host:f.url.absoluteString,response:login,expiresAt:Date().addingTimeInterval(3600)))
        let model = CompanionModel(api:api,loginStorage:storage,continuityStore:try ContinuityStore(directory:directory),preferences:UserDefaults(suiteName:UUID().uuidString)!,monitorNetwork:false)
        for _ in 0..<100 { if model.screen == .room { break }; try await Task.sleep(for:.milliseconds(10)) }
        XCTAssertEqual(model.screen,.room)
        model.setDecisionInbox(true); await model.refreshDecisions()
        XCTAssertTrue(model.continuity.ready); XCTAssertEqual(model.continuity.rows.count,2)
        try await render(CompanionHomeView(model:model).preferredColorScheme(.dark),name:"Shared conversation")
        try await render(ContentView(model:model),name:"Inactive privacy cover")
        try await render(NavigationStack { List { WorkerDecisionCard(model:model,row:decision,expanded:true); WorkerReportSection(model:model) }.navigationTitle("Worker recovery") }.preferredColorScheme(.dark),name:"Worker recovery card")
        XCTAssertFalse(ContinuityHTTPRegistry.shared.requests(f.host).contains { $0.url!.path.hasSuffix("/choice") },"Rendering a card must never approve it")
        model.continuity.configure(account:nil); model.conversation.disconnect()
    }
    @MainActor private func render<V: View>(_ view: V, name: String) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene:scene)
        window.frame = scene.screen.bounds; window.overrideUserInterfaceStyle = .dark
        let controller = UIHostingController(rootView:view)
        window.rootViewController = controller; window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        try await Task.sleep(for:.milliseconds(200)); controller.view.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(size:window.bounds.size).image { _ in window.drawHierarchy(in:window.bounds,afterScreenUpdates:true) }
        XCTAssertGreaterThan(image.size.width,300); XCTAssertGreaterThan(image.size.height,600)
        let attachment = XCTAttachment(image:image); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}
