import SwiftUI
import UniformTypeIdentifiers
import UIKit
import ImageIO

struct ContentView: View {
    @EnvironmentObject private var store: FeedStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var selection = "För dig"
    @State private var searchText = ""

    private let tabs = ["För dig", "Upptäck", "Sparat", "Källor"]

    private var visibleArticles: [NewsArticle] {
        let base = selection == "Sparat" ? store.savedArticles : store.articles
        guard !searchText.isEmpty else { return base }
        return base.filter { store.matchesSearch($0, query: searchText) }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                if selection == "Upptäck" {
                    DiscoverView()
                } else if selection == "Källor" {
                    SourcesView()
                } else {
                    articleList
                }
            }
            .background(Color(red: 0.97, green: 0.97, blue: 0.95))
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: NewsArticle.self) { article in
                ArticleReaderView(article: article)
            }
        }
        .task {
            // Keep the XCTest host isolated from live RSS/network activity.
            guard ProcessInfo.processInfo.environment["NEWSI_DISABLE_STARTUP_REFRESH"] != "1" else { return }
            await store.refresh()
        }
        .onChange(of: scenePhase) { _, phase in
            guard ProcessInfo.processInfo.environment["NEWSI_DISABLE_STARTUP_REFRESH"] != "1",
                  phase == .active,
                  !store.isRefreshing else { return }
            Task { await store.refreshIfStale() }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text("newsi")
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .tracking(-1.2)
                    .foregroundStyle(Color(red: 0.16, green: 0.31, blue: 0.49))
                Spacer()
                Button {
                    Task { await store.refresh() }
                } label: {
                    if store.isRefreshing {
                        ProgressView().tint(.secondary).padding(10)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(10)
                            .background(.white, in: Circle())
                    }
                }
                .disabled(store.isRefreshing)
                .accessibilityLabel("Uppdatera nyheter")
            }
            HStack(spacing: 8) {
                ForEach(tabs, id: \.self) { tab in
                    Button { selection = tab } label: {
                        Text(tab)
                            .font(.system(size: 14, weight: selection == tab ? .semibold : .medium))
                            .foregroundStyle(selection == tab ? .white : Color.primary.opacity(0.68))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(selection == tab ? Color(red: 0.20, green: 0.38, blue: 0.57) : .white, in: Capsule())
                    }
                }
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 14)
        .background(Color(red: 0.97, green: 0.97, blue: 0.95))
    }

    private var articleList: some View {
        let articles = visibleArticles
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(selection == "Sparat" ? "Läs senare" : "Senaste nytt")
                        .font(.system(size: 23, weight: .bold, design: .rounded))
                    Spacer()
                    Text("\(articles.count) artiklar")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 8)
                ForEach(articles) { article in
                    ArticleCard(article: article)
                }
                if articles.isEmpty {
                    Group {
                        if !searchText.isEmpty {
                            ContentUnavailableView.search(text: searchText)
                        } else {
                            ContentUnavailableView(
                                selection == "Sparat" ? "Inget sparat ännu" : "Ditt flöde är tomt",
                                systemImage: "newspaper",
                                description: Text("Lägg till nyhetskällor eller uppdatera flödet för att komma igång.")
                            )
                        }
                    }
                    .padding(.top, 50)
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 30)
        }
        .refreshable { await store.refresh() }
        .searchable(text: $searchText, prompt: "Sök artiklar")
    }
}


private enum ArticleImageCache {
    static let images: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.countLimit = 120
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()
}

private struct CachedArticleImage: View {
    let url: URL
    let height: CGFloat
    let cornerRadius: CGFloat

    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Rectangle()
                    .fill(Color.gray.opacity(0.10))
                    .overlay {
                        Image(systemName: "newspaper")
                            .foregroundStyle(.tertiary)
                    }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        .task(id: url) {
            await loadImage()
        }
        .accessibilityHidden(true)
    }

    private nonisolated static func decodeThumbnail(_ data: Data) -> (UIImage, Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 900
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return (UIImage(cgImage: thumbnail), thumbnail.bytesPerRow * thumbnail.height)
    }

    @MainActor
    private func loadImage() async {
        if let cached = ArticleImageCache.images.object(forKey: url as NSURL) {
            image = cached
            return
        }

        // A reused LazyVStack cell must not keep showing the previous article's image.
        image = nil
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.cachePolicy = .returnCacheDataElseLoad

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard !Task.isCancelled,
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else { return }

            let decodedResult = await Task.detached(priority: .utility) {
                Self.decodeThumbnail(data)
            }.value
            guard !Task.isCancelled, let (decoded, memoryCost) = decodedResult else { return }
            ArticleImageCache.images.setObject(decoded, forKey: url as NSURL, cost: memoryCost)
            image = decoded
        } catch {
            // Keep the neutral placeholder; a later appearance can retry.
        }
    }
}

private struct ArticleCard: View {
    @EnvironmentObject private var store: FeedStore
    let article: NewsArticle

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            NavigationLink(value: article) {
                VStack(alignment: .leading, spacing: 11) {
                    if let imageURL = article.imageURL {
                        CachedArticleImage(url: imageURL, height: 180, cornerRadius: 13)
                    }
                    HStack(spacing: 7) {
                        Text(article.source.uppercased())
                            .font(.system(size: 10, weight: .bold))
                            .tracking(0.8)
                            .foregroundStyle(Color(red: 0.20, green: 0.40, blue: 0.61))
                        if article.publishedAt != .distantPast {
                            Text("·")
                            Text(article.publishedAt, style: .relative)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if article.isRead {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    Text(article.title)
                        .font(.system(size: 19, weight: .bold, design: .serif))
                        .foregroundStyle(Color.primary.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)
                    if !article.plainSummary.isEmpty {
                        Text(article.plainSummary)
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            HStack {
                NavigationLink(value: article) {
                    Label("Öppna artikel", systemImage: "arrow.up.right")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                Spacer()
                Button { store.toggleSaved(article) } label: {
                    Label(article.isSaved ? "Sparad" : "Spara", systemImage: article.isSaved ? "bookmark.fill" : "bookmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(red: 0.20, green: 0.38, blue: 0.57))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(15)
        .background(.white, in: RoundedRectangle(cornerRadius: 18))
        .overlay(alignment: .leading) {
            if !article.isRead {
                Capsule().fill(Color(red: 0.30, green: 0.53, blue: 0.73))
                    .frame(width: 3).padding(.vertical, 15)
            }
        }
    }
}

private struct ArticleReaderView: View {
    @EnvironmentObject private var store: FeedStore
    @Environment(\.openURL) private var openURL
    let article: NewsArticle

    private var currentArticle: NewsArticle {
        store.articles.first(where: { $0.id == article.id }) ?? article
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let imageURL = currentArticle.imageURL {
                    CachedArticleImage(url: imageURL, height: 230, cornerRadius: 18)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text(currentArticle.source.uppercased())
                        .font(.system(size: 11, weight: .bold))
                        .tracking(1)
                        .foregroundStyle(Color(red: 0.20, green: 0.40, blue: 0.61))
                    Text(currentArticle.title)
                        .font(.system(size: 29, weight: .bold, design: .serif))
                        .fixedSize(horizontal: false, vertical: true)
                    if currentArticle.publishedAt != .distantPast {
                        Text(currentArticle.publishedAt.formatted(date: .long, time: .shortened))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }
                if !currentArticle.plainSummary.isEmpty {
                    Text(currentArticle.plainSummary)
                        .font(.system(size: 18))
                        .lineSpacing(6)
                        .foregroundStyle(Color.primary.opacity(0.85))
                        .textSelection(.enabled)
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text("Fortsätt läsa")
                        .font(.headline)
                    Text("Det här är sammanfattningen som nyhetskällan tillhandahåller. Öppna originalartikeln för hela texten.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button {
                        openURL(currentArticle.link)
                    } label: {
                        Label("Läs hos \(currentArticle.source)", systemImage: "safari")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(Color(red: 0.20, green: 0.38, blue: 0.57), in: RoundedRectangle(cornerRadius: 13))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.white, in: RoundedRectangle(cornerRadius: 16))
            }
            .padding(18)
        }
        .background(Color(red: 0.97, green: 0.97, blue: 0.95))
        .navigationTitle("Artikel")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    if currentArticle.isRead {
                        store.markUnread(currentArticle)
                    } else {
                        store.markRead(currentArticle)
                    }
                } label: {
                    Image(systemName: currentArticle.isRead ? "envelope.badge" : "envelope.open")
                }
                .accessibilityLabel(currentArticle.isRead ? "Markera som oläst" : "Markera som läst")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    store.toggleSaved(currentArticle)
                } label: {
                    Image(systemName: currentArticle.isSaved ? "bookmark.fill" : "bookmark")
                }
                .accessibilityLabel(currentArticle.isSaved ? "Ta bort sparad artikel" : "Spara artikel")
            }
        }
        .onAppear { store.markRead(currentArticle) }
    }
}

private struct DiscoverView: View {
    @EnvironmentObject private var store: FeedStore

    private let recommendations: [RecommendedFeed] = [
        RecommendedFeed(name: "BBC News – World", category: "Världen", detail: "Internationella nyheter från BBC", url: "https://feeds.bbci.co.uk/news/world/rss.xml", symbol: "globe.europe.africa"),
        RecommendedFeed(name: "9to5Mac", category: "Apple", detail: "Nyheter, rykten och guider om Apple", url: "https://9to5mac.com/feed/", symbol: "apple.logo"),
        RecommendedFeed(name: "Ars Technica", category: "Teknik", detail: "Teknik, vetenskap och digital kultur", url: "https://feeds.arstechnica.com/arstechnica/index", symbol: "desktopcomputer"),
        RecommendedFeed(name: "Engadget", category: "Teknik", detail: "Konsumentteknik och produktnyheter", url: "https://www.engadget.com/rss.xml", symbol: "desktopcomputer")
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Upptäck")
                    .font(.system(size: 25, weight: .bold, design: .rounded))
                Text("Lägg till redaktioner direkt i ditt nyhetsflöde.")
                    .foregroundStyle(.secondary)
                ForEach(recommendations) { source in
                    RecommendedFeedRow(source: source)
                }
            }
            .padding(20)
        }
    }
}

private struct RecommendedFeed: Identifiable {
    let name: String
    let category: String
    let detail: String
    let url: String
    let symbol: String
    var id: String { url }
}

private struct RecommendedFeedRow: View {
    @EnvironmentObject private var store: FeedStore
    let source: RecommendedFeed

    private var isAdded: Bool {
        store.hasFeed(urlString: source.url)
    }

    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: source.symbol)
                .font(.system(size: 21))
                .foregroundStyle(Color(red: 0.20, green: 0.38, blue: 0.57))
                .frame(width: 48, height: 48)
                .background(Color(red: 0.91, green: 0.94, blue: 0.96), in: RoundedRectangle(cornerRadius: 13))
            VStack(alignment: .leading, spacing: 3) {
                Text(source.name).font(.system(size: 16, weight: .semibold))
                Text(source.detail).font(.system(size: 12)).foregroundStyle(.secondary)
                Text(source.category.uppercased())
                    .font(.system(size: 9, weight: .bold))
                    .tracking(0.7)
                    .foregroundStyle(Color(red: 0.20, green: 0.40, blue: 0.61))
                    .padding(.top, 2)
            }
            Spacer(minLength: 4)
            Button(action: addSource) {
                Image(systemName: isAdded ? "checkmark" : "plus")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(isAdded ? Color.secondary : Color.white)
                    .frame(width: 34, height: 34)
                    .background(isAdded ? Color.gray.opacity(0.12) : Color(red: 0.20, green: 0.38, blue: 0.57), in: Circle())
            }
            .disabled(isAdded)
            .accessibilityLabel(isAdded ? "Redan tillagd" : "Lägg till \(source.name)")
        }
        .padding(13)
        .background(.white, in: RoundedRectangle(cornerRadius: 16))
    }

    private func addSource() {
        guard !store.hasFeed(urlString: source.url) else { return }
        store.addFeed(title: source.name, urlString: source.url, category: source.category)
        Task { await store.refresh() }
    }
}

private struct SourcesView: View {
    @EnvironmentObject private var store: FeedStore
    @State private var showAdd = false
    @State private var showImport = false
    @State private var showImportResult = false
    @State private var importMessage = ""

    private var feedCategories: [String] {
        Array(Set(store.feeds.map(\.category))).sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
    }

    private static func readImportedFile(from url: URL) throws -> Data {
        var coordinationError: NSError?
        var readResult: Result<Data, Error>?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { coordinatedURL in
            readResult = Result { try Data(contentsOf: coordinatedURL) }
        }
        if let coordinationError { throw coordinationError }
        guard let readResult else {
            throw NSError(domain: "Newsi.OPMLImport", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Filen kunde inte läsas från Filer."
            ])
        }
        return try readResult.get()
    }

    var body: some View {
        List {
            ForEach(feedCategories, id: \.self) { category in
                Section(category) {
                    ForEach(store.feeds.filter { $0.category == category }.sorted {
                        $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
                    }) { feed in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(feed.title).font(.body.weight(.medium))
                                Text(feed.url.host ?? feed.url.absoluteString)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Toggle("Aktiv", isOn: Binding(get: { feed.isEnabled }, set: { value in
                                store.setFeed(feed, enabled: value)
                            }))
                            .labelsHidden()
                        }
                    }
                }
            }
            Section("Flytta prenumerationer") {
                Button { showImport = true } label: {
                    Label("Importera OPML från Reeder", systemImage: "square.and.arrow.down")
                }
                Text("Importera alla RSS-flöden från en OPML-export. Mappar och kategorier följer med där de finns i filen.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button { showAdd = true } label: {
                Label("Lägg till RSS-källa", systemImage: "plus")
            }
        }
        .scrollContentBackground(.hidden)
        .sheet(isPresented: $showAdd) { AddFeedView() }
        .fileImporter(
            isPresented: $showImport,
            // OPML files are often exposed by Files/iCloud Drive as a dynamic UTI
            // that does not conform to public.xml. Allow file selection here and
            // validate the actual document with OPMLParser after reading it.
            allowedContentTypes: [.item]
        ) { result in
            do {
                let url = try result.get()
                let hasAccess = url.startAccessingSecurityScopedResource()
                defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
                let data = try Self.readImportedFile(from: url)
                let summary = try store.importOPML(data: data)
                importMessage = "Importerade: \(summary.imported)\nRedan fanns: \(summary.duplicates)\nKunde inte läsas: \(summary.invalid)"
                if summary.imported > 0 {
                    Task { await store.refresh() }
                }
            } catch {
                importMessage = "Importen misslyckades: \(error.localizedDescription)"
            }
            showImportResult = true
        }
        .alert("OPML-import", isPresented: $showImportResult) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(importMessage)
        }
    }
}

private struct AddFeedView: View {
    @EnvironmentObject private var store: FeedStore
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var url = ""
    @State private var category = "Nyheter"

    private var canAddFeed: Bool {
        let cleanedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: cleanedURL),
              let scheme = components.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = components.host,
              !host.isEmpty else { return false }
        return !store.hasFeed(urlString: cleanedURL)
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Namn på källa", text: $title)
                TextField("RSS-adress", text: $url)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Picker("Kategori", selection: $category) {
                    ForEach(["Nyheter", "Teknik", "Apple", "Vetenskap", "Övrigt"], id: \.self) { Text($0) }
                }
            }
            .navigationTitle("Ny RSS-källa")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Avbryt") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lägg till") {
                        let cleanedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
                        store.addFeed(title: title, urlString: cleanedURL, category: category)
                        dismiss()
                        Task { await store.refresh() }
                    }
                    .disabled(!canAddFeed)
                }
            }
        }
    }
}
