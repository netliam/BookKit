//
//  BKBookPaginator.swift
//  BookKit
//
//  Created by Liam Smith-Gales on 11/11/26.
//

import WebKit
import BookKitCore

/// Counts the pages of every chapter in the background, so the reader can show a whole-book
/// page number ("415 of 832").
///
/// Chapters are laid out one at a time in an off-screen web view with the same HTML, scripts and
/// page size as the reader, so the counts match what the reader shows. Starting again with a
/// different layout (font, size, theme, page size) discards the previous counts.
@MainActor
final class BKBookPaginator {

    /// Everything that affects how many pages a chapter has.
    struct Layout: Equatable, Codable {
        let pageSize: CGSize
        let isVertical: Bool
        /// Font, text size and theme (weight).
        let styleId: String
    }

    /// A place in a chapter whose page should be found while the chapter is laid out.
    enum Locator: Hashable, Codable {
        /// An element id, from a table-of-contents link (`chapter.xhtml#id`).
        case fragment(String)
        /// A saved position (bookmark, highlight or note).
        case coords(String)
    }

    struct LocatedPlace: Hashable, Codable {
        let spineIndex: Int
        let locator: Locator
    }

    /// A search match: the n-th match of `query` in a chapter, as the search engine numbers them.
    struct SearchPlace: Hashable {
        let query: String
        let spineIndex: Int
        let occurrence: Int
    }

    /// Pages per chapter counting each column of a spread as a page (see `getColumnCount`).
    private(set) var columnCounts: [Int: Int] = [:]
    private(set) var pageCounts: [Int: Int] = [:]
    /// Page (0-based, within its chapter) of every place `locators` asked for, for the current layout.
    private(set) var locatedPages: [LocatedPlace: Int] = [:]
    /// Page (0-based, within its chapter) of the matches of the last search, for the current layout.
    /// Found after the search, in a web view of its own (see `locateSearch`).
    private(set) var searchPages: [SearchPlace: Int] = [:]
    /// Places to find in a chapter; asked when that chapter is laid out.
    var locators: ((Int) -> [Locator])?
    /// Called after each chapter is counted.
    var onChange: (() -> Void)?
    /// The chapter on screen. Counting starts there and works outward, so its neighbours are exact first.
    var currentSpineIndex: (() -> Int)?
    /// File where finished counts are saved, so the same layout opens with its page numbers.
    /// `nil` counts every time.
    var cacheURL: URL?

    private let book: BKEpubBook
    private let userPreferences: BKUserPreferencesProtocol
    private var layout: Layout?
    private var appearance: BKReaderAppearance?
    private var task: Task<Void, Never>?
    /// Every place `locators` asked for under the current layout, found or not.
    private var askedPlaces: Set<LocatedPlace> = []
    private var searchTask: Task<Void, Never>?
    /// The matches `locateSearch` was last asked for, located again after a relayout.
    private var lastSearch: [SearchPlace] = []

    private let fonts: [BKReaderFont]
    /// Chapters that failed to load or measure: shown as 1 page, but not saved, so the next open counts them again.
    private var failedChapters: Set<Int> = []
    /// The off-screen web view never draws a frame, so the readers' wait for one would always run to its
    /// timeout; measuring forces layout anyway, so this only needs to let fonts start loading.
    private static let frameTimeout: TimeInterval = 0.01

    init(book: BKEpubBook, userPreferences: BKUserPreferencesProtocol, fonts: [BKReaderFont] = []) {
        self.book = book
        self.userPreferences = userPreferences
        self.fonts = fonts
    }

    var isComplete: Bool {
        !book.spine.isEmpty && pageCounts.count == book.spine.count
    }

    func paginate(layout: Layout, appearance: BKReaderAppearance) {
        guard layout.pageSize.width > 0, layout.pageSize.height > 0 else { return }
        if layout == self.layout {
            // Same layout: resume a count `cancel()` stopped (the reader went away and came back).
            guard task == nil, !isComplete else { return }
            self.appearance = appearance
        } else {
            task?.cancel()
            task = nil
            self.layout = layout
            self.appearance = appearance
            pageCounts = [:]
            columnCounts = [:]
            locatedPages = [:]
            askedPlaces = []
            searchPages = [:]
            failedChapters = []
            loadCache(layout)
            onChange?()
            if isComplete {
                locateSearch(lastSearch)
                return
            }
        }
        task = Task { [weak self] in
            await self?.run(layout: layout, appearance: appearance)
        }
        locateSearch(lastSearch)
    }

    /// Stops counting and saves the chapters counted so far, so the next open counts only the rest.
    func cancel() {
        if task != nil, !isComplete, let layout { saveCache(layout) }
        task?.cancel()
        task = nil
        searchTask?.cancel()
        searchTask = nil
    }

    /// Finds the exact page of each search match, replacing the estimate from where the match falls
    /// in its chapter's text (which is off when images, headings or spacing aren't spread evenly).
    func locateSearch(_ places: [SearchPlace]) {
        searchTask?.cancel()
        lastSearch = places
        searchPages = [:]
        guard let layout, let appearance, !places.isEmpty else {
            onChange?()
            return
        }
        searchTask = Task { [weak self] in
            await self?.runSearch(places, layout: layout, appearance: appearance)
        }
    }

    private func runSearch(_ places: [SearchPlace], layout: Layout, appearance: BKReaderAppearance) async {
        let webView = WKWebView(frame: CGRect(origin: .zero, size: layout.pageSize),
                                configuration: WKWebViewConfiguration())
        #if os(iOS)
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        #endif
        let loader = BKPageLoader()
        webView.navigationDelegate = loader

        let byChapter = Dictionary(grouping: places, by: \.spineIndex)
        for spineIndex in byChapter.keys.sorted() {
            guard !Task.isCancelled, let chapterURL = book.chapterURL(forSpineIndex: spineIndex) else { continue }
            let html = BKChapterHTMLBuilder.html(pathtofile: chapterURL.path,
                                                 userPreferences: userPreferences,
                                                 appearance: appearance,
                                                 fixedLayout: book.isFixedLayout(spineIndex: spineIndex),
                                                 fonts: fonts)
            guard await loader.load(html, baseURL: chapterURL.deletingLastPathComponent(), in: webView) else { continue }
            await webView.waitForLayout(frameTimeout: Self.frameTimeout)
            if layout.isVertical {
                _ = try? await webView.evaluateJavaScriptAsync("String(applyVerticalPagination())")
            } else {
                _ = try? await webView.evaluateJavaScriptAsync("applyHorizontalPagination()")
                await webView.waitForLayout(frameTimeout: Self.frameTimeout)
            }
            // One call per chapter and query: the page of every match at once.
            for (query, places) in Dictionary(grouping: byChapter[spineIndex] ?? [], by: \.query) {
                let occurrences = places.map(\.occurrence)
                let script = "searchOccurrencePages(\(query.jsLiteral), \(occurrences), \(layout.isVertical))"
                guard let raw = try? await webView.evaluateJavaScriptAsync(script),
                      let pages = try? JSONDecoder().decode([Int].self, from: Data(raw.utf8)) else { continue }
                for (place, page) in zip(places, pages) where page >= 0 {
                    searchPages[place] = page
                }
            }
            guard !Task.isCancelled else { return }
            onChange?()
        }
    }


    private func run(layout: Layout, appearance: BKReaderAppearance) async {
        let webView = WKWebView(frame: CGRect(origin: .zero, size: layout.pageSize),
                                configuration: WKWebViewConfiguration())
        #if os(iOS)
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        #endif
        let loader = BKPageLoader()
        webView.navigationDelegate = loader

        while let spineIndex = nextChapterToCount() {
            guard !Task.isCancelled else { return }
            guard let chapterURL = book.chapterURL(forSpineIndex: spineIndex) else {
                record(1, for: spineIndex)
                continue
            }
            let html = BKChapterHTMLBuilder.html(pathtofile: chapterURL.path,
                                                 userPreferences: userPreferences,
                                                 appearance: appearance,
                                                 fixedLayout: book.isFixedLayout(spineIndex: spineIndex),
                                                 fonts: fonts)
            guard await loader.load(html, baseURL: chapterURL.deletingLastPathComponent(), in: webView) else {
                failedChapters.insert(spineIndex)
                record(1, for: spineIndex)
                continue
            }
            // Same sequence as the readers: fonts in place, paginate, let columns settle, measure.
            await webView.waitForLayout(frameTimeout: Self.frameTimeout)
            let rawCount: String?
            var rawColumns: String?
            if layout.isVertical {
                // Returns a number; the bridge only reads strings.
                rawCount = try? await webView.evaluateJavaScriptAsync("String(applyVerticalPagination())")
            } else {
                _ = try? await webView.evaluateJavaScriptAsync("applyHorizontalPagination()")
                await webView.waitForLayout(frameTimeout: Self.frameTimeout)
                rawCount = try? await webView.evaluateJavaScriptAsync("getHorizontalPageCount()")
                rawColumns = try? await webView.evaluateJavaScriptAsync("getColumnCount()")
            }
            guard !Task.isCancelled else { return }
            await locate(locators?(spineIndex) ?? [], in: spineIndex, webView: webView, isVertical: layout.isVertical)
            guard !Task.isCancelled else { return }
            let count = Int(rawCount ?? "") ?? 1
            if Int(rawCount ?? "") == nil { failedChapters.insert(spineIndex) }
            columnCounts[spineIndex] = max(1, Int(rawColumns ?? "") ?? count)
            record(count, for: spineIndex)
        }
        if isComplete { saveCache(layout) }
    }

    /// The uncounted chapter nearest the one on screen; at the same distance, the one after it first.
    private func nextChapterToCount() -> Int? {
        let current = currentSpineIndex?() ?? 0
        return book.spine.indices.filter { pageCounts[$0] == nil }
            .min { (abs($0 - current), $0 < current ? 1 : 0) < (abs($1 - current), $1 < current ? 1 : 0) }
    }

    // MARK: Saved counts

    /// One finished count. A file holds the latest few for a book, one per layout.
    private struct SavedCount: Codable {
        let layout: Layout
        /// The reader's stylesheet and scripts the count was made with; a BookKit update that changes them
        /// changes the pages.
        let kit: String
        let pageCounts: [Int: Int]
        let columnCounts: [Int: Int]
        let asked: [LocatedPlace]
        let located: [LocatedPlace: Int]
    }

    private static let savedLayoutsPerBook = 4

    private static let kitFingerprint = BKChapterHTMLBuilder.resourcesFingerprint

    /// Where a book's counts are saved: under Caches, which the system may clear.
    static func cacheURL(bookId: String) -> URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
              let name = bookId.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        return caches.appendingPathComponent("BookKit/PageCounts/\(name).json")
    }

    /// The latest complete saved count of any layout, for estimating pages until this layout is counted.
    func latestSavedCounts() -> (pageCounts: [Int: Int], columnCounts: [Int: Int], located: [LocatedPlace: Int])? {
        guard let saved = savedCounts().first(where: { Set($0.pageCounts.keys) == Set(book.spine.indices) })
        else { return nil }
        return (saved.pageCounts, saved.columnCounts, saved.located)
    }

    private func savedCounts() -> [SavedCount] {
        guard let cacheURL, let data = try? Data(contentsOf: cacheURL) else { return [] }
        return (try? JSONDecoder().decode([SavedCount].self, from: data)) ?? []
    }

    /// Takes the saved count for `layout`, finished or not. Chapters it lacks, and chapters with places
    /// it didn't look for (a new mark), are left out, so `run` lays out only those.
    private func loadCache(_ layout: Layout) {
        guard let saved = savedCounts().first(where: { $0.layout == layout && $0.kit == Self.kitFingerprint })
        else { return }
        let asked = Set(saved.asked)
        for spineIndex in book.spine.indices where saved.pageCounts[spineIndex] != nil {
            let places = (locators?(spineIndex) ?? []).map { LocatedPlace(spineIndex: spineIndex, locator: $0) }
            guard places.allSatisfy(asked.contains) else { continue }
            pageCounts[spineIndex] = saved.pageCounts[spineIndex]
            columnCounts[spineIndex] = saved.columnCounts[spineIndex]
        }
        askedPlaces = asked.filter { pageCounts[$0.spineIndex] != nil }
        locatedPages = saved.located.filter { pageCounts[$0.key.spineIndex] != nil }
    }

    private func saveCache(_ layout: Layout) {
        let keep = { (spineIndex: Int) in !self.failedChapters.contains(spineIndex) }
        guard let cacheURL, pageCounts.keys.contains(where: keep) else { return }
        let count = SavedCount(layout: layout, kit: Self.kitFingerprint,
                               pageCounts: pageCounts.filter { keep($0.key) },
                               columnCounts: columnCounts.filter { keep($0.key) },
                               asked: askedPlaces.filter { keep($0.spineIndex) },
                               located: locatedPages.filter { keep($0.key.spineIndex) })
        let saved = [count] + savedCounts().filter { $0.layout != layout }.prefix(Self.savedLayoutsPerBook - 1)
        guard let data = try? JSONEncoder().encode(saved) else { return }
        try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? data.write(to: cacheURL, options: .atomic)
    }

    private func locate(_ places: [Locator], in spineIndex: Int, webView: WKWebView, isVertical: Bool) async {
        for place in Set(places) {
            askedPlaces.insert(LocatedPlace(spineIndex: spineIndex, locator: place))
            let script: String
            switch place {
            case .fragment(let id):
                script = "getPageForElementId(\(id.jsLiteral), \(isVertical))"
            case .coords(let coords):
                script = isVertical
                    ? "String(Math.max(0, getPageFromCoordsVertical(\(coords.jsLiteral))))"
                    : "getPageFromCoordsHorizontal(\(coords.jsLiteral))"
            }
            let raw = try? await webView.evaluateJavaScriptAsync(script)
            if let page = Int(raw ?? ""), page >= 0 {
                locatedPages[LocatedPlace(spineIndex: spineIndex, locator: place)] = page
            }
        }
    }

    private func record(_ count: Int, for spineIndex: Int) {
        pageCounts[spineIndex] = max(1, count)
        onChange?()
    }
}

/// Awaits a web view's `loadHTMLString`.
@MainActor
final class BKPageLoader: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Bool, Never>?

    func load(_ html: String, baseURL: URL, in webView: WKWebView) async -> Bool {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            webView.loadHTMLString(html, baseURL: baseURL)
        }
    }

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        navigationAction.isAllowedInBook ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finish(true)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(false)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(false)
    }

    private func finish(_ success: Bool) {
        continuation?.resume(returning: success)
        continuation = nil
    }
}
