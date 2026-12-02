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
    var speaking = false
    var speechSource: String?
    var speak = true
    var level: Double = 0
    var partial = ""
    var presentation = PresentationState()
    var error: String?
    var transferBusy = false
    var shareURL: URL?
    var onDecisionChanged: (() -> Void)?
    var onWorkChanged: (() -> Void)?
    var approveDecision: ((ConversationApproval, Bool) async throws -> Void)?
    var nativeApprovalsAvailable = false
    let api: PlatformClient
    private let token: @Sendable (Bool) async throws -> String
    private let audio: RoomAudio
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
    private var voiceWanted = false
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
    private var voiceRecovery = ConversationVoiceRecovery()
    var preparingVoice: Bool { voiceRecovery.waitingID != nil }
    var word: String {
        if starting { return "Preparing" }
        if session != nil && !connected { return "Reconnecting" }
        if speaking { return "Speaking" }
        if microphoneActive, !partial.isEmpty { return "Hearing you" }
        if submittingVoice || state.isBusy { return "Thinking" }
        if preparingVoice { return "Preparing voice" }
        return microphoneActive ? "Listening" : "Ready"
    }
    init(api: PlatformClient, token: @escaping @Sendable (Bool) async throws -> String, store: ConversationStore = .init(),
         finalizeRecognition: (@MainActor (Int) async throws -> Void)? = nil) {
        let audio = RoomAudio()
        self.audio = audio
        self.finalizeRecognition = finalizeRecognition ?? { through in try await audio.finalizeTranscript(through: through) }
        self.api = api; self.token = token; self.store = store
        playback = PlatformPCMPlayer(engine: audio.engine, maximumFrames: 1200)
        delivery = ConversationAudioDelivery(audio: audio, playback: playback)
        super.init()
        localVoice.delegate = self
        audio.onLevel = { [weak self] in if self?.speaking == false { self?.level = $0 } }
        audio.onTranscript = { [weak self] in self?.transcribed($0) }
        audio.onVoiceActivity = { [weak self] active in
            guard let self else { return }
            self.endpoint.speech(active, at: ProcessInfo.processInfo.systemUptime)
            // A detector cannot distinguish the loudspeaker from the person.
            // Barge-in follows an accepted transcript, after echo filtering.
            if active { self.commitTask?.cancel() }
            else { self.scheduleCommit() }
        }
        audio.onFailure = { [weak self] _ in self?.pauseMicrophone(); self?.error = "Speech recognition stopped. Tap the microphone to try again." }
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
                self.localVoice.speak(SpeechPace.utterance(clean, voice: self.responseVoices[id] ?? self.requestedVoice))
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
    func disconnect(clearSaved: Bool = false) {
        epoch = UUID(); interruptionTask?.cancel(); interruptionTask = nil; connection?.close(); connection = nil; connected = false; starting = false; transferBusy = false; approvalBusy = false
        pauseMicrophone(); stopLocalAudio(); presentation.hide(); shareURL = nil
        voiceRecovery = ConversationVoiceRecovery()
        if clearSaved { store.clear(); state = ConversationState(); session = nil; company = ""; user = "" }
        try? FileManager.default.removeItem(at: shareDirectory)
    }
    func clearVisibleScope() {
        disconnect(); state = ConversationState(); session = nil; company = ""; user = ""
    }
    func newConversation() { store.remove(host: api.baseURL.absoluteString, company: company, user: user); disconnect(); session = nil; state = ConversationState(); heardAudio = []; ignoredResponses = [] }
    func connect(voice: Bool = false) async {
        #if DEBUG
        startupDiagnostic("AMOS conversation connect requested: starting=\(starting) scoped=\(!company.isEmpty) savedSession=\(session != nil)")
        #endif
        guard !starting, !company.isEmpty else { return }
        let currentEpoch = epoch
        starting = true; error = nil
        defer { if epoch == currentEpoch { starting = false } }
        do {
            if session == nil {
                let created: ConversationSession
                #if DEBUG
                startupDiagnostic("AMOS conversation: requesting session")
                #endif
                do { created = try await api.conversationSession(token: token(false)) }
                catch let e as APIError where e.status == 401 { created = try await api.conversationSession(token: token(true)) }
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
            if speak, !microphoneActive { try audio.startPlaybackOnly() }
            if connection == nil {
                let client = ConversationConnection(token: token, factory: { [api] bearer in
                    SystemCompanionSocket(try api.conversationSocket(session, token: bearer))
                })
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
                        self.playback.reset(); self.state.highestGeneration = 0
                        if let approval = self.state.approval {
                            let target = self.connection
                            Task { try? await target?.send("approval.settled", ["approval_id":.string(approval.id)]) }
                        }
                    }
                    if !value { self.stopLocalAudio(); self.playback.reset(); self.state.highestGeneration = 0; self.pauseMicrophone() }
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
            if voice { try await enableMicrophone() }
            else if speak { try audio.startPlaybackOnly() }
        } catch {
            guard epoch == currentEpoch else { return }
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
    func send(_ text: String, interrupting: Bool = false) async {
        #if DEBUG
        startupDiagnostic("AMOS conversation send requested: connected=\(connected) busy=\(state.isBusy) starting=\(starting) transfer=\(transferBusy)")
        #endif
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 8000, !transferBusy, !state.isBusy || interrupting else { return }
        let currentEpoch = epoch
        if !connected { await connect() }
        guard connected, epoch == currentEpoch else { return }
        if speaking || preparingVoice { stopReply() }
        if let interruptionTask { await interruptionTask.value }
        guard epoch == currentEpoch, connected else { return }
        state.submitted(text); persist()
        do {
            guard let connection else { throw APIError(status: 0, code: "not_connected") }
            requestedVoice = CompanionVoice.selected()
            try await connection.send("message.send", ["text": .string(text)])
            #if DEBUG
            startupDiagnostic("AMOS conversation: message frame sent")
            #endif
        }
        catch { state.sending = false; state.notice = "Delivery was not confirmed. AMOS will not resend this message automatically."; persist() }
    }
    func toggleMicrophone() async {
        if microphoneActive { pauseMicrophone() }
        else if !connected { await connect(voice: true) }
        else { do { try await enableMicrophone() } catch { self.error = "AMOS could not start on-device transcription." } }
    }
    private func enableMicrophone() async throws {
        let currentEpoch = epoch
        if speaking || preparingVoice { stopReply() }
        audio.stop()
        try await audio.prepare()
        guard epoch == currentEpoch, connected else { return }
        try audio.startCapture(); microphoneActive = true; voiceWanted = true; committedThrough = -1; turnParts = [:]
        endpoint = VoiceTurnEndpoint()
        #if DEBUG
        startupDiagnostic("AMOS conversation microphone: active")
        #endif
    }
    func handleInterruption() { stopReply(); pauseMicrophone() }
    func pauseMicrophone() {
        voiceWanted = false; microphoneActive = false; commitTask?.cancel(); audio.stop(); level = 0; partial = ""; turnParts = [:]
        endpoint = VoiceTurnEndpoint(); submittingVoice = false
    }
    func setVoice(_ enabled: Bool) {
        speak = enabled
        if !enabled { stopLocalAudio() }
        let target = connection
        Task { try? await target?.send("voice.set", ["speak": .bool(enabled)]) }
    }
    func stopReply() {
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
        guard microphoneActive, span.endMS > committedThrough, !span.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if speaking {
            guard audio.echoCancelled || Addressing.isWakePhrase(span.text) || CompanionModel.isStop(span.text) else { return }
            stopReply()
        } else if preparingVoice {
            stopReply()
        }
        if CompanionModel.isStop(span.text) { stopReply(); return }
        let firstWords = turnParts.isEmpty
        for (key, old) in turnParts where old.startMS < span.endMS && old.endMS > span.startMS { turnParts.removeValue(forKey: key) }
        turnParts[span.startMS] = span
        partial = turnParts.sorted(by: { $0.key < $1.key }).map(\.value.text).joined(separator: " ")
        endpoint.transcript(final: span.isFinal, at: ProcessInfo.processInfo.systemUptime)
        if firstWords, UIApplication.shared.applicationState == .active {
            UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.7)
        }
        scheduleCommit()
    }
    private func scheduleCommit() {
        guard !turnParts.isEmpty else { return }
        commitTask?.cancel()
        guard let delay = endpoint.delay(for: partial, at: ProcessInfo.processInfo.systemUptime) else { return }
        commitTask = Task {
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, microphoneActive else { return }
            guard let remaining = endpoint.delay(for: partial, at: ProcessInfo.processInfo.systemUptime) else { return }
            if remaining > 0.02 { scheduleCommit(); return }
            await submitVoiceTurn(finalize: true)
        }
    }
    func submitVoiceTurn(finalize: Bool = false) async {
        guard microphoneActive, !partial.isEmpty, !transferBusy, !submittingVoice else { return }
        let currentEpoch = epoch
        submittingVoice = true
        defer {
            if epoch == currentEpoch {
                submittingVoice = false
                if Task.isCancelled, microphoneActive, !turnParts.isEmpty { scheduleCommit() }
            }
        }
        if finalize, turnParts.values.contains(where: { !$0.isFinal }),
           let through = turnParts.values.map(\.endMS).max() {
            do { try await finalizeRecognition(through) }
            catch {
                if !Task.isCancelled, epoch == currentEpoch, microphoneActive {
                    self.error = "Speech wasn’t confirmed. Review the transcript and tap Send when it’s correct."
                }
                return
            }
        }
        guard !Task.isCancelled, epoch == currentEpoch, microphoneActive, !partial.isEmpty else { return }
        // Read after finalization: a volatile “lung” may have become “long”.
        let text = partial
        committedThrough = turnParts.values.map(\.endMS).max() ?? committedThrough
        turnParts = [:]; partial = ""; endpoint = VoiceTurnEndpoint()
        if Addressing.isOnlyWakePhrase(text) { return }
        let decision = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if state.approval != nil, nativeApprovalsAvailable {
            if ["yes", "approve", "yes approve"].contains(decision) { await decide(true); return }
            if ["no", "deny", "decline", "not yet"].contains(decision) { await decide(false); return }
        }
        await send(text, interrupting: true)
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
            if event.type == "response.interrupted", let generation = p["generation"]?.integer, generation >= state.highestGeneration {
                state.highestGeneration = generation; stopLocalAudio()
            }
            if event.type == "response.audio", speak, let id = p["response_id"]?.string, !ignoredResponses.contains(id),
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
                    self.error = "AMOS could not start spoken replies. Check the audio output and try again."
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
        guard let session else { return }
        do { try store.save(.init(host: api.baseURL.absoluteString, company: company, user: user, session: session, state: state, presentation: presentation)) }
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
    private func playFallback(id: String, text: String) {
        let text = ConversationReplyText.plainSpeech(text)
        guard !text.isEmpty else { return }
        voiceTask?.cancel(); voiceResponseID = id
        let currentEpoch = epoch
        let selectedVoice = responseVoices[id] ?? requestedVoice
        voiceTask = Task {
            do {
                try audio.startPlaybackOnlyIfNeeded(microphoneActive: microphoneActive)
                guard let session, UUID(uuidString: id) != nil else { return }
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
                    guard !data.isEmpty else { throw APIError(status: 0, code: "empty_audio") }
                    let format = response.value(forHTTPHeaderField: "x-amos-audio-format") ?? "wav"
                    guard ["wav", "mp3"].contains(format) else { throw APIError(status: 0, code: "unsupported_audio") }
                    let player = try AVAudioPlayer(data: data)
                    let pace = SpeechPace.selected()
                    player.enableRate = pace != .standard
                    player.rate = pace.playbackRate
                    fallbackPlayer = player; beginSpeechOutput(id: id)
                    guard player.play() else { throw APIError(status: 0, code: "audio_playback") }
                    while player.isPlaying, !Task.isCancelled { try await Task.sleep(for: .milliseconds(80)) }
                }
                guard !Task.isCancelled, currentEpoch == epoch else { return }
                audio.endSpeechOutput(); speaking = false
            } catch {
                guard !Task.isCancelled, currentEpoch == epoch, speak else { return }
                let utterance = SpeechPace.utterance(text, voice: selectedVoice)
                beginSpeechOutput(id: id, source: selectedVoice.fallbackSource); localVoice.speak(utterance)
            }
        }
    }
    private func fetchSpeech(session: ConversationSession, response: String, part: Int, voice: CompanionVoice, epoch expected: UUID) async throws -> (Data, HTTPURLResponse) {
        let bearer = try await token(false)
        guard epoch == expected, !Task.isCancelled else { throw CancellationError() }
        return try await api.conversationSpeech(sessionID: session.sessionID, responseID: response,
            part: part, voice: voice, token: bearer)
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, !self.playback.isSpeaking, self.fallbackPlayer?.isPlaying != true else { return }
            self.audio.endSpeechOutput(); self.speaking = false
        }
    }
    private var shareDirectory: URL { URL.temporaryDirectory.appending(path: "AMOSConversationShares") }
    func attach(_ url: URL) async {
        guard !state.isBusy, !transferBusy else { return }
        if !connected { await connect() }
        guard let session, connected else { return }
        let currentEpoch = epoch; transferBusy = true
        defer { if epoch == currentEpoch { transferBusy = false } }
        let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
            guard size <= 10 * 1024 * 1024 else { throw APIError(status: 0, code: "file_too_large") }
            let bytes = try Data(contentsOf: url)
            let result = try await api.attachConversationFile(sessionID: session.sessionID, name: url.lastPathComponent, data: bytes, token: token(false))
            guard currentEpoch == epoch else { return }
            state.notice = (["Attached \(result.name)."] + (result.warnings ?? []) + (result.truncated == true ? ["Some file content was shortened."] : [])).joined(separator: " ")
        } catch { if currentEpoch == epoch { self.error = "The file was not attached. Use a supported file up to 10 MB, and wait for the current reply to finish." } }
    }
    func download(_ file: ConversationFile) async {
        guard let session, let path = file.downloadPath, UUID(uuidString: file.id) != nil,
              path == "/api/v1/companion/sessions/\(session.sessionID)/files/\(file.id)", !transferBusy else { return }
        let currentEpoch = epoch; transferBusy = true
        defer { if epoch == currentEpoch { transferBusy = false } }
        do {
            let (data, _) = try await api.protectedData(path: path, token: token(false))
            guard epoch == currentEpoch else { return }
            try FileManager.default.createDirectory(at: shareDirectory, withIntermediateDirectories: true)
            let name = URL(fileURLWithPath: file.name).lastPathComponent
            let url = shareDirectory.appending(path: "\(UUID().uuidString)-\(name)")
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            shareURL = url
        } catch { if epoch == currentEpoch { self.error = "AMOS could not download this file. Try again." } }
    }
    func decide(_ approve: Bool) async {
        guard !approvalBusy, let approval = state.approval, let approveDecision, nativeApprovalsAvailable else { return }
        let currentEpoch = epoch; approvalBusy = true
        defer { if currentEpoch == epoch { approvalBusy = false } }
        do {
            try await approveDecision(approval, approve)
            guard currentEpoch == epoch else { return }
            try await connection?.send("approval.settled", ["approval_id": .string(approval.id)])
        } catch { if currentEpoch == epoch { self.error = "The decision was not confirmed. You can review it again; cancelling Face ID does not approve anything." } }
    }
}
