import DeviceCheck
import Foundation

public extension MaintainerChat {
    struct Message: Identifiable, Hashable, Sendable {
        public let id: String
        public let date: Date
        public let text: String
        public let isFromMaintainer: Bool
    }

    struct Conversation: Identifiable, Hashable, Sendable {
        /// Opens the chat. Never show it or write it to a log.
        public let key: String
        /// What the person called themselves. Nil when they stayed anonymous.
        public let name: String?
        public let allowsReplies: Bool
        public let messages: [Message]
        /// Whether there are replies the person hasn't seen yet.
        public let hasNewReply: Bool

        public var id: String { key }
        public var updated: Date { messages.last?.date ?? .distantPast }
        var replyCount: Int { messages.filter(\.isFromMaintainer).count }
    }

    /// The first message of a chat. Keep it while trying to send it.
    struct Draft: Sendable {
        let key: String
        let messageId = UUID()
        public var name: String?
        public var text: String
        /// Facts for the maintainer, such as the app's version. Show the person what's in it.
        public var details: String?
        public var allowsReplies: Bool

        public init(name: String? = nil, text: String = "", details: String? = nil, allowsReplies: Bool = true) {
            var random = SystemRandomNumberGenerator()
            key = Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &random) }).base64EncodedString()
            self.name = name
            self.text = text
            self.details = details
            self.allowsReplies = allowsReplies
        }
    }

    enum Failure: Error, Equatable, Sendable {
        /// The server doesn't answer.
        case offline
        /// This device can't prove that the app is genuine, such as an iPhone app on a Mac.
        case unsupported
        /// Apple or the server didn't accept the proof.
        case notVerified
        /// Apple's own check is down for the moment.
        case appleUnavailable
        case tooMany
        /// The maintainer has deleted the chat.
        case gone
        /// Something else went wrong on the server.
        case server
        /// Handled inside: the session has run out.
        case signedOut
        /// Handled inside: the server doesn't know this device's key.
        case unknownKey

        init(status: Int, code: String?) {
            self = switch (status, code) {
            case (401, "session"): .signedOut
            case (403, "app"), (403, "attestation"): .notVerified
            case (404, "chat"): .gone
            case (409, "key"): .unknownKey
            case (429, _): .tooMany
            case (502...504, _): .offline
            default: .server
            }
        }

        init(_ error: DCError) {
            self = switch error.code {
            case .serverUnavailable: .appleUnavailable
            case .featureUnsupported: .unsupported
            default: .notVerified
            }
        }
    }
}

extension MaintainerChat.Conversation {
    init(key: String, seen: Int, chat: MaintainerChat.Chat) {
        self.key = key
        name = chat.name
        allowsReplies = chat.replies
        messages = chat.messages.map {
            .init(
                id: $0.id, date: Date(timeIntervalSince1970: $0.at / 1000), text: $0.text,
                isFromMaintainer: $0.from == "maintainer"
            )
        }
        hasNewReply = messages.filter(\.isFromMaintainer).count > seen
    }
}

// MARK: - What goes over the wire

extension MaintainerChat {
    struct Nothing: Codable {}
    struct Status: Decodable { let online: Bool }
    struct ErrorAnswer: Decodable { let error: String }
    struct Challenge: Decodable { let challenge: String }

    struct AttestRequest: Encodable {
        let app: String
        let keyId: String
        let attestation: Data
        let challenge: String
    }

    struct SessionRequest: Encodable {
        let app: String
        let challenge: String
        var keyId: String?
        var assertion: Data?
        var unverified: Bool?
    }

    struct SessionAnswer: Decodable {
        let token: String
        let expiresIn: TimeInterval
    }

    struct StartRequest: Encodable {
        let chat: String
        let id: UUID
        let name: String?
        let text: String
        let details: String?
        let replies: Bool
    }

    struct MessageRequest: Encodable {
        let chat: String
        let id: UUID
        let text: String
    }

    struct RepliesRequest: Encodable {
        let chat: String
        let replies: Bool
    }

    struct KeyRequest: Encodable { let chat: String }
    struct OpenRequest: Encodable { let chats: [String] }
    struct OpenAnswer: Decodable { let chats: [Chat?] }

    struct Chat: Decodable {
        struct Message: Decodable {
            let id: String
            let at: Double
            let text: String
            let from: String
        }

        let name: String?
        let replies: Bool
        let messages: [Message]
    }
}
