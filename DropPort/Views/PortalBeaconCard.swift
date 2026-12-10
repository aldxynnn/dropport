import SwiftUI
import UIKit

struct PortalBeaconCard: View {
    let controller: PortalController

    var body: some View {
        VStack(spacing: 18) {
            if controller.isRunning {
                livePortalContent
            } else {
                offlinePortalContent
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color(uiColor: .separator).opacity(0.35), lineWidth: 0.75)
        )
        .animation(.spring(response: 0.36, dampingFraction: 0.86), value: controller.isRunning)
    }

    // MARK: - Offline State

    private var offlinePortalContent: some View {
        VStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(0.08))
                    .frame(width: 84, height: 84)
                Circle()
                    .fill(Color.accentColor.opacity(0.14))
                    .frame(width: 60, height: 60)
                Image(systemName: "dot.radiowaves.up.forward")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
            .padding(.top, 4)

            VStack(spacing: 6) {
                Text("Local Air-Bridge")
                    .font(.title3.weight(.semibold))
                Text("Transfer photos, large videos, and clipboard text with any nearby browser over Wi-Fi.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            networkStatusCapsule

            Button {
                controller.startPortal()
            } label: {
                HStack(spacing: 8) {
                    if controller.lifecycleState == .starting {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.body.weight(.semibold))
                    }
                    Text(controller.lifecycleState == .starting ? "Starting Portal..." : "Start Portal")
                        .font(.body.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.roundedRectangle(radius: 14))
            .controlSize(.large)
            .disabled(controller.lifecycleState == .starting)
        }
    }

    private var networkStatusCapsule: some View {
        let summary = controller.networkSummary
        let dotColor: Color
        let label: String

        if let ip = summary.primaryIPv4 {
            dotColor = .green
            label = "Local Wi-Fi · \(ip)"
        } else if summary.isSimulator {
            dotColor = .accentColor
            label = "Simulator · 127.0.0.1"
        } else {
            dotColor = .orange
            label = "No Wi-Fi detected"
        }

        return HStack(spacing: 7) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
            Text(label)
                .font(.system(.caption, design: .monospaced).weight(.medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(
            Capsule()
                .fill(Color(uiColor: .tertiarySystemGroupedBackground))
        )
    }

    // MARK: - Live State

    private var livePortalContent: some View {
        VStack(spacing: 16) {
            liveStatusHeader

            if let qrImage = controller.qrImage {
                VStack(spacing: 10) {
                    Image(uiImage: qrImage)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 196, height: 196)
                        .padding(14)
                        .background(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(Color.white)
                                .shadow(color: .black.opacity(0.06), radius: 10, y: 4)
                        )
                        .accessibilityLabel("DropPort QR code")

                    Text("Scan to open and connect automatically")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let baseURL = controller.baseURLString {
                VStack(spacing: 10) {
                    HStack(spacing: 10) {
                        // Local URL tile
                        VStack(alignment: .leading, spacing: 4) {
                            Text("LOCAL URL")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                            Text(baseURL)
                                .font(.system(.footnote, design: .monospaced).weight(.medium))
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .textSelection(.enabled)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Color(uiColor: .tertiarySystemGroupedBackground))
                        )
                        .onTapGesture {
                            controller.copyToSystemClipboard(baseURL, confirmation: "Local URL copied.")
                        }

                        // 6-digit PIN tile
                        VStack(alignment: .leading, spacing: 4) {
                            Text("PAIRING PIN")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                            Text(controller.credentials.formattedPIN)
                                .font(.system(.headline, design: .monospaced).weight(.bold))
                                .foregroundStyle(Color.accentColor)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Color.accentColor.opacity(0.10))
                        )
                        .onTapGesture {
                            controller.copyToSystemClipboard(
                                controller.credentials.pin,
                                confirmation: "Pairing PIN copied."
                            )
                        }
                    }

                    // Primary Copy / Rotate Action Row
                    HStack(spacing: 10) {
                        Button {
                            if let qrURL = controller.qrURLString {
                                controller.copyToSystemClipboard(qrURL, confirmation: "Direct session link copied.")
                            }
                        } label: {
                            Label("Copy Direct Link", systemImage: "doc.on.doc")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.roundedRectangle(radius: 12))
                        .controlSize(.regular)

                        Button {
                            controller.rotateSessionAccess()
                        } label: {
                            Label("New PIN", systemImage: "arrow.clockwise")
                                .font(.subheadline.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.roundedRectangle(radius: 12))
                        .controlSize(.regular)
                    }
                }
            }

            #if targetEnvironment(simulator)
            if let localhostURL = controller.simulatorLocalhostURLString,
               let localhostTokenURL = controller.simulatorLocalhostTokenURLString {
                HStack(spacing: 10) {
                    Image(systemName: "laptopcomputer")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Mac Browser (Simulator)")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(localhostURL)
                            .font(.system(.caption, design: .monospaced).weight(.medium))
                    }
                    Spacer()
                    Button("Copy") {
                        controller.copyToSystemClipboard(
                            localhostTokenURL,
                            confirmation: "Simulator localhost link copied."
                        )
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.accentColor.opacity(0.08))
                )
            }
            #endif
        }
    }

    private var liveStatusHeader: some View {
        TimelineView(.periodic(from: .now, by: 6)) { _ in
            HStack(spacing: 10) {
                HStack(spacing: 7) {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 8, height: 8)
                    Text(controller.isPeerRecentlyActive ? "Browser Active" : "Portal Live")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(
                    Capsule()
                        .fill(Color.green.opacity(0.14))
                )

                if controller.totalLiveSpeedBytesPerSecond > 1 {
                    Text(DropPortFormatters.speed(controller.totalLiveSpeedBytesPerSecond))
                        .font(.system(.caption, design: .monospaced).weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(
                            Capsule()
                                .fill(Color.accentColor.opacity(0.12))
                        )
                }

                Spacer()

                Button(role: .destructive) {
                    controller.stopPortal(reason: "Portal stopped.")
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .tint(.red)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
            }
        }
    }
}
