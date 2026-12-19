import Foundation
import Observation
import Network

@MainActor @Observable
final class ContinuityModel {
    private(set) var enabled = false
    private(set) var stream: ContinuityStream = .company
    private(set) var model: ContinuityModelChoice = .included
    private(set) var sharedContext = false
    private(set) var identity: ContinuityIdentity?
    private(set) var ready = false
    private(set) var unavailable = false
    private(set) var syncing = false
    private(set) var pendingDeletes = 0
    private(set) var rows: [ContinuityRow] = []
    private(set) var decisions: [WorkerDecision] = []
    private(set) var jobs: [WorkerReport] = []
    var notice: String?
    var draft = "" { didSet { if ready, let scope { try? store?.saveDraft(draft,scope:scope) } } }
    var onContext: ((ContinuityLink?, Bool) -> Void)?
    var onInvalidated: (() -> Void)?
    var onWorkersChanged: (() -> Void)?
    var onScopeChange: (() -> Void)?
    var onForgotten: (() -> Void)?
    var onForeground: (() -> Void)?
    private(set) var account: WorkerAccount?
    private let api: PlatformClient
    private let token: @Sendable (Bool) async throws -> String
    private let store: ContinuityStore?
    private let preferences: UserDefaults
    private var epoch = UUID()
    private var refreshTask: Task<Void,Never>?
    private var published: ContinuityLink?
    private var pageLimit = 500
    private var hasLoadedDraft = false
    private var privateDraft = ""
    private let monitor = NWPathMonitor()
    private var wasOnline = true
    private(set) var deviceID: UUID?
    var scope: ContinuityScope? {
        guard let identity, stream != .private else { return nil }
        let conversation: UUID
        switch stream {
        case .company: conversation = identity.company_conversation_id
        case .personal: conversation = identity.personal_conversation_id
        case .coding:
            guard let id = identity.coding_conversation_id else { return nil }
            conversation = id
        case .private: return nil
        }
        return .init(origin:api.baseURL.absoluteString,tenant:identity.tenant_id,user:identity.user_id,conversation:conversation)
    }
    var canInput: Bool { !enabled || (stream == .private && !unavailable) || (ready && !unavailable) }
    var personal: Bool { enabled && stream == .personal }
    private var preferenceKey: String? {
        account.map { "worker-decisions/\(api.baseURL.absoluteString)/\($0.tenant)/\($0.user)" }
    }
    init(api: PlatformClient, token: @escaping @Sendable (Bool) async throws -> String,
         store: ContinuityStore? = try? ContinuityStore(), preferences: UserDefaults = .standard, monitorNetwork: Bool = true, deviceID: UUID? = nil) {
        self.api = api; self.token = token; self.store = store; self.preferences = preferences
        self.deviceID = deviceID
        if monitorNetwork {
            monitor.pathUpdateHandler = { [weak self] path in
                let online = path.status == .satisfied
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let reconnect = online && !self.wasOnline; self.wasOnline = online
                    if reconnect { self.foreground() }
                }
            }
            monitor.start(queue:DispatchQueue(label:"amos.continuity.network"))
        }
    }
    deinit { monitor.cancel() }
    func configure(account: WorkerAccount?) {
        if self.account == account { return }
        saveDraft(); invalidate(); privateDraft = ""; identity = nil; self.account = account
        enabled = preferenceKey.map { preferences.bool(forKey:$0) } ?? false
        stream = .company; model = .included; sharedContext = false; unavailable = false
        if enabled { loadSelection() }
        onContext?(nil,false)
    }
    func setEnabled(_ value: Bool) {
        applyEnabled(value)
    }
    @discardableResult func checkOAuthDefault() -> Task<Void,Never>? {
        guard let account, let key = preferenceKey, preferences.object(forKey:key) == nil else { return nil }
        let expected = epoch
        return Task { [weak self] in
            guard let self else { return }
            do {
                let identity = try await api.continuityIdentity(account:account,token:bearer(expected))
                guard epoch == expected, preferences.object(forKey:key) == nil else { return }
                applyEnabled(true,verifiedIdentity:identity)
            } catch { /* Keep the preference unset if this account could not be verified. */ }
        }
    }
    private func applyEnabled(_ value: Bool, verifiedIdentity: ContinuityIdentity? = nil) {
        guard let key = preferenceKey else { return }
        saveDraft(); invalidate(); enabled = value; unavailable = false; identity = verifiedIdentity
        preferences.set(value,forKey:key)
        stream = .company; model = .included; sharedContext = false
        if !value { preferences.removeObject(forKey:key+"/shared-context") }
        onContext?(nil,value)
        if value { loadSelection(); Task { await refresh() } }
    }
    private func loadSelection() {
        guard let key = preferenceKey else { return }
        sharedContext = preferences.bool(forKey:key+"/shared-context")
        // Private mode never resumes its contents or microphone after launch.
        stream = ContinuityStream(rawValue:preferences.string(forKey:key+"/stream") ?? "company") ?? .company
        if stream == .private { stream = .company }
        model = ContinuityModelChoice(rawValue:preferences.string(forKey:key+"/model/"+stream.rawValue) ?? "included") ?? .included
    }
    private func saveDraft() {
        if stream == .private { privateDraft = draft }
        else if let scope, ready { try? store?.saveDraft(draft,scope:scope) }
    }
    private func invalidate() {
        epoch = UUID(); refreshTask?.cancel(); refreshTask = nil; published = nil
        ready = false; syncing = false; pendingDeletes = 0; rows = []; decisions = []; jobs = []; draft = ""; notice = nil
        pageLimit = 500; hasLoadedDraft = false; onInvalidated?(); onWorkersChanged?()
    }
    func select(stream: ContinuityStream) {
        guard enabled, self.stream != stream else { return }
        saveDraft(); invalidate(); onScopeChange?(); self.stream = stream
        if let key = preferenceKey {
            preferences.set(stream.rawValue,forKey:key+"/stream")
            model = ContinuityModelChoice(rawValue:preferences.string(forKey:key+"/model/"+stream.rawValue) ?? "included") ?? .included
        }
        onContext?(nil,true)
        if stream == .private { draft = privateDraft; ready = !unavailable }
        else { Task { await refresh() } }
    }
    func setSharedContext(_ value: Bool) {
        guard enabled, !unavailable, sharedContext != value, let key = preferenceKey else { return }
        saveDraft(); invalidate(); onScopeChange?()
        sharedContext = value; preferences.set(value,forKey:key+"/shared-context")
        // A live server session retains its recall policy; replace it before the next input.
        onContext?(nil,true)
        if stream == .private { draft = privateDraft; ready = true }
        else { Task { await refresh() } }
    }
    func select(model: ContinuityModelChoice) {
        guard enabled, stream != .private, self.model != model else { return }
        saveDraft(); invalidate(); onScopeChange?(); self.model = model
        if let key = preferenceKey { preferences.set(model.rawValue,forKey:key+"/model/"+stream.rawValue) }
        onContext?(nil,true); Task { await refresh() }
    }
    func foreground(pauseConversation: Bool = true) {
        guard enabled, !unavailable, stream != .private else { return }
        requireCatchup(pauseConversation: pauseConversation)
        syncing = true
        Task { await refresh() }
    }
    func requireCatchup(pauseConversation: Bool = true) {
        guard enabled, stream != .private else { return }
        saveDraft(); epoch = UUID(); refreshTask?.cancel(); refreshTask = nil
        ready = false; jobs = []; decisions = []; syncing = false; notice = nil
        if pauseConversation { onForeground?() }
    }
    func suspend() { refreshTask?.cancel(); refreshTask = nil; syncing = false; onScopeChange?() }
    func refresh() async {
        guard enabled, !unavailable, stream != .private, account != nil else { return }
        if let task = refreshTask { await task.value; return }
        let expected = epoch
        let task = Task<Void,Never> { [weak self] in
            guard let self else { return }; await self.performRefresh(epoch:expected)
        }
        refreshTask = task
        await task.value
        if epoch == expected { refreshTask = nil }
    }
    private func bearer(_ expected: UUID) async throws -> String {
        guard epoch == expected, !unavailable, !Task.isCancelled else { throw CancellationError() }
        let value = try await token(false)
        guard epoch == expected, !unavailable, !Task.isCancelled else { throw CancellationError() }
        return value
    }
    // An access denial must take precedence over a transient error on the
    // other request. Keep other failures until both reads have been checked.
    private nonisolated static func checkedRead<Value: Sendable>(
        _ read: @Sendable () async throws -> Value
    ) async throws -> Result<Value, Error> {
        do { return .success(try await read()) }
        catch let denial as APIError where [401, 403].contains(denial.status) { throw denial }
        catch { return .failure(error) }
    }

    private func performRefresh(epoch expected: UUID) async {
        guard let account else { return }; syncing = true
        defer { if epoch == expected { syncing = false } }
        do {
            guard let store else { throw APIError(status:0,code:"continuity_storage") }
            if identity == nil {
                let fetched = try await api.continuityIdentity(account:account,token:bearer(expected))
                guard epoch == expected else { return }; identity = fetched
            }
            guard let scope else {
                notice = "Coding conversations aren’t available on this AMOS server yet. Choose Work or Home."
                return
            }
            pendingDeletes = try store.pendingCount(scope)
            if deviceID == nil { deviceID = try DeviceContinuityID.load() }
            var after = try store.cursor(scope)
            for pageIndex in 0..<10000 {
                let page = try await api.continuityEvents(scope:scope,after:after,token:bearer(expected))
                guard epoch == expected, !Task.isCancelled else { return }
                let newlyForgotten = try store.apply(page,scope:scope)
                if newlyForgotten {
                    ready = false; rows = []; onForgotten?()
                }
                let next = try store.cursor(scope)
                guard !page.more || next > after else { throw APIError(status:0,code:"invalid_feed") }
                after = next
                if !page.more { break }
                if pageIndex == 9999 { throw APIError(status:0,code:"feed_too_large") }
            }
            // Remote deletions are fully applied before any pending write or cached display.
            for (id,data) in try store.pending(scope) {
                try await api.appendContinuityEvent(data,scope:scope,token:bearer(expected))
                guard epoch == expected, !Task.isCancelled else { return }
                try store.acknowledge(id,scope:scope)
                pendingDeletes = try store.pendingCount(scope)
            }
            // These two reads are independent. Keep both behind the deletion
            // drain and require both before authorizing a new voice or text turn.
            let accessToken = try await bearer(expected)
            guard epoch == expected, !Task.isCancelled else { return }
            async let inbox = Self.checkedRead { [api] in
                try await api.workerDecisions(account, company: scope.conversation, token: accessToken)
            }
            async let work = Self.checkedRead { [api] in
                try await api.continuityJobs(scope: scope, token: accessToken)
            }
            let (inboxResult, workResult) = try await (inbox, work)
            let decisions = try inboxResult.get(), reports = try workResult.get()
            guard epoch == expected, !Task.isCancelled else { return }
            self.decisions = decisions; jobs = reports; rows = try store.rows(scope,limit:pageLimit)
            if !hasLoadedDraft { draft = try store.draft(scope); hasLoadedDraft = true }
            ready = true; notice = nil
            let link = ContinuityLink(scope:scope,device:deviceID!,clearAfter:try store.clearCursor(scope),model:model,sharedContext:sharedContext ? true : nil)
            if published != link { published = link; onContext?(link,false) }
            onWorkersChanged?()
        } catch is CancellationError { return }
        catch {
            guard epoch == expected, !Task.isCancelled else { return }
            if let failure = error as? APIError, [401,403].contains(failure.status) { lockScope() }
            else {
                ready = false; jobs = []; decisions = []; onWorkersChanged?()
                notice = (error as? APIError)?.status == 404 ? "Shared conversations aren’t available on this AMOS server yet." : pendingDeletes > 0 ? "Removed on this iPhone. \(pendingDeletes) deletion\(pendingDeletes == 1 ? " is" : "s are") waiting to sync. Reconnect to remove the message across linked devices." : "Shared history could not sync. Reconnect before sending; nothing will be resent automatically."
            }
        }
    }
    func lockScope() {
        saveDraft(); invalidate(); unavailable = true
        notice = "Sign in again with access to this company. Cached messages and pending writes are locked."
        onContext?(nil,true)
    }
    func authorizeInput() async -> Bool {
        guard enabled else { return true }
        guard !unavailable else { return false }
        if stream == .private { return true }
        await refresh(); return ready && !unavailable
    }
    func clearContext() async {
        guard let scope, ready, let store else { return }
        do { try store.clearContext(scope); published = nil; onScopeChange?(); onContext?(nil,true); await refresh() }
        catch { notice = "Context could not be cleared." }
    }
    func forget(_ event: ContinuityEvent) async {
        guard let scope, ready, let store, let deviceID else { return }
        do {
            try store.forget(event,scope:scope,device:deviceID)
            pendingDeletes = try store.pendingCount(scope)
            rows = try store.rows(scope,limit:pageLimit)
            // Existing hosted session context may still hold the forgotten message; start a fresh linked session.
            onForgotten?(); onScopeChange?()
            await refresh()
        } catch { notice = "The message could not be forgotten. Try again." }
    }
    func search(_ text: String) -> [ContinuityEvent] {
        _ = rows // Refresh an open search when a sync changes the index.
        guard ready, !unavailable, let scope else { return [] }
        return (try? store?.search(text,scope:scope)) ?? []
    }
    func event(_ id: UUID) -> ContinuityEvent? {
        _ = rows
        guard ready, !unavailable, let scope else { return nil }
        return (try? store?.event(id,scope:scope)) ?? nil
    }
    func loadEarlier() { guard ready, let scope else { return }; pageLimit += 500; rows = (try? store?.rows(scope,limit:pageLimit)) ?? [] }
}

enum DeviceContinuityID {
    static func load(directory: URL = URL.applicationSupportDirectory.appending(path:"Continuity")) throws -> UUID {
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.protectionKey:FileProtectionType.complete])
        let path = directory.appending(path:"device-id")
        if FileManager.default.fileExists(atPath:path.path) {
            guard let id = UUID(uuidString:String(decoding:try Data(contentsOf:path),as:UTF8.self)) else { throw APIError(status:0,code:"invalid_device_id") }
            return id
        }
        let id = UUID(); try Data(id.uuidString.lowercased().utf8).write(to:path,options:[.atomic,.completeFileProtection])
        return id
    }
}
