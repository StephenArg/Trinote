import Foundation
import SwiftUI
import WebKit

// MARK: - Web views still loading

extension UIView {
    /// True while a web view in this view or below it is still loading its page (its height and drawing aren't known
    /// yet).
    var containsLoadingWebView: Bool {
        if let webView = self as? WKWebView { return webView.isLoading }
        return subviews.contains(where: \.containsLoadingWebView)
    }
}

// MARK: - Deferred system share sheet (SwiftUI `.sheet` + `UIActivityViewController`)

/// Avoids a black share UI when the activity controller is shown in a SwiftUI sheet too soon after another control (e.g. UIKit context menu) or before the window scene is ready on cold launch.
enum TrinoteDeferredSystemShareSheet {
    private static let lock = NSLock()
    private static var didUseLongProcessLaunchDelay = false

    static func consumeLongDelayIfNeeded() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if didUseLongProcessLaunchDelay { return false }
        didUseLongProcessLaunchDelay = true
        return true
    }

    /// Schedules `present` on the main actor after leaving the current run loop and applying a short (or first-launch longer) delay.
    static func schedulePresentation(_ present: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async {
            Task { @MainActor in
                if consumeLongDelayIfNeeded() {
                    try? await Task.sleep(for: .milliseconds(320))
                } else {
                    await Task.yield()
                    await Task.yield()
                    try? await Task.sleep(for: .milliseconds(100))
                }
                present()
            }
        }
    }
}

// MARK: - Notification Names

extension Notification.Name {
    /// Posted when a note is deleted so the tree and other views can refresh.
    static let noteDeleted = Notification.Name("NoteDeleted")
    /// Posted when a ghost note is detected (content blob missing on server).
    /// `userInfo["noteId"]` contains the note ID.
    static let ghostNoteDetected = Notification.Name("GhostNoteDetected")
    /// Posted after a note’s public sharing is toggled from note details so the tree can refetch and show share badges.
    /// `userInfo["noteId"]` contains the note ID.
    /// `userInfo["reloadTreeFromServer"]` as `Bool` — reload the tree from the server (e.g. after re-including cached notebooks).
    static let trinoteTreeShouldRefresh = Notification.Name("TrinoteTreeShouldRefresh")
    /// Posted after something other than the note's editor changed its content on the server (a Shortcut adding to
    /// the journal). `userInfo["noteId"]` is the note id; an open editor that isn't editing reloads it.
    static let trinoteNoteContentChangedOutside = Notification.Name("TrinoteNoteContentChangedOutside")
    /// Posted after the journal captures kept on the device changed (one added, added to the journal, or deleted).
    static let trinoteJournalCapturesChanged = Notification.Name("TrinoteJournalCapturesChanged")
    static let trinoteTreeReloadFromServerUserInfoKey = "reloadTreeFromServer"
    /// Posted after a sync wrote protected notes. `userInfo["noteIds"]` is `[String]`, `userInfo["profileId"]` the server.
    static let trinoteProtectedNotesSynced = Notification.Name("TrinoteProtectedNotesSynced")
    /// A sync pull changed the server's to-do task states (`userInfo["profileId"]`).
    static let trinoteTaskStatesChanged = Notification.Name("TrinoteTaskStatesChanged")
    /// The icon packs ready to draw changed (`IconPackStore`): icons resolved earlier are resolved again.
    static let trinoteIconPacksChanged = Notification.Name("TrinoteIconPacksChanged")
    /// A sync pull touched an icon pack (`IconPackSyncSignal`), so the packs are read again; userInfo: `profileId`.
    static let trinoteIconPacksTouched = Notification.Name("TrinoteIconPacksTouched")
    /// A pull couldn't use the server's sync routes (Trilium sync 42+); userInfo: `profileId`, `refusal`
    /// (`SyncLoginRefusal`).
    static let trinoteSyncLoginRefused = Notification.Name("TrinoteSyncLoginRefused")
    /// A pull brought rows of Trilium's notification tables (sync 42+); userInfo: `profileId`.
    static let trinoteNotificationsChanged = Notification.Name("TrinoteNotificationsChanged")
    /// A pull changed a reminder label or deleted a note (`ReminderSyncSignal`); userInfo: `profileId`.
    static let trinoteRemindersChanged = Notification.Name("TrinoteRemindersChanged")
    /// Posted when an offline-created note receives a server id after sync. `userInfo["from"]` / `["to"]` are note ids.
    static let trinoteOfflineNoteIdReplaced = Notification.Name("TrinoteOfflineNoteIdReplaced")
    /// The body upload queue changed: a flush ran, or the server refused a body (`PendingBodyUploadRefusal`).
    static let trinotePendingBodyUploadsChanged = Notification.Name("TrinotePendingBodyUploadsChanged")
    /// Posted after Settings changed the Add Note tab's default place or the pinned note, so the tab bar reloads them.
    static let trinoteTabNotePreferencesChanged = Notification.Name("TrinoteTabNotePreferencesChanged")
    /// Posted when the user taps the Notes tab while it is already selected, so the notes tree pops back to itself.
    static let trinoteNotesTabReselected = Notification.Name("TrinoteNotesTabReselected")
    /// Posted when the open-note tab strip is updated (add/remove / prune) so visible bars can reload.
    static let openNoteTabsChanged = Notification.Name("TrinoteOpenNoteTabsChanged")
    /// Posted on the main thread when a favorite was removed because its note was deleted (by sync, on another device).
    static let favoritesChanged = Notification.Name("TrinoteFavoritesChanged")
    /// Posted on the main thread when a recent was removed because its note was deleted (by sync, on another device).
    static let recentsChanged = Notification.Name("TrinoteRecentsChanged")
    /// Posted when the selected open-tab row id changes for a profile. `userInfo["serverProfileId"]` is the `ServerProfile.id`.
    static let trinoteLastActiveOpenTabIdChanged = Notification.Name("TrinoteLastActiveOpenTabIdChanged")
    /// Posted on the main thread **before** `AppState.activeProfile` changes to another instance so tab stacks can pop note destinations (avoids showing the wrong server’s note id against the new profile).
    static let trinoteWillSwitchServerProfile = Notification.Name("TrinoteWillSwitchServerProfile")
    /// Posted after Settings appearance (light/dark/device) is applied and `MermaidRenderer` has reloaded,
    /// so read-only mermaid SVGs can re-render with the new theme without an app restart.
    static let trinoteAppearanceModeDidChange = Notification.Name("TrinoteAppearanceModeDidChange")
}

extension WKWebView {
    /// Aligns `prefers-color-scheme` with Settings → Appearance so mermaid (and other) CSS/JS themes update.
    func applyTrinoteAppearanceMode() {
        switch AppearanceMode.stored {
        case .device: overrideUserInterfaceStyle = .unspecified
        case .light: overrideUserInterfaceStyle = .light
        case .dark: overrideUserInterfaceStyle = .dark
        }
    }
}

/// Thread-safe tracker for "ghost notes" — notes the server still lists in its
/// tree but that should stay hidden (client delete before sync catches up,
/// sync deletion, missing blob / 500, etc.).
/// IDs are **persisted per `serverProfileId`** in `UserDefaults` so they survive
/// app restarts. After a **full tree walk**, entries for notes no longer on the
/// server are pruned via `retainOnlyNotesStillOnServer`.
final class GhostNoteTracker: @unchecked Sendable {
    static let shared = GhostNoteTracker()

    private let lock = NSLock()
    /// In-memory cache per profile (lazy-filled from disk).
    private var memory: [String: Set<String>] = [:]

    private static func storageKey(serverProfileId: String) -> String {
        "Trinote.GhostNoteIds." + serverProfileId
    }

    private static func readDisk(_ serverProfileId: String) -> Set<String> {
        let arr = UserDefaults.standard.stringArray(forKey: storageKey(serverProfileId: serverProfileId)) ?? []
        return Set(arr)
    }

    private static func writeDisk(_ serverProfileId: String, _ ids: Set<String>) {
        let key = storageKey(serverProfileId: serverProfileId)
        if ids.isEmpty {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set(Array(ids).sorted(), forKey: key)
        }
    }

    private func workingSet(for serverProfileId: String) -> Set<String> {
        if let m = memory[serverProfileId] { return m }
        let d = Self.readDisk(serverProfileId)
        memory[serverProfileId] = d
        return d
    }

    func add(_ noteId: String, serverProfileId: String) {
        lock.lock()
        var s = workingSet(for: serverProfileId)
        s.insert(noteId)
        memory[serverProfileId] = s
        Self.writeDisk(serverProfileId, s)
        lock.unlock()
    }

    func remove(_ noteId: String, serverProfileId: String) {
        lock.lock()
        var s = workingSet(for: serverProfileId)
        guard s.remove(noteId) != nil else {
            lock.unlock()
            return
        }
        memory[serverProfileId] = s
        Self.writeDisk(serverProfileId, s)
        lock.unlock()
    }

    func contains(_ noteId: String, serverProfileId: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return workingSet(for: serverProfileId).contains(noteId)
    }

    func all(serverProfileId: String) -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return workingSet(for: serverProfileId)
    }

    /// After a full sync tree walk, drop ghost IDs that no longer exist on the
    /// server (cleanup). Keeps entries for notes still on the server but hidden
    /// (client delete pending replication, blob missing, etc.).
    func retainOnlyNotesStillOnServer(_ noteIdsOnServer: Set<String>, serverProfileId: String) {
        lock.lock()
        var s = workingSet(for: serverProfileId)
        s = s.intersection(noteIdsOnServer)
        memory[serverProfileId] = s
        Self.writeDisk(serverProfileId, s)
        lock.unlock()
    }

    /// Clears persisted + in-memory ghosts for this profile (debug / sign-out).
    func clear(serverProfileId: String) {
        lock.lock()
        memory.removeValue(forKey: serverProfileId)
        Self.writeDisk(serverProfileId, [])
        lock.unlock()
    }
}

// MARK: - String

extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }

    func truncated(to length: Int, trailing: String = "…") -> String {
        if count <= length { return self }
        return String(prefix(length)) + trailing
    }
}

// MARK: - Date Formatting (cached formatters)

private let _isoFormatterWithFractional: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
}()

private let _isoFormatterPlain: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f
}()

private let _triliumLocalFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSZ"
    f.locale = Locale(identifier: "en_US_POSIX")
    return f
}()

private let _triliumLocalFormatterShort: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = .current
    return f
}()

private let _relativeFormatter: RelativeDateTimeFormatter = {
    let f = RelativeDateTimeFormatter()
    f.unitsStyle = .abbreviated
    return f
}()

extension String {
    /// Parse Trilium's date format (UTC ISO-8601 or local "yyyy-MM-dd HH:mm:ss") to Date
    func triliumDate() -> Date? {
        if let d = _isoFormatterWithFractional.date(from: self) { return d }
        if let d = _isoFormatterPlain.date(from: self) { return d }
        if let d = _triliumLocalFormatter.date(from: self) { return d }
        if let d = _triliumLocalFormatterShort.date(from: self) { return d }
        return nil
    }
}

extension Date {
    var relativeDisplay: String {
        _relativeFormatter.localizedString(for: self, relativeTo: .now)
    }

    var shortDisplay: String {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f.string(from: self)
    }
}

// MARK: - View

extension View {
    @ViewBuilder
    func `if`<Content: View>(_ condition: Bool, transform: (Self) -> Content) -> some View {
        if condition {
            transform(self)
        } else {
            self
        }
    }
}

// MARK: - Data

extension Data {
    /// Sniff the image MIME type from the first few bytes; falls back to `image/png`.
    func detectImageMIME() -> String {
        if let mime = sniffedRasterImageMIME { return mime }
        if isSVG { return "image/svg+xml" }
        return "image/png"
    }

    /// Use before emitting `<img src="data:…">`. `detectImageMIME()` falls back to `image/png`, which would
    /// produce a broken image for JSON, plain text, or other non-image note bodies (e.g. mis-typed notes).
    var isPlausibleInlineImagePayload: Bool {
        if isEmpty { return false }
        return isSVG || sniffedRasterImageMIME != nil
    }

    /// An AVIF image sequence (animated AVIF). Re-encoding one as a still would drop the animation.
    var isAVIFSequence: Bool {
        isoBMFFBrands?.contains("avis") ?? false
    }

    /// MIME for a raster format recognized by its magic bytes; nil for anything else (SVG and text included).
    private var sniffedRasterImageMIME: String? {
        guard count >= 2 else { return nil }
        var header = [UInt8](repeating: 0, count: Swift.min(12, count))
        copyBytes(to: &header, count: header.count)

        if header[0] == 0xFF && header[1] == 0xD8 { return "image/jpeg" }
        if header.count >= 8 && header[0...3] == [0x89, 0x50, 0x4E, 0x47] { return "image/png" }
        if header.count >= 4 && header[0...3] == [0x47, 0x49, 0x46, 0x38] { return "image/gif" }
        if header.count >= 12 && header[0...3] == [0x52, 0x49, 0x46, 0x46] && header[8...11] == [0x57, 0x45, 0x42, 0x50] { return "image/webp" }
        // ICO: Trilium keeps a site's favicon as an `.ico` attachment for link previews.
        if header.count >= 6 && header[0...3] == [0x00, 0x00, 0x01, 0x00] && header[4...5] != [0x00, 0x00] { return "image/x-icon" }

        guard let brands = isoBMFFBrands else { return nil }
        if brands.contains("avif") || brands.contains("avis") { return "image/avif" }
        if brands.contains("heic") || brands.contains("heix") { return "image/heic" }
        if brands.contains("mif1") { return "image/heif" }
        return nil
    }

    /// AVIF and HEIC/HEIF open with an ISO base media `ftyp` box whose major and compatible brands name
    /// the image codec. MP4 and MOV open with the same box, so callers only act on image brands.
    private var isoBMFFBrands: [String]? {
        let bytes = [UInt8](prefix(64))
        guard bytes.count >= 16, bytes[4...7] == [0x66, 0x74, 0x79, 0x70] else { return nil }  // "ftyp"
        let boxSize = bytes[0...3].reduce(0) { $0 << 8 | Int($1) }
        // A size of 0 means the box runs to the end of the file.
        let end = boxSize == 0 ? bytes.count : Swift.min(boxSize, bytes.count)
        guard end >= 16 else { return nil }
        // Brands start at 8 (major) and 16 onward (compatible); 12..<16 is the minor version.
        return stride(from: 8, to: end - 3, by: 4)
            .filter { $0 != 12 }
            .map { String(decoding: bytes[$0..<$0 + 4], as: UTF8.self) }
    }

    /// Checks whether the data looks like an SVG: text starting with `<svg`, or with an XML declaration, comment or
    /// `<!DOCTYPE svg` followed by `<svg` (common in site favicons).
    var isSVG: Bool {
        guard let raw = String(data: prefix(512), encoding: .utf8) else { return false }
        let str = raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
        if str.hasPrefix("<svg") { return true }
        let preamble = str.hasPrefix("<?xml") || str.hasPrefix("<!--") || str.lowercased().hasPrefix("<!doctype svg")
        return preamble && str.contains("<svg")
    }
}

// MARK: - Offline local note ids

extension String {
    /// True for placeholder ids assigned by `createOfflineChildNote` before server sync (`ol_*`).
    var isOfflineLocalNoteId: Bool { hasPrefix("ol_") }
}

// MARK: - Note creation title

enum NoteCreationTitle {
    /// Uses `raw` when non-blank after trimming; otherwise `Note dd-MM-yyyy HH:mm:ss` at `date`.
    static func resolved(from raw: String, at date: Date = Date()) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return defaultTitle(at: date)
    }

    static func defaultTitle(at date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "dd-MM-yyyy HH:mm:ss"
        return String(localized: "Note \(formatter.string(from: date))", comment: "Title of a new note without one: the date and time")
    }
}

// MARK: - Task Debounce

extension Task where Success == Never, Failure == Never {
    static func sleep(milliseconds: Int) async throws {
        try await Task.sleep(nanoseconds: UInt64(milliseconds) * 1_000_000)
    }
}

// MARK: - Array

extension Array {
    /// Consecutive slices of at most `size` elements (the last may be shorter).
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0, !isEmpty else { return isEmpty ? [] : [self] }
        return stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
