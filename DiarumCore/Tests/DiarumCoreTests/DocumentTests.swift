import XCTest
@testable import DiarumCore

final class DocumentTests: XCTestCase {
    /// HTML as the web editor writes it must come back byte for byte.
    func testWebEditorHTMLRoundTrips() {
        let samples = [
            "<p>Hello <strong>bold <em>both</em></strong> &amp; &lt;tag&gt;</p><p></p>",
            "<h1>标题</h1><h2>Two</h2><h3>Three</h3>",
            "<p>line<br>break</p><hr><p>after</p>",
            "<ul><li><p>one</p><ul><li><p>nested</p></li></ul></li><li><p>two</p></li></ul><p>x</p>",
            "<ol><li><p>one</p></li><li><p>two</p><ul><li><p>mixed</p></li></ul></li></ol>",
            "<ul data-type=\"taskList\"><li data-checked=\"true\" data-type=\"taskItem\"><label><input type=\"checkbox\" checked=\"checked\"><span></span></label><div><p>done</p></div></li><li data-checked=\"false\" data-type=\"taskItem\"><label><input type=\"checkbox\"><span></span></label><div><p>todo</p></div></li></ul>",
            "<blockquote><p>a</p><p>b</p></blockquote>",
            "<pre><code class=\"language-swift\">let a = 1\n\nlet b = \"&lt;\"</code></pre>",
            "<p><a target=\"_blank\" rel=\"noopener noreferrer nofollow\" href=\"https://a.b/?x=1&amp;y=2\">link</a></p>",
            "<p><mark data-color=\"#ff0\" style=\"background-color: #ff0; color: inherit\">hi</mark><mark>plain</mark></p>",
            "<img src=\"/api/v1/files/media/r1/a.jpg\" alt=\"a\" data-live-video=\"/api/v1/files/media/r1/a.live.mp4\" data-live-mode=\"once\">",
            "<video src=\"/v.mp4\" controls=\"\" preload=\"metadata\" playsinline=\"\" poster=\"/v.poster.jpg\"></video>",
            // Not modelled: kept verbatim.
            "<table><tr><td>1</td></tr></table>",
            "<p style=\"text-align: center\">styled</p>",
            "<ol start=\"3\"><li><p>three</p></li></ol>",
            "<ul><li><p>a</p><p>second paragraph</p></li></ul>",
            "<!-- DIARUM:MEMOS:BEGIN id=1 --><p>memo</p><!-- DIARUM:MEMOS:END id=1 -->",
            "<ul><li><p>a</p></li></ul><ul><li><p>separate</p></li></ul>",
            "<p>a <span style=\"color: red\">red</span></p>",
        ]
        for html in samples { XCTAssertEqual(DiaryDocument(html: html).html, html) }
    }

    func testStructure() {
        let document = DiaryDocument(html: "<ul><li><p>one</p><ol><li><p>in</p></li></ol></li></ul><p>x<img src=\"a.png\">y</p><p><img src=\"b.png\"></p>")
        XCTAssertEqual(document.blocks.map(\.kind), [
            .bullet(level: 0), .ordered(level: 1), .paragraph,
            .media(.image(src: "a.png")), .paragraph, .media(.image(src: "b.png")),
        ])
        XCTAssertEqual(document.media.map(\.src), ["a.png", "b.png"])
        XCTAssertEqual(DiaryDocument(html: "loose <b>text</b>\n<p>p</p>").html, "<p>loose <strong>text</strong> </p><p>p</p>")
        XCTAssertEqual(DiaryDocument(html: "<table><tr><td>cell<img src=\"t.png\"></td></tr></table>").media.map(\.src), ["t.png"])
    }

    func testMalformedInputDoesNotLoseText() {
        for (html, text) in [("<p>a <b>b", "a b"), ("a < b & c", "a < b & c"), ("<p>x</b></p></div>y", "x\ny"), ("<", "<"), ("<p>1<p>2", "1\n2")] {
            XCTAssertEqual(DiaryDocument(html: html).plainText, text)
        }
        XCTAssertEqual(HTML.unescape("&#20320;&#x597D;&hellip;&unknown;&"), "你好…&unknown;&")
    }

    func testBlank() {
        for html in ["", "<p></p>", "<p>&nbsp;</p><hr><p><br></p>", "<!-- c -->"] {
            XCTAssertTrue(DiaryDocument(html: html).isBlank, html)
        }
        XCTAssertFalse(DiaryDocument(html: "<img src=\"a\">").isBlank)
        XCTAssertFalse(EntryContent(html: "<p></p>", mood: "😊").isBlank)
    }

    func testWordCount() {
        XCTAssertEqual(DiaryDocument.wordCount("今天 天气 good, isn't it? 2026"), 8)
    }

    // MARK: Merging

    private func merge(_ base: String, _ local: String, _ remote: String) -> String {
        Merge.merge(base: EntryContent(html: base), local: EntryContent(html: local), remote: EntryContent(html: remote)).html
    }

    func testMergeCombinesSeparateEdits() {
        XCTAssertEqual(merge("<p>a</p><p>b</p><p>c</p>", "<p>A</p><p>b</p><p>c</p>", "<p>a</p><p>b</p><p>c</p><p>d</p>"),
                       "<p>A</p><p>b</p><p>c</p><p>d</p>")
        XCTAssertEqual(merge("<p>a</p><p>b</p>", "<p>b</p>", "<p>a</p><p>b</p><p>c</p>"), "<p>b</p><p>c</p>")
        // One checked box does not duplicate the list.
        let list = { (items: [Bool]) in DiaryDocument(blocks: items.enumerated().map { Block(.task(level: 0, checked: $1), text: "t\($0)") }).html }
        XCTAssertEqual(merge(list([false, false, false]) + "<p>x</p>", list([false, false, false]) + "<p>y</p>", list([true, false, false]) + "<p>x</p>"),
                       list([true, false, false]) + "<p>y</p>")
    }

    func testMergeKeepsBothSidesOfAConflict() {
        XCTAssertEqual(merge("<p>a</p>", "<p>mine</p>", "<p>theirs</p>"), "<p>mine</p><p>theirs</p>")
        XCTAssertEqual(merge("", "<p>same</p><p>mine</p>", "<p>same</p><p>theirs</p>"), "<p>same</p><p>mine</p><p>theirs</p>")
        // Typing on from the same start is not a conflict.
        XCTAssertEqual(merge("<p>a</p>", "<p>ab</p>", "<p>abc</p>"), "<p>abc</p>")
        // An edit wins over a deletion of the same paragraph.
        XCTAssertEqual(merge("<p>a</p><p>b</p>", "<p>b</p>", "<p>a!</p><p>b</p>"), "<p>a!</p><p>b</p>")
    }

    func testMergeMoodAndWeather() {
        let merged = Merge.merge(base: EntryContent(html: "<p>a</p>", mood: "1", weather: "1"),
                                 local: EntryContent(html: "<p>a</p>", mood: "2", weather: "1"),
                                 remote: EntryContent(html: "<p>a</p>", mood: "3", weather: "3"))
        XCTAssertEqual(merged, EntryContent(html: "<p>a</p>", mood: "2", weather: "3"))
    }

    /// Nothing either side wrote may disappear, whatever the edits were.
    func testMergeNeverLosesAddedText() {
        var generator = SeededGenerator(state: 7)
        for round in 0..<300 {
            let base = (0..<Int.random(in: 0...6, using: &generator)).map { "b\($0)" }
            func edit(_ tag: String) -> [String] {
                var lines = base
                for n in 0..<Int.random(in: 1...3, using: &generator) {
                    let new = "\(tag)\(round)-\(n)"
                    if lines.isEmpty || Bool.random(using: &generator) {
                        lines.insert(new, at: Int.random(in: 0...lines.count, using: &generator))
                    } else {
                        lines[Int.random(in: 0..<lines.count, using: &generator)] = new
                    }
                }
                return lines
            }
            let html = { (lines: [String]) in lines.map { "<p>\($0)</p>" }.joined() }
            let local = edit("l"), remote = edit("r")
            let merged = DiaryDocument(html: merge(html(base), html(local), html(remote))).plainText.split(separator: "\n").map(String.init)
            for line in Set(local + remote).subtracting(base) {
                XCTAssertEqual(merged.filter { $0 == line }.count, 1, "\(line) in \(merged)")
            }
        }
    }
}

struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state ^ (state >> 33)
    }
}
