import SwiftUI
import WidgetKit
import ActivityKit

@main
struct CompanionWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CompanionActivityAttributes.self) { context in
            HStack(spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("AMOS").font(.caption.monospaced().weight(.semibold)).tracking(3).foregroundStyle(.secondary)
                    if let sentence = context.state.sentence {
                        Text(sentence).font(.headline).lineLimit(2)
                    } else { Text(context.state.word).font(.title2.weight(.medium)) }
                    if let id = context.state.approvalID, let version = context.state.scopeVersion {
                        HStack {
                            Button("Approve", intent: ResolveMeetingApprovalIntent(id: id, version: version, approve: true))
                            Button("Not yet", intent: ResolveMeetingApprovalIntent(id: id, version: version, approve: false))
                        }.buttonStyle(.bordered)
                    }
                }
                Spacer(minLength: 0)
                if context.state.word != "Paused" {
                    Button(intent: PauseMeetingIntent()) { Image(systemName: "pause.fill").padding(8) }
                        .buttonStyle(.bordered).accessibilityLabel("Pause meeting")
                }
            }.foregroundStyle(.white).padding(20)
                .activityBackgroundTint(Color(red: 0.025, green: 0.045, blue: 0.045))
                .activitySystemActionForegroundColor(.white)
                .tint(Color(red: 0.65, green: 0.94, blue: 0.78))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Text("AMOS").font(.caption.monospaced()) }
                DynamicIslandExpandedRegion(.center) { Text(context.state.word).font(.headline) }
                DynamicIslandExpandedRegion(.bottom) {
                    if let sentence = context.state.sentence { Text(sentence).lineLimit(2) }
                    else if context.state.word != "Paused" {
                        Button("Pause", intent: PauseMeetingIntent()).buttonStyle(.bordered)
                    }
                }
            } compactLeading: { Image(systemName: "waveform") }
              compactTrailing: { Image(systemName: context.state.word == "Paused" ? "pause.fill" : "mic.fill") }
              minimal: { Image(systemName: "waveform") }
        }
    }
}
