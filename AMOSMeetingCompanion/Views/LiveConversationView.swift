import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct LiveConversationView: View {
    @Bindable var parent: CompanionModel
    @Bindable var model: ConversationModel
    @State private var showImporter = false
    @State private var showDisplay = false
    @State private var showShare = false
    @State private var deciding = false
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Button(parent.selectedCompany) { parent.destination = .account }.font(.subheadline)
                    Spacer()
                    Menu {
                        Button("New conversation") { model.newConversation() }
                        Button("Meeting mode") { parent.enterMeeting() }
                        Toggle("Spoken replies", isOn: Binding(get: { model.speak }, set: { model.setVoice($0) }))
                    } label: { Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44) }
                }.padding(.horizontal, 20)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 18) {
                            if model.state.messages.isEmpty {
                                VStack(spacing: 10) {
                                    SessionOrb(word: model.word == "Ready" ? "Start" : model.word, level: model.level)
                                        .frame(height: 180).scaleEffect(0.6)
                                    Text("Talk to AMOS").font(.title2.weight(.medium))
                                    Text("Ask a question, attach a file, or type below.").foregroundStyle(AmosTheme.secondary)
                                }.frame(maxWidth: .infinity).padding(.bottom, 20)
                            }
                            ForEach(model.state.messages) { message in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(message.role == "user" ? "You" : "AMOS").font(.caption.weight(.semibold)).foregroundStyle(AmosTheme.mint)
                                    if message.role == "assistant" {
                                        Text(ConversationReplyText.formatted(message.text.isEmpty ? "…" : message.text,
                                            interrupted: message.status == "interrupted")).textSelection(.enabled)
                                    } else { Text(message.text).textSelection(.enabled) }
                                    if ["not confirmed", "failed", "stopped", "interrupted"].contains(message.status) {
                                        Text(message.status == "interrupted" ? "Reply stopped" : message.status.capitalized).font(.caption).foregroundStyle(.secondary)
                                    }
                                }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(message.role == "user" ? AmosTheme.surface : .clear, in: RoundedRectangle(cornerRadius: 18))
                            }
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
                            Color.clear.frame(height: 1).id("bottom")
                        }.padding(20)
                    }.scrollDismissesKeyboard(.interactively)
                        .onChange(of: model.state.lastServerSeq) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
                        .onChange(of: model.state.messages.count) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
                }
                HStack(spacing: 12) {
                    Button { parent.prepareConversation(); Task { await model.toggleMicrophone() } } label: {
                        Image(systemName: model.microphoneActive ? "mic.fill" : "mic").font(.title2).frame(width: 48, height: 48)
                    }.accessibilityLabel(model.microphoneActive ? "Pause microphone" : "Start voice conversation").disabled(model.starting)
                    VStack(alignment: .leading) {
                        Text(model.word).font(.subheadline.weight(.medium))
                            .foregroundStyle(model.word == "Hearing you" ? AmosTheme.mint : .white)
                            .accessibilityIdentifier("conversationVoiceStatus")
                        if model.speaking, let source = model.speechSource { Text(source).font(.caption).foregroundStyle(AmosTheme.secondary) }
                        else if model.preparingVoice { Text("Your reply is being prepared.").font(.caption).foregroundStyle(AmosTheme.secondary) }
                        if model.speaking || model.preparingVoice || model.state.isBusy { Button("Stop") { model.stopReply() }.font(.footnote) }
                        else if model.session != nil && !model.connected { Button("Reconnect") { Task { await model.connect() } }.font(.footnote) }
                    }
                    Spacer()
                    if model.transferBusy { ProgressView() }
                    Button { showImporter = true } label: { Image(systemName: "paperclip").frame(width: 44, height: 44) }
                        .accessibilityLabel("Attach a file, up to 10 MB").disabled(model.state.isBusy || model.transferBusy)
                }.padding(.horizontal, 20)
                if !model.partial.isEmpty {
                    Text("You: \(model.partial)").font(.subheadline).foregroundStyle(AmosTheme.mint)
                        .lineLimit(2).truncationMode(.head).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 24).padding(.bottom, 6)
                        .accessibilityIdentifier("conversationLiveTranscript")
                }
                HStack(alignment: .bottom, spacing: 12) {
                    TextField("Message AMOS", text: $parent.messageDraft, axis: .vertical).lineLimit(1...5)
                        .padding(14).background(AmosTheme.surface, in: RoundedRectangle(cornerRadius: 18))
                        .accessibilityIdentifier("conversationDraft")
                    Button {
                        if sendingRecognizedSpeech { Task { await model.submitVoiceTurn() }; return }
                        let text = parent.messageDraft
                        parent.prepareConversation()
                        Task { await model.send(text); if model.connected { parent.messageDraft = "" } }
                    } label: { Image(systemName: "arrow.up.circle.fill").font(.system(size: 34)) }
                        .accessibilityLabel(sendingRecognizedSpeech ? "Send what AMOS heard" : "Send message")
                        .disabled((model.state.isBusy && !sendingRecognizedSpeech) || model.starting || model.transferBusy || (!sendingRecognizedSpeech && parent.messageDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) || parent.messageDraft.count > 8000)
                }.padding(.horizontal, 20).padding(.bottom, 12)
                if parent.messageDraft.count > 8000 { Text("Messages can contain up to 8,000 characters.").font(.caption).foregroundStyle(AmosTheme.orange) }
            }.onAppear {
                #if DEBUG
                startupDiagnostic("AMOS Conversation view: busy=\(model.state.isBusy) starting=\(model.starting) connected=\(model.connected)")
                #endif
            }.background(AmosBackdrop()).navigationTitle("Conversation").navigationBarTitleDisplayMode(.inline)
                .fileImporter(isPresented: $showImporter, allowedContentTypes: [.pdf,.image,.plainText,.commaSeparatedText,.html,UTType(filenameExtension: "xls")!,UTType(filenameExtension: "ods")!, UTType(filenameExtension: "docx")!, UTType(filenameExtension: "xlsx")!]) { result in
                    if case .success(let url) = result { Task { await model.attach(url) } }
                }
                .onChange(of: model.presentation.card?.id) { _, id in if id == nil { showDisplay = false } }
                .onChange(of: model.shareURL) { _, url in showShare = url != nil }
                .sheet(isPresented: $showShare) { if let url = model.shareURL { ConversationShareSheet(url: url) } }
                .fullScreenCover(isPresented: $showDisplay) { if let card = model.presentation.card { ConversationDisplayView(card: card) } }
                .alert("AMOS", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
                    Button("OK", role: .cancel) { model.error = nil }
                    Button("Account") { model.error = nil; parent.destination = .account }
                } message: { Text(model.error ?? "") }
        }
    }
    private func decide(_ approve: Bool) {
        deciding = true
        Task { await model.decide(approve); deciding = false }
    }
    private var sendingRecognizedSpeech: Bool {
        parent.messageDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !model.partial.isEmpty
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
