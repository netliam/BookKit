//
//  BKWebView+Highlights.swift
//  BookKit
//
//  Created by Josep Cerdá Penadés on 24/10/25.
//

import WebKit
import BookKitCore

// MARK: - BKWebView Highlights

extension BKWebView {

    private enum JSMethod {
        case rectsForSelection
        case getCoordsFromSelection
        case getSelectionString
        case highlight(cssClass: String, uuid: String, color: String)
        case clearSelection
        case highlightCoords(coords: String, cssClass: String, uuid: String, text: String, color: String)
        case removeHighlightById(uuid: String)
        case setStyle(uuid: String, cssClass: String, color: String)
        case setNote(uuid: String, hasNote: Bool)
        case isHighlightAtPoint(CGPoint)

        var rawValue: String {
            switch self {
            case .rectsForSelection:
                return "rectsForSelection()"
            case .getCoordsFromSelection:
                return "getCoordsFromSelection()"
            case .getSelectionString:
                return "window.getSelection().toString()"
            case let .highlight(cssClass, uuid, color):
                return "highlightSelectionInPlace(\(jsLiteral(cssClass)),\(jsLiteral(uuid)),\(jsLiteral(color)))"
            case .clearSelection:
                return "window.getSelection().removeAllRanges()"
            case let .highlightCoords(coords, cssClass, uuid, text, color):
                return "highlightCoords(\(jsLiteral(coords)),\(jsLiteral(cssClass)),\(jsLiteral(uuid)),\(jsLiteral(text)),\(jsLiteral(color)))"
            case let .removeHighlightById(uuid):
                return "removeHighlightById(\(jsLiteral(uuid)))"
            case let .setStyle(uuid, cssClass, color):
                return "setHighlightStyleById(\(jsLiteral(uuid)),\(jsLiteral(cssClass)),\(jsLiteral(color)))"
            case let .setNote(uuid, hasNote):
                return "setHighlightNoteById(\(jsLiteral(uuid)),\(hasNote))"
            case let .isHighlightAtPoint(point):
                return "isTappableAtPoint(\(Double(point.x)),\(Double(point.y)))"
            }
        }

        private func jsLiteral(_ str: String) -> String {
            guard let data = try? JSONSerialization.data(withJSONObject: [str]),
                  let json = String(data: data, encoding: .utf8) else {
                return "\"\""
            }
            return String(json.dropFirst().dropLast())
        }
    }

    // MARK: Selection menu (built in BKWebView+HighlightMenu.swift)

    #if os(iOS)
    /// The system's Look Up and Translate commands, without its web search.
    static func lookUpCommands(in menu: UIMenu?) -> [UIMenuElement] {
        (menu?.children ?? []).filter { element in
            guard let command = element as? UICommand else { return true }
            return NSStringFromSelector(command.action).lowercased().contains("search") == false
        }
    }
    #endif

    /// Highlights the selection with `style` and `color` and saves it.
    func highlightSelection(style: BKAnnotationStyle, color: String) {
        viewModel.configuration.defaults.setLastHighlight(style: style, color: color)
        Task { @MainActor [weak self] in
            await self?.saveSelection(type: .highlight, style: style, color: color)
        }
    }

    /// Highlights the selection in the last style and color used, like Books, saves it as a note
    /// and opens the note editor.
    func addNoteToSelection() {
        let look = currentLook()
        Task { @MainActor [weak self] in
            guard let self, let highlight = await self.saveSelection(type: .note, style: look.style, color: look.color) else { return }
            self.viewModel.showNoote(highlight: highlight)
        }
    }

    /// Draws and saves the selection, which may span paragraphs. Highlights it overlaps are merged
    /// into it, notes and all. `nil` when nothing is selected.
    @discardableResult
    private func saveSelection(type: BKHighlight.MarkType, style: BKAnnotationStyle, color: String) async -> BKHighlight? {
        let merged = await mergeOverlappedHighlights()
        // Coords first: drawing the highlight splits the text nodes they're taken from.
        guard let coords = await getCoordsFromSelection(),
              let selectedText = await getSelectedText()?.trimmingCharacters(in: .whitespacesAndNewlines),
              !selectedText.isEmpty,
              let uuid = await highlightSelection(cssClass: style.cssClass, uuid: UUID().uuidString, color: color) else {
            // The merged highlights were only taken off the page; put them back.
            for highlight in merged {
                await applyHighlight(highlight)
            }
            return nil
        }
        let note = Self.mergedNote(merged)
        let highlight = BKHighlight(
            uuid: uuid,
            bookId: viewModel.currentBookId,
            chapterId: viewModel.currentChapterId,
            spineIndex: viewModel.currentSpineIndex,
            type: note.isEmpty ? type : .note,
            text: selectedText,
            coords: coords,
            note: note,
            annotationStyle: style,
            color: color
        )
        await viewModel.saveHighlight(highlight)
        // Only now that the merged highlight is saved: deleting first could lose their notes.
        for old in merged {
            await viewModel.deleteHighlight(uuid: old.uuid)
        }
        if !note.isEmpty {
            await updateDrawnHighlight(highlight)
        }
        await clearJSSelection()
        return highlight
    }

    func searchBookForSelection() {
        Task { @MainActor [weak self] in
            guard let self, let text = await self.selectedText() else { return }
            await self.clearJSSelection()
            self.viewModel.searchBook(for: text)
        }
    }

    func copySelection() {
        Task { @MainActor [weak self] in
            guard let self, let text = await self.selectedText() else { return }
            self.copyToPasteboard(text)
            await self.clearJSSelection()
        }
    }

    func lookUpSelection() {
        Task { @MainActor [weak self] in
            guard let self, let text = await self.selectedText() else { return }
            self.lookUp(text, at: await self.selectionRect())
        }
    }

    func shareSelection() {
        Task { @MainActor [weak self] in
            guard let self, let text = await self.selectedText() else { return }
            let sourceRect = await self.selectionRect() ?? CGRect(x: self.bounds.midX, y: self.bounds.midY, width: 0, height: 0)
            await self.clearJSSelection()
            self.share(self.viewModel.currentBook?.shareText(quoting: text) ?? text, from: sourceRect)
        }
    }

    // MARK: Copy, look up, share

    func copyToPasteboard(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }

    /// The dictionary for `text`, which is at `rect` (this view's coordinates) when known.
    func lookUp(_ text: String, at rect: CGRect?) {
        #if os(macOS)
        // The definition panel points at the word, like Look Up in other Mac apps.
        let rect = rect ?? CGRect(x: bounds.midX, y: bounds.midY, width: 0, height: 0)
        showDefinition(for: NSAttributedString(string: text), at: NSPoint(x: rect.minX, y: rect.maxY))
        #else
        parentViewController?.present(UIReferenceLibraryViewController(term: text), animated: true)
        #endif
    }

    /// The share sheet (iOS) or share menu (macOS) for `text`, pointing at `rect`.
    func share(_ text: String, from rect: CGRect) {
        #if os(macOS)
        NSSharingServicePicker(items: [text]).show(relativeTo: rect, of: self, preferredEdge: .minY)
        #else
        guard let presenter = parentViewController else { return }
        let activity = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        activity.popoverPresentationController?.sourceView = self
        activity.popoverPresentationController?.sourceRect = rect
        presenter.present(activity, animated: true)
        #endif
    }

    /// The first rect of the selection, in the web view's coordinates.
    private func selectionRect() async -> CGRect? {
        guard let rectsString = await getRectsFromSelection(),
              let rectsData = rectsString.data(using: .utf8),
              let rects = try? JSONSerialization.jsonObject(with: rectsData) as? [[String: Any]],
              let first = rects.first,
              let x = first["x"] as? CGFloat,
              let y = first["y"] as? CGFloat else { return nil }
        let width = first["width"] as? CGFloat ?? 0
        let height = first["height"] as? CGFloat ?? 0
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private func getRectsFromSelection() async -> String? {
        try? await self.evaluateJavaScriptAsync(JSMethod.rectsForSelection.rawValue) as? String
    }

    /// Widens the selection over the highlights it overlaps and takes them off the page (see
    /// `expandSelectionOverHighlights` in EpubUtil.js). Returns them, in reading order; the caller
    /// deletes them from the store once the merged highlight is saved.
    private func mergeOverlappedHighlights() async -> [BKHighlight] {
        guard let raw = try? await evaluateJavaScriptAsync("expandSelectionOverHighlights()"),
              let uuids = try? JSONDecoder().decode([String].self, from: Data(raw.utf8)),
              !uuids.isEmpty else { return [] }
        let saved = await viewModel.loadHighlights()
        return uuids.compactMap { uuid in saved.first { $0.uuid == uuid } }
    }

    /// The notes of merged highlights, kept in reading order.
    static func mergedNote(_ highlights: [BKHighlight]) -> String {
        highlights.map { $0.note.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }

    func getCoordsFromSelection() async -> String? {
        try? await self.evaluateJavaScriptAsync(JSMethod.getCoordsFromSelection.rawValue) as? String
    }

    private func getSelectedText() async -> String? {
        try? await self.evaluateJavaScriptAsync(JSMethod.getSelectionString.rawValue) as? String
    }

    private func highlightSelection(cssClass: String, uuid: String, color: String) async -> String? {
        try? await self.evaluateJavaScriptAsync(JSMethod.highlight(cssClass: cssClass, uuid: uuid, color: color).rawValue) as? String
    }

    func clearJSSelection() async {
        _ = try? await self.evaluateJavaScriptAsync(JSMethod.clearSelection.rawValue)
    }

    // Removes every part of the highlight from the DOM without touching the store.
    func removeHighlight(uuid: String) async {
        _ = try? await self.evaluateJavaScriptAsync(JSMethod.removeHighlightById(uuid: uuid).rawValue)
    }

    /// Redraws a highlight already in the page with its current style and note marker.
    /// Does nothing if the page doesn't show it.
    func updateDrawnHighlight(_ highlight: BKHighlight) async {
        _ = try? await evaluateJavaScriptAsync(JSMethod.setStyle(uuid: highlight.uuid,
                                                                 cssClass: highlight.annotationStyle.cssClass,
                                                                 color: highlight.color).rawValue)
        _ = try? await evaluateJavaScriptAsync(JSMethod.setNote(uuid: highlight.uuid, hasNote: highlight.hasNote).rawValue)
    }

    /// Whether a highlight or a link is at `point` (this web view's coordinates): they handle the
    /// tap themselves.
    func hasHighlight(at point: CGPoint) async -> Bool {
        let result = try? await evaluateJavaScriptAsync(JSMethod.isHighlightAtPoint(point).rawValue)
        return result == "true"
    }

    // Injects all persisted highlights for the current chapter into the DOM.
    // Sorted descending by coords (legacy behavior) to avoid offset shifts.
    func loadHighlights() async {
        // Bookmarks mark a page, not a passage, so they aren't drawn in the text.
        let highlights = await viewModel.loadHighlights().filter { $0.type != .bookMark }
        let sorted = highlights.sorted { $0.coords > $1.coords }
        for h in sorted {
            await applyHighlight(h)
        }
    }

    // Injects a single highlight into the DOM without touching the store.
    func applyHighlight(_ highlight: BKHighlight) async {
        let js = JSMethod.highlightCoords(
            coords: highlight.coords,
            cssClass: highlight.annotationStyle.cssClass,
            uuid: highlight.uuid,
            text: highlight.text,
            color: highlight.color
        ).rawValue
        _ = try? await self.evaluateJavaScriptAsync(js)
        // If it was already drawn, this brings its color and note marker up to date.
        await updateDrawnHighlight(highlight)
    }
}

extension BKHighlight {
    /// Whether the margin-style note marker is drawn: the note has text.
    var hasNote: Bool {
        !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

// MARK: - Highlight styles

extension BKAnnotationStyle {
    /// Class in Style.css that draws the style (in the `--bk-hl` color).
    var cssClass: String { "highlight-\(rawValue)" }

    var menuTitle: String {
        switch self {
        case .highlight: L("Highlight")
        case .underline: L("Underline")
        case .squiggly: L("Squiggly")
        case .strikethrough: L("Strikethrough")
        }
    }

    /// SF Symbol for the style.
    var systemImage: String {
        switch self {
        case .highlight: "highlighter"
        case .underline: "underline"
        case .squiggly: "scribble"
        case .strikethrough: "strikethrough"
        }
    }
}

extension BKHighlightStyle {
    /// The default palette's color names.
    var menuTitle: String {
        switch self {
        case .yellow: L("Yellow")
        case .green: L("Green")
        case .blue: L("Blue")
        case .pink: L("Pink")
        case .purple: L("Purple")
        case .underline: L("Underline")
        }
    }
}
