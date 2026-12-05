//
//  BKZipArchiveTests.swift
//  BookKit
//

import Foundation
import Testing
import BookKitCore

@Suite("BKZipArchive inflate")
struct BKZipInflateTests {

    /// Raw DEFLATE of "hello world".
    private let helloWorld = Data([203, 72, 205, 201, 201, 87, 40, 207, 47, 202, 73, 1, 0])

    @Test func inflateChecksTheDeclaredSize() throws {
        #expect(try BKZipArchive.inflate(helloWorld, expectedSize: 11) == Data("hello world".utf8))
        // More output than declared is corrupt, not silently cut short.
        #expect(throws: (any Error).self) { try BKZipArchive.inflate(helloWorld, expectedSize: 5) }
        // A size no DEFLATE stream this small can produce is rejected before allocating it.
        #expect(throws: (any Error).self) { try BKZipArchive.inflate(helloWorld, expectedSize: Int(UInt32.max)) }
    }
}
