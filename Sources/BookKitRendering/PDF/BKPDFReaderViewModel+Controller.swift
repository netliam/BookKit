//
//  BKPDFReaderViewModel+Controller.swift
//  BookKit
//
//  Created by Liam Smith-Gales on 30/11/26.
//

import SwiftUI
import Combine
import BookKitCore

extension BKPDFReaderViewModel {

    /// Opens a panel: the app's (`presentPanel`), else the built-in one.
    func present(_ panel: BKReaderPanel) {
        bkPresent(panel, hook: host.presentPanel) { showBuiltIn(panel) }
    }

    func perform(_ item: BKReaderMenuItem) {
        switch item {
        case .share: present(.share)
        case .contents: present(.contents)
        case .search: present(.search(""))
        case .custom(_, _, let action): action()
        case .lineGuide, .settings, .pages: break
        }
    }

    func shows(_ item: BKReaderMenuItem) -> Bool {
        switch item {
        case .lineGuide, .settings, .pages: false
        default: true
        }
    }
}

extension BKPDFReaderViewModel: BKReaderControllerSource {

    var controllerTitle: String { title }
    var controllerChapterTitle: String? { contentsEntries.isEmpty ? nil : sectionTitle(forPage: pageIndex) }
    var controllerPage: (page: Int, total: Int)? { (pageIndex + 1, pageCount) }
    var controllerProgress: Double { pageCount > 0 ? Double(pageIndex + 1) / Double(pageCount) : 0 }
    var controllerProgressText: String { pageText }
    var controllerIsAtStart: Bool { pageIndex == 0 }
    var controllerIsAtEnd: Bool { visiblePageRange.upperBound >= pageCount - 1 }
    var controllerVisiblePages: BKVisiblePages? {
        BKVisiblePages(book: (visiblePageRange.lowerBound + 1)...(visiblePageRange.upperBound + 1), bookTotal: pageCount,
                       chapter: nil, chapterTotal: nil)
    }

    func controllerClose() {
        if let onClose = host.onClose { onClose() } else { dismissReader?() }
    }

    func turnPage(forward: Bool) {
        // PDFKit knows how two-up pages pair up.
        if let pdfView {
            if forward { pdfView.goToNextPage(nil) } else { pdfView.goToPreviousPage(nil) }
        } else {
            go(toPage: pageIndex + (forward ? 1 : -1))
        }
    }

    var controllerSpreadMode: BKSpreadMode {
        get { spreadMode }
        set { spreadMode = newValue }
    }

    func go(toFraction fraction: Double) {
        go(toPage: Int((fraction * Double(max(pageCount - 1, 0))).rounded()))
    }

    func showBuiltIn(_ panel: BKReaderPanel) {
        switch panel {
        case .contents, .bookmarks, .highlights: showContents = true
        case .share: showShare = true
        case .search(let query):
            if !query.isEmpty { search(query) }
            showSearch = true
        case .settings, .pages, .note, .highlightMenu, .footnote, .image: break
        }
    }

    func controllerMarks() async -> [BKHighlight] { marks }

    func controllerSave(_ highlight: BKHighlight) async {
        guard marks.contains(where: { $0.uuid == highlight.uuid }) else { return }
        recolor(highlight, style: highlight.annotationStyle, color: highlight.color)
    }

    func controllerDelete(_ highlight: BKHighlight) async { delete(highlight) }

    func controllerSearch(_ query: String) -> ObservableObjectPublisher? {
        search(query)
        return nil
    }

    var controllerSearchResults: [BKReaderSearchResult] {
        searchResults.map { result in
            BKReaderSearchResult(id: "\(result.id)", text: result.snippet, match: searchQuery,
                                 chapterTitle: contentsEntries.isEmpty ? nil : sectionTitle(forPage: result.pageIndex),
                                 page: result.pageIndex + 1, location: .pdf(result.id))
        }
    }

    var controllerIsSearching: Bool { isSearching }

    func go(to result: BKReaderSearchResult) {
        guard case let .pdf(id) = result.location,
              let match = searchResults.first(where: { $0.id == id }) else { return }
        select(match)
    }
}

// MARK: - Panels

extension BKPDFReaderViewModel {

    func makePanel(_ panel: BKReaderPanel, onDone: @escaping () -> Void) -> AnyView? {
        switch panel {
        case .contents: return AnyView(contentsPanel(only: .contents, onDone: onDone))
        case .bookmarks: return AnyView(contentsPanel(only: .bookmarks, onDone: onDone))
        case .highlights: return AnyView(contentsPanel(only: .highlights, onDone: onDone))
        case .search(let query):
            return AnyView(BKPDFSearchView(viewModel: self, onDone: onDone)
                .onAppear { [weak self] in
                    if !query.isEmpty, query != self?.searchQuery { self?.search(query) }
                })
        case .settings, .share, .pages, .note, .highlightMenu, .footnote, .image: return nil
        }
    }

    /// The outline, bookmarks and highlights; `onDone` runs after one is opened.
    func contentsPanel(only: BKContentsView.Tab? = nil, onDone: @escaping () -> Void) -> some View {
        BKContentsView(only: only,
                       entries: contentsEntries,
                       currentSpineIndex: pageIndex,
                       pageNumber: { entry in entry.spineIndex.map { $0 + 1 } },
                       markPageNumber: { $0.spineIndex + 1 },
                       bookByline: title,
                       highlightMenu: menuConfiguration,
                       highlightsProvider: { [weak self] in self?.marks ?? [] },
                       onSelectEntry: { [weak self] in self?.navigate(to: $0); onDone() },
                       onSelectMark: { [weak self] in self?.navigate(to: $0); onDone() })
    }
}
