import UIKit

/// Where people reach Trinote's maintainer.
enum Support {
    /// The Maintainer Chat server (https://github.com/StephenArg/Maintainer-Chat), which has nothing to do with the
    /// person's Trilium server. Trinote only asks it for anything while the chat is on screen.
    static let chatServer: URL? = {
        #if targetEnvironment(simulator)
        // The server lets in genuine apps only, which the simulator can't prove to be. One running on the same Mac can
        // allow it: set this to its address, such as http://localhost:8788.
        if let address = ProcessInfo.processInfo.environment["MAINTAINER_CHAT_SERVER"] { return URL(string: address) }
        #endif
        return URL(string: "https://feedback.vero-fide.com")
    }()

    static let chat = MaintainerChat(server: chatServer)

    static let gitHub = URL(string: "https://github.com/StephenArg/Trinote")!
    static let issues = URL(string: "https://github.com/StephenArg/Trinote/issues")!
    static let discord = URL(string: "https://discord.com/invite/ghjJG56EUS")!
    static let buyMeACoffee = URL(string: "https://buymeacoffee.com/vero.fide")!
}

extension MaintainerChat.Failure {
    var explanation: String {
        switch self {
        case .offline:
            String(localized: "The chat can't be reached right now. Try again later.", comment: "Feedback chat: the maintainer's server doesn't answer")
        case .unsupported:
            String(localized: "The chat only works on an iPhone or iPad.", comment: "Feedback chat: this device can't use it, such as a Mac")
        case .notVerified:
            String(localized: "This copy of Trinote couldn't be verified.", comment: "Feedback chat: Apple's or the server's check that the app is genuine failed")
        case .appleUnavailable:
            String(localized: "Apple's check, which keeps the chat private, isn't answering. Try again in a few minutes.", comment: "Feedback chat: Apple's App Attest service is down")
        case .tooMany:
            String(localized: "That's a lot of messages in a short time. Try again later.", comment: "Feedback chat: too many messages sent")
        case .gone:
            String(localized: "This chat has been deleted.", comment: "Feedback chat: the maintainer deleted the chat")
        case .server, .signedOut, .unknownKey:
            String(localized: "Something went wrong on the chat's server. Try again later.", comment: "Feedback chat: an unexpected error on the maintainer's server")
        }
    }
}

extension Error {
    var chatFailure: MaintainerChat.Failure { self as? MaintainerChat.Failure ?? .server }
}

/// The facts a new feedback chat can carry: products and their versions. Never the server's address or a username.
enum SupportVersions {
    @MainActor
    static func summary(triliumVersion: String?) -> String {
        let info = Bundle.main.infoDictionary
        return summary(
            version: info?["CFBundleShortVersionString"] as? String,
            build: info?["CFBundleVersion"] as? String,
            system: "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)",
            model: deviceModel,
            triliumVersion: triliumVersion
        )
    }

    nonisolated static func summary(version: String?, build: String?, system: String, model: String, triliumVersion: String?) -> String {
        var parts = ["Trinote \(version ?? "?") (\(build ?? "?"))", system, model]
        if let triliumVersion, !triliumVersion.isEmpty { parts.append("Trilium \(triliumVersion)") }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// Like "iPhone18,1". `UIDevice.model` only says "iPhone".
    private static let deviceModel: String = {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
    }()
}

extension String {
    /// Whether the chat server takes it as a message.
    var isChatMessage: Bool { contains { !$0.isWhitespace } && chatExcess == nil }

    /// Says how long the text is when it's longer than the chat server takes. Nil when it fits.
    var chatExcess: String? {
        let length = utf16.count
        guard length > Support.chat.longestText else { return nil }
        return String(
            format: String(localized: "Too long: %1$@ of %2$@ characters", comment: "Feedback chat: the message is too long. %1$@ is its length, %2$@ the most the server takes"),
            locale: .current,
            length.formatted(),
            Support.chat.longestText.formatted()
        )
    }
}
