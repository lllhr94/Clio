import AVFoundation
import AgentKit
import CoreLocation
import Craft
import NaturalLanguage
import PhotosUI
import Observation
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

extension ChatPage {
    // MARK: Faces

    static let face: CGFloat = 32

    /// Who said a line, for faces: you, or the companion (in a group, the one who spoke). Steps belong to the reply.
    func voice(_ line: ChatLine) -> String? {
        switch line.kind {
        case .user: return "me"
        case .bot, .steps: return "bot:" + (line.speaker ?? bot.id)
        case .note: return nil
        }
    }

    /// The lines that open a run by one speaker: only they carry a face, so a reply in several parts shows it once.
    var openers: Set<String> {
        sourcesMemo.sync(rows: displayedRows, defaultBotId: bot.id)
        return sourcesMemo.openers
    }

    /// Use the same speaker boundary as the settled transcript, where notes do not start a new group.
    nonisolated static func liveReplySpeaker(
        defaultBot: BotInfo, activeSpeaker: BotInfo?, faces: Bool, isRoom: Bool, after previous: ChatLine?
    ) -> BotInfo? {
        guard faces || isRoom else { return nil }
        guard let speaker = isRoom ? activeSpeaker : defaultBot else { return nil }
        if let previous, previous.kind == .bot || previous.kind == .steps,
           (previous.speaker ?? defaultBot.id) == speaker.id {
            return nil
        }
        return speaker
    }

    /// A line with its face: the companion's above its reply, yours beside your bubble, and the time when a while has passed.
    @ViewBuilder
    func turnRow(_ line: ChatLine, opens: Bool, lit: Bool) -> some View {
        VStack(alignment: .leading, spacing: Ink.Space.s) {
            if faces, opens, let gap = timeGap(before: line) {
                Text(gap)
                    .font(Ink.footnote)
                    .foregroundStyle(Ink.inkFaint)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.bottom, Ink.Space.xs)
            }
            switch line.kind {
            case .user:
                if faces {
                    HStack(alignment: .top, spacing: Ink.Space.s) {
                        row(line)
                        if opens {
                            MeAvatar(size: Self.face)
                        } else {
                            Color.clear.frame(width: Self.face, height: 1)
                        }
                    }
                } else {
                    row(line)
                }
            case .bot, .steps:
                // Without faces, a group still says who is speaking, small.
                if opens, faces || isRoom { speakerHead(line) }
                row(line)
            case .note:
                row(line)
            }
        }
        // The place found: a soft ground behind it, so the eye lands there.
        .background {
            if lit {
                RoundedRectangle(cornerRadius: Ink.Radius.small, style: .continuous)
                    .fill(Ink.accentWash)
                    .padding(-Ink.Space.s)
            }
        }
        .animation(Ink.Motion.settle, value: lit)
    }

    /// The companion's face and name, over what it says.
    func speakerHead(_ line: ChatLine) -> some View {
        let speaker = line.speaker.flatMap { id in team.bots.first { $0.id == id } } ?? (isRoom ? nil : bot)
        return HStack(spacing: Ink.Space.s) {
            CompanionAvatar(size: faces ? Self.face : 22, wash: speaker.map { Ink.wash(for: $0) }, bot: speaker)
            Text(speaker?.name ?? line.speakerName ?? bot.name)
                .font(.system(size: Ink.Size.small, weight: .semibold))
                .foregroundStyle(Ink.inkSoft)
        }
        .accessibilityElement(children: .combine)
    }

    /// 「昨天 23:10」 over a line said more than half an hour after the one before it.
    func timeGap(before line: ChatLine) -> String? {
        let rows = displayedRows
        sourcesMemo.sync(rows: rows, defaultBotId: bot.id)
        if let cached = sourcesMemo.timeGaps[line.id] {
            return cached.isEmpty ? nil : cached
        }
        guard let at = line.at,
              let index = sourcesMemo.indexById[line.id], index > 0,
              let before = rows[..<index].last(where: { $0.at != nil })?.at,
              at - before > 30 * 60 * 1000 else {
            sourcesMemo.timeGaps[line.id] = ""
            return nil
        }
        let date = Date(timeIntervalSince1970: at / 1000)
        let calendar = Calendar.current
        let clock = date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        let formatted: String
        if calendar.isDateInToday(date) {
            formatted = clock
        } else if calendar.isDateInYesterday(date) {
            formatted = "昨天 " + clock
        } else if calendar.isDate(date, equalTo: Date(), toGranularity: .year) {
            formatted = date.formatted(.dateTime.month(.defaultDigits).day()) + " " + clock
        } else {
            formatted = date.formatted(.dateTime.year().month(.defaultDigits).day()) + " " + clock
        }
        sourcesMemo.timeGaps[line.id] = formatted
        return formatted
    }

    /// Where a compression happened: a quiet divider. Above it everything is still here; tap to read the 前情提要.
    func foldLine(_ line: ChatLine) -> some View {
        Button {
            Haptics.light()
            leafing = true
        } label: {
            HStack(spacing: Ink.Space.s) {
                Rectangle().fill(Ink.rule).frame(height: 1)
                Label(line.text, systemImage: "text.append")
                    .font(Ink.footnote)
                    .foregroundStyle(Ink.inkFaint)
                    .lineLimit(1)
                    .fixedSize()
                Rectangle().fill(Ink.rule).frame(height: 1)
            }
            .padding(.vertical, Ink.Space.s)
            .contentShape(Rectangle())
        }
        .buttonStyle(TapStyle())
        .accessibilityLabel(line.text + "，点开看前情提要")
    }

    /// A failure, said plainly, with the one thing to do about it. Only the latest one keeps its button.
    func trouble(_ line: ChatLine, next: Explain.Next) -> some View {
        let parts = line.text.split(separator: "\n", maxSplits: 1).map(String.init)
        let latest = chat.lines.last(where: { $0.kind == .note })?.id == line.id && chat.lines.last?.id == line.id
        let advice = Explain.Advice(title: parts.first ?? line.text, detail: parts.count > 1 ? parts[1] : "", next: next)
        return VStack(alignment: .leading, spacing: Ink.Space.s) {
            // A pause is not a failure: said in ink, not in red.
            Label(advice.displayTitle, systemImage: next == .resume ? "pause.circle" : "exclamationmark.triangle")
                .font(.system(size: Ink.Size.sub, weight: .semibold))
                .foregroundStyle(next == .resume ? Ink.ink : Ink.stop)
            if !advice.detail.isEmpty {
                Text(advice.detail).font(Ink.secondary).foregroundStyle(Ink.inkSoft)
            }
            if latest, let button = advice.button {
                Button {
                    Haptics.light()
                    act(next)
                } label: {
                    Text(button)
                        .font(.system(size: Ink.Size.sub, weight: .semibold))
                        .foregroundStyle(Ink.accent)
                        .padding(.horizontal, Ink.Space.l)
                        .frame(height: 34)
                        .background(Ink.accentWash, in: .capsule)
                }
                .buttonStyle(PressStyle(haptic: false))
                .padding(.top, Ink.Space.xs)
            }
        }
        .padding(Ink.Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(next == .resume ? Ink.paperRaised.opacity(0.7) : Ink.stop.opacity(0.07), in: .rect(cornerRadius: Ink.Radius.card, style: .continuous))
    }

    struct UndoAsk: Identifiable {
        let id = UUID()
        /// Nil: a retry of the last answer. Otherwise the edited message.
        var entry: String?
        var text: String?
        var photos: [Data] = []
        var files: [String]
    }

    /// 重来一次, or 改了重发: when that turn changed files, first ask whether they go back too.
    @discardableResult
    func redo(from entry: String? = nil, text: String? = nil, photos: [Data] = []) -> Bool {
        let followRef = followState
        return Self.performRedo(
            chat: chat,
            team: team,
            following: Binding(get: { followRef.following }, set: { followRef.following = $0 }),
            undoAsk: $undoAsk,
            from: entry,
            text: text,
            photos: photos
        )
    }

    @discardableResult
    static func performRedo(
        chat: ChatModel,
        team: TeamModel,
        following: Binding<Bool>,
        undoAsk: Binding<UndoAsk?>,
        from entry: String? = nil,
        text: String? = nil,
        photos: [Data] = []
    ) -> Bool {
        let sendingBlocked = team.phase != .demo && !team.canAcceptInput(for: chat.key)
        guard !sendingBlocked else { return false }
        following.wrappedValue = true
        let changed = team.changedFiles(chat.key, from: entry)
        guard !changed.isEmpty else {
            if let entry, let text { return chat.resend(entry, text: text, photos: photos) }
            chat.retry()
            return true
        }
        undoAsk.wrappedValue = UndoAsk(
            entry: entry,
            text: text,
            photos: photos,
            files: changed.map { WorkPlace(code: $0.place).title + "：" + $0.path }
        )
        // A pending confirmation must leave the editor and its attachments intact.
        return entry == nil
    }

    func finishRedo(_ ask: UndoAsk, restoring: Bool) {
        following = true
        if let entry = ask.entry, let text = ask.text {
            if chat.resend(entry, text: text, photos: ask.photos, restoring: restoring) {
                editing = nil
                clearComposer()
            }
        } else {
            chat.retry(restoring: restoring)
        }
    }

    func act(_ next: Explain.Next) {
        let followRef = followState
        Self.performAct(
            next,
            chat: chat,
            team: team,
            notice: notice,
            following: Binding(get: { followRef.following }, set: { followRef.following = $0 }),
            undoAsk: $undoAsk,
            tuningOpen: $tuningOpen,
            careOpen: $careOpen
        )
    }

    static func performAct(
        _ next: Explain.Next,
        chat: ChatModel,
        team: TeamModel,
        notice: ChatComposerNotice,
        following: Binding<Bool>,
        undoAsk: Binding<UndoAsk?>,
        tuningOpen: Binding<Bool>,
        careOpen: Binding<Bool>
    ) {
        switch next {
        case .retry:
            _ = performRedo(chat: chat, team: team, following: following, undoAsk: undoAsk)
        case .resume:
            following.wrappedValue = true
            team.resume(chat.key)
        case .tuning:
            tuningOpen.wrappedValue = true
        case .care:
            careOpen.wrappedValue = true
        case .compress:
            postComposerNotice(L.t("loading.compactingContext"), to: notice)
            Task {
                do {
                    let folded = try await team.compress(chat.key)
                    postComposerNotice("压好了：较早的 \(folded) 条写成了提要。再发一次试试。", to: notice)
                } catch {
                    postComposerNotice(error.localizedDescription, to: notice)
                }
            }
        }
    }

    /// A first line 「回望：…」 taken off the reply, and the rest.
    nonisolated static func lookback(_ text: String) -> (note: String?, rest: String) {
        ProseTextTransforms.lookback(text)
    }

    /// Your bubble's tint: the paper's tone, the colour picked in 外观, or the accent wash while editing.
    func bubbleTint(editing: Bool) -> Color {
        if editing { return Ink.accentWash }
        return Ink.bubble
    }

    /// No more of the companion's words follow before the user speaks again.
    func endsTurn(_ line: ChatLine) -> Bool {
        sourcesMemo.sync(rows: displayedRows, defaultBotId: bot.id)
        if sourcesMemo.indexById[line.id] == nil { return true }
        return sourcesMemo.turnEnds.contains(line.id)
    }

    func fork(at line: ChatLine) {
        Haptics.thud()
        team.fork(chat.key, at: line.id)
    }

    /// The same actions on every reply, by a long press: the footer only sits under the last one.
    @ViewBuilder
    /// What ⋯ under a reply holds. Copying the whole reply is the icon beside it, so it is not here again.
    func replyMenu(_ line: ChatLine) -> some View {
        Button("朗读", systemImage: "speaker.wave.2") { speak(line.text) }
        Button("引用追问", systemImage: "text.quote") { quoting = Noting(id: line.id, text: line.text) }
        Button(L.t("saveNote.title"), systemImage: "square.and.arrow.down.on.square") { savingNote = Noting(id: line.id, text: line.text) }
        Button(Words.t("做成长图"), systemImage: "photo.on.rectangle") { noting = Noting(id: line.id, text: line.text) }
        ShareLink(item: line.text) { Label("分享", systemImage: "square.and.arrow.up") }
        if !isRoom {
            Button(Words.t("从这里另起一叶"), systemImage: "arrow.triangle.branch") { fork(at: line) }
        }
        Button(L.t("chat.multiSelect"), systemImage: "checklist") { startMultiSelect(initialID: line.id) }
        Button(L.t("actions.delete"), systemImage: "trash", role: .destructive) { performDeleteMessages(ids: [line.id]) }
    }

    func footer(_ line: ChatLine, newest: Bool = true) -> some View {
        HStack(spacing: Ink.Space.xs) {
            HStack(spacing: Ink.Space.xs) {
                icon("doc.on.doc", "复制") {
                    ClipboardFeedback.copy(line.text)
                }
                if newest {
                    icon("arrow.clockwise", "重来一次") {
                        Haptics.light()
                        redo()
                    }
                }
                // The rest waits behind ⋯, so the row stays short like other apps'.
                Menu {
                    replyMenu(line)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: Ink.Size.small, weight: .medium))
                        .foregroundStyle(Ink.inkFaint)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("更多")
            }
            .overlay {
                if newest {
                    Color.clear
                        .allowsHitTesting(false)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
                            petPerch.replyActionsOwner = line.id
                            petPerch.replyActions = rect
                        }
                        .onChange(of: following, initial: true) { _, resting in petPerch.avoidsReplies = resting }
                        .onDisappear {
                            if petPerch.replyActionsOwner == line.id {
                                petPerch.replyActionsOwner = nil
                                petPerch.replyActions = .null
                            }
                        }
                }
            }
            Spacer(minLength: Ink.Space.s)
            if newest, Pref.stats {
                Text(Self.numbers(line))
                    .font(.system(size: Ink.Size.micro).monospacedDigit())
                    .foregroundStyle(Ink.inkFaint.opacity(0.85))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .layoutPriority(1)
            }
        }
        .padding(.leading, -5)
    }

    /// 「2分31秒 · 6.4k tokens」: how long the turn took and how much was written, short enough for one line.
    static func numbers(_ line: ChatLine) -> String {
        var parts: [String] = []
        if let seconds = line.seconds { parts.append(Clock.said(seconds)) }
        if let tokens = line.tokens {
            parts.append(tokens >= 1000 ? String(format: "%.1fk tokens", Double(tokens) / 1000) : "\(tokens) tokens")
        } else {
            let count = line.text.count
            parts.append(count >= 1000 ? String(format: "%.1f千字", Double(count) / 1000) : "\(count)字")
        }
        return parts.joined(separator: " · ")
    }

    func icon(_ name: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: Ink.Size.small, weight: .regular))
                .foregroundStyle(Ink.inkFaint)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(label)
    }

    func speak(_ text: String) {
        Self.performSpeak(text, dictationSlot: dictationSlot, speakingText: $speakingText)
    }

    static func performSpeak(
        _ text: String,
        dictationSlot: ChatDictationSlot?,
        speakingText: Binding<String?>
    ) {
        SpeechPlayer.shared.toggleSpeak(text, dictationSlot: dictationSlot) { activeText in
            speakingText.wrappedValue = activeText
        }
    }
}
