import SwiftUI

extension ChatPage {
    var selectableLines: [ChatLine] {
        displayedRows.filter { $0.kind == .user || $0.kind == .bot }
    }

    func startMultiSelect(initialID: String?) {
        guard !working else {
            ToastCenter.shared.show(L.t("chat.deleteWhileWorking"), symbol: "clock", tint: Ink.warn)
            return
        }
        setComposerFocused(false)
        Haptics.light()
        withAnimation(Ink.Motion.quick) {
            finding = false
            multiSelectMode = true
            if let initialID, !initialID.isEmpty {
                selectedMessageIDs = [initialID]
            } else {
                selectedMessageIDs = []
            }
        }
    }

    func exitMultiSelect() {
        withAnimation(Ink.Motion.quick) {
            multiSelectMode = false
            selectedMessageIDs = []
        }
    }

    func performDeleteMessages(ids: Set<String>) {
        Self.executeDeleteMessages(ids: ids, chatKey: chat.key, team: team)
    }

    static func executeDeleteMessages(ids: Set<String>, chatKey: String, team: TeamModel) {
        guard !ids.isEmpty else { return }
        if team.isWorking(chatKey) {
            ToastCenter.shared.show(L.t("chat.deleteWhileWorking"), symbol: "clock", tint: Ink.warn)
            return
        }
        guard let snapshot = team.deleteMessages(ids: ids, in: chatKey) else { return }
        Haptics.thud()
        let message = snapshot.removedCount == 1
            ? L.t("chat.messageDeleted")
            : String(format: L.t("chat.messagesDeletedCount"), snapshot.removedCount)
        ToastCenter.shared.show(
            message,
            symbol: "trash",
            tint: Ink.ink,
            actionTitle: L.t("actions.undo"),
            duration: 5.0
        ) {
            if team.restoreDeletedMessages(snapshot) {
                Haptics.light()
                ToastCenter.shared.show(L.t("chat.messagesRestored"), symbol: "arrow.uturn.backward", tint: Ink.ok)
            }
        }
    }

    private func mergeCopySelected() {
        let picked = selectableLines.filter { selectedMessageIDs.contains($0.id) }
        guard !picked.isEmpty else { return }
        let merged = picked.map { line -> String in
            if line.kind == .user {
                return "我：\n\(line.text)"
            }
            let speaker = line.speaker.flatMap { id in team.bots.first(where: { $0.id == id })?.name } ?? bot.name
            return "\(speaker)：\n\(line.text)"
        }.joined(separator: "\n\n---\n\n")
        ClipboardFeedback.copy(merged)
        exitMultiSelect()
    }

    private func exportSelected(_ format: ChatExportFormat) {
        let ids = selectedMessageIDs
        guard !ids.isEmpty else { return }
        let title = team.title(of: chat.key) ?? bot.name
        Task {
            if let url = await team.exportChat(chat.key, title: title, format: format, onlyIDs: ids) {
                sharing = ChatPage.ShareFile(url: url)
                ToastCenter.shared.show("已准备好导出文件", symbol: "square.and.arrow.up")
                exitMultiSelect()
            } else {
                exportFailed = true
            }
        }
    }

    var multiSelectBar: some View {
        let allIDs = Set(selectableLines.map(\.id))
        let allSelected = !allIDs.isEmpty && allIDs.isSubset(of: selectedMessageIDs)
        let count = selectedMessageIDs.count

        return VStack(spacing: Ink.Space.m) {
            HStack(spacing: Ink.Space.m) {
                Button {
                    Haptics.tick(0.4)
                    selectedMessageIDs = allSelected ? [] : allIDs
                } label: {
                    Text(allSelected ? L.t("chat.deselectAll") : L.t("chat.selectAll"))
                        .font(.system(size: Ink.Size.small, weight: .medium))
                        .foregroundStyle(Ink.accent)
                }
                .buttonStyle(.plain)

                Spacer(minLength: 0)

                Text(String(format: L.t("chat.selectedCount"), count))
                    .font(.system(size: Ink.Size.small, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Ink.ink)

                Spacer(minLength: 0)

                Button {
                    Haptics.light()
                    exitMultiSelect()
                } label: {
                    Text(L.t("actions.done"))
                        .font(.system(size: Ink.Size.small, weight: .semibold))
                        .foregroundStyle(Ink.ink)
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: Ink.Space.s) {
                Button {
                    mergeCopySelected()
                } label: {
                    Label(L.t("chat.mergeCopy"), systemImage: "doc.on.doc")
                        .font(.system(size: Ink.Size.small, weight: .medium))
                        .foregroundStyle(count > 0 ? Ink.ink : Ink.inkFaint)
                        .frame(maxWidth: .infinity)
                        .frame(height: 38 * UIScale.factor)
                        .background(Ink.paper, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(count == 0)

                Menu {
                    Button(L.t("export.markdown"), systemImage: "doc.text") { exportSelected(.markdown) }
                    Button(L.t("export.pdf"), systemImage: "doc.richtext") { exportSelected(.pdf) }
                    Button(L.t("export.longImage"), systemImage: "photo.on.rectangle") { exportSelected(.longImage) }
                } label: {
                    Label(L.t("actions.export"), systemImage: "square.and.arrow.up")
                        .font(.system(size: Ink.Size.small, weight: .medium))
                        .foregroundStyle(count > 0 ? Ink.ink : Ink.inkFaint)
                        .frame(maxWidth: .infinity)
                        .frame(height: 38 * UIScale.factor)
                        .background(Ink.paper, in: Capsule())
                }
                .disabled(count == 0)

                Button {
                    let ids = selectedMessageIDs
                    exitMultiSelect()
                    performDeleteMessages(ids: ids)
                } label: {
                    Label(L.t("actions.delete"), systemImage: "trash")
                        .font(.system(size: Ink.Size.small, weight: .medium))
                        .foregroundStyle(count > 0 ? Ink.stop : Ink.inkFaint)
                        .frame(maxWidth: .infinity)
                        .frame(height: 38 * UIScale.factor)
                        .background(Ink.paper, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(count == 0)
            }
        }
        .padding(.horizontal, Ink.Space.l)
        .padding(.vertical, Ink.Space.m)
        .paperCard()
        .padding(.horizontal, Ink.Space.page)
        .padding(.bottom, Ink.Space.s)
    }
}
