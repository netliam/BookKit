//
//  BKCFIConverter.swift
//  BookKit
//
//  Created by Liam Smith-Gales on 11/11/26.
//

import WebKit
import BookKitCore

/// Converts the reader's positions (`coords`, as in `BKReadingPosition` and `BKHighlight`) to EPUB
/// CFIs and back, to sync with readers that use CFIs (foliate-js, epub.js and others).
///
/// Steps are counted in the chapter file as XHTML, as those readers count them, not in the page the
/// reader shows (parsed as HTML, without the book's scripts). Points are matched between the two by
/// their place in the chapter's text.
///
/// It lays the chapter out off screen, so it works without a reader open. It keeps the last
/// chapter loaded: convert a book's highlights chapter by chapter, with one converter.
///
/// ```swift
/// let converter = BKCFIConverter(book: book)
/// let cfi = await converter.cfi(fromCoords: highlight.coords, spineIndex: highlight.spineIndex)
/// let place = await converter.coords(fromCFI: "epubcfi(/6/4[ch1]!/4/2/1:5)")
/// ```
@MainActor
public final class BKCFIConverter {

    private let book: BKEpubBook
    private var webView: WKWebView?
    private var loadedSpineIndex: Int?
    private let loader = BKPageLoader()

    public init(book: BKEpubBook) {
        self.book = book
    }

    /// `epubcfi(/6/N[idref]!…)` for a position (`"a"`) or a highlight range (`"a,b"`).
    public func cfi(fromCoords coords: String, spineIndex: Int) async -> String? {
        guard book.spine.indices.contains(spineIndex), await load(spineIndex),
              let path = try? await webView?.evaluateJavaScriptAsync("coordsToSourceCFI(\(Self.jsLiteral(coords)))"),
              !path.isEmpty else { return nil }
        return "epubcfi(\(Self.spineStep(spineIndex, in: book))!\(path))"
    }

    /// The chapter and coords a CFI points to (a point, or a range as `"a,b"`).
    public func coords(fromCFI cfi: String) async -> (spineIndex: Int, coords: String)? {
        guard let (spineIndex, path) = Self.split(cfi, in: book), await load(spineIndex),
              let coords = try? await webView?.evaluateJavaScriptAsync("sourceCFIToCoords(\(Self.jsLiteral(path)))"),
              !coords.isEmpty else { return nil }
        return (spineIndex, coords)
    }

    // MARK: Package part

    /// The package part of a CFI: `<spine>`'s real step in the OPF, then the itemref's.
    static func spineStep(_ spineIndex: Int, in book: BKEpubBook) -> String {
        "/\(book.spineStep)/\(2 * (spineIndex + 1))[\(book.spine[spineIndex].idref)]"
    }

    /// The spine index (from the idref assertion, else the step number) and the chapter path.
    static func split(_ cfi: String, in book: BKEpubBook) -> (Int, String)? {
        var body = cfi.trimmingCharacters(in: .whitespaces)
        if body.hasPrefix("epubcfi("), body.hasSuffix(")") {
            body = String(body.dropFirst("epubcfi(".count).dropLast())
        }
        guard let bang = body.firstIndex(of: "!") else { return nil }
        let packagePart = body[..<bang]
        let path = String(body[body.index(after: bang)...])
        guard let last = packagePart.split(separator: "/").last else { return nil }
        if let open = last.firstIndex(of: "["), let close = last.firstIndex(of: "]") {
            let idref = String(last[last.index(after: open)..<close])
            if let index = book.spine.firstIndex(where: { $0.idref == idref }) { return (index, path) }
        }
        let number = Int(last.prefix { $0.isNumber }) ?? 0
        let index = number / 2 - 1
        return book.spine.indices.contains(index) ? (index, path) : nil
    }

    // MARK: Loading

    private func load(_ spineIndex: Int) async -> Bool {
        if loadedSpineIndex == spineIndex { return true }
        guard let chapterURL = book.chapterURL(forSpineIndex: spineIndex) else { return false }
        let webView = webView ?? WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        webView.navigationDelegate = loader
        self.webView = webView
        // Same HTML as the reader, so coords mean the same nodes; layout doesn't matter here.
        let html = BKChapterHTMLBuilder.html(pathtofile: chapterURL.path,
                                             userPreferences: BKUserPreferencesMock(),
                                             appearance: BKReaderAppearance(theme: .original, isDark: false),
                                             fixedLayout: book.isFixedLayout(spineIndex: spineIndex))
        guard await loader.load(html, baseURL: chapterURL.deletingLastPathComponent(), in: webView),
              let source = try? String(contentsOf: chapterURL, encoding: .utf8),
              (try? await webView.callAsyncJavaScript("return setCFISource(source)", arguments: ["source": source],
                                                     in: nil, contentWorld: .page)) != nil else {
            loadedSpineIndex = nil
            return false
        }
        loadedSpineIndex = spineIndex
        return true
    }

    private static func jsLiteral(_ string: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [string]),
              let array = String(data: data, encoding: .utf8) else { return "\"\"" }
        return String(array.dropFirst().dropLast())
    }
}
