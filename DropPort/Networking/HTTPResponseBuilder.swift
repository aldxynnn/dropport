import Foundation

nonisolated enum HTTPResponseBuilder {
    /// Strict local-only Content-Security-Policy for the embedded single-page Web Portal.
    static let portalContentSecurityPolicy =
        "default-src 'self'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src 'self' data: blob:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'"

    static func buildHeaderData(
        status: HTTPStatus,
        contentType: String? = nil,
        contentLength: Int64? = nil,
        extraHeaders: [(String, String)] = [],
        includePortalCSP: Bool = false
    ) -> Data {
        var lines: [String] = []
        lines.reserveCapacity(12 + extraHeaders.count)
        lines.append("HTTP/1.1 \(status.rawValue) \(status.reasonPhrase)")

        if let contentType {
            lines.append("Content-Type: \(sanitizeHeaderValue(contentType))")
        }
        if let contentLength {
            lines.append("Content-Length: \(max(0, contentLength))")
        }

        lines.append("X-Content-Type-Options: nosniff")
        lines.append("X-Frame-Options: DENY")
        lines.append("Referrer-Policy: no-referrer")
        lines.append("Cache-Control: no-store")
        lines.append("Connection: close")

        if includePortalCSP {
            lines.append("Content-Security-Policy: \(portalContentSecurityPolicy)")
        }

        for (name, value) in extraHeaders {
            let safeName = sanitizeHeaderName(name)
            guard !safeName.isEmpty else { continue }
            lines.append("\(safeName): \(sanitizeHeaderValue(value))")
        }

        let headString = lines.joined(separator: "\r\n") + "\r\n\r\n"
        return Data(headString.utf8)
    }

    static func buildResponse(
        status: HTTPStatus,
        contentType: String? = nil,
        body: Data = Data(),
        extraHeaders: [(String, String)] = [],
        includePortalCSP: Bool = false
    ) -> Data {
        var response = buildHeaderData(
            status: status,
            contentType: contentType,
            contentLength: Int64(body.count),
            extraHeaders: extraHeaders,
            includePortalCSP: includePortalCSP
        )
        response.append(body)
        return response
    }

    static func buildJSONResponse<T: Encodable>(
        status: HTTPStatus = .ok,
        value: T,
        extraHeaders: [(String, String)] = []
    ) -> Data {
        let encoder = JSONEncoder()
        let body = (try? encoder.encode(value)) ?? Data("{\"error\":\"Encoding failed\"}".utf8)
        return buildResponse(
            status: status,
            contentType: "application/json; charset=utf-8",
            body: body,
            extraHeaders: extraHeaders
        )
    }

    static func buildErrorResponse(
        status: HTTPStatus,
        message: String,
        retryAfter: Int? = nil
    ) -> Data {
        var extraHeaders: [(String, String)] = []
        if let retryAfter {
            extraHeaders.append(("Retry-After", "\(max(1, retryAfter))"))
        }
        let payload = ErrorResponseDTO(error: message, retryAfter: retryAfter)
        return buildJSONResponse(status: status, value: payload, extraHeaders: extraHeaders)
    }

    static func sessionCookieHeader(value: String) -> (String, String) {
        let safeValue = sanitizeHeaderValue(value)
        return (
            "Set-Cookie",
            "\(SessionAuthenticator.sessionCookieName)=\(safeValue); Path=/; HttpOnly; SameSite=Strict"
        )
    }

    static func clearSessionCookieHeader() -> (String, String) {
        (
            "Set-Cookie",
            "\(SessionAuthenticator.sessionCookieName)=; Path=/; Max-Age=0; HttpOnly; SameSite=Strict"
        )
    }

    private static func sanitizeHeaderName(_ input: String) -> String {
        String(input.unicodeScalars.filter { scalar in
            scalar.value > 0x20 && scalar.value < 0x7F && scalar != ":"
        })
    }

    private static func sanitizeHeaderValue(_ input: String) -> String {
        String(input.unicodeScalars.filter { scalar in
            scalar.value >= 0x20 && scalar.value != 0x7F
        })
    }
}
