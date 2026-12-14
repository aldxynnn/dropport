import Foundation
import Network
import os

nonisolated enum PortalStorageError: Error, Sendable {
    case insufficientDiskSpace(required: Int64, available: Int64)
    case pathTraversalBlocked
    case fileNotAccessible
}

nonisolated struct PreparedUpload: Sendable {
    let tempURL: URL
    let sanitizedFilename: String
}

nonisolated struct LocalHTTPServerHandlers: Sendable {
    let authenticator: SessionAuthenticator
    let portalHTMLData: Data
    let stateSnapshot: @Sendable () async -> PortalStateSnapshot
    let allSharedFiles: @Sendable () async -> [SharedFileItem]
    let lookupSharedFile: @Sendable (UUID) async -> SharedFileItem?
    let recordDownloadCompleted: @Sendable (UUID) async -> Void
    let recordArchiveDownloadCompleted: @Sendable ([UUID]) async -> Void
    let prepareUploadDestination: @Sendable (_ sanitizedFilename: String, _ expectedBytes: Int64) throws -> PreparedUpload
    let finalizeUpload: @Sendable (_ tempURL: URL, _ sanitizedFilename: String, _ byteCount: Int64) async throws -> ReceivedFileItem
    let addClipboardText: @Sendable (_ text: String) async -> ClipboardEntry
    let onTransferUpdate: @Sendable (ActiveTransfer) -> Void
    let onPeerActivity: @Sendable (_ remoteAddress: String) -> Void
}

/// Manages a single HTTP/1.1 connection on its own serial `DispatchQueue`.
/// Large uploads stream directly from socket chunks to disk; large downloads stream
/// from disk to socket using `NWConnection` `.contentProcessed` backpressure.
nonisolated final class HTTPConnectionHandler: @unchecked Sendable {
    static let maxAuthBodyBytes: Int64 = 4 * 1024
    static let maxJSONBodyBytes: Int64 = 64 * 1024
    static let maxUploadBytes: Int64 = 10 * 1024 * 1024 * 1024 // 10 GiB
    static let uploadChunkSize = 64 * 1024
    static let downloadChunkSize = 128 * 1024
    static let headerTimeoutSeconds: TimeInterval = 15

    let id = UUID()

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let handlers: LocalHTTPServerHandlers
    private let onComplete: @Sendable (UUID) -> Void
    private let remoteAddress: String
    private let logger = Logger(subsystem: "com.aldxynnn.DropPort", category: "HTTPConnection")

    // Mutable state accessed exclusively on `queue`.
    private var isClosed = false
    private var headerBuffer = Data()
    private var headerTimeoutWorkItem: DispatchWorkItem?
    private var activeUploadHandle: FileHandle?
    private var activeUploadTempURL: URL?
    private var activeUploadTransfer: ActiveTransfer?
    private var isFinalizingUpload = false
    private var activeDownloadHandle: FileHandle?
    private var activeArchiveProducer: StreamingZIPProducer?
    private var activeDownloadTransfer: ActiveTransfer?

    init(
        connection: NWConnection,
        handlers: LocalHTTPServerHandlers,
        onComplete: @escaping @Sendable (UUID) -> Void
    ) {
        self.connection = connection
        self.queue = DispatchQueue(label: "com.dropport.http.conn.\(id.uuidString.prefix(8))", qos: .userInitiated)
        self.handlers = handlers
        self.onComplete = onComplete
        self.remoteAddress = Self.extractRemoteHost(from: connection.endpoint)
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.scheduleHeaderTimeout()
                self.receiveHeaderChunk()
            case .failed, .cancelled:
                self.finish(cancelledByPeer: true)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    func cancel() {
        queue.async { [weak self] in
            self?.finish(cancelledByPeer: true)
        }
    }

    // MARK: - Header Reading

    private func scheduleHeaderTimeout() {
        cancelHeaderTimeout()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, !self.isClosed else { return }
            self.finish(cancelledByPeer: true)
        }
        headerTimeoutWorkItem = workItem
        queue.asyncAfter(deadline: .now() + Self.headerTimeoutSeconds, execute: workItem)
    }

    private func cancelHeaderTimeout() {
        headerTimeoutWorkItem?.cancel()
        headerTimeoutWorkItem = nil
    }

    private func receiveHeaderChunk() {
        guard !isClosed else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] content, _, isComplete, error in
            guard let self, !self.isClosed else { return }

            if let error {
                self.logger.debug("Header receive error: \(error.localizedDescription, privacy: .public)")
                self.finish(cancelledByPeer: true)
                return
            }

            if let content, !content.isEmpty {
                self.headerBuffer.append(content)
            }

            do {
                if let bodyStartIndex = try HTTPRequestParser.findBodyStartIndex(in: self.headerBuffer) {
                    self.cancelHeaderTimeout()
                    let headerData = self.headerBuffer.subdata(in: self.headerBuffer.startIndex..<bodyStartIndex)
                    let bodyPrefix = bodyStartIndex < self.headerBuffer.endIndex
                        ? self.headerBuffer.subdata(in: bodyStartIndex..<self.headerBuffer.endIndex)
                        : Data()
                    // Release header buffer immediately before streaming any body.
                    self.headerBuffer = Data()

                    let request = try HTTPRequestParser.parseHeaderBlock(headerData)
                    self.routeRequest(request, bodyPrefix: bodyPrefix)
                    return
                }
            } catch let parseError as HTTPParseError {
                self.cancelHeaderTimeout()
                self.headerBuffer = Data()
                let response = HTTPResponseBuilder.buildErrorResponse(
                    status: parseError.httpStatus,
                    message: parseError.httpStatus.reasonPhrase
                )
                self.sendAndClose(response)
                return
            } catch {
                self.cancelHeaderTimeout()
                self.headerBuffer = Data()
                let response = HTTPResponseBuilder.buildErrorResponse(
                    status: .badRequest,
                    message: "Malformed HTTP request."
                )
                self.sendAndClose(response)
                return
            }

            if isComplete {
                self.finish(cancelledByPeer: true)
                return
            }

            self.receiveHeaderChunk()
        }
    }

    // MARK: - Routing

    private func routeRequest(_ request: HTTPRequestHeader, bodyPrefix: Data) {
        // Public routes (no sensitive data): portal HTML shell & auth endpoints.
        if (request.method == .get || request.method == .head),
           (request.path == "/" || request.path == "/index.html") {
            let html = handlers.portalHTMLData
            if request.method == .head {
                let header = HTTPResponseBuilder.buildHeaderData(
                    status: .ok,
                    contentType: "text/html; charset=utf-8",
                    contentLength: Int64(html.count),
                    includePortalCSP: true
                )
                sendAndClose(header)
            } else {
                let response = HTTPResponseBuilder.buildResponse(
                    status: .ok,
                    contentType: "text/html; charset=utf-8",
                    body: html,
                    includePortalCSP: true
                )
                sendAndClose(response)
            }
            return
        }

        if request.method == .post && request.path == "/api/auth" {
            handleAuthRequest(request, bodyPrefix: bodyPrefix)
            return
        }

        if request.method == .post && request.path == "/api/logout" {
            let response = HTTPResponseBuilder.buildJSONResponse(
                status: .ok,
                value: ["ok": true],
                extraHeaders: [HTTPResponseBuilder.clearSessionCookieHeader()]
            )
            sendAndClose(response)
            return
        }

        // Everything else strictly requires a verified session cookie or Bearer token.
        guard handlers.authenticator.isAuthorized(
            cookieHeader: request.header("cookie"),
            authorizationHeader: request.header("authorization")
        ) else {
            let response = HTTPResponseBuilder.buildErrorResponse(
                status: .unauthorized,
                message: "Authentication required. Scan the QR code or enter the 6-digit PIN."
            )
            sendAndClose(response)
            return
        }

        handlers.onPeerActivity(remoteAddress)

        switch (request.method, request.path) {
        case (.get, "/api/state"):
            handleStateRequest(request)
        case (.put, "/api/upload"):
            handleUploadRequest(request, bodyPrefix: bodyPrefix)
        case (.post, "/api/clipboard"):
            handleClipboardPostRequest(request, bodyPrefix: bodyPrefix)
        case (.get, "/api/files/archive.zip"),
             (.head, "/api/files/archive.zip"):
            handleArchiveDownloadRequest(request)
        case (.get, let path) where path.hasPrefix("/api/files/"),
             (.head, let path) where path.hasPrefix("/api/files/"):
            let idString = String(path.dropFirst("/api/files/".count))
            handleFileDownloadRequest(request, fileIDString: idString)
        default:
            let response = HTTPResponseBuilder.buildErrorResponse(
                status: .notFound,
                message: "Not found."
            )
            sendAndClose(response)
        }
    }

    // MARK: - Auth Endpoint

    private func handleAuthRequest(_ request: HTTPRequestHeader, bodyPrefix: Data) {
        readFixedBody(request: request, bodyPrefix: bodyPrefix, maxBytes: Self.maxAuthBodyBytes) { [weak self] body in
            guard let self, !self.isClosed else { return }

            guard let payload = try? JSONDecoder().decode(AuthRequestDTO.self, from: body) else {
                let response = HTTPResponseBuilder.buildErrorResponse(
                    status: .badRequest,
                    message: "Invalid authentication payload."
                )
                self.sendAndClose(response)
                return
            }

            let result = self.handlers.authenticator.authenticate(
                token: payload.token,
                pin: payload.pin,
                clientKey: self.remoteAddress
            )

            switch result {
            case .authorized(let sessionCookie):
                self.handlers.onPeerActivity(self.remoteAddress)
                Task { [weak self] in
                    guard let self else { return }
                    let snapshot = await self.handlers.stateSnapshot()
                    self.queue.async { [weak self] in
                        guard let self, !self.isClosed else { return }
                        let response = HTTPResponseBuilder.buildJSONResponse(
                            status: .ok,
                            value: AuthResponseDTO(authenticated: true, deviceName: snapshot.deviceName),
                            extraHeaders: [HTTPResponseBuilder.sessionCookieHeader(value: sessionCookie)]
                        )
                        self.sendAndClose(response)
                    }
                }
            case .unauthorized(let remaining):
                let message = remaining == 1
                    ? "Incorrect PIN or token. 1 attempt remaining."
                    : "Incorrect PIN or token. \(remaining) attempts remaining."
                let response = HTTPResponseBuilder.buildErrorResponse(status: .unauthorized, message: message)
                self.sendAndClose(response)
            case .rateLimited(let retryAfter):
                let response = HTTPResponseBuilder.buildErrorResponse(
                    status: .tooManyRequests,
                    message: "Too many failed attempts. Try again in \(retryAfter) seconds.",
                    retryAfter: retryAfter
                )
                self.sendAndClose(response)
            }
        }
    }

    // MARK: - State & Clipboard Endpoints

    private func handleStateRequest(_ request: HTTPRequestHeader) {
        let ifNoneMatch = request.header("if-none-match")
        Task { [weak self] in
            guard let self else { return }
            let snapshot = await self.handlers.stateSnapshot()
            self.queue.async { [weak self] in
                guard let self, !self.isClosed else { return }
                let etag = "\"rev-\(snapshot.revision)\""
                if let ifNoneMatch, ifNoneMatch == etag {
                    let response = HTTPResponseBuilder.buildHeaderData(
                        status: .notModified,
                        extraHeaders: [("ETag", etag)]
                    )
                    self.sendAndClose(response)
                    return
                }

                let dto = PortalStateResponseDTO(
                    revision: snapshot.revision,
                    deviceName: snapshot.deviceName,
                    sharedFiles: snapshot.sharedFiles.map { item in
                        PortalSharedFileDTO(
                            id: item.id.uuidString,
                            name: item.displayName,
                            size: item.fileSize,
                            mimeType: item.mimeType,
                            addedAt: item.addedAt.timeIntervalSince1970,
                            downloads: item.downloadCount,
                            downloadPath: "/api/files/\(item.id.uuidString)"
                        )
                    },
                    receivedFiles: snapshot.receivedFiles.map { item in
                        PortalReceivedFileDTO(
                            id: item.id.uuidString,
                            name: item.displayName,
                            size: item.fileSize,
                            mimeType: item.mimeType,
                            receivedAt: item.receivedAt.timeIntervalSince1970
                        )
                    },
                    clipboard: snapshot.clipboard.map { entry in
                        PortalClipboardDTO(
                            id: entry.id.uuidString,
                            text: entry.text,
                            origin: entry.origin.rawValue,
                            createdAt: entry.createdAt.timeIntervalSince1970
                        )
                    }
                )
                let response = HTTPResponseBuilder.buildJSONResponse(
                    status: .ok,
                    value: dto,
                    extraHeaders: [("ETag", etag)]
                )
                self.sendAndClose(response)
            }
        }
    }

    private func handleClipboardPostRequest(_ request: HTTPRequestHeader, bodyPrefix: Data) {
        readFixedBody(request: request, bodyPrefix: bodyPrefix, maxBytes: Self.maxJSONBodyBytes) { [weak self] body in
            guard let self, !self.isClosed else { return }
            guard let payload = try? JSONDecoder().decode(ClipboardPostDTO.self, from: body) else {
                let response = HTTPResponseBuilder.buildErrorResponse(
                    status: .badRequest,
                    message: "Invalid clipboard payload."
                )
                self.sendAndClose(response)
                return
            }

            let trimmed = payload.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                let response = HTTPResponseBuilder.buildErrorResponse(
                    status: .badRequest,
                    message: "Clipboard text cannot be empty."
                )
                self.sendAndClose(response)
                return
            }

            Task { [weak self] in
                guard let self else { return }
                let entry = await self.handlers.addClipboardText(trimmed)
                self.queue.async { [weak self] in
                    guard let self, !self.isClosed else { return }
                    let dto = PortalClipboardDTO(
                        id: entry.id.uuidString,
                        text: entry.text,
                        origin: entry.origin.rawValue,
                        createdAt: entry.createdAt.timeIntervalSince1970
                    )
                    let response = HTTPResponseBuilder.buildJSONResponse(status: .created, value: dto)
                    self.sendAndClose(response)
                }
            }
        }
    }

    // MARK: - Streaming Upload (Browser -> iPhone)

    private func handleUploadRequest(_ request: HTTPRequestHeader, bodyPrefix: Data) {
        guard let contentLength = request.contentLength else {
            let response = HTTPResponseBuilder.buildErrorResponse(
                status: .lengthRequired,
                message: "Content-Length header is required for uploads."
            )
            sendAndClose(response)
            return
        }

        if contentLength > Self.maxUploadBytes {
            let response = HTTPResponseBuilder.buildErrorResponse(
                status: .payloadTooLarge,
                message: "File exceeds maximum allowed transfer size."
            )
            sendAndClose(response)
            return
        }

        let rawFilename: String
        if let headerName = request.header("x-dropport-filename") {
            guard let decoded = headerName.removingPercentEncoding else {
                let response = HTTPResponseBuilder.buildErrorResponse(
                    status: .badRequest,
                    message: "Malformed filename encoding."
                )
                sendAndClose(response)
                return
            }
            rawFilename = decoded
        } else if let queryName = request.queryItems["filename"] {
            rawFilename = queryName
        } else {
            let response = HTTPResponseBuilder.buildErrorResponse(
                status: .badRequest,
                message: "Missing filename header."
            )
            sendAndClose(response)
            return
        }

        let sanitizedFilename: String
        do {
            sanitizedFilename = try FilenameSanitizer.validateAndSanitize(rawFilename)
        } catch {
            let response = HTTPResponseBuilder.buildErrorResponse(
                status: .badRequest,
                message: "Invalid or unsafe filename."
            )
            sendAndClose(response)
            return
        }

        let prepared: PreparedUpload
        do {
            prepared = try handlers.prepareUploadDestination(sanitizedFilename, contentLength)
        } catch let storageError as PortalStorageError {
            switch storageError {
            case .insufficientDiskSpace:
                let response = HTTPResponseBuilder.buildErrorResponse(
                    status: .insufficientStorage,
                    message: "Not enough free storage on iPhone for this file."
                )
                sendAndClose(response)
            case .pathTraversalBlocked:
                let response = HTTPResponseBuilder.buildErrorResponse(
                    status: .badRequest,
                    message: "Unsafe destination path."
                )
                sendAndClose(response)
            case .fileNotAccessible:
                let response = HTTPResponseBuilder.buildErrorResponse(
                    status: .internalServerError,
                    message: "Unable to create temporary upload file."
                )
                sendAndClose(response)
            }
            return
        } catch {
            let response = HTTPResponseBuilder.buildErrorResponse(
                status: .internalServerError,
                message: "Failed to prepare upload storage."
            )
            sendAndClose(response)
            return
        }

        let handle: FileHandle
        do {
            handle = try FileHandle(forWritingTo: prepared.tempURL)
        } catch {
            try? FileManager.default.removeItem(at: prepared.tempURL)
            let response = HTTPResponseBuilder.buildErrorResponse(
                status: .internalServerError,
                message: "Failed to open upload stream."
            )
            sendAndClose(response)
            return
        }

        activeUploadHandle = handle
        activeUploadTempURL = prepared.tempURL

        let startedAt = Date()
        var transfer = ActiveTransfer(
            filename: prepared.sanitizedFilename,
            direction: .fromBrowser,
            totalBytes: contentLength,
            completedBytes: 0,
            bytesPerSecond: 0,
            startedAt: startedAt,
            status: .active
        )
        activeUploadTransfer = transfer
        handlers.onTransferUpdate(transfer)

        var bytesWritten: Int64 = 0

        if !bodyPrefix.isEmpty && contentLength > 0 {
            let countToWrite = Int(min(Int64(bodyPrefix.count), contentLength))
            let initialSlice = bodyPrefix.prefix(countToWrite)
            do {
                try handle.write(contentsOf: initialSlice)
                bytesWritten = Int64(initialSlice.count)
                transfer.completedBytes = bytesWritten
                activeUploadTransfer = transfer
            } catch {
                failActiveUpload(
                    status: .internalServerError,
                    message: "Disk write error while receiving upload."
                )
                return
            }
        }

        if bytesWritten >= contentLength {
            completeUpload(
                tempURL: prepared.tempURL,
                sanitizedFilename: prepared.sanitizedFilename,
                bytesWritten: bytesWritten
            )
            return
        }

        streamRemainingUpload(
            tempURL: prepared.tempURL,
            sanitizedFilename: prepared.sanitizedFilename,
            expectedBytes: contentLength,
            bytesWritten: bytesWritten,
            startedAt: startedAt,
            lastProgressEmit: startedAt
        )
    }

    private func streamRemainingUpload(
        tempURL: URL,
        sanitizedFilename: String,
        expectedBytes: Int64,
        bytesWritten: Int64,
        startedAt: Date,
        lastProgressEmit: Date
    ) {
        guard !isClosed, activeUploadHandle != nil else { return }
        let remaining = expectedBytes - bytesWritten
        if remaining <= 0 {
            completeUpload(tempURL: tempURL, sanitizedFilename: sanitizedFilename, bytesWritten: bytesWritten)
            return
        }

        let maxRead = Int(min(remaining, Int64(Self.uploadChunkSize)))
        connection.receive(minimumIncompleteLength: 1, maximumLength: maxRead) { [weak self] content, _, isComplete, error in
            guard let self, !self.isClosed, let handle = self.activeUploadHandle else { return }

            if let error {
                self.logger.debug("Upload stream interrupted: \(error.localizedDescription, privacy: .public)")
                self.cleanupActiveUpload(markStatus: .cancelled)
                self.finish(cancelledByPeer: true)
                return
            }

            var updatedWritten = bytesWritten
            var updatedEmit = lastProgressEmit

            if let content, !content.isEmpty {
                let sliceLength = Int(min(Int64(content.count), expectedBytes - updatedWritten))
                let slice = content.prefix(sliceLength)
                do {
                    try handle.write(contentsOf: slice)
                    updatedWritten += Int64(slice.count)
                } catch {
                    self.failActiveUpload(
                        status: .internalServerError,
                        message: "Disk write failed during upload."
                    )
                    return
                }

                let now = Date()
                if now.timeIntervalSince(updatedEmit) >= 0.1 || updatedWritten >= expectedBytes {
                    let elapsed = max(0.05, now.timeIntervalSince(startedAt))
                    if var transfer = self.activeUploadTransfer {
                        transfer.completedBytes = updatedWritten
                        transfer.bytesPerSecond = Double(updatedWritten) / elapsed
                        self.activeUploadTransfer = transfer
                        self.handlers.onTransferUpdate(transfer)
                    }
                    updatedEmit = now
                }
            }

            if updatedWritten >= expectedBytes {
                self.completeUpload(
                    tempURL: tempURL,
                    sanitizedFilename: sanitizedFilename,
                    bytesWritten: updatedWritten
                )
                return
            }

            if isComplete {
                // Client disconnected before sending full Content-Length.
                self.cleanupActiveUpload(markStatus: .cancelled)
                self.finish(cancelledByPeer: true)
                return
            }

            self.streamRemainingUpload(
                tempURL: tempURL,
                sanitizedFilename: sanitizedFilename,
                expectedBytes: expectedBytes,
                bytesWritten: updatedWritten,
                startedAt: startedAt,
                lastProgressEmit: updatedEmit
            )
        }
    }

    private func completeUpload(tempURL: URL, sanitizedFilename: String, bytesWritten: Int64) {
        if let handle = activeUploadHandle {
            try? handle.close()
            activeUploadHandle = nil
        }
        // Transfer ownership of `tempURL` to the finalization task so peer socket close
        // cannot delete or cancel a completed upload mid-move.
        isFinalizingUpload = true
        activeUploadTempURL = nil
        let transferSnapshot = activeUploadTransfer

        Task { [weak self] in
            guard let self else { return }
            do {
                let receivedItem = try await self.handlers.finalizeUpload(tempURL, sanitizedFilename, bytesWritten)
                self.queue.async { [weak self] in
                    guard let self else { return }
                    self.isFinalizingUpload = false
                    if var transfer = self.activeUploadTransfer ?? transferSnapshot {
                        let elapsed = max(0.05, Date().timeIntervalSince(transfer.startedAt))
                        transfer.completedBytes = bytesWritten
                        transfer.bytesPerSecond = Double(bytesWritten) / elapsed
                        transfer.status = .completed
                        self.activeUploadTransfer = nil
                        self.handlers.onTransferUpdate(transfer)
                    }
                    guard !self.isClosed else { return }
                    let dto = UploadSuccessDTO(
                        id: receivedItem.id.uuidString,
                        name: receivedItem.displayName,
                        size: receivedItem.fileSize
                    )
                    let response = HTTPResponseBuilder.buildJSONResponse(status: .created, value: dto)
                    self.sendAndClose(response)
                }
            } catch {
                try? FileManager.default.removeItem(at: tempURL)
                self.queue.async { [weak self] in
                    guard let self else { return }
                    self.isFinalizingUpload = false
                    guard !self.isClosed else {
                        if var transfer = self.activeUploadTransfer ?? transferSnapshot {
                            transfer.status = .failed
                            self.activeUploadTransfer = nil
                            self.handlers.onTransferUpdate(transfer)
                        }
                        return
                    }
                    self.failActiveUpload(
                        status: .internalServerError,
                        message: "Could not save uploaded file."
                    )
                }
            }
        }
    }

    private func failActiveUpload(status: HTTPStatus, message: String) {
        cleanupActiveUpload(markStatus: .failed)
        let response = HTTPResponseBuilder.buildErrorResponse(status: status, message: message)
        sendAndClose(response)
    }

    private func cleanupActiveUpload(markStatus: TransferStatus) {
        if let handle = activeUploadHandle {
            try? handle.close()
            activeUploadHandle = nil
        }
        if let tempURL = activeUploadTempURL {
            try? FileManager.default.removeItem(at: tempURL)
            activeUploadTempURL = nil
        }
        if var transfer = activeUploadTransfer {
            transfer.status = markStatus
            activeUploadTransfer = nil
            handlers.onTransferUpdate(transfer)
        }
    }

    // MARK: - Streaming Multi-File Archive Download (GET /api/files/archive.zip)

    private func handleArchiveDownloadRequest(_ request: HTTPRequestHeader) {
        let isHead = request.method == .head

        Task { [weak self] in
            guard let self else { return }
            let items = await self.handlers.allSharedFiles()
            self.queue.async { [weak self] in
                guard let self, !self.isClosed else { return }
                guard !items.isEmpty else {
                    let response = HTTPResponseBuilder.buildErrorResponse(
                        status: .notFound,
                        message: "No files are currently shared."
                    )
                    self.sendAndClose(response)
                    return
                }
                self.beginArchiveDownload(items: items, headOnly: isHead)
            }
        }
    }

    private func beginArchiveDownload(items: [SharedFileItem], headOnly: Bool) {
        let sources = items.map { item in
            ZIPArchiveEntrySource(
                id: item.id,
                fileURL: item.fileURL,
                displayName: item.displayName,
                modifiedAt: item.addedAt
            )
        }

        let producer: StreamingZIPProducer
        do {
            producer = try StreamingZIPProducer(sources: sources)
        } catch ZIPArchiveError.archiveExceedsSizeLimit {
            let response = HTTPResponseBuilder.buildErrorResponse(
                status: .payloadTooLarge,
                message: "Combined archive exceeds the 4 GB ZIP limit. Download large files individually."
            )
            sendAndClose(response)
            return
        } catch ZIPArchiveError.fileUnreadable {
            let response = HTTPResponseBuilder.buildErrorResponse(
                status: .notFound,
                message: "One or more shared files could not be read from disk."
            )
            sendAndClose(response)
            return
        } catch {
            let response = HTTPResponseBuilder.buildErrorResponse(
                status: .internalServerError,
                message: "Unable to prepare ZIP archive."
            )
            sendAndClose(response)
            return
        }

        let archiveFilename = "DropPort-Archive.zip"
        let totalBytes = producer.totalArchiveBytes
        let headerData = HTTPResponseBuilder.buildHeaderData(
            status: .ok,
            contentType: "application/zip",
            contentLength: totalBytes,
            extraHeaders: [
                ("Content-Disposition", FilenameSanitizer.contentDispositionHeader(for: archiveFilename))
            ]
        )

        if headOnly {
            producer.close()
            sendAndClose(headerData)
            return
        }

        activeArchiveProducer = producer
        let startedAt = Date()
        let entryLabel = producer.entries.count == 1
            ? archiveFilename
            : "\(archiveFilename) (\(producer.entries.count) files)"
        let transfer = ActiveTransfer(
            filename: entryLabel,
            direction: .toBrowser,
            totalBytes: totalBytes,
            completedBytes: 0,
            bytesPerSecond: 0,
            startedAt: startedAt,
            status: .active
        )
        activeDownloadTransfer = transfer
        handlers.onTransferUpdate(transfer)

        let includedIDs = producer.includedSourceIDs

        connection.send(
            content: headerData,
            contentContext: .defaultMessage,
            isComplete: false,
            completion: .contentProcessed { [weak self] error in
                guard let self, !self.isClosed else { return }
                if error != nil {
                    self.cleanupActiveDownload(markStatus: .cancelled)
                    self.finish(cancelledByPeer: true)
                    return
                }
                self.streamNextArchiveChunk(
                    includedIDs: includedIDs,
                    totalToSend: totalBytes,
                    sentBytes: 0,
                    startedAt: startedAt,
                    lastProgressEmit: startedAt
                )
            }
        )
    }

    private func streamNextArchiveChunk(
        includedIDs: [UUID],
        totalToSend: Int64,
        sentBytes: Int64,
        startedAt: Date,
        lastProgressEmit: Date
    ) {
        guard !isClosed, let producer = activeArchiveProducer else { return }

        let nextData: Data?
        do {
            nextData = try producer.nextChunk(maxBytes: Self.downloadChunkSize)
        } catch {
            cleanupActiveDownload(markStatus: .failed)
            finish(cancelledByPeer: false)
            return
        }

        guard let chunk = nextData, !chunk.isEmpty else {
            finalizeArchiveDownload(includedIDs: includedIDs, totalSent: sentBytes)
            return
        }

        let updatedSent = sentBytes + Int64(chunk.count)
        let isFinalChunk = updatedSent >= totalToSend

        let nextProgressEmit: Date
        let now = Date()
        if now.timeIntervalSince(lastProgressEmit) >= 0.1 || isFinalChunk {
            let elapsed = max(0.05, now.timeIntervalSince(startedAt))
            if var transfer = activeDownloadTransfer {
                transfer.completedBytes = updatedSent
                transfer.bytesPerSecond = Double(updatedSent) / elapsed
                activeDownloadTransfer = transfer
                handlers.onTransferUpdate(transfer)
            }
            nextProgressEmit = now
        } else {
            nextProgressEmit = lastProgressEmit
        }

        connection.send(
            content: chunk,
            contentContext: isFinalChunk ? .finalMessage : .defaultMessage,
            isComplete: isFinalChunk,
            completion: .contentProcessed { [weak self] error in
                guard let self, !self.isClosed else { return }
                if error != nil {
                    self.cleanupActiveDownload(markStatus: .cancelled)
                    self.finish(cancelledByPeer: true)
                    return
                }
                if isFinalChunk {
                    self.finalizeArchiveDownload(includedIDs: includedIDs, totalSent: updatedSent)
                } else {
                    self.streamNextArchiveChunk(
                        includedIDs: includedIDs,
                        totalToSend: totalToSend,
                        sentBytes: updatedSent,
                        startedAt: startedAt,
                        lastProgressEmit: nextProgressEmit
                    )
                }
            }
        )
    }

    private func finalizeArchiveDownload(includedIDs: [UUID], totalSent: Int64) {
        if let producer = activeArchiveProducer {
            producer.close()
            activeArchiveProducer = nil
        }
        if var transfer = activeDownloadTransfer {
            let elapsed = max(0.05, Date().timeIntervalSince(transfer.startedAt))
            transfer.completedBytes = totalSent
            transfer.bytesPerSecond = Double(totalSent) / elapsed
            transfer.status = .completed
            activeDownloadTransfer = nil
            handlers.onTransferUpdate(transfer)
        }
        Task { [handlers] in
            await handlers.recordArchiveDownloadCompleted(includedIDs)
        }
        finish(cancelledByPeer: false)
    }

    // MARK: - Streaming Download (iPhone -> Browser)

    private func handleFileDownloadRequest(_ request: HTTPRequestHeader, fileIDString: String) {
        guard !fileIDString.contains("/"),
              let fileID = UUID(uuidString: fileIDString) else {
            let response = HTTPResponseBuilder.buildErrorResponse(
                status: .badRequest,
                message: "Invalid file identifier."
            )
            sendAndClose(response)
            return
        }

        let isHead = request.method == .head
        let rangeHeader = request.header("range")

        Task { [weak self] in
            guard let self else { return }
            let item = await self.handlers.lookupSharedFile(fileID)
            self.queue.async { [weak self] in
                guard let self, !self.isClosed else { return }
                guard let item else {
                    let response = HTTPResponseBuilder.buildErrorResponse(
                        status: .notFound,
                        message: "Shared file is no longer available."
                    )
                    self.sendAndClose(response)
                    return
                }
                self.beginFileDownload(item: item, rangeHeader: rangeHeader, headOnly: isHead)
            }
        }
    }

    private func beginFileDownload(item: SharedFileItem, rangeHeader: String?, headOnly: Bool) {
        guard FileManager.default.fileExists(atPath: item.fileURL.path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: item.fileURL.path),
              let diskSize = (attrs[.size] as? NSNumber)?.int64Value else {
            let response = HTTPResponseBuilder.buildErrorResponse(
                status: .notFound,
                message: "File could not be read from disk."
            )
            sendAndClose(response)
            return
        }

        var status: HTTPStatus = .ok
        var startOffset: Int64 = 0
        var bytesToSend: Int64 = diskSize
        var extraHeaders: [(String, String)] = [
            ("Accept-Ranges", "bytes"),
            ("Content-Disposition", FilenameSanitizer.contentDispositionHeader(for: item.displayName))
        ]

        if let rangeHeader, !rangeHeader.isEmpty {
            switch HTTPRequestParser.parseRangeHeader(rangeHeader, totalLength: diskSize) {
            case .valid(let range):
                status = .partialContent
                startOffset = range.start
                bytesToSend = range.length
                extraHeaders.append(("Content-Range", "bytes \(range.start)-\(range.end)/\(diskSize)"))
            case .unsatisfiable:
                let response = HTTPResponseBuilder.buildResponse(
                    status: .rangeNotSatisfiable,
                    contentType: "application/json; charset=utf-8",
                    body: Data("{\"error\":\"Range not satisfiable\"}".utf8),
                    extraHeaders: [("Content-Range", "bytes */\(diskSize)")]
                )
                sendAndClose(response)
                return
            case .ignored:
                break
            }
        }

        let headerData = HTTPResponseBuilder.buildHeaderData(
            status: status,
            contentType: item.mimeType,
            contentLength: bytesToSend,
            extraHeaders: extraHeaders
        )

        if headOnly || bytesToSend == 0 {
            if !headOnly && diskSize == 0 {
                let completedTransfer = ActiveTransfer(
                    filename: item.displayName,
                    direction: .toBrowser,
                    totalBytes: 0,
                    completedBytes: 0,
                    bytesPerSecond: 0,
                    startedAt: Date(),
                    status: .completed
                )
                handlers.onTransferUpdate(completedTransfer)
                Task { [handlers] in
                    await handlers.recordDownloadCompleted(item.id)
                }
            }
            sendAndClose(headerData)
            return
        }

        let fileHandle: FileHandle
        do {
            fileHandle = try FileHandle(forReadingFrom: item.fileURL)
            if startOffset > 0 {
                try fileHandle.seek(toOffset: UInt64(startOffset))
            }
        } catch {
            let response = HTTPResponseBuilder.buildErrorResponse(
                status: .internalServerError,
                message: "Unable to open shared file."
            )
            sendAndClose(response)
            return
        }

        activeDownloadHandle = fileHandle
        let startedAt = Date()
        let transfer = ActiveTransfer(
            filename: item.displayName,
            direction: .toBrowser,
            totalBytes: bytesToSend,
            completedBytes: 0,
            bytesPerSecond: 0,
            startedAt: startedAt,
            status: .active
        )
        activeDownloadTransfer = transfer
        handlers.onTransferUpdate(transfer)

        let totalBytesToSend = bytesToSend
        let countsAsCompleteDownload = (startOffset == 0 && totalBytesToSend == diskSize)

        connection.send(
            content: headerData,
            contentContext: .defaultMessage,
            isComplete: false,
            completion: .contentProcessed { [weak self] error in
                guard let self, !self.isClosed else { return }
                if error != nil {
                    self.cleanupActiveDownload(markStatus: .cancelled)
                    self.finish(cancelledByPeer: true)
                    return
                }
                self.streamNextDownloadChunk(
                    fileID: item.id,
                    totalToSend: totalBytesToSend,
                    sentBytes: 0,
                    startedAt: startedAt,
                    lastProgressEmit: startedAt,
                    countsAsCompleteDownload: countsAsCompleteDownload
                )
            }
        )
    }

    private func streamNextDownloadChunk(
        fileID: UUID,
        totalToSend: Int64,
        sentBytes: Int64,
        startedAt: Date,
        lastProgressEmit: Date,
        countsAsCompleteDownload: Bool
    ) {
        guard !isClosed, let handle = activeDownloadHandle else { return }
        let remaining = totalToSend - sentBytes
        if remaining <= 0 {
            finalizeDownload(fileID: fileID, totalSent: sentBytes, countsAsCompleteDownload: countsAsCompleteDownload)
            return
        }

        let toRead = Int(min(Int64(Self.downloadChunkSize), remaining))
        let chunk: Data
        do {
            chunk = try autoreleasepool {
                (try handle.read(upToCount: toRead)) ?? Data()
            }
        } catch {
            cleanupActiveDownload(markStatus: .failed)
            finish(cancelledByPeer: false)
            return
        }

        guard !chunk.isEmpty else {
            finalizeDownload(fileID: fileID, totalSent: sentBytes, countsAsCompleteDownload: countsAsCompleteDownload)
            return
        }

        let updatedSent = sentBytes + Int64(chunk.count)
        let isFinalChunk = updatedSent >= totalToSend

        let nextProgressEmit: Date
        let now = Date()
        if now.timeIntervalSince(lastProgressEmit) >= 0.1 || isFinalChunk {
            let elapsed = max(0.05, now.timeIntervalSince(startedAt))
            if var transfer = activeDownloadTransfer {
                transfer.completedBytes = updatedSent
                transfer.bytesPerSecond = Double(updatedSent) / elapsed
                activeDownloadTransfer = transfer
                handlers.onTransferUpdate(transfer)
            }
            nextProgressEmit = now
        } else {
            nextProgressEmit = lastProgressEmit
        }

        connection.send(
            content: chunk,
            contentContext: isFinalChunk ? .finalMessage : .defaultMessage,
            isComplete: isFinalChunk,
            completion: .contentProcessed { [weak self] error in
                guard let self, !self.isClosed else { return }
                if error != nil {
                    self.cleanupActiveDownload(markStatus: .cancelled)
                    self.finish(cancelledByPeer: true)
                    return
                }
                if isFinalChunk {
                    self.finalizeDownload(
                        fileID: fileID,
                        totalSent: updatedSent,
                        countsAsCompleteDownload: countsAsCompleteDownload
                    )
                } else {
                    self.streamNextDownloadChunk(
                        fileID: fileID,
                        totalToSend: totalToSend,
                        sentBytes: updatedSent,
                        startedAt: startedAt,
                        lastProgressEmit: nextProgressEmit,
                        countsAsCompleteDownload: countsAsCompleteDownload
                    )
                }
            }
        )
    }

    private func finalizeDownload(fileID: UUID, totalSent: Int64, countsAsCompleteDownload: Bool) {
        if let handle = activeDownloadHandle {
            try? handle.close()
            activeDownloadHandle = nil
        }
        if var transfer = activeDownloadTransfer {
            let elapsed = max(0.05, Date().timeIntervalSince(transfer.startedAt))
            transfer.completedBytes = totalSent
            transfer.bytesPerSecond = Double(totalSent) / elapsed
            transfer.status = .completed
            activeDownloadTransfer = nil
            handlers.onTransferUpdate(transfer)
        }
        if countsAsCompleteDownload {
            Task { [handlers] in
                await handlers.recordDownloadCompleted(fileID)
            }
        }
        finish(cancelledByPeer: false)
    }

    private func cleanupActiveDownload(markStatus: TransferStatus) {
        if let handle = activeDownloadHandle {
            try? handle.close()
            activeDownloadHandle = nil
        }
        if let producer = activeArchiveProducer {
            producer.close()
            activeArchiveProducer = nil
        }
        if var transfer = activeDownloadTransfer {
            transfer.status = markStatus
            activeDownloadTransfer = nil
            handlers.onTransferUpdate(transfer)
        }
    }

    // MARK: - Small JSON Body Reader

    private func readFixedBody(
        request: HTTPRequestHeader,
        bodyPrefix: Data,
        maxBytes: Int64,
        completion: @escaping @Sendable (Data) -> Void
    ) {
        guard let contentLength = request.contentLength else {
            let response = HTTPResponseBuilder.buildErrorResponse(
                status: .lengthRequired,
                message: "Content-Length header is required."
            )
            sendAndClose(response)
            return
        }
        if contentLength > maxBytes {
            let response = HTTPResponseBuilder.buildErrorResponse(
                status: .payloadTooLarge,
                message: "Request body is too large."
            )
            sendAndClose(response)
            return
        }
        if contentLength == 0 {
            completion(Data())
            return
        }

        let targetLength = Int(contentLength)
        var accumulated = Data()
        accumulated.reserveCapacity(targetLength)
        accumulated.append(bodyPrefix.prefix(targetLength))

        if accumulated.count >= targetLength {
            completion(accumulated)
            return
        }

        receiveRemainingFixedBody(accumulated: accumulated, targetLength: targetLength, completion: completion)
    }

    private func receiveRemainingFixedBody(
        accumulated: Data,
        targetLength: Int,
        completion: @escaping @Sendable (Data) -> Void
    ) {
        guard !isClosed else { return }
        let remaining = targetLength - accumulated.count
        if remaining <= 0 {
            completion(accumulated)
            return
        }

        connection.receive(minimumIncompleteLength: 1, maximumLength: remaining) { [weak self] content, _, isComplete, error in
            guard let self, !self.isClosed else { return }
            if error != nil {
                self.finish(cancelledByPeer: true)
                return
            }

            var updated = accumulated
            if let content, !content.isEmpty {
                updated.append(content.prefix(remaining))
            }

            if updated.count >= targetLength {
                completion(updated)
            } else if isComplete {
                let response = HTTPResponseBuilder.buildErrorResponse(
                    status: .badRequest,
                    message: "Unexpected end of request body."
                )
                self.sendAndClose(response)
            } else {
                self.receiveRemainingFixedBody(
                    accumulated: updated,
                    targetLength: targetLength,
                    completion: completion
                )
            }
        }
    }

    // MARK: - Send & Teardown

    private func sendAndClose(_ data: Data) {
        guard !isClosed else { return }
        connection.send(
            content: data,
            contentContext: .finalMessage,
            isComplete: true,
            completion: .contentProcessed { [weak self] _ in
                self?.finish(cancelledByPeer: false)
            }
        )
    }

    private func finish(cancelledByPeer: Bool) {
        guard !isClosed else { return }
        isClosed = true
        cancelHeaderTimeout()
        if cancelledByPeer {
            if !isFinalizingUpload {
                cleanupActiveUpload(markStatus: .cancelled)
            }
            cleanupActiveDownload(markStatus: .cancelled)
        } else {
            if let handle = activeUploadHandle {
                try? handle.close()
                activeUploadHandle = nil
            }
            if let tempURL = activeUploadTempURL {
                try? FileManager.default.removeItem(at: tempURL)
                activeUploadTempURL = nil
            }
            if let handle = activeDownloadHandle {
                try? handle.close()
                activeDownloadHandle = nil
            }
            if let producer = activeArchiveProducer {
                producer.close()
                activeArchiveProducer = nil
            }
        }
        connection.stateUpdateHandler = nil
        connection.cancel()
        onComplete(id)
    }

    private static func extractRemoteHost(from endpoint: NWEndpoint) -> String {
        switch endpoint {
        case .hostPort(let host, _):
            return "\(host)"
        default:
            return "local-peer"
        }
    }
}
