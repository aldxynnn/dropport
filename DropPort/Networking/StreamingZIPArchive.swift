import Foundation

// MARK: - IEEE 802.3 CRC32

nonisolated struct CRC32Hasher: Sendable {
    private static let table: [UInt32] = {
        (0..<256).map { index -> UInt32 in
            var value = UInt32(index)
            for _ in 0..<8 {
                if (value & 1) != 0 {
                    value = 0xEDB8_8320 ^ (value >> 1)
                } else {
                    value >>= 1
                }
            }
            return value
        }
    }()

    private var state: UInt32 = 0xFFFF_FFFF

    init() {}

    mutating func update(_ data: Data) {
        let lookup = Self.table
        var crc = state
        data.withUnsafeBytes { rawBuffer in
            for byte in rawBuffer {
                let tableIndex = Int((crc ^ UInt32(byte)) & 0xFF)
                crc = (crc >> 8) ^ lookup[tableIndex]
            }
        }
        state = crc
    }

    var checksum: UInt32 {
        ~state
    }

    static func checksum(_ data: Data) -> UInt32 {
        var hasher = CRC32Hasher()
        hasher.update(data)
        return hasher.checksum
    }
}

// MARK: - Streaming ZIP Models & Errors

nonisolated enum ZIPArchiveError: Error, Equatable, Sendable {
    case emptyArchive
    case fileUnreadable(String)
    case archiveExceedsSizeLimit
    case unexpectedFileSizeChange
}

nonisolated struct ZIPArchiveEntrySource: Sendable {
    let id: UUID
    let fileURL: URL
    let displayName: String
    let modifiedAt: Date

    init(
        id: UUID = UUID(),
        fileURL: URL,
        displayName: String,
        modifiedAt: Date = Date()
    ) {
        self.id = id
        self.fileURL = fileURL
        self.displayName = displayName
        self.modifiedAt = modifiedAt
    }
}

nonisolated struct PlannedZIPEntry: Equatable, Sendable {
    let sourceID: UUID
    let fileURL: URL
    let archiveName: String
    let archiveNameUTF8: Data
    let fileSize: Int64
    let localHeaderOffset: UInt32
    let dosTime: UInt16
    let dosDate: UInt16
}

// MARK: - Pure-Swift Streaming ZIP Producer (STORE Method + CRC32)

/// Zero-dependency, constant-memory streaming ZIP writer using `STORE` (method 0), UTF-8 filenames
/// (flag bit 11), and streaming Data Descriptors (flag bit 3) so multi-file downloads start immediately
/// with an exact upfront `Content-Length` and flat RAM usage.
nonisolated final class StreamingZIPProducer: @unchecked Sendable {
    static let localFileHeaderSignature: UInt32 = 0x0403_4B50
    static let dataDescriptorSignature: UInt32 = 0x0807_4B50
    static let centralDirectorySignature: UInt32 = 0x0201_4B50
    static let endOfCentralDirectorySignature: UInt32 = 0x0605_4B50

    /// General purpose bit flag: bit 3 (Data Descriptor follows file data) | bit 11 (UTF-8 encoding).
    static let generalPurposeFlag: UInt16 = 0x0808
    static let versionNeededToExtract: UInt16 = 20
    static let versionMadeByUnix: UInt16 = 0x0314
    static let compressionMethodStore: UInt16 = 0
    static let unixRegularFileExternalAttrs: UInt32 = UInt32(0o100644) << 16

    private static let localHeaderFixedBytes: Int64 = 30
    private static let dataDescriptorBytes: Int64 = 16
    private static let centralDirectoryFixedBytes: Int64 = 46
    private static let endOfCentralDirectoryBytes: Int64 = 22

    private struct CompletedEntryRecord {
        let entry: PlannedZIPEntry
        let crc32: UInt32
    }

    let entries: [PlannedZIPEntry]
    let totalArchiveBytes: Int64
    let totalPayloadBytes: Int64
    let centralDirectoryOffset: UInt32
    let centralDirectorySize: UInt32

    private var currentEntryIndex = 0
    private var activeEntryOpened = false
    private var activeFileHandle: FileHandle?
    private var activeEntryRemainingBytes: Int64 = 0
    private var activeCRC32 = CRC32Hasher()
    private var completedRecords: [CompletedEntryRecord] = []
    private var pendingBytes = Data()
    private var pendingOffset = 0
    private var emittedCentralDirectory = false
    private var isClosed = false

    init(sources: [ZIPArchiveEntrySource]) throws {
        guard !sources.isEmpty else {
            throw ZIPArchiveError.emptyArchive
        }
        guard sources.count <= Int(UInt16.max) else {
            throw ZIPArchiveError.archiveExceedsSizeLimit
        }

        let fm = FileManager.default
        let maxUInt32 = Int64(UInt32.max)
        var planned: [PlannedZIPEntry] = []
        planned.reserveCapacity(sources.count)

        var usedLowercasedNames: Set<String> = []
        var runningOffset: Int64 = 0
        var payloadTotal: Int64 = 0
        var centralDirTotal: Int64 = 0

        for source in sources {
            guard fm.fileExists(atPath: source.fileURL.path),
                  let attrs = try? fm.attributesOfItem(atPath: source.fileURL.path),
                  (attrs[.type] as? FileAttributeType) == .typeRegular,
                  let fileSize = (attrs[.size] as? NSNumber)?.int64Value,
                  fileSize >= 0 else {
                throw ZIPArchiveError.fileUnreadable(source.displayName)
            }

            guard fileSize <= maxUInt32, runningOffset <= maxUInt32 else {
                throw ZIPArchiveError.archiveExceedsSizeLimit
            }

            let safeUniqueName = Self.uniquePathSafeEntryName(
                for: source.displayName,
                usedLowercasedNames: &usedLowercasedNames
            )
            let nameUTF8 = Data(safeUniqueName.utf8)
            guard nameUTF8.count <= Int(UInt16.max) else {
                throw ZIPArchiveError.archiveExceedsSizeLimit
            }

            let (dosTime, dosDate) = Self.dosDateTime(for: source.modifiedAt)
            let entry = PlannedZIPEntry(
                sourceID: source.id,
                fileURL: source.fileURL,
                archiveName: safeUniqueName,
                archiveNameUTF8: nameUTF8,
                fileSize: fileSize,
                localHeaderOffset: UInt32(runningOffset),
                dosTime: dosTime,
                dosDate: dosDate
            )
            planned.append(entry)

            let localSectionSize = Self.localHeaderFixedBytes
                + Int64(nameUTF8.count)
                + fileSize
                + Self.dataDescriptorBytes
            runningOffset += localSectionSize
            payloadTotal += fileSize
            centralDirTotal += Self.centralDirectoryFixedBytes + Int64(nameUTF8.count)

            let projectedTotal = runningOffset + centralDirTotal + Self.endOfCentralDirectoryBytes
            guard runningOffset <= maxUInt32,
                  centralDirTotal <= maxUInt32,
                  projectedTotal <= maxUInt32 else {
                throw ZIPArchiveError.archiveExceedsSizeLimit
            }
        }

        self.entries = planned
        self.totalPayloadBytes = payloadTotal
        self.centralDirectoryOffset = UInt32(runningOffset)
        self.centralDirectorySize = UInt32(centralDirTotal)
        self.totalArchiveBytes = runningOffset + centralDirTotal + Self.endOfCentralDirectoryBytes
        self.completedRecords.reserveCapacity(planned.count)
    }

    deinit {
        close()
    }

    var includedSourceIDs: [UUID] {
        entries.map(\.sourceID)
    }

    /// Produces the next chunk of ZIP bytes up to `maxBytes`. Returns `nil` when the archive is complete.
    func nextChunk(maxBytes: Int) throws -> Data? {
        guard !isClosed else { return nil }
        let limit = max(1, maxBytes)
        var output = Data()
        output.reserveCapacity(min(limit, 128 * 1024))

        while output.count < limit {
            if pendingOffset < pendingBytes.count {
                let available = pendingBytes.count - pendingOffset
                let toTake = min(available, limit - output.count)
                let sliceStart = pendingBytes.startIndex + pendingOffset
                output.append(pendingBytes[sliceStart..<(sliceStart + toTake)])
                pendingOffset += toTake
                if pendingOffset >= pendingBytes.count {
                    pendingBytes.removeAll(keepingCapacity: true)
                    pendingOffset = 0
                }
                continue
            }

            if currentEntryIndex < entries.count {
                let entry = entries[currentEntryIndex]

                if !activeEntryOpened {
                    // Emit Local File Header for this entry.
                    enqueuePending(Self.buildLocalFileHeader(for: entry))
                    activeEntryOpened = true
                    activeEntryRemainingBytes = entry.fileSize
                    activeCRC32 = CRC32Hasher()

                    if entry.fileSize > 0 {
                        do {
                            activeFileHandle = try FileHandle(forReadingFrom: entry.fileURL)
                        } catch {
                            close()
                            throw ZIPArchiveError.fileUnreadable(entry.archiveName)
                        }
                    }
                    continue
                }

                if activeEntryRemainingBytes > 0 {
                    guard let handle = activeFileHandle else {
                        close()
                        throw ZIPArchiveError.fileUnreadable(entry.archiveName)
                    }
                    let room = limit - output.count
                    let toRead = Int(min(Int64(room), activeEntryRemainingBytes))
                    let fileData: Data? = try autoreleasepool {
                        try handle.read(upToCount: toRead)
                    }
                    guard let fileData, !fileData.isEmpty else {
                        close()
                        throw ZIPArchiveError.unexpectedFileSizeChange
                    }

                    activeCRC32.update(fileData)
                    output.append(fileData)
                    activeEntryRemainingBytes -= Int64(fileData.count)
                    continue
                }

                // Current file data is complete: close handle and emit Data Descriptor.
                if let handle = activeFileHandle {
                    try? handle.close()
                    activeFileHandle = nil
                }
                let finalCRC = activeCRC32.checksum
                enqueuePending(Self.buildDataDescriptor(crc32: finalCRC, size: UInt32(entry.fileSize)))
                completedRecords.append(CompletedEntryRecord(entry: entry, crc32: finalCRC))
                activeEntryOpened = false
                currentEntryIndex += 1
                continue
            }

            if !emittedCentralDirectory {
                var trailer = Data()
                trailer.reserveCapacity(Int(centralDirectorySize) + Int(Self.endOfCentralDirectoryBytes))
                for record in completedRecords {
                    trailer.append(Self.buildCentralDirectoryHeader(for: record.entry, crc32: record.crc32))
                }
                trailer.append(
                    Self.buildEndOfCentralDirectory(
                        entryCount: UInt16(completedRecords.count),
                        centralDirectorySize: centralDirectorySize,
                        centralDirectoryOffset: centralDirectoryOffset
                    )
                )
                enqueuePending(trailer)
                emittedCentralDirectory = true
                continue
            }

            // Everything emitted and drained.
            break
        }

        if output.isEmpty {
            close()
            return nil
        }
        return output
    }

    func close() {
        isClosed = true
        if let handle = activeFileHandle {
            try? handle.close()
            activeFileHandle = nil
        }
        pendingBytes.removeAll(keepingCapacity: false)
        pendingOffset = 0
    }

    // MARK: - Path-Safe Unique Archive Naming

    /// Sanitizes an untrusted filename into a flat, Zip-Slip-safe archive entry name and guarantees
    /// case-insensitive uniqueness inside the archive.
    static func uniquePathSafeEntryName(
        for rawName: String,
        usedLowercasedNames: inout Set<String>
    ) -> String {
        let baseSafe = FilenameSanitizer.sanitize(rawName, fallbackBase: "file")
        let lowerBase = baseSafe.lowercased()
        if !usedLowercasedNames.contains(lowerBase) {
            usedLowercasedNames.insert(lowerBase)
            return baseSafe
        }

        let nsName = baseSafe as NSString
        let ext = nsName.pathExtension
        let stem = ext.isEmpty ? baseSafe : nsName.deletingPathExtension

        for index in 2...99_999 {
            let candidate = ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)"
            let lower = candidate.lowercased()
            if !usedLowercasedNames.contains(lower) {
                usedLowercasedNames.insert(lower)
                return candidate
            }
        }

        let fallback = ext.isEmpty
            ? "\(stem)-\(UUID().uuidString.prefix(6))"
            : "\(stem)-\(UUID().uuidString.prefix(6)).\(ext)"
        usedLowercasedNames.insert(fallback.lowercased())
        return fallback
    }

    // MARK: - Binary ZIP Record Builders (Little-Endian)

    private func enqueuePending(_ data: Data) {
        if pendingOffset >= pendingBytes.count {
            pendingBytes = data
            pendingOffset = 0
        } else {
            pendingBytes.append(data)
        }
    }

    private static func buildLocalFileHeader(for entry: PlannedZIPEntry) -> Data {
        var data = Data()
        data.reserveCapacity(Int(localHeaderFixedBytes) + entry.archiveNameUTF8.count)
        data.appendLittleEndian(localFileHeaderSignature)
        data.appendLittleEndian(versionNeededToExtract)
        data.appendLittleEndian(generalPurposeFlag)
        data.appendLittleEndian(compressionMethodStore)
        data.appendLittleEndian(entry.dosTime)
        data.appendLittleEndian(entry.dosDate)
        data.appendLittleEndian(UInt32(0)) // CRC-32 written in Data Descriptor
        data.appendLittleEndian(UInt32(0)) // Compressed size written in Data Descriptor
        data.appendLittleEndian(UInt32(0)) // Uncompressed size written in Data Descriptor
        data.appendLittleEndian(UInt16(entry.archiveNameUTF8.count))
        data.appendLittleEndian(UInt16(0)) // Extra field length
        data.append(entry.archiveNameUTF8)
        return data
    }

    private static func buildDataDescriptor(crc32: UInt32, size: UInt32) -> Data {
        var data = Data()
        data.reserveCapacity(Int(dataDescriptorBytes))
        data.appendLittleEndian(dataDescriptorSignature)
        data.appendLittleEndian(crc32)
        data.appendLittleEndian(size) // Compressed size (STORE == uncompressed)
        data.appendLittleEndian(size) // Uncompressed size
        return data
    }

    private static func buildCentralDirectoryHeader(for entry: PlannedZIPEntry, crc32: UInt32) -> Data {
        var data = Data()
        data.reserveCapacity(Int(centralDirectoryFixedBytes) + entry.archiveNameUTF8.count)
        let size32 = UInt32(entry.fileSize)
        data.appendLittleEndian(centralDirectorySignature)
        data.appendLittleEndian(versionMadeByUnix)
        data.appendLittleEndian(versionNeededToExtract)
        data.appendLittleEndian(generalPurposeFlag)
        data.appendLittleEndian(compressionMethodStore)
        data.appendLittleEndian(entry.dosTime)
        data.appendLittleEndian(entry.dosDate)
        data.appendLittleEndian(crc32)
        data.appendLittleEndian(size32) // Compressed size
        data.appendLittleEndian(size32) // Uncompressed size
        data.appendLittleEndian(UInt16(entry.archiveNameUTF8.count))
        data.appendLittleEndian(UInt16(0)) // Extra field length
        data.appendLittleEndian(UInt16(0)) // File comment length
        data.appendLittleEndian(UInt16(0)) // Disk number start
        data.appendLittleEndian(UInt16(0)) // Internal file attributes
        data.appendLittleEndian(unixRegularFileExternalAttrs)
        data.appendLittleEndian(entry.localHeaderOffset)
        data.append(entry.archiveNameUTF8)
        return data
    }

    private static func buildEndOfCentralDirectory(
        entryCount: UInt16,
        centralDirectorySize: UInt32,
        centralDirectoryOffset: UInt32
    ) -> Data {
        var data = Data()
        data.reserveCapacity(Int(endOfCentralDirectoryBytes))
        data.appendLittleEndian(endOfCentralDirectorySignature)
        data.appendLittleEndian(UInt16(0)) // Disk number
        data.appendLittleEndian(UInt16(0)) // Start disk
        data.appendLittleEndian(entryCount)
        data.appendLittleEndian(entryCount)
        data.appendLittleEndian(centralDirectorySize)
        data.appendLittleEndian(centralDirectoryOffset)
        data.appendLittleEndian(UInt16(0)) // Comment length
        return data
    }

    private static func dosDateTime(for date: Date) -> (time: UInt16, date: UInt16) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)

        let year = min(max(components.year ?? 1980, 1980), 2107)
        let month = min(max(components.month ?? 1, 1), 12)
        let day = min(max(components.day ?? 1, 1), 31)
        let hour = min(max(components.hour ?? 0, 0), 23)
        let minute = min(max(components.minute ?? 0, 0), 59)
        let second = min(max(components.second ?? 0, 0), 59)

        let dosTime = UInt16((hour << 11) | (minute << 5) | (second >> 1))
        let dosDate = UInt16(((year - 1980) << 9) | (month << 5) | day)
        return (dosTime, dosDate)
    }
}

private extension Data {
    nonisolated mutating func appendLittleEndian(_ value: UInt16) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    nonisolated mutating func appendLittleEndian(_ value: UInt32) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }
}
