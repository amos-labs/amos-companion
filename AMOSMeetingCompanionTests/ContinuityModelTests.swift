import XCTest
@testable import AMOSMeetingCompanion

final class ContinuityModelTests: XCTestCase {
    @MainActor func testBothReadsStartAfterTheFeedAndBlockInputUntilBothPass() async throws {
        let f = ContinuityFixture(), directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { ContinuityHTTPRegistry.shared.remove(f.host); try? FileManager.default.removeItem(at: directory) }
        let started = expectation(description: "Both reads start before either completes")
        started.expectedFulfillmentCount = 2
        let api = f.client { request in
            switch request.url!.path {
            case "/api/v1/continuity/identity": return .init(data: f.identity)
            case "/api/v1/continuity/events": return .init(data: f.page([]))
            case "/api/v1/worker-decisions", "/api/v1/continuity/jobs":
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-AMOS-Tenant"), f.tenant.uuidString.lowercased())
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-AMOS-User"), f.user.uuidString.lowercased())
                started.fulfill()
                return .init(data: f.json(["decisions": [], "jobs": []]), delay: 0.3, beforeDelivery: {
                    let requests = ContinuityHTTPRegistry.shared.requests(f.host)
                    XCTAssertEqual(Set(requests.map { $0.url!.lastPathComponent }),
                                   ["identity", "events", "worker-decisions", "jobs"])
                })
            default: return .init(status: 404, data: Data())
            }
        }
        let model = ContinuityModel(api: api, token: { _ in "fixture" }, store: try ContinuityStore(directory: directory),
                                    preferences: UserDefaults(suiteName: UUID().uuidString)!, monitorNetwork: false, deviceID: f.device)
        model.configure(account: f.account)
        model.setEnabled(true)
        await fulfillment(of: [started], timeout: 3)
        XCTAssertFalse(model.canInput)
        XCTAssertTrue(model.syncing)
        await model.refresh()
        XCTAssertTrue(model.canInput)
        let paths = ContinuityHTTPRegistry.shared.requests(f.host).map { $0.url!.lastPathComponent }
        XCTAssertEqual(Array(paths.prefix(2)), ["identity", "events"])
        XCTAssertEqual(Set(paths.dropFirst(2)), ["worker-decisions", "jobs"])
        model.configure(account: nil)
    }

    @MainActor func testConcurrentSyncPrioritizesRevocationOverATransientFailure() async throws {
        let f = ContinuityFixture(), directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { ContinuityHTTPRegistry.shared.remove(f.host); try? FileManager.default.removeItem(at: directory) }
        let store = try ContinuityStore(directory: directory)
        let model = ContinuityModel(api: f.client(), token: { _ in "fixture" }, store: store,
                                    preferences: UserDefaults(suiteName: UUID().uuidString)!, monitorNetwork: false, deviceID: f.device)
        model.configure(account: f.account)
        model.setEnabled(true)
        await model.refresh()
        XCTAssertTrue(model.ready)
        ContinuityHTTPRegistry.shared.set(f.host) { request in
            switch request.url!.path {
            case "/api/v1/continuity/events": return .init(data: f.page([]))
            case "/api/v1/worker-decisions": return .init(status: 503, data: Data())
            case "/api/v1/continuity/jobs": return .init(status: 403, data: Data(), delay: 0.05)
            default: return .init(status: 404, data: Data())
            }
        }
        let allowed = await model.authorizeInput()
        XCTAssertFalse(allowed)
        XCTAssertTrue(model.unavailable)
        XCTAssertFalse(model.canInput)
        model.configure(account: nil)
    }

    @MainActor func testOAuthDefaultRequiresVerifiedIdentityAndRespectsExplicitOptOut() async throws {
        let fixture = ContinuityFixture(), directory = URL.temporaryDirectory.appending(path:UUID().uuidString)
        defer { ContinuityHTTPRegistry.shared.remove(fixture.host); try? FileManager.default.removeItem(at:directory) }
        let api = fixture.client { _ in .init(status:404,data:Data()) }
        let model = ContinuityModel(api:api,token:{ _ in "fixture" },store:try ContinuityStore(directory:directory),preferences:UserDefaults(suiteName:UUID().uuidString)!,monitorNetwork:false,deviceID:fixture.device)
        model.configure(account:fixture.account)
        await model.checkOAuthDefault()?.value
        XCTAssertFalse(model.enabled)
        _ = fixture.client()
        await model.checkOAuthDefault()?.value
        await model.refresh()
        XCTAssertTrue(model.enabled); XCTAssertTrue(model.ready)
        model.setEnabled(false)
        model.configure(account:nil)
        model.configure(account:fixture.account)
        XCTAssertNil(model.checkOAuthDefault())
        XCTAssertFalse(model.enabled)
    }
    @MainActor func testForegroundRetainsVerifiedRowsWhileBlockingInputAndRedactsRemoteRemovals() async throws {
        let fixture = ContinuityFixture(), directory = URL.temporaryDirectory.appending(path:UUID().uuidString)
        defer { ContinuityHTTPRegistry.shared.remove(fixture.host); try? FileManager.default.removeItem(at:directory) }
        let store = try ContinuityStore(directory:directory)
        let event = fixture.event(text:"Previously verified history")
        try store.apply(.init(more:false,events:[.init(seq:1,event:event)]),scope:fixture.scope)
        let model = ContinuityModel(api:fixture.client(),token:{ _ in "fixture" },store:store,preferences:UserDefaults(suiteName:UUID().uuidString)!,monitorNetwork:false,deviceID:fixture.device)
        model.configure(account:fixture.account); model.setEnabled(true); await model.refresh()
        ContinuityHTTPRegistry.shared.set(fixture.host) { _ in .init(status:503,data:Data()) }
        model.foreground()
        XCTAssertFalse(model.canInput); XCTAssertTrue(model.syncing)
        XCTAssertEqual(model.rows.map(\.id),[event.id])
        await model.refresh()
        XCTAssertEqual(model.rows.map(\.id),[event.id]); XCTAssertFalse(model.canInput)
        let forget = fixture.event(text:"",kind:"forget",target:event.id)
        ContinuityHTTPRegistry.shared.set(fixture.host) { request in
            if request.url?.path == "/api/v1/continuity/events" { return .init(data:fixture.page([.init(seq:2,event:forget)])) }
            return .init(status:503,data:Data())
        }
        await model.refresh()
        XCTAssertTrue(model.rows.isEmpty,"Forget must hide cached text even when later sync calls fail")

        let next = fixture.event(text:"Still same workspace")
        try store.apply(.init(more:false,events:[.init(seq:3,event:next)]),scope:fixture.scope)
        _ = fixture.client()
        await model.refresh()
        XCTAssertEqual(model.rows.map(\.id),[next.id])
        ContinuityHTTPRegistry.shared.set(fixture.host) { _ in .init(status:403,data:Data()) }
        model.foreground()
        await model.refresh()
        XCTAssertTrue(model.rows.isEmpty); XCTAssertTrue(model.unavailable)
        XCTAssertFalse(model.canInput)
    }
    @MainActor func testOfflineForgetRedactsImmediatelyAndShowsPendingDeletionUntilSync() async throws {
        let f = ContinuityFixture(), directory = URL.temporaryDirectory.appending(path:UUID().uuidString)
        defer { ContinuityHTTPRegistry.shared.remove(f.host); try? FileManager.default.removeItem(at:directory) }
        let store = try ContinuityStore(directory:directory)
        let event = f.event(text:"Sensitive message to forget")
        try store.apply(.init(more:false,events:[.init(seq:1,event:event)]),scope:f.scope)
        let api = f.client()
        let model = ContinuityModel(api:api,token:{ _ in "fixture" },store:store,preferences:UserDefaults(suiteName:UUID().uuidString)!,monitorNetwork:false,deviceID:f.device)
        model.configure(account:f.account); model.setEnabled(true); await model.refresh()
        XCTAssertTrue(model.ready)
        ContinuityHTTPRegistry.shared.set(f.host) { _ in .init(status:503,data:Data()) }
        await model.forget(event)
        XCTAssertEqual(model.pendingDeletes,1)
        XCTAssertTrue(model.notice?.contains("Removed on this iPhone") == true)
        XCTAssertTrue(model.notice?.contains("waiting to sync") == true)
        XCTAssertTrue(try store.rows(f.scope).isEmpty)
        XCTAssertTrue(try store.search("Sensitive",scope:f.scope).isEmpty)
        let queuedBytes = try XCTUnwrap(store.pending(f.scope).first?.1)
        _ = f.client()
        ContinuityHTTPRegistry.shared.set(f.host) { request in
            switch request.url!.path {
            case "/api/v1/continuity/events" where request.httpMethod == "POST": return .init(data:f.json(["seq":2,"event_id":UUID().uuidString]))
            case "/api/v1/continuity/events": return .init(data:f.page([]))
            case "/api/v1/worker-decisions": return .init(data:f.json(["decisions":[]]))
            case "/api/v1/continuity/jobs": return .init(data:f.json(["jobs":[]]))
            default: return .init(status:404,data:Data())
            }
        }
        await model.refresh()
        XCTAssertTrue(model.ready); XCTAssertEqual(model.pendingDeletes,0); XCTAssertNil(model.notice)
        let post = try XCTUnwrap(ContinuityHTTPRegistry.shared.requests(f.host).last(where:{ $0.httpMethod == "POST" }))
        XCTAssertEqual(post.httpBody,queuedBytes)
        model.configure(account:nil)
    }
    @MainActor func testReconnectDrainsAllPagesAndTombstonesBeforeFlushingExactForgetBytes() async throws {
        let f = ContinuityFixture(), directory = URL.temporaryDirectory.appending(path:UUID().uuidString)
        defer { ContinuityHTTPRegistry.shared.remove(f.host); try? FileManager.default.removeItem(at:directory) }
        let store = try ContinuityStore(directory:directory)
        let secret = f.event(text:"Remove this secret before display"), local = f.event(text:"A locally forgotten turn")
        try store.apply(.init(more:false,events:[.init(seq:1,event:secret),.init(seq:2,event:local)]),scope:f.scope)
        try store.forget(local,scope:f.scope,device:f.device)
        let bytes = try XCTUnwrap(store.pending(f.scope).first?.1)
        let remoteForget = f.event(text:"",kind:"forget",target:secret.id)
        let latest = f.event(text:"Safe latest turn")
        let api = f.client { request in
            switch request.url!.path {
            case "/api/v1/continuity/identity": return .init(data:f.identity)
            case "/api/v1/continuity/events":
                if request.httpMethod == "POST" { return .init(data:f.json(["seq":5,"event_id":UUID().uuidString])) }
                let after = URLComponents(url:request.url!,resolvingAgainstBaseURL:false)!.queryItems!.first { $0.name == "after" }!.value!
                return .init(data:after == "2" ? f.page([.init(seq:3,event:latest)],more:true) : f.page([.init(seq:4,event:remoteForget)]))
            case "/api/v1/worker-decisions": return .init(data:f.json(["decisions":[]]))
            case "/api/v1/continuity/jobs": return .init(data:f.json(["jobs":[]]))
            default: return .init(status:404,data:Data())
            }
        }
        let prefs = UserDefaults(suiteName:UUID().uuidString)!
        let model = ContinuityModel(api:api,token:{ _ in "fixture" },store:store,preferences:prefs,monitorNetwork:false,deviceID:f.device)
        model.configure(account:f.account); model.setEnabled(true)
        await model.refresh()
        XCTAssertTrue(model.ready)
        XCTAssertEqual(model.rows.map(\.event.text),["Safe latest turn"])
        XCTAssertTrue(try store.search("secret",scope:f.scope).isEmpty)
        XCTAssertTrue(try store.pending(f.scope).isEmpty)
        let requests = ContinuityHTTPRegistry.shared.requests(f.host)
        let postIndex = try XCTUnwrap(requests.firstIndex { $0.httpMethod == "POST" })
        let feedBefore = requests[..<postIndex].filter { $0.url!.path.hasSuffix("/events") }
        XCTAssertEqual(feedBefore.count,2,"Both pages must drain before the first pending write")
        XCTAssertEqual(requests[postIndex].httpBody,bytes)
        model.configure(account:nil)
    }
    @MainActor func testRevokedMembershipLocksDisplayAndOutboxWithoutRefreshingOrResending() async throws {
        let f = ContinuityFixture(), directory = URL.temporaryDirectory.appending(path:UUID().uuidString)
        defer { ContinuityHTTPRegistry.shared.remove(f.host); try? FileManager.default.removeItem(at:directory) }
        let store = try ContinuityStore(directory:directory)
        let old = f.event(text:"Company secret")
        try store.apply(.init(more:false,events:[.init(seq:1,event:old)]),scope:f.scope)
        try store.forget(old,scope:f.scope,device:f.device)
        let api = f.client { request in
            if request.url!.path.hasSuffix("/identity") { return .init(data:f.identity) }
            return .init(status:403,data:Data())
        }
        let model = ContinuityModel(api:api,token:{ force in XCTAssertFalse(force); return "fixture" },store:store,preferences:UserDefaults(suiteName:UUID().uuidString)!,monitorNetwork:false,deviceID:f.device)
        model.configure(account:f.account); model.setEnabled(true); await model.refresh()
        XCTAssertTrue(model.unavailable); XCTAssertFalse(model.ready); XCTAssertFalse(model.canInput)
        XCTAssertTrue(model.rows.isEmpty); XCTAssertTrue(model.decisions.isEmpty); XCTAssertTrue(model.search("secret").isEmpty)
        XCTAssertEqual(try store.pending(f.scope).count,1)
        let count = ContinuityHTTPRegistry.shared.requests(f.host).count
        await model.refresh()
        XCTAssertEqual(ContinuityHTTPRegistry.shared.requests(f.host).count,count)
        XCTAssertFalse(ContinuityHTTPRegistry.shared.requests(f.host).contains { $0.httpMethod == "POST" })
        model.configure(account:nil)
    }
    @MainActor func testAResponseFromThePreviousAccountCannotPopulateTheNewScope() async throws {
        let f = ContinuityFixture(), directory = URL.temporaryDirectory.appending(path:UUID().uuidString)
        defer { ContinuityHTTPRegistry.shared.remove(f.host); try? FileManager.default.removeItem(at:directory) }
        let api = f.client { _ in .init(data:f.identity,delay:0.2) }
        let model = ContinuityModel(api:api,token:{ _ in "old-token" },store:try ContinuityStore(directory:directory),preferences:UserDefaults(suiteName:UUID().uuidString)!,monitorNetwork:false,deviceID:f.device)
        model.configure(account:f.account); model.setEnabled(true)
        let loading = Task { await model.refresh() }
        try await Task.sleep(for:.milliseconds(30))
        let next = WorkerAccount(tenant:UUID().uuidString,user:UUID().uuidString)
        model.configure(account:next)
        await loading.value
        try await Task.sleep(for:.milliseconds(230))
        XCTAssertEqual(model.account,next); XCTAssertNil(model.identity); XCTAssertFalse(model.ready); XCTAssertTrue(model.rows.isEmpty)
        XCTAssertFalse(ContinuityHTTPRegistry.shared.requests(f.host).contains { $0.url!.path.hasSuffix("/events") })
        model.configure(account:nil)
    }
    @MainActor func testPrivateSelectionMakesNoContinuityRequests() async throws {
        let f = ContinuityFixture(); defer { ContinuityHTTPRegistry.shared.remove(f.host) }
        let model = ContinuityModel(api:f.client(),token:{ _ in XCTFail("Private mode requested a bearer"); return "fixture" },store:nil,preferences:UserDefaults(suiteName:UUID().uuidString)!,monitorNetwork:false,deviceID:f.device)
        model.configure(account:f.account); model.setEnabled(true); model.select(stream:.private)
        await model.refresh(); let canInput = await model.authorizeInput(); XCTAssertTrue(canInput)
        try await Task.sleep(for:.milliseconds(20))
        XCTAssertTrue(ContinuityHTTPRegistry.shared.requests(f.host).isEmpty)
        XCTAssertNil(model.scope); XCTAssertTrue(model.rows.isEmpty); XCTAssertTrue(model.jobs.isEmpty)
        model.configure(account:nil)
    }
}
