//
//  BKJSONReaderStoreTests.swift
//  BookKit
//
//  Created by Liam Smith-Gales on 11/11/26.
//

import Foundation
import Testing
import BookKitCore

@MainActor
@Suite("BKJSONReaderStore")
struct BKJSONReaderStoreTests {

    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)

    private func highlight(_ uuid: String,
                           bookId: String = "urn:isbn:978-0",
                           chapterId: String = "chapter1.xhtml",
                           note: String = "") -> BKHighlight {
        BKHighlight(uuid: uuid,
                    bookId: bookId,
                    chapterId: chapterId,
                    spineIndex: 0,
                    type: .highlight,
                    text: "Some text",
                    coords: "0001|0002",
                    note: note)
    }

    @Test func savesAndReloadsHighlightsFromDisk() async {
        let store = BKJSONReaderStore(directory: directory)
        await store.save(highlight("a"))
        await store.save(highlight("b", chapterId: "chapter2.xhtml"))

        // A fresh store only sees what was written to disk.
        let reloaded = BKJSONReaderStore(directory: directory)
        #expect(await reloaded.highlights(bookId: "urn:isbn:978-0").map(\.uuid) == ["a", "b"])
        #expect(await reloaded.highlights(bookId: "urn:isbn:978-0", chapterId: "chapter2.xhtml").map(\.uuid) == ["b"])
        #expect(reloaded.lastError == nil)
    }

    /// Chapters with encoded file names used to be saved under the encoded id; they still match.
    @Test func highlightsSavedUnderAnEncodedChapterIdStillMatch() async {
        let store = BKJSONReaderStore(directory: directory)
        await store.save(highlight("a", chapterId: "My%20Ch.xhtml"))
        #expect(await store.highlights(bookId: "urn:isbn:978-0", chapterId: "My Ch.xhtml").map(\.uuid) == ["a"])
    }

    @Test func savingTheSameUUIDUpdatesInPlace() async {
        let store = BKJSONReaderStore(directory: directory)
        await store.save(highlight("a"))
        await store.save(highlight("a", note: "Edited"))

        let highlights = await store.highlights(bookId: "urn:isbn:978-0")
        #expect(highlights.count == 1)
        #expect(highlights.first?.note == "Edited")
    }

    @Test func deleteFindsHighlightsInBooksNotLoadedYet() async {
        let writer = BKJSONReaderStore(directory: directory)
        await writer.save(highlight("a", bookId: "book-1"))
        await writer.save(highlight("b", bookId: "book-2"))

        let store = BKJSONReaderStore(directory: directory)
        await store.delete(uuid: "b")

        let reloaded = BKJSONReaderStore(directory: directory)
        #expect(await reloaded.highlights(bookId: "book-1").map(\.uuid) == ["a"])
        #expect(await reloaded.highlights(bookId: "book-2").isEmpty)
    }

    @Test func storesThePositionAlongsideHighlights() async {
        let store = BKJSONReaderStore(directory: directory)
        await store.save(highlight("a"))
        await store.save(position: BKReadingPosition(bookId: "urn:isbn:978-0",
                                                     spineIndex: 3,
                                                     coords: "0004|0001",
                                                     chapterId: "chapter4.xhtml"))

        let reloaded = BKJSONReaderStore(directory: directory)
        let position = await reloaded.position(bookId: "urn:isbn:978-0")
        #expect(position?.spineIndex == 3)
        #expect(position?.coords == "0004|0001")
        #expect(await reloaded.highlights(bookId: "urn:isbn:978-0").count == 1)
    }

    @Test func bookIdsThatAreNotValidFileNamesDoNotCollide() async {
        let store = BKJSONReaderStore(directory: directory)
        await store.save(highlight("a", bookId: "a/b"))
        await store.save(highlight("b", bookId: "a:b"))

        let reloaded = BKJSONReaderStore(directory: directory)
        #expect(await reloaded.highlights(bookId: "a/b").map(\.uuid) == ["a"])
        #expect(await reloaded.highlights(bookId: "a:b").map(\.uuid) == ["b"])
    }

    @Test func unreadableBookFileIsKeptAsideNotOverwritten() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let garbage = Data("not json".utf8)
        try garbage.write(to: directory.appendingPathComponent("book1.json"))

        let store = BKJSONReaderStore(directory: directory)
        await store.save(highlight("a", bookId: "book1"))
        #expect(store.lastError != nil)

        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        let aside = try #require(names.first { $0.hasPrefix("book1.json.corrupt-") })
        #expect(try Data(contentsOf: directory.appendingPathComponent(aside)) == garbage)
        #expect(await BKJSONReaderStore(directory: directory).highlights(bookId: "book1").map(\.uuid) == ["a"])
    }

    @Test func veryLongBookIdsAreStored() async {
        let bookId = String(repeating: "é", count: 100)
        let store = BKJSONReaderStore(directory: directory)
        await store.save(highlight("a", bookId: bookId))
        await store.save(highlight("b", bookId: bookId))
        #expect(store.lastError == nil)

        // Deleting from a book that isn't loaded finds it through its hashed file name.
        await BKJSONReaderStore(directory: directory).delete(uuid: "a")
        #expect(await BKJSONReaderStore(directory: directory).highlights(bookId: bookId).map(\.uuid) == ["b"])
    }

    @Test func removeAllDeletesTheBookFile() async {
        let store = BKJSONReaderStore(directory: directory)
        await store.save(highlight("a"))
        store.removeAll(bookId: "urn:isbn:978-0")

        let reloaded = BKJSONReaderStore(directory: directory)
        #expect(await reloaded.highlights(bookId: "urn:isbn:978-0").isEmpty)
    }
}
