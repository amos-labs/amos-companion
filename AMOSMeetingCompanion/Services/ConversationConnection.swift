import Foundation

/// Conversation has no message acknowledgement/idempotency guarantee. Never replay a user send.
@MainActor
final class ConversationConnection {
    var onEvent: ((ConversationEvent) -> Void)?
    var onConnection: ((Bool) -> Void)?
    var onFailure: ((String) -> Void)?
    var onAuthorizationFailure: (() -> Void)?
    var pinned = false
    var cursor: () -> Int = { 0 }
    var speak: () -> Bool = { true }
    var voice: () -> CompanionVoice? = { nil }
    private let factory: (String) throws -> any CompanionSocket
    private let token: @Sendable (Bool) async throws -> String
    private var socket: (any CompanionSocket)?
    private var runner: Task<Void, Never>?
    private var heartbeat: Task<Void, Never>?
    private var closed = false
    private(set) var connected = false
    init(token: @escaping @Sendable (Bool) async throws -> String, factory: @escaping (String) throws -> any CompanionSocket) {
        self.token = token; self.factory = factory
    }
    func open() { runner = Task { [weak self] in await self?.run() } }
    func send(_ type: String, _ payload: [String: JSONValue] = [:]) async throws {
        guard connected, let socket else { throw APIError(status: 0, code: "not_connected") }
        var payload = payload
        if ["session.start", "session.resume", "voice.set", "message.send", "turn.commit"].contains(type), let voice = voice() {
            payload["voice"] = .string(voice.rawValue)
        }
        let envelope: [String: JSONValue] = ["schema_version": .number(1), "type": .string(type), "payload": .object(payload)]
        let text = String(decoding: try JSONEncoder().encode(envelope), as: UTF8.self)
        try await socket.send(text)
    }
    private func run() async {
        var attempts = 0
        var refresh = false
        while !closed, !Task.isCancelled {
            do {
                #if DEBUG
                startupDiagnostic("AMOS conversation socket: obtaining access, attempt=\(attempts + 1)")
                #endif
                let bearer = try await token(refresh); refresh = false
                try Task.checkCancellation()
                let socket = try factory(bearer); self.socket = socket
                #if DEBUG
                startupDiagnostic("AMOS conversation socket: opening")
                #endif
                try await socket.open(); try Task.checkCancellation()
                connected = true
                try await send("session.resume", ["last_server_seq": .number(Double(cursor())), "speak": .bool(speak())])
                #if DEBUG
                startupDiagnostic("AMOS conversation socket: resume sent")
                #endif
                onConnection?(true)
                attempts = 0
                heartbeat = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(15))
                        guard !Task.isCancelled else { return }
                        do { try await self?.send("session.ping") }
                        catch { self?.socket?.close(); return }
                    }
                }
                while !closed, !Task.isCancelled {
                    let data = try await socket.receive()
                    do { onEvent?(try JSONDecoder().decode(ConversationEvent.self, from: data)) }
                    catch {
                        #if DEBUG
                        startupDiagnostic("AMOS conversation socket: undecodable event, bytes=\(data.count)")
                        #endif
                    }
                }
            } catch {
                guard !closed, !Task.isCancelled else { return }
                let status = socket?.statusCode ?? (error as? APIError)?.status ?? 0
                #if DEBUG
                startupDiagnostic("AMOS conversation socket: failure status=\(status) transportCode=\((error as NSError).code)")
                #endif
                connected = false; onConnection?(false); heartbeat?.cancel(); socket?.close(); socket = nil
                attempts += 1
                if pinned && [401,403].contains(status) { onAuthorizationFailure?(); return }
                if status == 401 { refresh = true }
                if status == 403 || status == 404 || attempts >= 8 {
                    onFailure?(status == 404 ? "This conversation is no longer available. Start a new conversation." : "The conversation could not reconnect. Try again.")
                    return
                }
                try? await Task.sleep(for: .seconds(min(8, attempts)))
            }
        }
    }
    func reconnect() { socket?.close() }
    func close() {
        closed = true; connected = false; runner?.cancel(); heartbeat?.cancel(); socket?.close(); socket = nil
    }
    func interruptAndClose(_ responseID: String?) {
        let deadline = Task { [weak self] in
            try? await Task.sleep(for:.seconds(2)); guard !Task.isCancelled else { return }; self?.close()
        }
        Task { [self] in
            var payload: [String:JSONValue] = [:]
            if let responseID { payload["response_id"] = .string(responseID) }
            try? await send("playback.interrupted",payload)
            deadline.cancel(); close()
        }
    }
}
