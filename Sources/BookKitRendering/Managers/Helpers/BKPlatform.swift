//
//  BKPlatform.swift
//  BookKit
//
//  The few UIKit/AppKit types the kit shares between iOS and macOS.
//

import SwiftUI

#if os(macOS)
import AppKit
public typealias BKColor = NSColor
public typealias BKFont = NSFont
public typealias BKImage = NSImage
typealias BKView = NSView
typealias BKViewController = NSViewController
typealias BKResponder = NSResponder

/// macOS has no window scenes, so a reader's `windowScene` is always `nil` there: brightness
/// and rotation lock are iOS-only.
public final class BKWindowScene {
    private init() {}
}

extension NSColor {
    /// UIKit's name, so shared code can write `.label`.
    static var label: NSColor { .labelColor }
}
#else
import UIKit
public typealias BKColor = UIColor
public typealias BKFont = UIFont
public typealias BKImage = UIImage
public typealias BKWindowScene = UIWindowScene
typealias BKView = UIView
typealias BKViewController = UIViewController
typealias BKResponder = UIResponder

extension UIResponder {
    /// AppKit's name, so shared code can walk the responder chain.
    var nextResponder: UIResponder? { next }
}
#endif

extension String {
    /// The string as a JavaScript string literal (JSON-quoted), for building scripts.
    var jsLiteral: String {
        guard let data = try? JSONSerialization.data(withJSONObject: [self]),
              let array = String(data: data, encoding: .utf8) else { return "\"\"" }
        return String(array.dropFirst().dropLast())
    }
}

extension Color {
    init(bkColor: BKColor) {
        #if os(macOS)
        self.init(nsColor: bkColor)
        #else
        self.init(uiColor: bkColor)
        #endif
    }
}

extension BKColor {
    /// `#RGB` or `#RRGGBB` (the `#` is optional); `nil` otherwise.
    convenience init?(hex: String) {
        var digits = hex.trimmingCharacters(in: .whitespaces)
        if digits.hasPrefix("#") { digits.removeFirst() }
        if digits.count == 3 { digits = digits.map { "\($0)\($0)" }.joined() }
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        self.init(red: CGFloat((value >> 16) & 0xFF) / 255,
                  green: CGFloat((value >> 8) & 0xFF) / 255,
                  blue: CGFloat(value & 0xFF) / 255,
                  alpha: 1)
    }

    /// sRGB components; AppKit's `getRed` needs an RGB colour space first.
    var bkRGBA: (red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        #if os(macOS)
        (usingColorSpace(.sRGB) ?? self).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        #else
        getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        #endif
        return (red, green, blue, alpha)
    }
}

extension BKView {
    /// UIKit's `alpha`, AppKit's `alphaValue`.
    var bkAlpha: CGFloat {
        get {
            #if os(macOS)
            alphaValue
            #else
            alpha
            #endif
        }
        set {
            #if os(macOS)
            alphaValue = newValue
            #else
            alpha = newValue
            #endif
        }
    }

    /// UIKit's `backgroundColor`; on AppKit, the layer's.
    var bkBackgroundColor: BKColor? {
        get {
            #if os(macOS)
            layer?.backgroundColor.flatMap(NSColor.init(cgColor:))
            #else
            backgroundColor
            #endif
        }
        set {
            #if os(macOS)
            wantsLayer = true
            layer?.backgroundColor = newValue?.cgColor
            #else
            backgroundColor = newValue
            #endif
        }
    }

    /// Animates `bkAlpha` to `alpha`.
    func bkFade(to alpha: CGFloat, duration: TimeInterval) {
        #if os(macOS)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            animator().alphaValue = alpha
        }
        #else
        UIView.animate(withDuration: duration) { self.alpha = alpha }
        #endif
    }
}

/// A rect written as `{{x, y}, {w, h}}`, as EpubUtil.js posts them.
func bkRect(from string: String) -> CGRect {
    #if os(macOS)
    NSRectFromString(string)
    #else
    NSCoder.cgRect(for: string)
    #endif
}

// MARK: - SwiftUI

extension View {
    /// An inline navigation title on iOS; macOS has no navigation bar.
    func bkInlineNavigationTitle() -> some View {
        #if os(macOS)
        self
        #else
        navigationBarTitleDisplayMode(.inline)
        #endif
    }

    /// Hides the iOS navigation bar.
    func bkNavigationBarHidden() -> some View {
        #if os(macOS)
        self
        #else
        toolbar(.hidden, for: .navigationBar)
        #endif
    }

    /// Hides the iOS status bar.
    func bkStatusBarHidden(_ hidden: Bool) -> some View {
        #if os(macOS)
        self
        #else
        statusBarHidden(hidden)
        #endif
    }

    /// Colors the iOS navigation bar.
    func bkNavigationBar(background: Color, isDark: Bool) -> some View {
        #if os(macOS)
        self
        #else
        toolbarBackground(background, for: .navigationBar)
            .toolbarColorScheme(isDark ? .dark : .light, for: .navigationBar)
        #endif
    }

    /// Inset grouped on iOS, inset on macOS.
    func bkInsetGroupedList() -> some View {
        #if os(macOS)
        listStyle(.inset)
        #else
        listStyle(.insetGrouped)
        #endif
    }
}

extension ToolbarItemPlacement {
    /// The navigation bar's leading side on iOS; Cancel's place on macOS.
    static var bkLeading: ToolbarItemPlacement {
        #if os(macOS)
        .cancellationAction
        #else
        .navigationBarLeading
        #endif
    }

    /// The navigation bar's trailing side on iOS; the primary action's place on macOS.
    static var bkTrailing: ToolbarItemPlacement {
        #if os(macOS)
        .confirmationAction
        #else
        .navigationBarTrailing
        #endif
    }
}

extension NSValue {
    static func bkPoint(_ point: CGPoint) -> NSValue {
        #if os(macOS)
        NSValue(point: point)
        #else
        NSValue(cgPoint: point)
        #endif
    }
}

extension View {
    /// An always-shown search field: in the navigation bar on iOS; above the content on macOS, where a sheet's or
    /// popover's toolbar doesn't show one.
    /// `isBusy` shows a spinner in the Mac field; iOS has no room for one there.
    func bkSearchField(text: Binding<String>, prompt: String, isBusy: Bool = false) -> some View {
        #if os(macOS)
        modifier(BKMacSearchField(text: text, prompt: prompt, isBusy: isBusy))
        #else
        searchable(text: text, placement: .navigationBarDrawer(displayMode: .always), prompt: prompt)
        #endif
    }
}

#if os(macOS)
/// A capsule field with a magnifying glass, like the Mac's own search popovers.
private struct BKMacSearchField: ViewModifier {
    @Binding var text: String
    let prompt: String
    let isBusy: Bool
    @FocusState private var focused: Bool
    @State private var probe = BKReattachProbe.State()

    func body(content: Content) -> some View {
        content
            .background(BKReattachProbe(state: probe) { window in
                // Only when the move left nothing focused, so a click elsewhere in the panel isn't undone.
                guard window.firstResponder === window else { return }
                focused = true
                DispatchQueue.main.async { (window.firstResponder as? NSTextView)?.moveToEndOfDocument(nil) }
            })
            .safeAreaInset(edge: .top, spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField(prompt, text: $text)
                        .textFieldStyle(.plain)
                        .focused($focused)
                    if isBusy {
                        ProgressView().controlSize(.small)
                    }
                    if !text.isEmpty {
                        Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(L("Clear"))
                    }
                }
                .font(.title3)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background { capsule }
                .padding(12)
                .onAppear { focused = true }
            }
    }

    @ViewBuilder private var capsule: some View {
        if #available(macOS 26, *) {
            Capsule().fill(.clear).glassEffect(.regular, in: Capsule())
        } else {
            Capsule().fill(.quaternary)
        }
    }
}

/// Calls `onReattach` when the view comes back into a window after leaving one. SwiftUI does that to a toolbar
/// popover's content when the toolbar redraws (Bow's does as the first results arrive), and focus is lost on the way.
private struct BKReattachProbe: NSViewRepresentable {
    final class State { var wasAttached = false }
    let state: State
    let onReattach: (NSWindow) -> Void

    final class Probe: NSView {
        var state: State?
        var onReattach: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() {
            guard let window, let state else { return }
            defer { state.wasAttached = true }
            guard state.wasAttached else { return }
            DispatchQueue.main.async { [weak window] in window.map { self.onReattach?($0) } }
        }
    }

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.state = state
        probe.onReattach = onReattach
        return probe
    }

    func updateNSView(_ probe: Probe, context: Context) {
        probe.onReattach = onReattach
    }
}
#endif
