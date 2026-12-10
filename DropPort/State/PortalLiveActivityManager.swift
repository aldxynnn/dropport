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
    private var currentActivity: Activity<DropPortActivityAttributes>?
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

        if currentActivity == nil {
            // End any orphaned activities left over from a prior terminated launch.
            for stale in Activity<DropPortActivityAttributes>.activities {
                Task {
                    await stale.end(nil, dismissalPolicy: .immediate)
                }
            }

            let attributes = DropPortActivityAttributes(deviceName: deviceName)
            let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(600))
            do {
                currentActivity = try Activity.request(
                    attributes: attributes,
                    content: content,
                    pushType: nil
                )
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

        guard let activity = currentActivity else { return }
        lastUpdateDate = now
        lastPhase = state.phase
        lastPIN = state.formattedPIN
        lastAddress = state.localAddress

        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(600))
        Task {
            await activity.update(content)
        }
        #endif
    }

    func endAll() {
        #if canImport(ActivityKit)
        let active = currentActivity
        currentActivity = nil
        lastPhase = nil
        lastPIN = nil
        lastAddress = nil
        lastUpdateDate = .distantPast

        let allActivities = Activity<DropPortActivityAttributes>.activities
        Task {
            if let active {
                await active.end(nil, dismissalPolicy: .immediate)
            }
            for item in allActivities where item.id != active?.id {
                await item.end(nil, dismissalPolicy: .immediate)
            }
        }
        #endif
    }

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
