import Foundation
import os
import SwiftData
import Testing
@testable import DropPort

// MARK: - HTTP Request Parsing Tests

@Suite("HTTP Request Parsing")
struct HTTPRequestParserTests {

    @Test("Parses valid GET request with query parameters and headers")
    func parseValidGetRequest() throws {
        let raw = "GET /api/state?rev=42&note=hello%20world HTTP/1.1\r\nHost: 192.168.1.10:54321\r\nIf-None-Match: \"rev-42\"\r\nCookie: a=1\r\nCookie: dropport_session=xyz\r\n\r\n"
        let data = Data(raw.utf8)

        let bodyStart = try HTTPRequestParser.findBodyStartIndex(in: data)
        #expect(bodyStart == data.endIndex)

        let header = try HTTPRequestParser.parseHeaderBlock(data)
        #expect(header.method == .get)
        #expect(header.path == "/api/state")
        #expect(header.queryItems["rev"] == "42")
        #expect(header.queryItems["note"] == "hello world")
        #expect(header.header("if-none-match") == "\"rev-42\"")
        #expect(header.header("cookie") == "a=1; dropport_session=xyz")
        #expect(header.contentLength == nil)
    }

    @Test("Preserves body prefix bytes after header terminator")
    func findBodyStartWithBodyPrefix() throws {
        let raw = "POST /api/auth HTTP/1.1\r\nContent-Length: 16\r\n\r\n{\"pin\":\"123456\"}"
        let data = Data(raw.utf8)
        let bodyStart = try #require(try HTTPRequestParser.findBodyStartIndex(in: data))
        let bodyPrefix = String(data: data.subdata(in: bodyStart..<data.endIndex), encoding: .utf8)
        #expect(bodyPrefix == "{\"pin\":\"123456\"}")
    }

    @Test("Rejects oversized HTTP header blocks")
    func rejectsOversizedHeaders() {
        let padding = String(repeating: "A", count: HTTPRequestParser.maxHeaderBytes + 64)
        let data = Data("GET / HTTP/1.1\r\nX-Pad: \(padding)\r\n\r\n".utf8)
        #expect(throws: HTTPParseError.headersTooLarge) {
            _ = try HTTPRequestParser.findBodyStartIndex(in: data)
        }
    }

    @Test("Rejects conflicting duplicate Content-Length headers to prevent smuggling")
    func rejectsConflictingContentLength() {
        let raw = "PUT /api/upload HTTP/1.1\r\nContent-Length: 10\r\nContent-Length: 20\r\n\r\n"
        #expect(throws: HTTPParseError.conflictingContentLength) {
            _ = try HTTPRequestParser.parseHeaderBlock(Data(raw.utf8))
        }
    }

    @Test("Preserves single-character final header values when stripping CRLF terminator")
    func preservesShortFinalHeaderValue() throws {
        let raw = "PUT /api/upload HTTP/1.1\r\nX-DropPort-Filename: a.txt\r\nContent-Length: 0\r\n\r\n"
        let header = try HTTPRequestParser.parseHeaderBlock(Data(raw.utf8))
        #expect(header.contentLength == 0)
        #expect(header.header("x-dropport-filename") == "a.txt")
    }

    @Test("Rejects invalid and negative Content-Length headers")
    func rejectsInvalidContentLength() {
        let negative = Data("PUT /api/upload HTTP/1.1\r\nContent-Length: -5\r\n\r\n".utf8)
        let nonNumeric = Data("PUT /api/upload HTTP/1.1\r\nContent-Length: 12abc\r\n\r\n".utf8)
        #expect(throws: HTTPParseError.invalidContentLength) {
            _ = try HTTPRequestParser.parseHeaderBlock(negative)
        }
        #expect(throws: HTTPParseError.invalidContentLength) {
            _ = try HTTPRequestParser.parseHeaderBlock(nonNumeric)
        }
    }

    @Test("Rejects Transfer-Encoding chunked cleanly")
    func rejectsTransferEncoding() {
        let raw = Data("PUT /api/upload HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)
        #expect(throws: HTTPParseError.unsupportedTransferEncoding) {
            _ = try HTTPRequestParser.parseHeaderBlock(raw)
        }
    }

    @Test("Rejects unsupported HTTP methods and NUL/backslash paths")
    func rejectsMalformedTargetsAndMethods() {
        let traceReq = Data("TRACE / HTTP/1.1\r\nHost: local\r\n\r\n".utf8)
        #expect(throws: HTTPParseError.unsupportedMethod("TRACE")) {
            _ = try HTTPRequestParser.parseHeaderBlock(traceReq)
        }

        let nulPath = Data("GET /api/files/%00secret HTTP/1.1\r\nHost: local\r\n\r\n".utf8)
        #expect(throws: HTTPParseError.malformedRequestLine) {
            _ = try HTTPRequestParser.parseHeaderBlock(nulPath)
        }

        let backslashPath = Data("GET /api/files/..\\secret HTTP/1.1\r\nHost: local\r\n\r\n".utf8)
        #expect(throws: HTTPParseError.malformedRequestLine) {
            _ = try HTTPRequestParser.parseHeaderBlock(backslashPath)
        }
    }

    @Test("Parses single byte ranges accurately")
    func parsesByteRanges() {
        #expect(
            HTTPRequestParser.parseRangeHeader("bytes=0-99", totalLength: 1000)
            == .valid(ByteRange(start: 0, end: 99))
        )
        #expect(
            HTTPRequestParser.parseRangeHeader("bytes=500-", totalLength: 1000)
            == .valid(ByteRange(start: 500, end: 999))
        )
        #expect(
            HTTPRequestParser.parseRangeHeader("bytes=-250", totalLength: 1000)
            == .valid(ByteRange(start: 750, end: 999))
        )
        #expect(
            HTTPRequestParser.parseRangeHeader("bytes=900-5000", totalLength: 1000)
            == .valid(ByteRange(start: 900, end: 999))
        )
        #expect(
            HTTPRequestParser.parseRangeHeader("bytes=1000-1050", totalLength: 1000)
            == .unsatisfiable
        )
        #expect(
            HTTPRequestParser.parseRangeHeader("bytes=0-10, 20-30", totalLength: 1000)
            == .ignored
        )
        #expect(
            HTTPRequestParser.parseRangeHeader("BYTES=0-4", totalLength: 100)
            == .valid(ByteRange(start: 0, end: 4))
        )
        #expect(HTTPRequestParser.parseRangeHeader("bytes=-5000", totalLength: 100) == .valid(ByteRange(start: 0, end: 99)))
        #expect(HTTPRequestParser.parseRangeHeader("bytes=-0", totalLength: 100) == .unsatisfiable)
        #expect(HTTPRequestParser.parseRangeHeader("bytes=0-", totalLength: 0) == .unsatisfiable)
        #expect(HTTPRequestParser.parseRangeHeader("bytes=+0-10", totalLength: 100) == .ignored)
        #expect(HTTPRequestParser.parseRangeHeader("bytes=10-abc", totalLength: 100) == .ignored)
        #expect(HTTPRequestParser.parseRangeHeader("bytes=-abc", totalLength: 100) == .ignored)
        #expect(HTTPRequestParser.parseRangeHeader("bytes=50-10", totalLength: 100) == .ignored)
    }

    @Test("Rejects blank mid-header lines, control chars, excess headers, oversized lines, and HTTP/2")
    func rejectsAdditionalProtocolViolations() throws {
        let midBlankLine = Data("GET / HTTP/1.1\r\nHost: local\r\n\r\nX-Smuggled: 1\r\n".utf8)
        #expect(throws: HTTPParseError.malformedHeader) {
            _ = try HTTPRequestParser.parseHeaderBlock(midBlankLine)
        }

        let controlInHeader = Data("GET / HTTP/1.1\r\nX-Test: bad\u{000B}value\r\n\r\n".utf8)
        #expect(throws: HTTPParseError.malformedHeader) {
            _ = try HTTPRequestParser.parseHeaderBlock(controlInHeader)
        }

        let delInTarget = Data("GET /\u{007F} HTTP/1.1\r\nHost: local\r\n\r\n".utf8)
        #expect(throws: HTTPParseError.malformedRequestLine) {
            _ = try HTTPRequestParser.parseHeaderBlock(delInTarget)
        }

        let http2 = Data("GET / HTTP/2.0\r\nHost: local\r\n\r\n".utf8)
        #expect(throws: HTTPParseError.unsupportedVersion("HTTP/2.0")) {
            _ = try HTTPRequestParser.parseHeaderBlock(http2)
        }

        let tooLongURI = Data("GET /\(String(repeating: "a", count: HTTPRequestParser.maxRequestLineBytes)) HTTP/1.1\r\n\r\n".utf8)
        #expect(throws: HTTPParseError.uriTooLong) {
            _ = try HTTPRequestParser.parseHeaderBlock(tooLongURI)
        }

        let manyHeaders = (0..<(HTTPRequestParser.maxHeaderCount + 1))
            .map { "X-H-\($0): v" }
            .joined(separator: "\r\n")
        let tooManyHeadersReq = Data("GET / HTTP/1.1\r\n\(manyHeaders)\r\n\r\n".utf8)
        #expect(throws: HTTPParseError.tooManyHeaders) {
            _ = try HTTPRequestParser.parseHeaderBlock(tooManyHeadersReq)
        }

        let queryPlus = Data("GET /api/upload?filename=my+photo%2B1.jpg HTTP/1.0\r\n\r\n".utf8)
        let parsed = try HTTPRequestParser.parseHeaderBlock(queryPlus)
        #expect(parsed.httpVersion == "HTTP/1.0")
        #expect(parsed.queryItems["filename"] == "my photo+1.jpg")
    }
}

// MARK: - Session Token & PIN Security Tests

@Suite("Session Security & Authentication")
struct SessionSecurityTests {

    @Test("Generates cryptographically formatted 256-bit token and 6-digit PIN")
    func credentialGenerationFormat() {
        let creds1 = SessionCredentials.generate()
        let creds2 = SessionCredentials.generate()

        #expect(creds1.token.count == 43)
        #expect(creds1.sessionCookie.count == 43)
        #expect(creds1.pin.count == 6)
        let isNumeric = creds1.pin.allSatisfy(\.isNumber)
        #expect(isNumeric)
        #expect(creds1.formattedPIN.count == 7)
        #expect(creds1.token != creds2.token)
        #expect(creds1.sessionCookie != creds2.sessionCookie)
        #expect(!creds1.token.contains("+"))
        #expect(!creds1.token.contains("/"))
        #expect(!creds1.token.contains("="))
    }

    @Test("Authenticates with valid QR token or formatted 6-digit PIN and verifies cookies")
    func authenticatesTokenAndPIN() {
        let fixed = SessionCredentials(
            token: "AbCdEfGhIjKlMnOpQrStUvWxYz0123456789-_abcde",
            pin: "048291",
            sessionCookie: "ZyXwVuTsRqPoNmLkJiHgFeDcBa9876543210_-zyxwv",
            createdAt: Date()
        )
        let auth = SessionAuthenticator(credentials: fixed)

        let tokenResult = auth.authenticate(token: fixed.token, pin: nil, clientKey: "192.168.1.20")
        #expect(tokenResult == .authorized(sessionCookie: fixed.sessionCookie))

        let pinResult = auth.authenticate(token: nil, pin: "048 291", clientKey: "192.168.1.21")
        #expect(pinResult == .authorized(sessionCookie: fixed.sessionCookie))

        #expect(auth.isAuthorized(cookieHeader: "dropport_session=\(fixed.sessionCookie)", authorizationHeader: nil))
        #expect(auth.isAuthorized(cookieHeader: nil, authorizationHeader: "Bearer \(fixed.token)"))
        #expect(!auth.isAuthorized(cookieHeader: "dropport_session=wrong", authorizationHeader: nil))
        #expect(!auth.isAuthorized(cookieHeader: nil, authorizationHeader: "Bearer wrong"))
        #expect(!auth.isAuthorized(cookieHeader: nil, authorizationHeader: nil))
    }

    @Test("Enforces brute-force lockout after failed attempts and recovers after cooldown")
    func enforcesRateLimitAndRecovers() {
        let clockLock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_700_000_000))
        let fixed = SessionCredentials(
            token: "valid-token-value-for-rate-limit-test-1234567",
            pin: "918273",
            sessionCookie: "valid-cookie-value-for-rate-limit-test-123456",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let auth = SessionAuthenticator(
            credentials: fixed,
            maxFailedAttempts: 3,
            lockoutDuration: 60,
            nowProvider: { clockLock.withLock { $0 } }
        )

        #expect(auth.authenticate(token: nil, pin: "000000", clientKey: "10.0.0.5") == .unauthorized(remainingAttempts: 2))
        #expect(auth.authenticate(token: nil, pin: "111111", clientKey: "10.0.0.5") == .unauthorized(remainingAttempts: 1))
        #expect(auth.authenticate(token: nil, pin: "222222", clientKey: "10.0.0.5") == .rateLimited(retryAfterSeconds: 60))

        // Even the correct PIN is rejected while locked out.
        #expect(auth.authenticate(token: nil, pin: "918273", clientKey: "10.0.0.5") == .rateLimited(retryAfterSeconds: 60))

        // Another client IP is unaffected.
        #expect(auth.authenticate(token: nil, pin: "918273", clientKey: "10.0.0.9") == .authorized(sessionCookie: fixed.sessionCookie))

        // Advance clock past 60-second cooldown.
        clockLock.withLock { $0 = $0.addingTimeInterval(61) }
        #expect(auth.authenticate(token: nil, pin: "918273", clientKey: "10.0.0.5") == .authorized(sessionCookie: fixed.sessionCookie))
    }

    @Test("Rotating session credentials immediately invalidates old token and cookie")
    func rotateInvalidatesOldCredentials() {
        let auth = SessionAuthenticator()
        let oldCreds = auth.currentCredentials()
        #expect(auth.isAuthorized(cookieHeader: "dropport_session=\(oldCreds.sessionCookie)", authorizationHeader: nil))

        let newCreds = auth.rotateCredentials()
        #expect(newCreds.token != oldCreds.token)
        #expect(!auth.isAuthorized(cookieHeader: "dropport_session=\(oldCreds.sessionCookie)", authorizationHeader: nil))
        #expect(!auth.isAuthorized(cookieHeader: nil, authorizationHeader: "Bearer \(oldCreds.token)"))
        #expect(auth.isAuthorized(cookieHeader: "dropport_session=\(newCreds.sessionCookie)", authorizationHeader: nil))
    }

    @Test("Rejects alphanumeric PIN bypasses and bounds rate-limit bucket memory")
    func rejectsMalformedPINsAndBoundsBuckets() {
        let fixed = SessionCredentials(
            token: "AbCdEfGhIjKlMnOpQrStUvWxYz0123456789-_abcde",
            pin: "048291",
            sessionCookie: "ZyXwVuTsRqPoNmLkJiHgFeDcBa9876543210_-zyxwv",
            createdAt: Date()
        )
        let auth = SessionAuthenticator(credentials: fixed, maxFailedAttempts: 2, lockoutDuration: 60)

        #expect(auth.authenticate(token: nil, pin: "048291abc", clientKey: "10.0.0.1") == .unauthorized(remainingAttempts: 1))
        #expect(auth.authenticate(token: nil, pin: "048-291", clientKey: "10.0.0.2") == .authorized(sessionCookie: fixed.sessionCookie))

        for i in 0..<320 {
            _ = auth.authenticate(token: nil, pin: "000000", clientKey: "192.168.1.\(i)")
        }
        // Latest client remains properly rate-limited after bucket pruning.
        #expect(auth.authenticate(token: nil, pin: "000000", clientKey: "192.168.1.319") == .rateLimited(retryAfterSeconds: 60))
    }
}

// MARK: - Filename Sanitization & Path Traversal Tests

@Suite("Filename Sanitization & Path Traversal Defense")
struct FilenameSanitizerTests {

    @Test("Rejects path traversal payloads, separators, drive letters, and NUL bytes")
    func rejectsPathTraversalPayloads() {
        let maliciousNames = [
            "../etc/passwd",
            "..\\Windows\\System32\\cmd.exe",
            "/etc/shadow",
            "subfolder/photo.jpg",
            "subfolder\\photo.jpg",
            ".",
            "..",
            "C:secret.txt",
            "photo\0.jpg",
            "   "
        ]

        for payload in maliciousNames {
            #expect(throws: FilenameValidationError.self) {
                _ = try FilenameSanitizer.validateAndSanitize(payload)
            }
        }
    }

    @Test("Sanitizes dotfiles, bidi override spoofing, reserved names, and unsafe characters")
    func sanitizesEdgeCaseFilenames() throws {
        #expect(try FilenameSanitizer.validateAndSanitize(".env") == "env")
        #expect(try FilenameSanitizer.validateAndSanitize("...hidden.txt") == "hidden.txt")
        #expect(try FilenameSanitizer.validateAndSanitize("report:final<1>.pdf") == "report_final_1_.pdf")
        #expect(try FilenameSanitizer.validateAndSanitize("CON.txt") == "file_CON.txt")
        #expect(try FilenameSanitizer.validateAndSanitize("NUL") == "file_NUL")

        // Unicode Right-To-Left Override spoofing attack
        let bidiSpoof = "invoice\u{202E}gpj.exe"
        let cleaned = try FilenameSanitizer.validateAndSanitize(bidiSpoof)
        #expect(cleaned == "invoicegpj.exe")
        #expect(!cleaned.unicodeScalars.contains(where: { $0.value == 0x202E }))

        // Leading space-dot obfuscation & bare Windows reserved names
        #expect(try FilenameSanitizer.validateAndSanitize(". .a") == "a")
        #expect(try FilenameSanitizer.validateAndSanitize("PRN") == "file_PRN")
        #expect(try FilenameSanitizer.validateAndSanitize("com3.log") == "file_com3.log")
        #expect(throws: FilenameValidationError.invalidCharacters) {
            _ = try FilenameSanitizer.validateAndSanitize(". . .")
        }
        #expect(FilenameSanitizer.sanitize("../../") == "file")
        #expect(FilenameSanitizer.sanitize(". . .", fallbackBase: "fallback") == "fallback")
    }

    @Test("Truncates overly long UTF-8 filenames while preserving extension")
    func truncatesLongFilenamesPreservingExtension() throws {
        let longStem = String(repeating: "a", count: 240)
        let sanitized = try FilenameSanitizer.validateAndSanitize("\(longStem).mp4")
        #expect(sanitized.utf8.count <= FilenameSanitizer.maxUTF8ByteLength)
        #expect(sanitized.hasSuffix(".mp4"))
    }

    @Test("Canonical containment blocks directory escape attempts")
    func verifiesCanonicalDirectoryContainment() throws {
        let baseDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DropPortContainmentTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: baseDir) }

        let safeChild = baseDir.appendingPathComponent("vacation.mov")
        let escapedSibling = baseDir.appendingPathComponent("../escaped.mov")

        #expect(FilenameSanitizer.isContained(safeChild, inside: baseDir))
        #expect(!FilenameSanitizer.isContained(escapedSibling, inside: baseDir))
        #expect(!FilenameSanitizer.isContained(baseDir, inside: baseDir))
    }

    @Test("Content-Disposition header prevents CR/LF header injection and preserves UTF-8")
    func safeContentDispositionHeader() {
        let injected = "hello\"\r\nX-Injected: evil.txt"
        let header = FilenameSanitizer.contentDispositionHeader(for: injected)
        #expect(!header.contains("\r"))
        #expect(!header.contains("\n"))
        #expect(header.hasPrefix("attachment; filename=\""))
        #expect(header.contains("filename*=UTF-8''"))
    }
}

// MARK: - Response Headers & Storage Tests

@Suite("HTTP Responses & Storage Safety")
struct ResponseAndStorageTests {

    @Test("Portal HTML responses include strict offline CSP and security headers")
    func responseSecurityHeaders() {
        let response = HTTPResponseBuilder.buildResponse(
            status: .ok,
            contentType: "text/html; charset=utf-8",
            body: Data("<h1>DropPort</h1>".utf8),
            includePortalCSP: true
        )
        let text = String(decoding: response, as: UTF8.self)
        #expect(text.contains("HTTP/1.1 200 OK\r\n"))
        #expect(text.contains("X-Content-Type-Options: nosniff\r\n"))
        #expect(text.contains("X-Frame-Options: DENY\r\n"))
        #expect(text.contains("Referrer-Policy: no-referrer\r\n"))
        #expect(text.contains("Cache-Control: no-store\r\n"))
        #expect(text.contains("Content-Security-Policy: default-src 'self'"))

        let cookie = HTTPResponseBuilder.sessionCookieHeader(value: "token123")
        #expect(cookie.0 == "Set-Cookie")
        #expect(cookie.1.contains("HttpOnly"))
        #expect(cookie.1.contains("SameSite=Strict"))
    }

    @Test("Storage manager streams upload finalization safely with unique collision suffixes")
    func storageUploadFinalizationAndCollisionNaming() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DropPortStorageTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let storage = PortalStorageManager(
            receivedDirectory: root.appendingPathComponent("Received", isDirectory: true),
            stagingDirectory: root.appendingPathComponent("Staging", isDirectory: true),
            uploadTempDirectory: root.appendingPathComponent("Uploads", isDirectory: true)
        )

        let payload = Data("Hello DropPort LAN".utf8)

        let prep1 = try storage.prepareUpload(sanitizedFilename: "clip.txt", expectedBytes: Int64(payload.count))
        try payload.write(to: prep1.tempURL)
        let saved1 = try storage.finalizeUpload(tempURL: prep1.tempURL, sanitizedFilename: prep1.sanitizedFilename, byteCount: Int64(payload.count))

        let prep2 = try storage.prepareUpload(sanitizedFilename: "clip.txt", expectedBytes: Int64(payload.count))
        try payload.write(to: prep2.tempURL)
        let saved2 = try storage.finalizeUpload(tempURL: prep2.tempURL, sanitizedFilename: prep2.sanitizedFilename, byteCount: Int64(payload.count))

        #expect(saved1.displayName == "clip.txt")
        #expect(saved2.displayName == "clip (2).txt")
        #expect(FileManager.default.fileExists(atPath: saved1.fileURL.path))
        #expect(FileManager.default.fileExists(atPath: saved2.fileURL.path))
        #expect(!FileManager.default.fileExists(atPath: prep1.tempURL.path))
        #expect(!FileManager.default.fileExists(atPath: prep2.tempURL.path))
        #expect(FilenameSanitizer.isContained(saved1.fileURL, inside: storage.receivedDirectory))
        #expect(FilenameSanitizer.isContained(saved2.fileURL, inside: storage.receivedDirectory))
    }
}

// MARK: - Pure-Swift Streaming ZIP & CRC32 Tests

@Suite("Streaming ZIP & CRC32 Archive Builder")
struct StreamingZIPArchiveTests {

    @Test("CRC32 matches IEEE 802.3 standard vector for one-shot and incremental streaming")
    func crc32MatchesStandardVector() {
        let checkVector = Data("123456789".utf8)
        #expect(CRC32Hasher.checksum(checkVector) == 0xCBF4_3926)
        #expect(CRC32Hasher.checksum(Data()) == 0x0000_0000)

        var incremental = CRC32Hasher()
        incremental.update(Data("123".utf8))
        incremental.update(Data("4567".utf8))
        incremental.update(Data("89".utf8))
        #expect(incremental.checksum == 0xCBF4_3926)
    }

    @Test("Streams valid multi-file ZIP archive with accurate headers, CRC32, and byte-for-byte integrity")
    func streamsValidMultiFileZIPArchive() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DropPortZIPTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let fileAURL = root.appendingPathComponent("notes.txt")
        let fileBURL = root.appendingPathComponent("empty.bin")
        let fileCURL = root.appendingPathComponent("photo_tokyo.bin")

        let dataA = Data("DropPort v2.0.0 streaming ZIP check — 123456789".utf8)
        let dataB = Data()
        let dataC = Data((0..<4096).map { UInt8(($0 * 37 + 11) & 0xFF) })

        try dataA.write(to: fileAURL)
        try dataB.write(to: fileBURL)
        try dataC.write(to: fileCURL)

        let sources = [
            ZIPArchiveEntrySource(fileURL: fileAURL, displayName: "notes.txt"),
            ZIPArchiveEntrySource(fileURL: fileBURL, displayName: "empty.bin"),
            ZIPArchiveEntrySource(fileURL: fileCURL, displayName: "東京_photo.bin")
        ]

        let producer = try StreamingZIPProducer(sources: sources)
        var archive = Data()
        // Use an intentionally small odd chunk size (29 bytes) to stress-test header/file/trailer slicing.
        while let chunk = try producer.nextChunk(maxBytes: 29) {
            #expect(chunk.count <= 29)
            archive.append(chunk)
        }

        #expect(Int64(archive.count) == producer.totalArchiveBytes)

        // Verify End of Central Directory (last 22 bytes).
        #expect(archive.count >= 22)
        let eocdOffset = archive.count - 22
        #expect(readUInt32LE(archive, at: eocdOffset) == StreamingZIPProducer.endOfCentralDirectorySignature)
        #expect(readUInt16LE(archive, at: eocdOffset + 8) == 3)
        #expect(readUInt16LE(archive, at: eocdOffset + 10) == 3)
        let cdSize = Int(readUInt32LE(archive, at: eocdOffset + 12))
        let cdOffset = Int(readUInt32LE(archive, at: eocdOffset + 16))
        #expect(cdOffset + cdSize == eocdOffset)

        // Walk Central Directory entries and verify each Local File Header, payload, Data Descriptor, and CRC32.
        let expected: [(name: String, payload: Data)] = [
            ("notes.txt", dataA),
            ("empty.bin", dataB),
            ("東京_photo.bin", dataC)
        ]

        var cursor = cdOffset
        for (idx, exp) in expected.enumerated() {
            #expect(readUInt32LE(archive, at: cursor) == StreamingZIPProducer.centralDirectorySignature)
            #expect(readUInt16LE(archive, at: cursor + 8) == StreamingZIPProducer.generalPurposeFlag)
            #expect(readUInt16LE(archive, at: cursor + 10) == StreamingZIPProducer.compressionMethodStore)

            let cdCRC = readUInt32LE(archive, at: cursor + 16)
            let cdCompSize = Int(readUInt32LE(archive, at: cursor + 20))
            let cdUncompSize = Int(readUInt32LE(archive, at: cursor + 24))
            let nameLen = Int(readUInt16LE(archive, at: cursor + 28))
            let localOffset = Int(readUInt32LE(archive, at: cursor + 42))

            let nameSlice = archive.subdata(in: (cursor + 46)..<(cursor + 46 + nameLen))
            let decodedName = String(decoding: nameSlice, as: UTF8.self)
            #expect(decodedName == exp.name)
            #expect(cdCompSize == exp.payload.count)
            #expect(cdUncompSize == exp.payload.count)
            #expect(cdCRC == CRC32Hasher.checksum(exp.payload))

            // Verify matching Local File Header + stored payload + Data Descriptor at localOffset.
            #expect(readUInt32LE(archive, at: localOffset) == StreamingZIPProducer.localFileHeaderSignature)
            #expect(readUInt16LE(archive, at: localOffset + 6) == StreamingZIPProducer.generalPurposeFlag)
            #expect(readUInt16LE(archive, at: localOffset + 8) == StreamingZIPProducer.compressionMethodStore)
            let localNameLen = Int(readUInt16LE(archive, at: localOffset + 26))
            #expect(localNameLen == nameLen)

            let payloadStart = localOffset + 30 + localNameLen
            let payloadEnd = payloadStart + cdUncompSize
            let extractedPayload = archive.subdata(in: payloadStart..<payloadEnd)
            #expect(extractedPayload == exp.payload, "Payload mismatch for entry \(idx)")

            #expect(readUInt32LE(archive, at: payloadEnd) == StreamingZIPProducer.dataDescriptorSignature)
            #expect(readUInt32LE(archive, at: payloadEnd + 4) == cdCRC)
            #expect(readUInt32LE(archive, at: payloadEnd + 8) == UInt32(exp.payload.count))
            #expect(readUInt32LE(archive, at: payloadEnd + 12) == UInt32(exp.payload.count))

            cursor += 46 + nameLen
        }
        #expect(cursor == eocdOffset)
    }

    @Test("Sanitizes Zip-Slip entry names and deduplicates case-insensitive collisions")
    func sanitizesPathSafeEntryNamesAndDeduplicates() {
        var used: Set<String> = []

        let a = StreamingZIPProducer.uniquePathSafeEntryName(for: "../../etc/passwd", usedLowercasedNames: &used)
        let b = StreamingZIPProducer.uniquePathSafeEntryName(for: "..\\Windows\\cmd.exe", usedLowercasedNames: &used)
        let c = StreamingZIPProducer.uniquePathSafeEntryName(for: "IMG_0001.JPG", usedLowercasedNames: &used)
        let d = StreamingZIPProducer.uniquePathSafeEntryName(for: "img_0001.jpg", usedLowercasedNames: &used)
        let e = StreamingZIPProducer.uniquePathSafeEntryName(for: "IMG_0001.JPG", usedLowercasedNames: &used)
        let f = StreamingZIPProducer.uniquePathSafeEntryName(for: ".secret\u{202E}txt.exe", usedLowercasedNames: &used)

        #expect(a == "passwd")
        #expect(b == "cmd.exe")
        #expect(c == "IMG_0001.JPG")
        #expect(d == "img_0001 (2).jpg")
        #expect(e == "IMG_0001 (3).JPG")
        #expect(!f.hasPrefix("."))
        #expect(!f.unicodeScalars.contains(where: { $0.value == 0x202E }))

        for name in [a, b, c, d, e, f] {
            #expect(!name.contains("/"))
            #expect(!name.contains("\\"))
            #expect(!name.contains(".."))
        }
    }

    @Test("Rejects creating an archive with zero files")
    func rejectsEmptyArchive() {
        #expect(throws: ZIPArchiveError.emptyArchive) {
            _ = try StreamingZIPProducer(sources: [])
        }
    }

    @Test("Rejects directories and detects mid-stream file truncation cleanly")
    func rejectsDirectoryAndDetectsTruncation() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DropPortZIPEdge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(throws: ZIPArchiveError.self) {
            _ = try StreamingZIPProducer(sources: [
                ZIPArchiveEntrySource(fileURL: root, displayName: "folder")
            ])
        }

        let targetURL = root.appendingPathComponent("shrinking.bin")
        try Data(repeating: 0x41, count: 1024).write(to: targetURL)
        let producer = try StreamingZIPProducer(sources: [
            ZIPArchiveEntrySource(fileURL: targetURL, displayName: "shrinking.bin")
        ])

        // Truncate the file after planning to simulate mid-stream shrinkage.
        try Data(repeating: 0x41, count: 10).write(to: targetURL)
        #expect(throws: ZIPArchiveError.unexpectedFileSizeChange) {
            while let _ = try producer.nextChunk(maxBytes: 64) {}
        }
    }

    // MARK: - Little-Endian Binary Test Readers

    private func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        let b0 = UInt16(data[offset])
        let b1 = UInt16(data[offset + 1]) << 8
        return b0 | b1
    }

    private func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        let b0 = UInt32(data[offset])
        let b1 = UInt32(data[offset + 1]) << 8
        let b2 = UInt32(data[offset + 2]) << 16
        let b3 = UInt32(data[offset + 3]) << 24
        return b0 | b1 | b2 | b3
    }
}

// MARK: - Share Extension Handoff & Fallback Container Tests

@Suite("Share Extension Handoff & Sanitization")
struct ShareHandoffTests {

    @Test("Resolves App Group container when provisioned and degrades gracefully to fallback when unavailable")
    func containerResolutionAndGracefulFallback() {
        let fakeGroupRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("FakeGroup-\(UUID().uuidString)", isDirectory: true)
        let fakeFallbackRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("FakeFallback-\(UUID().uuidString)", isDirectory: true)

        let groupResolution = ShareHandoffStore.resolveContainer(
            appGroupIdentifier: DropPortSharedConfig.appGroupIdentifier,
            appGroupURLProvider: { _ in fakeGroupRoot },
            fallbackBaseURL: fakeFallbackRoot
        )
        #expect(groupResolution.mode == .appGroup)
        #expect(groupResolution.rootURL.path.hasPrefix(fakeGroupRoot.path))

        let fallbackResolution = ShareHandoffStore.resolveContainer(
            appGroupIdentifier: DropPortSharedConfig.appGroupIdentifier,
            appGroupURLProvider: { _ in nil },
            fallbackBaseURL: fakeFallbackRoot
        )
        #expect(fallbackResolution.mode == .fallbackLocal)
        #expect(fallbackResolution.rootURL.path.hasPrefix(fakeFallbackRoot.path))
    }

    @Test("Streams shared files and text through handoff container with sanitization and atomic drain")
    func streamsFilesAndTextThroughHandoffQueue() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DropPortHandoffTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ShareHandoffStore(
            appGroupURLProvider: { _ in nil },
            fallbackBaseURL: root
        )
        #expect(!store.isUsingAppGroup)

        let sourceFile = root.appendingPathComponent("raw-video.mov")
        let payload = Data(repeating: 0xAB, count: 16_384)
        try payload.write(to: sourceFile)

        let fileItem = try store.enqueueFile(
            from: sourceFile,
            preferredFilename: "../../vacation:clip<1>.mov"
        )
        #expect(fileItem.kind == .file)
        #expect(fileItem.displayName == "vacation_clip_1_.mov")
        #expect(fileItem.fileSize == Int64(payload.count))

        let resolvedURL = try #require(store.resolvedFileURL(for: fileItem))
        #expect(FilenameSanitizer.isContained(resolvedURL, inside: store.filesDirectory))
        #expect(try Data(contentsOf: resolvedURL) == payload)

        let textItem = try store.enqueueText("  https://github.com/aldxynnn/dropport  \n")
        #expect(textItem.kind == .text)
        #expect(textItem.textPayload == "https://github.com/aldxynnn/dropport")

        let peeked = store.peekQueuedItems()
        #expect(peeked.count == 2)

        let drained = store.drainQueuedItems()
        #expect(drained.count == 2)
        #expect(store.drainQueuedItems().isEmpty)

        store.removeHandoffFile(for: fileItem)
        #expect(!FileManager.default.fileExists(atPath: resolvedURL.path))
    }

    @Test("Rejects empty handoff text and derives sanitized filenames with fallback extensions")
    func validatesTextAndDerivesFallbackExtensions() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DropPortHandoffEdge-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ShareHandoffStore(appGroupURLProvider: { _ in nil }, fallbackBaseURL: root)
        #expect(throws: ShareHandoffError.emptyTextPayload) {
            _ = try store.enqueueText("   \n\t  ")
        }

        let sourceNoExt = URL(fileURLWithPath: "/tmp/IMG_4021")
        let derived = ShareHandoffStore.sanitizedHandoffFilename(
            preferredName: nil,
            sourceURL: sourceNoExt,
            fallbackExtension: "jpg"
        )
        #expect(derived == "IMG_4021.jpg")

        let keepsExistingExt = ShareHandoffStore.sanitizedHandoffFilename(
            preferredName: "slides.pdf",
            sourceURL: sourceNoExt,
            fallbackExtension: "jpg"
        )
        #expect(keepsExistingExt == "slides.pdf")
    }
}

// MARK: - Live Activity & Dynamic Island Formatting Tests

@Suite("Live Activity & Dynamic Island State Formatting")
struct LiveActivityFormattingTests {

    @Test("Formats local host labels, transfer speeds, and progress percentages cleanly")
    func formatsHostSpeedAndProgress() {
        #expect(DropPortLiveActivityFormatter.compactHostLabel(from: "http://192.168.1.42:54321") == "192.168.1.42:54321")
        #expect(DropPortLiveActivityFormatter.compactHostLabel(from: "https://10.0.0.5:8080") == "10.0.0.5:8080")
        #expect(DropPortLiveActivityFormatter.compactHostLabel(from: nil) == "Local Wi-Fi")
        #expect(DropPortLiveActivityFormatter.compactHostLabel(from: "   ") == "Local Wi-Fi")

        #expect(DropPortLiveActivityFormatter.speedLabel(bytesPerSecond: 0) == "")
        #expect(DropPortLiveActivityFormatter.speedLabel(bytesPerSecond: .nan) == "")
        #expect(DropPortLiveActivityFormatter.speedLabel(bytesPerSecond: 512_000) == "512 KB/s")
        #expect(DropPortLiveActivityFormatter.speedLabel(bytesPerSecond: 42_500_000) == "42.5 MB/s")
        #expect(DropPortLiveActivityFormatter.speedLabel(bytesPerSecond: 145_000_000) == "145 MB/s")

        #expect(DropPortLiveActivityFormatter.progressPercentage(for: -0.25) == 0)
        #expect(DropPortLiveActivityFormatter.progressPercentage(for: .nan) == 0)
        #expect(DropPortLiveActivityFormatter.progressPercentage(for: 0.736) == 74)
        #expect(DropPortLiveActivityFormatter.progressPercentage(for: 1.5) == 100)
    }

    @Test("Truncates long filenames while preserving extensions for Dynamic Island widths")
    func truncatesLongFilenamesPreservingExtension() {
        let short = "clip.mov"
        #expect(DropPortLiveActivityFormatter.truncatedFilename(short, maxLength: 24) == "clip.mov")

        let long = "Vacation_4K_ProRes_Master_Export_Final_2026.mov"
        let truncated = DropPortLiveActivityFormatter.truncatedFilename(long, maxLength: 22)
        #expect(truncated.count <= 22)
        #expect(truncated.hasSuffix("….mov"))
    }

    @Test("Maps portal and active transfer states into Live Activity ContentState accurately")
    @MainActor
    func mapsLiveActivityContentStates() {
        let idleState = PortalLiveActivityManager.makeContentState(
            localURL: "http://192.168.1.12:51000",
            formattedPIN: "482 910",
            peerConnected: false,
            peerLabel: nil,
            sharedFileCount: 2,
            receivedFileCount: 1,
            activeTransfer: nil
        )
        #expect(idleState.phase == .live)
        #expect(idleState.localAddress == "192.168.1.12:51000")
        #expect(DropPortLiveActivityFormatter.statusHeadline(for: idleState) == "Portal Live")
        #expect(DropPortLiveActivityFormatter.compactTrailingLabel(for: idleState) == "LIVE")

        let peerState = PortalLiveActivityManager.makeContentState(
            localURL: "http://192.168.1.12:51000",
            formattedPIN: "482 910",
            peerConnected: true,
            peerLabel: "192.168.1.44",
            sharedFileCount: 2,
            receivedFileCount: 1,
            activeTransfer: nil
        )
        #expect(peerState.phase == .peerConnected)
        #expect(DropPortLiveActivityFormatter.statusHeadline(for: peerState) == "Browser Active")
        #expect(DropPortLiveActivityFormatter.compactTrailingLabel(for: peerState) == "Peer")

        let activeUpload = ActiveTransfer(
            filename: "4k_demo.mov",
            direction: .fromBrowser,
            totalBytes: 100_000_000,
            completedBytes: 64_000_000,
            bytesPerSecond: 38_400_000,
            status: .active
        )
        let transferringState = PortalLiveActivityManager.makeContentState(
            localURL: "http://192.168.1.12:51000",
            formattedPIN: "482 910",
            peerConnected: true,
            peerLabel: "192.168.1.44",
            sharedFileCount: 2,
            receivedFileCount: 1,
            activeTransfer: activeUpload
        )
        #expect(transferringState.phase == .transferring)
        #expect(transferringState.activeTransferDirection == .receiving)
        #expect(DropPortLiveActivityFormatter.statusHeadline(for: transferringState) == "Receiving")
        #expect(DropPortLiveActivityFormatter.compactTrailingLabel(for: transferringState) == "64%")
        #expect(DropPortLiveActivityFormatter.directionSymbol(for: transferringState) == "arrow.down.circle.fill")
    }
}

// MARK: - Offline Transfer History (SwiftData) Tests

@Suite("Offline Transfer History Persistence")
struct TransferHistoryStoreTests {

    @Test("Persists transfer records sorted newest-first and clears cleanly")
    @MainActor
    func persistsAndClearsTransferHistory() {
        let store = TransferHistoryStore(inMemory: true)
        #expect(store.isInMemory)
        #expect(store.fetchAll().isEmpty)

        let olderDate = Date(timeIntervalSince1970: 1_750_000_000)
        let newerDate = Date(timeIntervalSince1970: 1_750_000_120)

        store.record(
            filename: "deck.pdf",
            direction: .toBrowser,
            fileSize: 4_200_000,
            status: .completed,
            timestamp: olderDate
        )
        store.record(
            filename: "clip.mov",
            direction: .fromBrowser,
            fileSize: 82_000_000,
            status: .cancelled,
            timestamp: newerDate
        )

        let fetched = store.fetchAll()
        #expect(fetched.count == 2)
        #expect(fetched[0].filename == "clip.mov")
        #expect(fetched[0].direction == .fromBrowser)
        #expect(fetched[0].status == .cancelled)
        #expect(fetched[1].filename == "deck.pdf")
        #expect(fetched[1].direction == .toBrowser)
        #expect(fetched[1].status == .completed)

        store.clearAll()
        #expect(store.fetchAll().isEmpty)
    }

    @Test("Prunes oldest transfer history records when exceeding maxStoredRecords")
    @MainActor
    func prunesOverflowRecordsKeepingNewest() {
        let store = TransferHistoryStore(inMemory: true)
        let baseTime = Date(timeIntervalSince1970: 1_760_000_000)

        for idx in 0..<(TransferHistoryStore.maxStoredRecords + 10) {
            store.record(
                filename: "file-\(idx).bin",
                direction: .toBrowser,
                fileSize: Int64(idx + 1),
                status: .completed,
                timestamp: baseTime.addingTimeInterval(TimeInterval(idx))
            )
        }

        let fetched = store.fetchAll()
        #expect(fetched.count == TransferHistoryStore.maxStoredRecords)
        #expect(fetched.first?.filename == "file-209.bin")
        #expect(fetched.last?.filename == "file-10.bin")
    }
}

// MARK: - Local HTTP Server Loopback Integration Tests

private actor LoopbackPortalFixture {
    var sharedFiles: [SharedFileItem]
    var receivedFiles: [ReceivedFileItem] = []
    var clipboard: [ClipboardEntry] = []
    var downloadCounts: [UUID: Int] = [:]
    var revision: UInt64 = 1

    init(sharedFiles: [SharedFileItem]) {
        self.sharedFiles = sharedFiles
    }

    func snapshot() -> PortalStateSnapshot {
        PortalStateSnapshot(
            revision: revision,
            deviceName: "Test iPhone",
            sharedFiles: sharedFiles,
            receivedFiles: receivedFiles,
            clipboard: clipboard
        )
    }

    func allShared() -> [SharedFileItem] {
        sharedFiles
    }

    func lookupShared(_ id: UUID) -> SharedFileItem? {
        sharedFiles.first { $0.id == id }
    }

    func recordDownload(_ id: UUID) {
        downloadCounts[id, default: 0] += 1
        revision &+= 1
    }

    func recordArchiveDownloads(_ ids: [UUID]) {
        for id in ids {
            downloadCounts[id, default: 0] += 1
        }
        revision &+= 1
    }

    func registerReceived(_ item: ReceivedFileItem) {
        receivedFiles.insert(item, at: 0)
        revision &+= 1
    }

    func addClipboard(_ text: String) -> ClipboardEntry {
        let entry = ClipboardEntry(text: text, origin: .browser)
        clipboard.insert(entry, at: 0)
        revision &+= 1
        return entry
    }
}

@Suite("Local HTTP Server Loopback Integration")
struct LocalHTTPServerIntegrationTests {

    @Test("Serves portal CSP, enforces PIN/token auth & rate limit, streams upload/download/range/ZIP, and clears session")
    func endToEndLoopbackHTTPFlow() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DropPortLoopbackTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let storage = PortalStorageManager(
            receivedDirectory: root.appendingPathComponent("Received", isDirectory: true),
            stagingDirectory: root.appendingPathComponent("Staging", isDirectory: true),
            uploadTempDirectory: root.appendingPathComponent("Uploads", isDirectory: true)
        )
        try storage.ensureDirectoriesExist()

        let outboundA = root.appendingPathComponent("alpha.txt")
        let outboundAData = Data("0123456789ABCDEF".utf8)
        try outboundA.write(to: outboundAData)
        let sharedA = try storage.stageOutboundCopy(from: outboundA, preferredFilename: "alpha.txt")

        let outboundB = root.appendingPathComponent("beta.txt")
        let outboundBData = Data("DropPort-ZIP-Payload".utf8)
        try outboundB.write(to: outboundBData)
        let sharedB = try storage.stageOutboundCopy(from: outboundB, preferredFilename: "beta.txt")

        let creds = SessionCredentials(
            token: "loopback-test-token-0123456789abcdef_ABCDEF",
            pin: "654321",
            sessionCookie: "loopback-cookie-0123456789abcdef_ABCDEFGH",
            createdAt: Date()
        )
        let authenticator = SessionAuthenticator(credentials: creds, maxFailedAttempts: 2, lockoutDuration: 30)
        let fixture = LoopbackPortalFixture(sharedFiles: [sharedA, sharedB])
        let server = LocalHTTPServer()
        defer { server.stop() }

        let handlers = LocalHTTPServerHandlers(
            authenticator: authenticator,
            portalHTMLData: Data("<!doctype html><html><body>DropPort</body></html>".utf8),
            stateSnapshot: { await fixture.snapshot() },
            allSharedFiles: { await fixture.allShared() },
            lookupSharedFile: { id in await fixture.lookupShared(id) },
            recordDownloadCompleted: { id in await fixture.recordDownload(id) },
            recordArchiveDownloadCompleted: { ids in await fixture.recordArchiveDownloads(ids) },
            prepareUploadDestination: { name, expected in
                try storage.prepareUpload(sanitizedFilename: name, expectedBytes: expected)
            },
            finalizeUpload: { tempURL, name, byteCount in
                let item = try storage.finalizeUpload(tempURL: tempURL, sanitizedFilename: name, byteCount: byteCount)
                await fixture.registerReceived(item)
                return item
            },
            addClipboardText: { text in
                await fixture.addClipboard(text)
            },
            onTransferUpdate: { _ in },
            onPeerActivity: { _ in }
        )

        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            server.start(handlers: handlers) { state in
                switch state {
                case .running(let boundPort):
                    let shouldResume = resumed.withLock { flag -> Bool in
                        guard !flag else { return false }
                        flag = true
                        return true
                    }
                    if shouldResume {
                        continuation.resume(returning: boundPort)
                    }
                case .failed(let message):
                    let shouldResume = resumed.withLock { flag -> Bool in
                        guard !flag else { return false }
                        flag = true
                        return true
                    }
                    if shouldResume {
                        continuation.resume(throwing: NSError(
                            domain: "DropPortLoopback",
                            code: 1,
                            userInfo: [NSLocalizedDescriptionKey: message]
                        ))
                    }
                case .stopped, .starting:
                    break
                }
            }
        }

        let baseURL = URL(string: "http://127.0.0.1:\(port)")!
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }

        // 1. Public root serves portal HTML with strict CSP headers
        let (rootData, rootResp) = try await session.data(from: baseURL)
        let rootHTTP = try #require(rootResp as? HTTPURLResponse)
        #expect(rootHTTP.statusCode == 200)
        #expect(rootHTTP.value(forHTTPHeaderField: "X-Frame-Options") == "DENY")
        #expect(rootHTTP.value(forHTTPHeaderField: "Content-Security-Policy")?.contains("default-src 'self'") == true)
        #expect(String(decoding: rootData, as: UTF8.self).contains("DropPort"))

        // 2. Protected state rejects unauthenticated caller
        let (_, unauthResp) = try await session.data(from: baseURL.appendingPathComponent("api/state"))
        #expect((unauthResp as? HTTPURLResponse)?.statusCode == 401)

        // 3. Wrong PIN returns 401; valid QR token succeeds and resets failure count
        var wrongAuth = URLRequest(url: baseURL.appendingPathComponent("api/auth"))
        wrongAuth.httpMethod = "POST"
        wrongAuth.setValue("application/json", forHTTPHeaderField: "Content-Type")
        wrongAuth.httpBody = Data("{\"pin\":\"000000\"}".utf8)
        let (_, bad1) = try await session.data(for: wrongAuth)
        #expect((bad1 as? HTTPURLResponse)?.statusCode == 401)

        // Authenticate with QR token
        var tokenAuth = URLRequest(url: baseURL.appendingPathComponent("api/auth"))
        tokenAuth.httpMethod = "POST"
        tokenAuth.setValue("application/json", forHTTPHeaderField: "Content-Type")
        tokenAuth.httpBody = Data("{\"token\":\"\(creds.token)\"}".utf8)
        let (authData, authResp) = try await session.data(for: tokenAuth)
        let authHTTP = try #require(authResp as? HTTPURLResponse)
        #expect(authHTTP.statusCode == 200)
        let authDTO = try JSONDecoder().decode(AuthResponseDTO.self, from: authData)
        #expect(authDTO.authenticated)

        // 4. Authenticated /api/state returns ETag and supports 304 Not Modified
        let (stateData, stateResp) = try await session.data(from: baseURL.appendingPathComponent("api/state"))
        let stateHTTP = try #require(stateResp as? HTTPURLResponse)
        #expect(stateHTTP.statusCode == 200)
        let etag = try #require(stateHTTP.value(forHTTPHeaderField: "ETag"))
        let stateDTO = try JSONDecoder().decode(PortalStateResponseDTO.self, from: stateData)
        #expect(stateDTO.sharedFiles.count == 2)

        var condReq = URLRequest(url: baseURL.appendingPathComponent("api/state"))
        condReq.setValue(etag, forHTTPHeaderField: "If-None-Match")
        let (_, condResp) = try await session.data(for: condReq)
        #expect((condResp as? HTTPURLResponse)?.statusCode == 304)

        // 5. Upload blocks path traversal and streams valid files to disk
        var badUpload = URLRequest(url: baseURL.appendingPathComponent("api/upload"))
        badUpload.httpMethod = "PUT"
        badUpload.setValue("..%2Fevil.txt", forHTTPHeaderField: "X-DropPort-Filename")
        let (_, badUploadResp) = try await session.upload(for: badUpload, from: Data("x".utf8))
        #expect((badUploadResp as? HTTPURLResponse)?.statusCode == 400)

        let uploadPayload = Data("Uploaded via LAN loopback".utf8)
        var goodUpload = URLRequest(url: baseURL.appendingPathComponent("api/upload"))
        goodUpload.httpMethod = "PUT"
        goodUpload.setValue("note%201.txt", forHTTPHeaderField: "X-DropPort-Filename")
        let (upData, upResp) = try await session.upload(for: goodUpload, from: uploadPayload)
        #expect((upResp as? HTTPURLResponse)?.statusCode == 201)
        let upDTO = try JSONDecoder().decode(UploadSuccessDTO.self, from: upData)
        #expect(upDTO.name == "note 1.txt")
        #expect(upDTO.size == Int64(uploadPayload.count))

        // 6. Byte-range download returns 206 Partial Content
        var rangeReq = URLRequest(url: baseURL.appendingPathComponent("api/files/\(sharedA.id.uuidString)"))
        rangeReq.setValue("bytes=2-6", forHTTPHeaderField: "Range")
        let (rangeData, rangeResp) = try await session.data(for: rangeReq)
        let rangeHTTP = try #require(rangeResp as? HTTPURLResponse)
        #expect(rangeHTTP.statusCode == 206)
        #expect(rangeHTTP.value(forHTTPHeaderField: "Content-Range") == "bytes 2-6/\(outboundAData.count)")
        #expect(String(decoding: rangeData, as: UTF8.self) == "23456")

        // 7. Streaming multi-file ZIP archive download returns valid ZIP with exact Content-Length
        let (zipData, zipResp) = try await session.data(from: baseURL.appendingPathComponent("api/files/archive.zip"))
        let zipHTTP = try #require(zipResp as? HTTPURLResponse)
        #expect(zipHTTP.statusCode == 200)
        #expect(zipHTTP.value(forHTTPHeaderField: "Content-Type") == "application/zip")
        #expect(zipHTTP.expectedContentLength == Int64(zipData.count))
        #expect(zipData.prefix(4) == Data([0x50, 0x4B, 0x03, 0x04])) // PK\x03\x04 local header

        // 8. Clipboard POST + Logout clears cookie
        var clipReq = URLRequest(url: baseURL.appendingPathComponent("api/clipboard"))
        clipReq.httpMethod = "POST"
        clipReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        clipReq.httpBody = Data("{\"text\":\"https://example.com\"}".utf8)
        let (_, clipResp) = try await session.data(for: clipReq)
        #expect((clipResp as? HTTPURLResponse)?.statusCode == 201)

        var logoutReq = URLRequest(url: baseURL.appendingPathComponent("api/logout"))
        logoutReq.httpMethod = "POST"
        let (_, logoutResp) = try await session.data(for: logoutReq)
        #expect((logoutResp as? HTTPURLResponse)?.statusCode == 200)

        let (_, afterLogoutResp) = try await session.data(from: baseURL.appendingPathComponent("api/state"))
        #expect((afterLogoutResp as? HTTPURLResponse)?.statusCode == 401)

        // 9. Repeated failed PIN attempts enforce 429 Too Many Requests with Retry-After
        let (_, retryBad1) = try await session.data(for: wrongAuth)
        #expect((retryBad1 as? HTTPURLResponse)?.statusCode == 401)
        let (_, retryBad2) = try await session.data(for: wrongAuth)
        let rateLimited = try #require(retryBad2 as? HTTPURLResponse)
        #expect(rateLimited.statusCode == 429)
        #expect(rateLimited.value(forHTTPHeaderField: "Retry-After") != nil)
    }
}
