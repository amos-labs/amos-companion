import SwiftUI

struct ContinuityMessageView: View {
    let event: ContinuityEvent
    let device: UUID?
    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            HStack {
                Text(event.kind == "user" ? "You" : "AMOS").font(.caption.weight(.semibold)).foregroundStyle(AmosTheme.mint)
                Spacer()
                Text(event.device_id == device ? "This iPhone" : "Linked device").font(.caption2).foregroundStyle(.secondary)
            }
            if event.kind == "assistant" { Text(ConversationReplyText.formatted(event.text ?? "")).textSelection(.enabled) }
            else { Text(event.text ?? "").textSelection(.enabled) }
        }.padding(16).frame(maxWidth:.infinity,alignment:.leading)
            .background(event.kind == "user" ? AmosTheme.surface : .clear,in:RoundedRectangle(cornerRadius:18))
    }
}

struct ContinuityHistoryView: View {
    @Bindable var model: ContinuityModel
    let device: UUID?
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                if !model.ready { Text("Reconnect and sync before searching shared history.") }
                else if query.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { Text("Search this conversation’s shared history.").foregroundStyle(.secondary) }
                else {
                    let results = model.search(query)
                    if results.isEmpty { Text("No matching messages.").foregroundStyle(.secondary) }
                    ForEach(results) { event in
                        ContinuityMessageView(event:event,device:device)
                        if event.supersedes != nil { Text("Includes an amendment to an earlier message.").font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }.searchable(text:$query,prompt:"Search shared history")
                .navigationTitle("Shared history").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

struct ContinuityAmendmentView: View {
    @Bindable var model: ContinuityModel
    let id: UUID
    let device: UUID?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                if let event = model.event(id) { ContinuityMessageView(event:event,device:device).padding() }
                else { Text("This message is no longer available. Sync shared history before opening it.").padding() }
            }.navigationTitle("Earlier message").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
