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
    case unknown(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Invalid server URL. Check the address and try again."
        case .invalidResponse:
            return "Received an invalid response from the server."
        case .unauthorized:
            return "Authentication failed. Check your password, sign in with SSO again, or complete login in the browser if your server requires it."
        case .notFound(let resource):
            return "Not found: \(resource)"
        case .serverError(let code, let message):
            let base = "Server error (\(code))"
            return message.map { "\(base): \($0)" } ?? base
        case .networkUnavailable:
            return "Network is unavailable. Check your connection."
        case .timeout:
            return "Request timed out. The server may be unreachable."
        case .certificateError:
            return "SSL certificate error. If using a self-signed certificate, check your server configuration."
        case .decodingFailed(let detail):
            return "Failed to parse server response: \(detail)"
        case .encodingFailed(let detail):
            return "Failed to encode request: \(detail)"
        case .totpRequired:
            return "This server requires a TOTP code. Please enter your authenticator code."
        case .totpInvalid:
            // Trilium v0.106+ accepts each code once (RFC 6238), so a code that just worked is refused on a retry.
            return "TOTP code is incorrect or was already used. Wait for the next code and try again."
        case .noToken:
            return "Not signed in. Please log in with your Trilium password or SSO."
        case .connectionRefused:
            return "Connection refused. Check the server address and ensure Trilium is running."
        case .cancelled:
            return "Request was cancelled."
        case .rejected(let message):
            return message
        case .unknown(let detail):
            return "Unexpected error: \(detail)"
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
        case .unauthorized, .noToken, .cancelled:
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
