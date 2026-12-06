//
//  BKReaderView+Toolbar.swift
//  BookKit
//
//  Created by Josep Cerdá Penadés on 31/10/25.
//

import SwiftUI

// MARK: - Floating controls

extension BKReaderView {

    private var controls: BKReaderControls { viewModel.configuration.controls }

    /// Full controls when shown; otherwise just the chapter title, while reading.
    var topChrome: some View {
        ZStack {
            Text(viewModel.readingTitle)
                .font(.subheadline)
                .foregroundStyle(viewModel.textColor.opacity(0.6))
                .lineLimit(1)
                .padding(.horizontal, BKReaderChrome.buttonSize + 28)
                .bkShown(controls.contains(.readingInfo) && !showsChrome && viewModel.hasPagePosition)
            topControls
                .bkShown(showsChrome)
        }
        .animation(.easeInOut(duration: 0.2), value: showsChrome)
        .frame(height: BKReaderChrome.topInset)
    }

    /// Full controls when shown; otherwise just the page number.
    var bottomChrome: some View {
        ZStack {
            Text(viewModel.readingPageText)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(viewModel.textColor.opacity(0.6))
                .bkShown(controls.contains(.readingInfo) && !showsChrome)
            bottomControls
                .bkShown(showsChrome)
        }
        .animation(.easeInOut(duration: 0.2), value: showsChrome)
        .frame(height: BKReaderChrome.bottomInset)
    }

    /// Close, pages left in the chapter, and bookmark.
    private var topControls: some View {
        HStack(spacing: 12) {
            BKChromeButton(systemImage: "xmark", accessibilityLabel: L("Close")) {
                close()
            }
            .bkShown(controls.contains(.closeButton))
            Spacer(minLength: 0)
            Text(viewModel.topStatusText)
                .font(.subheadline)
                .foregroundStyle(viewModel.textColor.opacity(0.6))
                .lineLimit(1)
                .bkShown(controls.contains(.status) && (viewModel.hasPagePosition || viewModel.transientStatus != nil))
            Spacer(minLength: 0)
            BKChromeButton(systemImage: viewModel.isCurrentPageBookmarked ? "bookmark.fill" : "bookmark",
                           accessibilityLabel: viewModel.isCurrentPageBookmarked ? L("Remove Bookmark") : L("Add Bookmark")) {
                viewModel.toggleBookmark()
            }
            .bkShown(controls.contains(.bookmarkButton))
        }
        .padding(.horizontal, 16)
    }

    /// Progress scrubber, page number and the reader menu.
    private var bottomControls: some View {
        ZStack {
            BKProgressScrubber(viewModel: viewModel)
                .bkShown(controls.contains(.progress) && viewModel.hasPagePosition)
                .animation(.easeInOut(duration: 0.2), value: viewModel.hasPagePosition)

            HStack {
                Spacer()
                BKReaderMenu(items: viewModel.configuration.menuItems,
                             shows: viewModel.shows,
                             perform: viewModel.perform)
                    .bkShown(controls.contains(.menuButton))
            }
        }
        .padding(.horizontal, 16)
    }
}

// MARK: - Sheets

extension BKReaderView {
    var sheetContentsView: some View { viewModel.contentsPanel(onDone: {}) }
    var sheetSearchView: some View {
        viewModel.searchPanel(onDone: { viewModel.showSearch = false })
            #if os(macOS)
            .frame(width: 400)
            #endif
    }

    var sheetSettingsView: some View {
        viewModel.settingsPanel()
            .presentationDetents([.height(BKReaderChrome.settingsSheetHeight), .large])
            .presentationDragIndicator(.visible)
    }
}

// MARK: - Controls

extension View {
    /// Shows the view, or keeps its place in the layout while hiding it from sight, taps and VoiceOver.
    func bkShown(_ shown: Bool) -> some View {
        opacity(shown ? 1 : 0)
            .allowsHitTesting(shown)
            .accessibilityHidden(!shown)
    }
}

/// The ⋯ menu: its items in order, with Line Guide and Share side by side when next to each other.
/// Shared by the EPUB, PDF and comic readers.
struct BKReaderMenu: View {
    let items: [BKReaderMenuItem]
    let shows: (BKReaderMenuItem) -> Bool
    let perform: (BKReaderMenuItem) -> Void

    /// Runs of side-by-side items, and single items.
    private var groups: [[Int]] {
        var groups: [[Int]] = []
        for index in items.indices where shows(items[index]) {
            if items[index].isCompact, let last = groups.last?.last, items[last].isCompact, last == index - 1 {
                groups[groups.count - 1].append(index)
            } else {
                groups.append([index])
            }
        }
        return groups
    }

    var body: some View {
        Menu {
            ForEach(groups, id: \.self) { group in
                if group.count > 1 {
                    ControlGroup {
                        ForEach(group, id: \.self) { button(items[$0]) }
                    }
                } else {
                    button(items[group[0]])
                }
            }
        } label: {
            BKChromeButtonLabel(systemImage: "ellipsis")
        }
        .menuOrder(.fixed)
        // Menus tint their label with the accent color; match the other floating buttons.
        .tint(.primary)
        .accessibilityLabel(L("Reader Menu"))
    }

    private func button(_ item: BKReaderMenuItem) -> some View {
        Button {
            perform(item)
        } label: {
            if let image = item.systemImage {
                Label(item.title, systemImage: image)
            } else {
                Text(item.title)
            }
        }
    }
}

extension BKReaderMenuItem {
    /// Line Guide and Share sit side by side at the top of the menu.
    var isCompact: Bool {
        switch self {
        case .lineGuide, .share: true
        default: false
        }
    }

    var title: String {
        switch self {
        case .lineGuide: L("Line Guide")
        case .share: L("Share…")
        case .contents: L("Contents")
        case .search: L("Search Book")
        case .settings: L("Themes & Settings")
        case .pages: L("Pages")
        case .custom(let title, _, _): title
        }
    }

    var systemImage: String? {
        switch self {
        case .lineGuide: "text.line.first.and.arrowtriangle.forward"
        case .share: "square.and.arrow.up"
        case .contents: "list.bullet.rectangle.portrait"
        case .search: "magnifyingglass"
        case .settings: "textformat.size"
        case .pages: "square.grid.2x2"
        case .custom(_, let image, _): image
        }
    }
}

/// Round floating button: Liquid Glass on iOS 26 and later, a material circle before.
struct BKChromeButton: View {
    let systemImage: String
    let accessibilityLabel: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            BKChromeButtonLabel(systemImage: systemImage)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }
}

struct BKChromeButtonLabel: View {
    let systemImage: String

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(.primary)
            .frame(width: BKReaderChrome.buttonSize, height: BKReaderChrome.buttonSize)
            .contentShape(Circle())
            .modifier(BKGlassCircle())
    }
}

private struct BKGlassCircle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: .circle)
        } else {
            content.background(.ultraThinMaterial, in: Circle())
        }
    }
}

#if os(iOS)
/// System share sheet.
struct BKShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#else
/// The system share menu, opened as the sheet shows. Choosing a service, or Done, closes the sheet.
struct BKShareSheet: View {
    let items: [Any]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 12) {
            Text(L("Share…"))
                .font(.headline)
            BKSharingPickerAnchor(items: items) { dismiss() }
                .frame(width: 1, height: 1)
            Button(L("Done")) { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding()
    }
}

/// Shows `NSSharingServicePicker` from itself once it's in a window.
private struct BKSharingPickerAnchor: NSViewRepresentable {
    let items: [Any]
    let onDone: () -> Void

    func makeNSView(context: Context) -> AnchorView {
        AnchorView(items: items, onDone: onDone)
    }

    func updateNSView(_ view: AnchorView, context: Context) {}

    final class AnchorView: NSView, @MainActor NSSharingServicePickerDelegate {
        private let items: [Any]
        private let onDone: () -> Void
        private var hasShown = false

        init(items: [Any], onDone: @escaping () -> Void) {
            self.items = items
            self.onDone = onDone
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, !hasShown else { return }
            hasShown = true
            // After the sheet has finished appearing, so the menu has somewhere to point.
            DispatchQueue.main.async { [self] in
                let picker = NSSharingServicePicker(items: items)
                picker.delegate = self
                picker.show(relativeTo: bounds, of: self, preferredEdge: .minY)
            }
        }

        func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker,
                                  didChoose service: NSSharingService?) {
            onDone()
        }
    }
}
#endif

/// Files shared under their book's title rather than their stored name (e.g. `book.pdf`).
enum BKShareFile {
    /// A link (or copy) of `url` named after `title`, keeping the extension; `url` if that fails.
    static func named(_ url: URL, title: String) -> URL {
        let safeTitle = title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let named = FileManager.default.temporaryDirectory
            .appendingPathComponent("BookKitShare", isDirectory: true)
            .appendingPathComponent(safeTitle.isEmpty ? url.lastPathComponent : "\(safeTitle).\(url.pathExtension)")
        try? FileManager.default.createDirectory(at: named.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: named)
        if (try? FileManager.default.linkItem(at: url, to: named)) != nil
            || (try? FileManager.default.copyItem(at: url, to: named)) != nil {
            return named
        }
        return url
    }
}

// MARK: - Progress scrubber

/// Progress scrubber: drag to any page of the book, with the chapter and page shown
/// above the slider while dragging; the page opens when the slider is released.
struct BKProgressScrubber: View {

    @ObservedObject var viewModel: BKReaderViewModel
    /// The slider's position while dragging; `nil` follows the page on screen.
    @State private var dragFraction: Double?

    var body: some View {
        VStack(spacing: 6) {
            Slider(value: Binding(get: { dragFraction ?? viewModel.scrubberFraction },
                                  set: { dragFraction = $0 }),
                   in: 0...1) { editing in
                if editing {
                    dragFraction = dragFraction ?? viewModel.scrubberFraction
                } else if let fraction = dragFraction {
                    viewModel.jump(to: viewModel.scrubTarget(at: fraction))
                    // Keep the thumb where it was released until the new page reports its position.
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 600_000_000)
                        dragFraction = nil
                    }
                }
            }
            .tint(viewModel.textColor.opacity(0.5))
            .frame(width: 220)
            Text(viewModel.progressText)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(viewModel.textColor.opacity(0.6))
        }
        .animation(.easeInOut(duration: 0.15), value: dragFraction == nil)
        .animation(.easeInOut(duration: 0.2), value: viewModel.backButtonTitle)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("Progress"))
        .accessibilityValue(viewModel.progressText)
        .accessibilityHint(L("Swipe up or down to move by chapter."))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: viewModel.jumpChapter(by: 1)
            case .decrement: viewModel.jumpChapter(by: -1)
            @unknown default: break
            }
        }
        // Outside the slider's accessibility element, so VoiceOver reaches the back button.
        // The preview takes the back button's place while dragging.
        .overlay(alignment: .top) {
            if let dragFraction {
                preview(for: viewModel.scrubTarget(at: dragFraction))
                    .offset(y: -64)
                    .transition(.opacity)
            } else if let backTitle = viewModel.backButtonTitle {
                backButton(title: backTitle)
                    .offset(y: -58)
                    .transition(.opacity)
            }
        }
    }

    private func backButton(title: String) -> some View {
        Button {
            viewModel.goBack()
        } label: {
            Label(title, systemImage: "arrow.uturn.backward")
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .foregroundStyle(viewModel.textColor)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.regularMaterial, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func preview(for target: BKReaderViewModel.ScrubTarget) -> some View {
        VStack(spacing: 2) {
            Text(viewModel.scrubTitle(for: target))
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            Text(viewModel.scrubDetail(for: target))
                .font(.caption.monospacedDigit())
                .opacity(0.7)
        }
        .foregroundStyle(viewModel.textColor)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        // Long chapter titles truncate to the slider's width.
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .allowsHitTesting(false)
    }
}
