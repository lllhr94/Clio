import AVFoundation
import AgentKit
import CoreLocation
import Craft
import Darwin
import PhotosUI
import Observation
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

/// Copies external files safely into `书案/收件` (or a caller-provided workspace folder) while holding any
/// temporary security scope acquired synchronously on the UI callback until the background copy finishes.
enum InboxImport {
    enum ImportError: LocalizedError {
        case diskFrozen
        case unsafeSourceLink
        case unsafeImportedLink
        case targetDirectoryUnavailable
        case unsafeTargetPath
        case tooManyNameCollisions
        case unreadableSharedFile

        var errorDescription: String? {
            switch self {
            case .diskFrozen:
                return "正在恢复数据，请稍后再试。"
            case .unsafeSourceLink:
                return "出于安全考虑，不能导入符号链接文件。"
            case .unsafeImportedLink:
                return "导入内容包含指向工作区外部的链接，已拦截。"
            case .targetDirectoryUnavailable:
                return "收件目录不可用。"
            case .unsafeTargetPath:
                return "目标路径不安全。"
            case .tooManyNameCollisions:
                return "同名文件过多，请先清理目录后再试。"
            case .unreadableSharedFile:
                return "无法读取所选文件。"
            }
        }
    }

    struct ImportedItem: Equatable, Sendable {
        let relativePath: String
        let displayName: String
        let extCategory: String
        let byteCount: Int64
        let renamedOnCollision: Bool
        let usedStreamFallback: Bool
    }

    struct ImportFailure: Equatable, Sendable {
        let displayName: String
        let extCategory: String
        let reason: String
        let errorDomain: String
        let errorCode: Int
        let isTransient: Bool
    }

    struct BatchOutcome: Equatable, Sendable {
        let imported: [ImportedItem]
        let failed: [ImportFailure]

        var paths: [String] { imported.map(\.relativePath) }
        var isEmpty: Bool { imported.isEmpty && failed.isEmpty }
    }

    final class ScopedLease: @unchecked Sendable {
        let url: URL
        let accessGranted: Bool
        let ownsTemporaryCopy: Bool
        private let tempRoot: URL
        private let lock = NSLock()
        private var active: Bool
        private var pendingTemporaryCleanup: Bool

        convenience init(_ url: URL) {
            self.init(url, ownsTemporaryCopy: false)
        }

        init(
            _ url: URL,
            ownsTemporaryCopy: Bool,
            tempRoot: URL = FileManager.default.temporaryDirectory
        ) {
            self.url = url
            self.ownsTemporaryCopy = ownsTemporaryCopy
            self.tempRoot = tempRoot
            let granted = url.startAccessingSecurityScopedResource()
            self.accessGranted = granted
            self.active = granted
            self.pendingTemporaryCleanup = ownsTemporaryCopy
        }

        var isActive: Bool {
            lock.withLock { active }
        }

        func release() {
            let (shouldStop, shouldCleanupTemp): (Bool, Bool) = lock.withLock {
                let stop = active
                active = false
                let cleanup = pendingTemporaryCleanup
                pendingTemporaryCleanup = false
                return (stop, cleanup)
            }
            if shouldStop {
                url.stopAccessingSecurityScopedResource()
            }
            if shouldCleanupTemp, InboxImport.isSystemPickerInboxCopy(url, tempRoot: tempRoot) {
                try? FileManager.default.removeItem(at: url)
            }
        }

        deinit {
            release()
        }
    }

    nonisolated static func sanitizeFilename(_ raw: String) -> String {
        var cleaned = raw
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            return "收件文件"
        }
        let maxLen = 120
        guard cleaned.count > maxLen else { return cleaned }
        let url = URL(fileURLWithPath: cleaned)
        let ext = url.pathExtension
        if !ext.isEmpty, ext.count <= 16 {
            let suffix = "." + ext
            let stem = url.deletingPathExtension().lastPathComponent
            let stemBudget = max(1, maxLen - suffix.count)
            let clippedStem = String(stem.prefix(stemBudget)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !clippedStem.isEmpty {
                return clippedStem + suffix
            }
        }
        return String(cleaned.prefix(maxLen))
    }

    nonisolated static func copyOne(_ url: URL) throws -> String {
        try copyOne(ScopedLease(url))
    }

    nonisolated static func copyOne(_ lease: ScopedLease) throws -> String {
        let inbox = Workspace.root.appendingPathComponent("收件", isDirectory: true)
        return try importFile(
            lease,
            into: inbox,
            boundaryRoot: Workspace.root,
            relativeBase: Workspace.root,
            relativePrefix: "",
            extractPDFSidecar: true,
            applyLocalDataProtection: true
        ).relativePath
    }

    nonisolated static func importFile(
        _ lease: ScopedLease,
        into targetFolder: URL,
        boundaryRoot: URL,
        relativeBase: URL = Workspace.root,
        relativePrefix: String = "",
        extractPDFSidecar: Bool = true,
        applyLocalDataProtection: Bool = true
    ) throws -> ImportedItem {
        defer { lease.release() }
        guard !Task.isCancelled else { throw CancellationError() }
        guard !Disk.frozen else {
            throw ImportError.diskFrozen
        }
        // Validate boundary before creating target directories so an escaped symlink path is never created through.
        guard Workspace.isInsideRealRoot(targetFolder, root: boundaryRoot) else {
            throw ImportError.targetDirectoryUnavailable
        }
        try FileManager.default.createDirectory(at: targetFolder, withIntermediateDirectories: true)
        guard Workspace.isInsideRealRoot(targetFolder, root: boundaryRoot) else {
            throw ImportError.targetDirectoryUnavailable
        }

        let safeName = sanitizeFilename(lease.url.lastPathComponent)
        let safeURL = URL(fileURLWithPath: safeName)
        let base = safeURL.deletingPathExtension().lastPathComponent
        let ext = safeURL.pathExtension
        let extCategory = FileImportDiag.extensionCategory(forPathExtension: ext)

        // Stage inside a private hidden directory on the same volume so unverified files/packages
        // are never visible in the workspace before symlink auditing and protection hardening finish.
        let fm = FileManager.default
        let stagingDir = targetFolder.appendingPathComponent(".clio-stage-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingDir) }
        let stagedItem = stagingDir.appendingPathComponent(safeName)

        var coordError: NSError?
        var copyError: Error?
        var stagedReady = false
        var usedStreamFallback = false

        let coordinator = NSFileCoordinator()
        coordinator.coordinate(readingItemAt: lease.url, options: [], error: &coordError) { coordinatedURL in
            if Task.isCancelled {
                copyError = CancellationError()
                return
            }
            var srcStat = stat()
            if lstat(coordinatedURL.path, &srcStat) == 0, (srcStat.st_mode & S_IFMT) == S_IFLNK {
                copyError = ImportError.unsafeSourceLink
                return
            }
            let isDirectory = (srcStat.st_mode & S_IFMT) == S_IFDIR

            do {
                try fm.copyItem(at: coordinatedURL, to: stagedItem)
                stagedReady = true
            } catch {
                if !isDirectory, Self.shouldRetryWithStreamCopy(error) {
                    do {
                        try Self.streamCopyRegularFile(from: coordinatedURL, to: stagedItem)
                        stagedReady = true
                        usedStreamFallback = true
                    } catch {
                        copyError = error
                    }
                } else {
                    copyError = error
                }
            }
        }

        if let copyError { throw copyError }
        if let coordError { throw coordError }
        guard stagedReady else {
            throw ImportError.unreadableSharedFile
        }
        // Release external security scope (and clean up any picker-owned temporary `-Inbox` copy)
        // as soon as our local sandbox staging copy is complete.
        lease.release()

        guard !Task.isCancelled else { throw CancellationError() }

        // Audit staged item BEFORE publishing to visible targetFolder (fails closed on enumerator error).
        if Self.containsUnsafeSymlink(at: stagedItem, boundaryRoot: boundaryRoot) {
            throw ImportError.unsafeImportedLink
        }

        if applyLocalDataProtection {
            Self.applyProtectionAndPermissions(at: stagedItem)
        }

        guard !Task.isCancelled else { throw CancellationError() }

        // Publish exclusively into targetFolder without ever overwriting an existing file/folder.
        let (publishedTarget, renamed) = try Self.publishExclusively(
            from: stagedItem,
            into: targetFolder,
            boundaryRoot: boundaryRoot,
            safeName: safeName,
            base: base,
            ext: ext
        )

        let byteCount = Self.fileSize(at: publishedTarget)

        if extractPDFSidecar,
           publishedTarget.pathExtension.lowercased() == "pdf",
           let text = PDFText.extract(publishedTarget),
           !text.isEmpty {
            let sidecar = publishedTarget.appendingPathExtension("txt")
            if Workspace.isInsideRealRoot(sidecar, root: boundaryRoot) {
                // Exclusive create: NEVER overwrite an existing user `.pdf.txt` file.
                Self.writeSidecarExclusively(Data(text.utf8), to: sidecar)
            }
        }

        return ImportedItem(
            relativePath: Workspace.relative(publishedTarget, to: relativeBase, prefix: relativePrefix),
            displayName: publishedTarget.lastPathComponent,
            extCategory: extCategory,
            byteCount: byteCount,
            renamedOnCollision: renamed,
            usedStreamFallback: usedStreamFallback
        )
    }

    nonisolated static func importBatch(
        leases: [ScopedLease],
        into targetFolder: URL = Workspace.root.appendingPathComponent("收件", isDirectory: true),
        boundaryRoot: URL = Workspace.root,
        relativeBase: URL = Workspace.root,
        relativePrefix: String = "",
        extractPDFSidecar: Bool = true,
        applyLocalDataProtection: Bool = true,
        opID: String,
        source: FileImportDiag.Source
    ) -> BatchOutcome {
        defer { leases.forEach { $0.release() } }
        let granted = leases.filter(\.accessGranted).count
        FileImportDiag.logScopeAcquired(
            opID: opID,
            source: source,
            total: leases.count,
            granted: granted,
            notRequired: leases.count - granted
        )

        var imported: [ImportedItem] = []
        var failed: [ImportFailure] = []
        for lease in leases {
            if Task.isCancelled {
                lease.release()
                break
            }
            let safeName = sanitizeFilename(lease.url.lastPathComponent)
            let extCat = FileImportDiag.extensionCategory(forPathExtension: URL(fileURLWithPath: safeName).pathExtension)
            do {
                let item = try importFile(
                    lease,
                    into: targetFolder,
                    boundaryRoot: boundaryRoot,
                    relativeBase: relativeBase,
                    relativePrefix: relativePrefix,
                    extractPDFSidecar: extractPDFSidecar,
                    applyLocalDataProtection: applyLocalDataProtection
                )
                imported.append(item)
                FileImportDiag.logCopySucceeded(
                    opID: opID,
                    source: source,
                    extCategory: item.extCategory,
                    bytes: item.byteCount,
                    renamed: item.renamedOnCollision,
                    fallback: item.usedStreamFallback
                )
            } catch is CancellationError {
                lease.release()
                break
            } catch {
                lease.release()
                let errInfo = FileImportDiag.errorSummary(error)
                let failure = ImportFailure(
                    displayName: safeName,
                    extCategory: extCat,
                    reason: describeError(error),
                    errorDomain: errInfo.domain,
                    errorCode: errInfo.code,
                    isTransient: isTransientError(error)
                )
                failed.append(failure)
                FileImportDiag.logCopyFailed(
                    opID: opID,
                    source: source,
                    extCategory: extCat,
                    error: error
                )
            }
        }
        return BatchOutcome(imported: imported, failed: failed)
    }

    nonisolated static func describeError(_ error: Error) -> String {
        if let importError = error as? ImportError, let desc = importError.errorDescription {
            return desc
        }
        if let workspaceError = error as? WorkspaceError {
            return workspaceError.localizedDescription
        }
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain {
            switch ns.code {
            case NSFileReadNoPermissionError, NSFileWriteNoPermissionError:
                return "没有读取权限，请重新选择或先下载到本地。"
            case NSFileReadNoSuchFileError, NSFileNoSuchFileError:
                return "找不到文件，可能尚未从云端下载完成。"
            case NSFileWriteOutOfSpaceError:
                return "手机存储空间不足。"
            case NSUbiquitousFileUnavailableError,
                 NSUbiquitousFileNotUploadedDueToQuotaError,
                 NSUbiquitousFileUbiquityServerNotAvailable:
                return "iCloud 云端文件暂时不可用，请检查网络后重试。"
            default:
                break
            }
        }
        if ns.domain == NSPOSIXErrorDomain {
            switch Int32(ns.code) {
            case EACCES, EPERM:
                return "没有读取权限，请重新选择或先下载到本地。"
            case ENOENT:
                return "找不到文件，可能已被移动或未下载完成。"
            case ENOSPC:
                return "手机存储空间不足。"
            default:
                break
            }
        }
        let msg = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return msg.isEmpty ? "读取或复制失败。" : msg
    }

    nonisolated static func isTransientError(_ error: Error) -> Bool {
        if case ImportError.diskFrozen = error { return true }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain { return true }
        if ns.domain == NSCocoaErrorDomain && (
            ns.code == NSUbiquitousFileUnavailableError
                || ns.code == NSUbiquitousFileNotUploadedDueToQuotaError
                || ns.code == NSUbiquitousFileUbiquityServerNotAvailable
        ) {
            return true
        }
        return false
    }

    nonisolated static func formatBatchFeedback(
        addedCount: Int,
        failed: [ImportFailure],
        forStudy: Bool = false
    ) -> (message: String, symbol: String, isWarning: Bool, isError: Bool)? {
        if addedCount > 0 && failed.isEmpty {
            let key = forStudy ? "files.importedCount" : "chat.filesAddedCount"
            return (L.format(key, addedCount), "paperclip", false, false)
        }
        if addedCount > 0, let first = failed.first {
            let detail = "「\(first.displayName)」（\(first.reason)）"
            return (L.format("chat.filesAddedPartial", addedCount, failed.count, detail), "exclamationmark.triangle", true, false)
        }
        if let first = failed.first {
            let detail = failed.count == 1
                ? "「\(first.displayName)」：\(first.reason)"
                : "「\(first.displayName)」等 \(failed.count) 个文件：\(first.reason)"
            return (L.format("chat.fileImportFailed", detail), "exclamationmark.triangle", false, true)
        }
        return nil
    }

    nonisolated static func localDayStamp(_ date: Date = Date()) -> String {
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 2026, comps.month ?? 1, comps.day ?? 1)
    }

    // MARK: - Private Copy & Security Helpers

    /// Returns `true` strictly for files placed directly inside `<tempRoot>/<bundle-id>-Inbox/`
    /// by `UIDocumentPickerViewController(..., asCopy: true)`, never matching arbitrary subdirectories.
    nonisolated static func isSystemPickerInboxCopy(
        _ url: URL,
        tempRoot: URL = FileManager.default.temporaryDirectory
    ) -> Bool {
        guard Workspace.isInsideRealRoot(url, root: tempRoot) else { return false }
        let resolvedTemp = tempRoot.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let resolvedFile = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        guard resolvedFile.count >= resolvedTemp.count + 2 else { return false }
        let inboxDirComponent = resolvedFile[resolvedTemp.count]
        return inboxDirComponent.hasSuffix("-Inbox")
    }

    nonisolated private static func isFileExistsError(_ error: NSError) -> Bool {
        if error.domain == NSCocoaErrorDomain && error.code == NSFileWriteFileExistsError {
            return true
        }
        if error.domain == NSPOSIXErrorDomain && Int32(error.code) == EEXIST {
            return true
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isFileExistsError(underlying)
        }
        return false
    }

    nonisolated private static func shouldRetryWithStreamCopy(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain {
            switch ns.code {
            case NSFileWriteNoPermissionError, NSFileWriteUnknownError, NSFileReadUnknownError:
                return true
            default:
                break
            }
        }
        if ns.domain == NSPOSIXErrorDomain {
            switch Int32(ns.code) {
            case EPERM, EACCES, ENOTSUP, EXDEV, EROFS:
                return true
            default:
                break
            }
        }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            return shouldRetryWithStreamCopy(underlying)
        }
        return false
    }

    /// Streams bytes in 64 KiB chunks into `target` (inside a private staging directory) with cooperative cancellation.
    nonisolated private static func streamCopyRegularFile(from source: URL, to target: URL) throws {
        let fm = FileManager.default
        guard fm.createFile(atPath: target.path, contents: nil) else {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError)
        }
        let reader = try FileHandle(forReadingFrom: source)
        defer { try? reader.close() }
        let writer = try FileHandle(forWritingTo: target)
        defer { try? writer.close() }

        while true {
            if Task.isCancelled {
                throw CancellationError()
            }
            let chunk = try reader.read(upToCount: 64 * 1024) ?? Data()
            if chunk.isEmpty { break }
            try writer.write(contentsOf: chunk)
        }
        try writer.synchronize()
    }

    /// Atomically publishes `stagedItem` to the first free name in `targetFolder` using Darwin `RENAME_EXCL`
    /// (or POSIX exclusive `link` + `unlink` for regular files on `ENOTSUP` mounts) so concurrent readers
    /// never see unverified items and existing files are never overwritten.
    nonisolated private static func publishExclusively(
        from stagedItem: URL,
        into targetFolder: URL,
        boundaryRoot: URL,
        safeName: String,
        base: String,
        ext: String
    ) throws -> (url: URL, renamed: Bool) {
        var stagedStat = stat()
        guard lstat(stagedItem.path, &stagedStat) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        let isRegularFile = (stagedStat.st_mode & S_IFMT) == S_IFREG
        var number = 1
        while number <= 10_000 {
            if Task.isCancelled { throw CancellationError() }
            let candidate = number == 1
                ? safeName
                : (ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)")
            let target = targetFolder.appendingPathComponent(candidate)
            guard Workspace.isInsideRealRoot(target, root: boundaryRoot) else {
                throw ImportError.unsafeTargetPath
            }
            let rc = renamex_np(stagedItem.path, target.path, UInt32(RENAME_EXCL))
            if rc == 0 {
                return (target, number > 1)
            }
            let code = errno
            if code == EEXIST {
                number += 1
                continue
            }
            if code == ENOTSUP, isRegularFile {
                let linkRC = Darwin.link(stagedItem.path, target.path)
                if linkRC == 0 {
                    _ = Darwin.unlink(stagedItem.path)
                    return (target, number > 1)
                }
                let linkCode = errno
                if linkCode == EEXIST {
                    number += 1
                    continue
                }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(linkCode))
            }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
        throw ImportError.tooManyNameCollisions
    }

    /// Writes extracted PDF sidecar text into a hidden sibling temp file first, verifies all bytes are flushed,
    /// and atomically publishes via `RENAME_EXCL` so partial writes or existing `.pdf.txt` files are never corrupted/overwritten.
    nonisolated private static func writeSidecarExclusively(_ data: Data, to url: URL) {
        let tempURL = url.deletingLastPathComponent()
            .appendingPathComponent(".clio-sidecar-\(UUID().uuidString)")
        let fd = open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { return }
        defer { _ = Darwin.unlink(tempURL.path) }

        var writeOK = true
        data.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress else { return }
            var remaining = raw.count
            var offset = 0
            while remaining > 0 {
                let written = Darwin.write(fd, ptr.advanced(by: offset), remaining)
                if written < 0 {
                    if errno == EINTR { continue }
                    writeOK = false
                    break
                }
                if written == 0 {
                    writeOK = false
                    break
                }
                offset += written
                remaining -= written
            }
        }
        if writeOK && fsync(fd) != 0 {
            writeOK = false
        }
        let closedOK = (close(fd) == 0)
        guard writeOK, closedOK else { return }

        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: tempURL.path
        )
        let rc = renamex_np(tempURL.path, url.path, UInt32(RENAME_EXCL))
        if rc != 0 && errno == ENOTSUP {
            _ = Darwin.link(tempURL.path, url.path)
        }
    }

    nonisolated private static func containsUnsafeSymlink(at target: URL, boundaryRoot: URL) -> Bool {
        var st = stat()
        guard lstat(target.path, &st) == 0 else {
            return true
        }
        if (st.st_mode & S_IFMT) == S_IFLNK {
            return true
        }
        if !Workspace.isInsideRealRoot(target, root: boundaryRoot) {
            return true
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR else { return false }
        let fm = FileManager.default
        var sawEnumerationError = false
        // Fail closed if the directory tree cannot be enumerated or any entry raises an error during auditing.
        guard let enumerator = fm.enumerator(
            at: target,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: [],
            errorHandler: { _, _ in
                sawEnumerationError = true
                return false
            }
        ) else {
            return true
        }
        while let item = enumerator.nextObject() as? URL {
            var itemStat = stat()
            guard lstat(item.path, &itemStat) == 0 else {
                return true
            }
            if (itemStat.st_mode & S_IFMT) == S_IFLNK {
                return true
            }
            if !Workspace.isInsideRealRoot(item, root: boundaryRoot) {
                return true
            }
        }
        return sawEnumerationError
    }

    nonisolated private static func applyProtectionAndPermissions(at target: URL) {
        let fm = FileManager.default
        func hardenOne(_ url: URL) {
            var st = stat()
            guard lstat(url.path, &st) == 0 else { return }
            let isDir = (st.st_mode & S_IFMT) == S_IFDIR
            if !isDir {
                let currentMode = st.st_mode & 0o777
                if (currentMode & 0o600) != 0o600 {
                    _ = chmod(url.path, currentMode | 0o600)
                }
            }
            try? fm.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: url.path
            )
        }
        hardenOne(target)
        var st = stat()
        if lstat(target.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR,
           let enumerator = fm.enumerator(at: target, includingPropertiesForKeys: nil) {
            while let item = enumerator.nextObject() as? URL {
                hardenOne(item)
            }
        }
    }

    nonisolated private static func fileSize(at url: URL) -> Int64 {
        let fm = FileManager.default
        if let attrs = try? fm.attributesOfItem(atPath: url.path),
           let type = attrs[.type] as? FileAttributeType {
            if type == .typeRegular, let size = attrs[.size] as? NSNumber {
                return size.int64Value
            }
            if type == .typeDirectory,
               let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) {
                var sum: Int64 = 0
                while let item = enumerator.nextObject() as? URL {
                    if let sz = (try? item.resourceValues(forKeys: [.fileSizeKey]).fileSize) {
                        sum += Int64(sz)
                    }
                }
                return sum
            }
        }
        return 0
    }
}

extension ChatPage {
    // MARK: Attachments

    func bring(_ kind: AttachKind) {
        switch kind {
        case .photos:
            pickerShown = true
        case .camera:
            takingPhoto = true
        case .files:
            requestFileImport(source: .formal)
        case .desk:
            deskPicking = true
        case .scan:
            scanning = true
        }
    }

    func requestFileImport(source: ChatFileImportRequest.Origin) {
        let opID = FileImportDiag.newOpID()
        let diagSource: FileImportDiag.Source = source == .casual ? .casual : .formal
        FileImportDiag.logRequested(opID: opID, source: diagSource, chatKey: chat.key)
        setComposerFocused(false)
        fileImportRequest = ChatFileImportRequest(
            id: UUID(),
            opID: opID,
            origin: source,
            targetChatKey: chat.key
        )
    }

    func handleFileImportPicked(
        request: ChatFileImportRequest,
        leases: [InboxImport.ScopedLease]
    ) {
        let diagSource: FileImportDiag.Source = request.origin == .casual ? .casual : .formal
        FileImportDiag.logCallbackPicked(opID: request.opID, source: diagSource, count: leases.count)
        guard !leases.isEmpty else { return }
        receive(
            leases: leases,
            opID: request.opID,
            source: diagSource,
            origin: request.origin,
            targetChatKey: request.targetChatKey
        )
    }

    func handleFileImportCancelled(request: ChatFileImportRequest) {
        let diagSource: FileImportDiag.Source = request.origin == .casual ? .casual : .formal
        FileImportDiag.logCallbackCancelled(opID: request.opID, source: diagSource)
    }

    func handleFileImportPresentationFailed(request: ChatFileImportRequest, error: Error) {
        let diagSource: FileImportDiag.Source = request.origin == .casual ? .casual : .formal
        FileImportDiag.logCallbackFailed(opID: request.opID, source: diagSource, error: error)
        Haptics.lock()
        let message: String
        if case .noFilesReturned? = error as? ChatDocumentPickerCoordinator.PickerError {
            message = error.localizedDescription
        } else {
            message = L.t("chat.filePickerUnavailable")
        }
        ToastCenter.shared.show(
            message,
            symbol: "exclamationmark.triangle",
            tint: Ink.stop,
            duration: 3.6
        )
    }

    /// Keep the pasted text until its attachment is ready and the same draft is still on screen.
    func keepLongPaste(_ old: String, _ new: String) {
        pasteTask?.cancel()
        preparingLongPaste = false
        guard !Disk.frozen, new.utf8.count > DraftInput.pasteLimit else { return }
        let largeChange = new.utf8.count - old.utf8.count > DraftInput.pasteLimit
        preparingLongPaste = largeChange
        let revision = attachmentRevision
        pasteTask = Task {
            defer { if !Task.isCancelled { preparingLongPaste = false } }
            if !largeChange {
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            }
            let worker = Task.detached(priority: .userInitiated) { () -> (URL, String, Int)? in
                guard !Disk.frozen, let pasted = DraftInput.longInsertion(from: old, to: new), !Task.isCancelled else { return nil }
                let inbox = Workspace.root.appendingPathComponent("收件", isDirectory: true)
                let stamp = InboxImport.localDayStamp()
                let id = UUID().uuidString.prefix(8)
                let file = inbox.appendingPathComponent("粘贴片段-\(stamp)-\(id).txt")
                do {
                    try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
                    guard Workspace.isInsideRealRoot(inbox, root: Workspace.root),
                          Workspace.isInsideRealRoot(file, root: inbox) else { return nil }
                    try Data(pasted.utf8).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                    return (file, Workspace.relative(file), pasted.count)
                } catch {
                    return nil
                }
            }
            let prepared = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard let (url, path, count) = prepared else { return }
            guard !Task.isCancelled, revision == attachmentRevision, draft == new else {
                _ = await Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: url) }.value
                return
            }
            draft = old
            withAnimation(Ink.Motion.settle) { files.append(path) }
            say(L.format("chat.pasteAttached", count, path))
        }
    }

    /// Convenience entrypoint for direct URL arrays (kept compatible with existing call sites and tests).
    func receive(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let opID = FileImportDiag.newOpID()
        let leases = urls.map { InboxImport.ScopedLease($0) }
        FileImportDiag.logCallbackPicked(opID: opID, source: .formal, count: leases.count)
        receive(
            leases: leases,
            opID: opID,
            source: .formal,
            origin: .formal,
            targetChatKey: chat.key
        )
    }

    /// Unified file-import pipeline shared by Formal Chat and Casual Track.
    func receive(
        leases: [InboxImport.ScopedLease],
        opID: String,
        source: FileImportDiag.Source,
        origin: ChatFileImportRequest.Origin,
        targetChatKey: String
    ) {
        guard !leases.isEmpty else { return }
        if Disk.frozen {
            leases.forEach { $0.release() }
            FileImportDiag.logCommit(
                opID: opID,
                source: source,
                chatKey: targetChatKey,
                revMatch: true,
                chatMatch: chat.key == targetChatKey,
                added: 0,
                failed: leases.count,
                totalFiles: files.count,
                skipReason: "diskFrozen"
            )
            Haptics.lock()
            ToastCenter.shared.show(
                InboxImport.ImportError.diskFrozen.localizedDescription,
                symbol: "exclamationmark.triangle",
                tint: Ink.stop,
                duration: 3.6
            )
            return
        }

        let revision = attachmentRevision
        let taskID = UUID()
        let batchCount = leases.count
        fileImportCountsByTask[taskID] = batchCount
        FileImportDiag.logHostRefresh(
            opID: opID,
            source: source,
            chatKey: targetChatKey,
            filesCount: files.count,
            importingCount: importingFileCount
        )

        let task = Task { @MainActor in
            defer {
                fileImportTasks.removeValue(forKey: taskID)
                fileImportCountsByTask.removeValue(forKey: taskID)
                FileImportDiag.logHostRefresh(
                    opID: opID,
                    source: source,
                    chatKey: targetChatKey,
                    filesCount: files.count,
                    importingCount: importingFileCount
                )
            }

            let worker = Task.detached(priority: .userInitiated) { () -> InboxImport.BatchOutcome in
                InboxImport.importBatch(
                    leases: leases,
                    opID: opID,
                    source: source
                )
            }
            let outcome = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }

            let revMatch = (revision == attachmentRevision)
            let chatMatch = (chat.key == targetChatKey)
            guard !Task.isCancelled, revMatch, chatMatch else {
                let reason = Task.isCancelled ? "cancelled" : (!chatMatch ? "chatSwitched" : "revisionChanged")
                FileImportDiag.logCommit(
                    opID: opID,
                    source: source,
                    chatKey: targetChatKey,
                    revMatch: revMatch,
                    chatMatch: chatMatch,
                    added: 0,
                    failed: outcome.failed.count,
                    totalFiles: files.count,
                    skipReason: reason
                )
                return
            }

            var addedCount = 0
            if !outcome.paths.isEmpty {
                withAnimation(Ink.Motion.settle) {
                    for rel in outcome.paths where !files.contains(rel) {
                        files.append(rel)
                        addedCount += 1
                    }
                }
            }

            if addedCount > 0 {
                draftAttachmentsEdited = true
                if draftAttachmentsLoaded {
                    DraftAttachments.save(
                        photos: photos,
                        files: files,
                        chat: chat.key,
                        queuedIds: draftAttachmentQueuedIds
                    )
                }
                if origin == .casual {
                    // Transfer all live 2.5s burst segments + current composer text into Formal Chat and
                    // clear Casual's persisted Canonical draft ONLY AFTER Formal's atomic disk save confirms.
                    var casualParts = (casualDraftBox.onDrainPendingBurst?() ?? [])
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    let liveCasual = casualDraftBox.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !liveCasual.isEmpty {
                        casualParts.append(liveCasual)
                    }
                    let combinedCasual = casualParts.joined(separator: "\n")
                    let handedOffBotID = bot.id
                    if !combinedCasual.isEmpty {
                        casualDraftBox.text = ""
                        casualDraftBox.didHandoffToFormal = true
                        draft = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? combinedCasual
                            : draft + "\n\n" + combinedCasual
                        let snapshot = draftState.prepareAtomicSave()
                        DraftTextStore.save(snapshot, for: chat.key) { ok in
                            if ok {
                                CasualTrackController.sharedStore.clearDraft(botID: handedOffBotID)
                            }
                        }
                    }
                    trackMode = .formal
                }
            }

            FileImportDiag.logCommit(
                opID: opID,
                source: source,
                chatKey: targetChatKey,
                revMatch: revMatch,
                chatMatch: chatMatch,
                added: addedCount,
                failed: outcome.failed.count,
                totalFiles: files.count
            )

            if addedCount > 0 {
                Haptics.tick(0.6)
            } else if !outcome.failed.isEmpty {
                Haptics.lock()
            }

            if origin == .casual, addedCount > 0, outcome.failed.isEmpty {
                ToastCenter.shared.show(
                    L.format("chat.casualFilesHandoff", addedCount),
                    symbol: "paperclip",
                    tint: Ink.accent,
                    duration: 2.8
                )
            } else if let feedback = InboxImport.formatBatchFeedback(addedCount: addedCount, failed: outcome.failed) {
                ToastCenter.shared.show(
                    feedback.message,
                    symbol: feedback.symbol,
                    tint: feedback.isError ? Ink.stop : (feedback.isWarning ? Ink.warn : Ink.ok),
                    duration: (feedback.isError || feedback.isWarning) ? 4.4 : 2.4
                )
            }
        }
        fileImportTasks[taskID] = task
    }

    /// What goes after the message so the companion knows about the files.
    var fileNote: String {
        guard !files.isEmpty else { return "" }
        let mountPrefix = MountedFolders.virtualFolder + "/"
        let hasMounted = files.contains { $0.hasPrefix(mountPrefix) }
        let lines = files.map { path -> String in
            let pdf = !path.hasPrefix(mountPrefix)
                && path.lowercased().hasSuffix(".pdf")
                && FileManager.default.fileExists(atPath: (Workspace.resolve(path + ".txt")?.path ?? ""))
            return "- 书案/\(path)" + (pdf ? "（PDF：用 read_pdf 按页读；文字也抽出到了 \(path).txt）" : "")
        }
        let header = hasMounted
            ? "［我附带的文件（其中 书案/\(MountedFolders.virtualFolder)/… 是挂载的外部文件夹，请直接用 read_file、read_pdf、view_image 等文件工具读，不经过斗室 shell；其余在书案里也可在斗室 /root/desk 访问）：\n"
            : "［我放进书案的文件（书案路径；斗室里是 /root/desk 下同名路径），可以用 read_file 读、read_pdf 读 PDF、view_image 看图，或用 shell 处理：\n"
        return "\n\n" + header + lines.joined(separator: "\n") + "］"
    }
}
