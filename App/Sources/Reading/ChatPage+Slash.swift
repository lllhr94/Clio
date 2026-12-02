import AVFoundation
import AgentKit
import CoreLocation
import Craft
import PhotosUI
import Observation
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

extension ChatPage {
    // MARK: / and @

    /// One suggestion over the composer: a command after 「/」, a file after 「@」.
    struct Hint: Identifiable {
        let id: String
        let icon: String
        let title: String
        let note: String
        let run: () -> Void
    }

    var composerSuggestions: some View {
        ChatComposerSuggestionsView(
            draftState: draftState,
            chat: chat,
            team: team,
            files: $files,
            detailOpen: $detailOpen,
            onOpenPrompts: {
                setComposerFocused(false)
                promptLibraryOpen = true
            },
            onStartMultiSelect: {
                startMultiSelect(initialID: nil)
            }
        )
    }

    func loadSuggestions(_ source: DraftInput.Source?) async {
        await ChatComposerSuggestionsView.loadSuggestions(source, into: draftState)
    }

    /// What the send button sends: the draft and the files picked for it.
    var outgoing: String {
        let words = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return (words.isEmpty && !files.isEmpty ? "看看这些文件。" : draft) + fileNote
    }

    func clearComposer() {
        pasteTask?.cancel()
        preparingLongPaste = false
        invalidatePhotoSelection()
        settleJump?.cancel()
        viewport.advanceNavigation()
        historyPage = nil
        draft = ""
        photos = []
        files = []
        draftAttachmentQueuedIds = []
        DraftAttachments.clear(chat.key)
        following = true
        followToEnd()
    }

    func invalidatePhotoSelection() {
        attachmentRevision = UUID()
        picks = []
    }

    func addPhoto(_ data: Data, revision: UUID, selection: [PhotosPickerItem]? = nil) async -> Data? {
        guard revision == attachmentRevision, photos.count < 9 else { return nil }
        let small = await Task.detached(priority: .userInitiated) {
            Picture.shrink(data, longest: 1568)?.data
        }.value
        guard !Task.isCancelled, revision == attachmentRevision, selection == nil || selection == picks,
              photos.count < 9, let small else { return nil }
        withAnimation(Ink.Motion.settle) { photos.append(small) }
        return small
    }
}

/// Isolated slash / `@` completion strip so keystrokes in `draftState.text` never redraw the outer composer or message list.
struct ChatComposerSuggestionsView: View {
    let draftState: ChatDraft
    let chat: ChatModel
    @ObservedObject var team: TeamModel
    @Binding var files: [String]
    @Binding var detailOpen: Bool
    var onOpenPrompts: () -> Void = {}
    var onStartMultiSelect: () -> Void = {}

    private var sendingBlocked: Bool {
        team.phase != .demo && !team.canAcceptInput(for: chat.key)
    }

    var body: some View {
        let query = DraftInput.suggestion(in: draftState.text)
        let suggestions = query.map { hints($0) } ?? []
        let source = query?.source
        Group {
            if !suggestions.isEmpty { hintStrip(suggestions) }
        }
        .task(id: source) {
            await Self.loadSuggestions(source, into: draftState)
        }
    }

    static func loadSuggestions(_ source: DraftInput.Source?, into draftState: ChatDraft) async {
        switch source {
        case .skills:
            let skills = await Task.detached(priority: .userInitiated) { SkillShelf.enabled }.value
            if !Task.isCancelled { draftState.skills = skills }
        case .files:
            let job = Task.detached(priority: .userInitiated) {
                DeskPicker.readFiles(capPerMount: 400, totalCap: 1200).map(\.path)
            }
            let paths = await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
            if !Task.isCancelled { draftState.files = paths }
        case nil:
            draftState.files = []
            draftState.skills = []
        }
    }

    private func hints(_ query: DraftInput.Suggestion) -> [ChatPage.Hint] {
        let typed = query.text.lowercased()
        if query.source == .skills {
            var list: [ChatPage.Hint] = [
                ChatPage.Hint(id: "leaf", icon: "square.and.pencil", title: "/新对话", note: Words.t("另起一叶，眼下的收起来")) {
                    if team.turnLeaf(chat.key) { draftState.text = "" }
                },
                ChatPage.Hint(id: "redo", icon: "arrow.clockwise", title: "/重来", note: "最后一句重新回答") {
                    guard !sendingBlocked else { return }
                    draftState.text = ""
                    chat.retry()
                },
                ChatPage.Hint(id: "squeeze", icon: "rectangle.compress.vertical", title: "/压缩", note: "把较早的话写成提要，省上下文") {
                    guard !sendingBlocked else { return }
                    draftState.text = ""
                    Task { _ = try? await team.compress(chat.key) }
                },
                ChatPage.Hint(id: "detail", icon: "square.and.arrow.up", title: "/导出", note: "看这段对话的详情，可导出 Markdown / PDF / 长图") {
                    draftState.text = ""
                    detailOpen = true
                },
                ChatPage.Hint(id: "multiselect", icon: "checklist", title: "/多选", note: "多选消息，合并复制、导出或批量删除") {
                    draftState.text = ""
                    onStartMultiSelect()
                },
            ]
            for prompt in PromptLibrary.shared.prompts {
                list.append(ChatPage.Hint(
                    id: "prompt-" + prompt.id,
                    icon: "text.bubble",
                    title: "/" + prompt.title,
                    note: prompt.body.replacingOccurrences(of: "\n", with: " ")
                ) {
                    draftState.text = prompt.body
                })
            }
            for item in draftState.skills where item.on {
                list.append(ChatPage.Hint(id: "skill-" + item.id, icon: "wand.and.stars", title: "/" + item.skill.name, note: item.skill.description) {
                    draftState.text = "用技能「\(item.skill.name)」："
                })
            }
            let manageHint = ChatPage.Hint(
                id: "prompts-manage",
                icon: "slider.horizontal.3",
                title: L.t("prompts.manage"),
                note: L.t("prompts.manageNote")
            ) {
                draftState.text = ""
                onOpenPrompts()
            }
            let filtered = typed.isEmpty
                ? list
                : list.filter { $0.title.lowercased().contains(typed) || $0.note.lowercased().contains(typed) }
            if typed.isEmpty || "提示词管理prompts".contains(typed) || filtered.isEmpty {
                return filtered + [manageHint]
            }
            return filtered
        } else {
            let mountPrefix = MountedFolders.virtualFolder + "/"
            let all = draftState.files.lazy.filter { typed.isEmpty || $0.lowercased().contains(typed) }.prefix(8)
            return all.map { file in
                let isMounted = file.hasPrefix(mountPrefix)
                return ChatPage.Hint(id: "file-" + file, icon: isMounted ? "link" : "doc", title: (file as NSString).lastPathComponent, note: Words.t("书案/") + file) {
                    if let at = draftState.text.lastIndex(of: "@") { draftState.text = String(draftState.text[..<at]) }
                    if !files.contains(file) { withAnimation(Ink.Motion.settle) { files.append(file) } }
                }
            }
        }
    }

    private func hintStrip(_ hints: [ChatPage.Hint]) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(hints.prefix(12)) { hint in
                    Button {
                        Haptics.tick(0.4)
                        hint.run()
                    } label: {
                        HStack(spacing: Ink.Space.m) {
                            Image(systemName: hint.icon).font(.system(size: Ink.Size.sub)).foregroundStyle(Ink.accent).frame(width: 20)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(hint.title).font(.system(size: Ink.Size.sub, weight: .semibold)).foregroundStyle(Ink.ink).lineLimit(1)
                                Text(hint.note).font(Ink.footnote).foregroundStyle(Ink.inkSoft).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, Ink.Space.m)
                        .padding(.vertical, Ink.Space.s)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, Ink.Space.xs)
        }
        .frame(maxHeight: min(260, CGFloat(min(hints.count, 12)) * 48 + Ink.Space.s * 2))
        .paperCard()
        .padding(.bottom, Ink.Space.s)
        .transition(.opacity.combined(with: .offset(y: 6)))
    }
}
