import Craft
import SwiftUI

/// Native paper-ink archive inspector and safe extractor for `.zip`, `.tar`, `.tar.gz`, `.tgz`, and `.gz` files in 书案.
struct StudyArchiveView: View {
    let url: URL
    let allowedRoot: URL
    var mount: MountedFolder? = nil

    @State private var format: ArchiveReader.ArchiveFormat?
    @State private var entries: [ArchiveReader.ArchiveEntry] = []
    @State private var loading = true
    @State private var errorMessage: String?
    @State private var searchText = ""
    @State private var extracting = false
    @State private var extractReport: ArchiveReader.ExtractionReport?
    @State private var previewTarget: ArchiveEntryPreviewTarget?

    private var fileEntries: [ArchiveReader.ArchiveEntry] {
        entries.filter { !$0.isDirectory }
    }

    private var linkCount: Int {
        entries.filter(\.isLink).count
    }

    private var totalUncompressedBytes: Int {
        fileEntries.reduce(0) { $0 + $1.size }
    }

    private var filteredEntries: [ArchiveReader.ArchiveEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let items = fileEntries
        if query.isEmpty { return items }
        return items.filter { $0.path.lowercased().contains(query) }
    }

    var body: some View {
        Group {
            if loading {
                VStack(spacing: Ink.Space.m) {
                    ProgressView()
                    Text(L.t("loading.generic"))
                        .font(Ink.secondary)
                        .foregroundStyle(Ink.inkSoft)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage {
                EmptyNote(symbol: "doc.zipper", words: errorMessage)
                    .padding(Ink.Space.page)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Ink.Space.l) {
                        summaryCard
                        if let report = extractReport {
                            extractionBanner(report)
                        }
                        if fileEntries.count > 8 {
                            searchBar
                        }
                        entriesList
                    }
                    .padding(.horizontal, Ink.Space.page)
                    .padding(.vertical, Ink.Space.l)
                }
                .scrollEdgeEffectStyle(.soft, for: .vertical)
            }
        }
        .background(Ink.paper.ignoresSafeArea())
        .task(id: url) {
            await loadEntries()
        }
        .sheet(item: $previewTarget) { target in
            StudyArchiveEntryPreviewSheet(archiveURL: url, allowedRoot: allowedRoot, mount: mount, entry: target.entry)
        }
    }

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: Ink.Space.m) {
            HStack(spacing: Ink.Space.m) {
                IconBadge(symbol: "doc.zipper", tint: Ink.Tile.dai, size: 42)
                VStack(alignment: .leading, spacing: 2) {
                    Text(url.lastPathComponent)
                        .font(.system(size: Ink.Size.sub, weight: .semibold))
                        .foregroundStyle(Ink.ink)
                        .lineLimit(2)
                    Text(summarySubtitle)
                        .font(.system(size: Ink.Size.small))
                        .foregroundStyle(Ink.inkSoft)
                }
                Spacer(minLength: 0)
            }
            if linkCount > 0 {
                Text("包含 \(linkCount) 个外部或符号链接，安全解压时会自动跳过，不影响其余文件。")
                    .font(.system(size: Ink.Size.small))
                    .foregroundStyle(Ink.warn)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button {
                extractArchive()
            } label: {
                HStack(spacing: Ink.Space.s) {
                    if extracting {
                        ProgressView().tint(Ink.paper)
                    } else {
                        Image(systemName: "arrow.down.doc")
                    }
                    Text(extracting ? "正在安全解压…" : "安全解压到文件夹")
                }
            }
            .buttonStyle(WideButtonStyle())
            .disabled(extracting || Disk.frozen)
        }
        .padding(Ink.Space.l)
        .paperCard()
    }

    private var summarySubtitle: String {
        let kind = format?.displayName ?? "压缩包"
        let sizeText = ByteCountFormatter.string(fromByteCount: Int64(totalUncompressedBytes), countStyle: .file)
        return "\(kind) · \(fileEntries.count) 个文件 · 解压约 \(sizeText)"
    }

    private func extractionBanner(_ report: ArchiveReader.ExtractionReport) -> some View {
        let rel = Workspace.relative(report.destination)
        return VStack(alignment: .leading, spacing: Ink.Space.xs) {
            Label("已解压 \(report.extractedFiles.count) 个文件到 \(rel)", systemImage: "checkmark.circle.fill")
                .font(.system(size: Ink.Size.small, weight: .semibold))
                .foregroundStyle(Ink.ok)
            if !report.skippedLinks.isEmpty {
                Text("已安全跳过 \(report.skippedLinks.count) 个外部链接：\(report.skippedLinks.map(\.path).prefix(3).joined(separator: "、"))")
                    .font(.system(size: Ink.Size.micro))
                    .foregroundStyle(Ink.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Ink.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Ink.accentWash, in: .rect(cornerRadius: Ink.Radius.small, style: .continuous))
    }

    private var searchBar: some View {
        HStack(spacing: Ink.Space.s) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: Ink.Size.small))
                .foregroundStyle(Ink.inkFaint)
            TextField("筛选包内文件名", text: $searchText)
                .font(.system(size: Ink.Size.sub))
                .foregroundStyle(Ink.ink)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Ink.inkFaint)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, Ink.Space.m)
        .padding(.vertical, Ink.Space.s)
        .background(Ink.paperRaised, in: Capsule(style: .continuous))
        .overlay(Capsule(style: .continuous).strokeBorder(Ink.rule, lineWidth: 1))
    }

    private var entriesList: some View {
        VStack(alignment: .leading, spacing: Ink.Space.s) {
            SectionTitle("包内内容（\(filteredEntries.count)）")
            if filteredEntries.isEmpty {
                EmptyNote(symbol: "doc.text.magnifyingglass", words: "没有匹配的文件。")
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(filteredEntries.enumerated()), id: \.element.id) { idx, entry in
                        if idx > 0 { Kit.divider }
                        Button {
                            guard !entry.isLink else {
                                ToastCenter.shared.show("外部链接已出于安全跳过", symbol: "link.badge.plus", tint: Ink.warn)
                                return
                            }
                            Haptics.light()
                            previewTarget = ArchiveEntryPreviewTarget(entry: entry)
                        } label: {
                            HStack(spacing: Ink.Space.m) {
                                Image(systemName: entry.isLink ? "link" : symbolForEntry(entry.path))
                                    .font(.system(size: Ink.Size.sub))
                                    .foregroundStyle(entry.isLink ? Ink.warn : Ink.accent)
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text((entry.path as NSString).lastPathComponent)
                                        .font(.system(size: Ink.Size.sub, weight: .medium))
                                        .foregroundStyle(entry.isLink ? Ink.inkSoft : Ink.ink)
                                        .lineLimit(1)
                                    Text(entrySubtitle(entry))
                                        .font(.system(size: Ink.Size.micro))
                                        .foregroundStyle(Ink.inkFaint)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer(minLength: Ink.Space.s)
                                if !entry.isLink {
                                    Text(ByteCountFormatter.string(fromByteCount: Int64(entry.size), countStyle: .file))
                                        .font(.system(size: Ink.Size.micro).monospacedDigit())
                                        .foregroundStyle(Ink.inkFaint)
                                    Kit.chevron
                                }
                            }
                            .padding(.horizontal, Ink.Space.l)
                            .padding(.vertical, Ink.Space.m)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PressStyle(haptic: false))
                    }
                }
                .padding(.vertical, Ink.Space.xs)
                .paperCard()
            }
        }
    }

    private func entrySubtitle(_ entry: ArchiveReader.ArchiveEntry) -> String {
        if entry.isLink {
            if let target = entry.linkTarget, !target.isEmpty {
                return "外部链接 → \(target)（安全跳过）"
            }
            return "符号链接（安全跳过）"
        }
        let folder = (entry.path as NSString).deletingLastPathComponent
        return folder.isEmpty ? entry.path : folder
    }

    private func symbolForEntry(_ path: String) -> String {
        let ext = (path as NSString).pathExtension.lowercased()
        if ["md", "markdown", "txt", "rtf", "docx", "epub"].contains(ext) { return "doc.text" }
        if ["csv", "tsv", "xlsx"].contains(ext) { return "tablecells" }
        if ["pptx", "pdf"].contains(ext) { return "doc.richtext" }
        if ["png", "jpg", "jpeg", "gif", "webp", "heic"].contains(ext) { return "photo" }
        if ["json", "yaml", "yml", "xml", "swift", "py", "js", "ts", "sh"].contains(ext) { return "chevron.left.forwardslash.chevron.right" }
        return "doc"
    }

    private func loadEntries() async {
        loading = true
        errorMessage = nil
        let targetURL = url
        let root = allowedRoot
        let result: Result<(ArchiveReader.ArchiveFormat, [ArchiveReader.ArchiveEntry]), Error> = await Task.detached(priority: .userInitiated) {
            guard Workspace.isInsideRealRoot(targetURL, root: root) else {
                return .failure(ArchiveReader.ArchiveError.unsafePath(targetURL.lastPathComponent))
            }
            do {
                let listed = try ArchiveReader.list(at: targetURL)
                return .success(listed)
            } catch {
                return .failure(error)
            }
        }.value
        guard !Task.isCancelled else { return }
        switch result {
        case .success(let listed):
            format = listed.0
            entries = listed.1
        case .failure(let err):
            errorMessage = err.localizedDescription
        }
        loading = false
    }

    private func extractArchive() {
        guard !extracting, !Disk.frozen else { return }
        extracting = true
        Haptics.light()
        let sourceURL = url
        let root = allowedRoot
        let isMounted = mount != nil
        Task {
            let result: Result<ArchiveReader.ExtractionReport, Error> = await Task.detached(priority: .userInitiated) {
                guard Workspace.isInsideRealRoot(sourceURL, root: root) else {
                    return .failure(ArchiveReader.ArchiveError.unsafePath(sourceURL.lastPathComponent))
                }
                let baseName = Self.cleanFolderName(for: sourceURL.lastPathComponent)
                let parentDir: URL
                if isMounted {
                    parentDir = Workspace.root.appendingPathComponent("收件", isDirectory: true)
                } else {
                    parentDir = sourceURL.deletingLastPathComponent()
                }
                let dest = Self.uniqueDestination(named: baseName, under: parentDir)
                do {
                    let report = try ArchiveReader.extract(at: sourceURL, to: dest)
                    return .success(report)
                } catch {
                    return .failure(error)
                }
            }.value
            extracting = false
            switch result {
            case .success(let report):
                extractReport = report
                Haptics.tick(0.6)
                let skippedSuffix = report.skippedLinks.isEmpty ? "" : "（跳过 \(report.skippedLinks.count) 个外部链接）"
                ToastCenter.shared.show("已解压 \(report.extractedFiles.count) 个文件\(skippedSuffix)", symbol: "checkmark.circle.fill", tint: Ink.ok)
            case .failure(let err):
                Haptics.lock()
                ToastCenter.shared.show(err.localizedDescription, symbol: "exclamationmark.triangle", tint: Ink.stop)
            }
        }
    }

    nonisolated private static func cleanFolderName(for fileName: String) -> String {
        var base = fileName
        for suffix in [".tar.gz", ".tgz", ".zip", ".tar", ".gz"] {
            if base.lowercased().hasSuffix(suffix) {
                base = String(base.dropLast(suffix.count))
                break
            }
        }
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "已解压文件" : trimmed
    }

    nonisolated private static func uniqueDestination(named base: String, under parent: URL) -> URL {
        let fm = FileManager.default
        var candidate = parent.appendingPathComponent(base, isDirectory: true)
        var counter = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = parent.appendingPathComponent("\(base)-\(counter)", isDirectory: true)
            counter += 1
        }
        return candidate
    }
}

private struct ArchiveEntryPreviewTarget: Identifiable {
    let entry: ArchiveReader.ArchiveEntry
    var id: String { entry.id }
}

private struct StudyArchiveEntryPreviewSheet: View {
    let archiveURL: URL
    let allowedRoot: URL
    var mount: MountedFolder?
    let entry: ArchiveReader.ArchiveEntry

    @Environment(\.dismiss) private var dismiss
    @State private var text: String?
    @State private var image: UIImage?
    @State private var note: String?
    @State private var errorMessage: String?
    @State private var loading = true

    private var isMarkdown: Bool {
        let ext = (entry.path as NSString).pathExtension.lowercased()
        return ext == "md" || ext == "markdown"
    }

    var body: some View {
        NavigationStack {
            Group {
                if loading {
                    ProgressView(L.t("loading.generic"))
                } else if let errorMessage {
                    EmptyNote(symbol: "doc.questionmark", words: errorMessage)
                        .padding(Ink.Space.page)
                } else if let image {
                    ScrollView([.horizontal, .vertical]) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .containerRelativeFrame(.horizontal)
                    }
                } else if let text {
                    ScrollView {
                        VStack(alignment: .leading, spacing: Ink.Space.m) {
                            if let note {
                                Text(note)
                                    .font(.system(size: Ink.Size.micro))
                                    .foregroundStyle(Ink.inkFaint)
                            }
                            if isMarkdown && text.utf8.count < 128 * 1024 {
                                ProseView(text: text, streaming: false)
                            } else {
                                Text(text)
                                    .font(Ink.code)
                                    .foregroundStyle(Ink.ink)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(.horizontal, Ink.Space.page)
                        .padding(.vertical, Ink.Space.l)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Ink.paper.ignoresSafeArea())
            .navigationTitle((entry.path as NSString).lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if let text {
                        Button(L.t("actions.copy"), systemImage: "doc.on.doc") {
                            ClipboardFeedback.copy(text)
                        }
                    }
                    Button(L.t("actions.done")) { dismiss() }
                }
            }
        }
        .task {
            await loadEntry()
        }
    }

    private func loadEntry() async {
        loading = true
        let targetArchive = archiveURL
        let targetPath = entry.path
        let root = allowedRoot
        let outcome: (text: String?, image: UIImage?, note: String?, error: String?) = await Task.detached(priority: .userInitiated) {
            guard Workspace.isInsideRealRoot(targetArchive, root: root) else {
                return (nil, nil, nil, "路径越界，无法读取。")
            }
            do {
                let raw = try ArchiveReader.readEntry(targetPath, in: targetArchive)
                let ext = (targetPath as NSString).pathExtension.lowercased()
                if ["png", "jpg", "jpeg", "gif", "webp", "heic", "bmp"].contains(ext),
                   let img = UIImage(data: raw) {
                    return (nil, img, nil, nil)
                }
                if let extracted = DocumentExtractor.extract(data: raw, fileName: targetPath) {
                    return (extracted.text, nil, extracted.note, nil)
                }
                return (nil, nil, nil, "这个文件是二进制内容，暂不支持免解压文字预览，可以先解压后再查看。")
            } catch {
                return (nil, nil, nil, error.localizedDescription)
            }
        }.value
        guard !Task.isCancelled else { return }
        text = outcome.text
        image = outcome.image
        note = outcome.note
        errorMessage = outcome.error
        loading = false
    }
}
