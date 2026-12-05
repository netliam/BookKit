//
//  BKBookPageEstimateTests.swift
//  BookKit
//
//  Created by Liam Smith-Gales on 11/11/26.
//

import Foundation
import Testing
@testable import BookKitRendering

@Suite("Whole-book page estimate")
struct BKBookPageEstimateTests {

    @Test func usesTheCountWhenComplete() {
        let counts = [0: 2, 1: 10, 2: 4]
        #expect(BKReaderViewModel.estimatedPageCounts(current: counts, previous: [:], chapterCount: 3,
                                                      currentChapter: (1, 10)) == counts)
    }

    @Test func nothingToShowBeforeTheFirstCompleteCount() {
        #expect(BKReaderViewModel.estimatedPageCounts(current: [0: 2], previous: [:], chapterCount: 3,
                                                      currentChapter: (0, 2)) == nil)
    }

    /// After a text-size change the book is recounted; until then, chapters not counted yet are
    /// scaled by how much the counted ones grew, so the label keeps showing page numbers.
    @Test func scalesUncountedChaptersFromThePreviousCount() {
        let previous = [0: 2, 1: 10, 2: 20]
        // Larger text: chapter 0 now has 3 pages (counted) and the chapter on screen, 1, has 15.
        let estimate = BKReaderViewModel.estimatedPageCounts(current: [0: 3], previous: previous, chapterCount: 3,
                                                             currentChapter: (1, 15))
        // Counted 18 new pages where there were 12: scale 1.5, so chapter 2 is estimated at 30.
        #expect(estimate == [0: 3, 1: 15, 2: 30])
    }

    /// After a text-size change, an anchor or mark keeps its place in its chapter until the chapter is recounted.
    @Test func scalesAPlaceToTheChaptersNewLength() {
        #expect(BKReaderViewModel.scaledPage(5, from: 10, to: 20) == 10)
        #expect(BKReaderViewModel.scaledPage(9, from: 10, to: 5) == 4)
        #expect(BKReaderViewModel.scaledPage(3, from: 4, to: 1) == 0)
    }

    /// A full-page picture stays one page at any text size; only the text around it scales.
    @Test func picturesDontScale() {
        // Chapter 2 had 10 pages, 4 of them pictures. Text grew by 1.5 (chapter 0: 4 → 6 pages).
        let estimate = BKReaderViewModel.estimatedPageCounts(current: [0: 6], previous: [0: 4, 1: 2, 2: 10],
                                                             chapterCount: 3, currentChapter: (1, 3),
                                                             pictures: [2: 4])
        #expect(estimate?[2] == 13)
    }

    /// On a first open, before any count is complete, chapters are estimated from their length at the
    /// characters per page of the chapter on screen.
    @Test func estimatesFromTextLengthBeforeAnyCount() {
        let estimate = BKReaderViewModel.estimatedPageCounts(current: [:], previous: [:], chapterCount: 3,
                                                             currentChapter: (0, 4),
                                                             characters: [0: 8000, 1: 3000, 2: 0])
        #expect(estimate == [0: 4, 1: 2, 2: 1])
    }

    /// Characters are counted without whitespace or markup; a fixed-layout page has none.
    @Test func countsVisibleCharacters() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).xhtml")
        defer { try? FileManager.default.removeItem(at: file) }
        try "<html><body>\n  <p>Call me <i>Ishmael</i>.</p>\n</body></html>".write(to: file, atomically: true, encoding: .utf8)
        #expect(BKReaderViewModel.characterCounts([(file, false), (file, true), (nil, false)]) == [0: 14, 1: 0, 2: 0])
    }
}
