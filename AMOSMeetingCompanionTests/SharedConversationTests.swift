import XCTest
@testable import AMOSMeetingCompanion

final class SharedConversationTests: XCTestCase {
    func testCodingIdentityRejectsSubstitutionAndKeepsOldServersCompatible() throws {
        let f = ContinuityFixture()
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with:f.identity) as? [String:Any])
        json.removeValue(forKey:"coding_conversation_id")
        let old = try JSONDecoder().decode(ContinuityIdentity.self,from:f.json(json))
        try old.validate(f.account)
        XCTAssertNil(old.coding_conversation_id)
        json["coding_conversation_id"] = coding(f).uuidString
        try JSONDecoder().decode(ContinuityIdentity.self,from:f.json(json)).validate(f.account)
        json["coding_conversation_id"] = UUID().uuidString
        XCTAssertThrowsError(try JSONDecoder().decode(ContinuityIdentity.self,from:f.json(json)).validate(f.account))
    }

    func testRecallIsAnExplicitPinnedSessionChoiceAndAbsentForUnlinkedChat() async throws {
        let f = ContinuityFixture(), id = UUID().uuidString
        defer { ContinuityHTTPRegistry.shared.remove(f.host) }
        let api = f.client { _ in .init(data:f.json(["session_id":id,"mode":"conversation","websocket_path":"/api/v1/companion/sessions/\(id)/events"])) }
        let scope = ContinuityScope(origin:f.url.absoluteString,tenant:f.tenant,user:f.user,conversation:coding(f))
        for recall in [false,true] {
            let link = ContinuityLink(scope:scope,device:f.device,clearAfter:9,model:.included,sharedContext:recall ? true : nil)
            _ = try await api.conversationSession(token:"fixture",voice:.ames,link:link)
            let request = try XCTUnwrap(ContinuityHTTPRegistry.shared.requests(f.host).last)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with:XCTUnwrap(request.httpBody)) as? [String:Any])
            XCTAssertEqual(body["continuity_id"] as? String,coding(f).uuidString.lowercased())
            XCTAssertEqual(body["shared_context"] as? Bool,recall ? true : nil)
            XCTAssertEqual(body["voice"] as? String,"Ames")
            XCTAssertEqual(request.value(forHTTPHeaderField:"X-AMOS-Tenant"),f.tenant.uuidString.lowercased())
            XCTAssertEqual(request.value(forHTTPHeaderField:"X-AMOS-User"),f.user.uuidString.lowercased())
        }
        _ = try await api.conversationSession(token:"fixture",voice:.amos)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with:XCTUnwrap(ContinuityHTTPRegistry.shared.requests(f.host).last?.httpBody)) as? [String:Any])
        XCTAssertNil(body["shared_context"]); XCTAssertNil(body["continuity_id"])
    }

    func testOlderSavedLinksDecodeWithoutEnablingRecall() throws {
        let f = ContinuityFixture(), link = ContinuityLink(scope:f.scope,device:f.device,clearAfter:7,model:.frontier)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(link)) as? [String:Any])
        json.removeValue(forKey:"sharedContext")
        let restored = try JSONDecoder().decode(ContinuityLink.self,from:f.json(json))
        XCTAssertEqual(restored,link); XCTAssertNil(restored.sharedContext)
        var optedIn = link; optedIn.sharedContext = true
        XCTAssertNotEqual(restored,optedIn,"Changing recall must not resume a session with the preceding policy")
    }

    @MainActor func testHomeWorkAndCodingKeepSeparateDraftsModelsAndClearBoundaries() async throws {
        let f = ContinuityFixture(), directory = URL.temporaryDirectory.appending(path:UUID().uuidString)
        defer { ContinuityHTTPRegistry.shared.remove(f.host); try? FileManager.default.removeItem(at:directory) }
        let store = try ContinuityStore(directory:directory)
        let codingScope = ContinuityScope(origin:f.url.absoluteString,tenant:f.tenant,user:f.user,conversation:coding(f))
        try store.apply(.init(more:false,events:[.init(seq:9,event:f.event(text:"Coding history",conversation:coding(f)))]),scope:codingScope)
        let model = makeModel(f,store:store)
        model.configure(account:f.account); model.setEnabled(true); await model.refresh()
        XCTAssertFalse(model.sharedContext)
        model.draft = "Work draft"
        model.select(stream:.personal); await model.refresh(); XCTAssertEqual(model.draft,"")
        model.draft = "Home draft"
        model.select(stream:.coding); await model.refresh()
        XCTAssertEqual(model.scope,codingScope); XCTAssertEqual(model.rows.map(\.event.text),["Coding history"])
        model.draft = "Coding draft"; model.select(model:.frontier); await model.refresh(); await model.clearContext()
        XCTAssertEqual(try store.clearCursor(codingScope),9)
        XCTAssertEqual(try store.clearCursor(f.scope),0)
        model.select(stream:.company); await model.refresh()
        XCTAssertEqual(model.draft,"Work draft"); XCTAssertEqual(model.model,.included)
        model.select(stream:.personal); await model.refresh(); XCTAssertEqual(model.draft,"Home draft")
        model.select(stream:.coding); await model.refresh()
        XCTAssertEqual(model.draft,"Coding draft"); XCTAssertEqual(model.model,.frontier)
        model.configure(account:nil)
    }

    @MainActor func testRecallChangeReplacesLiveContextAndIsScopedToTheAccount() async throws {
        let f = ContinuityFixture(), directory = URL.temporaryDirectory.appending(path:UUID().uuidString)
        defer { ContinuityHTTPRegistry.shared.remove(f.host); try? FileManager.default.removeItem(at:directory) }
        let prefs = UserDefaults(suiteName:UUID().uuidString)!
        let model = makeModel(f,store:try ContinuityStore(directory:directory),preferences:prefs)
        let conversation = ConversationModel(api:PlatformClient(baseURL:f.url),token:{ _ in "fixture" },store:.init(directory:directory.appending(path:"sessions")))
        conversation.configure(company:f.account.tenant,user:f.account.user)
        var links: [ContinuityLink?] = []
        model.onContext = { [weak model] link, _ in
            guard let model else { return }; links.append(link)
            conversation.setContinuityContext(link,managed:model.enabled,privateMode:model.stream == .private)
        }
        model.configure(account:f.account); model.setEnabled(true); await model.refresh()
        conversation.connected = true; conversation.microphoneActive = true
        model.draft = "Keep my draft"
        model.setSharedContext(true); await model.refresh()
        XCTAssertTrue(model.sharedContext); XCTAssertEqual(links.compactMap { $0 }.last?.sharedContext,true)
        XCTAssertFalse(conversation.connected); XCTAssertFalse(conversation.microphoneActive)
        XCTAssertEqual(model.draft,"Keep my draft")
        model.configure(account:.init(tenant:UUID().uuidString,user:f.account.user))
        XCTAssertFalse(model.sharedContext); XCTAssertFalse(model.enabled); XCTAssertTrue(model.draft.isEmpty)
        model.configure(account:f.account); await model.refresh(); XCTAssertTrue(model.sharedContext)
        model.setEnabled(false); model.setEnabled(true); await model.refresh(); XCTAssertFalse(model.sharedContext)
        model.configure(account:nil); conversation.disconnect()
    }

    @MainActor func testRecallPreferenceCannotUploadPrivateDrafts() async throws {
        let f = ContinuityFixture(); defer { ContinuityHTTPRegistry.shared.remove(f.host) }
        let model = ContinuityModel(api:f.client(),token:{ _ in XCTFail("Private mode requested hosted access"); return "fixture" },store:nil,preferences:UserDefaults(suiteName:UUID().uuidString)!,monitorNetwork:false,deviceID:f.device)
        model.configure(account:f.account); model.setEnabled(true); model.select(stream:.private)
        model.draft = "Private on-device draft"
        model.setSharedContext(true); await model.refresh()
        XCTAssertTrue(model.sharedContext); XCTAssertNil(model.scope); XCTAssertEqual(model.draft,"Private on-device draft")
        let allowed = await model.authorizeInput(); XCTAssertTrue(allowed)
        try await Task.sleep(for:.milliseconds(20))
        XCTAssertTrue(ContinuityHTTPRegistry.shared.requests(f.host).isEmpty)
        model.configure(account:nil)
    }

    @MainActor func testOldServerCodingSelectionFailsWithoutSendingAnUnrecognizedConversation() async throws {
        let f = ContinuityFixture(), directory = URL.temporaryDirectory.appending(path:UUID().uuidString)
        defer { ContinuityHTTPRegistry.shared.remove(f.host); try? FileManager.default.removeItem(at:directory) }
        let model = makeModel(f,store:try ContinuityStore(directory:directory),supportsCoding:false)
        model.configure(account:f.account); model.setEnabled(true); await model.refresh()
        let before = ContinuityHTTPRegistry.shared.requests(f.host).count
        model.select(stream:.coding); await model.refresh()
        XCTAssertFalse(model.ready); XCTAssertNil(model.scope); XCTAssertTrue(model.notice?.contains("Coding") == true)
        XCTAssertEqual(ContinuityHTTPRegistry.shared.requests(f.host).count,before)
        model.select(stream:.company); await model.refresh(); XCTAssertTrue(model.ready)
        model.configure(account:nil)
    }

    private func coding(_ f: ContinuityFixture) -> UUID { ContinuityIdentity.conversation("coding",tenant:f.tenant,user:f.user) }
    @MainActor private func makeModel(_ f: ContinuityFixture,store:ContinuityStore,preferences:UserDefaults = UserDefaults(suiteName:UUID().uuidString)!,supportsCoding:Bool = true) -> ContinuityModel {
        var identity = try! JSONSerialization.jsonObject(with:f.identity) as! [String:Any]
        if supportsCoding { identity["coding_conversation_id"] = coding(f).uuidString }
        let encoded = f.json(identity)
        let api = f.client { request in
            switch request.url!.path {
            case "/api/v1/continuity/identity": return .init(data:encoded)
            case "/api/v1/continuity/events": return .init(data:f.page([]))
            case "/api/v1/worker-decisions": return .init(data:f.json(["decisions":[]]))
            case "/api/v1/continuity/jobs": return .init(data:f.json(["jobs":[]]))
            default: return .init(status:404,data:Data())
            }
        }
        return .init(api:api,token:{ _ in "fixture" },store:store,preferences:preferences,monitorNetwork:false,deviceID:f.device)
    }
}
