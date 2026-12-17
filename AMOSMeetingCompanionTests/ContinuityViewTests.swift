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
        var identity = try XCTUnwrap(JSONSerialization.jsonObject(with:f.identity) as? [String:Any])
        identity["coding_conversation_id"] = ContinuityIdentity.conversation("coding",tenant:f.tenant,user:f.user).uuidString
        let identityData = f.json(identity)
        let api = f.client { request in
            switch request.url!.path {
            case "/api/v1/continuity/identity": return .init(data:identityData)
            case "/api/v1/continuity/events":
                let conversation = URLComponents(url:request.url!,resolvingAgainstBaseURL:false)?.queryItems?.first { $0.name == "conversation_id" }?.value
                return .init(data:f.page(conversation == f.company.uuidString.lowercased() ? rows : []))
            case "/api/v1/worker-decisions": return .init(data:f.json(["decisions":[card]]))
            case "/api/v1/continuity/jobs":
                if request.url!.query?.contains(f.company.uuidString.lowercased()) != true { return .init(data:f.json(["jobs":[]])) }
                return .init(data:f.json(["jobs":[[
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
        let conversation = model.conversation
        conversation.microphoneActive = true
        conversation.microphoneLevel(0.45)
        try await render(CompanionHomeView(model:model).preferredColorScheme(.dark), name:"Speak now")
        conversation.partial = "Could you check the Friday proposal?"
        try await render(CompanionHomeView(model:model).preferredColorScheme(.dark), name:"Hearing you")
        conversation.partial = ""
        conversation.state.activeResponseID = "preview"
        conversation.state.messages.append(.init(id:"preview",role:"assistant",
            text:"**Friday’s proposal** is ready for review.\n\n* The budget is unchanged.\n* The client needs the timeline by noon.\n\nI’d send the revised timeline first, then confirm who will present.",
            status:"streaming"))
        try await render(CompanionHomeView(model:model).preferredColorScheme(.dark),name:"Live answer") { window in
            try await self.checkTypingAndStreaming(in: window, model: model)
        }
        conversation.state = ConversationState()
        conversation.pauseMicrophone()
        try await render(ContentView(model:model),name:"Inactive privacy cover")
        try await render(NavigationStack { List { WorkerDecisionCard(model:model,row:decision,expanded:true); WorkerReportSection(model:model) }.navigationTitle("Worker recovery") }.preferredColorScheme(.dark),name:"Worker recovery card")
        XCTAssertFalse(ContinuityHTTPRegistry.shared.requests(f.host).contains { $0.url!.path.hasSuffix("/choice") },"Rendering a card must never approve it")
        model.continuity.setSharedContext(true); await model.continuity.refresh()
        try await render(AccountView(model:model).preferredColorScheme(.dark),name:"Shared-context account settings")
        model.continuity.select(stream:.coding); await model.continuity.refresh()
        XCTAssertTrue(model.continuity.ready)
        try await render(CompanionHomeView(model:model).preferredColorScheme(.dark),name:"Coding conversation and recall")
        model.continuity.configure(account:nil); model.conversation.disconnect()
    }
    @MainActor private func checkTypingAndStreaming(in window: UIWindow, model: CompanionModel) async throws {
        func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
        let fields = descendants(window).filter { $0 is UITextField || $0 is UITextView }
        let field = try XCTUnwrap(fields.last(where: { $0.canBecomeFirstResponder }))
        XCTAssertTrue(field.becomeFirstResponder())
        try await Task.sleep(for:.milliseconds(650))
        (field as? UIKeyInput)?.insertText("Keep my draft")
        try await Task.sleep(for:.milliseconds(450))
        let typed = UIGraphicsImageRenderer(size:window.bounds.size).image { _ in window.drawHierarchy(in:window.bounds,afterScreenUpdates:true) }
        let key = XCTAttachment(image:typed); key.name = "Keyboard up"; key.lifetime = .keepAlways; add(key)
        let hide = try XCTUnwrap(descendants(window).compactMap { $0 as? UIButton }.first {
            $0.accessibilityIdentifier == "hideConversationKeyboard"
        })
        XCTAssertEqual(hide.accessibilityLabel, "Hide keyboard")
        XCTAssertTrue(hide.isAccessibilityElement)
        XCTAssertTrue(hide.isEnabled)
        hide.sendActions(for: .primaryActionTriggered)
        try await Task.sleep(for:.milliseconds(550))
        XCTAssertFalse(field.isFirstResponder)
        XCTAssertEqual((field as? UITextView)?.text ?? (field as? UITextField)?.text, "Keep my draft")
        XCTAssertEqual(model.messageDraft, "Keep my draft")
        let reply = model.conversation
        let before = reply.state.messages[0].text
        for step in 1...6 {
            reply.state.messages[0].text += "\n\nStep \(step). Confirm the budget and send the revised timeline for review before Friday."
            try await Task.sleep(for: .milliseconds(100))
        }
        try await Task.sleep(for: .milliseconds(350))
        let scroll = try XCTUnwrap(descendants(window).compactMap { $0 as? UIScrollView }
            .filter { !($0 is UITextView) && $0.contentSize.height > $0.bounds.height + 60 }
            .max { $0.contentSize.height < $1.contentSize.height })
        let gap = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height - scroll.contentOffset.y
        XCTAssertLessThanOrEqual(gap, 15, "The latest words must stay visible as a reply grows")
        let screenshot = UIGraphicsImageRenderer(size:window.bounds.size).image { _ in window.drawHierarchy(in:window.bounds,afterScreenUpdates:true) }
        let live = XCTAttachment(image:screenshot); live.name = "Growing reply"; live.lifetime = .keepAlways; add(live)
        reply.state.messages[0].text = before
        try await Task.sleep(for: .milliseconds(250))
    }

    @MainActor private func render<V: View>(_ view: V, name: String,
        exercise: (@MainActor (UIWindow) async throws -> Void)? = nil) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene:scene)
        window.frame = scene.screen.bounds; window.overrideUserInterfaceStyle = .dark
        let controller = UIHostingController(rootView:view)
        window.rootViewController = controller; window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        try await Task.sleep(for:.milliseconds(200)); controller.view.layoutIfNeeded()
        try await exercise?(window)
        let image = UIGraphicsImageRenderer(size:window.bounds.size).image { _ in window.drawHierarchy(in:window.bounds,afterScreenUpdates:true) }
        XCTAssertGreaterThan(image.size.width,300); XCTAssertGreaterThan(image.size.height,600)
        let attachment = XCTAttachment(image:image); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}
