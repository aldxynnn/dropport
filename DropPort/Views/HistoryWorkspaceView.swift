import Foundation
import SwiftData
import SwiftUI
import UIKit

struct HistoryWorkspaceView: View {
    let controller: PortalController

    @Query(sort: \TransferHistoryRecord.timestamp, order: .reverse)
    private var records: [TransferHistoryRecord]

    @State private var isConfirmingClear = false

    private var totalBytesTransferred: Int64 {
        records
            .filter { $0.status == .completed }
            .reduce(0) { $0 + $1.fileSize }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Transfer History", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90")
                        .font(.subheadline.weight(.semibold))
                    if !records.isEmpty {
                        Text("\(records.count) \(records.count == 1 ? "transfer" : "transfers") · \(DropPortFormatters.byteCount(totalBytesTransferred)) moved")
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                if !records.isEmpty {
                    Button("Clear", role: .destructive) {
                        isConfirmingClear = true
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.red)
                }
            }

            if records.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "clock.badge.checkmark")
                        .font(.title2)
                        .foregroundStyle(.tertiary)
                    Text("No Transfer History Yet")
                        .font(.subheadline.weight(.semibold))
                    Text("Completed, cancelled, and failed transfers are logged privately on this iPhone.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
                .padding(.horizontal, 16)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(records.enumerated()), id: \.element.id) { idx, record in
                        TransferHistoryRow(record: record)
                        if idx < records.count - 1 {
                            Divider()
                                .padding(.leading, 50)
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
        )
        .confirmationDialog(
            "Clear all transfer history?",
            isPresented: $isConfirmingClear,
            titleVisibility: .visible
        ) {
            Button("Clear History", role: .destructive) {
                controller.clearTransferHistory()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the local transfer log from DropPort. Your saved files in the Files app will not be deleted.")
        }
    }
}

private struct TransferHistoryRow: View {
    let record: TransferHistoryRecord

    private var directionColor: Color {
        switch record.status {
        case .completed:
            return record.direction == .toBrowser ? .accentColor : .green
        case .cancelled:
            return .orange
        case .failed:
            return .red
        case .active:
            return .accentColor
        }
    }

    private var directionSymbol: String {
        switch record.status {
        case .failed:
            return "exclamationmark.triangle.fill"
        case .cancelled:
            return "xmark.circle.fill"
        case .completed, .active:
            return record.direction == .toBrowser ? "arrow.up.circle.fill" : "arrow.down.circle.fill"
        }
    }

    private var directionLabel: String {
        record.direction == .toBrowser ? "Sent" : "Received"
    }

    private var statusBadgeText: String? {
        switch record.status {
        case .completed:
            return nil
        case .cancelled:
            return "Cancelled"
        case .failed:
            return "Failed"
        case .active:
            return "Active"
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: directionSymbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(directionColor)
                .frame(width: 38, height: 38)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(directionColor.opacity(0.12))
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(record.filename)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)

                HStack(spacing: 5) {
                    Text(directionLabel)
                    Text("·")
                    Text(record.formattedSize)
                    Text("·")
                    Text(record.timestamp, style: .relative)
                }
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 4)

            if let badge = statusBadgeText {
                Text(badge)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(directionColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Capsule()
                            .fill(directionColor.opacity(0.12))
                    )
            } else {
                Image(systemName: "checkmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 7)
    }
}
