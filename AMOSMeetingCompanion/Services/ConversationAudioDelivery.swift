import Foundation

/// Written completion does not mean the live speaker has finished preparing.
/// Permit exactly one recovery request, after live completion or a bounded wait.
struct ConversationVoiceRecovery {
    enum Action: Equatable { case none, wait, fetch }
    private var textReady: Set<String> = []
    private var liveDone: Set<String> = []
    private var audible: Set<String> = []
    private var cancelled: Set<String> = []
    private var fetching: Set<String> = []
    private(set) var waitingID: String?

    // A failed stream has lost its first frames. Late packets must never
    // race the saved reply or start halfway through a sentence.
    func acceptsLive(_ id: String) -> Bool {
        !liveDone.contains(id) && !cancelled.contains(id) && !fetching.contains(id)
    }

    mutating func textFinished(_ id: String, liveExpected: Bool) -> Action {
        textReady.insert(id)
        guard !audible.contains(id), !cancelled.contains(id), !fetching.contains(id) else { return .none }
        waitingID = id
        if liveExpected && !liveDone.contains(id) { return .wait }
        fetching.insert(id); return .fetch
    }
    mutating func liveFinished(_ id: String) -> Action {
        liveDone.insert(id)
        guard textReady.contains(id) else { return .none }
        return textFinished(id, liveExpected: false)
    }
    mutating func outputUnavailable(_ id: String) {
        if waitingID == id { waitingID = nil }
    }
    mutating func retryOutput(_ id: String) -> Bool {
        guard waitingID == nil, !cancelled.contains(id), fetching.contains(id) || audible.contains(id) else { return false }
        fetching.insert(id)
        waitingID = id
        return true
    }
    mutating func waitExpired(_ id: String) -> Action {
        guard waitingID == id else { return .none }
        return textFinished(id, liveExpected: false)
    }
    mutating func heard(_ id: String) {
        audible.insert(id)
        if waitingID == id { waitingID = nil }
    }
    mutating func cancel(_ id: String?) {
        if let id { cancelled.insert(id) }
        if waitingID == id { waitingID = nil }
    }
}

/// The websocket may stay connected after capture has released the audio engine.
/// Prepare output for each accepted live frame, not only when opening the socket.
@MainActor
struct ConversationAudioDelivery {
    let prepare: (Bool) throws -> Void
    let enqueue: (String, Int, Int, Data) -> Bool

    init(prepare: @escaping (Bool) throws -> Void,
         enqueue: @escaping (String, Int, Int, Data) -> Bool) {
        self.prepare = prepare; self.enqueue = enqueue
    }

    init(audio: RoomAudio, playback: PlatformPCMPlayer) {
        self.init(prepare: { capturing in
            try audio.startPlaybackOnlyIfNeeded(microphoneActive: capturing)
        }, enqueue: { id, generation, index, bytes in
            if playback.order.responseID != id || generation > playback.order.generation {
                guard playback.begin(id: id, generation: generation, notifyServerOnReplacement: false) else { return false }
            }
            guard !playback.order.stopped, playback.order.responseID == id,
                  playback.order.generation == generation else { return false }
            playback.append(id: id, generation: generation, index: index, data: bytes)
            return playback.isSpeaking
        })
    }

    func deliver(id: String, generation: Int, index: Int, bytes: Data, capturing: Bool) throws -> Bool {
        try prepare(capturing)
        return enqueue(id, generation, index, bytes)
    }
}
