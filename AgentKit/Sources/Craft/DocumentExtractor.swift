import Foundation

/// Pure-Swift zero-dependency document text extractor & multi-encoding Chinese text decoder.
/// Reuses `ArchiveReader` for ZIP-based containers (`.docx`, `.xlsx`, `.pptx`, `.epub`),
/// parses `.rtf`, and decodes UTF-8 / UTF-16 / GB18030 (GBK) / Big5 / Shift-JIS / Latin-1 text
/// while rejecting binary payloads cleanly.
public enum DocumentExtractor {
    public enum DocumentKind: String, Sendable, Equatable {
        case docx
        case xlsx
        case pptx
        case epub
        case rtf
        case plainText
    }

    public struct ExtractedDocument: Equatable, Sendable {
        public let kind: DocumentKind
        public let text: String
        public let encodingName: String
        public let note: String?

        public init(kind: DocumentKind, text: String, encodingName: String, note: String? = nil) {
            self.kind = kind
            self.text = text
            self.encodingName = encodingName
            self.note = note
        }
    }

    public static let structuredExtensions: Set<String> = ["docx", "xlsx", "pptx", "epub", "rtf"]

    public static func isStructuredDocument(_ pathOrName: String) -> Bool {
        let ext = (pathOrName as NSString).pathExtension.lowercased()
        return structuredExtensions.contains(ext)
    }

    public static func extract(at url: URL, maxBytes: Int = 32 * 1024 * 1024) -> ExtractedDocument? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true,
              let size = values.fileSize, size <= maxBytes,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            return nil
        }
        return extract(data: data, fileName: url.lastPathComponent)
    }

    public static func extract(data: Data, fileName: String) -> ExtractedDocument? {
        let ext = (fileName as NSString).pathExtension.lowercased()
        switch ext {
        case "docx":
            if let text = extractDOCX(data) {
                return ExtractedDocument(kind: .docx, text: text, encodingName: "DOCX", note: "已从 Word 文档提取纯文本")
            }
            return nil
        case "xlsx":
            if let text = extractXLSX(data) {
                return ExtractedDocument(kind: .xlsx, text: text, encodingName: "XLSX", note: "已从 Excel 表格提取文本")
            }
            return nil
        case "pptx":
            if let text = extractPPTX(data) {
                return ExtractedDocument(kind: .pptx, text: text, encodingName: "PPTX", note: "已从演示文稿提取文本")
            }
            return nil
        case "epub":
            if let text = extractEPUB(data) {
                return ExtractedDocument(kind: .epub, text: text, encodingName: "EPUB", note: "已从电子书提取章节文本")
            }
            return nil
        case "rtf":
            if let text = extractRTF(data) {
                return ExtractedDocument(kind: .rtf, text: text, encodingName: "RTF", note: "已从 RTF 提取文本")
            }
            return nil
        default:
            guard let decoded = decodeText(data) else { return nil }
            let note = decoded.encodingName == "UTF-8" ? nil : "已按 \(decoded.encodingName) 编码读取"
            return ExtractedDocument(kind: .plainText, text: decoded.text, encodingName: decoded.encodingName, note: note)
        }
    }

    // MARK: - Multi-Encoding Plain Text Decoding (with Binary Guard)

    public static func decodeText(_ data: Data) -> (text: String, encodingName: String)? {
        if data.isEmpty { return ("", "UTF-8") }
        if looksLikeKnownBinary(data) { return nil }

        // 1. UTF-8 with BOM
        if data.count >= 3, data[data.startIndex] == 0xEF, data[data.startIndex + 1] == 0xBB, data[data.startIndex + 2] == 0xBF {
            if let s = String(data: data.dropFirst(3), encoding: .utf8),
               !s.unicodeScalars.contains(UnicodeScalar(0)),
               passesPrintableCheck(s) {
                return (normalizeLineEndings(s), "UTF-8")
            }
        }

        // 2. UTF-16 BOM (LE / BE) — valid UTF-16 requires an even byte count and no NUL scalars
        if data.count >= 2, data.count % 2 == 0 {
            let b0 = data[data.startIndex]
            let b1 = data[data.startIndex + 1]
            if (b0 == 0xFF && b1 == 0xFE) || (b0 == 0xFE && b1 == 0xFF) {
                if let s = String(data: data, encoding: .utf16),
                   !s.unicodeScalars.contains(UnicodeScalar(0)),
                   passesPrintableCheck(s) {
                    return (normalizeLineEndings(s), "UTF-16")
                }
            }
        }

        // Reject binary NUL bytes after checking UTF-16 BOM.
        let sampleLen = min(data.count, 8192)
        let sample = data.prefix(sampleLen)
        if sample.contains(0x00) {
            return nil
        }

        // 3. Strict UTF-8
        if let s = String(data: data, encoding: .utf8) {
            if passesPrintableCheck(s) {
                return (normalizeLineEndings(s), "UTF-8")
            }
            return nil
        }

        // 4. GB18030 (superset of GBK & GB2312) — most common legacy Chinese encoding
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        ))
        if let s = String(data: data, encoding: gb18030), passesPrintableCheck(s) {
            return (normalizeLineEndings(s), "GB18030")
        }

        // 5. Big5 (Traditional Chinese)
        let big5 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.big5.rawValue)
        ))
        if let s = String(data: data, encoding: big5), passesPrintableCheck(s) {
            return (normalizeLineEndings(s), "Big5")
        }

        // 6. Shift-JIS
        if let s = String(data: data, encoding: .shiftJIS), passesPrintableCheck(s) {
            return (normalizeLineEndings(s), "Shift-JIS")
        }

        // 7. ISO-8859-1 fallback only if overwhelmingly printable
        if let s = String(data: data, encoding: .isoLatin1), passesPrintableCheck(s, strict: true) {
            return (normalizeLineEndings(s), "ISO-8859-1")
        }

        return nil
    }

    private static func looksLikeKnownBinary(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        let b0 = data[data.startIndex]
        let b1 = data[data.startIndex + 1]
        let b2 = data[data.startIndex + 2]
        let b3 = data[data.startIndex + 3]
        // PNG, JPEG, GIF, PDF, ZIP, GZIP, ELF, Mach-O, SQLite
        if b0 == 0x89 && b1 == 0x50 && b2 == 0x4E && b3 == 0x47 { return true } // PNG
        if b0 == 0xFF && b1 == 0xD8 && b2 == 0xFF { return true } // JPEG
        if b0 == 0x25 && b1 == 0x50 && b2 == 0x44 && b3 == 0x46 { return true } // %PDF
        if b0 == 0x50 && b1 == 0x4B && (b2 == 0x03 || b2 == 0x05) { return true } // ZIP
        if b0 == 0x1F && b1 == 0x8B { return true } // GZIP
        if b0 == 0x7F && b1 == 0x45 && b2 == 0x4C && b3 == 0x46 { return true } // ELF
        if (b0 == 0xCF && b1 == 0xFA && b2 == 0xED && b3 == 0xFE)
            || (b0 == 0xFE && b1 == 0xED && b2 == 0xFA && b3 == 0xCF) { return true } // Mach-O
        if data.count >= 16, String(data: data.prefix(15), encoding: .ascii) == "SQLite format 3" { return true }
        return false
    }

    private static func passesPrintableCheck(_ text: String, strict: Bool = false) -> Bool {
        guard !text.isEmpty else { return true }
        var total = 0
        var badControl = 0
        for scalar in text.unicodeScalars.prefix(4096) {
            total += 1
            let v = scalar.value
            if v == 0xFFFD {
                badControl += 2
            } else if v < 0x20 && v != 0x09 && v != 0x0A && v != 0x0D && v != 0x0C {
                badControl += 1
            } else if strict && v >= 0x7F && v < 0xA0 {
                badControl += 1
            }
        }
        guard total > 0 else { return true }
        let ratio = Double(badControl) / Double(total)
        return ratio < (strict ? 0.02 : 0.08)
    }

    private static func normalizeLineEndings(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    // MARK: - DOCX Extraction

    private static func extractDOCX(_ data: Data) -> String? {
        guard let docXML = try? ArchiveReader.readEntry("word/document.xml", in: data, fileName: "doc.zip") else {
            return nil
        }
        let delegate = DocxXMLDelegate()
        let parser = XMLParser(data: docXML)
        parser.delegate = delegate
        guard parser.parse() else { return nil }
        var out = delegate.rendered.trimmingCharacters(in: .whitespacesAndNewlines)

        if let footXML = try? ArchiveReader.readEntry("word/footnotes.xml", in: data, fileName: "doc.zip") {
            let footDel = DocxXMLDelegate()
            let footParser = XMLParser(data: footXML)
            footParser.delegate = footDel
            if footParser.parse() {
                let footText = footDel.rendered.trimmingCharacters(in: .whitespacesAndNewlines)
                if !footText.isEmpty {
                    out += "\n\n---\n\n" + footText
                }
            }
        }
        return out
    }

    private final class DocxXMLDelegate: NSObject, XMLParserDelegate {
        private var blocks: [String] = []
        private var currentParagraph = ""
        private var headingLevel: Int?
        private var inTable = false
        private var currentTableRows: [[String]] = []
        private var currentRowCells: [String] = []
        private var currentCellParagraphs: [String] = []
        private var inText = false

        var rendered: String { blocks.joined(separator: "\n\n") }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let name = localName(elementName)
            switch name {
            case "tbl":
                inTable = true
                currentTableRows = []
            case "tr":
                if inTable { currentRowCells = [] }
            case "tc":
                if inTable { currentCellParagraphs = [] }
            case "p":
                currentParagraph = ""
                headingLevel = nil
            case "pStyle":
                if let val = attributeDict["w:val"] ?? attributeDict["val"] {
                    let lower = val.lowercased()
                    if lower.hasPrefix("heading"), let n = Int(lower.dropFirst(7)), (1...6).contains(n) {
                        headingLevel = n
                    } else if lower == "title" {
                        headingLevel = 1
                    }
                }
            case "t", "delText":
                inText = true
            case "tab":
                currentParagraph += "\t"
            case "br", "cr":
                currentParagraph += "\n"
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inText { currentParagraph += string }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let name = localName(elementName)
            switch name {
            case "t", "delText":
                inText = false
            case "p":
                let trimmed = currentParagraph.trimmingCharacters(in: .whitespacesAndNewlines)
                if inTable {
                    if !trimmed.isEmpty { currentCellParagraphs.append(trimmed) }
                } else if !trimmed.isEmpty {
                    if let level = headingLevel {
                        blocks.append(String(repeating: "#", count: level) + " " + trimmed)
                    } else {
                        blocks.append(trimmed)
                    }
                }
                currentParagraph = ""
                headingLevel = nil
            case "tc":
                if inTable {
                    let cell = currentCellParagraphs
                        .joined(separator: " ")
                        .replacingOccurrences(of: "|", with: "\\|")
                        .replacingOccurrences(of: "\n", with: " ")
                    currentRowCells.append(cell)
                    currentCellParagraphs = []
                }
            case "tr":
                if inTable, !currentRowCells.isEmpty {
                    currentTableRows.append(currentRowCells)
                    currentRowCells = []
                }
            case "tbl":
                if inTable, !currentTableRows.isEmpty {
                    blocks.append(formatMarkdownTable(currentTableRows))
                }
                inTable = false
                currentTableRows = []
            default:
                break
            }
        }
    }

    // MARK: - XLSX Extraction

    private static func extractXLSX(_ data: Data) -> String? {
        guard let listed = try? ArchiveReader.list(data: data, fileName: "book.zip") else { return nil }

        // 1. Shared strings table
        var sharedStrings: [String] = []
        if let ssData = try? ArchiveReader.readEntry("xl/sharedStrings.xml", in: data, fileName: "book.zip") {
            let ssDel = XlsxSharedStringsDelegate()
            let parser = XMLParser(data: ssData)
            parser.delegate = ssDel
            if parser.parse() { sharedStrings = ssDel.strings }
        }

        // 2. Discover sheet names and XML paths
        var sheetSpecs: [(name: String, path: String)] = []
        if let wbData = try? ArchiveReader.readEntry("xl/workbook.xml", in: data, fileName: "book.zip") {
            let wbDel = XlsxWorkbookDelegate()
            let wbParser = XMLParser(data: wbData)
            wbParser.delegate = wbDel
            _ = wbParser.parse()

            var relMap: [String: String] = [:]
            if let relData = try? ArchiveReader.readEntry("xl/_rels/workbook.xml.rels", in: data, fileName: "book.zip") {
                let relDel = XlsxRelsDelegate()
                let relParser = XMLParser(data: relData)
                relParser.delegate = relDel
                _ = relParser.parse()
                relMap = relDel.targets
            }
            for sheet in wbDel.sheets {
                if let rawTarget = relMap[sheet.relID] {
                    let cleanTarget = rawTarget.hasPrefix("/") ? String(rawTarget.dropFirst()) : (rawTarget.hasPrefix("xl/") ? rawTarget : "xl/" + rawTarget)
                    sheetSpecs.append((sheet.name, cleanTarget))
                }
            }
        }
        if sheetSpecs.isEmpty {
            let paths = listed.entries
                .map(\.path)
                .filter { $0.hasPrefix("xl/worksheets/sheet") && $0.hasSuffix(".xml") }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            for (idx, p) in paths.enumerated() {
                sheetSpecs.append(("工作表 \(idx + 1)", p))
            }
        }
        guard !sheetSpecs.isEmpty else { return nil }

        var sections: [String] = []
        for spec in sheetSpecs.prefix(24) {
            guard let xml = try? ArchiveReader.readEntry(spec.path, in: data, fileName: "book.zip") else { continue }
            let del = XlsxSheetDelegate(sharedStrings: sharedStrings)
            let parser = XMLParser(data: xml)
            parser.delegate = del
            guard parser.parse(), !del.rows.isEmpty else { continue }
            var section = "## \(spec.name)\n\n"
            let capped = Array(del.rows.prefix(500))
            if capped.count <= 80 && (capped.map(\.count).max() ?? 0) <= 12 {
                section += formatMarkdownTable(capped)
            } else {
                section += capped.map { $0.joined(separator: "\t") }.joined(separator: "\n")
                if del.rows.count > capped.count {
                    section += "\n……共 \(del.rows.count) 行（已展示前 \(capped.count) 行）"
                }
            }
            sections.append(section)
        }
        guard !sections.isEmpty else { return nil }
        return sections.joined(separator: "\n\n")
    }

    private final class XlsxSharedStringsDelegate: NSObject, XMLParserDelegate {
        var strings: [String] = []
        private var current = ""
        private var inSI = false
        private var inT = false

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let name = localName(elementName)
            if name == "si" { inSI = true; current = "" }
            else if name == "t" && inSI { inT = true }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inT { current += string }
        }
        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let name = localName(elementName)
            if name == "t" { inT = false }
            else if name == "si" { strings.append(current); current = ""; inSI = false }
        }
    }

    private final class XlsxWorkbookDelegate: NSObject, XMLParserDelegate {
        var sheets: [(name: String, relID: String)] = []
        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            if localName(elementName) == "sheet",
               let name = attributeDict["name"],
               let rel = attributeDict["r:id"] ?? attributeDict["id"] {
                sheets.append((name, rel))
            }
        }
    }

    private final class XlsxRelsDelegate: NSObject, XMLParserDelegate {
        var targets: [String: String] = [:]
        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            if localName(elementName) == "Relationship",
               let id = attributeDict["Id"],
               let target = attributeDict["Target"] {
                targets[id] = target
            }
        }
    }

    private final class XlsxSheetDelegate: NSObject, XMLParserDelegate {
        let sharedStrings: [String]
        var rows: [[String]] = []
        private var currentRow: [Int: String] = [:]
        private var maxColInRow = -1
        private var currentCellCol = 0
        private var currentCellType = ""
        private var currentValue = ""
        private var inValue = false
        private var inInlineText = false

        init(sharedStrings: [String]) { self.sharedStrings = sharedStrings }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let name = localName(elementName)
            switch name {
            case "row":
                currentRow = [:]
                maxColInRow = -1
                currentCellCol = 0
            case "c":
                if let ref = attributeDict["r"], let col = Self.columnIndex(fromCellRef: ref) {
                    currentCellCol = col
                }
                currentCellType = attributeDict["t"] ?? ""
                currentValue = ""
            case "v":
                inValue = true
            case "t":
                inInlineText = true
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inValue || inInlineText { currentValue += string }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let name = localName(elementName)
            switch name {
            case "v":
                inValue = false
            case "t":
                inInlineText = false
            case "c":
                var resolved = currentValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if currentCellType == "s", let idx = Int(resolved), idx >= 0, idx < sharedStrings.count {
                    resolved = sharedStrings[idx]
                } else if currentCellType == "b" {
                    resolved = resolved == "1" ? "TRUE" : "FALSE"
                }
                if !resolved.isEmpty {
                    currentRow[currentCellCol] = resolved.replacingOccurrences(of: "\n", with: " ")
                    maxColInRow = max(maxColInRow, currentCellCol)
                }
                currentCellCol += 1
            case "row":
                if maxColInRow >= 0 {
                    let cappedCols = min(maxColInRow + 1, 64)
                    var line = [String](repeating: "", count: cappedCols)
                    for (col, val) in currentRow where col < cappedCols {
                        line[col] = val
                    }
                    rows.append(line)
                }
            default:
                break
            }
        }

        private static func columnIndex(fromCellRef ref: String) -> Int? {
            var value = 0
            var found = false
            for ch in ref.uppercased().utf8 {
                if ch >= 65 && ch <= 90 {
                    value = value * 26 + Int(ch - 64)
                    found = true
                } else {
                    break
                }
            }
            return found ? (value - 1) : nil
        }
    }

    // MARK: - PPTX Extraction

    private static func extractPPTX(_ data: Data) -> String? {
        guard let listed = try? ArchiveReader.list(data: data, fileName: "deck.zip") else { return nil }
        let slidePaths = listed.entries
            .map(\.path)
            .filter { $0.hasPrefix("ppt/slides/slide") && $0.hasSuffix(".xml") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        guard !slidePaths.isEmpty else { return nil }

        var slides: [String] = []
        for (idx, path) in slidePaths.prefix(200).enumerated() {
            guard let xml = try? ArchiveReader.readEntry(path, in: data, fileName: "deck.zip") else { continue }
            let del = PptxSlideDelegate()
            let parser = XMLParser(data: xml)
            parser.delegate = del
            if parser.parse() {
                let text = del.paragraphs.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    slides.append("## 第 \(idx + 1) 页\n\n" + text)
                }
            }
        }
        guard !slides.isEmpty else { return nil }
        return slides.joined(separator: "\n\n")
    }

    private final class PptxSlideDelegate: NSObject, XMLParserDelegate {
        var paragraphs: [String] = []
        private var current = ""
        private var inText = false

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let name = localName(elementName)
            if name == "p" { current = "" }
            else if name == "t" { inText = true }
            else if name == "br" { current += "\n" }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inText { current += string }
        }
        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let name = localName(elementName)
            if name == "t" { inText = false }
            else if name == "p" {
                let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { paragraphs.append(trimmed) }
                current = ""
            }
        }
    }

    // MARK: - EPUB Extraction

    private static func extractEPUB(_ data: Data) -> String? {
        guard let listed = try? ArchiveReader.list(data: data, fileName: "book.zip") else { return nil }
        var chapterPaths: [String] = []

        if let containerXML = try? ArchiveReader.readEntry("META-INF/container.xml", in: data, fileName: "book.zip") {
            let containerDel = EpubContainerDelegate()
            let p = XMLParser(data: containerXML)
            p.delegate = containerDel
            if p.parse(), let opfPath = containerDel.rootfilePath,
               let opfData = try? ArchiveReader.readEntry(opfPath, in: data, fileName: "book.zip") {
                let opfDir = (opfPath as NSString).deletingLastPathComponent
                let opfDel = EpubOpfDelegate()
                let opfParser = XMLParser(data: opfData)
                opfParser.delegate = opfDel
                if opfParser.parse() {
                    for idref in opfDel.spineIDs {
                        if let href = opfDel.manifest[idref] {
                            let decodedHref = href.removingPercentEncoding ?? href
                            let joined = opfDir.isEmpty ? decodedHref : "\(opfDir)/\(decodedHref)"
                            chapterPaths.append(joined)
                        }
                    }
                }
            }
        }

        if chapterPaths.isEmpty {
            chapterPaths = listed.entries
                .map(\.path)
                .filter {
                    let lower = $0.lowercased()
                    return lower.hasSuffix(".xhtml") || lower.hasSuffix(".html") || lower.hasSuffix(".htm")
                }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }
        guard !chapterPaths.isEmpty else { return nil }

        var parts: [String] = []
        var totalChars = 0
        for path in chapterPaths.prefix(120) {
            guard let chapterData = try? ArchiveReader.readEntry(path, in: data, fileName: "book.zip"),
                  let html = decodeText(chapterData)?.text else { continue }
            let clean = stripHTMLToPlainText(html).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            parts.append(clean)
            totalChars += clean.count
            if totalChars > 2_000_000 { break }
        }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: "\n\n---\n\n")
    }

    private final class EpubContainerDelegate: NSObject, XMLParserDelegate {
        var rootfilePath: String?
        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            if localName(elementName) == "rootfile", let path = attributeDict["full-path"], !path.isEmpty {
                rootfilePath = path
            }
        }
    }

    private final class EpubOpfDelegate: NSObject, XMLParserDelegate {
        var manifest: [String: String] = [:]
        var spineIDs: [String] = []
        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let name = localName(elementName)
            if name == "item", let id = attributeDict["id"], let href = attributeDict["href"] {
                manifest[id] = href
            } else if name == "itemref", let idref = attributeDict["idref"] {
                spineIDs.append(idref)
            }
        }
    }

    // MARK: - Pure-Swift RTF Extractor

    private static func extractRTF(_ data: Data) -> String? {
        guard let source = String(data: data, encoding: .isoLatin1) ?? String(data: data, encoding: .utf8),
              source.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{\\rtf") else {
            return nil
        }

        let skipDestinations: Set<String> = [
            "fonttbl", "colortbl", "stylesheet", "info", "pict", "object",
            "header", "footer", "headerl", "headerr", "footerl", "footerr",
            "listtable", "listoverridetable", "revtbl", "generator", "themedata",
            "colorschememapping", "latentstyles", "datastore", "xmlnstbl",
        ]

        let bytes = Array(source.utf8)
        let count = bytes.count
        var i = 0
        var stack: [(uc: Int, skip: Bool)] = [(1, false)]
        var hexBuffer: [UInt8] = []
        var out = ""

        func flushHex() {
            guard !hexBuffer.isEmpty else { return }
            let d = Data(hexBuffer)
            hexBuffer.removeAll(keepingCapacity: true)
            let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            ))
            if let s = String(data: d, encoding: gb18030) ?? String(data: d, encoding: .windowsCP1252) ?? String(data: d, encoding: .isoLatin1) {
                out += s
            }
        }

        while i < count {
            let b = bytes[i]
            let current = stack.last ?? (1, false)
            if b == UInt8(ascii: "{") {
                flushHex()
                stack.append(current)
                i += 1
                continue
            }
            if b == UInt8(ascii: "}") {
                flushHex()
                if stack.count > 1 { stack.removeLast() }
                i += 1
                continue
            }
            if b == UInt8(ascii: "\r") || b == UInt8(ascii: "\n") {
                i += 1
                continue
            }
            if b == UInt8(ascii: "\\") {
                i += 1
                guard i < count else { break }
                let next = bytes[i]
                if next == UInt8(ascii: "*") {
                    // Ignorable destination group `\*`
                    flushHex()
                    if !stack.isEmpty { stack[stack.count - 1].skip = true }
                    i += 1
                    continue
                }
                if next == UInt8(ascii: "'") {
                    i += 1
                    if i + 1 < count,
                       let h1 = hexDigitValue(bytes[i]),
                       let h2 = hexDigitValue(bytes[i + 1]) {
                        if !current.skip {
                            hexBuffer.append(UInt8((h1 << 4) | h2))
                        }
                        i += 2
                    }
                    continue
                }
                flushHex()
                if next == UInt8(ascii: "\\") || next == UInt8(ascii: "{") || next == UInt8(ascii: "}") {
                    if !current.skip { out.append(Character(UnicodeScalar(next))) }
                    i += 1
                    continue
                }
                if next == UInt8(ascii: "~") {
                    if !current.skip { out.append(" ") }
                    i += 1
                    continue
                }
                if next == UInt8(ascii: "\n") || next == UInt8(ascii: "\r") {
                    if !current.skip { out.append("\n") }
                    i += 1
                    continue
                }
                // Parse control word + optional signed numeric parameter
                var word = ""
                while i < count && isASCIIAlpha(bytes[i]) {
                    word.append(Character(UnicodeScalar(bytes[i])))
                    i += 1
                }
                var sign = 1
                var hasNum = false
                var num = 0
                if i < count && bytes[i] == UInt8(ascii: "-") {
                    sign = -1
                    i += 1
                }
                while i < count && bytes[i] >= UInt8(ascii: "0") && bytes[i] <= UInt8(ascii: "9") {
                    hasNum = true
                    num = num * 10 + Int(bytes[i] - UInt8(ascii: "0"))
                    i += 1
                }
                let param = hasNum ? sign * num : nil
                if i < count && bytes[i] == UInt8(ascii: " ") { i += 1 }

                if skipDestinations.contains(word) {
                    if !stack.isEmpty { stack[stack.count - 1].skip = true }
                    continue
                }
                if word == "uc", let param, param >= 0, !stack.isEmpty {
                    stack[stack.count - 1].uc = param
                    continue
                }
                if current.skip { continue }

                switch word {
                case "par", "line":
                    out.append("\n")
                case "tab":
                    out.append("\t")
                case "u":
                    if let param {
                        let code = param < 0 ? (65536 + param) : param
                        if let scalar = UnicodeScalar(code) {
                            out.append(Character(scalar))
                        }
                        // Skip `uc` fallback characters after `\uN`
                        var toSkip = current.uc
                        while toSkip > 0 && i < count {
                            if bytes[i] == UInt8(ascii: "\\"), i + 1 < count, bytes[i + 1] == UInt8(ascii: "'") {
                                i = min(count, i + 4)
                            } else if bytes[i] == UInt8(ascii: "{") || bytes[i] == UInt8(ascii: "}") {
                                break
                            } else {
                                i += 1
                            }
                            toSkip -= 1
                        }
                    }
                default:
                    break
                }
                continue
            }

            flushHex()
            if !current.skip {
                out.append(Character(UnicodeScalar(b)))
            }
            i += 1
        }
        flushHex()
        let cleaned = out
            .replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned
    }

    // MARK: - Formatting & XML/HTML Utilities

    private static func localName(_ elementName: String) -> String {
        if let colon = elementName.lastIndex(of: ":") {
            return String(elementName[elementName.index(after: colon)...])
        }
        return elementName
    }

    private static func formatMarkdownTable(_ rows: [[String]]) -> String {
        let cols = max(1, rows.map(\.count).max() ?? 1)
        func pad(_ row: [String]) -> String {
            let cells = (0..<cols).map { idx -> String in
                idx < row.count ? row[idx].replacingOccurrences(of: "|", with: "\\|") : ""
            }
            return "| " + cells.joined(separator: " | ") + " |"
        }
        guard let first = rows.first else { return "" }
        var lines = [pad(first)]
        lines.append("| " + Array(repeating: "---", count: cols).joined(separator: " | ") + " |")
        for row in rows.dropFirst() {
            lines.append(pad(row))
        }
        return lines.joined(separator: "\n")
    }

    private static func stripHTMLToPlainText(_ html: String) -> String {
        var s = html
        s = s.replacingOccurrences(of: #"(?is)<(script|style|head)[^>]*>.*?</\1>"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?i)<br\s*/?>"#, with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?i)</(p|div|h[1-6]|li|tr|blockquote|section|article)>"#, with: "\n\n", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?s)<[^>]+>"#, with: "", options: .regularExpression)
        let entities: [(String, String)] = [
            ("&nbsp;", " "), ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"),
            ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"),
            ("&mdash;", "—"), ("&ndash;", "–"), ("&hellip;", "…"),
        ]
        for (entity, replacement) in entities {
            s = s.replacingOccurrences(of: entity, with: replacement)
        }
        // Numeric HTML entities like &#160; or &#x2014;
        if let regex = try? NSRegularExpression(pattern: #"&#(x?[0-9a-fA-F]+);"#) {
            let ns = s as NSString
            let matches = regex.matches(in: s, range: NSRange(location: 0, length: ns.length))
            if !matches.isEmpty {
                var mutable = s
                for match in matches.reversed() {
                    let token = ns.substring(with: match.range(at: 1))
                    let scalarVal: UInt32?
                    if token.hasPrefix("x") || token.hasPrefix("X") {
                        scalarVal = UInt32(token.dropFirst(), radix: 16)
                    } else {
                        scalarVal = UInt32(token, radix: 10)
                    }
                    if let v = scalarVal, let scalar = UnicodeScalar(v),
                       let swiftRange = Range(match.range, in: mutable) {
                        mutable.replaceSubrange(swiftRange, with: String(scalar))
                    }
                }
                s = mutable
            }
        }
        s = s.replacingOccurrences(of: #"[ \t]+\n"#, with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        return s
    }

    private static func hexDigitValue(_ b: UInt8) -> Int? {
        if b >= 48 && b <= 57 { return Int(b - 48) }
        if b >= 65 && b <= 70 { return Int(b - 55) }
        if b >= 97 && b <= 102 { return Int(b - 87) }
        return nil
    }

    private static func isASCIIAlpha(_ b: UInt8) -> Bool {
        (b >= 65 && b <= 90) || (b >= 97 && b <= 122)
    }
}
