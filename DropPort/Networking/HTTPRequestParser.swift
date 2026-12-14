import Foundation

nonisolated enum HTTPRequestParser {
    static let maxHeaderBytes = 16 * 1024
    static let maxRequestLineBytes = 2048
    static let maxHeaderCount = 64
    static let headerTerminator = Data([0x0D, 0x0A, 0x0D, 0x0A]) // \r\n\r\n

    /// Locates the end of the HTTP header section (`\r\n\r\n`).
    /// Returns the index immediately after `\r\n\r\n` (where the body begins), or `nil` if incomplete.
    static func findBodyStartIndex(in buffer: Data) throws -> Data.Index? {
        if let range = buffer.range(of: headerTerminator) {
            let headerByteLength = buffer.distance(from: buffer.startIndex, to: range.upperBound)
            if headerByteLength > maxHeaderBytes {
                throw HTTPParseError.headersTooLarge
            }
            return range.upperBound
        }
        if buffer.count > maxHeaderBytes {
            throw HTTPParseError.headersTooLarge
        }
        return nil
    }

    /// Parses a complete HTTP/1.1 header block (with or without trailing `\r\n\r\n`).
    static func parseHeaderBlock(_ data: Data) throws -> HTTPRequestHeader {
        if data.count > maxHeaderBytes {
            throw HTTPParseError.headersTooLarge
        }
        let headerBytes: Data
        if data.count >= Self.headerTerminator.count,
           data.suffix(Self.headerTerminator.count) == Self.headerTerminator {
            headerBytes = data.dropLast(Self.headerTerminator.count)
        } else {
            headerBytes = data
        }

        guard let trimmedBlock = String(data: headerBytes, encoding: .utf8)
            ?? String(data: headerBytes, encoding: .isoLatin1) else {
            throw HTTPParseError.malformedRequestLine
        }

        var lines = trimmedBlock.components(separatedBy: "\r\n")
        if lines.count > 1, lines.last == "" {
            lines.removeLast()
        }
        guard let requestLine = lines.first, !requestLine.isEmpty else {
            throw HTTPParseError.malformedRequestLine
        }
        if requestLine.utf8.count > maxRequestLineBytes {
            throw HTTPParseError.uriTooLong
        }
        if containsForbiddenControlScalar(requestLine, allowTab: false) {
            throw HTTPParseError.malformedRequestLine
        }

        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3 else {
            throw HTTPParseError.malformedRequestLine
        }

        let methodString = String(parts[0])
        let rawTarget = String(parts[1])
        let httpVersion = String(parts[2])

        guard let method = HTTPMethod(rawValue: methodString) else {
            throw HTTPParseError.unsupportedMethod(methodString)
        }
        guard rawTarget.hasPrefix("/") else {
            throw HTTPParseError.malformedRequestLine
        }
        guard httpVersion == "HTTP/1.1" || httpVersion == "HTTP/1.0" else {
            throw HTTPParseError.unsupportedVersion(httpVersion)
        }

        let headerLines = lines.dropFirst()
        if headerLines.count > maxHeaderCount {
            throw HTTPParseError.tooManyHeaders
        }

        var headers: [String: String] = [:]
        headers.reserveCapacity(headerLines.count)
        var parsedContentLength: Int64?

        for line in headerLines {
            if line.isEmpty {
                throw HTTPParseError.malformedHeader
            }
            if containsForbiddenControlScalar(line, allowTab: true) {
                throw HTTPParseError.malformedHeader
            }
            guard let colonIndex = line.firstIndex(of: ":") else {
                throw HTTPParseError.malformedHeader
            }

            let rawName = String(line[..<colonIndex])
            guard !rawName.isEmpty, isValidHeaderName(rawName) else {
                throw HTTPParseError.malformedHeader
            }

            let name = rawName.lowercased()
            let value = String(line[line.index(after: colonIndex)...])
                .trimmingCharacters(in: CharacterSet(charactersIn: " \t"))

            if name == "transfer-encoding" {
                throw HTTPParseError.unsupportedTransferEncoding
            }

            if name == "content-length" {
                guard !value.isEmpty,
                      value.allSatisfy({ $0.isASCII && $0.isNumber }),
                      let length = Int64(value),
                      length >= 0 else {
                    throw HTTPParseError.invalidContentLength
                }
                if let existing = parsedContentLength, existing != length {
                    throw HTTPParseError.conflictingContentLength
                }
                parsedContentLength = length
                headers[name] = value
            } else if name == "cookie", let existing = headers[name] {
                headers[name] = "\(existing); \(value)"
            } else {
                headers[name] = value
            }
        }

        let (path, queryItems) = try parseTarget(rawTarget)

        return HTTPRequestHeader(
            method: method,
            rawTarget: rawTarget,
            path: path,
            queryItems: queryItems,
            httpVersion: httpVersion,
            headers: headers,
            contentLength: parsedContentLength
        )
    }

    /// Parses a single HTTP `Range: bytes=...` header against a known resource size.
    static func parseRangeHeader(_ headerValue: String, totalLength: Int64) -> RangeParseResult {
        guard totalLength > 0 else { return .unsatisfiable }
        let trimmed = headerValue.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased().hasPrefix("bytes=") else { return .ignored }

        let spec = String(trimmed.dropFirst("bytes=".count)).trimmingCharacters(in: .whitespaces)
        // Multi-range requests are ignored (we fall back to a clean full 200 response).
        guard !spec.contains(",") else { return .ignored }

        let parts = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return .ignored }

        let startStr = String(parts[0]).trimmingCharacters(in: .whitespaces)
        let endStr = String(parts[1]).trimmingCharacters(in: .whitespaces)

        if startStr.isEmpty {
            // Suffix range: bytes=-500 (last 500 bytes)
            guard isASCIIDigits(endStr), let suffix = Int64(endStr) else {
                return .ignored
            }
            guard suffix > 0 else { return .unsatisfiable }
            let start = max(0, totalLength - suffix)
            return .valid(ByteRange(start: start, end: totalLength - 1))
        }

        guard isASCIIDigits(startStr), let start = Int64(startStr), start >= 0 else {
            return .ignored
        }
        if start >= totalLength {
            return .unsatisfiable
        }

        if endStr.isEmpty {
            return .valid(ByteRange(start: start, end: totalLength - 1))
        }

        guard isASCIIDigits(endStr), let requestedEnd = Int64(endStr) else {
            return .ignored
        }
        guard requestedEnd >= start else {
            return .ignored
        }
        let clampedEnd = min(requestedEnd, totalLength - 1)
        return .valid(ByteRange(start: start, end: clampedEnd))
    }

    // MARK: - Private Helpers

    private static func isASCIIDigits(_ value: String) -> Bool {
        !value.isEmpty && value.unicodeScalars.allSatisfy { $0.value >= 0x30 && $0.value <= 0x39 }
    }

    private static func containsForbiddenControlScalar(_ string: String, allowTab: Bool) -> Bool {
        string.unicodeScalars.contains { scalar in
            if allowTab && scalar.value == 0x09 {
                return false
            }
            return scalar.value < 0x20 || scalar.value == 0x7F
        }
    }

    private static func isValidHeaderName(_ name: String) -> Bool {
        for scalar in name.unicodeScalars {
            let v = scalar.value
            // RFC 9110 tchar subset: visible ASCII excluding delimiters and whitespace
            if v <= 0x20 || v >= 0x7F { return false }
            switch Character(scalar) {
            case "(", ")", "<", ">", "@", ",", ";", ":", "\\", "\"", "/", "[", "]", "?", "=", "{", "}":
                return false
            default:
                continue
            }
        }
        return true
    }

    private static func parseTarget(_ rawTarget: String) throws -> (String, [String: String]) {
        let rawPath: String
        let rawQuery: String?

        if let qIndex = rawTarget.firstIndex(of: "?") {
            rawPath = String(rawTarget[..<qIndex])
            rawQuery = String(rawTarget[rawTarget.index(after: qIndex)...])
        } else {
            rawPath = rawTarget
            rawQuery = nil
        }

        guard let decodedPath = rawPath.removingPercentEncoding else {
            throw HTTPParseError.malformedRequestLine
        }
        // Reject embedded NUL bytes or raw traversal segments in request path.
        if decodedPath.unicodeScalars.contains(where: { $0.value == 0x00 || $0.value == 0x5C }) {
            throw HTTPParseError.malformedRequestLine
        }

        var queryItems: [String: String] = [:]
        if let rawQuery, !rawQuery.isEmpty {
            for pair in rawQuery.split(separator: "&") {
                if let eqIndex = pair.firstIndex(of: "=") {
                    let rawKey = String(pair[..<eqIndex]).replacingOccurrences(of: "+", with: " ")
                    let rawVal = String(pair[pair.index(after: eqIndex)...]).replacingOccurrences(of: "+", with: " ")
                    if let key = rawKey.removingPercentEncoding,
                       let val = rawVal.removingPercentEncoding {
                        queryItems[key] = val
                    }
                } else {
                    let rawKey = String(pair).replacingOccurrences(of: "+", with: " ")
                    if let key = rawKey.removingPercentEncoding {
                        queryItems[key] = ""
                    }
                }
            }
        }

        return (decodedPath, queryItems)
    }
}
