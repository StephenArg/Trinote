import Foundation
import Observation
import UIKit

@Observable
@MainActor
final class ImageCachePrefetcher {
    private(set) var isRunning = false
    private(set) var prefetchedCount = 0
    private(set) var totalImageRefs = 0
    private(set) var lastError: String?

    private var prefetchTask: Task<Void, Never>?
    private var backgroundTaskId: UIBackgroundTaskIdentifier = .invalid
    private let persistence = PersistenceManager.shared
    private let cacheExclusion = CacheExclusionPolicy()
    private static let maxConcurrency = 8

    func prefetchAllInlineImages(client: any TriliumClientProtocol, profileId: String) {
        // Images are media: nothing to fetch while the server keeps none offline.
        guard OfflineCacheSettings.load(profileId: profileId).cachesMediaBodies else { return }
        cancel()
        prefetchTask = Task {
            await self.performPrefetch(client: client, profileId: profileId)
        }
    }

    func cancel() {
        prefetchTask?.cancel()
        prefetchTask = nil
        if isRunning {
            isRunning = false
        }
        endBackgroundTimeExtension()
    }

    func beginBackgroundTimeExtensionIfNeeded() {
        guard isRunning else { return }
        guard backgroundTaskId == .invalid else { return }
        backgroundTaskId = UIApplication.shared.beginBackgroundTask(withName: "TrinoteImagePrefetch") { [weak self] in
            // Runs on the main thread, and the task has to end before this returns or iOS ends the app; `cancel()`
            // ends it.
            MainActor.assumeIsolated { self?.cancel() }
        }
    }

    private func endBackgroundTimeExtension() {
        guard backgroundTaskId != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskId)
        backgroundTaskId = .invalid
    }

    private func performPrefetch(client: any TriliumClientProtocol, profileId: String) async {
        isRunning = true
        prefetchedCount = 0
        totalImageRefs = 0
        lastError = nil
        beginBackgroundTimeExtensionIfNeeded()
        defer {
            isRunning = false
            prefetchTask = nil
            endBackgroundTimeExtension()
        }

        let maxImageBytes = OfflineCacheSettings.load(profileId: profileId).maxMediaBodyBytes
        // The External URL, as the cache resolves server-hosted images (issue #6).
        let serverBase: URL
        if let triliumClient = client as? TriliumClient {
            serverBase = triliumClient.externalBaseURL
        } else {
            serverBase = await client.baseURL
        }
        do {
            let bodies = try persistence.cachedNoteBodies(serverProfileId: profileId)
            var refs: [(TriliumInlineImageCaching.Reference, String, [String])] = []
            for (noteId, content, parentNoteIds) in bodies {
                if Task.isCancelled { return }
                if cacheExclusion.isNoteExcludedFromCache(
                    noteId: noteId,
                    parentNoteIds: parentNoteIds,
                    serverProfileId: profileId
                ) {
                    continue
                }
                guard let html = String(data: content, encoding: .utf8) else { continue }
                for ref in TriliumInlineImageCaching.extractImageReferences(from: html) {
                    refs.append((ref, noteId, parentNoteIds))
                }
                // Same-origin images outside Trilium (`/media/x.png`), served through the same session.
                for ref in TriliumInlineImageCaching.extractServerFileReferences(from: html, serverBase: serverBase) {
                    refs.append((ref, noteId, parentNoteIds))
                }
            }

            totalImageRefs = refs.count
            guard !refs.isEmpty else { return }

            for batchStart in stride(from: 0, to: refs.count, by: Self.maxConcurrency) {
                if Task.isCancelled { return }

                let batchEnd = min(batchStart + Self.maxConcurrency, refs.count)
                let batch = Array(refs[batchStart..<batchEnd])

                await withTaskGroup(of: Void.self) { group in
                    for item in batch {
                        group.addTask {
                            if Task.isCancelled { return }
                            _ = await TriliumInlineImageCaching.fetchAndCache(
                                reference: item.0,
                                client: client,
                                persistence: self.persistence,
                                serverProfileId: profileId,
                                sourceNoteId: item.1,
                                parentNoteIds: item.2,
                                maxBytes: maxImageBytes
                            )
                        }
                    }
                    for await _ in group {}
                }

                prefetchedCount = batchEnd
            }
        } catch {
            if Task.isCancelled { return }
            lastError = error.localizedDescription
            Log.sync.warning("Image prefetch failed: \(error)")
        }
    }
}
