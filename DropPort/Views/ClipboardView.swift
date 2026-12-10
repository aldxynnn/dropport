import SwiftUI
import UIKit

struct ClipboardWorkspaceView: View {
    let controller: PortalController

    @State private var draftText = ""
    @FocusState private var isComposerFocused: Bool

    var body: some View {
        VStack(spacing: 14) {
            // Composer Card
            VStack(spacing: 12) {
                TextField(
                    "Type or paste a link or note for nearby browsers...",
                    text: $draftText,
                    axis: .vertical
                )
                .lineLimit(2...5)
                .focused($isComposerFocused)
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color(uiColor: .tertiarySystemGroupedBackground))
                )

                HStack(spacing: 10) {
                    Button {
                        controller.pasteFromSystemClipboard()
                    } label: {
                        Label("Paste Clipboard", systemImage: "doc.on.clipboard")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: 11))
                    .controlSize(.small)

                    Spacer()

                    Button {
                        let text = draftText
                        draftText = ""
                        isComposerFocused = false
                        controller.sendClipboardText(text)
                    } label: {
                        Label("Send", systemImage: "paperplane.fill")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.roundedRectangle(radius: 11))
                    .controlSize(.small)
                    .disabled(draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
            )

            // Live Clipboard Stream
            if controller.clipboardEntries.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "text.bubble")
                        .font(.title2)
                        .foregroundStyle(.tertiary)
                    Text("No Clipboard Drops Yet")
                        .font(.subheadline.weight(.semibold))
                    Text("Paste text from iPhone or send a link from the connected browser to sync instantly.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
                .padding(.horizontal, 20)
                .background(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(Color(uiColor: .secondarySystemGroupedBackground))
                )
            } else {
                VStack(spacing: 10) {
                    ForEach(controller.clipboardEntries) { entry in
                        ClipboardEntryCard(
                            entry: entry,
                            onCopy: {
                                controller.copyToSystemClipboard(entry.text, confirmation: "Copied to iPhone clipboard.")
                            },
                            onDelete: {
                                controller.deleteClipboardEntry(entry)
                            }
                        )
                    }
                }
            }
        }
    }
}

private struct ClipboardEntryCard: View {
    let entry: ClipboardEntry
    let onCopy: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(
                    entry.origin == .iphone ? "iPhone" : "Browser",
                    systemImage: entry.origin == .iphone ? "iphone" : "globe"
                )
                .font(.caption.weight(.semibold))
                .foregroundStyle(entry.origin == .iphone ? Color.accentColor : .secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    Capsule()
                        .fill(
                            entry.origin == .iphone
                                ? Color.accentColor.opacity(0.12)
                                : Color(uiColor: .tertiarySystemGroupedBackground)
                        )
                )

                Spacer()

                Text(entry.createdAt, style: .relative)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }

            Text(entry.text)
                .font(.subheadline)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                Button(action: onCopy) {
                    Label("Copy", systemImage: "doc.on.doc")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)

                if let url = entry.detectedURL {
                    Link(destination: url) {
                        Label("Open Link", systemImage: "safari")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                }

                Spacer()

                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Delete clipboard entry")
            }
        }
        .padding(15)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
        )
    }
}
