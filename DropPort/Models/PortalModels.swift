import Foundation
import UniformTypeIdentifiers

// MARK: - Domain Models

nonisolated struct SharedFileItem: Identifiable, Hashable, Sendable {
    let id: UUID
    let fileURL: URL
    let displayName: String
    let fileSize: Int64
    let mimeType: String
    let addedAt: Date
    let isTemporaryStaged: Bool
    var downloadCount: Int

    init(
        id: UUID = UUID(),
        fileURL: URL,
        displayName: String,
        fileSize: Int64,
        mimeType: String,
        addedAt: Date = Date(),
        isTemporaryStaged: Bool = true,
        downloadCount: Int = 0
    ) {
        self.id = id
        self.fileURL = fileURL
        self.displayName = displayName
        self.fileSize = fileSize
        self.mimeType = mimeType
        self.addedAt = addedAt
        self.isTemporaryStaged = isTemporaryStaged
        self.downloadCount = downloadCount
    }

    var fileExtension: String {
        (displayName as NSString).pathExtension.lowercased()
    }

    var formattedSize: String {
        DropPortFormatters.byteCount(fileSize)
    }

    var symbolName: String {
        DropPortFileMetadata.symbolName(forFilename: displayName, mimeType: mimeType)
    }
}

nonisolated struct ReceivedFileItem: Identifiable, Hashable, Sendable {
    let id: UUID
    let fileURL: URL
    let displayName: String
    let fileSize: Int64
    let mimeType: String
    let receivedAt: Date
    var savedToPhotos: Bool

    init(
        id: UUID = UUID(),
        fileURL: URL,
        displayName: String,
        fileSize: Int64,
        mimeType: String,
        receivedAt: Date = Date(),
        savedToPhotos: Bool = false
    ) {
        self.id = id
        self.fileURL = fileURL
        self.displayName = displayName
        self.fileSize = fileSize
        self.mimeType = mimeType
        self.receivedAt = receivedAt
        self.savedToPhotos = savedToPhotos
    }

    var formattedSize: String {
        DropPortFormatters.byteCount(fileSize)
    }

    var symbolName: String {
        DropPortFileMetadata.symbolName(forFilename: displayName, mimeType: mimeType)
    }

    var isImage: Bool {
        DropPortFileMetadata.isImage(filename: displayName, mimeType: mimeType)
    }

    var isVideo: Bool {
        DropPortFileMetadata.isVideo(filename: displayName, mimeType: mimeType)
    }

    var canSaveToPhotos: Bool {
        isImage || isVideo
    }
}

nonisolated enum TransferDirection: String, Codable, Hashable, Sendable {
    case toBrowser
    case fromBrowser
}

nonisolated enum TransferStatus: String, Codable, Hashable, Sendable {
    case active
    case completed
    case failed
    case cancelled
}

nonisolated struct ActiveTransfer: Identifiable, Hashable, Sendable {
    let id: UUID
    let filename: String
    let direction: TransferDirection
    let totalBytes: Int64
    var completedBytes: Int64
    var bytesPerSecond: Double
    let startedAt: Date
    var status: TransferStatus

    init(
        id: UUID = UUID(),
        filename: String,
        direction: TransferDirection,
        totalBytes: Int64,
        completedBytes: Int64 = 0,
        bytesPerSecond: Double = 0,
        startedAt: Date = Date(),
        status: TransferStatus = .active
    ) {
        self.id = id
        self.filename = filename
        self.direction = direction
        self.totalBytes = totalBytes
        self.completedBytes = completedBytes
        self.bytesPerSecond = bytesPerSecond
        self.startedAt = startedAt
        self.status = status
    }

    var progress: Double {
        guard totalBytes > 0 else { return status == .completed ? 1.0 : 0.0 }
        return min(max(Double(completedBytes) / Double(totalBytes), 0.0), 1.0)
    }

    var formattedProgressDetail: String {
        let completed = DropPortFormatters.byteCount(completedBytes)
        let total = DropPortFormatters.byteCount(totalBytes)
        if bytesPerSecond > 1 {
            return "\(completed) / \(total) · \(DropPortFormatters.speed(bytesPerSecond))"
        }
        return "\(completed) / \(total)"
    }
}

nonisolated enum ClipboardOrigin: String, Codable, Hashable, Sendable {
    case iphone
    case browser
}

nonisolated struct ClipboardEntry: Identifiable, Hashable, Codable, Sendable {
    let id: UUID
    let text: String
    let origin: ClipboardOrigin
    let createdAt: Date

    init(
        id: UUID = UUID(),
        text: String,
        origin: ClipboardOrigin,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.text = text
        self.origin = origin
        self.createdAt = createdAt
    }

    var detectedURL: URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains(" "),
              !trimmed.contains("\n"),
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              url.host != nil else {
            return nil
        }
        return url
    }
}

nonisolated enum PortalLifecycleState: Equatable, Sendable {
    case stopped
    case starting
    case running(port: UInt16)
    case failed(String)

    var isRunning: Bool {
        if case .running = self { return true }
        return false
    }

    var port: UInt16? {
        if case .running(let port) = self { return port }
        return nil
    }
}

// MARK: - Server Snapshot & Wire DTOs

nonisolated struct PortalStateSnapshot: Sendable {
    let revision: UInt64
    let deviceName: String
    let sharedFiles: [SharedFileItem]
    let receivedFiles: [ReceivedFileItem]
    let clipboard: [ClipboardEntry]
}

nonisolated struct PortalSharedFileDTO: Codable, Sendable {
    let id: String
    let name: String
    let size: Int64
    let mimeType: String
    let addedAt: Double
    let downloads: Int
    let downloadPath: String
}

nonisolated struct PortalReceivedFileDTO: Codable, Sendable {
    let id: String
    let name: String
    let size: Int64
    let mimeType: String
    let receivedAt: Double
}

nonisolated struct PortalClipboardDTO: Codable, Sendable {
    let id: String
    let text: String
    let origin: String
    let createdAt: Double
}

nonisolated struct PortalStateResponseDTO: Codable, Sendable {
    let revision: UInt64
    let deviceName: String
    let sharedFiles: [PortalSharedFileDTO]
    let receivedFiles: [PortalReceivedFileDTO]
    let clipboard: [PortalClipboardDTO]
}

nonisolated struct AuthRequestDTO: Codable, Sendable {
    let token: String?
    let pin: String?
}

nonisolated struct AuthResponseDTO: Codable, Sendable {
    let authenticated: Bool
    let deviceName: String
}

nonisolated struct ClipboardPostDTO: Codable, Sendable {
    let text: String
}

nonisolated struct UploadSuccessDTO: Codable, Sendable {
    let id: String
    let name: String
    let size: Int64
}

nonisolated struct ErrorResponseDTO: Codable, Sendable {
    let error: String
    let retryAfter: Int?
}

// MARK: - Metadata & Formatting Helpers

nonisolated enum DropPortFileMetadata {
    static func mimeType(forFilename filename: String) -> String {
        let ext = (filename as NSString).pathExtension.lowercased()
        if !ext.isEmpty, let type = UTType(filenameExtension: ext), let mime = type.preferredMIMEType {
            return mime
        }
        return "application/octet-stream"
    }

    static func isImage(filename: String, mimeType: String) -> Bool {
        if mimeType.lowercased().hasPrefix("image/") { return true }
        let ext = (filename as NSString).pathExtension.lowercased()
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else { return false }
        return type.conforms(to: .image)
    }

    static func isVideo(filename: String, mimeType: String) -> Bool {
        if mimeType.lowercased().hasPrefix("video/") { return true }
        let ext = (filename as NSString).pathExtension.lowercased()
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else { return false }
        return type.conforms(to: .movie) || type.conforms(to: .video)
    }

    static func symbolName(forFilename filename: String, mimeType: String) -> String {
        let ext = (filename as NSString).pathExtension.lowercased()
        if let type = UTType(filenameExtension: ext) {
            if type.conforms(to: .image) { return "photo" }
            if type.conforms(to: .movie) || type.conforms(to: .video) { return "film" }
            if type.conforms(to: .audio) { return "waveform" }
            if type.conforms(to: .pdf) { return "doc.richtext" }
            if type.conforms(to: .archive) { return "doc.zipper" }
            if type.conforms(to: .sourceCode) { return "chevron.left.forwardslash.chevron.right" }
            if type.conforms(to: .spreadsheet) { return "tablecells" }
            if type.conforms(to: .presentation) { return "rectangle.on.rectangle" }
            if type.conforms(to: .plainText) || type.conforms(to: .text) { return "doc.text" }
        }
        if mimeType.hasPrefix("image/") { return "photo" }
        if mimeType.hasPrefix("video/") { return "film" }
        if mimeType.hasPrefix("audio/") { return "waveform" }
        return "doc"
    }
}

nonisolated enum DropPortFormatters {
    static func byteCount(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }

    static func speed(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond.isFinite, bytesPerSecond > 0 else { return "0 KB/s" }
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
}
