//
//  BKReaderChapterView.swift
//  BookKit
//
//  Created by Josep Cerdá Penadés on 16/10/25.
//

import SwiftUI
import BookKitCore

/// The reader: pages fill the screen and a few floating controls sit
/// on top of them (close, pages left, bookmark; progress and a menu at the bottom).
public struct BKReaderView: View {

    @Environment(\.dismiss) var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @StateObject var viewModel: BKReaderViewModel

    /// The view model is made once, when the view first appears, and kept while the view stays in
    /// place, however often the host's view is redrawn. Give the reader an `.id` to open another book.
    init(viewModel: @autoclosure @escaping () -> BKReaderViewModel) {
        _viewModel = StateObject(wrappedValue: viewModel())
    }

    /// The full controls show when toggled on, and always with VoiceOver (it can't tap to reveal them).
    var showsChrome: Bool {
        viewModel.isChromeVisible || voiceOverEnabled
    }

    public var body: some View {
        ZStack {
            viewModel.backgroundColor
                .ignoresSafeArea()
            if viewModel.isPagedMode {
                // Edge to edge, so the page turn covers the whole screen. Pages inset their text
                // by the safe area plus `BKReaderChrome` to stay clear of the controls.
                BKPagedReaderView(viewModel: viewModel)
                    .ignoresSafeArea()
            } else {
                scrollingReader
            }
        }
        .overlay(alignment: .top) {
            topChrome
        }
        .overlay(alignment: .bottom) {
            bottomChrome
        }
        .readerWindow(viewModel)
        .background(keyboardShortcuts)
        .navigationBarBackButtonHidden(true)
        .sheet(isPresented: $viewModel.showSettings) {
            sheetSettingsView
        }
        .sheet(isPresented: $viewModel.showContents) {
            sheetContentsView
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $viewModel.showSearch) {
            sheetSearchView
        }
        .sheet(isPresented: $viewModel.showShare) {
            BKShareSheet(items: [viewModel.shareText])
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $viewModel.showNote) {
            if let highlight = viewModel.pendingNoteHighlight {
                BKNotesViewBuilder().build(
                    highlight: highlight,
                    readerContext: viewModel,
                    userPreferences: viewModel.userPreferences,
                    appearance: viewModel.appearance
                )
            }
        }
        .onAppear {
            viewModel.dismissReader = { dismiss() }
            viewModel.systemIsDark = colorScheme == .dark
            viewModel.readerDidAppear()
        }
        .onChange(of: colorScheme) { newValue in
            viewModel.systemIsDark = newValue == .dark
        }
        .onChange(of: viewModel.currentSelection) { _ in
            viewModel.handleSelectionDidChange()
        }
        .task {
            await viewModel.loadBookmarks()
        }
        .onDisappear {
            viewModel.readerDidDisappear()
        }
    }

    /// Vertical (scrolling) mode: one scrolling web view per chapter.
    private var scrollingReader: some View {
        #if os(macOS)
        // No paged TabView on macOS: the current chapter only, replaced as the reader moves on.
        scrollingChapter(viewModel.currentSelection)
            .id(viewModel.currentSelection)
        #else
        TabView(selection: $viewModel.currentSelection) {
            ForEach(0..<viewModel.bookSpines.count, id: \.self) { idx in
                scrollingChapter(idx)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        #endif
    }

    private func scrollingChapter(_ idx: Int) -> some View {
        Group {
            if let chapterURL = viewModel.chapterURL(for: idx) {
                chapterView(chapterURL, idx: idx)
                    .padding(.horizontal, viewModel.textLayout.margins.inset)
                    .padding(.top, BKReaderChrome.insets(for: viewModel.configuration.controls).top)
                    .padding(.bottom, BKReaderChrome.insets(for: viewModel.configuration.controls).bottom)
                    .id(viewModel.readerConfigId(for: idx))
            } else {
                Text(String(format: L("Unable to open section %lld."), idx + 1))
                    .foregroundStyle(viewModel.textColor)
                    .padding()
            }
        }
        .tag(idx)
        .gesture(viewModel.gesture)
    }

    private func chapterView(_ chapterURL: URL, idx: Int) -> some View {
        let view = BKChapterWebViewBuilder().build(
            chapterURL: chapterURL,
            spineIndex: idx,
            userPreferences: viewModel.userPreferences,
            appearance: viewModel.appearance,
            readerContext: viewModel
        ) { [weak viewModel] action in
            viewModel?.handle(action, chapterURL: chapterURL)
        }
        return view
            .onAppear { [weak viewModel] in
                viewModel?.registerChapterViewModel(view.viewModel, for: idx)
            }
    }
}

// MARK: - Closing and keyboard

extension BKReaderView {
    /// Closes the reader: the host's `onClose` (its own window), or dismiss (pushed or presented).
    func close() {
        viewModel.dismissReader = { dismiss() }
        viewModel.controllerClose()
    }

    /// ⌘F searches and Esc closes. Page turning keys are on the pager (`BKPagedReaderController`).
    var keyboardShortcuts: some View {
        ZStack {
            if viewModel.configuration.showsSearch {
                Button("") { viewModel.present(.search("")) }
                    .keyboardShortcut("f", modifiers: .command)
            }
            Button("") { close() }
                .keyboardShortcut(.cancelAction)
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private extension View {
    /// Tracks the iOS window scene (brightness, rotation lock) and hides the navigation bar; a Mac
    /// window has neither.
    func readerWindow(_ viewModel: BKReaderViewModel) -> some View {
        #if os(iOS)
        background(BKWindowSceneReader { viewModel.windowScene = $0 })
            .toolbar(.hidden, for: .navigationBar)
        #else
        self
        #endif
    }
}

#if os(iOS)
/// Reports the window scene the reader is shown in, as it moves between windows.
struct BKWindowSceneReader: UIViewRepresentable {
    let onChange: (UIWindowScene?) -> Void

    func makeUIView(context: Context) -> View {
        let view = View()
        view.onChange = onChange
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: View, context: Context) {
        view.onChange = onChange
    }

    final class View: UIView {
        var onChange: ((UIWindowScene?) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onChange?(window?.windowScene)
        }
    }
}
#endif

#if DEBUG

#Preview {
    NavigationStack {
        BKReaderViewBuilderMock.build(.mock, spineIndex: 0)
    }
}

#endif
