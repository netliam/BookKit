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

    var controllerIsAtStart: Bool { hasPagePosition && currentSelection == 0 && currentPage <= 1 }
    var controllerIsAtEnd: Bool {
        hasPagePosition && currentSelection >= bookSpines.count - 1 && currentPage >= totalPages
    }

    /// The pages on screen, each column of a spread being a page ("388" and "389"). A spread can
    /// end one chapter on the left and start the next on the right.
    var controllerVisiblePages: BKVisiblePages? {
        guard hasPagePosition else { return nil }
        let columns = isPagedMode ? pagedNavigator?.currentColumnCount ?? totalPages : totalPages
        let chapter: ClosedRange<Int>
        var edge = 0
        if isPagedMode, let spread = pagedNavigator?.currentSpread {
            chapter = spread.columns
            edge = spread.edge
        } else {
            let perScreen = columns > totalPages ? 2 : 1
            let first = (currentPage - 1) * perScreen + 1
            chapter = first...max(first, min(first + perScreen - 1, columns))
        }
        guard let counts = estimatedBookPageCounts(columns: true, currentPages: columns) else {
            return BKVisiblePages(book: nil, bookTotal: nil, chapter: chapter, chapterTotal: columns)
        }
        let before = (0..<currentSelection).reduce(0) { $0 + (counts[$1] ?? 0) }
        let total = (0..<bookSpines.count).reduce(0) { $0 + (counts[$1] ?? 0) }
        let book = (before + chapter.lowerBound - (edge < 0 ? 1 : 0))...(before + chapter.upperBound + (edge > 0 ? 1 : 0))
        var pages = BKVisiblePages(book: book,
                                   bookTotal: total, chapter: chapter, chapterTotal: columns)
        pages.isEstimate = bookColumnCounts.count < bookSpines.count
        return pages
    }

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

    var controllerSpreadMode: BKSpreadMode {
        get { textLayout.spreadMode }
        set { makeSettingsModel()?.setSpreadMode(newValue) }
    }

    func showBuiltIn(_ panel: BKReaderPanel) {
        switch panel {
        case .contents, .bookmarks, .highlights: showContents = true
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

    /// A binding to one of the reader's settings that doesn't keep the reader alive.
    private func binding<T>(_ keyPath: ReferenceWritableKeyPath<BKReaderViewModel, T>, _ fallback: T) -> Binding<T> {
        Binding(get: { [weak self] in self?[keyPath: keyPath] ?? fallback },
                set: { [weak self] in self?[keyPath: keyPath] = $0 })
    }

    func makeSettingsModel() -> BKReaderSettingsViewModel? {
        BKReaderSettingsViewModel(fontSize: binding(\.textSize, 0),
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

// MARK: - Panels

extension BKReaderViewModel {

    func makePanel(_ panel: BKReaderPanel, onDone: @escaping () -> Void) -> AnyView? {
        switch panel {
        case .contents: AnyView(contentsPanel(only: .contents, onDone: onDone))
        case .bookmarks: AnyView(contentsPanel(only: .bookmarks, onDone: onDone))
        case .highlights: AnyView(contentsPanel(only: .highlights, onDone: onDone))
        case .search(let query): AnyView(searchPanel(query: query, onDone: onDone))
        case .settings: AnyView(settingsPanel())
        case .note(let highlight):
            AnyView(BKNotesViewBuilder().build(highlight: highlight, readerContext: self,
                                               userPreferences: userPreferences, appearance: appearance))
        case .share, .pages, .highlightMenu, .footnote, .image: nil
        }
    }

    /// Contents, bookmarks and highlights, or just `only`; `onDone` runs after one is opened.
    func contentsPanel(only: BKContentsView.Tab? = nil, onDone: @escaping () -> Void) -> BKContentsView {
        BKContentsView(
            only: only,
            entries: contentsEntries,
            currentSpineIndex: currentSelection,
            pageNumber: { [weak self] in self?.bookPage(for: $0) },
            markPageNumber: { [weak self] in self?.bookPage(for: $0) },
            bookByline: bookByline,
            highlightMenu: configuration.highlightMenu,
            highlightsProvider: { [weak self] in await self?.allHighlights() ?? [] },
            onSelectEntry: { [weak self] in self?.navigate(to: $0); onDone() },
            onSelectMark: { [weak self] in self?.navigate(to: $0); onDone() }
        )
    }

    /// Search, starting with `query` if given; `onDone` runs after a result is opened or Close.
    func searchPanel(query: String = "", onDone: @escaping () -> Void) -> some View {
        Group {
            #if os(macOS)
            // Just the field and results, as Mac search popovers are; Escape closes.
            BKSearchViewBuilder().build(viewModel: searchViewModel)
                .onExitCommand(perform: onDone)
            #else
            NavigationStack {
                BKSearchViewBuilder().build(viewModel: searchViewModel)
                    .toolbar {
                        ToolbarItem(placement: .bkTrailing) {
                            Button(L("Close"), action: onDone)
                        }
                    }
            }
            #endif
        }
        .onAppear { [weak self] in
            guard let self else { return }
            self.searchDidOpenResult = onDone
            if !query.isEmpty, self.searchViewModel.query != query {
                self.searchViewModel.query = query
                self.searchViewModel.queryDidChange()
            }
        }
    }

    /// Themes & Settings.
    func settingsPanel() -> some View {
        BKReaderSettingsViewBuilder().build(
            fontSize: binding(\.textSize, 0),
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
            windowScene: windowScene
        )
    }
}
