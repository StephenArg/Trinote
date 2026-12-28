import Foundation

/// A multipart form with one file, written to disk so that a large archive never has to fit in memory.
struct MultipartFormFile: Sendable {
    let url: URL
    let contentType: String

    /// Writes the form into `folder`. `file` is read through a file coordinator, which downloads it from iCloud Drive
    /// first when it has to.
    static func write(
        fields: [(name: String, value: String)],
        file: URL,
        fileName: String,
        mime: String,
        to folder: URL
    ) throws -> MultipartFormFile {
        let boundary = "Boundary-\(UUID().uuidString)"
        let url = folder.appendingPathComponent(UUID().uuidString)
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.protectionKey: FileProtectionType.completeUnlessOpen]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            let output = try FileHandle(forWritingTo: url)
            defer { try? output.close() }
            for field in fields {
                try output.write(contentsOf: Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(field.name)\"\r\n\r\n\(field.value)\r\n".utf8))
            }
            try output.write(contentsOf: Data("""
            --\(boundary)\r
            Content-Disposition: form-data; name="upload"; filename="\(headerSafe(fileName))"\r
            Content-Type: \(mime)\r
            \r

            """.utf8))
            try copy(file, to: output)
            try output.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        return MultipartFormFile(url: url, contentType: "multipart/form-data; boundary=\(boundary)")
    }

    private static func headerSafe(_ name: String) -> String {
        name.components(separatedBy: CharacterSet.controlCharacters.union(.newlines)).joined().replacingOccurrences(of: "\"", with: "_")
    }

    private static func copy(_ file: URL, to output: FileHandle) throws {
        let isScoped = file.startAccessingSecurityScopedResource()
        defer { if isScoped { file.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var result: Result<Void, Error> = .success(())
        NSFileCoordinator().coordinate(readingItemAt: file, options: .withoutChanges, error: &coordinationError) { readable in
            result = Result {
                let input = try FileHandle(forReadingFrom: readable)
                defer { try? input.close() }
                while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
                    try Task.checkCancellation()
                    try output.write(contentsOf: chunk)
                }
            }
        }
        if let coordinationError { throw coordinationError }
        try result.get()
    }
}

/// Reports how much of an upload went out, as a share of all of it.
final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var sentAll = false

    init(onProgress: @escaping @Sendable (Double) -> Void) { self.onProgress = onProgress }

    /// The server has the whole file, so whatever happens to the connection, it works on it.
    var isComplete: Bool { lock.withLock { sentAll } }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        if totalBytesSent >= totalBytesExpectedToSend { lock.withLock { sentAll = true } }
        onProgress(Double(totalBytesSent) / Double(totalBytesExpectedToSend))
    }
}
