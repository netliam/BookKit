//
//  BKWebView+Links.swift
//  BookKit
//
//  Created by Liam Smith-Gales on 11/11/26.
//

import SwiftUI
import BookKitCore

/// Link taps posted by EpubUtil.js (`linkTapped`): footnotes open in a popover over the page;
/// other links go to the reader, which jumps there (with Back) or opens the browser.
extension BKWebView {

    static let linkTappedHandler = "linkTapped"

    func handleLinkTapped(_ body: Any) {
        guard let dict = body as? [String: Any], let kind = dict["kind"] as? String else { return }
        let rect = (dict["rect"] as? String).map { bkRect(from: $0) } ?? .zero
        switch kind {
        case "footnote":
            guard let text = dict["text"] as? String, !text.isEmpty else { return }
            showFootnote(text, at: rect)
        case "noteref":
            guard let url = (dict["url"] as? String).flatMap(URL.init(string:)) else { return }
            if let text = BKFootnoteText.text(forLinkTo: url) {
                showFootnote(text, at: rect)
            } else {
                // Not a note after all, or unreadable: go there instead.
                viewModel.openLink(url)
            }
        case "image":
            guard let url = (dict["url"] as? String).flatMap(URL.init(string:)), url.isFileURL,
                  let image = BKImage(contentsOfFile: url.path) else { return }
            showImage(image, description: dict["alt"] as? String ?? "")
        case "link":
            guard let url = (dict["url"] as? String).flatMap(URL.init(string:)) else { return }
            viewModel.openLink(url)
        default:
            break
        }
    }

    /// Opens a picture from the book full screen, to zoom into.
    func showImage(_ image: BKImage, description: String) {
        guard viewModel.configuration.presentPanel?(.image(image)) != true,
              let presenter = parentViewController else { return }
        #if os(macOS)
        presenter.presentAsSheet(BKImageViewerController(image: image, description: description))
        #else
        presenter.present(BKImageViewerController(image: image, description: description), animated: true)
        #endif
    }

    /// Shows a note in a popover pointing at its reference, like Books.
    func showFootnote(_ text: String, at rect: CGRect) {
        guard viewModel.configuration.presentPanel?(.footnote(text)) != true else { return }
        let appearance = readerAppearance
        let content = BKFootnoteView(text: text, appearance: appearance)
        #if os(macOS)
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: content.frame(width: 360).frame(maxHeight: bounds.height * 0.6))
        if let appearance {
            popover.appearance = NSAppearance(named: appearance.hasDarkBackground ? .darkAqua : .aqua)
        }
        let source = rect.isEmpty ? CGRect(x: bounds.midX, y: bounds.midY, width: 1, height: 1) : rect
        popover.show(relativeTo: source, of: self, preferredEdge: .maxY)
        #else
        guard let presenter = parentViewController else { return }
        let controller = UIHostingController(rootView: content)
        controller.view.backgroundColor = appearance?.uiBackgroundColor ?? .systemBackground
        controller.modalPresentationStyle = .popover
        let width = min(bounds.width - 32, 360)
        let fitting = controller.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
        controller.preferredContentSize = CGSize(width: width, height: min(fitting.height, bounds.height * 0.6))
        if let popover = controller.popoverPresentationController {
            popover.sourceView = self
            popover.sourceRect = rect.isEmpty ? CGRect(x: bounds.midX, y: bounds.midY, width: 1, height: 1) : rect
            popover.permittedArrowDirections = [.up, .down]
            popover.delegate = BKFootnotePopoverDelegate.shared
        }
        presenter.present(controller, animated: true)
        #endif
    }
}

#if os(iOS)
/// A popover on iPhone too (not a sheet).
private final class BKFootnotePopoverDelegate: NSObject, UIPopoverPresentationControllerDelegate {
    static let shared = BKFootnotePopoverDelegate()

    func adaptivePresentationStyle(for controller: UIPresentationController,
                                   traitCollection: UITraitCollection) -> UIModalPresentationStyle {
        .none
    }
}
#endif

/// The text of a footnote, scrolling when it's long.
struct BKFootnoteView: View {
    let text: String
    let appearance: BKReaderAppearance?

    var body: some View {
        ScrollView {
            Text(text)
                .font(.body)
                .foregroundStyle(appearance?.textColor ?? .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(16)
        }
        .accessibilityLabel(L("Footnote"))
        .accessibilityValue(text)
    }
}
