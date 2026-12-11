import Foundation
import SwiftUI

struct NewsArticle: Identifiable, Codable, Hashable {
    let id: String
    let title: String
    let summary: String
    let link: URL
    let source: String
    let publishedAt: Date
    let imageURL: URL?
    var isRead: Bool = false
    var isSaved: Bool = false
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

@MainActor
final class FeedStore: ObservableObject {
    @Published private(set) var articles: [NewsArticle] = []
    @Published var feeds: [NewsFeed] = []
    @Published var isRefreshing = false
    @Published var lastUpdated: Date?

    private let defaults = UserDefaults.standard
    private let feedsKey = "newsi.feeds.v1"
    private let articlesKey = "newsi.articles.v1"

    init() {
        load()
        if feeds.isEmpty {
            feeds = [
                NewsFeed(title: "SVT Nyheter", url: URL(string: "https://www.svt.se/nyheter/rss.xml")!, category: "Nyheter"),
                NewsFeed(title: "The Verge", url: URL(string: "https://www.theverge.com/rss/index.xml")!, category: "Teknik"),
                NewsFeed(title: "MacRumors", url: URL(string: "https://feeds.macrumors.com/MacRumors-All")!, category: "Apple")
            ]
            saveFeeds()
        }
    }

    var savedArticles: [NewsArticle] { articles.filter(\.isSaved) }
    var unreadArticles: [NewsArticle] { articles.filter { !$0.isRead } }

    func markRead(_ article: NewsArticle) {
        update(article) { $0.isRead = true }
    }

    func toggleSaved(_ article: NewsArticle) {
        update(article) { $0.isSaved.toggle() }
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        for feed in feeds where feed.isEnabled {
            do {
                var request = URLRequest(url: feed.url)
                request.timeoutInterval = 20
                request.setValue("Newsi/1.0", forHTTPHeaderField: "User-Agent")
                let (data, response) = try await URLSession.shared.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { continue }
                merge(RSSParser.parse(data: data, source: feed.title, feedURL: feed.url))
            } catch {
                // A failed source must not block the remaining feeds.
                continue
            }
        }

        lastUpdated = Date()
        saveArticles()
    }

    func addFeed(title: String, urlString: String, category: String) {
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              feeds.allSatisfy({ $0.url != url }) else { return }
        feeds.append(NewsFeed(title: title.isEmpty ? (url.host ?? "Nyhetskälla") : title, url: url, category: category))
        saveFeeds()
    }

    func setFeed(_ feed: NewsFeed, enabled: Bool) {
        guard let index = feeds.firstIndex(where: { $0.id == feed.id }) else { return }
        feeds[index].isEnabled = enabled
        saveFeeds()
    }

    private func update(_ article: NewsArticle, change: (inout NewsArticle) -> Void) {
        guard let index = articles.firstIndex(where: { $0.id == article.id }) else { return }
        change(&articles[index])
        saveArticles()
    }

    private func merge(_ incoming: [NewsArticle]) {
        var existing = Dictionary(uniqueKeysWithValues: articles.map { ($0.id, $0) })
        for item in incoming {
            if let old = existing[item.id] {
                existing[item.id] = NewsArticle(
                    id: old.id,
                    title: item.title,
                    summary: item.summary,
                    link: item.link,
                    source: item.source,
                    publishedAt: item.publishedAt,
                    imageURL: item.imageURL ?? old.imageURL,
                    isRead: old.isRead,
                    isSaved: old.isSaved
                )
            } else {
                existing[item.id] = item
            }
        }
        articles = existing.values.sorted { $0.publishedAt > $1.publishedAt }
    }

    private func load() {
        if let data = defaults.data(forKey: feedsKey),
           let decoded = try? JSONDecoder().decode([NewsFeed].self, from: data) { feeds = decoded }
        if let data = defaults.data(forKey: articlesKey),
           let decoded = try? JSONDecoder().decode([NewsArticle].self, from: data) {
            articles = decoded.sorted { $0.publishedAt > $1.publishedAt }
        }
    }

    private func saveFeeds() {
        if let data = try? JSONEncoder().encode(feeds) { defaults.set(data, forKey: feedsKey) }
    }

    private func saveArticles() {
        if let data = try? JSONEncoder().encode(articles) { defaults.set(data, forKey: articlesKey) }
    }
}

private final class RSSParser: NSObject, XMLParserDelegate {
    private var items: [NewsArticle] = []
    private var current: [String: String] = [:]
    private var currentElement = ""
    private var insideItem = false
    private var source = ""
    private var feedURL: URL?

    static func parse(data: Data, source: String, feedURL: URL) -> [NewsArticle] {
        let delegate = RSSParser()
        delegate.source = source
        delegate.feedURL = feedURL
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        parser.parse()
        return delegate.items
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        currentElement = elementName.lowercased()
        if currentElement == "item" || currentElement == "entry" {
            insideItem = true
            current = [:]
        }
        if insideItem && ["media:content", "media:thumbnail", "enclosure"].contains(currentElement) {
            current["image"] = attributeDict["url"]
        }
        if insideItem && currentElement == "link", let href = attributeDict["href"] {
            current["link"] = href
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard insideItem else { return }
        current[currentElement, default: ""] += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        guard insideItem, let value = String(data: CDATABlock, encoding: .utf8) else { return }
        current[currentElement, default: ""] += value
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let name = elementName.lowercased()
        guard name == "item" || name == "entry" else { return }
        insideItem = false

        let title = current["title"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawLink = current["link"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !title.isEmpty, let link = URL(string: rawLink, relativeTo: feedURL)?.absoluteURL else {
            current = [:]
            return
        }

        let dateText = current["pubdate"] ?? current["published"] ?? current["updated"] ?? ""
        let date = ISO8601DateFormatter().date(from: dateText)
            ?? Self.rssDateFormatter.date(from: dateText)
            ?? Date()
        let summary = current["description"] ?? current["summary"] ?? current["content:encoded"] ?? ""
        let image = current["image"].flatMap(URL.init(string:))
        let stableID = current["guid"] ?? current["id"] ?? link.absoluteString
        items.append(NewsArticle(
            id: stableID.trimmingCharacters(in: .whitespacesAndNewlines),
            title: title,
            summary: summary,
            link: link,
            source: source,
            publishedAt: date,
            imageURL: image
        ))
        current = [:]
    }

    private static let rssDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return formatter
    }()
}
