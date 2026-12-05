//
//  BKReaderLifetimeTests.swift
//  BookKit
//

import Foundation
import PDFKit
import Testing
import BookKitCore
import BookKitParser
@testable import BookKitRendering

/// A closed reader is freed, even with chapters registered for the scrolling layout.
/// Serialized with the WebKit suites: a busy main thread would hold up the delayed save.
extension WebKitBackedTests {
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
            let chapter = BKChapterWebViewModel(chapterURL: url, spineIndex: 0,
                                                userPreferences: reader.userPreferences,
                                                appearance: reader.appearance,
                                                readerContext: reader) { _ in }
            reader.registerChapterViewModel(chapter, for: 0)
            weakReader = reader
        }()
        #expect(weakReader == nil)
    }

    @Test func pdfPositionIsSavedWhenClosedRightAway() async throws {
        let store = BKJSONReaderStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        weak var weakReader: BKPDFReaderViewModel?
        do {
            let reader = BKPDFReaderViewModel(document: PDFDocument(), fileURL: URL(fileURLWithPath: "/tmp/a.pdf"),
                                              bookId: "pdf-book", highlightStore: nil, positionStore: store,
                                              menuConfiguration: BKHighlightMenuConfiguration())
            reader.pageDidChange(to: 2)
            weakReader = reader
        }
        #expect(weakReader == nil)

        var position = await store.position(bookId: "pdf-book")
        let deadline = Date().addingTimeInterval(5)
        while position == nil, Date() < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
            position = await store.position(bookId: "pdf-book")
        }
        #expect(position.flatMap { BKPDFLocation(coords: $0.coords) }?.pageIndex == 2)
    }
}
}
