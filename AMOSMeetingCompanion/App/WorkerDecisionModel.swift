import Foundation
import Observation
import CryptoKit

@MainActor @Observable
final class WorkerDecisionModel {
    private(set) var handsFree = false
    private(set) var busy = false
    private(set) var review: WorkerVoiceReview?
    var notice: String?
    var readback: (@MainActor (String, @escaping @MainActor () -> Void, @escaping @MainActor () -> Void) async throws -> Void)?
    var cancelReadback: (() -> Void)?
    var announce: ((String) -> Void)?
    var primaryKeyID: (() -> String?)?
    private let continuity: ContinuityModel
    private let api: PlatformClient
    private let token: @Sendable (Bool) async throws -> String
    private let keys: any WorkerVoiceKeyStorage
    private let enrollSigner: (String,String) async throws -> String
    private var epoch = UUID()
    private var deadline: Task<Void,Never>?
    private var operation: Task<Void,Never>?
    private var keyAccount: String?
    private var submittedID: UUID?
    private var reportedStatus: String?
    init(continuity: ContinuityModel, api: PlatformClient, token: @escaping @Sendable (Bool) async throws -> String,
         keys: any WorkerVoiceKeyStorage = DeviceWorkerVoiceKeys(),
         enrollSigner: @escaping (String,String) async throws -> String = { try await ApprovalKey.sign($0,keyID:$1,reason:"Enable hands-free isolated database decisions in AMOS") }) {
        self.continuity = continuity; self.api = api; self.token = token
        self.keys = keys; self.enrollSigner = enrollSigner
    }
    func cancel() {
        epoch = UUID(); operation?.cancel(); operation = nil; deadline?.cancel(); deadline = nil
        review = nil; busy = false; cancelReadback?()
    }
    func cancelReviewOnly() {
        deadline?.cancel(); deadline = nil; review = nil; cancelReadback?()
    }
    func contextChanged() {
        cancel(); handsFree = false; keyAccount = nil; submittedID = nil; reportedStatus = nil; notice = nil
    }
    func refreshed() {
        guard continuity.ready, let scope = continuity.scope, let installation = continuity.identity?.approval_installation_id else { handsFree = false; return }
        let account = WorkerVoiceKey.account(scope:scope,installation:installation)
        if keyAccount != account { contextChanged(); keyAccount = account }
        handsFree = (try? keys.load(scope:scope,installation:installation)) != nil
        if !handsFree, review != nil { cancel(); notice = "Hands-free setup expired. Enable it again or review on AMOS Web."; return }
        if let review, continuity.decisions.first(where: { $0.id == review.decision.id }) != review.decision {
            cancel(); notice = "The decision changed. Review the current request before answering."
        }
        if let submittedID, let row = continuity.decisions.first(where: { $0.id == submittedID }), row.status != reportedStatus {
            reportedStatus = row.status; notice = row.statusLabel
            if ["result_verified","check_failed","environment_blocked"].contains(row.status) { announce?(row.statusLabel) }
        }
    }
    func enable() async {
        guard !busy, continuity.ready, let scope = continuity.scope,
              let installation = continuity.identity?.approval_installation_id, let keyID = primaryKeyID?() else {
            notice = "Use Sign in with AMOS for this company before enabling hands-free decisions."; return
        }
        let expected = epoch; busy = true
        defer { if epoch == expected { busy = false } }
        do {
            let privateKey = Curve25519.Signing.PrivateKey()
            let publicKey = base64URL(privateKey.publicKey.rawRepresentation)
            let issued = Int64(Date().timeIntervalSince1970), expires = issued + 7 * 86400
            let message = WorkerVoiceCertificate.message(scope:scope,installation:installation,publicKey:publicKey,issued:issued,expires:expires)
            let signature = try await enrollSigner(message,keyID)
            await continuity.refresh()
            guard epoch == expected, continuity.scope == scope, continuity.ready,
                  continuity.identity?.approval_installation_id == installation else { throw CancellationError() }
            let material = WorkerVoiceMaterial(installation:installation,privateKey:privateKey.rawRepresentation,
                certificate:.init(public_key:publicKey,issued_at:issued,expires_at:expires,signature:signature))
            try keys.save(material,scope:scope)
            handsFree = true; keyAccount = WorkerVoiceKey.account(scope:scope,installation:installation)
            notice = "Hands-free isolated database decisions are enabled for seven days. Other approvals still require Face ID or your passcode."
        } catch is CancellationError { return }
        catch { if epoch == expected { notice = "Hands-free setup was not completed. Browser review is still available." } }
    }
    func disable() {
        cancel()
        if let scope = continuity.scope, let installation = continuity.identity?.approval_installation_id { keys.delete(scope:scope,installation:installation) }
        handsFree = false; notice = "Hands-free decisions are off."
    }
    func begin(_ decision: WorkerDecision, company: String) async {
        guard !busy, handsFree else { notice = "Enable hands-free decisions, or review it on AMOS Web."; return }
        let expected = epoch
        await continuity.refresh()
        guard epoch == expected, !busy, handsFree, continuity.ready, let scope = continuity.scope,
              decision.spec.conversation_id == scope.conversation, decision.needsReview, decision.validVoiceBinding,
              continuity.decisions.contains(decision), let readback else {
            notice = "Refresh this decision and enable hands-free decisions, or review it on AMOS Web."; return
        }
        cancel(); notice = nil
        let prompt = WorkerVoiceReview(nonce:UUID(),decision:decision,scope:scope,until:min(Date().addingTimeInterval(120),Date(timeIntervalSince1970:decision.spec.expires_at)))
        guard prompt.readback(company:company).count <= 8000 else { notice = "This request is too long for a voice readback. Review its exact checks on AMOS Web."; return }
        review = prompt; scheduleExpiry(prompt)
        do {
            try await readback(prompt.readback(company:company), { [weak self] in self?.arm(prompt.nonce) }, { [weak self] in
                self?.cancel(); self?.notice = "Voice review cancelled. Nothing was approved."
            })
        } catch { cancel(); notice = "Voice review could not start. Browser review is still available." }
    }
    private func arm(_ nonce: UUID) {
        guard var review, review.nonce == nonce, review.until > Date(), continuity.scope == review.scope,
              continuity.ready, continuity.decisions.contains(review.decision) else { cancel(); return }
        review.phase = .awaiting; review.until = min(Date().addingTimeInterval(30),Date(timeIntervalSince1970:review.decision.spec.expires_at))
        self.review = review; scheduleExpiry(review)
    }
    private func scheduleExpiry(_ review: WorkerVoiceReview) {
        deadline?.cancel(); let nonce = review.nonce
        deadline = Task { [weak self] in
            try? await Task.sleep(for:.seconds(max(0,review.until.timeIntervalSinceNow)))
            guard !Task.isCancelled, self?.review?.nonce == nonce else { return }
            self?.cancel(); self?.notice = "Voice review expired. Review the request again."
        }
    }
    /// Every utterance during a review is consumed here; ambiguity never becomes a chat send or approval.
    func heard(_ text: String) -> Bool {
        guard let review else { return busy }
        guard review.phase == .awaiting, review.until > Date(), continuity.scope == review.scope,
              continuity.ready, continuity.decisions.contains(review.decision), let choice = WorkerVoiceReview.choice(text) else {
            cancel(); notice = "That wasn’t a confirmed decision. Nothing was approved. Review the request again."; return true
        }
        deadline?.cancel(); self.review = nil; cancelReadback?()
        // Consume duplicate recognizer callbacks before the submission task gets its first turn.
        busy = true
        let expected = epoch
        operation = Task { [weak self] in await self?.submit(review,choice:choice,epoch:expected) }
        return true
    }
    private func submit(_ review: WorkerVoiceReview, choice: String, epoch expected: UUID) async {
        defer { if epoch == expected { busy = false } }
        guard let installation = continuity.identity?.approval_installation_id else { return }
        func check() throws {
            guard epoch == expected, !Task.isCancelled, continuity.ready, continuity.scope == review.scope,
                  continuity.identity?.approval_installation_id == installation,
                  continuity.decisions.contains(review.decision), handsFree else { throw CancellationError() }
        }
        do {
            try check()
            let bearer = try await token(false); try check()
            let challenge: WorkerChoiceChallenge = try await api.post("api/v1/worker-decisions/\(review.decision.id.uuidString.lowercased())/challenge",
                body:["choice":choice,"binding":review.decision.spec.binding!],token:bearer,account:review.scope.account)
            try check(); try challenge.validate(scope:review.scope,installation:installation,decision:review.decision,choice:choice)
            guard let material = try keys.load(scope:review.scope,installation:installation),
                  material.certificate.expires_at >= challenge.until else { throw APIError(status:403,code:"worker_key_expired") }
            let key = try Curve25519.Signing.PrivateKey(rawRepresentation:material.privateKey)
            let signature = base64URL(try key.signature(for:Data(challenge.message.utf8)))
            let submission = WorkerChoiceSubmission(choice:choice,binding:review.decision.spec.binding!,until:challenge.until,
                challenge:challenge.challenge,signature:signature,voice_key:material.certificate)
            let currentToken = try await token(false); try check()
            struct Result: Decodable { let action_id: UUID; let status: String }
            let result: Result = try await api.post("api/v1/worker-decisions/\(review.decision.id.uuidString.lowercased())/choice",body:submission,token:currentToken,account:review.scope.account)
            guard epoch == expected, continuity.scope == review.scope else { return }
            guard result.action_id == review.decision.id, result.status == choice else { throw APIError(status:0,code:"invalid_worker_result") }
            submittedID = result.action_id; reportedStatus = result.status
            notice = WorkerDecisionStatus.label(result.status); announce?(notice!)
            await continuity.refresh()
        } catch is CancellationError { return }
        catch {
            guard epoch == expected, continuity.scope == review.scope else { return }
            if let failure = error as? APIError, [401,403].contains(failure.status) { continuity.lockScope(); handsFree = false; return }
            // No automatic resend. Fetch authority after timeout/conflict before reporting a result.
            do {
                let bearer = try await token(false)
                guard epoch == expected, continuity.scope == review.scope else { return }
                let current = try await api.workerDecision(review.decision.id,account:review.scope.account,token:bearer)
                guard epoch == expected, continuity.scope == review.scope else { return }
                notice = current.status == "pending" ? "The decision wasn’t confirmed. Review it again before answering." : current.statusLabel
            } catch {
                guard epoch == expected, continuity.scope == review.scope else { return }
                if let failure = error as? APIError, [401,403].contains(failure.status) { continuity.lockScope(); handsFree = false; return }
                notice = "The decision wasn’t confirmed. Reconnect and refresh; it will not be resent automatically."
            }
            await continuity.refresh()
        }
    }
}
