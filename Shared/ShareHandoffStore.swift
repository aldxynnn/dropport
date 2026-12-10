import Foundation
import UniformTypeIdentifiers

// MARK: - App Group & Handoff Models

nonisolated enum DropPortSharedConfig {
    static let appGroupIdentifier = "group.com.aldxynnn.dropport"
    static let urlScheme = "dropport"
    static let handoffDeepLink = URL(string: "dropport://handoff")!
    static let openDeepLink = URL(string: "dropport://open")!
}

nonisolated enum HandoffContainerMode: String, Equatable, Sendable {
    case appGroup
    case fallbackLocal
}

nonisolated struct HandoffContainerResolution: Equatable, Sendable {
    let rootURL: URL
    let mode: HandoffContainerMode
}

nonisolated enum ShareHandoffError: Error, Equatable, Sendable {
    case emptyTextPayload
    case unsafeFilePath
    case unreadableSourceFile
    case containerUnavailable
}

nonisolated struct ShareHandoffItem: Codable, Identifiable, Equatable, Sendable {
    nonisolated enum Kind: String, Codable, Equatable, Sendable {
        case file
        case text
    }

    let id: UUID
    let kind: Kind
    /// Folder + sanitized filename relative to `<rootURL>/Files`, e.g. `<UUID>/photo.jpg`.
    let relativeFilePath: String?
    let displayName: String
    let fileSize: Int64
    let mimeType: String
    let textPayload: String?
    let createdAt: Date

    init(
        id: UUID = UUID(),
        kind: Kind,
        relativeFilePath: String? = nil,
        displayName: String,
        fileSize: Int64,
        mimeType: String,
        textPayload: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.relativeFilePath = relativeFilePath
        self.displayName = displayName
        self.fileSize = max(0, fileSize)
        self.mimeType = mimeType
        self.textPayload = textPayload
        self.createdAt = createdAt
    }
}

/// Manages disk-backed file & text handoff between `DropPortShareExtension` and the main `DropPort` app.
/// Uses the shared App Group container when provisioned, and degrades cleanly to a local fallback container
/// in unsigned/simulator/sideloaded environments so nothing ever crashes or loses safety guarantees.
nonisolated final class ShareHandoffStore: @unchecked Sendable {
    static let maxTextBytes = 64 * 1024
    static let streamCopyChunkSize = 64 * 1024
    static let queueFolderName = "DropPortShareHandoff"
    static let filesFolderName = "Files"
    static let manifestFilename = "queue.json"

    let resolution: HandoffContainerResolution
    let filesDirectory: URL
    let manifestURL: URL

    init(
        appGroupIdentifier: String = DropPortSharedConfig.appGroupIdentifier,
        appGroupURLProvider: ((String) -> URL?)? = nil,
        fallbackBaseURL: URL? = nil
    ) {
        let resolved = Self.resolveContainer(
            appGroupIdentifier: appGroupIdentifier,
            appGroupURLProvider: appGroupURLProvider,
            fallbackBaseURL: fallbackBaseURL
        )
        self.resolution = resolved
        self.filesDirectory = resolved.rootURL.appendingPathComponent(Self.filesFolderName, isDirectory: true)
        self.manifestURL = resolved.rootURL.appendingPathComponent(Self.manifestFilename, isDirectory: false)
    }

    /// Resolves the shared handoff container, cleanly falling back to a local directory when App Groups
    /// are unavailable (for example, unsigned CI/sideloaded builds or unentitled simulators).
    static func resolveContainer(
        appGroupIdentifier: String = DropPortSharedConfig.appGroupIdentifier,
        appGroupURLProvider: ((String) -> URL?)? = nil,
        fallbackBaseURL: URL? = nil
    ) -> HandoffContainerResolution {
        let fm = FileManager.default
        let provider: (String) -> URL? = appGroupURLProvider ?? { id in
            fm.containerURL(forSecurityApplicationGroupIdentifier: id)
        }

        if let groupURL = provider(appGroupIdentifier) {
            return HandoffContainerResolution(
                rootURL: groupURL.appendingPathComponent(queueFolderName, isDirectory: true),
                mode: .appGroup
            )
        }

        let base = fallbackBaseURL
            ?? fm.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        return HandoffContainerResolution(
            rootURL: base.appendingPathComponent("DropPortShareHandoffFallback", isDirectory: true),
            mode: .fallbackLocal
        )
    }

    var isUsingAppGroup: Bool {
        resolution.mode == .appGroup
    }

    func ensureDirectoriesExist() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: resolution.rootURL, withIntermediateDirectories: true)
        try fm.createDirectory(at: filesDirectory, withIntermediateDirectories: true)
    }

    /// Sanitizes and derives a safe filename for an incoming Share Sheet file or media item.
    static func sanitizedHandoffFilename(
        preferredName: String?,
        sourceURL: URL,
        fallbackExtension: String? = nil
    ) -> String {
        let candidate: String
        if let preferredName, !preferredName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            candidate = preferredName
        } else {
            candidate = sourceURL.lastPathComponent
        }

        var safe = FilenameSanitizer.sanitize(candidate, fallbackBase: "shared_item")
        if (safe as NSString).pathExtension.isEmpty,
           let ext = fallbackExtension?.trimmingCharacters(in: CharacterSet(charactersIn: ". ")),
           !ext.isEmpty {
            let safeExt = FilenameSanitizer.sanitize(ext, fallbackBase: "dat")
            safe = FilenameSanitizer.sanitize("\(safe).\(safeExt)", fallbackBase: "shared_item.\(safeExt)")
        }
        return safe
    }

    /// Copies a file from `sourceURL` into the handoff container without loading it into memory,
    /// keeping Share Extension peak RAM well below iOS's strict memory ceiling even for 4K videos.
    @discardableResult
    func enqueueFile(
        from sourceURL: URL,
        preferredFilename: String? = nil,
        fallbackExtension: String? = nil
    ) throws -> ShareHandoffItem {
        try ensureDirectoriesExist()

        let fm = FileManager.default
        guard fm.fileExists(atPath: sourceURL.path) else {
            throw ShareHandoffError.unreadableSourceFile
        }

        let itemID = UUID()
        let safeName = Self.sanitizedHandoffFilename(
            preferredName: preferredFilename,
            sourceURL: sourceURL,
            fallbackExtension: fallbackExtension
        )

        let itemFolder = filesDirectory.appendingPathComponent(itemID.uuidString, isDirectory: true)
        try fm.createDirectory(at: itemFolder, withIntermediateDirectories: true)

        let destinationURL = itemFolder.appendingPathComponent(safeName, isDirectory: false)
        guard FilenameSanitizer.isContained(destinationURL, inside: filesDirectory) else {
            try? fm.removeItem(at: itemFolder)
            throw ShareHandoffError.unsafeFilePath
        }

        do {
            try Self.streamCopyFile(from: sourceURL, to: destinationURL)
        } catch {
            try? fm.removeItem(at: itemFolder)
            throw error
        }

        let attrs = try? fm.attributesOfItem(atPath: destinationURL.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let mimeType = Self.mimeType(forFilename: safeName)

        let item = ShareHandoffItem(
            id: itemID,
            kind: .file,
            relativeFilePath: "\(itemID.uuidString)/\(safeName)",
            displayName: safeName,
            fileSize: size,
            mimeType: mimeType,
            textPayload: nil
        )

        try appendItemToManifest(item)
        return item
    }

    /// Enqueues a text snippet or shared URL for DropPort's live clipboard bridge.
    @discardableResult
    func enqueueText(_ rawText: String) throws -> ShareHandoffItem {
        try ensureDirectoriesExist()

        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ShareHandoffError.emptyTextPayload
        }

        let boundedText = Self.truncateUTF8(trimmed, maxBytes: Self.maxTextBytes)
        let byteCount = Int64(boundedText.utf8.count)
        let previewTitle = boundedText
            .split(whereSeparator: \.isNewline)
            .first
            .map { String($0.prefix(48)) } ?? "Shared Text"

        let item = ShareHandoffItem(
            kind: .text,
            relativeFilePath: nil,
            displayName: previewTitle,
            fileSize: byteCount,
            mimeType: "text/plain",
            textPayload: boundedText
        )

        try appendItemToManifest(item)
        return item
    }

    /// Resolves the on-disk file URL for a queued `.file` handoff item, verifying strict directory containment.
    func resolvedFileURL(for item: ShareHandoffItem) -> URL? {
        guard item.kind == .file, let relativePath = item.relativeFilePath else { return nil }
        let components = relativePath.split(separator: "/").map(String.init)
        guard components.count == 2,
              UUID(uuidString: components[0]) != nil,
              !components[1].contains(".."),
              !components[1].contains("\\") else {
            return nil
        }

        let candidate = filesDirectory
            .appendingPathComponent(components[0], isDirectory: true)
            .appendingPathComponent(components[1], isDirectory: false)
        guard FilenameSanitizer.isContained(candidate, inside: filesDirectory),
              FileManager.default.fileExists(atPath: candidate.path) else {
            return nil
        }
        return candidate
    }

    /// Reads all queued handoff items without removing them.
    func peekQueuedItems() -> [ShareHandoffItem] {
        var result: [ShareHandoffItem] = []
        let coordinator = NSFileCoordinator()
        var coordinationError: NSError?
        coordinator.coordinate(readingItemAt: manifestURL, options: [], error: &coordinationError) { url in
            result = Self.readManifestUnlocked(at: url)
        }
        return result
    }

    /// Atomically reads and clears the manifest queue so the main app processes each item exactly once.
    func drainQueuedItems() -> [ShareHandoffItem] {
        guard FileManager.default.fileExists(atPath: manifestURL.path) else {
            return []
        }

        var drained: [ShareHandoffItem] = []
        let coordinator = NSFileCoordinator()
        var coordinationError: NSError?
        coordinator.coordinate(writingItemAt: manifestURL, options: .forReplacing, error: &coordinationError) { url in
            drained = Self.readManifestUnlocked(at: url)
            if !drained.isEmpty {
                try? Self.writeManifestUnlocked([], to: url)
            }
        }
        return drained
    }

    /// Removes the temporary handoff copy for a consumed file item.
    func removeHandoffFile(for item: ShareHandoffItem) {
        guard let fileURL = resolvedFileURL(for: item) else { return }
        let fm = FileManager.default
        try? fm.removeItem(at: fileURL)
        let folder = fileURL.deletingLastPathComponent()
        if FilenameSanitizer.isContained(folder, inside: filesDirectory) {
            try? fm.removeItem(at: folder)
        }
    }

    /// Removes abandoned file folders older than `maxAge` (e.g. if an extension crashed mid-copy).
    func pruneStaleFiles(olderThan maxAge: TimeInterval = 24 * 60 * 60) {
        let fm = FileManager.default
        guard let folders = try? fm.contentsOfDirectory(
            at: filesDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        let activeIDs = Set(peekQueuedItems().map(\.id.uuidString))
        let cutoff = Date().addingTimeInterval(-maxAge)

        for folder in folders {
            guard FilenameSanitizer.isContained(folder, inside: filesDirectory) else { continue }
            if activeIDs.contains(folder.lastPathComponent) { continue }
            let modified = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, modified < cutoff {
                try? fm.removeItem(at: folder)
            }
        }
    }

    // MARK: - Private Helpers

    private func appendItemToManifest(_ item: ShareHandoffItem) throws {
        try ensureDirectoriesExist()
        let coordinator = NSFileCoordinator()
        var coordinationError: NSError?
        var writeError: Error?

        coordinator.coordinate(writingItemAt: manifestURL, options: .forMerging, error: &coordinationError) { url in
            var existing = Self.readManifestUnlocked(at: url)
            existing.append(item)
            do {
                try Self.writeManifestUnlocked(existing, to: url)
            } catch {
                writeError = error
            }
        }

        if let coordinationError {
            throw coordinationError
        }
        if let writeError {
            throw writeError
        }
    }

    private static func readManifestUnlocked(at url: URL) -> [ShareHandoffItem] {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            return []
        }
        return (try? JSONDecoder().decode([ShareHandoffItem].self, from: data)) ?? []
    }

    private static func writeManifestUnlocked(_ items: [ShareHandoffItem], to url: URL) throws {
        let data = try JSONEncoder().encode(items)
        try data.write(to: url, options: .atomic)
    }

    /// Attempts an APFS clone / kernel copy first; falls back to bounded 64 KiB chunked streaming
    /// when copying across security-scoped or virtual file provider boundaries.
    private static func streamCopyFile(from sourceURL: URL, to destinationURL: URL) throws {
        let fm = FileManager.default
        do {
            try fm.copyItem(at: sourceURL, to: destinationURL)
            return
        } catch {
            // Fall through to bounded-RAM FileHandle stream copy.
            try? fm.removeItem(at: destinationURL)
        }

        guard fm.createFile(atPath: destinationURL.path, contents: nil) else {
            throw ShareHandoffError.containerUnavailable
        }

        let reader = try FileHandle(forReadingFrom: sourceURL)
        defer { try? reader.close() }
        let writer = try FileHandle(forWritingTo: destinationURL)
        defer { try? writer.close() }

        while true {
            let chunk: Data? = try autoreleasepool {
                try reader.read(upToCount: streamCopyChunkSize)
            }
            guard let chunk, !chunk.isEmpty else { break }
            try writer.write(contentsOf: chunk)
        }
    }

    private static func mimeType(forFilename filename: String) -> String {
        let ext = (filename as NSString).pathExtension.lowercased()
        if !ext.isEmpty, let type = UTType(filenameExtension: ext), let mime = type.preferredMIMEType {
            return mime
        }
        return "application/octet-stream"
    }

    private static func truncateUTF8(_ input: String, maxBytes: Int) -> String {
        if input.utf8.count <= maxBytes {
            return input
        }
        var result = ""
        var count = 0
        for ch in input {
            let len = String(ch).utf8.count
            if count + len > maxBytes { break }
            result.append(ch)
            count += len
        }
        return result
    }
}
