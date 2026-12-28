import Foundation
@testable import Trinote

actor MockTriliumClient: TriliumClientProtocol {
    let baseURL: URL
    var isSessionValid = false

    // Stubs
    var appInfoResult: Result<AppInfoResponse, Error> = .success(AppInfoResponse(appVersion: "0.63.7", dbVersion: 227, syncVersion: 32, buildDate: "2024-01-15", buildRevision: "abc", dataDirectory: nil, clipperProtocolVersion: nil, utcDateTime: nil))

    var noteResults: [String: Result<NoteResponse, Error>] = [:]
    var noteContentResults: [String: Result<Data, Error>] = [:]
    var branchResults: [String: Result<BranchResponse, Error>] = [:]
    var searchResult: Result<SearchResponse, Error> = .success(SearchResponse(results: [], debugInfo: nil))
    var searchNoteIdTitlesResult: Result<[NoteIdTitle], Error> = .success([])
    var editedNotesResult: Result<[NoteIdTitle], Error> = .success([])
    var dayNotesForMonthResult: Result<[String: String], Error> = .success([:])
    var dayNotesForMonthByMonth: [String: [String: String]] = [:]
    var createNoteResult: Result<CreateNoteResponse, Error>?
    var createNoteCalls: [CreateNoteRequest] = []
    var createNoteFailureAfterCount: Int?
    var updateNoteResult: Result<NoteResponse, Error>?
    var deleteNoteError: Error?
    var attachmentsResult: Result<[AttachmentResponse], Error> = .success([])
    var attachmentsByNoteId: [String: [AttachmentResponse]] = [:]
    var attachmentContentResult: Result<Data, Error>?
    var attachmentContentById: [String: Data] = [:]
    var serverFileResults: [String: Result<Data, Error>] = [:]
    var serverFileCalls: [String] = []
    var createAttachmentResult: Result<AttachmentResponse, Error>?
    var convertAttachmentToNoteResult: Result<ConvertAttachmentToNoteResponse, Error>?
    var attachmentOCRTextResult: Result<AttachmentOCRTextResponse, Error>?
    var processAttachmentOCRResult: Result<ProcessAttachmentOCRResponse, Error>?
    var noteOfficePreviewResults: [String: Result<OfficePreviewResponse, Error>] = [:]
    var attachmentOfficePreviewResults: [String: Result<OfficePreviewResponse, Error>] = [:]
    var syncCheckResult: Result<SyncCheckResponse, Error> = .success(SyncCheckResponse())
    var syncPullResult: Result<SyncPullResponse, Error> = .success(SyncPullResponse(
        entityChanges: [], maxEntityChangeId: 0, outstandingPullCount: 0,
        notes: [], branches: [], attributes: [], blobs: []
    ))

    // Call tracking
    var loginCalled = false
    var logoutCalled = false
    var getNoteCalls: [String] = []
    var getNoteContentCalls: [String] = []
    var updateNoteCalls: [(String, UpdateNoteRequest)] = []
    var updateNoteContentCalls: [(String, Data)] = []
    var deleteNoteCalls: [(noteId: String, eraseNotes: Bool)] = []
    var searchCalls: [String] = []
    var renameBoardColumnCalls: [(boardNoteId: String, request: RenameBoardColumnRequest)] = []
    var quickSearchResultsValue: [QuickSearchResult] = []
    var searchNoteIdTitlesCalls: [(query: String, limit: Int)] = []
    var editedNotesCalls: [String] = []
    var dayNotesForMonthCalls: [(month: String, calendarRootId: String)] = []
    var getBranchCalls: [(String, String)] = []
    var createAttributeCalls: [CreateAttributeRequest] = []
    var deleteAttributeCalls: [(noteId: String, attributeId: String)] = []
    var replaceOwnedAttributesCalls: [(noteId: String, attributes: [OwnedAttributeUpdate])] = []
    var replaceOwnedAttributesError: Error?
    var updateNoteAttributeCalls: [UpdateNoteAttributeRequest] = []
    var updateNoteAttributeResult: Result<String?, Error> = .success("newAttr")
    var attributeNamesResult: Result<[String], Error> = .success([])
    var attributeNamesCalls: [(type: String, query: String)] = []
    var attributeValuesResults: [String: [String]] = [:]
    var cloneToParentCalls: [(noteId: String, parentNoteId: String)] = []
    var deleteBranchWithTaskCalls: [String] = []
    var branchIdLookupCalls: [(parent: String, child: String)] = []
    var moveBranchToParentCalls: [(branchId: String, parentBranchId: String)] = []
    var uploadNoteAttachmentCalls: [(noteId: String, filename: String, contentType: String)] = []

    init(baseURL: URL = URL(string: "https://test.trilium.local")!) {
        self.baseURL = baseURL
    }

    func setNoteContentResult(_ noteId: String, _ result: Result<Data, Error>) {
        noteContentResults[noteId] = result
    }

    func setNoteResult(_ noteId: String, _ result: Result<NoteResponse, Error>) {
        noteResults[noteId] = result
    }

    func setCreateNoteResult(_ result: Result<CreateNoteResponse, Error>?) {
        createNoteResult = result
    }

    func setBranchResult(_ branchId: String, _ result: Result<BranchResponse, Error>) {
        branchResults[branchId] = result
    }

    func setAttachmentContentResult(_ result: Result<Data, Error>) {
        attachmentContentResult = result
    }

    func setAttachments(noteId: String, _ list: [AttachmentResponse]) {
        attachmentsByNoteId[noteId] = list
    }

    func setServerFileResult(path: String, _ result: Result<Data, Error>) {
        serverFileResults[path] = result
    }

    func setAttachmentBytes(id: String, _ data: Data) {
        attachmentContentById[id] = data
    }

    func exportSessionCookieData() -> Data? { nil }

    func login(password: String, rememberMe: Bool, totpToken: String? = nil) async throws {
        loginCalled = true
        _ = password
        _ = rememberMe
        _ = totpToken
        isSessionValid = true
    }

    var restoreSessionCalls = 0
    /// Seconds a session check waits before answering (a slow or unreachable server).
    var restoreSessionDelaySeconds: TimeInterval = 0

    func setRestoreSessionDelaySeconds(_ seconds: TimeInterval) {
        restoreSessionDelaySeconds = seconds
    }

    func restoreSession() async throws {
        restoreSessionCalls += 1
        if restoreSessionDelaySeconds > 0 {
            try await Task.sleep(nanoseconds: UInt64(restoreSessionDelaySeconds * 1_000_000_000))
        }
        _ = try appInfoResult.get()
        isSessionValid = true
    }

    func logout() async throws { logoutCalled = true; isSessionValid = false }

    var enterProtectedSessionResult: Result<Void, Error> = .success(())
    var touchProtectedSessionCallCount = 0

    func enterProtectedSession(password: String) async throws {
        _ = password
        try enterProtectedSessionResult.get()
    }

    func touchProtectedSession() async throws {
        touchProtectedSessionCallCount += 1
    }

    func exitProtectedSession() async throws {}

    var setNoteProtectionResult: Result<Void, Error> = .success(())
    var setNoteProtectionCalls: [(noteId: String, protect: Bool, includingSubtree: Bool)] = []

    func setSetNoteProtectionResult(_ result: Result<Void, Error>) { setNoteProtectionResult = result }
    func setEnterProtectedSessionResult(_ result: Result<Void, Error>) { enterProtectedSessionResult = result }

    func setNoteProtection(noteId: String, protect: Bool, includingSubtree: Bool) async throws {
        setNoteProtectionCalls.append((noteId, protect, includingSubtree))
        try setNoteProtectionResult.get()
    }

    func getAppInfo() async throws -> AppInfoResponse {
        try appInfoResult.get()
    }

    var optionsResult: Result<TriliumOptionsResponse, Error> = .success(
        TriliumOptionsResponse(values: ["protectedSessionTimeout": "600", "protectedSessionTimeoutTimeScale": "60", "isPasswordSet": "true"])
    )
    var getOptionsCallCount = 0

    func setOptionsResult(_ result: Result<TriliumOptionsResponse, Error>) {
        optionsResult = result
    }

    func getOptions() async throws -> TriliumOptionsResponse {
        getOptionsCallCount += 1
        return try optionsResult.get()
    }

    var updateOptionsCalls: [[String: String]] = []
    var updateOptionsError: Error?

    func updateOptions(_ values: [String: String]) async throws {
        updateOptionsCalls.append(values)
        if let error = updateOptionsError { throw error }
    }

    // MARK: AI chat

    var streamLlmChatResult: Result<[LlmStreamChunk], Error> = .success([.text("Hello"), .done])
    var streamLlmChatCalls: [LlmChatStreamRequest] = []

    func setStreamLlmChatResult(_ result: Result<[LlmStreamChunk], Error>) {
        streamLlmChatResult = result
    }

    /// When set, a stream yields its chunks and stays open until `finishHeldStream` (a turn waiting on the user).
    var holdsStreamOpen = false
    private var heldStreamContinuation: AsyncThrowingStream<LlmStreamChunk, Error>.Continuation?

    func setHoldsStreamOpen(_ holds: Bool) { holdsStreamOpen = holds }

    func finishHeldStream(with chunks: [LlmStreamChunk]) {
        for chunk in chunks { heldStreamContinuation?.yield(chunk) }
        heldStreamContinuation?.finish()
        heldStreamContinuation = nil
    }

    func streamLlmChat(streamId: String, messages: [LlmApiMessage], config: LlmChatRequestConfig) async -> AsyncThrowingStream<LlmStreamChunk, Error> {
        streamLlmChatCalls.append(LlmChatStreamRequest(streamId: streamId, messages: messages, config: config))
        let (stream, continuation) = AsyncThrowingStream<LlmStreamChunk, Error>.makeStream()
        switch streamLlmChatResult {
        case .success(let chunks):
            for chunk in chunks { continuation.yield(chunk) }
            if holdsStreamOpen {
                heldStreamContinuation = continuation
            } else {
                continuation.finish()
            }
        case .failure(let error):
            continuation.finish(throwing: error)
        }
        return stream
    }

    var answerToolApprovalCalls: [(streamId: String, toolCallId: String, approved: Bool, allowForChat: Bool)] = []
    var answerToolApprovalError: Error?

    func setAnswerToolApprovalError(_ error: Error?) { answerToolApprovalError = error }

    func answerToolApproval(streamId: String, toolCallId: String, approved: Bool, allowForChat: Bool) async throws -> Bool {
        if let answerToolApprovalError { throw answerToolApprovalError }
        answerToolApprovalCalls.append((streamId, toolCallId, approved, allowForChat))
        return true
    }

    var createLlmChatResult: Result<CreatedLlmChat, Error> = .success(CreatedLlmChat(noteId: "chat_new", title: "Chat: 2026-10-08 10:00:00"))
    var createLlmChatCallCount = 0

    func createLlmChat() async throws -> CreatedLlmChat {
        createLlmChatCallCount += 1
        return try createLlmChatResult.get()
    }

    var recentLlmChatsResult: Result<[RecentLlmChat], Error> = .success([])
    var recentLlmChatsCalls: [Int] = []

    func recentLlmChats(limit: Int) async throws -> [RecentLlmChat] {
        recentLlmChatsCalls.append(limit)
        return try recentLlmChatsResult.get()
    }

    var keepLlmChatResult: Result<KeepLlmChatResponse, Error> = .success(KeepLlmChatResponse(success: true, notePath: "root/kept"))
    var keepLlmChatCalls: [String] = []

    func keepLlmChat(noteId: String) async throws -> KeepLlmChatResponse {
        keepLlmChatCalls.append(noteId)
        return try keepLlmChatResult.get()
    }

    var syncCheckCallCount = 0
    var syncPullCursors: [Int64] = []

    func syncCheck() async throws -> SyncCheckResponse {
        syncCheckCallCount += 1
        return try syncCheckResult.get()
    }

    /// When set, pulls answer like Trilium with no changes from other clients: the returned `lastEntityChangeId` is
    /// this newest change when it's past the requested id, otherwise the requested id echoed back.
    var syncPullServerMaxEntityChangeId: Int64?

    /// Note changes the mock server's history holds (with `syncPullServerMaxEntityChangeId`), served to pulls
    /// asking for anything before them.
    var syncPullNoteChanges: [(id: Int64, note: [String: Any])] = []

    func addPulledNoteChange(id: Int64, note: [String: Any]) {
        syncPullNoteChanges.append((id, note))
    }

    var queuedSyncSectors: [(entityName: String, sector: String)] = []

    func queueSyncSector(entityName: String, sector: String) async throws {
        queuedSyncSectors.append((entityName, sector))
    }

    func syncPull(instanceId: String, lastEntityChangeId: Int64) async throws -> SyncPullResponse {
        _ = instanceId
        syncPullCursors.append(lastEntityChangeId)
        if let serverMax = syncPullServerMaxEntityChangeId {
            let newer = syncPullNoteChanges.filter { $0.id > lastEntityChangeId }
            return SyncPullResponse(
                entityChanges: newer.map {
                    .init(entityName: "notes", entityId: $0.note["noteId"] as? String ?? "", isErased: false, id: $0.id)
                },
                maxEntityChangeId: newer.map(\.id).max() ?? max(serverMax, lastEntityChangeId),
                outstandingPullCount: 0,
                notes: newer.map(\.note), branches: [], attributes: [], blobs: []
            )
        }
        return try syncPullResult.get()
    }

    /// Makes the mock server's history end at `maxEntityChangeId` (see `syncPullServerMaxEntityChangeId`), for both
    /// `sync/check` and pulls.
    func setServerHistory(maxEntityChangeId: Int64) {
        syncPullServerMaxEntityChangeId = maxEntityChangeId
        syncCheckResult = .success(SyncCheckResponse(maxEntityChangeId: maxEntityChangeId))
    }

    func setSyncCheckResult(_ result: Result<SyncCheckResponse, Error>) {
        syncCheckResult = result
    }

    func setSyncPullResult(_ result: Result<SyncPullResponse, Error>) {
        syncPullResult = result
    }

    /// Seconds every note read waits before answering (a slow server, for reads that end after a write).
    var noteDelaySeconds: TimeInterval = 0

    func setNoteDelaySeconds(_ seconds: TimeInterval) {
        noteDelaySeconds = seconds
    }

    func getNoteWithBranches(_ noteId: String) async throws -> (NoteResponse, [BranchResponse]) {
        getNoteCalls.append(noteId)
        if noteDelaySeconds > 0 {
            try await Task.sleep(nanoseconds: UInt64(noteDelaySeconds * 1_000_000_000))
        }
        let note: NoteResponse
        if let result = noteResults[noteId] {
            note = try result.get()
        } else {
            note = TestFixtures.noteResponse(id: noteId, title: "Note \(noteId)")
        }
        var branches: [BranchResponse] = []
        for i in note.childBranchIds.indices {
            let bid = note.childBranchIds[i]
            let nid = i < note.childNoteIds.count ? note.childNoteIds[i] : bid
            if let r = branchResults[bid] {
                branches.append(try r.get())
            } else {
                branches.append(
                    BranchResponse(
                        branchId: bid,
                        noteId: nid,
                        parentNoteId: noteId,
                        prefix: nil,
                        notePosition: i,
                        isExpanded: false,
                        utcDateModified: nil
                    )
                )
            }
        }
        return (note, branches)
    }

    func getNote(_ noteId: String) async throws -> NoteResponse {
        try await getNoteWithBranches(noteId).0
    }

    var batchTreeLoadCalls: [[String]] = []
    var fullSyncFetchTreeBatchCalls: [[String]] = []
    var fullSyncFetchTreeBatchCachedStates: [[String: FullSyncCachedNoteState]] = []

    /// Whole `tree/load` answers keyed by the comma-joined note ids, ahead of the ones built from `noteResults`.
    var batchTreeLoadResponses: [String: TreeLoadResponse] = [:]

    func setBatchTreeLoadResponse(_ response: TreeLoadResponse, for noteIds: [String]) {
        batchTreeLoadResponses[noteIds.joined(separator: ",")] = response
    }

    func batchTreeLoad(noteIds: [String]) async throws -> TreeLoadResponse {
        batchTreeLoadCalls.append(noteIds)
        if let response = batchTreeLoadResponses[noteIds.joined(separator: ",")] { return response }
        var notes: [TreeLoadNoteRow] = []
        notes.reserveCapacity(noteIds.count)
        for id in noteIds {
            let note: NoteResponse
            if let result = noteResults[id] {
                note = try result.get()
            } else {
                continue
            }
            notes.append(
                TreeLoadNoteRow(
                    noteId: note.noteId,
                    title: note.title,
                    isProtected: note.isProtected,
                    type: note.type,
                    mime: note.mime,
                    blobId: note.blobId,
                    isDeleted: note.isDeleted
                )
            )
        }
        return TreeLoadResponse(notes: notes, branches: [], attributes: [])
    }

    func fullSyncFetchTreeBatch(noteIds: [String], cached: [String: FullSyncCachedNoteState]) async throws -> [FullSyncTreeBatchEntry] {
        fullSyncFetchTreeBatchCalls.append(noteIds)
        fullSyncFetchTreeBatchCachedStates.append(cached)
        var out: [FullSyncTreeBatchEntry] = []
        for id in noteIds {
            let (note, branches) = try await getNoteWithBranches(id)
            if note.isDeleted { continue }
            out.append(FullSyncTreeBatchEntry(note: note, childBranches: branches))
        }
        return out
    }

    func getNoteContent(_ noteId: String) async throws -> Data {
        getNoteContentCalls.append(noteId)
        if let result = noteContentResults[noteId] { return try result.get() }
        return Data("<p>Content of \(noteId)</p>".utf8)
    }

    var cappedNoteContentCalls: [(noteId: String, maxBytes: Int)] = []

    func getNoteContent(_ noteId: String, maxBytes: Int) async throws -> Data? {
        cappedNoteContentCalls.append((noteId, maxBytes))
        let data = try await getNoteContent(noteId)
        return data.count > maxBytes ? nil : data
    }

    var subtreeSizeResult: Result<SubtreeSizeResponse, Error> = .success(SubtreeSizeResponse(subTreeSize: 0, subTreeNoteCount: 0))

    func getSubtreeSize(_ noteId: String) async throws -> SubtreeSizeResponse {
        _ = noteId
        return try subtreeSizeResult.get()
    }

    func updateNote(_ noteId: String, request: UpdateNoteRequest) async throws -> NoteResponse {
        updateNoteCalls.append((noteId, request))
        if let result = updateNoteResult { return try result.get() }
        return TestFixtures.noteResponse(id: noteId, title: request.title ?? "Updated")
    }

    var updateNoteContentError: Error?

    func setUpdateNoteContentError(_ error: Error?) {
        updateNoteContentError = error
    }

    /// Thrown by `updateNoteContent` for one note only, ahead of `updateNoteContentError`.
    var updateNoteContentErrorsByNote: [String: Error] = [:]

    func setUpdateNoteContentError(_ error: Error?, forNote noteId: String) {
        updateNoteContentErrorsByNote[noteId] = error
    }

    var noteBlocksResult: Result<String, Error> = .success("")
    var updateNoteBlocksCalls: [(noteId: String, block: String, content: String)] = []
    var updateNoteBlocksDelays: [String: UInt64] = [:]

    var updateNoteBlocksFails = false
    func failNoteBlocksUpdate() { updateNoteBlocksFails = true }
    func setNoteBlocks(_ html: String) { noteBlocksResult = .success(html) }
    func delayNoteBlocksUpdate(of block: String, nanoseconds: UInt64) { updateNoteBlocksDelays[block] = nanoseconds }

    var noteReferences: [String: NoteReferencesResponse] = [:]
    var createdReferenceParams: [String: String] = ["block": "newBlockId1"]
    var createNoteReferenceCalls: [(noteId: String, kind: String, title: String, index: Int, blobId: String?)] = []
    var createNoteReferenceFails = false
    func setNoteReferences(_ response: NoteReferencesResponse, for noteId: String) { noteReferences[noteId] = response }
    func failNoteReferenceCreation() { createNoteReferenceFails = true }

    func getNoteReferences(_ noteId: String) async throws -> NoteReferencesResponse {
        guard let response = noteReferences[noteId] else { throw APIError.notFound("references") }
        return response
    }

    func createNoteReference(noteId: String, kind: String, title: String, index: Int, blobId: String?) async throws -> [String: String] {
        if createNoteReferenceFails { throw URLError(.notConnectedToInternet) }
        createNoteReferenceCalls.append((noteId, kind, title, index, blobId))
        return createdReferenceParams
    }

    var convertToHandwritingCalls: [String] = []
    var convertToHandwritingSkipped = 0
    var annotatePDFCalls: [(noteId: String?, attachmentId: String?, sheets: [[Double]])] = []
    var annotatePDFResult = AnnotatePDFResponse(noteId: "annotation1", created: true)
    func setConvertToHandwritingSkipped(_ count: Int) { convertToHandwritingSkipped = count }

    func convertNoteToHandwriting(_ noteId: String) async throws -> Int {
        convertToHandwritingCalls.append(noteId)
        return convertToHandwritingSkipped
    }

    func annotatePDF(noteId: String?, attachmentId: String?, sheets: [[Double]]) async throws -> AnnotatePDFResponse {
        annotatePDFCalls.append((noteId, attachmentId, sheets))
        return annotatePDFResult
    }

    func getNoteBlocks(noteId: String, block: String) async throws -> String {
        try noteBlocksResult.get()
    }

    func updateNoteBlocks(noteId: String, block: String, content: String) async throws {
        if updateNoteBlocksFails { throw URLError(.notConnectedToInternet) }
        if let delay = updateNoteBlocksDelays[block] { try await Task.sleep(nanoseconds: delay) }
        updateNoteBlocksCalls.append((noteId, block, content))
    }

    func updateNoteContent(_ noteId: String, content: Data, contentType: String) async throws {
        updateNoteContentCalls.append((noteId, content))
        if let error = updateNoteContentErrorsByNote[noteId] { throw error }
        if let error = updateNoteContentError { throw error }
    }

    var updateNoteDataCalls: [(noteId: String, content: String, attachments: [NoteDataAttachmentRow])] = []

    func updateNoteData(_ noteId: String, content: String, attachments: [NoteDataAttachmentRow]) async throws {
        updateNoteDataCalls.append((noteId, content, attachments))
        if let error = updateNoteContentErrorsByNote[noteId] { throw error }
        if let error = updateNoteContentError { throw error }
    }

    var uploadNoteFileContentCalls: [(noteId: String, data: Data, filename: String, contentType: String, savesRevision: Bool)] = []
    var uploadNoteFileContentError: Error?

    func setUploadNoteFileContentError(_ error: Error?) {
        uploadNoteFileContentError = error
    }

    func uploadNoteFileContent(noteId: String, data: Data, filename: String, contentType: String, savesRevision: Bool) async throws {
        uploadNoteFileContentCalls.append((noteId, data, filename, contentType, savesRevision))
        if let error = uploadNoteFileContentError { throw error }
    }

    func deleteNote(_ noteId: String, eraseNotes: Bool) async throws {
        deleteNoteCalls.append((noteId, eraseNotes))
        if let error = deleteNoteError { throw error }
    }

    var previewNoteDeletionCalls: [(branchIds: [String], deleteAllClones: Bool)] = []
    var previewNoteDeletionResult: [String] = []
    var previewNoteDeletionError: Error?
    var deleteNotesCalls: [(branchIds: [String], deleteAllClones: Bool, eraseNotes: Bool, totalCount: Int?, taskId: String)] = []
    var deleteNotesError: Error?

    func previewNoteDeletion(branchIds: [String], deleteAllClones: Bool) async throws -> [String] {
        previewNoteDeletionCalls.append((branchIds, deleteAllClones))
        if let error = previewNoteDeletionError { throw error }
        return previewNoteDeletionResult
    }

    func deleteNotes(branchIds: [String], deleteAllClones: Bool, eraseNotes: Bool, totalCount: Int?, taskId: String) async throws {
        deleteNotesCalls.append((branchIds, deleteAllClones, eraseNotes, totalCount, taskId))
        if let error = deleteNotesError { throw error }
    }

    func createNote(_ request: CreateNoteRequest) async throws -> CreateNoteResponse {
        createNoteCalls.append(request)
        if let limit = createNoteFailureAfterCount, createNoteCalls.count > limit {
            throw APIError.unknown("forced createNote failure")
        }
        if let result = createNoteResult { return try result.get() }
        let note = TestFixtures.noteResponse(id: "new-\(UUID().uuidString.prefix(8))", title: request.title ?? "New note", type: request.type)
        let branch = TestFixtures.branchResponse(noteId: note.noteId, parentNoteId: request.parentNoteId)
        return CreateNoteResponse(note: note, branch: branch)
    }

    var duplicateCalls: [(sourceNoteId: String, parentNoteId: String, withChildren: Bool)] = []

    func duplicateNoteAsChild(sourceNoteId: String, parentNoteId: String, withChildren: Bool) async throws -> CreateNoteResponse {
        duplicateCalls.append((sourceNoteId, parentNoteId, withChildren))
        let src = try await getNote(sourceNoteId)
        let data = try await getNoteContent(sourceNoteId)
        let title = src.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Note (copy)"
            : "\(src.title) (copy)"
        return try await createChildNoteWithContent(
            parentNoteId: parentNoteId,
            title: title,
            noteType: src.type,
            mime: src.mime,
            body: data
        )
    }

    func createChildNoteWithContent(parentNoteId: String, title: String, noteType: String, mime: String, body: Data, isProtected: Bool) async throws -> CreateNoteResponse {
        let initial: String
        let needsBinary: Bool
        if TriliumNoteBodyEncoding.usesUTF8JSONContent(type: noteType, mime: mime),
           let s = String(data: body, encoding: .utf8) {
            initial = s
            needsBinary = false
        } else if body.isEmpty {
            initial = ""
            needsBinary = false
        } else {
            initial = ""
            needsBinary = true
        }
        let req = CreateNoteRequest(
            parentNoteId: parentNoteId,
            title: title,
            type: noteType,
            mime: mime,
            content: initial,
            notePosition: nil,
            prefix: nil,
            isProtected: isProtected ? true : nil,
            noteId: nil,
            branchId: nil,
            templateNoteId: nil
        )
        let response = try await createNote(req)
        if needsBinary {
            try await updateNoteContent(response.note.noteId, content: body, contentType: mime)
        }
        return response
    }

    func searchNotes(query: String, fastSearch: Bool, includeArchived: Bool, ancestorNoteId: String?, orderBy: String?, orderDirection: String?, limit: Int?) async throws -> SearchResponse {
        searchCalls.append(query)
        if searchDelaySeconds > 0 {
            try await Task.sleep(nanoseconds: UInt64(searchDelaySeconds * 1_000_000_000))
        }
        return try searchResult.get()
    }

    /// How long `searchNotes` takes, for search timeout tests.
    var searchDelaySeconds: TimeInterval = 0

    func setSearchDelay(_ seconds: TimeInterval) {
        searchDelaySeconds = seconds
    }

    func searchNoteIdTitles(query: String, limit: Int) async throws -> [NoteIdTitle] {
        searchNoteIdTitlesCalls.append((query, limit))
        return try searchNoteIdTitlesResult.get()
    }

    var getOrCreateDayNoteCalls: [String] = []
    var getOrCreateDayNoteResult = NoteIdTitle(noteId: "day1", title: "27 - Sunday", isProtected: false)

    /// Per-day answers, ahead of `getOrCreateDayNoteResult` (journal captures for several days).
    var dayNoteResultsByDay: [String: Result<NoteIdTitle, Error>] = [:]

    func setDayNote(_ note: NoteIdTitle) {
        getOrCreateDayNoteResult = note
    }

    func setDayNoteResult(_ result: Result<NoteIdTitle, Error>, forDay day: String) {
        dayNoteResultsByDay[day] = result
    }

    var getOrCreateDayNoteCalendarRoots: [String?] = []

    func getOrCreateDayNote(onISODay day: String, calendarRootId: String?) async throws -> NoteIdTitle {
        getOrCreateDayNoteCalls.append(day)
        getOrCreateDayNoteCalendarRoots.append(calendarRootId)
        if let result = dayNoteResultsByDay[day] { return try result.get() }
        return getOrCreateDayNoteResult
    }

    // MARK: Scripts (Run button)

    var runBackendScriptCalls: [String] = []
    var runBackendScriptResult: Result<JSONValue?, Error> = .success(nil)
    var executeScriptCalls: [ScriptExecRequest] = []
    var executeScriptResult: Result<JSONValue?, Error> = .success(nil)
    var executeSQLConsoleCalls: [String] = []
    var executeSQLConsoleResult: Result<[SQLConsoleResult], Error> = .success([])

    func setRunBackendScriptResult(_ result: Result<JSONValue?, Error>) { runBackendScriptResult = result }
    func setExecuteSQLConsoleResult(_ result: Result<[SQLConsoleResult], Error>) { executeSQLConsoleResult = result }

    func runBackendScript(noteId: String) async throws -> JSONValue? {
        runBackendScriptCalls.append(noteId)
        return try runBackendScriptResult.get()
    }

    func executeScript(_ request: ScriptExecRequest) async throws -> JSONValue? {
        executeScriptCalls.append(request)
        return try executeScriptResult.get()
    }

    func executeSQLConsole(noteId: String) async throws -> [SQLConsoleResult] {
        executeSQLConsoleCalls.append(noteId)
        return try executeSQLConsoleResult.get()
    }

    var exportSpreadsheetXlsxCalls: [String] = []
    var exportSpreadsheetXlsxResult: Result<Data, Error> = .success(Data([0x50, 0x4B, 0x03, 0x04]))

    func exportSpreadsheetXlsx(noteId: String) async throws -> Data {
        exportSpreadsheetXlsxCalls.append(noteId)
        return try exportSpreadsheetXlsxResult.get()
    }

    var inboxTargetResult: Result<InboxTargetResponse, Error> = .success(InboxTargetResponse(kind: "root", noteId: "root", title: "root"))

    func setInboxTargetResult(_ result: Result<InboxTargetResponse, Error>) {
        inboxTargetResult = result
    }

    func getInboxTarget() async throws -> InboxTargetResponse {
        try inboxTargetResult.get()
    }

    func getEditedNotes(onISODay day: String) async throws -> [NoteIdTitle] {
        editedNotesCalls.append(day)
        return try editedNotesResult.get()
    }

    func getDayNotesForMonth(month: String, calendarRootId: String) async throws -> [String: String] {
        dayNotesForMonthCalls.append((month, calendarRootId))
        if let byMonth = dayNotesForMonthByMonth[month] {
            return byMonth
        }
        return try dayNotesForMonthResult.get()
    }

    func getBranch(_ branchId: String, parentNoteId: String) async throws -> BranchResponse {
        getBranchCalls.append((branchId, parentNoteId))
        if let result = branchResults[branchId] { return try result.get() }
        return TestFixtures.branchResponse(branchId: branchId)
    }

    var placeBranchInSiblingOrderCalls: [(branchId: String, ordered: [String])] = []

    func placeBranchInSiblingOrder(_ branchId: String, orderedSiblingBranchIds: [String]) async throws {
        placeBranchInSiblingOrderCalls.append((branchId, orderedSiblingBranchIds))
    }

    var searchNoteIdsValue: [String] = []
    var lintSearchQueryResult: String?

    func lintSearchQuery(_ query: String) async throws -> String? {
        lintSearchQueryResult
    }

    func setSearchNoteIdsValue(_ ids: [String]) {
        searchNoteIdsValue = ids
    }

    /// Answers for particular queries, ahead of `searchNoteIdsValue` (which answers every other query).
    var searchNoteIdsByQuery: [String: [String]] = [:]

    func setSearchNoteIds(_ ids: [String], forQuery query: String) {
        searchNoteIdsByQuery[query] = ids
    }

    func searchNoteIds(query: String, ancestorNoteId: String?) async throws -> [String] {
        searchCalls.append(query)
        if let ids = searchNoteIdsByQuery[query] { return ids }
        return searchNoteIdsValue
    }

    var savedSearchCalls: [String] = []
    var savedSearchResponse = SavedSearchResponse(searchResultNoteIds: [], highlightedTokens: nil, error: nil)

    func setSavedSearchResponse(_ response: SavedSearchResponse) {
        savedSearchResponse = response
    }

    func runSavedSearch(noteId: String) async throws -> SavedSearchResponse {
        savedSearchCalls.append(noteId)
        return savedSearchResponse
    }

    var quickSearchCalls: [String] = []

    func quickSearchResults(query: String) async throws -> [QuickSearchResult] {
        quickSearchCalls.append(query)
        return quickSearchResultsValue
    }

    func setSearchResult(_ result: Result<SearchResponse, Error>) {
        searchResult = result
    }

    func renameBoardColumn(boardNoteId: String, request: RenameBoardColumnRequest) async throws {
        renameBoardColumnCalls.append((boardNoteId, request))
    }

    func createBranch(_ request: CreateBranchRequest) async throws -> BranchResponse {
        TestFixtures.branchResponse(noteId: request.noteId, parentNoteId: request.parentNoteId)
    }

    func updateBranch(_ branchId: String, request: UpdateBranchRequest) async throws -> BranchResponse {
        TestFixtures.branchResponse(branchId: branchId)
    }

    func deleteBranch(_ branchId: String) async throws {}

    func deleteBranchWithNoProgressTask(_ branchId: String) async throws {
        deleteBranchWithTaskCalls.append(branchId)
    }

    func cloneNoteToParentNote(_ noteId: String, parentNoteId: String) async throws {
        cloneToParentCalls.append((noteId, parentNoteId))
    }

    var cloneNoteResult = CloneNoteResult(success: true, branchId: "brClone", message: nil)

    func cloneNote(_ noteId: String, toParentNoteId parentNoteId: String) async throws -> CloneNoteResult {
        cloneToParentCalls.append((noteId, parentNoteId))
        return cloneNoteResult
    }

    func branchId(fromParentNoteId parentNoteId: String, toChildNoteId childNoteId: String) async throws -> String? {
        branchIdLookupCalls.append((parentNoteId, childNoteId))
        if parentNoteId == "_share", childNoteId == "n1" { return "brS1" }
        return nil
    }

    func moveBranchToParent(branchId: String, parentBranchId: String) async throws {
        moveBranchToParentCalls.append((branchId, parentBranchId))
    }

    func getAttribute(_ attributeId: String) async throws -> AttributeResponse {
        TestFixtures.attributeResponse(attributeId: attributeId)
    }

    func createAttribute(_ request: CreateAttributeRequest) async throws {
        createAttributeCalls.append(request)
    }

    func deleteAttribute(noteId: String, attributeId: String) async throws {
        deleteAttributeCalls.append((noteId: noteId, attributeId: attributeId))
    }

    func noteCreationDates(_ noteIds: [String]) async throws -> [String: Date] { [:] }

    var changedAttributes: [(noteId: String, changes: [AttributeChange])] = []

    func changeNoteAttributes(noteId: String, _ changes: [AttributeChange]) async throws {
        changedAttributes.append((noteId, changes))
    }

    func replaceOwnedAttributes(noteId: String, _ attributes: [OwnedAttributeUpdate]) async throws {
        replaceOwnedAttributesCalls.append((noteId: noteId, attributes: attributes))
        if let replaceOwnedAttributesError { throw replaceOwnedAttributesError }
    }

    func updateNoteAttribute(_ request: UpdateNoteAttributeRequest) async throws -> String? {
        updateNoteAttributeCalls.append(request)
        return try updateNoteAttributeResult.get()
    }

    func attributeNames(type: String, query: String) async throws -> [String] {
        attributeNamesCalls.append((type: type, query: query))
        return try attributeNamesResult.get()
    }

    func attributeValues(name: String) async throws -> [String] {
        attributeValuesResults[name] ?? []
    }

    func setUpdateNoteResult(_ result: Result<NoteResponse, Error>?) {
        updateNoteResult = result
    }

    func setUpdateNoteAttributeResult(_ result: Result<String?, Error>) {
        updateNoteAttributeResult = result
    }

    func setAttributeNamesResult(_ result: Result<[String], Error>) {
        attributeNamesResult = result
    }

    func setReplaceOwnedAttributesError(_ error: Error?) {
        replaceOwnedAttributesError = error
    }

    /// Fixture for `SharedNotesSubtreeLoader` tests: `_share` → `n1` (explicit share) → `n2` (subnote; not a direct `_share` child).
    func seedSharedNotesSubtreeDemo() {
        let brS1 = TestFixtures.branchResponse(branchId: "brS1", noteId: "n1", parentNoteId: "_share")
        let brN2 = TestFixtures.branchResponse(branchId: "brN2", noteId: "n2", parentNoteId: "n1")
        noteResults["_share"] = .success(
            TestFixtures.noteResponse(
                id: "_share",
                title: "Shared",
                parentNoteIds: ["root"],
                childNoteIds: ["n1"],
                childBranchIds: ["brS1"]
            )
        )
        branchResults["brS1"] = .success(brS1)
        branchResults["brN2"] = .success(brN2)
        noteResults["n1"] = .success(
            TestFixtures.noteResponse(
                id: "n1",
                title: "Alpha",
                parentNoteIds: ["_share"],
                childNoteIds: ["n2"],
                childBranchIds: ["brN2"],
                attributes: [
                    TestFixtures.attributeResponse(attributeId: "sh1", noteId: "n1", name: TriliumSharing.sharedLabelName, value: ""),
                ]
            )
        )
        noteResults["n2"] = .success(
            TestFixtures.noteResponse(
                id: "n2",
                title: "Sub under shared",
                parentNoteIds: ["n1"]
            )
        )
    }

    func getNoteAttachments(_ noteId: String) async throws -> [AttachmentResponse] {
        if let list = attachmentsByNoteId[noteId] { return list }
        return try attachmentsResult.get()
    }

    var attachmentResponsesById: [String: AttachmentResponse] = [:]

    func setAttachment(_ attachment: AttachmentResponse) {
        attachmentResponsesById[attachment.attachmentId] = attachment
    }

    func getAttachment(_ attachmentId: String) async throws -> AttachmentResponse {
        attachmentResponsesById[attachmentId] ?? TestFixtures.attachmentResponse(attachmentId: attachmentId)
    }

    func getServerFile(path: String) async throws -> Data {
        serverFileCalls.append(path)
        if let result = serverFileResults[path] { return try result.get() }
        throw APIError.notFound(path)
    }

    /// What `fetchIconPacksFromBootstrap` answers (nil: read the pack notes instead).
    var iconPackBootstrapResult: Result<[IconPackBootstrapParser.ParsedPack]?, Error> = .success(nil)
    var iconPackBootstrapCalls = 0
    var serverAssetResults: [String: Result<Data, Error>] = [:]
    var serverAssetCalls: [String] = []
    var attachmentContentCalls: [String] = []

    func setIconPackBootstrapResult(_ result: Result<[IconPackBootstrapParser.ParsedPack]?, Error>) {
        iconPackBootstrapResult = result
    }

    func setServerAssetResult(path: String, _ result: Result<Data, Error>) {
        serverAssetResults[path] = result
    }

    func fetchIconPacksFromBootstrap() async throws -> [IconPackBootstrapParser.ParsedPack]? {
        iconPackBootstrapCalls += 1
        return try iconPackBootstrapResult.get()
    }

    func getServerAsset(relativePath: String) async throws -> Data {
        serverAssetCalls.append(relativePath)
        if let result = serverAssetResults[relativePath] { return try result.get() }
        throw APIError.notFound(relativePath)
    }

    func getAttachmentContent(_ attachmentId: String) async throws -> Data {
        attachmentContentCalls.append(attachmentId)
        if let data = attachmentContentById[attachmentId] { return data }
        if let result = attachmentContentResult { return try result.get() }
        return Data("file-content".utf8)
    }

    var uploadedAttachmentContents: [(attachmentId: String, data: Data, contentType: String)] = []

    func uploadAttachmentContent(_ attachmentId: String, data: Data, contentType: String) async throws {
        uploadedAttachmentContents.append((attachmentId: attachmentId, data: data, contentType: contentType))
    }

    func uploadNoteAttachment(noteId: String, data: Data, filename: String, contentType: String) async throws -> String {
        uploadNoteAttachmentCalls.append((noteId: noteId, filename: filename, contentType: contentType))
        if let result = createAttachmentResult {
            return try result.get().attachmentId
        }
        return "dest-att-\(uploadNoteAttachmentCalls.count)"
    }

    var createAttachmentRequests: [CreateAttachmentRequest] = []

    func createAttachment(_ request: CreateAttachmentRequest) async throws -> AttachmentResponse {
        createAttachmentRequests.append(request)
        if let result = createAttachmentResult { return try result.get() }
        let id = createAttachmentRequests.count == 1 ? "att1" : "att\(createAttachmentRequests.count)"
        return TestFixtures.attachmentResponse(attachmentId: id, ownerId: request.ownerId, title: request.title, mime: request.mime)
    }

    func renameAttachment(attachmentId: String, title: String) async throws {}

    func deleteAttachment(_ attachmentId: String) async throws {}

    func convertAttachmentToNote(attachmentId: String) async throws -> ConvertAttachmentToNoteResponse {
        if let result = convertAttachmentToNoteResult { return try result.get() }
        return ConvertAttachmentToNoteResponse(
            note: ConvertAttachmentToNoteResponse.ConvertedNote(
                noteId: "converted-\(attachmentId)",
                title: "Converted"
            )
        )
    }

    func getAttachmentOCRText(attachmentId: String) async throws -> AttachmentOCRTextResponse {
        _ = attachmentId
        if let result = attachmentOCRTextResult { return try result.get() }
        return AttachmentOCRTextResponse(success: true, text: "", hasOcr: false)
    }

    func processAttachmentOCR(attachmentId: String, forceReprocess: Bool) async throws -> ProcessAttachmentOCRResponse {
        _ = attachmentId
        _ = forceReprocess
        if let result = processAttachmentOCRResult { return try result.get() }
        return ProcessAttachmentOCRResponse(
            success: true,
            result: ProcessAttachmentOCRResponse.OCRResult(text: "ocr text", confidence: 0.9)
        )
    }

    var noteTocs: [String: FileTocResponse] = [:]
    var builtNoteTocs: [String: FileTocResponse] = [:]
    var buildNoteTocCalls: [String] = []
    func setNoteToc(_ toc: FileTocResponse, for noteId: String) { noteTocs[noteId] = toc }
    func setBuiltNoteToc(_ toc: FileTocResponse, for noteId: String) { builtNoteTocs[noteId] = toc }

    func getNoteToc(_ noteId: String) async throws -> FileTocResponse {
        guard let toc = noteTocs[noteId] else { throw APIError.notFound("toc \(noteId)") }
        return toc
    }

    func buildNoteToc(_ noteId: String) async throws -> FileTocResponse {
        buildNoteTocCalls.append(noteId)
        guard let toc = builtNoteTocs[noteId] else { throw APIError.notFound("toc/build \(noteId)") }
        return toc
    }

    var noteSpreadsheetWorkbooks: [String: String] = [:]
    func setNoteSpreadsheetWorkbook(_ json: String, for noteId: String) { noteSpreadsheetWorkbooks[noteId] = json }

    func getNoteSpreadsheetWorkbook(_ noteId: String) async throws -> String {
        guard let json = noteSpreadsheetWorkbooks[noteId] else { throw APIError.notFound("spreadsheet-workbook \(noteId)") }
        return json
    }

    func getNoteOfficePreview(_ noteId: String) async throws -> OfficePreviewResponse {
        if let result = noteOfficePreviewResults[noteId] { return try result.get() }
        throw APIError.notFound("office-preview \(noteId)")
    }

    var linkPreviewMetadataResults: [String: Result<LinkPreviewMetadata, Error>] = [:]
    var linkPreviewMetadataCalls: [LinkPreviewMetadataRequest] = []

    func setLinkPreviewMetadataResult(url: String, _ result: Result<LinkPreviewMetadata, Error>) {
        linkPreviewMetadataResults[url] = result
    }

    func setAppInfoResult(_ result: Result<AppInfoResponse, Error>) { appInfoResult = result }

    func fetchLinkPreviewMetadata(url: String, noteId: String) async throws -> LinkPreviewMetadata {
        linkPreviewMetadataCalls.append(LinkPreviewMetadataRequest(url: url, noteId: noteId))
        if let result = linkPreviewMetadataResults[url] { return try result.get() }
        throw APIError.notFound("link-embed/metadata \(url)")
    }

    func getAttachmentOfficePreview(_ attachmentId: String) async throws -> OfficePreviewResponse {
        if let result = attachmentOfficePreviewResults[attachmentId] { return try result.get() }
        throw APIError.notFound("office-preview \(attachmentId)")
    }

    // MARK: Notifications (Trilium sync 42)

    /// Pages by cursor (`""` for page one).
    var notificationPages: [String: TriliumNotificationPage] = [:]
    var notificationsError: Error?
    var notificationReads: [String?] = []
    var notificationStateCalls: [(refs: [TriliumNotificationRef], state: String)] = []
    var notificationDismissCalls: [(refs: [TriliumNotificationRef], reason: String)] = []
    var notificationDismissRefused: [TriliumNotificationRef] = []
    /// Thrown by marks and dismissals.
    var notificationActionError: Error?

    func setNotificationPage(_ page: TriliumNotificationPage, after cursor: String? = nil) {
        notificationPages[cursor ?? ""] = page
    }

    func setNotificationsError(_ error: Error?) { notificationsError = error }
    func setNotificationActionError(_ error: Error?) { notificationActionError = error }
    func setNotificationDismissRefused(_ refs: [TriliumNotificationRef]) { notificationDismissRefused = refs }

    func getNotifications(after: String?) async throws -> TriliumNotificationPage {
        notificationReads.append(after)
        if let notificationsError { throw notificationsError }
        guard let page = notificationPages[after ?? ""] else { throw APIError.notFound("/api/notifications") }
        return page
    }

    func setNotificationState(_ refs: [TriliumNotificationRef], state: String) async throws {
        if let notificationActionError { throw notificationActionError }
        notificationStateCalls.append((refs, state))
    }

    func dismissNotifications(_ refs: [TriliumNotificationRef], reason: String) async throws -> Int {
        if let notificationActionError { throw notificationActionError }
        notificationDismissCalls.append((refs, reason))
        return notificationDismissRefused.filter(refs.contains).count
    }
}
