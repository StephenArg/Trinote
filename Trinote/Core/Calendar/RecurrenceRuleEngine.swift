import Foundation
import JavaScriptCore

/// Reads the rules `ReminderRepeat` doesn't cover ("the last Friday of the month", rule sets) with rrule.js, the library
/// Trilium uses, in a JavaScript context made for the first such rule. All times are local minutes.
final class RecurrenceRuleEngine: @unchecked Sendable {
    private let lock = NSLock()
    private var context: JSContext?
    private var hasFailed = false

    /// Of one event in one visible range.
    private static let limit = 1000

    private static let script = """
    var sets = {};
    function setOf(text) {
        return sets[text] || (sets[text] = rrule.rrulestr(text, { forceset: true }));
    }
    function canRead(text) {
        try { setOf(text); return true; } catch (e) { return false; }
    }
    function between(text, from, to, limit) {
        var found = [];
        setOf(text).between(new Date(from * 60000), new Date(to * 60000 - 1), true, function (date, index) {
            found.push(Math.floor(date.getTime() / 60000));
            return found.length < limit;
        });
        return found;
    }
    """

    /// False for a text that is no rule, and for one that repeats every minute or second: stepping through the years
    /// of such a rule takes too long.
    func canRead(_ text: String) -> Bool {
        guard text.range(of: #"FREQ=(SECONDLY|MINUTELY)"#, options: [.regularExpression, .caseInsensitive]) == nil,
              text.range(of: #"(^|\n)(RRULE:|FREQ=|RDATE)"#, options: [.regularExpression, .caseInsensitive]) != nil
        else { return false }
        return lock.withLock { call("canRead", [text])?.toBool() ?? false }
    }

    func occurrences(of text: String, from lower: Int, to upper: Int) -> [Int] {
        guard lower < upper else { return [] }
        return lock.withLock { call("between", [text, lower, upper, Self.limit])?.toArray() as? [NSNumber] ?? [] }.map(\.intValue)
    }

    private func call(_ function: String, _ arguments: [Any]) -> JSValue? {
        guard let context = loadedContext() else { return nil }
        context.exception = nil
        let value = context.objectForKeyedSubscript(function)?.call(withArguments: arguments)
        return context.exception == nil ? value : nil
    }

    private func loadedContext() -> JSContext? {
        if let context { return context }
        guard !hasFailed else { return nil }
        guard let url = Bundle.main.url(forResource: "rrule.min", withExtension: "js", subdirectory: "vendor"),
              let library = try? String(contentsOf: url, encoding: .utf8), let made = JSContext()
        else {
            hasFailed = true
            return nil
        }
        made.evaluateScript(library)
        made.evaluateScript(Self.script)
        guard made.exception == nil, made.objectForKeyedSubscript("rrule")?.isObject == true else {
            hasFailed = true
            return nil
        }
        context = made
        return made
    }
}
