//
//  BKBookPaginatorTests.swift
//  BookKit
//

import Foundation
import Testing
import WebKit
import BookKitCore
@testable import BookKitRendering

extension WebKitBackedTests {

/// The background page count, on both platforms.
@MainActor
@Suite("Book paginator")
struct BKBookPaginatorTests {

    static let appearance = BKReaderAppearance(theme: .original, isDark: false)
    static let layout = BKBookPaginator.Layout(pageSize: CGSize(width: 342, height: 700), isVertical: false, styleId: "test")

    /// Chapters of different lengths; the first ends with a picture as tall as the page.
    private func makeBook() throws -> BKEpubBook {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("OEBPS/Text"), withIntermediateDirectories: true)
        let paragraph = "<p>The lighthouse keeper wrote in the log every night, whatever the weather.</p>"
        var manifest: [BKManifestItem] = []
        var spine: [BKSpineItem] = []
        for index in 0..<8 {
            let href = "Text/c\(index).xhtml"
            var body = String(repeating: paragraph, count: 10 + index * 25)
            if index == 0 { body += "<svg width='200' height='600'></svg><svg width='20' height='20'></svg>" }
            try "<html><head><title>c</title></head><body>\(body)</body></html>"
                .write(to: root.appendingPathComponent("OEBPS/\(href)"), atomically: true, encoding: .utf8)
            manifest.append(BKManifestItem(id: "c\(index)", href: href, mediaType: "application/xhtml+xml"))
            spine.append(BKSpineItem(idref: "c\(index)", linear: true))
        }
        return BKEpubBook(packagePath: "OEBPS/content.opf", metadata: BKOPFMetadata(), manifest: manifest,
                          spine: spine, toc: [], resourcesRoot: root)
    }

    private func waitUntil(timeout: TimeInterval = 20, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { throw CancellationError() }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    private func count(_ book: BKEpubBook, workers: Int) async throws -> BKBookPaginator {
        let paginator = BKBookPaginator(book: book, userPreferences: BKUserPreferencesMock())
        paginator.workerCount = workers
        paginator.paginate(layout: Self.layout, appearance: Self.appearance)
        try await waitUntil { paginator.isComplete }
        return paginator
    }

    /// Two web views counting side by side give the same counts as one.
    @Test func twoWorkersCountLikeOne() async throws {
        let book = try makeBook()
        let one = try await count(book, workers: 1)
        let two = try await count(book, workers: 2)
        #expect(two.pageCounts == one.pageCounts)
        #expect(two.columnCounts == one.columnCounts)
        #expect(Set(one.pageCounts.values).count > 1, "chapters of different lengths")
    }

    /// Chapters counted close together reach the app as one change (each redraws its reader), and
    /// the last change has the whole count.
    @Test func changesAreBatched() async throws {
        let book = try makeBook()
        let paginator = BKBookPaginator(book: book, userPreferences: BKUserPreferencesMock())
        var changes = 0
        var countedAtLastChange = 0
        paginator.onChange = {
            changes += 1
            countedAtLastChange = paginator.pageCounts.count
        }
        paginator.paginate(layout: Self.layout, appearance: Self.appearance)
        try await waitUntil { paginator.isComplete }
        try await Task.sleep(nanoseconds: UInt64(paginator.changeInterval * 2 * 1_000_000_000))
        #expect(changes < book.spine.count, "\(changes) changes for \(book.spine.count) chapters")
        #expect(countedAtLastChange == book.spine.count)
    }

    /// Only pictures that take a page count; they don't scale when the text size changes.
    @Test func countsFullPagePictures() async throws {
        let paginator = try await count(try makeBook(), workers: 1)
        #expect(paginator.pictures[0] == 1)
        #expect(paginator.pictures[1] == 0)
    }

    /// A mark made on the page on screen is saved with the count, so its chapter isn't laid out again.
    @Test func aNewMarkIsSavedWithoutARecount() async throws {
        let book = try makeBook()
        let cacheURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)/counts.json")
        defer { try? FileManager.default.removeItem(at: cacheURL.deletingLastPathComponent()) }
        let place = BKBookPaginator.LocatedPlace(spineIndex: 3, locator: .coords("mark"))
        var marks: [BKBookPaginator.Locator] = []

        let paginator = BKBookPaginator(book: book, userPreferences: BKUserPreferencesMock())
        paginator.cacheURL = cacheURL
        paginator.settleDelay = 0
        paginator.locators = { $0 == 3 ? marks : [] }
        paginator.paginate(layout: Self.layout, appearance: Self.appearance)
        try await waitUntil { paginator.isComplete && FileManager.default.fileExists(atPath: cacheURL.path) }
        marks = [place.locator]
        paginator.record(place, page: 2)

        let reopened = BKBookPaginator(book: book, userPreferences: BKUserPreferencesMock())
        reopened.cacheURL = cacheURL
        reopened.locators = { $0 == 3 ? marks : [] }
        reopened.paginate(layout: Self.layout, appearance: Self.appearance)
        #expect(reopened.isComplete)
        #expect(reopened.locatedPages[place] == 2)
        reopened.cancel()
    }

    /// A layout that doesn't last (a size a resized window passes through) isn't saved.
    @Test func aPassingLayoutIsntSaved() async throws {
        let cacheURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)/counts.json")
        defer { try? FileManager.default.removeItem(at: cacheURL.deletingLastPathComponent()) }
        let paginator = BKBookPaginator(book: try makeBook(), userPreferences: BKUserPreferencesMock())
        paginator.cacheURL = cacheURL
        paginator.settleDelay = 60
        paginator.paginate(layout: Self.layout, appearance: Self.appearance)
        try await waitUntil { paginator.isComplete }
        paginator.cancel()
        #expect(!FileManager.default.fileExists(atPath: cacheURL.path))
    }
}
}
