import SwiftUI
import WidgetKit
import ActivityKit

struct CompanionWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CompanionActivityAttributes.self) { context in
            HStack(spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("AMOS").font(.caption.monospaced().weight(.semibold)).tracking(3).foregroundStyle(.secondary)
                    Text(context.state.safeWord).font(.title2.weight(.medium))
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
                DynamicIslandExpandedRegion(.center) { Text(context.state.safeWord).font(.headline) }
                DynamicIslandExpandedRegion(.bottom) {
                    if context.state.word != "Paused" { Button("Pause",intent:PauseMeetingIntent()).buttonStyle(.bordered) }
                }
            } compactLeading: { Image(systemName: "waveform") }
              compactTrailing: { Image(systemName: context.state.word == "Paused" ? "pause.fill" : "mic.fill") }
              minimal: { Image(systemName: "waveform") }
        }
    }
}

struct CompanionOutcomeWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for:CompanionOutcomeAttributes.self) { context in
            HStack {
                Text("AMOS").font(.caption.monospaced())
                Spacer()
                Text(context.state.safeWord).font(.headline)
            }.padding(20).activityBackgroundTint(.black).activitySystemActionForegroundColor(.white)
                .widgetURL(URL(string:"amos-companion://workers"))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.center) { Text(context.state.safeWord) }
                DynamicIslandExpandedRegion(.bottom) { Text("Open AMOS to review").font(.caption) }
            } compactLeading: { Text("AMOS").font(.caption2) }
              compactTrailing: { Image(systemName:context.state.safeWord == "Done" ? "checkmark" : "exclamationmark") }
              minimal: { Image(systemName:"bubble.left") }
              .widgetURL(URL(string:"amos-companion://workers"))
        }
    }
}

@main struct CompanionWidgets: WidgetBundle {
    var body: some Widget { CompanionWidget(); CompanionOutcomeWidget() }
}
