//
//  BKEpubBook.swift
//  BookKit
//
//  Created by Josep Cerdá Penadés on 15/10/25.
//

import Foundation
import CryptoKit

extension String {
    func sha256() -> String {
        SHA256.hash(data: Data(utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

public struct BKEpubBook: Sendable {
    public let packagePath: String
    public let metadata: BKOPFMetadata
    public let manifest: [BKManifestItem]
    public let spine: [BKSpineItem]
    public let toc: [BKTocNode]
    public let resourcesRoot: URL
    /// The CFI step of `<spine>` in the package document (see `BKOPFPackage.spineStep`).
    public let spineStep: Int

    public init(packagePath: String,
                metadata: BKOPFMetadata,
                manifest: [BKManifestItem],
                spine: [BKSpineItem],
                toc: [BKTocNode],
                resourcesRoot: URL,
                spineStep: Int = 6) {
        self.packagePath = packagePath
        self.metadata = metadata
        self.manifest = manifest
        self.spine = spine
        self.toc = toc
        self.resourcesRoot = resourcesRoot
        self.spineStep = spineStep
    }
}

// MARK: - Helpers to resolve absolute URLs for chapters and resources.

extension BKEpubBook {

    // MARK: Identifiers

    public var uniqueIdentifier: String {
        // 1. Look for an explicit UUID in the identifiers (string-based)
        if let uuid = metadata.identifiers.first(where: {
            let lower = $0.lowercased()
            return lower.hasPrefix("urn:uuid:") || isUUID(lower)
        }) {
            return normalizeUUID(uuid)
        }

        // 2. Any available identifier
        if let identifier = metadata.identifiers.first, !identifier.isEmpty {
            return identifier
        }

        // 3. Deterministic fallback (last resort)
        return fallbackIdentifier
    }

    private var fallbackIdentifier: String {
        let base = [
            metadata.title ?? "",
            metadata.creators.joined(separator: ","),
            spine.map { $0.idref }.joined()
        ].joined(separator: "|")

        return base.sha256()
    }

    private func isUUID(_ value: String) -> Bool {
        let cleaned = value.replacingOccurrences(of: "urn:uuid:", with: "")
        return UUID(uuidString: cleaned) != nil
    }

    private func normalizeUUID(_ value: String) -> String {
        if value.lowercased().hasPrefix("urn:uuid:") {
            return String(value.dropFirst("urn:uuid:".count))
        }
        return value
    }

    // MARK: Paths

    /// Directory that contains the OPF (base directory for all manifest hrefs).
    /// Example: .../UnzippedBook/OEBPS/
    public var opfDirectoryURL: URL {
        resourcesRoot
            .appendingPathComponent(packagePath)
            .deletingLastPathComponent()
            .standardizedFileURL
    }

    /// Returns the absolute file URL for a manifest `href` (relative to the OPF directory).
    /// Hrefs are URL-encoded (`My%20Ch.xhtml`); the file on disk has the decoded name.
    public func resourceURL(forHref href: String) -> URL {
        opfDirectoryURL
            .appendingPathComponent(href.removingPercentEncoding ?? href)
            .standardizedFileURL
    }

    // MARK: Chapters

    /// Returns the absolute URL for a chapter by spine index.
    public func chapterURL(forSpineIndex index: Int) -> URL? {
        guard index >= 0 && index < spine.count else { return nil }
        let idref = spine[index].idref
        guard let item = manifest.first(where: { $0.id == idref }) else { return nil }
        return resourceURL(forHref: item.href)
    }

    /// Whether a chapter is fixed layout (one designed page, like a comic or picture book page):
    /// its itemref says so, or else the book does.
    public func isFixedLayout(spineIndex: Int) -> Bool {
        guard spine.indices.contains(spineIndex) else { return false }
        let properties = (spine[spineIndex].properties ?? "").split(separator: " ")
        if properties.contains("rendition:layout-pre-paginated") { return true }
        if properties.contains("rendition:layout-reflowable") { return false }
        return metadata.renditionLayout?.lowercased() == "pre-paginated"
    }

    /// The spine index of the chapter at `url` (a file URL; any `#fragment` is ignored).
    public func spineIndex(forChapterURL url: URL) -> Int? {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.fragment = nil
        let target = (components?.url ?? url).standardizedFileURL.path
        return spine.indices.first { chapterURL(forSpineIndex: $0)?.standardizedFileURL.path == target }
    }

    /// Returns the absolute URL for a chapter by manifest `idref`.
    public func chapterURL(forIdRef idref: String) -> URL? {
        guard let item = manifest.first(where: { $0.id == idref }) else { return nil }
        return resourceURL(forHref: item.href)
    }

    // MARK: TOC ↔ Spine correlation

    /// Finds the TOC node that corresponds to a given spine `idref`: the node whose `href` (without
    /// fragment) best matches the manifest href (see `hrefMatchRank`), else one that contains the `idref`.
    public func tocNode(forSpineIdRef idref: String) -> BKTocNode? {
        tocNodeResolver()(idref)
    }

    /// `tocNode(forSpineIdRef:)` for many chapters: prepares the table of contents once.
    public func tocNodeResolver() -> (String) -> BKTocNode? {
        let hrefs = Dictionary(manifest.map { ($0.id, $0.href) }, uniquingKeysWith: { first, _ in first })
        let nodes = flattened(toc).compactMap { node -> (node: BKTocNode, href: String, last: String)? in
            guard let href = node.href, !href.isEmpty else { return nil }
            let lower = dropFragment(href).lowercased()
            return (node, lower, lastPathComponent(lower))
        }
        // Ranks 0–2 all need the same last path component, so only a file with none falls back to every node.
        let byLast = Dictionary(grouping: nodes, by: \.last)
        return { idref in
            guard let href = hrefs[idref] else { return nil }
            let targetLower = dropFragment(href).lowercased()
            let targetLast = lastPathComponent(targetLower)
            let best = (byLast[targetLast] ?? nodes).compactMap { item in
                hrefMatchRank(item.href, targetLower, lastA: item.last, lastB: targetLast).map { (rank: $0, node: item.node) }
            }.min { $0.rank < $1.rank }
            return best?.node ?? nodes.first { $0.href.contains(idref.lowercased()) }?.node
        }
    }

    /// Returns a human-friendly chapter title for a `spine idref`, if available from the TOC.
    public func chapterTitle(forSpineIdRef idref: String) -> String? {
        return tocNode(forSpineIdRef: idref)?.label
    }

    /// Returns a human-friendly chapter title for a `spine` index.
    public func chapterTitle(forSpineIndex index: Int) -> String? {
        guard index >= 0 && index < spine.count else { return nil }
        return chapterTitle(forSpineIdRef: spine[index].idref)
    }

    /// Resolves a TOC `href` (may include a fragment) to a `spine` index, if possible.
    public func spineIndex(forTOCHref href: String?) -> Int? {
        spineIndexResolver()(href)
    }

    /// `spineIndex(forTOCHref:)` for many hrefs: prepares each spine item once and remembers each file's answer,
    /// so a long table of contents resolves in one pass instead of TOC entries × spine × manifest.
    public func spineIndexResolver() -> (String?) -> Int? {
        let hrefs = Dictionary(manifest.map { ($0.id, $0.href) }, uniquingKeysWith: { first, _ in first })
        let candidates = spine.indices.compactMap { index -> (index: Int, href: String, last: String, idref: String)? in
            guard let itemHref = hrefs[spine[index].idref] else { return nil }
            let href = dropFragment(itemHref).lowercased()
            return (index, href, lastPathComponent(href), spine[index].idref.lowercased())
        }
        // Ranks 0–2 all need the same last path component, so only a file with none falls back to every item.
        let byLast = Dictionary(grouping: candidates, by: \.last)
        var known: [String: Int?] = [:]
        return { href in
            guard let href, !href.isEmpty else { return nil }
            let targetLower = dropFragment(href).lowercased()
            if let answer = known[targetLower] { return answer }
            let targetLast = lastPathComponent(targetLower)

            let best = (byLast[targetLast] ?? candidates).compactMap { item in
                hrefMatchRank(targetLower, item.href, lastA: targetLast, lastB: item.last).map { (rank: $0, index: item.index) }
            }.min { $0.rank < $1.rank }
            // Fallback: `idref` occurrence within the target href
            let answer = best?.index ?? candidates.first { targetLower.contains($0.idref) }?.index
            known[targetLower] = answer
            return answer
        }
    }

    // MARK: Metadata

    public var bookTitle: String {
        metadata.title ?? ""
    }

    // MARK: - Private helpers

    /// The TOC tree in depth-first order.
    private func flattened(_ nodes: [BKTocNode]) -> [BKTocNode] {
        nodes.flatMap { [$0] + flattened($0.children) }
    }

    /// How well two lowercased, fragment-free hrefs name the same file (lower is better), or nil:
    /// 0 equal, 1 one is a path suffix of the other at a "/", 2 same last path component,
    /// 3 one contains the other (so "11.xhtml" only matches "1.xhtml" when nothing better does).
    private func hrefMatchRank(_ a: String, _ b: String, lastA: String? = nil, lastB: String? = nil) -> Int? {
        guard !a.isEmpty, !b.isEmpty else { return nil }
        if a == b { return 0 }
        if a.hasSuffix("/" + b) || b.hasSuffix("/" + a) { return 1 }
        let lastA = lastA ?? lastPathComponent(a), lastB = lastB ?? lastPathComponent(b)
        if lastA == lastB { return 2 }
        if a.contains(b) || b.contains(a) || lastA.contains(lastB) || lastB.contains(lastA) { return 3 }
        return nil
    }

    /// Returns `href` without a trailing `#fragment`.
    private func dropFragment(_ href: String) -> String {
        if let idx = href.firstIndex(of: "#") {
            return String(href[..<idx])
        }
        return href
    }

    /// Returns the last path component of an `href`-like string.
    private func lastPathComponent(_ href: String) -> String {
        // URL parsing only matters for escapes and queries, and is slow enough to matter over a long contents.
        if !href.contains("%"), !href.contains("?") {
            return href.split(separator: "/").last.map(String.init) ?? href
        }
        if let comp = URL(string: href)?.lastPathComponent, !comp.isEmpty {
            return comp
        }
        return href.split(separator: "/").last.map(String.init) ?? href
    }
}

// MARK: - Mocks

public extension BKEpubBook {
    static let mock: BKEpubBook = BKEpubBook(
        packagePath: "",
        metadata: .mock,
        manifest: [.mock],
        spine: [.mock],
        toc: [.mock],
        resourcesRoot: URL(
            string: "https://"
        )!
    )
}
