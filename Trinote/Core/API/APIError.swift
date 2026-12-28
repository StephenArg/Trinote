import Foundation

enum APIError: LocalizedError, Sendable {
    case invalidURL
    case invalidResponse
    case unauthorized
    case notFound(String)
    case serverError(statusCode: Int, message: String?)
    case networkUnavailable
    case timeout
    case certificateError
    case decodingFailed(String)
    case encodingFailed(String)
    /// Server requires a TOTP code to complete login.
    case totpRequired
    /// The submitted TOTP code was incorrect.
    case totpInvalid
    /// No valid Trilium session (replaces legacy ETAPI "no token").
    case noToken
    case connectionRefused
    case cancelled
    /// Trilium answered `{ success: false, message }` (with HTTP 200), e.g. a move it would not make.
    case rejected(String)
    /// Trilium sync 42+ gave no sync session for its sync routes (`POST /api/login/sync`). Only the pull is affected.
    case syncLoginRefused(SyncLoginRefusal)
    /// Trilium refused the second factor for a reason another code can't fix right now (Trilium sync 42+).
    case secondFactorRefused(SecondFactorRefusal)
    case unknown(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return String(localized: "Invalid server URL. Check the address and try again.", comment: "Server error message")
        case .invalidResponse:
            return String(localized: "Received an invalid response from the server.", comment: "Server error message")
        case .unauthorized:
            return String(localized: "Authentication failed. Check your password, sign in with SSO again, or complete login in the browser if your server requires it.", comment: "Server error message")
        case .notFound(let resource):
            return String(localized: "Not found: \(resource)", comment: "Server error message with what was not found")
        case .serverError(let code, let message):
            let base = String(localized: "Server error (\(code))", comment: "Server error message with the HTTP status code")
            return message.map { "\(base): \($0)" } ?? base
        case .networkUnavailable:
            return String(localized: "Network is unavailable. Check your connection.", comment: "Server error message")
        case .timeout:
            return String(localized: "Request timed out. The server may be unreachable.", comment: "Server error message")
        case .certificateError:
            return String(localized: "SSL certificate error. If using a self-signed certificate, check your server configuration.", comment: "Server error message")
        case .decodingFailed(let detail):
            return String(localized: "Failed to parse server response: \(detail)", comment: "Server error message with a technical detail")
        case .encodingFailed(let detail):
            return String(localized: "Failed to encode request: \(detail)", comment: "Server error message with a technical detail")
        case .totpRequired:
            return String(localized: "This server requires a TOTP code. Please enter your authenticator code.", comment: "Server error message")
        case .totpInvalid:
            // Trilium v0.106+ accepts each code once (RFC 6238), so a code that just worked is refused on a retry.
            return String(localized: "TOTP code is incorrect or was already used. Wait for the next code and try again.", comment: "Server error message")
        case .noToken:
            return String(localized: "Not signed in. Please log in with your Trilium password or SSO.", comment: "Server error message")
        case .connectionRefused:
            return String(localized: "Connection refused. Check the server address and ensure Trilium is running.", comment: "Server error message")
        case .cancelled:
            return String(localized: "Request was cancelled.", comment: "Server error message")
        case .rejected(let message):
            return message
        case .syncLoginRefused(let refusal):
            return refusal.message
        case .secondFactorRefused(let refusal):
            return refusal.message
        case .unknown(let detail):
            return String(localized: "Unexpected error: \(detail)", comment: "Server error message with a technical detail")
        }
    }

    var isAuthError: Bool {
        switch self {
        case .unauthorized, .noToken: return true
        default: return false
        }
    }

    /// The server can't be reached right now: no connection, or a proxy in front of Trilium answering for it because
    /// Trilium is down (see `gatewayStatusCodes`).
    var isNetworkError: Bool {
        switch self {
        case .networkUnavailable, .timeout, .connectionRefused, .certificateError:
            return true
        case .serverError(let code, _):
            return Self.gatewayStatusCodes.contains(code)
        default:
            return false
        }
    }

    /// What a reverse proxy, a Cloudflare Tunnel or Cloudflare itself answers when the server behind it doesn't:
    /// 502 Bad Gateway, 503 Service Unavailable, 504 Gateway Timeout, Cloudflare's 520–527 and 530.
    static let gatewayStatusCodes: Set<Int> = [502, 503, 504, 520, 521, 522, 523, 524, 525, 526, 527, 530]

    /// As the result of a failed session check (`restoreSession`, `GET /api/app-info`): no working Trilium answered,
    /// so the app works from its cache and checks again. A working Trilium answers that request with the session or
    /// with 401, so anything else (no connection, a proxy's error page, a captive portal, a TLS failure, a page from
    /// another server at that address) counts. Only a refused session (`unauthorized`) or a missing one (`noToken`,
    /// raised on the device) ends a session; `cancelled` says nothing.
    var isServerOutOfReach: Bool {
        switch self {
        case .unauthorized, .noToken, .cancelled, .syncLoginRefused, .secondFactorRefused:
            return false
        default:
            return true
        }
    }

    var isRetryable: Bool {
        switch self {
        case .timeout, .networkUnavailable, .connectionRefused:
            return true
        case .serverError(let code, _) where code >= 500:
            return true
        default:
            return false
        }
    }

    static func from(_ error: Error) -> APIError {
        if let apiError = error as? APIError {
            return apiError
        }
        if (error as? CancellationError) != nil {
            return .cancelled
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            switch nsError.code {
            case NSURLErrorCancelled:
                return .cancelled
            case NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed,
                 NSURLErrorInternationalRoamingOff, NSURLErrorCallIsActive:
                return .networkUnavailable
            // A connection that dropped mid-request (a VPN going off does that) is the server going out of reach.
            case NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost:
                return .timeout
            case NSURLErrorServerCertificateUntrusted,
                 NSURLErrorServerCertificateHasBadDate,
                 NSURLErrorServerCertificateNotYetValid,
                 NSURLErrorServerCertificateHasUnknownRoot,
                 // A TLS handshake that failed, as one with another server at the address does (a VPN that is off).
                 NSURLErrorSecureConnectionFailed,
                 NSURLErrorClientCertificateRejected,
                 NSURLErrorClientCertificateRequired:
                return .certificateError
            case NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
                return .connectionRefused
            default:
                break
            }
        }
        return .unknown(error.localizedDescription)
    }
}

/// Why Trilium (sync 42+) refused a second factor, from the login's `reason` and `waitUntil` or from the text
/// `GET /api/setup/sync-seed` answers with. Each comes with Trilium's own wording.
enum SecondFactorRefusal: Equatable, Sendable {
    /// Too many wrong codes: codes are checked again after `until`.
    case wait(until: Date?)
    /// A code was taken while the server's clock was ahead: codes work again after `until`.
    case stepAhead(until: Date?)
    /// The server can't read its TOTP secret; no code works until it's restarted with `TRILIUM_RESET_SECOND_FACTOR`.
    case unreadable
    /// The second factor was removed at the server's start; the words of `TRILIUM_RESET_SECOND_FACTOR` go in the
    /// code field.
    case removed

    /// The login's `reason` and `waitUntil` (milliseconds since 1970).
    init?(reason: String?, waitUntilMilliseconds: Double?) {
        let until = waitUntilMilliseconds.map { Date(timeIntervalSince1970: $0 / 1000) }
        switch reason {
        case "wait": self = .wait(until: until)
        case "step-ahead": self = .stepAhead(until: until)
        case "unreadable": self = .unreadable
        case "removed": self = .removed
        default: return nil
        }
    }

    /// Trilium's English refusal texts (`describeRefusal`), which `GET /api/setup/sync-seed` answers with.
    init?(serverText text: String) {
        if text.hasPrefix("Too many wrong codes") {
            self = .wait(until: Self.firstISODate(in: text))
        } else if text.hasPrefix("A code was used while the server clock was ahead") {
            self = .stepAhead(until: Self.firstISODate(in: text))
        } else if text.hasPrefix("The second factor cannot be checked") {
            self = .unreadable
        } else if text.hasPrefix("The second factor was removed") {
            self = .removed
        } else {
            return nil
        }
    }

    /// Another code won't be accepted however it's typed.
    var blocksCodeEntry: Bool {
        if case .unreadable = self { return true }
        return false
    }

    var message: String {
        switch self {
        case .wait(let until):
            if let until {
                let time = Self.format(until)
                return String(
                    localized: "Too many wrong codes. Try again after \(time).",
                    comment: "Login error after too many wrong two-factor codes; the time when codes are checked again"
                )
            }
            return String(
                localized: "Too many wrong codes. Try again later.",
                comment: "Login error after too many wrong two-factor codes, without a time"
            )
        case .stepAhead(let until):
            if let until {
                let time = Self.format(until)
                return String(
                    localized: "A code was used while the server clock was ahead. Codes work again after \(time).",
                    comment: "Login error when Trilium took a two-factor code while its clock was ahead; the time when codes work again"
                )
            }
            return String(
                localized: "A code was used while the server clock was ahead. Try again later.",
                comment: "Login error when Trilium took a two-factor code while its clock was ahead, without a time"
            )
        case .unreadable:
            return String(
                localized: "The second factor cannot be checked. Restart the server with TRILIUM_RESET_SECOND_FACTOR to remove it.",
                comment: "Login error when Trilium can't read its two-factor secret; TRILIUM_RESET_SECOND_FACTOR stays as it is"
            )
        case .removed:
            return String(
                localized: "The second factor was removed. Restart the server with TRILIUM_RESET_SECOND_FACTOR and send its words as the code.",
                comment: "Login error when Trilium's two-factor was removed; TRILIUM_RESET_SECOND_FACTOR stays as it is"
            )
        }
    }

    /// The time alone when it's today, else the date and time.
    static func format(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    /// The first `2026-12-09T12:00:00.000Z` in `text`, as Trilium's refusal texts write their times.
    static func firstISODate(in text: String) -> Date? {
        guard let range = text.range(
            of: #"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?Z"#,
            options: .regularExpression
        ) else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let match = String(text[range])
        if let date = formatter.date(from: match) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: match)
    }
}
