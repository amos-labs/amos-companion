import Foundation
import OSLog

/// One authenticated socket, ordered sends, and a protected text-only retry outbox.
@MainActor
final class CompanionConnection {
    var voice: () -> CompanionVoice? = { nil }
    var onEvent: ((ServerEvent) -> Void)?
    var onDisconnect: (() -> Void)?
    var onFatal: ((Error) -> Void)?
    private let api: PlatformClient
    private let tokenProvider: @Sendable (Bool) async throws -> String
    private let socketFactory: (PlatformClient.SessionResponse, String) throws -> any CompanionSocket
    private let retrySleep: @Sendable (TimeInterval) async -> Void
    private let identity: LoginResponse
    let created: PlatformClient.SessionResponse
    private var socket: (any CompanionSocket)?
    private var worker: Task<Void, Never>?
    private var heartbeat: Task<Void, Never>?
    private var sending: Task<Void, Never>?
    private var ledger = EventLedger()
    private var seen: Set<UUID> = []
    private var lastSent = 0
    private var lastServerSeq = 0
    private var lastAck = Date()
    private var connected = false
    private var closed = false
    private let expiresAt: Date
    private let outboxURL: URL
    private let logger = Logger(subsystem: "com.amoslabs.meetingcompanion", category: "connection")

    init(api: PlatformClient, identity: LoginResponse, created: PlatformClient.SessionResponse,
         tokenProvider: @escaping @Sendable (Bool) async throws -> String,
         socketFactory: ((PlatformClient.SessionResponse, String) throws -> any CompanionSocket)? = nil,
         outboxDirectory: URL? = nil,
         retrySleep: @escaping @Sendable (TimeInterval) async -> Void = { seconds in
             try? await Task.sleep(for: .seconds(seconds))
         }) throws {
        self.api = api; self.tokenProvider = tokenProvider; self.identity = identity; self.created = created
        self.socketFactory = socketFactory ?? { created, token in
            SystemCompanionSocket(try api.eventSocket(created, accessToken: token))
        }
        self.retrySleep = retrySleep
        self.expiresAt = Date().addingTimeInterval(Double(created.expiresIn))
        let directory = outboxDirectory ?? URL.applicationSupportDirectory.appending(path: "CompanionOutbox", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.outboxURL = directory.appending(path: "\(created.sessionID).json")
        // Session audio and credentials are never written here.
        var resourceURL = directory
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try resourceURL.setResourceValues(values)
    }

    static func removeAbandonedOutboxes() {
        let directory = URL.applicationSupportDirectory.appending(path: "CompanionOutbox")
        for url in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func open(startPayload: [String: JSONValue]) {
        record("session.start", startPayload)
        worker = Task { [weak self] in await self?.run() }
    }
    func record(_ type: String, _ payload: [String: JSONValue] = [:]) {
        guard !closed else { return }
        guard ledger.pending.count < 16_000 else {
            onFatal?(APIError(status: 0, code: "outbox_full")); return
        }
        var payload = payload
        if ["session.start", "session.resume", "voice.set", "turn.commit"].contains(type), let voice = voice() {
            payload["voice"] = .string(voice.rawValue)
        }
        _ = ledger.make(type: type, payload: payload, session: created.sessionID,
                        tenant: identity.tenantID, actor: identity.userID)
        do { try persist() }
        catch { onFatal?(MeetingConnectionFailure.protectedStorage); return }
        flush()
    }
    private func persist() throws {
        try JSONEncoder().encode(ledger).write(to: outboxURL,
                                               options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    private func flush() {
        guard connected, sending == nil, let socket else { return }
        sending = Task { [weak self] in
            guard let self else { return }
            defer { self.sending = nil }
            do {
                while !Task.isCancelled, self.connected,
                      let event = self.ledger.pending.first(where: { $0.seq > self.lastSent }) {
                    let data = try JSONEncoder().encode(event)
                    guard let text = String(data: data, encoding: .utf8) else { continue }
                    try await socket.send(text)
                    self.lastSent = event.seq
                }
            } catch {
                socket.close()
            }
        }
    }
    private func run() async {
        var attempt = 0
        var forceRefresh = false
        var missingSessionAttempts = 0
        var refreshedAfterUnauthorized = false
        while !Task.isCancelled, !closed, Date() < expiresAt {
            do {
                let token = try await tokenProvider(forceRefresh)
                forceRefresh = false
                try Task.checkCancellation()
                let socket = try socketFactory(created, token)
                self.socket = socket
                #if DEBUG
                startupDiagnostic("AMOS socket: opening")
                #endif
                try await socket.open()
                #if DEBUG
                startupDiagnostic("AMOS socket: opened")
                #endif
                try Task.checkCancellation()
                connected = true; lastSent = 0; lastAck = Date(); attempt = 0
                missingSessionAttempts = 0; refreshedAfterUnauthorized = false
                flush()
                heartbeat = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(15))
                        guard !Task.isCancelled, let self else { return }
                        if Date().timeIntervalSince(self.lastAck) > 45 {
                            self.socket?.close(); return
                        }
                        self.record("session.ping", ["last_server_seq": .number(Double(self.lastServerSeq))])
                    }
                }
                while !Task.isCancelled, !closed {
                    let data = try await socket.receive()
                    #if DEBUG
                    startupDiagnostic("AMOS socket: received frame bytes=\(data.count)")
                    #endif
                    guard let event = try? JSONDecoder().decode(ServerEvent.self, from: data),
                          event.schemaVersion == 1, event.sessionID == created.sessionID,
                          seen.insert(event.eventID).inserted else { continue }
                    // Bound the duplicate cache; server seq is monotonic independently of phone seq.
                    if seen.count > 20_000 { seen = [event.eventID] }
                    lastServerSeq = max(lastServerSeq, event.seq)
                    if event.type == "session.ack", let through = event.payload["through_seq"]?.integer {
                        ledger.acknowledge(through: through); lastAck = Date()
                        do { try persist() }
                        catch { onFatal?(MeetingConnectionFailure.protectedStorage); return }
                    }
                    onEvent?(event)
                }
            } catch {
                if closed || Task.isCancelled { return }
                if let apiError = error as? APIError, apiError.invalidatesLogin {
                    onFatal?(apiError); return
                }
                let failure = error as? APIError
                let status = failure?.status ?? socket?.statusCode ?? 0
                #if DEBUG
                let diagnostic = error as NSError
                startupDiagnostic("AMOS socket: failed status=\(status) domain=\(diagnostic.domain) code=\(diagnostic.code)")
                #endif
                logger.notice("Socket retry status \(status, privacy: .public), attempt \(attempt + 1, privacy: .public)")
                if failure?.code == "invalid_socket_path" {
                    onFatal?(APIError(status: 0, code: "invalid_socket_path")); return
                }
                if status == 401 {
                    guard !refreshedAfterUnauthorized else {
                        onFatal?(APIError(status: 401, code: "session_unauthorized")); return
                    }
                    forceRefresh = true; refreshedAfterUnauthorized = true
                }
                if status == 404 {
                    // Sessions are process-local in the current platform. A load balancer can
                    // initially send the upgrade to another worker. Retry the SAME session;
                    // never create a second meeting or replay a decision under a new identity.
                    missingSessionAttempts += 1
                    guard missingSessionAttempts < 12 else {
                        onFatal?(APIError(status: 404, code: "session_unavailable")); return
                    }
                }
                connected = false
                sending?.cancel(); sending = nil; heartbeat?.cancel()
                socket?.close()
                self.socket = nil
                onDisconnect?()
                attempt += 1
                await retrySleep(status == 404 ? min(1.5, Double(attempt) * 0.25) : min(8, Double(attempt)))
            }
        }
        if !closed, !Task.isCancelled { onFatal?(APIError(status: 410, code: "session_expired")) }
    }
    func close(reason: String) async {
        guard !closed else { return }
        record("session.end", ["reason": .string(reason)])
        // Serialize with pending sends before closing the transport.
        await sending?.value
        closed = true; connected = false
        worker?.cancel(); heartbeat?.cancel(); sending?.cancel()
        socket?.close()
        socket = nil
        try? FileManager.default.removeItem(at: outboxURL)
    }
}
