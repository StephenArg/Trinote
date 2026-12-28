import Foundation

/// One plugin installed on the server (`GET /api/plugins`, Trilium v0.109+). Trinote runs no plugins: it only reads the
/// names and icons of their note types.
struct TriliumPlugin: Decodable, Equatable, Sendable {
    struct Manifest: Decodable, Equatable, Sendable {
        let name: String?
        let noteTypes: [NoteType]?
    }

    struct NoteType: Decodable, Equatable, Sendable {
        let mime: String
        let title: String?
        /// A Boxicons class without its `bx ` prefix.
        let icon: String?
    }

    let manifest: Manifest
}

/// Notes of Trilium's type `plugin`, which a plugin installed on the server draws and edits. Their MIME type says which.
enum PluginNotes {
    static let serverType = "plugin"
    static let defaultIconClass = "bx bx-extension"

    /// What a plugin calls the notes it draws, remembered per server.
    struct Kind: Codable, Equatable {
        let title: String
        let iconClass: String
        let pluginName: String
    }

    static let kinds = ServerOptionsCache<[String: Kind]>(name: "pluginNoteKinds")

    static func isPlugin(serverType: String?) -> Bool { serverType == Self.serverType }

    static func kindsByMime(_ plugins: [TriliumPlugin]) -> [String: Kind] {
        var kinds: [String: Kind] = [:]
        for plugin in plugins {
            for type in plugin.manifest.noteTypes ?? [] where kinds[type.mime] == nil {
                let title = type.title?.nilIfEmpty ?? plugin.manifest.name?.nilIfEmpty ?? type.mime
                kinds[type.mime] = Kind(
                    title: title,
                    iconClass: type.icon?.nilIfEmpty.map { "bx \($0)" } ?? defaultIconClass,
                    pluginName: plugin.manifest.name?.nilIfEmpty ?? title
                )
            }
        }
        return kinds
    }

    /// The active server's kind of plugin note with this MIME type; `nil` when its plugin isn't installed there.
    static func kind(mime: String?) -> Kind? {
        guard let mime else { return nil }
        return kinds.active()?[mime]
    }
}

extension NoteItem {
    var isPluginNote: Bool { PluginNotes.isPlugin(serverType: serverTypeName) }
}
