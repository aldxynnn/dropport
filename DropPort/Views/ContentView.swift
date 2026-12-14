import Foundation
import PhotosUI
import QuickLook
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

private enum WorkspaceTab: String, CaseIterable, Identifiable {
    case files = "Files"
    case clipboard = "Clipboard"
    case history = "History"

    var id: String { rawValue }
}

struct ContentView: View {
    let controller: PortalController

    @State private var activeTab: WorkspaceTab = .files
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var isShowingFileImporter = false
    @State private var isShowingSecuritySheet = false
    @State private var previewFileURL: URL?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    PortalBeaconCard(controller: controller)

                    quickActionStrip

                    if !controller.activeTransfers.isEmpty {
                        ActiveTransfersSection(transfers: controller.activeTransfers)
                    }

                    Picker("Workspace", selection: $activeTab) {
                        Text(filesTabLabel).tag(WorkspaceTab.files)
                        Text(clipboardTabLabel).tag(WorkspaceTab.clipboard)
                        Text("History").tag(WorkspaceTab.history)
                    }
                    .pickerStyle(.segmented)

                    switch activeTab {
                    case .files:
                        filesWorkspace
                    case .clipboard:
                        ClipboardWorkspaceView(controller: controller)
                    case .history:
                        HistoryWorkspaceView(controller: controller)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 32)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("DropPort")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        isShowingSecuritySheet = true
                    } label: {
                        Image(systemName: "lock.shield")
                            .font(.body.weight(.medium))
                    }
                    .accessibilityLabel("Local security details")
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        controller.refreshNetworkSummary()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.body.weight(.medium))
                    }
                    .accessibilityLabel("Refresh local Wi-Fi address")
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let notice = controller.bannerNotice {
                BannerToastView(notice: notice) {
                    controller.dismissBanner()
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.85), value: controller.bannerNotice?.id)
        .sensoryFeedback(.success, trigger: controller.hapticPortalLiveCount)
        .sensoryFeedback(.impact(weight: .medium, intensity: 0.75), trigger: controller.hapticPeerConnectedCount)
        .sensoryFeedback(.success, trigger: controller.hapticTransferCompleteCount)
        .sensoryFeedback(.selection, trigger: controller.hapticClipboardReceivedCount)
        .onChange(of: selectedPhotoItems) { _, newItems in
            guard !newItems.isEmpty else { return }
            let picked = newItems
            selectedPhotoItems = []
            Task {
                await controller.importPhotosPickerItems(picked)
            }
        }
        .fileImporter(
            isPresented: $isShowingFileImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                Task {
                    await controller.importFileURLs(urls)
                }
            case .failure(let error):
                // Ignore user cancellation errors gracefully.
                if (error as NSError).code != NSUserCancelledError {
                    controller.refreshNetworkSummary()
                }
            }
        }
        .quickLookPreview($previewFileURL)
        .sheet(isPresented: $isShowingSecuritySheet) {
            LocalSecurityInfoSheet()
                .presentationDetents([.medium, .large])
        }
    }

    // MARK: - Quick Actions

    private var quickActionStrip: some View {
        let isImportingMedia = controller.isImportingMedia
        return HStack(spacing: 10) {
            PhotosPicker(
                selection: $selectedPhotoItems,
                maxSelectionCount: 25,
                matching: .any(of: [.images, .videos])
            ) {
                QuickActionTile(
                    title: "Photos",
                    systemImage: "photo.on.rectangle.angled",
                    isBusy: isImportingMedia
                )
            }
            .buttonStyle(.plain)

            Button {
                isShowingFileImporter = true
            } label: {
                QuickActionTile(
                    title: "Files",
                    systemImage: "folder",
                    isBusy: false
                )
            }
            .buttonStyle(.plain)

            Button {
                controller.pasteFromSystemClipboard()
                activeTab = .clipboard
            } label: {
                QuickActionTile(
                    title: "Paste Text",
                    systemImage: "doc.on.clipboard",
                    isBusy: false
                )
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Files Workspace

    private var filesWorkspace: some View {
        VStack(spacing: 14) {
            // Outbound: Sharing from iPhone
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Sharing from iPhone", systemImage: "arrow.up.circle")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    if controller.sharedFiles.count >= 2 {
                        Text("ZIP Ready")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                Capsule()
                                    .fill(Color.accentColor.opacity(0.12))
                            )
                    }
                    if !controller.sharedFiles.isEmpty {
                        Button("Clear") {
                            controller.clearSharedFiles()
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    }
                }

                if controller.sharedFiles.isEmpty {
                    Text("Pick photos, videos, or files above — or use \"Share to DropPort\" from any iOS app.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 6)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(controller.sharedFiles.enumerated()), id: \.element.id) { idx, item in
                            SharedFileRow(item: item) {
                                controller.removeSharedFile(item)
                            }
                            if idx < controller.sharedFiles.count - 1 {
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

            // Inbound: Received from Browser
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Received from Browser", systemImage: "arrow.down.circle")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    if !controller.receivedFiles.isEmpty {
                        Text("\(controller.receivedFiles.count)")
                            .font(.system(.caption, design: .monospaced).weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(
                                Capsule()
                                    .fill(Color(uiColor: .tertiarySystemGroupedBackground))
                            )
                    }
                }

                if controller.receivedFiles.isEmpty {
                    Text("Files dropped in the browser stream straight to Files → On My iPhone → DropPort.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 6)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(controller.receivedFiles.enumerated()), id: \.element.id) { idx, item in
                            ReceivedFileRow(
                                item: item,
                                onPreview: {
                                    previewFileURL = item.fileURL
                                },
                                onSaveToPhotos: {
                                    Task {
                                        await controller.saveReceivedFileToPhotos(item)
                                    }
                                },
                                onDelete: {
                                    controller.deleteReceivedFile(item)
                                }
                            )
                            if idx < controller.receivedFiles.count - 1 {
                                Divider()
                                    .padding(.leading, 50)
                            }
                        }
                    }

                    Text("Also accessible anytime in the Files app under On My iPhone → DropPort.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .padding(.top, 4)
                }
            }
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
            )
        }
    }

    private var filesTabLabel: String {
        let total = controller.sharedFiles.count + controller.receivedFiles.count
        return total > 0 ? "Files (\(total))" : "Files"
    }

    private var clipboardTabLabel: String {
        let count = controller.clipboardEntries.count
        return count > 0 ? "Clipboard (\(count))" : "Clipboard"
    }
}

private struct QuickActionTile: View {
    let title: String
    let systemImage: String
    let isBusy: Bool

    var body: some View {
        VStack(spacing: 7) {
            if isBusy {
                ProgressView()
                    .frame(height: 22)
            } else {
                Image(systemName: systemImage)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(height: 22)
            }
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 13)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color(uiColor: .separator).opacity(0.30), lineWidth: 0.75)
        )
    }
}

private struct BannerToastView: View {
    let notice: BannerNotice
    let onDismiss: () -> Void

    private var iconName: String {
        switch notice.tone {
        case .info: return "info.circle.fill"
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }

    private var iconColor: Color {
        switch notice.tone {
        case .info: return .accentColor
        case .success: return .green
        case .warning: return .orange
        case .error: return .red
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: iconName)
                .foregroundStyle(iconColor)
            Text(notice.message)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(.regularMaterial)
                .shadow(color: .black.opacity(0.12), radius: 14, y: 6)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color(uiColor: .separator).opacity(0.35), lineWidth: 0.75)
        )
        .onTapGesture(perform: onDismiss)
    }
}

private struct LocalSecurityInfoSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    SecurityFeatureRow(
                        icon: "wifi",
                        title: "100% Local Wi-Fi",
                        detail: "Files and clipboard text move directly between your iPhone and the browser. Zero cloud servers, accounts, or analytics."
                    )
                    SecurityFeatureRow(
                        icon: "key.fill",
                        title: "Per-Session Token & PIN",
                        detail: "Every portal session generates a fresh 256-bit QR token and 6-digit PIN. Rotating access immediately signs out existing browsers."
                    )
                    SecurityFeatureRow(
                        icon: "doc.zipper",
                        title: "Streaming Direct to Disk & ZIP",
                        detail: "Large videos and multi-file ZIP archives stream in small chunks with TCP backpressure — keeping memory flat."
                    )
                    SecurityFeatureRow(
                        icon: "square.and.arrow.up.on.square",
                        title: "iOS Share Sheet & Live Activity",
                        detail: "Share photos, PDFs, or links straight from any iOS app and monitor live transfer speeds from Dynamic Island or Lock Screen."
                    )
                    SecurityFeatureRow(
                        icon: "folder.fill",
                        title: "Saved in Files App & Local History",
                        detail: "Received items live in On My iPhone → DropPort → DropPort Received, and transfer history is stored strictly on-device."
                    )
                }
            }
            .navigationTitle("Privacy & Security")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

private struct SecurityFeatureRow: View {
    let icon: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.accentColor.opacity(0.12))
                )
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

#Preview {
    let controller = PortalController(historyStore: TransferHistoryStore(inMemory: true))
    return ContentView(controller: controller)
        .modelContainer(controller.historyStore.container)
}
