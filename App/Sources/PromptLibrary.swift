import Observation
import SwiftUI

/// A reusable prompt template stored locally under `Team/prompts.json` (included in Backup).
struct SavedPrompt: Identifiable, Codable, Equatable, Sendable {
    var id: String
    var title: String
    var body: String
    var updatedAt: Double

    init(id: String = UUID().uuidString, title: String, body: String, updatedAt: Double = Now.ms) {
        self.id = id
        self.title = title
        self.body = body
        self.updatedAt = updatedAt
    }
}

private struct PromptLibraryEnvelope: Codable, Sendable {
    var version: Int = 1
    var seeded: Bool = true
    var items: [SavedPrompt]
}

/// Snapshot of a deleted prompt so the user can restore it in place via an undo toast.
struct DeletedPromptSnapshot: Equatable, Sendable {
    let item: SavedPrompt
    let index: Int
}

/// Lightweight local store for reusable prompts integrated directly into `/` slash suggestions.
@MainActor @Observable
final class PromptLibrary {
    static let shared = PromptLibrary()
    static let fileName = "prompts.json"

    private(set) var prompts: [SavedPrompt] = []

    private init() {
        reload()
    }

    static let starterPrompts: [SavedPrompt] = [
        SavedPrompt(
            id: "starter-summary",
            title: "结构化总结",
            body: "请把上面的内容整理成结构化要点：核心结论、关键依据、潜在风险，以及下一步行动。"
        ),
        SavedPrompt(
            id: "starter-polish",
            title: "润色改写",
            body: "请帮我把下面这段文字润色得更自然清晰、重点突出，并保留原意：\n\n"
        ),
        SavedPrompt(
            id: "starter-compare",
            title: "深度对比",
            body: "请从优缺点、适用场景、成本与风险四个维度对比以下方案，并用清晰表格总结：\n\n"
        ),
        SavedPrompt(
            id: "starter-review",
            title: "代码审查",
            body: "请逐项审查下面代码：逻辑边界、并发或状态风险、可维护性，并给出最小改动方案：\n\n"
        )
    ]

    func reload() {
        if let envelope = Disk.load(PromptLibraryEnvelope.self, Self.fileName) {
            prompts = envelope.items
        } else {
            prompts = Self.starterPrompts
            persist()
        }
    }

    @discardableResult
    func add(title: String, body: String) -> SavedPrompt? {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty, !cleanBody.isEmpty else { return nil }
        let item = SavedPrompt(title: cleanTitle, body: cleanBody)
        prompts.insert(item, at: 0)
        persist()
        return item
    }

    func update(id: String, title: String, body: String) {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty, !cleanBody.isEmpty,
              let idx = prompts.firstIndex(where: { $0.id == id }) else { return }
        prompts[idx].title = cleanTitle
        prompts[idx].body = cleanBody
        prompts[idx].updatedAt = Now.ms
        persist()
    }

    @discardableResult
    func delete(id: String) -> DeletedPromptSnapshot? {
        guard let idx = prompts.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = prompts.remove(at: idx)
        persist()
        return DeletedPromptSnapshot(item: removed, index: idx)
    }

    @discardableResult
    func restore(_ snapshot: DeletedPromptSnapshot) -> Bool {
        guard !prompts.contains(where: { $0.id == snapshot.item.id }) else { return false }
        let target = min(max(0, snapshot.index), prompts.count)
        prompts.insert(snapshot.item, at: target)
        persist()
        return true
    }

    func matching(_ query: String) -> [SavedPrompt] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return prompts }
        return prompts.filter {
            $0.title.lowercased().contains(q) || $0.body.lowercased().contains(q)
        }
    }

    private func persist() {
        let envelope = PromptLibraryEnvelope(version: 1, seeded: true, items: prompts)
        ChatDisk.saveValue(envelope, file: Self.fileName)
    }
}

/// Management view/sheet for creating, editing, searching, and inserting saved prompts.
struct PromptLibrarySheet: View {
    var embedded: Bool = false
    var onInsert: ((String) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    @State private var editingPrompt: SavedPrompt?
    @State private var creating = false
    @State private var library = PromptLibrary.shared

    private var filtered: [SavedPrompt] {
        library.matching(searchText)
    }

    var body: some View {
        Group {
            if embedded {
                content
            } else {
                NavigationStack { content }
            }
        }
        .sheet(isPresented: $creating) {
            PromptEditorSheet(existing: nil) { title, body in
                _ = library.add(title: title, body: body)
            }
        }
        .sheet(item: $editingPrompt) { item in
            PromptEditorSheet(existing: item) { title, body in
                library.update(id: item.id, title: title, body: body)
            }
        }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Ink.Space.l) {
                Text(L.t("prompts.hint"))
                    .font(Ink.footnote)
                    .foregroundStyle(Ink.inkSoft)

                if filtered.isEmpty {
                    EmptyNote(
                        symbol: "text.bubble",
                        words: searchText.isEmpty ? L.t("prompts.empty") : L.t("prompts.noMatch")
                    )
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(filtered.enumerated()), id: \.element.id) { idx, item in
                            if idx > 0 { Kit.divider }
                            promptRow(item)
                        }
                    }
                    .padding(.vertical, Ink.Space.xs)
                    .paperCard()
                }
            }
            .padding(.horizontal, Ink.Space.page)
            .padding(.vertical, Ink.Space.l)
        }
        .scrollEdgeEffectStyle(.soft, for: .vertical)
        .background(Ink.paper.ignoresSafeArea())
        .navigationTitle(L.t("prompts.title"))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: L.t("prompts.search"))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Haptics.light()
                    creating = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel(L.t("prompts.new"))
            }
            if !embedded {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L.t("actions.done")) { dismiss() }
                }
            }
        }
    }

    private func promptRow(_ item: SavedPrompt) -> some View {
        HStack(alignment: .center, spacing: Ink.Space.m) {
            Button {
                Haptics.light()
                if let onInsert {
                    onInsert(item.body)
                    dismiss()
                } else {
                    ClipboardFeedback.copy(item.body)
                }
            } label: {
                VStack(alignment: .leading, spacing: Ink.Space.xs / 2) {
                    Text(item.title)
                        .font(.system(size: Ink.Size.body, weight: .medium))
                        .foregroundStyle(Ink.ink)
                        .lineLimit(1)
                    Text(item.body)
                        .font(Ink.footnote)
                        .foregroundStyle(Ink.inkSoft)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
                if let onInsert {
                    Button(L.t("prompts.insert"), systemImage: "arrow.up.doc") {
                        onInsert(item.body)
                        dismiss()
                    }
                }
                Button(L.t("actions.copy"), systemImage: "doc.on.doc") {
                    ClipboardFeedback.copy(item.body)
                }
                Button(L.t("actions.edit"), systemImage: "pencil") {
                    editingPrompt = item
                }
                Button(L.t("actions.delete"), systemImage: "trash", role: .destructive) {
                    Haptics.tick(0.4)
                    if let snapshot = library.delete(id: item.id) {
                        ToastCenter.shared.show(
                            L.format("prompts.deletedToast", snapshot.item.title),
                            symbol: "trash",
                            tint: Ink.inkSoft,
                            actionTitle: L.t("actions.undo"),
                            dedupeKey: "prompt-delete-\(snapshot.item.id)",
                            duration: 5.0
                        ) {
                            _ = PromptLibrary.shared.restore(snapshot)
                        }
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: Ink.Size.sub))
                    .foregroundStyle(Ink.inkFaint)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(L.t("prompts.moreActions"))
        }
        .padding(.horizontal, Ink.Space.l)
        .padding(.vertical, Ink.Space.m)
    }
}

private struct PromptEditorSheet: View {
    let existing: SavedPrompt?
    let onSave: (String, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var bodyText: String

    init(existing: SavedPrompt?, onSave: @escaping (String, String) -> Void) {
        self.existing = existing
        self.onSave = onSave
        _title = State(initialValue: existing?.title ?? "")
        _bodyText = State(initialValue: existing?.body ?? "")
    }

    private var canSave: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Ink.Space.l) {
                    VStack(alignment: .leading, spacing: Ink.Space.s) {
                        SectionTitle(L.t("prompts.nameField"))
                        TextField(L.t("prompts.namePlaceholder"), text: $title)
                            .font(.system(size: Ink.Size.body))
                            .foregroundStyle(Ink.ink)
                            .padding(.horizontal, Ink.Space.l)
                            .padding(.vertical, Ink.Space.m)
                            .paperCard()
                    }

                    VStack(alignment: .leading, spacing: Ink.Space.s) {
                        SectionTitle(L.t("prompts.bodyField"))
                        TextEditor(text: $bodyText)
                            .font(.system(size: Ink.Size.body))
                            .foregroundStyle(Ink.ink)
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 160)
                            .padding(Ink.Space.m)
                            .paperCard()
                    }
                }
                .padding(.horizontal, Ink.Space.page)
                .padding(.vertical, Ink.Space.l)
            }
            .background(Ink.paper.ignoresSafeArea())
            .navigationTitle(existing == nil ? L.t("prompts.new") : L.t("prompts.edit"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L.t("actions.cancel")) { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L.t("actions.save")) {
                        Haptics.light()
                        onSave(title, bodyText)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(!canSave)
                }
            }
        }
    }
}
