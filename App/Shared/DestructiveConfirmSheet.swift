import SwiftUI

/// A confirmation for something that cannot be undone. Return and Esc both cancel; the destructive
/// button has no shortcut, so a stray keypress never confirms it.
struct DestructiveConfirmSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: LocalizedStringKey
    let message: Text
    let confirmTitle: LocalizedStringKey
    let onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            message.foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(confirmTitle, role: .destructive) {
                    dismiss()
                    onConfirm()
                }
                .tint(.red)
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onExitCommand { dismiss() }
    }
}
