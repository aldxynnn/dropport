import CryptoKit
import Foundation
import os

nonisolated struct SessionCredentials: Equatable, Sendable {
    let token: String
    let pin: String
    let sessionCookie: String
    let createdAt: Date

    var formattedPIN: String {
        guard pin.count == 6 else { return pin }
        let idx = pin.index(pin.startIndex, offsetBy: 3)
        return "\(pin[..<idx]) \(pin[idx...])"
    }

    static func generate(now: Date = Date()) -> SessionCredentials {
        let token = generateBase64URLSecret(byteCount: 32)
        let sessionCookie = generateBase64URLSecret(byteCount: 32)

        var rng = SystemRandomNumberGenerator()
        let numericPIN = Int.random(in: 0...999_999, using: &rng)
        let pin = String(format: "%06d", numericPIN)

        return SessionCredentials(
            token: token,
            pin: pin,
            sessionCookie: sessionCookie,
            createdAt: now
        )
    }

    private static func generateBase64URLSecret(byteCount: Int) -> String {
        let key = SymmetricKey(size: .init(bitCount: byteCount * 8))
        let data = key.withUnsafeBytes { Data($0) }
        return data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

nonisolated enum AuthAttemptResult: Equatable, Sendable {
    case authorized(sessionCookie: String)
    case unauthorized(remainingAttempts: Int)
    case rateLimited(retryAfterSeconds: Int)
}

nonisolated final class SessionAuthenticator: @unchecked Sendable {
    static let sessionCookieName = "dropport_session"

    private struct RateLimitBucket: Sendable {
        var failedAttempts: Int = 0
        var lockedUntil: Date?
        var lastAttemptAt: Date = .distantPast
    }

    private struct State: Sendable {
        var credentials: SessionCredentials
        var buckets: [String: RateLimitBucket] = [:]
    }

    private static let maxTrackedBuckets = 256

    private let lock: OSAllocatedUnfairLock<State>
    private let maxFailedAttempts: Int
    private let lockoutDuration: TimeInterval
    private let nowProvider: @Sendable () -> Date

    init(
        credentials: SessionCredentials = SessionCredentials.generate(),
        maxFailedAttempts: Int = 5,
        lockoutDuration: TimeInterval = 60,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.lock = OSAllocatedUnfairLock(initialState: State(credentials: credentials))
        self.maxFailedAttempts = max(1, maxFailedAttempts)
        self.lockoutDuration = max(1, lockoutDuration)
        self.nowProvider = nowProvider
    }

    func currentCredentials() -> SessionCredentials {
        lock.withLock { $0.credentials }
    }

    @discardableResult
    func rotateCredentials() -> SessionCredentials {
        let now = nowProvider()
        let fresh = SessionCredentials.generate(now: now)
        lock.withLock { state in
            state.credentials = fresh
            state.buckets.removeAll()
        }
        return fresh
    }

    func authenticate(token: String?, pin: String?, clientKey: String) -> AuthAttemptResult {
        let now = nowProvider()
        let normalizedClient = clientKey.isEmpty ? "unknown" : clientKey

        return lock.withLock { state in
            var bucket = state.buckets[normalizedClient] ?? RateLimitBucket()

            if let lockedUntil = bucket.lockedUntil {
                if now < lockedUntil {
                    let retryAfter = max(1, Int(ceil(lockedUntil.timeIntervalSince(now))))
                    return .rateLimited(retryAfterSeconds: retryAfter)
                } else {
                    bucket.failedAttempts = 0
                    bucket.lockedUntil = nil
                }
            }

            if let candidateToken = token?.trimmingCharacters(in: .whitespacesAndNewlines),
               !candidateToken.isEmpty,
               Self.constantTimeEquals(candidateToken, state.credentials.token) {
                state.buckets.removeValue(forKey: normalizedClient)
                return .authorized(sessionCookie: state.credentials.sessionCookie)
            }

            if let rawPIN = pin,
               rawPIN.unicodeScalars.allSatisfy({ ($0.value >= 0x30 && $0.value <= 0x39) || $0 == " " || $0 == "-" }) {
                let normalizedPIN = String(rawPIN.unicodeScalars.filter { $0.value >= 0x30 && $0.value <= 0x39 })
                if normalizedPIN.count == 6,
                   Self.constantTimeEquals(normalizedPIN, state.credentials.pin) {
                    state.buckets.removeValue(forKey: normalizedClient)
                    return .authorized(sessionCookie: state.credentials.sessionCookie)
                }
            }

            bucket.lastAttemptAt = now
            bucket.failedAttempts += 1
            if bucket.failedAttempts >= maxFailedAttempts {
                bucket.lockedUntil = now.addingTimeInterval(lockoutDuration)
                state.buckets[normalizedClient] = bucket
                Self.pruneBucketsIfNeeded(&state.buckets, now: now, preserving: normalizedClient)
                return .rateLimited(retryAfterSeconds: Int(ceil(lockoutDuration)))
            } else {
                state.buckets[normalizedClient] = bucket
                Self.pruneBucketsIfNeeded(&state.buckets, now: now, preserving: normalizedClient)
                let remaining = max(0, maxFailedAttempts - bucket.failedAttempts)
                return .unauthorized(remainingAttempts: remaining)
            }
        }
    }

    func isAuthorized(cookieHeader: String?, authorizationHeader: String?) -> Bool {
        let creds = lock.withLock { $0.credentials }

        if let auth = authorizationHeader?.trimmingCharacters(in: .whitespacesAndNewlines) {
            let prefix = "Bearer "
            if auth.count > prefix.count,
               auth.prefix(prefix.count).caseInsensitiveCompare(prefix) == .orderedSame {
                let bearer = String(auth.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                if Self.constantTimeEquals(bearer, creds.token) {
                    return true
                }
            }
        }

        if let cookieHeader,
           let cookieValue = Self.extractCookie(named: Self.sessionCookieName, from: cookieHeader),
           Self.constantTimeEquals(cookieValue, creds.sessionCookie) {
            return true
        }

        return false
    }

    /// Constant-time string comparison using fixed-width SHA-256 digests so neither length
    /// nor prefix mismatches leak via timing side-channels.
    static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let lhsDigest = Array(SHA256.hash(data: Data(lhs.utf8)))
        let rhsDigest = Array(SHA256.hash(data: Data(rhs.utf8)))
        var diff: UInt8 = 0
        for i in 0..<lhsDigest.count {
            diff |= lhsDigest[i] ^ rhsDigest[i]
        }
        return diff == 0
    }

    static func extractCookie(named name: String, from cookieHeader: String) -> String? {
        for segment in cookieHeader.split(separator: ";") {
            let trimmed = segment.trimmingCharacters(in: .whitespaces)
            guard let eqIndex = trimmed.firstIndex(of: "=") else { continue }
            let key = trimmed[..<eqIndex].trimmingCharacters(in: .whitespaces)
            if key == name {
                return String(trimmed[trimmed.index(after: eqIndex)...]).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    private static func pruneBucketsIfNeeded(
        _ buckets: inout [String: RateLimitBucket],
        now: Date,
        preserving currentKey: String
    ) {
        guard buckets.count > maxTrackedBuckets else { return }

        // First drop expired lockouts and stale unlocked buckets.
        buckets = buckets.filter { key, bucket in
            if key == currentKey { return true }
            if let lockedUntil = bucket.lockedUntil {
                return now < lockedUntil
            }
            return now.timeIntervalSince(bucket.lastAttemptAt) < 300
        }

        // Hard cap: evict oldest entries if still above limit.
        if buckets.count > maxTrackedBuckets {
            let overflow = buckets.count - maxTrackedBuckets
            let oldestKeys = buckets
                .filter { $0.key != currentKey }
                .sorted { $0.value.lastAttemptAt < $1.value.lastAttemptAt }
                .prefix(overflow)
                .map(\.key)
            for key in oldestKeys {
                buckets.removeValue(forKey: key)
            }
        }
    }
}
