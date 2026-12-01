import Foundation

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
            return true
        })
    }

    func deliver(id: String, generation: Int, index: Int, bytes: Data, capturing: Bool) throws -> Bool {
        try prepare(capturing)
        return enqueue(id, generation, index, bytes)
    }
}
