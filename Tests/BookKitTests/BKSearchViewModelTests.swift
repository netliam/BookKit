//
//  BKSearchViewModelTests.swift
//  BookKit
//

import Foundation
import Testing
import BookKitCore
@testable import BookKitRendering

@MainActor
@Suite("Search")
struct BKSearchViewModelTests {

    @Test func recentSearchesAreNewestFirstWithoutRepeatsAndSaved() throws {
        let defaults = try #require(UserDefaults(suiteName: "BKSearchViewModelTests-\(UUID().uuidString)"))
        let model = BKSearchViewModel(engine: BKEpubSearchEngine(book: .mock), defaults: defaults) { _, _ in }
        for query in ["whale", "  sea ", "", "Whale", "a", "b", "c", "d"] {
            model.query = query
            model.rememberQuery()
        }
        #expect(model.recentSearches == ["d", "c", "b", "a", "Whale"])

        let reopened = BKSearchViewModel(engine: BKEpubSearchEngine(book: .mock), defaults: defaults) { _, _ in }
        #expect(reopened.recentSearches == model.recentSearches)

        reopened.search(for: "sea")
        #expect(reopened.query == "sea")
        reopened.clearRecentSearches()
        #expect(BKSearchViewModel(engine: BKEpubSearchEngine(book: .mock), defaults: defaults) { _, _ in }.recentSearches.isEmpty)
    }
}
