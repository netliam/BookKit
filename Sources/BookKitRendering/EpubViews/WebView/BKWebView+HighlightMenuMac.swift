//
//  BKWebView+HighlightMenuMac.swift
//  BookKit
//
//  The selection and highlight menus on macOS, as `NSMenu`s built from the same
//  `BKHighlightMenuConfiguration` as the iOS edit menus (BKWebView+HighlightMenu.swift).
//

#if os(macOS)
import AppKit
import BookKitCore

/// The highlight whose menu is open, and where it is (for Share).
@MainActor
final class BKHighlightMenu {
    let highlight: BKHighlight
    let rect: CGRect

    init(highlight: BKHighlight, rect: CGRect) {
        self.highlight = highlight
        self.rect = rect
    }
}

/// A menu item that runs a closure.
final class BKMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, symbol: String?, tint: NSColor? = nil, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(runHandler), keyEquivalent: "")
        target = self
        var image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        if let tint {
            image = image?.withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [tint]))
        }
        self.image = image
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func runHandler() { handler() }
}

extension BKWebView {

    private enum MenuIdentifier {
        static let copy = "WKMenuItemIdentifierCopy"
        /// The system's Look Up and Translate, kept for a selection like on iOS.
        static let lookUp: Set<String> = ["WKMenuItemIdentifierLookUp", "WKMenuItemIdentifierTranslate"]
    }

    /// Shows the menu for `highlight`, which was clicked at `rect` (this view's coordinates).
    func showHighlightMenu(for highlight: BKHighlight, at rect: CGRect) {
        highlightMenu = BKHighlightMenu(highlight: highlight, rect: rect)
        let menu = NSMenu()
        menu.items = paletteItems(current: highlight) { [weak self] style, color in
            self?.restyle(highlight, style: style, color: color)
        } + actionItems(menuConfiguration.highlightActions, highlight: highlight, systemLookUp: [])
        menu.popUp(positioning: nil, at: NSPoint(x: rect.minX, y: rect.maxY), in: self)
    }

    /// Turns WebKit's context menu on a selection into the reader's selection menu.
    func replaceSelectionMenu(_ menu: NSMenu) {
        // WebKit offers Copy only when text is selected; other context menus are left alone.
        guard menu.items.contains(where: { $0.identifier?.rawValue == MenuIdentifier.copy }) else { return }
        let systemLookUp = menu.items.filter { MenuIdentifier.lookUp.contains($0.identifier?.rawValue ?? "") }
        menu.removeAllItems()
        let items = paletteItems(current: nil) { [weak self] style, color in
            self?.highlightSelection(style: style, color: color)
        } + actionItems(menuConfiguration.selectionActions, highlight: nil, systemLookUp: systemLookUp)
        items.forEach(menu.addItem)
    }

    // MARK: Styles and colors

    /// The colors of the current style and each single-color style, then a submenu for each other
    /// style with several colors.
    private func paletteItems(current: BKHighlight?,
                              apply: @escaping (BKAnnotationStyle, String) -> Void) -> [NSMenuItem] {
        let palettes = menuConfiguration.palettes.filter { !$0.colors.isEmpty }
        guard !palettes.isEmpty else { return [] }
        let multi = palettes.filter { $0.colors.count > 1 }
        let singles = palettes.filter { $0.colors.count == 1 }
        let activeStyle = current?.annotationStyle ?? currentLook().style
        let active = multi.first { $0.style == activeStyle } ?? multi.first

        func item(_ palette: BKHighlightPalette, _ color: BKHighlightColor, symbol: String) -> NSMenuItem {
            let item = BKMenuItem(color.name, symbol: symbol, tint: NSColor(hex: color.hex) ?? .labelColor) {
                apply(palette.style, color.hex)
            }
            item.state = current.map { $0.annotationStyle == palette.style && color.matches($0.color) } ?? false ? .on : .off
            return item
        }

        var items = (active.map { palette in palette.colors.map { item(palette, $0, symbol: "circle.fill") } } ?? [])
            + singles.map { item($0, $0.colors[0], symbol: $0.style.systemImage) }
        for palette in multi where palette.style != active?.style {
            let submenu = NSMenuItem(title: palette.style.menuTitle, action: nil, keyEquivalent: "")
            submenu.image = NSImage(systemSymbolName: palette.style.systemImage, accessibilityDescription: nil)
            submenu.submenu = NSMenu()
            submenu.submenu?.items = palette.colors.map { item(palette, $0, symbol: "circle.fill") }
            items.append(submenu)
        }
        return items
    }

    // MARK: Actions

    /// The actions in order, Note and Delete in sections of their own.
    private func actionItems(_ actions: [BKHighlightAction],
                             highlight: BKHighlight?,
                             systemLookUp: [NSMenuItem]) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        var lastStoodAlone = true
        for action in actions {
            let actionItems = menuItems(for: action, highlight: highlight, systemLookUp: systemLookUp)
            guard !actionItems.isEmpty else { continue }
            if action.standsAlone || lastStoodAlone { items.append(.separator()) }
            items += actionItems
            lastStoodAlone = action.standsAlone
        }
        return items
    }

    /// The menu items for one action, on the clicked `highlight` or (when `nil`) the selection.
    private func menuItems(for action: BKHighlightAction,
                           highlight: BKHighlight?,
                           systemLookUp: [NSMenuItem]) -> [NSMenuItem] {
        switch action {
        case .note:
            let hasNote = highlight?.hasNote ?? false
            return [BKMenuItem(hasNote ? L("Edit Note") : L("Add Note"),
                               symbol: hasNote ? "note.text" : "note.text.badge.plus") { [weak self] in
                if let highlight { self?.viewModel.showNoote(highlight: highlight) } else { self?.addNoteToSelection() }
            }]
        case .copy:
            return [BKMenuItem(L("Copy"), symbol: "doc.on.doc") { [weak self] in
                if let highlight { self?.copyToPasteboard(highlight.text) } else { self?.copySelection() }
            }]
        case .share:
            return [BKMenuItem(L("Share…"), symbol: "square.and.arrow.up") { [weak self] in
                if let highlight { self?.share(highlight) } else { self?.shareSelection() }
            }]
        case .search:
            guard viewModel?.configuration.showsSearch ?? true else { return [] }
            return [BKMenuItem(L("Search"), symbol: "magnifyingglass") { [weak self] in
                if let highlight { self?.viewModel.searchBook(for: highlight.text) } else { self?.searchBookForSelection() }
            }]
        case .lookUp:
            if highlight == nil, !systemLookUp.isEmpty { return systemLookUp }
            return [BKMenuItem(L("Look Up"), symbol: "character.book.closed") { [weak self] in
                if let highlight { self?.lookUp(highlight.text, at: self?.highlightMenu?.rect) } else { self?.lookUpSelection() }
            }]
        case .delete:
            guard let highlight else { return [] }
            return [BKMenuItem(highlight.hasNote ? L("Delete Highlight and Note") : L("Delete Highlight"),
                               symbol: "trash") { [weak self] in
                self?.delete(highlight)
            }]
        case .custom(let custom):
            return [BKMenuItem(custom.title, symbol: custom.systemImage) { [weak self] in
                self?.run(custom, on: highlight)
            }]
        }
    }
}
#endif
