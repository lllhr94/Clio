import CoreText
import Prose
@testable import Clio
import UIKit
import XCTest

@MainActor
final class ChatFrozenProseTests: XCTestCase {
    func testTailUpdatesKeepFrozenTokenAndSealingPreservesRichText() throws {
        let builder = ChatProseBuilder()
        let style = ChatListStyle.current(traits: UITraitCollection(userInterfaceStyle: .light))
        let base = "段一 `内联`\n\n段二 *斜体*\n\n活动尾段"
        let frozen = try XCTUnwrap(firstProse(builder, base, style: style))
        let tailGrew = try XCTUnwrap(firstProse(builder, base + "延长", style: style))
        XCTAssertGreaterThan(frozen.frozenPrefixLength, 0)
        XCTAssertEqual(frozen.renderToken, tailGrew.renderToken)

        let advanced = base + "延长\n\n新的尾段"
        let expanded = try XCTUnwrap(firstProse(builder, advanced, style: style))
        let freshlyBuilt = try XCTUnwrap(firstProse(ChatProseBuilder(), advanced, style: style))
        XCTAssertNotEqual(frozen.renderToken, expanded.renderToken)
        XCTAssertGreaterThan(expanded.frozenPrefixLength, frozen.frozenPrefixLength)
        XCTAssertTrue(expanded.attributed.isEqual(to: freshlyBuilt.attributed))
        XCTAssertEqual(expanded.decorations, freshlyBuilt.decorations)
    }

    func testEqualByteCountReplacementInvalidatesSealedPrefix() throws {
        let builder = ChatProseBuilder()
        let style = ChatListStyle.current(traits: UITraitCollection(userInterfaceStyle: .light))
        let original = "旧文\n\n第二段\n\n尾段"
        let replacement = "新文\n\n第二段\n\n尾段"
        XCTAssertEqual(original.utf8.count, replacement.utf8.count)
        let old = try XCTUnwrap(firstProse(builder, original, style: style))
        let new = try XCTUnwrap(firstProse(builder, replacement, style: style))
        XCTAssertTrue(new.attributed.string.hasPrefix("新文"))
        XCTAssertNotEqual(old.renderToken, new.renderToken)
    }

    func testReusableTileBoundaryRequiresMatchingTextStyleAndGeometry() {
        let line = ChatFrozenTilePrefix.Line(range: NSRange(location: 0, length: 1),
                                              origin: CGPoint(x: 0, y: 120), ascent: 15, descent: 4, inkTop: 104)
        let prior = prefix("A", lines: [line], boundary: 750)
        let next = ChatFrozenTilePrefix.Line(range: NSRange(location: 1, length: 1),
                                              origin: CGPoint(x: 0, y: 730), ascent: 15, descent: 4, inkTop: 709)
        XCTAssertEqual(prefix("AB", lines: [line, next], boundary: 900).reusableBottom(comparedWith: prior, padding: 12), 697)
        XCTAssertEqual(prefix("XB", lines: [line, next], boundary: 900).reusableBottom(comparedWith: prior, padding: 12), 0)
        XCTAssertEqual(prefix("AB", lines: [line, next], boundary: 900, style: "dark").reusableBottom(comparedWith: prior, padding: 12), 0)
        XCTAssertEqual(prefix("AB", lines: [next], boundary: 900).reusableBottom(comparedWith: prior, padding: 12), 0)
    }

    func testOversizedSealedPrefixYieldsUnifiedRevealWhileTailRemainsEligible() {
        let cap = ChatRevealPolicy.maxTailAttributedLength
        XCTAssertTrue(ChatRevealPolicy.shouldUseUnifiedReveal(
            fade: true, reduceMotion: false, hasActiveSelection: false,
            sliceLengths: [cap, 400]
        ))
        XCTAssertFalse(ChatRevealPolicy.shouldUseUnifiedReveal(
            fade: true, reduceMotion: false, hasActiveSelection: false,
            sliceLengths: [cap + 1, 400]
        ))
        XCTAssertFalse(ChatRevealPolicy.shouldUseUnifiedReveal(
            fade: true, reduceMotion: false, hasActiveSelection: false,
            sliceLengths: [cap, cap, cap, 1]
        ))
        XCTAssertTrue(ChatRevealPolicy.isEligible(fade: true, reduceMotion: false, attributedLength: 400))
    }

    func testLiveOversizedSealedPrefixStaysOnTilesWithoutMountingTextView() {
        let style = ChatListStyle.current(traits: UITraitCollection(userInterfaceStyle: .light))
        let longText = String(repeating: "长回复正文", count: 2_000)
        let rendered = ChatRenderedProse(
            attributed: NSAttributedString(string: longText),
            decorations: .empty,
            topInset: 0,
            bottomInset: 2,
            renderToken: 42,
            hasLinks: false,
            liveTailIndex: nil,
            spacingAfter: nil,
            frozenPrefixLength: longText.utf16.count - 50
        )
        let view = ChatRichTextView(frame: CGRect(x: 0, y: 0, width: 320, height: 600))
        view.apply(
            ownerID: "streaming-long#rt0",
            rendered: rendered,
            style: style,
            isLive: true,
            isLiveTail: false,
            externalRevealControlled: false
        )
        XCTAssertFalse(view.subviews.contains { $0 is UITextView })
    }

    func testBookParagraphIndentMatchesAcrossChatRenderersAndKeepsCopyText() throws {
        let text = "「正文」从这里开始，接下来这一长行用来检验屏幕换行。\n有意换行后贴着左边读。"
        let chatStyle = ChatListStyle.current(traits: UITraitCollection(userInterfaceStyle: .light), indentParagraphs: true)
        let proseStyle = ProseStyle.current(dark: false, indentParagraphs: true)
        let settled = try XCTUnwrap(ChatProseBuilder().buildAssistantSlices(text, style: chatStyle, isStreaming: false)
            .compactMap { slice -> ChatRenderedProse? in
                if case .richText(let rendered) = slice { return rendered }
                return nil
            }.first)
        let fallback = ProseWords.make(.paragraph(text), style: proseStyle, first: true)
        XCTAssertEqual(settled.attributed.string, text)
        XCTAssertEqual(fallback.string, text)

        for (attributed, size) in [
            (settled.attributed, chatStyle.metrics.bodyBox.effectivePointSize),
            (fallback, proseStyle.bodyBox.effectivePointSize),
        ] {
            let first = try paragraphStyle(attributed, at: 0)
            let second = try paragraphStyle(attributed, at: (text as NSString).range(of: "有意").location)
            XCTAssertEqual(first.firstLineHeadIndent, 2 * size)
            XCTAssertEqual(first.headIndent, 0)
            XCTAssertEqual(second.firstLineHeadIndent, 0)
            XCTAssertEqual(second.headIndent, 0)

            let frame = CTFramesetterCreateFrame(
                CTFramesetterCreateWithAttributedString(attributed as CFAttributedString),
                CFRange(location: 0, length: 0),
                CGPath(rect: CGRect(x: 0, y: 0, width: 240, height: 1_000), transform: nil), nil
            )
            let count = CFArrayGetCount(CTFrameGetLines(frame))
            XCTAssertGreaterThanOrEqual(count, 3)
            var origins = Array(repeating: CGPoint.zero, count: count)
            CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
            if origins.count >= 2 {
                XCTAssertEqual(origins[0].x, 2 * size, accuracy: 1)
                XCTAssertEqual(origins[1].x, 0, accuracy: 1)
            }
        }
    }

    func testBookStyleIndentsMixedLanguageAndKeepsStructuralBlocksAligned() throws {
        let standard = ProseStyle.current(dark: false, indentParagraphs: false)
        let book = ProseStyle.current(dark: false, indentParagraphs: true)
        XCTAssertNotEqual(standard.formatKey, book.formatKey)
        for sentence in ["这是第一段。", "Clio 可以处理中英混排。"] {
            let plainText = ProseWords.make(.paragraph(sentence), style: standard, first: true)
            let bookText = ProseWords.make(.paragraph(sentence), style: book, first: true)
            XCTAssertEqual(try paragraphStyle(plainText, at: 0).firstLineHeadIndent, 0)
            XCTAssertEqual(try paragraphStyle(bookText, at: 0).firstLineHeadIndent, 2 * book.bodyBox.effectivePointSize)
        }

        for (block, quoted) in [
            (Prose.Block.heading(level: 2, text: "这是标题"), false),
            (Prose.Block.paragraph("这是引用。"), true),
        ] {
            let text = ProseWords.make(block, style: book, first: true, quoted: quoted)
            let paragraph = try paragraphStyle(text, at: 0)
            XCTAssertEqual(paragraph.firstLineHeadIndent, paragraph.headIndent)
        }
    }

    func testSwitchingReadingLayoutInvalidatesStreamingStyle() throws {
        let traits = UITraitCollection(userInterfaceStyle: .light)
        let standard = ChatListStyle.current(traits: traits, indentParagraphs: false)
        let book = ChatListStyle.current(traits: traits, indentParagraphs: true)
        XCTAssertNotEqual(standard.layoutStyleKey, book.layoutStyleKey)
        let message = "Clio 正在回复。\n\n第二段刚开始"
        let builder = ChatProseBuilder()
        let plain = try XCTUnwrap(firstProse(builder, message, style: standard))
        let indented = try XCTUnwrap(firstProse(builder, message, style: book))
        XCTAssertEqual(plain.attributed.string, indented.attributed.string)
        XCTAssertEqual(try paragraphStyle(plain.attributed, at: 0).firstLineHeadIndent, 0)
        XCTAssertEqual(try paragraphStyle(indented.attributed, at: 0).firstLineHeadIndent, 2 * book.metrics.bodyBox.effectivePointSize)
    }

    func testParagraphLayoutRecognizesPresetsAndPreservesCustomCombinations() {
        for layout in Pref.ParagraphLayout.allCases {
            XCTAssertTrue(Pref.paragraphGapStops.contains(layout.gap))
            XCTAssertEqual(Pref.ParagraphLayout.matching(gap: layout.gap, indents: layout.indents), layout)
        }
        XCTAssertEqual(Pref.ParagraphLayout.matching(gap: Pref.defaultParagraphGap, indents: false), .standard)
        XCTAssertNil(Pref.ParagraphLayout.matching(gap: 20, indents: false))
        XCTAssertNil(Pref.ParagraphLayout.matching(gap: Pref.defaultParagraphGap, indents: true))
        XCTAssertEqual(Pref.ReadingPreset.editorial.paragraphLayout, .book)
    }

    private func paragraphStyle(_ text: NSAttributedString, at offset: Int) throws -> NSParagraphStyle {
        try XCTUnwrap(text.attribute(.paragraphStyle, at: offset, effectiveRange: nil) as? NSParagraphStyle)
    }

    private func prefix(_ text: String, lines: [ChatFrozenTilePrefix.Line], boundary: CGFloat,
                        style: String = "light") -> ChatFrozenTilePrefix {
        ChatFrozenTilePrefix(text: NSAttributedString(string: text), decorations: .empty,
                             lines: lines, boundaryY: boundary, styleKey: style, width: 300, scale: 3)
    }

    private func firstProse(_ builder: ChatProseBuilder, _ text: String, style: ChatListStyle) -> ChatRenderedProse? {
        for slice in builder.buildAssistantSlices(text, style: style, isStreaming: true, streamKey: "streaming-test") {
            if case .richText(let prose) = slice { return prose }
        }
        return nil
    }
}
