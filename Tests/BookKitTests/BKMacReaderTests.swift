//
//  BKMacReaderTests.swift
//  BookKit
//
//  The native macOS reader: an EPUB opens and turns pages, text is selected and highlighted, the
//  selection menu is built, and a PDF opens.
//

#if os(macOS)

import AppKit
import Foundation
import PDFKit
import SwiftUI
import Testing
import WebKit
import BookKitCore
@testable import BookKitRendering

extension WebKitBackedTests {

@MainActor
@Suite("macOS reader")
struct BKMacReaderTests {

    private final class ReaderContext: BKChapterReaderContextProtocol {
        let currentBook: BKEpubBook
        var saved: [BKHighlight] = []
        var bookId: String { "mac-book" }
        init(book: BKEpubBook) { currentBook = book }
        func consumeInitialJump(for spineIndex: Int, chapterURL: URL) -> BKChapterJump? { nil }
        func showNote(highlight: BKHighlight) {}
        func save(highlight: BKHighlight) async { saved.append(highlight) }
        func deleteHighlight(uuid: String) async {}
        func highlights(for chapterId: String) async -> [BKHighlight] { saved }
    }

    /// Chapter 0 spans several pages; chapter 1 fits on one.
    private static let paragraph = "<p>\(String(repeating: "Call me Ishmael. Some years ago, never mind how long precisely. ", count: 12))</p>"

    private func makeBook(bodies: [String] = [String(repeating: paragraph, count: 20), "<p>Short chapter.</p>"]) throws -> BKEpubBook {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("OEBPS/Text"), withIntermediateDirectories: true)
        var manifest: [BKManifestItem] = []
        var spine: [BKSpineItem] = []
        for (index, body) in bodies.enumerated() {
            let href = "Text/c\(index).xhtml"
            try "<html><head></head><body>\(body)</body></html>"
                .write(to: root.appendingPathComponent("OEBPS/\(href)"), atomically: true, encoding: .utf8)
            manifest.append(BKManifestItem(id: "c\(index)", href: href, mediaType: "application/xhtml+xml"))
            spine.append(BKSpineItem(idref: "c\(index)", linear: true))
        }
        return BKEpubBook(packagePath: "OEBPS/content.opf", metadata: BKOPFMetadata(), manifest: manifest,
                          spine: spine, toc: [], resourcesRoot: root)
    }

    /// Handoff #24: Done closes the picture sheet (AppKit's sheet ignores SwiftUI's dismiss).
    /// A popover's toolbar shows no search field, so the search panel must draw its own.
    @Test func theSearchPanelHasAField() throws {
        let model = BKSearchViewModel(engine: BKEpubSearchEngine(book: try makeBook())) { _, _ in }
        let host = NSHostingView(rootView: NavigationStack { BKSearchViewBuilder().build(viewModel: model) }
            .frame(width: 360, height: 520))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 520), styleMask: [], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        func hasField(_ view: NSView) -> Bool {
            (view as? NSTextField)?.isEditable == true || view.subviews.contains(where: hasField)
        }
        #expect(hasField(host))
    }

    @Test func imageViewerCloses() async throws {
        let host = NSViewController()
        host.view = NSView(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        let window = NSWindow(contentViewController: host)
        window.orderFront(nil)
        defer { window.close() }
        let viewer = BKImageViewerController(image: NSImage(size: CGSize(width: 10, height: 10)), description: "")
        host.presentAsSheet(viewer)
        #expect(host.presentedViewControllers?.count == 1)
        viewer.rootView.onClose()
        try await waitUntil(timeout: 5) { host.presentedViewControllers?.isEmpty ?? true }
    }

    private func makeReader(book: BKEpubBook, context: ReaderContext,
                            preferences: BKUserPreferencesMock = BKUserPreferencesMock(),
                            width: CGFloat = 600) -> (BKPagedReaderController, NSWindow) {
        let controller = BKPagedReaderController(book: book, spineIndex: 0, coords: nil, configId: "mac",
                                                 appearance: BKReaderAppearance(theme: .original, isDark: false),
                                                 userPreferences: preferences,
                                                 readerContext: context) { _, _ in }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 800),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentViewController = controller
        window.setContentSize(CGSize(width: width, height: 800))
        window.orderFront(nil)
        controller.view.layoutSubtreeIfNeeded()
        return (controller, window)
    }

    private func waitUntil(timeout: TimeInterval = 10, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { throw WaitTimeout() }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }
    private struct WaitTimeout: Error {}

    private func webView(of page: BKPageWebViewController) -> BKWebView? {
        page.view.subviews.compactMap { $0 as? BKWebView }.first
    }

    private func key(_ specialKey: NSEvent.SpecialKey) -> NSEvent {
        let characters = String(Character(UnicodeScalar(UInt16(specialKey.rawValue))!))
        return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                isARepeat: false, keyCode: 0)!
    }

    @Test func epubOpensAndTurnsPagesIntoTheNextChapterAndBack() async throws {
        let (controller, window) = makeReader(book: try makeBook(), context: ReaderContext(book: try makeBook()))
        defer { window.orderOut(nil) }

        let first = try #require(controller.currentPage)
        try await waitUntil { first.isLoaded }
        let pageCount = try #require(first.pageCount)
        #expect(pageCount > 2, "fixture chapter should span several pages")

        // The right arrow turns the page, as on iOS.
        #expect(controller.handlePageKey(key(.rightArrow)))
        let second = try #require(controller.currentPage)
        try await waitUntil { second.isLoaded }
        #expect(second !== first)
        #expect(second.spineIndex == 0 && second.pageIndex == 1)

        for _ in 2..<pageCount {
            controller.turnPage(forward: true)
            let page = try #require(controller.currentPage)
            try await waitUntil { page.isLoaded }
        }
        controller.turnPage(forward: true)
        let nextChapter = try #require(controller.currentPage)
        try await waitUntil { nextChapter.isLoaded }
        #expect(nextChapter.spineIndex == 1 && nextChapter.pageIndex == 0)

        controller.turnPage(forward: true)
        #expect(controller.currentPage === nextChapter, "nothing after the last page of the book")

        #expect(controller.handlePageKey(key(.leftArrow)))
        let back = try #require(controller.currentPage)
        try await waitUntil { back.isLoaded }
        #expect(back.spineIndex == 0 && back.pageIndex == pageCount - 1)
    }

    /// A page that reuses another page's web view (skipping pagination) still knows its columns,
    /// which spread page labels count.
    @Test func recycledPagesKnowTheirColumnCount() async throws {
        let (controller, window) = makeReader(book: try makeBook(), context: ReaderContext(book: try makeBook()))
        defer { window.orderOut(nil) }
        let first = try #require(controller.currentPage)
        try await waitUntil { first.isLoaded }
        for _ in 1..<(first.pageCount ?? 1) {
            controller.turnPage(forward: true)
            let page = try #require(controller.currentPage)
            try await waitUntil { page.isLoaded }
            #expect(page.columnCount != nil, "page \(page.pageIndex ?? -1)")
        }
    }

    /// Handoff #23 and #25: a turn moves one sheet of a stack, dimming the page under it (or fades);
    /// None swaps at once.
    @Test(arguments: [BKPageTransition.slide, .fade, .none])
    func pageTurnsAnimate(_ transition: BKPageTransition) async throws {
        let preferences = BKUserPreferencesMock()
        preferences.pageTransition = transition
        let book = try makeBook()
        let (controller, window) = makeReader(book: book, context: ReaderContext(book: book), preferences: preferences)
        defer { window.orderOut(nil) }
        let width = controller.view.bounds.width
        let first = try #require(controller.currentPage)
        try await waitUntil { first.isLoaded }

        controller.turnPage(forward: true)
        let second = try #require(controller.currentPage)
        #expect(second !== first)
        // The old page stays on screen while the turn runs.
        #expect((first.view.superview != nil) == (transition != .none))
        if transition == .slide {
            // Forward: the next page waits under the current one, which lifts off to the left.
            let subviews = controller.view.subviews
            #expect(subviews.firstIndex(of: second.view)! < subviews.firstIndex(of: first.view)!)
            #expect(subviews.count == 5, "preload, next page, dim, sheet, current page")
            #expect(subviews[2].frame == controller.view.bounds, "the dim covers the window")
            #expect(first.view.layer?.cornerRadius ?? 0 > 0)
            #expect(translation(of: second.view) == 0)
            try await expectPartway(first.view, between: -width, and: 0)
        } else if transition == .fade {
            try await expectPartway(second.view, keyPath: "opacity", between: 0, and: 1)
        }
        try await waitUntil(timeout: 2) { first.view.superview == nil }
        #expect(controller.view.subviews.count == 2, "preload and the page")
        #expect(translation(of: second.view) == 0 && second.view.alphaValue == 1)
        #expect(first.view.layer?.cornerRadius ?? 0 == 0)

        // Back: the previous page comes in from the left over the current one, which stays still.
        try await waitUntil { first.isLoaded }
        controller.turnPage(forward: false)
        #expect(controller.currentPage === first)
        if transition == .slide {
            let subviews = controller.view.subviews
            #expect(subviews.firstIndex(of: first.view)! > subviews.firstIndex(of: second.view)!)
            #expect(translation(of: second.view) == 0)
            try await expectPartway(first.view, between: -width, and: 0)
        }
        try await waitUntil(timeout: 2) { second.view.superview == nil }
        #expect(translation(of: first.view) == 0)
    }

    /// A trackpad swipe moves the page with the fingers: let go early, it goes back; past a third, it turns.
    @Test func swipeFollowsTheFingers() async throws {
        let book = try makeBook()
        let (controller, window) = makeReader(book: book, context: ReaderContext(book: book))
        defer { window.orderOut(nil) }
        let width = controller.view.bounds.width
        let first = try #require(controller.currentPage)
        try await waitUntil { first.isLoaded }

        func swipe(_ phase: CGScrollPhase, _ dx: Int32) throws { try self.swipe(controller, phase, dx) }

        try swipe(.began, 0)
        try swipe(.changed, -60)
        try swipe(.changed, -60)
        // Following the fingers: the current page is still the first, partway off to the left.
        #expect(controller.currentPage === first)
        let moved = translation(of: first.view)
        #expect(moved < -60 && moved > -width / 3, "translation \(moved)")
        try swipe(.ended, 0)
        try await waitUntil(timeout: 2) { controller.view.subviews.count == 2 }
        #expect(controller.currentPage === first && translation(of: first.view) == 0)

        try swipe(.began, 0)
        try swipe(.changed, Int32(-width / 2))
        try swipe(.ended, 0)
        let second = try #require(controller.currentPage)
        #expect(second !== first)
        try await waitUntil(timeout: 2) { first.view.superview == nil }
        #expect(translation(of: second.view) == 0)
    }

    /// With the reader inset in its window (Bow leaves margins for its arrows), the dim still covers
    /// the window, and the page slides until it clears the window's left edge.
    @Test func turnsCoverTheWholeWindow() async throws {
        let book = try makeBook()
        let controller = BKPagedReaderController(book: book, spineIndex: 0, coords: nil, configId: "mac",
                                                 appearance: BKReaderAppearance(theme: .original, isDark: false),
                                                 userPreferences: BKUserPreferencesMock(),
                                                 readerContext: ReaderContext(book: book)) { _, _ in }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 800),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSViewController()
        host.view = NSView(frame: CGRect(x: 0, y: 0, width: 700, height: 800))
        window.contentViewController = host
        host.addChild(controller)
        controller.view.frame = CGRect(x: 50, y: 0, width: 600, height: 800)
        host.view.addSubview(controller.view)
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        controller.view.layoutSubtreeIfNeeded()
        let first = try #require(controller.currentPage)
        try await waitUntil { first.isLoaded }

        try swipe(controller, .began, 0)
        try swipe(controller, .changed, -100)
        let subviews = controller.view.subviews
        #expect(subviews.count == 5, "preload, next page, dim, sheet, current page")
        let (dim, sheet) = (subviews[2], subviews[3])
        #expect(dim.frame == CGRect(x: -50, y: 0, width: 700, height: 800))
        // The page sits on a window-sized sheet that moves with it, margins and all.
        #expect(sheet.frame.size == CGSize(width: 700, height: 800))
        #expect(sheet.frame.minX - first.view.frame.minX == -50)
        try swipe(controller, .changed, -600)
        // All the way: the sheet's right edge is at the window's left edge, 50 points left of the reader.
        #expect(sheet.frame.maxX == -50)
        try swipe(controller, .ended, 0)
    }

    /// The swipe threshold is the app's to set: at 0.6, half the page isn't enough.
    @Test func swipeThresholdIsASetting() async throws {
        let preferences = BKUserPreferencesMock()
        preferences.swipeTurnThreshold = 0.6
        let book = try makeBook()
        let (controller, window) = makeReader(book: book, context: ReaderContext(book: book), preferences: preferences)
        defer { window.orderOut(nil) }
        let first = try #require(controller.currentPage)
        try await waitUntil { first.isLoaded }
        let width = controller.view.bounds.width
        try swipe(controller, .began, 0)
        try swipe(controller, .changed, Int32(-width / 2))
        try swipe(controller, .ended, 0)
        try await waitUntil(timeout: 2) { controller.view.subviews.count == 2 }
        #expect(controller.currentPage === first)

        try swipe(controller, .began, 0)
        try swipe(controller, .changed, Int32(-width * 0.7))
        try swipe(controller, .ended, 0)
        #expect(controller.currentPage !== first)
    }

    private func swipe(_ controller: BKPagedReaderController, _ phase: CGScrollPhase, _ dx: Int32) throws {
        let cg = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                      wheel1: 0, wheel2: dx, wheel3: 0))
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
        controller.scrollWheel(with: try #require(NSEvent(cgEvent: cg)))
    }

    /// How far a page is moved from its place, by its frame.
    private func translation(of view: NSView) -> CGFloat {
        view.frame.minX - (view.superview?.bounds.minX ?? 0)
    }

    /// Midway through a turn the page is on its way, not at either end (a slide, not a jump or a fade).
    private func expectPartway(_ view: NSView, keyPath: String = "x",
                               between low: CGFloat, and high: CGFloat) async throws {
        try await Task.sleep(nanoseconds: 100_000_000)
        let presented = view.layer?.presentation()
        let value = keyPath == "x" ? presented?.frame.minX ?? low : presented?.value(forKeyPath: keyPath) as? CGFloat ?? low
        let margin = (high - low) / 50
        #expect(value > low + margin && value < high - margin, "\(keyPath) \(value)")
    }

    /// A page stays on its own column: WebKit's own scrolls (a selection dragged past the edge
    /// autoscrolls) are undone instead of showing half of the next page.
    @Test func pageStaysOnItsColumn() async throws {
        let book = try makeBook()
        let (controller, window) = makeReader(book: book, context: ReaderContext(book: book))
        defer { window.orderOut(nil) }
        let page = try #require(controller.currentPage)
        try await waitUntil { page.isLoaded }
        let webView = try #require(webView(of: page))
        let pinned = try await webView.evaluateJavaScript("scrollX") as? Double
        #expect(pinned == 0)

        _ = try await webView.evaluateJavaScript("window.scrollBy(250, 0); 0")
        var x: Double?
        for _ in 0..<40 {
            try await Task.sleep(nanoseconds: 50_000_000)
            x = try await webView.evaluateJavaScript("scrollX") as? Double
            if x == pinned { break }
        }
        #expect(x == pinned)
    }

    /// Resizing the window covers the page with a blurred picture of it until the page is laid out again
    /// at the new size, then the cover fades away.
    @Test func resizingCoversThePageUntilItsLaidOutAgain() async throws {
        let book = try makeBook()
        let (controller, window) = makeReader(book: book, context: ReaderContext(book: book))
        defer { window.orderOut(nil) }
        let first = try #require(controller.currentPage)
        try await waitUntil { first.isLoaded }
        let cover = { controller.view.subviews.first { $0 is NSImageView } }

        window.setContentSize(CGSize(width: window.frame.width + 120, height: window.frame.height))
        controller.view.layoutSubtreeIfNeeded()
        #expect(cover() != nil)
        #expect(controller.view.subviews.last === cover(), "over the page")

        try await waitUntil { controller.currentPage !== first && controller.currentPage?.isLoaded == true }
        try await waitUntil { cover() == nil }
    }

    /// On a spread, a chapter ending on the left-hand page lets the next start on the right, as
    /// pages pair up across the book; turning carries on from there and back.
    @Test func aChapterEndingOnTheLeftSharesItsSpreadWithTheNext() async throws {
        let book = try makeBook(bodies: ["<p>One page.</p>", String(repeating: Self.paragraph, count: 20)])
        let (controller, window) = makeReader(book: book, context: ReaderContext(book: book), width: 1100)
        defer { window.orderOut(nil) }

        let first = try #require(controller.currentPage)
        try await waitUntil { first.isLoaded }
        #expect(first.columnsPerScreen == 2)
        let next = try #require(first.companion)
        #expect(next.spineIndex == 1 && next.companionSide == .right)
        try await waitUntil { next.isLoaded }
        #expect(first.companion === next, "it fits: chapter 2 starts after a blank column")
        #expect(next.shift == 1)
        #expect(controller.currentSpread?.columns == 1...1 && controller.currentSpread?.edge == 1)

        // Forward: chapter 2's pages 2 and 3, the first already shown.
        controller.turnPage(forward: true)
        let second = try #require(controller.currentPage)
        try await waitUntil { second.isLoaded }
        #expect(second.spineIndex == 1 && second.pageIndex == 1)
        #expect(second.companion == nil)
        #expect(controller.currentSpread?.columns == 2...3)

        // Back: the same shared spread, now held by chapter 2.
        controller.turnPage(forward: false)
        let back = try #require(controller.currentPage)
        try await waitUntil { back.isLoaded && back.companion?.isLoaded == true }
        #expect(back.spineIndex == 1 && back.pageIndex == 0)
        #expect(back.companion?.spineIndex == 0 && back.companion?.companionSide == .left)
        #expect(controller.currentSpread?.columns == 1...1 && controller.currentSpread?.edge == -1)

        // The start of the book.
        controller.turnPage(forward: false)
        #expect(controller.currentPage === back)
    }

    /// A page whose web view changes size while the reader's doesn't (here its safe area moves, as
    /// when a window's toolbar shows or hides) is laid out again to fit.
    @Test func aPageWhoseSafeAreaMovesIsLaidOutAgain() async throws {
        let book = try makeBook()
        let (controller, window) = makeReader(book: book, context: ReaderContext(book: book))
        defer { window.orderOut(nil) }
        let first = try #require(controller.currentPage)
        try await waitUntil { first.isLoaded }

        first.view.additionalSafeAreaInsets = NSEdgeInsets(top: 40, left: 0, bottom: 0, right: 0)
        first.view.layoutSubtreeIfNeeded()

        try await waitUntil { controller.currentPage !== first && controller.currentPage?.isLoaded == true }
    }

    @Test func selectedTextIsHighlightedAndTheMenuIsTheReaders() async throws {
        let book = try makeBook()
        let context = ReaderContext(book: book)
        let (controller, window) = makeReader(book: book, context: context)
        defer { window.orderOut(nil) }
        let page = try #require(controller.currentPage)
        try await waitUntil { page.isLoaded }
        let webView = try #require(webView(of: page))

        // Select "Ishmael" in the first paragraph.
        _ = try await webView.evaluateJavaScript("""
        (function () {
            var text = document.querySelector('p').firstChild;
            var start = text.nodeValue.indexOf('Ishmael');
            var range = document.createRange();
            range.setStart(text, start); range.setEnd(text, start + 7);
            getSelection().removeAllRanges(); getSelection().addRange(range);
            return 'ok';
        })()
        """)
        #expect(await webView.selectedText() == "Ishmael")

        // WebKit's context menu on a selection becomes the reader's.
        let menu = NSMenu()
        for identifier in ["WKMenuItemIdentifierLookUp", "WKMenuItemIdentifierCopy", "WKMenuItemIdentifierSearchWeb"] {
            let item = NSMenuItem(title: identifier, action: nil, keyEquivalent: "")
            item.identifier = NSUserInterfaceItemIdentifier(identifier)
            menu.addItem(item)
        }
        webView.replaceSelectionMenu(menu)
        let titles = menu.items.map(\.title)
        #expect(titles.contains(L("Add Note")))
        #expect(titles.contains(L("Copy")))
        #expect(titles.contains("WKMenuItemIdentifierLookUp"), "the system's Look Up is kept")
        #expect(!titles.contains("WKMenuItemIdentifierSearchWeb"))
        #expect(menu.items.contains { $0.image != nil && $0.action != nil && $0.title == BKHighlightStyle.yellow.menuTitle })

        webView.highlightSelection(style: .highlight, color: "#C0ED72")
        try await waitUntil { !context.saved.isEmpty }
        #expect(context.saved.first?.text == "Ishmael")
        let drawn = try await webView.evaluateJavaScript("document.querySelectorAll('.highlight-highlight').length") as? Int
        #expect((drawn ?? 0) > 0)
    }

    @Test func pdfOpensAndTurnsPages() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("sample.pdf")
        var box = CGRect(x: 0, y: 0, width: 300, height: 400)
        let pdf = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        for number in 1...3 {
            pdf.beginPDFPage(nil)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: pdf, flipped: false)
            ("Page \(number). The lighthouse keeper wrote in the log." as NSString)
                .draw(at: CGPoint(x: 20, y: 300), withAttributes: [.font: NSFont.systemFont(ofSize: 14)])
            pdf.endPDFPage()
        }
        pdf.closePDF()
        NSGraphicsContext.current = nil

        let document = try #require(PDFDocument(url: url))
        let store = BKJSONReaderStore(directory: directory.appendingPathComponent("store"))
        let reader = BKPDFReaderViewModel(document: document, fileURL: url,
                                          bookId: BKPDFReaderViewBuilder.identifier(forPDFAt: url),
                                          highlightStore: store, positionStore: store,
                                          menuConfiguration: BKHighlightMenuConfiguration())
        await reader.load()

        let view = BKPDFView(frame: CGRect(x: 0, y: 0, width: 500, height: 700))
        view.viewModel = reader
        view.document = document
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        view.updateLayout()
        #expect(view.displayMode == .singlePage)
        #expect(view.currentPage == document.page(at: 0))
        view.goToNextPage(nil)
        #expect(view.currentPage == document.page(at: 1))

        // Selection: the context menu starts with the colors, and a color highlights it.
        let match = try #require(document.findString("lighthouse", withOptions: .caseInsensitive).first)
        view.setCurrentSelection(match, animate: false)
        let event = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: CGPoint(x: 100, y: 100),
                                                    modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let menu = view.menu(for: event)
        #expect(menu?.items.first?.title == BKHighlightPalette.standard.first?.colors.first?.name)
        #expect(menu?.items.contains { $0.title == L("Search") } == true)
        reader.highlight(match, style: .highlight, color: "#C0ED72")
        #expect(reader.marks.first?.text == "lighthouse")
    }
}

}

#endif
