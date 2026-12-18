import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct LiveConversationView: View {
    @Bindable var parent: CompanionModel
    @Bindable var model: ConversationModel
    @FocusState private var composing: Bool
    @State private var followLatest = true
    @State private var readingHistory = false
    @State private var sendingDraft = false
    @State private var showImporter = false
    @State private var showDisplay = false
    @State private var showShare = false
    @State private var deciding = false
    @State private var showHistory = false
    @State private var importScope: UUID?
    @State private var amendedID: UUID?
    @State private var forgetting: ContinuityEvent?
    private var shared: Bool { parent.continuity.enabled && parent.continuity.stream != .private }
    private var hiddenShared: Bool { shared && !parent.continuity.ready && parent.continuity.rows.isEmpty }
    private var displayMessages: [ConversationMessage] {
        guard shared else { return model.state.messages }
        guard parent.continuity.ready else { return [] }
        return model.state.messages.filter { message in
            guard message.role == "assistant" else { return false }
            if message.status == "streaming" { return true }
            return message.id == model.refreshingReplyID && !parent.continuity.rows.contains {
                $0.event.kind == "assistant" && $0.event.turn_id == message.id
            }
        }
    }
    private var canInput: Bool { parent.continuity.canInput && (!model.privateMode || model.privateAvailable) }
    private var voiceControls: some View {
        HStack(spacing: 8) {
            ConversationMicrophone(model: model, canInput: canInput) {
                composing = false
                parent.prepareConversation()
                Task { await model.toggleMicrophone() }
            }
            Spacer(minLength: 0)
            if model.speaking || model.preparingVoice || model.state.isBusy {
                Button("Stop") { model.stopReply() }.frame(minHeight: 44).accessibilityLabel("Stop reply")
            } else if model.session != nil && !model.connected && !model.starting {
                Button("Reconnect") { Task { await model.connect() } }.frame(minHeight: 44)
            }
            if model.transferBusy { ProgressView() }
            if composing {
                HideConversationKeyboard { composing = false }
                    .frame(width: 44, height: 44)
            }
            Button { composing = false; importScope = model.scopeVersion; showImporter = true } label: {
                Image(systemName: "paperclip").frame(width: 44, height: 44)
            }.accessibilityLabel("Attach a file, up to 10 MB")
                .disabled(model.state.isBusy || model.transferBusy || !canInput || model.privateMode)
        }.padding(.horizontal, 16).padding(.vertical, 5)
    }
    private static let importTypes: [UTType] = [.pdf, .image, .plainText, .commaSeparatedText, .html] +
        ["xls", "ods", "docx", "xlsx"].compactMap { UTType(filenameExtension: $0) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Button(parent.continuity.enabled && parent.continuity.stream == .coding ? "Coding — linked to " + parent.selectedCompany : parent.continuity.personal ? "Home — linked to " + parent.selectedCompany : parent.continuity.stream == .private && parent.continuity.enabled ? "Private · on this iPhone" : parent.selectedCompany) { parent.destination = .account }.font(.subheadline)
                    Spacer()
                    ConversationVoiceMenu(model: model)
                    Menu {
                        if shared {
                            Button("Clear Context") { Task { await parent.continuity.clearContext() } }.disabled(!parent.continuity.ready || model.state.isBusy)
                        } else { Button(model.privateMode ? "Clear private conversation" : "New conversation") { model.newConversation() } }
                        Button("Search conversation") { showHistory = true }.disabled(shared && !parent.continuity.ready)
                        Button("Meeting mode") { parent.enterMeeting() }
                    } label: { Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44) }
                }.padding(.horizontal, 20)
                if parent.continuity.enabled {
                    HStack {
                        Picker("Conversation scope", selection:Binding(get:{ parent.continuity.stream },set:{ parent.continuity.select(stream:$0) })) {
                            Text("Work").tag(ContinuityStream.company)
                            Text("Home").tag(ContinuityStream.personal)
                            if parent.continuity.identity?.coding_conversation_id != nil {
                                Text("Coding").tag(ContinuityStream.coding)
                            }
                            Text("Private · on device").tag(ContinuityStream.private)
                        }.pickerStyle(.menu).accessibilityIdentifier("continuityScope")
                        Spacer()
                        if parent.continuity.stream != .private {
                            Picker("Model",selection:Binding(get:{ parent.continuity.model },set:{ parent.continuity.select(model:$0) })) {
                                Text("AMOS Lintel").tag(ContinuityModelChoice.included)
                                Text("Frontier").tag(ContinuityModelChoice.frontier)
                            }.pickerStyle(.menu).disabled(model.state.isBusy).accessibilityIdentifier("continuityModel")
                        }
                    }.padding(.horizontal,16)
                    if shared && parent.continuity.sharedContext {
                        Text("AMOS can recall your Home, Work and Coding conversations for this company.")
                            .font(.footnote).foregroundStyle(.secondary).padding(.horizontal,20)
                    }
                    if model.privateMode {
                        Text(model.privateAvailable ? "Private stays on this iPhone. Company history and workers are not included." : "Private needs Apple Intelligence and its on-device model. Nothing will be uploaded.")
                            .font(.footnote).foregroundStyle(.secondary).padding(.horizontal,20)
                    }
                }
                if shared && !hiddenShared && !parent.continuity.ready {
                    if parent.continuity.syncing {
                        ProgressView("Syncing shared history…").font(.footnote)
                    } else {
                        Button("Retry shared history sync") { Task { await parent.refreshDecisions() } }
                            .font(.footnote)
                    }
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 18) {
                            if hiddenShared {
                                VStack(alignment:.leading,spacing:12) {
                                    if parent.continuity.syncing { ProgressView("Syncing shared history…") }
                                    Text(parent.continuity.notice ?? "Shared history is being checked before it appears.")
                                    if parent.continuity.unavailable { Button("Sign in with AMOS") { parent.signInWithBrowser() } }
                                    else { Button("Retry sync") { Task { await parent.refreshDecisions() } } }
                                }.padding(16)
                            } else {
                            if shared {
                                if parent.continuity.ready && parent.continuity.rows.count >= 500 { Button("Load earlier messages") { parent.continuity.loadEarlier() } }
                                ForEach(parent.continuity.rows) { row in
                                    VStack(alignment:.leading,spacing:8) {
                                        ContinuityMessageView(event:row.event,device:parent.continuity.deviceID)
                                        if parent.continuity.ready, row.event.kind == "user", let prior = row.event.supersedes {
                                            Button("Amends earlier message",systemImage:"arrow.uturn.backward") {
                                                if parent.continuity.rows.contains(where:{ $0.id == prior }) { proxy.scrollTo(prior,anchor:.center) }
                                                else { amendedID = prior }
                                            }.font(.caption)
                                        }
                                    }.id(row.id).contextMenu {
                                        if parent.continuity.ready { Button("Forget Message",role:.destructive) { forgetting = row.event } }
                                    }
                                }
                                ForEach(parent.continuity.ready ? model.state.messages.filter { $0.role == "user" && $0.status == "not confirmed" } : []) { message in
                                    VStack(alignment:.leading,spacing:8) {
                                        Text("Delivery was not confirmed. Check shared history before sending again.").font(.footnote)
                                        Button("Keep the message in my draft") { parent.messageDraft = message.text }
                                    }
                                }
                            }
                            if displayMessages.isEmpty && (!shared || parent.continuity.rows.isEmpty) {
                                VStack(spacing: 10) {
                                    SessionOrb(word: model.word == "Ready" ? "Start" : model.word, level: model.level)
                                        .frame(height: 180).scaleEffect(0.6)
                                    Text(canInput && model.microphoneActive ? model.microphonePrompt : "Talk to AMOS").font(.title2.weight(.medium))
                                    Text(canInput && model.microphoneActive ? "Pause when you’re done to send." : "Tap the mic or type a message below.")
                                        .multilineTextAlignment(.center).foregroundStyle(.secondary)
                                }.frame(maxWidth: .infinity).padding(.bottom, 20)
                            }
                            ForEach(displayMessages) { message in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(message.role == "user" ? "You" : "AMOS").font(.caption.weight(.semibold)).foregroundStyle(AmosTheme.mint)
                                    if message.role == "assistant" {
                                        ConversationAnswer(text: message.text, interrupted: message.status == "interrupted",
                                                           streaming: message.status == "streaming")
                                    } else { Text(message.text).textSelection(.enabled) }
                                    if ["not confirmed", "failed", "stopped", "interrupted"].contains(message.status) {
                                        Text(message.status == "interrupted" ? "Reply stopped" : message.status.capitalized).font(.caption).foregroundStyle(.secondary)
                                    }
                                }.padding(message.role == "user" ? 16 : 4).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(message.role == "user" ? AmosTheme.surface : .clear, in: RoundedRectangle(cornerRadius: 18))
                            }
                            if !shared || parent.continuity.ready {
                                if let activity = model.state.activity { Label(activity, systemImage: "sparkle").foregroundStyle(AmosTheme.mint) }
                                if let question = model.state.question {
                                    VStack(alignment: .leading, spacing: 10) {
                                        Text(question.text).font(.headline)
                                        ForEach(question.options, id: \.self) { option in
                                            Button(option) { Task { await model.send(option) } }.buttonStyle(.bordered).disabled(model.state.isBusy)
                                        }
                                    }
                                }
                                if let approval = model.state.approval {
                                    VStack(alignment: .leading, spacing: 12) {
                                        Label("Decision needed", systemImage: "checkmark.shield").font(.headline)
                                        Text(approval.sentence)
                                        if model.nativeApprovalsAvailable {
                                            HStack {
                                                Button("Yes") { decide(true) }.buttonStyle(.borderedProminent)
                                                Button("No") { decide(false) }.buttonStyle(.bordered)
                                            }.disabled(deciding)
                                            Text("Face ID or your passcode confirms this decision.").font(.footnote).foregroundStyle(.secondary)
                                            if model.microphoneActive {
                                                Text("Say “approve decision” or “decline decision.”").font(.footnote).foregroundStyle(.secondary)
                                            }
                                        } else {
                                            Text("Use Sign in with AMOS to enable native decisions, or review this decision on the web.").font(.footnote)
                                            Link("Open secure review", destination: model.api.baseURL.appending(path: "approvals/\(approval.id)"))
                                        }
                                    }.padding(18).background(AmosTheme.surface, in: RoundedRectangle(cornerRadius: 18))
                                }
                                if let card = model.presentation.card {
                                    Button { showDisplay = true } label: { Label(card.title, systemImage: "doc.richtext").frame(maxWidth: .infinity, alignment: .leading) }.buttonStyle(.bordered)
                                }
                                ForEach(model.state.files) { file in
                                    HStack {
                                        Label(file.name, systemImage: "paperclip")
                                        Spacer()
                                        if file.downloadPath != nil { Button("Share") { Task { await model.download(file) } }.disabled(model.transferBusy) }
                                    }
                                }
                                ForEach(model.state.work) { work in
                                    NavigationLink {
                                        WorkItemView(item: .init(resourceKind: "mission", resourceID: work.id, workflowKey: "", name: work.title, status: work.status, requiresWorkflowReview: nil))
                                    } label: {
                                        VStack(alignment: .leading) { Text(work.title).font(.headline); Text(work.sentence).foregroundStyle(.secondary) }
                                            .padding(16).frame(maxWidth: .infinity, alignment: .leading).background(AmosTheme.surface, in: RoundedRectangle(cornerRadius: 16))
                                    }.buttonStyle(.plain)
                                }
                                if let notice = model.state.notice { Text(notice).font(.footnote).foregroundStyle(AmosTheme.secondary) }
                            }
                            }
                        }.padding(.horizontal, 16).padding(.top, 12)
                        Color.clear.frame(height: 10).id("bottom")
                    }
                    .defaultScrollAnchor(.bottom, for: .initialOffset)
                    .scrollDismissesKeyboard(.interactively)
                    .contentShape(Rectangle())
                    .simultaneousGesture(TapGesture().onEnded { composing = false })
                    .onScrollPhaseChange { _, phase, context in
                        if phase == .interacting || phase == .decelerating {
                            readingHistory = true
                        } else if phase == .idle && readingHistory {
                            followLatest = Self.nearBottom(context.geometry)
                            readingHistory = false
                        }
                    }
                    .onScrollGeometryChange(for: TranscriptSize.self) { geometry in
                        TranscriptSize(viewport: geometry.containerSize.height, content: geometry.contentSize.height)
                    } action: { _, _ in
                        if followLatest && !readingHistory { proxy.scrollTo("bottom", anchor: .bottom) }
                    }
                    .onChange(of: model.state.sending) { _, sending in
                        if sending { followLatest = true; proxy.scrollTo("bottom", anchor: .bottom) }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if !followLatest && !readingHistory {
                            Button {
                                followLatest = true
                                proxy.scrollTo("bottom", anchor: .bottom)
                            } label: {
                                Label("Latest", systemImage: "arrow.down").font(.subheadline.bold())
                                    .padding(.horizontal, 14).frame(minHeight: 44)
                                    .foregroundStyle(AmosTheme.background).background(AmosTheme.mint, in: Capsule())
                            }.padding(12).accessibilityIdentifier("conversationLatest")
                        }
                    }
                }
                Divider()
                if model.unavailableReplyID != nil && model.speak && canInput {
                    HStack {
                        Label("Audio unavailable", systemImage: "speaker.slash")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Play again") { model.retrySpokenReply() }
                            .disabled(model.state.isBusy || model.microphoneStarting || model.speaking || model.preparingVoice)
                            .frame(minHeight: 44)
                    }.font(.subheadline).padding(.horizontal, 20)
                }
                voiceControls
                if !model.partial.isEmpty {
                    HStack {
                        Text("You: \(model.partial)").font(.subheadline).foregroundStyle(AmosTheme.mint)
                            .lineLimit(2).truncationMode(.head).frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("conversationLiveTranscript")
                        if canInput && parent.messageDraft.isEmpty && model.canEditTranscript {
                            Button("Edit") {
                                guard parent.messageDraft.isEmpty, let words = model.takeTranscriptForEditing() else { return }
                                parent.messageDraft = words
                                composing = true
                            }.frame(minWidth: 44, minHeight: 44).accessibilityLabel("Pause and edit what AMOS heard")
                        }
                    }.padding(.horizontal, 20)
                }
                HStack(alignment: .bottom, spacing: 12) {
                    TextField("Message AMOS", text: Binding(get:{ canInput ? parent.messageDraft : "" },set:{ if canInput { parent.messageDraft = $0 } }), axis: .vertical).lineLimit(1...4).focused($composing)
                        .padding(14).background(AmosTheme.surface, in: RoundedRectangle(cornerRadius: 18))
                        .accessibilityIdentifier("conversationDraft").disabled(!canInput)
                    Button {
                        composing = false
                        followLatest = true
                        if sendingRecognizedSpeech { Task { await model.submitVoiceTurn() }; return }
                        let text = parent.messageDraft
                        parent.prepareConversation()
                        let scope = model.scopeVersion
                        sendingDraft = true
                        Task {
                            defer { sendingDraft = false }
                            if await model.send(text), scope == model.scopeVersion, parent.messageDraft == text {
                                parent.messageDraft = ""
                            }
                        }
                    } label: { Image(systemName: "arrow.up.circle.fill").font(.system(size: 34)) }
                        .accessibilityLabel(sendingRecognizedSpeech ? "Send what AMOS heard" : "Send message")
                        .disabled(sendingDraft || !canInput || (model.state.isBusy && !sendingRecognizedSpeech) || model.starting || model.transferBusy || (!sendingRecognizedSpeech && parent.messageDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) || parent.messageDraft.count > 8000)
                }.padding(.horizontal, 20).padding(.bottom, 12)
                if parent.messageDraft.count > 8000 { Text("Messages can contain up to 8,000 characters.").font(.caption).foregroundStyle(AmosTheme.orange) }
            }.onAppear {
                #if DEBUG
                startupDiagnostic("AMOS Conversation view: busy=\(model.state.isBusy) starting=\(model.starting) connected=\(model.connected)")
                #endif
            }.background(AmosBackdrop()).navigationTitle("Conversation").navigationBarTitleDisplayMode(.inline)
                .sheet(isPresented:Binding(get:{ amendedID != nil },set:{ if !$0 { amendedID = nil } })) { if let id = amendedID { ContinuityAmendmentView(model:parent.continuity,id:id,device:parent.continuity.deviceID) } }
                .onChange(of:model.scopeVersion) { _,_ in composing = false; followLatest = true; showImporter = false; showHistory = false; showShare = false; amendedID = nil; forgetting = nil }
                .sheet(isPresented:$showHistory) { ContinuityHistoryView(model:parent.continuity,conversation:model,shared:shared,device:parent.continuity.deviceID) }
                .onChange(of:parent.continuity.scope?.key) { _,_ in showHistory = false; forgetting = nil }
                .confirmationDialog("Forget this message across linked devices?",isPresented:Binding(get:{ forgetting != nil },set:{ if !$0 { forgetting = nil } }),titleVisibility:.visible) {
                    Button("Forget Message",role:.destructive) { if let event = forgetting { Task { await parent.continuity.forget(event) } }; forgetting = nil }
                    Button("Cancel",role:.cancel) { forgetting = nil }
                } message: { Text("This removes the message from shared history and search. Clear Context keeps history instead.") }
                .fileImporter(isPresented: $showImporter, allowedContentTypes: Self.importTypes) { result in
                    if case .success(let url) = result, importScope == model.scopeVersion { Task { await model.attach(url) } }
                }
                .onChange(of: model.presentation.card?.id) { _, id in if id == nil { showDisplay = false } }
                .onChange(of: model.shareURL) { _, url in showShare = url != nil }
                .sheet(isPresented: $showShare) { if let url = model.shareURL { ConversationShareSheet(url: url) } }
                .fullScreenCover(isPresented: $showDisplay) { if let card = model.presentation.card { ConversationDisplayView(card: card) } }
                .alert("AMOS", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
                    Button("OK", role: .cancel) { model.error = nil }
                    if model.canRetryMicrophone {
                        Button("Retry microphone") {
                            parent.prepareConversation()
                            Task { await model.toggleMicrophone() }
                        }
                    } else if model.microphoneProblem == .microphone {
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                        }
                    } else if model.microphoneProblem == nil {
                        Button("Account") { model.error = nil; parent.destination = .account }
                    }
                } message: { Text(model.error ?? "") }
        }
    }
    private struct TranscriptSize: Equatable {
        let viewport: CGFloat
        let content: CGFloat
    }
    private static func nearBottom(_ geometry: ScrollGeometry) -> Bool {
        geometry.contentSize.height - geometry.visibleRect.maxY <= 44
    }
    private func decide(_ approve: Bool) {
        deciding = true
        Task { await model.decide(approve); deciding = false }
    }
    private var sendingRecognizedSpeech: Bool {
        parent.messageDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !model.partial.isEmpty
    }
}
/// Keep this control independently focusable alongside the mic and Stop,
/// even while the multiline text view owns the keyboard.
private struct HideConversationKeyboard: UIViewRepresentable {
    let dismiss: () -> Void

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        let configuration = UIImage.SymbolConfiguration(textStyle: .title3)
        button.setImage(UIImage(systemName: "keyboard.chevron.compact.down", withConfiguration: configuration), for: .normal)
        button.tintColor = UIColor(AmosTheme.mint)
        button.isAccessibilityElement = true
        button.accessibilityLabel = "Hide keyboard"
        button.accessibilityIdentifier = "hideConversationKeyboard"
        button.addAction(UIAction { _ in dismiss() }, for: .primaryActionTriggered)
        return button
    }

    func updateUIView(_ uiView: UIButton, context: Context) {}
}

private struct ConversationMicrophone: View {
    let model: ConversationModel
    let canInput: Bool
    let toggle: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let ready = canInput && model.readyToSpeak
        let active = model.microphoneActive
        let hearing = canInput && active && model.microphonePrompt == "Hearing you"
        let prompt = canInput ? model.microphonePrompt : (model.privateMode ? "Mic unavailable" : "Waiting for sync")
        HStack(spacing: 10) {
            Button(action: toggle) {
                HStack(spacing: 10) {
                    Image(systemName: active ? "mic.fill" : "mic")
                        .font(.title3.weight(.medium)).frame(width: 44, height: 44)
                        .foregroundStyle(ready || hearing ? AmosTheme.background : AmosTheme.mint)
                        .background(ready || hearing ? AmosTheme.mint : AmosTheme.mint.opacity(0.12), in: Circle())
                    if !active && prompt == "Tap to speak" {
                        Text(prompt).font(.headline).foregroundStyle(AmosTheme.mint)
                            .accessibilityIdentifier("conversationVoiceStatus")
                    }
                }.contentShape(Rectangle())
            }
            .accessibilityLabel(active ? "Pause microphone" : "Start voice conversation")
            .accessibilityIdentifier("conversationMicrophone")
            .disabled(!active && (model.starting || model.microphoneStarting || !canInput))
            if active || prompt != "Tap to speak" {
                VStack(alignment: .leading, spacing: 1) {
                    Text(prompt).font(.headline).foregroundStyle(ready || hearing ? AmosTheme.mint : .white)
                        .accessibilityIdentifier("conversationVoiceStatus")
                    if model.speaking, let source = model.speechSource {
                        Text(source).font(.caption).foregroundStyle(.secondary)
                    } else if ready || hearing {
                        Text("Sends when you pause").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if (ready || hearing) && !reduceMotion {
                HStack(spacing: 3) {
                    ForEach(0..<5) { index in
                        Capsule().fill(AmosTheme.mint).frame(width: 3, height: 4 + (24 - Double(abs(index - 2)) * 8) * sqrt(max(0, model.level)))
                    }
                }.frame(height: 30).animation(.easeOut(duration: 0.12), value: model.level).accessibilityHidden(true)
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: ready) { !$0 && $1 }
        .onChange(of: ready) { _, available in
            if available && UIAccessibility.isVoiceOverRunning {
                UIAccessibility.post(notification: .announcement, argument: "Speak now. Pause to send.")
            }
        }
    }
}

struct ConversationAnswer: View {
    let text: String
    var interrupted = false
    var streaming = false
    var body: some View {
        if streaming && text.isEmpty {
            ProgressView("Answering…").font(.subheadline)
        } else {
            Text(ConversationReplyText.formatted(text, interrupted: interrupted))
                .font(.body).lineSpacing(4).foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }
}

struct ConversationShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
struct ConversationDisplayView: View {
    let card: PresentationCard
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Group {
                if card.block == .html { SandboxedHTMLView(html: card.text) }
                else { ScrollView { Text(.init(card.text)).textSelection(.enabled).padding(24).frame(maxWidth: .infinity, alignment: .leading) } }
            }.navigationTitle(card.title).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }.preferredColorScheme(.dark)
    }
}

private struct ConversationVoiceMenu: View {
    @Bindable var model: ConversationModel
    @AppStorage(CompanionVoice.storageKey) private var voice = CompanionVoice.amos.rawValue
    @AppStorage(SpeechPace.storageKey) private var pace: Double?

    var body: some View {
        Menu {
            Toggle("Spoken replies", isOn: Binding(get: { model.speak }, set: { model.setVoice($0) }))
            if !model.privateMode {
                Picker("Voice for next reply", selection: $voice) {
                    ForEach(CompanionVoice.allCases) { Text($0.label).tag($0.rawValue) }
                }
            }
            Picker("Speaking speed", selection: Binding(get: { pace ?? 1 }, set: { pace = $0 })) {
                Text("Natural · 1×").tag(1.0)
                Text("Brisk · 1.15×").tag(1.15)
                Text("Fast · 1.3×").tag(1.3)
                if let pace, ![1, 1.15, 1.3].contains(pace) {
                    Text(String(format: "Custom · %.2f×", pace)).tag(pace)
                }
            }
        } label: {
            Image(systemName: model.speak ? "speaker.wave.2" : "speaker.slash")
                .font(.title3).frame(width: 44, height: 44)
        }
        .accessibilityLabel("Voice settings")
        .accessibilityValue(model.speak ? "Spoken replies on" : "Spoken replies off")
        .accessibilityIdentifier("conversationVoiceSettings")
    }
}
