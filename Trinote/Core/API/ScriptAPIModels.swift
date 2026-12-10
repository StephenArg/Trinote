import Foundation

/// `POST /api/script/exec`: what Trilium's frontend `api.runOnBackend` sends.
struct ScriptExecRequest: Encodable, Equatable, Sendable {
    var script: String
    var params: [JSONValue]
    var startNoteId: String
    var currentNoteId: String
    var originEntityName: String?
    var originEntityId: String?
    var transactional: Bool
}

/// `POST /api/script/bundle/:noteId`: a frontend script with its child-note modules, as one script that expects
/// Trilium's `apiContext` (`modules`, `require`, `apis`).
struct ScriptBundle: Codable, Equatable, Sendable {
    let script: String
    let html: String?
    let noteId: String
    let allNoteIds: [String]
}

/// The route segment of a journal note above a day (`GET /api/special-notes/<kind>/:value`).
enum CalendarNoteKind: String, Sendable {
    case weekFirstDay = "week-first-day"
    case week = "weeks"
    case month = "months"
    case quarter = "quarters"
    case year = "years"
}

/// One statement's result from `POST /api/sql/execute/:noteId`.
enum SQLConsoleResult: Equatable, Sendable {
    /// A `select` / `with`: its rows, with the columns in the order SQLite gave them.
    case rows(columns: [String], rows: [[JSONValue]])
    /// Any other statement: what SQLite reported (`{changes, lastInsertRowid}`).
    case statement(JSONValue)

    /// Reads Trilium's answer, `{success, results}` or `{success: false, error}`, keeping column order: row objects
    /// are read member by member, since a decoded dictionary has none.
    static func parse(_ data: Data) throws -> [SQLConsoleResult] {
        let text = String(decoding: data, as: UTF8.self)
        guard let members = InkJSONScanner.members(ofObject: text) else {
            throw APIError.decodingFailed("SQL console answer is not a JSON object")
        }
        func member(_ key: String) -> String? {
            members.first { $0.key == key }?.value
        }
        if member("success")?.trimmingCharacters(in: .whitespaces) == "false" {
            let error = member("error").flatMap(decode)?.stringValue
            throw APIError.rejected(error ?? String(localized: "The SQL failed.", comment: "Run sheet: SQL console failed without a message"))
        }
        guard let results = member("results"), let statements = InkJSONScanner.elements(ofArray: results) else {
            return []
        }
        return statements.map { statement in
            guard let rows = InkJSONScanner.elements(ofArray: statement) else {
                return .statement(decode(statement) ?? .null)
            }
            var columns: [String] = []
            var table: [[String: JSONValue]] = []
            for row in rows {
                guard let cells = InkJSONScanner.members(ofObject: row) else { continue }
                var values: [String: JSONValue] = [:]
                for cell in cells {
                    if !columns.contains(cell.key) { columns.append(cell.key) }
                    values[cell.key] = decode(cell.value) ?? .null
                }
                table.append(values)
            }
            return .rows(columns: columns, rows: table.map { row in columns.map { row[$0] ?? .null } })
        }
    }

    private static func decode(_ raw: String) -> JSONValue? {
        try? JSONDecoder().decode(JSONValue.self, from: Data(raw.utf8))
    }
}
