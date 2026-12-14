import Foundation
import SwiftData

@Model
final class TransferHistoryRecord {
    var id: UUID
    var filename: String
    var directionRawValue: String
    var fileSize: Int64
    var timestamp: Date
    var statusRawValue: String

    init(
        id: UUID = UUID(),
        filename: String,
        direction: TransferDirection,
        fileSize: Int64,
        timestamp: Date = Date(),
        status: TransferStatus
    ) {
        self.id = id
        self.filename = filename
        self.directionRawValue = direction.rawValue
        self.fileSize = max(0, fileSize)
        self.timestamp = timestamp
        self.statusRawValue = status.rawValue
    }

    var direction: TransferDirection {
        TransferDirection(rawValue: directionRawValue) ?? .fromBrowser
    }

    var status: TransferStatus {
        TransferStatus(rawValue: statusRawValue) ?? .completed
    }

    var formattedSize: String {
        DropPortFormatters.byteCount(fileSize)
    }

    var symbolName: String {
        DropPortFileMetadata.symbolName(
            forFilename: filename,
            mimeType: DropPortFileMetadata.mimeType(forFilename: filename)
        )
    }
}

/// Lightweight local-only SwiftData store for completed, cancelled, and failed transfer history.
@MainActor
final class TransferHistoryStore {
    static let maxStoredRecords = 200

    let container: ModelContainer
    let isInMemory: Bool

    init(inMemory: Bool = false) {
        let schema = Schema([TransferHistoryRecord.self])
        if !inMemory {
            let persistentConfig = ModelConfiguration(
                schema: schema,
                isStoredInMemoryOnly: false,
                groupContainer: .none
            )
            if let persistentContainer = try? ModelContainer(for: schema, configurations: [persistentConfig]) {
                self.container = persistentContainer
                self.isInMemory = false
                return
            }
        }

        let memoryConfig = ModelConfiguration(
            schema: schema,
            isStoredInMemoryOnly: true,
            groupContainer: .none
        )
        do {
            self.container = try ModelContainer(for: schema, configurations: [memoryConfig])
            self.isInMemory = true
        } catch {
            fatalError("Failed to initialize TransferHistoryStore ModelContainer: \(error)")
        }
    }

    var context: ModelContext {
        container.mainContext
    }

    func record(
        id: UUID = UUID(),
        filename: String,
        direction: TransferDirection,
        fileSize: Int64,
        status: TransferStatus,
        timestamp: Date = Date()
    ) {
        let entry = TransferHistoryRecord(
            id: id,
            filename: filename,
            direction: direction,
            fileSize: fileSize,
            timestamp: timestamp,
            status: status
        )
        context.insert(entry)
        pruneOverflowIfNeeded()
        try? context.save()
    }

    func fetchAll() -> [TransferHistoryRecord] {
        let descriptor = FetchDescriptor<TransferHistoryRecord>(
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    func clearAll() {
        do {
            try context.delete(model: TransferHistoryRecord.self)
            try context.save()
        } catch {
            let existing = fetchAll()
            for record in existing {
                context.delete(record)
            }
            try? context.save()
        }
    }

    private func pruneOverflowIfNeeded() {
        let all = fetchAll()
        guard all.count > Self.maxStoredRecords else { return }
        for stale in all.dropFirst(Self.maxStoredRecords) {
            context.delete(stale)
        }
    }
}
