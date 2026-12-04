import AppKit
import XCTest
@testable import Susurro

final class RichTextBridgeTests: XCTestCase {

    // MARK: - HTML → Markdown

    func testSlackBulletListConvertsToMarkdownPreservingAccentsAndStructure() {
        let html = """
        <div class="p-rich_text_section">Quedan dos cabos:</div>
        <ul class="p-rich_text_list p-rich_text_list__bullet">
          <li>Revisar el código <code>ADDB REVR</code> en producción</li>
          <li>Confirmar si <strong>Clearstream</strong> avisa antes</li>
        </ul>
        """

        let md = RichTextBridge.htmlToMarkdown(html)
        XCTAssertEqual(md, """
        Quedan dos cabos:

        - Revisar el código `ADDB REVR` en producción
        - Confirmar si **Clearstream** avisa antes
        """)
    }

    func testNestedListsSupportBothStandardNestingAndSlackIndentAttribute() {
        let slackNested = """
        <ul>
          <li data-stringify-indent="0">Padre</li>
          <li data-stringify-indent="1">Hijo con <em>énfasis</em></li>
        </ul>
        """
        XCTAssertEqual(RichTextBridge.htmlToMarkdown(slackNested), """
        - Padre
          - Hijo con *énfasis*
        """)

        let standardNested = """
        <ol>
          <li>Primero
            <ul>
              <li>Detalle A</li>
              <li>Detalle B</li>
            </ul>
          </li>
          <li>Segundo</li>
        </ol>
        """
        XCTAssertEqual(RichTextBridge.htmlToMarkdown(standardNested), """
        1. Primero
          - Detalle A
          - Detalle B
        2. Segundo
        """)
    }

    func testInlineFormattingAndLinksConvertCleanly() {
        let html = """
        <p>Usa <b>negrita</b>, <i>cursiva</i>, <s>tachado</s>, <code>foo_bar</code> y <a href="https://example.com">este enlace</a>.</p>
        """
        XCTAssertEqual(
            RichTextBridge.htmlToMarkdown(html),
            "Usa **negrita**, *cursiva*, ~~tachado~~, `foo_bar` y [este enlace](https://example.com)."
        )
    }

    func testNonSemanticHTMLReturnsNilSoPlainTextIsPreservedUntouched() {
        let styledSpansOnly = """
        <div style="font-family: Menlo">
          <span style="color: #569cd6">let</span> <span style="color: #9cdcfe">x</span> = 42
        </div>
        """
        XCTAssertNil(RichTextBridge.htmlToMarkdown(styledSpansOnly))
    }

    // MARK: - Markdown → HTML

    func testMarkdownBulletListWithInlineCodeConvertsToSemanticHTML() {
        let markdown = """
        Quedan dos cabos:

        - Revisar `ADDB REVR` y `foo * bar`
        - Confirmar **Clearstream** en [la guía](https://example.com)
        """

        let html = RichTextBridge.markdownToHTML(markdown)
        XCTAssertEqual(
            html,
            "<p>Quedan dos cabos:</p><ul><li>Revisar <code>ADDB REVR</code> y <code>foo * bar</code></li><li>Confirmar <strong>Clearstream</strong> en <a href=\"https://example.com\">la guía</a></li></ul>"
        )
    }

    func testMarkdownNestedListsAndCodeFenceConvertToHTML() {
        let markdown = """
        1. Paso uno
          - Subpaso `a < b & c`
        2. Paso dos

        ```
        let x = a < b
        ```
        """

        let html = RichTextBridge.markdownToHTML(markdown)
        XCTAssertEqual(
            html,
            "<ol><li>Paso uno<ul><li>Subpaso <code>a &lt; b &amp; c</code></li></ul></li><li>Paso dos</li></ol><pre><code>let x = a &lt; b</code></pre>"
        )
    }

    // MARK: - Clipboard integration

    @MainActor
    func testClipboardCaptureConvertsSemanticHTMLToRichTextSelection() async {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.local.susurro.richtext.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("before", forType: .string)

        let result = await SelectionReader.captureViaClipboard(
            on: pasteboard,
            maxCharacters: nil,
            timeout: 0.1,
            pollInterval: 0.005
        ) {
            let item = NSPasteboardItem()
            item.setString("Item uno\nItem dos", forType: .string)
            item.setString("<ul><li>Item uno</li><li>Item dos</li></ul>", forType: .html)
            pasteboard.clearContents()
            pasteboard.writeObjects([item])
        }

        XCTAssertEqual(
            result,
            .selected(CommandSelection(text: "- Item uno\n- Item dos", format: .html))
        )
        XCTAssertEqual(pasteboard.string(forType: .string), "before")
    }

    @MainActor
    func testClipboardCaptureFallsBackToPlainTextWhenHTMLHasNoSemanticTags() async {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.local.susurro.plainhtml.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("before", forType: .string)

        let result = await SelectionReader.captureViaClipboard(
            on: pasteboard,
            maxCharacters: nil,
            timeout: 0.1,
            pollInterval: 0.005
        ) {
            let item = NSPasteboardItem()
            item.setString("    let x = 1", forType: .string)
            item.setString("<div style=\"color:red\"><span>    let x = 1</span></div>", forType: .html)
            pasteboard.clearContents()
            pasteboard.writeObjects([item])
        }

        XCTAssertEqual(
            result,
            .selected(CommandSelection(text: "    let x = 1", format: .plainText))
        )
        XCTAssertEqual(pasteboard.string(forType: .string), "before")
    }

    @MainActor
    func testBorrowedPasteWritesBothHTMLAndPlainTextThenRestoresClipboard() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.local.susurro.htmlpaste.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("user copy", forType: .string)

        var seenPlain: String?
        var seenHTML: String?
        pasteboard.borrow(toPaste: "- Uno `ABC`", html: "<ul><li>Uno <code>ABC</code></li></ul>") {
            seenPlain = pasteboard.string(forType: .string)
            seenHTML = pasteboard.string(forType: .html)
        }

        XCTAssertEqual(seenPlain, "- Uno `ABC`")
        XCTAssertEqual(seenHTML, "<ul><li>Uno <code>ABC</code></li></ul>")

        let restored = expectation(description: "clipboard restored")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            XCTAssertEqual(pasteboard.string(forType: .string), "user copy")
            XCTAssertNil(pasteboard.string(forType: .html))
            restored.fulfill()
        }
        wait(for: [restored], timeout: 1.0)
    }

    // MARK: - Slack Quill Delta & Chromium Pickle

    func testChromiumWebCustomDataRoundTripsEntriesCleanly() throws {
        let entries = [
            ("public.utf8-plain-text", "Hola mundo"),
            (RichTextBridge.slackTextyKey, #"{"ops":[{"insert":"Hola"},{"attributes":{"indent":1,"list":"bullet"},"insert":"\n"}]}"#),
        ]
        let encoded = RichTextBridge.encodeWebCustomData(entries)
        let decoded = try XCTUnwrap(RichTextBridge.decodeWebCustomData(encoded))
        XCTAssertEqual(decoded["public.utf8-plain-text"], "Hola mundo")
        XCTAssertEqual(decoded[RichTextBridge.slackTextyKey], entries[1].1)
    }

    func testRealSlackTextyNestedBulletsRoundTripWithInlineCode() throws {
        let slackDelta = """
        {"ops":[{"insert":"For a non-income event, real-time MT564."},{"attributes":{"indent":1,"list":"bullet"},"insert":"\\n"},{"insert":"Does it carry :23G:ADDB with :22F::ADDB//REVR?"},{"attributes":{"indent":1,"list":"bullet"},"insert":"\\n"}]}
        """

        let markdown = try XCTUnwrap(RichTextBridge.quillDeltaToMarkdown(slackDelta))
        XCTAssertEqual(markdown, """
          - For a non-income event, real-time MT564.
          - Does it carry :23G:ADDB with :22F::ADDB//REVR?
        """)

        let transformed = """
          - For a non-income event, real-time `MT564`.
          - Does it carry `:23G:ADDB` with `:22F::ADDB//REVR`?
        """
        let outputDelta = RichTextBridge.markdownToQuillDelta(transformed)
        let backToMarkdown = try XCTUnwrap(RichTextBridge.quillDeltaToMarkdown(outputDelta))
        XCTAssertEqual(backToMarkdown, transformed)

        // Verify exact Quill attributes (indent: 1, list: bullet, code: true).
        let jsonObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(outputDelta.utf8)) as? [String: Any])
        let ops = try XCTUnwrap(jsonObj["ops"] as? [[String: Any]])
        XCTAssertTrue(ops.contains { ($0["insert"] as? String) == ":23G:ADDB" && (($0["attributes"] as? [String: Any])?["code"] as? Bool) == true })
        XCTAssertTrue(ops.contains { ($0["insert"] as? String) == "\n" && (($0["attributes"] as? [String: Any])?["indent"] as? Int) == 1 && (($0["attributes"] as? [String: Any])?["list"] as? String) == "bullet" })
    }

    @MainActor
    func testClipboardCaptureReadsSlackTextyFromChromiumWebCustomData() async {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.local.susurro.slack.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("before", forType: .string)

        let slackDelta = #"{"ops":[{"insert":"Item A"},{"attributes":{"indent":1,"list":"bullet"},"insert":"\n"},{"insert":"Item B"},{"attributes":{"indent":1,"list":"bullet"},"insert":"\n"}]}"#
        let pickle = RichTextBridge.encodeWebCustomData([
            ("public.utf8-plain-text", "Item A\nItem B"),
            (RichTextBridge.slackTextyKey, slackDelta),
        ])

        let result = await SelectionReader.captureViaClipboard(
            on: pasteboard,
            maxCharacters: nil,
            timeout: 0.1,
            pollInterval: 0.005
        ) {
            let item = NSPasteboardItem()
            item.setString("Item A\nItem B", forType: .string)
            item.setData(pickle, forType: RichTextBridge.webCustomDataType)
            pasteboard.clearContents()
            pasteboard.writeObjects([item])
        }

        XCTAssertEqual(
            result,
            .selected(CommandSelection(text: "  - Item A\n  - Item B", format: .slackQuill))
        )
        XCTAssertEqual(pasteboard.string(forType: .string), "before")
    }

    func testNormalizeCommandOutputStripsEchoedSelectedTextWrapperTags() {
        let wrapped = "<selected_text>\n  - Uno `ABC`\n  - Dos\n</selected_text>"
        XCTAssertEqual(DictationPipeline.normalizeCommandOutput(wrapped), "  - Uno `ABC`\n  - Dos")
    }
}
