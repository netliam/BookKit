//
//  BKReaderController.swift
//  BookKit
//
//  Created by Liam Smith-Gales on 30/11/26.
//

import SwiftUI
import Combine
import BookKitCore

// MARK: - Built-in controls

/// The reader's built-in floating controls. Leave out the ones an app doesn't want, or replaces with
/// its own built on `BKReaderController`. All three readers (EPUB, PDF, comics) take them.
public struct BKReaderControls: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// The X at the top left.
    public static let closeButton = BKReaderControls(rawValue: 1 << 0)
    /// The bookmark at the top right.
    public static let bookmarkButton = BKReaderControls(rawValue: 1 << 1)
    /// The label at the top while the controls show ("12 pages left in chapter", or the title).
    public static let status = BKReaderControls(rawValue: 1 << 2)
    /// The progress scrubber or page slider, its page label and the Back button.
    public static let progress = BKReaderControls(rawValue: 1 << 3)
    /// The ⋯ menu button (its items are `menuItems`).
    public static let menuButton = BKReaderControls(rawValue: 1 << 4)
    /// The dim title and page number shown while reading, with the controls hidden.
    public static let readingInfo = BKReaderControls(rawValue: 1 << 5)

    public static let all: BKReaderControls = [.closeButton, .bookmarkButton, .status, .progress, .menuButton, .readingInfo]
}

/// An item in the reader's ⋯ menu. Items a reader can't show are skipped (e.g. Themes & Settings in
/// a PDF), as are Search and Line Guide when `BKReaderConfiguration` turns them off.
public enum BKReaderMenuItem: Sendable {
    case lineGuide
    case share
    case contents
    case search
    case settings
    /// The page grid (comics).
    case pages
    case custom(title: String, systemImage: String?, action: @MainActor @Sendable () -> Void)

    /// Line Guide and Share side by side, then Contents, Search and Themes & Settings.
    public static let standard: [BKReaderMenuItem] = [.lineGuide, .share, .contents, .search, .settings, .pages]
}

/// A panel or popover the reader opens. Handle it in `presentPanel` to show your own instead.
public enum BKReaderPanel: Equatable {
    /// The table of contents. (The reader's own Contents sheet also has bookmarks and highlights.)
    case contents
    /// The bookmarks list.
    case bookmarks
    /// Highlights and notes.
    case highlights
    /// Search, with the text to search for (empty from the menu).
    case search(String)
    /// Themes & Settings (EPUB).
    case settings
    /// The share sheet.
    case share
    /// The page grid (comics).
    case pages
    /// The note editor for a highlight (EPUB).
    case note(BKHighlight)
    /// The menu for a tapped highlight (colors, note, copy, delete…).
    case highlightMenu(BKHighlight)
    /// A footnote, from tapping its reference (EPUB).
    case footnote(String)
    /// A picture from the book, from tapping it (EPUB).
    case image(BKImage)
}

/// A search match, for an app's own search UI.
public struct BKReaderSearchResult: Identifiable, Equatable {
    public let id: String
    /// The match with some text around it.
    public let text: String
    /// The matched text.
    public let match: String
    public let chapterTitle: String?
    /// Whole-book page (1-based), when known.
    public let page: Int?

    enum Location: Equatable {
        case epub(BKSearchResult, query: String)
        case pdf(Int)
    }
    let location: Location
}

/// The pages on screen: two in a spread (a PDF shown two-up, or an EPUB with two columns), where
/// each column counts as a page ("388 of 767" and "389 of 767").
public struct BKVisiblePages: Equatable, Sendable {
    /// Whole-book pages, 1-based. `nil` until an EPUB's pages are counted.
    public let book: ClosedRange<Int>?
    public let bookTotal: Int?
    /// Pages of the chapter, 1-based (EPUB).
    public let chapter: ClosedRange<Int>?
    public let chapterTotal: Int?
    /// `book` and `bookTotal` are scaled from another layout's count while this one is still counted
    /// (just after a text size change); exact pages replace them chapter by chapter.
    public var isEstimate = false

    /// Pages after the last one on screen, to the end of the chapter (EPUB).
    public var pagesLeftInChapter: Int? {
        guard let chapter, let chapterTotal else { return nil }
        return max(0, chapterTotal - chapter.upperBound)
    }
}

/// How a theme looks, for an app's own theme picker ("Aa" tiles).
public struct BKThemePreview: Equatable, Sendable {
    public let theme: BKReaderTheme
    public let background: Color
    public let text: Color
    /// Bold for the Bold theme.
    public let fontWeight: Font.Weight
    /// The dark palette, used when the system is in dark mode and the reader follows it.
    public let isDark: Bool
}

/// A font the reader offers, for an app's own settings UI.
public struct BKReaderFontOption: Identifiable, Equatable, Sendable {
    /// What `BKReaderController.font` is set to.
    public let id: String
    public let name: String
}

// MARK: - Controller

/// The reader's state and commands, for an app that builds its own controls or panels.
///
/// Create one, pass it to the reader (`BKReaderConfiguration.controller`, or the PDF and comic
/// builders' `controller:`), and use it from your views. It publishes the reader's changes.
///
/// ```swift
/// @StateObject private var reader = BKReaderController()
///
/// BKReaderViewBuilder.build(book, spineIndex: 0, delegate: delegate, configuration: {
///     var configuration = BKReaderConfiguration()
///     configuration.controls = [.readingInfo]        // keep only the dim page number
///     configuration.controller = reader
///     return configuration
/// }())
/// .overlay(alignment: .bottom) {
///     if reader.isChromeVisible { MyToolbar(reader: reader) }
/// }
/// ```
///
/// Properties that don't apply to a reader return `nil` or a default, and commands that don't apply
/// do nothing (settings are EPUB-only).
@MainActor
public final class BKReaderController: ObservableObject {

    fileprivate weak var source: BKReaderControllerSource?
    /// The settings the built-in sheet edits, made fresh each time: its bindings are read once
    /// and would go stale when the reader's settings change elsewhere.
    private var settingsModel: BKReaderSettingsViewModel? { source?.makeSettingsModel() }
    private var subscriptions: [AnyCancellable] = []

    public init() {}

    /// Connects the reader. Called by the reader when it is built.
    func attach(_ source: BKReaderControllerSource, changes: ObservableObjectPublisher) {
        self.source = source
        subscriptions = [changes.sink { [weak self] in self?.objectWillChange.send() }]
    }

    /// Whether a reader is attached.
    public var isAttached: Bool { source != nil }

    // MARK: State

    public var title: String { source?.controllerTitle ?? "" }
    /// The chapter (EPUB) or outline section (PDF) on screen.
    public var chapterTitle: String? { source?.controllerChapterTitle }
    /// Whole-book page, 1-based. EPUB books have one once their pages are counted.
    public var page: Int? { source?.controllerPage?.page }
    public var pageCount: Int? { source?.controllerPage?.total }
    /// Page within the chapter, 1-based (EPUB).
    public var chapterPage: Int? { source?.controllerChapterPage?.page }
    public var chapterPageCount: Int? { source?.controllerChapterPage?.total }
    /// Fraction of the book read, 0...1.
    public var progress: Double { source?.controllerProgress ?? 0 }
    /// What the built-in progress label says ("415 of 832", "Chapter 3 of 12", "Page 4 of 20").
    public var progressText: String { source?.controllerProgressText ?? "" }
    public var isCurrentPageBookmarked: Bool { source?.isCurrentPageBookmarked ?? false }
    /// The pages on screen, two in a spread; `nil` until the first page reports where it is.
    public var visiblePages: BKVisiblePages? { source?.controllerVisiblePages }
    /// On the first or last page of the book, e.g. to disable page-turn buttons.
    public var isAtStart: Bool { source?.controllerIsAtStart ?? true }
    public var isAtEnd: Bool { source?.controllerIsAtEnd ?? true }
    /// "Back to Page 12" after a jump (EPUB), else `nil`; `goBack()` returns there.
    public var backTitle: String? { source?.controllerBackTitle }
    /// Whether the controls should show. Tapping the page toggles it and turning the page hides it,
    /// whether or not the built-in controls are on; set it to show or hide them.
    public var isChromeVisible: Bool {
        get { source?.isChromeVisible ?? false }
        set { source?.isChromeVisible = newValue }
    }
    /// The table of contents (EPUB) or outline (PDF), flattened.
    public var contents: [BKContentsEntry] { source?.contentsEntries ?? [] }

    // MARK: Commands

    /// Closes the reader: `onClose` if the app set one, else dismiss.
    public func close() { source?.controllerClose() }
    public func toggleBookmark() { source?.toggleBookmark() }
    public func nextPage() { source?.turnPage(forward: true) }
    public func previousPage() { source?.turnPage(forward: false) }
    /// Opens the page at `fraction` (0...1) of the book, like the scrubber.
    public func go(toProgress fraction: Double) { source?.go(toFraction: min(max(fraction, 0), 1)) }
    /// Opens a whole-book page (1-based). EPUB books move by chapter until their pages are counted.
    public func go(toPage page: Int) {
        guard let total = pageCount, total > 1 else {
            source?.go(toFraction: 0)
            return
        }
        source?.go(toFraction: Double(min(max(page, 1), total) - 1) / Double(total - 1))
    }
    public func goBack() { source?.goBack() }
    public func go(to entry: BKContentsEntry) { source?.navigate(to: entry) }
    /// Opens a highlight, note or bookmark.
    public func go(to mark: BKHighlight) { source?.navigate(to: mark) }
    /// Opens the built-in panel, even when `presentPanel` replaces it.
    public func show(_ panel: BKReaderPanel) { source?.showBuiltIn(panel) }

    // MARK: Marks

    /// The book's highlights, notes and bookmarks.
    public func marks() async -> [BKHighlight] { await source?.controllerMarks() ?? [] }
    /// Saves a changed highlight (style, color, note) and redraws it.
    public func save(_ highlight: BKHighlight) async { await source?.controllerSave(highlight) }
    /// Deletes a highlight, note or bookmark and takes it off the page.
    public func delete(_ highlight: BKHighlight) async { await source?.controllerDelete(highlight) }

    // MARK: Search

    /// Searches the book; results arrive in `searchResults`. An empty query clears them.
    public func search(_ query: String) {
        guard let changes = source?.controllerSearch(query) else { return }
        if subscriptions.count == 1 {
            subscriptions.append(changes.sink { [weak self] in self?.objectWillChange.send() })
        }
        objectWillChange.send()
    }
    public var searchResults: [BKReaderSearchResult] { source?.controllerSearchResults ?? [] }
    public var isSearching: Bool { source?.controllerIsSearching ?? false }
    public func go(to result: BKReaderSearchResult) { source?.go(to: result) }

    // MARK: Settings (EPUB)

    /// Text size step, 0...7.
    public var textSize: Int {
        get { Int(settingsModel?.fontSize ?? 0) }
        set {
            guard let model = settingsModel else { return }
            model.changeFontSize(by: CGFloat(newValue) - model.fontSize)
        }
    }
    public static let textSizeRange = 0...7

    /// How `theme` looks in the reader now: dark or light as the reader would use it, with the
    /// colors the reader changed in Customize. The plain palettes are `BKReaderTheme.palette(isDark:)`.
    public func preview(of theme: BKReaderTheme) -> BKThemePreview {
        let appearance = settingsModel?.previewAppearance(for: theme) ?? BKReaderAppearance(theme: theme, isDark: false)
        return BKThemePreview(theme: theme, background: appearance.backgroundColor, text: appearance.textColor,
                              fontWeight: theme.fontWeight > 400 ? .bold : .regular, isDark: appearance.isDark)
    }

    public var theme: BKReaderTheme {
        get { settingsModel?.selectedTheme ?? .original }
        set { settingsModel?.select(newValue) }
    }
    /// Dark theme palettes when the system is in dark mode.
    public var followsSystemAppearance: Bool {
        get { settingsModel?.followsSystemAppearance ?? false }
        set { if newValue != followsSystemAppearance { settingsModel?.toggleFollowsSystemAppearance() } }
    }
    /// Scrolling instead of turning pages.
    public var isScrolling: Bool {
        get { settingsModel?.isScrolling ?? false }
        set { settingsModel?.setScrolling(newValue) }
    }
    public var pageTransition: BKPageTransition {
        get { settingsModel?.selectedTransition ?? .standard }
        set { settingsModel?.select(newValue) }
    }
    /// The fonts the reader offers: the built-in ones, then `BKReaderConfiguration.fonts`.
    public var fonts: [BKReaderFontOption] {
        guard let model = settingsModel else { return [] }
        return BKFontFamily.allCases.map { BKReaderFontOption(id: $0.rawValue, name: $0.name) }
            + model.configuration.fonts.map { BKReaderFontOption(id: $0.storageKey, name: $0.name) }
    }
    /// The chosen font's `BKReaderFontOption.id`.
    public var font: String {
        get {
            guard let model = settingsModel else { return "" }
            return BKFontFamily.allCases.first(where: model.isSelected)?.rawValue ?? model.textFont
        }
        set {
            guard let model = settingsModel else { return }
            if let family = BKFontFamily(rawValue: newValue) {
                model.select(family)
            } else if let font = model.configuration.fonts.first(where: { $0.storageKey == newValue }) {
                model.select(font)
            }
        }
    }
    public var lineGuide: Bool {
        get { settingsModel?.lineFocus ?? false }
        set { settingsModel?.setLineFocus(newValue) }
    }
    public var lineGuideStyle: BKLineFocusStyle {
        get { settingsModel?.selectedLineFocusStyle ?? .guide }
        set { settingsModel?.select(newValue) }
    }
    /// Line spacing, margins, justification, columns and letter and word spacing.
    public var textLayout: BKTextLayout {
        get { settingsModel?.textLayout ?? BKTextLayout() }
        set {
            guard let model = settingsModel else { return }
            let old = model.textLayout
            if newValue.lineSpacing != old.lineSpacing { model.select(newValue.lineSpacing) }
            if newValue.margins != old.margins { model.select(newValue.margins) }
            if newValue.justified != old.justified { model.setJustified(newValue.justified) }
            if newValue.spreadMode != old.spreadMode { model.setSpreadMode(newValue.spreadMode) }
            model.setCharacterSpacing(newValue.characterSpacing)
            model.setWordSpacing(newValue.wordSpacing)
        }
    }
    /// When to show two pages side by side (EPUB and PDF): `.auto` from 800 points wide, `.always`
    /// from 500 (an upright iPad), or `.never`. Automatic by default.
    public var spreadMode: BKSpreadMode {
        get { source?.controllerSpreadMode ?? .auto }
        set { source?.controllerSpreadMode = newValue }
    }
    @available(*, deprecated, message: "Use spreadMode.")
    public var allowsSpreads: Bool {
        get { spreadMode != .never }
        set { spreadMode = newValue ? .auto : .never }
    }

    public var rotationLock: Bool {
        get { settingsModel?.rotationLock ?? false }
        set { settingsModel?.setRotationLock(newValue) }
    }
    /// How much effort a trackpad swipe takes to turn the page (macOS): the fraction of the page's width
    /// it must be dragged before letting go turns it, from 0.05 to 0.9 (0.3 by default). Saved like the
    /// other settings, for a "Swipe Resistance" control in the app's own settings.
    public var swipeTurnThreshold: Double {
        get { settingsModel?.swipeTurnThreshold ?? BKSwipeTurn.defaultThreshold }
        set { settingsModel?.setSwipeTurnThreshold(newValue) }
    }
}

// MARK: - Built-in panels anywhere

/// One of the reader's built-in panels, to show where the app wants it (a popover on Mac, a sidebar)
/// instead of the sheet the reader would open: `.contents`, `.search`, `.settings` and `.note` (EPUB),
/// `.contents` and `.search` (PDF), `.pages` (comics). Empty for panels a reader doesn't have.
///
/// It closes itself (`dismiss`) after a contents entry, mark or search result is opened, or its Close
/// button is tapped; pass `onDone` to do something else.
///
/// ```swift
/// .popover(isPresented: $showsContents) {
///     BKReaderPanelView(.contents, controller: reader)
///         .frame(width: 360, height: 520)
/// }
/// ```
public struct BKReaderPanelView: View {
    private let panel: BKReaderPanel
    @ObservedObject private var controller: BKReaderController
    private let onDone: (() -> Void)?
    @Environment(\.dismiss) private var dismiss

    public init(_ panel: BKReaderPanel, controller: BKReaderController, onDone: (() -> Void)? = nil) {
        self.panel = panel
        self.controller = controller
        self.onDone = onDone
    }

    public var body: some View {
        controller.panelView(panel) { if let onDone { onDone() } else { dismiss() } } ?? AnyView(EmptyView())
    }
}

extension BKReaderController {
    func panelView(_ panel: BKReaderPanel, onDone: @escaping () -> Void) -> AnyView? {
        source?.makePanel(panel, onDone: onDone)
    }
}

// MARK: - Reader side

/// What each reader's view model gives `BKReaderController`.
@MainActor
protocol BKReaderControllerSource: AnyObject {
    var controllerTitle: String { get }
    var controllerChapterTitle: String? { get }
    var controllerPage: (page: Int, total: Int)? { get }
    var controllerChapterPage: (page: Int, total: Int)? { get }
    var controllerProgress: Double { get }
    var controllerProgressText: String { get }
    var controllerBackTitle: String? { get }
    var controllerVisiblePages: BKVisiblePages? { get }
    var controllerIsAtStart: Bool { get }
    var controllerIsAtEnd: Bool { get }
    var isChromeVisible: Bool { get set }
    var isCurrentPageBookmarked: Bool { get }
    var contentsEntries: [BKContentsEntry] { get }

    func controllerClose()
    func toggleBookmark()
    func turnPage(forward: Bool)
    func go(toFraction fraction: Double)
    func goBack()
    func navigate(to entry: BKContentsEntry)
    func navigate(to mark: BKHighlight)
    func showBuiltIn(_ panel: BKReaderPanel)

    func controllerMarks() async -> [BKHighlight]
    func controllerSave(_ highlight: BKHighlight) async
    func controllerDelete(_ highlight: BKHighlight) async

    /// Starts a search; returns the publisher its results change on.
    func controllerSearch(_ query: String) -> ObservableObjectPublisher?
    var controllerSearchResults: [BKReaderSearchResult] { get }
    var controllerIsSearching: Bool { get }
    func go(to result: BKReaderSearchResult)

    /// The settings the built-in sheet edits (EPUB); `nil` for readers without settings.
    func makeSettingsModel() -> BKReaderSettingsViewModel?
    /// When two pages show side by side (EPUB and PDF).
    var controllerSpreadMode: BKSpreadMode { get set }
    /// A built-in panel's view, for `BKReaderPanelView`; `nil` when this reader has none.
    func makePanel(_ panel: BKReaderPanel, onDone: @escaping () -> Void) -> AnyView?
}

extension BKReaderControllerSource {
    var controllerChapterPage: (page: Int, total: Int)? { nil }
    var controllerBackTitle: String? { nil }
    func goBack() {}
    func makeSettingsModel() -> BKReaderSettingsViewModel? { nil }
    var controllerSpreadMode: BKSpreadMode {
        get { .never }
        set {}
    }
}

/// What a reader does to present a panel: ask the app first, else show its own.
@MainActor
func bkPresent(_ panel: BKReaderPanel,
               hook: (@MainActor (BKReaderPanel) -> Bool)?,
               builtIn: () -> Void) {
    if hook?(panel) == true { return }
    builtIn()
}

/// What the PDF and comic builders take for the host app (the EPUB reader has them on
/// `BKReaderConfiguration`).
struct BKReaderHostOptions {
    var controls: BKReaderControls = .all
    var menuItems: [BKReaderMenuItem] = BKReaderMenuItem.standard
    var presentPanel: (@MainActor (BKReaderPanel) -> Bool)?
    var onClose: (() -> Void)?
}
