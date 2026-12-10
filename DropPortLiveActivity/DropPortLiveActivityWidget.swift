import ActivityKit
import Foundation
import SwiftUI
import WidgetKit

struct DropPortLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DropPortActivityAttributes.self) { context in
            LockScreenLiveActivityView(
                attributes: context.attributes,
                state: context.state
            )
            .activityBackgroundTint(Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.92))
            .activitySystemActionForegroundColor(.white)
            .widgetURL(URL(string: "dropport://open"))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 7) {
                        Image(systemName: DropPortLiveActivityFormatter.directionSymbol(for: context.state))
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(accentColor(for: context.state))
                        Text(DropPortLiveActivityFormatter.statusHeadline(for: context.state))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                    .padding(.leading, 4)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.phase == .transferring {
                        let speed = DropPortLiveActivityFormatter.speedLabel(bytesPerSecond: context.state.bytesPerSecond)
                        Text(speed.isEmpty ? "\(DropPortLiveActivityFormatter.progressPercentage(for: context.state.transferProgress))%" : speed)
                            .font(.system(.caption, design: .monospaced).weight(.bold))
                            .foregroundStyle(accentColor(for: context.state))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                Capsule()
                                    .fill(accentColor(for: context.state).opacity(0.18))
                            )
                    } else {
                        Text(context.state.formattedPIN)
                            .font(.system(.subheadline, design: .monospaced).weight(.bold))
                            .foregroundStyle(Self.brandBlue)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                Capsule()
                                    .fill(Self.brandBlue.opacity(0.18))
                            )
                    }
                }

                DynamicIslandExpandedRegion(.bottom) {
                    expandedBottomContent(state: context.state)
                        .padding(.horizontal, 4)
                        .padding(.top, 4)
                }
            } compactLeading: {
                Image(systemName: DropPortLiveActivityFormatter.directionSymbol(for: context.state))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(accentColor(for: context.state))
            } compactTrailing: {
                Text(DropPortLiveActivityFormatter.compactTrailingLabel(for: context.state))
                    .font(.system(.caption2, design: .monospaced).weight(.bold))
                    .foregroundStyle(accentColor(for: context.state))
            } minimal: {
                if context.state.phase == .transferring {
                    Gauge(value: context.state.transferProgress) {
                        EmptyView()
                    }
                    .gaugeStyle(.accessoryCircularCapacity)
                    .tint(accentColor(for: context.state))
                } else {
                    Image(systemName: "dot.radiowaves.up.forward")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(accentColor(for: context.state))
                }
            }
            .widgetURL(URL(string: "dropport://open"))
            .keylineTint(accentColor(for: context.state))
        }
    }

    // MARK: - Expanded Dynamic Island Bottom

    @ViewBuilder
    private func expandedBottomContent(state: DropPortActivityAttributes.ContentState) -> some View {
        if state.phase == .transferring, let filename = state.activeTransferFilename {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(DropPortLiveActivityFormatter.truncatedFilename(filename, maxLength: 26))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Spacer()
                    Text("\(DropPortLiveActivityFormatter.progressPercentage(for: state.transferProgress))%")
                        .font(.system(.caption, design: .monospaced).weight(.bold))
                        .foregroundStyle(accentColor(for: state))
                }

                ProgressView(value: state.transferProgress)
                    .tint(accentColor(for: state))

                HStack {
                    Text(DropPortLiveActivityFormatter.byteSummary(completed: state.completedBytes, total: state.totalBytes))
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.68))
                    Spacer()
                    if let peer = state.peerLabel, !peer.isEmpty {
                        Text(peer)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                    }
                }
            }
        } else {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.localAddress)
                        .font(.system(.caption, design: .monospaced).weight(.medium))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                    Text(DropPortLiveActivityFormatter.queueSummary(
                        sharedCount: state.sharedFileCount,
                        receivedCount: state.receivedFileCount
                    ))
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.62))
                }

                Spacer()

                if state.peerConnected {
                    Label("Connected", systemImage: "checkmark.circle.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Self.transferGreen)
                } else {
                    Text("PIN Ready")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
        }
    }

    // MARK: - Palette

    private static let brandBlue = Color(red: 0.231, green: 0.545, blue: 1.0)
    private static let transferGreen = Color(red: 0.204, green: 0.827, blue: 0.522)

    private func accentColor(for state: DropPortActivityAttributes.ContentState) -> Color {
        switch state.phase {
        case .transferring:
            return state.activeTransferDirection == .receiving ? Self.transferGreen : Self.brandBlue
        case .completed, .peerConnected:
            return Self.transferGreen
        case .live:
            return Self.brandBlue
        }
    }
}

// MARK: - Lock Screen / StandBy Live Activity View (All iOS 18+ Devices including Notch iPhones)

private struct LockScreenLiveActivityView: View {
    let attributes: DropPortActivityAttributes
    let state: DropPortActivityAttributes.ContentState

    private static let brandBlue = Color(red: 0.231, green: 0.545, blue: 1.0)
    private static let transferGreen = Color(red: 0.204, green: 0.827, blue: 0.522)

    private var accent: Color {
        switch state.phase {
        case .transferring:
            return state.activeTransferDirection == .receiving ? Self.transferGreen : Self.brandBlue
        case .completed, .peerConnected:
            return Self.transferGreen
        case .live:
            return Self.brandBlue
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Top Status Row
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(accent.opacity(0.20))
                        .frame(width: 34, height: 34)
                    Image(systemName: DropPortLiveActivityFormatter.directionSymbol(for: state))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(accent)
                }

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(DropPortLiveActivityFormatter.statusHeadline(for: state))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                        if state.peerConnected && state.phase != .peerConnected {
                            Circle()
                                .fill(Self.transferGreen)
                                .frame(width: 6, height: 6)
                        }
                    }
                    Text("DropPort · \(attributes.deviceName)")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.62))
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                trailingPill
            }

            // Bottom Detail Row
            if state.phase == .transferring, let filename = state.activeTransferFilename {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(DropPortLiveActivityFormatter.truncatedFilename(filename, maxLength: 32))
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Spacer()
                        Text("\(DropPortLiveActivityFormatter.progressPercentage(for: state.transferProgress))%")
                            .font(.system(.footnote, design: .monospaced).weight(.bold))
                            .foregroundStyle(accent)
                    }

                    ProgressView(value: state.transferProgress)
                        .tint(accent)

                    HStack {
                        Text(DropPortLiveActivityFormatter.byteSummary(
                            completed: state.completedBytes,
                            total: state.totalBytes
                        ))
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.68))
                        Spacer()
                        Text(state.localAddress)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                    }
                }
            } else {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("LOCAL PORTAL")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.48))
                        Text(state.localAddress)
                            .font(.system(.caption, design: .monospaced).weight(.medium))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: 2) {
                        Text(state.peerConnected ? "PEER CONNECTED" : "QUEUE")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(state.peerConnected ? Self.transferGreen : .white.opacity(0.48))
                        Text(DropPortLiveActivityFormatter.queueSummary(
                            sharedCount: state.sharedFileCount,
                            receivedCount: state.receivedFileCount
                        ))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.white.opacity(0.75))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(.white.opacity(0.08))
                )
            }
        }
        .padding(16)
    }

    @ViewBuilder
    private var trailingPill: some View {
        if state.phase == .transferring {
            let speed = DropPortLiveActivityFormatter.speedLabel(bytesPerSecond: state.bytesPerSecond)
            if !speed.isEmpty {
                Text(speed)
                    .font(.system(.caption, design: .monospaced).weight(.bold))
                    .foregroundStyle(accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        Capsule()
                            .fill(accent.opacity(0.18))
                    )
            }
        } else {
            HStack(spacing: 5) {
                Text("PIN")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white.opacity(0.6))
                Text(state.formattedPIN)
                    .font(.system(.subheadline, design: .monospaced).weight(.bold))
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(Self.brandBlue.opacity(0.28))
            )
        }
    }
}
