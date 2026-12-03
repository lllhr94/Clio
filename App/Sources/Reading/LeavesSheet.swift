import Craft
import SwiftUI

/// 絮语页: the conversation now, and the ones put aside. Turn a new leaf, or bring an old one back.
struct LeavesSheet: View {
    @ObservedObject var team: TeamModel
    let key: String
    let name: String
    @Environment(\.dismiss) private var dismiss
    @State private var folding = false
    @State private var note: String?
    @State private var showDigest = false
    @State private var editingDigest = false
    @State private var digestDraft = ""
    @State private var unfolding: TeamModel.Leaf?
    @State private var reading: BotInfo?
    @State private var liveCharSize: Int?
    @State private var foldAtChars = 0

    /// The companion of a one-to-one conversation, for its diary.
    private var companion: BotInfo? { key.hasPrefix("bot-") ? team.bots.first { TeamModel.key(bot: $0.id) == key } : nil }

    private var leaves: [TeamModel.Leaf] { team.leaves(key) }
    private var hasCurrent: Bool { team.history(key).contains { $0.note != true } }

    var body: some View {
        NavigationStack {
            content
        }
    }

    private func fold() {
        folding = true
        note = nil
        Task {
            do {
                let count = try await team.compress(key)
                note = "压好了：较早的 \(count) 条写成了前情提要。"
                Haptics.thud()
                await refreshSize()
            } catch {
                note = error.localizedDescription
                Haptics.lock()
            }
            folding = false
        }
    }

    private func refreshSize() async {
        let liveEntries = Array(team.live(key))
        let threshold = team.foldAt(key)
        let computed = await Task.detached(priority: .userInitiated) {
            Turns.size(liveEntries)
        }.value
        guard !Task.isCancelled else { return }
        liveCharSize = computed
        foldAtChars = threshold
    }

    private var content: some View {
        Group {
            ZStack {
                Ink.paper.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: Ink.Space.l) {
                        Button {
                            Haptics.thud()
                            withAnimation(Ink.Motion.unfold) { team.turnLeaf(key) }
                            dismiss()
                        } label: {
                            HStack(spacing: Ink.Space.m) {
                                Image(systemName: "square.and.pencil").font(.system(size: Ink.Size.title)).foregroundStyle(Ink.accent)
                                VStack(alignment: .leading, spacing: Ink.Space.xs / 2) {
                                    Text(Words.t("另起一叶")).font(Ink.serif(Ink.Size.body, bold: true)).foregroundStyle(Ink.ink)
                                    Text(hasCurrent ? Words.t("眼下这段絮语收进下面，和\(name)从头聊起") : "眼下还是空白一页")
                                        .font(Ink.footnote).foregroundStyle(Ink.inkSoft)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(Ink.Space.l)
                            .paperCard()
                        }
                        .buttonStyle(PressStyle())
                        .disabled(!hasCurrent)

                        Button {
                            fold()
                        } label: {
                            HStack(spacing: Ink.Space.m) {
                                if folding { ProgressView().frame(width: 22) } else {
                                    Image(systemName: "rectangle.compress.vertical").font(.system(size: Ink.Size.title)).foregroundStyle(Ink.accent)
                                }
                                VStack(alignment: .leading, spacing: Ink.Space.xs / 2) {
                                    Text(folding ? L.t("loading.compactingContext") : L.t("chat.compactContext")).font(Ink.serif(Ink.Size.body, bold: true)).foregroundStyle(Ink.ink)
                                    Text(Words.t("较早的话写成提要，原文收进絮语页"))
                                        .font(Ink.footnote).foregroundStyle(Ink.inkSoft)
                                    Text(liveCharSize.map { "眼下约 \($0 / 1000) 千字" + (Pref.autoCompress ? "，超过 \(foldAtChars / 1000) 千字会自动压缩" : "") } ?? L.t("loading.calculating"))
                                        .font(Ink.footnote).foregroundStyle(Ink.inkFaint)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(Ink.Space.l)
                            .paperCard()
                        }
                        .buttonStyle(PressStyle())
                        .disabled(folding || !hasCurrent)

                        if let note {
                            Text(note).font(Ink.footnote).foregroundStyle(Ink.inkSoft).padding(.horizontal, Ink.Space.xs)
                        }

                        if let companion {
                            Button {
                                Haptics.light()
                                reading = companion
                            } label: {
                                HStack(spacing: Ink.Space.m) {
                                    Image(systemName: "book.closed").font(.system(size: Ink.Size.title)).foregroundStyle(Ink.accent)
                                    VStack(alignment: .leading, spacing: Ink.Space.xs / 2) {
                                        Text("\(companion.name)的" + L.t("nav.diary")).font(Ink.serif(Ink.Size.body, bold: true)).foregroundStyle(Ink.ink)
                                        Text(Pref.diaryOn ? "晚上写一页当天的事，你可以回一句" : "还没打开：\(L.t("nav.settings")) › \(L.t("settingsHome.memoryAndRoutine")) › \(L.t("settings.companionRoutine"))").font(Ink.footnote).foregroundStyle(Ink.inkSoft)
                                    }
                                    Spacer(minLength: 0)
                                    Kit.chevron
                                }
                                .padding(Ink.Space.l)
                                .paperCard()
                            }
                            .buttonStyle(PressStyle())
                        }

                        if let digest = team.summary(key) {
                            VStack(alignment: .leading, spacing: Ink.Space.s) {
                                Button {
                                    withAnimation(Ink.Motion.unfold) { showDigest.toggle() }
                                } label: {
                                    HStack {
                                        Text("前情提要").font(Ink.serif(Ink.Size.sub, bold: true)).foregroundStyle(Ink.inkSoft)
                                        Spacer()
                                        Image(systemName: "chevron.down").font(.system(size: Ink.Size.micro, weight: .bold)).foregroundStyle(Ink.inkFaint)
                                            .rotationEffect(.degrees(showDigest ? -180 : 0))
                                    }
                                }
                                .buttonStyle(TapStyle())
                                if showDigest {
                                    if editingDigest {
                                        TextEditor(text: $digestDraft)
                                            .font(Ink.reading)
                                            .frame(minHeight: 220)
                                            .scrollContentBackground(.hidden)
                                            .padding(Ink.Space.m)
                                            .paperCard()
                                        HStack {
                                            Button(L.t("actions.cancel")) {
                                                withAnimation(Ink.Motion.settle) { editingDigest = false }
                                            }
                                            Spacer()
                                            Button(L.t("actions.save")) {
                                                team.editSummary(key, digestDraft)
                                                Haptics.thud()
                                                withAnimation(Ink.Motion.settle) { editingDigest = false }
                                                note = "前情提要改好了，之后的回复会照新的来。"
                                            }
                                            .fontWeight(.semibold)
                                        }
                                        .font(.system(size: Ink.Size.sub))
                                    } else {
                                        ProseView(text: digest)
                                            .padding(Ink.Space.l)
                                            .paperCard()
                                            .transition(.opacity)
                                        HStack(spacing: Ink.Space.l) {
                                            Button("改一改", systemImage: "pencil") {
                                                digestDraft = digest
                                                withAnimation(Ink.Motion.settle) { editingDigest = true }
                                            }
                                            if team.undoableLine(key) != nil {
                                                Button("撤销最近一次整理", systemImage: "arrow.uturn.backward") {
                                                    withAnimation(Ink.Motion.unfold) { team.unfoldLine(key) }
                                                    Haptics.thud()
                                                    note = Words.t("撤销了：那几条又按原文交给旅伴，前情提要退回之前的样子。")
                                                    Task { await refreshSize() }
                                                }
                                            } else if let fold = team.undoableFold(key) {
                                                Button("拆开此叶，撤销压缩", systemImage: "arrow.uturn.backward") { unfolding = fold }
                                            }
                                        }
                                        .font(.system(size: Ink.Size.sub, weight: .medium))
                                        .foregroundStyle(Ink.accent)
                                        .buttonStyle(TapStyle())
                                    }
                                }
                            }
                            .padding(.horizontal, Ink.Space.xs)
                        }

                        if leaves.isEmpty {
                            EmptyNote(symbol: "book.pages", words: L.t("empty.savedConversations"))
                        } else {
                            SectionTitle(Words.t("收起的絮语"))
                            LazyVStack(spacing: 0) {
                                ForEach(leaves) { leaf in
                                    Button {
                                        Haptics.tick(0.7)
                                        withAnimation(Ink.Motion.unfold) { team.openLeaf(key, leaf) }
                                        dismiss()
                                    } label: {
                                        HStack(spacing: Ink.Space.m) {
                                            VStack(alignment: .leading, spacing: Ink.Space.xs) {
                                                Text(leaf.title).font(.system(size: Ink.Size.body)).foregroundStyle(Ink.ink).lineLimit(1)
                                                Text("\(Date(timeIntervalSince1970: leaf.at / 1000).formatted(.relative(presentation: .named))) · \(leaf.count) 条")
                                                    .font(Ink.footnote).foregroundStyle(Ink.inkFaint)
                                            }
                                            Spacer(minLength: 0)
                                            Text("翻回").font(.system(size: Ink.Size.small, weight: .medium)).foregroundStyle(Ink.accent)
                                        }
                                        .padding(.horizontal, Ink.Space.l)
                                        .padding(.vertical, Ink.Space.m)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(PressStyle())
                                    .contextMenu {
                                        Button(Words.t("撕掉这一叶"), systemImage: "trash", role: .destructive) {
                                            withAnimation(Ink.Motion.settle) { team.dropLeaf(key, leaf) }
                                        }
                                    }
                                    if leaf.id != leaves.last?.id { Kit.rule(inset: Ink.Space.l) }
                                }
                            }
                            .paperCard()
                            Text(Words.t("长按一叶可以撕掉"))
                                .font(Ink.footnote).foregroundStyle(Ink.inkFaint).padding(.horizontal, Ink.Space.xs)
                        }
                    }
                    .padding(.horizontal, Ink.Space.page)
                    .padding(.vertical, Ink.Space.l)
                }
            }
            .navigationTitle(L.t("chat.conversationHistory"))
            .navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("拆开压缩？", isPresented: Binding(get: { unfolding != nil }, set: { if !$0 { unfolding = nil } }), titleVisibility: .visible) {
                Button("拆开，原文放回来") {
                    if let fold = unfolding {
                        withAnimation(Ink.Motion.unfold) { team.unfold(key, fold) }
                        Haptics.thud()
                        note = Words.t("拆开了：压缩前的原文放回了絮语里，前情提要退回压缩前的样子。")
                        Task { await refreshSize() }
                    }
                    unfolding = nil
                }
                Button("算了", role: .cancel) { unfolding = nil }
            } message: {
                Text("原文放回，提要退回压缩前")
            }
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(L.t("actions.done")) { dismiss() } } }
            .sheet(item: $reading) { bot in DiarySheet(team: team, bot: bot) }
            .task(id: team.history(key).count) { await refreshSize() }
        }
    }
}
