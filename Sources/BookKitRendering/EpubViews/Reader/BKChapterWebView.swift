//
//  BKChapterWebView.swift
//  BookKit
//
//  Created by Josep Cerdá Penadés on 16/10/25.
//

import SwiftUI
import WebKit
import BookKitCore

enum BKChapterViewAction {
    case totalPageCount(count: Int, spineIndex: Int)
    case currentPage(index: Int, totalPages: Int, spineIndex: Int)
    case canTouch(enable: Bool)
    case coordsFirstNodeOfPage(orientation: BKBookrOrientation, spineIndex: Int, coords: String, isBookMark: Bool)
    case navigateToNextChapter
    case navigateToPreviousChapter
    case showNote(highlight: BKHighlight)
    /// Open the book search for this text.
    case searchBook(query: String)
    /// Paged reader: the page on screen now belongs to `spineIndex`.
    case spineDidChange(spineIndex: Int)
    /// Size of the area a page is laid out in, for whole-book pagination.
    case pageLayout(size: CGSize)
    /// The reader tapped the page: show or hide the reader controls.
    case toggleChrome
    /// A link that isn't a footnote: another place in the book, or a web page.
    case openLink(URL)
}

#if os(macOS)
extension BKChapterWebView: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView { makeWebView(context: context) }
    func updateNSView(_ webView: WKWebView, context: Context) { update(webView, context: context) }
}
#else
extension BKChapterWebView: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView { makeWebView(context: context) }
    func updateUIView(_ webView: WKWebView, context: Context) { update(webView, context: context) }
}
#endif

@MainActor
struct BKChapterWebView {

    @ObservedObject var viewModel: BKChapterWebViewModel

    func makeWebView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsAirPlayForMediaPlayback = false
        #if os(iOS)
        config.allowsInlineMediaPlayback = true
        // Like Books: the selection grows by character, across paragraphs, instead of snapping to whole blocks.
        config.selectionGranularity = .character
        #endif
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        // config.preferences.javaScriptEnabled = true

        let webView = BKWebViewBuilder().build(frame: .zero,
                                               configuration: config,
                                               router: viewModel)
        if #available(iOS 14.0, *) {
            webView.configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        }
        #if DEBUG
        if #available(iOS 16.4, *) {
            webView.isInspectable = true
        }
        #endif
        webView.navigationDelegate = context.coordinator
        #if os(macOS)
        // Transparent, like `isOpaque = false` on iOS.
        webView.setValue(false, forKey: "drawsBackground")
        webView.allowsBackForwardNavigationGestures = false
        webView.onScrollWheel = { [weak coordinator = context.coordinator, weak webView] event in
            guard let webView else { return false }
            coordinator?.scrollWheel(event, in: webView)
            return false
        }
        let click = NSClickGestureRecognizer(target: context.coordinator,
                                             action: #selector(Coordinator.handleChromeTap(_:)))
        // Clicks still reach the page, for links, highlights and selection.
        click.delaysPrimaryMouseButtonEvents = false
        webView.addGestureRecognizer(click)
        #else
        webView.scrollView.decelerationRate = .normal
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.allowsBackForwardNavigationGestures = false

        webView.scrollView.isPagingEnabled = true
        webView.scrollView.showsHorizontalScrollIndicator = false
        webView.scrollView.showsVerticalScrollIndicator = false
        webView.scrollView.alwaysBounceHorizontal = false
        webView.scrollView.alwaysBounceVertical = viewModel.userPreferences.getBookOrientation() == .vertical
        webView.scrollView.bounces = viewModel.userPreferences.getBookOrientation() == .vertical
        webView.scrollView.isDirectionalLockEnabled = true
        webView.scrollView.delegate = context.coordinator
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.isUserInteractionEnabled = true // (scrolling stays managed by TabView disable)
        let tap = UITapGestureRecognizer(target: context.coordinator,
                                         action: #selector(Coordinator.handleChromeTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        webView.addGestureRecognizer(tap)
        #endif

        webView.setLineFocus(enabled: viewModel.userPreferences.getLineFocus() && viewModel.configuration.showsLineGuide,
                             appearance: viewModel.appearance,
                             style: viewModel.userPreferences.getLineFocusStyle())
        context.coordinator.lazyWebView = webView
        context.coordinator.appliedAppearance = viewModel.appearance

        return webView
    }

    func update(_ webView: WKWebView, context: Context) {
        // A color-only theme change (the font weight is part of the view's id) recolors in place.
        if let applied = context.coordinator.appliedAppearance, applied != viewModel.appearance,
           let readerWebView = webView as? BKWebView {
            let appearance = viewModel.appearance
            let lineFocusStyle = readerWebView.lineFocus?.style
            context.coordinator.appliedAppearance = appearance
            Task { [weak readerWebView] in
                guard let readerWebView else { return }
                await readerWebView.applyTheme(appearance)
                if let lineFocusStyle {
                    readerWebView.setLineFocus(enabled: true, appearance: appearance, style: lineFocusStyle)
                    await readerWebView.lineFocus?.refresh(anchor: .keep)
                }
            }
        }
        // Avoid redundant loads using a tracker on the coordinator
        // (webView.url is unreliable with loadHTMLString)
        if context.coordinator.currentChapterURL != viewModel.chapterURL {
            let htmlContent = BKChapterHTMLBuilder.html(pathtofile: viewModel.chapterURL.path,
                                                        userPreferences: viewModel.userPreferences,
                                                        appearance: viewModel.appearance,
                                                        fixedLayout: viewModel.isFixedLayout,
                                                        fonts: viewModel.configuration.fonts)
            webView.loadHTMLString(htmlContent, baseURL: viewModel.chapterURL.deletingLastPathComponent())
            context.coordinator.currentChapterURL = viewModel.chapterURL
            webView.bkFade(to: 0, duration: BKChapterWebView.Constants.fadeDuration)
            viewModel.onAction(.canTouch(enable: false))
        }
        context.coordinator.readAccessURL = viewModel.readAccessURL
    }

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator(spineIndex: viewModel.spineIndex,
                                      userPreferences: viewModel.userPreferences,
                                      onAction: viewModel.onAction)
        coordinator.viewModel = viewModel
        viewModel.coordinator = coordinator
        return coordinator
    }
}
