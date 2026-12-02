import Craft
import Foundation
import XCTest
import zlib

final class ArchiveReaderAndDocumentExtractorTests: XCTestCase {
    // MARK: - Minimal Synthetic Builders for Tests

    private func makeTarEntry(path: String, data: Data = Data(), typeFlag: UInt8 = UInt8(ascii: "0"), linkTarget: String = "") -> Data {
        var header = Data(count: 512)
        func writeString(_ str: String, at offset: Int, maxLen: Int) {
            let bytes = Array(str.utf8.prefix(maxLen))
            for (i, b) in bytes.enumerated() { header[offset + i] = b }
        }
        writeString(path, at: 0, maxLen: 100)
        writeString("0000644\0", at: 100, maxLen: 8)
        writeString("0000000\0", at: 108, maxLen: 8)
        writeString("0000000\0", at: 116, maxLen: 8)
        writeString(String(format: "%011o\0", data.count), at: 124, maxLen: 12)
        writeString(String(format: "%011o\0", 1_700_000_000), at: 136, maxLen: 12)
        for i in 148..<156 { header[i] = 32 }
        header[156] = typeFlag
        if !linkTarget.isEmpty {
            writeString(linkTarget, at: 157, maxLen: 100)
        }
        writeString("ustar\0", at: 257, maxLen: 6)
        writeString("00", at: 263, maxLen: 2)
        var sum: UInt64 = 0
        for b in header { sum += UInt64(b) }
        writeString(String(format: "%06o\0 ", sum), at: 148, maxLen: 8)

        var out = header
        out.append(data)
        let rem = data.count % 512
        if rem != 0 {
            out.append(Data(count: 512 - rem))
        }
        return out
    }

    private func gzipCompress(_ raw: Data) -> Data {
        var stream = z_stream()
        deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, MAX_WBITS + 16, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        defer { deflateEnd(&stream) }
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 16384)
        let bufSize = buf.count
        raw.withUnsafeBytes { rawBuf in
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: rawBuf.bindMemory(to: Bytef.self).baseAddress!)
            stream.avail_in = uInt(raw.count)
            var status: Int32 = Z_OK
            repeat {
                var written = 0
                buf.withUnsafeMutableBytes { outBuf in
                    stream.next_out = outBuf.bindMemory(to: Bytef.self).baseAddress!
                    stream.avail_out = uInt(bufSize)
                    status = deflate(&stream, Z_FINISH)
                    written = bufSize - Int(stream.avail_out)
                }
                if written > 0 { out.append(contentsOf: buf[0..<written]) }
            } while status == Z_OK
        }
        return out
    }

    private func makeStoredZip(entries: [(name: String, data: Data, isSymlink: Bool)]) -> Data {
        var body = Data()
        var central = Data()
        func appendU16(_ d: inout Data, _ v: UInt16) {
            d.append(UInt8(v & 0xFF))
            d.append(UInt8((v >> 8) & 0xFF))
        }
        func appendU32(_ d: inout Data, _ v: UInt32) {
            d.append(UInt8(v & 0xFF))
            d.append(UInt8((v >> 8) & 0xFF))
            d.append(UInt8((v >> 16) & 0xFF))
            d.append(UInt8((v >> 24) & 0xFF))
        }
        for item in entries {
            let offset = UInt32(body.count)
            let nameData = Data(item.name.utf8)
            let size = UInt32(item.data.count)
            let crc = UInt32(item.data.withUnsafeBytes { ptr in
                crc32(0, ptr.bindMemory(to: Bytef.self).baseAddress, uInt(item.data.count))
            })

            appendU32(&body, 0x04034b50)
            appendU16(&body, 20)
            appendU16(&body, 0x0800)
            appendU16(&body, 0) // store
            appendU16(&body, 0)
            appendU16(&body, 0)
            appendU32(&body, crc)
            appendU32(&body, size)
            appendU32(&body, size)
            appendU16(&body, UInt16(nameData.count))
            appendU16(&body, 0)
            body.append(nameData)
            body.append(item.data)

            appendU32(&central, 0x02014b50)
            appendU16(&central, (3 << 8) | 20) // Unix creator
            appendU16(&central, 20)
            appendU16(&central, 0x0800)
            appendU16(&central, 0)
            appendU16(&central, 0)
            appendU16(&central, 0)
            appendU32(&central, crc)
            appendU32(&central, size)
            appendU32(&central, size)
            appendU16(&central, UInt16(nameData.count))
            appendU16(&central, 0)
            appendU16(&central, 0)
            appendU16(&central, 0)
            appendU16(&central, 0)
            let extAttr: UInt32 = item.isSymlink ? (0xA1FF << 16) : (0x81A4 << 16)
            appendU32(&central, extAttr)
            appendU32(&central, offset)
            central.append(nameData)
        }
        let cdOffset = UInt32(body.count)
        let cdSize = UInt32(central.count)
        var zip = body
        zip.append(central)
        appendU32(&zip, 0x06054b50)
        appendU16(&zip, 0)
        appendU16(&zip, 0)
        appendU16(&zip, UInt16(entries.count))
        appendU16(&zip, UInt16(entries.count))
        appendU32(&zip, cdSize)
        appendU32(&zip, cdOffset)
        appendU16(&zip, 0)
        return zip
    }

    // MARK: - ArchiveReader Tests

    func testTarGzListsReadsAndSkipsExternalSymlinkSafely() throws {
        var tar = Data()
        tar.append(makeTarEntry(path: "01-README.md", data: Data("# Migration\nHello Clio".utf8)))
        tar.append(makeTarEntry(path: "08-SKILLS/web-search-ex-skill", typeFlag: UInt8(ascii: "2"), linkTarget: "/root/skills/web-search-ex-skill"))
        tar.append(makeTarEntry(path: "08-SKILLS/writer/SKILL.md", data: Data("# Writer\nHelp write prose".utf8)))
        tar.append(Data(count: 1024))
        let tgz = gzipCompress(tar)

        let listed = try ArchiveReader.list(data: tgz, fileName: "migration-20261129.tar.gz")
        XCTAssertEqual(listed.format, .tarGz)
        XCTAssertEqual(listed.entries.count, 3)
        XCTAssertTrue(listed.entries.contains { $0.path == "08-SKILLS/web-search-ex-skill" && $0.isLink })

        let readme = try ArchiveReader.readEntry("01-README.md", in: tgz, fileName: "migration-20261129.tar.gz")
        XCTAssertEqual(String(data: readme, encoding: .utf8), "# Migration\nHello Clio")

        XCTAssertThrowsError(try ArchiveReader.readEntry("08-SKILLS/web-search-ex-skill", in: tgz, fileName: "migration-20261129.tar.gz"))

        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("clio-tar-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dest) }
        let report = try ArchiveReader.extract(data: tgz, fileName: "migration-20261129.tar.gz", to: dest)
        XCTAssertEqual(report.extractedFiles.sorted(), ["01-README.md", "08-SKILLS/writer/SKILL.md"])
        XCTAssertEqual(report.skippedLinks.count, 1)
        XCTAssertEqual(report.skippedLinks[0].path, "08-SKILLS/web-search-ex-skill")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dest.appendingPathComponent("08-SKILLS/web-search-ex-skill").path))
    }

    func testArchiveRejectsPathTraversalAndEnforcesUncompressedLimit() throws {
        var evilTar = Data()
        evilTar.append(makeTarEntry(path: "../escape.txt", data: Data("nope".utf8)))
        evilTar.append(Data(count: 1024))
        XCTAssertThrowsError(try ArchiveReader.list(data: evilTar, fileName: "evil.tar"))

        let big = Data(repeating: 0x41, count: 20_000)
        let gz = gzipCompress(big)
        let tight = ArchiveReader.Limits(maxCompressedBytes: 64_000, maxUncompressedTotalBytes: 4_096, maxSingleFileBytes: 4_096, maxEntryCount: 10)
        XCTAssertThrowsError(try ArchiveReader.list(data: gz, fileName: "bomb.txt.gz", limits: tight))
    }

    func testExtractionDoesNotOverwriteExistingDestination() throws {
        let parent = try makeExtractionTestDirectory()
        defer { try? FileManager.default.removeItem(at: parent) }
        let destination = parent.appendingPathComponent("existing", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let file = destination.appendingPathComponent("report.txt")
        let original = Data("original".utf8)
        try original.write(to: file)

        let archive = gzipCompress(Data("replacement".utf8))
        XCTAssertThrowsError(try ArchiveReader.extract(data: archive, fileName: "report.txt.gz", to: destination))
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    func testFailedExtractionDoesNotLeavePartiallyWrittenFiles() throws {
        let parent = try makeExtractionTestDirectory()
        defer { try? FileManager.default.removeItem(at: parent) }
        let destination = parent.appendingPathComponent("output", isDirectory: true)
        var archive = makeTarEntry(path: "first.txt", data: Data("first".utf8))
        archive.append(makeTarEntry(path: "first.txt/second.txt", data: Data("second".utf8)))
        archive.append(Data(count: 1024))

        XCTAssertThrowsError(try ArchiveReader.extract(data: archive, fileName: "archive.tar", to: destination))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty)
    }

    private func makeExtractionTestDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("clio-extract-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }

    // MARK: - DocumentExtractor Tests

    func testDocumentExtractorHandlesDOCXXLSXPPTXEPUBRTFAndGBK() throws {
        // 1. DOCX
        let docxXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:body>
            <w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>项目方案</w:t></w:r></w:p>
            <w:p><w:r><w:t>第一段正文。</w:t></w:r></w:p>
          </w:body>
        </w:document>
        """
        let docxData = makeStoredZip(entries: [("word/document.xml", Data(docxXML.utf8), false)])
        let docx = try XCTUnwrap(DocumentExtractor.extract(data: docxData, fileName: "plan.docx"))
        XCTAssertEqual(docx.kind, .docx)
        XCTAssertTrue(docx.text.contains("# 项目方案"))
        XCTAssertTrue(docx.text.contains("第一段正文。"))

        // 2. XLSX
        let ssXML = "<sst><si><t>股票</t></si><si><t>亚翔集成</t></si></sst>"
        let sheetXML = "<worksheet><sheetData><row r=\"1\"><c r=\"A1\" t=\"s\"><v>0</v></c><c r=\"B1\"><v>5</v></c></row><row r=\"2\"><c r=\"A2\" t=\"s\"><v>1</v></c><c r=\"B2\"><v>98.5</v></c></row></sheetData></worksheet>"
        let xlsxData = makeStoredZip(entries: [
            ("xl/sharedStrings.xml", Data(ssXML.utf8), false),
            ("xl/worksheets/sheet1.xml", Data(sheetXML.utf8), false),
        ])
        let xlsx = try XCTUnwrap(DocumentExtractor.extract(data: xlsxData, fileName: "data.xlsx"))
        XCTAssertEqual(xlsx.kind, .xlsx)
        XCTAssertTrue(xlsx.text.contains("亚翔集成"))
        XCTAssertTrue(xlsx.text.contains("98.5"))

        // 3. PPTX
        let slideXML = "<p:sld xmlns:p=\"p\" xmlns:a=\"a\"><p:cSld><p:spTree><p:sp><p:txBody><a:p><a:r><a:t>季度汇报</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:sld>"
        let pptxData = makeStoredZip(entries: [("ppt/slides/slide1.xml", Data(slideXML.utf8), false)])
        let pptx = try XCTUnwrap(DocumentExtractor.extract(data: pptxData, fileName: "deck.pptx"))
        XCTAssertEqual(pptx.kind, .pptx)
        XCTAssertTrue(pptx.text.contains("季度汇报"))

        // 4. EPUB
        let containerXML = "<container><rootfiles><rootfile full-path=\"OEBPS/content.opf\"/></rootfiles></container>"
        let opfXML = "<package><manifest><item id=\"c1\" href=\"ch1.xhtml\"/></manifest><spine><itemref idref=\"c1\"/></spine></package>"
        let ch1HTML = "<html><body><h1>第一章</h1><p>纸墨书案。</p></body></html>"
        let epubData = makeStoredZip(entries: [
            ("META-INF/container.xml", Data(containerXML.utf8), false),
            ("OEBPS/content.opf", Data(opfXML.utf8), false),
            ("OEBPS/ch1.xhtml", Data(ch1HTML.utf8), false),
        ])
        let epub = try XCTUnwrap(DocumentExtractor.extract(data: epubData, fileName: "book.epub"))
        XCTAssertEqual(epub.kind, .epub)
        XCTAssertTrue(epub.text.contains("第一章"))
        XCTAssertTrue(epub.text.contains("纸墨书案。"))

        // 5. RTF
        let rtfRaw = Data("{\\rtf1\\ansi{\\fonttbl{\\f0 Helvetica;}}Hello \\u20013?\\u25991?\\par Line 2}".utf8)
        let rtf = try XCTUnwrap(DocumentExtractor.extract(data: rtfRaw, fileName: "note.rtf"))
        XCTAssertEqual(rtf.kind, .rtf)
        XCTAssertTrue(rtf.text.contains("Hello 中文"))
        XCTAssertTrue(rtf.text.contains("Line 2"))

        // 6. GB18030 / GBK text
        let gbEncoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        ))
        let gbkData = try XCTUnwrap("中文 GBK 编码测试文件，保证不乱码。".data(using: gbEncoding))
        let decoded = try XCTUnwrap(DocumentExtractor.extract(data: gbkData, fileName: "legacy.txt"))
        XCTAssertEqual(decoded.encodingName, "GB18030")
        XCTAssertEqual(decoded.text, "中文 GBK 编码测试文件，保证不乱码。")

        // 7. UTF-16 with BOM vs binary payloads masquerading as UTF-16 BOM
        let utf16Data = try XCTUnwrap("UTF-16 中文文档".data(using: .utf16))
        let utf16Decoded = try XCTUnwrap(DocumentExtractor.extract(data: utf16Data, fileName: "utf16.txt"))
        XCTAssertEqual(utf16Decoded.encodingName, "UTF-16")
        XCTAssertEqual(utf16Decoded.text, "UTF-16 中文文档")

        // 8. Binary rejection (PNG header, truncated odd-length BOM+NUL, BOM+NUL code unit)
        let pngHeader = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00])
        XCTAssertNil(DocumentExtractor.decodeText(pngHeader))
        XCTAssertNil(DocumentExtractor.decodeText(Data([0xFF, 0xFE, 0x00])))
        XCTAssertNil(DocumentExtractor.decodeText(Data([0xFF, 0xFE, 0x00, 0x00])))
    }
}
