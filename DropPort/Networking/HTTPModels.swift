import Foundation

nonisolated enum HTTPMethod: String, Equatable, Sendable {
    case get = "GET"
    case head = "HEAD"
    case post = "POST"
    case put = "PUT"
    case delete = "DELETE"
    case options = "OPTIONS"
}

nonisolated enum HTTPStatus: Int, Equatable, Sendable {
    case ok = 200
    case created = 201
    case noContent = 204
    case partialContent = 206
    case notModified = 304
    case badRequest = 400
    case unauthorized = 401
    case forbidden = 403
    case notFound = 404
    case methodNotAllowed = 405
    case lengthRequired = 411
    case payloadTooLarge = 413
    case uriTooLong = 414
    case rangeNotSatisfiable = 416
    case tooManyRequests = 429
    case requestHeaderFieldsTooLarge = 431
    case internalServerError = 500
    case notImplemented = 501
    case insufficientStorage = 507

    var reasonPhrase: String {
        switch self {
        case .ok: return "OK"
        case .created: return "Created"
        case .noContent: return "No Content"
        case .partialContent: return "Partial Content"
        case .notModified: return "Not Modified"
        case .badRequest: return "Bad Request"
        case .unauthorized: return "Unauthorized"
        case .forbidden: return "Forbidden"
        case .notFound: return "Not Found"
        case .methodNotAllowed: return "Method Not Allowed"
        case .lengthRequired: return "Length Required"
        case .payloadTooLarge: return "Payload Too Large"
        case .uriTooLong: return "URI Too Long"
        case .rangeNotSatisfiable: return "Range Not Satisfiable"
        case .tooManyRequests: return "Too Many Requests"
        case .requestHeaderFieldsTooLarge: return "Request Header Fields Too Large"
        case .internalServerError: return "Internal Server Error"
        case .notImplemented: return "Not Implemented"
        case .insufficientStorage: return "Insufficient Storage"
        }
    }
}

nonisolated struct ByteRange: Equatable, Sendable {
    let start: Int64
    let end: Int64

    var length: Int64 {
        end - start + 1
    }
}

nonisolated enum RangeParseResult: Equatable, Sendable {
    case valid(ByteRange)
    case unsatisfiable
    case ignored
}

nonisolated struct HTTPRequestHeader: Equatable, Sendable {
    let method: HTTPMethod
    let rawTarget: String
    let path: String
    let queryItems: [String: String]
    let httpVersion: String
    let headers: [String: String]
    let contentLength: Int64?

    func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }
}

nonisolated enum HTTPParseError: Error, Equatable, Sendable {
    case incomplete
    case malformedRequestLine
    case unsupportedMethod(String)
    case unsupportedVersion(String)
    case uriTooLong
    case headersTooLarge
    case tooManyHeaders
    case malformedHeader
    case invalidContentLength
    case conflictingContentLength
    case unsupportedTransferEncoding

    var httpStatus: HTTPStatus {
        switch self {
        case .incomplete, .malformedRequestLine, .malformedHeader,
             .invalidContentLength, .conflictingContentLength:
            return .badRequest
        case .unsupportedMethod:
            return .methodNotAllowed
        case .unsupportedVersion, .unsupportedTransferEncoding:
            return .notImplemented
        case .uriTooLong:
            return .uriTooLong
        case .headersTooLarge, .tooManyHeaders:
            return .requestHeaderFieldsTooLarge
        }
    }
}
