//
//  BKEpubBookTests.swift
//  BookKit
//

import Foundation
import Testing
import BookKitCore
@testable import BookKitRendering

/// Resolving chapters and TOC links against the manifest.
@Suite("BKEpubBook")
struct BKEpubBookTests {

    private func book(hrefs: [String], toc: [BKTocNode] = []) -> BKEpubBook {
        let ids = hrefs.indices.map { "c\($0)" }
        return BKEpubBook(packagePath: "OEBPS/content.opf",
                          metadata: BKOPFMetadata(),
                          manifest: zip(ids, hrefs).map { BKManifestItem(id: $0, href: $1, mediaType: "application/xhtml+xml") },
                          spine: ids.map { BKSpineItem(idref: $0, linear: true) },
                          toc: toc,
                          resourcesRoot: URL(fileURLWithPath: "/books/b"))
    }

    @Test func tocLinksPreferExactFileOverSubstring() {
        let book = book(hrefs: ["1.xhtml", "11.xhtml"],
                        toc: [BKTocNode(label: "Eleven", href: "11.xhtml#top", children: []),
                              BKTocNode(label: "One", href: "1.xhtml", children: [])])
        #expect(book.spineIndex(forTOCHref: "11.xhtml#top") == 1)
        #expect(book.spineIndex(forTOCHref: "../Text/11.xhtml") == 1)
        #expect(book.spineIndex(forTOCHref: "1.xhtml") == 0)
        #expect(book.tocNode(forSpineIdRef: "c1")?.label == "Eleven")
        #expect(book.tocNode(forSpineIdRef: "c0")?.label == "One")
    }

    @Test func aLongContentsResolvesQuickly() {
        let hrefs = (0..<400).map { "Text/ch\($0).xhtml" }
        let toc = hrefs.flatMap { href in (0..<10).map { BKTocNode(label: href, href: "../\(href)#s\($0)", children: []) } }
        let book = book(hrefs: hrefs, toc: toc)
        let start = Date()
        let entries = BKContentsEntry.entries(for: book)
        #expect(Date().timeIntervalSince(start) < 2)
        #expect(entries.count == 4000)
        #expect(entries[2345].spineIndex == 234)
        #expect(entries[2345].fragment == "s5")
    }

    @Test func percentEncodedManifestHrefsResolveToTheRealFile() throws {
        let book = book(hrefs: ["Text/My%20Ch.xhtml"])
        let url = try #require(book.chapterURL(forSpineIndex: 0))
        #expect(url.path == "/books/b/OEBPS/Text/My Ch.xhtml")
        #expect(book.spineIndex(forChapterURL: URL(fileURLWithPath: "/books/b/OEBPS/Text/My Ch.xhtml")) == 0)
    }
}
