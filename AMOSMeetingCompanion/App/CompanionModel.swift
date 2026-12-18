import SwiftUI
import Observation
import AVFoundation
import OSLog
import Security

@MainActor @Observable
final class CompanionModel {
    enum Screen: Equatable { case signIn, companies, room }
    enum Destination: Hashable { case conversation, work, coding, account }
    var destination: Destination = .conversation
    var meetingMode = false
    private var legacyDraft = ""
    var messageDraft: String {
        get { continuity.enabled ? continuity.draft : legacyDraft }
        set { if continuity.enabled { continuity.draft = newValue } else { legacyDraft = newValue } }
    }
    var operatorProjection = OperatorProjection()
    var switchingCompany = false
    private var companyEpoch = UUID()
    var decisionInboxEnabled: Bool { continuity.enabled }
    var workerDecisions: [WorkerDecision] { continuity.decisions }
    var decisionNotice: String? { workerDecisionsModel.notice ?? continuity.notice }
    var decisionRevision = 0
    private func clearDecisions() { continuity.configure(account:nil); workerDecisionsModel.contextChanged(); decisionRevision += 1 }
    func setDecisionInbox(_ enabled: Bool) { continuity.setEnabled(enabled); decisionRevision += 1 }
    func refreshDecisions() async { await continuity.refresh(); workerDecisionsModel.refreshed() }
    private var contextTask: Task<Void, Never>?
    var screen: Screen = .signIn
    var email = ""
    var password = ""
    var selectedCompany = ""
    var memberships: [CompanyMembership] = []
    var session = SessionState()
    var presentation = PresentationState()
    var busy = false
    var error: String?
    var showDemoControls = false
    var microphoneActive = false {
        didSet { if !microphoneActive { hasMeetingInput = false } }
    }
    private var hasMeetingInput = false
    var meetingPrompt: String {
        guard session.word == "Listening" || session.word == "Hearing you" else { return session.detail }
        guard hasMeetingInput else { return "Checking microphone…" }
        if !turnParts.isEmpty { return "I’ll send your question when you pause." }
        if session.dialogue == .addressed || Date() < deadline { return "Speak now. No need to say “Hey AMOS”." }
        return session.detail
    }
    var receivedEvents = 0
    var sentSpans = 0
    var inputLevel: Double = 0
    var outputLevel: Double = 0
    var voiceAvailable = true
    var companies: [String] { memberships.map(\.tenantName) }
    let api: PlatformClient
    let continuity: ContinuityModel
    let workerDecisionsModel: WorkerDecisionModel
    private let workerPush: WorkerOutcomePush
    private let auth: CompanyAuth
    let conversation: ConversationModel
    private let browserSignIn = BrowserSignIn()
    private let audio = RoomAudio()
    private let playback: PlatformPCMPlayer
    private var spokenReplyText = ""
    private let activity = MeetingLiveActivity()
    private var identity: LoginResponse?
    private var connection: CompanionConnection?
    private var operation: Task<Void, Never>?
    private var followUp: Task<Void, Never>?
    private var commitTask: Task<Void, Never>?
    private var approvalTimeout: Task<Void, Never>?
    private var turnParts: [Int: TranscriptSpan] = [:]
    private var turnEndpoint = VoiceTurnEndpoint()
    private var finalizingTurn = false
    private var captureID = UUID()
    private var turnID = UUID().uuidString
    private var turnSource = "wake"
    private var followUpSeconds = 8
    private var deadline = Date.distantPast
    private var committedThrough = -1
    private var stableSpans: Set<String> = []
    private var pendingDecision: String?
    private var sessionEpoch = UUID()
    private var thermalWarned = false
    private var batteryWarned = false
    private let warningVoice = AVSpeechSynthesizer()
    private let logger = Logger(subsystem: "com.amoslabs.meetingcompanion", category: "session")

    init(api client: PlatformClient = .configured, loginStorage: any LoginStorage = DeviceLoginStorage(),
         continuityStore: ContinuityStore? = try? ContinuityStore(), preferences: UserDefaults = .standard, monitorNetwork: Bool = true) {
        api = client
        let companyAuth = CompanyAuth(api: client,storage:loginStorage)
        auth = companyAuth
        let shared = ContinuityModel(api:client,token:{ force in try await companyAuth.token(force:force) },store:continuityStore,preferences:preferences,monitorNetwork:monitorNetwork)
        continuity = shared
        workerDecisionsModel = WorkerDecisionModel(continuity:shared,api:client,token:{ force in try await companyAuth.token(force:force) })
        workerPush = WorkerOutcomePush(api:client,token:{ force in try await companyAuth.token(force:force) })
        conversation = ConversationModel(api: client, token: { force in try await companyAuth.token(force: force) })
        playback = PlatformPCMPlayer(engine: audio.engine)
        continuity.onContext = { [weak self] link, _ in
            guard let self else { return }
            self.conversation.setContinuityContext(link,managed:self.continuity.enabled,privateMode:self.continuity.enabled && self.continuity.stream == .private)
        }
        continuity.onInvalidated = { [weak self] in
            self?.workerPush.stop()
            self?.workerDecisionsModel.contextChanged()
            self?.conversation.resetLinkedSession()
        }
        continuity.onScopeChange = { [weak self] in self?.workerDecisionsModel.contextChanged(); self?.conversation.handleInterruption() }
        continuity.onForeground = { [weak self] in self?.workerDecisionsModel.cancelReviewOnly(); self?.conversation.handleInterruption() }
        continuity.onForgotten = { [weak self] in self?.conversation.discardLinkedContext() }
        continuity.onWorkersChanged = { [weak self] in
            guard let self else { return }
            self.workerDecisionsModel.refreshed()
            self.workerPush.configure(self.continuity.ready ? self.continuity.scope : nil)
        }
        workerPush.onAuthorizationFailure = { [weak shared] in shared?.lockScope() }
        conversation.beforeInput = { [weak shared] in await shared?.authorizeInput() ?? false }
        conversation.speechTerms = { [weak self] in
            guard let self, !self.switchingCompany else { return [] }
            guard case .loaded(let context) = self.operatorProjection.state,
                  context.tenantID == self.currentCompanyID else { return [self.selectedCompany] }
            return [self.selectedCompany] + context.selectedPackages.map(\.title) + context.visibleWork.map(\.name)
        }
        conversation.onAuthorizationFailure = { [weak shared] in shared?.lockScope() }
        conversation.onLinkedConnectionLost = { [weak shared] in shared?.requireCatchup() }
        conversation.onHistoryChanged = { [weak shared] in await shared?.refresh() }
        workerDecisionsModel.primaryKeyID = { [weak self] in self?.identity?.oauthClientID != nil ? self?.identity?.approvalKeyID : nil }
        workerDecisionsModel.readback = { [weak self] text, ready, cancelled in
            guard let self else { throw CancellationError() }
            self.prepareConversation()
            try await self.conversation.readWorkerDecision(text,ready:ready,cancelled:cancelled)
        }
        workerDecisionsModel.cancelReadback = { [weak self] in self?.conversation.cancelWorkerDecisionReadback() }
        workerDecisionsModel.announce = { [weak self] in self?.conversation.announceWorkerStatus($0) }
        conversation.onWorkerChoice = { [weak self] in self?.workerDecisionsModel.heard($0) ?? false }
        conversation.onDecisionChanged = { [weak self] in self?.decisionRevision += 1 }
        conversation.onWorkChanged = { [weak self] in self?.refreshOperatorContext() }
        conversation.approveDecision = { [weak self] approval, approve in
            guard let self, let identity = self.identity, let keyID = identity.approvalKeyID,
                  identity.oauthClientID != nil else { throw APIError(status: 403, code: "approval_sign_in_required") }
            let epoch = self.companyEpoch
            let account = WorkerAccount(tenant:identity.tenantID,user:identity.userID)
            let bearer = try await self.auth.token()
            guard epoch == self.companyEpoch else { throw CancellationError() }
            let challenge: ApprovalChallenge = try await self.api.post("api/v1/approvals/\(approval.id)/challenge",
                body: ["decision": approve ? "approve" : "deny"], token: bearer,account:account)
            guard epoch == self.companyEpoch else { throw CancellationError() }
            try challenge.validate(approvalID: approval.id, approve: approve, company: identity.tenantID, user: identity.userID)
            let signature = try await ApprovalKey.sign(challenge.message, keyID: keyID)
            guard epoch == self.companyEpoch else { throw CancellationError() }
            let decisionBearer = try await self.auth.token()
            guard epoch == self.companyEpoch else { throw CancellationError() }
            let _: [String: JSONValue] = try await self.api.post("api/v1/approvals/\(approval.id)/\(approve ? "approve" : "deny")",
                body: ["challenge_id":challenge.challengeID,"signature":signature], token: decisionBearer,account:account)
        }
        SessionCommands.model = self
        SessionCommands.startRouter.suspend()
        CompanionConnection.removeAbandonedOutboxes()
        audio.onLevel = { [weak self] level in
            guard let self, self.microphoneActive else { return }
            self.inputLevel = level
            if !self.hasMeetingInput { self.hasMeetingInput = true }
        }
        audio.canPromptRecognition = { [weak self] in
            guard let self else { return false }
            return self.microphoneActive && !self.playback.isSpeaking &&
                self.session.approval == nil && !self.session.connectionLost && !self.turnEndpoint.speechActive &&
                (self.session.dialogue == .addressed || Date() < self.deadline)
        }
        audio.onInputStalled = { [weak self] in self?.hasMeetingInput = false; self?.inputLevel = 0 }
        playback.onLevel = { [weak self] in self?.outputLevel = $0 }
        playback.onStopped = { [weak self] in self?.audio.endSpeechOutput() }
        audio.onTranscript = { [weak self] in self?.transcribed($0) }
        audio.onVoiceActivity = { [weak self] in self?.voiceActivity($0) }
        audio.onFailure = { [weak self] failure in self?.captureFailed(failure) }
        playback.onEvent = { [weak self] type, payload in self?.connection?.record(type, payload) }
        playback.onStarted = { [weak self] in
            guard let self else { return }
            self.audio.beginSpeechOutput(text: self.spokenReplyText)
            self.session.dialogue = .speaking; self.refreshActivity()
        }
        playback.onFinished = { [weak self] audible in
            guard let self else { return }
            self.audio.endSpeechOutput()
            self.voiceAvailable = audible
            if !audible {
                self.error = "AMOS returned no audible reply. Ask the platform team to check the voice service."
            }
            self.openFollowUp(acknowledge: false)
        }
        playback.onInterrupted = { [weak self] _ in
            self?.audio.endSpeechOutput()
            self?.session.dialogue = .following; self?.refreshActivity()
        }
        Task { [weak self] in
            guard let self else { return }
            defer {
                SessionCommands.startRouter.connect { [weak self] in self?.startFromShortcut() }
            }
            do {
                if let restored = try await auth.restore() {
                    self.acceptIdentity(restored)
                }
            } catch {
                if let failure = error as? APIError {
                    self.logger.error("Keychain status \(failure.status, privacy: .public)")
                    self.error = failure.status == Int(errSecInteractionNotAllowed)
                        ? "Unlock this iPhone to restore your AMOS sign-in."
                        : "AMOS could not open secure sign-in storage. Check the app’s signing and reinstall it."
                } else { self.error = "AMOS could not restore your sign-in. Sign in again." }
            }
        }
    }
    func enterMeeting() { conversation.disconnect(); destination = .conversation; meetingMode = true }
    func prepareConversation() { if session.isOpen { end(reason: "conversation") }; meetingMode = false }
    func leaveMeeting() { end(reason: "leave_meeting"); meetingMode = false }
    private func startFromShortcut() {
        guard !busy, !switchingCompany else { return }
        enterMeeting()
        guard identity != nil else {
            screen = .signIn
            if error == nil { error = "Sign in to AMOS, then run Start AMOS Meeting again." }
            return
        }
        if session.locallyPaused { resume() }
        else { start() }
    }
    private func acceptIdentity(_ login: LoginResponse) {
        clearDecisions()
        identity = login

        memberships = login.tenants.filter(\.isActive)
        selectedCompany = memberships.first(where: { $0.tenantID == login.tenantID })?.tenantName ?? login.tenantSlug
        password = ""
        screen = .room
        conversation.configure(company: login.tenantID, user: login.userID)
        continuity.configure(account:.init(tenant:login.tenantID,user:login.userID))
        if login.oauthClientID != nil { continuity.checkOAuthDefault() }
        conversation.nativeApprovalsAvailable = login.oauthClientID != nil && login.approvalKeyID != nil
            && ["owner", "admin"].contains(login.role)
        refreshOperatorContext()
    }
    func refreshOperatorContext() {
        guard let identity, !switchingCompany else { return }
        contextTask?.cancel()
        let epoch = companyEpoch
        let request = operatorProjection.begin(company: identity.tenantID)
        contextTask = Task { [weak self] in
            guard let self else { return }
            do {
                let context: OperatorContext
                do { context = try await api.operatorContext(accessToken: auth.token()) }
                catch let failure as APIError where failure.status == 401 {
                    context = try await api.operatorContext(accessToken: auth.token(force: true))
                }
                try Task.checkCancellation()
                guard epoch == companyEpoch else { return }
                try operatorProjection.accept(context, request: request)
            } catch is CancellationError { return }
            catch {
                guard epoch == companyEpoch, !Task.isCancelled else { return }
                let failure = error as? APIError
                let message: String
                switch failure?.code {
                case "company_mismatch": message = "AMOS returned another company's work. Nothing was displayed."
                case "unsupported_context": message = "This app needs an update to read your workspace."
                default:
                    message = failure?.status == 403 ? "Your account cannot view this company's work." : "Your work could not be loaded. Try again."
                }
                operatorProjection.fail(message, request: request)
            }
        }
    }
    func switchCompany(to membership: CompanyMembership) {
        guard !busy, !switchingCompany, membership.isActive,
              let original = identity, membership.tenantID != original.tenantID else { return }
        clearDecisions()
        conversation.clearVisibleScope()
        end(reason: "company_switch")
        companyEpoch = UUID(); let epoch = companyEpoch
        contextTask?.cancel(); operatorProjection.clear(); messageDraft = ""
        selectedCompany = "Switching company…"; meetingMode = false
        switchingCompany = true; busy = true
        operation = Task {
            do {
                let response = try await auth.switchCompany(to: membership)
                try Task.checkCancellation()
                guard epoch == companyEpoch else { return }
                switchingCompany = false; busy = false
                acceptIdentity(response)
                destination = .conversation
            } catch {
                guard epoch == companyEpoch else { return }
                switchingCompany = false; busy = false
                if let failure = error as? APIError, failure.invalidatesLogin {
                    signOut(); self.error = "Your AMOS sign-in expired. Sign in again."; return
                }
                acceptIdentity(original)
                self.error = "AMOS could not switch companies. Your previous company is still selected."
            }
        }
    }
    var currentCompanyID: String? { identity?.tenantID }
    var codingReviewScope: UUID { companyEpoch }

    func signInWithBrowser() {
        guard !busy else { return }
        conversation.handleInterruption()
        if session.isOpen { pause(reason: "sign_in") }
        busy = true; error = nil; let epoch = companyEpoch
        operation = Task {
            defer { if epoch == companyEpoch { busy = false } }
            do {
                let response = try await browserSignIn.signIn(api: api)
                guard epoch == companyEpoch else { return }
                if let identity, identity.tenantID != response.tenantID || identity.userID != response.userID {
                    throw APIError(status: 0, code: "company_mismatch")
                }
                try await auth.store(response)
                guard epoch == companyEpoch else { return }
                acceptIdentity(response)
            } catch {
                guard epoch == companyEpoch else { return }
                self.error = "AMOS sign-in was cancelled or could not finish. No decision was approved. Try again, or use email sign-in for meetings."
            }
        }
    }
    func signIn() {
        guard !busy else { return }
        guard !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !password.isEmpty else {
            error = "That email or password did not match."; return
        }
        busy = true; error = nil
        operation = Task {
            defer { busy = false }
            do {
                let result = try await api.login(email: email.trimmingCharacters(in: .whitespacesAndNewlines), password: password)
                try Task.checkCancellation()
                if result.tenants.filter(\.isActive).count > 1 {
                    memberships = result.tenants.filter(\.isActive)
                    screen = .companies
                    // Password retained in memory only until the explicit tenant login finishes.
                } else {
                    try await auth.store(result); acceptIdentity(result)
                }
            } catch {
                password = ""
                self.error = (error as? APIError)?.loginSentence ?? "AMOS could not sign you in. Try again."
            }
        }
    }
    func selectCompany(_ membership: CompanyMembership) {
        guard !busy else { return }
        busy = true; error = nil
        operation = Task {
            defer { busy = false }
            do {
                let result = try await api.login(email: email.trimmingCharacters(in: .whitespacesAndNewlines),
                                                 password: password, tenantID: membership.tenantID)
                try Task.checkCancellation()
                try await auth.store(result); acceptIdentity(result)
            } catch {
                password = ""; screen = .signIn
                self.error = (error as? APIError)?.loginSentence ?? "AMOS could not sign you in. Try again."
            }
        }
    }
    func signOut() {
        clearDecisions()
        browserSignIn.cancel(); conversation.disconnect(clearSaved: true)
        companyEpoch = UUID(); contextTask?.cancel(); operatorProjection.clear()
        messageDraft = ""; destination = .conversation; meetingMode = false; switchingCompany = false; busy = false
        end(reason: "sign_out")
        operation?.cancel()
        identity = nil; password = ""; email = ""; memberships = []; selectedCompany = ""
        screen = .signIn
        Task { await auth.clear() }
    }
    // Review uses the existing company identity, independently of meeting audio.
    func codingJobs() async throws -> [CodingJobSummary] {
        guard !switchingCompany else { throw CancellationError() }
        let epoch = companyEpoch
        let expected = identity
        guard expected != nil else { throw APIError(status: 401, code: "invalid_refresh_token") }
        let jobs: [CodingJobSummary]
        do { jobs = try await api.codingJobs(accessToken: auth.token()) }
        catch let failure as APIError where failure.status == 401 {
            jobs = try await api.codingJobs(accessToken: auth.token(force: true))
        }
        try Task.checkCancellation()
        guard epoch == companyEpoch, !switchingCompany, identity?.userID == expected?.userID, identity?.tenantID == expected?.tenantID else { throw CancellationError() }
        return jobs
    }
    func codingJob(id: String) async throws -> CodingJobReview {
        guard !switchingCompany else { throw CancellationError() }
        let epoch = companyEpoch
        let expected = identity
        guard expected != nil else { throw APIError(status: 401, code: "invalid_refresh_token") }
        let job: CodingJobReview
        do { job = try await api.codingJob(id: id, accessToken: auth.token()) }
        catch let failure as APIError where failure.status == 401 {
            job = try await api.codingJob(id: id, accessToken: auth.token(force: true))
        }
        try Task.checkCancellation()
        guard epoch == companyEpoch, !switchingCompany, identity?.userID == expected?.userID, identity?.tenantID == expected?.tenantID else { throw CancellationError() }
        return job
    }
    func start() {
        guard !busy, !switchingCompany, !session.isOpen, let identity else { return }
        sessionEpoch = UUID(); let epoch = sessionEpoch
        session.prepare(); presentation.hide(); error = nil; thermalWarned = false; batteryWarned = false
        playback.reset()
        resetTurn(); stableSpans = []; committedThrough = -1; turnID = UUID().uuidString
        receivedEvents = 0; sentSpans = 0; voiceAvailable = true
        operation = Task {
            do {
                #if DEBUG
                startupDiagnostic("AMOS start: preparing speech assets and audio")
                #endif
                try await audio.prepare()
                #if DEBUG
                startupDiagnostic("AMOS start: audio prepared")
                #endif
                try Task.checkCancellation()
                var body = PlatformClient.SessionRequest(deviceModel: Self.machineID, osVersion: UIDevice.current.systemVersion,
                    echoCancel: audio.echoCancelled, speechAsset: "installed", bouncer: "unavailable",
                    appVersion: "\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") ?? "") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") ?? ""))")
                body.voice = CompanionVoice.selected().rawValue
                let created: PlatformClient.SessionResponse
                do { created = try await api.createSession(body, accessToken: auth.token()) }
                catch let failure as APIError where failure.status == 401 {
                    created = try await api.createSession(body, accessToken: auth.token(force: true))
                }
                try Task.checkCancellation()
                guard epoch == sessionEpoch else { return }
                #if DEBUG
                startupDiagnostic("AMOS start: session created")
                #endif
                followUpSeconds = created.effectiveFollowUpSeconds
                await audio.setTerms(created.terms ?? [])
                let connection = try CompanionConnection(api: api, identity: identity, created: created,
                    tokenProvider: { [auth] force in try await auth.token(force: force) })
                self.connection = connection
                connection.onEvent = { [weak self] event in
                    guard let self, self.sessionEpoch == epoch else { return }; self.receive(event)
                }
                connection.onDisconnect = { [weak self] in
                    guard let self, self.sessionEpoch == epoch else { return }
                    self.playback.interrupt(reason: "gap"); self.session.disconnect(); self.presentation.hide(); self.refreshActivity()
                }
                connection.onFatal = { [weak self] error in
                    guard let self, self.sessionEpoch == epoch else { return }; self.transportFailed(error)
                }
                connection.voice = { CompanionVoice.selected() }
                connection.open(startPayload: ["follow_up_seconds": .number(Double(followUpSeconds)),
                    "terms_applied": .bool(audio.termsApplied), "echo_cancel": .bool(audio.echoCancelled),
                    "bouncer": .string("unavailable")])
            } catch {
                guard epoch == sessionEpoch, !Task.isCancelled, !(error is CancellationError) else { return }
                audio.stop(); microphoneActive = false; session.end()
                self.error = (error as? RoomAudioError)?.errorDescription ?? "AMOS could not start this meeting. Try again."
                if let error = error as? APIError, error.invalidatesLogin { signOut() }
            }
        }
    }
    func togglePause() {
        if session.capture == .paused { resume() } else { pause(reason: "user") }
    }
    func pause(reason: String) {
        guard session.isOpen else { return }
        operation?.cancel()
        playback.interrupt(reason: "stop_phrase"); warningVoice.stopSpeaking(at: .immediate)
        audio.stop(); microphoneActive = false
        followUp?.cancel(); resetTurn()
        session.pause()
        connection?.record("session.pause", ["reason": .string(reason)])
        UIApplication.shared.isIdleTimerDisabled = false
        refreshActivity()
    }
    private func resume() {
        guard !busy, session.capture == .paused else { return }
        busy = true
        operation = Task {
            defer { busy = false }
            do {
                try await audio.prepare(); try Task.checkCancellation()
                try audio.startCapture(); microphoneActive = true
                // Analyzer timestamps restart at zero for every new capture stream.
                committedThrough = -1; stableSpans = []; resetTurn()
                session.resume(); connection?.record("session.resume")
                UIApplication.shared.isIdleTimerDisabled = true
                refreshActivity()
            } catch {
                audio.stop(); microphoneActive = false
                self.error = (error as? RoomAudioError)?.errorDescription ?? "AMOS could not resume the microphone. Try again."
            }
        }
    }
    func end(reason: String = "user") {
        sessionEpoch = UUID()
        operation?.cancel(); followUp?.cancel(); commitTask?.cancel(); approvalTimeout?.cancel()
        playback.interrupt(reason: "stop_phrase"); warningVoice.stopSpeaking(at: .immediate)
        audio.stop(); microphoneActive = false; session.end(); presentation.hide(); resetTurn()
        UIApplication.shared.isIdleTimerDisabled = false
        activity.end()
        let connection = connection; self.connection = nil
        Task { await connection?.close(reason: reason) }
    }
    func address() {
        guard session.capture == .capturing, !session.connectionLost else { return }
        if playback.isSpeaking { playback.interrupt(reason: "barge_in") }
        turnSource = "tap"; openFollowUp()
    }
    private func openFollowUp(acknowledge: Bool = true) {
        guard session.capture == .capturing, !session.connectionLost else { return }
        if acknowledge {
            let firstAcknowledgement = session.dialogue != .addressed
            session.address()
            if firstAcknowledgement, UIApplication.shared.applicationState == .active {
                UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.7)
            }
        } else { session.waitForNextRequest() }
        refreshActivity()
        deadline = Date().addingTimeInterval(Double(followUpSeconds))
        followUp?.cancel()
        followUp = Task {
            try? await Task.sleep(for: .seconds(followUpSeconds))
            guard !Task.isCancelled else { return }
            deadline = .distantPast
            session.dialogue = .following
            refreshActivity()
        }
    }
    private func transcribed(_ span: TranscriptSpan) {
        guard microphoneActive, span.endMS > committedThrough else { return }
        guard span.hasSpokenContent else {
            if turnEndpoint.applyPunctuationBoundary(span, to: &turnParts, at: ProcessInfo.processInfo.systemUptime) {
                scheduleCommit()
            }
            return
        }
        let wake = Addressing.isWakePhrase(span.text)
        if playback.isSpeaking {
            // An uncancelled loudspeaker must not wake itself. Text stop/wake remains the fallback.
            guard audio.echoCancelled || wake || Self.isStop(span.text) else { return }
            playback.interrupt(reason: Self.isStop(span.text) ? "stop_phrase" : "barge_in")
            session.dialogue = .interrupted
            deadline = Date().addingTimeInterval(Double(followUpSeconds))
        }
        let addressed = wake || session.dialogue == .addressed || Date() < deadline || !turnParts.isEmpty
        if addressed, session.dialogue != .addressed {
            if wake { turnSource = "wake" }
            openFollowUp()
        }
        if span.isFinal {
            let key = "\(span.startMS):\(span.endMS)"
            if stableSpans.insert(key).inserted {
                connection?.record("transcript.final", ["span_id": .string(UUID().uuidString),
                    "text": .string(span.text), "start_ms": .number(Double(span.startMS)),
                    "end_ms": .number(Double(span.endMS)), "mode": .string(addressed ? "addressed" : "following")])
                sentSpans += 1
            }
        }
        guard addressed else { return }
        if !span.isFinal, turnParts.values.contains(where: {
            $0.isFinal && $0.startMS < span.endMS && $0.endMS > span.startMS
        }) { return }
        let receivedFinal = span.isFinal
        let span = session.approval == nil ? VoiceTurnEndpoint.spokenRevision(span, in: turnParts) : span
        for (key, old) in turnParts where old.startMS < span.endMS && old.endMS > span.startMS {
            turnParts.removeValue(forKey: key)
        }
        turnParts[span.startMS] = span
        if !span.isFinal {
            connection?.record("transcript.partial", ["turn_id": .string(turnID), "text": .string(turnText)])
        }
        turnEndpoint.transcript(final: receivedFinal, at: ProcessInfo.processInfo.systemUptime, endMS: span.endMS)
        scheduleCommit()
    }
    private var turnText: String {
        turnParts.sorted(by: { $0.key < $1.key }).map(\.value.text).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private func resetTurn() {
        captureID = UUID()
        deadline = .distantPast
        commitTask?.cancel()
        turnParts.removeAll()
        turnEndpoint = VoiceTurnEndpoint()
        finalizingTurn = false
    }

    private func voiceActivity(_ speaking: Bool) {
        guard microphoneActive else { return }
        turnEndpoint.speech(speaking, at: ProcessInfo.processInfo.systemUptime)
        scheduleCommit()
    }

    private func scheduleCommit() {
        guard !finalizingTurn, !turnParts.isEmpty else { return }
        commitTask?.cancel()
        let delay: TimeInterval
        if Self.isStop(turnText) {
            delay = 0.25
        } else {
            let conversational = session.approval == nil && !Addressing.isOnlyWakePhrase(turnText)
            guard let wait = turnEndpoint.delay(for: turnText, at: ProcessInfo.processInfo.systemUptime,
                                                conversational: conversational, input: audio.pause) else { return }
            delay = wait
        }
        commitTask = Task {
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled, microphoneActive else { return }
            await commitTurn()
        }
    }

    private func commitTurn() async {
        guard !finalizingTurn, !turnParts.isEmpty else { return }
        let capture = captureID
        let speechBeginnings = turnEndpoint.speechBeginnings
        let through = turnParts.values.map(\.endMS).max() ?? 0
        var reschedule = false
        finalizingTurn = true
        defer {
            if captureID == capture {
                finalizingTurn = false
                if reschedule { scheduleCommit() }
            }
        }
        if !Self.isStop(turnText), !Addressing.isOnlyWakePhrase(turnText),
           turnParts.values.contains(where: { !$0.isFinal }) {
            do { try await audio.finalizeTranscript(through: through) }
            catch RoomAudioError.finalization { /* Submit the latest words after the bounded wait. */ }
            catch is CancellationError { return }
            catch {
                if captureID == capture, microphoneActive, !Task.isCancelled {
                    self.error = "AMOS couldn’t finish hearing this request. Try speaking again."
                }
                return
            }
        }
        guard captureID == capture, !Task.isCancelled, microphoneActive else { return }
        let text = turnText
        guard !text.isEmpty else { return }
        if !Self.isStop(text) && (turnEndpoint.speechActive || turnEndpoint.speechBeginnings != speechBeginnings ||
            (session.approval == nil && audio.pause.waitingForWords(after: through)) ||
            turnParts.values.contains(where: { $0.endMS > through + 100 })) {
            reschedule = true
            return
        }
        committedThrough = turnParts.values.map(\.endMS).max() ?? committedThrough
        turnParts = [:]
        turnEndpoint = VoiceTurnEndpoint()
        let normalized = text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
        if normalized.contains("back to the meeting") {
            session.dialogue = .following; deadline = .distantPast; followUp?.cancel(); return
        }
        if Addressing.isOnlyWakePhrase(text) { openFollowUp(); return }
        var payload: [String: JSONValue] = ["turn_id": .string(turnID), "text": .string(text), "source": .string(turnSource)]
        turnID = UUID().uuidString
        if Self.isStop(text) { payload["label"] = .string("stop") }
        connection?.record("turn.commit", payload)
        followUp?.cancel(); deadline = .distantPast
        session.dialogue = Self.isStop(text) ? .following : .preparingReply
        refreshActivity()
    }
    static func isStop(_ text: String) -> Bool {
        let normalized = text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
        return ["stop", "stop talking", "wait", "be quiet", "amos stop", "amos stop talking"].contains(normalized)
    }
    private func receive(_ event: ServerEvent) {
        defer { if session.isOpen { refreshActivity() } }
        receivedEvents += 1
        logger.debug("Capture state \(self.session.capture.rawValue, privacy: .public)")
        let p = event.payload
        switch event.type {
        case "worker.decision_changed": decisionRevision += 1
        case "session.ready":
            do {
                if !session.locallyPaused, !microphoneActive { try audio.startCapture(); microphoneActive = true }
                session.ready()
                #if DEBUG
                startupDiagnostic("AMOS ready: state=\(session.word) microphone=\(microphoneActive)")
                #endif
                UIApplication.shared.isIdleTimerDisabled = microphoneActive
                checkDeviceHealth()
            } catch { captureFailed(error) }
        case "session.snapshot":
            guard let snapshot = try? event.decodedPayload(SessionSnapshot.self) else { return }
            // A reconnect snapshot never restarts an interrupted generation.
            playback.interrupt(reason: "gap")
            session.reconcile(snapshot)
            if snapshot.capture == .capturing, !session.locallyPaused, !microphoneActive {
                do { try audio.startCapture(); microphoneActive = true; UIApplication.shared.isIdleTimerDisabled = true }
                catch { captureFailed(error) }
            }
            if snapshot.capture == .paused, microphoneActive { pause(reason: "interruption") }
            if snapshot.capture == .ended { end() }
        case "session.rejected":
            end(); error = "AMOS could not open this session. Sign in again and try."
        case "response.begin":
            guard microphoneActive, !session.locallyPaused, let id = p["response_id"]?.string,
                  let generation = p["generation"]?.integer else { return }
            followUp?.cancel(); deadline = .distantPast
            spokenReplyText = p["text"]?.string ?? ""
            if playback.begin(id: id, generation: generation) { session.dialogue = .preparingReply }
        case "response.audio":
            guard microphoneActive, !session.locallyPaused, let id = p["response_id"]?.string,
                  let generation = p["generation"]?.integer, let index = p["index"]?.integer,
                  p["sample_rate"]?.integer == 24_000, p["encoding"]?.string == "pcm_s16le",
                  let encoded = p["pcm"]?.string, let data = Data(base64Encoded: encoded) else { return }
            playback.append(id: id, generation: generation, index: index, data: data)
        case "response.done":
            if let id = p["response_id"]?.string, let generation = p["generation"]?.integer {
                playback.complete(id: id, generation: generation)
            }
        case "response.cancel":
            if p["response_id"]?.string == playback.order.responseID,
               p["generation"]?.integer == playback.order.generation { playback.interrupt(reason: "correction"); openFollowUp() }
        case "approval.request":
            if let approval = try? event.decodedPayload(Approval.self) { session.requestApproval(approval) }
        case "approval.clear":
            guard let id = p["approval_id"]?.string, let version = p["scope_version"]?.integer else { return }
            session.clearApproval(id: id, scopeVersion: version)
            if session.approval == nil {
                approvalTimeout?.cancel()
                if pendingDecision == "not_yet" { turnSource = "tap"; openFollowUp() }
                else { session.dialogue = .following }
                pendingDecision = nil
            }
        case "display.present", "display.clear":
            presentation.receive(type: event.type, payload: p)
        case "session.budget":
            let sentence = p["sentence"]?.string
            end()
            if let sentence { error = sentence; speakWarning(sentence) }
        default: break // Ignore future camera and motion events in this pilot.
        }
    }
    func resolve(approve: Bool) {
        guard let approval = session.approval, !session.decisionPending, !session.connectionLost else { return }
        session.decisionPending = true
        pendingDecision = approve ? "approve" : "not_yet"
        connection?.record("approval.resolve", ["approval_id": .string(approval.id),
            "scope_version": .number(Double(approval.scopeVersion)), "decision": .string(pendingDecision!)])
        approvalTimeout?.cancel()
        approvalTimeout = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, session.approval == approval else { return }
            session.decisionPending = false
        }
    }
    private func captureFailed(_ failure: Error) {
        pause(reason: "interruption")
        error = (failure as? RoomAudioError)?.errorDescription ?? RoomAudioError.recognition.errorDescription
    }
    private func transportFailed(_ error: Error) {
        end()
        if let failure = error as? APIError, failure.invalidatesLogin {
            signOut(); self.error = "Your AMOS sign-in expired. Sign in again."
        } else if let failure = error as? MeetingConnectionFailure {
            self.error = failure.errorDescription
        } else if let failure = error as? APIError {
            switch failure.code {
            case "session_unavailable": self.error = "The server could not find this meeting session after reconnecting. Try Start again."
            case "session_unauthorized": self.error = "AMOS could not authorize the meeting connection. Sign out and sign in again."
            case "invalid_socket_path": self.error = "AMOS returned an invalid meeting connection. The platform needs an update."
            case "session_expired": self.error = "This meeting session expired. Tap Start for a new session."
            default: self.error = "The meeting connection ended. Tap Start to reconnect."
            }
        } else { self.error = "The meeting connection ended. Tap Start to reconnect." }
    }
    func systemInterruption() { pause(reason: "interruption") }
    private func refreshActivity() {
        if session.isOpen { activity.update(company: selectedCompany, state: session) }
    }
    func routeChanged() {
        guard microphoneActive, !session.locallyPaused else { return }
        playback.interrupt(reason: "gap"); audio.stop(); microphoneActive = false
        resetTurn()
        operation?.cancel()
        operation = Task {
            do {
                try await audio.prepare(); try Task.checkCancellation()
                try audio.startCapture(); microphoneActive = true
                committedThrough = -1; stableSpans = []; resetTurn()
            } catch is CancellationError { return }
            catch { captureFailed(error) }
        }
    }
    func checkDeviceHealth() {
        if conversation.microphoneActive {
            let thermal = ProcessInfo.processInfo.thermalState
            if thermal == .serious || thermal == .critical {
                conversation.handleInterruption(); conversation.error = "This iPhone needs to cool down. Resume the microphone when it is ready."
            }
        }
        guard session.isOpen else { return }
        let state = ProcessInfo.processInfo.thermalState
        if state == .serious || state == .critical {
            pause(reason: "thermal")
            if !thermalWarned { thermalWarned = true; speakWarning("I need a minute. I’m too warm.") }
        }
        let device = UIDevice.current
        if !batteryWarned, device.batteryState == .unplugged,
           ProcessInfo.processInfo.isLowPowerModeEnabled || (device.batteryLevel >= 0 && device.batteryLevel < 0.2) {
            batteryWarned = true; speakWarning("Plug me in.")
        }
    }
    private func speakWarning(_ text: String) {
        let utterance = SpeechPace.utterance(text)
        utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        warningVoice.speak(utterance)
    }
    static var machineID: String {
        var system = utsname(); uname(&system)
        let size = MemoryLayout.size(ofValue: system.machine)
        return withUnsafePointer(to: &system.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: size) { String(cString: $0) }
        }
    }
}
