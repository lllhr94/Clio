import CoreFoundation
import Foundation
import zlib
#if canImport(Darwin)
import Darwin
#endif

/// Pure-Swift + system `zlib` archive reader & safe extractor supporting `.zip`, `.tar`, `.tar.gz`, `.tgz`, and `.gz`.
/// Zero third-party dependencies. Guards against compression bombs, path traversal, and symlink escapes:
/// external/any symlinks and hardlinks inside archives are safely skipped and reported rather than materialized.
public enum ArchiveReader {
    public enum ArchiveFormat: String, Sendable, Equatable, CaseIterable {
        case zip
        case tar
        case tarGz = "tar.gz"
        case gz

        public var displayName: String {
            switch self {
            case .zip: "ZIP"
            case .tar: "TAR"
            case .tarGz: "TAR.GZ"
            case .gz: "GZIP"
            }
        }
    }

    public struct Limits: Sendable, Equatable {
        public var maxCompressedBytes: Int
        public var maxUncompressedTotalBytes: Int
        public var maxSingleFileBytes: Int
        public var maxEntryCount: Int

        public init(
            maxCompressedBytes: Int = 64 * 1024 * 1024,
            maxUncompressedTotalBytes: Int = 128 * 1024 * 1024,
            maxSingleFileBytes: Int = 32 * 1024 * 1024,
            maxEntryCount: Int = 2_000
        ) {
            self.maxCompressedBytes = maxCompressedBytes
            self.maxUncompressedTotalBytes = maxUncompressedTotalBytes
            self.maxSingleFileBytes = maxSingleFileBytes
            self.maxEntryCount = maxEntryCount
        }

        public static let `default` = Limits()
    }

    public struct ArchiveEntry: Identifiable, Hashable, Sendable {
        public var id: String { path }
        public let path: String
        public let size: Int
        public let isDirectory: Bool
        public let isLink: Bool
        public let linkTarget: String?
        public let modified: Date?

        public init(
            path: String,
            size: Int,
            isDirectory: Bool,
            isLink: Bool = false,
            linkTarget: String? = nil,
            modified: Date? = nil
        ) {
            self.path = path
            self.size = size
            self.isDirectory = isDirectory
            self.isLink = isLink
            self.linkTarget = linkTarget
            self.modified = modified
        }
    }

    public struct SkippedLink: Equatable, Hashable, Sendable {
        public let path: String
        public let target: String?
        public let reason: String

        public init(path: String, target: String?, reason: String) {
            self.path = path
            self.target = target
            self.reason = reason
        }
    }

    public struct ExtractionReport: Equatable, Sendable {
        public let format: ArchiveFormat
        public let destination: URL
        public let extractedFiles: [String]
        public let skippedLinks: [SkippedLink]
        public let totalBytes: Int

        public init(
            format: ArchiveFormat,
            destination: URL,
            extractedFiles: [String],
            skippedLinks: [SkippedLink],
            totalBytes: Int
        ) {
            self.format = format
            self.destination = destination
            self.extractedFiles = extractedFiles
            self.skippedLinks = skippedLinks
            self.totalBytes = totalBytes
        }
    }

    public enum ArchiveError: LocalizedError, Equatable, Sendable {
        case unsupportedFormat(String)
        case fileTooLarge(Int, limit: Int)
        case uncompressedLimitExceeded(limit: Int)
        case tooManyEntries(limit: Int)
        case singleFileTooLarge(String, size: Int, limit: Int)
        case unsafePath(String)
        case entryNotFound(String)
        case entryIsLink(String, target: String?)
        case entryIsDirectory(String)
        case corrupted(String)
        case unsupportedCompressionMethod(UInt16)
        case ioError(String)

        public var errorDescription: String? {
            switch self {
            case .unsupportedFormat(let name):
                return "不支持的压缩包格式：\(name)"
            case .fileTooLarge(let actual, let limit):
                return "压缩包太大了（\(actual / (1024 * 1024)) MB，上限 \(limit / (1024 * 1024)) MB）。"
            case .uncompressedLimitExceeded(let limit):
                return "解压后的总大小超过安全上限（\(limit / (1024 * 1024)) MB），已中止。"
            case .tooManyEntries(let limit):
                return "压缩包内文件过多（超过 \(limit) 个），已中止。"
            case .singleFileTooLarge(let path, _, let limit):
                return "包内文件「\(path)」超过单文件上限（\(limit / (1024 * 1024)) MB）。"
            case .unsafePath(let path):
                return "压缩包内包含不安全路径「\(path)」，已拦截。"
            case .entryNotFound(let path):
                return "压缩包里找不到文件「\(path)」。"
            case .entryIsLink(let path, let target):
                if let target, !target.isEmpty {
                    return "「\(path)」是指向「\(target)」的链接，出于安全考虑不直接读取。"
                }
                return "「\(path)」是符号链接，出于安全考虑不直接读取。"
            case .entryIsDirectory(let path):
                return "「\(path)」是一个文件夹，不是文件。"
            case .corrupted(let reason):
                return "压缩包内容损坏或格式无效：\(reason)"
            case .unsupportedCompressionMethod(let method):
                return "不支持的 ZIP 压缩算法（method \(method)）。"
            case .ioError(let message):
                return "读写压缩包失败：\(message)"
            }
        }
    }

    // MARK: - Format Detection & Path Safety

    public static func isArchiveURL(_ url: URL) -> Bool {
        isArchiveFileName(url.lastPathComponent)
    }

    public static func isArchiveFileName(_ fileName: String) -> Bool {
        let lower = fileName.lowercased()
        return lower.hasSuffix(".zip")
            || lower.hasSuffix(".tar")
            || lower.hasSuffix(".tar.gz")
            || lower.hasSuffix(".tgz")
            || lower.hasSuffix(".gz")
    }

    public static func detectFormat(fileName: String, data: Data) -> ArchiveFormat? {
        let lower = fileName.lowercased()
        if data.count >= 4 {
            let b0 = data[data.startIndex]
            let b1 = data[data.startIndex + 1]
            let b2 = data[data.startIndex + 2]
            let b3 = data[data.startIndex + 3]
            if b0 == 0x50 && b1 == 0x4B && ((b2 == 0x03 && b3 == 0x04) || (b2 == 0x05 && b3 == 0x06) || (b2 == 0x07 && b3 == 0x08)) {
                return .zip
            }
            if b0 == 0x1F && b1 == 0x8B {
                if lower.hasSuffix(".tar.gz") || lower.hasSuffix(".tgz") {
                    return .tarGz
                }
                if let head = try? gunzipPrefix(data, maxBytes: 1024), looksLikeTar(head) {
                    return .tarGz
                }
                return .gz
            }
        }
        if looksLikeTar(data) {
            return .tar
        }
        if lower.hasSuffix(".zip") { return .zip }
        if lower.hasSuffix(".tar.gz") || lower.hasSuffix(".tgz") { return .tarGz }
        if lower.hasSuffix(".tar") { return .tar }
        if lower.hasSuffix(".gz") { return .gz }
        return nil
    }

    /// Normalizes a relative archive entry path and rejects path traversal, absolute paths, and NUL bytes.
    public static func sanitizeRelativePath(_ raw: String) throws -> String? {
        if raw.contains("\0") {
            throw ArchiveError.unsafePath(raw)
        }
        var normalized = raw.replacingOccurrences(of: "\\", with: "/")
        while normalized.hasPrefix("./") {
            normalized.removeFirst(2)
        }
        while normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        if normalized.isEmpty || normalized == "." {
            return nil
        }
        if normalized.hasPrefix("/") {
            throw ArchiveError.unsafePath(raw)
        }
        // Reject Windows drive letter prefixes like "C:/..."
        if normalized.count >= 2 {
            let second = normalized[normalized.index(after: normalized.startIndex)]
            if second == ":" {
                throw ArchiveError.unsafePath(raw)
            }
        }
        let components = normalized.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        var clean: [String] = []
        clean.reserveCapacity(components.count)
        for comp in components {
            if comp.isEmpty || comp == "." { continue }
            if comp == ".." {
                throw ArchiveError.unsafePath(raw)
            }
            clean.append(comp)
        }
        guard !clean.isEmpty else { return nil }
        return clean.joined(separator: "/")
    }

    /// Filters OS noise entries like `__MACOSX/` and `.DS_Store`.
    private static func isMetadataNoise(_ cleanPath: String) -> Bool {
        if cleanPath == "__MACOSX" || cleanPath.hasPrefix("__MACOSX/") { return true }
        let last = (cleanPath as NSString).lastPathComponent
        if last == ".DS_Store" || last.hasPrefix("._") { return true }
        return false
    }

    // MARK: - Public Operations

    public static func list(at url: URL, limits: Limits = .default) throws -> (format: ArchiveFormat, entries: [ArchiveEntry]) {
        let data = try loadBoundedData(from: url, limit: limits.maxCompressedBytes)
        return try list(data: data, fileName: url.lastPathComponent, limits: limits)
    }

    public static func list(data: Data, fileName: String, limits: Limits = .default) throws -> (format: ArchiveFormat, entries: [ArchiveEntry]) {
        guard data.count <= limits.maxCompressedBytes else {
            throw ArchiveError.fileTooLarge(data.count, limit: limits.maxCompressedBytes)
        }
        guard let format = detectFormat(fileName: fileName, data: data) else {
            throw ArchiveError.unsupportedFormat(fileName)
        }
        switch format {
        case .zip:
            let records = try parseZipDirectory(data, limits: limits)
            let entries = records.map { rec in
                ArchiveEntry(
                    path: rec.path,
                    size: rec.uncompressedSize,
                    isDirectory: rec.isDirectory,
                    isLink: rec.isSymlink,
                    linkTarget: nil,
                    modified: rec.modified
                )
            }
            return (.zip, entries)
        case .tar:
            let records = try parseTar(data, limits: limits)
            return (.tar, records.map(\.entry))
        case .tarGz:
            let tarData = try gunzip(data, maxOutputBytes: limits.maxUncompressedTotalBytes)
            let records = try parseTar(tarData, limits: limits)
            return (.tarGz, records.map(\.entry))
        case .gz:
            let raw = try gunzip(data, maxOutputBytes: limits.maxSingleFileBytes)
            let innerName = strippedGzipName(from: fileName)
            let entry = ArchiveEntry(path: innerName, size: raw.count, isDirectory: false)
            return (.gz, [entry])
        }
    }

    public static func readEntry(_ entryPath: String, in url: URL, limits: Limits = .default) throws -> Data {
        let data = try loadBoundedData(from: url, limit: limits.maxCompressedBytes)
        return try readEntry(entryPath, in: data, fileName: url.lastPathComponent, limits: limits)
    }

    public static func readEntry(_ entryPath: String, in data: Data, fileName: String, limits: Limits = .default) throws -> Data {
        guard data.count <= limits.maxCompressedBytes else {
            throw ArchiveError.fileTooLarge(data.count, limit: limits.maxCompressedBytes)
        }
        guard let wanted = try sanitizeRelativePath(entryPath) else {
            throw ArchiveError.entryNotFound(entryPath)
        }
        guard let format = detectFormat(fileName: fileName, data: data) else {
            throw ArchiveError.unsupportedFormat(fileName)
        }
        switch format {
        case .zip:
            let records = try parseZipDirectory(data, limits: limits)
            guard let record = records.first(where: { $0.path == wanted }) else {
                throw ArchiveError.entryNotFound(wanted)
            }
            if record.isSymlink { throw ArchiveError.entryIsLink(wanted, target: nil) }
            if record.isDirectory { throw ArchiveError.entryIsDirectory(wanted) }
            if record.uncompressedSize > limits.maxSingleFileBytes {
                throw ArchiveError.singleFileTooLarge(wanted, size: record.uncompressedSize, limit: limits.maxSingleFileBytes)
            }
            return try extractZipRecord(record, from: data, maxBytes: limits.maxSingleFileBytes)
        case .tar:
            let records = try parseTar(data, limits: limits)
            return try readTarRecord(wanted: wanted, from: records, limits: limits)
        case .tarGz:
            let tarData = try gunzip(data, maxOutputBytes: limits.maxUncompressedTotalBytes)
            let records = try parseTar(tarData, limits: limits)
            return try readTarRecord(wanted: wanted, from: records, limits: limits)
        case .gz:
            let innerName = strippedGzipName(from: fileName)
            guard wanted == innerName || wanted == fileName else {
                throw ArchiveError.entryNotFound(wanted)
            }
            return try gunzip(data, maxOutputBytes: limits.maxSingleFileBytes)
        }
    }

    public static func extract(at url: URL, to destination: URL, limits: Limits = .default) throws -> ExtractionReport {
        let data = try loadBoundedData(from: url, limit: limits.maxCompressedBytes)
        return try extract(data: data, fileName: url.lastPathComponent, to: destination, limits: limits)
    }

    public static func extract(
        data: Data,
        fileName: String,
        to destination: URL,
        limits: Limits = .default
    ) throws -> ExtractionReport {
        guard data.count <= limits.maxCompressedBytes else {
            throw ArchiveError.fileTooLarge(data.count, limit: limits.maxCompressedBytes)
        }
        guard let format = detectFormat(fileName: fileName, data: data) else {
            throw ArchiveError.unsupportedFormat(fileName)
        }

        let fm = FileManager.default
        let parent = destination.deletingLastPathComponent()
        guard !fm.fileExists(atPath: destination.path),
              (try? fm.destinationOfSymbolicLink(atPath: destination.path)) == nil else {
            throw ArchiveError.ioError("目标已存在，请选一个新文件夹。")
        }
        let staging = parent.appendingPathComponent(".clio-unpack-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch {
            throw ArchiveError.ioError(error.localizedDescription)
        }
        defer { try? fm.removeItem(at: staging) }
        let realDestRoot = staging.resolvingSymlinksInPath().standardizedFileURL

        var extracted: [String] = []
        var skippedLinks: [SkippedLink] = []
        var totalBytes = 0

        func writeFile(relativePath: String, payload: Data) throws {
            guard payload.count <= limits.maxSingleFileBytes else {
                throw ArchiveError.singleFileTooLarge(relativePath, size: payload.count, limit: limits.maxSingleFileBytes)
            }
            totalBytes += payload.count
            guard totalBytes <= limits.maxUncompressedTotalBytes else {
                throw ArchiveError.uncompressedLimitExceeded(limit: limits.maxUncompressedTotalBytes)
            }
            let target = relativePath.split(separator: "/").reduce(realDestRoot) {
                $0.appendingPathComponent(String($1))
            }
            let parent = target.deletingLastPathComponent()
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            let resolvedParent = parent.resolvingSymlinksInPath().standardizedFileURL.path
            let rootPath = realDestRoot.path
            guard resolvedParent == rootPath || resolvedParent.hasPrefix(rootPath + "/") else {
                throw ArchiveError.unsafePath(relativePath)
            }
            try payload.write(to: target, options: .atomic)
            extracted.append(relativePath)
        }

        switch format {
        case .zip:
            let records = try parseZipDirectory(data, limits: limits)
            for rec in records {
                if rec.isSymlink {
                    skippedLinks.append(SkippedLink(path: rec.path, target: nil, reason: "压缩包内的符号链接已安全跳过"))
                    continue
                }
                if rec.isDirectory {
                    let dir = rec.path.split(separator: "/").reduce(realDestRoot) {
                        $0.appendingPathComponent(String($1), isDirectory: true)
                    }
                    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                    continue
                }
                let payload = try extractZipRecord(rec, from: data, maxBytes: limits.maxSingleFileBytes)
                try writeFile(relativePath: rec.path, payload: payload)
            }
        case .tar:
            let records = try parseTar(data, limits: limits)
            for rec in records {
                if rec.entry.isLink {
                    skippedLinks.append(SkippedLink(
                        path: rec.entry.path,
                        target: rec.entry.linkTarget,
                        reason: "外部或符号链接已安全跳过"
                    ))
                    continue
                }
                if rec.entry.isDirectory {
                    let dir = rec.entry.path.split(separator: "/").reduce(realDestRoot) {
                        $0.appendingPathComponent(String($1), isDirectory: true)
                    }
                    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                    continue
                }
                try writeFile(relativePath: rec.entry.path, payload: rec.payload)
            }
        case .tarGz:
            let tarData = try gunzip(data, maxOutputBytes: limits.maxUncompressedTotalBytes)
            let records = try parseTar(tarData, limits: limits)
            for rec in records {
                if rec.entry.isLink {
                    skippedLinks.append(SkippedLink(
                        path: rec.entry.path,
                        target: rec.entry.linkTarget,
                        reason: "外部或符号链接已安全跳过"
                    ))
                    continue
                }
                if rec.entry.isDirectory {
                    let dir = rec.entry.path.split(separator: "/").reduce(realDestRoot) {
                        $0.appendingPathComponent(String($1), isDirectory: true)
                    }
                    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                    continue
                }
                try writeFile(relativePath: rec.entry.path, payload: rec.payload)
            }
        case .gz:
            let raw = try gunzip(data, maxOutputBytes: limits.maxSingleFileBytes)
            let innerName = strippedGzipName(from: fileName)
            let safeName = (try sanitizeRelativePath(innerName)) ?? "decompressed.bin"
            try writeFile(relativePath: safeName, payload: raw)
        }

        try Task.checkCancellation()
        #if canImport(Darwin)
        // Publish on the same volume without replacing a destination created during extraction.
        let moveError: Int32? = try staging.withUnsafeFileSystemRepresentation { source in
            try destination.withUnsafeFileSystemRepresentation { target in
                guard let source, let target else { throw ArchiveError.ioError("无法读取解压路径。") }
                return renamex_np(source, target, UInt32(RENAME_EXCL)) == 0 ? nil : errno
            }
        }
        if let moveError {
            throw ArchiveError.ioError(NSError(domain: NSPOSIXErrorDomain, code: Int(moveError)).localizedDescription)
        }
        #else
        try fm.moveItem(at: staging, to: destination)
        #endif
        return ExtractionReport(
            format: format,
            destination: destination.resolvingSymlinksInPath().standardizedFileURL,
            extractedFiles: extracted,
            skippedLinks: skippedLinks,
            totalBytes: totalBytes
        )
    }

    // MARK: - zlib Decompression (GZIP & Raw Deflate)

    /// Decompresses a gzip stream (`windowBits = MAX_WBITS + 32`), including concatenated gzip members.
    public static func gunzip(_ data: Data, maxOutputBytes: Int) throws -> Data {
        try inflateZlib(data, windowBits: MAX_WBITS + 32, maxOutputBytes: maxOutputBytes, stopAtCap: false)
    }

    private static func gunzipPrefix(_ data: Data, maxBytes: Int) throws -> Data {
        try inflateZlib(data, windowBits: MAX_WBITS + 32, maxOutputBytes: maxBytes, stopAtCap: true)
    }

    /// Decompresses raw DEFLATE payload (ZIP method 8, `windowBits = -MAX_WBITS`).
    public static func inflateRaw(_ data: Data, maxOutputBytes: Int) throws -> Data {
        try inflateZlib(data, windowBits: -MAX_WBITS, maxOutputBytes: maxOutputBytes, stopAtCap: false)
    }

    private static func inflateZlib(
        _ data: Data,
        windowBits: Int32,
        maxOutputBytes: Int,
        stopAtCap: Bool
    ) throws -> Data {
        guard !data.isEmpty else { return Data() }
        var stream = z_stream()
        let initStatus = inflateInit2_(&stream, windowBits, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else {
            throw ArchiveError.corrupted("zlib 初始化失败（\(initStatus)）")
        }
        defer { inflateEnd(&stream) }

        var output = Data()
        let chunkSize = 65_536
        var chunk = [UInt8](repeating: 0, count: chunkSize)

        try data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.bindMemory(to: Bytef.self).baseAddress else { return }
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: base)
            stream.avail_in = uInt(data.count)

            while true {
                let produced: Int = chunk.withUnsafeMutableBytes { outBuf in
                    guard let outPtr = outBuf.bindMemory(to: Bytef.self).baseAddress else { return 0 }
                    stream.next_out = outPtr
                    stream.avail_out = uInt(chunkSize)
                    let status = inflate(&stream, Z_NO_FLUSH)
                    let written = chunkSize - Int(stream.avail_out)
                    if status == Z_OK {
                        return written
                    } else if status == Z_STREAM_END {
                        return -(written + 1) // negative sentinel encodes Z_STREAM_END + byte count
                    } else if status == Z_BUF_ERROR && written == 0 && stream.avail_in == 0 {
                        return -(1)
                    } else {
                        return Int.min // error sentinel
                    }
                }

                if produced == Int.min {
                    throw ArchiveError.corrupted("解压流数据异常")
                }

                let isStreamEnd = produced < 0
                let byteCount = isStreamEnd ? (-produced - 1) : produced
                if byteCount > 0 {
                    if output.count + byteCount > maxOutputBytes {
                        if stopAtCap {
                            let take = max(0, maxOutputBytes - output.count)
                            if take > 0 { output.append(contentsOf: chunk[0..<take]) }
                            return
                        }
                        throw ArchiveError.uncompressedLimitExceeded(limit: maxOutputBytes)
                    }
                    output.append(contentsOf: chunk[0..<byteCount])
                }

                if isStreamEnd {
                    if stream.avail_in > 0 && windowBits == MAX_WBITS + 32 {
                        // Concatenated gzip member: reset inflater and continue if next bytes start with gzip magic.
                        let remainingOffset = data.count - Int(stream.avail_in)
                        if remainingOffset + 2 <= data.count,
                           data[data.startIndex + remainingOffset] == 0x1F,
                           data[data.startIndex + remainingOffset + 1] == 0x8B {
                            let resetStatus = inflateReset(&stream)
                            if resetStatus == Z_OK { continue }
                        }
                    }
                    break
                }
            }
        }
        return output
    }

    // MARK: - TAR Parser (USTAR + GNU LongName 'L' + PAX 'x'/'g')

    private struct TarRecord {
        let entry: ArchiveEntry
        let payload: Data
    }

    private static func looksLikeTar(_ data: Data) -> Bool {
        guard data.count >= 512 else { return false }
        let magicSlice = data[data.startIndex + 257 ..< data.startIndex + 262]
        if String(data: magicSlice, encoding: .ascii) == "ustar" {
            return true
        }
        // Validate standard TAR header checksum as fallback for v7 tar without "ustar" magic.
        return verifyTarHeaderChecksum(data, at: data.startIndex)
    }

    private static func verifyTarHeaderChecksum(_ data: Data, at start: Int) -> Bool {
        guard start + 512 <= data.count else { return false }
        var allZero = true
        for i in 0..<512 {
            if data[start + i] != 0 { allZero = false; break }
        }
        if allZero { return false }
        let storedStr = tarString(data, start: start + 148, length: 8)
            .trimmingCharacters(in: CharacterSet(charactersIn: " \0"))
        guard let stored = UInt64(storedStr, radix: 8) else { return false }
        var sum: UInt64 = 0
        for i in 0..<512 {
            if i >= 148 && i < 156 {
                sum += 32 // space
            } else {
                sum += UInt64(data[start + i])
            }
        }
        return sum == stored
    }

    private static func parseTar(_ data: Data, limits: Limits) throws -> [TarRecord] {
        var records: [TarRecord] = []
        var offset = data.startIndex
        let end = data.endIndex
        var pendingLongName: String?
        var pendingLongLink: String?
        var pendingPax: [String: String] = [:]
        var globalPax: [String: String] = [:]
        var totalPayload = 0

        while offset + 512 <= end {
            // Two consecutive 512-byte zero blocks mark end-of-archive.
            var zeroBlock = true
            for i in 0..<512 {
                if data[offset + i] != 0 { zeroBlock = false; break }
            }
            if zeroBlock { break }

            let nameField = tarString(data, start: offset, length: 100)
            let size = parseTarNumber(data, start: offset + 124, length: 12)
            let mtime = parseTarNumber(data, start: offset + 136, length: 12)
            let typeFlag = data[offset + 156]
            let linkField = tarString(data, start: offset + 157, length: 100)
            let prefixField = tarString(data, start: offset + 345, length: 155)

            offset += 512

            let effectiveSize: Int
            if let paxSizeStr = pendingPax["size"] ?? globalPax["size"], let paxSize = Int(paxSizeStr), paxSize >= 0 {
                effectiveSize = paxSize
            } else {
                effectiveSize = max(0, size)
            }

            let paddedSize = ((effectiveSize + 511) / 512) * 512
            guard effectiveSize >= 0, offset + effectiveSize <= end else {
                throw ArchiveError.corrupted("TAR 条目大小超出文件边界")
            }

            let payloadSlice = data[offset ..< (offset + effectiveSize)]
            offset = min(end, offset + paddedSize)

            // Handle GNU LongName ('L'), GNU LongLink ('K'), PAX extended header ('x'), PAX global header ('g').
            if typeFlag == UInt8(ascii: "L") {
                pendingLongName = String(data: payloadSlice, encoding: .utf8)?
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
                continue
            }
            if typeFlag == UInt8(ascii: "K") {
                pendingLongLink = String(data: payloadSlice, encoding: .utf8)?
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
                continue
            }
            if typeFlag == UInt8(ascii: "x") {
                pendingPax = parsePaxHeaders(payloadSlice)
                continue
            }
            if typeFlag == UInt8(ascii: "g") {
                for (k, v) in parsePaxHeaders(payloadSlice) { globalPax[k] = v }
                continue
            }

            let rawName: String
            if let paxPath = pendingPax["path"] ?? globalPax["path"], !paxPath.isEmpty {
                rawName = paxPath
            } else if let long = pendingLongName, !long.isEmpty {
                rawName = long
            } else if !prefixField.isEmpty {
                rawName = prefixField + "/" + nameField
            } else {
                rawName = nameField
            }

            let rawLinkTarget = pendingPax["linkpath"] ?? pendingLongLink ?? (linkField.isEmpty ? nil : linkField)
            pendingLongName = nil
            pendingLongLink = nil
            pendingPax = [:]

            guard let cleanPath = try sanitizeRelativePath(rawName) else { continue }
            if isMetadataNoise(cleanPath) { continue }

            let isDir = typeFlag == UInt8(ascii: "5") || rawName.hasSuffix("/")
            let isLink = typeFlag == UInt8(ascii: "1") || typeFlag == UInt8(ascii: "2")
            let isRegular = typeFlag == 0 || typeFlag == UInt8(ascii: "0") || typeFlag == UInt8(ascii: "7")

            guard isDir || isLink || isRegular else { continue }

            if records.count >= limits.maxEntryCount {
                throw ArchiveError.tooManyEntries(limit: limits.maxEntryCount)
            }
            if isRegular {
                if effectiveSize > limits.maxSingleFileBytes {
                    throw ArchiveError.singleFileTooLarge(cleanPath, size: effectiveSize, limit: limits.maxSingleFileBytes)
                }
                totalPayload += effectiveSize
                if totalPayload > limits.maxUncompressedTotalBytes {
                    throw ArchiveError.uncompressedLimitExceeded(limit: limits.maxUncompressedTotalBytes)
                }
            }

            let modifiedDate = mtime > 0 ? Date(timeIntervalSince1970: TimeInterval(mtime)) : nil
            let entry = ArchiveEntry(
                path: cleanPath,
                size: isRegular ? effectiveSize : 0,
                isDirectory: isDir,
                isLink: isLink,
                linkTarget: isLink ? rawLinkTarget : nil,
                modified: modifiedDate
            )
            records.append(TarRecord(entry: entry, payload: isRegular ? Data(payloadSlice) : Data()))
        }

        return records
    }

    private static func readTarRecord(wanted: String, from records: [TarRecord], limits: Limits) throws -> Data {
        guard let match = records.first(where: { $0.entry.path == wanted }) else {
            throw ArchiveError.entryNotFound(wanted)
        }
        if match.entry.isLink {
            throw ArchiveError.entryIsLink(wanted, target: match.entry.linkTarget)
        }
        if match.entry.isDirectory {
            throw ArchiveError.entryIsDirectory(wanted)
        }
        if match.payload.count > limits.maxSingleFileBytes {
            throw ArchiveError.singleFileTooLarge(wanted, size: match.payload.count, limit: limits.maxSingleFileBytes)
        }
        return match.payload
    }

    private static func tarString(_ data: Data, start: Int, length: Int) -> String {
        guard start >= data.startIndex, start + length <= data.endIndex else { return "" }
        var end = start
        let limit = start + length
        while end < limit && data[end] != 0 {
            end += 1
        }
        let slice = data[start..<end]
        return String(data: slice, encoding: .utf8) ?? String(data: slice, encoding: .isoLatin1) ?? ""
    }

    private static func parseTarNumber(_ data: Data, start: Int, length: Int) -> Int {
        guard start >= data.startIndex, start + length <= data.endIndex else { return 0 }
        // GNU base-256 binary encoding when high bit is set.
        if (data[start] & 0x80) != 0 {
            var value: UInt64 = UInt64(data[start] & 0x7F)
            for i in 1..<length {
                value = (value << 8) | UInt64(data[start + i])
            }
            return Int(min(value, UInt64(Int.max)))
        }
        let str = tarString(data, start: start, length: length)
            .trimmingCharacters(in: CharacterSet(charactersIn: " \0\r\n"))
        return Int(str, radix: 8) ?? 0
    }

    private static func parsePaxHeaders(_ slice: Data) -> [String: String] {
        guard let text = String(data: slice, encoding: .utf8) else { return [:] }
        var result: [String: String] = [:]
        var cursor = text.startIndex
        while cursor < text.endIndex {
            guard let spaceIdx = text[cursor...].firstIndex(of: " "),
                  let length = Int(text[cursor..<spaceIdx]), length > 0 else { break }
            let recordBytesStart = cursor.utf16Offset(in: text)
            _ = recordBytesStart
            // Parse line-based fallback safely across UTF-8 characters.
            guard let newlineIdx = text[spaceIdx...].firstIndex(of: "\n") else { break }
            let bodyStart = text.index(after: spaceIdx)
            let kv = text[bodyStart..<newlineIdx]
            if let eq = kv.firstIndex(of: "=") {
                let key = String(kv[..<eq])
                let val = String(kv[kv.index(after: eq)...])
                result[key] = val
            }
            cursor = text.index(after: newlineIdx)
        }
        return result
    }

    // MARK: - ZIP Parser (Central Directory + Store/Deflate)

    private struct ZipRecord {
        let path: String
        let compressionMethod: UInt16
        let compressedSize: Int
        let uncompressedSize: Int
        let localHeaderOffset: Int
        let isDirectory: Bool
        let isSymlink: Bool
        let modified: Date?
    }

    private static func parseZipDirectory(_ data: Data, limits: Limits) throws -> [ZipRecord] {
        guard data.count >= 22 else {
            throw ArchiveError.corrupted("ZIP 文件过短")
        }
        // Locate End of Central Directory (0x06054b50) within trailing 64 KiB + 22 bytes.
        let searchMin = max(data.startIndex, data.endIndex - 65_557)
        var eocdOffset: Int?
        var idx = data.endIndex - 22
        while idx >= searchMin {
            if readUInt32LE(data, at: idx) == 0x06054b50 {
                eocdOffset = idx
                break
            }
            if idx == searchMin { break }
            idx -= 1
        }
        guard let eocd = eocdOffset else {
            throw ArchiveError.corrupted("找不到 ZIP 中央目录结束标记")
        }

        let totalEntries = Int(readUInt16LE(data, at: eocd + 10))
        let cdSize = Int(readUInt32LE(data, at: eocd + 12))
        let cdOffset = Int(readUInt32LE(data, at: eocd + 16))
        guard cdOffset >= 0, cdSize >= 0, data.startIndex + cdOffset + cdSize <= data.endIndex else {
            throw ArchiveError.corrupted("ZIP 中央目录偏移无效")
        }

        var records: [ZipRecord] = []
        var cursor = data.startIndex + cdOffset
        let cdEnd = cursor + cdSize
        var seenEntries = 0

        while cursor + 46 <= cdEnd && seenEntries < max(totalEntries, limits.maxEntryCount + 1) {
            guard readUInt32LE(data, at: cursor) == 0x02014b50 else { break }
            seenEntries += 1
            let versionMadeBy = readUInt16LE(data, at: cursor + 4)
            let flags = readUInt16LE(data, at: cursor + 8)
            let method = readUInt16LE(data, at: cursor + 10)
            let dosTime = readUInt16LE(data, at: cursor + 12)
            let dosDate = readUInt16LE(data, at: cursor + 14)
            let compressedSize = Int(readUInt32LE(data, at: cursor + 20))
            let uncompressedSize = Int(readUInt32LE(data, at: cursor + 24))
            let nameLen = Int(readUInt16LE(data, at: cursor + 28))
            let extraLen = Int(readUInt16LE(data, at: cursor + 30))
            let commentLen = Int(readUInt16LE(data, at: cursor + 32))
            let externalAttrs = readUInt32LE(data, at: cursor + 38)
            let localOffset = Int(readUInt32LE(data, at: cursor + 42))

            let nameStart = cursor + 46
            let nextCursor = nameStart + nameLen + extraLen + commentLen
            guard nextCursor <= cdEnd else {
                throw ArchiveError.corrupted("ZIP 目录项截断")
            }

            let nameData = data[nameStart ..< (nameStart + nameLen)]
            let rawName: String
            if (flags & 0x0800) != 0, let utf8 = String(data: nameData, encoding: .utf8) {
                rawName = utf8
            } else if let utf8 = String(data: nameData, encoding: .utf8) {
                rawName = utf8
            } else {
                let gbkEncoding = CFStringConvertEncodingToNSStringEncoding(
                    CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
                )
                rawName = String(data: nameData, encoding: String.Encoding(rawValue: gbkEncoding))
                    ?? String(data: nameData, encoding: .isoLatin1)
                    ?? ""
            }

            cursor = nextCursor

            guard let cleanPath = try sanitizeRelativePath(rawName) else { continue }
            if isMetadataNoise(cleanPath) { continue }

            if records.count >= limits.maxEntryCount {
                throw ArchiveError.tooManyEntries(limit: limits.maxEntryCount)
            }

            let creatorOS = versionMadeBy >> 8
            let unixMode = (externalAttrs >> 16) & 0xF000
            let isSymlink = creatorOS == 3 && unixMode == 0xA000 // S_IFLNK (0o120000)
            let isDirectory = rawName.hasSuffix("/") || (creatorOS == 3 && unixMode == 0x4000)

            records.append(ZipRecord(
                path: cleanPath,
                compressionMethod: method,
                compressedSize: compressedSize,
                uncompressedSize: uncompressedSize,
                localHeaderOffset: localOffset,
                isDirectory: isDirectory,
                isSymlink: isSymlink,
                modified: dosDateToDate(date: dosDate, time: dosTime)
            ))
        }

        return records
    }

    private static func extractZipRecord(_ rec: ZipRecord, from data: Data, maxBytes: Int) throws -> Data {
        let localStart = data.startIndex + rec.localHeaderOffset
        guard localStart + 30 <= data.endIndex,
              readUInt32LE(data, at: localStart) == 0x04034b50 else {
            throw ArchiveError.corrupted("ZIP 本地文件头损坏（\(rec.path)）")
        }
        let localNameLen = Int(readUInt16LE(data, at: localStart + 26))
        let localExtraLen = Int(readUInt16LE(data, at: localStart + 28))
        let payloadStart = localStart + 30 + localNameLen + localExtraLen
        let payloadEnd = payloadStart + rec.compressedSize
        guard payloadStart >= localStart, payloadEnd <= data.endIndex else {
            throw ArchiveError.corrupted("ZIP 数据区越界（\(rec.path)）")
        }
        let compressed = data[payloadStart..<payloadEnd]
        switch rec.compressionMethod {
        case 0: // Store
            guard compressed.count <= maxBytes else {
                throw ArchiveError.singleFileTooLarge(rec.path, size: compressed.count, limit: maxBytes)
            }
            return Data(compressed)
        case 8: // Deflate
            return try inflateRaw(Data(compressed), maxOutputBytes: maxBytes)
        default:
            throw ArchiveError.unsupportedCompressionMethod(rec.compressionMethod)
        }
    }

    // MARK: - Helpers

    private static func loadBoundedData(from url: URL, limit: Int) throws -> Data {
        do {
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile == true else {
                throw ArchiveError.ioError("目标不是普通文件")
            }
            if let size = values.fileSize, size > limit {
                throw ArchiveError.fileTooLarge(size, limit: limit)
            }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            if data.count > limit {
                throw ArchiveError.fileTooLarge(data.count, limit: limit)
            }
            return data
        } catch let err as ArchiveError {
            throw err
        } catch {
            throw ArchiveError.ioError(error.localizedDescription)
        }
    }

    private static func strippedGzipName(from fileName: String) -> String {
        if fileName.lowercased().hasSuffix(".gz"), fileName.count > 3 {
            return String(fileName.dropLast(3))
        }
        return fileName + ".out"
    }

    private static func readUInt16LE(_ data: Data, at index: Int) -> UInt16 {
        UInt16(data[index]) | (UInt16(data[index + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at index: Int) -> UInt32 {
        UInt32(data[index])
            | (UInt32(data[index + 1]) << 8)
            | (UInt32(data[index + 2]) << 16)
            | (UInt32(data[index + 3]) << 24)
    }

    private static func dosDateToDate(date: UInt16, time: UInt16) -> Date? {
        guard date != 0 else { return nil }
        var comps = DateComponents()
        comps.year = Int((date >> 9) & 0x7F) + 1980
        comps.month = Int((date >> 5) & 0x0F)
        comps.day = Int(date & 0x1F)
        comps.hour = Int((time >> 11) & 0x1F)
        comps.minute = Int((time >> 5) & 0x3F)
        comps.second = Int(time & 0x1F) * 2
        return Calendar(identifier: .gregorian).date(from: comps)
    }
}
