import AgentKit
import Prose
import SwiftUI
import UIKit

/// Export formats supported for a full conversation or a multi-selected subset of messages.
enum ChatExportFormat: String, CaseIterable, Sendable {
    case markdown
    case pdf
    case longImage

    var fileExtension: String {
        switch self {
        case .markdown: return "md"
        case .pdf: return "pdf"
        case .longImage: return "png"
        }
    }
}

/// Self-contained renderer exporting Clio conversations to Markdown, multi-page PDF, or long Retina PNG.
/// Preserves Clio's paper-ink palette, typography, code blocks, semantic tables, attached photos,
/// Layer 1 native SwiftUI/Charts visuals, and Layer 2 offline Mermaid/SVG/HTML canvas snapshots.
enum ChatExportEngine {
    struct MessageItem: Sendable {
        let isUser: Bool
        let speaker: String
        let time: String
        let text: String
        let tools: [String]
        let photoRefs: [String]
    }

    private enum VisualBlock {
        case heading(level: Int, text: String)
        case paragraph(String)
        case code(language: String?, code: String)
        case quote(String)
        case table(headers: [String], rows: [[String]])
        case image(UIImage)
        case rule
    }

    private struct PreparedMessage {
        let isUser: Bool
        let speaker: String
        let time: String
        let tools: [String]
        let photos: [UIImage]
        let blocks: [VisualBlock]
    }

    private struct Palette {
        let paper: UIColor
        let card: UIColor
        let bubble: UIColor
        let ink: UIColor
        let inkSoft: UIColor
        let inkFaint: UIColor
        let rule: UIColor
        let accent: UIColor
        let positive: UIColor
        let negative: UIColor
        let warn: UIColor
        let isDark: Bool

        @MainActor
        static func resolve(dark: Bool) -> Palette {
            let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
            func pick(_ color: Color) -> UIColor {
                UIColor(color).resolvedColor(with: traits)
            }
            return Palette(
                paper: pick(Ink.paper),
                card: pick(Ink.paperRaised),
                bubble: pick(Ink.bubble),
                ink: pick(Ink.ink),
                inkSoft: pick(Ink.inkSoft),
                inkFaint: pick(Ink.inkFaint),
                rule: pick(Ink.rule),
                accent: pick(Ink.accent),
                positive: pick(Ink.stop),
                negative: pick(Ink.ok),
                warn: pick(Ink.warn),
                isDark: dark
            )
        }
    }

    static func sanitizeFileName(_ title: String) -> String {
        let cleaned = title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "对话" : String(cleaned.prefix(64))
    }

    static func exportMarkdown(title: String, items: [MessageItem]) -> URL? {
        let safe = sanitizeFileName(title)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let url = folder.appendingPathComponent("\(safe).md")
        var out = "# \(title)\n\n"
        for item in items {
            if item.isUser {
                guard !item.text.isEmpty else { continue }
                out += "## \(item.speaker) · \(item.time)\n\n\(item.text)\n\n"
            } else {
                if !item.text.isEmpty {
                    out += "## \(item.speaker) · \(item.time)\n\n\(item.text)\n\n"
                }
                for tool in item.tools {
                    out += "> 做了：\(tool)\n\n"
                }
            }
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try out.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
    }

    @MainActor
    static func exportPDF(title: String, items: [MessageItem]) async -> URL? {
        guard !items.isEmpty else { return nil }
        let pageWidth: CGFloat = 595
        let pageHeight: CGFloat = 842
        let marginX: CGFloat = 44
        let marginTop: CGFloat = 46
        let marginBottom: CGFloat = 46
        let contentWidth = pageWidth - marginX * 2
        let palette = Palette.resolve(dark: false)

        let prepared = await prepareMessages(items, renderWidth: contentWidth, palette: palette)
        let safe = sanitizeFileName(title)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let url = folder.appendingPathComponent("\(safe).pdf")

        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let format = UIGraphicsPDFRendererFormat()
            format.documentInfo = [
                kCGPDFContextCreator as String: "Clio",
                kCGPDFContextTitle as String: title
            ]
            let renderer = UIGraphicsPDFRenderer(
                bounds: CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight),
                format: format
            )

            let bodyFace = Pref.face
            let codePref = Pref.code
            let dateText = formattedNow()

            try renderer.writePDF(to: url) { ctx in
                var pageNumber = 0
                var y: CGFloat = marginTop

                func beginNewPage() {
                    ctx.beginPage()
                    pageNumber += 1
                    palette.paper.setFill()
                    ctx.cgContext.fill(CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight))
                    y = marginTop
                    drawFooter(pageNumber: pageNumber, pageWidth: pageWidth, pageHeight: pageHeight, marginX: marginX, palette: palette)
                }

                func ensureSpace(_ needed: CGFloat) {
                    let limit = pageHeight - marginBottom
                    if y + needed > limit && y > marginTop + 12 {
                        beginNewPage()
                    }
                }

                beginNewPage()
                y = drawDocumentHeader(
                    title: title,
                    subtitle: "Clio 导出的对话 · \(dateText)",
                    originX: marginX,
                    originY: y,
                    width: contentWidth,
                    palette: palette,
                    face: bodyFace
                )

                for (msgIdx, msg) in prepared.enumerated() {
                    if msgIdx > 0 { y += 10 }
                    let metaHeight: CGFloat = 18
                    ensureSpace(metaHeight + 48)
                    drawMessageMeta(
                        speaker: msg.speaker,
                        time: msg.time,
                        isUser: msg.isUser,
                        originX: marginX,
                        originY: y,
                        width: contentWidth,
                        palette: palette
                    )
                    y += metaHeight + 6

                    if !msg.photos.isEmpty {
                        let thumbHeight: CGFloat = 84
                        ensureSpace(thumbHeight + 8)
                        drawPhotoStrip(
                            msg.photos,
                            isUser: msg.isUser,
                            originX: marginX,
                            originY: y,
                            width: contentWidth,
                            thumbSize: thumbHeight
                        )
                        y += thumbHeight + 8
                    }

                    if msg.isUser {
                        let combined = msg.blocks.compactMap(plainText(of:)).joined(separator: "\n\n")
                        if !combined.isEmpty {
                            let attr = bodyAttributed(combined, size: 13.5, face: bodyFace, color: palette.ink)
                            let maxBubbleW = contentWidth * 0.84
                            let textSize = measureAttributed(attr, width: maxBubbleW - 24)
                            let bubbleW = min(maxBubbleW, max(72, ceil(textSize.width) + 24))
                            let bubbleH = ceil(textSize.height) + 18
                            ensureSpace(bubbleH + 8)
                            let rect = CGRect(x: marginX + contentWidth - bubbleW, y: y, width: bubbleW, height: bubbleH)
                            let path = UIBezierPath(roundedRect: rect, cornerRadius: 14)
                            palette.bubble.setFill()
                            path.fill()
                            palette.rule.setStroke()
                            path.lineWidth = 0.6
                            path.stroke()
                            attr.draw(in: CGRect(x: rect.minX + 12, y: rect.minY + 9, width: bubbleW - 24, height: ceil(textSize.height) + 4))
                            y += bubbleH + 8
                        }
                    } else {
                        for block in msg.blocks {
                            let h = measureBlock(block, width: contentWidth, face: bodyFace, codePref: codePref, palette: palette)
                            let maxBlockH = pageHeight - marginTop - marginBottom - 12
                            if case .image = block {
                                let drawH = min(h, maxBlockH)
                                ensureSpace(drawH + 8)
                                drawBlock(block, in: CGRect(x: marginX, y: y, width: contentWidth, height: drawH), face: bodyFace, codePref: codePref, palette: palette)
                                y += drawH + 10
                            } else {
                                ensureSpace(min(h, maxBlockH) + 6)
                                drawBlock(block, in: CGRect(x: marginX, y: y, width: contentWidth, height: h), face: bodyFace, codePref: codePref, palette: palette)
                                y += h + 8
                            }
                        }
                        if !msg.tools.isEmpty {
                            let summary = "步骤：" + msg.tools.joined(separator: " → ")
                            let attr = bodyAttributed(summary, size: 11, face: bodyFace, color: palette.inkFaint)
                            let h = ceil(measureAttributed(attr, width: contentWidth).height)
                            ensureSpace(h + 6)
                            attr.draw(in: CGRect(x: marginX, y: y, width: contentWidth, height: h + 2))
                            y += h + 6
                        }
                    }
                }
            }
            return url
        } catch {
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
    }

    @MainActor
    static func exportLongImage(title: String, items: [MessageItem]) async -> URL? {
        guard !items.isEmpty else { return nil }
        let dark = UITraitCollection.current.userInterfaceStyle == .dark
        let palette = Palette.resolve(dark: dark)
        let canvasWidth: CGFloat = 390
        let padX: CGFloat = 22
        let contentWidth = canvasWidth - padX * 2
        let bodyFace = Pref.face
        let codePref = Pref.code
        let prepared = await prepareMessages(items, renderWidth: contentWidth, palette: palette)

        let headerH: CGFloat = 76
        let footerH: CGFloat = 46
        let maxCanvasHeight: CGFloat = 14_000

        var totalH: CGFloat = 26 + headerH
        var truncated = false
        var drawnCount = 0

        for (idx, msg) in prepared.enumerated() {
            let est = estimateMessageHeight(msg, width: contentWidth, face: bodyFace, codePref: codePref, palette: palette)
            let gap: CGFloat = idx > 0 ? 14 : 0
            if totalH + gap + est + footerH + 40 > maxCanvasHeight {
                truncated = true
                break
            }
            totalH += gap + est
            drawnCount += 1
        }
        if truncated {
            totalH += 44
        }
        totalH += footerH + 20

        let renderScale: CGFloat
        if totalH <= 8_000 {
            renderScale = 2.0
        } else if totalH <= 11_500 {
            renderScale = 1.5
        } else {
            renderScale = 1.0
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = renderScale
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: canvasWidth, height: ceil(totalH)), format: format)
        let dateText = formattedNow()

        let image = renderer.image { ctx in
            palette.paper.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: canvasWidth, height: ceil(totalH)))

            var y: CGFloat = 26
            y = drawDocumentHeader(
                title: title,
                subtitle: "Clio · \(dateText)",
                originX: padX,
                originY: y,
                width: contentWidth,
                palette: palette,
                face: bodyFace
            )

            for idx in 0..<drawnCount {
                let msg = prepared[idx]
                if idx > 0 { y += 14 }
                drawMessageMeta(
                    speaker: msg.speaker,
                    time: msg.time,
                    isUser: msg.isUser,
                    originX: padX,
                    originY: y,
                    width: contentWidth,
                    palette: palette
                )
                y += 22

                if !msg.photos.isEmpty {
                    drawPhotoStrip(msg.photos, isUser: msg.isUser, originX: padX, originY: y, width: contentWidth, thumbSize: 72)
                    y += 80
                }

                if msg.isUser {
                    let combined = msg.blocks.compactMap(plainText(of:)).joined(separator: "\n\n")
                    if !combined.isEmpty {
                        let attr = bodyAttributed(combined, size: 14.5, face: bodyFace, color: palette.ink)
                        let maxBubbleW = contentWidth * 0.86
                        let textSize = measureAttributed(attr, width: maxBubbleW - 24)
                        let bubbleW = min(maxBubbleW, max(68, ceil(textSize.width) + 24))
                        let bubbleH = ceil(textSize.height) + 18
                        let rect = CGRect(x: padX + contentWidth - bubbleW, y: y, width: bubbleW, height: bubbleH)
                        let path = UIBezierPath(roundedRect: rect, cornerRadius: 16)
                        palette.bubble.setFill()
                        path.fill()
                        palette.rule.setStroke()
                        path.lineWidth = 0.6
                        path.stroke()
                        attr.draw(in: CGRect(x: rect.minX + 12, y: rect.minY + 9, width: bubbleW - 24, height: ceil(textSize.height) + 4))
                        y += bubbleH + 6
                    }
                } else {
                    for block in msg.blocks {
                        let h = measureBlock(block, width: contentWidth, face: bodyFace, codePref: codePref, palette: palette)
                        drawBlock(block, in: CGRect(x: padX, y: y, width: contentWidth, height: h), face: bodyFace, codePref: codePref, palette: palette)
                        y += h + 8
                    }
                    if !msg.tools.isEmpty {
                        let summary = "步骤：" + msg.tools.joined(separator: " → ")
                        let attr = bodyAttributed(summary, size: 11.5, face: bodyFace, color: palette.inkFaint)
                        let h = ceil(measureAttributed(attr, width: contentWidth).height)
                        attr.draw(in: CGRect(x: padX, y: y, width: contentWidth, height: h + 2))
                        y += h + 6
                    }
                }
            }

            if truncated {
                let notice = "其余内容较长，建议选择「导出 PDF」完整保存。"
                let attr = bodyAttributed(notice, size: 12, face: bodyFace, color: palette.inkSoft)
                let rect = CGRect(x: padX, y: y + 8, width: contentWidth, height: 30)
                palette.card.setFill()
                UIBezierPath(roundedRect: rect, cornerRadius: 10).fill()
                attr.draw(in: CGRect(x: rect.minX + 12, y: rect.minY + 7, width: rect.width - 24, height: 20))
                y += 44
            }

            let rulePath = UIBezierPath()
            rulePath.move(to: CGPoint(x: padX, y: y + 10))
            rulePath.addLine(to: CGPoint(x: padX + contentWidth, y: y + 10))
            palette.rule.setStroke()
            rulePath.lineWidth = 0.6
            rulePath.stroke()

            let sign = NSAttributedString(
                string: "Clio · 共 \(items.count) 条消息",
                attributes: [
                    .font: UIFont.systemFont(ofSize: 11, weight: .regular),
                    .foregroundColor: palette.inkFaint
                ]
            )
            sign.draw(at: CGPoint(x: padX, y: y + 18))
        }

        let safe = sanitizeFileName(title)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let url = folder.appendingPathComponent("\(safe).png")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard let png = image.pngData() else { return nil }
            try png.write(to: url, options: .atomic)
            return url
        } catch {
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
    }

    // MARK: - Block Preparation (with Layer 1 + Layer 2 Visual Snapshots)

    @MainActor
    private static func prepareMessages(
        _ items: [MessageItem],
        renderWidth: CGFloat,
        palette: Palette
    ) async -> [PreparedMessage] {
        var out: [PreparedMessage] = []
        out.reserveCapacity(items.count)
        let cardTheme = CardStyleKit.Theme.current(dark: palette.isDark)
        let showVisuals = Pref.inlineVisuals

        for item in items {
            let photos: [UIImage] = item.photoRefs.prefix(4).compactMap { ref in
                guard let data = Disk.sendablePhoto(ref) else { return nil }
                return UIImage(data: data)
            }
            if item.isUser {
                let blocks: [VisualBlock] = item.text.isEmpty ? [] : [.paragraph(item.text)]
                out.append(PreparedMessage(isUser: true, speaker: item.speaker, time: item.time, tools: [], photos: photos, blocks: blocks))
                continue
            }

            let parsed = Prose.parse(item.text)
            var blocks: [VisualBlock] = []
            for piece in parsed {
                switch piece {
                case .heading(let level, let text):
                    blocks.append(.heading(level: level, text: stripInlineMarks(text)))
                case .paragraph(let text):
                    let cleaned = stripInlineMarks(text).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleaned.isEmpty { blocks.append(.paragraph(cleaned)) }
                case .list(let items):
                    let lines = items.map { listItem -> String in
                        let indent = String(repeating: "  ", count: max(0, listItem.depth))
                        let marker: String
                        if let checked = listItem.checked {
                            marker = checked ? "☑ " : "☐ "
                        } else if let num = listItem.number {
                            marker = "\(num). "
                        } else {
                            marker = "• "
                        }
                        return indent + marker + stripInlineMarks(listItem.text)
                    }.joined(separator: "\n")
                    if !lines.isEmpty { blocks.append(.paragraph(lines)) }
                case .quote(let innerBlocks):
                    let text = flattenBlocks(innerBlocks).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty { blocks.append(.quote(text)) }
                case .rule:
                    blocks.append(.rule)
                case .math(let tex):
                    blocks.append(.code(language: "math", code: tex))
                case .table(let table):
                    blocks.append(.table(
                        headers: table.header.map(stripInlineMarks),
                        rows: table.rows.map { $0.map(stripInlineMarks) }
                    ))
                case .code(let lang, let code, let closed):
                    if showVisuals, let payload = InlineVisualDetector.classify(language: lang, text: code, closed: closed) {
                        if let rendered = await renderVisualPayload(payload, width: renderWidth, dark: palette.isDark, theme: cardTheme) {
                            blocks.append(.image(rendered))
                            continue
                        }
                    }
                    blocks.append(.code(language: lang, code: code))
                }
            }
            out.append(PreparedMessage(isUser: false, speaker: item.speaker, time: item.time, tools: item.tools, photos: photos, blocks: blocks))
        }
        return out
    }

    @MainActor
    private static func renderVisualPayload(
        _ payload: InlineVisualPayload,
        width: CGFloat,
        dark: Bool,
        theme: CardStyleKit.Theme
    ) async -> UIImage? {
        switch payload {
        case .streaming:
            return nil
        case .native:
            let view = InlineVisualCardView(payload: payload, containerWidth: width)
                .frame(width: width)
                .environment(\.colorScheme, dark ? .dark : .light)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2.0
            renderer.proposedSize = ProposedViewSize(width: width, height: nil)
            return renderer.uiImage
        case .canvas(let kind, let source):
            let inline = InlineVisualSource(kind: kind, source: source)
            return await InteractiveThumbnails.shared.inlineSnapshot(for: inline, width: width, theme: theme)?.image
        }
    }

    private static func stripInlineMarks(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "~~", with: "")
    }

    private static func flattenBlocks(_ blocks: [Prose.Block]) -> String {
        blocks.compactMap { block -> String? in
            switch block {
            case .heading(_, let text), .paragraph(let text), .math(let text):
                return stripInlineMarks(text)
            case .list(let items):
                return items.map { "• " + stripInlineMarks($0.text) }.joined(separator: "\n")
            case .quote(let inner):
                return flattenBlocks(inner)
            case .code(_, let text, _):
                return text
            case .table(let table):
                return ([table.header] + table.rows).map { $0.joined(separator: " | ") }.joined(separator: "\n")
            case .rule:
                return nil
            }
        }.joined(separator: "\n")
    }

    private static func plainText(of block: VisualBlock) -> String? {
        switch block {
        case .heading(_, let s), .paragraph(let s), .quote(let s): return s
        case .code(_, let s): return s
        default: return nil
        }
    }

    // MARK: - Measurement & CoreGraphics Drawing

    private static func formattedNow() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: Date())
    }

    private static func bodyAttributed(_ text: String, size: CGFloat, weight: UIFont.Weight = .regular, face: Pref.Face, color: UIColor) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = max(3, size * 0.34)
        style.lineBreakMode = .byWordWrapping
        let font = Ink.uiFace(size, weight: weight, face: face)
        return NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: style
        ])
    }

    private static func measureAttributed(_ attr: NSAttributedString, width: CGFloat) -> CGSize {
        attr.boundingRect(
            with: CGSize(width: max(40, width), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        ).size
    }

    private static func drawDocumentHeader(
        title: String,
        subtitle: String,
        originX: CGFloat,
        originY: CGFloat,
        width: CGFloat,
        palette: Palette,
        face: Pref.Face
    ) -> CGFloat {
        let titleAttr = bodyAttributed(title, size: 20, weight: .bold, face: face, color: palette.ink)
        let titleH = ceil(measureAttributed(titleAttr, width: width).height)
        titleAttr.draw(in: CGRect(x: originX, y: originY, width: width, height: titleH + 4))

        let subAttr = NSAttributedString(string: subtitle, attributes: [
            .font: UIFont.systemFont(ofSize: 11.5, weight: .regular),
            .foregroundColor: palette.inkFaint
        ])
        let subY = originY + titleH + 6
        subAttr.draw(at: CGPoint(x: originX, y: subY))

        let ruleY = subY + 22
        let path = UIBezierPath()
        path.move(to: CGPoint(x: originX, y: ruleY))
        path.addLine(to: CGPoint(x: originX + width, y: ruleY))
        palette.rule.setStroke()
        path.lineWidth = 0.75
        path.stroke()
        return ruleY + 14
    }

    private static func drawFooter(pageNumber: Int, pageWidth: CGFloat, pageHeight: CGFloat, marginX: CGFloat, palette: Palette) {
        let text = NSAttributedString(string: "Clio · 第 \(pageNumber) 页", attributes: [
            .font: UIFont.systemFont(ofSize: 10.5, weight: .regular),
            .foregroundColor: palette.inkFaint
        ])
        let size = text.size()
        text.draw(at: CGPoint(x: pageWidth - marginX - size.width, y: pageHeight - 30))
    }

    private static func drawMessageMeta(
        speaker: String,
        time: String,
        isUser: Bool,
        originX: CGFloat,
        originY: CGFloat,
        width: CGFloat,
        palette: Palette
    ) {
        let label = "\(speaker) · \(time)"
        let attr = NSAttributedString(string: label, attributes: [
            .font: UIFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: isUser ? palette.inkSoft : palette.accent
        ])
        let size = attr.size()
        let x = isUser ? (originX + width - size.width) : originX
        attr.draw(at: CGPoint(x: max(originX, x), y: originY))
    }

    private static func drawPhotoStrip(_ photos: [UIImage], isUser: Bool, originX: CGFloat, originY: CGFloat, width: CGFloat, thumbSize: CGFloat) {
        let gap: CGFloat = 8
        let totalW = CGFloat(photos.count) * thumbSize + CGFloat(max(0, photos.count - 1)) * gap
        var x = isUser ? max(originX, originX + width - totalW) : originX
        for photo in photos {
            let rect = CGRect(x: x, y: originY, width: thumbSize, height: thumbSize)
            UIGraphicsGetCurrentContext()?.saveGState()
            UIBezierPath(roundedRect: rect, cornerRadius: 10).addClip()
            drawAspectFill(photo, in: rect)
            UIGraphicsGetCurrentContext()?.restoreGState()
            x += thumbSize + gap
        }
    }

    private static func drawAspectFill(_ image: UIImage, in rect: CGRect) {
        guard image.size.width > 0, image.size.height > 0 else { return }
        let scale = max(rect.width / image.size.width, rect.height / image.size.height)
        let w = image.size.width * scale
        let h = image.size.height * scale
        image.draw(in: CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h))
    }

    private static func estimateMessageHeight(
        _ msg: PreparedMessage,
        width: CGFloat,
        face: Pref.Face,
        codePref: Pref.Code,
        palette: Palette
    ) -> CGFloat {
        var h: CGFloat = 22
        if !msg.photos.isEmpty { h += 80 }
        if msg.isUser {
            let combined = msg.blocks.compactMap(plainText(of:)).joined(separator: "\n\n")
            if !combined.isEmpty {
                let attr = bodyAttributed(combined, size: 14.5, face: face, color: palette.ink)
                h += ceil(measureAttributed(attr, width: width * 0.86 - 24).height) + 24
            }
        } else {
            for block in msg.blocks {
                h += measureBlock(block, width: width, face: face, codePref: codePref, palette: palette) + 8
            }
            if !msg.tools.isEmpty {
                let summary = "步骤：" + msg.tools.joined(separator: " → ")
                let attr = bodyAttributed(summary, size: 11.5, face: face, color: palette.inkFaint)
                h += ceil(measureAttributed(attr, width: width).height) + 6
            }
        }
        return h
    }

    private static func measureBlock(
        _ block: VisualBlock,
        width: CGFloat,
        face: Pref.Face,
        codePref: Pref.Code,
        palette: Palette
    ) -> CGFloat {
        switch block {
        case .heading(let level, let text):
            let size: CGFloat = level <= 1 ? 17.5 : (level == 2 ? 15.5 : 14.5)
            let attr = bodyAttributed(text, size: size, weight: .semibold, face: face, color: palette.ink)
            return ceil(measureAttributed(attr, width: width).height) + 6
        case .paragraph(let text):
            let attr = bodyAttributed(text, size: 13.5, face: face, color: palette.ink)
            return ceil(measureAttributed(attr, width: width).height) + 2
        case .quote(let text):
            let attr = bodyAttributed(text, size: 13, face: face, color: palette.inkSoft)
            return ceil(measureAttributed(attr, width: width - 16).height) + 8
        case .code(_, let code):
            let font = Ink.uiMono(Ink.Size.micro, preference: codePref)
            let style = NSMutableParagraphStyle()
            style.lineSpacing = 2
            let attr = NSAttributedString(string: code, attributes: [.font: font, .paragraphStyle: style])
            return ceil(measureAttributed(attr, width: width - 20).height) + 20
        case .table(let headers, let rows):
            let cols = max(1, max(headers.count, rows.map(\.count).max() ?? 1))
            let colW = max(54, (width - 12) / CGFloat(cols))
            var total: CGFloat = 28
            for row in rows {
                var rowH: CGFloat = 22
                for cell in row.prefix(cols) {
                    let attr = bodyAttributed(cell, size: 11.5, face: face, color: palette.ink)
                    rowH = max(rowH, ceil(measureAttributed(attr, width: colW - 8).height) + 10)
                }
                total += rowH
            }
            return total + 6
        case .image(let img):
            guard img.size.width > 0 else { return 0 }
            let aspect = img.size.height / img.size.width
            return min(width * aspect, 560)
        case .rule:
            return 10
        }
    }

    private static func drawBlock(
        _ block: VisualBlock,
        in rect: CGRect,
        face: Pref.Face,
        codePref: Pref.Code,
        palette: Palette
    ) {
        switch block {
        case .heading(let level, let text):
            let size: CGFloat = level <= 1 ? 17.5 : (level == 2 ? 15.5 : 14.5)
            let attr = bodyAttributed(text, size: size, weight: .semibold, face: face, color: palette.ink)
            attr.draw(in: CGRect(x: rect.minX, y: rect.minY + 4, width: rect.width, height: rect.height))
        case .paragraph(let text):
            let attr = bodyAttributed(text, size: 13.5, face: face, color: palette.ink)
            attr.draw(in: rect)
        case .quote(let text):
            let bar = CGRect(x: rect.minX, y: rect.minY + 3, width: 2.5, height: max(12, rect.height - 6))
            palette.accent.withAlphaComponent(0.55).setFill()
            UIBezierPath(roundedRect: bar, cornerRadius: 1.25).fill()
            let attr = bodyAttributed(text, size: 13, face: face, color: palette.inkSoft)
            attr.draw(in: CGRect(x: rect.minX + 12, y: rect.minY + 2, width: rect.width - 14, height: rect.height))
        case .code(_, let code):
            let bg = UIBezierPath(roundedRect: rect, cornerRadius: 10)
            palette.card.setFill()
            bg.fill()
            palette.rule.setStroke()
            bg.lineWidth = 0.5
            bg.stroke()
            let font = Ink.uiMono(Ink.Size.micro, preference: codePref)
            let style = NSMutableParagraphStyle()
            style.lineSpacing = 2
            let attr = NSAttributedString(string: code, attributes: [
                .font: font,
                .foregroundColor: palette.ink,
                .paragraphStyle: style
            ])
            attr.draw(in: rect.insetBy(dx: 10, dy: 9))
        case .table(let headers, let rows):
            let cols = max(1, max(headers.count, rows.map(\.count).max() ?? 1))
            let colW = rect.width / CGFloat(cols)
            var cy = rect.minY
            for (cIdx, hText) in headers.prefix(cols).enumerated() {
                let attr = bodyAttributed(hText, size: 11.5, weight: .semibold, face: face, color: palette.ink)
                attr.draw(in: CGRect(x: rect.minX + CGFloat(cIdx) * colW + 4, y: cy + 4, width: colW - 8, height: 22))
            }
            cy += 26
            drawHairline(from: CGPoint(x: rect.minX, y: cy), to: CGPoint(x: rect.maxX, y: cy), color: palette.rule, width: 0.8)
            cy += 2
            for row in rows {
                var rowH: CGFloat = 22
                for cell in row.prefix(cols) {
                    let attr = bodyAttributed(cell, size: 11.5, face: face, color: palette.ink)
                    rowH = max(rowH, ceil(measureAttributed(attr, width: colW - 8).height) + 10)
                }
                for (cIdx, cell) in row.prefix(cols).enumerated() {
                    let tone = TableSemanticHighlighter.tone(for: cell)
                    let cellColor: UIColor
                    let cellWeight: UIFont.Weight
                    switch tone {
                    case .positive: cellColor = palette.positive; cellWeight = .semibold
                    case .negative: cellColor = palette.negative; cellWeight = .semibold
                    case .warn: cellColor = palette.warn; cellWeight = .semibold
                    case .accent: cellColor = palette.accent; cellWeight = .semibold
                    case .neutral, .none: cellColor = palette.ink; cellWeight = .regular
                    }
                    let attr = bodyAttributed(cell, size: 11.5, weight: cellWeight, face: face, color: cellColor)
                    attr.draw(in: CGRect(x: rect.minX + CGFloat(cIdx) * colW + 4, y: cy + 5, width: colW - 8, height: rowH - 6))
                }
                cy += rowH
                drawHairline(from: CGPoint(x: rect.minX, y: cy), to: CGPoint(x: rect.maxX, y: cy), color: palette.rule.withAlphaComponent(0.55), width: 0.5)
            }
        case .image(let img):
            let aspect = img.size.width > 0 ? img.size.height / img.size.width : 1
            let targetH = min(rect.height, rect.width * aspect)
            let targetW = aspect > 0 ? min(rect.width, targetH / aspect) : rect.width
            let drawRect = CGRect(x: rect.minX, y: rect.minY, width: targetW, height: targetH)
            UIGraphicsGetCurrentContext()?.saveGState()
            UIBezierPath(roundedRect: drawRect, cornerRadius: 12).addClip()
            img.draw(in: drawRect)
            UIGraphicsGetCurrentContext()?.restoreGState()
        case .rule:
            drawHairline(from: CGPoint(x: rect.minX, y: rect.midY), to: CGPoint(x: rect.maxX, y: rect.midY), color: palette.rule, width: 0.6)
        }
    }

    private static func drawHairline(from start: CGPoint, to end: CGPoint, color: UIColor, width: CGFloat) {
        let path = UIBezierPath()
        path.move(to: start)
        path.addLine(to: end)
        color.setStroke()
        path.lineWidth = width
        path.stroke()
    }
}

extension TeamModel {
    private nonisolated static let formattedExportClockLock = NSLock()
    private nonisolated static let formattedExportClock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    /// Exports a full conversation or a selected subset of message IDs to Markdown, PDF, or Long Image.
    func exportChat(
        _ key: String,
        title: String,
        format: ChatExportFormat,
        onlyIDs: Set<String>? = nil
    ) async -> URL? {
        let all = history(key)
        let filtered = all.filter { entry in
            guard entry.note != true else { return false }
            if let onlyIDs { return onlyIDs.contains(entry.id) }
            return true
        }
        guard !filtered.isEmpty else { return nil }

        let names = Dictionary(bots.map { ($0.id, Words.t($0.name)) }, uniquingKeysWith: { first, _ in first })
        let fallback = L.t("nav.assistant")
        let items: [ChatExportEngine.MessageItem] = filtered.compactMap { entry in
            let message = entry.message
            let time: String = {
                Self.formattedExportClockLock.lock()
                defer { Self.formattedExportClockLock.unlock() }
                return Self.formattedExportClock.string(from: Date(timeIntervalSince1970: entry.at / 1000))
            }()
            switch message.role {
            case .user:
                guard !message.text.isEmpty || !entry.photos.isEmpty else { return nil }
                return ChatExportEngine.MessageItem(
                    isUser: true,
                    speaker: "我",
                    time: time,
                    text: message.text,
                    tools: [],
                    photoRefs: entry.photos
                )
            case .assistant:
                let who = entry.speaker.flatMap { names[$0] } ?? fallback
                let tools = message.toolCalls.map { entry.label ?? $0.name }
                guard !message.text.isEmpty || !tools.isEmpty else { return nil }
                return ChatExportEngine.MessageItem(
                    isUser: false,
                    speaker: who,
                    time: time,
                    text: message.text,
                    tools: tools,
                    photoRefs: []
                )
            default:
                return nil
            }
        }
        guard !items.isEmpty else { return nil }

        switch format {
        case .markdown:
            return await Task.detached(priority: .userInitiated) {
                ChatExportEngine.exportMarkdown(title: title, items: items)
            }.value
        case .pdf:
            return await ChatExportEngine.exportPDF(title: title, items: items)
        case .longImage:
            return await ChatExportEngine.exportLongImage(title: title, items: items)
        }
    }
}
