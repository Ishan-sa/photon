import Foundation

/// Edit ▸ Search…: Compose's commands and tools by their words, the likeliest first.
public enum CommandSearch {
    public static func find(_ query: String, limit: Int = 40) -> [PSCommand] {
        let words = plain(query).split(separator: " ").map(String.init)
        guard !words.isEmpty else { return [] }
        let whole = words.joined(separator: " ")
        var seen: Set<String> = []
        return PSCommandTable.all.enumerated().compactMap { i, c -> (Int, Int, PSCommand)? in
            let title = plain(c.title), place = plain(c.path.joined(separator: " ")) + " " + title
            let parts = place.split(separator: " ")
            guard words.allSatisfy({ w in parts.contains { $0.hasPrefix(w) } || (w.count > 2 && place.contains(w)) }) else { return nil }
            let rank = title == whole ? 0 : title.hasPrefix(whole) ? 1 : (" " + title).contains(" " + whole) ? 2 : words.allSatisfy(title.contains) ? 3 : 4
            return (rank, i, c)
        }
        .sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
        .filter { seen.insert($0.place).inserted }                 // Fill has two keys
        .prefix(limit).map { $0 }
    }

    private static func plain(_ s: String) -> String {
        String(s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).map { $0.isLetter || $0.isNumber ? $0 : " " })
            .split(separator: " ").joined(separator: " ")
    }
}
