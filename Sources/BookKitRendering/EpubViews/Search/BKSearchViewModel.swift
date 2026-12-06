//
//  BKSearchViewModel.swift
//  BookKit
//
//  Created by Liam Smith-Gales on 11/11/26.
//

import SwiftUI
import BookKitCore

/// Results of one chapter, in reading order.
struct BKSearchSection: Identifiable {
    let spineIndex: Int
    let title: String
    let results: [BKSearchResult]

    var id: Int { spineIndex }
}

@MainActor
final class BKSearchViewModel: ObservableObject {

    private enum Constants {
        static let debounce: UInt64 = 300_000_000
    }

    @Published var query: String = ""
    @Published private(set) var sections: [BKSearchSection] = []
    @Published private(set) var resultCount: Int = 0
    @Published private(set) var isSearching: Bool = false
    /// The query the current results belong to (the text field may already have moved on).
    @Published private(set) var searchedQuery: String = ""
    /// Bumped when exact pages arrive for the results, so their page numbers are redrawn.
    @Published private(set) var pagesRevision = 0
    /// Queries whose results were opened or submitted, newest first; shared by every book.
    @Published private(set) var recentSearches: [String]
    /// Called with every new set of results, so their exact pages can be found.
    var onResults: (([BKSearchResult], String) -> Void)?

    let resultLimit = BKEpubSearchEngine.defaultResultLimit

    private let engine: BKEpubSearchEngine
    /// Estimated whole-book page of a result, when the book has been counted.
    let pageNumber: (BKSearchResult) -> Int?
    private let onSelect: (BKSearchResult, String) -> Void
    private var searchTask: Task<Void, Never>?
    private let defaults: UserDefaults
    static let recentSearchesKey = "BKRecentSearches"
    static let recentSearchLimit = 5

    init(engine: BKEpubSearchEngine,
         pageNumber: @escaping (BKSearchResult) -> Int? = { _ in nil },
         defaults: UserDefaults = .standard,
         onSelect: @escaping (BKSearchResult, String) -> Void) {
        self.engine = engine
        self.pageNumber = pageNumber
        self.defaults = defaults
        self.recentSearches = defaults.stringArray(forKey: Self.recentSearchesKey) ?? []
        self.onSelect = onSelect
    }

    /// Puts the current query first in Recent Searches.
    func rememberQuery() {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        let others = recentSearches.filter { $0.caseInsensitiveCompare(query) != .orderedSame }
        saveRecentSearches(Array(([query] + others).prefix(Self.recentSearchLimit)))
    }

    func clearRecentSearches() {
        saveRecentSearches([])
    }

    /// Searches again for a recent query.
    func search(for recent: String) {
        query = recent
        queryDidChange()
    }

    private func saveRecentSearches(_ searches: [String]) {
        recentSearches = searches
        defaults.set(searches, forKey: Self.recentSearchesKey)
    }

    var hasReachedLimit: Bool {
        resultCount >= resultLimit
    }

    var showsNoResults: Bool {
        !isSearching && !searchedQuery.isEmpty && resultCount == 0
    }

    func queryDidChange() {
        searchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            apply([], for: "")
            isSearching = false
            return
        }
        isSearching = true
        searchTask = Task { [weak self, engine] in
            // Debounce typing; cancelling this task also stops the engine between chapters.
            try? await Task.sleep(nanoseconds: Constants.debounce)
            guard !Task.isCancelled else { return }
            let results = await engine.search(trimmed) { [weak self] partial in
                await MainActor.run {
                    guard !Task.isCancelled, let self else { return }
                    self.apply(partial, for: trimmed, isFinal: false)
                }
            }
            guard !Task.isCancelled, let self else { return }
            self.apply(results, for: trimmed)
            self.isSearching = false
        }
    }

    func pagesDidChange() {
        pagesRevision += 1
    }

    func select(_ result: BKSearchResult) {
        rememberQuery()
        onSelect(result, searchedQuery)
    }

    /// `isFinal` false for the matches so far, which skip the page lookups until the search ends.
    private func apply(_ results: [BKSearchResult], for query: String, isFinal: Bool = true) {
        searchedQuery = query
        resultCount = results.count
        // Results arrive in reading order, so each chapter's matches are contiguous.
        var sections: [BKSearchSection] = []
        var current: [BKSearchResult] = []
        for result in results {
            if let last = current.last, last.spineIndex != result.spineIndex {
                sections.append(Self.section(for: current))
                current = []
            }
            current.append(result)
        }
        if !current.isEmpty {
            sections.append(Self.section(for: current))
        }
        self.sections = sections
        if isFinal { onResults?(results, query) }
    }

    private static func section(for results: [BKSearchResult]) -> BKSearchSection {
        let first = results[0]
        let title = first.chapterTitle.isEmpty ? String(format: L("Section %lld"), first.spineIndex + 1) : first.chapterTitle
        return BKSearchSection(spineIndex: first.spineIndex, title: title, results: results)
    }
}
