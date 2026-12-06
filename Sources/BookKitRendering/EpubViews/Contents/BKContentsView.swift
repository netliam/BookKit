//
//  BKContentsView.swift
//  BookKit
//
//  Created by Liam Smith-Gales on 11/11/26.
//

import SwiftUI
import BookKitCore

/// One table-of-contents entry, flattened with its nesting depth.
public struct BKContentsEntry: Identifiable, Hashable, Sendable {
    public let id: Int
    public let label: String
    /// Nesting level, 0 at the top.
    public let depth: Int
    /// Spine index (EPUB) or page index (PDF) the entry points into, when it resolves.
    public let spineIndex: Int?
    /// The `#fragment` part of the entry's href, if any.
    public let fragment: String?

    /// Flattens the TOC tree in reading order.
    static func entries(for book: BKEpubBook) -> [BKContentsEntry] {
        var entries: [BKContentsEntry] = []
        let spineIndex = book.spineIndexResolver()
        func visit(_ nodes: [BKTocNode], depth: Int) {
            for node in nodes {
                let fragment = node.href?.split(separator: "#", maxSplits: 1).dropFirst().first.map(String.init)
                entries.append(BKContentsEntry(id: entries.count,
                                               label: node.label,
                                               depth: depth,
                                               spineIndex: spineIndex(node.href),
                                               fragment: fragment))
                visit(node.children, depth: depth + 1)
            }
        }
        visit(book.toc, depth: 0)
        return entries
    }
}

/// Contents, bookmarks and highlights in one sheet.
struct BKContentsView: View {

    enum Tab: Hashable {
        case contents
        case bookmarks
        case highlights
    }

    /// Just this list, without the picker: a host's own Contents, Bookmarks or Highlights button.
    var only: Tab? = nil
    let entries: [BKContentsEntry]
    let currentSpineIndex: Int
    /// Whole-book page of an entry, once the book has been counted.
    let pageNumber: (BKContentsEntry) -> Int?
    /// Whole-book page of a bookmark or highlight, once the book has been counted.
    let markPageNumber: (BKHighlight) -> Int?
    /// "Title by Author", heading exported highlights.
    var bookByline: String = ""
    /// Names the colors in the highlight filters.
    var highlightMenu = BKHighlightMenuConfiguration()
    let highlightsProvider: () async -> [BKHighlight]
    let onSelectEntry: (BKContentsEntry) -> Void
    let onSelectMark: (BKHighlight) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var tab: Tab = .contents

    var body: some View {
        if let only {
            #if os(macOS)
            // A popover of its own on the Mac: just the list, with no title bar.
            list(only)
            #else
            NavigationStack {
                list(only)
                    .modifier(BKClearNavigationBackground())
                    .navigationTitle(title(only))
                    .bkInlineNavigationTitle()
                    .toolbar { closeButton }
            }
            #endif
        } else {
            NavigationStack {
                VStack(spacing: 0) {
                    Picker(L("Show"), selection: $tab) {
                        Text(title(.contents)).tag(Tab.contents)
                        Text(title(.bookmarks)).tag(Tab.bookmarks)
                        Text(title(.highlights)).tag(Tab.highlights)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)

                    list(tab)
                }
                .modifier(BKClearNavigationBackground())
                .navigationTitle(L("Contents"))
                .bkInlineNavigationTitle()
                .toolbar { closeButton }
            }
        }
    }

    private func title(_ tab: Tab) -> String {
        switch tab {
        case .contents: L("Contents")
        case .bookmarks: L("Bookmarks")
        case .highlights: L("Highlights")
        }
    }

    @ToolbarContentBuilder private var closeButton: some ToolbarContent {
        ToolbarItem(placement: .bkLeading) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
            }
            .accessibilityLabel(L("Close"))
        }
    }

    @ViewBuilder private func list(_ tab: Tab) -> some View {
        switch tab {
        case .contents:
            contentsList
        case .bookmarks:
            BKMarksViewBuilder().build(types: [.bookMark],
                                       highlightsProvider: highlightsProvider,
                                       pageNumber: markPageNumber,
                                       onSelect: onSelectMark)
        case .highlights:
            BKMarksViewBuilder().build(types: [.highlight, .note],
                                       highlightsProvider: highlightsProvider,
                                       pageNumber: markPageNumber,
                                       exportHeading: bookByline,
                                       highlightMenu: highlightMenu,
                                       onSelect: onSelectMark)
        }
    }

    /// The entry for the chapter being read: the last entry that points into it.
    private var currentEntryId: Int? {
        entries.last { $0.spineIndex == currentSpineIndex }?.id
            ?? entries.last { ($0.spineIndex ?? .max) < currentSpineIndex }?.id
    }

    #if os(macOS)
    /// Laid out like Books on the Mac: a heading, roomy rows without separators, sections indented under their
    /// chapter, and the chapter being read on a rounded highlight, scrolled into view.
    private var contentsList: some View {
        VStack(spacing: 0) {
            Text(L("Table of Contents"))
                .font(.headline)
                .foregroundStyle(.secondary)
                .padding(.vertical, 10)
            Divider()
                .padding(.horizontal, 16)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        if entries.isEmpty {
                            Text(L("This book has no table of contents."))
                                .foregroundStyle(.secondary)
                                .padding()
                        }
                        ForEach(entries) { entry in
                            BKMacContentsRow(entry: entry,
                                             page: pageNumber(entry),
                                             isCurrent: entry.id == currentEntryId) { onSelectEntry(entry) }
                                .id(entry.id)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                }
                .onAppear { proxy.scrollTo(currentEntryId, anchor: .center) }
            }
        }
    }
    #else
    private var contentsList: some View {
        List {
            if entries.isEmpty {
                Text(L("This book has no table of contents."))
                    .foregroundStyle(.secondary)
            }
            ForEach(entries) { entry in
                Button {
                    onSelectEntry(entry)
                } label: {
                    HStack {
                        Text(entry.label)
                            .font(entry.depth == 0 ? .body.weight(.semibold) : .body)
                            .foregroundStyle(entry.spineIndex == nil ? .secondary : .primary)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 8)
                        if entry.id == currentEntryId {
                            Image(systemName: "book.fill")
                                .foregroundStyle(.tint)
                                .accessibilityLabel(L("Current chapter"))
                        }
                        if let page = pageNumber(entry) {
                            Text("\(page)")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.leading, CGFloat(entry.depth) * 16)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(entry.spineIndex == nil)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }
    #endif
}

#if os(macOS)
/// One Contents row on the Mac; sections sit indented and lighter under their chapter.
private struct BKMacContentsRow: View {
    let entry: BKContentsEntry
    let page: Int?
    let isCurrent: Bool
    let onSelect: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 16) {
                Text(entry.label)
                    .font(.title3.weight(entry.depth == 0 ? .semibold : .regular))
                    .foregroundStyle(entry.spineIndex == nil ? .secondary : .primary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let page {
                    Text("\(page)")
                        .font(.title3.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.leading, 12 + CGFloat(entry.depth) * 24)
            .padding(.trailing, 12)
            .padding(.vertical, 10)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.primary.opacity(isCurrent ? 0.1 : isHovered ? 0.05 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(entry.spineIndex == nil)
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}
#endif
