import CoreTransferable
import Foundation
import os
import Photos
import UniformTypeIdentifiers

/// Disk-backed `Transferable` for `PhotosPickerItem` so large photos and 4K videos
/// are cloned/copied directly on disk instead of being loaded into RAM as `Data`.
nonisolated struct PickedMediaFile: Transferable, Sendable {
    let stagedURL: URL
    let originalFilename: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            try Self.copyToStaging(received.file, fallbackExtension: "mov")
        }
        FileRepresentation(importedContentType: .image) { received in
            try Self.copyToStaging(received.file, fallbackExtension: "jpg")
        }
        FileRepresentation(importedContentType: .item) { received in
            try Self.copyToStaging(received.file, fallbackExtension: nil)
        }
    }

    private static func copyToStaging(_ sourceURL: URL, fallbackExtension: String?) throws -> PickedMediaFile {
        let manager = FileManager.default
        let stagingRoot = manager.temporaryDirectory
            .appendingPathComponent("DropPortStaging", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: stagingRoot, withIntermediateDirectories: true)

        var rawName = sourceURL.lastPathComponent
        if rawName.isEmpty || rawName == "/" {
            rawName = fallbackExtension.map { "media.\($0)" } ?? "media"
        } else if (rawName as NSString).pathExtension.isEmpty, let ext = fallbackExtension {
            rawName += ".\(ext)"
        }

        let safeName = FilenameSanitizer.sanitize(rawName, fallbackBase: "media")
        let destination = stagingRoot.appendingPathComponent(safeName, isDirectory: false)
        try manager.copyItem(at: sourceURL, to: destination)

        return PickedMediaFile(stagedURL: destination, originalFilename: safeName)
    }
}

nonisolated enum PhotoLibrarySaveError: LocalizedError, Sendable {
    case permissionDenied
    case unsupportedMediaType
    case saveFailed(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Photo Library add permission was denied. Enable it in Settings → DropPort."
        case .unsupportedMediaType:
            return "Only image and video files can be saved to Photos."
        case .saveFailed(let detail):
            return "Could not save to Photos: \(detail)"
        }
    }
}

/// Manages persistent received files (`Documents/DropPort Received`, visible in the iOS Files app),
/// temporary outbound staging (`tmp/DropPortStaging`), and in-flight upload `.part` files (`tmp/DropPortUploads`).
nonisolated final class PortalStorageManager: @unchecked Sendable {
    /// Minimum free disk cushion (50 MB) reserved before accepting an upload.
    static let minimumFreeSpaceBufferBytes: Int64 = 50 * 1024 * 1024

    let receivedDirectory: URL
    let stagingDirectory: URL
    let uploadTempDirectory: URL

    private let allocationLock = OSAllocatedUnfairLock()

    init(
        receivedDirectory: URL? = nil,
        stagingDirectory: URL? = nil,
        uploadTempDirectory: URL? = nil
    ) {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory

        self.receivedDirectory = receivedDirectory
            ?? docs.appendingPathComponent("DropPort Received", isDirectory: true)
        self.stagingDirectory = stagingDirectory
            ?? fm.temporaryDirectory.appendingPathComponent("DropPortStaging", isDirectory: true)
        self.uploadTempDirectory = uploadTempDirectory
            ?? fm.temporaryDirectory.appendingPathComponent("DropPortUploads", isDirectory: true)
    }

    func ensureDirectoriesExist() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: receivedDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: uploadTempDirectory, withIntermediateDirectories: true)
    }

    func cleanupOrphanedTemporaryFiles() {
        let fm = FileManager.default
        for directory in [uploadTempDirectory, stagingDirectory] {
            guard let contents = try? fm.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil
            ) else { continue }
            for url in contents {
                if FilenameSanitizer.isContained(url, inside: directory) {
                    try? fm.removeItem(at: url)
                }
            }
        }
    }

    func availableDiskSpaceBytes() -> Int64? {
        try? ensureDirectoriesExist()
        let values = try? receivedDirectory.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ])
        if let important = values?.volumeAvailableCapacityForImportantUsage {
            return important
        }
        if let standard = values?.volumeAvailableCapacity {
            return Int64(standard)
        }
        return nil
    }

    func prepareUpload(sanitizedFilename: String, expectedBytes: Int64) throws -> PreparedUpload {
        try ensureDirectoriesExist()

        let validatedName: String
        do {
            validatedName = try FilenameSanitizer.validateAndSanitize(sanitizedFilename)
        } catch {
            throw PortalStorageError.pathTraversalBlocked
        }

        if let available = availableDiskSpaceBytes() {
            let required = max(0, expectedBytes) + Self.minimumFreeSpaceBufferBytes
            if required > available {
                throw PortalStorageError.insufficientDiskSpace(required: expectedBytes, available: available)
            }
        }

        let tempName = "\(UUID().uuidString).part"
        let tempURL = uploadTempDirectory.appendingPathComponent(tempName, isDirectory: false)
        guard FilenameSanitizer.isContained(tempURL, inside: uploadTempDirectory) else {
            throw PortalStorageError.pathTraversalBlocked
        }

        let created = FileManager.default.createFile(atPath: tempURL.path, contents: nil)
        guard created else {
            throw PortalStorageError.fileNotAccessible
        }

        return PreparedUpload(tempURL: tempURL, sanitizedFilename: validatedName)
    }

    func finalizeUpload(
        tempURL: URL,
        sanitizedFilename: String,
        byteCount: Int64
    ) throws -> ReceivedFileItem {
        try ensureDirectoriesExist()

        let validatedName: String
        do {
            validatedName = try FilenameSanitizer.validateAndSanitize(sanitizedFilename)
        } catch {
            throw PortalStorageError.pathTraversalBlocked
        }

        guard FilenameSanitizer.isContained(tempURL, inside: uploadTempDirectory) else {
            throw PortalStorageError.pathTraversalBlocked
        }

        let destinationURL = try allocationLock.withLock { () throws -> URL in
            let uniqueURL = uniqueDestinationURL(for: validatedName, in: receivedDirectory)
            guard FilenameSanitizer.isContained(uniqueURL, inside: receivedDirectory) else {
                throw PortalStorageError.pathTraversalBlocked
            }
            try FileManager.default.moveItem(at: tempURL, to: uniqueURL)
            return uniqueURL
        }

        let actualSize = fileSize(at: destinationURL) ?? byteCount
        let finalName = destinationURL.lastPathComponent
        let mimeType = DropPortFileMetadata.mimeType(forFilename: finalName)

        return ReceivedFileItem(
            fileURL: destinationURL,
            displayName: finalName,
            fileSize: actualSize,
            mimeType: mimeType,
            receivedAt: Date()
        )
    }

    func loadExistingReceivedFiles() -> [ReceivedFileItem] {
        try? ensureDirectoriesExist()
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: receivedDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var items: [ReceivedFileItem] = []
        for url in urls {
            guard FilenameSanitizer.isContained(url, inside: receivedDirectory) else { continue }
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey])
            guard values?.isRegularFile == true else { continue }
            let size = Int64(values?.fileSize ?? 0)
            let date = values?.creationDate ?? values?.contentModificationDate ?? Date()
            let name = url.lastPathComponent
            items.append(
                ReceivedFileItem(
                    fileURL: url,
                    displayName: name,
                    fileSize: size,
                    mimeType: DropPortFileMetadata.mimeType(forFilename: name),
                    receivedAt: date
                )
            )
        }

        return items.sorted { $0.receivedAt > $1.receivedAt }
    }

    func deleteReceivedFile(_ item: ReceivedFileItem) {
        guard FilenameSanitizer.isContained(item.fileURL, inside: receivedDirectory) else { return }
        try? FileManager.default.removeItem(at: item.fileURL)
    }

    func stageOutboundCopy(from sourceURL: URL, preferredFilename: String? = nil) throws -> SharedFileItem {
        try ensureDirectoriesExist()
        let fm = FileManager.default
        let itemFolder = stagingDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: itemFolder, withIntermediateDirectories: true)

        let rawName = preferredFilename ?? sourceURL.lastPathComponent
        let safeName = FilenameSanitizer.sanitize(rawName, fallbackBase: "shared_file")
        let destination = itemFolder.appendingPathComponent(safeName, isDirectory: false)
        guard FilenameSanitizer.isContained(destination, inside: stagingDirectory) else {
            throw PortalStorageError.pathTraversalBlocked
        }

        try fm.copyItem(at: sourceURL, to: destination)

        let size = fileSize(at: destination) ?? 0
        let mimeType = DropPortFileMetadata.mimeType(forFilename: safeName)

        return SharedFileItem(
            fileURL: destination,
            displayName: safeName,
            fileSize: size,
            mimeType: mimeType,
            isTemporaryStaged: true
        )
    }

    func sharedItemFromAlreadyStaged(_ mediaFile: PickedMediaFile) throws -> SharedFileItem {
        guard FilenameSanitizer.isContained(mediaFile.stagedURL, inside: stagingDirectory) else {
            throw PortalStorageError.pathTraversalBlocked
        }
        let size = fileSize(at: mediaFile.stagedURL) ?? 0
        let safeName = FilenameSanitizer.sanitize(mediaFile.originalFilename, fallbackBase: "media")
        let mimeType = DropPortFileMetadata.mimeType(forFilename: safeName)
        return SharedFileItem(
            fileURL: mediaFile.stagedURL,
            displayName: safeName,
            fileSize: size,
            mimeType: mimeType,
            isTemporaryStaged: true
        )
    }

    func removeStagedFile(_ item: SharedFileItem) {
        guard item.isTemporaryStaged else { return }
        guard FilenameSanitizer.isContained(item.fileURL, inside: stagingDirectory) else { return }
        let fm = FileManager.default
        try? fm.removeItem(at: item.fileURL)
        let parent = item.fileURL.deletingLastPathComponent()
        if FilenameSanitizer.isContained(parent, inside: stagingDirectory) {
            try? fm.removeItem(at: parent)
        }
    }

    func saveToPhotoLibrary(_ item: ReceivedFileItem) async throws {
        guard item.canSaveToPhotos else {
            throw PhotoLibrarySaveError.unsupportedMediaType
        }

        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw PhotoLibrarySaveError.permissionDenied
        }

        let fileURL = item.fileURL
        let isVideo = item.isVideo

        do {
            try await PHPhotoLibrary.shared().performChanges {
                if isVideo {
                    _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: fileURL)
                } else {
                    _ = PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: fileURL)
                }
            }
        } catch {
            throw PhotoLibrarySaveError.saveFailed(error.localizedDescription)
        }
    }

    // MARK: - Private Helpers

    private func fileSize(at url: URL) -> Int64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let number = attrs[.size] as? NSNumber else {
            return nil
        }
        return number.int64Value
    }

    private func uniqueDestinationURL(for filename: String, in directory: URL) -> URL {
        let fm = FileManager.default
        let candidate = directory.appendingPathComponent(filename, isDirectory: false)
        if !fm.fileExists(atPath: candidate.path) {
            return candidate
        }

        let nsName = filename as NSString
        let ext = nsName.pathExtension
        let stem = ext.isEmpty ? filename : nsName.deletingPathExtension

        for index in 2...9999 {
            let suffixed = ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)"
            let nextCandidate = directory.appendingPathComponent(suffixed, isDirectory: false)
            if !fm.fileExists(atPath: nextCandidate.path) {
                return nextCandidate
            }
        }

        let fallback = ext.isEmpty
            ? "\(stem)-\(UUID().uuidString.prefix(6))"
            : "\(stem)-\(UUID().uuidString.prefix(6)).\(ext)"
        return directory.appendingPathComponent(fallback, isDirectory: false)
    }
}
