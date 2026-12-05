//
//  BKReaderConfiguration.swift
//  BookKit
//
//  Created by Liam Smith-Gales on 11/11/26.
//

import Foundation

/// What a host app can set when it opens the reader (`BKReaderViewBuilder.build`). Every value has a
/// default that matches the reader's behavior without a configuration.
public struct BKReaderConfiguration {

    /// Where the reader keeps its settings, custom theme colors and last highlight color. Use a
    /// suite to keep them apart from the app's own defaults.
    public var defaults: UserDefaults = .standard
    /// The key for this book's highlights, bookmarks and position. `nil` uses the book's OPF
    /// identifier, which can be missing or shared by different editions.
    public var bookId: String?

    public var showsSearch = true
    #if os(macOS)
    /// Line focus is touch-driven and compiled out on macOS.
    public var showsLineGuide = false
    #else
    public var showsLineGuide = true
    #endif
    /// Rotation lock does nothing on Mac and is ignored on iPad when the window isn't full screen
    /// (the reader also hides it then).
    public var showsRotationLock = bkIsTouchPlatform
    /// Screen brightness does nothing on Mac.
    public var showsBrightness = bkIsTouchPlatform
    /// When off, pages slide and the Page Turn setting is hidden.
    public var allowsPageCurl = true
    /// Corner radius of a page while it slides on macOS, to match the window's corners (macOS doesn't
    /// say what they are). 26 points on macOS 26 and later, 10 before.
    public var turningPageCornerRadius: CGFloat = {
        #if os(macOS)
        if #available(macOS 26, *) { return 26 }
        #endif
        return 10
    }()

    /// Closes the reader. `nil` dismisses it (it was pushed or presented); set it when the reader
    /// has a window of its own (e.g. `openWindow` on Mac).
    public var onClose: (@MainActor () -> Void)?
    /// Opens a web or mail link from the book. `nil` opens it with `UIApplication.open`
    /// (`NSWorkspace.open` on macOS).
    public var onOpenExternalURL: (@MainActor (URL) -> Void)?
    /// Fonts offered in Customize besides the built-in ones.
    public var fonts: [BKReaderFont] = []
    /// The styles, colors and actions of the selection and highlight menus.
    public var highlightMenu = BKHighlightMenuConfiguration()

    /// The built-in floating controls to show. Leave some out to hide them or replace them with
    /// your own, built on `controller`.
    public var controls: BKReaderControls = .all
    /// Space between the top of the page (inside the safe area) and the text. `nil` leaves room for
    /// the built-in top controls when any are shown, none otherwise.
    public var pageTopInset: CGFloat?
    /// Space between the text and the bottom of the page (inside the safe area). `nil` leaves room
    /// for the built-in bottom controls when any are shown, none otherwise.
    public var pageBottomInset: CGFloat?
    /// The ⋯ menu's items, in order.
    public var menuItems: [BKReaderMenuItem] = BKReaderMenuItem.standard
    /// Called before the reader opens a panel (contents, search, settings, the note editor, a
    /// highlight's menu, a footnote…). Return `true` when the app shows its own; `false` shows the
    /// built-in one.
    public var presentPanel: (@MainActor (BKReaderPanel) -> Bool)?
    /// Gives the app the reader's state and commands, for its own controls and panels.
    public var controller: BKReaderController?

    public init() {}
}

/// A font the host app offers in the reader. Its files are loaded into the pages with `@font-face`.
public struct BKReaderFont: Equatable, Sendable {
    /// Shown in Customize; also the stored choice, so keep it stable.
    public let name: String
    /// The CSS `font-family` the files declare.
    public let cssFamily: String
    /// Font files (TTF/OTF) the pages can read. Empty for fonts the system already has.
    public let files: [URL]

    public init(name: String, cssFamily: String, files: [URL] = []) {
        self.name = name
        self.cssFamily = cssFamily
        self.files = files
    }

    /// How a choice of this font is stored with the reader settings.
    var storageKey: String { "custom:\(name)" }

    /// `@font-face` rules for its files and the rule that applies it to the text.
    var css: String {
        let family = cssFamily.replacingOccurrences(of: "\"", with: "")
        let faces = files.map { "@font-face { font-family: \"\(family)\"; src: url(\"\($0.absoluteString)\"); }" }
        return (faces + ["html body, html body * { font-family: \"\(family)\" !important; }"]).joined(separator: "\n")
    }
}

/// iPhone and iPad, not a Mac (Catalyst or native), where rotation lock and brightness do nothing.
private var bkIsTouchPlatform: Bool {
    #if os(macOS)
    false
    #else
    !ProcessInfo.processInfo.isMacCatalystApp
    #endif
}
