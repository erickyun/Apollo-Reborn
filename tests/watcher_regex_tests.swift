import Foundation

private struct Criteria { let titleKeywords: String? }
private struct Watcher { let criteria: Criteria }
private final class Composer: NSObject {
    let subredditWatcher: Watcher
    init(_ keyword: String?) { subredditWatcher = Watcher(criteria: Criteria(titleKeywords: keyword)) }
}

@main
struct WatcherRegexTests {
    static func main() throws {
        let patterns = [
            #"(?i)(?=.*\bTeaser\b)(?=.*\b(Official|Season)\b).*"#,
            #"(?i)\b(Teaser\b.*\b(Official|Season)|(Official|Season)\b.*\bTeaser)\b"#
        ]
        let matches = ["Official Teaser", "Official Teaser Trailer", "Season Teaser", "Season 2 Teaser",
                       "Season 3 Official Teaser", "Official Anime Teaser", "Teaser for Season 2"]
        let misses = ["Official Trailer", "Season 2 Announcement", "New Teaser", "Season 3 Key Visual"]
        for pattern in patterns {
            let input = "  ReGeX:" + pattern + "\n"
            let parsed = ApolloWatcherRegex.pattern(input)
            precondition(parsed == pattern)
            precondition(ApolloWatcherRegex.validationMessage(input) == "")
            let regex = try NSRegularExpression(pattern: parsed!)
            for title in matches + misses {
                let range = NSRange(title.startIndex..., in: title)
                precondition((regex.firstMatch(in: title, range: range) != nil) == matches.contains(title), title)
            }
        }
        precondition(ApolloWatcherRegex.pattern(#" ReGeX: (One, Two)\+ABC  "#) == #" (One, Two)\+ABC"#)
        let exact = "regex:" + String(repeating: "😀", count: 506)
        for valid in [exact, #"regex: (One, Two)\+ABC"#, "regex:\u{0301}"] {
            precondition(ApolloWatcherRegex.validationMessage(valid) == "")
            precondition(ApolloWatcherRegex.saveError(Composer(valid)) == nil)
        }
        for invalid in ["regex:", " REGEX:   ", "regex:(", exact + "a"] {
            precondition(ApolloWatcherRegex.validationMessage(invalid)?.hasPrefix("Invalid regex:") == true)
            precondition(ApolloWatcherRegex.saveError(Composer(invalid))?.hasPrefix("Invalid regex:") == true)
        }
        for legacy in ["Official Teaser", "Official Teaser, Season Teaser", "word regex:a", "regex"] {
            precondition(ApolloWatcherRegex.validationMessage(legacy) == nil)
        }
        precondition(ApolloWatcherRegex.saveError(Composer(nil)) == nil)
        print("watcher_regex_tests: 22 title matches/nonmatches and editor validation checks passed")
    }
}
