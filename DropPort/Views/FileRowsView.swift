import SwiftUI
import UIKit

struct ActiveTransfersSection: View {
    let transfers: [ActiveTransfer]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Live Transfers")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                Spacer()
            }
            .padding(.horizontal, 4)

            VStack(spacing: 8) {
                ForEach(transfers) { transfer in
                    ActiveTransferRow(transfer: transfer)
                }
            }
        }
    }
}

private struct ActiveTransferRow: View {
    let transfer: ActiveTransfer

    private var iconName: String {
        switch transfer.status {
        case .completed:
            return "checkmark.circle.fill"
        case .failed, .cancelled:
            return "exclamationmark.circle.fill"
        case .active:
            return transfer.direction == .toBrowser
                ? "arrow.up.circle.fill"
                : "arrow.down.circle.fill"
        }
    }

    private var tintColor: Color {
        switch transfer.status {
        case .completed:
            return .green
        case .failed, .cancelled:
            return .orange
        case .active:
            return transfer.direction == .toBrowser ? .accentColor : .green
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: iconName)
                    .font(.title3)
                    .foregroundStyle(tintColor)

                VStack(alignment: .leading, spacing: 2) {
                    Text(transfer.filename)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Text(statusSubtitle)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Text("\(Int(transfer.progress * 100))%")
                    .font(.system(.caption, design: .monospaced).weight(.semibold))
                    .foregroundStyle(tintColor)
            }

            ProgressView(value: transfer.progress)
                .tint(tintColor)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(tintColor.opacity(0.22), lineWidth: 1)
        )
    }

    private var statusSubtitle: String {
        switch transfer.status {
        case .active:
            let directionLabel = transfer.direction == .toBrowser ? "Sending" : "Receiving"
            return "\(directionLabel) · \(transfer.formattedProgressDetail)"
        case .completed:
            return "Completed · \(DropPortFormatters.byteCount(transfer.totalBytes))"
        case .cancelled:
            return "Cancelled"
        case .failed:
            return "Transfer failed"
        }
    }
}

struct SharedFileRow: View {
    let item: SharedFileItem
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: item.symbolName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 38, height: 38)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.accentColor.opacity(0.10))
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(item.displayName)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(item.formattedSize)
                    if item.downloadCount > 0 {
                        Text("·")
                        Text(item.downloadCount == 1 ? "1 download" : "\(item.downloadCount) downloads")
                            .foregroundStyle(.green)
                    }
                }
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 4)

            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .font(.body)
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(item.displayName)")
        }
        .padding(.vertical, 6)
    }
}

struct ReceivedFileRow: View {
    let item: ReceivedFileItem
    let onPreview: () -> Void
    let onSaveToPhotos: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onPreview) {
                HStack(spacing: 12) {
                    Image(systemName: item.symbolName)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.green)
                        .frame(width: 38, height: 38)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.green.opacity(0.12))
                        )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.displayName)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            Text(item.formattedSize)
                            Text("·")
                            Text(item.receivedAt, style: .relative)
                        }
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            HStack(spacing: 6) {
                if item.canSaveToPhotos {
                    Button(action: onSaveToPhotos) {
                        Image(systemName: item.savedToPhotos ? "checkmark.circle.fill" : "square.and.arrow.down")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(item.savedToPhotos ? .green : Color.accentColor)
                            .frame(width: 32, height: 32)
                            .background(
                                Circle()
                                    .fill(Color(uiColor: .tertiarySystemGroupedBackground))
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(item.savedToPhotos)
                    .accessibilityLabel("Save \(item.displayName) to Photos")
                }

                ShareLink(item: item.fileURL) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 32, height: 32)
                        .background(
                            Circle()
                                .fill(Color(uiColor: .tertiarySystemGroupedBackground))
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Share \(item.displayName)")

                Menu {
                    Button("Preview", systemImage: "eye", action: onPreview)
                    if item.canSaveToPhotos && !item.savedToPhotos {
                        Button("Save to Photos", systemImage: "photo.badge.arrow.down", action: onSaveToPhotos)
                    }
                    Button("Delete File", systemImage: "trash", role: .destructive, action: onDelete)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 32)
                }
                .accessibilityLabel("More actions for \(item.displayName)")
            }
        }
        .padding(.vertical, 6)
    }
}
