import Foundation
import SwiftUI

struct NewsArticle: Identifiable, Codable, Hashable {
    let id: String
    let title: String
    let summary: String
    let link: URL
    let source: String
    var sourceFeedID: UUID? = nil
    let publishedAt: Date
    /// When Newsi first discovered this article; nil on older cached records.
    var firstSeenAt: Date? = nil
    let imageURL: URL?
    var isRead: Bool = false
    var isSaved: Bool = false

    var attributedSummary: AttributedString {
        let options: [NSAttributedString.DocumentReadingOptionKey: Any] = [
            .documentType: NSAttributedString.DocumentType.html,
            .characterEncoding: String.Encoding.utf8.rawValue
        ]

        func parseHTML(_ html: String) -> NSAttributedString? {
            guard let data = html.data(using: .utf8) else { return nil }
            return try? NSAttributedString(data: data, options: options, documentAttributes: nil)
        }

        func preserveBlockSpacing(_ html: String) -> String {
            html.replacingOccurrences(
                of: "(?i)</(p|div|section|article|li|h[1-6])\\s*>",
                with: "\\n\\n",
                options: .regularExpression
            )
            .replacingOccurrences(
                of: "(?i)<br\\s*/?>",
                with: "\\n",
                options: .regularExpression
            )
        }

        // Some feeds publish HTML as escaped text (&lt;p&gt;...); decode that
        // outer layer first, then parse the resulting markup as actual HTML.
        let spacedSummary = preserveBlockSpacing(summary)
        let firstPass = parseHTML("<html><body>\\(spacedSummary)</body></html>")
        let decoded = firstPass?.string ?? summary
        let spacedDecoded = preserveBlockSpacing(decoded)
        let parsed = decoded.contains("<") ? parseHTML("<html><body>\\(spacedDecoded)</body></html>") : firstPass
        let source = parsed ?? firstPass
        if let source {
            return AttributedString(source)
        }
        return AttributedString(summary)
    }

    var readerPlainSummary: String {
        NewsiReaderText.removingDuplicateHeadline(from: plainSummary, title: title)
    }

    var plainSummary: String {
        // Use distinct markers so HTML block boundaries survive tag removal and
        // entity decoding without depending on the HTML importer to retain newlines.
        let paragraphMarker = "\\u{E000}"
        let lineBreakMarker = "\\u{E001}"
        let withBoundaries = summary
            .replacingOccurrences(
                of: "(?i)</(p|div|section|article|li|h[1-6])\\\\s*>",
                with: paragraphMarker,
                options: .regularExpression
            )
            .replacingOccurrences(
                of: "(?i)<br\\\\s*/?>",
                with: lineBreakMarker,
                options: .regularExpression
            )
        let withoutTags = withBoundaries.replacingOccurrences(
            of: "<[^>]+>",
            with: "",
            options: .regularExpression
        )
        let decoded: String
        if let data = ("<html><body>\\(withoutTags)</body></html>").data(using: .utf8),
           let value = try? NSAttributedString(
             data: data,
             options: [
                 .documentType: NSAttributedString.DocumentType.html,
                 .characterEncoding: String.Encoding.utf8.rawValue
             ],
             documentAttributes: nil
           ) {
            decoded = value.string
        } else {
            decoded = withoutTags
        }
        return decoded
            .replacingOccurrences(of: paragraphMarker, with: "\\n\\n")
            .replacingOccurrences(of: lineBreakMarker, with: "\\n")
            .replacingOccurrences(of: "\\u{00a0}", with: " ")
            .replacingOccurrences(of: "[ \\\\t]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\n[ \\\\t]+", with: "\\n", options: .regularExpression)
            .replacingOccurrences(of: "\\n{3,}", with: "\\n\\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}


/// Removes a feed's repeated headline from its body text while preserving
/// the remaining paragraph order and spacing.
enum NewsiReaderText {
    static func removingDuplicateHeadline(from text: String, title: String) -> String {
        func normalized(_ value: String) -> String {
            value.lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let headline = normalized(title)
        guard !headline.isEmpty else { return text }

        return text
            .components(separatedBy: .newlines)
            .filter { normalized($0) != headline }
            .joined(separator: "\\n")
            .replacingOccurrences(of: "\\n{3,}", with: "\\n\\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Computes the number of newly discovered articles remaining from the
/// current scroll anchor toward the end of a newest-first timeline.
enum NewsiUnreadCounter {
    static func count(
        articles: [NewsArticle],
        positionID: String?,
        fallbackPositionID: String?,
        since visitDate: Date?
    ) -> Int {
        guard let visitDate, !articles.isEmpty else { return 0 }

        // SwiftUI can briefly publish a nil or stale scroll ID during layout
        // changes. Keep the last valid visible anchor so the counter does not
        // flash or jump while the list settles. Never assume index zero when
        // neither anchor exists; that would show a false initial count.
        guard let positionIndex = positionID
            .flatMap({ id in articles.firstIndex(where: { $0.id == id }) })
            ?? fallbackPositionID.flatMap({ id in articles.firstIndex(where: { $0.id == id }) })
        else { return 0 }

        // The timeline is displayed newest-first. As the reader scrolls
        // downward, the anchor moves toward older articles and the remaining
        // count must decrease just like Reeder's live counter. Include the
        // current anchor; it leaves the count when the reader passes it.
        // Only firstSeenAt proves discovery during this visit interval.
        return articles.suffix(from: positionIndex).reduce(into: 0) { count, article in
            if let firstSeenAt = article.firstSeenAt, firstSeenAt > visitDate {
                count += 1
            }
        }
    }
}

struct OPMLImportResult {
    let imported: Int
    let duplicates: Int
    let invalid: Int
}

struct NewsFeed: Identifiable, Codable, Hashable {
    let id: UUID
    var title: String
    var url: URL
    var category: String
    var isEnabled: Bool = true

    init(id: UUID = UUID(), title: String, url: URL, category: String, isEnabled: Bool = true) {
        self.id = id
        self.title = title
        self.url = url
        self.category = category
        self.isEnabled = isEnabled
    }
}
