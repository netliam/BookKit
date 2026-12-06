//
//  BKSearchView.swift
//  BookKit
//
//  Created by Liam Smith-Gales on 11/11/26.
//

import SwiftUI
import BookKitCore

struct BKSearchView: View {

    @ObservedObject var viewModel: BKSearchViewModel

    init(viewModel: BKSearchViewModel) {
        self.viewModel = viewModel
    }

    var body: some View {
        Group {
            if viewModel.query.isEmpty {
                recents
            } else {
                results
            }
        }
        .bkSearchField(text: $viewModel.query, prompt: L("In this book"), isBusy: viewModel.isSearching)
        .onSubmit(of: .search) { viewModel.rememberQuery() }
        .onSubmit { viewModel.rememberQuery() }
        // Closing the panel on a search that found something keeps it, as Return or opening a result does.
        .onDisappear { if viewModel.resultCount > 0 { viewModel.rememberQuery() } }
        .onChange(of: viewModel.query) { _ in
            viewModel.queryDidChange()
        }
        .navigationTitle(L("Search"))
        .bkInlineNavigationTitle()
    }

    /// Before typing: the last few searches, to run again.
    private var recents: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !viewModel.recentSearches.isEmpty {
                HStack {
                    Text(L("Recent Searches"))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(L("Clear")) { viewModel.clearRecentSearches() }
                        .buttonStyle(.plain)
                }
                ForEach(viewModel.recentSearches, id: \.self) { query in
                    Button {
                        viewModel.search(for: query)
                    } label: {
                        Label(query, systemImage: "magnifyingglass")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .font(.title3)
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
        #if os(iOS)
        .padding(.top, 12)
        .frame(maxHeight: .infinity, alignment: .top)
        #endif
    }

    private var results: some View {
        List {
            ForEach(viewModel.sections) { section in
                Section(section.title) {
                    ForEach(section.results) { result in
                        Button {
                            viewModel.select(result)
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text(snippet(for: result))
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                if let page = viewModel.pageNumber(result) {
                                    Text("\(page)")
                                        .font(.subheadline.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .accessibilityLabel(String(format: L("Page %lld"), page))
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            #if os(iOS)
            if viewModel.isSearching && !viewModel.sections.isEmpty {
                ProgressView().frame(maxWidth: .infinity)
            }
            #endif
            if viewModel.hasReachedLimit {
                Text(String(format: L("Showing the first %lld results. Refine your search to see more."), viewModel.resultLimit))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .bkInsetGroupedList()
        .overlay {
            if viewModel.isSearching && viewModel.sections.isEmpty {
                ProgressView()
            } else if viewModel.showsNoResults {
                Text(String(format: L("No results for “%@”."), viewModel.searchedQuery))
                    .foregroundStyle(.secondary)
                    .padding()
            }
        }
        #if os(macOS)
        .frame(minHeight: 420)  // A popover grows to fit the results, from just the field and recents.
        #endif
    }

    /// Context with the match emphasised.
    private func snippet(for result: BKSearchResult) -> AttributedString {
        var snippet = AttributedString(result.prefix)
        var match = AttributedString(result.match)
        match.inlinePresentationIntent = .stronglyEmphasized
        match.backgroundColor = Color.orange.opacity(0.3)
        snippet.append(match)
        snippet.append(AttributedString(result.suffix))
        return snippet
    }
}
