import DeviceCheck
import Foundation

/// Proves to the server that this is a genuine copy of the app.
public protocol MaintainerChatProof: Sendable {
    /// False only where there is nothing to prove with and the server is a test server.
    var isNeeded: Bool { get }
    var isSupported: Bool { get }
    func makeKey() async throws -> String
    func attestation(key: String, hash: Data) async throws -> Data
    func assertion(key: String, hash: Data) async throws -> Data
}

/// Apple's App Attest. Its key lives in the Secure Enclave and says nothing about who the
/// person is or which device it is.
public struct AppAttestProof: MaintainerChatProof {
    public init() {}

    public var isNeeded: Bool {
        #if targetEnvironment(simulator)
        // No App Attest here. The server has to allow it, which it only does on the same Mac.
        false
        #else
        true
        #endif
    }

    public var isSupported: Bool { DCAppAttestService.shared.isSupported }

    public func makeKey() async throws -> String { try await DCAppAttestService.shared.generateKey() }

    public func attestation(key: String, hash: Data) async throws -> Data {
        try await DCAppAttestService.shared.attestKey(key, clientDataHash: hash)
    }

    public func assertion(key: String, hash: Data) async throws -> Data {
        do {
            return try await DCAppAttestService.shared.generateAssertion(key, clientDataHash: hash)
        } catch let error as DCError where error.code == .invalidKey || error.code == .invalidInput {
            // The Keychain outlives the app, App Attest keys don't.
            throw MaintainerChat.Failure.unknownKey
        }
    }
}
