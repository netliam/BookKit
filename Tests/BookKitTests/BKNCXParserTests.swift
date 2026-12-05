//
//  BKNCXParserTests.swift
//  BookKit
//
//  Created by Liam Smith-Gales on 11/11/26.
//

import Foundation
import Testing
import BookKitCore
@testable import BookKitParser

/// EPUB 2 tables of contents (toc.ncx).
@Suite("NCX table of contents")
struct BKNCXParserTests {
    @Test func readsTitlesLinksAndNesting() throws {
        let ncx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
          <navMap>
            <navPoint id="p1" playOrder="1">
              <navLabel><text>Chapter One</text></navLabel>
              <content src="Text/ch1.xhtml"/>
              <navPoint id="p1a" playOrder="2">
                <navLabel><text> Part &amp; Parcel </text></navLabel>
                <content src="Text/ch1.xhtml#part"/>
              </navPoint>
            </navPoint>
            <navPoint id="p2" playOrder="3">
              <navLabel><text>Chapter Two</text></navLabel>
              <content src="Text/ch2.xhtml"/>
            </navPoint>
          </navMap>
        </ncx>
        """
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("toc-\(UUID().uuidString).ncx")
        try Data(ncx.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let toc = try BKNCXParser().parse(ncxURL: url)
        #expect(toc.map(\.label) == ["Chapter One", "Chapter Two"])
        #expect(toc.map(\.href) == ["Text/ch1.xhtml", "Text/ch2.xhtml"])
        #expect(toc.first?.children.map(\.label) == ["Part & Parcel"])
        #expect(toc.first?.children.first?.href == "Text/ch1.xhtml#part")
        #expect(toc.last?.children.isEmpty == true)
    }

    /// EPUB 3 nav: an item without a link keeps its text label when it has nested items.
    @Test func navItemWithoutLinkKeepsItsLabel() throws {
        let nav = """
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><body>
        <nav epub:type="toc"><ol>
          <li><span>Part I</span><ol><li><a href="c1.xhtml">Ch 1</a></li></ol></li>
        </ol></nav></body></html>
        """
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nav-\(UUID().uuidString).xhtml")
        try Data(nav.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let toc = try BKNavXHTMLParser().parse(navURL: url)
        #expect(toc.map(\.label) == ["Part I"])
        #expect(toc.first?.children.map(\.label) == ["Ch 1"])
    }
}
