//
//  BKReaderLifetimeTests.swift
//  BookKit
//

import Foundation
import Testing
import BookKitCore
import BookKitParser
@testable import BookKitRendering

/// A closed reader is freed, even with chapters registered for the scrolling layout.
@MainActor
@Suite("Reader lifetime")
struct BKReaderLifetimeTests {

    @Test func closedReaderIsFreedWithRegisteredChapters() throws {
        let url = try #require(Bundle.module.url(forResource: "MinimalEPUB", withExtension: nil, subdirectory: "Fixtures"))
        weak var weakReader: BKReaderViewModel?
        try {
            let reader = BKReaderViewModel(book: try BKEpubParser.parse(from: url),
                                           spineIndex: 0,
                                           userPreferencesProtocol: BKUserPreferencesMock(),
                                           delegate: nil)
            let chapter = BKChapterWebViewModel(chapterURL: url, readAccessURL: url, spineIndex: 0,
                                                userPreferences: reader.userPreferences,
                                                appearance: reader.appearance,
                                                readerContext: reader) { _ in }
            reader.registerChapterViewModel(chapter, for: 0)
            weakReader = reader
        }()
        #expect(weakReader == nil)
    }
}
