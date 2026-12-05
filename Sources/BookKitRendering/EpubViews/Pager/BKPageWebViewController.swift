//
//  BKPageWebViewController.swift
//  BookKit
//
//  Created by Liam Smith-Gales on 11/11/26.
//

import SwiftUI
import WebKit
import BookKitCore

/// Where a page should land inside its chapter once the chapter has been paginated.
enum BKPageTarget: Equatable {
    case index(Int)
    case last
    case coords(String)
    /// The n-th match of a search query, which is also highlighted.
    case search(query: String, occurrence: Int)
    /// The element with this id, from a table-of-contents link.
    case fragment(String)

    var isSearch: Bool {
        if case .search = self { return true }
        return false
    }
}

@MainActor
protocol BKPageWebViewControllerDelegate: AnyObject {
    func pageDidLoad(_ page: BKPageWebViewController)
    /// The web view changed size after its chapter was laid out (e.g. the safe area moved), so its
    /// columns no longer fit.
    func pageDidResize(_ page: BKPageWebViewController)
    func page(_ page: BKPageWebViewController, didSave highlight: BKHighlight)
    func page(_ page: BKPageWebViewController, didDeleteHighlightWith uuid: String)
}

/// A single book page for `UIPageViewController` (on macOS, shown by `BKPagedReaderController` itself).
///
/// Each page owns a web view with its whole chapter laid out in CSS columns (see
/// `applyHorizontalPagination` in EpubUtil.js). User scrolling is disabled and the scroll view is
/// pinned to the page's column, so page turns are driven entirely by the page view controller.
/// On macOS the web view has no scroll view: the page's scroll-wheel and key events go to the pager.
final class BKPageWebViewController: BKViewController {

    private enum Constants {
        static let fadeDuration: TimeInterval = 0.25
    }

    private enum JSMethod {
        case applyHorizontalPagination
        case getHorizontalPageCount
        case getPageFromCoordsHorizontal(String)
        case scrollToHorizontalPage(Int)
        case getCoordsFirstNodeOfPageHorizontal(page: Int)
        case highlightSearchOccurrence(query: String, occurrence: Int)
        case getPageForElementId(String)

        var rawValue: String {
            switch self {
            case .applyHorizontalPagination:
                return "applyHorizontalPagination()"
            case .getHorizontalPageCount:
                return "getHorizontalPageCount()"
            case .getPageFromCoordsHorizontal(let coords):
                return "getPageFromCoordsHorizontal(\(coords.jsLiteral))"
            case .scrollToHorizontalPage(let page):
                return "scrollToHorizontalPage(\(page))"
            case .getCoordsFirstNodeOfPageHorizontal(let page):
                return "getCoordsFirstNodeOfPageHorizontal(\(page))"
            case let .highlightSearchOccurrence(query, occurrence):
                return "highlightSearchOccurrence(\(query.jsLiteral), \(occurrence), false)"
            case .getPageForElementId(let id):
                return "getPageForElementId(\(id.jsLiteral), false)"
            }
        }
    }

    /// A loaded web view handed over by a page that left the cache, so the next page can skip
    /// creating a web view and, for the same chapter at the same size, loading and paginating.
    struct RecycledWebView {
        let webView: BKWebView
        let spineIndex: Int
        let pageCount: Int
        let columnCount: Int?
        let layoutSize: CGSize
    }

    let spineIndex: Int
    let target: BKPageTarget
    /// 0-based page within the chapter. `nil` until the chapter has been paginated.
    private(set) var pageIndex: Int?
    private(set) var pageCount: Int?
    /// Pages counting each column of a spread (see `getColumnCount` in EpubUtil.js).
    private(set) var columnCount: Int?
    var isLoaded: Bool { pageIndex != nil }

    weak var delegate: BKPageWebViewControllerDelegate?

    private let book: BKEpubBook
    private let userPreferences: BKUserPreferencesProtocol
    private let readerContext: any BKChapterReaderContextProtocol
    private let onAction: (BKChapterViewAction) -> Void

    private var webView: BKWebView?
    private var recycled: RecycledWebView?
    private var appearance: BKReaderAppearance
    /// Shown instead of the page when the chapter can't be resolved.
    #if os(macOS)
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    #else
    private let messageLabel = UILabel()
    #endif
    private var hasStartedLoading = false
    /// The web view's size when its chapter was laid out.
    private var loadedSize: CGSize?
    /// Content offset of this page's column. Any scroll away from it (e.g. selection autoscroll) is undone.
    private var pinnedOffset: CGPoint?

    init(book: BKEpubBook,
         spineIndex: Int,
         target: BKPageTarget,
         userPreferences: BKUserPreferencesProtocol,
         readerContext: any BKChapterReaderContextProtocol,
         appearance: BKReaderAppearance,
         recycled: RecycledWebView? = nil,
         onAction: @escaping (BKChapterViewAction) -> Void) {
        self.book = book
        self.appearance = appearance
        self.spineIndex = spineIndex
        self.target = target
        self.userPreferences = userPreferences
        self.readerContext = readerContext
        self.recycled = recycled
        self.onAction = onAction
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var chapterURL: URL? {
        book.chapterURL(forSpineIndex: spineIndex)
    }

    /// The page index this page will show, if it can be known before loading finishes.
    /// `knownPageCount` is the chapter's page count from another page, when available.
    func expectedPageIndex(knownPageCount: Int?) -> Int? {
        if let pageIndex { return pageIndex }
        switch target {
        case .index(let index):
            return knownPageCount.map { min(index, $0 - 1) } ?? index
        case .last:
            return knownPageCount.map { $0 - 1 }
        case .coords, .search, .fragment:
            return nil
        }
    }

    /// Whether this page satisfies a request for `target` in `spineIndex`.
    func matches(spineIndex: Int, target: BKPageTarget) -> Bool {
        guard spineIndex == self.spineIndex else { return false }
        if target == self.target { return true }
        guard let pageIndex, let pageCount else { return false }
        switch target {
        case .index(let index):
            return index == pageIndex
        case .last:
            return pageIndex == pageCount - 1
        case .coords, .search, .fragment:
            return false
        }
    }

    // MARK: - Lifecycle

    #if os(macOS)
    override func loadView() {
        view = NSView()
    }
    #endif

    override func viewDidLoad() {
        super.viewDidLoad()
        // The page (and so the page curl) covers the whole screen; only the text is inset.
        view.bkBackgroundColor = appearance.uiBackgroundColor

        let webView = recycled?.webView ?? makeWebView()
        attach(webView)
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
        self.webView = webView

        messageLabel.translatesAutoresizingMaskIntoConstraints = false
        messageLabel.font = .preferredFont(forTextStyle: .body)
        messageLabel.textColor = appearance.uiTextColor
        #if os(macOS)
        messageLabel.alignment = .center
        #else
        messageLabel.adjustsFontForContentSizeCategory = true
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 0
        #endif
        view.addSubview(messageLabel)

        let guide = view.safeAreaLayoutGuide
        let margin = userPreferences.getTextLayout().margins.inset
        let insets = BKReaderChrome.insets(for: readerContext.configuration)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: guide.topAnchor, constant: insets.top),
            webView.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: margin),
            webView.trailingAnchor.constraint(equalTo: guide.trailingAnchor,
                                              constant: -margin + BKReaderChrome.columnGap),
            webView.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -insets.bottom),

            messageLabel.centerYAnchor.constraint(equalTo: guide.centerYAnchor),
            messageLabel.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: BKReaderChrome.horizontalInset),
            messageLabel.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -BKReaderChrome.horizontalInset)
        ])
    }

    #if os(macOS)
    override func viewDidLayout() {
        super.viewDidLayout()
        // Pagination depends on the web view's final size, so only load once it has been laid out.
        startLoadingIfNeeded()
        noteResize()
    }
    #else
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Pagination depends on the web view's final size, so only load once it has been laid out.
        startLoadingIfNeeded()
        noteResize()
    }
    #endif

    private func makeWebView() -> BKWebView {
        let config = WKWebViewConfiguration()
        config.allowsAirPlayForMediaPlayback = false
        #if os(iOS)
        config.allowsInlineMediaPlayback = true
        // The selection grows by character, across paragraphs, instead of snapping to whole blocks.
        config.selectionGranularity = .character
        #endif
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let webView = BKWebViewBuilder().build(frame: .zero,
                                               configuration: config,
                                               router: BKPageRouter(page: self))
        #if DEBUG
        if #available(iOS 16.4, *) {
            webView.isInspectable = true
        }
        #endif
        webView.allowsBackForwardNavigationGestures = false
        #if os(macOS)
        // Transparent, like `isOpaque = false` on iOS.
        webView.setValue(false, forKey: "drawsBackground")
        #else
        webView.isOpaque = false
        webView.backgroundColor = .clear

        let scrollView = webView.scrollView
        scrollView.backgroundColor = .clear
        scrollView.isScrollEnabled = false
        scrollView.bounces = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        #endif
        return webView
    }

    /// Points a new or recycled web view's callbacks at this page.
    private func attach(_ webView: BKWebView) {
        webView.viewModel = BKWebViewModel(router: BKPageRouter(page: self))
        webView.navigationDelegate = self
        #if os(macOS)
        // The page never scrolls itself; scrolls and page keys turn pages instead.
        webView.onScrollWheel = { [weak self] event in
            self?.parent?.scrollWheel(with: event)
            return true
        }
        webView.onKeyDown = { [weak self] event in
            (self?.parent as? BKPagedReaderController)?.handlePageKey(event) ?? false
        }
        #else
        webView.scrollView.delegate = self
        #endif
        webView.bkAlpha = 0
        webView.setLineFocus(enabled: userPreferences.getLineFocus() && readerContext.configuration.showsLineGuide,
                             appearance: appearance,
                             style: userPreferences.getLineFocusStyle(),
                             textTrailingInset: BKReaderChrome.columnGap)
    }

    /// Hands the web view over for reuse. Only loaded pages give one up, so no pagination task can
    /// still be driving it. The page must not be shown again afterwards.
    func relinquishWebView() -> RecycledWebView? {
        guard let webView, let pageCount, chapterURL != nil else { return nil }
        let recycled = RecycledWebView(webView: webView,
                                       spineIndex: spineIndex,
                                       pageCount: pageCount,
                                       columnCount: columnCount,
                                       layoutSize: webView.bounds.size)
        webView.navigationDelegate = nil
        #if os(macOS)
        webView.onScrollWheel = nil
        webView.onKeyDown = nil
        #else
        webView.scrollView.delegate = nil
        #endif
        webView.removeFromSuperview()
        self.webView = nil
        return recycled
    }

    // MARK: - Loading

    private func noteResize() {
        guard let loadedSize, let size = webView?.bounds.size, size.width > 0, size.height > 0,
              size != loadedSize else { return }
        self.loadedSize = size
        delegate?.pageDidResize(self)
    }

    private func startLoadingIfNeeded() {
        guard !hasStartedLoading,
              let webView,
              webView.bounds.width > 0,
              webView.bounds.height > 0 else { return }
        hasStartedLoading = true
        loadedSize = webView.bounds.size

        guard let chapterURL else {
            let message = String(format: L("Unable to open section %lld."), spineIndex + 1)
            #if os(macOS)
            messageLabel.stringValue = message
            #else
            messageLabel.text = message
            #endif
            finishLoading(page: 0, count: 1)
            return
        }
        // Same chapter, same size: the DOM is already paginated and highlighted, just move to our page.
        if let recycled, recycled.spineIndex == spineIndex, recycled.layoutSize == webView.bounds.size {
            self.recycled = nil
            // paginate() is skipped, and it's what counts the columns.
            columnCount = recycled.columnCount
            Task { [weak self] in
                await self?.showPage(count: recycled.pageCount, highlightsLoaded: true)
            }
            return
        }
        recycled = nil
        let html = BKChapterHTMLBuilder.html(pathtofile: chapterURL.path,
                                             userPreferences: userPreferences,
                                             appearance: appearance,
                                             fixedLayout: readerContext.currentBook.isFixedLayout(spineIndex: spineIndex),
                                             fonts: readerContext.configuration.fonts)
        webView.loadHTMLString(html, baseURL: chapterURL.deletingLastPathComponent())
    }

    private func paginate() async {
        guard let webView else { return }

        // Pagination measures the body height, so web fonts must be in place first.
        await webView.waitForLayout()
        _ = try? await webView.evaluateJavaScriptAsync(JSMethod.applyHorizontalPagination.rawValue)
        await webView.waitForLayout()

        let rawCount = try? await webView.evaluateJavaScriptAsync(JSMethod.getHorizontalPageCount.rawValue)
        let count = max(1, Int(rawCount ?? "") ?? 1)
        columnCount = (try? await webView.evaluateJavaScriptAsync("getColumnCount()")).flatMap { Int($0 ?? "") } ?? count
        await showPage(count: count, highlightsLoaded: false)
    }

    /// Resolves the target page in an already paginated chapter, pins to it and finishes loading.
    private func showPage(count: Int, highlightsLoaded: Bool) async {
        guard let webView else { return }

        let requestedPage: Int
        switch target {
        case .index(let index):
            requestedPage = index
        case .last:
            requestedPage = count - 1
        case .coords(let coords):
            let rawPage = try? await webView.evaluateJavaScriptAsync(
                JSMethod.getPageFromCoordsHorizontal(coords).rawValue
            )
            requestedPage = Int(rawPage ?? "") ?? 0
        case let .search(query, occurrence):
            // User highlights go in first so their coords resolve against the untouched DOM.
            if !highlightsLoaded {
                await webView.loadHighlights()
            }
            let rawPage = try? await webView.evaluateJavaScriptAsync(
                JSMethod.highlightSearchOccurrence(query: query, occurrence: occurrence).rawValue
            )
            requestedPage = Int(rawPage ?? "") ?? 0
        case .fragment(let id):
            let rawPage = try? await webView.evaluateJavaScriptAsync(JSMethod.getPageForElementId(id).rawValue)
            requestedPage = Int(rawPage ?? "") ?? 0
        }
        let page = min(max(0, requestedPage), count - 1)

        // Scroll via JS so the offset matches the `innerWidth` used by the coords math, then pin natively.
        let rawOffset = try? await webView.evaluateJavaScriptAsync(JSMethod.scrollToHorizontalPage(page).rawValue)
        let offsetX = Double(rawOffset ?? "").map { CGFloat($0) } ?? CGFloat(page) * webView.bounds.width
        pin(to: CGPoint(x: offsetX, y: 0))

        // Search targets already loaded them before placing the search mark.
        if !highlightsLoaded && !target.isSearch {
            await webView.loadHighlights()
        }

        // The guide appears together with the page. The blur is a snapshot of the page, which is
        // only drawn once the page is visible, so it's applied right after the page fades in.
        let isBlur = webView.lineFocus?.style == .blur
        if !isBlur {
            await webView.lineFocus?.refresh(anchor: lineFocusAnchor)
        }
        finishLoading(page: page, count: count)
        if isBlur {
            await webView.lineFocus?.refresh(anchor: lineFocusAnchor)
        }
    }

    /// Turning back into a chapter lands on its last page, so reading continues from its last line.
    private var lineFocusAnchor: BKLineFocusController.Anchor {
        switch target {
        case .last:
            return .last
        case .search:
            return .searchMatch
        case .index, .coords, .fragment:
            return .first
        }
    }

    private func finishLoading(page: Int, count: Int) {
        pageIndex = page
        pageCount = count
        if let size = webView?.bounds.size {
            onAction(.pageLayout(size: size))
        }
        webView?.bkFade(to: 1, duration: Constants.fadeDuration)
        delegate?.pageDidLoad(self)
    }

    private func pin(to offset: CGPoint) {
        pinnedOffset = offset
        #if os(iOS)
        webView?.scrollView.contentOffset = offset
        #else
        // No scroll view to watch on macOS; the page undoes stray scrolls itself.
        _ = webView?.evaluateJavaScript("pinHorizontalScroll(\(offset.x))")
        #endif
    }

    // MARK: - Reader actions

    /// Recolors this page for another theme of the same font weight, without reloading it.
    func updateAppearance(_ appearance: BKReaderAppearance) {
        guard appearance != self.appearance else { return }
        self.appearance = appearance
        view.bkBackgroundColor = appearance.uiBackgroundColor
        messageLabel.textColor = appearance.uiTextColor
        guard let webView else { return }
        let lineFocusStyle = webView.lineFocus?.style
        Task { [weak self, weak webView] in
            guard let webView else { return }
            await webView.applyTheme(appearance)
            // The line focus effect is drawn in the page colors, so it is rebuilt with the new ones.
            if let lineFocusStyle, let self {
                webView.setLineFocus(enabled: true, appearance: appearance, style: lineFocusStyle,
                                     textTrailingInset: BKReaderChrome.columnGap)
                if self.isLoaded {
                    await webView.lineFocus?.refresh(anchor: .first)
                }
            }
        }
    }

    /// Switches line focus on this page without reloading it.
    func updateLineFocus(enabled: Bool, style: BKLineFocusStyle) {
        guard let webView else { return }
        webView.setLineFocus(enabled: enabled, appearance: appearance, style: style,
                             textTrailingInset: BKReaderChrome.columnGap)
        guard enabled, isLoaded else { return }
        Task { [weak webView] in
            await webView?.lineFocus?.refresh(anchor: .first)
        }
    }

    /// Page (0-based) of this chapter that a saved position falls on.
    func pageIndex(forCoords coords: String) async -> Int? {
        guard let webView, isLoaded, !coords.isEmpty else { return nil }
        let raw = try? await webView.evaluateJavaScriptAsync(JSMethod.getPageFromCoordsHorizontal(coords).rawValue)
        return Int(raw ?? "")
    }

    /// The reader's current text selection on this page, if any.
    func selectedText() async -> String? {
        await webView?.selectedText()
    }

    /// Coords of the first visible node on this page, used for reading position and bookmarks.
    #if os(macOS)
    /// A picture of the page as it shows now.
    func snapshot() async -> NSImage? {
        try? await webView?.takeSnapshot(configuration: nil)
    }
    #endif

    func currentPageCoords() async -> String? {
        guard let webView, let pageIndex else { return nil }
        let coords = try? await webView.evaluateJavaScriptAsync(
            JSMethod.getCoordsFirstNodeOfPageHorizontal(page: pageIndex).rawValue
        )
        guard let coords, !coords.isEmpty else { return nil }
        return coords
    }

    /// Mirrors a highlight created on a sibling page of the same chapter.
    func applyHighlight(_ highlight: BKHighlight) {
        guard isLoaded else { return }
        Task { [weak self] in
            await self?.webView?.applyHighlight(highlight)
        }
    }

    /// Mirrors a highlight deleted on a sibling page of the same chapter.
    func removeHighlight(uuid: String) {
        guard isLoaded else { return }
        Task { [weak self] in
            await self?.webView?.removeHighlight(uuid: uuid)
        }
    }
}

// MARK: - WKNavigationDelegate

extension BKPageWebViewController: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !isLoaded else { return }
        Task { [weak self] in
            await self?.paginate()
        }
    }

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        navigationAction.isAllowedInBook ? .allow : .cancel
    }
}

// MARK: - UIScrollViewDelegate

#if os(iOS)
extension BKPageWebViewController: UIScrollViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard let pinnedOffset, scrollView.contentOffset != pinnedOffset else { return }
        scrollView.contentOffset = pinnedOffset
    }
}
#else
extension BKPageWebViewController {
    /// Whether a highlight or a link is at `point` (window coordinates): it handles the click itself.
    func hasHighlight(atWindowPoint point: CGPoint) async -> Bool {
        guard let webView else { return false }
        let local = webView.convert(point, from: nil)
        guard webView.bounds.contains(local) else { return false }
        return await webView.hasHighlight(at: webView.viewportPoint(local))
    }
}
#endif

// MARK: - Router

extension BKPageWebViewController {
    func showNote(highlight: BKHighlight) {
        onAction(.showNote(highlight: highlight))
    }

    func searchBook(for text: String) {
        onAction(.searchBook(query: text))
    }

    func openLink(_ url: URL) {
        onAction(.openLink(url))
    }

    func saveHighlight(_ highlight: BKHighlight) async {
        await readerContext.save(highlight: highlight)
        delegate?.page(self, didSave: highlight)
    }

    func loadHighlights() async -> [BKHighlight] {
        await readerContext.highlights(for: currentChapterId)
    }

    func deleteHighlight(uuid: String) async {
        await readerContext.deleteHighlight(uuid: uuid)
        delegate?.page(self, didDeleteHighlightWith: uuid)
    }

    var currentBookId: String { readerContext.bookId }
    var currentBook: BKEpubBook? { readerContext.currentBook }
    var configuration: BKReaderConfiguration { readerContext.configuration }
    var currentChapterId: String { chapterURL?.lastPathComponent ?? "" }
}

/// Forwards `BKWebView` callbacks to its page. Holds the page weakly because the page owns the
/// web view, which owns its view model, which owns the router.
@MainActor
private final class BKPageRouter: BKWebViewRouterProtocol {
    private weak var page: BKPageWebViewController?
    private let spineIndex: Int

    init(page: BKPageWebViewController) {
        self.page = page
        self.spineIndex = page.spineIndex
    }

    func showNoote(highlight: BKHighlight) {
        page?.showNote(highlight: highlight)
    }

    func searchBook(for text: String) {
        page?.searchBook(for: text)
    }

    func openLink(_ url: URL) {
        page?.openLink(url)
    }

    func saveHighlight(_ highlight: BKHighlight) async {
        await page?.saveHighlight(highlight)
    }

    func loadHighlights() async -> [BKHighlight] {
        await page?.loadHighlights() ?? []
    }

    func deleteHighlight(uuid: String) async {
        await page?.deleteHighlight(uuid: uuid)
    }

    var currentBookId: String { page?.currentBookId ?? "" }
    var currentChapterId: String { page?.currentChapterId ?? "" }
    var currentSpineIndex: Int { spineIndex }
    var currentBook: BKEpubBook? { page?.currentBook }
    var configuration: BKReaderConfiguration { page?.configuration ?? BKReaderConfiguration() }
}
