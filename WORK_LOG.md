# BookKit: work log

Handoff notes for continuing this work in Claude Code. They cover everything done on the `feature/roadmap-items` branch, which is not pushed.

## Project at a glance

- **Package:** an SPM package for iOS 16+ (swift-tools 6.2).
- **Modules:**
  - `BookKitCore`: models, persistence and search.
  - `BKEpubParser`: OPF, NCX and nav parsing.
  - `BookKitRendering`: SwiftUI and UIKit reader, plus the JS and CSS resources.
  - `BookKit`: re-exports the other modules.
- **Example app:** `Example/SwiftUI/Example.xcodeproj`. It uses Realm and ZIPFoundation and references the local package.
- **Rendering:** each chapter is XHTML shown in a `WKWebView`. Pagination uses CSS columns driven by `Resources/EpubUtil.js`, and highlights are stored as JS "coords" strings (node path plus character offset).

## Commits (oldest first)

| Commit | Summary |
| --- | --- |
| `41aded1` | Horizontal reader moved to `UIPageViewController` (curl or slide is a user setting). One `BKPageWebViewController` per page; vertical mode stays scrolling. |
| `e88686c` | Built-in JSON store (`BKJSONReaderStore`) for highlights, bookmarks and reading position, plus `BKStoreReaderDelegate`. |
| `4b4a0df` | Full-text search: `BKEpubSearchEngine` actor, `BKHTMLText`, and a search sheet. The match is highlighted in the page via JS `highlightSearchOccurrence`. |
| `c641b11` | Performance: a JS `waitForLayout()` readiness signal replaces fixed delays; page counts are cached; web views are recycled; neighbouring pages are preloaded. |
| `1e9efdc` | Example app fixes: the build failed with a missing package product; books with non-UUID ids showed a white screen (`FileHelper.bookDirectory`); Realm crashed with "Missing value for property bookId" (fixed with `internal import Realm` under MemberImportVisibility). |
| `5314288` | Apple Books-style reader: full-screen pages, page curl over the whole screen, floating Liquid Glass controls, ⋯ menu, Themes & Settings (6 presets plus Customize), Contents (TOC/Bookmarks/Highlights), Share, whole-book "N of M" via `BKBookPaginator`, and Line Guide (dim + outline by default, blur optional). |
| `bcf6522` | Theme switching recolors live pages via an injected `<style id="dc-theme">` instead of reloading. Only the Bold font weight repaginates. |
| `81e3425` | Page numbers stay visible (estimated from the last complete count) while the book is recounted. |
| `5917159` | The reading position is kept across consecutive relayouts. |
| `02a8e21` | Bookmarks: the button shows when the current page is bookmarked; tap again to remove. |
| `b2bdb9c` | Page numbers for Contents entries, bookmarks, highlights and search results. |
| `54f0983` | Controls hide while reading; tap the middle to show them; edge taps (20%) turn the page, like Books. |
| `469d43b` | Books-style selection menu with highlight colors (see below). |
| `071fd03` | Note editor: quotes the passage (bar in its highlight color), opens with the keyboard up, centered "Note" title with Done. Saves on close, so edits made within the 0.5 s debounce aren't lost. |
| `9e5f586` | Tap a highlight for a Books-style menu (recolor, Add/Edit Note, Copy, Share, Delete). Note marker icon after noted highlights. Highlights across paragraphs (see below). |
| `e3d2268` | Progress scrubber: drag to any page, with a chapter and "Page N of M" preview. Moves by chapter until the book is counted. |
| `67d426c` | "Back to Page N" after jumping (scrubber, Contents, marks, search, links). |
| `181e436` | Highlights list: filter chips (All, Notes, each color in use) and sort by page or date. Reading order compares coords numerically. |
| `8075832` | Customize → Text: line spacing, margins, Justify Text. Highlights no longer pad 2px past their text. |
| `bd1e649` | Footnotes in a popover; links inside the book jump with Back; web links open outside. Footnote asides are actually hidden now (see below). |
| `d76997a` | Add Note uses the last highlight color (yellow at first) instead of the red underline. |
| `88940e4` | Bug fixes: exact search result pages, scrolling-mode page counts, Share with the title, scrolling chapters resume after relayout. |
| `dff27ce` | Image viewer (tap a picture: pinch/double-tap zoom). Scrolling-mode jumps into earlier chapters open at their start. |
| `5f8712a` | Rotation lock (needs the host app delegate; see below). |
| `668a024` | Two-page spreads in landscape; Allow Multiple Columns; settings sheet scrolls on short screens. |
| `5ade87e` | Fixed-layout (pre-paginated) books: one designed page, scaled to fit. |
| `ebcdd90` | iOS fonts Books offers (Athelas … Seravek); character and word spacing. |
| `58deb2a` | Custom theme colors in Customize. |
| `4dbe278` | Overlapping highlights merge (notes kept). |
| `1d86764` | Note markers in the margin. |
| `20a232d` | Share all highlights and notes from the Highlights list. |
| `55e76ef` | Audit fixes: book scripts stripped, safe merge order, one-pass search pages, NCX test, jQuery and dead JS removed. |
| `6d81a7e` | `BKReaderConfiguration`; per-window lock and brightness; keyboard and trackpad paging; spreads by width. |
| `256652e` | UI strings localized from the package's `Localizable.xcstrings`. |
| `7a011a0` | EPUB CFI conversion (`BKCFIConverter`, `coordsToCFI`/`cfiToCoords`). |
| `f33bfbd` | README points at the fork; release `0.1.0`. |
| `ff23916` | Handoff #12, #14, #15: CFI spine step from the OPF; highlight styles and colors as data with a configurable menu; whole-book progress for the delegate. Release `0.2.0`. |

In total, against `main`: 74 files changed, about 8.4k insertions. The last eight commits account for 38 files and about 2.2k of them.

## How the later features work

- **Highlights are tagged spans.** `wrapRange` in `EpubUtil.js` wraps each text node a highlight covers in its own `<span data-dc-highlight="<uuid>">` (the first also has the uuid as `id`). Elements are never moved, so a highlight can cross paragraphs. `setHighlightStyleById`, `setHighlightNoteById` and `removeHighlightById` act on every part. Removing calls `normalize()`, so later coords match a freshly loaded chapter. A selection overlapping another highlight is refused, because nested highlights would break coords.
  - Coords for a selection come from `normalizedSelectionRange`, which moves element boundaries into text nodes (WebKit puts them on elements when a selection crosses paragraphs).
  - `highlightCoords` returns early when the highlight is already drawn, so pages of a chapter can redraw each other's saves.
  - Selection granularity is `.character` in both readers. With the default, a dragged selection snapped to whole paragraphs and couldn't cross a paragraph break.
- **Keeping pages in sync.** Saving a highlight posts `.dcHighlightDidChange`. Every `BKWebView` redraws its color and note marker (`updateDrawnHighlight`).
- **Note marker:** `layoutNoteMarkers()` in `EpubUtil.js` draws `.dc-note-marker` divs in a layer on `<html>` (outside `<body>`, so no text, no line-break or coords changes), in the column gap (paged) or right margin (scrolling) beside the noted passage's last line. Relaid out after pagination and on note/highlight changes. Note `Style.css` has `div { max-width: 100% }`, so the marker needs `max-width: none`.
- **Merging:** `expandSelectionOverHighlights()` widens the selection over overlapped highlights using whole-body character offsets (node references don't survive unwrapping), removes them, and `saveSelection` deletes them from the store and joins their notes.
- **Export:** `BKMarksViewModel.exportText`, shared through `BKShareSheet` from the Highlights list; it follows the current filter and sort.
- **Taps on highlights and links:** `isTappableAtPoint` (JS) is checked by both readers' chrome-tap handlers, so these taps don't also toggle the controls or turn the page.
- **Links:** a capture-phase click listener in `EpubUtil.js` (`linkAction`) posts `linkTapped` messages:
  - `footnote`: a note in the same chapter, with its text. Shown in a popover by `BKWebView+Links.swift`.
  - `noteref`: a note in another file. Read in Swift by `BKFootnoteText` (an XMLParser in `BookKitCore`).
  - `link`: anywhere else. Goes through the router to `BKChapterViewAction.openLink` and then `BKReaderViewModel.openLink`, which uses `BKEpubBook.spineIndex(forChapterURL:)`.

  The chapter's own URL is injected as `window.dcChapterURL`, because the page's base URL is only its folder.
- **Footnote CSS:** chapters are loaded with `loadHTMLString`, so they're parsed as HTML, where `epub:type` is a plain attribute name. The old `aside[epub|type~=footnote]` rule never matched (it also lacked an `@namespace`). The escaped `aside[epub\:type~="footnote"]` is the one that works.
- **Back:** `BKReaderViewModel.backPosition` is recorded by `rememberPositionBeforeJump()` before every jump, using saved coords when known so it survives a relayout. There's one level of back, with no forward.
- **Scrubber:** `BKReaderViewModel.scrubTarget(fraction:counts:chapterCount:)` maps 0…1 to a chapter and page. Jumps go through `BKPagedReaderNavigating.show(spineIndex:page:)`, or the new `BKChapterJump.page` in scrolling mode.
- **Text layout:** `BKTextLayout` (line spacing, margins, justified) is stored under the `lineSpacing`, `pageMargins` and `justifyText` keys. CSS is injected as `<style id="dc-layout">`, and margins are native insets. `textLayout.id` is part of `pagedConfigId`, `readerConfigId` and the paginator's style id, so a change lays the book out and recounts.
- **Image viewer:** `imageAction` in `EpubUtil.js` posts `{kind: 'image'}` for a tapped `<img>`/SVG `<image>` that isn't in a link; `BKImageViewerController` shows it.
- **Rotation lock:** iOS asks the app delegate, so the host returns `BKReaderOrientationLock.supportedOrientations` from `application(_:supportedInterfaceOrientationsFor:)`. The example app's `AppDelegate.swift` does (it's listed in the Xcode project by hand). The reader unlocks when it closes.
- **Spreads:** `columnsPerPage()` in `EpubUtil.js` is 2 on wide landscape pages when `window.dcAllowSpreads`; 2n columns fill n pages, so pages are still `innerWidth` apart and nothing else changes. Line Guide reads column by column.
- **Fixed layout:** `BKEpubBook.isFixedLayout(spineIndex:)` (package `rendition:layout`, overridable per itemref). `BKChapterHTMLBuilder` loads those pages without the reader stylesheet, with `window.dcFixedLayout` set to the viewport size; `applyFixedLayout` scales and centers them, and the pagination functions return 1.
- **Fonts:** system fonts are CSS classes on `<html>` like the bundled ones (`BKFontFamily.systemFontStack` and `Style.css` must agree; a test checks).
- **Theme colors:** `BKThemeColorStore` (UserDefaults `BKThemeColors`, keyed `theme-light|dark`). `BKReaderAppearance` now carries the resolved colors; use `hasDarkBackground` rather than `isDark` for contrast decisions.
- **Book scripts:** `BKChapterHTMLBuilder.withoutBookScripts` removes a chapter's `<script>`s and `on…=` handlers before the reader's scripts go in, and `javascript:` links are swallowed: the reader's message handlers must only be reachable from its own code. The only script now is `EpubUtil.js` (jQuery, `EpubHelper.js` and the old highlight libraries are gone; `callHighlightURL` lives in `EpubUtil.js`).
- **Preferences:** `UserDefaults` is the preferences store; `BKUserPreferences` is just the `CacheKey` enum.
- **Hosts (Bow):** `BKReaderConfiguration` carries the host's `UserDefaults` (settings, theme colors and last highlight color now live there, not in globals), `bookId`, feature flags, `onClose`, `onOpenExternalURL` and extra fonts. The reader learns its window through `BKWindowSceneReader` (`viewModel.windowScene`); lock and brightness use that scene.
- **Localization:** UI strings go through `L("…")` (package bundle). Values use format keys + `String(format:)`. A test fails if a key in code is missing from `Localizable.xcstrings`; Xcode's symbol generation rejects keys that differ only in case/punctuation.
- **CFI:** the converter assumes `<spine>` is the package's third element (`/6`), like epub.js.
- **Last highlight color:** `BKHighlightStyle.lastUsed` (UserDefaults key `BKLastHighlightStyle`).
- **Search result pages** are exact: after each search, `BKBookPaginator.locateSearch` lays out each matching chapter off screen and runs `highlightSearchOccurrence` for every match, the same code the reader jumps with. The sheet shows the estimate until then.
- **Scrolling mode:**
  - `applyVerticalPagination` returns the number of screens a chapter takes, so the whole-book count and "N of M" work.
  - A chapter that reloads after a layout change resumes at the last reported position.
  - Jumps into a neighbouring chapter that's already loaded run straight away. Before, they waited for a load that never came, so they landed at the chapter's top.
- **Back label:** after a relayout, "Back to Page N" names the chapter instead, because the saved page number belongs to the old layout.
- **Sharing a passage** (selection or highlight menu) sends the same text as ⋯ → Share: the quote, then "Title by Author" (`BKEpubBook.shareText(quoting:)`).

## Selection menu (`469d43b`)

- **Menu:** `BKWebView.buildMenu(with:)` replaces the system edit menu (the old `UIMenuController` code is gone) with:
  - a palette of swatches (yellow, green, blue, pink, purple, underline), image-only with accessibility labels;
  - Add Note;
  - Look Up and Translate (the system's commands, minus web search);
  - Search, which opens the book search with the selection via `searchBook(for:)` → `BKChapterViewAction.searchBook`;
  - Copy;
  - Share….
- **Model:** `BKHighlightStyle` enum; `BKHighlight.style` is optional so old data decodes; `displayStyle` provides the fallback.
- **Styling:** CSS class `highlight-<style>`, and purple was added to `Style.css`.
- **Persistence:** the example's Realm `RBookMark.style` was added and the schema bumped to 2.
- **Highlights list:** icons are tinted with the highlight color.
- **Long press:** no longer also toggles the controls (a long-press recognizer the tap must fail).
- **JS fixes in `EpubUtil.js`:**
  - `isHighlightElement`/`isHighlightClassName` recognise every highlight color. Previously only yellow and underline were recognised, so other colors became the blue search style.
  - `getNodeFromCoordFix` now skips the doctype, matching how coords are generated. XHTML chapters have `<?xml?>` and `<!DOCTYPE>` before `<html>`, so the second and later marks in a paragraph redrew on the wrong words or vanished. This bug predates the branch.

## Highlight styles, colors and menu (0.2.0)

- **Model:** `BKHighlight` stores `annotationStyle` (`BKAnnotationStyle`: highlight, underline, squiggly, strikethrough)
  and `color` (`#RRGGBB`, kept exactly as given). Its `Codable` is hand-written so the old `style` key (a
  `BKHighlightStyle` name) still decodes; encoding writes only the new keys. `BKHighlightStyle` remains for the kit's
  default colors, and the `style:` init argument maps onto the two new fields. `displayStyle` was removed.
- **Drawing:** each highlight span gets class `highlight-<annotationStyle>` and the color as the `--dc-hl` CSS variable
  (`wrapRange`, `setHighlightStyleById`). `Style.css` draws the four styles from it; the per-color classes and their
  night/red variants were removed. `HIGHLIGHT_CLASS` in `EpubUtil.js` lists the four style classes.
- **Menu:** `BKHighlightMenuConfiguration` (on `BKReaderConfiguration.highlightMenu`): palettes per style, the
  selection actions and the tapped-highlight actions, in order, plus custom actions. Both menus are built in
  `BKWebView+HighlightMenu.swift`. The row shows the current style's colors, plus a glyph for each single-color style;
  other styles go in a Style submenu (just the style's submenu when there's only one). Note and Delete get their own
  section, the other actions share one (so the default selection menu now has Copy and Share in one section).
- **Remembered:** the last style, and the last color per style (`BKLastAnnotationStyle`, `BKLastHighlightColors`). The
  old `BKLastHighlightStyle` value is read if the new keys are missing.
- **Highlights list:** filters by style and color (`Filter.look`), in palette order, then colors from elsewhere;
  names come from the palettes.
- **Example app:** stores `"<style> <#hex>"` in the existing `RBookMark.style` column (no schema change).
- **Progress:** `BKReaderCoordsProtocol.handleProgress(book:progress:)` (default does nothing) with
  `BKReaderProgress` (fraction, and page / total once counted), sent after `handleCoords` for page turns.
- **CFI spine step:** `BKOPFParser` records `<spine>`'s position among `<package>`'s children
  (`BKOPFPackage.spineStep`, `BKEpubBook.spineStep`); `BKCFIConverter` uses it instead of `/6`.

## Your own controls (`BKReaderController`)

- **Options**, the same for the three readers (EPUB on `BKReaderConfiguration`; PDF and comics as builder arguments,
  kept internally in `BKReaderHostOptions`): `controls` (`BKReaderControls`), `menuItems` (`BKReaderMenuItem`),
  `presentPanel` and `controller`.
- **Controls:** each part of the chrome is wrapped in `.bkShown(_:)`, which hides it but keeps its place (so the
  others don't move). Taps still toggle `isChromeVisible` with every control off.
- **Menu:** `BKReaderMenu` (in `BKReaderView+Views.swift`) builds the ⋯ menu for all three readers from the items;
  adjacent Line Guide and Share become a `ControlGroup`, as before. Each view model's `shows(_:)` drops items it
  can't do and `perform(_:)` runs them.
- **Panels:** every place that opened a sheet now calls `present(_:)`, which asks `presentPanel` and else calls
  `showBuiltIn(_:)` (also what `controller.show(_:)` calls). The highlight menu, footnote and image viewer are shown
  by the page, so they ask the hook in `BKWebView` (and `BKPDFView` for PDF highlights).
- **Controller:** `BKReaderController` holds the reader weakly through `BKReaderControllerSource`, which each view
  model implements (`*+Controller.swift`), and forwards its `objectWillChange`. Settings go through a
  `BKReaderSettingsViewModel` made fresh on each access: one kept around goes stale, because its `Binding`s
  aren't live outside a view.
- **Deleting a highlight** from the controller posts `.bkHighlightDidDelete`; pages showing it take it off.
- **Reader views own their model:** `BKReaderView`, `BKPDFReaderView` and `BKComicReaderView` take an autoclosure
  and keep the model in a `@StateObject`. Before, `BKReaderView` used `@ObservedObject`, so a host view that redraws
  (one observing the controller, for one) made a new reader each time.
- **Made public** for custom settings and contents UIs: `BKContentsEntry`, `BKReaderTheme`, `BKPageTransition`,
  `BKLineSpacing`, `BKPageMargins`, `BKTextLayout` and `BKLineFocusStyle` (their names and cases; drawing details
  stay internal).
- **Not exposed:** custom theme colors (Customize) and the comic page grid's thumbnails.

## Mac layout support and CFIs against the file (Bow item 18, #13)

- **Visible pages:** `BKReaderController.visiblePages` (`BKVisiblePages`). In a spread each column counts as a page,
  like Books. `getColumnCount()` in EpubUtil.js counts the columns with text, from where the last text ends (CSS
  balances a screen's columns, so a short last screen can still fill both). The paginator keeps `columnCounts`
  next to `pageCounts`, and the paged reader reads the chapter on screen from `BKPageWebViewController.columnCount`.
  Page numbers in the built-in UI still count screens.
- **`isAtStart` / `isAtEnd`** on the controller.
- **PDF two-up:** `BKPDFView.updateLayout()` switches to PDFKit's `.twoUp` (with `displaysAsBook`, so the first
  page is alone) at 800 points wide, unless `allowsSpreads` is off. PDFKit's page view controller only does single
  pages. In two-up, PDFKit may report either page of a pair as current; `visiblePageRange` works out the pair.
- **Theme previews:** `BKReaderTheme.palette(isDark:)` and `fontWeight` are public; `controller.preview(of:)` adds
  the custom colors and dark mode as the reader would use them.
- **Panels anywhere:** `BKReaderPanelView` shows a built-in panel through `makePanel(_:onDone:)` on each view
  model. The reader's own sheets are built the same way (`contentsPanel`, `searchPanel`, `settingsPanel`).
- **CFIs against the chapter file:** `BKCFIConverter` gives the converter's web view the chapter file
  (`setCFISource`). `coordsToSourceCFI` / `sourceCFIToCoords` map a point between the shown page and the file
  (parsed as XHTML, as foliate-js does) by its offset in the body text, skipping script, style and noscript
  content, then count steps in the file. Tested with hand-worked foliate-js CFIs for a chapter with a self-closing
  `<div/>`, a `<script>` and a table without `<tbody>`. Not yet compared with CFIs made in Grimmory's web reader.

## Testing

- Uses Swift Testing (190 tests). WebKit-backed suites are nested under `WebKitBackedTests` (in `BKSearchHighlightJSTests.swift`), which runs serially.
- Run via `xcodebuild`, because Xcode's in-memory file list can be stale for new files:

  ```sh
  xcodebuild test -scheme BookKit \
    -destination 'platform=iOS Simulator,id=<booted sim id>' \
    -derivedDataPath /tmp/dcepub-ui-dd \
    -test-timeouts-enabled YES -maximum-test-execution-time-allowance 120
  ```

  The iPhone 17 (iOS 27.2) simulator sometimes fails to boot. Using an already-booted simulator by id works.
- `WKWebView` snapshots are blank in the test runner (no host app), so check the blur line focus in the app.
- WebKit test pages need `<meta name='viewport' content='width=device-width'>`. Without it the page lays out at 980 px wide, and pagination tests don't paginate.
- Simulator screenshots taken at `scale: 0.3` are 920×2000 for a 402×874-point screen: divide by about 2.29 to get tap points.
- In the simulator, taps from the control tool can be too short to flip a SwiftUI `Toggle`. A two-point touch path with about 120 ms between points works.
- Build and run the example app:

  ```sh
  xcodebuild build -project Example/SwiftUI/Example.xcodeproj -scheme Example \
    -destination 'platform=iOS Simulator,id=<sim id>' -derivedDataPath /tmp/dcex-ui-dd
  xcrun simctl install <sim id> /tmp/dcex-ui-dd/Build/Products/Debug-iphonesimulator/Example.app
  xcrun simctl launch <sim id> com.example.Example
  ```

- Test books: "Fundamental Accessibility Tests: Basic Functionality" (EPUB 3), and "Fixed Layout Test", a two-page pre-paginated book built for testing (imported into the simulator from Files → Downloads). It has internal links (the supplement's "return to the search feature test") but no footnotes. To see a footnote, add a temporary `noteref` and `aside` to the app's copy of `supplement.xhtml`, then restore it.

## Conventions

- Commit each feature as soon as it is built and its tests pass, one commit per feature, on `feature/roadmap-items`. Don't push unless asked.
- End commit messages with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- Prefer async/await over Combine. Use Swift Testing for unit tests.
- In the example app, files that create Realm objects need `internal import Realm`.
- The shell is zsh: `$VAR` holding a list of paths isn't split into words. Spell out the paths in `git add`/`git commit`.
- Leave `WORK_LOG.md` and `MISSING_FEATURES.md` out of feature commits unless asked.

## Known issues and ideas for next steps

- Hidden controls may still be in the accessibility tree.
- Footnotes from a separate endnotes file and web links are covered by tests but haven't been tried in the app.
- The selection menu has no Delete: buildMenu is synchronous, so it can't ask the page whether a highlight is under the selection. Tap the highlight instead.
- Next from `MISSING_FEATURES.md`: read aloud.
