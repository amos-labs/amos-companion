import XCTest
import CryptoKit
import Security
@testable import AMOSMeetingCompanion

@MainActor private final class MemoryWorkerKeys: WorkerVoiceKeyStorage {
    var material: WorkerVoiceMaterial?
    var keyScope: String?
    func load(scope: ContinuityScope, installation: UUID) throws -> WorkerVoiceMaterial? {
        keyScope == WorkerVoiceKey.account(scope:scope,installation:installation) ? material : nil
    }
    func save(_ material: WorkerVoiceMaterial, scope: ContinuityScope) throws { self.material = material; keyScope = WorkerVoiceKey.account(scope:scope,installation:material.installation) }
    func delete(scope: ContinuityScope, installation: UUID) { material = nil; keyScope = nil }
}

final class WorkerDecisionTests: XCTestCase {
    private func challenge(_ f: ContinuityFixture, decision: WorkerDecision, choice: String = "approved", until: Int64? = nil) -> WorkerChoiceChallenge {
        let until = until ?? Int64(Date().timeIntervalSince1970)+90
        let message = "AMOS-WORKER-DECISION-V1\ntenant_id=\(f.tenant.uuidString.lowercased())\nuser_id=\(f.user.uuidString.lowercased())\ninstallation_id=\(f.installation.uuidString.lowercased())\naction_id=\(decision.id.uuidString.lowercased())\nbinding=\(decision.spec.binding!)\nchoice=\(choice)\nuntil=\(until)"
        return .init(message:message,challenge:String(repeating:"c",count:64),until:until)
    }
    func testWorkerBindingMatchesTheDaemonsUnicodeAndSurrogatePairEncoding() {
        let f = ContinuityFixture(), row = f.decision()
        XCTAssertTrue(row.validVoiceBinding,"Reference digest was generated independently with Python json.dumps and hashlib")
        func candidate(job: String = "30da90608f21", expires: TimeInterval = Date().addingTimeInterval(3600).timeIntervalSince1970) -> WorkerDecision {
            .init(spec:.init(action_id:row.id,conversation_id:f.company,job_id:job,base:row.spec.base,patch_sha256:row.spec.patch_sha256,
                checks:["echo \u{7f} café 🛰"],action:"isolated_postgres",expires_at:expires,
                binding:"3d66cfbb42522f193e3edb426c49a5e95801e2807d482ebaa59a61604e3f126c",device_id:f.device,version:1),status:"pending")
        }
        XCTAssertTrue(candidate().validVoiceBinding,"Python ensure_ascii also escapes DEL")
        XCTAssertFalse(candidate(job:"invalid/path").validVoiceBinding)
        XCTAssertFalse(candidate(expires:.infinity).validVoiceBinding)
        XCTAssertFalse(candidate(expires:Date().addingTimeInterval(86401).timeIntervalSince1970).validVoiceBinding)
        XCTAssertEqual(WorkerVoiceReview.choice("Approve this check."),"approved")
        XCTAssertEqual(WorkerVoiceReview.choice("No, decline this check"),"declined")
        XCTAssertEqual(WorkerVoiceReview.choice("Yes, approve this check."),"approved")
        XCTAssertNil(WorkerVoiceReview.choice("No, approve this check"))
        XCTAssertNil(WorkerVoiceReview.choice("Maybe approve it tomorrow"))
        XCTAssertNil(WorkerVoiceReview.choice("They said yes"))
    }
    func testChoiceChallengeRejectsChangedIdentityDecisionChoiceExtraLinesAndExpiry() throws {
        let f = ContinuityFixture(), row = f.decision()
        let valid = challenge(f,decision:row)
        try valid.validate(scope:f.scope,installation:f.installation,decision:row,choice:"approved")
        XCTAssertThrowsError(try valid.validate(scope:f.scope,installation:f.installation,decision:row,choice:"declined"))
        let wrong = ContinuityScope(origin:f.scope.origin,tenant:UUID(),user:f.user,conversation:f.company)
        XCTAssertThrowsError(try valid.validate(scope:wrong,installation:f.installation,decision:row,choice:"approved"))
        XCTAssertThrowsError(try valid.validate(scope:f.scope,installation:UUID(),decision:row,choice:"approved"))
        XCTAssertThrowsError(try WorkerChoiceChallenge(message:valid.message+"\n",challenge:valid.challenge,until:valid.until).validate(scope:f.scope,installation:f.installation,decision:row,choice:"approved"))
        XCTAssertThrowsError(try challenge(f,decision:row,until:Int64(Date().timeIntervalSince1970)+121).validate(scope:f.scope,installation:f.installation,decision:row,choice:"approved"))
        XCTAssertThrowsError(try challenge(f,decision:row,until:Int64(Date().timeIntervalSince1970)-1).validate(scope:f.scope,installation:f.installation,decision:row,choice:"approved"))
        XCTAssertThrowsError(try valid.validate(scope:f.scope,installation:f.installation,decision:f.decision(),choice:"approved"))
    }
    @MainActor func testWorkerOnlyKeyIsDeviceOnlyUnlockedAndDisableRemovesIt() throws {
        let f = ContinuityFixture(), key = Curve25519.Signing.PrivateKey()
        let now = Int64(Date().timeIntervalSince1970)
        let material = WorkerVoiceMaterial(installation:f.installation,privateKey:key.rawRepresentation,
            certificate:.init(public_key:base64URL(key.publicKey.rawRepresentation),issued_at:now,expires_at:now+600,signature:"disposable-test-certificate"))
        defer { WorkerVoiceKey.delete(scope:f.scope,installation:f.installation) }
        try WorkerVoiceKey.save(material,scope:f.scope)
        XCTAssertEqual(try WorkerVoiceKey.load(scope:f.scope,installation:f.installation)?.privateKey,key.rawRepresentation)
        let query: [String:Any] = [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:WorkerVoiceKey.service,
            kSecAttrAccount as String:WorkerVoiceKey.account(scope:f.scope,installation:f.installation),kSecReturnAttributes as String:true]
        var result: CFTypeRef?
        XCTAssertEqual(SecItemCopyMatching(query as CFDictionary,&result),errSecSuccess)
        let attributes = try XCTUnwrap(result as? [String:Any])
        XCTAssertEqual(attributes[kSecAttrAccessible as String] as? String,kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
        XCTAssertNotEqual(WorkerVoiceKey.service,ApprovalKey.service,"The general user-presence key must remain separate")
        let other = ContinuityScope(origin:f.scope.origin,tenant:UUID(),user:f.user,conversation:f.company)
        XCTAssertNil(try WorkerVoiceKey.load(scope:other,installation:f.installation))
        WorkerVoiceKey.delete(scope:f.scope,installation:f.installation)
        XCTAssertNil(try WorkerVoiceKey.load(scope:f.scope,installation:f.installation))
    }
    @MainActor func testReadbackMustFinishAndAmbiguityCannotApproveThenAnExplicitChoiceSignsOnlyOnce() async throws {
        let f = ContinuityFixture(), row = f.decision()
        let directory = URL.temporaryDirectory.appending(path:UUID().uuidString)
        defer { ContinuityHTTPRegistry.shared.remove(f.host); try? FileManager.default.removeItem(at:directory) }
        let card = f.decisionData(row), signedChallenge = challenge(f,decision:row)
        let handler: (URLRequest) -> ContinuityHTTPReply = { request in
            switch request.url!.path {
            case "/api/v1/continuity/identity": return .init(data:f.identity)
            case "/api/v1/continuity/events": return .init(data:f.page([]))
            case "/api/v1/continuity/jobs": return .init(data:f.json(["jobs":[]]))
            case "/api/v1/worker-decisions": return .init(data:f.json(["decisions":[try! JSONSerialization.jsonObject(with:card)]]))
            case "/api/v1/worker-decisions/\(row.id.uuidString.lowercased())/challenge": return .init(data:f.json(["message":signedChallenge.message,"challenge":signedChallenge.challenge,"until":signedChallenge.until]))
            case "/api/v1/worker-decisions/\(row.id.uuidString.lowercased())/choice": return .init(data:f.json(["action_id":row.id.uuidString,"status":"approved"]))
            default: return .init(data:card)
            }
        }
        let api = f.client(handler:handler)
        let continuity = ContinuityModel(api:api,token:{ _ in "fixture" },store:try ContinuityStore(directory:directory),preferences:UserDefaults(suiteName:UUID().uuidString)!,monitorNetwork:false,deviceID:f.device)
        continuity.configure(account:f.account); continuity.setEnabled(true); await continuity.refresh()
        let primary = Curve25519.Signing.PrivateKey(), keys = MemoryWorkerKeys()
        let worker = WorkerDecisionModel(continuity:continuity,api:api,token:{ _ in "fixture" },keys:keys,enrollSigner:{ text,_ in base64URL(try primary.signature(for:Data(text.utf8))) })
        worker.primaryKeyID = { "disposable-primary-id" }; worker.refreshed()
        await worker.enable(); XCTAssertTrue(worker.handsFree)
        var arm: (@MainActor () -> Void)?
        worker.readback = { text,ready,_ in
            XCTAssertTrue(text.contains(row.spec.job_id)); XCTAssertTrue(row.spec.checks.allSatisfy { text.contains($0) }); arm = ready
        }
        await worker.begin(try XCTUnwrap(continuity.decisions.first),company:"Test company")
        XCTAssertTrue(worker.heard("approve this check"),"Speech before the readback ends is consumed and cancels")
        XCTAssertNil(worker.review)
        XCTAssertFalse(ContinuityHTTPRegistry.shared.requests(f.host).contains { $0.url!.path.hasSuffix("/challenge") })
        await worker.begin(try XCTUnwrap(continuity.decisions.first),company:"Test company"); arm?()
        XCTAssertTrue(worker.heard("maybe later")); XCTAssertNil(worker.review)
        XCTAssertFalse(ContinuityHTTPRegistry.shared.requests(f.host).contains { $0.url!.path.hasSuffix("/choice") })
        await worker.begin(try XCTUnwrap(continuity.decisions.first),company:"Test company"); arm?()
        ContinuityHTTPRegistry.shared.set(f.host) { request in
            request.url!.path == "/api/v1/worker-decisions" ? .init(data:f.json(["decisions":[]])) : handler(request)
        }
        await continuity.refresh(); worker.refreshed()
        XCTAssertNil(worker.review,"A card removed while awaiting speech must cancel the prompt")
        XCTAssertFalse(ContinuityHTTPRegistry.shared.requests(f.host).contains { $0.url!.path.hasSuffix("/choice") })
        ContinuityHTTPRegistry.shared.set(f.host,handler:handler)
        await continuity.refresh(); worker.refreshed()
        await worker.begin(try XCTUnwrap(continuity.decisions.first),company:"Test company"); arm?()
        XCTAssertTrue(worker.heard("approve this check"))
        // A second recognition result has no armed prompt and cannot issue another choice.
        XCTAssertTrue(worker.heard("approve this check"),"A duplicate recognition callback must be consumed rather than sent as chat")
        for _ in 0..<100 {
            if ContinuityHTTPRegistry.shared.requests(f.host).contains(where:{ $0.url!.path.hasSuffix("/choice") }), !worker.busy { break }
            try await Task.sleep(for:.milliseconds(10))
        }
        let choices = ContinuityHTTPRegistry.shared.requests(f.host).filter { $0.url!.path.hasSuffix("/choice") }
        XCTAssertEqual(choices.count,1)
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with:XCTUnwrap(choices.first?.httpBody)) as? [String:Any])
        XCTAssertEqual(body["choice"] as? String,"approved")
        let signature = try XCTUnwrap(body["signature"] as? String)
        let certificate = try XCTUnwrap(body["voice_key"] as? [String:Any])
        func decode(_ value: String) -> Data { let base = value.replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/"); return Data(base64Encoded:base+String(repeating:"=",count:(4-base.count%4)%4))! }
        let publicKey = try Curve25519.Signing.PublicKey(rawRepresentation:decode(certificate["public_key"] as! String))
        XCTAssertTrue(publicKey.isValidSignature(decode(signature),for:Data(signedChallenge.message.utf8)))
        let certText = WorkerVoiceCertificate.message(scope:f.scope,installation:f.installation,publicKey:certificate["public_key"] as! String,issued:(certificate["issued_at"] as! NSNumber).int64Value,expires:(certificate["expires_at"] as! NSNumber).int64Value)
        XCTAssertTrue(primary.publicKey.isValidSignature(decode(certificate["signature"] as! String),for:Data(certText.utf8)))
        ContinuityHTTPRegistry.shared.set(f.host) { request in
            var reply = handler(request)
            if request.url!.path.hasSuffix("/challenge") { reply.delay = 0.2 }
            return reply
        }
        await worker.begin(try XCTUnwrap(continuity.decisions.first),company:"Test company"); arm?()
        _ = worker.heard("approve this check")
        for _ in 0..<50 {
            if ContinuityHTTPRegistry.shared.requests(f.host).filter({ $0.url!.path.hasSuffix("/challenge") }).count == 2 { break }
            try await Task.sleep(for:.milliseconds(5))
        }
        worker.contextChanged()
        try await Task.sleep(for:.milliseconds(230))
        XCTAssertEqual(ContinuityHTTPRegistry.shared.requests(f.host).filter { $0.url!.path.hasSuffix("/choice") }.count,1,"Cancelling during a challenge must prevent the next signed write")
        worker.disable(); XCTAssertNil(keys.material); XCTAssertFalse(worker.handsFree)
        continuity.configure(account:nil)
    }
    @MainActor func testSilentChoiceRequiresPrimaryAuthenticationAndOmitsVoiceKey() async throws {
        let fixture = ContinuityFixture(), decision = fixture.decision()
        let directory = URL.temporaryDirectory.appending(path:UUID().uuidString)
        defer { ContinuityHTTPRegistry.shared.remove(fixture.host); try? FileManager.default.removeItem(at:directory) }
        let prefix = "/api/v1/worker-decisions/\(decision.id.uuidString.lowercased())"
        let card = try JSONSerialization.jsonObject(with:fixture.decisionData(decision))
        let challenge = challenge(fixture,decision:decision,choice:"declined")
        let api = fixture.client { request in
            switch request.url?.path {
            case "/api/v1/continuity/identity": return .init(data:fixture.identity)
            case "/api/v1/continuity/events": return .init(data:fixture.page([]))
            case "/api/v1/continuity/jobs": return .init(data:fixture.json(["jobs":[]]))
            case "/api/v1/worker-decisions": return .init(data:fixture.json(["decisions":[card]]))
            case prefix+"/challenge": return .init(data:fixture.json(["message":challenge.message,"challenge":challenge.challenge,"until":challenge.until]))
            case prefix+"/choice": return .init(data:fixture.json(["action_id":decision.id.uuidString,"status":"declined"]))
            default: return .init(status:404,data:Data())
            }
        }
        let continuity = ContinuityModel(api:api,token:{ _ in "fixture" },store:try ContinuityStore(directory:directory),preferences:UserDefaults(suiteName:UUID().uuidString)!,monitorNetwork:false,deviceID:fixture.device)
        continuity.configure(account:fixture.account); continuity.setEnabled(true); await continuity.refresh()
        let key = Curve25519.Signing.PrivateKey()
        var cancelAuthentication = true
        let model = WorkerDecisionModel(continuity:continuity,api:api,token:{ _ in "fixture" },keys:MemoryWorkerKeys(),decisionSigner:{ message,keyID,_ in
            XCTAssertEqual(message,challenge.message); XCTAssertEqual(keyID,"primary-key")
            if cancelAuthentication { throw APIError(status:Int(errSecUserCanceled),code:"approval_cancelled") }
            continuity.requireCatchup()  // Face ID can return through the foreground recheck.
            return base64URL(try key.signature(for:Data(message.utf8)))
        })
        model.primaryKeyID = { "primary-key" }
        model.announce = { _ in XCTFail("Silent decisions must not speak a receipt") }
        XCTAssertTrue(model.canDecideSilently(decision)); XCTAssertFalse(model.handsFree)
        await model.decideSilently(decision,approve:false)
        XCTAssertEqual(model.notice,"Authentication was not completed. No decision was sent.")
        XCTAssertFalse(ContinuityHTTPRegistry.shared.requests(fixture.host).contains { $0.url?.path == prefix+"/choice" })
        cancelAuthentication = false
        await model.decideSilently(decision,approve:false)
        let requests = ContinuityHTTPRegistry.shared.requests(fixture.host).filter { $0.url?.path == prefix+"/choice" }
        XCTAssertEqual(requests.count,1)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with:XCTUnwrap(requests.first?.httpBody)) as? [String:Any])
        let signature = try XCTUnwrap(payload["signature"] as? String)
            .replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")
        let padded = signature + String(repeating:"=",count:(4-signature.count%4)%4)
        XCTAssertTrue(try key.publicKey.isValidSignature(XCTUnwrap(Data(base64Encoded:padded)),for:Data(challenge.message.utf8)))
        XCTAssertEqual(payload["choice"] as? String,"declined")
        XCTAssertEqual(payload["binding"] as? String,decision.spec.binding)
        XCTAssertNil(payload["voice_key"])
        XCTAssertEqual(model.notice,"Declined")
    }
    func testReceiptLabelsNeverCallAnApprovalACompletedCheck() {
        XCTAssertEqual(WorkerDecisionStatus.label("approved"),"Approved — waiting for workstation")
        XCTAssertEqual(WorkerDecisionStatus.label("result_verified"),"Approved checks passed")
        XCTAssertNotEqual(WorkerDecisionStatus.label("action_applied"),WorkerDecisionStatus.label("result_verified"))
        XCTAssertEqual(CompanionOutcomeAttributes.ContentState(word:"secret repo name").safeWord,"AMOS")
        XCTAssertEqual(CompanionOutcomeAttributes.ContentState(word:"Blocked").safeWord,"Blocked")
    }
}
