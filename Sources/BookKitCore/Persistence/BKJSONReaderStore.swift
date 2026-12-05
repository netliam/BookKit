//
//  BKJSONReaderStore.swift
//  BookKit
//
//  Created by Liam Smith-Gales on 11/11/26.
//

import Foundation

/// Ready-made persistence for highlights, notes, bookmarks and the reading position.
///
/// Each book is stored as one JSON file in `directory`. Records are loaded lazily the first time a
/// book is accessed and kept in memory afterwards; every change rewrites that book's file atomically.
/// Use it with `BKStoreReaderDelegate` (BookKitRendering), or implement
/// `BKHighlightStoreProtocol` / `BKReaderCoordsProtocol` yourself for custom storage.
@MainActor
public final class BKJSONReaderStore: BKHighlightStoreProtocol, BKReadingPositionStoreProtocol {

    private struct BookRecord: Codable {
        var highlights: [BKHighlight] = []
        var position: BKReadingPosition?
    }

    public let directory: URL
    /// The most recent read or write failure, if any. The store protocols don't throw, so failures land here.
    public private(set) var lastError: Error?

    /// Keyed by file name, so a book reached by its id or by its (hashed) file name shares one entry.
    private var records: [String: BookRecord] = [:]
    private let fileManager = FileManager.default

    /// - Parameter directory: Folder for the JSON files. Created on first write if needed.
    public init(directory: URL) {
        self.directory = directory
    }

    /// Stores files in `Application Support/BookKit`.
    public convenience init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.init(directory: base.appendingPathComponent("DCEpubReaderKit", isDirectory: true))
    }

    // MARK: - BKHighlightStoreProtocol

    public func save(_ highlight: BKHighlight) async {
        var record = record(for: highlight.bookId)
        if let index = record.highlights.firstIndex(where: { $0.uuid == highlight.uuid }) {
            record.highlights[index] = highlight
        } else {
            record.highlights.append(highlight)
        }
        store(record, for: highlight.bookId)
    }

    public func highlights(bookId: String) async -> [BKHighlight] {
        record(for: bookId).highlights
    }

    public func highlights(bookId: String, chapterId: String) async -> [BKHighlight] {
        // Before 0.4.8 chapters with encoded file names ("My%20Ch.xhtml") were saved under the encoded id.
        record(for: bookId).highlights.filter { $0.chapterId == chapterId || $0.chapterId.removingPercentEncoding == chapterId }
    }

    public func delete(uuid: String) async {
        // The protocol doesn't pass the book, so look in loaded books first, then the rest on disk.
        for name in Array(records.keys) + unloadedFileNames() {
            var record = record(named: name)
            guard let index = record.highlights.firstIndex(where: { $0.uuid == uuid }) else { continue }
            record.highlights.remove(at: index)
            store(record, named: name)
            return
        }
    }

    // MARK: - BKReadingPositionStoreProtocol

    public func save(position: BKReadingPosition) async {
        var record = record(for: position.bookId)
        record.position = position
        store(record, for: position.bookId)
    }

    public func position(bookId: String) async -> BKReadingPosition? {
        record(for: bookId).position
    }

    // MARK: - Maintenance

    /// Deletes everything stored for a book, e.g. when it is removed from the library.
    public func removeAll(bookId: String) {
        records[fileName(for: bookId)] = nil
        do {
            let url = fileURL(named: fileName(for: bookId))
            if fileManager.fileExists(atPath: url.path) {
                try fileManager.removeItem(at: url)
            }
        } catch {
            lastError = error
        }
    }

    // MARK: - File handling

    private func record(for bookId: String) -> BookRecord {
        record(named: fileName(for: bookId))
    }

    private func record(named name: String) -> BookRecord {
        if let cached = records[name] {
            return cached
        }
        let url = fileURL(named: name)
        var record = BookRecord()
        if fileManager.fileExists(atPath: url.path) {
            do {
                record = try JSONDecoder().decode(BookRecord.self, from: Data(contentsOf: url))
            } catch {
                lastError = error
                // Keep the unreadable file (not *.json, so it isn't listed as a book) instead of overwriting it.
                let millis = Int(Date().timeIntervalSince1970 * 1000)
                let aside = url.deletingLastPathComponent().appendingPathComponent("\(url.lastPathComponent).corrupt-\(millis)")
                do {
                    try fileManager.moveItem(at: url, to: aside)
                } catch {
                    lastError = error
                }
            }
        }
        records[name] = record
        return record
    }

    private func store(_ record: BookRecord, for bookId: String) {
        store(record, named: fileName(for: bookId))
    }

    private func store(_ record: BookRecord, named name: String) {
        records[name] = record
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(record)
            try data.write(to: fileURL(named: name), options: .atomic)
        } catch {
            lastError = error
        }
    }

    private func fileURL(named name: String) -> URL {
        directory.appendingPathComponent(name).appendingPathExtension("json")
    }

    /// Percent-encodes the id so any identifier (URNs, ISBNs, paths) maps to a unique, valid file name.
    /// Ids that would encode past file-name limits (255 bytes) are hashed instead.
    private func fileName(for bookId: String) -> String {
        let encoded = bookId.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? bookId
        return encoded.utf8.count <= 200 ? encoded : "sha256-" + bookId.sha256()
    }

    private func unloadedFileNames() -> [String] {
        let files = (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension == "json" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .filter { records[$0] == nil }
    }
}
