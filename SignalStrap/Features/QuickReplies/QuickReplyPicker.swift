import SwiftUI

/// A grid of the wearer's customizable common responses, shown as a sheet from
/// the composer. One tap sends the reply.
struct QuickReplyPicker: View {
    @EnvironmentObject private var quickReplies: QuickRepliesStore
    @Environment(\.dismiss) private var dismiss
    var onSelect: (String) -> Void

    private let columns = [GridItem(.adaptive(minimum: 70), spacing: 6)]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 6) {
                    ForEach(quickReplies.replies, id: \.self) { reply in
                        Button {
                            onSelect(reply)
                        } label: {
                            Text(reply)
                                .font(.footnote)
                                .lineLimit(2)
                                .minimumScaleFactor(0.7)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .padding(.horizontal, 4)
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(.horizontal, 4)

                NavigationLink {
                    QuickRepliesSettingsView()
                } label: {
                    Label("Edit responses", systemImage: "pencil")
                        .font(.caption)
                }
                .padding(.top, 8)
            }
            .navigationTitle("Quick Reply")
        }
    }
}
