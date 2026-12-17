import SwiftUI

struct ContentView: View {
    @Environment(\.scenePhase) private var phase
    @State private var returningFromMicPermission = false
    @State private var showingDecisions = false
    @Bindable var model: CompanionModel
    var body: some View {
        ZStack {
            AmosBackdrop()
            switch model.screen {
            case .signIn: SignInView(model: model)
            case .companies: CompanyView(model: model)
            case .room: CompanionHomeView(model: model)
            }
        }
        .safeAreaInset(edge: .top) {
            if model.screen == .room, model.decisionInboxEnabled, model.workerDecisions.contains(where: { $0.inProgress }) || model.continuity.jobs.contains(where: { $0.active }) {
                Button { showingDecisions = true } label: {
                    Label(model.workerDecisions.contains(where: { $0.needsReview }) ? "Worker needs a decision" : "Worker check in progress", systemImage: "list.bullet.clipboard")
                }.buttonStyle(.borderedProminent)
            }
        }
        .sheet(isPresented: $showingDecisions) {
            NavigationStack { List { WorkerDecisionSection(model: model); WorkerReportSection(model:model) }.navigationTitle("Worker activity") }
        }
        .onChange(of:model.continuity.scope?.key) { _,_ in showingDecisions = false }
        .onOpenURL { url in
            if url.scheme == "amos-companion", url.host == "workers" {
                model.destination = .coding; model.continuity.foreground()
            }
        }
        .onChange(of:phase) { _,next in
            switch next {
            case .active:
                // Still recheck shared history when returning from the system prompt.
                model.continuity.foreground(pauseConversation: !returningFromMicPermission)
                returningFromMicPermission = false
            case .background:
                returningFromMicPermission = false
                model.conversation.handleInterruption()
                model.continuity.suspend()
                showingDecisions = false
            default:
                model.workerDecisionsModel.cancelReviewOnly()
                returningFromMicPermission = model.conversation.requestingMicrophonePermission
                if !returningFromMicPermission { model.conversation.handleInterruption() }
            }
        }
        .overlay {
            if phase == .background, model.continuity.enabled { Color.black.ignoresSafeArea().overlay(Text("AMOS").foregroundStyle(.white)) }
        }
        .task(id: "\(phase == .active)-\(model.screen == .room)-\(model.decisionInboxEnabled)-\(model.decisionRevision)") {
            guard phase == .active, model.screen == .room, model.decisionInboxEnabled else { return }
            while !Task.isCancelled {
                await model.refreshDecisions()
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
        .preferredColorScheme(.dark)
        .tint(AmosTheme.mint)
        .animation(.easeInOut(duration: 0.35), value: model.screen)
        .animation(.easeInOut(duration: 0.25), value: model.session.word)
        .animation(.easeInOut(duration: 0.25), value: model.session.approval)
        .alert("AMOS", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK", role: .cancel) { model.error = nil }
        } message: { Text(model.error ?? "") }
    }
}

struct SignInView: View {
    @Bindable var model: CompanionModel
    @FocusState private var focus: Field?
    enum Field { case email, password }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                AmosWordmark().padding(.top, 38)
                Spacer(minLength: 82)
                Text("Sign in with your AMOS company account.")
                    .font(.system(size: 15)).foregroundStyle(AmosTheme.secondary)
                    .padding(.top, 18).padding(.bottom, 38)
                Button("Sign in with AMOS") { model.signInWithBrowser() }
                    .buttonStyle(MintButtonStyle()).disabled(model.busy).padding(.bottom, 18)
                Text("Browser sign-in enables secure approvals with Face ID or your passcode.")
                    .font(.footnote).foregroundStyle(AmosTheme.secondary).padding(.bottom, 24)
                DisclosureGroup("Sign in with email and password") {
                    VStack(alignment: .leading, spacing: 20) {
                        VStack(alignment: .leading, spacing: 9) {
                            Text("Email").font(.system(size: 13, weight: .medium)).foregroundStyle(AmosTheme.secondary)
                            TextField("you@company.com", text: $model.email)
                                .keyboardType(.emailAddress).textContentType(.username)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                                .focused($focus, equals: .email).submitLabel(.next)
                                .onSubmit { focus = .password }
                                .accessibilityIdentifier("emailField")
                                .padding(18).background(AmosTheme.surface, in: RoundedRectangle(cornerRadius: 16))
                        }
                        VStack(alignment: .leading, spacing: 9) {
                            Text("Password").font(.system(size: 13, weight: .medium)).foregroundStyle(AmosTheme.secondary)
                            SecureField("Your password", text: $model.password)
                                .textContentType(.password).focused($focus, equals: .password).submitLabel(.go)
                                .onSubmit { model.signIn() }
                                .accessibilityIdentifier("passwordField")
                                .padding(18).background(AmosTheme.surface, in: RoundedRectangle(cornerRadius: 16))
                        }
                        Button(model.busy ? "Signing in…" : "Sign in") { focus = nil; model.signIn() }
                            .buttonStyle(MintButtonStyle())
                            .disabled(model.busy)
                            .accessibilityIdentifier("signInButton")
                    }.padding(.top, 16)
                }
                Spacer(minLength: 40)
            }.padding(.horizontal, 30).frame(maxWidth: 510, alignment: .leading)
                .frame(maxWidth: .infinity)
        }.scrollDismissesKeyboard(.interactively)
    }
}

struct CompanyView: View {
    @Bindable var model: CompanionModel
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AmosWordmark().padding(.top, 38)
            Spacer()
            Text("Your company.").font(.system(size: 38, weight: .medium)).tracking(-1.2)
            Text("Choose the room you’re joining.")
                .foregroundStyle(AmosTheme.secondary).padding(.top, 14).padding(.bottom, 32)
            ForEach(model.memberships) { company in
                Button { model.selectCompany(company) } label: {
                    HStack {
                        Text(company.tenantName).font(.system(size: 17, weight: .medium))
                        Spacer()
                        Image(systemName: "arrow.up.right").font(.system(size: 15))
                            .foregroundStyle(AmosTheme.mint)
                    }.padding(23).background(AmosTheme.surface, in: RoundedRectangle(cornerRadius: 20))
                }.foregroundStyle(.white).padding(.bottom, 12).disabled(model.busy)
            }
            Spacer()
            Spacer()
        }.padding(.horizontal, 30).frame(maxWidth: 510).frame(maxWidth: .infinity)
    }
}

struct RoomView: View {
    @Bindable var model: CompanionModel
    @Environment(\.scenePhase) private var phase
    @State private var showScreenOptions = false
    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                ZStack {
                    AmosWordmark().opacity(0.65)
                    HStack {
                        Menu {
                            Button { model.leaveMeeting() } label: {
                                Label(model.session.isOpen ? "End meeting and return" : "Back to Conversation", systemImage: "bubble.left")
                            }
                            Button { showScreenOptions = true } label: {
                                Label("Show on a screen", systemImage: "tv")
                            }
                            if model.presentation.card != nil {
                                Button { model.presentation.hide() } label: {
                                    Label("Hide current card", systemImage: "rectangle.slash")
                                }
                            }
                        } label: {
                            Image(systemName: "line.3.horizontal")
                                .font(.system(size: 19, weight: .medium))
                                .frame(width: 44, height: 44)
                                .background(.white.opacity(0.05), in: Circle())
                        }
                        .accessibilityLabel("Options")
                        .accessibilityIdentifier("roomOptionsButton")
                        Spacer()
                    }.padding(.horizontal, 20)
                }.padding(.top, 20)
                Spacer(minLength: 12)
                if let approval = model.session.approval, model.session.capture != .paused {
                    ApprovalView(approval: approval, pending: model.session.decisionPending,
                                 approve: { model.resolve(approve: true) }, decline: { model.resolve(approve: false) })
                        .padding(.horizontal, 24)
                } else {
                    wordControl
                }
                Spacer(minLength: 24)
                if model.session.isOpen {
                    Button { model.togglePause() } label: {
                        Label(model.session.capture == .paused ? "Resume" : "Pause",
                              systemImage: model.session.capture == .paused ? "play.fill" : "pause.fill")
                            .font(.system(size: 16, weight: .medium))
                            .frame(width: 156, height: 58)
                            .background(.white.opacity(0.055), in: Capsule())
                            .overlay(Capsule().stroke(.white.opacity(0.09), lineWidth: 1))
                    }.foregroundStyle(.white.opacity(0.8))
                        .disabled(model.session.capture == .preparing || model.busy)
                        .accessibilityIdentifier("pauseButton")
                        .padding(.bottom, 55)
                } else {
                    HStack {
                        Button("Sign out") { model.signOut() }
                            .font(.system(size: 13)).foregroundStyle(AmosTheme.secondary)
                        Spacer()
                    }.padding(.horizontal, 30).padding(.bottom, 25)
                }
            }.frame(width: geometry.size.width, height: geometry.size.height)
        }
        .sheet(isPresented: $showScreenOptions) {
            ScreenSharingOptions(model: model)
        }
        .sheet(isPresented: $model.showDemoControls) {
            ConnectionDiagnostics(model: model).presentationDetents([.medium, .large])
        }
        .onChange(of: model.session.capture) { _, capture in
            UIApplication.shared.isIdleTimerDisabled = capture == .capturing
        }
        .onChange(of: phase) { _, phase in
            if phase == .active { model.checkDeviceHealth() }
        }
    }
    private var wordControl: some View {
        SessionStatusView(session: model.session, prompt: model.meetingPrompt,
                          level: model.session.dialogue == .speaking ? model.outputLevel : model.inputLevel)
        .contentShape(Rectangle())
        .onTapGesture(count: 3) {
            #if DEBUG
            model.showDemoControls = true
            #endif
        }
        .onTapGesture {
            if model.session.isOpen { model.address() } else { model.start() }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(model.session.word). \(model.meetingPrompt)")
        .accessibilityHint(model.session.isOpen ? "Address AMOS. During speech, stop the reply." : "Start the meeting microphone.")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("sessionWord")
        .accessibilityAction { if model.session.isOpen { model.address() } else { model.start() } }
    }
}

struct ApprovalView: View {
    let approval: Approval
    let pending: Bool
    let approve: () -> Void
    let decline: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(systemName: "checkmark.shield")
                .font(.system(size: 27, weight: .light)).foregroundStyle(AmosTheme.mint)
                .padding(.bottom, 30).accessibilityHidden(true)
            Text(approval.sentence).font(.system(size: 29, weight: .medium)).tracking(-0.8)
                .fixedSize(horizontal: false, vertical: true).lineSpacing(5)
                .padding(.bottom, 34).accessibilityIdentifier("approvalSentence")
            Button(pending ? "Waiting for confirmation…" : "Approve", action: approve)
                .buttonStyle(MintButtonStyle()).disabled(pending).accessibilityIdentifier("approveButton")
            Button("Not yet", action: decline).buttonStyle(MintButtonStyle(quiet: true))
                .disabled(pending).padding(.top, 10).accessibilityIdentifier("notYetButton")
        }.padding(27)
            .background(AmosTheme.surface.opacity(0.7), in: RoundedRectangle(cornerRadius: 32))
            .overlay(RoundedRectangle(cornerRadius: 32).stroke(AmosTheme.mint.opacity(0.14), lineWidth: 1))
            .frame(maxWidth: 470)
    }
}

struct ConnectionDiagnostics: View {
    @Bindable var model: CompanionModel
    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Backend", value: model.api.baseURL.host ?? "")
                    LabeledContent("Microphone", value: model.microphoneActive ? "Capturing" : "Off")
                    LabeledContent("Events received", value: "\(model.receivedEvents)")
                    LabeledContent("Stable spans sent", value: "\(model.sentSpans)")
                    LabeledContent("Platform voice", value: model.voiceAvailable ? "Ready" : "No audible audio")
                    Text("No transcript, audio, token, or approval content is logged.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    Button("End meeting", role: .destructive) { model.showDemoControls = false; model.end() }
                }
            }.navigationTitle("Connection diagnostics").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { model.showDemoControls = false } } }
        }.preferredColorScheme(.dark)
    }
}
