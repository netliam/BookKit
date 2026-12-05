//
//  BKPagedReaderController.swift
//  BookKit
//
//  Created by Liam Smith-Gales on 11/11/26.
//

import SwiftUI
import BookKitCore

/// Commands the reader view model sends to the paged reader.
@MainActor
protocol BKPagedReaderNavigating: AnyObject {
    func show(spineIndex: Int, coords: String?)
    func show(spineIndex: Int, searchQuery: String, occurrence: Int)
    func show(spineIndex: Int, fragment: String?)
    /// Shows a page (0-based) of a chapter, clamped to the chapter's pages.
    func show(spineIndex: Int, page: Int)
    /// Text the reader has selected on the current page, if any.
    func selectedText() async -> String?
    /// Turns to the next or previous page, as a swipe would.
    func turnPage(forward: Bool)
    /// Pages of the chapter on screen counting each column of a spread; `nil` until laid out.
    var currentColumnCount: Int? { get }
    /// The chapter's pages on screen (1-based, each column a page), and whether the spread also
    /// shows the previous chapter's last page (-1) or the next chapter's first (1).
    var currentSpread: (columns: ClosedRange<Int>, edge: Int)? { get }
    /// Page (0-based, in its chapter) that a saved position falls on, using the page on screen.
    func pageIndex(forCoords coords: String) async -> Int?
    func saveBookmark()
}

/// Horizontal reader built on `UIPageViewController`, one `BKPageWebViewController` per page.
///
/// The pages before and after the current one are created ahead of time and parked in a hidden
/// container behind the page view controller, so their web views have loaded and paginated by the
/// time a page turn starts. The transition style can't change after init, so changing it (or any
/// layout-affecting setting) rebuilds the page view controller at the current reading position.
///
/// macOS has no `UIPageViewController`: the controller shows the current page itself and swaps it
/// for its neighbour on a turn (without an animation), with the same preloading and page cache.
final class BKPagedReaderController: BKViewController {

    private enum Constants {
        /// Width of the page-turning tap zones at each edge, as a fraction of the page.
        static let edgeTapFraction: CGFloat = 0.2
        /// How much the page under a turning sheet is darkened (light themes) or lightened (dark).
        static let turnDimLight: Float = 0.18
        static let turnDimDark: Float = 0.12
        /// The resize cover's fade, matching a page's fade in.
        static let fadeDuration: TimeInterval = 0.25
    }

    private let book: BKEpubBook
    private let userPreferences: BKUserPreferencesProtocol
    private let readerContext: any BKChapterReaderContextProtocol
    private let onAction: (BKChapterViewAction, URL?) -> Void

    #if os(macOS)
    /// The page on screen, a child view controller above the preload container.
    private var shownPage: BKPageWebViewController?
    /// The trackpad swipe so far, to turn the page once it ends.
    private var swipeDelta: CGSize = .zero
    /// When a mouse wheel last turned the page, so one flick doesn't turn many.
    private var lastWheelTurn: Date = .distantPast
    /// The page turn on screen now, if any (following a swipe, or finishing).
    private var turn: Turn?
    /// Over the page under a turning sheet, darkening or lightening it.
    private lazy var turnDim: NSView = {
        let dim = NSView()
        dim.wantsLayer = true
        return dim
    }()
    /// Behind a sliding page, the window-sized sheet it's printed on, so the margins the host leaves
    /// around the reader move with the page instead of being left behind.
    private lazy var turnSheet: NSView = {
        let sheet = NSView()
        sheet.wantsLayer = true
        return sheet
    }()
    #else
    private(set) var pageViewController: UIPageViewController?
    #endif
    /// Hosts preloaded pages off screen (behind the opaque page view controller) so they lay out and render.
    private let preloadContainer = BKView()
    /// Current page plus its preloaded neighbours.
    private var cachedPages: [BKPageWebViewController] = []
    /// Web views from pages that left the cache, reused by the next pages created.
    private var recycledWebViews: [BKPageWebViewController.RecycledWebView] = []
    private let maxRecycledWebViews = 2
    /// Page count per spine index for the current layout. Lets the data source answer page turns
    /// before the current page has finished paginating (e.g. when flipping quickly).
    private var pageCounts: [Int: Int] = [:]
    /// Columns per spine index for the current layout, from pages that have loaded.
    private var loadedColumnCounts: [Int: Int] = [:]
    /// Whether each chapter starts on the right-hand page of a spread (1) or the left (0), once
    /// decided; kept until the layout changes so turning back and forth pairs pages the same way.
    private var shifts: [Int: Int] = [:]
    /// The whole-book count's columns per chapter for the current layout (complete or not).
    var bookColumnCounts: [Int: Int] = [:]

    private var configId: String
    private var appearance: BKReaderAppearance
    private var lineFocusEnabled: Bool
    private var lineFocusStyle: BKLineFocusStyle
    /// Start position waiting for the first layout pass.
    private var pendingStart: (spineIndex: Int, target: BKPageTarget)?
    private var lastLayoutSize: CGSize = .zero
    private var reloadTask: Task<Void, Never>?

    init(book: BKEpubBook,
         spineIndex: Int,
         coords: String?,
         configId: String,
         appearance: BKReaderAppearance,
         userPreferences: BKUserPreferencesProtocol,
         readerContext: any BKChapterReaderContextProtocol,
         onAction: @escaping (BKChapterViewAction, URL?) -> Void) {
        self.book = book
        self.configId = configId
        self.appearance = appearance
        self.lineFocusEnabled = userPreferences.getLineFocus() && readerContext.configuration.showsLineGuide
        self.lineFocusStyle = userPreferences.getLineFocusStyle()
        self.userPreferences = userPreferences
        self.readerContext = readerContext
        self.onAction = onAction
        self.pendingStart = (spineIndex, Self.target(for: coords))
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var currentPage: BKPageWebViewController? {
        #if os(macOS)
        shownPage
        #else
        pageViewController?.viewControllers?.first as? BKPageWebViewController
        #endif
    }

    /// Pages the page view controller holds (the current one and, for slides, its neighbours).
    private var hostedPages: [BKPageWebViewController] {
        #if os(macOS)
        shownPage.map { [$0] } ?? []
        #else
        pageViewController?.children.compactMap { $0 as? BKPageWebViewController } ?? []
        #endif
    }

    private var backgroundColor: BKColor {
        appearance.uiBackgroundColor
    }

    // MARK: - Lifecycle

    #if os(macOS)
    override func loadView() {
        view = NSView()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.bkBackgroundColor = backgroundColor
        preloadContainer.frame = view.bounds
        preloadContainer.autoresizingMask = [.width, .height]
        view.addSubview(preloadContainer)

        let click = NSClickGestureRecognizer(target: self, action: #selector(handleChromeClick(_:)))
        // Clicks still reach the page, for links, highlights and selection.
        click.delaysPrimaryMouseButtonEvents = false
        view.addGestureRecognizer(click)

        NotificationCenter.default.addObserver(self, selector: #selector(windowWillStartLiveResize(_:)),
                                               name: NSWindow.willStartLiveResizeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(windowDidEndLiveResize(_:)),
                                               name: NSWindow.didEndLiveResizeNotification, object: nil)
    }

    @objc private func windowWillStartLiveResize(_ notification: Notification) {
        guard notification.object as? NSWindow === view.window else { return }
        // Pictured before the page changes size.
        resizedSinceCover = false
        coverPageForResize()
        onAction(.liveResize(true), nil)
    }

    @objc private func windowDidEndLiveResize(_ notification: Notification) {
        guard notification.object as? NSWindow === view.window else { return }
        // Let go without changing size: no new page is coming.
        if !resizedSinceCover { uncoverPage() }
        onAction(.liveResize(false), nil)
    }

    /// A blurred picture of the page, over it while the window is resized, until the page has been laid
    /// out at the new size.
    private var resizeCover: NSImageView?
    /// The size changed since the cover went up, so a relaid-out page will replace it.
    private var resizedSinceCover = false
    /// Takes the cover away if no page loads (e.g. a chapter that fails to open).
    private var resizeCoverTimeout: Task<Void, Never>?

    private func coverPageForResize() {
        resizeCoverTimeout?.cancel()
        resizeCoverTimeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            self?.uncoverPage()
        }
        guard resizeCover == nil, let page = shownPage else { return }
        let cover = NSImageView(frame: view.bounds)
        cover.autoresizingMask = [.width, .height]
        cover.imageScaling = .scaleAxesIndependently
        cover.wantsLayer = true
        cover.bkBackgroundColor = backgroundColor
        cover.alphaValue = 0
        view.addSubview(cover)
        resizeCover = cover
        Task {
            if let image = await page.snapshot() { cover.image = Self.blurred(image) }
            cover.bkFade(to: 1, duration: Constants.fadeDuration)
        }
    }

    private func uncoverPage() {
        resizeCoverTimeout?.cancel()
        guard let cover = resizeCover else { return }
        resizeCover = nil
        cover.bkFade(to: 0, duration: Constants.fadeDuration)
        Task {
            try? await Task.sleep(nanoseconds: UInt64(Constants.fadeDuration * 1_000_000_000))
            cover.removeFromSuperview()
        }
    }

    private static func blurred(_ image: NSImage) -> NSImage? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let input = CIImage(cgImage: cgImage)
        let output = input.clampedToExtent().applyingGaussianBlur(sigma: 24).cropped(to: input.extent)
        let blurred = NSImage(size: image.size)
        blurred.addRepresentation(NSCIImageRep(ciImage: output))
        return blurred
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        // So the page keys work before anything else (a selection) has taken the keyboard.
        view.window?.makeFirstResponder(self)
    }

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if !handlePageKey(event) { super.keyDown(with: event) }
    }

    /// ← → space ⇧space Page Up/Down turn the page. Returns whether `event` was one.
    func handlePageKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let forward: Bool
        switch event.specialKey {
        case .rightArrow? where modifiers.isEmpty, .pageDown?: forward = true
        case .leftArrow? where modifiers.isEmpty, .pageUp?: forward = false
        default:
            guard event.charactersIgnoringModifiers == " ", modifiers.isSubset(of: .shift) else { return false }
            forward = modifiers.isEmpty
        }
        turnPage(forward: forward)
        return true
    }

    /// A horizontal trackpad swipe moves the page with the fingers and turns it when let go past
    /// the saved swipe threshold (with no animation set, it turns once the swipe ends); a mouse wheel turns
    /// one page a flick.
    override func scrollWheel(with event: NSEvent) {
        let delta = CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY)
        if event.phase == [] && event.momentumPhase == [] {
            let amount = abs(delta.height) > abs(delta.width) ? delta.height : delta.width
            guard amount != 0, Date().timeIntervalSince(lastWheelTurn) > 0.35 else { return }
            lastWheelTurn = Date()
            turnPage(forward: amount < 0)
            return
        }
        // The swipe's momentum after the fingers lift doesn't move the page.
        guard event.momentumPhase == [] else { return }
        if event.phase == .began { swipeDelta = .zero }
        swipeDelta.width += delta.width
        swipeDelta.height += delta.height
        // Content follows the fingers: swiping left brings in the next page.
        let forward = swipeDelta.width < 0
        if event.phase == .ended || event.phase == .cancelled {
            if let turn, turn.isFollowingSwipe {
                endTurn(commit: event.phase == .ended && turn.progress >= userPreferences.getSwipeTurnThreshold())
            } else if event.phase == .ended, !turnsAnimate, abs(swipeDelta.width) > max(40, abs(swipeDelta.height)) {
                turnPage(forward: forward)
            }
            return
        }
        guard event.phase == .changed, turnsAnimate else { return }
        if turn?.isFollowingSwipe != true {
            guard abs(swipeDelta.width) > max(8, abs(swipeDelta.height)),
                  let current = currentPage,
                  let spec = forward ? spec(after: current) : spec(before: current) else { return }
            beginTurn(to: dequeuePage(spineIndex: spec.spineIndex, target: spec.target), forward: forward)
        }
        guard let turn else { return }
        let width = max(view.bounds.width, 1)
        updateTurn(progress: (turn.forward ? -swipeDelta.width : swipeDelta.width) / width)
    }

    @objc private func handleChromeClick(_ recognizer: NSClickGestureRecognizer) {
        let point = recognizer.location(in: view)
        let windowPoint = recognizer.location(in: nil)
        Task { @MainActor [weak self] in
            guard let self else { return }
            // A click on a highlight opens its menu; it isn't also a page click.
            if await self.currentPage?.hasHighlight(atWindowPoint: windowPoint) == true { return }
            self.handlePageTap(at: point)
        }
    }
    #else
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = backgroundColor
        preloadContainer.frame = view.bounds
        preloadContainer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        preloadContainer.isUserInteractionEnabled = false
        view.addSubview(preloadContainer)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleChromeTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        view.addGestureRecognizer(tap)

        // Holding a finger down selects text; it mustn't also count as a tap when it lifts.
        let press = UILongPressGestureRecognizer(target: nil, action: nil)
        press.minimumPressDuration = 0.3
        press.cancelsTouchesInView = false
        press.delegate = self
        view.addGestureRecognizer(press)
        tap.require(toFail: press)

        // Two-finger trackpad (and mouse wheel) swipes turn the page; touches are left to the pager.
        let trackpad = UIPanGestureRecognizer(target: self, action: #selector(handleTrackpadSwipe(_:)))
        trackpad.allowedScrollTypesMask = .continuous
        trackpad.allowedTouchTypes = []
        view.addGestureRecognizer(trackpad)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // So the page keys work before anything else (a selection) has taken the keyboard.
        becomeFirstResponder()
    }

    override var canBecomeFirstResponder: Bool { true }

    /// ← → space ⇧space Page Up/Down turn the page.
    override var keyCommands: [UIKeyCommand]? {
        let keys: [(String, UIKeyModifierFlags, Selector)] = [
            (UIKeyCommand.inputRightArrow, [], #selector(nextPage)),
            (UIKeyCommand.inputLeftArrow, [], #selector(previousPage)),
            (" ", [], #selector(nextPage)),
            (" ", .shift, #selector(previousPage)),
            (UIKeyCommand.inputPageDown, [], #selector(nextPage)),
            (UIKeyCommand.inputPageUp, [], #selector(previousPage))
        ]
        return keys.map { input, modifiers, action in
            let command = UIKeyCommand(input: input, modifierFlags: modifiers, action: action)
            // Before the web view's own handling (scrolling, which pages don't use).
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
    }

    @objc private func nextPage() { turnPage(forward: true) }
    @objc private func previousPage() { turnPage(forward: false) }

    @objc private func handleTrackpadSwipe(_ recognizer: UIPanGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        let translation = recognizer.translation(in: view)
        guard abs(translation.x) > max(40, abs(translation.y)) else { return }
        // Content follows the fingers: swiping left brings in the next page.
        turnPage(forward: translation.x < 0)
    }

    /// Taps near the left/right edge turn the page; a tap anywhere else toggles the reader controls.
    /// (The page view controller's own edge taps never fire: the web view takes the touch.)
    @objc private func handleChromeTap(_ recognizer: UITapGestureRecognizer) {
        let point = recognizer.location(in: view)
        Task { @MainActor [weak self] in
            guard let self else { return }
            // A tap on a highlight opens its menu; it isn't also a page tap.
            if await BKWebView.hasHighlight(at: point, in: self.view) { return }
            self.handlePageTap(at: point)
        }
    }
    #endif

    private func handlePageTap(at point: CGPoint) {
        let x = point.x / max(view.bounds.width, 1)
        if x > 1 - Constants.edgeTapFraction {
            turnPage(forward: true)
        } else if x < Constants.edgeTapFraction {
            turnPage(forward: false)
        } else {
            onAction(.toggleChrome, nil)
        }
    }

    private var isTurningPage = false

    var currentColumnCount: Int? { currentPage?.columnCount }

    var currentSpread: (columns: ClosedRange<Int>, edge: Int)? {
        guard let page = currentPage, let columns = page.visibleColumns else { return nil }
        return (columns, page.companion.map { $0.companionSide == .left ? -1 : 1 } ?? 0)
    }

    /// Turns the page with the current transition (curl or slide), like a swipe would.
    func turnPage(forward: Bool) {
        #if os(macOS)
        // A turn still finishing ends now, so quick key presses keep up.
        finishTurnNow()
        guard let current = currentPage,
              let spec = forward ? spec(after: current) : spec(before: current) else { return }
        let page = dequeuePage(spineIndex: spec.spineIndex, target: spec.target)
        if turnsAnimate {
            beginTurn(to: page, forward: forward)
            endTurn(commit: true)
        } else {
            show(page)
            currentPageDidSettle()
        }
        #else
        guard !isTurningPage, let pageViewController, let current = currentPage else { return }
        let next = forward
            ? self.pageViewController(pageViewController, viewControllerAfter: current)
            : self.pageViewController(pageViewController, viewControllerBefore: current)
        guard let next else { return }
        isTurningPage = true
        pageViewController.setViewControllers([next], direction: forward ? .forward : .reverse, animated: true) { [weak self] _ in
            // Programmatic turns don't call didFinishAnimating, so settle here.
            self?.isTurningPage = false
            self?.currentPageDidSettle()
        }
        #endif
    }

    #if os(macOS)
    /// Puts `page` on screen in place of the page there now, at once (a jump from the contents,
    /// search or a mark, or a turn with no animation).
    private func show(_ page: BKPageWebViewController) {
        finishTurnNow()
        let old = shownPage.flatMap { $0 === page ? nil : $0 }
        place(page)
        // Above the preload container (and so hiding the pages loading in it).
        view.addSubview(page.view)
        shownPage = page
        old?.view.removeFromSuperview()
        old?.removeFromParent()
    }

    private func place(_ page: BKPageWebViewController) {
        if page.parent !== self { addChild(page) }
        page.view.wantsLayer = true
        page.view.frame = view.bounds
        page.view.autoresizingMask = [.width, .height]
        resetTurnState(of: page.view)
    }

    private func resetTurnState(of page: NSView) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        page.layer?.removeAllAnimations()
        page.frame = view.bounds
        page.alphaValue = 1
        page.layer?.cornerRadius = 0
        page.layer?.masksToBounds = false
        CATransaction.commit()
    }

    // MARK: Page turns

    /// A turn between two pages, like a stack of paper. Slide moves one sheet: forward, the current
    /// page lifts off to the left, uncovering the next; back, the previous page comes in from the left
    /// over the current one. The page underneath is dimmed while covered. Fade fades the new page in.
    final class Turn {
        let page: BKPageWebViewController
        let old: BKPageWebViewController
        let forward: Bool
        let transition: BKPageTransition
        /// 0 at the old page, 1 at the new.
        var progress: CGFloat = 0
        /// Set once the turn is let go: whether it lands on the new page.
        var commits: Bool?
        var isFollowingSwipe: Bool { commits == nil }

        init(page: BKPageWebViewController, old: BKPageWebViewController, forward: Bool, transition: BKPageTransition) {
            self.page = page
            self.old = old
            self.forward = forward
            self.transition = transition
        }

        /// The page that moves; the other stays still under it.
        var top: NSView { transition == .slide && forward ? old.view : page.view }
        var under: NSView { top === page.view ? old.view : page.view }
    }

    /// Whether turns animate: the Page Turn setting isn't None, and Reduce Motion is off.
    private var turnsAnimate: Bool {
        userPreferences.getPageTransition() != .none && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// Lays out a turn to `page` at its start (progress 0); `updateTurn` and `endTurn` move it.
    func beginTurn(to page: BKPageWebViewController, forward: Bool) {
        finishTurnNow()
        guard let old = shownPage, old !== page else { return }
        let turn = Turn(page: page, old: old, forward: forward,
                        transition: userPreferences.getPageTransition() == .fade ? .fade : .slide)
        place(page)
        if turn.top === page.view {
            view.addSubview(page.view)
        } else {
            view.addSubview(page.view, positioned: .below, relativeTo: old.view)
        }
        if turn.transition == .slide {
            // The whole window, not just this view: the host may inset the reader (e.g. for arrows).
            // Bottom to top: the page underneath, the dim over it, the sheet, the moving page.
            turnDim.frame = windowRect
            turnDim.autoresizingMask = [.width, .height]
            turnDim.layer?.backgroundColor = (appearance.isDark ? NSColor.white : NSColor.black).cgColor
            view.addSubview(turnDim, positioned: .below, relativeTo: turn.top)
            let radius = readerContext.configuration.turningPageCornerRadius
            turnSheet.layer?.backgroundColor = backgroundColor.cgColor
            turnSheet.layer?.cornerRadius = radius
            turnSheet.layer?.cornerCurve = .continuous
            view.addSubview(turnSheet, positioned: .below, relativeTo: turn.top)
            // For a reader that fills its window, its own corners are the sheet's.
            turn.top.layer?.cornerRadius = radius
            turn.top.layer?.cornerCurve = .continuous
            turn.top.layer?.masksToBounds = true
        }
        self.turn = turn
        updateTurn(progress: 0)
    }

    /// Moves the turn to `progress` (0 at the old page, 1 at the new), as a swipe goes.
    func updateTurn(progress: CGFloat) {
        guard let turn else { return }
        turn.progress = min(max(progress, 0), 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        apply(turnState(turn, at: turn.progress), to: turn)
        CATransaction.commit()
    }

    /// Lets the turn go: it finishes on the new page (`commit`) or goes back to the old one.
    func endTurn(commit: Bool) {
        guard let turn, turn.commits == nil else { return }
        turn.commits = commit
        if commit {
            shownPage = turn.page
            turn.old.removeFromParent()
            currentPageDidSettle()
        }
        let target: CGFloat = commit ? 1 : 0
        // A whole turn takes 0.25 s; a swipe let go partway takes the rest of that.
        let duration = max(0.1, 0.25 * Double(abs(target - turn.progress)))
        // From the turn's own state, not the layers': a turn just laid out hasn't been drawn yet.
        // The page moves by its frame (AppKit's own model, which layout doesn't reset); the animation
        // on top is additive, from where it was to where it's going.
        let from = turnState(turn, at: turn.progress)
        let state = turnState(turn, at: target)

        CATransaction.begin()
        CATransaction.setAnimationDuration(duration)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        CATransaction.setCompletionBlock { [weak self, weak turn] in
            guard let self, let turn, self.turn === turn else { return }
            self.finish(turn)
        }
        for (layer, keyPath, fromValue, toValue) in [
            (turn.top.layer, "transform.translation.x", from.offset - state.offset as Any, 0 as Any),
            (turnSheet.layer, "transform.translation.x", from.offset - state.offset as Any, 0 as Any),
            (turn.top.layer, "opacity", from.opacity as Any, state.opacity as Any),
            (turnDim.layer, "opacity", from.dim as Any, state.dim as Any)
        ] {
            guard let layer else { continue }
            let animation = CABasicAnimation(keyPath: keyPath)
            animation.fromValue = fromValue
            animation.toValue = toValue
            animation.isAdditive = keyPath.hasPrefix("transform")
            layer.add(animation, forKey: "bkTurn.\(keyPath)")
        }
        CATransaction.setDisableActions(true)
        apply(state, to: turn)
        CATransaction.commit()
    }

    /// Ends a turn that's still on screen at once, where it was going (back, if still following a swipe).
    private func finishTurnNow() {
        guard let turn else { return }
        if turn.commits == nil { endTurn(commit: false) }
        finish(turn)
    }

    /// This view's window, in this view's coordinates (its own bounds when it has no window).
    private var windowRect: CGRect {
        guard let content = view.window?.contentView else { return view.bounds }
        return view.convert(content.bounds, from: content)
    }

    private func finish(_ turn: Turn) {
        self.turn = nil
        turnDim.removeFromSuperview()
        turnSheet.layer?.removeAllAnimations()
        turnSheet.removeFromSuperview()
        if turn.commits == true {
            turn.old.view.removeFromSuperview()
            resetTurnState(of: turn.old.view)
            resetTurnState(of: turn.page.view)
        } else {
            resetTurnState(of: turn.old.view)
            resetTurnState(of: turn.page.view)
            turn.page.view.removeFromSuperview()
            turn.page.removeFromParent()
            attachToPreload(turn.page)
        }
    }

    private struct TurnState {
        let offset: CGFloat
        let opacity: Float
        let dim: Float
    }

    private func turnState(_ turn: Turn, at progress: CGFloat) -> TurnState {
        // Far enough left that the window-sized sheet clears the window's left edge.
        let width = windowRect.width
        let dimAmount = appearance.isDark ? Constants.turnDimDark : Constants.turnDimLight
        // How much of the page underneath is covered, from 1 (all) to 0.
        let covered = Float(turn.forward ? 1 - progress : progress)
        switch turn.transition {
        case .fade:
            return TurnState(offset: 0, opacity: Float(progress), dim: 0)
        default:
            let offset = turn.forward ? -progress * width : -(1 - progress) * width
            return TurnState(offset: offset, opacity: 1, dim: dimAmount * covered)
        }
    }

    private func apply(_ state: TurnState, to turn: Turn) {
        turn.top.frame = view.bounds.offsetBy(dx: state.offset, dy: 0)
        turnSheet.frame = windowRect.offsetBy(dx: state.offset, dy: 0)
        turn.top.alphaValue = CGFloat(state.opacity)
        turnDim.alphaValue = CGFloat(state.dim)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        layoutDidChange()
    }
    #else
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutDidChange()
    }
    #endif

    private func layoutDidChange() {
        let size = view.bounds.size
        guard size.width > 0, size.height > 0, size != lastLayoutSize else { return }
        let isFirstLayout = lastLayoutSize == .zero
        lastLayoutSize = size

        if isFirstLayout, let start = pendingStart {
            pendingStart = nil
            rebuild(spineIndex: start.spineIndex, target: start.target)
        } else if !isFirstLayout {
            #if os(macOS)
            resizedSinceCover = true
            coverPageForResize()
            #endif
            // Page counts depend on the page size (rotation, split view), so paginate again.
            reload()
        }
    }

    // MARK: - Configuration

    /// Rebuilds the pages when a setting that affects layout or the transition style changes, and
    /// recolors the existing pages when only the theme's colors change.
    func apply(configId: String, appearance: BKReaderAppearance) {
        let appearanceChanged = appearance != self.appearance
        self.appearance = appearance
        view.bkBackgroundColor = backgroundColor
        #if os(iOS)
        pageViewController?.view.backgroundColor = backgroundColor
        #endif
        if configId != self.configId {
            self.configId = configId
            reload()
        } else if appearanceChanged {
            let hosted = hostedPages
            for page in cachedPages + hosted.filter({ page in !cachedPages.contains { $0 === page } }) {
                page.updateAppearance(appearance)
            }
            // Recycled web views still carry the old colors; let new pages load fresh ones.
            recycledWebViews = []
        }
    }

    /// Turns line focus on, off or to another style on the pages that already exist, without reloading.
    func applyLineFocus(enabled: Bool, style: BKLineFocusStyle) {
        guard enabled != lineFocusEnabled || style != lineFocusStyle else { return }
        lineFocusEnabled = enabled
        lineFocusStyle = style
        let hosted = hostedPages
        for page in cachedPages + hosted.filter({ page in !cachedPages.contains { $0 === page } }) {
            page.updateLineFocus(enabled: enabled, style: style)
        }
        for recycled in recycledWebViews {
            recycled.webView.setLineFocus(enabled: enabled, appearance: appearance, style: style,
                                          textTrailingInset: BKReaderChrome.columnGap)
        }
    }

    private static func target(for coords: String?) -> BKPageTarget {
        guard let coords, !coords.isEmpty else { return .index(0) }
        return .coords(coords)
    }

    #if os(iOS)
    private static func transitionStyle(for transition: BKPageTransition) -> UIPageViewController.TransitionStyle {
        switch transition {
        case .curl:
            return .pageCurl
        case .slide, .fade, .none:
            return .scroll
        }
    }
    #endif

    /// Recreates the page view controller at the current reading position.
    private func reload() {
        reloadTask?.cancel()
        guard let current = currentPage else { return }
        let spineIndex = current.spineIndex
        let fallbackTarget = current.target
        reloadTask = Task { [weak self] in
            // A window being resized lays out many times; relayout once it settles.
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled else { return }
            // Still on the page a previous relayout opened: keep that anchor. Re-reading it from the
            // relaid-out page would drift (e.g. bigger then smaller text ending a page earlier).
            if case .coords = fallbackTarget {
                guard !Task.isCancelled else { return }
                self?.rebuild(spineIndex: spineIndex, target: fallbackTarget, invalidatesLayout: true)
                return
            }
            let coords = await current.currentPageCoords()
            guard !Task.isCancelled else { return }
            self?.rebuild(spineIndex: spineIndex,
                          target: coords.map { .coords($0) } ?? fallbackTarget,
                          invalidatesLayout: true)
        }
    }

    /// - Parameter invalidatesLayout: Settings or page size changed, so page counts and loaded web
    ///   views no longer match the new layout and must not be reused.
    private func rebuild(spineIndex: Int, target: BKPageTarget, invalidatesLayout: Bool = false) {
        guard lastLayoutSize != .zero else {
            pendingStart = (spineIndex, target)
            return
        }
        #if os(macOS)
        finishTurnNow()
        if let old = shownPage {
            old.view.removeFromSuperview()
            old.removeFromParent()
            shownPage = nil
        }
        #else
        if let old = pageViewController {
            old.willMove(toParent: nil)
            old.view.removeFromSuperview()
            old.removeFromParent()
        }
        #endif
        if invalidatesLayout {
            cachedPages.forEach(detachFromPreload)
            cachedPages = []
            recycledWebViews = []
            pageCounts = [:]
            loadedColumnCounts = [:]
            shifts = [:]
        } else {
            discardCachedPages()
        }

        #if os(macOS)
        let page = makePage(spineIndex: spineIndex, target: target)
        cachedPages = [page]
        show(page)
        // The new page fades in under the cover as the cover fades out.
        if let resizeCover { view.addSubview(resizeCover) }
        #else
        let style = Self.transitionStyle(for: readerContext.configuration.allowsPageCurl ? userPreferences.getPageTransition() : .slide)
        let pageViewController = UIPageViewController(transitionStyle: style,
                                                      navigationOrientation: .horizontal)
        pageViewController.dataSource = self
        pageViewController.delegate = self
        // Edge taps are handled by `handleChromeTap`; the built-in ones would double-turn if they fired.
        pageViewController.gestureRecognizers
            .filter { $0 is UITapGestureRecognizer }
            .forEach { $0.isEnabled = false }
        pageViewController.view.backgroundColor = backgroundColor

        addChild(pageViewController)
        pageViewController.view.frame = view.bounds
        pageViewController.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(pageViewController.view)
        pageViewController.didMove(toParent: self)
        self.pageViewController = pageViewController

        let page = makePage(spineIndex: spineIndex, target: target)
        cachedPages = [page]
        pageViewController.setViewControllers([page], direction: .forward, animated: false)
        #endif
        onAction(.spineDidChange(spineIndex: spineIndex), page.chapterURL)
    }

    // MARK: - Pages

    private func makePage(spineIndex: Int, target: BKPageTarget,
                          companionSide: BKPageWebViewController.Side? = nil) -> BKPageWebViewController {
        let chapterURL = book.chapterURL(forSpineIndex: spineIndex)
        let page = BKPageWebViewController(
            book: book,
            spineIndex: spineIndex,
            target: target,
            userPreferences: userPreferences,
            readerContext: readerContext,
            appearance: appearance,
            leadColumn: shift(for: spineIndex) == 1,
            companionSide: companionSide,
            recycled: takeRecycledWebView(preferring: spineIndex)
        ) { [weak self] action in
            self?.onAction(action, chapterURL)
        }
        page.delegate = self
        return page
    }

    // MARK: Spreads across chapters

    /// Whether a chapter starts on the right-hand page of a spread: pages pair up across the book,
    /// so it does when the pages before it add up to an odd number. Decided from a neighbour already
    /// decided, else from the whole-book count, else on the left.
    private func shift(for spineIndex: Int) -> Int {
        if let shift = shifts[spineIndex] { return shift }
        let columns = { (index: Int) in self.loadedColumnCounts[index] ?? self.bookColumnCounts[index] }
        let shift: Int
        if spineIndex == 0 {
            shift = 0
        } else if let before = shifts[spineIndex - 1], let count = columns(spineIndex - 1) {
            shift = (before + count) % 2
        } else if let after = shifts[spineIndex + 1], let count = columns(spineIndex) {
            shift = (after + count) % 2
        } else {
            let counts = (0..<spineIndex).compactMap(columns)
            shift = counts.count == spineIndex ? counts.reduce(0, +) % 2 : 0
        }
        shifts[spineIndex] = shift
        return shift
    }

    /// Fills a spread's empty side with the neighbouring chapter: a chapter starting on the right
    /// shows the previous one's last page on the left, and one ending on the left the next one's first.
    private func addCompanionIfNeeded(to page: BKPageWebViewController) {
        guard page.companionSide == nil, page.companion == nil, page.isLoaded,
              page.columnsPerScreen == 2 else { return }
        if page.pageIndex == 0, page.shift == 1, page.spineIndex > 0 {
            page.setCompanion(makePage(spineIndex: page.spineIndex - 1, target: .last, companionSide: .left))
        } else if page.endsOnLeft, page.spineIndex + 1 < book.spine.count, shift(for: page.spineIndex + 1) == 1 {
            page.setCompanion(makePage(spineIndex: page.spineIndex + 1, target: .index(0), companionSide: .right))
        }
    }

    /// Spine index and target of the page after `page`, or `nil` at the end of the book
    /// (or while `page` is still paginating and its chapter's page count isn't known yet).
    private func spec(after page: BKPageWebViewController) -> (spineIndex: Int, target: BKPageTarget)? {
        // The next chapter's first page is already on screen, on the right.
        if let companion = page.companion, companion.companionSide == .right {
            let count = companion.pageCount ?? pageCounts[companion.spineIndex] ?? 2
            if count > 1 { return (companion.spineIndex, .index(1)) }
            guard companion.spineIndex + 1 < book.spine.count else { return nil }
            return (companion.spineIndex + 1, .index(0))
        }
        guard let pageCount = page.pageCount ?? pageCounts[page.spineIndex],
              let pageIndex = page.expectedPageIndex(knownPageCount: pageCount) else { return nil }
        if pageIndex + 1 < pageCount {
            return (page.spineIndex, .index(pageIndex + 1))
        }
        guard page.spineIndex + 1 < book.spine.count else { return nil }
        return (page.spineIndex + 1, .index(0))
    }

    /// Spine index and target of the page before `page`, or `nil` at the start of the book.
    private func spec(before page: BKPageWebViewController) -> (spineIndex: Int, target: BKPageTarget)? {
        // The previous chapter's last page is already on screen, on the left.
        if let companion = page.companion, companion.companionSide == .left {
            guard let count = companion.pageCount ?? pageCounts[companion.spineIndex] else {
                return (companion.spineIndex, .last)
            }
            if count > 1 { return (companion.spineIndex, .index(count - 2)) }
            guard companion.spineIndex > 0 else { return nil }
            let previousSpine = companion.spineIndex - 1
            return (previousSpine, pageCounts[previousSpine].map { .index($0 - 1) } ?? .last)
        }
        guard let pageIndex = page.expectedPageIndex(knownPageCount: pageCounts[page.spineIndex]) else { return nil }
        if pageIndex > 0 {
            return (page.spineIndex, .index(pageIndex - 1))
        }
        guard page.spineIndex > 0 else { return nil }
        // A concrete index (when known) matches already-loaded pages; `.last` is resolved on load.
        let previousSpine = page.spineIndex - 1
        return (previousSpine, pageCounts[previousSpine].map { .index($0 - 1) } ?? .last)
    }

    /// Returns a cached page for the spec (detaching it from the preload container) or a new one.
    private func dequeuePage(spineIndex: Int, target: BKPageTarget) -> BKPageWebViewController {
        if let cached = cachedPages.first(where: { $0.matches(spineIndex: spineIndex, target: target) }) {
            detachFromPreload(cached)
            return cached
        }
        let page = makePage(spineIndex: spineIndex, target: target)
        cachedPages.append(page)
        return page
    }

    private func attachToPreload(_ page: BKPageWebViewController) {
        addChild(page)
        page.view.frame = preloadContainer.bounds
        #if os(macOS)
        page.view.autoresizingMask = [.width, .height]
        preloadContainer.addSubview(page.view)
        // Lay out now so the page starts loading at its final size.
        page.view.layoutSubtreeIfNeeded()
        #else
        page.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        preloadContainer.addSubview(page.view)
        page.didMove(toParent: self)
        // Lay out now so the page starts loading at its final size.
        page.view.layoutIfNeeded()
        #endif
    }

    private func detachFromPreload(_ page: BKPageWebViewController) {
        // Pages handed to the page view controller are re-parented by it; only release our own.
        guard page.parent === self else { return }
        #if os(macOS)
        // The page on screen is a child too, but it isn't in the preload container.
        guard page !== shownPage else { return }
        #else
        page.willMove(toParent: nil)
        #endif
        page.view.removeFromSuperview()
        page.removeFromParent()
    }

    /// Releases every cached page, keeping their web views for reuse.
    private func discardCachedPages() {
        for page in cachedPages {
            detachFromPreload(page)
            recycle(page)
        }
        cachedPages = []
    }

    private func recycle(_ page: BKPageWebViewController) {
        if let companion = page.companion {
            page.setCompanion(nil)
            recycle(companion)
        }
        guard let recycled = page.relinquishWebView() else { return }
        recycledWebViews.insert(recycled, at: 0)
        if recycledWebViews.count > maxRecycledWebViews {
            recycledWebViews.removeLast(recycledWebViews.count - maxRecycledWebViews)
        }
    }

    /// A recycled web view, preferring one already showing `spineIndex` (which skips loading entirely).
    private func takeRecycledWebView(preferring spineIndex: Int) -> BKPageWebViewController.RecycledWebView? {
        guard !recycledWebViews.isEmpty else { return nil }
        let index = recycledWebViews.firstIndex { $0.spineIndex == spineIndex } ?? 0
        return recycledWebViews.remove(at: index)
    }

    /// Preloads the neighbours of `current` and drops pages that are no longer adjacent.
    private func preloadNeighbours(of current: BKPageWebViewController) {
        var keep: [BKPageWebViewController] = [current]
        let specs = [spec(before: current), spec(after: current)].compactMap { $0 }
        for spec in specs {
            if let cached = cachedPages.first(where: { $0.matches(spineIndex: spec.spineIndex, target: spec.target) }) {
                keep.append(cached)
            } else {
                let page = makePage(spineIndex: spec.spineIndex, target: spec.target)
                attachToPreload(page)
                keep.append(page)
            }
        }

        // Pages the page view controller is still holding (e.g. scroll-style neighbours) stay alive.
        let hosted = hostedPages
        for page in hosted where !keep.contains(where: { $0 === page }) {
            keep.append(page)
        }
        for page in cachedPages where !keep.contains(where: { $0 === page }) {
            detachFromPreload(page)
            recycle(page)
        }
        cachedPages = keep
    }

    // MARK: - Reporting

    /// Reports the current page and its reading position, then preloads its neighbours.
    private func currentPageDidSettle() {
        guard let current = currentPage else { return }
        let chapterURL = current.chapterURL
        onAction(.spineDidChange(spineIndex: current.spineIndex), chapterURL)

        guard let pageIndex = current.pageIndex, let pageCount = current.pageCount else {
            // Still paginating; `pageDidLoad` finishes the job.
            return
        }
        onAction(.currentPage(index: pageIndex + 1, totalPages: pageCount, spineIndex: current.spineIndex),
                 chapterURL)
        preloadNeighbours(of: current)

        Task { [weak self, weak current] in
            guard let current, let coords = await current.currentPageCoords() else { return }
            // Replies can arrive out of order: an older page's mustn't overwrite the position.
            guard let self, self.currentPage === current else { return }
            self.onAction(.coordsFirstNodeOfPage(orientation: .horizontal,
                                                 spineIndex: current.spineIndex,
                                                 coords: coords,
                                                 isBookMark: false),
                          chapterURL)
        }
    }
}

// MARK: - BKPagedReaderNavigating

extension BKPagedReaderController: BKPagedReaderNavigating {
    func show(spineIndex: Int, coords: String?) {
        reloadTask?.cancel()
        rebuild(spineIndex: spineIndex, target: Self.target(for: coords))
    }

    func show(spineIndex: Int, searchQuery: String, occurrence: Int) {
        reloadTask?.cancel()
        rebuild(spineIndex: spineIndex, target: .search(query: searchQuery, occurrence: occurrence))
    }

    func show(spineIndex: Int, fragment: String?) {
        reloadTask?.cancel()
        rebuild(spineIndex: spineIndex, target: fragment.map { .fragment($0) } ?? .index(0))
    }

    func show(spineIndex: Int, page: Int) {
        reloadTask?.cancel()
        rebuild(spineIndex: spineIndex, target: .index(max(0, page)))
    }

    func selectedText() async -> String? {
        await currentPage?.selectedText()
    }

    func pageIndex(forCoords coords: String) async -> Int? {
        await currentPage?.pageIndex(forCoords: coords)
    }

    func saveBookmark() {
        guard let current = currentPage else { return }
        let chapterURL = current.chapterURL
        Task { [weak self] in
            guard let coords = await current.currentPageCoords() else { return }
            self?.onAction(.coordsFirstNodeOfPage(orientation: .horizontal,
                                                  spineIndex: current.spineIndex,
                                                  coords: coords,
                                                  isBookMark: true),
                           chapterURL)
        }
    }
}

// MARK: - UIPageViewControllerDataSource

#if os(iOS)
extension BKPagedReaderController: UIPageViewControllerDataSource {
    func pageViewController(_ pageViewController: UIPageViewController,
                            viewControllerBefore viewController: UIViewController) -> UIViewController? {
        guard let page = viewController as? BKPageWebViewController,
              let spec = spec(before: page) else { return nil }
        return dequeuePage(spineIndex: spec.spineIndex, target: spec.target)
    }

    func pageViewController(_ pageViewController: UIPageViewController,
                            viewControllerAfter viewController: UIViewController) -> UIViewController? {
        guard let page = viewController as? BKPageWebViewController,
              let spec = spec(after: page) else { return nil }
        return dequeuePage(spineIndex: spec.spineIndex, target: spec.target)
    }
}

// MARK: - UIPageViewControllerDelegate

extension BKPagedReaderController: UIPageViewControllerDelegate {
    func pageViewController(_ pageViewController: UIPageViewController,
                            didFinishAnimating finished: Bool,
                            previousViewControllers: [UIViewController],
                            transitionCompleted completed: Bool) {
        guard completed else { return }
        currentPageDidSettle()
    }
}
#endif

// MARK: - BKPageWebViewControllerDelegate

extension BKPagedReaderController: BKPageWebViewControllerDelegate {
    func pageDidResize(_ page: BKPageWebViewController) {
        reload()
    }

    func pageDidLoad(_ page: BKPageWebViewController) {
        if let pageCount = page.pageCount {
            pageCounts[page.spineIndex] = pageCount
        }
        if let columns = page.columnCount {
            loadedColumnCounts[page.spineIndex] = columns
        }
        if let side = page.companionSide {
            // Laid out unlike its neighbour expected (their counts disagreed): it would overlap the
            // text on the other side, so leave that side blank instead.
            let fits = side == .left ? page.endsOnLeft : page.pageIndex == 0 && page.shift == 1
            if !fits, let owner = page.parent as? BKPageWebViewController, owner.companion === page {
                owner.setCompanion(nil)
            }
            return
        }
        addCompanionIfNeeded(to: page)
        guard page === currentPage else { return }
        #if os(macOS)
        uncoverPage()
        #endif
        currentPageDidSettle()
        #if os(iOS)
        // The scroll style caches "no neighbour" answers given while the page was still paginating;
        // setting the same page again makes it ask the data source again.
        if let pageViewController, pageViewController.transitionStyle == .scroll {
            pageViewController.setViewControllers([page], direction: .forward, animated: false)
        }
        #endif
    }

    /// Cached pages and the companions sharing their spreads.
    private var allPages: [BKPageWebViewController] {
        cachedPages + cachedPages.compactMap(\.companion)
    }

    func page(_ page: BKPageWebViewController, didSave highlight: BKHighlight) {
        for sibling in allPages where sibling !== page && sibling.spineIndex == page.spineIndex {
            sibling.applyHighlight(highlight)
        }
        // Recycled web views keep their DOM, so they must stay in sync too.
        for recycled in recycledWebViews where recycled.spineIndex == page.spineIndex {
            Task { await recycled.webView.applyHighlight(highlight) }
        }
    }

    func page(_ page: BKPageWebViewController, didDeleteHighlightWith uuid: String) {
        for sibling in allPages where sibling !== page && sibling.spineIndex == page.spineIndex {
            sibling.removeHighlight(uuid: uuid)
        }
        for recycled in recycledWebViews where recycled.spineIndex == page.spineIndex {
            Task { await recycled.webView.removeHighlight(uuid: uuid) }
        }
    }
}

// MARK: - UIGestureRecognizerDelegate

#if os(iOS)
extension BKPagedReaderController: UIGestureRecognizerDelegate {
    // The controls tap must not block page turns, text selection, highlight taps or line focus.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }
}

#endif

// MARK: - SwiftUI

#if os(macOS)
extension BKPagedReaderView: NSViewControllerRepresentable {
    func makeNSViewController(context: Context) -> BKPagedReaderController { makeController() }
    func updateNSViewController(_ controller: BKPagedReaderController, context: Context) { update(controller) }
}
#else
extension BKPagedReaderView: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> BKPagedReaderController { makeController() }
    func updateUIViewController(_ controller: BKPagedReaderController, context: Context) { update(controller) }
}
#endif

@MainActor
struct BKPagedReaderView {

    @ObservedObject var viewModel: BKReaderViewModel

    func makeController() -> BKPagedReaderController {
        let controller = BKPagedReaderController(
            book: viewModel.currentBook,
            spineIndex: viewModel.currentSelection,
            coords: viewModel.resumeCoords(for: viewModel.currentSelection),
            configId: viewModel.pagedConfigId,
            appearance: viewModel.appearance,
            userPreferences: viewModel.userPreferences,
            readerContext: viewModel
        ) { [weak viewModel] action, chapterURL in
            viewModel?.handle(action, chapterURL: chapterURL)
        }
        viewModel.pagedNavigator = controller
        return controller
    }

    func update(_ controller: BKPagedReaderController) {
        controller.bookColumnCounts = viewModel.bookColumnCounts
        controller.apply(configId: viewModel.pagedConfigId, appearance: viewModel.appearance)
        let lineFocus = viewModel.lineFocusSettings
        controller.applyLineFocus(enabled: lineFocus.enabled, style: lineFocus.style)
    }
}
