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

    // Tactile feedback triggers (incremented on discrete events for SwiftUI `.sensoryFeedback`)
    private(set) var hapticPortalLiveCount = 0
    private(set) var hapticPeerConnectedCount = 0
    private(set) var hapticTransferCompleteCount = 0
    private(set) var hapticClipboardReceivedCount = 0

    // MARK: - Dependencies & Internals

    let historyStore: TransferHistoryStore

    private let server = LocalHTTPServer()
    private let storage = PortalStorageManager()
    private let shareHandoffStore: ShareHandoffStore
    private let liveActivityManager = PortalLiveActivityManager()
    private let authenticator: SessionAuthenticator
    private let portalHTMLData: Data
    private var networkMonitor: LocalNetworkMonitor?

    private var revision: UInt64 = 1
    private var sessionGeneration: UInt64 = 0
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var backgroundShutdownTask: Task<Void, Never>?
    private var bannerDismissTask: Task<Void, Never>?
    private var completedTransferRemovalTasks: [UUID: Task<Void, Never>] = [:]
    private var recordedHistoryTransferIDs: Set<UUID> = []
    private var activeHandoffImportTask: Task<Int, Never>?
    private var pendingAutoStartAfterHandoff = false
    private var hasUnstartedHandoffImports = false

    private static let maxClipboardHistory = 50
    private static let idleBackgroundGraceSeconds: UInt64 = 20

    init(
        historyStore: TransferHistoryStore? = nil,
        shareHandoffStore: ShareHandoffStore = ShareHandoffStore()
    ) {
        let initialCredentials = SessionCredentials.generate()
        self.historyStore = historyStore ?? TransferHistoryStore()
        self.shareHandoffStore = shareHandoffStore
        self.credentials = initialCredentials
        self.authenticator = SessionAuthenticator(credentials: initialCredentials)
        self.networkSummary = LocalNetworkAddress.currentSummary()
        self.portalHTMLData = WebPortalBundle.loadPortalHTMLData()

        storage.cleanupOrphanedTemporaryFiles()
        shareHandoffStore.pruneStaleFiles()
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
        sessionGeneration &+= 1
        let activeGeneration = sessionGeneration
        hasUnstartedHandoffImports = false
        credentials = authenticator.rotateCredentials()
        lastPeerActivity = nil
        lastPeerAddress = nil
        activeTransfers.removeAll()
        recordedHistoryTransferIDs.removeAll()
        UIApplication.shared.isIdleTimerDisabled = true

        let handlers = LocalHTTPServerHandlers(
            authenticator: authenticator,
            portalHTMLData: portalHTMLData,
            stateSnapshot: { [weak self] in
                guard let self else {
                    return PortalStateSnapshot(
                        revision: 0,
                        deviceName: "iPhone",
                        sharedFiles: [],
                        receivedFiles: [],
                        clipboard: []
                    )
                }
                return await self.serverStateSnapshot()
            },
            allSharedFiles: { [weak self] in
                guard let self else { return [] }
                return await self.serverAllSharedFiles()
            },
            lookupSharedFile: { [weak self] fileID in
                guard let self else { return nil }
                return await self.serverLookupSharedFile(fileID)
            },
            recordDownloadCompleted: { [weak self] fileID in
                await self?.incrementDownloadCount(for: fileID)
            },
            recordArchiveDownloadCompleted: { [weak self] fileIDs in
                await self?.incrementDownloadCounts(for: fileIDs)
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
                await self?.registerReceivedFile(received)
                return received
            },
            addClipboardText: { [weak self] text in
                guard let self else {
                    return ClipboardEntry(text: text, origin: .browser)
                }
                return await self.appendClipboardEntry(text: text, origin: .browser)
            },
            onTransferUpdate: { [weak self] transfer in
                Task { @MainActor [weak self] in
                    guard let self, self.sessionGeneration == activeGeneration else { return }
                    self.handleTransferUpdate(transfer)
                }
            },
            onPeerActivity: { [weak self] address in
                Task { @MainActor [weak self] in
                    guard let self, self.sessionGeneration == activeGeneration else { return }
                    self.handlePeerActivity(address: address)
                }
            }
        )

        server.start(handlers: handlers) { [weak self] newState in
            Task { @MainActor [weak self] in
                guard let self, self.sessionGeneration == activeGeneration else { return }
                let wasRunning = self.lifecycleState.isRunning
                self.lifecycleState = newState
                self.regenerateQRCode()

                if case .running = newState {
                    if !wasRunning {
                        self.hapticPortalLiveCount &+= 1
                    }
                    self.syncLiveActivity(forceImmediate: true)
                } else if case .failed(let message) = newState {
                    UIApplication.shared.isIdleTimerDisabled = false
                    self.liveActivityManager.endAll()
                    self.showBanner(message, tone: .error)
                } else if case .stopped = newState {
                    UIApplication.shared.isIdleTimerDisabled = false
                    self.liveActivityManager.endAll()
                }
            }
        }
    }

    func stopPortal(reason: String? = nil) {
        sessionGeneration &+= 1
        hasUnstartedHandoffImports = false
        cancelBackgroundTasks()
        server.stop()
        lifecycleState = .stopped
        qrImage = nil
        lastPeerActivity = nil
        lastPeerAddress = nil
        activeTransfers.removeAll()
        UIApplication.shared.isIdleTimerDisabled = false
        liveActivityManager.endAll()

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
        syncLiveActivity(forceImmediate: true)
        showBanner("New QR token & PIN generated. Previous browsers signed out.", tone: .info)
    }

    func refreshNetworkSummary() {
        let latest = LocalNetworkAddress.currentSummary()
        if latest != networkSummary {
            networkSummary = latest
            regenerateQRCode()
            if isRunning {
                syncLiveActivity(forceImmediate: true)
            }
        }
    }

    // MARK: - Scene Lifecycle & Share Extension Handoff

    func handleScenePhaseChange(_ phase: ScenePhase) {
        switch phase {
        case .active:
            cancelBackgroundTasks()
            refreshNetworkSummary()
            if isRunning {
                UIApplication.shared.isIdleTimerDisabled = true
                syncLiveActivity(forceImmediate: true)
            }
            Task { [weak self] in
                await self?.importPendingShareHandoffs(autoStartPortalIfImported: false)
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

    func handleIncomingURL(_ url: URL) {
        guard url.scheme?.lowercased() == DropPortSharedConfig.urlScheme else { return }
        let host = url.host?.lowercased() ?? ""
        if host == "handoff" {
            Task { [weak self] in
                await self?.importPendingShareHandoffs(autoStartPortalIfImported: true)
            }
        } else {
            Task { [weak self] in
                await self?.importPendingShareHandoffs(autoStartPortalIfImported: false)
            }
        }
    }

    func importPendingShareHandoffs(autoStartPortalIfImported: Bool = false) async {
        if autoStartPortalIfImported {
            pendingAutoStartAfterHandoff = true
        }

        if let existingTask = activeHandoffImportTask {
            _ = await existingTask.value
            if autoStartPortalIfImported && hasUnstartedHandoffImports && !isRunning && lifecycleState != .starting {
                pendingAutoStartAfterHandoff = false
                hasUnstartedHandoffImports = false
                startPortal()
            }
            return
        }

        let task = Task<Int, Never> { @MainActor [weak self] in
            guard let self else { return 0 }
            let handoffStore = self.shareHandoffStore
            let pending = await Task.detached(priority: .userInitiated) {
                handoffStore.drainQueuedItems()
            }.value

            guard !pending.isEmpty else { return 0 }

            self.isImportingMedia = true
            defer { self.isImportingMedia = false }

            let storageRef = self.storage
            var importedFiles = 0
            var importedTexts = 0

            for item in pending {
                switch item.kind {
                case .file:
                    let staged: SharedFileItem? = await Task.detached(priority: .userInitiated) {
                        guard let handoffURL = handoffStore.resolvedFileURL(for: item) else {
                            return nil
                        }
                        defer {
                            handoffStore.removeHandoffFile(for: item)
                        }
                        return try? storageRef.stageOutboundCopy(
                            from: handoffURL,
                            preferredFilename: item.displayName
                        )
                    }.value

                    if let staged {
                        self.sharedFiles.insert(staged, at: 0)
                        importedFiles += 1
                    }

                case .text:
                    if let text = item.textPayload?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !text.isEmpty {
                        _ = self.appendClipboardEntry(text: text, origin: .iphone)
                        importedTexts += 1
                    }
                }
            }

            let totalImported = importedFiles + importedTexts
            guard totalImported > 0 else { return 0 }

            if !self.isRunning {
                self.hasUnstartedHandoffImports = true
            }
            self.bumpRevision()
            self.syncLiveActivity(forceImmediate: true)

            if importedFiles > 0 && importedTexts > 0 {
                self.showBanner("Imported \(importedFiles) files and \(importedTexts) text drops from Share Sheet.", tone: .success)
            } else if importedFiles > 0 {
                let label = importedFiles == 1
                    ? "Imported 1 file from Share Sheet."
                    : "Imported \(importedFiles) files from Share Sheet."
                self.showBanner(label, tone: .success)
            } else {
                let label = importedTexts == 1
                    ? "Imported text drop from Share Sheet."
                    : "Imported \(importedTexts) text drops from Share Sheet."
                self.showBanner(label, tone: .success)
            }
            return totalImported
        }

        activeHandoffImportTask = task
        let importedCount = await task.value
        activeHandoffImportTask = nil

        let shouldAutoStart = (autoStartPortalIfImported || pendingAutoStartAfterHandoff)
            && (importedCount > 0 || hasUnstartedHandoffImports)
        pendingAutoStartAfterHandoff = false

        if shouldAutoStart && !isRunning && lifecycleState != .starting {
            hasUnstartedHandoffImports = false
            startPortal()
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
            syncLiveActivity(forceImmediate: true)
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
            syncLiveActivity(forceImmediate: true)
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
        syncLiveActivity(forceImmediate: true)
    }

    func clearSharedFiles() {
        let toRemove = sharedFiles
        sharedFiles.removeAll()
        for item in toRemove {
            storage.removeStagedFile(item)
        }
        bumpRevision()
        syncLiveActivity(forceImmediate: true)
    }

    // MARK: - Inbound Files (Browser -> iPhone)

    func deleteReceivedFile(_ item: ReceivedFileItem) {
        receivedFiles.removeAll { $0.id == item.id }
        storage.deleteReceivedFile(item)
        bumpRevision()
        syncLiveActivity(forceImmediate: true)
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

    // MARK: - Transfer History

    func clearTransferHistory() {
        historyStore.clearAll()
        showBanner("Transfer history cleared.", tone: .info)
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

    private func serverStateSnapshot() -> PortalStateSnapshot {
        PortalStateSnapshot(
            revision: revision,
            deviceName: deviceName,
            sharedFiles: sharedFiles,
            receivedFiles: receivedFiles,
            clipboard: clipboardEntries
        )
    }

    private func serverAllSharedFiles() -> [SharedFileItem] {
        sharedFiles
    }

    private func serverLookupSharedFile(_ fileID: UUID) -> SharedFileItem? {
        sharedFiles.first { $0.id == fileID }
    }

    private func bumpRevision() {
        revision &+= 1
    }

    private func handlePeerActivity(address: String) {
        let wasRecentlyActive = isPeerRecentlyActive
        let addressChanged = (lastPeerAddress != address)
        lastPeerActivity = Date()
        lastPeerAddress = address

        if !wasRecentlyActive {
            hapticPeerConnectedCount &+= 1
            syncLiveActivity(forceImmediate: true)
        } else if addressChanged {
            syncLiveActivity(forceImmediate: false)
        }
    }

    private func incrementDownloadCount(for fileID: UUID) {
        guard let idx = sharedFiles.firstIndex(where: { $0.id == fileID }) else { return }
        sharedFiles[idx].downloadCount += 1
        bumpRevision()
    }

    private func incrementDownloadCounts(for fileIDs: [UUID]) {
        guard !fileIDs.isEmpty else { return }
        let idSet = Set(fileIDs)
        var changed = false
        for idx in sharedFiles.indices where idSet.contains(sharedFiles[idx].id) {
            sharedFiles[idx].downloadCount += 1
            changed = true
        }
        if changed {
            bumpRevision()
        }
    }

    private func registerReceivedFile(_ item: ReceivedFileItem) {
        receivedFiles.insert(item, at: 0)
        bumpRevision()
        syncLiveActivity(forceImmediate: true)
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
            hapticClipboardReceivedCount &+= 1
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
            if !recordedHistoryTransferIDs.contains(transfer.id) {
                recordedHistoryTransferIDs.insert(transfer.id)
                let finalBytes = transfer.status == .completed
                    ? max(transfer.completedBytes, transfer.totalBytes)
                    : transfer.completedBytes
                historyStore.record(
                    id: transfer.id,
                    filename: transfer.filename,
                    direction: transfer.direction,
                    fileSize: finalBytes,
                    status: transfer.status
                )
                if transfer.status == .completed {
                    hapticTransferCompleteCount &+= 1
                }
            }

            syncLiveActivity(forceImmediate: true)

            completedTransferRemovalTasks[transfer.id]?.cancel()
            completedTransferRemovalTasks[transfer.id] = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self?.activeTransfers.removeAll { $0.id == transfer.id }
                    self?.completedTransferRemovalTasks.removeValue(forKey: transfer.id)
                    if let self, self.isRunning {
                        self.syncLiveActivity(forceImmediate: true)
                    }
                    if let self,
                       UIApplication.shared.applicationState == .background,
                       self.isRunning,
                       !self.hasActiveTransfer {
                        self.stopPortal(reason: "Transfers finished; portal closed cleanly.")
                    }
                }
            }
        } else {
            syncLiveActivity(forceImmediate: false)
        }
    }

    private func syncLiveActivity(forceImmediate: Bool) {
        guard isRunning else {
            liveActivityManager.endAll()
            return
        }

        let primaryTransfer = activeTransfers.first(where: { $0.status == .active })
            ?? activeTransfers.first(where: { $0.status == .completed })

        liveActivityManager.startOrUpdate(
            deviceName: deviceName,
            localURL: baseURLString,
            formattedPIN: credentials.formattedPIN,
            peerConnected: isPeerRecentlyActive,
            peerLabel: lastPeerAddress,
            sharedFileCount: sharedFiles.count,
            receivedFileCount: receivedFiles.count,
            activeTransfer: primaryTransfer,
            forceImmediate: forceImmediate
        )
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
