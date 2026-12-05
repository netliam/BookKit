//
//  BKReaderChromeTests.swift
//  BookKit
//
//  Created by Liam Smith-Gales on 11/11/26.
//

import Foundation
import Testing
import BookKitCore
import BookKitParser
@testable import BookKitRendering

/// The reader controls are hidden while reading, toggled by a tap, and hidden again on a page turn.
@MainActor
@Suite("Reader controls")
struct BKReaderChromeTests {

    private func makeReader() throws -> BKReaderViewModel {
        let url = try #require(Bundle.module.url(forResource: "MinimalEPUB", withExtension: nil, subdirectory: "Fixtures"))
        return BKReaderViewModel(book: try BKEpubParser.parse(from: url),
                                 spineIndex: 0,
                                 userPreferencesProtocol: BKUserPreferencesMock(),
                                 delegate: nil)
    }

    @Test func hiddenWhileReadingAndToggledByATap() throws {
        let reader = try makeReader()
        reader.handle(.currentPage(index: 1, totalPages: 3, spineIndex: 0), chapterURL: nil)
        #expect(!reader.isChromeVisible)

        reader.handle(.toggleChrome, chapterURL: nil)
        #expect(reader.isChromeVisible)
        reader.handle(.toggleChrome, chapterURL: nil)
        #expect(!reader.isChromeVisible)
    }

    @Test func turningThePageHidesTheControls() throws {
        let reader = try makeReader()
        reader.handle(.currentPage(index: 1, totalPages: 3, spineIndex: 0), chapterURL: nil)
        reader.handle(.toggleChrome, chapterURL: nil)

        // Re-reporting the same page (e.g. after a theme change) keeps them.
        reader.handle(.currentPage(index: 1, totalPages: 3, spineIndex: 0), chapterURL: nil)
        #expect(reader.isChromeVisible)

        reader.handle(.currentPage(index: 2, totalPages: 3, spineIndex: 0), chapterURL: nil)
        #expect(!reader.isChromeVisible)
    }

    @Test func readingLabelsShowTheChapterTitle() throws {
        let reader = try makeReader()
        #expect(reader.readingTitle == "Chapter One")
        // No whole-book page until the book has been counted.
        #expect(reader.readingPageText.isEmpty)
    }

    @Test func pagesMakeRoomOnlyForTheControlsShown() {
        func insets(_ controls: BKReaderControls, top: CGFloat? = nil, bottom: CGFloat? = nil) -> (CGFloat, CGFloat) {
            var configuration = BKReaderConfiguration()
            configuration.controls = controls
            configuration.pageTopInset = top
            configuration.pageBottomInset = bottom
            return BKReaderChrome.insets(for: configuration)
        }
        #expect(insets(.all) == (BKReaderChrome.topInset, BKReaderChrome.bottomInset))
        #expect(insets([]) == (0, 0))
        #expect(insets(.closeButton) == (BKReaderChrome.topInset, 0))
        #expect(insets(.progress) == (0, BKReaderChrome.bottomInset))
        // The app's own insets win.
        #expect(insets(.all, top: 10) == (10, BKReaderChrome.bottomInset))
        #expect(insets([], bottom: 30) == (0, 30))
    }
}
