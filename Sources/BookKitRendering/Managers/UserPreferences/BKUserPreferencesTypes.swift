//
//  BKUserPreferencesTypes.swift
//  BookKit
//
//  Created by Josep Cerdá Penadés on 3/11/25.
//

import SwiftUI

// MARK: - BKFontSize

enum BKFontSize: String, CaseIterable {
    case textSizeOne
    case textSizeTwo
    case textSizeThree
    case textSizeFour
    case textSizeFive
    case textSizeSix
    case textSizeSeven
    case textSizeEight

    var size: CGFloat {
        switch self {
        case .textSizeOne:
            return 0
        case .textSizeTwo:
            return 1
        case .textSizeThree:
            return 2
        case .textSizeFour:
            return 3
        case .textSizeFive:
            return 4
        case .textSizeSix:
            return 5
        case .textSizeSeven:
            return 6
        case .textSizeEight:
            return 7
        }
    }
}

// MARK: - BKFontFamily

enum BKFontFamily: String {
    case original
    case andada
    case lato
    case lora
    case raleway
    // Fonts that come with iOS, as Books offers.
    case athelas
    case charter
    case georgia
    case iowan
    case newYork
    case palatino
    case sanFrancisco
    case seravek

    var name: String {
        switch self {
        case .original: L("Original")
        case .andada: "AndadaPro"
        case .lato: "Lato"
        case .lora: "Lora"
        case .raleway: "Raleway"
        case .athelas: "Athelas"
        case .charter: "Charter"
        case .georgia: "Georgia"
        case .iowan: "Iowan"
        case .newYork: "New York"
        case .palatino: "Palatino"
        case .sanFrancisco: "San Francisco"
        case .seravek: "Seravek"
        }
    }

    var font: Font {
        font(size: 12)
    }

    /// The font at body size, for the font list in Customize.
    var previewFont: Font {
        font(size: 17)
    }

    private func font(size: CGFloat) -> Font {
        switch self {
        case .original: size == 12 ? Font.system(size: size) : Font.body
        case .andada: Font.fontType(.andadaPro(size))
        case .lato: Font.fontType(.lato(size))
        case .lora: Font.fontType(.lora(size))
        case .raleway: Font.fontType(.raleway(size))
        case .athelas: Font.custom("Athelas-Regular", size: size)
        case .charter: Font.custom("Charter-Roman", size: size)
        case .georgia: Font.custom("Georgia", size: size)
        case .iowan: Font.custom("IowanOldStyle-Roman", size: size)
        case .newYork: Font.system(size: size, design: .serif)
        case .palatino: Font.custom("Palatino-Roman", size: size)
        case .sanFrancisco: Font.system(size: size)
        case .seravek: Font.custom("Seravek", size: size)
        }
    }

    /// The CSS font stack for fonts the system provides; the bundled ones are in Style.css.
    var systemFontStack: String? {
        switch self {
        case .original, .andada, .lato, .lora, .raleway: nil
        case .athelas: #""Athelas", serif"#
        case .charter: #""Charter", serif"#
        case .georgia: #"Georgia, serif"#
        case .iowan: #""Iowan Old Style", serif"#
        case .newYork: #"ui-serif, "New York", serif"#
        case .palatino: #"Palatino, "Palatino Linotype", serif"#
        case .sanFrancisco: #"-apple-system, system-ui, sans-serif"#
        case .seravek: #"Seravek, sans-serif"#
        }
    }

    static let allCases: [BKFontFamily] = [
        .original, .athelas, .charter, .georgia, .iowan, .newYork, .palatino, .sanFrancisco, .seravek,
        .andada, .lato, .lora, .raleway
    ]
}

// MARK: - BKReaderTheme

/// Reading themes, modelled on Apple Books. Each has a light and a dark palette; which one is used
/// depends on `BKReaderAppearance` (the "match system dark mode" setting and the system appearance).
public enum BKReaderTheme: String, CaseIterable, Sendable {
    case original
    case quiet
    case paper
    case bold
    case calm
    case focus

    public var name: String {
        switch self {
        case .original: L("Original")
        case .quiet: L("Quiet")
        case .paper: L("Paper")
        case .bold: L("Bold")
        case .calm: L("Calm")
        case .focus: L("Focus")
        }
    }

    /// (background, text) as 0xRRGGBB: the theme's own colors, before any custom ones (see
    /// `BKReaderController.preview(of:)` for those).
    public func palette(isDark: Bool) -> (background: UInt32, text: UInt32) {
        switch (self, isDark) {
        case (.original, false), (.bold, false): (0xFFFFFF, 0x000000)
        case (.original, true), (.bold, true): (0x000000, 0xFFFFFF)
        case (.quiet, false): (0xECECEC, 0x5E5E5E)
        case (.quiet, true): (0x1C1C1E, 0x8D8D92)
        case (.paper, false): (0xF6F4EF, 0x2A2A2A)
        case (.paper, true): (0x2B2B2D, 0xE3E3E3)
        case (.calm, false): (0xF3EAD3, 0x4A3E2C)
        case (.calm, true): (0x4A4337, 0xEADFC8)
        case (.focus, false): (0xFBF7EC, 0x1F1B14)
        case (.focus, true): (0x1D1A12, 0xF1E7D2)
        }
    }

    /// CSS font weight for body text (Bold is 700, the others 400).
    public var fontWeight: Int {
        self == .bold ? 700 : 400
    }
}

/// A theme palette the reader changed in Customize (Books' custom theme colors), as 0xRRGGBB.
struct BKThemeColors: Codable, Equatable, Sendable {
    var background: UInt32
    var text: UInt32
}

/// Custom colors for each theme's light and dark palette (stored with the reader settings).
enum BKThemeColorStore {
    static func key(_ theme: BKReaderTheme, isDark: Bool) -> String {
        "\(theme.rawValue)-\(isDark ? "dark" : "light")"
    }
}

/// The resolved look of the reader: a theme, whether its dark palette is in use, and its colors
/// (the theme's own, or custom ones from Customize).
struct BKReaderAppearance: Equatable {
    let theme: BKReaderTheme
    let isDark: Bool
    /// 0xRRGGBB.
    let background: UInt32
    let text: UInt32

    init(theme: BKReaderTheme, isDark: Bool, custom: BKThemeColors? = nil) {
        self.theme = theme
        self.isDark = isDark
        let palette = theme.palette(isDark: isDark)
        self.background = custom?.background ?? palette.background
        self.text = custom?.text ?? palette.text
    }

    /// Whether the background is dark (by its luminance), whichever palette it comes from.
    var hasDarkBackground: Bool {
        let r = Double((background >> 16) & 0xFF), g = Double((background >> 8) & 0xFF), b = Double(background & 0xFF)
        return (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255 < 0.5
    }

    var hasCustomColors: Bool {
        let palette = theme.palette(isDark: isDark)
        return background != palette.background || text != palette.text
    }

    var backgroundColor: Color { Color(bkColor: uiBackgroundColor) }
    var textColor: Color { Color(bkColor: uiTextColor) }
    var uiBackgroundColor: BKColor { Self.color(background) }
    var uiTextColor: BKColor { Self.color(text) }

    /// Identifies everything that affects layout or colors, for rebuilding pages when it changes.
    var id: String { "\(theme.rawValue)-\(isDark ? "dark" : "light")-\(Self.cssHex(background))\(Self.cssHex(text))" }

    var cssTextColor: String { Self.cssHex(text) }

    /// 0xRRGGBB for a color (sRGB, alpha ignored).
    static func hex(_ color: BKColor) -> UInt32 {
        let (red, green, blue, _) = color.bkRGBA
        func channel(_ value: CGFloat) -> UInt32 { UInt32((min(max(value, 0), 1) * 255).rounded()) }
        return channel(red) << 16 | channel(green) << 8 | channel(blue)
    }

    private static func color(_ hex: UInt32) -> BKColor {
        BKColor(red: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1)
    }

    private static func cssHex(_ hex: UInt32) -> String {
        String(format: "#%06X", hex)
    }
}

// MARK: - BKBookrOrientation

enum BKBookrOrientation: String {
    case vertical
    case horizontal

    var name: String {
        switch self {
        case .vertical:
            L("Vertical")
        case .horizontal:
            L("Horizontal")
        }
    }

    var icon: Image {
        switch self {
        case .vertical:
            Image(.verticalRead)
        case .horizontal:
            Image(.horizontalRead)
        }
    }

    static let allCases: [BKBookrOrientation] = [
        .vertical,
        .horizontal
    ]
}

// MARK: - BKPageTransition

/// Page turn animation used by the horizontal (paged) reader.
public enum BKPageTransition: String, Sendable {
    /// iOS only.
    case curl
    case slide
    /// macOS only: the new page fades in over the old.
    case fade
    /// macOS only: the new page replaces the old at once.
    case none

    public var name: String {
        switch self {
        case .curl: L("Curl")
        case .slide: L("Slide")
        case .fade: L("Fade")
        case .none: L("None")
        }
    }

    var iconName: String {
        switch self {
        case .curl: "book"
        case .slide: "rectangle.on.rectangle"
        case .fade: "circle.lefthalf.filled"
        case .none: "rectangle"
        }
    }

    /// The transitions this platform offers.
    #if os(macOS)
    public static let allCases: [BKPageTransition] = [.slide, .fade, .none]
    #else
    public static let allCases: [BKPageTransition] = [.curl, .slide]
    #endif

    /// Used until the reader picks one.
    public static let standard = allCases[0]

    /// A saved value, or the standard one when it's missing or not offered here (curl on macOS).
    static func saved(_ rawValue: String?) -> BKPageTransition {
        guard let transition = rawValue.flatMap(BKPageTransition.init(rawValue:)),
              allCases.contains(transition) else { return standard }
        return transition
    }
}

// MARK: - Text layout

/// Line spacing, a setting in Books' Customize. `original` keeps the book's own.
/// A trackpad swipe turning the page on macOS: it turns once let go past `threshold` of the page width.
enum BKSwipeTurn {
    static let defaultThreshold = 0.3
    static let thresholds = 0.05...0.9

    static func clamped(_ threshold: Double) -> Double {
        min(max(threshold, thresholds.lowerBound), thresholds.upperBound)
    }
}

/// When the reader shows two pages side by side (EPUB columns, PDF two-up).
public enum BKSpreadMode: String, CaseIterable, Sendable {
    /// On pages at least 800 points wide (iPad landscape, Mac windows).
    case auto
    /// On pages at least 500 points wide, so an upright iPad gets two pages too.
    case always
    /// One page at any width.
    case never

    public var name: String {
        switch self {
        case .auto: L("Automatic")
        case .always: L("Always")
        case .never: L("Never")
        }
    }

    /// Narrowest page that gets two pages; `nil` for never. Matches `columnsPerPage` in EpubUtil.js.
    var minWidth: CGFloat? {
        switch self {
        case .auto: 800
        case .always: 500
        case .never: nil
        }
    }
}

public enum BKLineSpacing: String, CaseIterable, Sendable {
    case original
    case tight
    case normal
    case relaxed
    case loose

    public var name: String {
        switch self {
        case .original: L("Original")
        case .tight: L("Tight")
        case .normal: L("Normal")
        case .relaxed: L("Relaxed")
        case .loose: L("Loose")
        }
    }

    /// The `line-height` applied to the text, or `nil` to keep the book's.
    var lineHeight: Double? {
        switch self {
        case .original: nil
        case .tight: 1.3
        case .normal: 1.5
        case .relaxed: 1.75
        case .loose: 2
        }
    }
}

/// Page margins at the left and right of the text.
public enum BKPageMargins: String, CaseIterable, Sendable {
    case narrow
    case normal
    case wide

    public var name: String {
        switch self {
        case .narrow: L("Narrow")
        case .normal: L("Normal")
        case .wide: L("Wide")
        }
    }

    /// Space between the screen edge (inside the safe area) and the text.
    var inset: CGFloat {
        switch self {
        case .narrow: 12
        case .normal: BKReaderChrome.horizontalInset
        case .wide: 44
        }
    }
}

/// Line spacing, margins and justification: settings that change where text falls on the page,
/// so changing one lays the book out again.
public struct BKTextLayout: Equatable, Sendable {
    public var lineSpacing: BKLineSpacing = .original
    public var margins: BKPageMargins = .normal
    /// Justified, like the reader has always been; off aligns text to the start of the line.
    public var justified: Bool = true
    /// When to show two columns side by side; see `columnsPerPage` in EpubUtil.js.
    public var spreadMode: BKSpreadMode = .auto
    @available(*, deprecated, message: "Use spreadMode.")
    public var allowsSpreads: Bool {
        get { spreadMode != .never }
        set { spreadMode = newValue ? .auto : .never }
    }
    /// Extra space between letters and between words, as steps (0 is the book's own).
    public var characterSpacing: Int = 0
    public var wordSpacing: Int = 0

    public init(lineSpacing: BKLineSpacing = .original, margins: BKPageMargins = .normal, justified: Bool = true,
                spreadMode: BKSpreadMode = .auto, characterSpacing: Int = 0, wordSpacing: Int = 0) {
        self.lineSpacing = lineSpacing
        self.margins = margins
        self.justified = justified
        self.spreadMode = spreadMode
        self.characterSpacing = characterSpacing
        self.wordSpacing = wordSpacing
    }

    /// The steps `characterSpacing` and `wordSpacing` take.
    public static let spacingSteps = 0...4

    /// `letter-spacing` for a step, in em.
    static func characterSpacingEm(_ step: Int) -> Double { Double(step) * 0.02 }
    /// `word-spacing` for a step, in em.
    static func wordSpacingEm(_ step: Int) -> Double { Double(step) * 0.1 }

    /// Part of the layout ids that decide when pages are counted and laid out again.
    var id: String {
        "\(lineSpacing.rawValue)-\(margins.rawValue)-\(justified ? "justified" : "ragged")-\(spreadMode.rawValue)-c\(characterSpacing)w\(wordSpacing)"
    }

    /// The CSS that applies it (margins are native insets around the web view).
    var css: String {
        var rules: [String] = []
        if let lineHeight = lineSpacing.lineHeight {
            // Headings keep a tighter spacing, as books set them.
            rules.append("html body, html body :where(p, div, li, blockquote, dd, dt, td, span) { line-height: \(lineHeight) !important; }")
            rules.append("html body :where(h1, h2, h3, h4, h5, h6) { line-height: 1.25 !important; }")
        }
        if characterSpacing > 0 {
            rules.append("html body, html body * { letter-spacing: \(Self.characterSpacingEm(characterSpacing))em !important; }")
        }
        if wordSpacing > 0 {
            rules.append("html body, html body * { word-spacing: \(Self.wordSpacingEm(wordSpacing))em !important; }")
        }
        if !justified {
            // Pagination sets `text-align: justify` inline on <body>; !important wins over it, and
            // paragraphs inherit it. A book's own centered or right-aligned text keeps its alignment.
            rules.append("html body { text-align: start !important; }")
            rules.append("html body [style*='justify'] { text-align: start !important; }")
        }
        return rules.joined(separator: "\n")
    }
}
