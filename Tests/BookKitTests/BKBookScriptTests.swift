//
//  BKBookScriptTests.swift
//  BookKit
//
//  A book's own scripts never run in the reader, and a book page never navigates the reader away.
//

import Foundation
import Testing
import WebKit
import BookKitCore
@testable import BookKitRendering

extension WebKitBackedTests {

@MainActor
@Suite("Book scripts")
struct BKBookScriptTests {

    private final class MessageRecorder: NSObject, WKScriptMessageHandler {
        var bodies: [Any] = []
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            bodies.append(message.body)
        }
    }

    /// A chapter file with `body`, loaded as the reader loads it.
    private func load(body: String, head: String = "", config: WKWebViewConfiguration = WKWebViewConfiguration())
        async throws -> WKWebView {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let chapter = folder.appendingPathComponent("c.xhtml")
        try """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>T</title>\(head)</head><body>\(body)</body></html>
        """.write(to: chapter, atomically: true, encoding: .utf8)
        let html = BKChapterHTMLBuilder.html(pathtofile: chapter.path, userPreferences: BKUserPreferencesMock(),
                                             appearance: BKReaderAppearance(theme: .original, isDark: false))
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 480), configuration: config)
        let loader = BKPageLoader()
        webView.navigationDelegate = loader
        #expect(await loader.load(html, baseURL: folder, in: webView))
        objc_setAssociatedObject(webView, "loader", loader, .OBJC_ASSOCIATION_RETAIN)
        return webView
    }

    @Test func bookScriptsThatGetPastTheStripperDontRun() async throws {
        let webView = try await load(body: """
        <p>Text</p>
        <img src="x" ONERROR="window.bkPwned=1"/>
        <svg/onload="window.bkPwned=2"></svg>
        <scr<script></script>ipt>window.bkPwned=3</scr<script></script>ipt>
        <iframe srcdoc="&lt;script&gt;parent.bkPwned=4&lt;/script&gt;"></iframe>
        """)
        try await Task.sleep(nanoseconds: 500_000_000)
        #expect(try await webView.evaluateJavaScript("typeof window.bkPwned") as? String == "undefined")
        // The kit's own scripts still run.
        #expect(try await webView.evaluateJavaScript("typeof applyHorizontalPagination") as? String == "function")
        #expect(try await webView.evaluateJavaScript("typeof window.bkChapterURL") as? String == "string")
    }

    private final class SchemeRecorder: NSObject, WKURLSchemeHandler {
        var requests: [URL] = []
        func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
            if let url = task.request.url { requests.append(url) }
            task.didFailWithError(URLError(.cancelled))
        }
        func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
    }

    @Test func aMetaRefreshDoesntLeaveTheChapter() async throws {
        let recorder = SchemeRecorder()
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(recorder, forURLScheme: "bk-test")
        let remote = try await load(body: "<p>Text</p>",
                                    head: "<meta http-equiv='refresh' content='0;url=https://example.com/'/>")
        // A local stand-in for a remote site, so the check doesn't depend on the network.
        let local = try await load(body: "<p>Text</p>",
                                   head: "<meta http-equiv='refresh' content='0;url=bk-test://site/'/>", config: config)
        try await Task.sleep(nanoseconds: 1_000_000_000)
        #expect(recorder.requests.isEmpty)
        #expect(local.url?.isFileURL == true)
        #expect(remote.url?.isFileURL == true)
    }

    @Test func tappingAHighlightStillReachesTheApp() async throws {
        let recorder = MessageRecorder()
        let config = WKWebViewConfiguration()
        config.userContentController.add(recorder, name: "highlightTapped")
        let webView = try await load(body: "<p id='p'>Hello world</p>", config: config)
        _ = try await webView.evaluateJavaScript("""
        (function () {
            const r = document.createRange(); r.selectNodeContents(document.getElementById('p'));
            wrapRange(r, 'highlight-highlight', 'u-1', '#FFEB6B');
            document.querySelector('[data-bk-highlight]').click();
            return 'ok';
        })()
        """)
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect((recorder.bodies.first as? [String: Any])?["uuid"] as? String == "u-1")
    }
}

}
