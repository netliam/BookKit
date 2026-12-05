//
//  BKWebView.swift
//  BookKit
//
//  Created by Josep Cerdá Penadés on 23/10/25.
//

import WebKit
import BookKitCore

final class BKWebView: WKWebView, WKScriptMessageHandler {

    private enum Constants {
        static let highlightTapped  = "highlightTapped"
    }

    var viewModel: BKWebViewModelProtocol!
    /// Line focus effect, present while the setting is on (see `setLineFocus(enabled:appearance:style:)`).
    private(set) var lineFocus: BKLineFocusController?
    /// The menu shown when a highlight is tapped (see BKWebView+HighlightMenu.swift).
    var highlightMenu: BKHighlightMenu?
    /// The page's theme, for views shown over it (footnotes). Set with the line focus and theme.
    var readerAppearance: BKReaderAppearance?
    #if os(macOS)
    /// Scroll-wheel and trackpad scrolls, for a reader that turns pages with them. Returns whether
    /// it used the event; otherwise the page scrolls as usual.
    var onScrollWheel: ((NSEvent) -> Bool)?
    /// Key presses, for a reader that turns pages with the arrow keys. Returns whether it used the
    /// event; otherwise WebKit handles it (scrolling, selection).
    var onKeyDown: ((NSEvent) -> Bool)?
    #endif

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        setupBindings()
        injectMessageHandlers()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupBindings()
        injectMessageHandlers()
    }

    deinit {
        teardown()
    }

    private func teardown() {
        configuration.userContentController.removeScriptMessageHandler(forName: Constants.highlightTapped)
        configuration.userContentController.removeScriptMessageHandler(forName: Self.linkTappedHandler)
    }

    private func setupBindings() {
        // Any page may show a highlight edited elsewhere (the note editor, another page of the chapter).
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(highlightDidChange(_:)),
                                               name: .bkHighlightDidChange,
                                               object: nil)
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(highlightDidDelete(_:)),
                                               name: .bkHighlightDidDelete,
                                               object: nil)
    }

    @objc private func highlightDidDelete(_ notification: Notification) {
        guard let uuid = notification.userInfo?[BKHighlight.notificationKey] as? String else { return }
        Task { @MainActor [weak self] in
            await self?.removeHighlight(uuid: uuid)
        }
    }

    @objc private func highlightDidChange(_ notification: Notification) {
        guard let highlight = notification.userInfo?[BKHighlight.notificationKey] as? BKHighlight else { return }
        Task { @MainActor [weak self] in
            await self?.updateDrawnHighlight(highlight)
        }
    }

    private func injectMessageHandlers() {
        teardown()
        // WKUserContentController retains its handlers strongly, so registering `self` directly
        // would keep every web view alive. The weak proxy lets `deinit` (and `teardown`) run.
        let handler = BKWeakScriptMessageHandler(target: self)
        configuration.userContentController.add(handler, name: Constants.highlightTapped)
        configuration.userContentController.add(handler, name: Self.linkTappedHandler)
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        switch message.name {
        case Constants.highlightTapped:
            handleHighlightTapped(message.body)
        case Self.linkTappedHandler:
            handleLinkTapped(message.body)
        default:
            break
        }
    }

    private func handleHighlightTapped(_ body: Any) {
        guard let dict = body as? [String: Any],
              let uuid = dict["uuid"] as? String,
              !uuid.isEmpty else { return }
        // The rect comes from getBoundingClientRect, in viewport points: this view's coordinates.
        let rect = (dict["rect"] as? String).map { bkRect(from: $0) } ?? .zero

        Task { @MainActor [weak self] in
            guard let self else { return }
            let highlights = await self.viewModel.loadHighlights()
            guard let highlight = highlights.first(where: { $0.uuid == uuid }) else { return }
            bkPresent(.highlightMenu(highlight), hook: self.viewModel.configuration.presentPanel) {
                self.showHighlightMenu(for: highlight, at: rect)
            }
        }
    }

    // MARK: - Edit menu

    #if os(macOS)
    /// Swaps WebKit's context menu on a selection for the reader's (see BKWebView+HighlightMenuMac.swift).
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        replaceSelectionMenu(menu)
    }

    override func scrollWheel(with event: NSEvent) {
        if onScrollWheel?(event) == true { return }
        super.scrollWheel(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if onKeyDown?(event) == true { return }
        super.keyDown(with: event)
    }
    #else
    /// Swaps the system edit menu for the Books-style selection menu (see `selectionMenuElements`).
    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .context else { return }
        let lookUp = Self.lookUpCommands(in: builder.menu(for: .lookup))
        let elements = selectionMenuElements(systemLookUp: lookUp)
        builder.replaceChildren(ofMenu: .root) { _ in elements }
    }

    override var canBecomeFirstResponder: Bool {
        return true
    }
    #endif
}

// MARK: - Theme

extension WKWebView {
    /// Switches a loaded chapter to another theme by replacing its injected theme style.
    /// Only for themes with the same font weight: colors don't change the layout, weight does.
    func applyTheme(_ appearance: BKReaderAppearance) async {
        (self as? BKWebView)?.readerAppearance = appearance
        let css = BKChapterHTMLBuilder.themeCSS(for: appearance)
        let id = BKChapterHTMLBuilder.themeStyleId
        _ = try? await evaluateJavaScriptAsync("""
        (function () {
            var style = document.getElementById('\(id)');
            if (!style) { style = document.createElement('style'); style.id = '\(id)'; document.head.appendChild(style); }
            style.textContent = \(css.jsLiteral);
            return 'ok';
        })()
        """)
    }
}

// MARK: - Navigation

extension WKNavigationAction {
    /// Whether a book page may load this: only local files and about: frames (blank, srcdoc).
    /// Links are posted as `linkTapped`, so neither they nor a form or meta refresh navigate away.
    var isAllowedInBook: Bool {
        // Links are posted as `linkTapped`; a form would load a page without the script policy.
        guard ![.linkActivated, .formSubmitted, .formResubmitted].contains(navigationType),
              let scheme = request.url?.scheme?.lowercased() else { return false }
        return scheme == "file" || scheme == "about"
    }
}

// MARK: - Selection

extension BKWebView {
    /// The selected text, trimmed, or `nil` when nothing is selected.
    func selectedText() async -> String? {
        let text = try? await evaluateJavaScriptAsync("window.getSelection().toString()")
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - Line focus

extension BKWebView {
    /// Turns line focus on or off. Call `lineFocus?.refresh(anchor:)` once the page is positioned.
    /// - Parameter textTrailingInset: Blank space at the right edge of the web view that isn't part of
    ///   the text column (the paged reader's column gap), so the guide outline hugs the text.
    func setLineFocus(enabled: Bool,
                      appearance: BKReaderAppearance,
                      style: BKLineFocusStyle,
                      textTrailingInset: CGFloat = 0) {
        readerAppearance = appearance
        #if os(iOS)
        lineFocus?.detach()
        lineFocus = enabled
            ? BKLineFocusController(webView: self, appearance: appearance, style: style, textTrailingInset: textTrailingInset)
            : nil
        #endif
    }
}

#if os(macOS)
extension BKWebView {
    /// A point in this view as the page sees it (from the top left), for JS hit tests.
    func viewportPoint(_ point: CGPoint) -> CGPoint {
        isFlipped ? point : CGPoint(x: point.x, y: bounds.height - point.y)
    }
}
#endif

// MARK: - Weak script message handler

@MainActor
private final class BKWeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    init(target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

// MARK: - Responder chain helper

extension BKWebView {
    var parentViewController: BKViewController? {
        var responder: BKResponder? = self
        while let r = responder {
            if let vc = r as? BKViewController { return vc }
            responder = r.nextResponder
        }
        return nil
    }
}

// MARK: - WKWebView evaluateJavaScript with async/await

extension WKWebView {
    /// Waits until fonts are loaded and layout has settled (see `waitForLayout` in EpubUtil.js).
    /// Replaces fixed delays: usually a couple of frames; off screen, fonts plus `frameTimeout`.
    @MainActor
    func waitForLayout(frameTimeout: TimeInterval = 0.1, totalTimeout: TimeInterval = 2) async {
        let frameMilliseconds = Int(frameTimeout * 1000)
        let totalMilliseconds = Int(totalTimeout * 1000)
        _ = try? await callAsyncJavaScript("return await waitForLayout(\(frameMilliseconds), \(totalMilliseconds));",
                                           arguments: [:],
                                           in: nil,
                                           contentWorld: .page)
    }

    @MainActor
    func evaluateJavaScriptAsync(_ javaScript: String) async throws -> String? {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String?, Error>) in
            self.evaluateJavaScript(javaScript) { result, error in
                if let error = error {
                    cont.resume(throwing: error)
                } else {
                    cont.resume(returning: result as? String)
                }
            }
        }
    }
}
