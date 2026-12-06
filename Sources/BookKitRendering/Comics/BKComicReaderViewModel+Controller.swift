//
//  BKComicReaderViewModel+Controller.swift
//  BookKit
//
//  Created by Liam Smith-Gales on 30/11/26.
//

// Comics are iOS-only for now; macOS compiles them out.
#if os(iOS)

import SwiftUI
import Combine
import BookKitCore

extension BKComicReaderViewModel {

    /// Opens a panel: the app's (`presentPanel`), else the built-in one.
    func present(_ panel: BKReaderPanel) {
        bkPresent(panel, hook: host.presentPanel) { showBuiltIn(panel) }
    }

    func perform(_ item: BKReaderMenuItem) {
        switch item {
        case .share: present(.share)
        case .pages: present(.pages)
        case .custom(_, _, let action): action()
        case .lineGuide, .contents, .search, .settings: break
        }
    }

    func shows(_ item: BKReaderMenuItem) -> Bool {
        switch item {
        case .share, .pages, .custom: true
        case .lineGuide, .contents, .search, .settings: false
        }
    }
}

extension BKComicReaderViewModel: BKReaderControllerSource {

    var controllerTitle: String { book.title }
    var controllerChapterTitle: String? { nil }
    var controllerPage: (page: Int, total: Int)? { (pageIndex + 1, pageCount) }
    var controllerProgress: Double { pageCount > 0 ? Double(pageIndex + 1) / Double(pageCount) : 0 }
    var controllerProgressText: String { pageText }
    var controllerIsAtStart: Bool { pageIndex == 0 }
    var controllerIsAtEnd: Bool { pageIndex >= pageCount - 1 }
    var controllerVisiblePages: BKVisiblePages? {
        BKVisiblePages(book: (pageIndex + 1)...(pageIndex + 1), bookTotal: pageCount, chapter: nil, chapterTotal: nil)
    }
    var contentsEntries: [BKContentsEntry] { [] }

    func controllerClose() {
        if let onClose = host.onClose { onClose() } else { dismissReader?() }
    }

    func turnPage(forward: Bool) { go(toPage: pageIndex + (forward ? 1 : -1)) }

    func go(toFraction fraction: Double) {
        go(toPage: Int((fraction * Double(max(pageCount - 1, 0))).rounded()))
    }

    func navigate(to entry: BKContentsEntry) {
        if let page = entry.spineIndex { go(toPage: page) }
    }

    func navigate(to mark: BKHighlight) { go(toPage: mark.spineIndex) }

    func showBuiltIn(_ panel: BKReaderPanel) {
        switch panel {
        case .pages: showPages = true
        case .share: showShare = true
        case .contents, .bookmarks, .highlights, .search, .settings, .note, .highlightMenu, .footnote, .image: break
        }
    }

    func controllerMarks() async -> [BKHighlight] { bookmarks }
    func controllerSave(_ highlight: BKHighlight) async {}

    func controllerDelete(_ highlight: BKHighlight) async { removeBookmark(uuid: highlight.uuid) }

    func controllerSearch(_ query: String) -> ObservableObjectPublisher? { nil }
    var controllerSearchResults: [BKReaderSearchResult] { [] }
    var controllerIsSearching: Bool { false }
    func go(to result: BKReaderSearchResult) {}
}

extension BKComicReaderViewModel {
    func makePanel(_ panel: BKReaderPanel, onDone: @escaping () -> Void) -> AnyView? {
        // The page grid closes itself (dismiss) when a page is chosen.
        if case .pages = panel { return AnyView(BKComicPagesView(viewModel: self)) }
        return nil
    }
}

#endif
