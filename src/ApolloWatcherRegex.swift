import Foundation

#if canImport(ObjectiveC)
@objc(ApolloWatcherRegex) @objcMembers
#endif
final class ApolloWatcherRegex: NSObject {
    static func pattern(_ keyword: String) -> String? {
        // Go strings.TrimSpace uses the Unicode White_Space property. Slice
        // scalars so a combining mark immediately after the colon survives.
        var scalars = keyword.unicodeScalars[...]
        while scalars.first?.properties.isWhitespace == true { scalars.removeFirst() }
        while scalars.last?.properties.isWhitespace == true { scalars.removeLast() }
        guard String(scalars.prefix(6)).lowercased() == "regex:" else { return nil }
        return String(scalars.dropFirst(6))
    }

    // nil delegates to Apollo, an empty string accepts the regex, and a message
    // rejects it. Count Unicode scalars to match Go's rune limit (prefix included).
    static func validationMessage(_ keyword: String) -> String? {
        guard let pattern = pattern(keyword) else { return nil }
        guard !pattern.isEmpty else { return "Invalid regex: enter a pattern after regex:." }
        guard pattern.unicodeScalars.count + 6 <= 512 else {
            return "Invalid regex: the keyword, including regex:, can contain at most 512 characters."
        }
        do {
            _ = try NSRegularExpression(pattern: pattern)
            return ""
        } catch {
            return "Invalid regex: " + error.localizedDescription
        }
    }

    // Both save actions share this Swift model. Reflection reads its optional
    // String without depending on Watcher's private struct layout.
    static func saveError(_ composer: NSObject) -> String? {
        guard let keyword = Mirror(reflecting: composer)
            .descendant("subredditWatcher", "criteria", "titleKeywords") as? String,
              let message = validationMessage(keyword), !message.isEmpty else { return nil }
        return message
    }
}
