import AgentKit
import Craft
import CoreText
import UIKit
import XCTest
import ZIPFoundation
@testable import Clio

@MainActor
final class FileImportPipelineTests: XCTestCase {
    private var tempRoot: URL!
    private var importedCleanups: [URL] = []

    override func setUp() async throws {
        try await super.setUp()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("clio-file-import-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        importedCleanups = []
    }

    override func tearDown() async throws {
        for url in importedCleanups {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: url.appendingPathExtension("txt"))
        }
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        try await super.tearDown()
    }

    // MARK: - Helpers to build real valid TXT / PDF / DOCX / XLSX / PPTX / ZIP fixtures

    private func makeZIP(at url: URL, entries: [String: String]) throws {
        let archive = try Archive(url: url, accessMode: .create)
        for (path, body) in entries {
            let data = Data(body.utf8)
            try archive.addEntry(
                with: path,
                type: .file,
                uncompressedSize: Int64(data.count),
                compressionMethod: .deflate
            ) { position, size in
                let start = Int(position)
                let end = min(data.count, start + size)
                return data.subdata(in: start..<end)
            }
        }
    }

    private func makePDF(at url: URL, text: String) throws {
        // Build a spec-compliant PDF 1.4 using Base-14 Helvetica so PDFKit extracts text losslessly on all simulators.
        let escaped = text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "(", with: "\\(")
            .replacingOccurrences(of: ")", with: "\\)")
        let stream = "BT /F1 14 Tf 36 700 Td (\(escaped)) Tj ET\n"
        let streamLen = Data(stream.utf8).count
        let objects: [String] = [
            "1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n",
            "2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n",
            "3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>\nendobj\n",
            "4 0 obj\n<< /Length \(streamLen) >>\nstream\n\(stream)endstream\nendobj\n",
            "5 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>\nendobj\n",
        ]
        var data = Data("%PDF-1.4\n".utf8)
        var offsets: [Int] = []
        for obj in objects {
            offsets.append(data.count)
            data.append(Data(obj.utf8))
        }
        let xrefStart = data.count
        var xref = "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for off in offsets {
            xref += String(format: "%010d 00000 n \n", off)
        }
        xref += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xrefStart)\n%%EOF\n"
        data.append(Data(xref.utf8))
        try data.write(to: url, options: .atomic)
    }

    private func makeDOCX(at url: URL, paragraph: String) throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:body><w:p><w:r><w:t>\(paragraph)</w:t></w:r></w:p></w:body>
        </w:document>
        """
        try makeZIP(at: url, entries: ["word/document.xml": xml])
    }

    private func makeXLSX(at url: URL, cellText: String) throws {
        let sharedStrings = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="1" uniqueCount="1">
          <si><t>\(cellText)</t></si>
        </sst>
        """
        let workbook = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <sheets><sheet name="Summary" sheetId="1" r:id="rId1"/></sheets>
        </workbook>
        """
        let rels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
        </Relationships>
        """
        let sheet = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData><row r="1"><c r="A1" t="s"><v>0</v></c></row></sheetData>
        </worksheet>
        """
        try makeZIP(at: url, entries: [
            "xl/sharedStrings.xml": sharedStrings,
            "xl/workbook.xml": workbook,
            "xl/_rels/workbook.xml.rels": rels,
            "xl/worksheets/sheet1.xml": sheet,
        ])
    }

    private func makePPTX(at url: URL, slideText: String) throws {
        let slide = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <p:sld xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">
          <p:cSld><p:spTree><p:sp><p:txBody><a:p><a:r><a:t>\(slideText)</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld>
        </p:sld>
        """
        try makeZIP(at: url, entries: ["ppt/slides/slide1.xml": slide])
    }

    // MARK: - 1. Full 6-Format End-to-End Closed Loop (Import -> Disk -> AI Read)

    func testAllSixDocumentFormatsImportPersistAndAreReadableByAITools() throws {
        let tag = String(UUID().uuidString.prefix(8))
        let txtURL = tempRoot.appendingPathComponent("note-\(tag).txt")
        let pdfURL = tempRoot.appendingPathComponent("report-\(tag).pdf")
        let docxURL = tempRoot.appendingPathComponent("spec-\(tag).docx")
        let xlsxURL = tempRoot.appendingPathComponent("budget-\(tag).xlsx")
        let pptxURL = tempRoot.appendingPathComponent("deck-\(tag).pptx")
        let zipURL = tempRoot.appendingPathComponent("bundle-\(tag).zip")

        try Data("TXT_MARKER_\(tag) 你好世界".utf8).write(to: txtURL)
        try makePDF(at: pdfURL, text: "PDF_MARKER_\(tag)")
        try makeDOCX(at: docxURL, paragraph: "DOCX_MARKER_\(tag)")
        try makeXLSX(at: xlsxURL, cellText: "XLSX_MARKER_\(tag)")
        try makePPTX(at: pptxURL, slideText: "PPTX_MARKER_\(tag)")
        try makeZIP(at: zipURL, entries: ["inside/hello.txt": "ZIP_MARKER_\(tag)"])

        let leases = [txtURL, pdfURL, docxURL, xlsxURL, pptxURL, zipURL].map(InboxImport.ScopedLease.init)
        let outcome = InboxImport.importBatch(
            leases: leases,
            opID: FileImportDiag.newOpID(),
            source: .formal
        )

        XCTAssertEqual(outcome.imported.count, 6)
        XCTAssertTrue(outcome.failed.isEmpty)
        for lease in leases {
            XCTAssertFalse(lease.isActive, "ScopedLease must be released after import")
        }

        for item in outcome.imported {
            guard let resolved = Workspace.resolve(item.relativePath) else {
                XCTFail("Imported path did not resolve inside Workspace: \(item.relativePath)")
                continue
            }
            importedCleanups.append(resolved)
            XCTAssertTrue(FileManager.default.fileExists(atPath: resolved.path))
            XCTAssertTrue(item.relativePath.hasPrefix("收件/"))
        }

        // Verify AI-layer extraction/reading succeeds for every single format.
        let txtData = try Workspace.readBytes(outcome.imported[0].relativePath).data
        XCTAssertTrue(DocumentExtractor.extract(data: txtData, fileName: "note.txt")?.text.contains("TXT_MARKER_\(tag)") == true)

        let pdfResolved = try XCTUnwrap(Workspace.resolve(outcome.imported[1].relativePath))
        XCTAssertTrue(PDFText.extract(pdfResolved)?.contains("PDF_MARKER_\(tag)") == true)
        let sidecarURL = pdfResolved.appendingPathExtension("txt")
        XCTAssertTrue(FileManager.default.fileExists(atPath: sidecarURL.path))
        let sidecarText = try String(contentsOf: sidecarURL, encoding: .utf8)
        XCTAssertTrue(sidecarText.contains("PDF_MARKER_\(tag)"))

        let docxData = try Workspace.readBytes(outcome.imported[2].relativePath).data
        XCTAssertTrue(DocumentExtractor.extract(data: docxData, fileName: "spec.docx")?.text.contains("DOCX_MARKER_\(tag)") == true)

        let xlsxData = try Workspace.readBytes(outcome.imported[3].relativePath).data
        XCTAssertTrue(DocumentExtractor.extract(data: xlsxData, fileName: "budget.xlsx")?.text.contains("XLSX_MARKER_\(tag)") == true)

        let pptxData = try Workspace.readBytes(outcome.imported[4].relativePath).data
        XCTAssertTrue(DocumentExtractor.extract(data: pptxData, fileName: "deck.pptx")?.text.contains("PPTX_MARKER_\(tag)") == true)

        let zipData = try Workspace.readBytes(outcome.imported[5].relativePath).data
        let listed = try ArchiveReader.list(data: zipData, fileName: "bundle.zip")
        XCTAssertEqual(listed.entries.map(\.path), ["inside/hello.txt"])
        let zipEntry = try ArchiveReader.readEntry("inside/hello.txt", in: zipData, fileName: "bundle.zip")
        XCTAssertEqual(String(data: zipEntry, encoding: .utf8), "ZIP_MARKER_\(tag)")
    }

    // MARK: - 2. Duplicate Names, Partial Success, Empty File, Long Name, Symlink Rejection

    func testDuplicateNamesZeroByteLongExtensionAndPartialFailure() throws {
        let targetDir = tempRoot.appendingPathComponent("inbox", isDirectory: true)
        let tag = String(UUID().uuidString.prefix(6))

        let first = tempRoot.appendingPathComponent("dup-\(tag).txt")
        try Data("v1".utf8).write(to: first)

        // Import the same filename three times (sequential + multi-file batch).
        let r1 = InboxImport.importBatch(
            leases: [InboxImport.ScopedLease(first)],
            into: targetDir,
            boundaryRoot: tempRoot,
            relativeBase: tempRoot,
            opID: "opdup1",
            source: .formal
        )
        XCTAssertEqual(r1.imported.count, 1)
        XCTAssertFalse(r1.imported[0].renamedOnCollision)

        try Data("v2".utf8).write(to: first)
        let missing = tempRoot.appendingPathComponent("does-not-exist-\(tag).pdf")
        let r2 = InboxImport.importBatch(
            leases: [InboxImport.ScopedLease(first), InboxImport.ScopedLease(first), InboxImport.ScopedLease(missing)],
            into: targetDir,
            boundaryRoot: tempRoot,
            relativeBase: tempRoot,
            opID: "opdup2",
            source: .formal
        )
        XCTAssertEqual(r2.imported.count, 2)
        XCTAssertEqual(r2.failed.count, 1)
        XCTAssertTrue(r2.imported[0].renamedOnCollision)
        XCTAssertTrue(r2.imported[1].renamedOnCollision)
        XCTAssertEqual(Set(r2.imported.map(\.displayName)), Set(["dup-\(tag) 2.txt", "dup-\(tag) 3.txt"]))

        let partialFeedback = InboxImport.formatBatchFeedback(addedCount: 2, failed: r2.failed)
        XCTAssertEqual(partialFeedback?.isWarning, true)
        XCTAssertEqual(partialFeedback?.isError, false)

        // Zero-byte valid text file succeeds.
        let empty = tempRoot.appendingPathComponent("empty-\(tag).txt")
        try Data().write(to: empty)
        let rEmpty = InboxImport.importBatch(
            leases: [InboxImport.ScopedLease(empty)],
            into: targetDir,
            boundaryRoot: tempRoot,
            relativeBase: tempRoot,
            opID: "opemp1",
            source: .study
        )
        XCTAssertEqual(rEmpty.imported.count, 1)
        XCTAssertEqual(rEmpty.imported[0].byteCount, 0)

        // Long filename (>120 chars) preserves extension.
        let longName = String(repeating: "甲", count: 135) + ".docx"
        let sanitized = InboxImport.sanitizeFilename(longName)
        XCTAssertLessThanOrEqual(sanitized.count, 120)
        XCTAssertTrue(sanitized.hasSuffix(".docx"))

        // Traversal and hidden names stay safe.
        XCTAssertEqual(InboxImport.sanitizeFilename("../evil:path/a.txt"), "-evil-path-a.txt")
        XCTAssertEqual(InboxImport.sanitizeFilename("..."), "收件文件")

        // Symlink source is rejected and never planted in targetDir.
        let outsideTarget = tempRoot.appendingPathComponent("outside-\(tag).txt")
        try Data("secret".utf8).write(to: outsideTarget)
        let linkURL = tempRoot.appendingPathComponent("evil-link-\(tag).txt")
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: outsideTarget)
        let rLink = InboxImport.importBatch(
            leases: [InboxImport.ScopedLease(linkURL)],
            into: targetDir,
            boundaryRoot: tempRoot,
            relativeBase: tempRoot,
            opID: "oplnk1",
            source: .formal
        )
        XCTAssertTrue(rLink.imported.isEmpty)
        XCTAssertEqual(rLink.failed.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: targetDir.appendingPathComponent("evil-link-\(tag).txt").path))
    }

    func testPDFSidecarNeverOverwritesExistingUserTxtFileAndRespectsStudyFlag() throws {
        let targetDir = tempRoot.appendingPathComponent("sidecar-inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

        // Pre-populate a user file whose name collides with `<pdf>.txt`
        let existingNotesURL = targetDir.appendingPathComponent("contract.pdf.txt")
        try Data("USER_NOTES_MUST_SURVIVE".utf8).write(to: existingNotesURL)

        let pdfURL = tempRoot.appendingPathComponent("contract.pdf")
        try makePDF(at: pdfURL, text: "PDF_CONTENT_SHOULD_NOT_OVERWRITE_USER_TXT")

        let r1 = InboxImport.importBatch(
            leases: [InboxImport.ScopedLease(pdfURL)],
            into: targetDir,
            boundaryRoot: tempRoot,
            relativeBase: tempRoot,
            extractPDFSidecar: true,
            opID: "opside1",
            source: .formal
        )
        XCTAssertEqual(r1.imported.count, 1)
        XCTAssertTrue(r1.failed.isEmpty)
        XCTAssertEqual(
            try String(contentsOf: existingNotesURL, encoding: .utf8),
            "USER_NOTES_MUST_SURVIVE",
            "PDF sidecar extraction must never overwrite an existing .pdf.txt file"
        )

        // StudyPage imports disable sidecar extraction so no surprise sibling .txt appears.
        let studyPDF = tempRoot.appendingPathComponent("study-doc.pdf")
        try makePDF(at: studyPDF, text: "STUDY_PDF_TEXT")
        let r2 = InboxImport.importBatch(
            leases: [InboxImport.ScopedLease(studyPDF)],
            into: targetDir,
            boundaryRoot: tempRoot,
            relativeBase: tempRoot,
            extractPDFSidecar: false,
            opID: "opside2",
            source: .study
        )
        XCTAssertEqual(r2.imported.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: targetDir.appendingPathComponent("study-doc.pdf.txt").path))
    }

    // MARK: - 3. Privacy-Safe Diagnostics Never Leak Raw Paths, Filenames, or Content

    func testFileImportDiagNeverRecordsSensitiveFilenamePathOrContent() async throws {
        let targetDir = tempRoot.appendingPathComponent("priv-inbox", isDirectory: true)
        let secretFilename = "绝密财务报表_TopSecretName_778899.txt"
        let secretBody = "CONFIDENTIAL_SALARY_BODY_991122"
        let fileURL = tempRoot.appendingPathComponent(secretFilename)
        try Data(secretBody.utf8).write(to: fileURL)

        let opID = FileImportDiag.newOpID()
        let chatKey = "bot-secret-chat-uuid-445566"
        FileImportDiag.logRequested(opID: opID, source: .formal, chatKey: chatKey)
        _ = InboxImport.importBatch(
            leases: [InboxImport.ScopedLease(fileURL)],
            into: targetDir,
            boundaryRoot: tempRoot,
            relativeBase: tempRoot,
            opID: opID,
            source: .formal
        )
        FileImportDiag.logCommit(
            opID: opID,
            source: .formal,
            chatKey: chatKey,
            revMatch: true,
            chatMatch: true,
            added: 1,
            failed: 0,
            totalFiles: 1
        )

        let untrustedErr = NSError(
            domain: "com.evil.PrivateAccount_8899/secret/path",
            code: 403,
            userInfo: [NSLocalizedDescriptionKey: "Leaked /Users/alice/secret.pdf"]
        )
        FileImportDiag.logCallbackFailed(opID: opID, source: .formal, error: untrustedErr)
        FileImportDiag.logCopyFailed(opID: opID, source: .formal, extCategory: "pdf", error: untrustedErr)
        XCTAssertEqual(FileImportDiag.safeErrorDomain(NSCocoaErrorDomain), "cocoa")
        XCTAssertEqual(FileImportDiag.safeErrorDomain("NSFileProviderErrorDomain"), "fileprovider")
        XCTAssertEqual(FileImportDiag.safeErrorDomain("com.apple.CloudDocs"), "apple")
        XCTAssertEqual(FileImportDiag.safeErrorDomain(untrustedErr.domain), "external")

        let lines = await Diag.snapshot(suffix: 30)
        let opLines = lines.filter { $0.contains("op=\(opID)") }
        XCTAssertGreaterThanOrEqual(opLines.count, 6)
        let joined = opLines.joined(separator: "\n")
        XCTAssertTrue(joined.contains("stage=request"))
        XCTAssertTrue(joined.contains("stage=scope"))
        XCTAssertTrue(joined.contains("stage=copy"))
        XCTAssertTrue(joined.contains("stage=commit"))
        XCTAssertTrue(joined.contains("domain=external code=403"))
        XCTAssertFalse(joined.contains(secretFilename), "Diagnostics must never leak filenames")
        XCTAssertFalse(joined.contains(secretBody), "Diagnostics must never leak file body")
        XCTAssertFalse(joined.contains(tempRoot.path), "Diagnostics must never leak filesystem paths")
        XCTAssertFalse(joined.contains(chatKey), "Diagnostics must anonymize chat keys")
        XCTAssertFalse(joined.contains("PrivateAccount_8899"), "Diagnostics must sanitize untrusted error domains")
        XCTAssertFalse(joined.contains("alice"), "Diagnostics must never log error descriptions")
    }

    // MARK: - 4. Cold-Start Draft Attachment Persistence & Recovery

    func testDraftAttachmentsPersistAndRecoverAcrossColdStart() async {
        let chatKey = "bot-draft-import-test-\(UUID().uuidString)"
        let files = ["收件/demo-a.txt", "收件/demo-b.pdf"]
        let saved = await DraftAttachments.saveResult(photos: [], files: files, chat: chatKey)
        XCTAssertTrue(saved)

        let loaded = await DraftAttachments.loadAsync(chatKey)
        XCTAssertEqual(loaded.files, files)
        XCTAssertTrue(loaded.photos.isEmpty)

        DraftAttachments.clear(chatKey)
        let cleared = await DraftAttachments.loadAsync(chatKey)
        XCTAssertTrue(cleared.files.isEmpty)
    }

    func testDraftAttachmentsMergeRecoveredPreservesDiskDraftWhenEarlyShareArrives() {
        let photoA = Data([0x01, 0x02, 0x03])
        let photoB = Data([0x04, 0x05])
        let q1 = UUID()
        let q2 = UUID()

        let merged = DraftAttachments.mergeRecovered(
            kept: (photos: [photoA], files: ["收件/disk-old.pdf"], queuedIds: [q1]),
            currentPhotos: [photoB],
            currentFiles: ["收件/share-new.txt"],
            currentQueuedIds: [q2]
        )
        XCTAssertTrue(merged.changed)
        XCTAssertEqual(merged.photos, [photoA, photoB])
        XCTAssertEqual(merged.files, ["收件/disk-old.pdf", "收件/share-new.txt"])
        XCTAssertEqual(merged.queuedIds, [q1, q2])

        // Second merge with identical state stays idempotent and deduplicated.
        let steady = DraftAttachments.mergeRecovered(
            kept: (photos: [photoA], files: ["收件/disk-old.pdf"], queuedIds: [q1]),
            currentPhotos: merged.photos,
            currentFiles: merged.files,
            currentQueuedIds: merged.queuedIds
        )
        XCTAssertFalse(steady.changed)
        XCTAssertEqual(steady.files.count, 2)
    }

    func testDraftAttachmentsMergeAndSavePreservesDiskItemsOnEarlyTeardown() async {
        let chatKey = "bot-draft-early-teardown-\(UUID().uuidString)"
        defer { DraftAttachments.clear(chatKey) }
        let diskPhoto = Data([0xAA, 0xBB, 0xCC])
        let q1 = UUID()
        let saved = await DraftAttachments.saveResult(
            photos: [diskPhoto],
            files: ["收件/persisted-before.pdf"],
            chat: chatKey,
            queuedIds: [q1]
        )
        XCTAssertTrue(saved)

        // Simulate cold-start background/disappear with only a newly shared file in memory before loadAsync completes.
        let mergedSaved = await withCheckedContinuation { continuation in
            DraftAttachments.mergeAndSave(
                photos: [],
                files: ["收件/early-share.txt"],
                chat: chatKey
            ) { ok in
                continuation.resume(returning: ok)
            }
        }
        XCTAssertTrue(mergedSaved)

        let loaded = await DraftAttachments.loadAsync(chatKey)
        XCTAssertEqual(loaded.photos, [diskPhoto])
        XCTAssertEqual(loaded.files, ["收件/persisted-before.pdf", "收件/early-share.txt"])
        XCTAssertEqual(loaded.queuedIds, [q1])
    }

    // MARK: - 5. Live System UIDocumentPickerViewController Coordinator Presentation & Callbacks

    func testDocumentPickerCoordinatorPresentsNativePickerDeliversPickAndCancelAndReopens() async throws {
        let activeScene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first
        let window: UIWindow
        if let activeScene {
            window = UIWindow(windowScene: activeScene)
            window.frame = activeScene.coordinateSpace.bounds
        } else {
            window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        }
        let rootVC = ChatDocumentPickerAnchorController()
        window.rootViewController = rootVC
        window.windowLevel = .alert + 1
        window.makeKeyAndVisible()
        rootVC.loadViewIfNeeded()
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        defer {
            rootVC.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
        }

        XCTAssertNotNil(rootVC.viewIfLoaded?.window, "Test anchor controller must be attached to a live UIWindow")

        let coordinator = ChatDocumentPickerCoordinator()
        coordinator.allowsAnimatedPresentation = false

        let sampleURL = tempRoot.appendingPathComponent("picked-live.txt")
        try Data("live picker payload".utf8).write(to: sampleURL)

        var pickedLeases: [InboxImport.ScopedLease] = []
        var cancelledCount = 0
        var clearedIDs: [UUID] = []

        coordinator.onPicked = { _, leases in pickedLeases = leases }
        coordinator.onCancelled = { _ in cancelledCount += 1 }
        coordinator.onFailed = { _, err in XCTFail("Unexpected document picker error: \(err)") }
        coordinator.onClearRequest = { clearedIDs.append($0) }

        // 1) Present real UIDocumentPickerViewController and deliver picked file URL.
        let req1 = ChatFileImportRequest(
            id: UUID(),
            opID: "live01",
            origin: .formal,
            targetChatKey: "bot-test"
        )
        coordinator.presentIfNeeded(req1, from: rootVC)
        // Let UIKit finish the initial modal presentation transaction before dismissing.
        try await Task.sleep(for: .milliseconds(150))

        let picker1 = try XCTUnwrap(
            (rootVC.presentedViewController as? UIDocumentPickerViewController) ?? coordinator.presentedPicker,
            "Expected UIDocumentPickerViewController to be presented on active UIWindowScene"
        )
        XCTAssertEqual(
            ChatDocumentPickerCoordinator.importContentTypes,
            [.data, .content, .package],
            "Document picker must cover regular files, content, and package bundles while excluding raw folders"
        )
        XCTAssertFalse(ChatDocumentPickerCoordinator.importContentTypes.contains(.folder))
        XCTAssertTrue(picker1.allowsMultipleSelection)
        XCTAssertTrue(picker1.delegate === coordinator)
        XCTAssertFalse(
            picker1.presentationController?.delegate === coordinator,
            "Coordinator must never overwrite UIDocumentPickerViewController's internal presentationController delegate"
        )

        // Unrelated stale picker delegate events must be ignored while picker1 is active.
        let stalePicker = UIDocumentPickerViewController(
            forOpeningContentTypes: ChatDocumentPickerCoordinator.importContentTypes,
            asCopy: true
        )
        coordinator.documentPickerWasCancelled(stalePicker)
        XCTAssertEqual(cancelledCount, 0)
        XCTAssertNotNil(coordinator.activeRequest)

        coordinator.documentPicker(picker1, didPickDocumentsAt: [sampleURL])
        XCTAssertEqual(pickedLeases.count, 1)
        XCTAssertEqual(pickedLeases[0].url, sampleURL)
        XCTAssertEqual(clearedIDs, [req1.id])
        pickedLeases.forEach { $0.release() }

        // Bounded dismissal wait (never block on UIKit completion which may be skipped for remote XPC sheets).
        rootVC.dismiss(animated: false)
        for _ in 0..<20 where rootVC.presentedViewController != nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        var secondHost: UIViewController = rootVC
        if rootVC.presentedViewController != nil {
            let freshHost = ChatDocumentPickerAnchorController()
            window.rootViewController = freshHost
            freshHost.loadViewIfNeeded()
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
            secondHost = freshHost
        }

        // 2) Reopen for a second request and exercise explicit cancel callback.
        let req2 = ChatFileImportRequest(
            id: UUID(),
            opID: "live02",
            origin: .study,
            targetChatKey: "study"
        )
        coordinator.presentIfNeeded(req2, from: secondHost)
        let picker2 = try XCTUnwrap(
            (secondHost.presentedViewController as? UIDocumentPickerViewController) ?? coordinator.presentedPicker,
            "Expected second UIDocumentPickerViewController presentation to succeed after dismissal"
        )
        coordinator.documentPickerWasCancelled(picker2)
        XCTAssertEqual(cancelledCount, 1)
        XCTAssertEqual(clearedIDs, [req1.id, req2.id])
        // 3) UIKit may dismiss first and send the documents only after SwiftUI refreshes.
        let req3 = ChatFileImportRequest(
            id: UUID(),
            opID: "live03",
            origin: .formal,
            targetChatKey: "bot-test"
        )
        let thirdHost = ChatDocumentPickerAnchorController()
        window.rootViewController = thirdHost
        thirdHost.loadViewIfNeeded()
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(50))

        coordinator.presentIfNeeded(req3, from: thirdHost)
        try await Task.sleep(for: .milliseconds(100))
        let picker3 = try XCTUnwrap(
            (thirdHost.presentedViewController as? UIDocumentPickerViewController) ?? coordinator.presentedPicker,
            "Expected third picker presentation"
        )
        thirdHost.dismiss(animated: false)
        for _ in 0..<20 where thirdHost.presentedViewController != nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        // Refresh from an attached host after the old presentation has gone.
        let staleHost = ChatDocumentPickerAnchorController()
        window.rootViewController = staleHost
        staleHost.loadViewIfNeeded()
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(picker3.presentingViewController)
        coordinator.presentIfNeeded(req3, from: staleHost)
        XCTAssertFalse(clearedIDs.contains(req3.id))
        XCTAssertEqual(coordinator.activeRequest, req3)
        XCTAssertNil(staleHost.presentedViewController)
        let lateFile = tempRoot.appendingPathComponent("picked-after-dismissal.txt")
        let contents = Data("late picker payload".utf8)
        try contents.write(to: lateFile)
        coordinator.documentPicker(picker3, didPickDocumentsAt: [lateFile])
        XCTAssertEqual(clearedIDs.filter { $0 == req3.id }.count, 1)
        XCTAssertNil(coordinator.activeRequest)
        let picked = try XCTUnwrap(pickedLeases.first)
        XCTAssertEqual(picked.url, lateFile)
        let outcome = InboxImport.importBatch(
            leases: pickedLeases, into: tempRoot.appendingPathComponent("late-import"),
            boundaryRoot: tempRoot, relativeBase: tempRoot,
            extractPDFSidecar: false, applyLocalDataProtection: false, opID: req3.opID, source: .formal
        )
        XCTAssertTrue(outcome.failed.isEmpty)
        let importedPath = try XCTUnwrap(outcome.paths.first)
        XCTAssertEqual(try Data(contentsOf: tempRoot.appendingPathComponent(importedPath)), contents)
        coordinator.documentPicker(picker3, didPickDocumentsAt: [lateFile])
        XCTAssertEqual(clearedIDs.filter { $0 == req3.id }.count, 1)

        // A brand-new request after a late result must present cleanly.
        let req4 = ChatFileImportRequest(
            id: UUID(),
            opID: "live04",
            origin: .formal,
            targetChatKey: "bot-test"
        )
        coordinator.presentIfNeeded(req4, from: staleHost)
        let picker4 = try XCTUnwrap(
            (staleHost.presentedViewController as? UIDocumentPickerViewController) ?? coordinator.presentedPicker,
            "Expected fresh picker presentation after silent external dismissal recovery"
        )
        coordinator.documentPickerWasCancelled(picker4)
        XCTAssertEqual(cancelledCount, 2)
        XCTAssertTrue(clearedIDs.contains(req4.id))
        staleHost.dismiss(animated: false)
    }

    func testSystemPickerInboxCopyCleanupGuardRequiresExplicitOwnershipAndTopLevelInbox() throws {
        let isolatedTempRoot = tempRoot.appendingPathComponent("isolated-tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: isolatedTempRoot, withIntermediateDirectories: true)

        // Nested subfolder ending with -Inbox (e.g. user/exports folder) MUST NEVER match.
        let nestedDir = isolatedTempRoot.appendingPathComponent("exports/Report-Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        let nestedFile = nestedDir.appendingPathComponent("keep.txt")
        try Data("must keep".utf8).write(to: nestedFile)
        XCTAssertFalse(
            InboxImport.isSystemPickerInboxCopy(nestedFile, tempRoot: isolatedTempRoot),
            "Nested subdirectories ending with -Inbox must never match system picker temp inbox copies"
        )

        // Direct top-level `<tmp>/<bundle>-Inbox/<file>` matches, but is ONLY removed when lease explicitly owns it.
        let fakeInboxDir = isolatedTempRoot.appendingPathComponent("unit.test.bundle-Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeInboxDir, withIntermediateDirectories: true)

        let unownedFile = fakeInboxDir.appendingPathComponent("unowned.txt")
        try Data("from external url".utf8).write(to: unownedFile)
        XCTAssertTrue(InboxImport.isSystemPickerInboxCopy(unownedFile, tempRoot: isolatedTempRoot))
        let unownedLease = InboxImport.ScopedLease(unownedFile, ownsTemporaryCopy: false, tempRoot: isolatedTempRoot)
        unownedLease.release()
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: unownedFile.path),
            "Non-picker lease must never delete the source URL even if it resides under an -Inbox directory"
        )

        let ownedSuccess = fakeInboxDir.appendingPathComponent("owned-ok.txt")
        try Data("from asCopy".utf8).write(to: ownedSuccess)
        let targetDir = tempRoot.appendingPathComponent("study-inbox-target", isDirectory: true)
        let imported = try InboxImport.importFile(
            InboxImport.ScopedLease(ownedSuccess, ownsTemporaryCopy: true, tempRoot: isolatedTempRoot),
            into: targetDir,
            boundaryRoot: tempRoot,
            relativeBase: tempRoot,
            extractPDFSidecar: false,
            applyLocalDataProtection: false
        )
        XCTAssertEqual(imported.displayName, "owned-ok.txt")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: ownedSuccess.path),
            "Picker-owned temporary -Inbox copy should be cleaned up after verified staging copy"
        )

        // Early failure (e.g. target outside boundary) must STILL clean up a picker-owned temporary copy.
        let ownedFailure = fakeInboxDir.appendingPathComponent("owned-fail.txt")
        try Data("from asCopy fail".utf8).write(to: ownedFailure)
        let outsideBoundary = isolatedTempRoot.appendingPathComponent("outside", isDirectory: true)
        XCTAssertThrowsError(
            try InboxImport.importFile(
                InboxImport.ScopedLease(ownedFailure, ownsTemporaryCopy: true, tempRoot: isolatedTempRoot),
                into: outsideBoundary,
                boundaryRoot: targetDir,
                relativeBase: tempRoot,
                extractPDFSidecar: false,
                applyLocalDataProtection: false
            )
        )
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: ownedFailure.path),
            "Picker-owned temporary -Inbox copy must also be cleaned up when import fails early"
        )
    }

    func testDocumentPickerCoordinatorFailsCleanlyWhenAnchorDetachedFromWindow() {
        let detachedAnchor = ChatDocumentPickerAnchorController()
        let coordinator = ChatDocumentPickerCoordinator()
        coordinator.allowsAnimatedPresentation = false

        var failedError: Error?
        var clearedIDs: [UUID] = []
        coordinator.onFailed = { _, err in failedError = err }
        coordinator.onClearRequest = { clearedIDs.append($0) }

        let req = ChatFileImportRequest(
            id: UUID(),
            opID: "det01",
            origin: .formal,
            targetChatKey: "bot-detached"
        )
        coordinator.presentIfNeeded(req, from: detachedAnchor)

        XCTAssertEqual(clearedIDs, [req.id])
        guard case .noWindowPresenter? = failedError as? ChatDocumentPickerCoordinator.PickerError else {
            return XCTFail("Expected PickerError.noWindowPresenter, got \(String(describing: failedError))")
        }
    }

    // MARK: - 6. Thinking Depth Codex Gauge Indicator & Needle Angle Mapping

    func testThinkingDepthIndicatorGaugeStateAndNeedleAngles() {
        let deepseekOffered: [ThinkingSelection] = [
            .inheritDefault, .explicitOff, .effort("low"), .effort("high"), .effort("max")
        ]
        let offState = ThinkingDepthIndicator.gaugeState(offeredSelections: deepseekOffered, savedSelection: .explicitOff)
        let defaultState = ThinkingDepthIndicator.gaugeState(offeredSelections: deepseekOffered, savedSelection: .inheritDefault)
        let lowState = ThinkingDepthIndicator.gaugeState(offeredSelections: deepseekOffered, savedSelection: .effort("low"))
        let highState = ThinkingDepthIndicator.gaugeState(offeredSelections: deepseekOffered, savedSelection: .effort("high"))
        let maxState = ThinkingDepthIndicator.gaugeState(offeredSelections: deepseekOffered, savedSelection: .effort("max"))
        let unfulfilledState = ThinkingDepthIndicator.gaugeState(offeredSelections: deepseekOffered, savedSelection: .effort("medium"))

        XCTAssertEqual(offState, .off)
        XCTAssertEqual(defaultState, .inheritDefault)
        XCTAssertEqual(lowState, .active(progress: 0.0))
        XCTAssertEqual(highState, .active(progress: 0.5))
        XCTAssertEqual(maxState, .active(progress: 1.0))
        XCTAssertEqual(unfulfilledState, .unfulfilled)

        let offAngle = ThinkingDepthIndicator.needleAngleDegrees(for: offState)
        let lowAngle = ThinkingDepthIndicator.needleAngleDegrees(for: lowState)
        let highAngle = ThinkingDepthIndicator.needleAngleDegrees(for: highState)
        let maxAngle = ThinkingDepthIndicator.needleAngleDegrees(for: maxState)
        XCTAssertLessThan(offAngle, lowAngle)
        XCTAssertLessThan(lowAngle, highAngle)
        XCTAssertLessThan(highAngle, maxAngle)
        XCTAssertGreaterThanOrEqual(offAngle, 140)
        XCTAssertLessThanOrEqual(maxAngle, 400)

        let binaryOffered: [ThinkingSelection] = [.inheritDefault, .explicitOff, .explicitOn(budget: nil)]
        XCTAssertEqual(
            ThinkingDepthIndicator.gaugeState(offeredSelections: binaryOffered, savedSelection: .explicitOn(budget: nil)),
            .active(progress: 0.85)
        )
    }

    // MARK: - 7. Free-Copy CoreText ↔ TextKit 2 Baseline Alignment & Scroll Offset Freeze

    func testFreeCopySelectionBaselineCompensationAndCollectionFreeze() throws {
        let box = SafeLineBox.resolve(userSize: 17, contentMultiplier: 1.7, face: .sans)
        let pStyle = box.makeParagraphStyle(spacing: 8)
        let font = Ink.uiFace(box.effectivePointSize, weight: .regular, face: .sans)
        let attr = NSAttributedString(
            string: "第一行中文测试正文，用来验证自由复制时从 CoreText 瓦片切到 TextKit 2 选字视图的基线对齐。\n第二行内容紧随其后。",
            attributes: [.font: font, .paragraphStyle: pStyle]
        )
        let width: CGFloat = 320
        let rendered = ChatRenderedProse(
            attributed: attr,
            decorations: .empty,
            topInset: 0,
            bottomInset: 2,
            renderToken: 42,
            hasLinks: false,
            liveTailIndex: nil,
            spacingAfter: nil,
            frozenPrefixLength: 0
        )
        let measuredSize = ChatLayoutCache.measureCoreTextSize(attr, maxWidth: width)
        let height = ceil(measuredSize.height + rendered.topInset + rendered.bottomInset + 4)

        let tv = ChatRichTextView.ChatSelectionTextView(usingTextLayoutManager: true)
        tv.isEditable = false
        tv.isSelectable = true
        tv.isScrollEnabled = false
        tv.textContainer.lineFragmentPadding = 0
        tv.textContainerInset = UIEdgeInsets(top: rendered.topInset, left: 0, bottom: rendered.bottomInset, right: 0)
        tv.frame = CGRect(x: 0, y: 0, width: width, height: height)
        tv.attributedText = rendered.attributed
        tv.layoutIfNeeded()

        // Degenerate height where CoreText produces zero lines must return nil so zero is never cached.
        XCTAssertNil(
            ChatRichTextView.computeFirstBaselineDelta(
                rendered: rendered,
                width: width,
                height: 2,
                textView: tv
            )
        )

        let delta = try XCTUnwrap(
            ChatRichTextView.computeFirstBaselineDelta(
                rendered: rendered,
                width: width,
                height: height,
                textView: tv
            )
        )
        // Compute CoreText baseline directly and verify shifted TextKit 2 baseline matches within 0.5pt.
        let source = ChatLayoutCache.prepareCoreTextSource(rendered.attributed)
        let textHeight = max(1, height - rendered.topInset - rendered.bottomInset)
        let framesetter = CTFramesetterCreateWithAttributedString(source as CFAttributedString)
        let ctFrame = CTFramesetterCreateFrame(
            framesetter,
            CFRange(location: 0, length: source.length),
            CGPath(rect: CGRect(x: 0, y: 0, width: width, height: textHeight), transform: nil),
            nil
        )
        var ctOrigin = CGPoint.zero
        CTFrameGetLineOrigins(ctFrame, CFRange(location: 0, length: 1), &ctOrigin)
        let ctBaselineY = rendered.topInset + (textHeight - ctOrigin.y)

        var tk2BaselineY: CGFloat = 0
        if let tlm = tv.textLayoutManager {
            _ = tlm.enumerateTextLayoutFragments(from: tlm.documentRange.location, options: [.ensuresLayout]) { frag in
                if let line = frag.textLineFragments.first {
                    tk2BaselineY = tv.textContainerInset.top + frag.layoutFragmentFrame.minY + line.typographicBounds.minY + line.glyphOrigin.y
                }
                return false
            }
        }
        let alignedBaselineY = tk2BaselineY - delta
        XCTAssertLessThan(abs(alignedBaselineY - ctBaselineY), 0.5, "Aligned TextKit 2 baseline must match CoreText tile baseline")

        // Verify ChatScrollLockingCollectionView suppresses implicit scroll offset mutations during selection freeze.
        let layout = UICollectionViewFlowLayout()
        let collection = ChatScrollLockingCollectionView(frame: CGRect(x: 0, y: 0, width: 390, height: 800), collectionViewLayout: layout)
        collection.contentSize = CGSize(width: 390, height: 2400)
        collection.contentOffset = CGPoint(x: 0, y: 500)
        collection.performWithSelectionOffsetFreeze {
            collection.setContentOffset(CGPoint(x: 0, y: 680), animated: false)
            collection.contentOffset = CGPoint(x: 0, y: 740)
            collection.scrollRectToVisible(CGRect(x: 0, y: 900, width: 390, height: 100), animated: false)
        }
        XCTAssertEqual(collection.contentOffset.y, 500, accuracy: 0.5)
    }

    // MARK: - 8. Top-Bar Companion Avatar Retention Across Cache Eviction & State Changes

    func testAvatarsSurviveSecondaryNSCachePurgeAndHonorMemoryPressureAndENOENT() async {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64))
        let sample = renderer.image { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }
        let ids = (0..<5).map { "avatar-retain-test-\($0)-\(UUID().uuidString)" }
        defer {
            for id in ids { Avatars.forget(id) }
            Avatars.handleForegroundOrDataAvailable()
        }

        for id in ids {
            XCTAssertTrue(Avatars.save(sample, for: id))
            XCTAssertNotNil(Avatars.cachedImage(id))
        }

        // Simulating iOS purging NSCache on backgrounding must never drop pinned companion photos.
        Avatars.evictSecondaryCacheForTesting()
        for id in ids {
            XCTAssertNotNil(
                Avatars.cachedImage(id),
                "Pinned companion avatar must survive NSCache purge so top bar never blanks out"
            )
        }

        // Touch ids[1...4] so ids[0] becomes LRU, then simulate memory pressure (limit 4).
        for id in ids.dropFirst() {
            _ = Avatars.cachedImage(id)
        }
        let revBeforeTrim = Avatars.revision
        Avatars.trimForMemoryPressure(limit: 4)
        XCTAssertGreaterThan(Avatars.revision, revBeforeTrim)
        for id in ids.dropFirst() {
            XCTAssertNotNil(Avatars.cachedImage(id), "Most-recent 4 avatars must stay pinned under memory pressure")
        }
        XCTAssertNil(Avatars.cachedImage(ids[0]), "Oldest avatar beyond pressure limit should evict cleanly")
        XCTAssertFalse(Avatars.isKnownMissing(ids[0]), "Evicted avatar must not be marked missing")

        // Restoring foreground limit allows reloading evicted avatars without evicting active ones.
        Avatars.handleForegroundOrDataAvailable()
        let revBeforeReload = Avatars.revision
        await Avatars.loadAsync(ids[0])
        XCTAssertNotNil(Avatars.cachedImage(ids[0]))
        XCTAssertGreaterThan(Avatars.revision, revBeforeReload)

        // Error classification must distinguish confirmed ENOENT from transient permission/lock errors.
        XCTAssertTrue(Avatars.isFileNotFoundError(NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoSuchFileError)))
        XCTAssertTrue(Avatars.isFileNotFoundError(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT))))
        XCTAssertFalse(Avatars.isFileNotFoundError(NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError)))
        XCTAssertFalse(Avatars.isFileNotFoundError(NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))))

        // Explicit forget bumps photoGeneration, removes disk file + caches, and marks missing.
        let genBeforeForget = Avatars.photoGeneration(for: ids[1])
        Avatars.forget(ids[1])
        XCTAssertGreaterThan(Avatars.photoGeneration(for: ids[1]), genBeforeForget)
        XCTAssertNil(Avatars.cachedImage(ids[1]))
        XCTAssertTrue(Avatars.isKnownMissing(ids[1]))
    }

    func testPetSheetsRetainsVisibleFallbackStillSeparatesGridKeysAndTracksContentGeneration() throws {
        let packID = "test-pet-fallback-\(UUID().uuidString)"
        let packDir = tempRoot.appendingPathComponent(packID, isDirectory: true)
        try FileManager.default.createDirectory(at: packDir, withIntermediateDirectories: true)
        defer { PetSheets.forget(packID) }

        // Create a true 64x32-pixel shared sheet (`scale = 1`, `opaque = false`) where frame 0 (0..32) is
        // visible orange and frame 1 (32..64) is fully transparent regardless of device display scale.
        let sheetFormat = UIGraphicsImageRendererFormat()
        sheetFormat.scale = 1
        sheetFormat.opaque = false
        let sheetRenderer = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 32), format: sheetFormat)
        let sheetImage = sheetRenderer.image { ctx in
            UIColor.systemOrange.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        XCTAssertEqual(sheetImage.cgImage?.width, 64)
        XCTAssertEqual(sheetImage.cgImage?.height, 32)
        let sheetData = try XCTUnwrap(sheetImage.pngData())
        try sheetData.write(to: packDir.appendingPathComponent("shared.png"))

        let idleAnim = PetPack.Anim(
            sheet: "shared.png",
            frameW: 32,
            frameH: 32,
            cols: 2,
            box: PetPack.Box(x: 0, y: 0, w: 1, h: 1),
            loop: true,
            frames: [(i: 0, ms: 200), (i: 1, ms: 200)]
        )
        let altGridAnim = PetPack.Anim(
            sheet: "shared.png",
            frameW: 16,
            frameH: 16,
            cols: 4,
            box: PetPack.Box(x: 0, y: 0, w: 1, h: 1),
            loop: true,
            frames: [(i: 0, ms: 200)]
        )
        let pack = PetPack(
            id: packID,
            dir: packDir,
            name: "TestPet",
            author: "lllhr94",
            license: "GPL-3.0",
            source: "test",
            pixelArt: false,
            scale: 1,
            canvasW: 1,
            canvasH: 1,
            anchorX: 0.5,
            baseline: 1,
            content: PetPack.Box(x: 0, y: 0, w: 1, h: 1),
            animations: ["idle": idleAnim, "alt": altGridAnim],
            states: ["idle": ["idle"]],
            tiers: [:],
            minDisplay: [:],
            autoReturn: [:],
            wakeMs: 0,
            reactions: [:],
            idleEvery: (120_000, 45_000, 300_000),
            idlePool: [],
            roamAnim: nil,
            faces: "front",
            sleepAfter: 60_000
        )

        // Two animations sharing a PNG with different source grids must produce distinct frame cache keys even at identical output dimensions.
        let keyA = PetSheets.frameCacheKey(packID: packID, anim: idleAnim, index: 0, targetWidth: 89, targetHeight: 89)
        let keyB = PetSheets.frameCacheKey(packID: packID, anim: altGridAnim, index: 0, targetWidth: 89, targetHeight: 89)
        XCTAssertNotEqual(keyA, keyB)

        let visibleCell = try XCTUnwrap(
            PetSheets.cell(pack, idleAnim, 0, maxPixelSize: 89, forPlayback: false, deferLargeSheet: true)
        )
        XCTAssertTrue(PetSheets.hasVisiblePixels(visibleCell))
        XCTAssertNotNil(PetSheets.fallbackStill(for: packID))

        let transparentCell = try XCTUnwrap(
            PetSheets.cell(pack, idleAnim, 1, maxPixelSize: 89, forPlayback: false, deferLargeSheet: true)
        )
        XCTAssertFalse(PetSheets.hasVisiblePixels(transparentCell))
        // Transparent frame must NOT replace the visible fallback still.
        let fallbackAfterTransparent = try XCTUnwrap(PetSheets.fallbackStill(for: packID))
        XCTAssertTrue(PetSheets.hasVisiblePixels(fallbackAfterTransparent.image))

        // Background transient purge and memory pressure purge must keep the tiny pack fallback still available.
        PetSheets.purgeTransient()
        XCTAssertNotNil(PetSheets.fallbackStill(for: packID))
        PetSheets.purgeAll()
        XCTAssertNotNil(PetSheets.fallbackStill(for: packID))

        // Reinstall/forget must bump both contentGeneration and signal revision, and drop fallback still.
        let genBefore = PetSheets.contentGeneration(for: packID)
        let revBefore = PetSheets.revision
        PetSheets.forget(packID)
        XCTAssertGreaterThan(PetSheets.contentGeneration(for: packID), genBefore)
        XCTAssertGreaterThan(PetSheets.revision, revBefore)
        XCTAssertNil(PetSheets.fallbackStill(for: packID))
    }
}
