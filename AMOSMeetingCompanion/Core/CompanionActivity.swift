@preconcurrency import ActivityKit
import AppIntents
import Foundation

struct CompanionActivityAttributes: ActivityAttributes, Sendable {
    struct ContentState: Codable, Hashable, Sendable {
        var word: String
        var approvalID: String?
        var scopeVersion: Int?
        var sentence: String?
        var safeWord: String {
            ["Start","Preparing","Listening","Hearing you","Thinking","Speaking","Paused","Reconnecting","Blocked","Done"].contains(word) ? word : "AMOS"
        }
    }
    let company: String
}

/// Matches the platform's push-to-start attributes-type. No company, job, command or transcript fields.
struct CompanionOutcomeAttributes: ActivityAttributes, Sendable {
    struct ContentState: Codable, Hashable, Sendable {
        let word: String
        var safeWord: String { ["Blocked","Done"].contains(word) ? word : "AMOS" }
    }
}

struct PauseMeetingIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Pause AMOS Meeting"
    func perform() async throws -> some IntentResult {
        #if !COMPANION_WIDGET
        await MainActor.run { SessionCommands.model?.pause(reason: "user") }
        #endif
        return .result()
    }
}

struct ResolveMeetingApprovalIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Answer AMOS Approval"
    @Parameter(title: "Approval ID") var approvalID: String
    @Parameter(title: "Scope version") var scopeVersion: Int
    @Parameter(title: "Approve") var approve: Bool
    init() { }
    init(id: String, version: Int, approve: Bool) { self.approvalID = id; self.scopeVersion = version; self.approve = approve }
    func perform() async throws -> some IntentResult {
        #if !COMPANION_WIDGET
        await MainActor.run {
            guard let model = SessionCommands.model, model.session.approval?.id == approvalID,
                  model.session.approval?.scopeVersion == scopeVersion else { return }
            model.resolve(approve: approve)
        }
        #endif
        return .result()
    }
}

#if !COMPANION_WIDGET
struct StartMeetingIntent: AppIntent {
    static let title: LocalizedStringResource = "Start AMOS Meeting"
    static let description = IntentDescription("Open AMOS and start a company meeting after permission checks.")
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    func perform() async throws -> some IntentResult {
        await MainActor.run { SessionCommands.startRouter.request() }
        return .result()
    }
}

struct CompanionShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartMeetingIntent(), phrases: ["Start a meeting in \(.applicationName)"],
                    shortTitle: "Start AMOS Meeting", systemImageName: "mic")
    }
}

/// Retains one explicit button request while the app launches and restores sign-in.
@MainActor
final class MeetingStartRouter {
    private var pending = false
    private var action: (() -> Void)?
    func suspend() { action = nil }
    func request() {
        guard let action else { pending = true; return }
        action()
    }
    func connect(_ action: @escaping () -> Void) {
        self.action = action
        if pending { pending = false; action() }
    }
}

@MainActor enum SessionCommands {
    static weak var model: CompanionModel?
    static let startRouter = MeetingStartRouter()
}

@MainActor
final class MeetingLiveActivity {
    private var activity: Activity<CompanionActivityAttributes>?
    private var last: CompanionActivityAttributes.ContentState?
    func update(company: String, state: SessionState) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let content = CompanionActivityAttributes.ContentState(word: state.word,
            approvalID: nil, scopeVersion: nil, sentence: nil)
        guard content != last else { return }; last = content
        if activity == nil {
            activity = try? Activity.request(attributes: CompanionActivityAttributes(company: ""),
                content: ActivityContent(state: content, staleDate: nil), pushType: nil)
        } else if let activity {
            Task { await activity.update(ActivityContent(state: content, staleDate: nil)) }
        }
    }
    func end() {
        let current = activity; activity = nil; last = nil
        Task { await current?.end(nil, dismissalPolicy: .immediate) }
    }
}
#endif
