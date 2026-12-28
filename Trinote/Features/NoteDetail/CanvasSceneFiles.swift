import Foundation

/// The pictures in a canvas. Trilium keeps each one as an image attachment of the note, titled with the picture's
/// `fileId` in the drawing; older notes, and pictures added in Trinote, have them inside the note's JSON.
enum CanvasSceneFiles {
    struct Picture: Equatable, Sendable {
        let fileId: String
        let mime: String
        let data: Data

        /// As Excalidraw takes a file.
        var excalidrawFile: [String: Any] {
            ["id": fileId, "mimeType": mime, "dataURL": "data:\(mime);base64,\(data.base64EncodedString())", "created": 1]
        }
    }

    /// The pictures the drawing uses that its JSON doesn't hold.
    static func missingFileIds(inScene json: String) -> [String] {
        guard let scene = object(json), let elements = scene["elements"] as? [[String: Any]] else { return [] }
        let inline: Set<String> = {
            if let files = scene["files"] as? [String: Any] { return Set(files.keys) }
            if let files = scene["files"] as? [[String: Any]] { return Set(files.compactMap { $0["id"] as? String }) }
            return []
        }()
        var seen = inline
        return elements.compactMap { element in
            guard element["isDeleted"] as? Bool != true,
                  let fileId = element["fileId"] as? String, !fileId.isEmpty,
                  seen.insert(fileId).inserted
            else { return nil }
            return fileId
        }
    }

    static func attachment(forFileId fileId: String, in attachments: [AttachmentItem]) -> AttachmentItem? {
        guard fileId != TriliumNotePicture.canvasTitle else { return nil }
        return attachments.first { $0.title == fileId && $0.role == "image" }
    }

    /// The pictures among `fileIds` that `attachments` has and `bytes` can load.
    static func load(
        _ fileIds: [String],
        from attachments: [AttachmentItem],
        bytes: (AttachmentItem) async -> Data?
    ) async -> [Picture] {
        var pictures: [Picture] = []
        for fileId in fileIds {
            guard let item = attachment(forFileId: fileId, in: attachments), let data = await bytes(item), !data.isEmpty else { continue }
            pictures.append(Picture(fileId: fileId, mime: item.isImage ? item.mime : "image/png", data: data))
        }
        return pictures
    }

    /// The drawing with `pictures` inside its JSON, for drawing it on its own.
    static func adding(_ pictures: [Picture], toScene json: String) -> String {
        guard !pictures.isEmpty, var scene = object(json) else { return json }
        var files = scene["files"] as? [String: Any] ?? [:]
        for file in scene["files"] as? [[String: Any]] ?? [] {
            if let id = file["id"] as? String { files[id] = file }
        }
        for picture in pictures { files[picture.fileId] = picture.excalidrawFile }
        scene["files"] = files
        guard let data = try? JSONSerialization.data(withJSONObject: scene) else { return json }
        return String(decoding: data, as: UTF8.self)
    }

    private static func object(_ json: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
    }
}
