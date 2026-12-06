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

    /// Another text size to count once the current layout is done, so switching to it shows page numbers at once.
    struct OtherSize {
        let layout: Layout
        let fontSize: BKFontSize
    }

    /// The counts of one layout, as they are made.
    private struct Tally {
        var pageCounts: [Int: Int] = [:]
        /// Pages per chapter counting each column of a spread as a page (see `getColumnCount`).
        var columnCounts: [Int: Int] = [:]
        /// Every place `locators` asked for, found or not.
        var asked: Set<LocatedPlace> = []
        /// Page (0-based, within its chapter) of every place found.
        var located: [LocatedPlace: Int] = [:]
        /// Pictures that take a page to themselves, per chapter (see `getFullPagePictureCount`).
        var pictures: [Int: Int] = [:]
        /// Chapters that failed to load or measure: shown as 1 page, but not saved, so the next open counts them again.
        var failed: Set<Int> = []
    }

    /// One chapter laid out and measured.
    private struct Measured {
        let pages: Int
        let columns: Int
        let pictures: Int
        let located: [Locator: Int]
        let failed: Bool
    }

    /// Which count the workers are filling.
    private enum Target {
        case current
        case other(OtherSize)
    }

    /// A web view laying out chapters off screen.
    @MainActor
    private struct Worker {
        let webView: WKWebView
        let loader = BKPageLoader()

        init(pageSize: CGSize) {
            webView = WKWebView(frame: CGRect(origin: .zero, size: pageSize), configuration: WKWebViewConfiguration())
            #if os(iOS)
            webView.scrollView.contentInsetAdjustmentBehavior = .never
            #endif
            webView.navigationDelegate = loader
        }
    }

    /// Chapters being laid out now, so each worker takes a different one.
    @MainActor
    private final class InFlight {
        var chapters: Set<Int> = []
    }

    /// The current layout's counts.
    private var tally = Tally()
    var pageCounts: [Int: Int] { tally.pageCounts }
    var columnCounts: [Int: Int] { tally.columnCounts }
    /// Full-page pictures per chapter (see `getFullPagePictureCount`).
    var pictures: [Int: Int] { tally.pictures }
    /// Page (0-based, within its chapter) of every place `locators` asked for, for the current layout.
    var locatedPages: [LocatedPlace: Int] { tally.located }
    /// Page (0-based, within its chapter) of the matches of the last search, for the current layout.
    /// Found after the search, in a web view of its own (see `locateSearch`).
    private(set) var searchPages: [SearchPlace: Int] = [:]
    /// Places to find in a chapter; asked when that chapter is laid out.
    var locators: ((Int) -> [Locator])?
    /// Called after each chapter is counted.
    var onChange: (() -> Void)?
    /// Chapters are counted faster than an app should redraw (each change redraws its reader), so
    /// their results are passed on at most this often. 0 passes on each one.
    var changeInterval: TimeInterval = 0.25
    private var pendingChange: Task<Void, Never>?
    /// The chapter on screen. Counting starts there and works outward, so its neighbours are exact first.
    var currentSpineIndex: (() -> Int)?
    /// File where finished counts are saved, so the same layout opens with its page numbers.
    /// `nil` counts every time.
    var cacheURL: URL?
    /// How long a layout must last before it's saved or the other text sizes are counted, so the sizes a
    /// window passes through while resized don't fill the saved layouts.
    var settleDelay: TimeInterval = 5
    /// Web views counting at once. Each lays out in its own process; iPhone keeps to one for memory.
    var workerCount: Int = {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad ? 2 : 1
        #else
        2
        #endif
    }()

    private let book: BKEpubBook
    private let userPreferences: BKUserPreferencesProtocol
    private var layout: Layout?
    private var appearance: BKReaderAppearance?
    private var task: Task<Void, Never>?
    /// When the current layout began, for `settleDelay`.
    private var layoutStarted = Date()
    /// The current layout has chapters counted since it was last saved.
    private var unsaved = false
    private var otherSizes: [OtherSize] = []
    /// The other text size being counted, if any.
    private var otherProgress: (layout: Layout, tally: Tally, counted: Bool)?
    private var searchTask: Task<Void, Never>?
    /// The matches `locateSearch` was last asked for, located again after a relayout.
    private var lastSearch: [SearchPlace] = []

    private let fonts: [BKReaderFont]
    /// The off-screen web view never draws a frame, so the readers' wait for one would always run to its
    /// timeout; measuring forces layout anyway, so this only needs to let fonts start loading.
    private static let frameTimeout: TimeInterval = 0.01

    init(book: BKEpubBook, userPreferences: BKUserPreferencesProtocol, fonts: [BKReaderFont] = []) {
        self.book = book
        self.userPreferences = userPreferences
        self.fonts = fonts
    }

    var isComplete: Bool {
        isComplete(tally)
    }

    private func isComplete(_ tally: Tally) -> Bool {
        !book.spine.isEmpty && tally.pageCounts.count == book.spine.count
    }

    /// Counts `layout`, then each of `otherSizes` in turn, saving each to `cacheURL`.
    func paginate(layout: Layout, appearance: BKReaderAppearance, otherSizes: [OtherSize] = []) {
        guard layout.pageSize.width > 0, layout.pageSize.height > 0 else { return }
        if layout == self.layout {
            // Same layout: resume a count `cancel()` stopped (the reader went away and came back).
            guard task == nil else { return }
            self.appearance = appearance
        } else {
            task?.cancel()
            task = nil
            saveOtherProgress()
            self.layout = layout
            self.appearance = appearance
            layoutStarted = Date()
            unsaved = false
            searchPages = [:]
            tally = loadCache(layout)
            onChange?()
        }
        self.otherSizes = otherSizes
        task = Task { [weak self] in
            await self?.run(layout: layout, appearance: appearance)
        }
        locateSearch(lastSearch)
    }

    /// Stops counting and saves the chapters counted so far, so the next open counts only the rest.
    func cancel() {
        if unsaved, isSettled, let layout { saveCurrent(layout) }
        saveOtherProgress()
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
            let html = await BKChapterHTMLBuilder.htmlInBackground(pathtofile: chapterURL.path,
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


    private var isSettled: Bool {
        Date().timeIntervalSince(layoutStarted) >= settleDelay
    }

    private func run(layout: Layout, appearance: BKReaderAppearance) async {
        let workers = (0..<max(1, workerCount)).map { _ in Worker(pageSize: layout.pageSize) }
        await count(.current, isVertical: layout.isVertical, appearance: appearance, workers: workers)

        // Save and count more only once the layout has lasted (not a size a resized window passed through).
        let wait = settleDelay - Date().timeIntervalSince(layoutStarted)
        if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        guard !Task.isCancelled else { return }
        if unsaved { saveCurrent(layout) }

        // The current layout is done; count the other text sizes for when the reader switches to one.
        guard cacheURL != nil else { return }
        for other in otherSizes {
            otherProgress = (other.layout, loadCache(other.layout), false)
            await count(.other(other), isVertical: other.layout.isVertical, appearance: appearance, workers: workers)
            // Cancelled: `cancel()` or `paginate` saved what was counted.
            guard !Task.isCancelled else { return }
            saveOtherProgress()
        }
    }

    /// Counts the target's uncounted chapters on all the workers at once.
    private func count(_ target: Target, isVertical: Bool, appearance: BKReaderAppearance, workers: [Worker]) async {
        let inFlight = InFlight()
        let tasks = workers.map { worker in
            Task {
                await self.work(worker, on: target, isVertical: isVertical, appearance: appearance, inFlight: inFlight)
            }
        }
        await withTaskCancellationHandler {
            for task in tasks { await task.value }
        } onCancel: {
            tasks.forEach { $0.cancel() }
        }
    }

    private func work(_ worker: Worker, on target: Target, isVertical: Bool, appearance: BKReaderAppearance,
                      inFlight: InFlight) async {
        while let spineIndex = nextChapterToCount(for: target, excluding: inFlight.chapters) {
            inFlight.chapters.insert(spineIndex)
            let fontSize: BKFontSize?
            if case .other(let other) = target { fontSize = other.fontSize } else { fontSize = nil }
            let measured = await measure(spineIndex, isVertical: isVertical, fontSize: fontSize,
                                         appearance: appearance, webView: worker.webView, loader: worker.loader)
            inFlight.chapters.remove(spineIndex)
            guard let measured else { return }
            switch target {
            case .current:
                add(measured, for: spineIndex, to: &tally)
                unsaved = true
                changeSoon()
            case .other(let other):
                guard otherProgress?.layout == other.layout else { return }
                add(measured, for: spineIndex, to: &otherProgress!.tally)
                otherProgress?.counted = true
            }
        }
    }

    /// Calls `onChange` once for all the chapters counted in the next `changeInterval`.
    private func changeSoon() {
        guard changeInterval > 0 else { return onChange?() ?? () }
        guard pendingChange == nil else { return }
        let interval = changeInterval
        pendingChange = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            self?.pendingChange = nil
            self?.onChange?()
        }
    }

    private func saveCurrent(_ layout: Layout) {
        saveCache(layout, tally)
        unsaved = false
    }

    /// Records the page of a place the reader found itself (a mark just made on the page on screen), so its
    /// chapter isn't laid out again to find it.
    func record(_ place: LocatedPlace, page: Int) {
        tally.asked.insert(place)
        tally.located[place] = page
        // An uncounted chapter finds the place when it's counted.
        guard tally.pageCounts[place.spineIndex] != nil else { return }
        unsaved = true
        // Before then, `run` saves it once the layout settles.
        if isSettled, let layout { saveCurrent(layout) }
    }

    /// Saves the other text size being counted, so a switch to it, or the next open, starts from there.
    private func saveOtherProgress() {
        if let progress = otherProgress, progress.counted {
            saveCache(progress.layout, progress.tally, newest: false)
        }
        otherProgress = nil
    }

    /// Lays out one chapter and measures it, with `fontSize` in place of the reader's text size if given.
    /// `nil` when cancelled.
    private func measure(_ spineIndex: Int, isVertical: Bool, fontSize: BKFontSize?, appearance: BKReaderAppearance,
                         webView: WKWebView, loader: BKPageLoader) async -> Measured? {
        guard !Task.isCancelled else { return nil }
        guard let chapterURL = book.chapterURL(forSpineIndex: spineIndex) else {
            return Measured(pages: 1, columns: 1, pictures: 0, located: [:], failed: false)
        }
        let html = await BKChapterHTMLBuilder.htmlInBackground(pathtofile: chapterURL.path,
                                                               userPreferences: userPreferences,
                                                               appearance: appearance,
                                                               fixedLayout: book.isFixedLayout(spineIndex: spineIndex),
                                                               fonts: fonts,
                                                               fontSize: fontSize)
        guard !Task.isCancelled else { return nil }
        guard await loader.load(html, baseURL: chapterURL.deletingLastPathComponent(), in: webView) else {
            return Measured(pages: 1, columns: 1, pictures: 0, located: [:], failed: true)
        }
        // Fonts in place, then paginate and measure. Reading the size lays the columns out, so unlike the
        // readers this needn't wait for them to settle on screen.
        await webView.waitForLayout(frameTimeout: Self.frameTimeout)
        let rawCount: String?
        var rawColumns: String?
        if isVertical {
            // Returns a number; the bridge only reads strings.
            rawCount = try? await webView.evaluateJavaScriptAsync("String(applyVerticalPagination())")
        } else {
            _ = try? await webView.evaluateJavaScriptAsync("applyHorizontalPagination()")
            rawCount = try? await webView.evaluateJavaScriptAsync("getHorizontalPageCount()")
            rawColumns = try? await webView.evaluateJavaScriptAsync("getColumnCount()")
        }
        let rawPictures = try? await webView.evaluateJavaScriptAsync("getFullPagePictureCount()")
        guard !Task.isCancelled else { return nil }
        let located = await locate(locators?(spineIndex) ?? [], webView: webView, isVertical: isVertical)
        guard !Task.isCancelled else { return nil }
        let pages = max(1, Int(rawCount ?? "") ?? 1)
        // A fixed-layout page is one page at any text size, like a full-page picture.
        let pictures = book.isFixedLayout(spineIndex: spineIndex) ? pages : min(pages, Int(rawPictures ?? "") ?? 0)
        return Measured(pages: pages, columns: max(1, Int(rawColumns ?? "") ?? pages), pictures: pictures,
                        located: located, failed: Int(rawCount ?? "") == nil)
    }

    private func add(_ measured: Measured, for spineIndex: Int, to tally: inout Tally) {
        tally.pageCounts[spineIndex] = measured.pages
        tally.columnCounts[spineIndex] = measured.columns
        tally.pictures[spineIndex] = measured.pictures
        for place in locators?(spineIndex) ?? [] {
            tally.asked.insert(LocatedPlace(spineIndex: spineIndex, locator: place))
        }
        for (place, page) in measured.located {
            tally.located[LocatedPlace(spineIndex: spineIndex, locator: place)] = page
        }
        if measured.failed { tally.failed.insert(spineIndex) }
    }

    /// The uncounted chapter nearest the one on screen; at the same distance, the one after it first.
    private func nextChapterToCount(for target: Target, excluding busy: Set<Int>) -> Int? {
        let counted: [Int: Int]
        switch target {
        case .current: counted = tally.pageCounts
        case .other: counted = otherProgress?.tally.pageCounts ?? [:]
        }
        let current = currentSpineIndex?() ?? 0
        return book.spine.indices.filter { counted[$0] == nil && !busy.contains($0) }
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
        /// Missing in counts saved before pictures were counted.
        let pictures: [Int: Int]?
    }

    /// Room for every text size at two page sizes (portrait and landscape, or one and two columns).
    private static let savedLayoutsPerBook = 16

    private static let kitFingerprint = BKChapterHTMLBuilder.resourcesFingerprint

    /// Where a book's counts are saved: under Caches, which the system may clear.
    static func cacheURL(bookId: String) -> URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
              let name = bookId.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        return caches.appendingPathComponent("BookKit/PageCounts/\(name).json")
    }

    /// The latest complete saved count of any layout, for estimating pages until this layout is counted.
    func latestSavedCounts() -> (pageCounts: [Int: Int], columnCounts: [Int: Int], located: [LocatedPlace: Int],
                                 pictures: [Int: Int])? {
        guard let saved = savedCounts().first(where: { Set($0.pageCounts.keys) == Set(book.spine.indices) })
        else { return nil }
        return (saved.pageCounts, saved.columnCounts, saved.located, saved.pictures ?? [:])
    }

    private func savedCounts() -> [SavedCount] {
        guard let cacheURL, let data = try? Data(contentsOf: cacheURL) else { return [] }
        return (try? JSONDecoder().decode([SavedCount].self, from: data)) ?? []
    }

    /// The saved count for `layout`, finished or not. Chapters it lacks, and chapters with places it
    /// didn't look for (a new mark), are left out, so `run` lays out only those.
    private func loadCache(_ layout: Layout) -> Tally {
        var tally = Tally()
        guard let saved = savedCounts().first(where: { $0.layout == layout && $0.kit == Self.kitFingerprint })
        else { return tally }
        let asked = Set(saved.asked)
        for spineIndex in book.spine.indices where saved.pageCounts[spineIndex] != nil {
            let places = (locators?(spineIndex) ?? []).map { LocatedPlace(spineIndex: spineIndex, locator: $0) }
            guard places.allSatisfy(asked.contains) else { continue }
            tally.pageCounts[spineIndex] = saved.pageCounts[spineIndex]
            tally.columnCounts[spineIndex] = saved.columnCounts[spineIndex]
            tally.pictures[spineIndex] = saved.pictures?[spineIndex]
        }
        tally.asked = asked.filter { tally.pageCounts[$0.spineIndex] != nil }
        tally.located = saved.located.filter { tally.pageCounts[$0.key.spineIndex] != nil }
        return tally
    }

    /// Saves `tally` for `layout`, first in the file unless `newest` is false (another text size counted
    /// ahead), which goes second so the reader's own layout stays first for `latestSavedCounts`.
    private func saveCache(_ layout: Layout, _ tally: Tally, newest: Bool = true) {
        let keep = { (spineIndex: Int) in !tally.failed.contains(spineIndex) }
        guard let cacheURL, tally.pageCounts.keys.contains(where: keep) else { return }
        let count = SavedCount(layout: layout, kit: Self.kitFingerprint,
                               pageCounts: tally.pageCounts.filter { keep($0.key) },
                               columnCounts: tally.columnCounts.filter { keep($0.key) },
                               asked: tally.asked.filter { keep($0.spineIndex) },
                               located: tally.located.filter { keep($0.key.spineIndex) },
                               pictures: tally.pictures.filter { keep($0.key) })
        var saved = savedCounts().filter { $0.layout != layout }
        saved.insert(count, at: newest ? 0 : min(1, saved.count))
        guard let data = try? JSONEncoder().encode(Array(saved.prefix(Self.savedLayoutsPerBook))) else { return }
        try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? data.write(to: cacheURL, options: .atomic)
    }

    /// The page of each place in the chapter loaded in `webView`; places not found are left out.
    private func locate(_ places: [Locator], webView: WKWebView, isVertical: Bool) async -> [Locator: Int] {
        var pages: [Locator: Int] = [:]
        for place in Set(places) {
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
                pages[place] = page
            }
        }
        return pages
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
