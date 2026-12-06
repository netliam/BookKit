//
//  BKChapterHTMLBuilder.swift
//  BookKit
//
//  Created by Josep Cerdá Penadés on 16/10/25.
//

import CryptoKit
import Foundation

/// Builds the chapter HTML loaded by the reader web views: injects the reader stylesheet,
/// the JS helpers, the viewport and the theme's text style, and tags `<html>` with the user's
/// font/size classes.
enum BKChapterHTMLBuilder {
    /// A hash of the reader's stylesheet and scripts: it changes when a BookKit update changes how pages lay out.
    static let resourcesFingerprint: String = {
        var hash = SHA256()
        for (name, ext) in [("Style", "css"), ("EpubUtil", "js")] {
            if let url = resourceBundle.url(forResource: name, withExtension: ext),
               let data = try? Data(contentsOf: url) {
                hash.update(data: data)
            }
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }()

    private static var resourceBundle: Bundle {
        #if SWIFT_PACKAGE
        Bundle.module
        #else
        Bundle.main
        #endif
    }

    /// The reader settings the HTML depends on, read where the preferences live so the HTML can be
    /// built on another thread.
    struct Settings: Sendable {
        let fontChoice: String
        let textLayout: BKTextLayout
        let fontFamily: BKFontFamily
        let fontSize: BKFontSize

        init(_ userPreferences: BKUserPreferencesProtocol) {
            fontChoice = userPreferences.getFontChoice()
            textLayout = userPreferences.getTextLayout()
            fontFamily = userPreferences.getFontFamily()
            fontSize = userPreferences.getFontSize()
        }
    }

    /// `html`, built off the calling thread: a long chapter takes long enough to stall the reader,
    /// and the background count builds every chapter of the book.
    @MainActor static func htmlInBackground(pathtofile: String,
                                 userPreferences: BKUserPreferencesProtocol,
                                 appearance: BKReaderAppearance,
                                 fixedLayout: Bool = false,
                                 fonts: [BKReaderFont] = [],
                                 fontSize: BKFontSize? = nil) async -> String {
        let settings = Settings(userPreferences)
        return await Task.detached(priority: .userInitiated) {
            html(pathtofile: pathtofile, settings: settings, appearance: appearance,
                 fixedLayout: fixedLayout, fonts: fonts, fontSize: fontSize)
        }.value
    }

    /// - Parameter fixedLayout: The chapter is a fixed-layout page: it keeps its own design (no
    ///   reader stylesheet, theme text color or font classes) and is scaled to fit the screen.
    static func html(pathtofile: String,
                     userPreferences: BKUserPreferencesProtocol,
                     appearance: BKReaderAppearance,
                     fixedLayout: Bool = false,
                     fonts: [BKReaderFont] = [],
                     fontSize: BKFontSize? = nil) -> String {
        html(pathtofile: pathtofile, settings: Settings(userPreferences), appearance: appearance,
             fixedLayout: fixedLayout, fonts: fonts, fontSize: fontSize)
    }

    private static func html(pathtofile: String,
                             settings: Settings,
                             appearance: BKReaderAppearance,
                             fixedLayout: Bool,
                             fonts: [BKReaderFont],
                             fontSize: BKFontSize?) -> String {
        let bundle = resourceBundle
        guard let style = bundle.url(forResource: "Style", withExtension: "css"),
              let utils = bundle.url(forResource: "EpubUtil", withExtension: "js"),
              var htmlContent = try? String(contentsOfFile: pathtofile, encoding: .utf8) else {
            return ""
        }
        let nonce = UUID().uuidString
        htmlContent = withScriptPolicy(withoutBookScripts(withSelfClosingTagsClosed(htmlContent)), nonce: nonce)

        // Links resolve against the chapter file (see `linkAction` in EpubUtil.js); the page's base
        // URL is only its folder.
        let chapterURLLiteral = URL(fileURLWithPath: pathtofile).absoluteString.jsLiteral
        let fontChoice = settings.fontChoice
        // A host font: its rules are in the layout style; built-in fonts are classes on <html>.
        let hostFont = fonts.first { $0.storageKey == fontChoice }
        let headInject =
        """
        <script nonce="\(nonce)">window.bkChapterURL = \(chapterURLLiteral); window.bkSpreadMode = "\(settings.textLayout.spreadMode.rawValue)";</script>\n
        \(styleTag(style))\n
        \(scriptTag(utils, nonce: nonce))\n
        \(themeStyle(for: appearance))\n
        <style id="\(layoutStyleId)">\(settings.textLayout.css)\n\(hostFont?.css ?? "")</style>\n
        <meta name='viewport'
            content='width=device-width,
            height=device-height,
            initial-scale=1.0,
            maximum-scale=1.0,
            user-scalable=no'>\n
        </head>
        """

        if fixedLayout {
            return fixedLayoutHTML(htmlContent, chapterURLLiteral: chapterURLLiteral,
                                   scripts: [utils], nonce: nonce)
        }

        htmlContent = htmlContent.replacingOccurrences(of: "</head>", with: headInject)

        let fontName = hostFont == nil ? settings.fontFamily.rawValue : ""
        let fontSize = (fontSize ?? settings.fontSize).rawValue
        let classAttr = "class=\"\(fontName) \(fontSize) theme-\(appearance.theme.rawValue) mediaOverlayStyle0\""
        if htmlContent.range(of: "<html class=") == nil {
            htmlContent = htmlContent.replacingOccurrences(of: "<html", with: "<html \(classAttr)")
        }
        return htmlContent
    }

    /// Chapters are XHTML but load as HTML, where `<a id="p12"/>` doesn't close: the HTML parser keeps the link open
    /// and reopens it in every paragraph after, so the text reads as a link up to the next `<a>`. Spelling the end
    /// tag out keeps the XHTML meaning. Void elements (`<br/>`, `<img/>`…) have no end tag, so they're left as they are.
    static func withSelfClosingTagsClosed(_ html: String) -> String {
        html.replacingOccurrences(
            of: #"<(?!(?:area|base|br|col|embed|hr|img|input|link|meta|param|source|track|wbr)\b)([a-zA-Z][\w:.-]*)(\s[^<>]*?)?\s*/>"#,
            with: "<$1$2></$1>",
            options: [.regularExpression, .caseInsensitive])
    }

    /// The chapter without its own scripts and inline event handlers: they'd run with the reader's
    /// message handlers (open links, show menus). The reader adds its handlers at runtime.
    static func withoutBookScripts(_ html: String) -> String {
        var html = html.replacingOccurrences(of: #"(?s)<script\b[^>]*/>|<script\b.*?</script\s*>"#, with: "",
                                             options: [.regularExpression, .caseInsensitive])
        // Only inside tags, so prose like "online=…" is left alone; one handler per pass. A first
        // pass only: the page's script policy (`withScriptPolicy`) stops whatever gets past it.
        let handler = #"(<[a-zA-Z][^>]*?)[\s/]on[a-zA-Z]+\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)"#
        while html.range(of: handler, options: [.regularExpression, .caseInsensitive]) != nil {
            html = html.replacingOccurrences(of: handler, with: "$1", options: [.regularExpression, .caseInsensitive])
        }
        // A refresh would load another file of the book on its own, without the script policy.
        return html.replacingOccurrences(of: #"<meta\b[^>]*http-equiv\s*=\s*["']?refresh[^>]*>"#, with: "",
                                         options: [.regularExpression, .caseInsensitive])
    }

    /// The page only runs scripts carrying `nonce` (the kit's), whatever book markup gets past
    /// `withoutBookScripts`. The policy goes first, after any XML declaration and doctype (a meta
    /// before the doctype would switch the page to quirks mode), so it covers all of the book's
    /// markup; the HTML parser moves it into `<head>`.
    static func withScriptPolicy(_ html: String, nonce: String) -> String {
        let meta = "<meta http-equiv=\"Content-Security-Policy\" content=\"script-src 'nonce-\(nonce)'; object-src 'none'; frame-src 'none'\">"
        var html = html
        let prolog = html.range(of: #"^[\s\x{FEFF}]*(<\?xml[^>]*>\s*)?(<!DOCTYPE[^>]*>)?"#,
                                options: [.regularExpression, .caseInsensitive])
        html.insert(contentsOf: meta, at: prolog?.upperBound ?? html.startIndex)
        return html
    }

    // MARK: Kit resources

    // macOS WebKit only reads files inside the page's base URL (the chapter's folder), so there the
    // kit's script and stylesheet go in the page itself.

    private static func scriptTag(_ url: URL, nonce: String) -> String {
        #if os(macOS)
        "<script nonce=\"\(nonce)\" type='text/javascript'>\((try? String(contentsOf: url, encoding: .utf8)) ?? "")</script>"
        #else
        "<script nonce=\"\(nonce)\" type='text/javascript' src=\"\(url)\"></script>"
        #endif
    }

    private static func styleTag(_ url: URL) -> String {
        #if os(macOS)
        "<style>\((try? String(contentsOf: url, encoding: .utf8)) ?? "")</style>"
        #else
        "<link rel='stylesheet' type='text/css' href=\"\(url)\">"
        #endif
    }

    // MARK: Fixed layout

    /// A fixed-layout page with the reader's scripts and the highlight styles, sized by its own
    /// viewport (see `applyFixedLayout` in EpubUtil.js).
    private static func fixedLayoutHTML(_ html: String, chapterURLLiteral: String, scripts: [URL], nonce: String) -> String {
        let size = fixedLayoutSize(in: html)
        // The page's viewport would make the web view zoom it; the reader scales it itself.
        var html = html.replacingOccurrences(of: #"name\s*=\s*["']viewport["']"#,
                                             with: "name=\"bk-original-viewport\"",
                                             options: [.regularExpression, .caseInsensitive])
        let scriptTags = scripts.map { scriptTag($0, nonce: nonce) }.joined(separator: "\n")
        let inject = """
        <script nonce="\(nonce)">window.bkChapterURL = \(chapterURLLiteral); window.bkFixedLayout = { width: \(size.width), height: \(size.height) };</script>
        \(scriptTags)
        <style>\(fixedLayoutCSS)</style>
        <meta name='viewport' content='width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no'>
        </head>
        """
        html = html.replacingOccurrences(of: "</head>", with: inject)
        return html
    }

    /// The page size a fixed-layout page declares: its viewport `width`/`height`, else an SVG
    /// `viewBox`. Zero when it has neither; the page is measured instead.
    static func fixedLayoutSize(in html: String) -> (width: Int, height: Int) {
        func number(_ pattern: String) -> Int? {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
                  let range = Range(match.range(at: 1), in: html) else { return nil }
            return Double(html[range]).map { Int($0.rounded()) }
        }
        let viewport = #"<meta[^>]*name\s*=\s*["']viewport["'][^>]*content\s*=\s*["'][^"']*"#
        let viewportReversed = #"<meta[^>]*content\s*=\s*["'][^"']*"#
        if let width = number(viewport + #"width\s*=\s*([0-9.]+)"#) ?? number(viewportReversed + #"width\s*=\s*([0-9.]+)[^>]*name\s*=\s*["']viewport"#),
           let height = number(viewport + #"height\s*=\s*([0-9.]+)"#) ?? number(viewportReversed + #"height\s*=\s*([0-9.]+)[^>]*name\s*=\s*["']viewport"#) {
            return (width, height)
        }
        if let width = number(#"<svg[^>]*viewBox\s*=\s*["'][-0-9.]+[ ,]+[-0-9.]+[ ,]+([0-9.]+)"#),
           let height = number(#"<svg[^>]*viewBox\s*=\s*["'][-0-9.]+[ ,]+[-0-9.]+[ ,]+[0-9.]+[ ,]+([0-9.]+)"#) {
            return (width, height)
        }
        return (0, 0)
    }

    /// Highlights and search marks on fixed-layout pages (the rest of Style.css would change
    /// the page's design).
    private static let fixedLayoutCSS = """
    .highlight_search { background: rgba(173, 216, 255, 0.6); }
    .highlight-highlight {
        background: var(--bk-hl, #FFEB6B);
        background: color-mix(in srgb, var(--bk-hl, #FFEB6B) 60%, transparent);
    }
    .highlight-underline { border-bottom: 2px solid var(--bk-hl, #F02814); }
    .highlight-squiggly { text-decoration: underline wavy var(--bk-hl, #F02814); text-decoration-skip-ink: none; }
    .highlight-strikethrough { text-decoration: line-through var(--bk-hl, #F02814); text-decoration-thickness: 2px; }
    """

    /// Id of the injected line spacing and justification `<style>`.
    static let layoutStyleId = "bk-layout"

    /// Id of the injected theme `<style>`, so a loaded page can switch theme without reloading.
    static let themeStyleId = "bk-theme"

    private static func themeStyle(for appearance: BKReaderAppearance) -> String {
        "<style id=\"\(themeStyleId)\">\(themeCSS(for: appearance))</style>"
    }

    /// Text color and weight for the theme. The page background is drawn natively behind the
    /// (transparent) web view, so the page curl and the area around the text match.
    static func themeCSS(for appearance: BKReaderAppearance) -> String {
        // Highlight colors are light, so their text stays dark in dark themes.
        let highlightText = appearance.hasDarkBackground
            ? "html .highlight-highlight, html .highlight_search { color: #000 !important; }"
            : ""
        return """
        html, body, p, div, span, li, td, th, blockquote, h1, h2, h3, h4, h5, h6 {
            color: \(appearance.cssTextColor) !important;
        }
        body { font-weight: \(appearance.theme.fontWeight) !important; }
        /* Pagination justifies body text; headings shouldn't inherit that. Zero specificity, so the book's own rules still win. */
        :where(h1, h2, h3, h4, h5, h6) { text-align: left; }
        \(highlightText)
        """
    }
}
