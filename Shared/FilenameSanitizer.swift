import Foundation

nonisolated enum FilenameValidationError: Error, Equatable, Sendable {
    case emptyFilename
    case pathTraversalDetected
    case invalidCharacters
}

nonisolated enum FilenameSanitizer {
    /// Maximum UTF-8 byte length for a sanitized filename, leaving headroom for collision suffixes.
    static let maxUTF8ByteLength = 180

    private static let windowsReservedNames: Set<String> = [
        "CON", "PRN", "AUX", "NUL",
        "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9"
    ]

    private static let unsafeFilenameChars: Set<Character> = [
        "<", ">", ":", "\"", "/", "\\", "|", "?", "*"
    ]

    /// Unicode bidirectional override & invisible formatting scalars used in filename spoofing.
    private static let forbiddenScalars: Set<UInt32> = [
        0x200E, 0x200F, // LRM, RLM
        0x202A, 0x202B, 0x202C, 0x202D, 0x202E, // Bidi embedding / override
        0x2066, 0x2067, 0x2068, 0x2069, // Bidi isolates
        0xFEFF // BOM
    ]

    /// Strictly validates an untrusted client-supplied filename (rejecting path traversal,
    /// directory separators, and NUL bytes) and returns a safe single-component filename.
    static func validateAndSanitize(_ rawInput: String) throws -> String {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw FilenameValidationError.emptyFilename
        }

        // Reject NUL bytes anywhere in the input.
        if rawInput.unicodeScalars.contains(where: { $0.value == 0 }) {
            throw FilenameValidationError.invalidCharacters
        }

        // Reject any path separator (POSIX or Windows) or explicit dot-traversal names.
        if trimmed.contains("/") || trimmed.contains("\\") {
            throw FilenameValidationError.pathTraversalDetected
        }
        if trimmed == "." || trimmed == ".." {
            throw FilenameValidationError.pathTraversalDetected
        }
        // Reject Windows drive-letter prefix patterns like "C:file.txt".
        if trimmed.count >= 2 {
            let chars = Array(trimmed)
            if chars[0].isASCII && chars[0].isLetter && chars[1] == ":" {
                throw FilenameValidationError.pathTraversalDetected
            }
        }

        let cleaned = sanitizeComponent(trimmed)
        guard !cleaned.isEmpty, cleaned != ".", cleaned != ".." else {
            throw FilenameValidationError.invalidCharacters
        }

        return applyLengthAndReservationRules(cleaned)
    }

    /// Always returns a guaranteed-safe filename for internal staging or fallback use.
    static func sanitize(_ rawInput: String, fallbackBase: String = "file") -> String {
        // Strip NUL bytes first and split on both POSIX and Windows separators.
        let withoutNul = String(rawInput.unicodeScalars.filter { $0.value != 0 })
        let normalizedSeparators = withoutNul.replacingOccurrences(of: "\\", with: "/")
        let lastComponent = normalizedSeparators
            .split(separator: "/", omittingEmptySubsequences: true)
            .last
            .map(String.init) ?? ""

        let cleaned = sanitizeComponent(lastComponent)
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            return fallbackBase
        }
        return applyLengthAndReservationRules(cleaned)
    }

    /// Ensures `fileURL` resolves strictly inside `directoryURL` after symlink and `..` canonicalization.
    static func isContained(_ fileURL: URL, inside directoryURL: URL) -> Bool {
        let canonicalDirectory = directoryURL.standardizedFileURL.resolvingSymlinksInPath().path
        let canonicalFile = fileURL.standardizedFileURL.resolvingSymlinksInPath().path

        guard !canonicalDirectory.isEmpty, canonicalFile != canonicalDirectory else {
            return false
        }
        let prefix = canonicalDirectory.hasSuffix("/") ? canonicalDirectory : canonicalDirectory + "/"
        return canonicalFile.hasPrefix(prefix)
    }

    /// Generates an RFC 5987 safe `Content-Disposition` header immune to header injection.
    static func contentDispositionHeader(for filename: String) -> String {
        let safe = sanitize(filename)
        // ASCII fallback for legacy clients (strip quotes, backslashes, non-ASCII, control chars).
        let asciiFallback = String(safe.unicodeScalars.compactMap { scalar -> Character? in
            guard scalar.value >= 0x20, scalar.value <= 0x7E else { return "_" }
            let ch = Character(scalar)
            if ch == "\"" || ch == "\\" || ch == ";" { return "_" }
            return ch
        })
        let finalFallback = asciiFallback.isEmpty ? "file" : asciiFallback

        // RFC 5987 attr-char percent-encoding for full UTF-8 filename preservation.
        var encoded = ""
        for byte in safe.utf8 {
            if isRFC5987AttrByte(byte) {
                encoded.append(Character(UnicodeScalar(byte)))
            } else {
                encoded.append(String(format: "%%%02X", byte))
            }
        }

        return "attachment; filename=\"\(finalFallback)\"; filename*=UTF-8''\(encoded)"
    }

    // MARK: - Private Helpers

    private static func sanitizeComponent(_ input: String) -> String {
        var result = ""
        result.reserveCapacity(input.count)

        for scalar in input.unicodeScalars {
            // Strip ASCII control characters (0x00...0x1F, 0x7F) and forbidden bidi overrides.
            if scalar.value < 0x20 || scalar.value == 0x7F || forbiddenScalars.contains(scalar.value) {
                continue
            }
            if CharacterSet.controlCharacters.contains(scalar) {
                continue
            }
            let ch = Character(scalar)
            if unsafeFilenameChars.contains(ch) {
                result.append("_")
            } else {
                result.append(ch)
            }
        }

        // Collapse whitespace at ends and strip leading/trailing dots and spaces
        // to prevent hidden dotfiles (".env", ". .a") or invalid Windows trailing chars.
        var trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasPrefix(".") || trimmed.hasPrefix(" ") {
            trimmed.removeFirst()
        }
        while trimmed.hasSuffix(".") || trimmed.hasSuffix(" ") {
            trimmed.removeLast()
        }
        return trimmed
    }

    private static func applyLengthAndReservationRules(_ filename: String) -> String {
        var name = filename

        // Check Windows reserved base names (e.g., "CON.txt" or "NUL").
        let nsName = name as NSString
        let ext = nsName.pathExtension
        let stem = ext.isEmpty ? name : nsName.deletingPathExtension

        if windowsReservedNames.contains(stem.uppercased()) {
            name = "file_\(name)"
        }

        // Truncate safely by UTF-8 byte budget while preserving a reasonable extension.
        if name.utf8.count <= maxUTF8ByteLength {
            return name
        }

        let currentNS = name as NSString
        let currentExt = currentNS.pathExtension
        let hasUsableExtension = !currentExt.isEmpty && currentExt.utf8.count <= 24

        if hasUsableExtension {
            let suffix = ".\(currentExt)"
            let stemBudget = max(1, maxUTF8ByteLength - suffix.utf8.count)
            let truncatedStem = truncateUTF8(currentNS.deletingPathExtension, maxBytes: stemBudget)
            let finalStem = truncatedStem.isEmpty ? "file" : truncatedStem
            return finalStem + suffix
        } else {
            let truncated = truncateUTF8(name, maxBytes: maxUTF8ByteLength)
            return truncated.isEmpty ? "file" : truncated
        }
    }

    private static func truncateUTF8(_ string: String, maxBytes: Int) -> String {
        guard maxBytes > 0 else { return "" }
        var output = ""
        var byteCount = 0
        for character in string {
            let charBytes = String(character).utf8.count
            if byteCount + charBytes > maxBytes {
                break
            }
            output.append(character)
            byteCount += charBytes
        }
        return output.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    }

    private static func isRFC5987AttrByte(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "A")...UInt8(ascii: "Z"),
             UInt8(ascii: "a")...UInt8(ascii: "z"),
             UInt8(ascii: "0")...UInt8(ascii: "9"),
             UInt8(ascii: "!"), UInt8(ascii: "#"), UInt8(ascii: "$"), UInt8(ascii: "&"),
             UInt8(ascii: "+"), UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "^"),
             UInt8(ascii: "_"), UInt8(ascii: "`"), UInt8(ascii: "|"), UInt8(ascii: "~"):
            return true
        default:
            return false
        }
    }
}
