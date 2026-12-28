import Foundation

/// The Excalidraw library of a canvas note. Trilium keeps each item as an attachment of the note, titled with the
/// item's id and name.
enum CanvasLibrary {
    static let role = "canvasLibraryItem"

    struct Item: Equatable, Sendable {
        let title: String
        let json: String

        init(title: String, json: String) {
            self.title = title
            self.json = json
        }

        /// From the editor page's `canvasLibraryChanged`.
        init?(message: Any) {
            guard let fields = message as? [String: Any], let title = fields["title"] as? String, !title.isEmpty,
                  let json = fields["json"] as? String else { return nil }
            self.init(title: title, json: json)
        }
    }

    /// An item as the server has it.
    struct Saved: Equatable, Sendable {
        let attachmentId: String
        let title: String
        let json: String

        /// `nil` when the attachment isn't an item. It then stays as it is: the editor can't show it, so its
        /// absence there doesn't mean it was removed.
        init?(attachmentId: String, content: Data) {
            guard let item = (try? JSONSerialization.jsonObject(with: content)) as? [String: Any],
                  let id = item["id"] as? String, item["elements"] is [Any] || item["libraryItems"] is [Any] else { return nil }
            self.attachmentId = attachmentId
            // JavaScript's `id + name`, which is how Trilium titles an item without a name too.
            title = id + (item["name"] as? String ?? "undefined")
            json = String(decoding: content, as: UTF8.self)
        }

        init(attachmentId: String, item: Item) {
            self.attachmentId = attachmentId
            title = item.title
            json = item.json
        }
    }

    struct Changes: Equatable {
        var added: [Item] = []
        var removedAttachmentIds: [String] = []
        var isEmpty: Bool { added.isEmpty && removedAttachmentIds.isEmpty }
    }

    /// What makes the note's attachments match `items`. A renamed item has a new title, so its old attachment goes.
    static func changes(from saved: [Saved], to items: [Item]) -> Changes {
        let titles = Set(items.map(\.title))
        let savedTitles = Set(saved.map(\.title))
        var seen = savedTitles
        return Changes(
            added: items.filter { seen.insert($0.title).inserted },
            removedAttachmentIds: saved.filter { !titles.contains($0.title) }.map(\.attachmentId)
        )
    }
}

/// Excalidraw's public libraries, as libraries.excalidraw.com lists them. Nothing here is asked for until the person
/// opens the library browser.
struct PublicCanvasLibrary: Decodable, Identifiable, Equatable, Sendable {
    struct Author: Decodable, Equatable, Sendable {
        let name: String
    }

    let name: String
    let description: String?
    let authors: [Author]?
    /// The path of the `.excalidrawlib` file.
    let source: String
    /// The path of the preview picture.
    let preview: String?
    /// `YYYY-MM-DD`.
    let updated: String?

    var id: String { source }

    static let site = URL(string: "https://libraries.excalidraw.com")!
    /// Larger than any published library.
    static let maxFileBytes = 30_000_000

    var fileURL: URL? { Self.url(forPath: source) }
    var previewURL: URL? { preview.flatMap(Self.url(forPath:)) }

    private static func url(forPath path: String) -> URL? {
        guard !path.isEmpty, !path.split(separator: "/").contains("..") else { return nil }
        return site.appending(path: "libraries").appending(path: path)
    }

    /// The library's key in `stats.json`: `ada-shapes` for `ada/Shapes.excalidrawlib`.
    var statsKey: String {
        let path = source.hasSuffix(".excalidrawlib") ? String(source.dropLast(".excalidrawlib".count)) : source
        return path.replacingOccurrences(of: "/", with: "-").lowercased()
    }

    /// The libraries whose name, description or authors have every word of `search`.
    static func matching(_ search: String, in libraries: [PublicCanvasLibrary]) -> [PublicCanvasLibrary] {
        let words = search.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return libraries }
        return libraries.filter { library in
            let text = ([library.name, library.description ?? ""] + (library.authors ?? []).map(\.name)).joined(separator: " ")
            return words.allSatisfy { text.localizedCaseInsensitiveContains($0) }
        }
    }

    struct Catalog: Equatable, Sendable {
        /// The latest updated first, as in Trilium.
        let libraries: [PublicCanvasLibrary]
        let downloads: [String: Int]
    }

    static func loadCatalog(session: URLSession = .shared) async throws -> Catalog {
        async let list = fetch("libraries.json", session: session)
        // The counts are a detail: without them the list still shows.
        async let stats = try? fetch("stats.json", session: session)
        let libraries = try decodeList(await list)
        return Catalog(libraries: libraries, downloads: (await stats).map(decodeDownloads) ?? [:])
    }

    /// One entry that can't be read doesn't hide the others.
    static func decodeList(_ data: Data) throws -> [PublicCanvasLibrary] {
        struct Lenient: Decodable {
            let library: PublicCanvasLibrary?
            init(from decoder: any Decoder) throws { library = try? PublicCanvasLibrary(from: decoder) }
        }
        return try JSONDecoder().decode([Lenient].self, from: data).compactMap(\.library)
            .sorted { ($0.updated ?? "") > ($1.updated ?? "") }
    }

    static func decodeDownloads(_ data: Data) -> [String: Int] {
        guard let stats = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return stats.compactMapValues { ($0 as? [String: Any])?["total"] as? Int }
    }

    /// The library file's text.
    func download(session: URLSession = .shared) async throws -> String {
        guard let fileURL else { throw URLError(.badURL) }
        let data = try await Self.fetch(fileURL, session: session)
        guard data.count <= Self.maxFileBytes, let text = String(data: data, encoding: .utf8),
              (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else { throw URLError(.cannotParseResponse) }
        return text
    }

    private static func fetch(_ file: String, session: URLSession) async throws -> Data {
        try await fetch(site.appending(path: file), session: session)
    }

    private static func fetch(_ url: URL, session: URLSession) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }
}
