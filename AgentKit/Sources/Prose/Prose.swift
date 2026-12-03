import Foundation

/// Markdown split into blocks, for a reply that may still be arriving.
///
/// Only the block structure is parsed here; the words inside a block keep their inline
/// marks (bold, code, links), which the app hands to the system's inline parser.
public enum Prose {
    public enum Block: Equatable, Sendable {
        case heading(level: Int, text: String)
        case paragraph(String)
        case list([Item])
        case quote([Block])
        /// `closed` is false while the closing fence has not arrived yet.
        case code(language: String, text: String, closed: Bool)
        case table(Table)
        case math(String)
        case rule
    }

    public struct Item: Equatable, Sendable {
        /// How far it is nested, 0 for the outermost.
        public var depth: Int
        /// The number an ordered item shows; nil for a bullet.
        public var number: Int?
        /// A task item: whether it is ticked.
        public var checked: Bool?
        public var text: String

        public init(depth: Int, number: Int?, checked: Bool?, text: String) {
            self.depth = depth
            self.number = number
            self.checked = checked
            self.text = text
        }
    }

    public struct Table: Equatable, Sendable {
        public enum Align: Equatable, Sendable { case leading, center, trailing }

        public var header: [String]
        public var aligns: [Align]
        public var rows: [[String]]

        public init(header: [String], aligns: [Align], rows: [[String]]) {
            self.header = header
            self.aligns = aligns
            self.rows = rows
        }
    }

    public static func parse(_ text: String, streaming: Bool = false) -> [Block] {
        parse(text, streaming: streaming, syntheticCloser: false)
    }

    private static func parse(_ text: String, streaming: Bool, syntheticCloser: Bool) -> [Block] {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")[...]
        return parse(&lines, streaming: streaming, syntheticCloser: syntheticCloser)
    }

    /// Tail repair may withhold the next Markdown line along with its leading newline.
    /// Keep that newline when it was present in the input, so an already sealed visual stays sealed.
    public static func parseStreaming(_ source: String, repaired: String) -> [Block] {
        guard !repaired.isEmpty else { return [] }
        let remainder = source.utf8.dropFirst(repaired.utf8.count)
        if (remainder.first == 10 || remainder.starts(with: [13, 10])),
           source.utf8.starts(with: repaired.utf8) {
            return parse(repaired + "\n", streaming: true)
        }
        if repaired.utf8.count > source.utf8.count {
            let addition = String(decoding: repaired.utf8.dropFirst(source.utf8.count), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let marker = fence(addition), isClosingFence(addition, marker: marker.char, count: marker.count),
               repaired.utf8.starts(with: source.utf8) {
                return parse(repaired, streaming: true, syntheticCloser: true)
            }
        }
        return parse(repaired, streaming: true)
    }

    // MARK: Lines

    private static func parse(
        _ lines: inout ArraySlice<String>, depth: Int = 0, streaming: Bool = false, syntheticCloser: Bool = false
    ) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []
        var orphanedVisualFence: (marker: Character, count: Int)?

        func flush() {
            let joined = paragraph.joined(separator: "\n").trimmingCharacters(in: .whitespaces)
            if !joined.isEmpty { blocks.append(.paragraph(joined)) }
            paragraph = []
        }

        while let line = lines.first {
            // An inserted closer can close ordinary code for display. It cannot open a new block.
            if syntheticCloser && lines.count == 1 { break }
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                flush()
                lines = lines.dropFirst()
                continue
            }

            if depth == 0, !line.hasPrefix("    "), !line.hasPrefix("\t"),
               trimmed.hasPrefix(InlineVisualDetector.widgetDirective) {
                flush()
                let json = String(trimmed.dropFirst(InlineVisualDetector.widgetDirective.count))
                if streaming && lines.count == 1 {
                    blocks.append(.code(language: "clio-card", text: "", closed: false))
                } else if let html = InlineVisualDetector.widgetHTML(json) {
                    blocks.append(.code(language: "clio-card", text: html, closed: true))
                } else {
                    blocks.append(.code(language: "clio-widget", text: line, closed: true))
                }
                lines = lines.dropFirst()
                continue
            }

            if depth == 0, !line.hasPrefix("    "), !line.hasPrefix("\t"),
               trimmed.hasPrefix(InlineVisualDetector.chartDirective) {
                flush()
                let source = String(trimmed.dropFirst(InlineVisualDetector.chartDirective.count))
                    .trimmingCharacters(in: .whitespaces)
                if let spec = InlineVisualDetector.parseVisualSpec(source), spec.isChart, spec.hasRenderableData {
                    blocks.append(.code(language: "clio-chart", text: source, closed: true))
                } else {
                    blocks.append(.paragraph(line))
                }
                lines = lines.dropFirst()
                continue
            }

            if let orphan = orphanedVisualFence,
               isClosingFence(trimmed, marker: orphan.marker, count: orphan.count),
               isLoneLegacyCloser(in: syntheticCloser ? lines.dropLast() : lines, marker: orphan.marker, count: orphan.count) {
                flush()
                blocks.append(.paragraph(line))
                orphanedVisualFence = nil
                lines = lines.dropFirst()
                continue
            }

            if let fence = fence(trimmed), InlineVisualDetector.isNativeFence(fence.language) {
                flush()
                lines = lines.dropFirst()
                if let frame = nativeVisualFence(in: lines, marker: fence.char, count: fence.count) {
                    if let closer = frame.closer {
                        blocks.append(.code(language: fence.language, text: frame.body, closed: true))
                        lines = lines[lines.index(after: closer)...]
                    } else {
                        blocks.append(.code(language: fence.language, text: frame.body, closed: false))
                        lines = lines[lines.endIndex...]
                    }
                    orphanedVisualFence = nil
                } else {
                    // A broken chart opener has no authority over subsequent Markdown.
                    blocks.append(.paragraph(line))
                    orphanedVisualFence = (fence.char, fence.count)
                }
                continue
            }

            if let opener = fence(trimmed),
               InlineVisualDetector.isCanvasFence(opener.language) || opener.language.lowercased() == "html" {
                let bodyLines = syntheticCloser ? lines.dropFirst().dropLast() : lines.dropFirst()
                let (boundary, closer) = legacyCanvasBoundary(in: bodyLines, marker: opener.char, count: opener.count)
                let prefix = bodyLines[..<boundary]
                let markedHTML = opener.language.lowercased() == "html"
                    && InlineVisualDetector.isOptedIn(prefix.joined(separator: "\n"))
                if InlineVisualDetector.isCanvasFence(opener.language) || markedHTML {
                    orphanedVisualFence = nil
                    if let closer, streaming && lines.index(after: closer) == lines.endIndex {
                        flush()
                        blocks.append(.code(language: opener.language, text: prefix.joined(separator: "\n"), closed: false))
                        lines = lines[lines.endIndex...]
                        continue
                    }
                    if let closer {
                        flush()
                        blocks.append(.code(language: opener.language, text: prefix.joined(separator: "\n"), closed: true))
                        lines = lines[lines.index(after: closer)...]
                        continue
                    }
                    flush()
                    let pending = streaming && boundary == bodyLines.endIndex
                    blocks.append(.code(language: pending ? "clio-card" : "clio-widget",
                                        text: prefix.joined(separator: "\n"), closed: !pending))
                    lines = lines[boundary...]
                    orphanedVisualFence = pending ? nil : (opener.char, opener.count)
                    continue
                }
            }

            if let fence = fence(trimmed) {
                orphanedVisualFence = nil
                flush()
                lines = lines.dropFirst()
                // A fence indented under a list item: its lines carry the same indent, which is not part of the code.
                let indent = line.prefix { $0 == " " || $0 == "\t" }.count
                var body: [String] = []
                var closed = false
                while let next = lines.first {
                    lines = lines.dropFirst()
                    if isClosingFence(next.trimmingCharacters(in: .whitespaces), marker: fence.char, count: fence.count) {
                        closed = true
                        break
                    }
                    var kept = Substring(next)
                    var dropped = 0
                    while dropped < indent, let first = kept.first, first == " " || first == "\t" {
                        kept = kept.dropFirst()
                        dropped += 1
                    }
                    if kept.hasSuffix("\r") { kept = kept.dropLast() }
                    body.append(String(kept))
                }
                blocks.append(.code(language: fence.language, text: body.joined(separator: "\n"), closed: closed))
                continue
            }

            if trimmed.hasPrefix("$$") {
                flush()
                lines = lines.dropFirst()
                let rest = trimmed.dropFirst(2)
                if rest.hasSuffix("$$"), rest.count >= 2 {
                    blocks.append(.math(String(rest.dropLast(2)).trimmingCharacters(in: .whitespaces)))
                    continue
                }
                var body: [String] = rest.isEmpty ? [] : [String(rest)]
                while let next = lines.first {
                    lines = lines.dropFirst()
                    let bare = next.trimmingCharacters(in: .whitespaces)
                    if bare.hasSuffix("$$") {
                        let last = String(bare.dropLast(2))
                        if !last.isEmpty { body.append(last) }
                        break
                    }
                    body.append(next)
                }
                blocks.append(.math(body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)))
                continue
            }

            if let heading = heading(trimmed) {
                flush()
                blocks.append(heading)
                lines = lines.dropFirst()
                continue
            }

            if isRule(trimmed) {
                flush()
                blocks.append(.rule)
                lines = lines.dropFirst()
                continue
            }

            if trimmed.hasPrefix(">"), depth < 16 {
                flush()
                var inner: [String] = []
                while let next = lines.first {
                    let bare = next.trimmingCharacters(in: .whitespaces)
                    guard bare.hasPrefix(">") else { break }
                    var rest = bare.dropFirst()
                    if rest.first == " " { rest = rest.dropFirst() }
                    inner.append(String(rest))
                    lines = lines.dropFirst()
                }
                var nested = inner[...]
                blocks.append(.quote(parse(&nested, depth: depth + 1, streaming: streaming && lines.isEmpty)))
                continue
            }

            if item(line) != nil {
                flush()
                var items: [Item] = []
                while let next = lines.first {
                    if let found = item(next) {
                        items.append(found)
                        lines = lines.dropFirst()
                    } else if !next.trimmingCharacters(in: .whitespaces).isEmpty, next.hasPrefix("  ") || next.hasPrefix("\t"), !items.isEmpty {
                        // A wrapped line belongs to the item above it.
                        items[items.count - 1].text += "\n" + next.trimmingCharacters(in: .whitespaces)
                        lines = lines.dropFirst()
                    } else if next.trimmingCharacters(in: .whitespaces).isEmpty, let after = lines.dropFirst().first, item(after) != nil {
                        // A blank line between items keeps the list going.
                        lines = lines.dropFirst()
                    } else {
                        break
                    }
                }
                blocks.append(.list(items))
                continue
            }

            if trimmed.contains("|"), let separator = lines.dropFirst().first, let aligns = aligns(separator) {
                flush()
                let header = cells(trimmed)
                lines = lines.dropFirst(2)
                var rows: [[String]] = []
                while let next = lines.first {
                    let bare = next.trimmingCharacters(in: .whitespaces)
                    guard !bare.isEmpty, bare.contains("|") else { break }
                    var row = cells(bare)
                    if row.count < header.count { row += Array(repeating: "", count: header.count - row.count) }
                    rows.append(Array(row.prefix(header.count)))
                    lines = lines.dropFirst()
                }
                let fitted = aligns.count >= header.count ? Array(aligns.prefix(header.count)) : aligns + Array(repeating: .leading, count: header.count - aligns.count)
                blocks.append(.table(Table(header: header, aligns: fitted, rows: rows)))
                continue
            }

            paragraph.append(line)
            lines = lines.dropFirst()
        }
        flush()
        return blocks
    }

    // MARK: Recognizers

    private static func fence(_ line: String) -> (char: Character, count: Int, language: String)? {
        guard let first = line.first, first == "`" || first == "~" else { return nil }
        let count = line.prefix { $0 == first }.count
        guard count >= 3 else { return nil }
        let rest = line.dropFirst(count).trimmingCharacters(in: .whitespaces)
        if first == "`", rest.contains("`") { return nil }
        return (first, count, String(rest.prefix { !$0.isWhitespace }))
    }

    /// A named opener starts a separate block. Its later closing fence cannot complete an
    /// abandoned canvas. Retain shorter literal fences inside a longer outer fence.
    private static func legacyCanvasBoundary(
        in lines: ArraySlice<String>, marker: Character, count: Int
    ) -> (end: Int, closer: Int?) {
        var markdownStart: Int?
        var previousBlank = false
        var previousContent = ""
        for index in lines.indices {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if isClosingFence(trimmed, marker: marker, count: count) {
                if let markdownStart, !isLoneLegacyCloser(in: lines[index...], marker: marker, count: count) {
                    return (markdownStart, nil)
                }
                return (index, index)
            }
            let nextFence = fence(trimmed)
            let startsCode = nextFence.map { !$0.language.isEmpty && ($0.char == marker ? $0.count >= count : count == 3) }
                ?? false
            if startsCode || trimmed.hasPrefix(InlineVisualDetector.widgetDirective)
                || trimmed.hasPrefix(InlineVisualDetector.chartDirective) {
                return (markdownStart ?? index, nil)
            }
            if markdownStart == nil, previousBlank,
               heading(trimmed) != nil || item(line) != nil || trimmed.hasPrefix("> ") {
                // After a complete piece of markup, recovered Markdown stays visible even
                // while the opening delimiter of a later unlabeled code block is arriving.
                if previousContent.range(of: #"(?:</[A-Za-z][A-Za-z0-9:-]*\s*>|/>)$"#, options: .regularExpression) != nil {
                    return (index, nil)
                }
                markdownStart = index
            }
            previousBlank = trimmed.isEmpty
            if !previousBlank { previousContent = trimmed }
        }
        return (markdownStart ?? lines.endIndex, nil)
    }

    private static func nativeVisualFence(
        in lines: ArraySlice<String>, marker: Character, count: Int
    ) -> (body: String, closer: Int?)? {
        var pieces: [String] = []
        var bytes = 0
        var sawBlankAfterContent = false
        var looksLikeStreamingJSON = true
        for index in lines.indices {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if isClosingFence(trimmed, marker: marker, count: count) {
                let body = pieces.joined(separator: "\n")
                guard InlineVisualDetector.parseVisualSpec(body) != nil else { return nil }
                return (body, index)
            }
            // Stop at another fence, even if the model forgot this chart's closure.
            guard fence(trimmed) == nil else { return nil }
            bytes += line.utf8.count + 1
            guard bytes <= 256_000 else { return nil }
            if trimmed.isEmpty {
                if !pieces.isEmpty { sawBlankAfterContent = true }
            } else {
                if sawBlankAfterContent || heading(trimmed) != nil || isRule(trimmed)
                    || trimmed.hasPrefix(">") || trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                    looksLikeStreamingJSON = false
                } else if pieces.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }),
                          !trimmed.hasPrefix("{") {
                    looksLikeStreamingJSON = false
                }
            }
            pieces.append(line)
        }
        guard looksLikeStreamingJSON else { return nil }
        let body = pieces.joined(separator: "\n")
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return (body, nil)
    }

    /// A bare fence left over from a malformed visual is kept as text. An even run of bare
    /// delimiters still belongs to later code blocks, so let the ordinary parser pair them.
    private static func isLoneLegacyCloser(
        in lines: ArraySlice<String>, marker: Character, count: Int
    ) -> Bool {
        var bareFences = 0
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if isClosingFence(trimmed, marker: marker, count: count) {
                bareFences += 1
            } else if fence(trimmed) != nil {
                break
            }
        }
        return !bareFences.isMultiple(of: 2)
    }

    private static func isClosingFence(_ line: String, marker: Character, count: Int) -> Bool {
        let run = line.prefix { $0 == marker }.count
        guard run >= count else { return false }
        return line.dropFirst(run).trimmingCharacters(in: .whitespaces).isEmpty
    }

    private static func heading(_ line: String) -> Block? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes) else { return nil }
        let rest = line.dropFirst(hashes)
        guard rest.isEmpty || rest.first == " " else { return nil }
        var text = rest.trimmingCharacters(in: .whitespaces)
        while text.hasSuffix("#") { text.removeLast() }
        return .heading(level: hashes, text: text.trimmingCharacters(in: .whitespaces))
    }

    private static func isRule(_ line: String) -> Bool {
        let marks = line.filter { !$0.isWhitespace }
        guard marks.count >= 3, let first = marks.first, "-*_".contains(first) else { return false }
        return marks.allSatisfy { $0 == first }
    }

    private static func item(_ line: String) -> Item? {
        let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        let rest = line.drop { $0 == " " || $0 == "\t" }
        var number: Int?
        var body: Substring
        if let first = rest.first, "-*+".contains(first), rest.dropFirst().first == " " {
            body = rest.dropFirst(2)
        } else {
            let digits = rest.prefix { $0.isNumber }
            guard !digits.isEmpty, digits.count <= 9 else { return nil }
            let after = rest.dropFirst(digits.count)
            guard let mark = after.first, mark == "." || mark == ")", after.dropFirst().first == " " else { return nil }
            number = Int(digits)
            body = after.dropFirst(2)
        }
        var checked: Bool?
        if body.hasPrefix("[ ] ") || body == "[ ]" {
            checked = false
            body = body.dropFirst(3)
        } else if body.hasPrefix("[x] ") || body.hasPrefix("[X] ") || body == "[x]" || body == "[X]" {
            checked = true
            body = body.dropFirst(3)
        }
        return Item(depth: indent / 2, number: number, checked: checked, text: body.trimmingCharacters(in: .whitespaces))
    }

    private static func cells(_ line: String) -> [String] {
        var bare = line.trimmingCharacters(in: .whitespaces)
        if bare.hasPrefix("|") { bare.removeFirst() }
        if bare.hasSuffix("|") {
            let before = bare.dropLast()
            let slashes = before.reversed().prefix { $0 == "\\" }.count
            if slashes % 2 == 0 { bare.removeLast() }
        }
        var out: [String] = []
        var cell = ""
        var escaped = false
        for character in bare {
            if escaped {
                cell.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "|" {
                out.append(cell.trimmingCharacters(in: .whitespaces))
                cell = ""
            } else {
                cell.append(character)
            }
        }
        out.append(cell.trimmingCharacters(in: .whitespaces))
        return out
    }

    private static func aligns(_ line: String) -> [Table.Align]? {
        let bare = line.trimmingCharacters(in: .whitespaces)
        guard bare.contains("-") else { return nil }
        let parts = cells(bare)
        var out: [Table.Align] = []
        for part in parts {
            let dashes = part.filter { $0 == "-" }.count
            guard dashes >= 1, part.allSatisfy({ "-:".contains($0) }) else { return nil }
            switch (part.hasPrefix(":"), part.hasSuffix(":")) {
            case (true, true): out.append(.center)
            case (false, true): out.append(.trailing)
            default: out.append(.leading)
            }
        }
        return out.isEmpty ? nil : out
    }
}
