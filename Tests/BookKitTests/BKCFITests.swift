//
//  BKCFITests.swift
//  BookKit
//
//  Created by Liam Smith-Gales on 11/11/26.
//

import Foundation
import Testing
import WebKit
import BookKitCore
import BookKitParser
@testable import BookKitRendering

extension WebKitBackedTests {

    /// coords ↔ EPUB CFI, for syncing with CFI readers.
    @MainActor
    @Suite("CFI")
    struct BKCFITests {

        private static let util = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Sources/BookKitRendering/Resources/EpubUtil.js").standardizedFileURL

        // body is /4; first <p> /2 (id "one"), second <p> /4.
        private static let body = """
        <p id="one">Hello <b>big</b> world.</p>
        <p>Second paragraph here.</p>
        """

        private func load() async throws -> WKWebView {
            let script = try String(contentsOf: Self.util, encoding: .utf8)
            let html = "<!DOCTYPE html><html><head><script>\(script)</script></head><body>\(Self.body)</body></html>"
            let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
            let loader = NavigationWaiter()
            webView.navigationDelegate = loader
            try await loader.load(html, in: webView)
            return webView
        }

        /// coords of the character `offset` into the text node containing `text`.
        private func coords(of text: String, offset: Int, in webView: WKWebView) async throws -> String {
            try #require(try await webView.evaluateJavaScript("""
            (function () {
                const w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
                let n; while ((n = w.nextNode())) if (n.nodeValue.indexOf('\(text)') >= 0) return getCoordFromNode(n, \(offset));
                return null;
            })()
            """) as? String)
        }

        private func js(_ script: String, _ webView: WKWebView) async throws -> String? {
            try await webView.evaluateJavaScript(script) as? String
        }

        @Test func pointsMatchHandWorkedCFIs() async throws {
            let webView = try await load()
            // "world." is the text after <b>: run 3 of the first <p>; offset 2 is "r".
            let world = try await coords(of: " world.", offset: 3, in: webView)
            #expect(try await js("coordsToCFI('\(world)')", webView) == "/4/2[one]/3:3")
            let hello = try await coords(of: "Hello", offset: 0, in: webView)
            #expect(try await js("coordsToCFI('\(hello)')", webView) == "/4/2[one]/1:0")
            let second = try await coords(of: "Second", offset: 7, in: webView)
            #expect(try await js("coordsToCFI('\(second)')", webView) == "/4/4/1:7")

            // And back.
            #expect(try await js("cfiToCoords('/4/2[one]/3:3')", webView) == world)
            #expect(try await js("cfiToCoords('/4/4/1:7')", webView) == second)
        }

        @Test func rangesUseTheCommonParent() async throws {
            let webView = try await load()
            let start = try await coords(of: "Hello", offset: 2, in: webView)
            let end = try await coords(of: " world.", offset: 3, in: webView)
            let range = try #require(try await js("coordsToCFI('\(start),\(end)')", webView))
            #expect(range == "/4/2[one],/1:2,/3:3")
            #expect(try await js("cfiToCoords('\(range)')", webView) == "\(start),\(end)")
        }

        @Test func highlightWrappersDoNotChangeTheCFI() async throws {
            let webView = try await load()
            let world = try await coords(of: " world.", offset: 3, in: webView)
            // Highlight "wor" across part of the run; the CFI of the same character stays the same.
            _ = try await js("""
            (function () {
                const t = document.querySelector('#one').lastChild;
                const r = document.createRange(); r.setStart(t, 1); r.setEnd(t, 4);
                const s = window.getSelection(); s.removeAllRanges(); s.addRange(r);
                return highlightSelectionInPlace('highlight-highlight', 'h1');
            })()
            """, webView)
            // "r" is now inside the highlight; coords skip wrappers, so they're unchanged, and so is the CFI.
            let marked = try #require(try await js("""
            (function () { const t = document.getElementById('h1').firstChild; return getCoordFromNode(t, 2); })()
            """, webView))
            #expect(marked == world)
            #expect(try await js("cfiToCoords('/4/2[one]/3:3')", webView) == world)
        }

        /// A chapter the reader shows differently from how the file reads as XHTML: a self-closing
        /// `<div/>` (HTML opens a div that swallows the rest), a `<script>` (the reader removes it) and a
        /// table without `<tbody>` (HTML adds one).
        private static let trickyChapter = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>T</title></head>
        <body>
        <div class="top"/>
        <script>var x = "<p>not text</p>";</script>
        <p id="one">Hello <b>big</b> world.</p>
        <table><tr><td>Cell text</td></tr></table>
        <p>Last line.</p>
        </body></html>
        """

        /// MinimalEPUB with its chapter replaced by `chapter`.
        private func book(chapter: String) throws -> BKEpubBook {
            let fixture = try #require(Bundle.module.url(forResource: "MinimalEPUB", withExtension: nil, subdirectory: "Fixtures"))
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.copyItem(at: fixture, to: copy)
            try chapter.write(to: copy.appendingPathComponent("OEBPS/Text/chapter1.xhtml"), atomically: true, encoding: .utf8)
            return try BKEpubParser.parse(from: copy)
        }

        /// The text at coords in the chapter as the reader shows it.
        private func text(at coords: String, in book: BKEpubBook, length: Int) async throws -> String? {
            let chapterURL = try #require(book.chapterURL(forSpineIndex: 0))
            let html = BKChapterHTMLBuilder.html(pathtofile: chapterURL.path, userPreferences: BKUserPreferencesMock(),
                                                 appearance: BKReaderAppearance(theme: .original, isDark: false))
            let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
            let loader = BKPageLoader()
            webView.navigationDelegate = loader
            _ = await loader.load(html, baseURL: chapterURL.deletingLastPathComponent(), in: webView)
            return try await js("""
            (function () { const p = getNodeFromCoordFix('\(coords)', document); const o = parseInt('\(coords)'.split('>').pop(), 10);
              return p ? p.nodeValue.substr(o, \(length)) : null; })()
            """, webView)
        }

        /// CFIs as foliate-js (Grimmory's web reader) counts them in the file, worked out by hand.
        @Test func stepsAreCountedInTheChapterFile() async throws {
            let book = try book(chapter: Self.trickyChapter)
            let converter = BKCFIConverter(book: book)
            let cases = [
                // body: div /2, script /4, p#one /6, table /8, p /10. " world." is the run after <b>: /3, "w" at 1.
                ("epubcfi(/6/2[chapter-one]!/4/6[one]/3:1)", "world"),
                // No <tbody> in the file: table /8 > tr /2 > td /2.
                ("epubcfi(/6/2[chapter-one]!/4/8/2/2/1:0)", "Cell"),
                ("epubcfi(/6/2[chapter-one]!/4/10/1:0)", "Last")
            ]
            for (cfi, expected) in cases {
                let place = try #require(await converter.coords(fromCFI: cfi), "\(cfi)")
                #expect(try await text(at: place.coords, in: book, length: expected.count) == expected, "\(cfi)")
                #expect(await converter.cfi(fromCoords: place.coords, spineIndex: 0) == cfi)
            }

            // A highlight from "big" to "world": a range with the common part first.
            let range = "epubcfi(/6/2[chapter-one]!/4/6[one],/2/1:0,/3:6)"
            let highlight = try #require(await converter.coords(fromCFI: range))
            #expect(await converter.cfi(fromCoords: highlight.coords, spineIndex: 0) == range)
        }

        @Test func converterRoundTripsOnABook() async throws {
            let url = try #require(Bundle.module.url(forResource: "MinimalEPUB", withExtension: nil, subdirectory: "Fixtures"))
            let book = try BKEpubParser.parse(from: url)
            let converter = BKCFIConverter(book: book)
            let idref = book.spine[0].idref
            let cfi = "epubcfi(/6/2[\(idref)]!/4/2/1:3)"
            let place = try #require(await converter.coords(fromCFI: cfi))
            #expect(place.spineIndex == 0)
            #expect(await converter.cfi(fromCoords: place.coords, spineIndex: 0) == cfi)

            // Without the idref, the step number finds the chapter.
            #expect(await converter.coords(fromCFI: "epubcfi(/6/2!/4/2/1:3)")?.coords == place.coords)
            #expect(await converter.coords(fromCFI: "epubcfi(/6/40!/4/2/1:3)") == nil)
        }
    }
}

/// The CFI's spine step comes from where `<spine>` really is in the package, as other readers take it.
@Suite("CFI spine step")
struct BKCFISpineStepTests {

    private func spineStep(packageChildren: String) throws -> Int {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).opf")
        defer { try? FileManager.default.removeItem(at: url) }
        try """
        <?xml version="1.0"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0">\(packageChildren)</package>
        """.write(to: url, atomically: true, encoding: .utf8)
        return try BKOPFParser(opfURL: url).parse().spineStep
    }

    @Test func thirdElementIsSix() throws {
        #expect(try spineStep(packageChildren: "<metadata/><manifest/><spine><itemref idref='a'/></spine>") == 6)
    }

    @Test func elementsBeforeTheSpineMoveIt() throws {
        let children = "<metadata/><manifest/><bindings/><collection role='x'><link href='a'/></collection><spine/>"
        #expect(try spineStep(packageChildren: children) == 10)
    }

    @Test @MainActor func converterUsesTheBooksStep() throws {
        let book = BKEpubBook(packagePath: "", metadata: BKOPFMetadata(), manifest: [],
                              spine: [BKSpineItem(idref: "ch1", linear: true, properties: nil)],
                              toc: [], resourcesRoot: URL(fileURLWithPath: "/"), spineStep: 8)
        #expect(BKCFIConverter.spineStep(0, in: book) == "/8/2[ch1]")
    }
}

extension WebKitBackedTests {

    /// On a spread, each column is a page, and a chapter's last screen may fill only one.
    /// (Columns fill in order, so the last screen's second column may be empty.)
    @MainActor
    @Suite("Spread columns")
    struct BKSpreadColumnTests {

        private static let util = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Sources/BookKitRendering/Resources/EpubUtil.js").standardizedFileURL

        private func counts(paragraphs: Int, ending: String = "") async throws -> (pages: Int, columns: Int) {
            let webView = try await paginated(paragraphs: paragraphs, ending: ending)
            let pages = Int(try #require(try await webView.evaluateJavaScript("getHorizontalPageCount()") as? String)) ?? 0
            let columns = Int(try #require(try await webView.evaluateJavaScript("getColumnCount()") as? String)) ?? 0
            return (pages, columns)
        }

        /// A lead column leaves the first page blank, so the chapter starts on the right-hand page,
        /// and is counted apart from the chapter's own pages.
        @Test func aLeadColumnStartsTheChapterOnTheRight() async throws {
            let plain = try await paginated(paragraphs: 25)
            let led = try await paginated(paragraphs: 25, leadColumn: true)
            let firstText = """
            (function () {
                const range = document.createRange();
                range.selectNodeContents(document.querySelector('p').firstChild);
                return String(range.getClientRects()[0].left + window.scrollX);
            })()
            """
            let plainLeft = Double(try #require(try await plain.evaluateJavaScript(firstText) as? String)) ?? -1
            let ledLeft = Double(try #require(try await led.evaluateJavaScript(firstText) as? String)) ?? -1
            #expect(plainLeft < 450 && ledLeft >= 450, "\(plainLeft), \(ledLeft)")
            let columns = { (webView: WKWebView) in Int(try #require(try await webView.evaluateJavaScript("getColumnCount()") as? String)) ?? 0 }
            #expect(try await columns(led) == (try await columns(plain)) + 1)
        }

        private func paginated(paragraphs: Int, ending: String = "", width: CGFloat = 900,
                               leadColumn: Bool = false) async throws -> WKWebView {
            let script = try String(contentsOf: Self.util, encoding: .utf8)
            let body = String(repeating: "<p>The lighthouse keeper wrote in the log every night, whatever the weather.</p>",
                              count: paragraphs) + ending
            let html = """
            <!DOCTYPE html><html><head><meta name='viewport' content='width=device-width'>
            <script>window.bkSpreadMode = "auto";</script><script>\(script)</script></head><body>\(body)</body></html>
            """
            let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: width, height: 600))
            let loader = BKPageLoader()
            webView.navigationDelegate = loader
            _ = await loader.load(html, baseURL: FileManager.default.temporaryDirectory, in: webView)
            _ = try await webView.evaluateJavaScript("window.bkLeadColumn = \(leadColumn); applyHorizontalPagination()")
            return webView
        }

        /// Columns fill to the bottom before the next starts, rather than the text being spread evenly
        /// over every column (which leaves them all short), and no blank page is left at the end.
        @Test func columnsFillToTheBottom() async throws {
            for paragraphs in [25, 40, 70] {
                let webView = try await paginated(paragraphs: paragraphs, width: 600)
                let result = try #require(try await webView.evaluateJavaScript("""
                (function () {
                    let bottom = 0, right = 0;
                    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
                    let n;
                    while ((n = walker.nextNode())) {
                        const range = document.createRange(); range.selectNodeContents(n);
                        for (const r of range.getClientRects()) {
                            if (r.left < window.innerWidth) bottom = Math.max(bottom, r.bottom);
                            right = Math.max(right, r.right + window.scrollX);
                        }
                    }
                    return [bottom, window.innerHeight, right, document.documentElement.scrollWidth].join(',');
                })()
                """) as? String).split(separator: ",").compactMap { Double($0) }
                #expect(result[0] > result[1] - 80, "first column ends at \(result[0]) of \(result[1])")
                #expect(result[3] - result[2] < 600, "a blank page after the text")
            }
        }

        /// A picture alone in the last column is a page of its own, though no text reaches it.
        @Test func aPictureInTheLastColumnIsAPage() async throws {
            let picture = "<div style='-webkit-column-break-before: always; break-before: column'><svg width='100' height='100'></svg></div>"
            let result = try await counts(paragraphs: 2, ending: picture)
            #expect(result.columns == 2 * result.pages)
        }

        @Test func longChapterCountsColumns() async throws {
            let result = try await counts(paragraphs: 120)
            #expect(result.pages > 1)
            #expect(result.columns >= 2 * result.pages - 1 && result.columns <= 2 * result.pages)
        }
    }
}
