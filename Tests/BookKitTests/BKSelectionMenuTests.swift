//
//  BKSelectionMenuTests.swift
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
import BookKitParser
@testable import BookKitRendering

/// Highlight styles and the Books-style selection menu.
@Suite("Selection menu")
struct BKSelectionMenuTests {

    @Test func highlightsSavedBeforeStylesKeepTheirLook() throws {
        // A highlight and a note as stored before `style` existed.
        let json = """
        [{"uuid":"a","bookId":"b","chapterId":"c","spineIndex":0,"type":"H","text":"t","coords":"1|0",
          "note":"","chapterTitle":"","dateCreated":0,"dateUpdated":0},
         {"uuid":"n","bookId":"b","chapterId":"c","spineIndex":0,"type":"N","text":"t","coords":"1|0",
          "note":"x","chapterTitle":"","dateCreated":0,"dateUpdated":0}]
        """
        let marks = try JSONDecoder().decode([BKHighlight].self, from: Data(json.utf8))
        #expect(marks.map(\.annotationStyle) == [.highlight, .underline])
        #expect(marks.map(\.color) == ["#FFEB6B", "#F02814"])
    }

    @Test func highlightsSavedWithAColorNameKeepIt() throws {
        // Before styles and colors were separate, `style` held one of BKHighlightStyle's names.
        let json = """
        [{"uuid":"a","bookId":"b","chapterId":"c","spineIndex":0,"type":"H","text":"t","coords":"1|0",
          "note":"","chapterTitle":"","style":"purple","dateCreated":0,"dateUpdated":0},
         {"uuid":"u","bookId":"b","chapterId":"c","spineIndex":0,"type":"H","text":"t","coords":"1|0",
          "note":"","chapterTitle":"","style":"underline","dateCreated":0,"dateUpdated":0}]
        """
        let marks = try JSONDecoder().decode([BKHighlight].self, from: Data(json.utf8))
        #expect(marks.map(\.annotationStyle) == [.highlight, .underline])
        #expect(marks.map(\.color) == ["#D6B8F5", "#F02814"])
    }

    @Test func styleAndAnyColorSurviveEncodingUnchanged() throws {
        let highlight = BKHighlight(uuid: "a", bookId: "b", chapterId: "c", spineIndex: 0, type: .highlight,
                                    text: "t", coords: "1|0", annotationStyle: .squiggly, color: "#dc143c")
        let data = try JSONEncoder().encode(highlight)
        let decoded = try JSONDecoder().decode(BKHighlight.self, from: data)
        #expect(decoded == highlight)
        #expect(decoded.color == "#dc143c")
        #expect(decoded.annotationStyle.cssClass == "highlight-squiggly")
        #expect(String(decoding: data, as: UTF8.self).contains("\"style\"") == false)
    }

    @Test func everyStyleHasAStylesheetClassAndSymbol() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("../../Sources/BookKitRendering/Resources/Style.css")
        let css = try String(contentsOf: url, encoding: .utf8)
        for style in BKAnnotationStyle.allCases {
            #expect(css.contains(".\(style.cssClass)"), "Missing \(style.cssClass)")
            #expect(UIImage(systemName: style.systemImage) != nil, "Missing symbol \(style.systemImage)")
        }
    }

    @Test func hexColorsParse() {
        #expect(UIColor(hex: "#DC143C") == UIColor(red: 220 / 255, green: 20 / 255, blue: 60 / 255, alpha: 1))
        #expect(UIColor(hex: "fff") == UIColor(red: 1, green: 1, blue: 1, alpha: 1))
        #expect(UIColor(hex: "#12345") == nil)
        #expect(UIColor(hex: "red") == nil)
    }

    @Test @MainActor func lookUpKeepsSystemCommandsExceptWebSearch() {
        let lookUp = UICommand(title: "Look Up", action: NSSelectorFromString("_define:"))
        let translate = UICommand(title: "Translate", action: NSSelectorFromString("_translate:"))
        let searchWeb = UICommand(title: "Search Web", action: NSSelectorFromString("_searchWeb:"))
        let menu = UIMenu(children: [lookUp, translate, searchWeb])
        let kept = BKWebView.lookUpCommands(in: menu).compactMap { ($0 as? UICommand)?.title }
        #expect(kept == ["Look Up", "Translate"])
    }

    @Test @MainActor func mergedHighlightsKeepTheirNotesInOrder() {
        func mark(_ note: String) -> BKHighlight {
            BKHighlight(uuid: UUID().uuidString, bookId: "b", chapterId: "c", spineIndex: 0,
                        type: .note, text: "t", coords: "1|0", note: note)
        }
        #expect(BKWebView.mergedNote([mark("First."), mark("  "), mark("Second.")]) == "First.\n\nSecond.")
        #expect(BKWebView.mergedNote([]) == "")
    }

    @Test @MainActor func searchFromTheMenuOpensTheBookSearch() throws {
        let url = try #require(Bundle.module.url(forResource: "MinimalEPUB", withExtension: nil, subdirectory: "Fixtures"))
        let book = try BKEpubParser.parse(from: url)
        let reader = BKReaderViewModel(book: book,
                                       spineIndex: 0,
                                       userPreferencesProtocol: BKUserPreferencesMock(),
                                       delegate: nil)
        reader.handle(.searchBook(query: "chapter"), chapterURL: nil)
        #expect(reader.showSearch)
        #expect(reader.searchViewModel.query == "chapter")
    }
}

extension WebKitBackedTests {

    @MainActor
    @Suite("Selection menu layout")
    struct BKSelectionMenuLayoutTests {

        @Test func menuMatchesBooks() {
            let webView = BKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 480),
                                    configuration: WKWebViewConfiguration())
            let translate = UICommand(title: "Translate", action: NSSelectorFromString("_translate:"))
            let sections = webView.selectionMenuElements(systemLookUp: [translate]).compactMap { $0 as? UIMenu }
            #expect(sections.count == 3)
            // Swatches are image-only, named for VoiceOver.
            #expect(sections[0].children.allSatisfy { $0.title.isEmpty && $0.image != nil })
            #expect(sections[0].children.map(\.accessibilityLabel) == ["Yellow", "Green", "Blue", "Pink", "Purple", "Underline"])
            let titles = sections.dropFirst().map { $0.children.map(\.title) }
            #expect(titles == [
                ["Add Note"],
                ["Translate", "Search", "Copy", "Share…"]
            ])
            #expect(sections.allSatisfy { $0.options.contains(.displayInline) })
            if #available(iOS 17.0, *) {
                #expect(sections[0].options.contains(.displayAsPalette))
            }
        }

        @Test func tappedHighlightMenuMatchesBooks() {
            let webView = BKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 480),
                                    configuration: WKWebViewConfiguration())
            var highlight = BKHighlight(uuid: "h", bookId: "b", chapterId: "c", spineIndex: 0,
                                        type: .highlight, text: "t", coords: "1|0", style: .green)
            var sections = webView.highlightMenuElements(for: highlight).compactMap { $0 as? UIMenu }
            #expect(sections.count == 4)
            // The current color is marked (with a checked swatch, and for VoiceOver).
            #expect(sections[0].children.map(\.accessibilityLabel) == ["Yellow", "Green, current", "Blue", "Pink", "Purple", "Underline"])
            #expect(sections.dropFirst().map { $0.children.map(\.title) } == [
                ["Add Note"],
                ["Copy", "Share…"],
                ["Delete Highlight"]
            ])

            highlight.note = "Thought"
            sections = webView.highlightMenuElements(for: highlight).compactMap { $0 as? UIMenu }
            #expect(sections[1].children.map(\.title) == ["Edit Note"])
            #expect(sections[3].children.map(\.title) == ["Delete Highlight and Note"])
        }

        private static let grimmory: [BKHighlightPalette] = [
            BKHighlightPalette(style: .highlight, colors: [("Yellow", "#FACC15"), ("Green", "#4ADE80"), ("Blue", "#38BDF8"),
                                                           ("Pink", "#F472B6"), ("Orange", "#FB923C")]),
            BKHighlightPalette(style: .underline, colors: [("Dark Gold", "#B8860B"), ("Forest Green", "#228B22")]),
            BKHighlightPalette(style: .squiggly, colors: [("Crimson", "#DC143C"), ("Dodger Blue", "#1E90FF")]),
            BKHighlightPalette(style: .strikethrough, colors: [("Dark Orange", "#FF8C00"), ("Crimson", "#DC143C")])
        ]

        private func webView(_ configure: (inout BKReaderConfiguration) -> Void) -> (BKWebView, BKReaderConfiguration) {
            var configuration = BKReaderConfiguration()
            configuration.defaults = UserDefaults(suiteName: "BKMenuTests-\(UUID().uuidString)")!
            configure(&configuration)
            let webView = BKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 480), configuration: WKWebViewConfiguration())
            webView.viewModel = BKMenuWebViewModelMock(configuration: configuration)
            return (webView, configuration)
        }

        @Test func hostPalettesShowTheCurrentStyleWithASwitcher() throws {
            let (webView, configuration) = webView { $0.highlightMenu.palettes = Self.grimmory }
            configuration.defaults.setLastHighlight(style: .squiggly, color: "#1E90FF")
            let sections = webView.selectionMenuElements(systemLookUp: []).compactMap { $0 as? UIMenu }
            #expect(sections[0].children.map(\.accessibilityLabel) == ["Crimson", "Dodger Blue"])
            let style = try #require(sections[1].children.first as? UIMenu)
            #expect(style.title == "Style")
            #expect(style.children.map(\.title) == ["Highlight", "Underline", "Strikethrough"])
            #expect((style.children[2] as? UIMenu)?.children.map(\.title) == ["Dark Orange", "Crimson"])
            // Add Note uses the last style and color.
            #expect(webView.currentLook() == (.squiggly, "#1E90FF"))
        }

        @Test func aTappedHighlightShowsItsOwnStyleAndColor() throws {
            let (webView, _) = webView { $0.highlightMenu.palettes = Self.grimmory }
            let highlight = BKHighlight(uuid: "h", bookId: "b", chapterId: "c", spineIndex: 0, type: .highlight,
                                        text: "t", coords: "1|0", annotationStyle: .strikethrough, color: "#dc143c")
            let sections = webView.highlightMenuElements(for: highlight).compactMap { $0 as? UIMenu }
            #expect(sections[0].children.map(\.accessibilityLabel) == ["Dark Orange", "Crimson, current"])
            let style = try #require(sections[1].children.first as? UIMenu)
            #expect(style.children.map(\.title) == ["Highlight", "Underline", "Squiggly"])
        }

        @Test func hostChoosesActionsAndOrder() {
            let custom = BKCustomHighlightAction(title: "Send to Notebook", systemImage: "book") { _ in }
            let (webView, _) = webView {
                $0.highlightMenu.palettes = []
                $0.highlightMenu.selectionActions = [.copy, .custom(custom), .delete, .note]
                $0.highlightMenu.highlightActions = [.delete, .custom(custom)]
            }
            let selection = webView.selectionMenuElements(systemLookUp: []).compactMap { $0 as? UIMenu }
            // No palettes: no color row. Delete doesn't apply to a selection.
            #expect(selection.map { $0.children.map(\.title) } == [["Copy", "Send to Notebook"], ["Add Note"]])
            let highlight = BKHighlight(uuid: "h", bookId: "b", chapterId: "c", spineIndex: 0,
                                        type: .highlight, text: "t", coords: "1|0")
            let tapped = webView.highlightMenuElements(for: highlight).compactMap { $0 as? UIMenu }
            #expect(tapped.map { $0.children.map(\.title) } == [["Delete Highlight"], ["Send to Notebook"]])
        }

        @Test func customActionsGetTheHighlightAndItsPlace() async throws {
            let (webView, _) = webView { _ in }
            let highlight = BKHighlight(uuid: "h", bookId: "b", chapterId: "c", spineIndex: 2, type: .note,
                                        text: "Call me Ishmael.", coords: "0000001>0000002|0000000,0000001>0000002|0000016")
            let context = await withCheckedContinuation { (done: CheckedContinuation<BKHighlightActionContext, Never>) in
                webView.run(BKCustomHighlightAction(title: "Translate") { done.resume(returning: $0) }, on: highlight)
            }
            #expect(context.text == "Call me Ishmael.")
            #expect(context.spineIndex == 2)
            #expect(context.coords == highlight.coords)
            #expect(context.highlight == highlight)
        }

        @Test func lookUpFallsBackWhenTheSystemHasNone() {
            let webView = BKWebView(frame: .zero, configuration: WKWebViewConfiguration())
            let sections = webView.selectionMenuElements(systemLookUp: []).compactMap { $0 as? UIMenu }
            #expect(sections[2].children.map(\.title) == ["Look Up", "Search", "Copy", "Share…"])
        }
    }
}

extension WebKitBackedTests {

    /// Saved highlights are redrawn from coordinates taken while other highlights were already in
    /// the page; colored ones must be skipped like yellow ones, or later coords point elsewhere.
    @MainActor
    @Suite("Highlight colors JS")
    struct BKHighlightColorsJSTests {

        private static let resources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("../../Sources/BookKitRendering/Resources")
            .standardizedFileURL

        private static let simpleBody = "<p>Alpha beta gamma delta epsilon.</p>"

        /// A section of the accessibility test book, where the bug was seen on device.
        private static let bookBody = """
        <section>
          <h2>Performing the tests </h2>
          <p>The Reading Systems will be evaluated by various testers using different combinations of platforms and assistive technologies. There will be different sets of test results for each combination. Testers may perform the tests given in this
            book using keyboard, mouse or touch/gestures as input.</p>
          <p>Each test includes a description of its purpose.</p>
        </section>
        """

        private func loadPage(body: String = simpleBody) async throws -> WKWebView {
            let util = try String(contentsOf: Self.resources.appendingPathComponent("EpubUtil.js"), encoding: .utf8)
            // Like an EPUB chapter: the XML declaration (parsed as a comment) and doctype come before <html>.
            let html = """
            <?xml version="1.0" encoding="utf-8"?>
            <!DOCTYPE html>
            <html><head><script>\(util)</script></head><body>\(body)</body></html>
            """
            let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
            let loader = NavigationWaiter()
            webView.navigationDelegate = loader
            try await loader.load(html, in: webView)
            return webView
        }

        /// Selects `word` in whichever text node holds it, as the reader does before highlighting.
        private func select(_ word: String, in webView: WKWebView) async throws {
            _ = try await webView.evaluateJavaScript("""
            (function () {
                const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
                let node;
                while ((node = walker.nextNode())) {
                    const start = node.nodeValue.indexOf('\(word)');
                    if (start < 0) continue;
                    const range = document.createRange();
                    range.setStart(node, start);
                    range.setEnd(node, start + \(word.count));
                    const selection = window.getSelection();
                    selection.removeAllRanges();
                    selection.addRange(range);
                    return 'ok';
                }
                return 'missing';
            })()
            """)
        }

        private struct Saved {
            let uuid: String
            let coords: String
            let cssClass: String
            let text: String
        }

        private func highlight(_ word: String, style: BKHighlightStyle, in webView: WKWebView) async throws -> Saved {
            try await select(word, in: webView)
            return try await highlightSelection(style: style, in: webView)
        }

        /// Highlights the current selection like `BKWebView.saveSelection`: coords, text, then draw.
        private func highlightSelection(style: BKHighlightStyle, in webView: WKWebView) async throws -> Saved {
            let coords = try #require(try await webView.evaluateJavaScript("getCoordsFromSelection()") as? String)
            let text = try #require(try await webView.evaluateJavaScript("window.getSelection().toString()") as? String)
            let id = UUID().uuidString
            let uuid = try #require(try await webView.evaluateJavaScript("highlightSelectionInPlace('\(style.cssClass)', '\(id)')") as? String)
            _ = try await webView.evaluateJavaScript("window.getSelection().removeAllRanges(); 'ok'")
            return Saved(uuid: uuid, coords: coords, cssClass: style.cssClass,
                         text: text.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        private func redraw(_ marks: [Saved], in webView: WKWebView) async throws {
            for saved in marks.sorted(by: { $0.coords > $1.coords }) {
                let text = saved.text.replacingOccurrences(of: "\n", with: "\\n")
                let js = "highlightCoords('\(saved.coords)', '\(saved.cssClass)', '\(saved.uuid)', '\(text)')"
                _ = try await webView.evaluateJavaScript(js)
            }
        }

        /// The highlight's class and text across all its parts, as "class:text".
        private func drawn(_ uuid: String, in webView: WKWebView) async throws -> String? {
            try await webView.evaluateJavaScript("""
            (function () {
                const parts = Array.from(document.querySelectorAll('[data-bk-highlight="\(uuid)"]'));
                if (!parts.length) return null;
                const classes = Array.from(new Set(parts.map(function (p) { return p.className; })));
                return classes.join('|') + ':' + parts.map(function (p) { return p.textContent; }).join(' ');
            })()
            """) as? String
        }

        /// Selects from `start` to `end`, which may be in different paragraphs.
        private func select(from start: String, to end: String, in webView: WKWebView) async throws {
            _ = try await webView.evaluateJavaScript("""
            (function () {
                function find(word, fromEnd) {
                    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
                    let node;
                    while ((node = walker.nextNode())) {
                        const at = node.nodeValue.indexOf(word);
                        if (at >= 0) return [node, fromEnd ? at + word.length : at];
                    }
                    return null;
                }
                const a = find('\(start)', false), b = find('\(end)', true);
                const range = document.createRange();
                range.setStart(a[0], a[1]);
                range.setEnd(b[0], b[1]);
                const selection = window.getSelection();
                selection.removeAllRanges();
                selection.addRange(range);
                return 'ok';
            })()
            """)
        }

        private func text(of webView: WKWebView) async throws -> String? {
            try await webView.evaluateJavaScript("document.body.innerHTML") as? String
        }

        @Test func colorsAndNotesRedrawWhereTheyWereMade() async throws {
            let live = try await loadPage()
            let green = try await highlight("beta", style: .green, in: live)
            let note = try await highlight("delta", style: .underline, in: live)
            let purple = try await highlight("Alpha", style: .purple, in: live)

            // Reopen the chapter and redraw from the saved coords, last first, like `loadHighlights`.
            let reopened = try await loadPage()
            try await redraw([green, note, purple], in: reopened)
            #expect(try await drawn(green.uuid, in: reopened) == "highlight-highlight:beta")
            #expect(try await drawn(note.uuid, in: reopened) == "highlight-underline:delta")
            #expect(try await drawn(purple.uuid, in: reopened) == "highlight-highlight:Alpha")
        }

        @Test func severalMarksInOneBookParagraphRedrawInPlace() async throws {
            let live = try await loadPage(body: Self.bookBody)
            let marks = [
                try await highlight("testers", style: .green, in: live),
                try await highlight("platforms", style: .purple, in: live),
                try await highlight("assistive", style: .underline, in: live)
            ]
            let reopened = try await loadPage(body: Self.bookBody)
            try await redraw(marks, in: reopened)
            for saved in marks {
                #expect(try await drawn(saved.uuid, in: reopened) == "\(saved.cssClass):\(saved.text)", "\(saved.text) at \(saved.coords)")
            }
        }

        @Test func highlightAcrossParagraphsKeepsThemApartAndRedraws() async throws {
            let live = try await loadPage(body: Self.bookBody)
            let before = try await live.evaluateJavaScript("document.querySelectorAll('p').length") as? Int
            try await select(from: "combination.", to: "Each test", in: live)
            let saved = try await highlightSelection(style: .blue, in: live)
            #expect(saved.text.contains("\n"))
            #expect(try await live.evaluateJavaScript("document.querySelectorAll('p').length") as? Int == before)
            // The text after the selection isn't highlighted.
            let livePart = try #require(try await drawn(saved.uuid, in: live))
            #expect(livePart.hasPrefix("highlight-highlight:combination."))
            #expect(livePart.hasSuffix("Each test"))

            // A highlight in a later paragraph, made after the long one, still lands in place.
            let later = try await highlight("purpose", style: .yellow, in: live)

            let reopened = try await loadPage(body: Self.bookBody)
            try await redraw([saved, later], in: reopened)
            #expect(try await drawn(saved.uuid, in: reopened) == livePart)
            #expect(try await drawn(later.uuid, in: reopened) == "highlight-highlight:purpose")
        }

        @Test func overlappingSelectionIsRefused() async throws {
            let webView = try await loadPage()
            _ = try await highlight("beta", style: .green, in: webView)
            try await select(from: "Alpha", to: "gamma", in: webView)
            let result = try await webView.evaluateJavaScript("highlightSelectionInPlace('highlight-highlight', 'x')")
            #expect(result as? String == nil)
            #expect(try await drawn("x", in: webView) == nil)
        }

        @Test func overlappingSelectionMergesWithTheHighlightsItTouches() async throws {
            let webView = try await loadPage()
            let beta = try await highlight("beta", style: .green, in: webView)
            let gammaDelta = try await { () async throws -> Saved in
                try await select(from: "gamma", to: "delta", in: webView)
                return try await highlightSelection(style: .pink, in: webView)
            }()

            // A selection from "Alpha" into "gamma" touches both.
            try await select(from: "Alpha", to: "gam", in: webView)
            let raw = try #require(try await webView.evaluateJavaScript("expandSelectionOverHighlights()") as? String)
            let removed = try JSONDecoder().decode([String].self, from: Data(raw.utf8))
            #expect(Set(removed) == [beta.uuid, gammaDelta.uuid])
            let merged = try await highlightSelection(style: .yellow, in: webView)
            #expect(merged.text == "Alpha beta gamma delta", "widened to cover both")
            #expect(try await drawn(merged.uuid, in: webView) == "highlight-highlight:Alpha beta gamma delta")
            #expect(try await drawn(beta.uuid, in: webView) == nil)
            #expect(try await drawn(gammaDelta.uuid, in: webView) == nil)

            // It redraws in place from its saved coords.
            let reopened = try await loadPage()
            try await redraw([merged], in: reopened)
            #expect(try await drawn(merged.uuid, in: reopened) == "highlight-highlight:Alpha beta gamma delta")
        }

        @Test func selectionWithoutHighlightsIsLeftAlone() async throws {
            let webView = try await loadPage()
            try await select(from: "beta", to: "gamma", in: webView)
            #expect(try await webView.evaluateJavaScript("expandSelectionOverHighlights()") as? String == "[]")
            #expect(try await webView.evaluateJavaScript("window.getSelection().toString()") as? String == "beta gamma")
        }

        @Test func deletingRestoresThePageForLaterCoords() async throws {
            let webView = try await loadPage(body: Self.bookBody)
            let original = try await text(of: webView)
            try await select(from: "different", to: "Each", in: webView)
            let long = try await highlightSelection(style: .pink, in: webView)
            _ = try await webView.evaluateJavaScript("removeHighlightById('\(long.uuid)')")
            #expect(try await drawn(long.uuid, in: webView) == nil)
            #expect(try await text(of: webView) == original)
            #expect(try await webView.evaluateJavaScript("""
            (function () {
                const p = document.querySelector('p');
                return Array.from(p.childNodes).filter(function (n) { return n.nodeType === 3; }).length;
            })()
            """) as? Int == 1)

            // Coords taken now match a freshly opened chapter.
            let later = try await highlight("assistive", style: .underline, in: webView)
            let reopened = try await loadPage(body: Self.bookBody)
            try await redraw([later], in: reopened)
            #expect(try await drawn(later.uuid, in: reopened) == "highlight-underline:assistive")
        }

        @Test func restyleAndNoteMarkerApplyToEveryPart() async throws {
            let webView = try await loadPage(body: Self.bookBody)
            try await select(from: "combination.", to: "Each test", in: webView)
            let saved = try await highlightSelection(style: .yellow, in: webView)
            _ = try await webView.evaluateJavaScript("setHighlightStyleById('\(saved.uuid)', 'highlight-squiggly', '#DC143C')")
            #expect(try await drawn(saved.uuid, in: webView)?.hasPrefix("highlight-squiggly:") == true)
            let colors = try await webView.evaluateJavaScript("""
            Array.from(document.querySelectorAll('[data-bk-highlight="\(saved.uuid)"]'))
                .map(function (p) { return p.style.getPropertyValue('--bk-hl'); }).join(',')
            """) as? String
            #expect(colors?.split(separator: ",").allSatisfy { $0 == "#DC143C" } == true)

            let markers = """
            (function () {
                const parts = Array.from(document.querySelectorAll('[data-bk-highlight="\(saved.uuid)"]'));
                return parts.map(function (p) { return p.hasAttribute('data-bk-note') ? '1' : '0'; }).join('');
            })()
            """
            _ = try await webView.evaluateJavaScript("setHighlightNoteById('\(saved.uuid)', true)")
            let marked = try #require(try await webView.evaluateJavaScript(markers) as? String)
            #expect(marked.hasSuffix("1") && marked.dropLast().allSatisfy { $0 == "0" })
            _ = try await webView.evaluateJavaScript("setHighlightNoteById('\(saved.uuid)', false)")
            #expect(try await webView.evaluateJavaScript(markers) as? String == String(repeating: "0", count: marked.count))
        }

        @Test func redrawingAHighlightAlreadyShownChangesNothing() async throws {
            let webView = try await loadPage()
            let saved = try await highlight("gamma", style: .purple, in: webView)
            let html = try await text(of: webView)
            try await redraw([saved], in: webView)
            #expect(try await text(of: webView) == html)
        }

        @Test func tapsOnAHighlightAreRecognized() async throws {
            let webView = try await loadPage()
            let saved = try await highlight("gamma", style: .purple, in: webView)
            let point = try #require(try await webView.evaluateJavaScript("""
            (function () {
                const r = document.getElementById('\(saved.uuid)').getBoundingClientRect();
                return [r.left + r.width / 2, r.top + r.height / 2];
            })()
            """) as? [Double])
            #expect(try await webView.evaluateJavaScript("isHighlightAtPoint(\(point[0]), \(point[1]))") as? String == "true")
            #expect(try await webView.evaluateJavaScript("isHighlightAtPoint(\(point[0]), 400)") as? String == "false")
        }
    }
}

/// Add Note highlights in the last color used, like Books, instead of always underlining.
@Suite("Note colors", .serialized)
struct BKNoteColorTests {

    @Test @MainActor func lastColorIsRememberedPerStyle() throws {
        let defaults = try #require(UserDefaults(suiteName: "BKNoteColorTests-\(UUID().uuidString)"))
        #expect(defaults.getLastAnnotationStyle() == nil)
        defaults.setLastHighlight(style: .highlight, color: "#D6B8F5")
        defaults.setLastHighlight(style: .squiggly, color: "#DC143C")
        #expect(defaults.getLastAnnotationStyle() == .squiggly)
        #expect(defaults.getLastHighlightColor(for: .highlight) == "#D6B8F5")
        #expect(defaults.getLastHighlightColor(for: .squiggly) == "#DC143C")
        #expect(defaults.getLastHighlightColor(for: .underline) == nil)
    }

    @Test @MainActor func olderVersionsLastColorIsRead() throws {
        let defaults = try #require(UserDefaults(suiteName: "BKNoteColorTests-\(UUID().uuidString)"))
        defaults.set("green", forKey: "DCLastHighlightStyle")
        #expect(defaults.getLastAnnotationStyle() == .highlight)
        #expect(defaults.getLastHighlightColor(for: .highlight) == "#C0ED72")
    }

    @Test func notesSavedAsUnderlinesKeepThem() {
        // Notes made before this change were stored with the underline style.
        let old = BKHighlight(uuid: "n", bookId: "b", chapterId: "c", spineIndex: 0, type: .note,
                              text: "t", coords: "1|0", style: .underline)
        #expect(old.annotationStyle == .underline)
        let colored = BKHighlight(uuid: "m", bookId: "b", chapterId: "c", spineIndex: 0, type: .note,
                                  text: "t", coords: "1|0", style: .green)
        #expect(colored.annotationStyle == .highlight && colored.color == "#C0ED72")
    }
}

/// Share from a selection or a highlight sends the passage with the book's title, like ⋯ → Share.
@Suite("Sharing a passage")
struct BKShareTextTests {
    @Test func quotesThePassageThenTitleAndAuthor() throws {
        let url = try #require(Bundle.module.url(forResource: "MinimalEPUB", withExtension: nil, subdirectory: "Fixtures"))
        let book = try BKEpubParser.parse(from: url)
        var byline = book.bookTitle
        if let author = book.metadata.creators.first, !author.isEmpty { byline += " by \(author)" }
        #expect(book.shareText(quoting: "Call me Ishmael.") == "“Call me Ishmael.”\n\n\(byline)")
        #expect(book.shareText(quoting: nil) == byline)
        #expect(book.shareText(quoting: "") == byline)
    }
}

extension BKHighlightStyle {
    /// The class these tests draw a kit color with (the color itself doesn't change coords).
    var cssClass: String { annotationStyle.cssClass }
}

@MainActor
final class BKMenuWebViewModelMock: BKWebViewModelProtocol {
    let configuration: BKReaderConfiguration
    var refresh: (() -> Void)?
    let currentBookId = "b"
    let currentChapterId = "c"
    let currentSpineIndex = 0
    let currentBook: BKEpubBook? = nil

    init(configuration: BKReaderConfiguration) {
        self.configuration = configuration
    }

    func showNoote(highlight: BKHighlight) {}
    func searchBook(for text: String) {}
    func openLink(_ url: URL) {}
    func saveHighlight(_ highlight: BKHighlight) async {}
    func loadHighlights() async -> [BKHighlight] { [] }
    func deleteHighlight(uuid: String) async {}
}

#endif
