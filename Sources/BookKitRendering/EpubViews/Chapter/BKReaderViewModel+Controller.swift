//
//  BKReaderViewModel+Controller.swift
//  BookKit
//
//  Created by Liam Smith-Gales on 30/11/26.
//

import SwiftUI
import Combine
import BookKitCore

// MARK: - Panels

extension BKReaderViewModel {

    /// Opens a panel: the app's (`presentPanel`), else the built-in one.
    func present(_ panel: BKReaderPanel) {
        bkPresent(panel, hook: configuration.presentPanel) { showBuiltIn(panel) }
    }

    /// Runs a ⋯ menu item.
    func perform(_ item: BKReaderMenuItem) {
        switch item {
        case .lineGuide: toggleLineFocus()
        case .share: present(.share)
        case .contents: present(.contents)
        case .search: present(.search(""))
        case .settings: present(.settings)
        case .pages: break
        case .custom(_, _, let action): action()
        }
    }

    /// Whether the ⋯ menu shows `item`.
    func shows(_ item: BKReaderMenuItem) -> Bool {
        switch item {
        case .lineGuide: configuration.showsLineGuide
        case .search: configuration.showsSearch
        case .pages: false
        default: true
        }
    }
}

// MARK: - BKReaderController

extension BKReaderViewModel: BKReaderControllerSource {

    var controllerTitle: String { bookTitle }
    var controllerChapterTitle: String? { currentBook.chapterTitle(forSpineIndex: currentSelection) }
    var controllerPage: (page: Int, total: Int)? { bookPagePosition }
    var controllerChapterPage: (page: Int, total: Int)? { hasPagePosition ? (currentPage, totalPages) : nil }
    var controllerProgress: Double { readingProgress }
    var controllerProgressText: String { progressText }
    var controllerBackTitle: String? { backButtonTitle }

    func controllerClose() {
        if let onClose = configuration.onClose { onClose() } else { dismissReader?() }
    }

    func turnPage(forward: Bool) {
        if isPagedMode, let pagedNavigator {
            pagedNavigator.turnPage(forward: forward)
        } else {
            jumpChapter(by: forward ? 1 : -1)
        }
    }

    func go(toFraction fraction: Double) {
        jump(to: scrubTarget(at: fraction))
    }

    func showBuiltIn(_ panel: BKReaderPanel) {
        switch panel {
        case .contents: showContents = true
        case .settings: showSettings = true
        case .share: Task { await share() }
        case .search(let query):
            if !query.isEmpty {
                searchViewModel.query = query
                searchViewModel.queryDidChange()
            }
            showSearch = true
        case .note(let highlight):
            pendingNoteHighlight = highlight
            showNote = true
        // Shown by the page that was tapped; there's no page to show them from here.
        case .highlightMenu, .footnote, .image, .pages: break
        }
    }

    func controllerMarks() async -> [BKHighlight] { await allHighlights() }
    func controllerSave(_ highlight: BKHighlight) async { await save(highlight: highlight) }
    func controllerDelete(_ highlight: BKHighlight) async { await deleteHighlight(uuid: highlight.uuid) }

    func controllerSearch(_ query: String) -> ObservableObjectPublisher? {
        searchViewModel.query = query
        searchViewModel.queryDidChange()
        return searchViewModel.objectWillChange
    }

    var controllerSearchResults: [BKReaderSearchResult] {
        guard let search = createdSearchViewModel else { return [] }
        let query = search.searchedQuery
        return search.sections.flatMap(\.results).map { result in
            BKReaderSearchResult(id: result.id,
                                 text: result.prefix + result.match + result.suffix,
                                 match: result.match,
                                 chapterTitle: result.chapterTitle,
                                 page: bookPage(for: result),
                                 location: .epub(result, query: query))
        }
    }

    var controllerIsSearching: Bool { createdSearchViewModel?.isSearching ?? false }

    func go(to result: BKReaderSearchResult) {
        guard case let .epub(match, query) = result.location else { return }
        navigate(to: match, query: query)
    }

    func makeSettingsModel() -> BKReaderSettingsViewModel? {
        func binding<T>(_ keyPath: ReferenceWritableKeyPath<BKReaderViewModel, T>, _ fallback: T) -> Binding<T> {
            Binding(get: { [weak self] in self?[keyPath: keyPath] ?? fallback },
                    set: { [weak self] in self?[keyPath: keyPath] = $0 })
        }
        return BKReaderSettingsViewModel(fontSize: binding(\.textSize, 0),
                                         textFont: binding(\.textFont, ""),
                                         theme: binding(\.theme, ""),
                                         followsSystemAppearance: binding(\.followsSystemAppearance, false),
                                         orientation: binding(\.orientation, ""),
                                         pageTransition: binding(\.pageTransition, ""),
                                         lineFocus: binding(\.lineFocus, false),
                                         lineFocusStyle: binding(\.lineFocusStyle, ""),
                                         textLayout: binding(\.textLayout, BKTextLayout()),
                                         rotationLock: binding(\.rotationLock, false),
                                         themeColors: binding(\.themeColors, [:]),
                                         systemIsDark: systemIsDark,
                                         userPreferences: userPreferences,
                                         configuration: configuration,
                                         windowScene: windowScene)
    }
}
