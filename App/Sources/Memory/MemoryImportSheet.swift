import Craft
import SwiftUI
import UniformTypeIdentifiers

struct MemoryImportSheet: View {
    @ObservedObject var team: TeamModel
    var onImported: ((Int) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var rawText = ""
    @State private var defaultLayer: MemoryLayer = .surface
    @State private var pickingFile = false
    @State private var loadingFile = false
    @State private var loadedFileName: String?
    @State private var fileError: String?
    @State private var candidates: [MemoryImportCandidate] = []
    @State private var skipped: [MemoryImportSkippedItem] = []
    @State private var commitNotice: String?

    @State private var layerOverrides: [String: MemoryLayer] = [:]
    @State private var cachedSecrets: [String] = []
    @State private var cachedExistingTexts: [String] = []
    @State private var cachedSuppressedHashes: Set<String> = []
    @State private var parseTask: Task<Void, Never>?
    @State private var parseGeneration = 0
    @State private var skipNextParseDebounce = false
    @State private var committing = false
    @State private var pendingArchivePicker: PendingArchiveMemorySelection?

    private static let maxImportBytes = 2_097_152
    private static let maxArchiveImportBytes = 32 * 1024 * 1024

    private static var importableContentTypes: [UTType] {
        [
            .plainText,
            .text,
            .zip,
            .gzip,
            .archive,
            .rtf,
            UTType(filenameExtension: "md"),
            UTType(filenameExtension: "markdown"),
            UTType(filenameExtension: "tgz"),
            UTType(filenameExtension: "tar"),
            UTType(filenameExtension: "docx"),
            UTType(filenameExtension: "epub"),
        ].compactMap { $0 }
    }

    private var availableLayers: [MemoryLayer] {
        team.keeping ? MemoryLayer.allCases : [.surface, .deep]
    }

    private var selectedCount: Int {
        candidates.reduce(0) { $0 + ($1.selected ? 1 : 0) }
    }

    private var allSelected: Bool {
        !candidates.isEmpty && selectedCount == candidates.count
    }

    private var confirmButtonTitle: String {
        if selectedCount > 0 {
            return L.format("memoryImport.confirmCount", selectedCount)
        }
        return L.t("memoryImport.confirmButton")
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Ink.Space.xl) {
                    inputSection
                    layerSection
                    previewSection
                    if !skipped.isEmpty {
                        skippedSection
                    }
                }
                .padding(.horizontal, Ink.Space.page)
                .padding(.vertical, Ink.Space.l)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(Ink.paper.ignoresSafeArea())
            .navigationTitle(L.t("memoryImport.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L.t("actions.cancel")) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(confirmButtonTitle) {
                        commitImport()
                    }
                    .fontWeight(.semibold)
                    .disabled(selectedCount == 0 || loadingFile || committing || !team.canMutateMemoryState)
                }
            }
            .fileImporter(
                isPresented: $pickingFile,
                allowedContentTypes: Self.importableContentTypes,
                allowsMultipleSelection: true
            ) { result in
                handlePickedFile(result)
            }
            .sheet(item: $pendingArchivePicker) { pending in
                ArchiveMemoryEntryPickerSheet(pending: pending) { selectedPaths in
                    loadArchiveEntries(from: pending, paths: selectedPaths)
                }
            }
            .alert(
                commitNotice ?? "",
                isPresented: Binding(
                    get: { commitNotice != nil },
                    set: { if !$0 { commitNotice = nil } }
                )
            ) {
                Button(L.t("actions.done"), role: .cancel) {
                    commitNotice = nil
                }
            }
            .onChange(of: rawText) { _, _ in
                let delayMs = skipNextParseDebounce ? 0 : 250
                skipNextParseDebounce = false
                scheduleReparse(preservingSelectionsAndLayers: true, debounceMs: delayMs)
            }
            .onChange(of: defaultLayer) { _, _ in
                scheduleReparse(preservingSelectionsAndLayers: true, debounceMs: 0)
            }
            .task {
                await loadImportContext()
            }
            .onDisappear {
                parseTask?.cancel()
            }
        }
    }

    // MARK: - Sections

    private var inputSection: some View {
        VStack(alignment: .leading, spacing: Ink.Space.s) {
            SectionTitle(L.t("memoryImport.pasteSection"))
            VStack(spacing: 0) {
                ZStack(alignment: .topLeading) {
                    if rawText.isEmpty {
                        Text(L.t("memoryImport.pastePlaceholder"))
                            .font(.system(size: Ink.Size.sub))
                            .foregroundStyle(Ink.inkFaint)
                            .padding(.horizontal, Ink.Space.l)
                            .padding(.vertical, Ink.Space.m + Ink.Space.xs)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $rawText)
                        .font(.system(size: Ink.Size.sub))
                        .foregroundStyle(Ink.ink)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 140, maxHeight: 220)
                        .padding(.horizontal, Ink.Space.m)
                        .padding(.vertical, Ink.Space.s)
                }

                Kit.rule(inset: Ink.Space.l)

                HStack(spacing: Ink.Space.m) {
                    Button {
                        Haptics.light()
                        pickingFile = true
                    } label: {
                        Label(L.t("memoryImport.pickFile"), systemImage: "doc.badge.plus")
                            .font(.system(size: Ink.Size.sub, weight: .medium))
                            .foregroundStyle(Ink.accent)
                    }
                    .buttonStyle(TapStyle())
                    .disabled(loadingFile)

                    if loadingFile {
                        ProgressView()
                            .controlSize(.small)
                    }

                    Spacer(minLength: Ink.Space.s)

                    if !rawText.isEmpty {
                        Button {
                            Haptics.light()
                            rawText = ""
                            loadedFileName = nil
                            fileError = nil
                            layerOverrides = [:]
                        } label: {
                            Text(L.t("memoryImport.clearInput"))
                                .font(.system(size: Ink.Size.sub))
                                .foregroundStyle(Ink.inkSoft)
                        }
                        .buttonStyle(TapStyle())
                    }
                }
                .padding(.horizontal, Ink.Space.l)
                .padding(.vertical, Ink.Space.m)
            }
            .paperCard()

            if let loadedFileName {
                Text(L.format("memoryImport.loadedFile", loadedFileName))
                    .font(.system(size: Ink.Size.small))
                    .foregroundStyle(Ink.ok)
                    .padding(.horizontal, Ink.Space.l)
            }
            if let fileError {
                Text(fileError)
                    .font(.system(size: Ink.Size.small))
                    .foregroundStyle(Ink.stop)
                    .padding(.horizontal, Ink.Space.l)
            }
        }
    }

    private var layerSection: some View {
        VStack(alignment: .leading, spacing: Ink.Space.s) {
            SectionTitle(L.t("memoryImport.defaultLayerLabel"))
            if typeSize.isAccessibilitySize {
                WrapLayout(spacing: Ink.Space.s) {
                    ForEach([MemoryLayer.surface, MemoryLayer.deep], id: \.self) { option in
                        let selected = defaultLayer == option
                        Button {
                            Haptics.tick(0.45)
                            defaultLayer = option
                        } label: {
                            Text(MemoryV2Copy.layerTitle(option))
                                .font(.system(size: Ink.Size.sub, weight: selected ? .semibold : .regular))
                                .foregroundStyle(selected ? Ink.paper : Ink.ink)
                                .padding(.horizontal, Ink.Space.m)
                                .padding(.vertical, Ink.Space.xs)
                                .background(selected ? Ink.accent : Ink.rule.opacity(0.45), in: Capsule())
                        }
                        .buttonStyle(TapStyle())
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            } else {
                SlidingCapsuleControl(
                    selection: $defaultLayer,
                    options: [MemoryLayer.surface, MemoryLayer.deep]
                ) { MemoryV2Copy.layerTitle($0) }
                .accessibilityLabel(L.t("memoryImport.defaultLayerLabel"))
            }

            if team.keeping {
                Text(L.t("memoryImport.defaultLayerNote"))
                    .font(.system(size: Ink.Size.small))
                    .foregroundStyle(Ink.inkSoft)
                    .padding(.horizontal, Ink.Space.l)
            }
        }
    }

    private var previewSection: some View {
        VStack(alignment: .leading, spacing: Ink.Space.s) {
            HStack(alignment: .firstTextBaseline) {
                SectionTitle(L.t("memoryImport.previewSection"))
                Spacer(minLength: Ink.Space.s)
                if !candidates.isEmpty {
                    Button {
                        Haptics.tick(0.4)
                        let next = !allSelected
                        for index in candidates.indices {
                            candidates[index].selected = next
                        }
                    } label: {
                        Text(allSelected ? L.t("memoryImport.deselectAll") : L.t("memoryImport.selectAll"))
                            .font(.system(size: Ink.Size.small, weight: .medium))
                            .foregroundStyle(Ink.accent)
                    }
                    .buttonStyle(TapStyle())
                    .padding(.trailing, Ink.Space.l)
                }
            }

            if rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(L.t("memoryImport.previewEmpty"))
                    .font(.system(size: Ink.Size.sub))
                    .foregroundStyle(Ink.inkSoft)
                    .padding(Ink.Space.l)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .paperCard()
            } else {
                Text(L.format("memoryImport.previewSummary", selectedCount, candidates.count, skipped.count))
                    .font(.system(size: Ink.Size.small))
                    .foregroundStyle(Ink.inkSoft)
                    .padding(.horizontal, Ink.Space.l)

                if !candidates.isEmpty {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(candidates.enumerated()), id: \.element.id) { index, item in
                            if index > 0 {
                                Kit.rule(inset: Ink.Space.l)
                            }
                            candidateRow(item)
                        }
                    }
                    .paperCard()
                }
            }
        }
    }

    private func candidateRow(_ item: MemoryImportCandidate) -> some View {
        HStack(alignment: .top, spacing: Ink.Space.m) {
            Button {
                Haptics.tick(0.45)
                toggleSelection(id: item.id)
            } label: {
                Image(systemName: item.selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: Ink.Size.title))
                    .foregroundStyle(item.selected ? Ink.accent : Ink.inkFaint)
                    .padding(.top, Ink.Space.xs / 2)
            }
            .buttonStyle(TapStyle(grow: Ink.Space.xs))
            .accessibilityLabel(item.text)
            .accessibilityValue(item.selected ? L.t("memoryImport.selectedState") : L.t("memoryImport.unselectedState"))

            VStack(alignment: .leading, spacing: Ink.Space.xs) {
                Text(item.text)
                    .font(.system(size: Ink.Size.sub))
                    .foregroundStyle(item.selected ? Ink.ink : Ink.inkSoft)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        Haptics.tick(0.45)
                        toggleSelection(id: item.id)
                    }

                WrapLayout(spacing: Ink.Space.xs) {
                    Menu {
                        ForEach(availableLayers, id: \.self) { layer in
                            Button {
                                setTargetLayer(id: item.id, layer: layer)
                            } label: {
                                if layer == item.targetLayer {
                                    Label(MemoryV2Copy.layerTitle(layer), systemImage: "checkmark")
                                } else {
                                    Text(MemoryV2Copy.layerTitle(layer))
                                }
                            }
                        }
                    } label: {
                        MemoryBadgePill(
                            text: MemoryV2Copy.layerTitle(item.targetLayer),
                            foreground: MemoryV2Copy.layerTint(item.targetLayer),
                            background: MemoryV2Copy.layerWash(item.targetLayer)
                        )
                    }

                    if !item.kind.isEmpty && item.kind != "fact" {
                        MemoryBadgePill(
                            text: MemoryV2Copy.kindTitle(item.kind),
                            foreground: Ink.inkSoft,
                            background: Ink.rule.opacity(0.55)
                        )
                    }

                    if !item.topic.isEmpty {
                        MemoryBadgePill(
                            text: item.topic,
                            foreground: Ink.inkSoft,
                            background: Ink.rule.opacity(0.45)
                        )
                    }
                }
            }
        }
        .padding(.horizontal, Ink.Space.l)
        .padding(.vertical, Ink.Space.m)
    }

    private var skippedSection: some View {
        VStack(alignment: .leading, spacing: Ink.Space.s) {
            SectionTitle(L.format("memoryImport.skippedSection", skipped.count))
            LazyVStack(spacing: 0) {
                ForEach(Array(skipped.enumerated()), id: \.element.id) { index, item in
                    if index > 0 {
                        Kit.rule(inset: Ink.Space.l)
                    }
                    VStack(alignment: .leading, spacing: Ink.Space.xs) {
                        Text(item.reason == .secretDetected ? L.t("memoryImport.secretBlockedPreview") : item.text)
                            .font(.system(size: Ink.Size.small))
                            .foregroundStyle(Ink.inkSoft)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        MemoryBadgePill(
                            text: item.reasonText,
                            foreground: item.reason == .secretDetected ? Ink.stop : Ink.warn,
                            background: (item.reason == .secretDetected ? Ink.stop : Ink.warn).opacity(0.14)
                        )
                    }
                    .padding(.horizontal, Ink.Space.l)
                    .padding(.vertical, Ink.Space.m)
                }
            }
            .paperCard()
        }
    }

    // MARK: - Actions

    private func toggleSelection(id: String) {
        guard let index = candidates.firstIndex(where: { $0.id == id }) else { return }
        candidates[index].selected.toggle()
    }

    private func setTargetLayer(id: String, layer: MemoryLayer) {
        guard let index = candidates.firstIndex(where: { $0.id == id }) else { return }
        let resolved: MemoryLayer
        if team.keeping {
            resolved = layer
        } else {
            resolved = (layer == .deep) ? .deep : .surface
        }
        candidates[index].targetLayer = resolved
        let key = MemorySafety.normalizedFactKey(candidates[index].text)
        if !key.isEmpty {
            layerOverrides[key] = resolved
        }
    }

    private func loadImportContext() async {
        let liveTexts = team.memories.map(\.text)
        let promptSuppressed = team.memoryPromptState.suppressedFlushHashesSnapshot()
        let keeping = team.keeping

        let snapshot = await Task.detached(priority: .userInitiated) {
            let secrets = Vault.allStrings()
            let archivedTexts = keeping
                ? MemoryStoreBridge.shared.recordsSnapshot(layer: .archived).map(\.text)
                : []
            return (secrets: secrets, archivedTexts: archivedTexts)
        }.value

        cachedSecrets = snapshot.secrets
        cachedExistingTexts = liveTexts + snapshot.archivedTexts
        cachedSuppressedHashes = promptSuppressed
        scheduleReparse(preservingSelectionsAndLayers: true, debounceMs: 0)
    }

    private func scheduleReparse(preservingSelectionsAndLayers: Bool, debounceMs: Int) {
        parseTask?.cancel()
        parseGeneration &+= 1
        let generation = parseGeneration
        let text = rawText
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            candidates = []
            skipped = []
            return
        }
        let layer = defaultLayer
        let existingTexts = cachedExistingTexts
        let suppressedHashes = cachedSuppressedHashes
        let secrets = cachedSecrets
        let keeping = team.keeping
        let overrides = layerOverrides
        let deselectedKeys: Set<String> = preservingSelectionsAndLayers
            ? Set(candidates.filter { !$0.selected }.map { MemorySafety.normalizedFactKey($0.text) })
            : []

        parseTask = Task {
            if debounceMs > 0 {
                do {
                    try await Task.sleep(for: .milliseconds(debounceMs))
                } catch {
                    return
                }
            }
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .userInitiated) { () -> (candidates: [MemoryImportCandidate], skipped: [MemoryImportSkippedItem]) in
                let retractedCheck: ((String) -> Bool)? = keeping
                    ? { MemoryStoreBridge.shared.isSuppressedInShadow(text: $0) }
                    : nil
                let preview = MemoryImporter.parse(
                    text,
                    defaultLayer: layer,
                    existingTexts: existingTexts,
                    suppressedHashes: suppressedHashes,
                    secrets: secrets,
                    isRetracted: retractedCheck
                )
                var nextCandidates = preview.candidates
                for index in nextCandidates.indices {
                    let key = MemorySafety.normalizedFactKey(nextCandidates[index].text)
                    if preservingSelectionsAndLayers && deselectedKeys.contains(key) {
                        nextCandidates[index].selected = false
                    }
                    if preservingSelectionsAndLayers, let override = overrides[key] {
                        nextCandidates[index].targetLayer = override
                    }
                    if !keeping && (nextCandidates[index].targetLayer == .pinned || nextCandidates[index].targetLayer == .archived) {
                        nextCandidates[index].targetLayer = layer
                    }
                }
                return (nextCandidates, preview.skipped)
            }.value
            guard !Task.isCancelled, generation == parseGeneration else { return }
            candidates = result.candidates
            skipped = result.skipped
        }
    }

    private func handlePickedFile(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            if error is CancellationError {
                return
            }
            let nsError = error as NSError
            if nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError {
                return
            }
            fileError = L.format("memoryImport.filePickFailed", error.localizedDescription)
        case .success(let urls):
            guard !urls.isEmpty else { return }
            loadingFile = true
            fileError = nil

            if urls.count == 1, let onlyURL = urls.first, ArchiveReader.isArchiveURL(onlyURL) {
                let hasScope = onlyURL.startAccessingSecurityScopedResource()
                Task {
                    defer { loadingFile = false }
                    let inspected = await Self.inspectArchive(at: onlyURL, hasSecurityScope: hasScope, maxBytes: Self.maxArchiveImportBytes)
                    switch inspected {
                    case .success(let pending):
                        if pending.entries.isEmpty {
                            fileError = "压缩包里没有找到可读取的文本或 Markdown 文件。"
                        } else {
                            pendingArchivePicker = pending
                        }
                    case .failure(let message):
                        fileError = message
                    }
                }
                return
            }

            let scoped = urls.map { (url: $0, hasScope: $0.startAccessingSecurityScopedResource()) }
            Task {
                defer { loadingFile = false }
                let loadResult = await Self.readTextFiles(scoped, maxBytes: Self.maxImportBytes)
                switch loadResult {
                case .success(let combined):
                    fileError = nil
                    layerOverrides = [:]
                    loadedFileName = urls.count == 1
                        ? urls[0].lastPathComponent
                        : "\(urls.count) 个文件（\(urls[0].lastPathComponent) 等）"
                    skipNextParseDebounce = true
                    rawText = combined
                case .failure(let errorKey):
                    fileError = L.t(errorKey)
                }
            }
        }
    }

    private func loadArchiveEntries(from pending: PendingArchiveMemorySelection, paths: [String]) {
        guard !paths.isEmpty else { return }
        loadingFile = true
        fileError = nil
        let archiveData = pending.data
        let archiveName = pending.fileName
        let limit = Self.maxImportBytes
        Task {
            defer { loadingFile = false }
            let combined: Result<String, Error> = await Task.detached(priority: .userInitiated) {
                var chunks: [String] = []
                var totalBytes = 0
                for path in paths {
                    guard let entryData = try? ArchiveReader.readEntry(path, in: archiveData, fileName: archiveName),
                          let extracted = DocumentExtractor.extract(data: entryData, fileName: path) else { continue }
                    let trimmed = extracted.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    if totalBytes + trimmed.utf8.count > limit {
                        let remaining = max(0, limit - totalBytes)
                        if remaining > 256 {
                            chunks.append(String(trimmed.prefix(remaining / 2)))
                        }
                        break
                    }
                    totalBytes += trimmed.utf8.count
                    chunks.append(trimmed)
                }
                return .success(chunks.joined(separator: "\n\n"))
            }.value
            switch combined {
            case .success(let text) where !text.isEmpty:
                fileError = nil
                layerOverrides = [:]
                loadedFileName = "\(archiveName)（\(paths.count) 份）"
                skipNextParseDebounce = true
                rawText = text
            default:
                fileError = L.t("memoryImport.fileEncodingError")
            }
        }
    }

    private enum FileReadResult: Sendable {
        case success(String)
        case failure(String)
    }

    private enum ArchiveInspectResult: Sendable {
        case success(PendingArchiveMemorySelection)
        case failure(String)
    }

    private nonisolated static func inspectArchive(
        at url: URL,
        hasSecurityScope: Bool,
        maxBytes: Int
    ) async -> ArchiveInspectResult {
        await Task.detached(priority: .userInitiated) {
            defer { if hasSecurityScope { url.stopAccessingSecurityScopedResource() } }
            do {
                let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                guard values.isRegularFile != false else {
                    return .failure(L.t("memoryImport.fileNotRegularError"))
                }
                if let size = values.fileSize, size > maxBytes {
                    return .failure("压缩包太大了（超过 32 MB）。")
                }
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                let listed = try ArchiveReader.list(data: data, fileName: url.lastPathComponent)
                let readableExts: Set<String> = ["md", "markdown", "txt", "json", "yaml", "yml", "csv", "tsv", "docx", "rtf", "epub", "org"]
                let readable = listed.entries.filter { entry in
                    guard !entry.isDirectory, !entry.isLink, entry.size > 0 else { return false }
                    let ext = (entry.path as NSString).pathExtension.lowercased()
                    return readableExts.contains(ext)
                }
                let skippedLinks = listed.entries.filter(\.isLink).count
                return .success(PendingArchiveMemorySelection(
                    fileName: url.lastPathComponent,
                    data: data,
                    entries: readable,
                    skippedLinkCount: skippedLinks
                ))
            } catch {
                return .failure(error.localizedDescription)
            }
        }.value
    }

    private nonisolated static func readTextFiles(
        _ items: [(url: URL, hasScope: Bool)],
        maxBytes: Int
    ) async -> FileReadResult {
        await Task.detached(priority: .userInitiated) {
            defer {
                for item in items where item.hasScope {
                    item.url.stopAccessingSecurityScopedResource()
                }
            }
            var parts: [String] = []
            var totalBytes = 0
            for item in items {
                do {
                    let values = try item.url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                    if values.isRegularFile == false { continue }
                    let data = try Data(contentsOf: item.url, options: .mappedIfSafe)
                    guard let extracted = DocumentExtractor.extract(data: data, fileName: item.url.lastPathComponent) else {
                        if items.count == 1 { return .failure("memoryImport.fileEncodingError") }
                        continue
                    }
                    let trimmed = extracted.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    if totalBytes + trimmed.utf8.count > maxBytes {
                        if items.count == 1 { return .failure("memoryImport.fileReadError") }
                        break
                    }
                    totalBytes += trimmed.utf8.count
                    parts.append(trimmed)
                } catch {
                    if items.count == 1 { return .failure("memoryImport.fileReadError") }
                }
            }
            guard !parts.isEmpty else { return .failure("memoryImport.fileEncodingError") }
            return .success(parts.joined(separator: "\n\n"))
        }.value
    }

    private func commitImport() {
        guard !committing else { return }
        let payload = candidates
            .filter(\.selected)
            .map { (text: $0.text, layer: $0.targetLayer, kind: $0.kind, topic: $0.topic) }
        guard !payload.isEmpty else { return }

        committing = true
        commitNotice = nil
        Task {
            do {
                let count = try await team.importMemoryCandidatesOffMain(payload)
                committing = false
                if count > 0 {
                    Haptics.tick(0.8)
                    onImported?(count)
                    dismiss()
                } else {
                    Haptics.thud()
                    commitNotice = L.t("memoryImport.noneCommitted")
                    await loadImportContext()
                }
            } catch {
                committing = false
                Haptics.lock()
                commitNotice = error.localizedDescription
            }
        }
    }
}

private struct PendingArchiveMemorySelection: Identifiable, Sendable {
    let id = UUID()
    let fileName: String
    let data: Data
    let entries: [ArchiveReader.ArchiveEntry]
    let skippedLinkCount: Int
}

private struct ArchiveMemoryEntryPickerSheet: View {
    let pending: PendingArchiveMemorySelection
    let onConfirm: ([String]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedPaths: Set<String>

    init(pending: PendingArchiveMemorySelection, onConfirm: @escaping ([String]) -> Void) {
        self.pending = pending
        self.onConfirm = onConfirm
        let preferred = pending.entries.filter { entry in
            let upper = entry.path.uppercased()
            let ext = (entry.path as NSString).pathExtension.lowercased()
            let isTextDoc = ext == "md" || ext == "markdown" || ext == "txt"
            return isTextDoc && !upper.contains("SKILL")
        }
        let defaults = preferred.isEmpty ? pending.entries : preferred
        _selectedPaths = State(initialValue: Set(defaults.map(\.path)))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Ink.Space.l) {
                    if pending.skippedLinkCount > 0 {
                        Text("包内有 \(pending.skippedLinkCount) 个外部链接已自动跳过。")
                            .font(.system(size: Ink.Size.small))
                            .foregroundStyle(Ink.warn)
                    }
                    HStack {
                        SectionTitle("选择要提取记忆的文件（\(selectedPaths.count)/\(pending.entries.count)）")
                        Spacer()
                        Button(selectedPaths.count == pending.entries.count ? "全不选" : "全选") {
                            Haptics.light()
                            if selectedPaths.count == pending.entries.count {
                                selectedPaths.removeAll()
                            } else {
                                selectedPaths = Set(pending.entries.map(\.path))
                            }
                        }
                        .font(.system(size: Ink.Size.small, weight: .medium))
                        .foregroundStyle(Ink.accent)
                    }
                    VStack(spacing: 0) {
                        ForEach(Array(pending.entries.enumerated()), id: \.element.id) { idx, entry in
                            if idx > 0 { Kit.divider }
                            let picked = selectedPaths.contains(entry.path)
                            Button {
                                Haptics.tick(0.4)
                                if picked {
                                    selectedPaths.remove(entry.path)
                                } else {
                                    selectedPaths.insert(entry.path)
                                }
                            } label: {
                                HStack(spacing: Ink.Space.m) {
                                    Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: Ink.Size.body))
                                        .foregroundStyle(picked ? Ink.accent : Ink.inkFaint)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text((entry.path as NSString).lastPathComponent)
                                            .font(.system(size: Ink.Size.sub, weight: .medium))
                                            .foregroundStyle(Ink.ink)
                                            .lineLimit(1)
                                        Text(entry.path)
                                            .font(.system(size: Ink.Size.micro))
                                            .foregroundStyle(Ink.inkFaint)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    Spacer(minLength: Ink.Space.s)
                                    Text(ByteCountFormatter.string(fromByteCount: Int64(entry.size), countStyle: .file))
                                        .font(.system(size: Ink.Size.micro).monospacedDigit())
                                        .foregroundStyle(Ink.inkFaint)
                                }
                                .padding(.horizontal, Ink.Space.l)
                                .padding(.vertical, Ink.Space.m)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, Ink.Space.xs)
                    .paperCard()
                }
                .padding(.horizontal, Ink.Space.page)
                .padding(.vertical, Ink.Space.l)
            }
            .background(Ink.paper.ignoresSafeArea())
            .navigationTitle(pending.fileName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L.t("actions.cancel")) { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("载入（\(selectedPaths.count)）") {
                        let ordered = pending.entries.map(\.path).filter { selectedPaths.contains($0) }
                        dismiss()
                        onConfirm(ordered)
                    }
                    .fontWeight(.semibold)
                    .disabled(selectedPaths.isEmpty)
                }
            }
        }
    }
}
