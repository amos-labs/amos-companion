import SwiftUI

struct CompanionHomeView: View {
    @Bindable var model: CompanionModel
    var body: some View {
        TabView(selection: $model.destination) {
            Tab("Conversation", systemImage: "waveform", value: CompanionModel.Destination.conversation) {
                if model.meetingMode { RoomView(model: model) }
                else { ConversationView(model: model) }
            }
            Tab("Work", systemImage: "tray", value: CompanionModel.Destination.work) { WorkView(model: model) }
            Tab("Coding", systemImage: "chevron.left.forwardslash.chevron.right", value: CompanionModel.Destination.coding) {
                if model.switchingCompany { ProgressView("Switching company…") }
                else { CodingJobsView(model: model).id(model.codingReviewScope) }
            }
            Tab("Account", systemImage: "person.crop.circle", value: CompanionModel.Destination.account) { AccountView(model: model) }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if model.session.isOpen, !(model.destination == .conversation && model.meetingMode) {
                HStack {
                    Label("Meeting · \(model.session.word)", systemImage: model.microphoneActive ? "mic.fill" : "mic.slash")
                        .font(.subheadline)
                    Spacer()
                    Button(model.session.locallyPaused ? "Resume" : "Pause") { model.togglePause() }
                        .disabled(model.session.capture == .preparing || model.busy)
                    Button("Open") { model.enterMeeting() }
                }.padding(12).background(AmosTheme.surface)
            }
        }.tint(AmosTheme.mint)
    }
}

struct ConversationView: View {
    @Bindable var model: CompanionModel
    var body: some View { LiveConversationView(parent: model, model: model.conversation) }
}

struct WorkView: View {
    @Bindable var model: CompanionModel
    var body: some View {
        NavigationStack {
            List {
                Section { Text(model.selectedCompany).font(.headline) }
                switch model.operatorProjection.state {
                case .idle, .loading:
                    Section { ProgressView("Loading your work…") }
                case .failed(let message):
                    Section {
                        Label(message, systemImage: "exclamationmark.circle")
                        Button("Try again") { model.refreshOperatorContext() }
                    }
                case .loaded(let context):
                    if context.workspace.requiresReview == true {
                        Section { Label("Your workflows need review before their updated capabilities apply.", systemImage: "exclamationmark.shield") }
                    }
                    Section("Selected workflows") {
                        if context.selectedPackages.isEmpty {
                            Text("No workflows selected. Choose the areas you want AMOS to help with.")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(context.selectedPackages) { package in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(package.title).font(.headline)
                                Text(package.description).font(.subheadline).foregroundStyle(.secondary)
                            }.padding(.vertical, 4)
                        }
                        NavigationLink("Choose or review workflows") { WorkflowCatalogView(context: context, baseURL: model.api.baseURL) }
                    }
                    Section("Work") {
                        if context.visibleWork.isEmpty {
                            Text("No work is listed for your selected workflows.").foregroundStyle(.secondary)
                        }
                        ForEach(context.visibleWork) { item in
                            NavigationLink {
                                WorkItemView(item: item)
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(item.name)
                                    Text(item.requiresWorkflowReview == true ? "Workflow review required" : item.statusLabel)
                                        .font(.subheadline).foregroundStyle(.secondary)
                                }.padding(.vertical, 4)
                            }
                        }
                        if context.truncated { Text("More work is available in your company workspace.").font(.footnote) }
                    }
                }
            }.navigationTitle("Work")
                .refreshable { model.refreshOperatorContext() }
                .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Refresh", systemImage: "arrow.clockwise") { model.refreshOperatorContext() } } }
        }
    }
}

struct WorkflowCatalogView: View {
    let context: OperatorContext
    let baseURL: URL
    var body: some View {
        List {
            Section {
                Text("Choose the areas AMOS can help with. Selection does not start jobs or grant new permissions.")
                Link("Manage workflows on AMOS", destination: baseURL.appending(path: "workflows"))
                Text("Sign in on the web and check the company. Changes remain pending until approved; return here and refresh to see confirmed selections.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(context.workspace.catalog) { package in
                Section {
                    Label(package.title, systemImage: context.workspace.packageKeys.contains(package.key) ? "checkmark.circle.fill" : "circle")
                        .font(.headline)
                    Text(package.description)
                    Text("Guided setup · configuration and activation are separate.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }.navigationTitle("Workflows").navigationBarTitleDisplayMode(.inline)
    }
}

struct WorkItemView: View {
    let item: WorkflowWorkItem
    var body: some View {
        List {
            Section { Text(item.name).font(.title2); LabeledContent("Status", value: item.statusLabel) }
            if item.requiresWorkflowReview == true { Section { Text("This workflow has changed and needs review. This app cannot resume it.") } }
            if item.status == "waiting_decision" {
                Section { Text("This job needs a real platform decision. Review it in your company workspace. A meeting approval cannot resolve it.") }
            }
            Section { Text("Progress and decision controls will appear here when available. This view does not start, resume, or approve work.").foregroundStyle(.secondary) }
        }.navigationTitle("Work details").navigationBarTitleDisplayMode(.inline)
    }
}

struct AccountView: View {
    @Bindable var model: CompanionModel
    @AppStorage(CompanionVoice.storageKey) private var companionVoice = CompanionVoice.amos.rawValue
    @AppStorage(SpeechPace.storageKey) private var speechPace: Double?
    var body: some View {
        NavigationStack {
            List {
                Section("Company") {
                    if model.switchingCompany { ProgressView("Switching company…") }
                    ForEach(model.memberships) { membership in
                        Button { model.switchCompany(to: membership) } label: {
                            HStack {
                                Text(membership.tenantName)
                                Spacer()
                                if membership.tenantID == model.currentCompanyID { Image(systemName: "checkmark") }
                            }
                        }.disabled(model.busy || model.switchingCompany)
                    }
                    if let id = model.currentCompanyID {
                        LabeledContent("Company ID") { Text(id).font(.caption).textSelection(.enabled) }
                    }
                    Text("Switching ends the current meeting and clears its cards, drafts, and work status.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Voice") {
                    Picker("AMOS voice", selection: $companionVoice) {
                        ForEach(CompanionVoice.allCases) { voice in
                            Text(voice.label).tag(voice.rawValue)
                        }
                    }
                    Text("Used for new requests in Meeting and Conversation.")
                        .font(.footnote).foregroundStyle(.secondary)
                    let rate = SpeechPace.selected(voice: CompanionVoice(rawValue: companionVoice)).rawValue
                    LabeledContent("Speaking speed", value: String(format: "%.2f×", rate))
                    Slider(value: Binding(get: { speechPace.flatMap(SpeechPace.init(rawValue:))?.rawValue ?? rate },
                                          set: { speechPace = $0 }), in: SpeechPace.range, step: 0.05)
                        .accessibilityLabel("Speaking speed")
                        .accessibilityValue("\(Int((rate * 100).rounded())) percent")
                    Button("Use voice default") { speechPace = nil }.disabled(speechPace == nil)
                }
                Section("Secure decisions") {
                    Button("Enable or reconnect secure approvals") { model.signInWithBrowser() }.disabled(model.busy)
                    Text("Choose the current company during browser consent. Face ID or your passcode protects the approval key.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Shared conversations & workers") {
                    Toggle("Continue desktop conversations",isOn:Binding(get:{ model.decisionInboxEnabled },set:{ model.setDecisionInbox($0) }))
                    Text("Keep Work, Home and Coding history across your devices, and review workstation requests here. Home is personal history linked to this company. Private stays on this iPhone.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if model.decisionInboxEnabled {
                        Toggle("Recall across Home, Work and Coding",isOn:Binding(get:{ model.continuity.sharedContext },set:{ model.continuity.setSharedContext($0) }))
                            .disabled(model.continuity.unavailable)
                        Text("Off by default. When enabled, AMOS may use your other conversations within this same company when answering. Private conversations are never included. Changing this setting stops the current conversation; listening stays paused until you resume it.")
                            .font(.footnote).foregroundStyle(.secondary)
                        if let notice = model.decisionNotice { Text(notice).font(.footnote) }
                        if model.workerDecisionsModel.handsFree {
                            Button("Disable hands-free worker decisions",role:.destructive) { model.workerDecisionsModel.disable() }
                        } else {
                            Button("Enable hands-free worker decisions") { Task { await model.workerDecisionsModel.enable() } }
                                .disabled(!model.continuity.ready || model.workerDecisionsModel.busy)
                        }
                        Text("Face ID or your passcode confirms setup. Then a deliberate spoken answer can approve only the isolated database checks read back to you. Setup lasts seven days; other decisions keep their existing protection.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section("Privacy") {
                    Label("Room audio stays on this iPhone", systemImage: "mic.badge.xmark")
                    Text("The app sends transcription text to your selected company. Pause releases the microphone. Meetings do not restart automatically after relaunch.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section { Button("Sign out", role: .destructive) { model.signOut() } }
            }.navigationTitle("Account")
        }
    }
}
