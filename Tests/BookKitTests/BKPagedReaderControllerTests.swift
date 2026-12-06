//
//  BKPagedReaderControllerTests.swift
//  BookKit
//
//  Created by Liam Smith-Gales on 11/11/26.
//

// Drives UIKit views; the macOS reader is covered by BKMacReaderTests.
#if os(iOS)

import Foundation
import Testing
import UIKit
import WebKit
import BookKitCore
@testable import BookKitRendering

/// Drives the paged reader with real web views in a window: page turns across chapters,
/// neighbour preloading, the page-count cache and web view reuse.
extension WebKitBackedTests {

@MainActor
@Suite("BKPagedReaderController")
struct BKPagedReaderControllerTests {

    static let appearance = BKReaderAppearance(theme: .original, isDark: false)

    private final class ReaderContext: BKChapterReaderContextProtocol {
        let currentBook: BKEpubBook
        var bookId: String { "test-book" }
        init(book: BKEpubBook) { currentBook = book }
        func consumeInitialJump(for spineIndex: Int, chapterURL: URL) -> BKChapterJump? { nil }
        func showNote(highlight: BKHighlight) {}
        func save(highlight: BKHighlight) async {}
        func deleteHighlight(uuid: String) async {}
        func highlights(for chapterId: String) async -> [BKHighlight] { [] }
    }

    /// Chapter 1 is long enough for several pages; chapter 2 fits on one.
    private func makeBook(shortChapters: Int = 1) throws -> BKEpubBook {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let text = root.appendingPathComponent("OEBPS/Text", isDirectory: true)
        try FileManager.default.createDirectory(at: text, withIntermediateDirectories: true)

        let paragraph = "<p>\(String(repeating: "Call me Ishmael. Some years ago, never mind how long precisely. ", count: 12))</p>"
        let bodies = [String(repeating: paragraph, count: 20) + "<p id=\"deep\">Deep target paragraph.</p>" + String(repeating: paragraph, count: 5),
                     ] + Array(repeating: "<p>Short chapter.</p>", count: shortChapters)
        var manifest: [BKManifestItem] = []
        var spine: [BKSpineItem] = []
        for (index, body) in bodies.enumerated() {
            let href = "Text/c\(index).xhtml"
            try "<html><head></head><body>\(body)</body></html>"
                .write(to: root.appendingPathComponent("OEBPS/\(href)"), atomically: true, encoding: .utf8)
            manifest.append(BKManifestItem(id: "c\(index)", href: href, mediaType: "application/xhtml+xml"))
            spine.append(BKSpineItem(idref: "c\(index)", linear: true))
        }
        return BKEpubBook(packagePath: "OEBPS/content.opf",
                          metadata: BKOPFMetadata(),
                          manifest: manifest,
                          spine: spine,
                          toc: [],
                          resourcesRoot: root)
    }

    /// Two fixed-layout pages (600 × 800, from their viewport) and a reflowable chapter between.
    private func makeFixedLayoutBook() throws -> BKEpubBook {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let text = root.appendingPathComponent("OEBPS/Text", isDirectory: true)
        try FileManager.default.createDirectory(at: text, withIntermediateDirectories: true)
        let page = { (label: String) in
            """
            <html><head><meta name="viewport" content="width=600, height=800"/></head>
            <body style="margin:0"><div id="panel" style="position:absolute; left:0; top:0; width:600px; height:800px; background:#c33">\(label)</div></body></html>
            """
        }
        let bodies = [page("One"), "<html><head></head><body><p>Reflowable.</p></body></html>", page("Two")]
        var manifest: [BKManifestItem] = []
        var spine: [BKSpineItem] = []
        for (index, body) in bodies.enumerated() {
            let href = "Text/p\(index).xhtml"
            try body.write(to: root.appendingPathComponent("OEBPS/\(href)"), atomically: true, encoding: .utf8)
            manifest.append(BKManifestItem(id: "p\(index)", href: href, mediaType: "application/xhtml+xml"))
            spine.append(BKSpineItem(idref: "p\(index)", linear: true,
                                     properties: index == 1 ? "rendition:layout-reflowable" : nil))
        }
        var metadata = BKOPFMetadata()
        metadata.renditionLayout = "pre-paginated"
        return BKEpubBook(packagePath: "OEBPS/content.opf", metadata: metadata, manifest: manifest,
                          spine: spine, toc: [], resourcesRoot: root)
    }

    @Test func fixedLayoutPagesAreOnePageScaledToFit() async throws {
        let book = try makeFixedLayoutBook()
        #expect(book.isFixedLayout(spineIndex: 0))
        #expect(!book.isFixedLayout(spineIndex: 1), "the itemref overrides the book")
        let (controller, window) = makeController(book: book)
        defer { window.isHidden = true }
        let page = try #require(controller.currentPage)
        try await waitUntil { page.isLoaded }
        #expect(page.pageCount == 1)
        let webView = try #require(webView(of: page))
        let raw = try #require(try await webView.evaluateJavaScript("""
        (function () {
            const r = document.getElementById('panel').getBoundingClientRect();
            return JSON.stringify([r.left, r.top, r.width, r.height, window.innerWidth, window.innerHeight]);
        })()
        """) as? String)
        let box = try JSONDecoder().decode([Double].self, from: Data(raw.utf8))
        let (left, top, width, height, viewWidth, viewHeight) = (box[0], box[1], box[2], box[3], box[4], box[5])
        // The whole page shows, as large as fits, keeping its 3:4 shape, centered.
        #expect(abs(width / height - 0.75) < 0.01)
        // The web view runs one column gap past the text area on the right, which isn't page.
        let pageWidth = viewWidth - BKReaderChrome.columnGap
        #expect(abs(width - pageWidth) < 1 || abs(height - viewHeight) < 1)
        #expect(width <= pageWidth + 1 && height <= viewHeight + 1)
        #expect(abs(left - (pageWidth - width) / 2) < 1 && abs(top - (viewHeight - height) / 2) < 1)
    }

    @Test func fixedLayoutPageSizeComesFromItsViewport() {
        #expect(BKChapterHTMLBuilder.fixedLayoutSize(in: #"<meta name="viewport" content="width=1200, height=1800"/>"#) == (1200, 1800))
        #expect(BKChapterHTMLBuilder.fixedLayoutSize(in: #"<meta content="width=800,height=600" name="viewport">"#) == (800, 600))
        #expect(BKChapterHTMLBuilder.fixedLayoutSize(in: #"<svg viewBox="0 0 1000 1500">"#) == (1000, 1500))
        #expect(BKChapterHTMLBuilder.fixedLayoutSize(in: "<p>none</p>") == (0, 0))
    }

    private func makeController(book: BKEpubBook,
                                spineIndex: Int = 0,
                                lineFocus: Bool = false) -> (BKPagedReaderController, UIWindow) {
        let preferences = BKUserPreferencesMock()
        preferences.lineFocus = lineFocus
        let controller = BKPagedReaderController(book: book,
                                                 spineIndex: spineIndex,
                                                 coords: nil,
                                                 configId: "test",
                                                 appearance: Self.appearance,
                                                 userPreferences: preferences,
                                                 readerContext: ReaderContext(book: book)) { _, _ in }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.layoutIfNeeded()
        return (controller, window)
    }

    /// Polls until `condition` holds (web view loads are asynchronous).
    private func waitUntil(timeout: TimeInterval = 10, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { throw WaitTimeout() }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }
    private struct WaitTimeout: Error {}

    private func page(after page: BKPageWebViewController, in controller: BKPagedReaderController) -> BKPageWebViewController? {
        guard let pvc = controller.pageViewController else { return nil }
        return controller.pageViewController(pvc, viewControllerAfter: page) as? BKPageWebViewController
    }

    private func page(before page: BKPageWebViewController, in controller: BKPagedReaderController) -> BKPageWebViewController? {
        guard let pvc = controller.pageViewController else { return nil }
        return controller.pageViewController(pvc, viewControllerBefore: page) as? BKPageWebViewController
    }

    /// Shows `page` as if a page turn completed.
    private func settle(on page: BKPageWebViewController, in controller: BKPagedReaderController) {
        guard let pvc = controller.pageViewController else { return }
        pvc.setViewControllers([page], direction: .forward, animated: false)
        controller.pageViewController(pvc, didFinishAnimating: true, previousViewControllers: [], transitionCompleted: true)
    }

    private func webView(of page: BKPageWebViewController) -> WKWebView? {
        page.view.subviews.compactMap { $0 as? WKWebView }.first
    }

    /// Columns used to be spaced (page width + gap / page count) apart, so text crept sideways
    /// page by page. Every page must now start its text at the same x as the first.
    @Test func textStartsAtTheSameXOnEveryPage() async throws {
        let (controller, window) = makeController(book: try makeBook())
        defer { window.isHidden = true }
        let page = try #require(controller.currentPage)
        try await waitUntil { page.isLoaded }
        let webView = try #require(webView(of: page))
        let count = try #require(page.pageCount)
        #expect(count > 5)

        func leftmostText(onPage index: Int) async throws -> Double {
            _ = try await webView.evaluateJavaScript("scrollToHorizontalPage(\(index))")
            let json = try await webView.evaluateJavaScript("getVisibleLineRects()") as? String ?? "{}"
            let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
            let lines = object?["lines"] as? [[Double]] ?? []
            return try #require(lines.map { $0[0] }.min())
        }
        let first = try await leftmostText(onPage: 0)
        let later = try await leftmostText(onPage: count - 1)
        #expect(abs(first - later) < 1, "page \(count) text starts at \(later), page 1 at \(first)")
    }

    @Test func colorOnlyThemeChangeRecolorsWithoutReloading() async throws {
        let (controller, window) = makeController(book: try makeBook())
        defer { window.isHidden = true }
        let page = try #require(controller.currentPage)
        try await waitUntil { page.isLoaded }
        let webView = try #require(webView(of: page))

        let calm = BKReaderAppearance(theme: .calm, isDark: false)
        controller.apply(configId: "test", appearance: calm)

        #expect(controller.currentPage === page, "the page wasn't rebuilt")
        #expect(self.webView(of: page) === webView)
        #expect(page.view.backgroundColor == calm.uiBackgroundColor)
        var color: String?
        try await waitUntil {
            Task { color = try? await webView.evaluateJavaScript("getComputedStyle(document.body).color") as? String }
            return color == "rgb(74, 62, 44)"
        }
    }

    /// Relayouts in a row (bigger text, then smaller again) must reuse one anchor instead of
    /// re-reading it from each new layout, which drifted the position back a page.
    @Test func consecutiveRelayoutsKeepTheSameAnchor() async throws {
        let (controller, window) = makeController(book: try makeBook())
        defer { window.isHidden = true }
        let first = try #require(controller.currentPage)
        try await waitUntil { first.isLoaded }
        // Move into the chapter so the anchor isn't simply its start.
        for _ in 0..<3 {
            let current = try #require(controller.currentPage)
            let next = try #require(page(after: current, in: controller))
            settle(on: next, in: controller)
            try await waitUntil { next.isLoaded }
        }

        controller.apply(configId: "bigger", appearance: Self.appearance)
        try await waitUntil { controller.currentPage !== nil && controller.currentPage?.isLoaded == true && controller.currentPage?.target != .index(3) }
        let afterFirst = try #require(controller.currentPage)
        guard case .coords = afterFirst.target else {
            Issue.record("the relayout should open at the saved position")
            return
        }

        controller.apply(configId: "smaller", appearance: Self.appearance)
        try await waitUntil { controller.currentPage !== afterFirst && controller.currentPage?.isLoaded == true }
        #expect(controller.currentPage?.target == afterFirst.target)
    }

    /// A bookmark stores the first text of its page; coming back to that page must resolve it to the
    /// same page, which is what shows the bookmark button filled.
    @Test func bookmarkPositionResolvesToThePageItWasMadeOn() async throws {
        let (controller, window) = makeController(book: try makeBook())
        defer { window.isHidden = true }
        var current = try #require(controller.currentPage)
        try await waitUntil { current.isLoaded }
        for _ in 0..<3 {
            let next = try #require(page(after: current, in: controller))
            settle(on: next, in: controller)
            try await waitUntil { next.isLoaded }
            current = next
        }
        let coords = try #require(await current.currentPageCoords())
        #expect(await controller.pageIndex(forCoords: coords) == current.pageIndex)
    }

    /// Page numbers in Contents and the marks lists come from the background count: it must find
    /// anchors and saved positions on the same pages the reader opens them on.
    @Test func backgroundCountLocatesAnchorsAndSavedPositions() async throws {
        let book = try makeBook()
        let (controller, window) = makeController(book: book)
        defer { window.isHidden = true }
        try await waitUntil { controller.currentPage?.isLoaded == true }
        controller.show(spineIndex: 0, fragment: "deep")
        let deepPage = try #require(controller.currentPage)
        try await waitUntil { deepPage.isLoaded }
        let coords = try #require(await deepPage.currentPageCoords())
        let pageSize = try #require(webView(of: deepPage)?.bounds.size)

        let paginator = BKBookPaginator(book: book, userPreferences: BKUserPreferencesMock())
        paginator.locators = { spineIndex in spineIndex == 0 ? [.fragment("deep"), .coords(coords)] : [] }
        paginator.paginate(layout: BKBookPaginator.Layout(pageSize: pageSize, isVertical: false, styleId: "test"),
                           appearance: Self.appearance)
        try await waitUntil(timeout: 20) { paginator.isComplete }

        #expect(paginator.locatedPages[.init(spineIndex: 0, locator: .fragment("deep"))] == deepPage.pageIndex)
        #expect(paginator.locatedPages[.init(spineIndex: 0, locator: .coords(coords))] == deepPage.pageIndex)
    }

    /// Handoff #19: a reader that disappears cancels the count; showing it again with the same layout
    /// must finish the count rather than leave it stopped for good.
    @Test func countResumesAfterCancel() async throws {
        let book = try makeBook()
        let paginator = BKBookPaginator(book: book, userPreferences: BKUserPreferencesMock())
        let layout = BKBookPaginator.Layout(pageSize: CGSize(width: 342, height: 700), isVertical: false, styleId: "test")
        paginator.paginate(layout: layout, appearance: Self.appearance)
        paginator.cancel()
        paginator.paginate(layout: layout, appearance: Self.appearance)
        try await waitUntil(timeout: 20) { paginator.isComplete }
        #expect(paginator.pageCounts.count == book.spine.count)
    }

    /// Handoff #20: a finished count is saved, so the same layout opens with its page numbers.
    @Test func savedCountsOpenAtOnce() async throws {
        let book = try makeBook()
        let cacheURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)/counts.json")
        defer { try? FileManager.default.removeItem(at: cacheURL.deletingLastPathComponent()) }
        let layout = BKBookPaginator.Layout(pageSize: CGSize(width: 342, height: 700), isVertical: false, styleId: "test")
        func paginator(locators: [BKBookPaginator.Locator]) -> BKBookPaginator {
            let paginator = BKBookPaginator(book: book, userPreferences: BKUserPreferencesMock())
            paginator.cacheURL = cacheURL
            paginator.settleDelay = 0
            paginator.locators = { $0 == 0 ? locators : [] }
            return paginator
        }

        let first = paginator(locators: [.fragment("deep")])
        first.paginate(layout: layout, appearance: Self.appearance)
        try await waitUntil(timeout: 20) { first.isComplete }

        // Reopened: counted before any chapter is laid out.
        let again = paginator(locators: [.fragment("deep")])
        again.paginate(layout: layout, appearance: Self.appearance)
        #expect(again.isComplete)
        #expect(again.pageCounts == first.pageCounts && again.columnCounts == first.columnCounts)
        #expect(again.locatedPages == first.locatedPages && !again.locatedPages.isEmpty)

        // Another layout isn't saved yet.
        let other = paginator(locators: [.fragment("deep")])
        other.paginate(layout: .init(pageSize: CGSize(width: 500, height: 700), isVertical: false, styleId: "test"),
                       appearance: Self.appearance)
        #expect(!other.isComplete)
        other.cancel()

        // A new mark in chapter 0: only that chapter is laid out again.
        let marked = paginator(locators: [.fragment("deep"), .coords("1|0")])
        marked.paginate(layout: layout, appearance: Self.appearance)
        #expect(marked.pageCounts[0] == nil && marked.pageCounts.count == book.spine.count - 1)
        try await waitUntil(timeout: 20) { marked.isComplete }
        #expect(marked.pageCounts == first.pageCounts)
    }

    /// Handoff #28: after a text size change the chapter on screen is counted first, then outward, so the
    /// pages around the reader are exact soonest; another layout's saved count estimates the rest meanwhile.
    @Test func countStartsAtTheCurrentChapter() async throws {
        let book = try makeBook(shortChapters: 4)
        let cacheURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)/counts.json")
        defer { try? FileManager.default.removeItem(at: cacheURL.deletingLastPathComponent()) }
        let paginator = BKBookPaginator(book: book, userPreferences: BKUserPreferencesMock())
        paginator.cacheURL = cacheURL
        paginator.settleDelay = 0
        paginator.currentSpineIndex = { 2 }
        // One web view, so chapters finish in the order they're started; each reported on its own.
        paginator.workerCount = 1
        paginator.changeInterval = 0
        var order: [Int] = []
        paginator.onChange = {
            order += paginator.pageCounts.keys.filter { !order.contains($0) }.sorted()
        }
        #expect(paginator.latestSavedCounts() == nil)
        paginator.paginate(layout: .init(pageSize: CGSize(width: 342, height: 700), isVertical: false, styleId: "test"),
                           appearance: Self.appearance)
        try await waitUntil(timeout: 20) { paginator.isComplete }
        #expect(order == [2, 3, 1, 4, 0])

        let reopened = BKBookPaginator(book: book, userPreferences: BKUserPreferencesMock())
        reopened.cacheURL = cacheURL
        reopened.settleDelay = 0
        #expect(reopened.latestSavedCounts()?.pageCounts == paginator.pageCounts)
    }

    /// A count stopped part way is saved, and the next open counts only the rest. Counts made with
    /// another version of the reader's stylesheet and scripts are not used.
    @Test func anUnfinishedCountIsSavedAndResumed() async throws {
        let book = try makeBook(shortChapters: 4)
        let cacheURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)/counts.json")
        defer { try? FileManager.default.removeItem(at: cacheURL.deletingLastPathComponent()) }
        let layout = BKBookPaginator.Layout(pageSize: CGSize(width: 342, height: 700), isVertical: false, styleId: "test")
        func paginator() -> BKBookPaginator {
            let paginator = BKBookPaginator(book: book, userPreferences: BKUserPreferencesMock())
            paginator.cacheURL = cacheURL
            paginator.settleDelay = 0
            paginator.changeInterval = 0
            return paginator
        }

        let first = paginator()
        first.onChange = { if first.pageCounts.count == 2 { first.cancel() } }
        first.paginate(layout: layout, appearance: Self.appearance)
        try await waitUntil(timeout: 20) { first.pageCounts.count == 2 }

        let second = paginator()
        second.paginate(layout: layout, appearance: Self.appearance)
        #expect(second.pageCounts == first.pageCounts)
        try await waitUntil(timeout: 20) { second.isComplete }

        let saved = try String(contentsOf: cacheURL, encoding: .utf8)
            .replacingOccurrences(of: BKChapterHTMLBuilder.resourcesFingerprint, with: "older-kit")
        try saved.write(to: cacheURL, atomically: true, encoding: .utf8)
        let third = paginator()
        third.paginate(layout: layout, appearance: Self.appearance)
        #expect(third.pageCounts.isEmpty)
        #expect(third.latestSavedCounts()?.pageCounts == second.pageCounts)
        third.cancel()
    }

    /// Once the reader's text size is counted, the other sizes are counted and saved too, so switching
    /// to one shows its page numbers at once.
    @Test func otherTextSizesAreCountedAhead() async throws {
        let book = try makeBook(shortChapters: 4)
        let cacheURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)/counts.json")
        defer { try? FileManager.default.removeItem(at: cacheURL.deletingLastPathComponent()) }
        let size = CGSize(width: 342, height: 700)
        let layout = BKBookPaginator.Layout(pageSize: size, isVertical: false, styleId: "test-4")
        let larger = BKBookPaginator.Layout(pageSize: size, isVertical: false, styleId: "test-8")

        let paginator = BKBookPaginator(book: book, userPreferences: BKUserPreferencesMock())
        paginator.cacheURL = cacheURL
        paginator.settleDelay = 0
        paginator.paginate(layout: layout, appearance: Self.appearance,
                           otherSizes: [.init(layout: larger, fontSize: .textSizeEight)])
        try await waitUntil(timeout: 20) {
            (try? String(contentsOf: cacheURL, encoding: .utf8))?.contains("test-8") == true
        }

        let switched = BKBookPaginator(book: book, userPreferences: BKUserPreferencesMock())
        switched.cacheURL = cacheURL
        switched.settleDelay = 0
        switched.paginate(layout: larger, appearance: Self.appearance)
        #expect(switched.isComplete)
        #expect((switched.pageCounts[0] ?? 0) > (paginator.pageCounts[0] ?? 0), "larger text takes more pages")
        switched.cancel()
    }

    /// Search results list exact pages: the paginator finds each match where the reader opens it.
    @Test func searchMatchesAreLocatedOnThePagesTheReaderOpens() async throws {
        let book = try makeBook()
        let (controller, window) = makeController(book: book)
        defer { window.isHidden = true }
        let first = try #require(controller.currentPage)
        try await waitUntil { first.isLoaded }
        let pageSize = try #require(webView(of: first)?.bounds.size)

        let paginator = BKBookPaginator(book: book, userPreferences: BKUserPreferencesMock())
        paginator.paginate(layout: BKBookPaginator.Layout(pageSize: pageSize, isVertical: false, styleId: "test"),
                           appearance: Self.appearance)
        // "Deep" appears once, deep in the chapter; "Ishmael" is on every page, so take a late one.
        let places: [BKBookPaginator.SearchPlace] = [
            .init(query: "Deep", spineIndex: 0, occurrence: 0),
            .init(query: "Ishmael", spineIndex: 0, occurrence: 200)
        ]
        paginator.locateSearch(places)
        try await waitUntil(timeout: 20) { paginator.searchPages.count == places.count }

        for place in places {
            controller.show(spineIndex: 0, searchQuery: place.query, occurrence: place.occurrence)
            let page = try #require(controller.currentPage)
            try await waitUntil { page.isLoaded }
            #expect(paginator.searchPages[place] == page.pageIndex, "\(place.query) #\(place.occurrence)")
        }
    }

    /// Scrolling mode counts a chapter as the screens it takes, not one page per chapter.
    @Test func scrollingLayoutCountsScreens() async throws {
        let paginator = BKBookPaginator(book: try makeBook(), userPreferences: BKUserPreferencesMock())
        paginator.paginate(layout: BKBookPaginator.Layout(pageSize: CGSize(width: 342, height: 700), isVertical: true, styleId: "test"),
                           appearance: Self.appearance)
        try await waitUntil(timeout: 20) { paginator.isComplete }
        #expect((paginator.pageCounts[0] ?? 0) > 3, "a long chapter takes several screens")
        #expect(paginator.pageCounts[1] == 1)
    }

    @Test func togglingLineFocusUpdatesTheCurrentPageWithoutReloading() async throws {
        let (controller, window) = makeController(book: try makeBook())
        defer { window.isHidden = true }
        let page = try #require(controller.currentPage)
        try await waitUntil { page.isLoaded }
        let webView = try #require(webView(of: page) as? BKWebView)
        #expect(webView.lineFocus == nil)

        controller.applyLineFocus(enabled: true, style: .guide)
        try await waitUntil { webView.lineFocus?.focusedIndex == 0 }
        #expect(controller.currentPage === page, "the page wasn't rebuilt")
        #expect(self.webView(of: page) === webView)

        controller.applyLineFocus(enabled: false, style: .guide)
        #expect(webView.lineFocus == nil)
    }

    @Test func contentsFragmentOpensThePageWithThatElement() async throws {
        let (controller, window) = makeController(book: try makeBook())
        defer { window.isHidden = true }
        try await waitUntil { controller.currentPage?.isLoaded == true }

        controller.show(spineIndex: 0, fragment: "deep")
        let page = try #require(controller.currentPage)
        try await waitUntil { page.isLoaded }
        #expect((page.pageIndex ?? 0) > 0, "the target is deep in the chapter")
        let webView = try #require(webView(of: page))
        let onScreen = try await webView.evaluateJavaScript(
            "(function(){ const r = document.getElementById('deep').getBoundingClientRect(); return String(r.left >= 0 && r.left < window.innerWidth); })()"
        ) as? String
        #expect(onScreen == "true")
    }

    @Test func backgroundPaginatorMatchesTheReadersPageCounts() async throws {
        let book = try makeBook()
        let (controller, window) = makeController(book: book)
        defer { window.isHidden = true }
        let first = try #require(controller.currentPage)
        try await waitUntil { first.isLoaded }
        let pageSize = try #require(webView(of: first)?.bounds.size)

        let paginator = BKBookPaginator(book: book, userPreferences: BKUserPreferencesMock())
        paginator.paginate(layout: BKBookPaginator.Layout(pageSize: pageSize, isVertical: false, styleId: "test"),
                           appearance: Self.appearance)
        try await waitUntil(timeout: 20) { paginator.isComplete }

        #expect(paginator.pageCounts[0] == first.pageCount)
        #expect(paginator.pageCounts[1] == 1)
    }

    @Test func lineFocusLandsOnTheFirstLineAndTheLastWhenTurningBack() async throws {
        let (controller, window) = makeController(book: try makeBook(), spineIndex: 1, lineFocus: true)
        defer { window.isHidden = true }

        let first = try #require(controller.currentPage)
        try await waitUntil { first.isLoaded }
        let firstFocus = try #require((webView(of: first) as? BKWebView)?.lineFocus)
        #expect(!firstFocus.lines.isEmpty)
        #expect(firstFocus.focusedIndex == 0)

        // Back from chapter 1's first page lands on chapter 0's last page, focused on its last line.
        let back = try #require(page(before: first, in: controller))
        settle(on: back, in: controller)
        try await waitUntil { back.isLoaded }
        let backFocus = try #require((webView(of: back) as? BKWebView)?.lineFocus)
        #expect(!backFocus.lines.isEmpty)
        #expect(backFocus.focusedIndex == backFocus.lines.count - 1)
    }

    @Test func turnsThroughAChapterIntoTheNextAndBack() async throws {
        let (controller, window) = makeController(book: try makeBook())
        defer { window.isHidden = true }

        let first = try #require(controller.currentPage)
        try await waitUntil { first.isLoaded }
        let pageCount = try #require(first.pageCount)
        #expect(first.pageIndex == 0)
        #expect(pageCount > 2, "fixture chapter should span several pages")
        #expect(page(before: first, in: controller) == nil, "nothing before the first page of the book")

        // Walk to the last page of chapter 0.
        var current = first
        for expected in 1..<pageCount {
            let next = try #require(page(after: current, in: controller))
            settle(on: next, in: controller)
            try await waitUntil { next.isLoaded }
            #expect(next.spineIndex == 0)
            #expect(next.pageIndex == expected)
            current = next
        }

        // The next turn crosses into chapter 1; going back lands on chapter 0's last page.
        let nextChapter = try #require(page(after: current, in: controller))
        settle(on: nextChapter, in: controller)
        try await waitUntil { nextChapter.isLoaded }
        #expect(nextChapter.spineIndex == 1)
        #expect(nextChapter.pageIndex == 0)
        #expect(page(after: nextChapter, in: controller) == nil, "nothing after the last page of the book")

        let back = try #require(page(before: nextChapter, in: controller))
        try await waitUntil { back.isLoaded }
        #expect(back.spineIndex == 0)
        #expect(back.pageIndex == pageCount - 1)
    }

    @Test func preloadsNeighboursOnceTheCurrentPageLoads() async throws {
        let (controller, window) = makeController(book: try makeBook())
        defer { window.isHidden = true }

        let first = try #require(controller.currentPage)
        try await waitUntil { first.isLoaded }
        // The neighbour already exists and finishes loading in the background.
        let next = try #require(page(after: first, in: controller))
        try await waitUntil { next.isLoaded }
        #expect(next.pageIndex == 1)
        // Asking again returns the same preloaded page rather than a new one.
        #expect(page(after: first, in: controller) === next)
    }

    @Test func knownPageCountsAnswerTurnsBeforeThePageFinishesLoading() async throws {
        let (controller, window) = makeController(book: try makeBook())
        defer { window.isHidden = true }

        let first = try #require(controller.currentPage)
        try await waitUntil { first.isLoaded }
        let second = try #require(page(after: first, in: controller))
        settle(on: second, in: controller)

        // Fresh page object for page 2 (not loaded): the chapter's cached count still tells us page 3 exists.
        let unloaded = BKPageWebViewController(book: try makeBook(),
                                               spineIndex: 0,
                                               target: .index(1),
                                               userPreferences: BKUserPreferencesMock(),
                                               readerContext: ReaderContext(book: try makeBook()),
                                               appearance: Self.appearance) { _ in }
        #expect(!unloaded.isLoaded)
        let third = try #require(page(after: unloaded, in: controller))
        #expect(third.spineIndex == 0)
        #expect(third.target == .index(2) || third.pageIndex == 2)
    }

    @Test func reusesWebViewsOfPagesThatLeaveTheCache() async throws {
        let (controller, window) = makeController(book: try makeBook())
        defer { window.isHidden = true }

        var seen: [ObjectIdentifier] = []
        var current = try #require(controller.currentPage)
        try await waitUntil { current.isLoaded }
        if let webView = webView(of: current) { seen.append(ObjectIdentifier(webView)) }

        var reused = false
        for _ in 0..<4 {
            let next = try #require(page(after: current, in: controller))
            settle(on: next, in: controller)
            try await waitUntil { next.isLoaded }
            if let webView = webView(of: next) {
                let id = ObjectIdentifier(webView)
                reused = reused || seen.contains(id)
                seen.append(id)
            }
            current = next
        }
        #expect(reused, "turning forward should hand dropped pages' web views to new pages")
        // Pages keep landing on the right column even with reused, already-paginated web views.
        #expect(current.pageIndex == 4)
    }
}
}

#endif
