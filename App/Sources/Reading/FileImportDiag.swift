import CryptoKit
import Foundation
import os

/// Privacy-safe diagnostic logger for the entire file import lifecycle.
/// Strictly refuses raw URLs, file paths, filenames, untrusted error domains, or file contents;
/// logs only anonymized tokens, closed-whitelist categories, counts, booleans, and error codes.
enum FileImportDiag {
    enum Source: String, Sendable {
        case formal
        case casual
        case study
        case openURL
        case share
    }

    private static let logger = Logger(subsystem: "io.github.lllhr94.clio", category: "file-import")

    nonisolated static func newOpID() -> String {
        String(UUID().uuidString.prefix(6)).lowercased()
    }

    /// Anonymizes a chat key into a short stable token (`bot#a1b2c3`, `room#a1b2c3`, `study#000000`).
    nonisolated static func chatToken(_ chatKey: String) -> String {
        let prefix: String
        if chatKey.hasPrefix("room-") {
            prefix = "room"
        } else if chatKey.hasPrefix("bot-") {
            prefix = "bot"
        } else if chatKey.isEmpty {
            prefix = "none"
        } else {
            prefix = "chat"
        }
        let digest = SHA256.hash(data: Data(chatKey.utf8))
        let hex = digest.prefix(3).map { String(format: "%02x", $0) }.joined()
        return "\(prefix)#\(hex)"
    }

    /// Maps an arbitrary file extension to a closed privacy-safe category.
    nonisolated static func extensionCategory(forPathExtension rawExt: String) -> String {
        switch rawExt.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "txt", "text", "log": return "txt"
        case "md", "markdown": return "md"
        case "pdf": return "pdf"
        case "doc", "docx", "rtf", "pages": return "docx"
        case "xls", "xlsx", "csv", "tsv", "numbers": return "xlsx"
        case "ppt", "pptx", "key": return "pptx"
        case "zip", "tar", "gz", "tgz", "7z", "rar": return "zip"
        case "json", "yaml", "yml", "xml", "plist": return "data"
        case "png", "jpg", "jpeg", "heic", "webp", "gif", "svg": return "image"
        case "mp3", "m4a", "wav", "aac", "flac": return "audio"
        case "mp4", "mov", "m4v": return "video"
        case "swift", "py", "js", "ts", "html", "css", "sh", "c", "cpp", "h", "go", "rs", "java": return "code"
        case "": return "none"
        default: return "other"
        }
    }

    /// Maps arbitrary `NSError.domain` strings to a closed allowlist so third-party File Providers
    /// cannot leak paths, account names, or bundle identifiers into diagnostics.
    nonisolated static func safeErrorDomain(_ rawDomain: String) -> String {
        switch rawDomain {
        case NSCocoaErrorDomain: return "cocoa"
        case NSPOSIXErrorDomain: return "posix"
        case NSURLErrorDomain: return "url"
        case NSOSStatusErrorDomain: return "osstatus"
        case "NSFileProviderErrorDomain": return "fileprovider"
        case "Clio.InboxImport.ImportError", "Clio.InboxImport": return "clio.import"
        case "Clio.ChatDocumentPickerCoordinator.PickerError": return "clio.picker"
        case "Craft.WorkspaceError", "Clio.WorkspaceError": return "clio.workspace"
        case "MountedFolders": return "clio.mount"
        case "Share": return "clio.share"
        default:
            if rawDomain.hasPrefix("com.apple.") {
                return "apple"
            }
            return "external"
        }
    }

    nonisolated static func errorSummary(_ error: Error) -> (domain: String, code: Int) {
        if error is InboxImport.ImportError {
            let ns = error as NSError
            return ("clio.import", ns.code)
        }
        let ns = error as NSError
        return (safeErrorDomain(ns.domain), ns.code)
    }

    nonisolated static func logRequested(opID: String, source: Source, chatKey: String) {
        let line = "[FileImport op=\(opID) src=\(source.rawValue)] stage=request chat=\(chatToken(chatKey))"
        emit(line, trail: "请求选文件(\(source.rawValue))")
    }

    nonisolated static func logPresenter(
        opID: String,
        source: Source,
        state: String,
        detail: String? = nil
    ) {
        let extra = detail.map { " \($0)" } ?? ""
        let line = "[FileImport op=\(opID) src=\(source.rawValue)] stage=present state=\(state)\(extra)"
        emit(line, trail: nil)
    }

    nonisolated static func logCallbackPicked(opID: String, source: Source, count: Int) {
        let line = "[FileImport op=\(opID) src=\(source.rawValue)] stage=callback outcome=picked count=\(count)"
        emit(line, trail: "选文件返回(\(count))")
    }

    nonisolated static func logCallbackCancelled(opID: String, source: Source) {
        let line = "[FileImport op=\(opID) src=\(source.rawValue)] stage=callback outcome=cancelled"
        emit(line, trail: "取消选文件")
    }

    nonisolated static func logCallbackFailed(opID: String, source: Source, error: Error) {
        let err = errorSummary(error)
        let line = "[FileImport op=\(opID) src=\(source.rawValue)] stage=callback outcome=failed domain=\(err.domain) code=\(err.code)"
        emit(line, trail: "选文件报错(\(err.code))")
    }

    nonisolated static func logScopeAcquired(
        opID: String,
        source: Source,
        total: Int,
        granted: Int,
        notRequired: Int
    ) {
        let line = "[FileImport op=\(opID) src=\(source.rawValue)] stage=scope total=\(total) granted=\(granted) notRequired=\(notRequired)"
        emit(line, trail: nil)
    }

    nonisolated static func logCopySucceeded(
        opID: String,
        source: Source,
        extCategory: String,
        bytes: Int64,
        renamed: Bool,
        fallback: Bool
    ) {
        let line = "[FileImport op=\(opID) src=\(source.rawValue)] stage=copy ok=1 ext=\(extCategory) bytes=\(bytes) renamed=\(renamed ? 1 : 0) fallback=\(fallback ? 1 : 0)"
        emit(line, trail: nil)
    }

    nonisolated static func logCopyFailed(
        opID: String,
        source: Source,
        extCategory: String,
        error: Error
    ) {
        let err = errorSummary(error)
        let line = "[FileImport op=\(opID) src=\(source.rawValue)] stage=copy ok=0 ext=\(extCategory) domain=\(err.domain) code=\(err.code)"
        emit(line, trail: nil)
    }

    nonisolated static func logCommit(
        opID: String,
        source: Source,
        chatKey: String,
        revMatch: Bool,
        chatMatch: Bool,
        added: Int,
        failed: Int,
        totalFiles: Int,
        skipReason: String? = nil
    ) {
        let skip = skipReason.map { " skip=\($0)" } ?? ""
        let line = "[FileImport op=\(opID) src=\(source.rawValue)] stage=commit chat=\(chatToken(chatKey)) revMatch=\(revMatch ? 1 : 0) chatMatch=\(chatMatch ? 1 : 0) added=\(added) failed=\(failed) totalFiles=\(totalFiles)\(skip)"
        emit(line, trail: skipReason == nil ? "提交附件(+\(added)/!\(failed))" : "跳过附件(\(skipReason ?? ""))")
    }

    nonisolated static func logHostRefresh(
        opID: String,
        source: Source,
        chatKey: String,
        filesCount: Int,
        importingCount: Int
    ) {
        let line = "[FileImport op=\(opID) src=\(source.rawValue)] stage=hostRefresh chat=\(chatToken(chatKey)) files=\(filesCount) importing=\(importingCount)"
        emit(line, trail: nil)
    }

    nonisolated private static func emit(_ line: String, trail: String?) {
        logger.notice("\(line, privacy: .public)")
        Diag.note(line)
        if let trail {
            DiagTrail.record(trail)
        }
    }
}
