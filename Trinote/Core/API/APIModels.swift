import Foundation

// MARK: - App Info

struct AppInfoResponse: Decodable {
    let appVersion: String
    let dbVersion: Int?
    let syncVersion: Int?
    let buildDate: String?
    let buildRevision: String?
    let dataDirectory: String?
    let clipperProtocolVersion: String?
    let utcDateTime: String?
}

/// `GET /api/options`: the server's options as the strings Trilium stores them in (`"protectedSessionTimeout": "600"`),
/// plus the flags the route adds (`isPasswordSet`). A value that isn't a string (none today) is kept as its text.
struct TriliumOptionsResponse: Decodable, Equatable {
    let values: [String: String]

    init(values: [String: String]) {
        self.values = values
    }

    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        var values: [String: String] = [:]
        for key in container.allKeys {
            if let text = try? container.decode(String.self, forKey: key) {
                values[key.stringValue] = text
            } else if let whole = try? container.decode(Int.self, forKey: key) {
                values[key.stringValue] = String(whole)
            } else if let number = try? container.decode(Double.self, forKey: key) {
                values[key.stringValue] = String(number)
            } else if let flag = try? container.decode(Bool.self, forKey: key) {
                values[key.stringValue] = flag ? "true" : "false"
            }
        }
        self.values = values
    }

    subscript(name: String) -> String? { values[name] }

    /// `protectedSessionTimeout` in seconds; nil when the server sends no usable value.
    var protectedSessionTimeoutSeconds: TimeInterval? {
        ProtectedSessionTimeout.seconds(fromOptionValue: values["protectedSessionTimeout"])
    }

    /// Trilium's "auto link previews" option (`textNoteAutoLinkPreviewsEnabled`, v0.104+): whether a pasted or typed
    /// URL becomes a link preview. On unless the server says `"false"`, as on a server that predates the option.
    var autoLinkPreviewsEnabled: Bool {
        values["textNoteAutoLinkPreviewsEnabled"]?.lowercased() != "false"
    }
}

/// `POST /api/link-embed/metadata` body (Trilium v0.105+). The server stores the favicon and cover image as
/// attachments of `noteId` and answers with their `api/attachments/{id}/image/{name}` URLs.
struct LinkPreviewMetadataRequest: Encodable, Equatable {
    let url: String
    let noteId: String
}

/// `POST /api/link-embed/metadata` answer: what a link preview stores in its `data-*` attributes.
struct LinkPreviewMetadata: Codable, Equatable, Sendable {
    let url: String
    var title: String?
    var description: String?
    var image: String?
    var favicon: String?
    var siteName: String?
    /// `opengraph` (drawn as a card) or `youtube` (drawn as a video).
    var embedType: String?
    /// True when the page could not be read; the link then stays a plain link.
    var unresolved: Bool?
}

/// Server compatibility envelope for the native `/api/*` surface Trinote consumes.
///
/// Pinned to the latest Trilium release the iOS client has been **regression-tested** against.
/// Bumped intentionally — never tracked silently with the upstream `MAX_MIGRATION_VERSION`.
///
/// Used by [`SettingsView`](x-source-tag://SettingsAboutSection) to surface a non-blocking
/// "newer than tested" notice when the connected server is ahead of these values, so users
/// understand which quirks (new note types, schema changes) might not be fully handled yet.
enum TriliumServerCompatibility {
    /// Highest `MAX_MIGRATION_VERSION` (`dbVersion`) the iOS client was tested against.
    /// 249 as of v0.109.0 (242 in v0.107.0 and v0.108, 240 from v0.105.0 through v0.106.0).
    static let testedMaxDbVersion: Int = 249

    /// Highest `SYNC_VERSION` the iOS client was tested against. 42 as of v0.109.0 (41 in v0.107.0 and v0.108).
    static let testedMaxSyncVersion: Int = 42

    /// Human label used in the Settings banner when displaying the tested ceiling.
    static let testedMaxAppVersion = "v0.109.0"

    /// Trilium release that introduced the `spreadsheet` note type (Univer Sheets).
    static let spreadsheetMinAppVersion = "0.103.0"

    /// Trilium release that introduced the Kanban Board collection view (`#viewType=board`).
    static let kanbanMinAppVersion = "0.97.2"

    /// Trilium release that introduced the Presentation collection view (`#viewType=presentation`).
    static let presentationMinAppVersion = "0.99.2"

    /// Trilium release that introduced `GET …/office-preview` for Office / EPUB HTML conversion.
    static let officePreviewMinAppVersion = "0.105.0"

    /// Trilium release of the board overhaul: per-grouping column lists in `board.json`
    /// (`<attr>ViewColumns`) and `PUT /api/notes/:id/board/rename-column`.
    static let boardOverhaulMinAppVersion = "0.106.0"

    /// `true` when `/api/app-info` reports Trilium v0.103.0 or newer (spreadsheet note type).
    static func supportsSpreadsheetNotes(_ info: AppInfoResponse?) -> Bool {
        guard let info else { return false }
        return isAppVersion(info.appVersion, atLeast: spreadsheetMinAppVersion)
    }

    /// `true` when `/api/app-info` reports Trilium v0.105.0 or newer (Office / EPUB HTML preview).
    static func supportsOfficePreview(_ info: AppInfoResponse?) -> Bool {
        guard let info else { return false }
        return isAppVersion(info.appVersion, atLeast: officePreviewMinAppVersion)
    }

    /// `true` when `/api/app-info` reports Trilium v0.97.2 or newer (Kanban Board view).
    static func supportsKanbanNotes(_ info: AppInfoResponse?) -> Bool {
        guard let info else { return false }
        return isAppVersion(info.appVersion, atLeast: kanbanMinAppVersion)
    }

    /// `true` when `/api/app-info` reports Trilium v0.99.2 or newer (Presentation view).
    static func supportsPresentationNotes(_ info: AppInfoResponse?) -> Bool {
        guard let info else { return false }
        return isAppVersion(info.appVersion, atLeast: presentationMinAppVersion)
    }

    /// Trilium release whose geo map writes no `#iconClass` on new markers, relying on the default pin icon instead.
    static let geoNoteIconsMinAppVersion = "0.106.0"

    /// `true` when `/api/app-info` reports Trilium v0.106.0 or newer (default pin / shape note icons).
    static func supportsGeoNoteIcons(_ info: AppInfoResponse?) -> Bool {
        guard let info else { return false }
        return isAppVersion(info.appVersion, atLeast: geoNoteIconsMinAppVersion)
    }

    /// Trilium release that added the `black-contrast`, `white-contrast`, `league` and `night` presentation themes.
    static let extendedPresentationThemesMinAppVersion = "0.106.0"

    /// `true` when `/api/app-info` reports Trilium v0.106.0 or newer (extra presentation themes).
    static func supportsExtendedPresentationThemes(_ info: AppInfoResponse?) -> Bool {
        guard let info else { return false }
        return isAppVersion(info.appVersion, atLeast: extendedPresentationThemesMinAppVersion)
    }

    /// `true` when `/api/app-info` reports Trilium v0.106.0 or newer (board overhaul).
    static func supportsBoardOverhaul(_ info: AppInfoResponse?) -> Bool {
        guard let info else { return false }
        return isAppVersion(info.appVersion, atLeast: boardOverhaulMinAppVersion)
    }

    /// Trilium release that added configurable to-do task states (the hidden `_taskStates` note).
    static let customTaskStatesMinAppVersion = "0.104.0"

    /// `true` when `/api/app-info` reports Trilium v0.104.0 or newer (custom to-do task states).
    static func supportsCustomTaskStates(_ info: AppInfoResponse?) -> Bool {
        guard let info else { return false }
        return isAppVersion(info.appVersion, atLeast: customTaskStatesMinAppVersion)
    }

    /// Trilium release that added `POST /api/notes/metadata` (the timestamps of several notes in one request).
    static let bulkNoteMetadataMinAppVersion = "0.106.0"

    /// `true` when `/api/app-info` reports Trilium v0.106.0 or newer (batch note timestamps).
    static func supportsBulkNoteMetadata(_ info: AppInfoResponse?) -> Bool {
        guard let info else { return false }
        return isAppVersion(info.appVersion, atLeast: bulkNoteMetadataMinAppVersion)
    }

    /// Trilium release that added `POST /api/search/lint` (a query checked without running it).
    static let searchLintMinAppVersion = "0.106.0"

    /// `true` when `/api/app-info` reports Trilium v0.106.0 or newer (search query checking).
    static func supportsSearchLint(_ info: AppInfoResponse?) -> Bool {
        guard let info else { return false }
        return isAppVersion(info.appVersion, atLeast: searchLintMinAppVersion)
    }

    /// Trilium release that added `GET /api/special-notes/inbox-target` (where a captured note would go, made nowhere).
    static let inboxTargetMinAppVersion = "0.106.0"

    /// `true` when `/api/app-info` reports Trilium v0.106.0 or newer (inbox target lookup).
    static func supportsInboxTarget(_ info: AppInfoResponse?) -> Bool {
        guard let info else { return false }
        return isAppVersion(info.appVersion, atLeast: inboxTargetMinAppVersion)
    }

    /// Trilium release that added the light/dark geo map styles (Colorful/Eclipse, Graybeard/Shadow) and made
    /// Colorful/Eclipse the default.
    static let darkModeMapStylesMinAppVersion = "0.106.0"

    /// `true` when `/api/app-info` reports Trilium v0.106.0 or newer (geo map styles that follow dark mode).
    static func supportsDarkModeMapStyles(_ info: AppInfoResponse?) -> Bool {
        guard let info else { return false }
        return isAppVersion(info.appVersion, atLeast: darkModeMapStylesMinAppVersion)
    }

    /// Trilium release that added the Dashboard collection view (`#viewType=dashboard`).
    static let dashboardViewMinAppVersion = "0.106.0"

    /// `true` when `/api/app-info` reports Trilium v0.106.0 or newer (collections can show as a dashboard).
    static func supportsDashboardView(_ info: AppInfoResponse?) -> Bool {
        guard let info else { return false }
        return isAppVersion(info.appVersion, atLeast: dashboardViewMinAppVersion)
    }

    /// Trilium release that added `GET /api/spreadsheet/:noteId/xlsx` (a spreadsheet note as an Excel workbook).
    static let spreadsheetXlsxExportMinAppVersion = "0.106.0"

    /// `true` when `/api/app-info` reports Trilium v0.106.0 or newer (spreadsheet export to `.xlsx`).
    static func supportsSpreadsheetXlsxExport(_ info: AppInfoResponse?) -> Bool {
        guard let info else { return false }
        return isAppVersion(info.appVersion, atLeast: spreadsheetXlsxExportMinAppVersion)
    }

    /// Trilium release that added `POST /api/delete-notes` (a whole selection deleted in one transaction).
    static let bulkNoteDeletionMinAppVersion = "0.106.0"

    /// `true` when `/api/app-info` reports Trilium v0.106.0 or newer (one request for a multi-note delete).
    static func supportsBulkNoteDeletion(_ info: AppInfoResponse?) -> Bool {
        guard let info else { return false }
        return isAppVersion(info.appVersion, atLeast: bulkNoteDeletionMinAppVersion)
    }

    /// Trilium release that added link previews (`span.link-mention` / `section.link-embed`) and
    /// `POST /api/link-embed/metadata`. From v0.105 the server stores a preview's favicon and cover image as
    /// attachments of the note named in the request; v0.104 ignores the note and answers with inline `data:` images,
    /// which Trilium v0.104's own editor stores in the note as they are.
    static let linkPreviewCreationMinAppVersion = "0.104.0"

    /// `true` when `/api/app-info` reports Trilium v0.104.0 or newer (links can become link previews).
    static func supportsLinkPreviewCreation(_ info: AppInfoResponse?) -> Bool {
        guard let info else { return false }
        return isAppVersion(info.appVersion, atLeast: linkPreviewCreationMinAppVersion)
    }

    /// Trilium release of the AI chat this app uses: `llmChat` notes with `POST /api/llm-chat/stream` (SSE), the
    /// `special-notes/*llm-chat*` routes, `aiAssistantModel`, and `llmProviders` entries that carry their
    /// `selectedModels` (the chat's model picker needs no live listing). v0.103/v0.104 chats only show read-only.
    static let llmChatMinAppVersion = "0.105.0"

    /// `true` when `/api/app-info` reports Trilium v0.105.0 or newer (AI chat).
    static func supportsLlmChat(_ info: AppInfoResponse?) -> Bool {
        guard let info else { return false }
        return isAppVersion(info.appVersion, atLeast: llmChatMinAppVersion)
    }

    /// Trilium release whose search routes take the query as `?searchString=` (`GET /api/search`,
    /// `GET /api/quick-search`; the `/:searchString` forms are gone) and whose move route takes a list of branches
    /// (`PUT /api/branches/move-to/:parentBranchId` with `{ branchIds }`; the one-branch route is gone).
    static let v0107RoutesMinAppVersion = "0.107.0"

    /// The sync version v0.107 brought. Builds of Trilium's main branch report it while their app version still
    /// reads 0.106.0.
    static let v0107RoutesMinSyncVersion = 41

    /// `true` when `/api/app-info` reports Trilium v0.107.0 or newer (query-parameter search, batch branch moves).
    static func usesV0107Routes(_ info: AppInfoResponse?) -> Bool {
        guard let info else { return false }
        return isAppVersion(info.appVersion, atLeast: v0107RoutesMinAppVersion)
            || (info.syncVersion ?? 0) >= v0107RoutesMinSyncVersion
    }

    /// The sync version (Trilium v0.109) whose sync routes take only a sync session, whose WebSocket admits a client
    /// only after its CSRF token, and which brought notifications and reminders.
    static let syncSessionMinSyncVersion = 42

    /// `true` for a server of sync version 42 or later (Trilium's main branch since 2026-12-06 reports it while its
    /// app version still reads 0.108.0).
    static func usesSyncV42(_ info: AppInfoResponse?) -> Bool {
        (info?.syncVersion ?? 0) >= syncSessionMinSyncVersion
    }

    /// `true` when the server stores columns, tabs, block links and excerpts (Trilium v0.107+); older clients and
    /// servers would only drop them, so the editor doesn't offer them.
    static func supportsContentBlocks(_ info: AppInfoResponse?) -> Bool {
        usesV0107Routes(info)
    }

    /// Trilium release that brought aside blocks, block markers in Markdown notes and the routes that list the places
    /// inside a note a link can point at. Its sync and database versions are v0.107's, so only the app version tells.
    static let v0108MinAppVersion = "0.108.0"

    /// `true` when the server stores aside blocks (Trilium v0.108+). An older Trilium has no such block, so the editor
    /// doesn't offer to insert one.
    static func supportsAsides(_ info: AppInfoResponse?) -> Bool {
        guard let info else { return false }
        return isAppVersion(info.appVersion, atLeast: v0108MinAppVersion)
    }

    /// `true` when the server has handwriting notes (Trilium v0.108+): they can be made, and a note's type changed to
    /// one. An older Trilium shows one as code.
    static func supportsHandwriting(_ info: AppInfoResponse?) -> Bool {
        supportsAsides(info)
    }

    /// `true` when the server lists and makes link targets (`GET` and `POST /api/notes/:id/references`, Trilium
    /// v0.108+), which is how a heading of a Markdown note gets a link.
    static func supportsReferenceTargets(_ info: AppInfoResponse?) -> Bool {
        supportsAsides(info)
    }

    /// `true` when the server reads an Excel file note into spreadsheet JSON
    /// (`GET /api/notes/:id/spreadsheet-workbook`, Trilium v0.108+).
    static func supportsFileWorkbooks(_ info: AppInfoResponse?) -> Bool {
        supportsAsides(info)
    }

    /// `true` when the server keeps a table of contents of Word, OpenDocument, EPUB and PDF file notes and marks
    /// each heading in the document's preview (`/api/notes/:id/toc`, Trilium v0.108+).
    static func supportsFileOutlines(_ info: AppInfoResponse?) -> Bool {
        supportsAsides(info)
    }

    /// Trilium release that brought the Task List, due-date reminders, the list of reminders, code block options,
    /// handwriting formats 3 and 4 and `trilium://` links. Builds of Trilium's main branch between 2026-12-06 and the
    /// release have its sync version (42) and parts of it, but still report 0.108.0.
    static let v0109MinAppVersion = "0.109.0"

    /// `true` when `/api/app-info` reports Trilium v0.109.0 or newer.
    static func usesV0109(_ info: AppInfoResponse?) -> Bool {
        guard let info else { return false }
        return isAppVersion(info.appVersion, atLeast: v0109MinAppVersion)
    }

    /// `true` when duplicating a note can leave its sub-notes out (`POST /api/notes/:id/duplicate/:parent` with
    /// `{ withChildren: false }`, Trilium v0.107+); older servers ignore the option and copy the whole subtree.
    static func supportsDuplicateWithoutChildren(_ info: AppInfoResponse?) -> Bool {
        usesV0107Routes(info)
    }

    /// Semantic compare for Trilium `appVersion` strings (`0.103.0`, `v0.102.1`, `0.103.0-beta.1`).
    static func isAppVersion(_ version: String, atLeast minimum: String) -> Bool {
        compareAppVersions(version, minimum) != .orderedAscending
    }

    static func compareAppVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let a = parseAppVersionComponents(lhs)
        let b = parseAppVersionComponents(rhs)
        let count = max(a.count, b.count)
        for i in 0..<count {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av < bv { return .orderedAscending }
            if av > bv { return .orderedDescending }
        }
        return .orderedSame
    }

    private static func parseAppVersionComponents(_ raw: String) -> [Int] {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") {
            s.removeFirst()
        }
        // Drop SemVer prerelease / build metadata (`-beta.1`, `+build`) so `0.103.0-beta.1`
        // compares equal to `0.103.0` for feature gates.
        if let meta = s.firstIndex(where: { $0 == "-" || $0 == "+" }) {
            s = String(s[..<meta])
        }
        return s.split(separator: ".", omittingEmptySubsequences: false).map { segment in
            let digits = segment.prefix(while: { $0.isNumber })
            return Int(digits) ?? 0
        }
    }

    enum Status: Equatable {
        /// We have not yet fetched `/api/app-info`, or it returned without versions.
        case unknown
        /// Server is at or below what we tested; no banner needed.
        case withinTestedRange
        /// Server's `dbVersion` is ahead of `testedMaxDbVersion` — schema may include
        /// new columns/tables we don't read; usually safe but worth warning.
        case dbVersionAhead(serverDb: Int, testedDb: Int)
        /// Server's `syncVersion` is ahead of `testedMaxSyncVersion` — `/api/sync/changed`
        /// payload shape may have changed; pull sync is more likely to misbehave.
        case syncVersionAhead(serverSync: Int, testedSync: Int)
    }

    /// Classifies the server response. `syncVersion` mismatches are reported in preference to
    /// `dbVersion` mismatches because sync payload shape directly affects our pull loop.
    static func evaluate(_ info: AppInfoResponse?) -> Status {
        guard let info else { return .unknown }
        if let s = info.syncVersion, s > testedMaxSyncVersion {
            return .syncVersionAhead(serverSync: s, testedSync: testedMaxSyncVersion)
        }
        if let d = info.dbVersion, d > testedMaxDbVersion {
            return .dbVersionAhead(serverDb: d, testedDb: testedMaxDbVersion)
        }
        return .withinTestedRange
    }
}

// MARK: - Note

struct NoteResponse: Decodable {
    let noteId: String
    let isProtected: Bool
    let title: String
    let type: String
    let mime: String
    let blobId: String?
    /// `true` when the server still returns the note row but it has been
    /// soft-deleted (branch/blob erased). Defaults to `false` when absent.
    let isDeleted: Bool
    let dateCreated: String
    let dateModified: String
    let utcDateCreated: String
    let utcDateModified: String
    let parentNoteIds: [String]
    let childNoteIds: [String]
    let parentBranchIds: [String]
    let childBranchIds: [String]
    let attributes: [AttributeResponse]
    /// Whether the note sits anywhere under `_share` (publicly shared), when the response carried its ancestors
    /// (`tree/load` does); `nil` when unknown.
    var hasShareAncestor: Bool?
    /// Whether the note sits under Trilium's hidden AI Chat History folder (`_llmChat`), when the response carried
    /// its ancestors; `nil` when unknown. A chat there can be kept (moved into the notes).
    var isInLlmChatFolder: Bool?
    /// What the note inherits from ancestors and templates, worked out from `tree/load` by `getNote` only.
    var inheritedAttributes: [AttributeResponse] = []
    /// `false` when `tree/load` says the server won't save the note (Trilium 0.107+'s help pages); `nil` when unknown.
    var isContentWritable: Bool?

    enum CodingKeys: String, CodingKey {
        case noteId, isProtected, title, type, mime, blobId, isDeleted
        case dateCreated, dateModified, utcDateCreated, utcDateModified
        case parentNoteIds, childNoteIds, parentBranchIds, childBranchIds
        case attributes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        noteId = try c.decode(String.self, forKey: .noteId)
        isProtected = try c.decode(Bool.self, forKey: .isProtected)
        title = try c.decode(String.self, forKey: .title)
        type = try c.decode(String.self, forKey: .type)
        mime = try c.decode(String.self, forKey: .mime)
        blobId = try c.decodeIfPresent(String.self, forKey: .blobId)
        isDeleted = (try? c.decode(Bool.self, forKey: .isDeleted)) ?? false
        dateCreated = try c.decode(String.self, forKey: .dateCreated)
        dateModified = try c.decode(String.self, forKey: .dateModified)
        utcDateCreated = try c.decode(String.self, forKey: .utcDateCreated)
        utcDateModified = try c.decode(String.self, forKey: .utcDateModified)
        parentNoteIds = try c.decode([String].self, forKey: .parentNoteIds)
        childNoteIds = try c.decode([String].self, forKey: .childNoteIds)
        parentBranchIds = try c.decode([String].self, forKey: .parentBranchIds)
        childBranchIds = try c.decode([String].self, forKey: .childBranchIds)
        attributes = try c.decode([AttributeResponse].self, forKey: .attributes)
    }

    init(noteId: String, isProtected: Bool, title: String, type: String, mime: String,
         blobId: String?, isDeleted: Bool = false, dateCreated: String, dateModified: String,
         utcDateCreated: String, utcDateModified: String,
         parentNoteIds: [String], childNoteIds: [String],
         parentBranchIds: [String], childBranchIds: [String],
         attributes: [AttributeResponse]) {
        self.noteId = noteId
        self.isProtected = isProtected
        self.title = title
        self.type = type
        self.mime = mime
        self.blobId = blobId
        self.isDeleted = isDeleted
        self.dateCreated = dateCreated
        self.dateModified = dateModified
        self.utcDateCreated = utcDateCreated
        self.utcDateModified = utcDateModified
        self.parentNoteIds = parentNoteIds
        self.childNoteIds = childNoteIds
        self.parentBranchIds = parentBranchIds
        self.childBranchIds = childBranchIds
        self.attributes = attributes
    }
}

extension NoteResponse {
    /// Builds an API-shaped note payload from a `NoteItem` so live updates (e.g. sharing toggles) can be written to SwiftData.
    init(forSwiftDataCache item: NoteItem) {
        self.init(
            noteId: item.noteId,
            isProtected: item.isProtected,
            title: item.title,
            type: item.serverTypeName ?? item.type.rawValue,
            mime: item.mime,
            blobId: nil,
            isDeleted: false,
            dateCreated: item.dateCreated,
            dateModified: item.dateModified,
            utcDateCreated: "",
            utcDateModified: "",
            parentNoteIds: item.parentNoteIds,
            childNoteIds: item.childNoteIds,
            parentBranchIds: item.parentBranchIds,
            childBranchIds: item.childBranchIds,
            attributes: item.attributes.map { a in
                AttributeResponse(
                    attributeId: a.attributeId,
                    noteId: a.noteId,
                    type: a.type.rawValue,
                    name: a.name,
                    value: a.value,
                    position: a.position,
                    isInheritable: a.isInheritable,
                    utcDateModified: nil
                )
            }
        )
    }
}

// MARK: - Branch

struct BranchResponse: Decodable {
    let branchId: String
    let noteId: String
    let parentNoteId: String
    let prefix: String?
    let notePosition: Int
    let isExpanded: Bool
    /// Omitted in some native payloads (e.g. `/api/tree/load`).
    let utcDateModified: String?

    init(branchId: String, noteId: String, parentNoteId: String, prefix: String?, notePosition: Int, isExpanded: Bool, utcDateModified: String?) {
        self.branchId = branchId
        self.noteId = noteId
        self.parentNoteId = parentNoteId
        self.prefix = prefix
        self.notePosition = notePosition
        self.isExpanded = isExpanded
        self.utcDateModified = utcDateModified
    }
}

struct CreateBranchRequest: Encodable {
    let noteId: String
    let parentNoteId: String
    let prefix: String?
    let notePosition: Int?
    let isExpanded: Bool?
}

struct UpdateBranchRequest: Encodable {
    let prefix: String?
    let notePosition: Int?
    let isExpanded: Bool?
}

// MARK: - Attribute

struct AttributeResponse: Decodable {
    let attributeId: String
    let noteId: String
    let type: String
    let name: String
    let value: String
    let position: Int
    let isInheritable: Bool
    let utcDateModified: String?

    enum CodingKeys: String, CodingKey {
        case attributeId, noteId, type, name, value, position, isInheritable, utcDateModified
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        attributeId = try c.decode(String.self, forKey: .attributeId)
        noteId = try c.decode(String.self, forKey: .noteId)
        type = try c.decode(String.self, forKey: .type)
        name = try c.decode(String.self, forKey: .name)
        value = (try c.decodeIfPresent(String.self, forKey: .value)) ?? ""
        position = (try c.decodeIfPresent(Int.self, forKey: .position)) ?? 0
        isInheritable = (try c.decodeIfPresent(Bool.self, forKey: .isInheritable)) ?? false
        utcDateModified = try c.decodeIfPresent(String.self, forKey: .utcDateModified)
    }

    init(
        attributeId: String,
        noteId: String,
        type: String,
        name: String,
        value: String,
        position: Int,
        isInheritable: Bool,
        utcDateModified: String?
    ) {
        self.attributeId = attributeId
        self.noteId = noteId
        self.type = type
        self.name = name
        self.value = value
        self.position = position
        self.isInheritable = isInheritable
        self.utcDateModified = utcDateModified
    }
}

struct CreateAttributeRequest: Encodable {
    let noteId: String
    let type: String
    let name: String
    let value: String
    let isInheritable: Bool?
    let position: Int?
}

/// One owned attribute in `PUT /api/notes/:noteId/attributes`, which replaces the note's whole list the way
/// desktop's attribute editor saves: matching rows keep their ids, positions follow the order (10, 20, …),
/// rows left out are deleted except the ones Trilium keeps in step with the content (`internalLink`, …).
struct OwnedAttributeUpdate: Encodable, Equatable, Sendable {
    let type: String
    let name: String
    let value: String
    let isInheritable: Bool

    static func label(_ name: String, _ value: String = "", isInheritable: Bool = false) -> OwnedAttributeUpdate {
        OwnedAttributeUpdate(type: "label", name: name, value: value, isInheritable: isInheritable)
    }
}

/// One entry of `PATCH /api/notes/:noteId/attributes` (Trilium v0.109).
struct AttributeChange: Encodable, Equatable, Sendable {
    let type: String
    let name: String
    /// `nil` removes the note's own attributes of this name.
    let value: String?
    /// The one to change where the note has several of the name. Without it, a value goes to the first one.
    let attributeId: String?

    static func label(_ name: String, _ value: String?, attributeId: String? = nil) -> AttributeChange {
        AttributeChange(type: "label", name: name, value: value, attributeId: attributeId)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(type, forKey: .type)
        try container.encode(name, forKey: .name)
        // The server tells a removal by the `null`.
        try container.encode(value, forKey: .value)
        try container.encodeIfPresent(attributeId, forKey: .attributeId)
    }

    enum CodingKeys: String, CodingKey { case type, name, value, attributeId }
}

/// `PUT /api/notes/:noteId/attribute`: one attribute created (no `attributeId`) or updated, as desktop's
/// promoted fields save.
struct UpdateNoteAttributeRequest: Encodable, Equatable, Sendable {
    let noteId: String
    let attributeId: String?
    let type: String
    let name: String
    let value: String
    /// Only for a new attribute; the server doesn't change it on an existing one.
    var isInheritable: Bool?

    enum CodingKeys: String, CodingKey {
        case attributeId, type, name, value, isInheritable
    }
}

/// The attribute that now holds the value (a new id when the change re-created it); `nil` when nothing was kept,
/// such as a relation set to no note.
struct UpdateNoteAttributeResponse: Decodable {
    let attributeId: String?
}

// MARK: - Attachment

struct AttachmentResponse: Decodable {
    let attachmentId: String
    let ownerId: String
    let role: String
    let mime: String
    let title: String
    let position: Int
    let blobId: String?
    let dateModified: String
    let utcDateModified: String
    let utcDateScheduledForErasureSince: String?
    let contentLength: Int

    enum CodingKeys: String, CodingKey {
        case attachmentId, ownerId, role, mime, title, position, blobId
        case dateModified, utcDateModified, utcDateScheduledForErasureSince, contentLength
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        attachmentId = try c.decode(String.self, forKey: .attachmentId)
        ownerId = try c.decode(String.self, forKey: .ownerId)
        role = try c.decode(String.self, forKey: .role)
        mime = try c.decode(String.self, forKey: .mime)
        title = try c.decode(String.self, forKey: .title)
        position = try c.decodeIfPresent(Int.self, forKey: .position) ?? 0
        blobId = try c.decodeIfPresent(String.self, forKey: .blobId)
        dateModified = try c.decodeIfPresent(String.self, forKey: .dateModified) ?? ""
        utcDateModified = try c.decodeIfPresent(String.self, forKey: .utcDateModified) ?? ""
        utcDateScheduledForErasureSince = try c.decodeIfPresent(String.self, forKey: .utcDateScheduledForErasureSince)
        contentLength = try c.decodeIfPresent(Int.self, forKey: .contentLength) ?? 0
    }

    init(
        attachmentId: String,
        ownerId: String,
        role: String,
        mime: String,
        title: String,
        position: Int,
        blobId: String?,
        dateModified: String,
        utcDateModified: String,
        utcDateScheduledForErasureSince: String?,
        contentLength: Int
    ) {
        self.attachmentId = attachmentId
        self.ownerId = ownerId
        self.role = role
        self.mime = mime
        self.title = title
        self.position = position
        self.blobId = blobId
        self.dateModified = dateModified
        self.utcDateModified = utcDateModified
        self.utcDateScheduledForErasureSince = utcDateScheduledForErasureSince
        self.contentLength = contentLength
    }
}

/// Response from `POST /api/notes/{noteId}/attachments/upload`.
struct UploadAttachmentResponse: Decodable {
    let uploaded: Bool
    let url: String?
    let message: String?
}

struct CreateAttachmentRequest: Encodable {
    let ownerId: String
    let role: String
    let mime: String
    let title: String
    let content: String
    let position: Int?
}

/// An attachment saved with a note's body in one `PUT /api/notes/:id/data` (its `attachments`), as Trilium's own
/// editors save a drawing with its picture. The server replaces the note's attachment of the same title, or makes one.
struct NoteDataAttachmentRow: Codable, Equatable, Sendable {
    let role: String
    let mime: String
    let title: String
    /// Text as stored (an SVG); the server keeps it as sent.
    let content: String
    let position: Int

    /// A handwriting note's picture, as Trilium's `getThumbnailRow` makes it (`handwriting_files.ts`).
    static func handwritingPicture(svg: String) -> NoteDataAttachmentRow {
        NoteDataAttachmentRow(
            role: "image", mime: "image/svg+xml", title: TriliumNotePicture.handwritingTitle, content: svg, position: 0
        )
    }

    /// Rows as the upload queue keeps them.
    static func encoded(_ rows: [NoteDataAttachmentRow]) -> Data? {
        rows.isEmpty ? nil : try? JSONEncoder().encode(rows)
    }

    static func decoded(_ data: Data?) -> [NoteDataAttachmentRow] {
        guard let data, let rows = try? JSONDecoder().decode([NoteDataAttachmentRow].self, from: data) else { return [] }
        return rows
    }
}

/// `GET /api/quick-search?searchString=` (`/api/quick-search/:query` before Trilium 0.107) — the web's quick search.
/// Trinote uses it for the snippet and breadcrumb Trilium builds per result. Every field is optional: older servers
/// return fewer of them.
/// `GET /api/search-note/:noteId`: what a saved search note finds right now.
struct SavedSearchResponse: Decodable, Sendable {
    let searchResultNoteIds: [String]
    let highlightedTokens: [String]?
    /// Trilium's message when the query can't be run.
    let error: String?
}

struct QuickSearchResponse: Decodable, Sendable {
    let searchResults: [QuickSearchResult]?
}

struct QuickSearchResult: Decodable, Sendable {
    /// v0.106+; older servers identify the note by the last segment of `notePath`.
    let noteId: String?
    let notePath: String?
    /// Breadcrumb of titles, `Parent / Child / Note`.
    let notePathTitle: String?
    let contentSnippet: String?
    /// Escaped text with `<b>` around matches (`<b class="…">` for fuzzy ones on v0.106) and `<br>` for line breaks.
    let highlightedContentSnippet: String?
    let attributeSnippet: String?
    let highlightedAttributeSnippet: String?

    var resolvedNoteId: String? {
        if let noteId, !noteId.isEmpty { return noteId }
        return notePath?.split(separator: "/").last.map(String.init)
    }
}

/// `PUT /api/notes/:id/board/rename-column` (Trilium v0.106+). `attribute` is the grouping name without `#`/`~`.
struct RenameBoardColumnRequest: Encodable, Sendable {
    let attribute: String
    let isRelation: Bool
    let oldValue: String
    let newValue: String
}

/// `GET /api/notes/:id/office-preview` and `GET /api/attachments/:id/office-preview` (Trilium v0.105+).
struct OfficePreviewResponse: Decodable, Sendable {
    let html: String
}

/// `POST /api/attachments/{id}/convert-to-note` (`ConvertAttachmentToNoteResponse`).
struct ConvertAttachmentToNoteResponse: Decodable, Sendable {
    let note: ConvertedNote

    struct ConvertedNote: Decodable, Sendable {
        let noteId: String
        let title: String
    }
}

/// `GET /api/ocr/attachments/{id}/text` (`TextRepresentationResponse`).
struct AttachmentOCRTextResponse: Decodable, Sendable {
    let success: Bool
    let text: String
    let hasOcr: Bool
    let message: String?

    /// Non-empty extracted text, regardless of `hasOcr`.
    var extractedText: String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    enum CodingKeys: String, CodingKey {
        case success, text, hasOcr, message, textRepresentation, ocrText
    }

    init(success: Bool, text: String, hasOcr: Bool, message: String? = nil) {
        self.success = success
        self.text = text
        self.hasOcr = hasOcr
        self.message = message
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        success = (try? c.decode(Bool.self, forKey: .success)) ?? true
        text = (try? c.decode(String.self, forKey: .text))
            ?? (try? c.decode(String.self, forKey: .textRepresentation))
            ?? (try? c.decode(String.self, forKey: .ocrText))
            ?? ""
        if let flag = try? c.decode(Bool.self, forKey: .hasOcr) {
            hasOcr = flag
        } else {
            hasOcr = !text.isEmpty
        }
        message = try? c.decode(String.self, forKey: .message)
    }
}

/// `POST /api/ocr/process-attachment/{id}` (`OCRProcessResponse`).
struct ProcessAttachmentOCRResponse: Decodable, Sendable {
    let success: Bool
    let message: String?
    let result: OCRResult?
    let minConfidence: Double?

    /// Non-empty text from `result` or a top-level `text` field.
    var extractedText: String? {
        let trimmed = result?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    struct OCRResult: Decodable, Sendable {
        let text: String?
        let confidence: Double?

        init(text: String?, confidence: Double?) {
            self.text = text
            self.confidence = confidence
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            text = (try? c.decode(String.self, forKey: .text))
                ?? (try? c.decode(String.self, forKey: .textRepresentation))
            if let value = try? c.decode(Double.self, forKey: .confidence) {
                confidence = value
            } else if let value = try? c.decode(Int.self, forKey: .confidence) {
                confidence = Double(value)
            } else {
                confidence = nil
            }
        }

        enum CodingKeys: String, CodingKey {
            case text, confidence, textRepresentation
        }
    }

    init(success: Bool, message: String? = nil, result: OCRResult? = nil, minConfidence: Double? = nil) {
        self.success = success
        self.message = message
        self.result = result
        self.minConfidence = minConfidence
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        success = (try? c.decode(Bool.self, forKey: .success)) ?? true
        message = try? c.decode(String.self, forKey: .message)
        if let value = try? c.decode(Double.self, forKey: .minConfidence) {
            minConfidence = value
        } else if let value = try? c.decode(Int.self, forKey: .minConfidence) {
            minConfidence = Double(value)
        } else {
            minConfidence = nil
        }

        if let nested = try? c.decode(OCRResult.self, forKey: .result) {
            result = nested
        } else if let text = try? c.decode(String.self, forKey: .result) {
            result = OCRResult(text: text, confidence: nil)
        } else if let text = try? c.decode(String.self, forKey: .text) {
            result = OCRResult(text: text, confidence: nil)
        } else {
            result = nil
        }
    }

    enum CodingKeys: String, CodingKey {
        case success, message, result, minConfidence, text
    }
}

// MARK: - Create Note

struct CreateNoteRequest: Encodable {
    let parentNoteId: String
    /// `nil` leaves the title to the server, which evaluates the parent's `#titleTemplate`.
    let title: String?
    let type: String
    let mime: String?
    let content: String
    let notePosition: Int?
    let prefix: String?
    let isProtected: Bool?
    let noteId: String?
    let branchId: String?
    /// When set, the server applies the template atomically: copies content/type/mime/children
    /// and adds a `~template` relation. Matches Trilium desktop's `createNote` behaviour.
    let templateNoteId: String?
    /// Saved together with the note, so nothing sees it without them.
    var attributes: [OwnedAttributeUpdate]?
}

struct CreateNoteResponse: Decodable {
    let note: NoteResponse
    let branch: BranchResponse
}

struct UpdateNoteRequest: Encodable {
    let title: String?
    let type: String?
    let mime: String?

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(title, forKey: .title)
        try container.encodeIfPresent(type, forKey: .type)
        try container.encodeIfPresent(mime, forKey: .mime)
    }

    enum CodingKeys: String, CodingKey {
        case title, type, mime
    }
}

// MARK: - Search

struct SearchResponse: Decodable {
    let results: [NoteResponse]
    let debugInfo: DebugInfo?

    struct DebugInfo: Decodable {
        let description: String?
    }
}

/// Title-only search hit (calendar “edited that day” chips, etc.).
/// `GET /api/special-notes/inbox-target`: `kind` is `inbox` / `workspaceInbox` (a `#inbox` note), `dayNote` (today's
/// journal note, which may not exist yet, so no id), or `root` / `workspaceRoot`.
struct InboxTargetResponse: Decodable, Sendable, Equatable {
    let kind: String
    let noteId: String?
    let title: String?
}

struct NoteIdTitle: Sendable, Equatable, Identifiable {
    let noteId: String
    let title: String
    let isProtected: Bool
    /// The note type (`text`, `code`, …) when the server sent it; set by `getOrCreateDayNote`.
    var type: String? = nil

    var id: String { noteId }
}

/// One row from `GET /api/edited-notes/{yyyy-MM-dd}` (desktop Edited Notes ribbon).
struct EditedNoteHit: Decodable, Sendable {
    let noteId: String
    let isDeleted: Bool
    let title: String?

    enum CodingKeys: String, CodingKey {
        case noteId, isDeleted, title
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        noteId = try c.decode(String.self, forKey: .noteId)
        isDeleted = (try? c.decode(Bool.self, forKey: .isDeleted)) ?? false
        title = try c.decodeIfPresent(String.self, forKey: .title)
    }
}

// MARK: - History

struct RecentChange: Decodable {
    let noteId: String
    let title: String
    let utcDateModified: String
}

// MARK: - Revision

struct RevisionResponse: Decodable {
    let revisionId: String
    let noteId: String
    let type: String
    let mime: String
    let isProtected: Bool
    let title: String
    let blobId: String?
    let dateLastEdited: String
    let dateCreated: String
    let utcDateLastEdited: String
    let utcDateCreated: String
    let utcDateModified: String
    let contentLength: Int
}

// MARK: - Native `/api/tree/load`

struct TreeLoadResponse: Decodable {
    let notes: [TreeLoadNoteRow]
    let branches: [TreeLoadBranchRow]
    let attributes: [TreeLoadAttributeRow]
}

/// One note merged from batched `POST /api/tree/load` plus `GET /api/notes/:id` during full-sync tree walk.
struct FullSyncTreeBatchEntry: Sendable {
    let note: NoteResponse
    let childBranches: [BranchResponse]
}

/// `GET /api/stats/subtree-size/:noteId`.
struct SubtreeSizeResponse: Decodable, Sendable, Equatable {
    /// Bytes of content (bodies, attachments and revisions) under the note.
    let subTreeSize: Int64
    let subTreeNoteCount: Int
}

/// What the offline cache holds for a note when a full-sync batch is fetched.
struct FullSyncCachedNoteState: Sendable, Equatable {
    let blobId: String?
    let title: String
    let type: String
    let mime: String
    let isProtected: Bool
    let utcDateModified: String?
}

/// Trilium's answer to `PUT /api/notes/:noteId/clone-to-note/:parentNoteId`. A refused clone (the note is already
/// under that parent, or the clone would create a cycle) comes back as `success: false` with a `message`.
struct CloneNoteResult: Decodable, Equatable, Sendable {
    let success: Bool
    let branchId: String?
    let message: String?
}

struct TreeLoadNoteRow: Decodable {
    let noteId: String
    let title: String
    let isProtected: Bool
    let type: String
    let mime: String
    let blobId: String?
    let isDeleted: Bool?
    /// `false` for a note the server won't save (Trilium 0.107+'s virtual help pages); absent otherwise.
    var isContentWritable: Bool? = nil
}

struct TreeLoadBranchRow: Decodable {
    let branchId: String
    let noteId: String
    let parentNoteId: String
    let prefix: String?
    let notePosition: Int
    let isExpanded: Bool
    /// When present, branch is soft-deleted (Trilium often omits child rows from `notes[]` but may flag the branch).
    let isDeleted: Bool?
}

struct TreeLoadAttributeRow: Decodable {
    let attributeId: String
    let noteId: String
    let type: String
    let name: String
    let value: String
    let position: Int
    let isInheritable: Bool
}

// MARK: - Native `/api/sync/*`

/// `GET /api/sync/check` — used to read the server's max entity change ID on startup / before pull.
struct SyncCheckResponse: Decodable {
    let entityHashes: [String: [String: String]]?
    let maxEntityChangeId: Int64

    enum CodingKeys: String, CodingKey {
        case entityHashes, maxEntityChangeId
    }

    init(entityHashes: [String: [String: String]]? = nil, maxEntityChangeId: Int64 = 0) {
        self.entityHashes = entityHashes
        self.maxEntityChangeId = maxEntityChangeId
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entityHashes = try c.decodeIfPresent([String: [String: String]].self, forKey: .entityHashes)
        maxEntityChangeId = FlexJSON.int64(from: c, key: .maxEntityChangeId)
    }
}

/// Normalized sync pull response used by `SyncManager`.
/// Parsed from `GET /api/sync/changed` whose items are
/// `{ entityChange: {...}, entity: {...} | null }`.
/// `@unchecked Sendable`: the entity rows come straight from `JSONSerialization` (strings, numbers, arrays and
/// dictionaries) and nothing mutates them after parsing, so handing a pull to `SyncStore` is safe.
struct SyncPullResponse: @unchecked Sendable {
    struct EntityChange: Sendable {
        let entityName: String
        let entityId: String
        let isErased: Bool
        /// The change's number in the server's history (`entity_changes.id`).
        var id: Int64? = nil
    }

    var entityChanges: [EntityChange]
    let maxEntityChangeId: Int64
    let outstandingPullCount: Int

    /// Entity rows grouped by entity type, extracted from each item's `entity` field.
    let notes: [[String: Any]]
    let branches: [[String: Any]]
    let attributes: [[String: Any]]
    let blobs: [[String: Any]]
    /// Synced `options` rows (`name`, `value`); Trinote keeps the protected-notes password options from them.
    var options: [[String: Any]] = []
    /// `note_reordering` rows: parent note id → `{ branchId: notePosition }` for all of its children.
    /// The server sends these when it re-sorts children (`#sorted`), which rewrites positions without branch rows.
    var noteReorderings: [String: [String: Int]] = [:]

    /// This pull without the changes numbered `id` or earlier (already applied); changes without a number stay.
    func droppingChanges(through id: Int64) -> SyncPullResponse {
        var copy = self
        copy.entityChanges = entityChanges.filter { ($0.id ?? .max) > id }
        return copy
    }

    /// Parses the `GET /api/sync/changed` response format:
    /// ```
    /// { entityChanges: [{ entityChange: {…}, entity: {…} }],
    ///   lastEntityChangeId, outstandingPullCount }
    /// ```
    /// Trilium sync 42's notification tables. Trinote reads notifications through `/api/notifications` and doesn't
    /// keep these rows (it never pushes, so their content hashes don't matter to it); they only tell it the list
    /// changed.
    static let notificationEntityNames: Set<String> = [
        "notifications", "notification_marks", "notification_private_texts", "notification_channel_records",
    ]

    /// The batch has rows of the notification tables.
    var touchesNotifications: Bool {
        entityChanges.contains { Self.notificationEntityNames.contains($0.entityName) }
    }

    /// Changes that can touch the note cache (everything but the notification tables).
    var cacheChangeCount: Int {
        entityChanges.reduce(0) { $0 + (Self.notificationEntityNames.contains($1.entityName) ? 0 : 1) }
    }

    static func parseFromChanged(jsonData: Data) throws -> SyncPullResponse {
        let top = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any]
        guard let top else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "sync/changed: not a JSON object"))
        }

        let maxId = FlexJSON.int64(top["lastEntityChangeId"]) ?? 0
        let outstanding = FlexJSON.int(top["outstandingPullCount"]) ?? 0

        let rawList = top["entityChanges"] as? [[String: Any]] ?? []
        var changes: [EntityChange] = []
        var notes: [[String: Any]] = []
        var branches: [[String: Any]] = []
        var attributes: [[String: Any]] = []
        var blobs: [[String: Any]] = []
        var options: [[String: Any]] = []
        var noteReorderings: [String: [String: Int]] = [:]
        changes.reserveCapacity(rawList.count)

        for item in rawList {
            guard let ec = item["entityChange"] as? [String: Any],
                  let name = ec["entityName"] as? String,
                  let eid = FlexJSON.string(ec["entityId"])
            else { continue }

            let erased = FlexJSON.bool(ec["isErased"])
            changes.append(EntityChange(entityName: name, entityId: eid, isErased: erased, id: FlexJSON.int64(ec["id"])))

            // Group entity data by type (nil / NSNull for erased entities).
            if !erased, let entity = item["entity"] as? [String: Any] {
                switch name {
                case "notes":       notes.append(entity)
                case "branches":    branches.append(entity)
                case "attributes":  attributes.append(entity)
                case "blobs":       blobs.append(entity)
                case "options":     options.append(entity)
                case "note_reordering":
                    noteReorderings[eid] = entity.compactMapValues { FlexJSON.int($0) }
                default: break
                }
            }
        }

        var response = SyncPullResponse(
            entityChanges: changes,
            maxEntityChangeId: maxId,
            outstandingPullCount: outstanding,
            notes: notes,
            branches: branches,
            attributes: attributes,
            blobs: blobs,
            noteReorderings: noteReorderings
        )
        response.options = options
        return response
    }
}

// MARK: - Flexible JSON helpers

enum FlexJSON {
    static func string(_ any: Any?) -> String? {
        switch any {
        case let s as String where !s.isEmpty: return s
        case let n as NSNumber: return n.stringValue
        case let i as Int: return String(i)
        case let i as Int64: return String(i)
        default: return nil
        }
    }

    static func bool(_ any: Any?) -> Bool {
        switch any {
        case let b as Bool: return b
        case let n as NSNumber: return n.intValue != 0
        case let i as Int: return i != 0
        default: return false
        }
    }

    static func int(_ any: Any?) -> Int? {
        switch any {
        case let i as Int: return i
        case let n as NSNumber: return n.intValue
        case let s as String: return Int(s)
        default: return nil
        }
    }

    static func int64(_ any: Any?) -> Int64? {
        switch any {
        case let i as Int64: return i
        case let i as Int: return Int64(i)
        case let n as NSNumber: return n.int64Value
        case let s as String: return Int64(s)
        default: return nil
        }
    }

    static func int64<K: CodingKey>(from c: KeyedDecodingContainer<K>, key: K) -> Int64 {
        guard c.contains(key) else { return 0 }
        if let v = try? c.decode(Int64.self, forKey: key) { return v }
        if let v = try? c.decode(Int.self, forKey: key) { return Int64(v) }
        if let s = try? c.decode(String.self, forKey: key), let v = Int64(s) { return v }
        return 0
    }

    /// Sync / loose JSON dictionaries may use `[String]` or mixed `[Any]`.
    static func stringArray(_ any: Any?) -> [String]? {
        if let a = any as? [String] { return a }
        if let a = any as? [Any] { return a.compactMap { $0 as? String } }
        return nil
    }
}

// MARK: - Link targets (Trilium v0.108+)

/// A place inside a note that a link can point at, as `GET /api/notes/:noteId/references` lists it (Trilium's
/// `ReferenceTarget`): a heading or an anchor of a text or Markdown note.
struct NoteReferenceTarget: Decodable, Equatable, Sendable {
    /// `heading` or `anchor`.
    let kind: String
    /// Plain text, never HTML.
    let title: String
    /// For a heading, its depth: 2 for an `<h2>`.
    let level: Int?
    /// The link parameters that point at it, such as `["block": "eaJkN47U8kI4"]`. Without them the target needs a
    /// reference first (`POST /api/notes/:noteId/references`).
    let params: [String: String]?
}

/// The answer of `GET /api/notes/:noteId/references`.
struct NoteReferencesResponse: Decodable, Equatable, Sendable {
    /// In the order the lists show them, the targets of each kind together.
    let targets: [NoteReferenceTarget]
    /// The blob the targets were read from; sent back when a reference is made, so a note that changed since is refused.
    let blobId: String?
}

// MARK: - File tables of contents (Trilium v0.108+)

/// A heading of a file note's table of contents, as `GET /api/notes/:noteId/toc` lists it (Trilium's
/// `TocOutlineHeading`). A PDF's heading also has the `page` it is on.
struct FileTocHeading: Decodable, Equatable, Sendable {
    let id: String
    let title: String
    /// 1 for the top level.
    let level: Int
    /// PDFs only: the page the heading is on, counted from 1.
    let page: Int?
    /// The link parameters that point at the heading (`["heading": id]`, plus `page` for a PDF). Absent for a heading
    /// no link can reach, such as an EPUB entry that doesn't show in the preview.
    let params: [String: String]?
}

/// The answer of `GET /api/notes/:noteId/toc` and of `POST /api/notes/:noteId/toc/build` (Trilium's
/// `CachedTocResponse`). `status` is `ready` (a table of contents of the file as it is), `stale` (of an earlier
/// version), `missing` (none read yet), `unreadable`, `unavailable` or `none` (not a file with one).
struct FileTocResponse: Decodable, Equatable, Sendable {
    let status: String
    let blobId: String?
    let headings: [FileTocHeading]?

    var isReady: Bool { status == "ready" }
    /// The server can read one but hasn't, or has only an older one: `POST …/toc/build` makes it.
    var needsBuilding: Bool { status == "missing" || status == "stale" }
}


/// Trilium v0.108's answer to annotating a PDF by hand: the handwriting note, and whether it was made just now.
struct AnnotatePDFResponse: Decodable, Equatable, Sendable {
    let noteId: String
    let created: Bool

    enum CodingKeys: String, CodingKey { case noteId, created }

    init(noteId: String, created: Bool) {
        self.noteId = noteId
        self.created = created
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        noteId = try container.decode(String.self, forKey: .noteId)
        created = try container.decodeIfPresent(Bool.self, forKey: .created) ?? false
    }
}
