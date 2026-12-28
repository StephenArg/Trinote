import CryptoKit
import Foundation

/// Trilium's `hashedBlobId`: a body's id is computed from the body itself, so two equal bodies have the same one.
enum TriliumBlobId {
    /// SHA-512, its first 15 bytes in Base64 with `+` as `X` and `/` as `Y`: 20 letters and digits. (A protected note's
    /// blob is hashed together with its encrypted key, so this doesn't give its id.)
    static func of(_ body: Data) -> String {
        Data(SHA512.hash(data: body).prefix(15)).base64EncodedString()
            .replacingOccurrences(of: "+", with: "X")
            .replacingOccurrences(of: "/", with: "Y")
    }
}

/// What Trilium changes in a text note by itself after a save (`saveLinks`): a picture from the web is downloaded and
/// becomes an attachment, an attachment of another note is copied, an address on the server becomes relative. The note
/// then has a newer version that nobody wrote, so it's no reason to keep an edit apart in a copy.
enum TriliumBodyTidying {
    private static let addresses = try! NSRegularExpression(
        pattern: #"\s(?:src|href|data-attachment-id|data-image|data-favicon)\s*=\s*(?:"([^"]*)"|'([^']*)')"#,
        options: .caseInsensitive
    )
    /// Dropped from, or added to, a tag whose address changed.
    private static let companions = try! NSRegularExpression(
        pattern: #"\s(?:srcset|sizes)\s*=\s*(?:"[^"]*"|'[^']*')|\sclass="reference-link""#,
        options: .caseInsensitive
    )
    private static let ownAddress = try! NSRegularExpression(
        pattern: #"^(?:api/(?:attachments|images)/|#root)|^[A-Za-z0-9_]{12}$"#
    )

    /// Whether `tidied` is `body` with nothing but such addresses changed.
    static func isTidied(_ tidied: Data, of body: Data) -> Bool {
        guard let after = String(data: tidied, encoding: .utf8), let before = String(data: body, encoding: .utf8)
        else { return false }
        let newer = split(after), older = split(before)
        guard newer.rest == older.rest, newer.addresses.count == older.addresses.count else { return false }
        return zip(newer.addresses, older.addresses).allSatisfy { new, old in
            new == old || ownAddress.firstMatch(in: new, range: NSRange(new.startIndex..., in: new)) != nil
        }
    }

    private static func split(_ html: String) -> (rest: String, addresses: [String]) {
        let text = html as NSString
        let whole = NSRange(location: 0, length: text.length)
        let found = addresses.matches(in: html, range: whole).map { match in
            let quoted = match.range(at: 1).location == NSNotFound ? match.range(at: 2) : match.range(at: 1)
            return text.substring(with: quoted)
        }
        let bare = addresses.stringByReplacingMatches(in: html, range: whole, withTemplate: "")
        let rest = companions.stringByReplacingMatches(
            in: bare, range: NSRange(location: 0, length: (bare as NSString).length), withTemplate: ""
        )
        return (rest, found)
    }
}
