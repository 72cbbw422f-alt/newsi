import XCTest
@testable import Newsi

final class FeedParserTests: XCTestCase {
    private let feedURL = URL(string: "https://example.com/feed.xml")!

    func testAtomEnclosureIsNotUsedAsArticleLink() {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
          <entry>
            <title>Atom story</title>
            <link rel="enclosure" href="https://example.com/audio.mp3" type="audio/mpeg"/>
            <link rel="alternate" href="https://example.com/story"/>
            <updated>2026-12-11T10:00:00Z</updated>
            <summary>Story summary</summary>
          </entry>
        </feed>
        """

        let articles = RSSParser.parse(data: Data(xml.utf8), source: "Example", feedURL: feedURL)

        XCTAssertEqual(articles?.count, 1)
        XCTAssertEqual(articles?.first?.link.absoluteString, "https://example.com/story")
        XCTAssertEqual(articles?.first?.title, "Atom story")
    }

    func testRSSNestedDescriptionRetainsReadableText() {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <rss version="2.0">
          <channel>
            <item>
              <title>Nested story</title>
              <link>https://example.com/nested</link>
              <description><![CDATA[<p>First paragraph</p><div>Second paragraph</div>]]></description>
            </item>
          </channel>
        </rss>
        """

        let articles = RSSParser.parse(data: Data(xml.utf8), source: "Example", feedURL: feedURL)

        XCTAssertEqual(articles?.count, 1)
        XCTAssertTrue(articles?.first?.plainSummary.contains("First paragraph") == true)
        XCTAssertTrue(articles?.first?.plainSummary.contains("Second paragraph") == true)
    }

    func testOPMLPreservesNestedFolderCategories() throws {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <opml version="2.0">
          <body>
            <outline text="Technology">
              <outline title="Apple">
                <outline text="Mac news" xmlUrl="https://example.com/mac.xml"/>
              </outline>
            </outline>
          </body>
        </opml>
        """

        let result = try OPMLParser.parse(data: Data(xml.utf8))

        XCTAssertEqual(result.feeds.count, 1)
        XCTAssertEqual(result.feeds.first?.title, "Mac news")
        XCTAssertEqual(result.feeds.first?.category, "Technology / Apple")
        XCTAssertEqual(result.invalid, 0)
    }

    func testOPMLCountsEmptyFeedAddressAsInvalid() throws {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <opml version="2.0">
          <body>
            <outline text="Broken feed" xmlUrl=""/>
          </body>
        </opml>
        """

        let result = try OPMLParser.parse(data: Data(xml.utf8))

        XCTAssertTrue(result.feeds.isEmpty)
        XCTAssertEqual(result.invalid, 1)
    }

    func testAudioEnclosureIsNotUsedAsArticleImage() {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <rss version="2.0">
          <channel>
            <item>
              <title>Podcast item</title>
              <link>https://example.com/podcast-story</link>
              <enclosure url="https://example.com/audio.mp3" type="audio/mpeg"/>
            </item>
          </channel>
        </rss>
        """

        let articles = RSSParser.parse(data: Data(xml.utf8), source: "Example", feedURL: feedURL)

        XCTAssertEqual(articles?.count, 1)
        XCTAssertNil(articles?.first?.imageURL)
    }

    func testImageEnclosureIsUsedAsArticleImage() {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <rss version="2.0" xmlns:media="http://search.yahoo.com/mrss/">
          <channel>
            <item>
              <title>Photo story</title>
              <link>https://example.com/photo-story</link>
              <media:content url="https://example.com/photo.jpg" type="image/jpeg"/>
            </item>
          </channel>
        </rss>
        """

        let articles = RSSParser.parse(data: Data(xml.utf8), source: "Example", feedURL: feedURL)

        XCTAssertEqual(articles?.count, 1)
        XCTAssertEqual(articles?.first?.imageURL?.absoluteString, "https://example.com/photo.jpg")
    }

    func testSameGuidFromDifferentFeedsGetsSeparateArticleIDs() {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <rss version="2.0">
          <channel>
            <item>
              <title>Shared story</title>
              <guid>story-123</guid>
              <link>https://example.com/shared-story</link>
            </item>
          </channel>
        </rss>
        """

        let firstFeed = RSSParser.parse(data: Data(xml.utf8), source: "First", feedURL: feedURL)
        let secondFeedURL = URL(string: "https://another.example/feed.xml")!
        let secondFeed = RSSParser.parse(data: Data(xml.utf8), source: "Second", feedURL: secondFeedURL)

        XCTAssertEqual(firstFeed?.count, 1)
        XCTAssertEqual(secondFeed?.count, 1)
        XCTAssertNotEqual(firstFeed?.first?.id, secondFeed?.first?.id)
        XCTAssertTrue(firstFeed?.first?.id.contains("story-123") == true)
        XCTAssertTrue(secondFeed?.first?.id.contains("story-123") == true)
    }

}
