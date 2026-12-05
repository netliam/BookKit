//
//  EpubUtil.js
//  BookKit
//
//  Created by Josep Cerdá Penadés on 4/11/25.
//

(function(){
    'use strict';
    
    // --------------------------------------------------
    // Private state
    // --------------------------------------------------
    const SEL_LEN = 7;

    // Set to true to print navigation debug info to the Web Inspector console.
    const NAV_DEBUG = false;
    
    // --------------------------------------------------
    // Environment helpers
    // --------------------------------------------------
    
    function isElementVisible(el){
        if (!el || el.nodeType !== 1) return false;
        const cs = window.getComputedStyle(el);
        if (cs.display === 'none' || cs.visibility === 'hidden' || cs.opacity === '0') return false;
        // Hidden if size is 0 and no children visible
        const rect = el.getBoundingClientRect();
        if (rect.width === 0 && rect.height === 0) {
            // allow inline text nodes within
            let hasVisibleChild = false;
            for (let i = 0; i < el.childNodes.length; i++) {
                const n = el.childNodes[i];
                if (n.nodeType === 1 && isElementVisible(n)) { hasVisibleChild = true; break; }
                if (n.nodeType === 3 && (n.textContent || '').trim().length) { hasVisibleChild = true; break; }
            }
            if (!hasVisibleChild) return false;
        }
        return true;
    }
    
    function offsetOf(el){
        if (!el || el.nodeType !== 1) return { top: 0, left: 0 };
        const r = el.getBoundingClientRect();
        const st = window.pageYOffset || document.documentElement.scrollTop || document.body.scrollTop || 0;
        const sl = window.pageXOffset || document.documentElement.scrollLeft || document.body.scrollLeft || 0;
        return { top: r.top + st, left: r.left + sl };
    }
    
    function zeroFilling(number, width) {
        const str = String(number);
        const need = width - str.length;
        if (need > 0) return new Array(need + (/.\./.test(str) ? 2 : 1)).join('0') + str;
        return str;
    }
    
    function childrenFiltered(node, predicate){
        if (!node || !node.childNodes) return [];
        const arr = Array.prototype.slice.call(node.childNodes);
        return arr.filter(predicate);
    }
    
    // --------------------------------------------------
    // Pagination
    // --------------------------------------------------
    // A fixed-layout page: its declared size (window.bkFixedLayout, else measured), scaled to fit
    // the web view and centered. Always one page. `trailingGap`: blank space at the right of the
    // web view that isn't page (the paged reader's column gap).
    function applyFixedLayout(trailingGap) {
        const fx = window.bkFixedLayout || {};
        const root = document.documentElement;
        const body = document.body;
        body.style.margin = body.style.margin || '0';
        let width = Number(fx.width) || 0, height = Number(fx.height) || 0;
        if (!width || !height) {
            width = Math.max(root.scrollWidth, body.scrollWidth, 1);
            height = Math.max(root.scrollHeight, body.scrollHeight, 1);
        }
        const W = window.innerWidth - (trailingGap || 0), H = window.innerHeight;
        const scale = Math.min(W / width, H / height);
        const x = (W - width * scale) / 2, y = (H - height * scale) / 2;
        root.style.transition = 'none';
        root.style.width = width + 'px';
        root.style.height = height + 'px';
        root.style.minWidth = '0';
        root.style.overflow = 'hidden';
        root.style.transformOrigin = '0 0';
        root.style.transform = 'translate(' + x + 'px, ' + y + 'px) scale(' + scale + ')';
        window.bkFixedLayoutScale = scale;
        window.bkFixedLayoutTransform = { x: x, y: y, scale: scale };
        return '1';
    }

    function applyHorizontalPagination() {
        const columnGap = 20;
        if (window.bkFixedLayout) return applyFixedLayout(columnGap);
        window.bkPagedLayout = true;
        const stylemargin = 0;

        const d = document.body;
        const scroller = document.scrollingElement || document.documentElement || d;
        const ourH = window.innerHeight;
        const ourW = window.innerWidth;
        const fullH = d.offsetHeight;
        const perPage = columnsPerPage();
        let pageCount = Math.max(1, Math.ceil(fullH / ourH / perPage));

        // Leave a small safe inset to avoid clipping descenders at the bottom
        const safeBottomInset = 28;
        d.style.height = `${Math.max(0, ourH - safeBottomInset)}px`;
        d.style.webkitColumnGap = `${columnGap}px`;
        d.style.columnGap = `${columnGap}px`;
        d.style.margin = `${stylemargin}px`;
        d.style.marginLeft = `${stylemargin}px`;
        d.style.textAlign = 'justify';
        d.style.overflow = 'visible';
        d.style.boxSizing = 'content-box';

        // n columns with n-1 gaps in a body one gap narrower than n pages puts every column exactly
        // one page width apart (page p starts at p * innerWidth). The root element keeps the full
        // n pages of width so the last page can be scrolled to as well.
        // Style.css animates every property of <html> (for the old night-mode switch); without
        // this the width below would transition in over 0.6 s instead of applying now.
        document.documentElement.style.transition = 'none';
        document.documentElement.style.webkitTransition = 'none';
        // With two columns a page (a spread), 2n columns in the same width are each half a page
        // minus the gap, so pages still start every innerWidth.
        function layoutColumns(count) {
            d.style.width = `${(ourW * count) - columnGap}px`;
            d.style.webkitColumnCount = count * perPage;
            document.documentElement.style.minWidth = `${ourW * count}px`;
        }
        layoutColumns(pageCount);

        // The height-based estimate can fall short; overflow columns would end short of a full page.
        // Column width doesn't depend on the count, so re-laying out doesn't reflow the text.
        const measured = Math.max(1, Math.ceil((scroller.scrollWidth - 1) / ourW));
        if (measured > pageCount) {
            pageCount = measured;
            layoutColumns(pageCount);
        }

        layoutNoteMarkers();
        return String(pageCount);
    }

    // Two columns side by side (a spread, like Books) on a page wide enough for them. By width, not
    // orientation, so iPad and Mac windows switch as they resize. `bkSpreadMode` is BKSpreadMode:
    // "auto" from 800 points, "always" from 500 (an upright iPad), "never".
    const SPREAD_MIN_WIDTH = { auto: 800, always: 500 };
    function columnsPerPage() {
        const minWidth = SPREAD_MIN_WIDTH[window.bkSpreadMode];
        return (minWidth && window.innerWidth >= minWidth) ? 2 : 1;
    }

    function scrollToLastHorizontalPage() {
        const d = document.scrollingElement || document.documentElement || document.body;
        const pageWidth = window.innerWidth;
        const pageCount = Math.max(1, Math.ceil(d.scrollWidth / pageWidth));
        const totalscroll = (pageCount - 1) * pageWidth;
        d.scrollLeft = totalscroll;
        return totalscroll;
    }
    
    function scrollToFirstPage() { window.scrollTo(0, 0); }

    function scrollToCoordsHorizontal(mark) {
        // getPageFromCoords returns a 0-based page index; no adjustment needed.
        const page = Math.max(0, getPageFromCoords(mark));
        if (NAV_DEBUG) console.log('[Nav] scrollToCoordsHorizontal page=' + page + ' innerWidth=' + window.innerWidth + ' scrollTo=' + (window.innerWidth * page));
        window.scrollTo(window.innerWidth * page, 0);
        return page;
    }

    function scrollToCoordsVertical(mark) {
        // getPageFromCoordsVertical returns a 0-based page index; no adjustment needed.
        const page = Math.max(0, getPageFromCoordsVertical(mark));
        if (NAV_DEBUG) console.log('[Nav] scrollToCoordsVertical page=' + page + ' innerHeight=' + window.innerHeight + ' scrollTo=' + (window.innerHeight * page));
        window.scrollTo(0, window.innerHeight * page);
        return page;
    }
    
    function scrollToFirstHorizontalPage() { return scrollToFirstPage(); }

    // Paged reader helpers. They return Strings because the native bridge only reads String results.
    function getHorizontalPageCount() {
        if (window.bkFixedLayout) return '1';
        const d = document.scrollingElement || document.documentElement || document.body;
        const pageWidth = window.innerWidth;
        // Subtract 1px so an exact multiple of the page width doesn't round up to an extra page.
        return String(Math.max(1, Math.ceil((d.scrollWidth - 1) / pageWidth)));
    }

    function getPageFromCoordsHorizontal(mark) {
        return String(Math.max(0, getPageFromCoords(mark)));
    }

    // Pages counting each column of a spread as its own page, like Books: every screen holds
    // columnsPerPage() columns, but a chapter's last screen may only fill its first.
    // shortcut: decided by where the last text ends, so a picture alone in the last column isn't counted.
    function getColumnCount() {
        const screens = parseInt(getHorizontalPageCount(), 10);
        const perPage = columnsPerPage();
        if (perPage === 1 || window.bkFixedLayout) return String(screens);
        const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
        let n, last = null;
        while ((n = walker.nextNode())) if (n.nodeValue.trim()) last = n;
        if (!last) return String(screens * perPage);
        const range = document.createRange();
        range.selectNodeContents(last);
        const rects = range.getClientRects();
        const r = rects[rects.length - 1];
        if (!r) return String(screens * perPage);
        const column = Math.floor((r.left + window.scrollX) / (window.innerWidth / perPage));
        return String(Math.max(screens * perPage - 1, Math.min(column + 1, screens * perPage)));
    }

    function scrollToHorizontalPage(page) {
        const offset = window.innerWidth * page;
        window.scrollTo(offset, 0);
        return String(offset);
    }

    // A page of the Mac pager shows one column for good, but WebKit still scrolls the document
    // there (a text selection dragged past the edge autoscrolls it); undo any such scroll.
    function pinHorizontalScroll(offset) {
        window.bkPinnedScrollX = offset;
        document.documentElement.style.scrollbarWidth = 'none';
        window.scrollTo(offset, 0);
        return String(offset);
    }
    window.addEventListener('scroll', function () {
        const x = window.bkPinnedScrollX;
        if (x !== undefined && (window.scrollX !== x || window.scrollY !== 0)) window.scrollTo(x, 0);
    });

    // Resolves once web fonts have loaded and two frames have been laid out, i.e. when measuring
    // pagination or scroll positions is reliable. WebKit pauses animation frames for web views that
    // aren't in a window, so the frame wait gives up after `frameTimeout` ms; `totalTimeout` caps
    // the whole wait in case a font never finishes loading.
    function waitForLayout(frameTimeout, totalTimeout) {
        const delay = function (ms) { return new Promise(function (resolve) { setTimeout(resolve, ms); }); };
        const frames = new Promise(function (resolve) {
            requestAnimationFrame(function () { requestAnimationFrame(resolve); });
        });
        const fonts = (document.fonts && document.fonts.ready) ? document.fonts.ready : Promise.resolve();
        const settled = fonts.then(function () { return Promise.race([frames, delay(frameTimeout || 100)]); });
        return Promise.race([settled, delay(totalTimeout || 2000)]).then(function () { return 'ready'; });
    }

    function scrollToVerticalPage(page) {
        const offset = window.innerHeight * page;
        window.scrollTo(0, offset);
        return String(offset);
    }

    // 0-based page containing the element with this id (or name), for table-of-contents
    // links like chapter.xhtml#section-2. Returns "-1" when there is no such element.
    function getPageForElementId(id, vertical) {
        const el = document.getElementById(id) || document.getElementsByName(id)[0];
        if (!el) return '-1';
        // The element's first box: one split across pages (a heading broken over two columns, or a
        // section) starts on the first of them, which offsetLeft doesn't always report.
        const first = Array.from(el.getClientRects()).find(function (r) { return r.width > 0 || r.height > 0; });
        let page;
        if (first) {
            page = vertical
                ? Math.floor((first.top + window.scrollY) / window.innerHeight)
                : Math.floor((first.left + window.scrollX) / window.innerWidth);
        } else {
            const offset = offsetOf(el);
            page = vertical
                ? Math.floor(offset.top / window.innerHeight)
                : Math.floor(offset.left / window.innerWidth);
        }
        return String(Math.max(0, page));
    }

    // --------------------------------------------------
    // Line focus (measurement only; the effect is drawn natively)
    // --------------------------------------------------
    // Rendered text lines inside the viewport, top to bottom, in viewport coordinates (which match
    // the web view's bounds). Returns JSON: { lines: [[x, y, width, height], ...], searchLine: n|-1 }.
    function getVisibleLineRects() {
        const width = window.innerWidth;
        const height = window.innerHeight;
        const rects = [];
        const range = document.createRange();
        searchableTextNodes().forEach(function (node) {
            if (!node.nodeValue.trim()) return;
            range.selectNodeContents(node);
            const list = range.getClientRects();
            for (let i = 0; i < list.length; i++) {
                const r = list[i];
                if (r.width < 1 || r.height < 1) continue;
                if (r.right <= 0 || r.left >= width || r.bottom <= 0 || r.top >= height) continue;
                rects.push(r);
            }
        });
        // Reading order: down the left column of a spread, then down the right one.
        const columnWidth = width / columnsPerPage();
        const columnOf = function (r) { return Math.floor(Math.max(0, r.left) / columnWidth); };
        rects.sort(function (a, b) { return (columnOf(a) - columnOf(b)) || (a.top - b.top) || (a.left - b.left); });

        // Fragments whose vertical midpoint falls inside the previous line belong to it
        // (inline elements, superscripts, highlight spans).
        const lines = [];
        rects.forEach(function (r) {
            const last = lines[lines.length - 1];
            const mid = (r.top + r.bottom) / 2;
            if (last && last.column === columnOf(r) && mid >= last.top && mid <= last.bottom) {
                last.left = Math.min(last.left, r.left);
                last.right = Math.max(last.right, r.right);
                last.top = Math.min(last.top, r.top);
                last.bottom = Math.max(last.bottom, r.bottom);
            } else {
                lines.push({ left: r.left, right: r.right, top: r.top, bottom: r.bottom, column: columnOf(r) });
            }
        });

        let searchLine = -1;
        const mark = document.querySelector('.highlight_search');
        if (mark) {
            const r = mark.getBoundingClientRect();
            const mid = (r.top + r.bottom) / 2;
            searchLine = lines.findIndex(function (l) { return mid >= l.top && mid <= l.bottom; });
        }
        return JSON.stringify({
            lines: lines.map(function (l) { return [l.left, l.top, l.right - l.left, l.bottom - l.top]; }),
            searchLine: searchLine
        });
    }

    // --------------------------------------------------
    // Search
    // --------------------------------------------------
    // Body text nodes in document order, skipping <script>/<style>. Their concatenation matches
    // BKHTMLText.bodyText on the native side, so match numbers agree between the two.
    function searchableTextNodes() {
        const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, {
            acceptNode: function (node) {
                const parent = node.parentNode ? node.parentNode.nodeName : '';
                return (parent === 'SCRIPT' || parent === 'STYLE') ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT;
            }
        });
        const nodes = [];
        let node;
        while ((node = walker.nextNode())) nodes.push(node);
        return nodes;
    }

    // Wraps the n-th (0-based, non-overlapping, case-insensitive) match of `query` in
    // span.highlight_search and returns the 0-based page that contains it, or "-1" if not found.
    // `highlight_search` is the class the coords helpers (getOffset, getNodePos, filterByClass)
    // already skip, so saved positions and highlights stay valid around search marks.
    function highlightSearchOccurrence(query, occurrence, vertical) {
        // Only one match is marked at a time: unwrap the previous one, merging its text back.
        document.querySelectorAll('.highlight_search').forEach(function (el) {
            const parent = el.parentNode;
            if (!parent) return;
            while (el.firstChild) parent.insertBefore(el.firstChild, el);
            parent.removeChild(el);
            parent.normalize();
        });
        if (!query) return '-1';
        const nodes = searchableTextNodes();
        const starts = [];
        let text = '';
        nodes.forEach(function (n) { starts.push(text.length); text += n.nodeValue; });

        const haystack = text.toLowerCase();
        const needle = query.toLowerCase();
        let index = -1;
        let from = 0;
        for (let i = 0; i <= occurrence; i++) {
            index = haystack.indexOf(needle, from);
            if (index < 0) return '-1';
            from = index + needle.length;
        }
        const end = index + needle.length;

        // A match can span several text nodes (e.g. "Moby <b>Di</b>ck"): wrap each piece.
        // Walk backwards so splitting a node doesn't shift the offsets of nodes still to visit.
        let first = null;
        for (let i = nodes.length - 1; i >= 0; i--) {
            const nodeStart = starts[i];
            const nodeEnd = nodeStart + nodes[i].nodeValue.length;
            if (nodeEnd <= index || nodeStart >= end) continue;
            let piece = nodes[i];
            const pieceStart = Math.max(index, nodeStart) - nodeStart;
            const pieceEnd = Math.min(end, nodeEnd) - nodeStart;
            if (pieceEnd < piece.nodeValue.length) piece.splitText(pieceEnd);
            if (pieceStart > 0) piece = piece.splitText(pieceStart);
            const span = document.createElement('span');
            span.className = 'highlight_search';
            span.style.backgroundColor = 'rgba(255, 170, 0, 0.45)';
            span.style.borderRadius = '2px';
            piece.parentNode.insertBefore(span, piece);
            span.appendChild(piece);
            first = span;
        }
        if (!first) return '-1';

        const offset = offsetOf(first);
        const page = vertical
            ? Math.floor(offset.top / window.innerHeight)
            : Math.floor(offset.left / window.innerWidth);
        if (NAV_DEBUG) console.log('[Nav] highlightSearchOccurrence occurrence=' + occurrence + ' page=' + page);
        return String(Math.max(0, page));
    }
    
    // The pages (0-based) of several occurrences of `query`, numbered as highlightSearchOccurrence
    // numbers them, in one pass and without marking anything. JSON array; -1 for a missing one.
    function searchOccurrencePages(query, occurrences, vertical) {
        if (!query || !occurrences.length) return '[]';
        const nodes = searchableTextNodes();
        const starts = [];
        let text = '';
        nodes.forEach(function (n) { starts.push(text.length); text += n.nodeValue; });
        const haystack = text.toLowerCase(), needle = query.toLowerCase();
        const wanted = Math.max.apply(null, occurrences);
        const found = [];
        for (let from = 0, i = 0; i <= wanted; i++) {
            const index = haystack.indexOf(needle, from);
            if (index < 0) break;
            found.push(index);
            from = index + needle.length;
        }
        const range = document.createRange();
        let n = 0;
        return JSON.stringify(occurrences.map(function (occurrence) {
            const index = found[occurrence];
            if (index === undefined) return -1;
            // The text node holding the match's first character (starts are ascending).
            n = 0;
            while (n + 1 < nodes.length && starts[n + 1] <= index) n++;
            const node = nodes[n], offset = index - starts[n];
            range.setStart(node, offset);
            range.setEnd(node, Math.min(node.nodeValue.length, offset + needle.length));
            const r = range.getClientRects()[0] || range.getBoundingClientRect();
            const page = vertical
                ? Math.floor((r.top + window.scrollY) / window.innerHeight)
                : Math.floor((r.left + window.scrollX) / window.innerWidth);
            return Math.max(0, page);
        }));
    }

    // --------------------------------------------------
    // EPUB CFI (the chapter part, after "!"), for syncing with other readers
    // --------------------------------------------------
    // Highlight wrappers are transparent, as in coords: their text belongs to the surrounding run.
    function cfiChildren(parent) {
        const out = [];
        parent.childNodes.forEach(function (n) {
            if (n.nodeType === 1 && isHighlightElement(n)) out.push.apply(out, cfiChildren(n));
            else out.push(n);
        });
        return out;
    }

    function isCFIText(n) { return n.nodeType === 3 || n.nodeType === 4; }

    function cfiStepsTo(node, offset) {
        const root = node.ownerDocument.documentElement;
        const steps = [];
        let el = node;
        if (isCFIText(node)) {
            let parent = node.parentNode;
            while (parent && isHighlightElement(parent)) parent = parent.parentNode;
            // Odd step: the run of text after the k-th element child; offset counts the run's text before.
            let k = 0, before = 0;
            for (const n of cfiChildren(parent)) {
                if (n === node) break;
                if (n.nodeType === 1) { k++; before = 0; } else if (isCFIText(n)) before += n.nodeValue.length;
            }
            steps.push('/' + (2 * k + 1) + ':' + (before + offset));
            el = parent;
        }
        while (el && el !== root && el.parentNode) {
            const siblings = cfiChildren(el.parentNode).filter(function (n) { return n.nodeType === 1; });
            steps.push('/' + (2 * (siblings.indexOf(el) + 1)) + (el.id ? '[' + el.id + ']' : ''));
            el = el.parentNode;
        }
        return steps.reverse();
    }

    function cfiPoint(steps, doc) {
        let node = (doc || document).documentElement;
        for (let i = 0; i < steps.length; i++) {
            const m = /^(\d+)(?:\[[^\]]*\])?(?::(\d+))?$/.exec(steps[i]);
            if (!m || !node) return null;
            const index = parseInt(m[1], 10), offset = m[2] === undefined ? null : parseInt(m[2], 10);
            const children = cfiChildren(node);
            if (index % 2 === 0) {
                node = children.filter(function (n) { return n.nodeType === 1; })[index / 2 - 1];
                if (offset !== null) return node ? [node, 0] : null;
                continue;
            }
            // Odd: a text run, and the character in it.
            let k = 0, left = offset || 0, last = null;
            for (const n of children) {
                if (n.nodeType === 1) { if (k === (index - 1) / 2) break; k++; continue; }
                if (!isCFIText(n) || k !== (index - 1) / 2) continue;
                last = n;
                if (left <= n.nodeValue.length) return [n, left];
                left -= n.nodeValue.length;
            }
            return last ? [last, last.nodeValue.length] : [node, 0];
        }
        return node ? [node, 0] : null;
    }

    function nodeAtCoords(coord) {
        const node = getNodeFromCoordFix(coord, document);
        const offset = parseInt(coord.split('>').pop(), 10) || 0;
        return node ? [node, node.nodeType === 3 ? Math.min(offset, node.nodeValue.length) : 0] : null;
    }

    // coords ("a", or "a,b" for a highlight) → the chapter part of a CFI ("/4/2/1:5", or the range
    // form "/4/2,/1:5,/1:9"). Expects the chapter as loaded, without highlights drawn.
    function coordsToCFI(coords) {
        const ends = String(coords).split(',').map(nodeAtCoords);
        if (ends.some(function (e) { return !e; })) return '';
        return joinCFIPaths(ends.map(function (e) { return cfiStepsTo(e[0], e[1]); }));
    }

    // One path, or the range form with the common part first.
    function joinCFIPaths(paths) {
        if (paths.length === 1) return paths[0].join('');
        let common = 0;
        while (common < paths[0].length - 1 && common < paths[1].length - 1 && paths[0][common] === paths[1][common]) common++;
        return paths[0].slice(0, common).join('') + ',' + paths[0].slice(common).join('') + ',' + paths[1].slice(common).join('');
    }

    // The chapter part of a CFI (point or range) → coords. '' when it doesn't resolve.
    function cfiToCoords(path) {
        const parts = String(path).split(',');
        const full = parts.length === 3 ? [parts[0] + parts[1], parts[0] + parts[2]] : [parts[0]];
        const coords = full.map(function (p) {
            const point = cfiPoint(p.split('/').filter(Boolean));
            return point ? getCoordFromNode(point[0], point[1]) : null;
        });
        return coords.some(function (c) { return !c; }) ? '' : coords.join(',');
    }

    // --------------------------------------------------
    // CFIs against the chapter file
    // --------------------------------------------------
    // The reader shows the chapter parsed as HTML and without its scripts, but other readers
    // (foliate-js, epub.js) count steps in the file parsed as XHTML: a <script> in the body, a
    // self-closing <div/> or a table without <tbody> make the two disagree. So points are matched by
    // their place in the body's text, which both share, and steps are counted in the file.
    let sourceDoc = null;
    function setCFISource(xhtml) {
        const parser = new DOMParser();
        sourceDoc = parser.parseFromString(String(xhtml), 'application/xhtml+xml');
        // Not well-formed XML: other readers fall back to HTML too.
        if (sourceDoc.getElementsByTagName('parsererror').length) sourceDoc = parser.parseFromString(String(xhtml), 'text/html');
        return 'ok';
    }

    // Text both versions have: not inside script, style or noscript (whose content one parser
    // reads as text and the other as markup, or which the reader removes).
    function bodyText(doc) {
        const out = [];
        const root = doc.body || doc.documentElement;
        const walker = doc.createTreeWalker(root, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_CDATA_SECTION);
        let n;
        outer: while ((n = walker.nextNode())) {
            for (let el = n.parentNode; el && el !== root; el = el.parentNode) {
                if (/^(script|style|noscript)$/i.test(el.localName || '')) continue outer;
            }
            out.push(n);
        }
        return out;
    }

    // Characters of body text before a point (a text node and offset, or the start of an element).
    function textIndex(texts, node, offset) {
        let total = 0;
        for (const t of texts) {
            if (t === node) return total + offset;
            if (node.nodeType === 1 && (node.compareDocumentPosition(t) & Node.DOCUMENT_POSITION_FOLLOWING)) return total;
            total += t.nodeValue.length;
        }
        return total;
    }

    // The point at a text index; an end on a node boundary stays in the earlier node.
    function pointAtIndex(texts, index, isEnd) {
        let total = 0;
        for (const t of texts) {
            const length = t.nodeValue.length;
            if (isEnd ? index <= total + length : index < total + length) return [t, index - total];
            total += length;
        }
        const last = texts[texts.length - 1];
        return last ? [last, last.nodeValue.length] : null;
    }

    // coords → the chapter part of a CFI, counted in the file (see setCFISource).
    // shortcut: a point on an element without text (an image) moves to the next text; chapters with
    // no text at all use the reader's own document.
    function coordsToSourceCFI(coords) {
        if (!sourceDoc) return coordsToCFI(coords);
        const readerTexts = bodyText(document), sourceTexts = bodyText(sourceDoc);
        if (!readerTexts.length || !sourceTexts.length) return coordsToCFI(coords);
        const ends = String(coords).split(',').map(nodeAtCoords);
        if (ends.some(function (e) { return !e; })) return '';
        const points = ends.map(function (e, i) {
            return pointAtIndex(sourceTexts, textIndex(readerTexts, e[0], e[1]), i === 1);
        });
        if (points.some(function (p) { return !p; })) return '';
        return joinCFIPaths(points.map(function (p) { return cfiStepsTo(p[0], p[1]); }));
    }

    // The chapter part of a CFI counted in the file → coords. '' when it doesn't resolve.
    function sourceCFIToCoords(path) {
        if (!sourceDoc) return cfiToCoords(path);
        const readerTexts = bodyText(document), sourceTexts = bodyText(sourceDoc);
        if (!readerTexts.length || !sourceTexts.length) return cfiToCoords(path);
        const parts = String(path).split(',');
        const full = parts.length === 3 ? [parts[0] + parts[1], parts[0] + parts[2]] : [parts[0]];
        const coords = full.map(function (p, i) {
            const point = cfiPoint(p.split('/').filter(Boolean), sourceDoc);
            if (!point) return null;
            const reader = pointAtIndex(readerTexts, textIndex(sourceTexts, point[0], point[1]), i === 1);
            return reader ? getCoordFromNode(reader[0], reader[1]) : null;
        });
        return coords.some(function (c) { return !c; }) ? '' : coords.join(',');
    }

    // Scrolling layout. Returns the number of screens the chapter takes, as a string (the bridge
    // only reads strings), so the scrolling reader and the whole-book count agree.
    function applyVerticalPagination() {
        if (window.bkFixedLayout) return applyFixedLayout();
        window.bkPagedLayout = false;
        const columnGap = 20;
        const stylemargin = 10;
        const d = document.body;
        d.style.webkitColumnGap = `${columnGap}px`;
        d.style.margin = `${stylemargin}px`;
        d.style.webkitColumnCount = 1;
        d.style.textAlign = 'justify';
        const scroller = document.scrollingElement || document.documentElement || d;
        const pages = Math.ceil((scroller.scrollHeight - 1) / Math.max(1, window.innerHeight));
        layoutNoteMarkers();
        return String(Math.max(1, pages));
    }
    
    function scrollToLastVerticalPage() {
        let stylemargin = 10;
        let columnGap = 20;
        var d = document.getElementsByTagName('body')[0];
        
        let pageHeight = window.innerHeight
        let totalWebHeight = d.offsetHeight
        
        let adjustFinalWeb = d.style.columnCount * (stylemargin + columnGap)
        
        let totalscroll = totalWebHeight+adjustFinalWeb+pageHeight+columnGap+stylemargin+stylemargin;
        
        scrollTo(0, totalscroll)
        return totalscroll
    }
    
    // --------------------------------------------------
    // Coordinates encoding/decoding for nodes
    // --------------------------------------------------
    function getOffset(n, offsetnode) {
        let node = n;
        let offset = 0;
        let previousignored = false;
        
        // If inside a highlight wrapper, shift to wrapper
        if (node && node.nodeType === 3) {
            const p = node.parentNode;
            if (isHighlightElement(p)) {
                node = p;
                previousignored = true;
            }
        }
        
        while (node && node.previousSibling) {
            node = node.previousSibling;
            const isHL = isHighlightElement(node);
            if (isHL) {
                offset += getNodeText(node).length;
                previousignored = true;
            } else {
                if (previousignored && node.nodeType === 3) {
                    offset += node.length || getNodeText(node).length;
                    previousignored = false;
                } else {
                    break;
                }
            }
        }
        return offset + (offsetnode || 0);
    }
    
    // Wrappers drawn for highlights (each BKAnnotationStyle) and search matches. Coordinates skip
    // them, so a highlight's coords stay valid however many others share its paragraph.
    const HIGHLIGHT_CLASS = /^(highlight-(highlight|underline|squiggly|strikethrough)|highlight_search)$/;
    function isHighlightClassName(name){ return typeof name === 'string' && HIGHLIGHT_CLASS.test(name); }
    function isHighlightElement(el){ return !!el && el.nodeType === 1 && isHighlightClassName(el.className); }

    function hasClass(el, cls){
        if (!el || !el.className) return false;
        if (el.classList) return el.classList.contains(cls);
        return new RegExp('(^|\\s)'+cls+'(\\s|$)').test(el.className);
    }
    function getNodeText(el){ return (el && (el.textContent || el.innerText)) ? (el.textContent || el.innerText) : ''; }
    
    function getNodePos(node) {
        let position = 0;
        let aux = node ? node.previousSibling : null;
        let previousignored = isHighlightElement(node);
        
        while (aux) {
            const notIgnored = !isHighlightElement(aux);
            if (notIgnored) {
                if (!previousignored && aux.nodeType !== 10) {
                    position++;
                } else if (aux.nodeType === 1) {
                    position++;
                } else if (aux.nextSibling && aux.nextSibling.nextSibling) {
                    const ns = aux.nextSibling.nextSibling;
                    const ok = ns.nodeType === 1 && !isHighlightElement(ns);
                    if (ok) position++;
                }
                previousignored = false;
            } else {
                const emptyText = getNodeText(aux).trim() === '';
                if (emptyText && aux.className !== 'highlight-underline') {
                    position++;
                } else if (!aux.previousSibling && aux.nextSibling && aux.nextSibling.nodeType === 1) {
                    const ns = aux.nextSibling;
                    const ok = !isHighlightElement(ns);
                    if (ok) position++;
                }
                previousignored = true;
            }
            aux = aux.previousSibling;
        }
        return position;
    }
    
    function getCoordFromNode(node, offset) {
        const selParents = [];
        let aux = node;
        selParents.push(zeroFilling(parseInt(getOffset(node, offset), 10), SEL_LEN));
        if (aux && isHighlightElement(aux.parentNode)) {
            aux = aux.parentNode;
        }
        while (aux && aux.parentNode) {
            const entry = getNodePos(aux);
            selParents.push(zeroFilling(parseInt(entry, 10), 7));
            aux = aux.parentNode;
        }
        selParents.reverse();
        return selParents.join('>');
    }
    
    function filterByClass(element){
        return (element.nodeType !== 10 && !isHighlightElement(element));
    }
    
    function getNodeFromCoordFix(mark, ifrDoc) {
        const levels = mark.split(',')[0].split('>');
        let current = ifrDoc;
        for (let i = 0; i < levels.length - 1; i++) {
            const idx = parseInt(levels[i], 10);
            if (!current) break;
            // Coords never count the doctype (see getNodePos); XHTML chapters have one before <html>.
            current = childrenFiltered(current, function (n) { return n.nodeType !== 10; })[idx];
        }
        return current;
    }
    
    function getNodeFromCoord(mark, ifrDoc) {
        const levels = mark.split(',')[0].split('>');
        let current = ifrDoc;
        let nodesEnd;
        for (let i = 0; i < levels.length - 1; i++) {
            const idx = parseInt(levels[i], 10);
            if (!current) break;
            const nodes = childrenFiltered(current, filterByClass);
            nodesEnd = current.childNodes;
            current = nodes[idx];
        }
        if (nodesEnd && nodesEnd.length > 1) {
            const nodes = childrenFiltered(current ? current.parentNode : null, filterByClass);
            if (nodesEnd.length > nodes.length) {
                let acc = 0;
                for (let i = 0; i < nodesEnd.length; i++) {
                    current = nodesEnd[i];
                    acc += getLengthNode(current);
                    if (acc > parseInt(levels[levels.length - 1], 10)) break;
                }
            }
        }
        return current;
    }
    
    function getLengthNode(node) {
        const nodes = node && node.childNodes ? node.childNodes : [];
        if (nodes.length > 0) {
            let count = 0;
            for (let i = 0; i < nodes.length; i++) count += getLengthNode(nodes[i]);
            return count;
        }
        return 0;
    }
    
    // --------------------------------------------------
    // Visible node helpers
    // --------------------------------------------------
    function listVisibleNonContainer(){
        // Equivalent to jQuery(':visible').not('body, html, div')
        const all = document.querySelectorAll('body *:not(div)');
        const arr = Array.prototype.slice.call(all);
        return arr.filter(isElementVisible);
    }
    
    // The first element starting on or after `page`; when none does (the page only holds the tail
    // of an earlier one), the last element starting before it, so the position stays near the page.
    function getFirstNodeVisibleHorizontal(page) {
        const arr = listVisibleNonContainer();
        let last = undefined;
        for (let i = 0; i < arr.length; i++) {
            const el = arr[i];
            if (!filterByClass(el)) continue;
            if (offsetOf(el).left >= page * window.innerWidth) return el;
            last = el;
        }
        return last || document.body;
    }

    function getFirstNodeVisibleVertical(page) {
        const arr = listVisibleNonContainer();
        let last = undefined;
        for (let i = 0; i < arr.length; i++) {
            const el = arr[i];
            if (!filterByClass(el)) continue;
            if (offsetOf(el).top >= page * window.innerHeight) return el;
            last = el;
        }
        return last || document.body;
    }
    
    function getCoordsFirstNodeOfPageHorizontal(currentPage) {
        return getCoordFromNode(getFirstNodeVisibleHorizontal(currentPage), 0);
    }
    function getCoordsFirstNodeOfPageVertical(currentPage) {
        return getCoordFromNode(getFirstNodeVisibleVertical(currentPage), 0);
    }
    
    function getCoordsFromSelection() {
        // Prefer the selection's text positions: when a selection crosses paragraphs WebKit can put
        // its ends on elements, and coords count characters inside text nodes.
        const range = normalizedSelectionRange();
        if (range) {
            try {
                return getCoordFromNode(range.startContainer, range.startOffset) + ',' + getCoordFromNode(range.endContainer, range.endOffset);
            } catch (err) { return String(err); }
        }
        const sel = window.getSelection();
        let anchorCoord = 0, focusCoord = 0;
        try {
            anchorCoord = getCoordFromNode(sel.anchorNode, sel.anchorOffset);
            focusCoord = getCoordFromNode(sel.focusNode, sel.focusOffset);
        } catch (err) { return String(err); }
        return isSelectionBackwards() ? (focusCoord + ',' + anchorCoord) : (anchorCoord + ',' + focusCoord);
    }
    
    function highlightSelection(mark_type) {
        try {
            const text = String(window.getSelection().toString());
            const coords = getCoordsFromSelection();
            return coords + '[QL_GAP]' + text;
        } catch (err) { return String(err); }
    }
    
    function highlightCoords(mark, mark_type, guid, text, color) {
        try {
            // Already drawn (pages of a chapter redraw each other's saves): keep it where it is.
            if (guid && highlightParts(guid).length) return 'drawn';
            const [iniCoords, endCoords] = mark.split(',');
            const iniOffset = iniCoords.split('>').pop();
            const endOffset = endCoords.split('>').pop();
            // A highlight across paragraphs starts in its first line and ends in its last one.
            const lines = String(text || '').split(/[\r\n]+/).map(function (l) { return l.trim(); }).filter(Boolean);
            const iniText = lines.length ? lines[0] : String(text || '');
            const endText = lines.length ? lines[lines.length - 1] : String(text || '');
            
            let tempIniNode = getNodeFromCoord(iniCoords, document);
            let iniNode = getNodeFromCoord(iniCoords, document);
            const iniFixNode = getNodeFromCoordFix(iniCoords, document);
            
            const coordsIniNode = getCoordFromNode(iniNode, 0);
            const coordsIniFixNode = getCoordFromNode(iniFixNode, 0);
            if (iniFixNode && (!iniNode || !getNodeText(iniNode).includes(iniText) || coordsIniNode > coordsIniFixNode)) iniNode = iniFixNode;
            
            let tempEndNode = getNodeFromCoord(endCoords, document);
            let endNode = getNodeFromCoord(endCoords, document);
            const endFixNode = getNodeFromCoordFix(endCoords, document);
            
            const coordsEndNode = getCoordFromNode(endNode, 0);
            const coordsEndFixNode = getCoordFromNode(endFixNode, 0);
            if (endFixNode && (!endNode || !getNodeText(endNode).includes(endText) || coordsEndNode > coordsEndFixNode)) endNode = endFixNode;
            
            if (!iniNode){ while (tempIniNode && !getNodeText(tempIniNode).includes(iniText)) tempIniNode = tempIniNode.nextSibling; }
            if (!endNode){ while (tempEndNode && !getNodeText(tempEndNode).includes(endText)) tempEndNode = tempEndNode.nextSibling; }
            
            iniNode = iniNode || tempIniNode;
            endNode = endNode || tempEndNode;
            
            displayRange(document, iniNode, parseInt(iniOffset,10), endNode, parseInt(endOffset,10), 1, mark_type, mark, guid, color);
        } catch (err) { return String(err); }
    }
    
    function isSelectionBackwards() {
        const sel = window.getSelection && window.getSelection();
        if (sel && !sel.isCollapsed) {
            const range = document.createRange();
            range.setStart(sel.anchorNode, sel.anchorOffset);
            range.setEnd(sel.focusNode, sel.focusOffset);
            const backwards = range.collapsed;
            range.detach && range.detach();
            return backwards;
        }
        return false;
    }
    
    function getPageFromCoords(mark) {
        let node = getNodeFromCoord(mark, document) || getNodeFromCoordFix(mark, document);
        if (!node) return 0;
        let leftOffset = offsetOf(node).left;
        if (leftOffset === 0 && node.parentNode) {
            if (!isElementVisible(node.parentNode)) return -1000;
            leftOffset = offsetOf(node.parentNode).left;
        }
        const page = parseInt((leftOffset / window.innerWidth), 10);
        if (NAV_DEBUG) console.log('[Nav] getPageFromCoords leftOffset=' + leftOffset + ' innerWidth=' + window.innerWidth + ' page=' + page);
        return page;
    }
    
    function getPageFromCoordsVertical(mark) {
        let node = getNodeFromCoord(mark, document) || getNodeFromCoordFix(mark, document);
        if (!node) return 0;
        let topOffset = offsetOf(node).top;
        if (topOffset === 0 && node.parentNode) {
            if (!isElementVisible(node.parentNode)) return -1000;
            topOffset = offsetOf(node.parentNode).top;
        }
        // Returns the 0-based page index that contains this element.
        // floor(topOffset / innerHeight) gives the page whose top edge is <= the element.
        const page = Math.floor(topOffset / window.innerHeight);
        if (NAV_DEBUG) console.log('[Nav] getPageFromCoordsVertical topOffset=' + topOffset + ' innerHeight=' + window.innerHeight + ' page=' + page);
        return page;
    }
    
    function displayRange(doc, anchorNode, anchorOffset, focusNode, focusOffset, id, cl, coords, guid, color) {
        if (!checkIfValid(anchorNode, anchorOffset, focusNode, focusOffset)) return false;
        const range = document.createRange();
        try {
            range.setStart(anchorNode, anchorOffset);
            range.setEnd(focusNode, focusOffset);
        } catch (_) { return false; }
        return wrapRange(range, isHighlightClassName(cl) ? cl : 'highlight_search', guid, color);
    }
    
    // --------------------------------------------------
    // Highlights as tagged spans
    // --------------------------------------------------
    // A highlight is one span per text node it covers, each tagged with its uuid (the first also has
    // it as its id). Wrapping text nodes, never elements, keeps paragraphs intact, so a highlight can
    // cross them, and coords stay valid because highlight spans are skipped when counting.
    const HIGHLIGHT_ATTR = 'data-bk-highlight';
    const NOTE_ATTR = 'data-bk-note';
    
    function highlightParts(uuid) {
        const parts = Array.from(document.querySelectorAll('[' + HIGHLIGHT_ATTR + '="' + CSS.escape(uuid) + '"]'));
        const byId = document.getElementById(uuid);
        if (byId && parts.indexOf(byId) < 0) parts.unshift(byId);
        return parts;
    }
    
    // Whitespace between block elements (source indentation), which isn't text the reader sees.
    function isFormattingWhitespace(node) {
        const value = node.nodeValue || '';
        return /^\s*$/.test(value) && /[\r\n]/.test(value);
    }
    
    function isInsideUserHighlight(node) {
        for (let el = node.parentNode; el && el.nodeType === 1; el = el.parentNode) {
            if (isHighlightElement(el) && el.className !== 'highlight_search') return true;
        }
        return false;
    }
    
    function textNodesInRange(range) {
        const root = range.commonAncestorContainer;
        if (root.nodeType === 3) return [root];
        const nodes = [];
        const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
            acceptNode: function (n) { return range.intersectsNode(n) ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_REJECT; }
        });
        let n;
        while ((n = walker.nextNode())) nodes.push(n);
        return nodes;
    }
    
    // Wraps the text in `range`. Refuses ranges that overlap another highlight: nested highlights
    // would break coords, which only skip one level of highlight. `color` (any CSS color) is the
    // --bk-hl variable Style.css draws the style with.
    function wrapRange(range, cls, uuid, color) {
        const nodes = textNodesInRange(range);
        if (nodes.some(isInsideUserHighlight)) return false;
        const pieces = [];
        nodes.forEach(function (node) {
            const start = node === range.startContainer ? range.startOffset : 0;
            const end = node === range.endContainer ? range.endOffset : node.nodeValue.length;
            if (end <= start || isFormattingWhitespace(node)) return;
            let piece = node;
            if (end < piece.nodeValue.length) piece.splitText(end);
            if (start > 0) piece = piece.splitText(start);
            pieces.push(piece);
        });
        pieces.forEach(function (piece, index) {
            const span = document.createElement('span');
            span.className = cls;
            if (color) span.style.setProperty('--bk-hl', color);
            if (uuid) {
                span.setAttribute(HIGHLIGHT_ATTR, uuid);
                if (index === 0) span.id = uuid;
            }
            piece.parentNode.insertBefore(span, piece);
            span.appendChild(piece);
        });
        return pieces.length > 0;
    }
    
    // The text position for a range boundary: element boundaries move to the first text after
    // (a start) or the last text before (an end).
    function textBoundary(container, offset, isEnd) {
        if (container.nodeType === 3) return [container, offset];
        const point = document.createRange();
        try { point.setStart(container, offset); } catch (_) { return null; }
        point.collapse(true);
        const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
        let n, found = null;
        while ((n = walker.nextNode())) {
            if (isFormattingWhitespace(n) || !n.nodeValue.length) continue;
            if (isEnd) {
                if (point.comparePoint(n, n.nodeValue.length) <= 0) found = [n, n.nodeValue.length];
                else break;
            } else if (point.comparePoint(n, 0) >= 0) {
                found = [n, 0];
                break;
            }
        }
        return found;
    }
    
    // The selection with both ends in text nodes, or null when nothing is selected.
    function normalizedSelectionRange() {
        const sel = window.getSelection && window.getSelection();
        if (!sel || !sel.rangeCount || sel.isCollapsed) return null;
        const range = sel.getRangeAt(0).cloneRange();
        const start = textBoundary(range.startContainer, range.startOffset, false);
        const end = textBoundary(range.endContainer, range.endOffset, true);
        if (!start || !end) return null;
        try {
            range.setStart(start[0], start[1]);
            range.setEnd(end[0], end[1]);
        } catch (_) { return null; }
        return range.collapsed ? null : range;
    }
    
    // A point as a character offset into all of the body's text, which unwrapping highlights
    // doesn't change (unlike node references).
    function textOffset(node, offset) {
        const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
        let total = 0, n;
        while ((n = walker.nextNode())) {
            if (n === node) return total + offset;
            total += n.nodeValue.length;
        }
        return total;
    }

    function pointAtTextOffset(target, isEnd) {
        const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
        let total = 0, n, last = null;
        while ((n = walker.nextNode())) {
            const length = n.nodeValue.length;
            // An end on a node boundary stays in the earlier node; a start moves into the later one.
            if (isEnd ? target <= total + length : target < total + length) return [n, target - total];
            total += length;
            last = n;
        }
        return last ? [last, last.nodeValue.length] : null;
    }

    // Merging (like Books): when the selection overlaps highlights, removes them and widens the
    // selection to cover them too, so the new highlight replaces them. Returns the removed uuids
    // as JSON ('[]' when there are none).
    function expandSelectionOverHighlights() {
        const range = normalizedSelectionRange();
        if (!range) return '[]';
        const uuids = [];
        textNodesInRange(range).forEach(function (node) {
            for (let el = node.parentNode; el && el.nodeType === 1; el = el.parentNode) {
                const uuid = el.getAttribute && el.getAttribute(HIGHLIGHT_ATTR);
                if (uuid) { if (uuids.indexOf(uuid) < 0) uuids.push(uuid); break; }
            }
        });
        if (!uuids.length) return '[]';
        let start = textOffset(range.startContainer, range.startOffset);
        let end = textOffset(range.endContainer, range.endOffset);
        uuids.forEach(function (uuid) {
            const parts = highlightParts(uuid);
            if (!parts.length) return;
            const first = parts[0], last = parts[parts.length - 1];
            start = Math.min(start, textOffset(first.firstChild || first, 0));
            const lastText = last.lastChild || last;
            end = Math.max(end, textOffset(lastText, (lastText.nodeValue || '').length));
        });
        uuids.forEach(removeHighlightById);
        const a = pointAtTextOffset(start, false), b = pointAtTextOffset(end, true);
        if (!a || !b) return JSON.stringify(uuids);
        const merged = document.createRange();
        merged.setStart(a[0], a[1]);
        merged.setEnd(b[0], b[1]);
        const selection = window.getSelection();
        selection.removeAllRanges();
        selection.addRange(merged);
        return JSON.stringify(uuids);
    }

    // Highlights the selection with `cls` and `color` as `uuid`. Returns the uuid, or null if it couldn't.
    function highlightSelectionInPlace(cls, uuid, color) {
        const range = normalizedSelectionRange();
        if (!range) return null;
        return wrapRange(range, cls, uuid, color) ? uuid : null;
    }
    
    function setHighlightStyleById(uuid, cls, color) {
        const parts = highlightParts(uuid);
        parts.forEach(function (el) {
            el.className = cls;
            if (color) el.style.setProperty('--bk-hl', color);
            else el.style.removeProperty('--bk-hl');
        });
        return parts.length ? uuid : null;
    }
    
    // Marks a highlight as having a note: Style.css draws a note icon after its last part.
    function setHighlightNoteById(uuid, hasNote) {
        const parts = highlightParts(uuid);
        parts.forEach(function (el, index) {
            if (hasNote && index === parts.length - 1) el.setAttribute(NOTE_ATTR, '');
            else el.removeAttribute(NOTE_ATTR);
        });
        layoutNoteMarkers();
        return parts.length ? uuid : null;
    }

    // Draws a note marker in the margin beside the last line of each passage with a note (Books
    // puts them in the margin). Markers live in a layer on <html>, outside <body>, positioned in
    // document coordinates; they're redrawn whenever notes or the layout change.
    const NOTE_MARKER_LAYER = 'bk-note-markers';
    const NOTE_MARKER_SIZE = 10;
    function layoutNoteMarkers() {
        const old = document.getElementById(NOTE_MARKER_LAYER);
        if (old) old.remove();
        const noted = document.querySelectorAll('[' + NOTE_ATTR + ']');
        if (!noted.length) return '0';
        const layer = document.createElement('div');
        layer.id = NOTE_MARKER_LAYER;
        layer.setAttribute('aria-hidden', 'true');
        layer.style.cssText = 'position:absolute; left:0; top:0; width:0; height:0;';
        document.documentElement.appendChild(layer);

        const W = window.innerWidth;
        const gap = 20, size = NOTE_MARKER_SIZE;
        const columnWidth = W / columnsPerPage();
        const fixed = window.bkFixedLayoutTransform;
        noted.forEach(function (el) {
            const rects = el.getClientRects();
            const r = rects[rects.length - 1];
            if (!r) return;
            let left, top;
            if (fixed) {
                // Fixed-layout pages have no margin: just after the passage, in page coordinates.
                left = (r.right - fixed.x) / fixed.scale + 2;
                top = (r.top - fixed.y) / fixed.scale;
            } else {
                const x = r.left + window.scrollX;
                left = window.bkPagedLayout
                    // The gap after the passage's column (the paged web view runs one gap past the text).
                    ? Math.floor(x / columnWidth) * columnWidth + columnWidth - gap + (gap - size) / 2
                    // Scrolling: the body's right margin.
                    : W - size;
                top = r.top + window.scrollY + (r.height - size) / 2;
            }
            const marker = document.createElement('div');
            marker.className = 'bk-note-marker';
            marker.setAttribute('data-bk-note-marker', el.getAttribute(HIGHLIGHT_ATTR) || '');
            marker.style.left = left + 'px';
            marker.style.top = top + 'px';
            layer.appendChild(marker);
        });
        return String(noted.length);
    }
    
    function removeHighlightById(uuid) {
        const parts = highlightParts(uuid);
        parts.forEach(function (el) {
            const parent = el.parentNode;
            if (!parent) return;
            while (el.firstChild) parent.insertBefore(el.firstChild, el);
            parent.removeChild(el);
            // Merge the text back into one node, as a freshly loaded chapter has it, so coords match.
            parent.normalize();
        });
        if (parts.length) layoutNoteMarkers();
        return parts.length ? uuid : null;
    }
    
    // Whether a highlight is drawn at the viewport point, so a tap there isn't also a page tap.
    function isHighlightAtPoint(x, y) {
        const el = document.elementFromPoint(x, y);
        return (el && el.closest && el.closest('[' + HIGHLIGHT_ATTR + ']')) ? 'true' : 'false';
    }
    
    // Whether a tap at the viewport point lands on a highlight or a link, which handle it themselves,
    // so it isn't also a page tap (controls, or turning the page).
    function isTappableAtPoint(x, y) {
        const el = document.elementFromPoint(x, y);
        if (!el || !el.closest) return 'false';
        return el.closest('[' + HIGHLIGHT_ATTR + '], .bk-note-marker, a[href], img, image') ? 'true' : 'false';
    }
    
    // --------------------------------------------------
    // Links and footnotes
    // --------------------------------------------------
    // Taps on links are posted to the app (`linkTapped`) instead of navigating the web view:
    //   { kind: 'footnote', text, rect }  a note in this chapter, shown in a popover;
    //   { kind: 'noteref', url, rect }     a note in another file, which the app reads;
    //   { kind: 'link', url }              anywhere else: another place in the book, or the web.
    const NOTE_TYPES = /(^|\s)(footnote|endnote|rearnote|note)(\s|$)/;
    const NOTE_ROLES = /(^|\s)doc-(footnote|endnote)(\s|$)/;
    
    function epubType(el) {
        return (el.getAttributeNS && el.getAttributeNS('http://www.idpf.org/2007/ops', 'type'))
            || el.getAttribute('epub:type') || '';
    }
    
    function isNoteRef(a) {
        return /(^|\s)noteref(\s|$)/.test(epubType(a)) || /(^|\s)doc-noteref(\s|$)/.test(a.getAttribute('role') || '');
    }
    
    // The note element itself, or the note it is inside (a footnote's <p> inside its <aside>).
    function noteContainer(el) {
        for (let cur = el; cur && cur.nodeType === 1 && cur !== document.body; cur = cur.parentElement) {
            if (NOTE_TYPES.test(epubType(cur)) || NOTE_ROLES.test(cur.getAttribute('role') || '')) return cur;
        }
        return null;
    }
    
    // A note's text, without its back link ("↩") and with paragraphs kept apart.
    function noteText(el) {
        const clone = el.cloneNode(true);
        clone.querySelectorAll('a').forEach(function (a) {
            if (/(^|\s)backlink(\s|$)/.test(epubType(a)) || /doc-backlink/.test(a.getAttribute('role') || '')) a.remove();
        });
        const blocks = clone.querySelectorAll('p, li, div');
        const parts = blocks.length
            ? Array.from(blocks).filter(function (b) { return !b.querySelector('p, li, div'); }).map(function (b) { return b.textContent; })
            : [clone.textContent];
        return parts.map(function (t) { return t.replace(/\s+/g, ' ').trim(); }).filter(Boolean).join('\n\n');
    }
    
    function rectString(el) {
        const r = el.getBoundingClientRect();
        return '{{' + r.left + ',' + r.top + '}, {' + r.width + ',' + r.height + '}}';
    }
    
    // What tapping link `a` does (see above), or null to let the web view handle it.
    function linkAction(a) {
        const href = a.getAttribute('href');
        if (!href || /^javascript:/i.test(href)) return null;
        let url;
        try { url = new URL(href, window.bkChapterURL || document.baseURI); } catch (_) { return null; }
        const chapter = window.bkChapterURL ? new URL(window.bkChapterURL) : null;
        const sameChapter = href.charAt(0) === '#'
            || (chapter && url.protocol === 'file:' && url.pathname === chapter.pathname);
        const id = url.hash ? decodeURIComponent(url.hash.slice(1)) : '';
        if (sameChapter && id) {
            const target = document.getElementById(id);
            const note = target ? (noteContainer(target) || (isNoteRef(a) ? target : null)) : null;
            if (note) {
                const text = noteText(note);
                if (text) return { kind: 'footnote', text: text, rect: rectString(a) };
            }
        } else if (isNoteRef(a) && url.protocol === 'file:') {
            return { kind: 'noteref', url: url.href, rect: rectString(a) };
        }
        return { kind: 'link', url: url.href };
    }
    
    // A tapped picture (not inside a link): { kind: 'image', url, alt, rect }, opened full screen.
    function imageAction(target) {
        if (!target || !target.closest) return null;
        const img = target.closest('img, image');
        if (!img) return null;
        let src = '';
        if (img.tagName.toLowerCase() === 'img') {
            src = img.currentSrc || img.src;
        } else {
            src = img.getAttribute('href') || img.getAttributeNS('http://www.w3.org/1999/xlink', 'href') || '';
        }
        if (!src) return null;
        let url;
        try { url = new URL(src, window.bkChapterURL || document.baseURI); } catch (_) { return null; }
        const svg = img.closest('svg');
        const alt = img.getAttribute('alt') || img.getAttribute('aria-label') || (svg && svg.getAttribute('aria-label')) || '';
        return { kind: 'image', url: url.href, alt: alt, rect: rectString(img) };
    }

    // Tapping a highlight part or note marker (see installLinkBridge): the app shows the highlight's menu.
    function callHighlightURL(el) {
        const id = el ? (el.getAttribute(HIGHLIGHT_ATTR) || el.getAttribute('data-bk-note-marker') || el.id) : null;
        const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.highlightTapped;
        if (id && handler) handler.postMessage({ uuid: id, rect: rectString(el) });
    }

    function installLinkBridge() {
        if (window.__bk_link_listener) return;
        window.__bk_link_listener = function (event) {
            const a = event.target && event.target.closest ? event.target.closest('a[href]') : null;
            // Book scripts are removed (see BKChapterHTMLBuilder); javascript: links would run one.
            if (a && /^\s*javascript:/i.test(a.getAttribute('href'))) {
                event.preventDefault();
                event.stopPropagation();
                return;
            }
            const action = a ? linkAction(a) : imageAction(event.target);
            const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.linkTapped;
            if (action && handler) {
                event.preventDefault();
                event.stopPropagation();
                handler.postMessage(action);
                return;
            }
            // Here rather than inline onclick attributes: the page's script policy blocks those.
            const mark = event.target && event.target.closest
                ? event.target.closest('[' + HIGHLIGHT_ATTR + '], [data-bk-note-marker]') : null;
            if (mark) callHighlightURL(mark);
        };
        document.addEventListener('click', window.__bk_link_listener, true);
    }
    if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', installLinkBridge, { once: true });
    else installLinkBridge();
    
    function checkIfValid(anchorNode, anchorOffset, focusNode, focusOffset) {
        const invalid = (n)=> n && isHighlightElement(n.parentNode);
        return !(invalid(anchorNode) || invalid(focusNode));
    }
    
    function rectsForSelection() {
        const allSelections = window.getSelection();
        const result = [];
        for (let i = 0; i < allSelections.rangeCount; i++) {
            const aRange = allSelections.getRangeAt(i);
            const rects = aRange.getClientRects();
            for (let j = 0; j < rects.length; j++) result.push(rects[j]);
        }
        return JSON.stringify(result);
    }
    
    function clearTextSelection() {
        const sel = window.getSelection && window.getSelection();
        if (!sel) return;
        if (sel.empty) sel.empty();
        else if (sel.removeAllRanges) sel.removeAllRanges();
        else if (document.selection) document.selection.empty();
    }
    
    // --------------------------------------------------
    // Selection bridge (same API, minor cleanups)
    // --------------------------------------------------
    (function(){
        const HANDLER = 'selectionChanged';
        function installSelectionBridge() {
            if (window.__bk_selection_listener) document.removeEventListener('selectionchange', window.__bk_selection_listener, true);
            let lastKey = '';
            let lastSentAt = 0;
            let to = null;
            const buildKey = (sel)=> sel && sel.rangeCount ? sel.toString() : '';
            function notify(){
                try{
                    const sel = window.getSelection();
                    const text = sel ? sel.toString() : '';
                    const now = Date.now();
                    if (!text){
                        const key = '';
                        if (lastKey !== key || (now - lastSentAt) > 250){
                            if (window.webkit?.messageHandlers?.[HANDLER]) window.webkit.messageHandlers[HANDLER].postMessage({ text: '' });
                            lastKey = key; lastSentAt = now;
                        }
                        return;
                    }
                    const key = buildKey(sel);
                    if (key === lastKey && (now - lastSentAt) < 250) return;
                    if (window.webkit?.messageHandlers?.[HANDLER]) window.webkit.messageHandlers[HANDLER].postMessage({ text });
                    lastKey = key; lastSentAt = now;
                } catch (_) {}
            }
            function debounced(){ if (to) clearTimeout(to); to = setTimeout(notify, 120); }
            document.addEventListener('selectionchange', debounced, true);
            window.__bk_selection_listener = debounced;
        }
        if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', installSelectionBridge, { once: true });
        else installSelectionBridge();
        window.EpubUtil = window.EpubUtil || {};
        window.EpubUtil.installSelectionBridge = installSelectionBridge;
    })();
    
    // --------------------------------------------------
    // Public API (preserve legacy globals)
    // --------------------------------------------------
    const API = {
        applyHorizontalPagination,
        applyFixedLayout,
        columnsPerPage,
        scrollToLastHorizontalPage,
        scrollToFirstHorizontalPage,
        getHorizontalPageCount,
        getColumnCount,
        getPageFromCoordsHorizontal,
        scrollToHorizontalPage,
        pinHorizontalScroll,
        scrollToVerticalPage,
        waitForLayout,
        highlightSearchOccurrence,
        searchOccurrencePages,
        callHighlightURL,
        coordsToCFI,
        setCFISource,
        coordsToSourceCFI,
        sourceCFIToCoords,
        cfiToCoords,
        getVisibleLineRects,
        getPageForElementId,
        scrollToCoordsHorizontal,
        scrollToCoordsVertical,
        applyVerticalPagination,
        scrollToLastVerticalPage,
        getCoordFromNode,
        getOffset,
        getNodePos,
        zeroFilling,
        getNodeFromCoordFix,
        getNodeFromCoord,
        getLengthNode,
        filterByClass,
        getFirstNodeVisibleHorizontal,
        getFirstNodeVisibleVertical,
        getCoordsFirstNodeOfPageHorizontal,
        getCoordsFirstNodeOfPageVertical,
        getCoordsFromSelection,
        highlightSelection,
        highlightCoords,
        isSelectionBackwards,
        getPageFromCoords,
        getPageFromCoordsVertical,
        displayRange,
        checkIfValid,
        scrollToFirstPage,
        rectsForSelection,
        clearTextSelection,
        normalizedSelectionRange,
        wrapRange,
        highlightSelectionInPlace,
        expandSelectionOverHighlights,
        setHighlightStyleById,
        setHighlightNoteById,
        layoutNoteMarkers,
        removeHighlightById,
        isHighlightAtPoint,
        isTappableAtPoint,
        linkAction,
        imageAction,
        noteText
    };
    
    window.EpubUtil = window.EpubUtil || {};
    window.EpubUtil.core = API;
    Object.keys(API).forEach(k => { window[k] = API[k]; });
})();
