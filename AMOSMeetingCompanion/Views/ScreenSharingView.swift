import SwiftUI

struct ScreenSharingOptions: View {
    @Bindable var model: CompanionModel
    @Environment(\.dismiss) private var dismiss
    @State private var showPresentation = false
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label("TV or projector", systemImage: "tv")
                        .font(.title2.weight(.medium)).padding(.vertical, 8)
                    Text("Connect your screen, then open the presentation. AMOS can show and clear cards while you talk.")
                    Button { showPresentation = true } label: {
                        Label("Open presentation", systemImage: "arrow.up.left.and.arrow.down.right")
                    }.accessibilityIdentifier("openPresentationButton")
                }
                Section("Wireless · AirPlay") {
                    Text("Connect your iPhone and an AirPlay-compatible TV or Apple TV to the same Wi-Fi. Open Control Center → Screen Mirroring, then choose your screen.")
                    Text("For a projector, an Apple TV connected to its HDMI input can receive AirPlay.")
                    Link("Apple’s AirPlay guide", destination: URL(string: "https://support.apple.com/en-us/102661")!)
                }
                Section("Cable · HDMI") {
                    Text("Connect the iPhone to your TV or projector with the appropriate Lightning or USB-C display adapter and an HDMI cable. Select that HDMI input on the screen.")
                }
                Section("What appears") {
                    Text("Text and decision cards are supported now. Ask “Hey AMOS, show that on the screen” or “Clear the screen.”")
                    Text("Charts, images, and files are not available in this version.")
                        .foregroundStyle(.secondary)
                    Text("Screen Mirroring shows your iPhone screen, including its controls. Connect or disconnect it in Control Center. You may want to enable Focus before presenting.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Show on a screen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .fullScreenCover(isPresented: $showPresentation) { PresentationView(model: model) }
        }.tint(AmosTheme.mint).preferredColorScheme(.dark)
    }
}

struct PresentationView: View {
    @Bindable var model: CompanionModel
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ZStack {
            AmosBackdrop()
            VStack(spacing: 24) {
                HStack {
                    AmosWordmark()
                    Spacer()
                    Button("Close") { dismiss() }.buttonStyle(.bordered)
                }
                if let card = model.presentation.card {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            if card.block == .decision {
                                Label("Approval requested", systemImage: "checkmark.shield")
                                    .foregroundStyle(AmosTheme.mint)
                            }
                            Text(card.title).font(.system(size: 34, weight: .semibold))
                            // Plain text keeps backend links and embedded HTML noninteractive.
                            Text(card.text).font(.system(size: 25)).lineSpacing(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if card.block == .decision {
                                Text("Close this view to review the approval in AMOS.")
                                    .font(.footnote).foregroundStyle(AmosTheme.secondary)
                            }
                        }.padding(28)
                            .background(AmosTheme.surface, in: RoundedRectangle(cornerRadius: 24))
                    }
                    .accessibilityIdentifier("presentationCard")
                } else {
                    Spacer()
                    Image(systemName: "rectangle.on.rectangle").font(.system(size: 54, weight: .light))
                        .foregroundStyle(AmosTheme.mint)
                    Text(model.session.connectionLost ? "Reconnecting" : "Ready to present")
                        .font(.largeTitle.weight(.medium))
                    Text(model.session.isOpen ? "Ask AMOS to show something on the screen." : "Close this view and tap Start to begin.")
                        .foregroundStyle(AmosTheme.secondary).multilineTextAlignment(.center)
                    Spacer()
                }
                if model.session.isOpen {
                    Button { model.togglePause() } label: {
                        Label(model.session.locallyPaused ? "Resume microphone" : "Pause microphone",
                              systemImage: model.session.locallyPaused ? "play.fill" : "pause.fill")
                    }.buttonStyle(.bordered)
                        .disabled(model.session.capture == .preparing || model.busy)
                }
            }.padding(24).frame(maxWidth: 1200)
        }
        .preferredColorScheme(.dark).tint(AmosTheme.mint)
    }
}
