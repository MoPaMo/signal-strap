import SwiftUI

/// Lets the wearer customize their common responses: add, delete, reorder, or
/// reset to defaults. New entries use dictation/scribble text entry.
struct QuickRepliesSettingsView: View {
    @EnvironmentObject private var quickReplies: QuickRepliesStore
    @State private var newReply = ""

    var body: some View {
        List {
            Section {
                TextField("New response", text: $newReply)
                    .submitLabel(.done)
                    .onSubmit(addReply)
                Button("Add", action: addReply)
                    .disabled(newReply.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            Section("Your responses") {
                ForEach(quickReplies.replies, id: \.self) { reply in
                    Text(reply)
                }
                .onDelete { quickReplies.remove(at: $0) }
            }

            Section {
                Button("Reset to defaults", role: .destructive) {
                    quickReplies.resetToDefaults()
                }
            }
        }
        .navigationTitle("Responses")
    }

    private func addReply() {
        quickReplies.add(newReply)
        newReply = ""
    }
}
