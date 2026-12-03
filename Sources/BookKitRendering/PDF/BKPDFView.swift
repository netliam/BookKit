//
//  BKPDFView.swift
//  BookKit
//
//  Created by Liam Smith-Gales on 16/11/26.
//

import PDFKit
import SwiftUI
import BookKitCore

/// The PDF page view: one page at a time with horizontal paging, the Books-style selection menu
/// (colors first), a menu on tapped highlights, edge taps to turn pages and a center tap for the
/// reader controls. On macOS: single pages turned with the keys or edge clicks, and the menus are
/// context menus.
final class BKPDFView: PDFView {

    private enum Constants {
        static let edgeTapFraction: CGFloat = 0.2
        /// As wide as EPUB spreads need (`SPREAD_MIN_WIDTH` in EpubUtil.js).
        static let twoUpMinWidth: CGFloat = 800
    }

    weak var viewModel: BKPDFReaderViewModel?
    /// The highlight whose menu is showing.
    private var tappedHighlight: BKHighlight?
    #if os(iOS)
    private lazy var highlightMenu = UIEditMenuInteraction(delegate: self)
    /// Lets the tap work alongside PDFKit's gestures without changing how those behave.
    private let tapDelegate = BKSimultaneousGestureDelegate()

    override init(frame: CGRect) {
        super.init(frame: frame)
        addInteraction(highlightMenu)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        addInteraction(highlightMenu)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateLayout()
    }
    #else
    override func layout() {
        super.layout()
        updateLayout()
    }
    #endif

    /// One page turned like a book, or two side by side (the first alone, as a cover) when the view
    /// is wide enough and spreads are allowed. PDFKit's page view controller only does single pages.
    func updateLayout() {
        guard let viewModel, bounds.width > 0 else { return }
        let twoUp = viewModel.allowsSpreads && bounds.width >= Constants.twoUpMinWidth && viewModel.pageCount > 1
        guard twoUp != viewModel.isTwoUp || !isLaidOut else { return }
        isLaidOut = true
        let page = currentPage
        displayMode = twoUp ? .twoUp : .singlePage
        displaysAsBook = twoUp
        #if os(iOS)
        usePageViewController(!twoUp, withViewOptions: [UIPageViewController.OptionsKey.interPageSpacing: 16])
        #endif
        autoScales = true
        if let page { go(to: page) }
        viewModel.isTwoUp = twoUp
    }

    private var isLaidOut = false

    /// A click on a highlight opens its menu; else edge clicks turn the page and the middle toggles
    /// the reader controls. `point` is in this view's coordinates.
    private func handleTap(at point: CGPoint) {
        guard let viewModel else { return }
        if let page = page(for: point, nearest: false),
           let highlight = viewModel.highlight(at: convert(point, to: page), on: page) {
            bkPresent(.highlightMenu(highlight), hook: viewModel.host.presentPanel) {
                tappedHighlight = highlight
                showHighlightMenu(at: point)
            }
            return
        }
        let x = point.x / max(bounds.width, 1)
        if x > 1 - Constants.edgeTapFraction {
            goToNextPage(nil)
        } else if x < Constants.edgeTapFraction {
            goToPreviousPage(nil)
        } else {
            viewModel.isChromeVisible.toggle()
        }
    }

    #if os(macOS)
    func installTapHandling() {
        let click = NSClickGestureRecognizer(target: self, action: #selector(handleClick(_:)))
        // Clicks still reach PDFKit, for selection and links.
        click.delaysPrimaryMouseButtonEvents = false
        addGestureRecognizer(click)
    }

    @objc private func handleClick(_ recognizer: NSClickGestureRecognizer) {
        // A click ends a selection without doing anything else (PDFKit clears it itself).
        if let selection = currentSelection, !(selection.string ?? "").isEmpty { return }
        handleTap(at: recognizer.location(in: self))
    }

    private func showHighlightMenu(at point: CGPoint) {
        guard let highlight = tappedHighlight else { return }
        let menu = NSMenu()
        menu.items = swatchItems { [weak viewModel] style, color in
            viewModel?.recolor(highlight, style: style, color: color)
        } + [
            .separator(),
            BKMenuItem(L("Copy"), symbol: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(highlight.text, forType: .string)
            },
            BKMenuItem(L("Remove Highlight"), symbol: "trash") { [weak viewModel] in
                viewModel?.delete(highlight)
            }
        ]
        menu.popUp(positioning: nil, at: point, in: self)
    }

    /// The context menu on a selection starts with the colors and Search, like on iOS.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event)
        guard let menu, let selection = currentSelection, let text = selection.string,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return menu }
        let items = swatchItems { [weak viewModel] style, color in
            viewModel?.highlight(selection, style: style, color: color)
        } + [
            BKMenuItem(L("Search"), symbol: "magnifyingglass") { [weak viewModel] in
                viewModel?.searchBook(for: text.trimmingCharacters(in: .whitespacesAndNewlines))
            },
            .separator()
        ]
        for (index, item) in items.enumerated() {
            menu.insertItem(item, at: index)
        }
        return menu
    }

    /// Every palette color, named.
    private func swatchItems(apply: @escaping (BKAnnotationStyle, String) -> Void) -> [NSMenuItem] {
        let palettes = viewModel?.menuConfiguration.palettes ?? BKHighlightPalette.books
        return palettes.flatMap { palette in
            palette.colors.map { color in
                let symbol = palette.colors.count == 1 ? palette.style.systemImage : "circle.fill"
                return BKMenuItem(color.name, symbol: symbol, tint: NSColor(hex: color.hex) ?? .labelColor) {
                    apply(palette.style, color.hex)
                }
            }
        }
    }
    #else
    private func showHighlightMenu(at point: CGPoint) {
        highlightMenu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: point))
    }

    /// Adds the tap recognizer once PDFKit has installed its own (so double-tap zoom wins).
    func installTapHandling() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.delegate = tapDelegate
        tap.cancelsTouchesInView = false
        for doubleTap in Self.recognizers(in: self).compactMap({ $0 as? UITapGestureRecognizer })
            where doubleTap.numberOfTapsRequired == 2 {
            tap.require(toFail: doubleTap)
        }
        addGestureRecognizer(tap)
    }

    private static func recognizers(in view: UIView) -> [UIGestureRecognizer] {
        (view.gestureRecognizers ?? []) + view.subviews.flatMap { recognizers(in: $0) }
    }

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        // A tap ends a selection without doing anything else.
        if let selection = currentSelection, !(selection.string ?? "").isEmpty {
            clearSelection()
            return
        }
        handleTap(at: recognizer.location(in: self))
    }

    // MARK: - Selection menu

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .context, let viewModel,
              let selection = currentSelection, let text = selection.string,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let colors = swatchRow { [weak viewModel] style, color in
            viewModel?.highlight(selection, style: style, color: color)
        }
        let search = UIAction(title: L("Search"), image: UIImage(systemName: "magnifyingglass")) { [weak viewModel] _ in
            viewModel?.searchBook(for: text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        builder.insertChild(colors, atStartOfMenu: .root)
        builder.insertSibling(UIMenu(options: .displayInline, children: [search]), afterMenu: colors.identifier)
    }

    /// Every palette color as a swatch, in one row.
    private func swatchRow(apply: @escaping (BKAnnotationStyle, String) -> Void) -> UIMenu {
        let palettes = viewModel?.menuConfiguration.palettes ?? BKHighlightPalette.books
        let swatches = palettes.flatMap { palette in
            palette.colors.map { color in
                let symbol = palette.colors.count == 1 ? palette.style.systemImage : "circle.fill"
                // No title: the compact edit menu shows titles instead of images. VoiceOver reads the label.
                let image = UIImage(systemName: symbol)?
                    .withTintColor(UIColor(hex: color.hex) ?? .label, renderingMode: .alwaysOriginal)
                // Image-only menu items are read by their image's label.
                image?.accessibilityLabel = color.name
                let action = UIAction(title: "", image: image) { _ in
                    apply(palette.style, color.hex)
                }
                action.accessibilityLabel = color.name
                return action
            }
        }
        let identifier = UIMenu.Identifier("com.bookkit.pdf.colors")
        let row: UIMenu
        if #available(iOS 17.0, *) {
            row = UIMenu(identifier: identifier, options: [.displayInline, .displayAsPalette], children: swatches)
        } else {
            row = UIMenu(identifier: identifier, options: .displayInline, children: swatches)
        }
        row.preferredElementSize = .small
        return row
    }

    #endif
}

// MARK: - Highlight menu

#if os(iOS)
extension BKPDFView: @preconcurrency UIEditMenuInteractionDelegate {
    func editMenuInteraction(_ interaction: UIEditMenuInteraction,
                             menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard let highlight = tappedHighlight, let viewModel else { return nil }
        let colors = swatchRow { [weak viewModel] style, color in
            viewModel?.recolor(highlight, style: style, color: color)
        }
        let copy = UIAction(title: L("Copy"), image: UIImage(systemName: "doc.on.doc")) { _ in
            UIPasteboard.general.string = highlight.text
        }
        let remove = UIAction(title: L("Remove Highlight"), image: UIImage(systemName: "trash"),
                              attributes: .destructive) { [weak viewModel] _ in
            viewModel?.delete(highlight)
        }
        return UIMenu(children: [colors, UIMenu(options: .displayInline, children: [copy, remove])])
    }
}

private final class BKSimultaneousGestureDelegate: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }
}
#endif

// MARK: - SwiftUI

#if os(macOS)
extension BKPDFContainer: NSViewRepresentable {
    func makeNSView(context: Context) -> BKPDFView { makeView(context: context) }
    func updateNSView(_ view: BKPDFView, context: Context) { view.updateLayout() }
}
#else
extension BKPDFContainer: UIViewRepresentable {
    func makeUIView(context: Context) -> BKPDFView { makeView(context: context) }
    func updateUIView(_ view: BKPDFView, context: Context) { view.updateLayout() }
}
#endif

@MainActor
struct BKPDFContainer {

    @ObservedObject var viewModel: BKPDFReaderViewModel

    func makeView(context: Context) -> BKPDFView {
        let view = BKPDFView()
        view.viewModel = viewModel
        view.displayDirection = .horizontal
        view.autoScales = true
        #if os(macOS)
        view.backgroundColor = .underPageBackgroundColor
        #else
        view.backgroundColor = .secondarySystemBackground
        #endif
        view.document = viewModel.document
        view.updateLayout()
        view.installTapHandling()
        viewModel.pdfView = view
        context.coordinator.observe(view, viewModel: viewModel)
        return view
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator {
        // Only touched on the main actor, and in deinit once nothing else can.
        nonisolated(unsafe) private var observer: NSObjectProtocol?

        func observe(_ view: BKPDFView, viewModel: BKPDFReaderViewModel) {
            observer = NotificationCenter.default.addObserver(forName: .PDFViewPageChanged, object: view,
                                                              queue: .main) { [weak view, weak viewModel] _ in
                MainActor.assumeIsolated {
                    guard let page = view?.currentPage, let viewModel else { return }
                    viewModel.pageDidChange(to: viewModel.document.index(for: page))
                }
            }
        }

        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }
    }
}
