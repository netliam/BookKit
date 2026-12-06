//
//  BKReaderControllerTests.swift
//  BookKit
//
//  Created by Liam Smith-Gales on 30/11/26.
//

// Drives UIKit views; the macOS reader is covered by BKMacReaderTests.
#if os(iOS)

import Foundation
import PDFKit
import Testing
import SwiftUI
import UIKit
import BookKitCore
import BookKitParser
@testable import BookKitRendering

/// An app can hide the built-in controls and panels, and build its own on `BKReaderController`.
@MainActor
@Suite("Reader controller")
struct BKReaderControllerTests {

    private func epubReader(_ configure: (inout BKReaderConfiguration) -> Void = { _ in })
        throws -> (BKReaderViewModel, BKReaderController, UserDefaults) {
        let url = try #require(Bundle.module.url(forResource: "MinimalEPUB", withExtension: nil, subdirectory: "Fixtures"))
        let defaults = try #require(UserDefaults(suiteName: "BKReaderControllerTests-\(UUID().uuidString)"))
        let controller = BKReaderController()
        var configuration = BKReaderConfiguration()
        configuration.defaults = defaults
        configuration.controller = controller
        configure(&configuration)
        let reader = BKReaderViewModel(book: try BKEpubParser.parse(from: url), spineIndex: 0,
                                       userPreferencesProtocol: defaults, delegate: nil, configuration: configuration)
        return (reader, controller, defaults)
    }

    // MARK: EPUB

    @Test func reportsTheReadersState() throws {
        let (reader, controller, _) = try epubReader()
        #expect(controller.isAttached)
        #expect(controller.title == reader.bookTitle)
        #expect(controller.chapterPage == nil)

        reader.handle(.currentPage(index: 2, totalPages: 5, spineIndex: 0), chapterURL: nil)
        #expect(controller.chapterPage == 2 && controller.chapterPageCount == 5)
        #expect(controller.progressText == reader.progressText)

        controller.isChromeVisible = true
        #expect(reader.isChromeVisible)
    }

    @Test func publishesTheReadersChanges() throws {
        let (reader, controller, _) = try epubReader()
        var changes = 0
        let subscription = controller.objectWillChange.sink { changes += 1 }
        reader.isChromeVisible = true
        #expect(changes > 0)
        subscription.cancel()
    }

    @Test func closeUsesTheAppsOnClose() throws {
        var closed = false
        let (reader, controller, _) = try epubReader { $0.onClose = { closed = true } }
        var dismissed = false
        reader.dismissReader = { dismissed = true }
        controller.close()
        #expect(closed && !dismissed)
    }

    @Test func panelsAskTheAppFirst() throws {
        var asked: [BKReaderPanel] = []
        let (reader, controller, _) = try epubReader {
            $0.presentPanel = { panel in
                asked.append(panel)
                return panel == .contents     // the app has its own contents; search stays built in
            }
        }
        reader.perform(.contents)
        #expect(!reader.showContents)
        reader.searchBook(for: "whale")
        #expect(reader.showSearch)
        let note = BKHighlight(uuid: "n", bookId: "b", chapterId: "c", spineIndex: 0, type: .note, text: "t", coords: "1|0")
        reader.showNote(highlight: note)
        #expect(asked == [.contents, .search("whale"), .note(note)])
        #expect(reader.showNote)

        // The app can still open the built-in one.
        controller.show(.contents)
        #expect(reader.showContents)
    }

    @Test func menuItemsFollowTheReaderAndConfiguration() throws {
        var ran = false
        let (reader, _, _) = try epubReader {
            $0.showsSearch = false
            $0.menuItems = [.contents, .search, .pages, .custom(title: "Notebook", systemImage: "book") { ran = true }]
        }
        #expect(reader.configuration.menuItems.map(reader.shows) == [true, false, false, true])
        reader.perform(reader.configuration.menuItems[3])
        #expect(ran)
    }

    @Test func settingsAreAppliedAndSaved() throws {
        let (reader, controller, defaults) = try epubReader()
        controller.textSize = 5
        #expect(reader.textSize == 5)
        #expect(controller.textSize == 5)
        controller.textSize += 1
        #expect(controller.textSize == 6 && reader.textSize == 6)
        #expect(defaults.getFontSize().size == 6)
        // Changed elsewhere (the built-in sheet): the controller reads the reader's value, not a stale copy.
        reader.textSize = 2
        #expect(controller.textSize == 2)

        controller.theme = .calm
        #expect(reader.theme == BKReaderTheme.calm.rawValue)
        #expect(defaults.getTheme() == .calm)

        var layout = controller.textLayout
        layout.lineSpacing = .loose
        layout.justified = false
        controller.textLayout = layout
        #expect(reader.textLayout.lineSpacing == .loose && !reader.textLayout.justified)
        #expect(defaults.getTextLayout().lineSpacing == .loose)

        controller.isScrolling = true
        #expect(!reader.isPagedMode)

        #expect(controller.fonts.first?.id == "original")
        controller.font = "lora"
        #expect(reader.textFont == "lora")
    }

    @Test func savingAndDeletingRedrawPages() async throws {
        // The controller only points at the reader; the reader's owner (here, the test) keeps it.
        let (reader, controller, _) = try epubReader()
        defer { withExtendedLifetime(reader) {} }
        let highlight = BKHighlight(uuid: "h", bookId: "b", chapterId: "c", spineIndex: 0, type: .highlight,
                                    text: "t", coords: "1|0")
        var changed: String?
        var deleted: String?
        let observers = [
            NotificationCenter.default.addObserver(forName: .bkHighlightDidChange, object: nil, queue: nil) {
                changed = ($0.userInfo?[BKHighlight.notificationKey] as? BKHighlight)?.uuid
            },
            NotificationCenter.default.addObserver(forName: .bkHighlightDidDelete, object: nil, queue: nil) {
                deleted = $0.userInfo?[BKHighlight.notificationKey] as? String
            }
        ]
        await controller.save(highlight)
        await controller.delete(highlight)
        observers.forEach(NotificationCenter.default.removeObserver)
        #expect(changed == "h")
        #expect(deleted == "h")
    }

    @Test func noReaderMeansDefaults() {
        let controller = BKReaderController()
        #expect(!controller.isAttached)
        #expect(controller.page == nil && controller.progress == 0 && controller.contents.isEmpty)
        controller.nextPage()
        controller.textSize = 3
        #expect(controller.textSize == 0)
    }

    // MARK: PDF and comics

    /// Puts a reader on screen, which makes its view model.
    private func show(_ view: some View, width: CGFloat = 400) throws -> UIWindow {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: 800))
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return window
    }

    private func makePDF() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 300, height: 400)).writePDF(to: url) { context in
            for page in 1...3 {
                context.beginPage()
                ("Page \(page) of the lighthouse log." as NSString)
                    .draw(at: CGPoint(x: 20, y: 40), withAttributes: [.font: UIFont.systemFont(ofSize: 14)])
            }
        }
        return url
    }

    @Test func pdfReaderTakesTheSameOptions() throws {
        let controller = BKReaderController()
        var asked: [BKReaderPanel] = []
        let view = BKPDFReaderViewBuilder.build(url: try makePDF(),
                                                controls: [.readingInfo],
                                                presentPanel: { asked.append($0); return true },
                                                controller: controller)
        let window = try show(try #require(view))
        #expect(controller.page == 1 && controller.pageCount == 3)
        controller.nextPage()
        #expect(controller.page == 2)
        controller.go(toPage: 3)
        #expect(controller.page == 3 && controller.progress == 1)

        controller.isChromeVisible = true
        controller.show(.search("lighthouse"))
        #expect(asked.isEmpty)       // show() opens the built-in panel without asking
        withExtendedLifetime(window) {}
    }

    @Test func comicReaderTakesTheSameOptions() throws {
        let url = try #require(Bundle.module.url(forResource: "Sample.cbz", withExtension: nil, subdirectory: "Fixtures"))
        let controller = BKReaderController()
        // The view makes and owns the reader once it's shown; the controller only points at it.
        let view = try BKComicReaderViewBuilder.build(url: url, menuItems: [.pages], controller: controller)
        #expect(!controller.isAttached)
        let window = try show(view)
        defer { withExtendedLifetime(window) {} }
        #expect(controller.page == 1)
        #expect((controller.pageCount ?? 0) > 1)
        #expect(controller.contents.isEmpty && controller.chapterTitle == nil)
    }

    // MARK: Item 18 (Mac layout)

    @Test func visiblePagesAndEnds() throws {
        let (reader, controller, _) = try epubReader()
        #expect(controller.visiblePages == nil)
        reader.handle(.currentPage(index: 1, totalPages: 4, spineIndex: 0), chapterURL: nil)
        #expect(controller.isAtStart)
        let pages = try #require(controller.visiblePages)
        #expect(pages.chapter == 1...1 && pages.chapterTotal == 4 && pages.pagesLeftInChapter == 3)
        // The book isn't counted yet.
        #expect(pages.book == nil)

        let last = reader.bookSpines.count - 1
        reader.currentSelection = last
        reader.handle(.currentPage(index: 4, totalPages: 4, spineIndex: last), chapterURL: nil)
        #expect(controller.isAtEnd && !controller.isAtStart)
    }

    @Test func themePreviewsFollowTheReader() throws {
        let (reader, controller, _) = try epubReader()
        let paper = controller.preview(of: .paper)
        #expect(paper.background == Color(uiColor: BKReaderAppearance(theme: .paper, isDark: false).uiBackgroundColor))
        #expect(controller.preview(of: .bold).fontWeight == .bold)
        #expect(BKReaderTheme.paper.palette(isDark: false) == (0xF6F4EF, 0x2A2A2A))

        reader.systemIsDark = true
        controller.followsSystemAppearance = true
        #expect(controller.preview(of: .paper).isDark)
    }

    @Test func spreadsSettingReachesTheReader() throws {
        let (reader, controller, defaults) = try epubReader()
        #expect(controller.spreadMode == .auto)
        controller.spreadMode = .always
        #expect(reader.textLayout.spreadMode == .always)
        #expect(defaults.getTextLayout().spreadMode == .always)
    }

    @Test func panelsCanBeShownAnywhere() throws {
        let (reader, controller, _) = try epubReader()
        defer { withExtendedLifetime(reader) {} }
        #expect(controller.panelView(.contents, onDone: {}) != nil)
        #expect(controller.panelView(.bookmarks, onDone: {}) != nil)
        #expect(controller.panelView(.highlights, onDone: {}) != nil)
        #expect(controller.panelView(.settings, onDone: {}) != nil)
        #expect(controller.panelView(.search("whale"), onDone: {}) != nil)
        #expect(controller.panelView(.pages, onDone: {}) == nil)

        // Opening an entry closes the host's panel.
        var done = false
        let entry = try #require(controller.contents.first)
        reader.contentsPanel(onDone: { done = true }).onSelectEntry(entry)
        #expect(done)
    }

    @Test func pdfShowsTwoPagesOnWideViews() async throws {
        let controller = BKReaderController()
        let view = try #require(BKPDFReaderViewBuilder.build(url: try makePDF(), controller: controller))
        let window = try show(view, width: 1000)
        #expect(controller.visiblePages?.book == 1...1)      // the first page alone, as a cover
        controller.nextPage()
        // PDFKit reports the new page on the main queue.
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(controller.visiblePages?.book == 2...3)
        #expect(controller.isAtEnd)

        controller.spreadMode = .never
        window.layoutIfNeeded()
        #expect(controller.visiblePages?.book?.count == 1)
        withExtendedLifetime(window) {}
    }

    /// Handoff #22: `.always` gives an upright iPad two pages, and `visiblePages` a range.
    @Test func pdfShowsTwoPagesOnNarrowViewsWhenAlways() async throws {
        let controller = BKReaderController()
        let view = try #require(BKPDFReaderViewBuilder.build(url: try makePDF(), controller: controller))
        let window = try show(view, width: 744)
        controller.nextPage()
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(controller.visiblePages?.book?.count == 1)

        controller.spreadMode = .always
        window.layoutIfNeeded()
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(controller.visiblePages?.book == 2...3)
        withExtendedLifetime(window) {}
    }

    /// The old Bool setting reads as `.auto` (on) or `.never` (off).
    @Test func savedSpreadSettingCarriesOver() throws {
        let defaults = try #require(UserDefaults(suiteName: "spreads-\(UUID().uuidString)"))
        #expect(defaults.getTextLayout().spreadMode == .auto)
        defaults.set(false, forKey: BKUserPreferences.CacheKey.allowSpreads.rawValue)
        #expect(defaults.getTextLayout().spreadMode == .never)
        defaults.set(true, forKey: BKUserPreferences.CacheKey.allowSpreads.rawValue)
        #expect(defaults.getTextLayout().spreadMode == .auto)
        defaults.set("always", forKey: BKUserPreferences.CacheKey.allowSpreads.rawValue)
        #expect(defaults.getTextLayout().spreadMode == .always)
    }
}

#endif
