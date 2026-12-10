import Foundation
#if canImport(ActivityKit)
import ActivityKit
#endif

// MARK: - Live Activity Attributes & Content State

#if canImport(ActivityKit)
nonisolated struct DropPortActivityAttributes: ActivityAttributes, Sendable {
    nonisolated enum PortalPhase: String, Codable, Hashable, Sendable {
        case live
        case peerConnected
        case transferring
        case completed
    }

    nonisolated enum TransferDirectionKind: String, Codable, Hashable, Sendable {
        case none
        case sending
        case receiving
    }

    nonisolated struct ContentState: Codable, Hashable, Sendable {
        let phase: PortalPhase
        let localAddress: String
        let formattedPIN: String
        let peerConnected: Bool
        let peerLabel: String?
        let sharedFileCount: Int
        let receivedFileCount: Int
        let activeTransferFilename: String?
        let activeTransferDirection: TransferDirectionKind
        let transferProgress: Double
        let bytesPerSecond: Double
        let completedBytes: Int64
        let totalBytes: Int64

        init(
            phase: PortalPhase,
            localAddress: String,
            formattedPIN: String,
            peerConnected: Bool = false,
            peerLabel: String? = nil,
            sharedFileCount: Int = 0,
            receivedFileCount: Int = 0,
            activeTransferFilename: String? = nil,
            activeTransferDirection: TransferDirectionKind = .none,
            transferProgress: Double = 0,
            bytesPerSecond: Double = 0,
            completedBytes: Int64 = 0,
            totalBytes: Int64 = 0
        ) {
            self.phase = phase
            self.localAddress = localAddress
            self.formattedPIN = formattedPIN
            self.peerConnected = peerConnected
            self.peerLabel = peerLabel
            self.sharedFileCount = max(0, sharedFileCount)
            self.receivedFileCount = max(0, receivedFileCount)
            self.activeTransferFilename = activeTransferFilename
            self.activeTransferDirection = activeTransferDirection
            self.transferProgress = min(max(transferProgress, 0), 1)
            self.bytesPerSecond = bytesPerSecond.isFinite ? max(0, bytesPerSecond) : 0
            self.completedBytes = max(0, completedBytes)
            self.totalBytes = max(0, totalBytes)
        }
    }

    let deviceName: String
    let sessionStartedAt: Date

    init(deviceName: String, sessionStartedAt: Date = Date()) {
        self.deviceName = deviceName
        self.sessionStartedAt = sessionStartedAt
    }
}
#endif

// MARK: - Pure Formatting Helpers (Shared & Unit-Tested)

nonisolated enum DropPortLiveActivityFormatter {
    /// Strips `http://` or `https://` for clean display inside compact Live Activity & Dynamic Island slots.
    static func compactHostLabel(from baseURL: String?) -> String {
        guard let baseURL else { return "Local Wi-Fi" }
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Local Wi-Fi" }
        if trimmed.lowercased().hasPrefix("http://") {
            return String(trimmed.dropFirst("http://".count))
        }
        if trimmed.lowercased().hasPrefix("https://") {
            return String(trimmed.dropFirst("https://".count))
        }
        return trimmed
    }

    /// Formats transfer speed cleanly for Live Activity pills (`42.5 MB/s`, `820 KB/s`, or empty when idle).
    static func speedLabel(bytesPerSecond: Double) -> String {
        guard bytesPerSecond.isFinite, bytesPerSecond > 1 else { return "" }
        let kb = bytesPerSecond / 1_000.0
        if kb < 1_000.0 {
            return String(format: "%.0f KB/s", kb)
        }
        let mb = bytesPerSecond / 1_000_000.0
        if mb < 100.0 {
            return String(format: "%.1f MB/s", mb)
        }
        return String(format: "%.0f MB/s", mb)
    }

    static func progressPercentage(for progress: Double) -> Int {
        guard progress.isFinite else { return 0 }
        let clamped = min(max(progress, 0.0), 1.0)
        return Int((clamped * 100.0).rounded())
    }

    static func byteSummary(completed: Int64, total: Int64) -> String {
        let done = ByteCountFormatter.string(fromByteCount: max(0, completed), countStyle: .file)
        let all = ByteCountFormatter.string(fromByteCount: max(0, total), countStyle: .file)
        return "\(done) / \(all)"
    }

    /// Truncates long filenames cleanly while preserving the file extension for Dynamic Island layouts.
    static func truncatedFilename(_ filename: String, maxLength: Int = 26) -> String {
        let trimmed = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maxLength, maxLength >= 8 else { return trimmed }

        let nsName = trimmed as NSString
        let ext = nsName.pathExtension
        if !ext.isEmpty && ext.count <= 8 {
            let suffix = "….\(ext)"
            let prefixBudget = max(3, maxLength - suffix.count)
            return String(trimmed.prefix(prefixBudget)) + suffix
        }

        return String(trimmed.prefix(maxLength - 1)) + "…"
    }

    static func queueSummary(sharedCount: Int, receivedCount: Int) -> String {
        let sharedLabel = sharedCount == 1 ? "1 shared" : "\(max(0, sharedCount)) shared"
        let receivedLabel = receivedCount == 1 ? "1 received" : "\(max(0, receivedCount)) received"
        return "\(sharedLabel) · \(receivedLabel)"
    }

    #if canImport(ActivityKit)
    static func statusHeadline(for state: DropPortActivityAttributes.ContentState) -> String {
        switch state.phase {
        case .transferring:
            switch state.activeTransferDirection {
            case .sending:
                return "Sending"
            case .receiving:
                return "Receiving"
            case .none:
                return "Transferring"
            }
        case .completed:
            return "Transfer Complete"
        case .peerConnected:
            return "Browser Active"
        case .live:
            return "Portal Live"
        }
    }

    static func compactTrailingLabel(for state: DropPortActivityAttributes.ContentState) -> String {
        switch state.phase {
        case .transferring:
            return "\(progressPercentage(for: state.transferProgress))%"
        case .completed:
            return "Done"
        case .peerConnected:
            return "Peer"
        case .live:
            return "LIVE"
        }
    }

    static func directionSymbol(for state: DropPortActivityAttributes.ContentState) -> String {
        switch state.phase {
        case .transferring:
            switch state.activeTransferDirection {
            case .sending:
                return "arrow.up.circle.fill"
            case .receiving:
                return "arrow.down.circle.fill"
            case .none:
                return "arrow.up.arrow.down.circle.fill"
            }
        case .completed:
            return "checkmark.circle.fill"
        case .peerConnected:
            return "laptopcomputer.and.iphone"
        case .live:
            return "dot.radiowaves.up.forward"
        }
    }
    #endif
}
