@preconcurrency import ActivityKit
import Foundation

@MainActor final class WorkerOutcomePush {
    private var observer: Task<Void,Never>?
    private var registration: Task<Void,Never>?
    private var scope: ContinuityScope?
    private var lastToken: Data?
    private var generation = UUID()
    var onAuthorizationFailure: (() -> Void)?
    private let api: PlatformClient
    private let token: @Sendable (Bool) async throws -> String
    init(api: PlatformClient, token: @escaping @Sendable (Bool) async throws -> String) { self.api = api; self.token = token }
    func configure(_ scope: ContinuityScope?) {
        guard self.scope?.account != scope?.account || (self.scope == nil) != (scope == nil) else {
            if let value = Activity<CompanionOutcomeAttributes>.pushToStartToken, value != lastToken { register(value) }
            return
        }
        stop(); self.scope = scope
        guard scope != nil, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        if let value = Activity<CompanionOutcomeAttributes>.pushToStartToken { register(value) }
        observer = Task { [weak self] in
            for await value in Activity<CompanionOutcomeAttributes>.pushToStartTokenUpdates {
                guard !Task.isCancelled else { return }; self?.register(value)
            }
        }
    }
    private func register(_ value: Data) {
        guard let scope else { return }
        let expected = generation
        registration?.cancel()
        registration = Task { [weak self] in
            guard let self else { return }
            do {
                let bearer = try await token(false)
                guard generation == expected, self.scope?.account == scope.account, !Task.isCancelled else { return }
                struct Reply: Decodable { let accepted: Bool }
                let reply: Reply = try await api.post("api/v1/companion/activity-token",body:["token":value.map { String(format:"%02x",$0) }.joined()],token:bearer,account:scope.account)
                guard generation == expected, !Task.isCancelled, reply.accepted else { return }
                lastToken = value
            } catch {
                guard generation == expected, !Task.isCancelled else { return }
                if let failure = error as? APIError, [401,403].contains(failure.status) { onAuthorizationFailure?() }
                // Retry the current token on the next foreground refresh; never log it.
            }
        }
    }
    func stop() {
        generation = UUID(); observer?.cancel(); observer = nil; registration?.cancel(); registration = nil; scope = nil; lastToken = nil
        for activity in Activity<CompanionOutcomeAttributes>.activities {
            Task { await activity.end(nil,dismissalPolicy:.immediate) }
        }
    }
}
