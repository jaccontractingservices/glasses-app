import SwiftUI

/// Approve or deny one thing Claude wants to do. By tap only, never by voice, so
/// nobody nearby can answer for you.
struct PermissionCard: View {
    let request: PermissionRequest
    let waitingCount: Int
    let isSending: Bool
    let onAnswer: (Bool) -> Void
    let onDismiss: () -> Void

    /// Buttons wake up a moment after the card appears, so a double tap on one
    /// request can't approve the next one.
    @State private var ready = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Claude needs your OK", systemImage: "hand.raised.fill")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                if waitingCount > 1 {
                    Text("1 of \(waitingCount)")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.7))
                }
            }

            Text(request.toolName)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.anthropicOrange)

            if !request.details.isEmpty {
                Text(request.details)
                    .font(.subheadline)
                    .foregroundStyle(.white)
                    .lineLimit(4)
            }

            if !request.preview.isEmpty {
                ScrollView {
                    Text(request.preview)
                        .font(.caption.monospaced())
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(maxHeight: 170)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            HStack(spacing: 12) {
                Button { onAnswer(false) } label: {
                    Text("Deny").fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 44)
                }
                .background(Color.red.opacity(0.85), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                Button { onAnswer(true) } label: {
                    Text(isSending ? "Sending…" : "Approve once").fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 44)
                }
                .background(Color.green.opacity(0.75), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .foregroundStyle(.white)
            .buttonStyle(.plain)
            .disabled(!ready || isSending)
            .opacity(ready && !isSending ? 1 : 0.5)

            Button("Already answered on the laptop", action: onDismiss)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.7))
                .frame(maxWidth: .infinity)
        }
        .padding(14)
        .background(Color.black.opacity(0.92), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.anthropicOrange, lineWidth: 1.5)
        )
        .task {
            try? await Task.sleep(for: .milliseconds(900))
            ready = true
        }
    }
}
