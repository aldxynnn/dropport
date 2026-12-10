import Foundation
import Network
import Observation
import PhotosUI
import SwiftUI
import UIKit

nonisolated struct BannerNotice: Identifiable, Equatable, Sendable {
    enum Tone: Equatable, Sendable {
        case info
        case success
        case warning
        case error
    }

    let id = UUID()
    let message: String
    let tone: Tone
}

/// Nonisolated wrapper around `NWPathMonitor` so its lifecycle and `deinit` stay cleanly
/// outside `@MainActor` isolation under Swift 6.2 default actor isolation.
nonisolated final class LocalNetworkMonitor: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.dropport.network.monitor", qos: .utility)

    init(onChange: @escaping @Sendable () -> Void) {
        monitor.pathUpdateHandler = { _ in
            onChange()
        }
        monitor.start(queue: queue)
    }

    deinit {
        monitor.cancel()
    }
}

@MainActor
@Observable
final class PortalController {
    // MARK: - Observable State

    private(set) var lifecycleState: PortalLifecycleState = .stopped
    private(set) var networkSummary: NetworkInterfaceSummary
    private(set) var credentials: SessionCredentials
    private(set) var sharedFiles: [SharedFileItem] = []
    private(set) var receivedFiles: [ReceivedFileItem] = []
    private(set) var clipboardEntries: [ClipboardEntry] = []
    private(set) var activeTransfers: [ActiveTransfer] = []
    private(set) var lastPeerActivity: Date?
    private(set) var lastPeerAddress: String?
    private(set) var isImportingMedia = false
    private(set) var bannerNotice: BannerNotice?
    private(set) var qrImage: UIImage?

    // MARK: - Dependencies & Internals

    private let server = LocalHTTPServer()
    private let storage = PortalStorageManager()
    private let authenticator: SessionAuthenticator
    private let portalHTMLData: Data
    private var networkMonitor: LocalNetworkMonitor?

    private var revision: UInt64 = 1
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var backgroundShutdownTask: Task<Void, Never>?
    private var bannerDismissTask: Task<Void, Never>?
    private var completedTransferRemovalTasks: [UUID: Task<Void, Never>] = [:]

    private static let maxClipboardHistory = 50
    private static let idleBackgroundGraceSeconds: UInt64 = 20

    init() {
        let initialCredentials = SessionCredentials.generate()
        self.credentials = initialCredentials
        self.authenticator = SessionAuthenticator(credentials: initialCredentials)
        self.networkSummary = LocalNetworkAddress.currentSummary()
        self.portalHTMLData = WebPortalBundle.loadPortalHTMLData()

        storage.cleanupOrphanedTemporaryFiles()
        self.receivedFiles = storage.loadExistingReceivedFiles()

        self.networkMonitor = LocalNetworkMonitor { [weak self] in
            Task { @MainActor [weak self] in
                self?.refreshNetworkSummary()
            }
        }
    }

    // MARK: - Derived Properties

    var deviceName: String {
        UIDevice.current.name
    }

    var isRunning: Bool {
        lifecycleState.isRunning
    }

    var activePort: UInt16? {
        lifecycleState.port
    }

    var baseURLString: String? {
        guard let port = activePort, let host = networkSummary.effectiveHost else { return nil }
        return "http://\(host):\(port)"
    }

    var qrURLString: String? {
        guard let base = baseURLString else { return nil }
        return "\(base)/?token=\(credentials.token)"
    }

    var simulatorLocalhostURLString: String? {
        guard networkSummary.isSimulator, let port = activePort else { return nil }
        return "http://127.0.0.1:\(port)"
    }

    var simulatorLocalhostTokenURLString: String? {
        guard let base = simulatorLocalhostURLString else { return nil }
        return "\(base)/?token=\(credentials.token)"
    }

    var hasActiveTransfer: Bool {
        activeTransfers.contains { $0.status == .active }
    }

    var isPeerRecentlyActive: Bool {
        guard let lastPeerActivity else { return false }
        return Date().timeIntervalSince(lastPeerActivity) < 12
    }

    var totalLiveSpeedBytesPerSecond: Double {
        activeTransfers
            .filter { $0.status == .active }
            .reduce(0) { $0 + $1.bytesPerSecond }
    }

    // MARK: - Portal Lifecycle

    func togglePortal() {
        if lifecycleState.isRunning || lifecycleState == .starting {
            stopPortal(reason: nil)
        } else {
            startPortal()
        }
    }

    func startPortal() {
        refreshNetworkSummary()

        if !networkSummary.isSimulator && networkSummary.primaryIPv4 == nil {
            showBanner("Connect to Wi-Fi or Personal Hotspot to share on your local network.", tone: .warning)
        }

        // Always start a fresh cryptographic session whenever the portal starts.
        credentials = authenticator.rotateCredentials()
        lastPeerActivity = nil
        lastPeerAddress = nil
        activeTransfers.removeAll()
        UIApplication.shared.isIdleTimerDisabled = true

        let handlers = LocalHTTPServerHandlers(
            authenticator: authenticator,
            portalHTMLData: portalHTMLData,
            stateSnapshot: { [weak self] in
                await MainActor.run {
                    guard let self else {
                        return PortalStateSnapshot(
                            revision: 0,
                            deviceName: "iPhone",
                            sharedFiles: [],
                            receivedFiles: [],
                            clipboard: []
                        )
                    }
                    return PortalStateSnapshot(
                        revision: self.revision,
                        deviceName: self.deviceName,
                        sharedFiles: self.sharedFiles,
                        receivedFiles: self.receivedFiles,
                        clipboard: self.clipboardEntries
                    )
                }
            },
            lookupSharedFile: { [weak self] fileID in
                await MainActor.run {
                    self?.sharedFiles.first { $0.id == fileID }
                }
            },
            recordDownloadCompleted: { [weak self] fileID in
                await MainActor.run {
                    self?.incrementDownloadCount(for: fileID)
                }
            },
            prepareUploadDestination: { [storage] sanitizedFilename, expectedBytes in
                try storage.prepareUpload(sanitizedFilename: sanitizedFilename, expectedBytes: expectedBytes)
            },
            finalizeUpload: { [weak self, storage] tempURL, sanitizedFilename, byteCount in
                let received = try storage.finalizeUpload(
                    tempURL: tempURL,
                    sanitizedFilename: sanitizedFilename,
                    byteCount: byteCount
                )
                await MainActor.run {
                    self?.registerReceivedFile(received)
                }
                return received
            },
            addClipboardText: { [weak self] text in
                await MainActor.run {
                    guard let self else {
                        return ClipboardEntry(text: text, origin: .browser)
                    }
                    return self.appendClipboardEntry(text: text, origin: .browser)
                }
            },
            onTransferUpdate: { [weak self] transfer in
                Task { @MainActor [weak self] in
                    self?.handleTransferUpdate(transfer)
                }
            },
            onPeerActivity: { [weak self] address in
                Task { @MainActor [weak self] in
                    self?.lastPeerActivity = Date()
                    self?.lastPeerAddress = address
                }
            }
        )

        server.start(handlers: handlers) { [weak self] newState in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.lifecycleState = newState
                self.regenerateQRCode()
                if case .failed(let message) = newState {
                    UIApplication.shared.isIdleTimerDisabled = false
                    self.showBanner(message, tone: .error)
                } else if case .stopped = newState {
                    UIApplication.shared.isIdleTimerDisabled = false
                }
            }
        }
    }

    func stopPortal(reason: String? = nil) {
        cancelBackgroundTasks()
        server.stop()
        lifecycleState = .stopped
        qrImage = nil
        lastPeerActivity = nil
        lastPeerAddress = nil
        activeTransfers.removeAll()
        UIApplication.shared.isIdleTimerDisabled = false

        if let reason {
            showBanner(reason, tone: .info)
        }
    }

    func rotateSessionAccess() {
        guard isRunning else { return }
        credentials = authenticator.rotateCredentials()
        lastPeerActivity = nil
        lastPeerAddress = nil
        regenerateQRCode()
        showBanner("New QR token & PIN generated. Previous browsers signed out.", tone: .info)
    }

    func refreshNetworkSummary() {
        let latest = LocalNetworkAddress.currentSummary()
        if latest != networkSummary {
            networkSummary = latest
            regenerateQRCode()
        }
    }

    // MARK: - Scene Lifecycle Safety

    func handleScenePhaseChange(_ phase: ScenePhase) {
        switch phase {
        case .active:
            cancelBackgroundTasks()
            refreshNetworkSummary()
            if isRunning {
                UIApplication.shared.isIdleTimerDisabled = true
            }
        case .inactive:
            break
        case .background:
            UIApplication.shared.isIdleTimerDisabled = false
            guard isRunning else { return }
            beginBackgroundGraceWindow()
        @unknown default:
            break
        }
    }

    private func beginBackgroundGraceWindow() {
        cancelBackgroundTasks()

        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "DropPortLocalServer") { [weak self] in
            Task { @MainActor [weak self] in
                self?.stopPortal(reason: "Portal stopped cleanly in background.")
            }
        }

        // If idle in background, shut down automatically after a brief grace window.
        // If a transfer is running, wait until transfers finish (or the OS expiration fires).
        backgroundShutdownTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.idleBackgroundGraceSeconds * 1_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.isRunning else { return }
                if !self.hasActiveTransfer {
                    self.stopPortal(reason: "Portal paused automatically while in background.")
                }
            }
        }
    }

    private func cancelBackgroundTasks() {
        backgroundShutdownTask?.cancel()
        backgroundShutdownTask = nil
        if backgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTaskID)
            backgroundTaskID = .invalid
        }
    }

    // MARK: - Outbound Files (iPhone -> Browser)

    func importPhotosPickerItems(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty else { return }
        isImportingMedia = true
        defer { isImportingMedia = false }

        var addedCount = 0
        var failedCount = 0

        for pickerItem in items {
            do {
                if let mediaFile = try await pickerItem.loadTransferable(type: PickedMediaFile.self) {
                    let shared = try storage.sharedItemFromAlreadyStaged(mediaFile)
                    sharedFiles.insert(shared, at: 0)
                    addedCount += 1
                } else {
                    failedCount += 1
                }
            } catch {
                failedCount += 1
            }
        }

        if addedCount > 0 {
            bumpRevision()
            let label = addedCount == 1 ? "Added 1 item from Photos." : "Added \(addedCount) items from Photos."
            showBanner(label, tone: .success)
        } else if failedCount > 0 {
            showBanner("Could not load selected media from Photos.", tone: .error)
        }
    }

    func importFileURLs(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        isImportingMedia = true
        defer { isImportingMedia = false }

        var addedCount = 0
        let storageRef = storage

        for url in urls {
            let result: SharedFileItem? = await Task.detached(priority: .userInitiated) {
                let accessed = url.startAccessingSecurityScopedResource()
                defer {
                    if accessed {
                        url.stopAccessingSecurityScopedResource()
                    }
                }
                return try? storageRef.stageOutboundCopy(from: url)
            }.value

            if let staged = result {
                sharedFiles.insert(staged, at: 0)
                addedCount += 1
            }
        }

        if addedCount > 0 {
            bumpRevision()
            let label = addedCount == 1 ? "Added 1 file to share." : "Added \(addedCount) files to share."
            showBanner(label, tone: .success)
        } else {
            showBanner("Could not import the selected files.", tone: .error)
        }
    }

    func removeSharedFile(_ item: SharedFileItem) {
        sharedFiles.removeAll { $0.id == item.id }
        storage.removeStagedFile(item)
        bumpRevision()
    }

    func clearSharedFiles() {
        let toRemove = sharedFiles
        sharedFiles.removeAll()
        for item in toRemove {
            storage.removeStagedFile(item)
        }
        bumpRevision()
    }

    // MARK: - Inbound Files (Browser -> iPhone)

    func deleteReceivedFile(_ item: ReceivedFileItem) {
        receivedFiles.removeAll { $0.id == item.id }
        storage.deleteReceivedFile(item)
        bumpRevision()
    }

    func saveReceivedFileToPhotos(_ item: ReceivedFileItem) async {
        do {
            try await storage.saveToPhotoLibrary(item)
            if let idx = receivedFiles.firstIndex(where: { $0.id == item.id }) {
                receivedFiles[idx].savedToPhotos = true
            }
            showBanner("Saved \"\(item.displayName)\" to Photos.", tone: .success)
        } catch {
            showBanner(error.localizedDescription, tone: .error)
        }
    }

    // MARK: - Clipboard Bridge

    func sendClipboardText(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        _ = appendClipboardEntry(text: trimmed, origin: .iphone)
        showBanner("Sent text to portal.", tone: .success)
    }

    func pasteFromSystemClipboard() {
        guard let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            showBanner("iPhone clipboard is empty.", tone: .warning)
            return
        }
        sendClipboardText(text)
    }

    func copyToSystemClipboard(_ text: String, confirmation: String) {
        UIPasteboard.general.string = text
        showBanner(confirmation, tone: .success)
    }

    func deleteClipboardEntry(_ entry: ClipboardEntry) {
        clipboardEntries.removeAll { $0.id == entry.id }
        bumpRevision()
    }

    func dismissBanner() {
        bannerDismissTask?.cancel()
        bannerNotice = nil
    }

    // MARK: - Private State Updates

    private func bumpRevision() {
        revision &+= 1
    }

    private func incrementDownloadCount(for fileID: UUID) {
        guard let idx = sharedFiles.firstIndex(where: { $0.id == fileID }) else { return }
        sharedFiles[idx].downloadCount += 1
        bumpRevision()
    }

    private func registerReceivedFile(_ item: ReceivedFileItem) {
        receivedFiles.insert(item, at: 0)
        bumpRevision()
        showBanner("Received \"\(item.displayName)\" (\(item.formattedSize)).", tone: .success)
    }

    private func appendClipboardEntry(text: String, origin: ClipboardOrigin) -> ClipboardEntry {
        let entry = ClipboardEntry(text: text, origin: origin)
        clipboardEntries.insert(entry, at: 0)
        if clipboardEntries.count > Self.maxClipboardHistory {
            clipboardEntries.removeLast(clipboardEntries.count - Self.maxClipboardHistory)
        }
        bumpRevision()
        if origin == .browser {
            showBanner("New text dropped from browser.", tone: .info)
        }
        return entry
    }

    private func handleTransferUpdate(_ transfer: ActiveTransfer) {
        if let idx = activeTransfers.firstIndex(where: { $0.id == transfer.id }) {
            activeTransfers[idx] = transfer
        } else {
            activeTransfers.insert(transfer, at: 0)
        }

        if transfer.status != .active {
            completedTransferRemovalTasks[transfer.id]?.cancel()
            completedTransferRemovalTasks[transfer.id] = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self?.activeTransfers.removeAll { $0.id == transfer.id }
                    self?.completedTransferRemovalTasks.removeValue(forKey: transfer.id)
                    if let self,
                       UIApplication.shared.applicationState == .background,
                       self.isRunning,
                       !self.hasActiveTransfer {
                        self.stopPortal(reason: "Transfers finished; portal closed cleanly.")
                    }
                }
            }
        }
    }

    private func regenerateQRCode() {
        guard let qrURLString else {
            qrImage = nil
            return
        }
        qrImage = QRCodeGenerator.generate(from: qrURLString)
    }

    private func showBanner(_ message: String, tone: BannerNotice.Tone) {
        bannerDismissTask?.cancel()
        bannerNotice = BannerNotice(message: message, tone: tone)
        bannerDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_200_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self?.bannerNotice = nil
            }
        }
    }
}
