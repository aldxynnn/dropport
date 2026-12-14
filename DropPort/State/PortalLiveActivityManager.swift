import Foundation
import os
#if canImport(ActivityKit)
import ActivityKit
#endif

/// Coordinates the iOS Lock Screen & Dynamic Island Live Activity for an active DropPort portal session.
/// Throttles high-frequency transfer progress updates so ActivityKit stays smooth and power-efficient,
/// while flushing phase transitions (start, peer connect, PIN rotation, completion, stop) immediately.
@MainActor
final class PortalLiveActivityManager {
    private let logger = Logger(subsystem: "com.aldxynnn.DropPort", category: "LiveActivity")

    #if canImport(ActivityKit)
    private var currentActivityID: String?
    private var lastUpdateDate: Date = .distantPast
    private var lastPhase: DropPortActivityAttributes.PortalPhase?
    private var lastPIN: String?
    private var lastAddress: String?
    private static let progressThrottleInterval: TimeInterval = 0.35
    #endif

    init() {}

    func startOrUpdate(
        deviceName: String,
        localURL: String?,
        formattedPIN: String,
        peerConnected: Bool,
        peerLabel: String?,
        sharedFileCount: Int,
        receivedFileCount: Int,
        activeTransfer: ActiveTransfer?,
        forceImmediate: Bool = false
    ) {
        #if canImport(ActivityKit)
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            return
        }

        let state = Self.makeContentState(
            localURL: localURL,
            formattedPIN: formattedPIN,
            peerConnected: peerConnected,
            peerLabel: peerLabel,
            sharedFileCount: sharedFileCount,
            receivedFileCount: receivedFileCount,
            activeTransfer: activeTransfer
        )

        if currentActivityID == nil {
            // End any orphaned activities left over from a prior terminated launch.
            let staleIDs = Activity<DropPortActivityAttributes>.activities.map(\.id)
            if !staleIDs.isEmpty {
                Task.detached(priority: .utility) {
                    await Self.endActivities(matching: staleIDs)
                }
            }

            let attributes = DropPortActivityAttributes(deviceName: deviceName)
            let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(600))
            do {
                let activity = try Activity.request(
                    attributes: attributes,
                    content: content,
                    pushType: nil
                )
                currentActivityID = activity.id
                lastUpdateDate = Date()
                lastPhase = state.phase
                lastPIN = state.formattedPIN
                lastAddress = state.localAddress
            } catch {
                logger.debug("Live Activity request unavailable: \(error.localizedDescription, privacy: .public)")
            }
            return
        }

        let now = Date()
        let structuralChange = (state.phase != lastPhase)
            || (state.formattedPIN != lastPIN)
            || (state.localAddress != lastAddress)
        if !forceImmediate && !structuralChange && now.timeIntervalSince(lastUpdateDate) < Self.progressThrottleInterval {
            return
        }

        guard let activityID = currentActivityID else { return }
        lastUpdateDate = now
        lastPhase = state.phase
        lastPIN = state.formattedPIN
        lastAddress = state.localAddress

        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(600))
        Task.detached(priority: .utility) {
            await Self.updateActivity(id: activityID, content: content)
        }
        #endif
    }

    func endAll() {
        #if canImport(ActivityKit)
        let activeID = currentActivityID
        currentActivityID = nil
        lastPhase = nil
        lastPIN = nil
        lastAddress = nil
        lastUpdateDate = .distantPast

        var allIDs = Activity<DropPortActivityAttributes>.activities.map(\.id)
        if let activeID, !allIDs.contains(activeID) {
            allIDs.append(activeID)
        }
        guard !allIDs.isEmpty else { return }

        Task.detached(priority: .utility) {
            await Self.endActivities(matching: allIDs)
        }
        #endif
    }

    #if canImport(ActivityKit)
    private nonisolated static func updateActivity(
        id: String,
        content: ActivityContent<DropPortActivityAttributes.ContentState>
    ) async {
        guard let activity = Activity<DropPortActivityAttributes>.activities.first(where: { $0.id == id }) else {
            return
        }
        await activity.update(content)
    }

    private nonisolated static func endActivities(matching ids: [String]) async {
        for id in ids {
            guard let activity = Activity<DropPortActivityAttributes>.activities.first(where: { $0.id == id }) else {
                continue
            }
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
    #endif

    #if canImport(ActivityKit)
    static func makeContentState(
        localURL: String?,
        formattedPIN: String,
        peerConnected: Bool,
        peerLabel: String?,
        sharedFileCount: Int,
        receivedFileCount: Int,
        activeTransfer: ActiveTransfer?
    ) -> DropPortActivityAttributes.ContentState {
        let compactHost = DropPortLiveActivityFormatter.compactHostLabel(from: localURL)

        let phase: DropPortActivityAttributes.PortalPhase
        let direction: DropPortActivityAttributes.TransferDirectionKind
        if let transfer = activeTransfer {
            direction = transfer.direction == .toBrowser ? .sending : .receiving
            switch transfer.status {
            case .active:
                phase = .transferring
            case .completed:
                phase = .completed
            case .failed, .cancelled:
                phase = peerConnected ? .peerConnected : .live
            }
        } else {
            direction = .none
            phase = peerConnected ? .peerConnected : .live
        }

        return DropPortActivityAttributes.ContentState(
            phase: phase,
            localAddress: compactHost,
            formattedPIN: formattedPIN,
            peerConnected: peerConnected,
            peerLabel: peerLabel,
            sharedFileCount: sharedFileCount,
            receivedFileCount: receivedFileCount,
            activeTransferFilename: activeTransfer?.filename,
            activeTransferDirection: direction,
            transferProgress: activeTransfer?.progress ?? 0,
            bytesPerSecond: activeTransfer?.bytesPerSecond ?? 0,
            completedBytes: activeTransfer?.completedBytes ?? 0,
            totalBytes: activeTransfer?.totalBytes ?? 0
        )
    }
    #endif
}
