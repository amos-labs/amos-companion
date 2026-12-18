import SwiftUI
import AVFoundation
import Observation
import UIKit

@MainActor @Observable
final class ConversationModel: NSObject, AVSpeechSynthesizerDelegate {
    var state = ConversationState()
    var session: ConversationSession?
    var connected = false
    var starting = false
    var microphoneActive = false
    var speaking = false {
        didSet {
            // Require fresh input after playback. The output meter is not mic activity.
            if speaking != oldValue { receivingMicAudio = false }
        }
    }
    var speechSource: String?
    var speak = true
    var level: Double = 0
    var partial = ""
    var presentation = PresentationState()
    var error: String? { didSet { microphoneProblem = nil } }
    private(set) var microphoneProblem: RoomAudioError?
    var canRetryMicrophone: Bool {
        switch microphoneProblem {
        case .asset, .input, .recognition, .noAudio: true
        default: false
        }
    }
    private(set) var unavailableReplyID: String?
    var transferBusy = false {
        didSet {
            if oldValue && !transferBusy && microphoneActive && error == nil { scheduleCommit() }
        }
    }
    var shareURL: URL?
    var onDecisionChanged: (() -> Void)?
    var onWorkChanged: (() -> Void)?
    var onHistoryChanged: (() async -> Void)?
    private(set) var refreshingReplyID: String?
    var onLinkedConnectionLost: (() -> Void)?
    var onAuthorizationFailure: (() -> Void)?
    var beforeInput: (() async -> Bool)?
    var speechTerms: (() -> [String])?
    var onWorkerChoice: ((String) -> Bool)?
    private(set) var continuityLink: ContinuityLink?
    private(set) var managedContinuity = false
    private(set) var privateMode = false
    var privateAvailable: Bool { privateEngine.available }
    var scopeVersion: UUID { epoch }
    private let privateEngine: any PrivateConversationEngine
    private var privateTask: Task<Void,Never>?
    private var workerReadback: AVSpeechUtterance?
    private var workerReady: (@MainActor () -> Void)?
    private var workerCancelled: (@MainActor () -> Void)?
    private var awaitingWorkerChoice = false
    var approveDecision: ((ConversationApproval, Bool) async throws -> Void)?
    var nativeApprovalsAvailable = false
    let api: PlatformClient
    private let token: @Sendable (Bool) async throws -> String
    private let audio: RoomAudio
    private let socketFactory: (URLSessionWebSocketTask) -> any CompanionSocket
    private let finalizeRecognition: @MainActor (Int) async throws -> Void
    private let delivery: ConversationAudioDelivery
    private let playback: PlatformPCMPlayer
    private let localVoice = AVSpeechSynthesizer()
    private var fallbackPlayer: AVAudioPlayer?
    private var voiceTask: Task<Void, Never>?
    private var interruptionTask: Task<Void, Never>?
    private var commitTask: Task<Void, Never>?
    private var connection: ConversationConnection?
    private let store: ConversationStore
    private var company = ""
    private var user = ""
    private var epoch = UUID()
    private var microphoneRequest: UUID?
    var microphoneStarting: Bool { microphoneRequest != nil }
    private var captureID = UUID()
    private var receivingMicAudio = false
    var requestingMicrophonePermission: Bool { audio.requestingPermission }
    private var approvalBusy = false
    private var turnParts: [Int: TranscriptSpan] = [:]
    private var committedThrough = -1
    private var heardAudio: Set<String> = []
    private var voiceResponseID: String?
    private var requestedVoice = CompanionVoice.selected()
    private var responseVoices: [String: CompanionVoice] = [:]
    private var ignoredResponses: Set<String> = []
    private var endpoint = VoiceTurnEndpoint()
    private var submittingVoice = false
    private var requiresManualSend = false
    private var voiceRecovery = ConversationVoiceRecovery()
    var preparingVoice: Bool { voiceRecovery.waitingID != nil }
    var readyToSpeak: Bool {
        microphoneActive && receivingMicAudio && !starting && !microphoneStarting &&
        !speaking && !preparingVoice && !state.isBusy && !submittingVoice &&
        !transferBusy && partial.isEmpty && workerReadback == nil && !awaitingWorkerChoice &&
        (connection == nil || connected) && error == nil
    }
    var microphonePrompt: String {
        if readyToSpeak { return "Speak now" }
        if requiresManualSend && !partial.isEmpty { return "Review before sending" }
        if submittingVoice && !partial.isEmpty && !endpoint.speechActive { return "Sending…" }
        if transferBusy && microphoneActive && !speaking { return "Transferring file…" }
        if word == "Ready" { return "Tap to speak" }
        if word == "Listening" { return "Checking microphone" }
        if word == "Thinking", let id = state.activeResponseID,
           state.messages.last(where: { $0.id == id })?.text.isEmpty == false { return "Answering…" }
        return word
    }
    var word: String {
        if workerReadback != nil { return "Reviewing decision" }
        if awaitingWorkerChoice { return "Listening for your decision" }
        if starting { return "Connecting" }
        if microphoneStarting { return "Preparing microphone" }
        if connection != nil && !connected { return "Reconnecting" }
        if speaking { return "Speaking" }
        if microphoneActive, !partial.isEmpty { return "Hearing you" }
        if submittingVoice || state.isBusy { return "Thinking" }
        if preparingVoice { return "Preparing voice" }
        if microphoneActive { return receivingMicAudio ? "Listening" : "Checking microphone" }
        return "Ready"
    }
    init(api: PlatformClient, token: @escaping @Sendable (Bool) async throws -> String, store: ConversationStore = .init(),
         finalizeRecognition: (@MainActor (Int) async throws -> Void)? = nil,
         privateEngine: (any PrivateConversationEngine)? = nil,
         audioDelivery: ConversationAudioDelivery? = nil,
         socketFactory: @escaping (URLSessionWebSocketTask) -> any CompanionSocket = { SystemCompanionSocket($0) }) {
        let audio = RoomAudio()
        self.audio = audio
        self.finalizeRecognition = finalizeRecognition ?? { through in try await audio.finalizeTranscript(through: through) }
        self.api = api; self.token = token; self.store = store
        self.socketFactory = socketFactory
        self.privateEngine = privateEngine ?? OnDeviceConversation()
        playback = PlatformPCMPlayer(engine: audio.engine, maximumFrames: 1200)
        delivery = audioDelivery ?? ConversationAudioDelivery(audio: audio, playback: playback)
        super.init()
        localVoice.delegate = self
        audio.onLevel = { [weak self] level in self?.microphoneLevel(level) }
        audio.canPromptRecognition = { [weak self] in
            guard let self else { return false }
            return self.microphoneActive && !self.speaking && !self.preparingVoice &&
                !self.state.isBusy && !self.requiresManualSend &&
                self.ordinaryVoiceTurn && !self.endpoint.speechActive
        }
        audio.onInputStalled = { [weak self] in self?.receivingMicAudio = false; self?.level = 0 }
        audio.onTranscript = { [weak self] in self?.transcribed($0) }
        audio.onVoiceActivity = { [weak self] active in self?.voiceActivity(active) }
        audio.onFailure = { [weak self] error in self?.microphoneFailed(error) }
        playback.onLevel = { [weak self] in self?.level = $0 }
        playback.onStopped = { [weak self] in self?.audio.endSpeechOutput() }
        playback.onStarted = { [weak self] in
            guard let self else { return }
            self.beginSpeechOutput(id: self.playback.order.responseID)
        }
        playback.onFinished = { [weak self] audible in
            guard let self else { return }
            self.audio.endSpeechOutput(); self.speaking = false; self.level = 0
            if !audible, self.speak, let id = self.voiceResponseID, !self.ignoredResponses.contains(id),
               let text = self.state.messages.first(where: { $0.id == id })?.text, !text.isEmpty {
                let clean = ConversationReplyText.plainSpeech(text)
                guard !clean.isEmpty else { return }
                self.beginSpeechOutput(id: id, source: (self.responseVoices[id] ?? self.requestedVoice).fallbackSource)
                self.localVoice.speak(SpeechPace.utterance(clean, voice: self.responseVoices[id] ?? self.requestedVoice, isReply: true))
            }
        }
        playback.onInterrupted = { [weak self] _ in self?.audio.endSpeechOutput(); self?.speaking = false }
        playback.onEvent = { [weak self] kind, payload in
            guard let self else { return }
            let target = self.connection
            Task { try? await target?.send(kind, payload) }
        }
    }
    func configure(company: String, user: String) {
        if self.company == company, self.user == user { return }
        disconnect(); self.company = company; self.user = user; state = ConversationState(); session = nil
        #if DEBUG
        startupDiagnostic("AMOS conversation company scope: \(company)")
        #endif
        do {
            if let saved = try store.load(host: api.baseURL.absoluteString, company: company, user: user) {
                session = saved.session; state = saved.state; presentation = saved.presentation ?? PresentationState()
                if state.sending { state.sending = false; state.notice = "Your last message was not confirmed. Reconnect before sending it again." }
            }
            #if DEBUG
            startupDiagnostic("AMOS conversation restored: session=\(session != nil) cursor=\(state.lastServerSeq) busy=\(state.isBusy)")
            #endif
        } catch { self.error = "The saved conversation could not be opened. Start a new conversation." }
    }
    private var storageCompany: String {
        guard let link = continuityLink else { return company }
        return company + "/continuity/" + link.scope.conversation.uuidString + "/" + link.model.rawValue + "/" + String(link.clearAfter)
    }
    func resetLinkedSession() {
        guard managedContinuity else { return }
        disconnect(); session = nil; state = ConversationState(); heardAudio = []; ignoredResponses = []
    }
    func discardLinkedContext() {
        let previous = connection, response = state.activeResponseID ?? voiceResponseID
        connection = nil
        if managedContinuity { store.remove(host:api.baseURL.absoluteString,company:storageCompany,user:user) }
        resetLinkedSession()
        previous?.interruptAndClose(response)
    }
    func setContinuityContext(_ link: ContinuityLink?, managed: Bool, privateMode: Bool) {
        guard continuityLink != link || managedContinuity != managed || self.privateMode != privateMode else { return }
        disconnect(); session = nil; state = ConversationState(); presentation = PresentationState()
        heardAudio = []; ignoredResponses = []; privateEngine.reset()
        continuityLink = link; managedContinuity = managed; self.privateMode = privateMode
        if let link, let saved = try? store.load(host:api.baseURL.absoluteString,company:storageCompany,user:user), saved.link == link {
            session = saved.session; state = saved.state
            // Canonical text comes only from the drained SQLite feed, never from a replay cache.
            state.messages = []; state.sending = false
        }
    }
    func disconnect(clearSaved: Bool = false) {
        cancelWorkerDecisionReadback(); privateTask?.cancel(); privateTask = nil; privateEngine.reset()
        refreshingReplyID = nil
        epoch = UUID(); interruptionTask?.cancel(); interruptionTask = nil; connection?.close(); connection = nil; connected = false; starting = false; transferBusy = false; approvalBusy = false
        pauseMicrophone(); stopLocalAudio(); presentation.hide(); shareURL = nil
        voiceRecovery = ConversationVoiceRecovery()
        if clearSaved { store.clear(); state = ConversationState(); session = nil; company = ""; user = "" }
        try? FileManager.default.removeItem(at: shareDirectory)
    }
    func clearVisibleScope() {
        disconnect(); state = ConversationState(); session = nil; company = ""; user = ""
    }
    func newConversation() { if !privateMode { store.remove(host: api.baseURL.absoluteString, company: storageCompany, user: user) }; disconnect(); session = nil; state = ConversationState(); heardAudio = []; ignoredResponses = [] }
    func connect() async { await connect(microphoneRequest: nil) }

    private func connect(microphoneRequest expectedRequest: UUID?) async {
        #if DEBUG
        startupDiagnostic("AMOS conversation connect requested: starting=\(starting) scoped=\(!company.isEmpty) savedSession=\(session != nil)")
        #endif
        guard !starting, !company.isEmpty else { return }
        let currentEpoch = epoch
        starting = true; error = nil
        defer { if epoch == currentEpoch { starting = false } }
        if let beforeInput {
            let allowed = await beforeInput()
            guard epoch == currentEpoch else { return }
            guard allowed else { error = "Reconnect shared history before starting this conversation."; return }
        }
        guard epoch == currentEpoch, expectedRequest == nil || microphoneRequest == expectedRequest else { return }
        if privateMode {
            guard privateAvailable else { error = "Private mode needs an iPhone with Apple Intelligence enabled and its on-device model ready. Nothing was sent to AMOS."; return }
            connected = true
            return
        }
        guard !managedContinuity || continuityLink != nil else { error = "Shared history is still syncing. Try again when it’s ready."; return }
        do {
            if session == nil {
                let created: ConversationSession
                #if DEBUG
                startupDiagnostic("AMOS conversation: requesting session")
                #endif
                let link = continuityLink
                do {
                    let bearer = try await token(false)
                    guard epoch == currentEpoch else { return }
                    created = try await api.conversationSession(token:bearer,link:link)
                }
                catch let e as APIError where e.status == 401 && link == nil {
                    let bearer = try await token(true)
                    guard epoch == currentEpoch else { return }
                    created = try await api.conversationSession(token:bearer)
                }
                guard epoch == currentEpoch else { return }
                guard created.mode == "conversation", PlatformClient.socketURL(base: api.baseURL, path: created.websocketPath, sessionID: created.sessionID) != nil else {
                    throw APIError(status: 0, code: "invalid_socket_path")
                }
                #if DEBUG
                startupDiagnostic("AMOS conversation: session created")
                #endif
                session = created; persist()
            }
            guard let session, epoch == currentEpoch else { return }
            if connection == nil {
                let account = continuityLink?.scope.account
                let client = ConversationConnection(token: token, factory: { [api, socketFactory] bearer in
                    socketFactory(try api.conversationSocket(session, token: bearer,account:account))
                })
                client.pinned = account != nil
                client.onAuthorizationFailure = { [weak self] in self?.onAuthorizationFailure?() }
                client.cursor = { [weak self] in self?.state.lastServerSeq ?? 0 }
                client.speak = { [weak self] in self?.speak ?? false }
                client.voice = { CompanionVoice.selected() }
                client.onConnection = { [weak self] value in
                    guard let self, self.epoch == currentEpoch else { return }
                    self.connected = value
                    #if DEBUG
                    startupDiagnostic("AMOS conversation: connected=\(value)")
                    #endif
                    if value {
                        if self.managedContinuity { Task { await self.onHistoryChanged?() } }
                        self.playback.reset(); self.state.highestGeneration = 0
                        if let approval = self.state.approval {
                            let target = self.connection
                            Task { try? await target?.send("approval.settled", ["approval_id":.string(approval.id)]) }
                        }
                    }
                    if !value { self.stopLocalAudio(); self.playback.reset(); self.state.highestGeneration = 0; self.pauseMicrophone(); if self.managedContinuity { self.onLinkedConnectionLost?() } }
                }
                client.onEvent = { [weak self] event in guard self?.epoch == currentEpoch else { return }; self?.receive(event) }
                client.onFailure = { [weak self] message in guard self?.epoch == currentEpoch else { return }; self?.error = message; self?.connection = nil }
                connection = client; client.open()
            }
            for _ in 0..<200 {
                if connected || epoch != currentEpoch { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            guard epoch == currentEpoch, connected else { throw APIError(status: 0, code: "not_connected") }
        } catch {
            guard epoch == currentEpoch else { return }
            if handleAuthorization(error) { return }
            #if DEBUG
            startupDiagnostic("AMOS conversation open failed: status=\((error as? APIError)?.status ?? 0) code=\((error as? APIError)?.code ?? "local")")
            #endif
            if let e = error as? RoomAudioError { self.error = e.errorDescription }
            else if let e = error as? APIError, e.status == 404 { self.error = "Conversation is not enabled for this company. Meeting mode is still available."; session = nil }
            else if let e = error as? APIError, e.code == "unauthorized", let sentence = e.sentence, sentence.count <= 500 {
                self.error = sentence
            }
            else { self.error = "AMOS could not open the conversation. Check your connection and try again." }
        }
    }
    @discardableResult func send(_ text: String, interrupting: Bool = false) async -> Bool {
        await send(text, interrupting: interrupting, authorizedCapture: nil)
    }

    private func send(_ text: String, interrupting: Bool, authorizedCapture: UUID?) async -> Bool {
        if workerReadback != nil || awaitingWorkerChoice { let cancelled = workerCancelled; cancelWorkerDecisionReadback(); cancelled?() }
        #if DEBUG
        startupDiagnostic("AMOS conversation send requested: connected=\(connected) busy=\(state.isBusy) starting=\(starting) transfer=\(transferBusy)")
        #endif
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 8000, !transferBusy, !state.isBusy || interrupting else { return false }
        let currentEpoch = epoch
        if authorizedCapture == nil, let beforeInput {
            let allowed = await beforeInput()
            guard epoch == currentEpoch else { return false }
            guard allowed else { error = "Reconnect and sync shared history before sending. Nothing was resent."; return false }
        }
        guard epoch == currentEpoch, !state.isBusy || interrupting else { return false }
        if privateMode { return sendPrivate(text) }
        if !connected { await connect() }
        guard connected, epoch == currentEpoch else { return false }
        if speaking || preparingVoice { stopReply() }
        if let interruptionTask { await interruptionTask.value }
        guard epoch == currentEpoch, connected, !Task.isCancelled,
              authorizedCapture == nil || authorizedCapture == captureID,
              !state.isBusy || interrupting else { return false }
        unavailableReplyID = nil
        state.submitted(text); persist()
        do {
            guard let connection else { throw APIError(status: 0, code: "not_connected") }
            requestedVoice = CompanionVoice.selected()
            try await connection.send("message.send", ["text": .string(text)])
            #if DEBUG
            startupDiagnostic("AMOS conversation: message frame sent")
            #endif
            return true
        }
        catch { state.sending = false; state.notice = "Delivery was not confirmed. AMOS will not resend this message automatically."; persist(); return false }
    }
    func toggleMicrophone() async {
        if awaitingWorkerChoice || workerReadback != nil {
            let cancelled = workerCancelled
            cancelWorkerDecisionReadback()
            cancelled?()
            return
        }
        if microphoneActive { pauseMicrophone(); return }
        guard microphoneRequest == nil, !starting, workerReady == nil else { return }
        let request = UUID()
        let expected = epoch
        microphoneRequest = request
        error = nil
        defer { if microphoneRequest == request { microphoneRequest = nil } }
        if !connected {
            await connect(microphoneRequest: request)
        } else if let beforeInput, !(await beforeInput()) {
            if microphoneRequest == request, expected == epoch {
                error = "Shared history is still syncing. Try again when it’s ready."
            }
            return
        }
        guard microphoneRequest == request, expected == epoch, connected else { return }
        do { try await enableMicrophone() }
        catch is CancellationError { return }
        catch {
            guard microphoneRequest == request, expected == epoch else { return }
            microphoneFailed((error as? RoomAudioError) ?? .input)
        }
    }

    private func enableMicrophone() async throws {
        let currentEpoch = epoch
        let capture = captureID
        if speaking || preparingVoice { stopReply() }
        audio.stop()
        try await audio.prepare(allowStartupRetry: workerReady == nil)
        let amosTerms = ["AMOS", "Lintel", "Omarchy", "Continuity", "Plumbline", "Nuvola", "TCOLE"]
        let scopedTerms = privateMode ? [] : speechTerms?() ?? []
        var seen = Set<String>()
        await audio.setTerms((amosTerms + scopedTerms).filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted })
        guard epoch == currentEpoch, captureID == capture, connected || workerReady != nil else { throw CancellationError() }
        try audio.startCapture(allowStartupRetry: workerReady == nil)
        captureID = UUID()
        receivingMicAudio = false
        microphoneActive = true
        committedThrough = -1
        turnParts = [:]
        endpoint = VoiceTurnEndpoint()
        #if DEBUG
        startupDiagnostic("AMOS conversation microphone: active")
        #endif
    }
    func microphoneFailed(_ failure: Error) {
        let cancelled = workerCancelled
        cancelWorkerDecisionReadback()
        cancelled?()
        pauseMicrophone()
        let problem = (failure as? RoomAudioError) ?? .recognition
        error = problem.errorDescription
        if cancelled == nil { microphoneProblem = problem }
    }

    func handleInterruption() { stopReply(); pauseMicrophone() }
    var canEditTranscript: Bool {
        microphoneActive && !partial.isEmpty && workerReadback == nil && !awaitingWorkerChoice &&
        state.approval == nil && !speaking
    }

    /// Explicit editing ends this capture, including any pending automatic send.
    func takeTranscriptForEditing() -> String? {
        guard canEditTranscript else { return nil }
        let text = partial
        pauseMicrophone()
        return text
    }

    func pauseMicrophone() {
        captureID = UUID()
        receivingMicAudio = false
        microphoneRequest = nil; microphoneActive = false; commitTask?.cancel(); audio.stop(); level = 0; partial = ""; turnParts = [:]
        endpoint = VoiceTurnEndpoint(); submittingVoice = false; requiresManualSend = false
    }
    func setVoice(_ enabled: Bool) {
        speak = enabled
        if !enabled { stopLocalAudio() }
        let target = connection
        Task { try? await target?.send("voice.set", ["speak": .bool(enabled)]) }
    }
    func stopReply() {
        if workerReadback != nil || awaitingWorkerChoice { let cancelled = workerCancelled; cancelWorkerDecisionReadback(); cancelled?(); return }
        if privateMode {
            privateTask?.cancel(); privateTask = nil
            if let id = state.activeResponseID, let index = state.messages.firstIndex(where:{ $0.id == id }) { state.messages[index].status = "interrupted" }
            state.activeResponseID = nil; state.sending = false; stopLocalAudio(); return
        }
        guard speaking || preparingVoice || state.isBusy else { return }
        let id = state.activeResponseID ?? voiceResponseID
        if let id { ignoredResponses.insert(id) }
        let through = playback.order.responseID == id ? playback.order.throughIndex : nil
        stopLocalAudio()
        let target = connection
        interruptionTask = Task {
            var payload: [String: JSONValue] = [:]
            if let through { payload["through_index"] = .number(Double(through)) }
            if let id { payload["response_id"] = .string(id) }
            try? await target?.send("playback.interrupted", payload)
        }
    }
    private func stopLocalAudio() {
        unavailableReplyID = nil
        voiceRecovery.cancel(voiceRecovery.waitingID ?? voiceResponseID)
        voiceTask?.cancel(); voiceTask = nil; fallbackPlayer?.stop(); localVoice.stopSpeaking(at: .immediate)
        playback.interrupt(reason: "stop_phrase", notifyServer: false); audio.endSpeechOutput(); speaking = false; level = 0
    }
    private func beginSpeechOutput(id: String, source: String? = nil) {
        // Accepted user speech may already be waiting for its debounce. Keep
        // that turn; the input gate rejects speaker echo before turn assembly.
        audio.beginSpeechOutput(text: state.messages.first(where: { $0.id == id })?.text ?? "")
        voiceRecovery.heard(id)
        speechSource = source ?? (responseVoices[id] ?? requestedVoice).serverSource; speaking = true
    }
    func transcribed(_ span: TranscriptSpan) {
        guard microphoneActive, span.endMS > committedThrough else { return }
        guard span.hasSpokenContent else {
            if endpoint.applyPunctuationBoundary(span, to: &turnParts, at: ProcessInfo.processInfo.systemUptime) {
                scheduleCommit()
            }
            return
        }
        if !span.isFinal, turnParts.values.contains(where: {
            $0.isFinal && $0.startMS < span.endMS && $0.endMS > span.startMS
        }) { return }
        if workerReadback != nil { let cancelled = workerCancelled; cancelWorkerDecisionReadback(); cancelled?(); return }
        if speaking {
            guard audio.echoCancelled || Addressing.isWakePhrase(span.text) || CompanionModel.isStop(span.text) else { return }
            stopReply()
        } else if preparingVoice {
            stopReply()
        }
        if CompanionModel.isStop(span.text) { stopReply(); return }
        let receivedFinal = span.isFinal
        let span = ordinaryVoiceTurn ? VoiceTurnEndpoint.spokenRevision(span, in: turnParts) : span
        let firstWords = turnParts.isEmpty
        for (key, old) in turnParts where old.startMS < span.endMS && old.endMS > span.startMS { turnParts.removeValue(forKey: key) }
        turnParts[span.startMS] = span
        partial = turnParts.sorted(by: { $0.key < $1.key }).map(\.value.text).joined(separator: " ")
        endpoint.transcript(final: receivedFinal, at: ProcessInfo.processInfo.systemUptime, endMS: span.endMS)
        if firstWords, UIApplication.shared.applicationState == .active {
            UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.7)
        }
        scheduleCommit()
    }
    func microphoneLevel(_ newLevel: Double) {
        if microphoneActive && !speaking && !receivingMicAudio { receivingMicAudio = true }
        if !speaking { level = newLevel }
    }

    func voiceActivity(_ active: Bool) {
        guard microphoneActive else { return }
        endpoint.speech(active, at: ProcessInfo.processInfo.systemUptime)
        scheduleCommit()
    }

    private var ordinaryVoiceTurn: Bool {
        workerReadback == nil && !awaitingWorkerChoice && workerReady == nil && state.approval == nil
    }

    private func remainingPause() -> TimeInterval? {
        endpoint.delay(for: partial, at: ProcessInfo.processInfo.systemUptime,
                       conversational: ordinaryVoiceTurn && !Addressing.isOnlyWakePhrase(partial), input: audio.pause)
    }

    private func scheduleCommit() {
        guard !submittingVoice, !transferBusy, !requiresManualSend, !turnParts.isEmpty else { return }
        commitTask?.cancel()
        guard let delay = remainingPause() else { return }
        commitTask = Task {
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled, microphoneActive else { return }
            guard let remaining = remainingPause() else { return }
            if remaining > 0.02 { scheduleCommit(); return }
            await submitVoiceTurn(finalize: true)
        }
    }

    func submitVoiceTurn(finalize: Bool = false) async {
        guard microphoneActive, !partial.isEmpty, !transferBusy, !submittingVoice,
              !finalize || !requiresManualSend else { return }
        let currentEpoch = epoch
        let capture = captureID
        let speechBeginnings = endpoint.speechBeginnings
        let through = turnParts.values.map(\.endMS).max() ?? 0
        var reschedule = false
        submittingVoice = true
        defer {
            if epoch == currentEpoch, captureID == capture {
                submittingVoice = false
                if reschedule, microphoneActive, !turnParts.isEmpty { scheduleCommit() }
            }
        }

        if finalize, turnParts.values.contains(where: { !$0.isFinal }) {
            do { try await finalizeRecognition(through) }
            catch RoomAudioError.finalization { /* Use the latest words when Apple's final result times out. */ }
            catch is CancellationError { return }
            catch {
                if !Task.isCancelled, epoch == currentEpoch, captureID == capture {
                    requiresManualSend = true
                    self.error = "Speech wasn’t confirmed. Review the transcript and tap Send when it’s correct."
                }
                return
            }
        }
        guard !Task.isCancelled, epoch == currentEpoch, captureID == capture, microphoneActive else { return }
        if let beforeInput, !(await beforeInput()) {
            if epoch == currentEpoch, captureID == capture {
                requiresManualSend = true
                error = "Shared history couldn’t sync. Your words are still here. Try Send when it reconnects."
            }
            return
        }
        guard !Task.isCancelled, epoch == currentEpoch, captureID == capture, microphoneActive,
              !partial.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        // An ordinary final correction can update the words without restarting the turn.
        if transferBusy { reschedule = true; return }
        if finalize && (endpoint.speechActive || endpoint.speechBeginnings != speechBeginnings ||
                        (ordinaryVoiceTurn && audio.pause.waitingForWords(after: through)) ||
                        turnParts.values.contains(where: { $0.endMS > through + 100 })) {
            reschedule = true
            return
        }
        let text = partial
        committedThrough = turnParts.values.map(\.endMS).max() ?? committedThrough
        turnParts = [:]; partial = ""; endpoint = VoiceTurnEndpoint(); requiresManualSend = false
        reschedule = true
        if Addressing.isOnlyWakePhrase(text) { return }
        if onWorkerChoice?(text) == true { return }
        let decision = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if state.approval != nil, nativeApprovalsAvailable {
            if decision == "approve decision" { await decide(true); return }
            if decision == "decline decision" { await decide(false); return }
        }
        _ = await send(text, interrupting: true, authorizedCapture: capture)
    }
    private func receive(_ event: ConversationEvent) {
        guard let session else { return }
        if event.sessionID == session.sessionID, event.live != true, let seq = event.seq, seq > state.lastServerSeq + 1 {
            connection?.reconnect(); return
        }
        guard state.apply(event, sessionID: session.sessionID) else { return }
        #if DEBUG
        if event.type != "response.audio" { startupDiagnostic("AMOS conversation event: \(event.type), seq=\(event.seq ?? 0)") }
        #endif
        let p = event.payload
        if event.type == "response.begin", let id = p["response_id"]?.string {
            // Retain the request's accent for every fallback part of this reply.
            if responseVoices.count > 100 { responseVoices.removeAll() }
            responseVoices[id] = requestedVoice
        }
        if event.type == "response.text.delta", p["response_id"]?.string == voiceResponseID,
           let text = state.messages.first(where: { $0.id == voiceResponseID })?.text {
            audio.updateSpeechOutput(text: text)
        }
        if event.live == true {
            if event.type == "worker.decision_changed" { onDecisionChanged?(); return }
            if event.type == "response.interrupted", let generation = p["generation"]?.integer, generation >= state.highestGeneration {
                state.highestGeneration = generation; stopLocalAudio()
            }
            if event.type == "response.audio", speak, let id = p["response_id"]?.string, !ignoredResponses.contains(id),
               voiceRecovery.acceptsLive(id),
               let generation = p["generation"]?.integer, generation >= state.highestGeneration,
               let index = p["index"]?.integer, p["sample_rate"]?.integer == 24_000, p["encoding"]?.string == "pcm_s16le",
               let encoded = p["pcm"]?.string, let data = Data(base64Encoded: encoded), data.count == 4800 {
                do {
                    guard try delivery.deliver(id: id, generation: generation, index: index,
                                               bytes: data, capturing: microphoneActive) else { return }
                    if !heardAudio.contains(id) {
                        voiceTask?.cancel(); fallbackPlayer?.stop(); localVoice.stopSpeaking(at: .immediate)
                    }
                    state.highestGeneration = generation
                    voiceResponseID = id; heardAudio.insert(id)
                    voiceRecovery.heard(id)
                } catch {
                    // Even a temporary route change can lose frame zero. Do not
                    // enqueue the rest of the answer behind a permanent gap.
                    if heardAudio.contains(id) {
                        playback.interrupt(reason: "gap", notifyServer: false)
                        unavailableReplyID = id
                        voiceRecovery.outputUnavailable(id)
                        _ = voiceRecovery.liveFinished(id)
                        return
                    }
                    // Keep text and capture independent from a failed PCM graph.
                    // Use the saved reply once, even if audio arrived before text.
                    if voiceRecovery.liveFinished(id) == .fetch,
                       let text = state.messages.first(where: { $0.id == id })?.text {
                        playFallback(id: id, text: text)
                    }
                }
            }
            if event.type == "response.audio.done", let id = p["response_id"]?.string, let generation = p["generation"]?.integer {
                playback.complete(id: id, generation: generation)
                if generation >= state.highestGeneration, speak, !ignoredResponses.contains(id),
                   voiceRecovery.liveFinished(id) == .fetch,
                   let text = state.messages.first(where: { $0.id == id })?.text, !text.isEmpty {
                    playFallback(id: id, text: text)
                }
            }
            return
        }
        if event.type == "display.present" || event.type == "display.clear" { presentation.receive(type: event.type, payload: p) }
        if event.type == "worker.decision_changed" { onDecisionChanged?() }
        if event.type == "response.done", managedContinuity, let id = p["response_id"]?.string {
            // Keep the live answer visible until shared history takes its place.
            // The view still gates everything on scope and feed authorization.
            let expected = epoch
            if p["status"]?.string == "completed" { refreshingReplyID = id }
            Task { [weak self] in
                await self?.onHistoryChanged?()
                guard let self, self.epoch == expected, self.refreshingReplyID == id else { return }
                self.refreshingReplyID = nil
            }
        }
        if event.type.hasPrefix("work.") { onWorkChanged?() }
        if event.type == "response.done", let id = p["response_id"]?.string, speak,
           p["status"]?.string == "completed", !heardAudio.contains(id), !ignoredResponses.contains(id),
           let text = state.messages.first(where: { $0.id == id })?.text, !text.isEmpty {
            switch voiceRecovery.textFinished(id, liveExpected: session.voice == true) {
            case .wait: waitForLiveVoice(id: id, text: text)
            case .fetch: playFallback(id: id, text: text)
            case .none: break
            }
        }
        persist()
    }
    private func persist() {
        guard let session, !privateMode else { return }
        var savedState = state
        if managedContinuity { savedState.messages = []; savedState.files = []; savedState.work = []; savedState.question = nil; savedState.approval = nil; savedState.notice = nil; savedState.activity = nil }
        do { try store.save(.init(host: api.baseURL.absoluteString, company: storageCompany, user: user, session: session, state: savedState, presentation: managedContinuity ? nil : presentation,link:continuityLink)) }
        catch { state.notice = "AMOS could not save the conversation on this iPhone. Keep the app open until your reply finishes." }
    }
    private func waitForLiveVoice(id: String, text: String) {
        voiceTask?.cancel(); voiceResponseID = id
        let currentEpoch = epoch
        voiceTask = Task {
            try? await Task.sleep(for: .seconds(80))
            guard !Task.isCancelled, currentEpoch == epoch, speak,
                  !heardAudio.contains(id), !ignoredResponses.contains(id),
                  voiceRecovery.waitExpired(id) == .fetch else { return }
            playFallback(id: id, text: text)
        }
    }
    func retrySpokenReply() {
        guard let id = unavailableReplyID, speak, connected, !privateMode, !state.isBusy,
              !microphoneStarting, !speaking, !preparingVoice, !ignoredResponses.contains(id),
              let message = state.messages.last(where: { $0.role == "assistant" }),
              message.id == id, message.status == "completed", voiceRecovery.retryOutput(id) else { return }
        unavailableReplyID = nil
        playFallback(id: id, text: message.text)
    }
    private func playFallback(id: String, text: String) {
        let text = ConversationReplyText.plainSpeech(text)
        guard !text.isEmpty else { voiceRecovery.cancel(id); return }
        voiceTask?.cancel(); voiceResponseID = id
        let currentEpoch = epoch
        let selectedVoice = responseVoices[id] ?? requestedVoice
        voiceTask = Task {
            guard !Task.isCancelled, currentEpoch == epoch, speak else { return }
            var playedPart = false
            do {
                guard let session, UUID(uuidString: id) != nil else { throw APIError(status: 0, code: "missing_audio") }
                var part = 0, parts = 1
                var pending: Task<(Data, HTTPURLResponse), Error>? = Task { try await self.fetchSpeech(session: session, response: id, part: 0, voice: selectedVoice, epoch: currentEpoch) }
                defer { pending?.cancel() }
                while part < parts, !Task.isCancelled, currentEpoch == epoch, let download = pending {
                    let (data, response) = try await withTaskCancellationHandler(operation: { try await download.value }, onCancel: { download.cancel() })
                    guard !Task.isCancelled, currentEpoch == epoch else { return }
                    parts = min(100, Int(response.value(forHTTPHeaderField: "x-amos-parts") ?? "1") ?? 1)
                    part += 1
                    if part < parts {
                        let next = part
                        pending = Task { try await self.fetchSpeech(session: session, response: id, part: next, voice: selectedVoice, epoch: currentEpoch) }
                    } else { pending = nil }
                    // A stored part can contain only nonspoken markup or an aside.
                    // The server intentionally skips it, but later parts still matter.
                    if response.statusCode == 204 { continue }
                    guard !data.isEmpty else { throw APIError(status: 0, code: "empty_audio") }
                    let format = response.value(forHTTPHeaderField: "x-amos-audio-format") ?? "wav"
                    guard ["wav", "mp3"].contains(format) else { throw APIError(status: 0, code: "unsupported_audio") }
                    let player = try AVAudioPlayer(data: data)
                    let pace = SpeechPace.selected(voice: selectedVoice)
                    player.enableRate = pace != .standard
                    player.rate = pace.playbackRate
                    try audio.prepareStandaloneOutput(microphoneActive: microphoneActive)
                    fallbackPlayer = player
                    guard player.play() else { throw APIError(status: 0, code: "audio_playback") }
                    playedPart = true
                    beginSpeechOutput(id: id)
                    while player.isPlaying, !Task.isCancelled {
                        // Stay responsive at the end without busy-polling a long reply.
                        let remaining = (player.duration - player.currentTime) / Double(pace.playbackRate)
                        try await Task.sleep(for: .seconds(min(0.1, max(0.015, remaining))))
                    }
                }
                guard !Task.isCancelled, currentEpoch == epoch else { return }
                if !playedPart { voiceRecovery.cancel(id) }
                audio.endSpeechOutput(); speaking = false
            } catch {
                guard !Task.isCancelled, currentEpoch == epoch, speak else { return }
                if handleAuthorization(error) {
                    audio.endSpeechOutput()
                    speaking = false
                    voiceRecovery.cancel(id)
                    return
                }
                // Never automatically repeat already-played parts, or speak over mic setup.
                if !playedPart, !(error is CancellationError) {
                    do {
                        try audio.prepareStandaloneOutput(microphoneActive: microphoneActive)
                        let utterance = SpeechPace.utterance(text, voice: selectedVoice, isReply: true)
                        beginSpeechOutput(id: id, source: selectedVoice.fallbackSource)
                        localVoice.speak(utterance)
                        return
                    } catch { /* Leave the written answer available for manual playback. */ }
                }
                audio.endSpeechOutput()
                speaking = false
                voiceRecovery.outputUnavailable(id)
                unavailableReplyID = id
            }
        }
    }
    private func fetchSpeech(session: ConversationSession, response: String, part: Int, voice: CompanionVoice, epoch expected: UUID) async throws -> (Data, HTTPURLResponse) {
        let bearer = try await token(false)
        guard epoch == expected, !Task.isCancelled else { throw CancellationError() }
        return try await api.conversationSpeech(sessionID: session.sessionID, responseID: response,
            part: part, voice: voice, token: bearer,account:continuityLink?.scope.account)
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let utteranceID = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            if let self, self.workerReadback.map(ObjectIdentifier.init) == utteranceID {
                self.workerReadback = nil
                let ready = self.workerReady
                self.pauseMicrophone(); self.audio.endSpeechOutput(); self.speaking = false
                do {
                    try await Task.sleep(for:.milliseconds(350))
                    guard self.workerReady != nil else { return }
                    try await self.enableMicrophone()
                    self.awaitingWorkerChoice = true; ready?()
                    UIImpactFeedbackGenerator(style:.light).impactOccurred()
                } catch { let cancelled = self.workerCancelled; self.cancelWorkerDecisionReadback(); cancelled?() }
                return
            }
            guard let self, !self.playback.isSpeaking, self.fallbackPlayer?.isPlaying != true else { return }
            guard self.workerReady == nil else { return }
            self.audio.endSpeechOutput(); self.speaking = false
        }
    }
    private var shareDirectory: URL { URL.temporaryDirectory.appending(path: "AMOSConversationShares") }
    func attach(_ url: URL) async {
        let currentEpoch = epoch
        guard !privateMode else { error = "Private mode keeps this conversation on the device and does not upload files."; return }
        if let beforeInput, !(await beforeInput()) { return }
        guard epoch == currentEpoch else { return }
        guard !state.isBusy, !transferBusy else { return }
        if !connected { await connect() }
        guard let session, connected, epoch == currentEpoch else { return }
        transferBusy = true
        defer { if epoch == currentEpoch { transferBusy = false } }
        let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
            guard size <= 10 * 1024 * 1024 else { throw APIError(status: 0, code: "file_too_large") }
            let bytes = try Data(contentsOf: url)
            let account = continuityLink?.scope.account
            let bearer = try await token(false)
            guard currentEpoch == epoch else { return }
            let result = try await api.attachConversationFile(sessionID: session.sessionID, name: url.lastPathComponent, data: bytes, token: bearer,account:account)
            guard currentEpoch == epoch else { return }
            state.notice = (["Attached \(result.name)."] + (result.warnings ?? []) + (result.truncated == true ? ["Some file content was shortened."] : [])).joined(separator: " ")
        } catch { if currentEpoch == epoch, !handleAuthorization(error) { self.error = "The file was not attached. Use a supported file up to 10 MB, and wait for the current reply to finish." } }
    }
    func download(_ file: ConversationFile) async {
        guard let session, let path = file.downloadPath, UUID(uuidString: file.id) != nil,
              path == "/api/v1/companion/sessions/\(session.sessionID)/files/\(file.id)", !transferBusy else { return }
        let currentEpoch = epoch; transferBusy = true
        defer { if epoch == currentEpoch { transferBusy = false } }
        do {
            let account = continuityLink?.scope.account
            let bearer = try await token(false)
            guard currentEpoch == epoch else { return }
            let (data, _) = try await api.protectedData(path: path, token: bearer,account:account)
            guard epoch == currentEpoch else { return }
            try FileManager.default.createDirectory(at: shareDirectory, withIntermediateDirectories: true)
            let name = URL(fileURLWithPath: file.name).lastPathComponent
            let url = shareDirectory.appending(path: "\(UUID().uuidString)-\(name)")
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            shareURL = url
        } catch { if epoch == currentEpoch, !handleAuthorization(error) { self.error = "AMOS could not download this file. Try again." } }
    }
    func decide(_ approve: Bool) async {
        guard !approvalBusy, let approval = state.approval, let approveDecision, nativeApprovalsAvailable else { return }
        let currentEpoch = epoch; approvalBusy = true
        defer { if currentEpoch == epoch { approvalBusy = false } }
        do {
            try await approveDecision(approval, approve)
            guard currentEpoch == epoch else { return }
            try await connection?.send("approval.settled", ["approval_id": .string(approval.id)])
        } catch { if currentEpoch == epoch, !handleAuthorization(error) { self.error = "The decision was not confirmed. You can review it again; cancelling Face ID does not approve anything." } }
    }
    @discardableResult private func handleAuthorization(_ error: Error) -> Bool {
        guard managedContinuity, let failure = error as? APIError, [401,403].contains(failure.status) else { return false }
        onAuthorizationFailure?(); return true
    }
    func readWorkerDecision(_ text: String, ready: @escaping @MainActor () -> Void, cancelled: @escaping @MainActor () -> Void) async throws {
        guard !state.isBusy, !transferBusy, !privateMode else { throw APIError(status:0,code:"decision_busy") }
        stopReply(); cancelWorkerDecisionReadback()
        workerReady = ready; workerCancelled = cancelled
        do {
            try await enableMicrophone()
            guard workerReady != nil, microphoneActive else { throw CancellationError() }
            let utterance = SpeechPace.utterance(text,voice:CompanionVoice.selected())
            workerReadback = utterance; speechSource = "iPhone voice · decision review"; speaking = true
            audio.beginSpeechOutput(text:text); localVoice.speak(utterance)
        } catch { cancelWorkerDecisionReadback(); throw error }
    }
    func cancelWorkerDecisionReadback() {
        guard workerReady != nil || workerReadback != nil || awaitingWorkerChoice else { return }
        workerReady = nil; workerCancelled = nil; workerReadback = nil; awaitingWorkerChoice = false
        localVoice.stopSpeaking(at:.immediate); audio.endSpeechOutput(); speaking = false; pauseMicrophone()
    }
    func announceWorkerStatus(_ text: String) {
        guard !state.isBusy, !speaking, workerReady == nil, !privateMode else { return }
        do {
            try audio.prepareStandaloneOutput(microphoneActive: microphoneActive)
            audio.beginSpeechOutput(text:text); speaking = true; speechSource = "iPhone voice · worker status"
            localVoice.speak(SpeechPace.utterance(text,voice:CompanionVoice.selected()))
        } catch { /* The authoritative status remains visible even if local audio is unavailable. */ }
    }
    private func sendPrivate(_ text: String) -> Bool {
        guard privateEngine.available else {
            error = "Private mode needs Apple Intelligence and its on-device model. Nothing was sent to AMOS."; return false
        }
        guard !state.isBusy else { return false }
        stopLocalAudio(); connected = true
        state.submitted(text); state.sending = false
        let id = UUID().uuidString; state.activeResponseID = id
        state.messages.append(.init(id:id,role:"assistant",text:"",status:"streaming"))
        let expected = epoch
        privateTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.privateEngine.respond(text,partial: { [weak self] (snapshot: String) in
                    guard let self, self.epoch == expected, let index = self.state.messages.firstIndex(where: { $0.id == id }) else { return }
                    self.state.messages[index].text = snapshot
                })
                guard epoch == expected, !Task.isCancelled else { return }
                if let index = state.messages.firstIndex(where: { $0.id == id }) {
                    state.messages[index].status = "completed"
                    if speak, !state.messages[index].text.isEmpty {
                        try audio.prepareStandaloneOutput(microphoneActive: microphoneActive)
                        let reply = ConversationReplyText.plainSpeech(state.messages[index].text)
                        audio.beginSpeechOutput(text:reply); speaking = true; speechSource = "iPhone voice · private"
                        localVoice.speak(SpeechPace.utterance(reply, voice: .selected(), isReply: true))
                    }
                }
            } catch {
                guard epoch == expected, !Task.isCancelled else { return }
                self.error = "The on-device response stopped. Clear the private conversation and try again. Nothing was uploaded."
            }
            if epoch == expected { state.activeResponseID = nil; state.sending = false; privateTask = nil }
        }
        return true
    }
}
