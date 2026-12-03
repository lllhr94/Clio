import AgentKit
import Craft
import Observation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Shared live draft storage between `ChatPage` and `CasualChatView` so asynchronous file-import handoffs
/// always read current text and clear it synchronously before switching tracks (never restoring stale drafts).
@Observable
final class ChatCasualDraftBox {
    var text: String = ""
    var didHandoffToFormal: Bool = false
    @ObservationIgnored var onDrainPendingBurst: (() -> [String])?
}

enum ChatTrackMode: String, CaseIterable, Hashable {
    case formal
    case casual

    var titleKey: String {
        switch self {
        case .formal: return "casual.trackFormal"
        case .casual: return "casual.trackCasual"
        }
    }
}

@MainActor
enum CasualTrackDoor {
    static var pendingBotID: String?
}

extension Notification.Name {
    static let clioOpenCasualTrack = Notification.Name("clio.openCasualTrack")
}

/// Long-lived main-actor registry keeping each companion's `CasualTrackController` alive across
/// track switches (Formal <-> Casual) and companion navigation so in-flight streaming and recovery
/// dispatches never detach from UI or get cancelled by SwiftUI view dismissal.
@MainActor
final class CasualTrackRegistry {
    static let shared = CasualTrackRegistry()
    private var controllers: [String: CasualTrackController] = [:]

    func controller(for botID: String) -> CasualTrackController {
        if let existing = controllers[botID] { return existing }
        let created = CasualTrackController(botID: botID)
        controllers[botID] = created
        return created
    }
}

/// Dedicated lightweight Casual Track view (`Team/casual/<botID>.jsonl`) with 2.5s burst merging,
/// zero automatic memory/experience writes, custom user-imported stickers (0 presets, max 1/turn),
/// quiet draft restoration on track switch, and inline handoff confirmation into formal chat.
struct CasualChatView<TopBar: View>: View {
    @ObservedObject var team: TeamModel
    let bot: BotInfo
    let draftBox: ChatCasualDraftBox
    let onSwitchToFormal: () -> Void
    let onHandoffToFormal: (String) -> Void
    var onHandoffPhotoToFormal: ((Data, String) -> Void)? = nil
    var onRequestImportFiles: (() -> Void)? = nil
    @ViewBuilder let topBar: () -> TopBar

    @ObservedObject private var controller: CasualTrackController
    @StateObject private var stickers = StickerPackStore.shared
    @AppStorage("look.thinking") private var showThinking = true
    private var draftInput: String {
        get { draftBox.text }
        nonmutating set { draftBox.text = newValue }
    }
    @State private var composerFocused = false
    @State private var showingStickers = false
    @State private var pickingCasualPhoto = false
    @State private var casualPhotoPick: PhotosPickerItem?
    @State private var reviewCandidateText: String?
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var isNearBottom = true
    @State private var pendingUserAutoScroll = false
    @State private var lastStreamScrollAt: TimeInterval = 0
    @Environment(\.colorScheme) private var colorScheme

    init(
        team: TeamModel,
        bot: BotInfo,
        draftBox: ChatCasualDraftBox = ChatCasualDraftBox(),
        onSwitchToFormal: @escaping () -> Void,
        onHandoffToFormal: @escaping (String) -> Void,
        onHandoffPhotoToFormal: ((Data, String) -> Void)? = nil,
        onRequestImportFiles: (() -> Void)? = nil,
        @ViewBuilder topBar: @escaping () -> TopBar
    ) {
        self.team = team
        self.bot = bot
        self.draftBox = draftBox
        self.onSwitchToFormal = onSwitchToFormal
        self.onHandoffToFormal = onHandoffToFormal
        self.onHandoffPhotoToFormal = onHandoffPhotoToFormal
        self.onRequestImportFiles = onRequestImportFiles
        self.topBar = topBar
        _controller = ObservedObject(wrappedValue: CasualTrackRegistry.shared.controller(for: bot.id))
    }

    init(
        team: TeamModel,
        bot: BotInfo,
        draftBox: ChatCasualDraftBox = ChatCasualDraftBox(),
        onSwitchToFormal: @escaping () -> Void,
        onHandoffToFormal: @escaping (String) -> Void,
        onHandoffPhotoToFormal: ((Data, String) -> Void)? = nil,
        onRequestImportFiles: (() -> Void)? = nil
    ) where TopBar == EmptyView {
        self.init(
            team: team,
            bot: bot,
            draftBox: draftBox,
            onSwitchToFormal: onSwitchToFormal,
            onHandoffToFormal: onHandoffToFormal,
            onHandoffPhotoToFormal: onHandoffPhotoToFormal,
            onRequestImportFiles: onRequestImportFiles,
            topBar: { EmptyView() }
        )
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Ink.Space.m) {
                    if controller.entries.isEmpty && controller.pendingBurstSegments.isEmpty {
                        Text(L.format("casual.emptyHint", bot.name))
                            .font(Ink.secondary)
                            .foregroundStyle(Ink.inkSoft)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(Ink.Space.l)
                            .paperCard()
                    } else {
                        ForEach(controller.entries) { entry in
                            bubbleRow(entry)
                                .id(entry.id)
                        }
                    }
                    if let pendingHandoffSummary = controller.suggestedHandoffSummary {
                        HandoffConfirmCard(
                            summary: pendingHandoffSummary,
                            botName: bot.name,
                            onConfirm: {
                                let text = pendingHandoffSummary
                                controller.suggestedHandoffSummary = nil
                                let drained = controller.drainPendingBurstForHandoff()
                                let combined = ([text] + drained)
                                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                                    .filter { !$0.isEmpty }
                                    .joined(separator: "\n")
                                draftBox.didHandoffToFormal = true
                                draftInput = ""
                                onHandoffToFormal(combined)
                            },
                            onDismiss: { controller.suggestedHandoffSummary = nil }
                        )
                    }
                    casualLiveSlot
                    if !controller.pendingBurstSegments.isEmpty {
                        pendingBurstPreview
                    }
                    if controller.burstCommitFailed {
                        HStack(spacing: Ink.Space.s) {
                            Text(controller.sendNotice ?? L.t("casual.sendWriteFailed"))
                                .font(Ink.footnote)
                                .foregroundStyle(Ink.warn)
                            Spacer(minLength: 0)
                            Button(L.t("actions.retry")) {
                                pendingUserAutoScroll = true
                                Task {
                                    await controller.retryBufferedBurst(team: team, bot: bot) { suggested in
                                        controller.suggestedHandoffSummary = suggested
                                    }
                                }
                            }
                            .font(.system(size: Ink.Size.micro, weight: .semibold))
                            .foregroundStyle(Ink.accent)
                            .padding(.horizontal, Ink.Space.s)
                            .padding(.vertical, Ink.Space.xs)
                            .background(Ink.accentWash, in: Capsule(style: .continuous))
                            .buttonStyle(PressStyle(haptic: false, grow: 6))
                        }
                    } else if controller.reconcileBatches.isEmpty, let notice = controller.sendNotice {
                        Text(notice)
                            .font(Ink.footnote)
                            .foregroundStyle(Ink.warn)
                    }
                    if !controller.reconcileBatches.isEmpty {
                        reconcileBanner
                    }
                    Color.clear.frame(height: 1).id("casual-bottom")
                }
                .padding(.horizontal, Ink.Space.page)
                .padding(.vertical, Ink.Space.l)
            }
            .scrollIndicators(.hidden)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .scrollDismissesKeyboard(.interactively)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .scrollEdgeEffectHidden(Theme.shared.reduceVisualEffects, for: .top)
            .scrollEdgeEffectHidden(true, for: .bottom)
            .onScrollGeometryChange(for: Bool.self) { geo in
                let maxY = max(-geo.contentInsets.top, geo.contentSize.height + geo.contentInsets.bottom - geo.containerSize.height)
                return (maxY - geo.contentOffset.y) < 80
            } action: { _, nearBottom in
                if isNearBottom != nearBottom {
                    isNearBottom = nearBottom
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !isNearBottom && !controller.entries.isEmpty {
                    Button {
                        Haptics.light()
                        isNearBottom = true
                        withAnimation(Ink.Motion.settle) {
                            proxy.scrollTo("casual-bottom", anchor: .bottom)
                        }
                    } label: {
                        Image(systemName: "arrow.down")
                            .font(.system(size: ChatBarMetrics.subTitleFontSize, weight: .semibold))
                            .foregroundStyle(Ink.ink)
                            .frame(width: ChatBarMetrics.jumpSize, height: ChatBarMetrics.jumpSize)
                            .frostedChatChrome(in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(PressStyle(haptic: false, grow: max(0, (44 - ChatBarMetrics.jumpSize) / 2)))
                    .accessibilityLabel(L.t("chat.latest"))
                    .padding(.trailing, Ink.Space.page)
                    .padding(.bottom, Ink.Space.s)
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }
            }
            .safeAreaBar(edge: .top, spacing: 0) {
                topBar()
                    .background(alignment: .top) {
                        LinearGradient(
                            stops: [
                                .init(color: Ink.paper.opacity(0.98), location: 0),
                                .init(color: Ink.paper.opacity(0.92), location: 0.50),
                                .init(color: Ink.paper.opacity(0.66), location: 0.78),
                                .init(color: Ink.paper.opacity(0), location: 1.0),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .padding(.bottom, -14)
                        .ignoresSafeArea(edges: .top)
                        .allowsHitTesting(false)
                    }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                composerBar
            }
            .onChange(of: controller.entries.last?.id) { _, lastID in
                guard lastID != nil else { return }
                let shouldFollow = isNearBottom || pendingUserAutoScroll
                pendingUserAutoScroll = false
                if shouldFollow {
                    withAnimation(Ink.Motion.settle) { proxy.scrollTo("casual-bottom", anchor: .bottom) }
                }
            }
            .onChange(of: controller.pendingBurstSegments.count) { oldCount, newCount in
                if newCount > oldCount && (isNearBottom || pendingUserAutoScroll) {
                    pendingUserAutoScroll = false
                    withAnimation(Ink.Motion.settle) { proxy.scrollTo("casual-bottom", anchor: .bottom) }
                }
            }
            .onChange(of: controller.liveStatus) { _, status in
                guard status != .none else { return }
                let shouldFollow = isNearBottom || pendingUserAutoScroll
                pendingUserAutoScroll = false
                guard shouldFollow else { return }
                if case .streaming = status {
                    // Pin without stacking 20Hz spring animations while tokens arrive so user upward drags win immediately.
                    let now = ProcessInfo.processInfo.systemUptime
                    if now - lastStreamScrollAt >= 0.14 {
                        lastStreamScrollAt = now
                        proxy.scrollTo("casual-bottom", anchor: .bottom)
                    }
                } else {
                    withAnimation(Ink.Motion.quick) { proxy.scrollTo("casual-bottom", anchor: .bottom) }
                }
            }
            .onChange(of: controller.sendNotice) { _, notice in
                if notice != nil, isNearBottom { proxy.scrollTo("casual-bottom", anchor: .bottom) }
            }
        }
        .background(Ink.paper.ignoresSafeArea())
        .onAppear {
            draftBox.didHandoffToFormal = false
            let activeController = controller
            draftBox.onDrainPendingBurst = { [weak activeController] in
                activeController?.drainPendingBurstForHandoff() ?? []
            }
            if let restored = controller.restoreQuietDraftIfNeeded(), draftInput.isEmpty {
                draftInput = restored
            }
            #if DEBUG
            if let shot = Shots.name, shot.hasPrefix("chat-casual-") {
                controller.stageCasualShot(shot)
            }
            #endif
            controller.startRecoveredInitialBatchesIfNeeded(team: team, bot: bot)
        }
        .onDisappear {
            draftBox.onDrainPendingBurst = nil
            if draftBox.didHandoffToFormal {
                draftBox.didHandoffToFormal = false
                controller.discardDraftForHandoff()
            } else {
                // Leaving Casual Track cancels the 2.5s timer and retains uncommitted text quietly in Canonical draft.
                controller.cancelForTrackSwitch(extraUnsentInput: draftInput)
            }
        }
        .sheet(isPresented: $showingStickers) {
            stickerPickerSheet
                .detentPaperBackdrop(initial: .medium, detents: [.medium, .large])
        }
        .alert(
            L.t("casual.promoteMemoryTitle"),
            isPresented: Binding(
                get: { reviewCandidateText != nil },
                set: { if !$0 { reviewCandidateText = nil } }
            )
        ) {
            TextField(
                L.t("casual.promoteMemoryPlaceholder"),
                text: Binding(
                    get: { reviewCandidateText ?? "" },
                    set: { reviewCandidateText = $0 }
                )
            )
            Button(L.t("actions.cancel"), role: .cancel) { reviewCandidateText = nil }
            Button(L.t("casual.promoteMemoryConfirm")) {
                let text = (reviewCandidateText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                reviewCandidateText = nil
                guard !text.isEmpty,
                      CasualTrackPolicy.allowsExplicitUserPromotionToMemoryCandidate(userInitiated: true) else { return }
                _ = team.importMemoryCandidates([(text: text, layer: .surface, kind: "note", topic: "casual")])
            }
        } message: {
            Text(L.t("casual.promoteMemoryMessage"))
        }
        .task(id: selectedPhotoItem) {
            guard let picked = selectedPhotoItem else { return }
            defer { selectedPhotoItem = nil }
            guard let data = try? await picked.loadTransferable(type: Data.self) else { return }
            let pack = stickers.packs.first ?? stickers.createPack(name: L.t("casual.defaultStickerPack"))
            _ = stickers.importSticker(imageData: data, label: "", into: pack.id)
        }
    }

    @ViewBuilder
    private var casualLiveSlot: some View {
        switch controller.liveStatus {
        case .none:
            EmptyView()
        case .streaming(let segments):
            VStack(alignment: .leading, spacing: Ink.Space.s) {
                ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                    HStack {
                        Text(segment)
                            .font(Ink.reading)
                            .foregroundStyle(Ink.ink)
                            .padding(.horizontal, Ink.Space.m)
                            .padding(.vertical, Ink.Space.s)
                            .background(
                                Ink.paperRaised,
                                in: .rect(cornerRadius: Ink.Radius.small, style: .continuous)
                            )
                        Spacer(minLength: Ink.Space.xxl)
                    }
                }
            }
        case .thinking(let owner, let text):
            if showThinking {
                ThinkingBox(text: text, live: true, owner: owner)
                    .id("casual-thinking-\(owner)")
                    .transition(.opacity)
            } else {
                ChatWorkFeedbackView(
                    phase: .thinking,
                    reduced: false,
                    owner: owner,
                    horizontalPadding: 0
                )
                .id("casual-orb-\(owner)")
                .transition(.opacity)
            }
        case .feedback(let feedback):
            ChatWorkFeedbackView(
                phase: feedback.phase,
                reduced: false,
                owner: feedback.owner,
                horizontalPadding: 0
            )
            .id("casual-orb-\(feedback.owner)")
            .transition(.opacity)
        }
    }

    private var pendingBurstPreview: some View {
        HStack {
            Spacer(minLength: Ink.Space.xxl)
            VStack(alignment: .trailing, spacing: Ink.Space.xs) {
                Text(controller.pendingBurstSegments.joined(separator: "\n"))
                    .font(Ink.reading)
                    .foregroundStyle(Ink.inkSoft)
                    .padding(.horizontal, Ink.Space.m)
                    .padding(.vertical, Ink.Space.s)
                    .background(
                        Ink.bubble.opacity(0.65),
                        in: .rect(cornerRadius: Ink.Radius.small, style: .continuous)
                    )
                Text(L.t(controller.burstCommitFailed ? "casual.burstHeld" : "casual.mergingHint"))
                    .font(.system(size: Ink.Size.micro))
                    .foregroundStyle(Ink.inkFaint)
            }
        }
    }

    private var reconcileBanner: some View {
        VStack(alignment: .leading, spacing: Ink.Space.s) {
            Text(L.t("casual.reconcileTitle"))
                .font(Ink.label)
                .foregroundStyle(Ink.warn)
            if let reason = controller.sendNotice, !reason.isEmpty {
                Text(reason)
                    .font(Ink.footnote)
                    .foregroundStyle(Ink.inkSoft)
            }
            ForEach(controller.reconcileBatches) { batch in
                HStack(spacing: Ink.Space.s) {
                    Text(batch.combinedText)
                        .font(Ink.footnote)
                        .foregroundStyle(Ink.inkSoft)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                    Button(L.t("casual.reconcileResend")) {
                        Haptics.light()
                        pendingUserAutoScroll = true
                        controller.explicitlyResendReconciledBatch(batch, team: team, bot: bot) { suggested in
                            controller.suggestedHandoffSummary = suggested
                        }
                    }
                    .font(.system(size: Ink.Size.micro, weight: .semibold))
                    .foregroundStyle(Ink.accent)
                    .padding(.horizontal, Ink.Space.s)
                    .padding(.vertical, Ink.Space.xs)
                    .background(Ink.accentWash, in: Capsule(style: .continuous))
                    .buttonStyle(PressStyle(haptic: false, grow: 8))
                    Button(L.t("casual.reconcileDiscard"), role: .destructive) {
                        Haptics.light()
                        controller.discardReconciledBatch(batch)
                    }
                    .font(.system(size: Ink.Size.micro, weight: .medium))
                    .foregroundStyle(Ink.stop)
                    .padding(.horizontal, Ink.Space.s)
                    .padding(.vertical, Ink.Space.xs)
                    .background(Ink.stopWash.opacity(0.65), in: Capsule(style: .continuous))
                    .buttonStyle(PressStyle(haptic: false, grow: 8))
                }
            }
        }
        .padding(Ink.Space.m)
        .paperCard()
    }

    private func bubbleRow(_ entry: CasualEntry) -> some View {
        let isUser = entry.role == .user
        return HStack {
            if isUser { Spacer(minLength: Ink.Space.xxl) }
            VStack(alignment: isUser ? .trailing : .leading, spacing: Ink.Space.xs) {
                if let stickerID = entry.stickerID, let uiImage = stickers.image(for: stickerID) {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 132, maxHeight: 132)
                        .clipShape(.rect(cornerRadius: Ink.Radius.small, style: .continuous))
                }
                if !entry.text.isEmpty {
                    Text(entry.text)
                        .font(Ink.reading)
                        .foregroundStyle(Ink.ink)
                        .textSelection(.enabled)
                        .padding(.horizontal, Ink.Space.m)
                        .padding(.vertical, Ink.Space.s)
                        .background(
                            isUser ? Ink.bubble : Ink.paperRaised,
                            in: .rect(cornerRadius: Ink.Radius.small, style: .continuous)
                        )
                }
            }
            .contextMenu {
                if !entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button(L.t("actions.copy"), systemImage: "doc.on.doc") {
                        ClipboardFeedback.copy(entry.text)
                    }
                    Button(L.t("casual.promoteMemoryCandidate"), systemImage: "bookmark") {
                        reviewCandidateText = entry.text
                    }
                    Button(L.t("casual.handoffAction"), systemImage: "arrow.uturn.forward") {
                        controller.suggestedHandoffSummary = entry.text
                    }
                }
                Button(L.t("actions.delete"), systemImage: "trash", role: .destructive) {
                    controller.permanentlyDelete(entryID: entry.id)
                }
            }
            if !isUser { Spacer(minLength: Ink.Space.xxl) }
        }
    }

    private var composerBar: some View {
        let traits = UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light)
        let inkColor = UIColor(Ink.ink).resolvedColor(with: traits)
        let softColor = UIColor(Ink.inkSoft).resolvedColor(with: traits)
        let accentColor = UIColor(Ink.accent).resolvedColor(with: traits)
        let controlSize = ChatBarMetrics.controlHeight
        let canSend = !draftInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let canStop = !canSend && controller.pendingReplies > 0
        return HStack(alignment: .bottom, spacing: Ink.Space.s) {
            Menu {
                Button(L.t("casual.addPhoto"), systemImage: "photo") {
                    pickingCasualPhoto = true
                }
                Button(L.t("casual.addFile"), systemImage: "doc") {
                    composerFocused = false
                    onRequestImportFiles?()
                }
                Button(L.t("casual.stickersTitle"), systemImage: "face.smiling") {
                    showingStickers = true
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: ChatBarMetrics.iconFontSize, weight: .medium))
                    .foregroundStyle(Ink.inkSoft)
                    .frame(width: controlSize, height: controlSize)
                    .contentShape(Circle())
            }
            .buttonStyle(PressStyle(haptic: false, grow: max(0, (44 - controlSize) / 2)))
            .accessibilityLabel(L.t("chat.attachment"))
            .photosPicker(isPresented: $pickingCasualPhoto, selection: $casualPhotoPick, matching: .images)
            .task(id: casualPhotoPick) {
                guard let item = casualPhotoPick else { return }
                defer { casualPhotoPick = nil }
                if let data = try? await item.loadTransferable(type: Data.self) {
                    handoffCasualImageData(data)
                }
            }

            ChatComposerTextView(
                text: Binding(get: { draftBox.text }, set: { draftBox.text = $0 }),
                placeholder: L.format("casual.inputPlaceholder", bot.name),
                font: UIFont.systemFont(ofSize: ChatBarMetrics.iconFontSize),
                textColor: inkColor,
                placeholderColor: softColor,
                tintColor: accentColor,
                minHeight: controlSize,
                maxLines: 4,
                isFocused: $composerFocused,
                accessibilityLabelText: L.format("casual.inputPlaceholder", bot.name),
                onPasteImage: { data in
                    handoffCasualImageData(data)
                }
            )
            .frame(maxWidth: .infinity, minHeight: controlSize, alignment: .leading)

            Button {
                if canStop {
                    Haptics.lock()
                    controller.stopActiveReply()
                    return
                }
                let text = draftInput.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return }
                pendingUserAutoScroll = true
                let accepted = controller.enqueueBurstMessage(text, team: team, bot: bot) { suggested in
                    controller.suggestedHandoffSummary = suggested
                }
                if accepted {
                    draftInput = ""
                    Haptics.light()
                } else {
                    pendingUserAutoScroll = false
                }
            } label: {
                Image(systemName: canStop ? "stop.fill" : "arrow.up")
                    .font(.system(size: ChatBarMetrics.titleFontSize, weight: .bold))
                    .foregroundStyle((canSend || canStop) ? Ink.paper : Ink.inkFaint)
                    .frame(width: controlSize, height: controlSize)
                    .background(canStop ? Ink.ink : (canSend ? Ink.accent : Ink.mine), in: .circle)
                    .contentShape(Circle())
            }
            .buttonStyle(PressStyle(haptic: false, grow: max(0, (44 - controlSize) / 2)))
            .accessibilityLabel(canStop ? L.t("chat.stopGenerating") : L.t("actions.send"))
            .disabled(!canSend && !canStop)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 8 * ChatBarMetrics.scale)
        .padding(.vertical, 7 * ChatBarMetrics.scale)
        .frostedChatChrome(in: RoundedRectangle(cornerRadius: max(26 * ChatBarMetrics.scale, Ink.Radius.card), style: .continuous))
        .padding(.horizontal, Ink.Space.page)
        .padding(.bottom, 8 * UIScale.factor)
        .background {
            FrostedEdgeMist(edge: .bottom)
                .padding(.top, -20)
                .ignoresSafeArea(edges: .bottom)
                .allowsHitTesting(false)
        }
    }

    private func handoffCasualImageData(_ data: Data) {
        let drained = controller.drainPendingBurstForHandoff()
        let currentDraft = draftInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let combinedDraft = (drained + (currentDraft.isEmpty ? [] : [currentDraft]))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        Task {
            let shrunkData: Data? = await Task.detached(priority: .userInitiated) {
                Picture.shrink(data, longest: 1568)?.data
            }.value
            guard let shrunkData else {
                ToastCenter.shared.show(L.t("casual.sendWriteFailed"), symbol: "exclamationmark.triangle", tint: Ink.warn)
                return
            }
            draftBox.didHandoffToFormal = true
            draftInput = ""
            if let onHandoffPhotoToFormal {
                ToastCenter.shared.show("已带图片转入\(L.t("casual.trackFormal"))", symbol: "photo", tint: Ink.accent)
                onHandoffPhotoToFormal(shrunkData, combinedDraft)
                return
            }
            let savedPath: String? = await Task.detached(priority: .userInitiated) {
                let inbox = Workspace.root.appendingPathComponent("收件", isDirectory: true)
                try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
                let stamp = InboxImport.localDayStamp()
                let file = inbox.appendingPathComponent("图片-\(stamp)-\(UUID().uuidString.prefix(6)).jpg")
                guard Workspace.isInsideRealRoot(file, root: inbox) else { return nil }
                try? shrunkData.write(to: file, options: .atomic)
                return Workspace.relative(file)
            }.value
            guard let savedPath else {
                ToastCenter.shared.show(L.t("casual.sendWriteFailed"), symbol: "exclamationmark.triangle", tint: Ink.warn)
                return
            }
            let note = "![照片](\(Words.t("书案"))/\(savedPath))"
            let combined = combinedDraft.isEmpty ? "请帮我看看这张图：\n\(note)" : "\(combinedDraft)\n\n\(note)"
            ToastCenter.shared.show("已带图片转入\(L.t("casual.trackFormal"))", symbol: "photo", tint: Ink.accent)
            onHandoffToFormal(combined)
        }
    }

    private var stickerPickerSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Ink.Space.l) {
                    if stickers.packs.allSatisfy({ $0.items.isEmpty }) {
                        Text(L.t("casual.stickersEmpty"))
                            .font(Ink.secondary)
                            .foregroundStyle(Ink.inkSoft)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(Ink.Space.l)
                            .paperCard()
                    } else {
                        ForEach(stickers.packs) { pack in
                            if !pack.items.isEmpty {
                                VStack(alignment: .leading, spacing: Ink.Space.s) {
                                    Text(pack.name).font(Ink.label).foregroundStyle(Ink.inkSoft)
                                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: Ink.Space.s)], spacing: Ink.Space.s) {
                                        ForEach(pack.items) { item in
                                            Button {
                                                if controller.sendSticker(item.id) {
                                                    pendingUserAutoScroll = true
                                                    isNearBottom = true
                                                    showingStickers = false
                                                }
                                            } label: {
                                                if let img = stickers.image(for: item.id) {
                                                    Image(uiImage: img)
                                                        .resizable()
                                                        .scaledToFill()
                                                        .frame(width: 72, height: 72)
                                                        .clipShape(.rect(cornerRadius: Ink.Radius.small, style: .continuous))
                                                }
                                            }
                                            .buttonStyle(.plain)
                                            .disabled(!controller.canSendStickerInCurrentTurn)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                        Label(L.t("casual.importSticker"), systemImage: "photo.badge.plus")
                    }
                    .buttonStyle(WideButtonStyle(filled: false))
                }
                .padding(.horizontal, Ink.Space.page)
                .padding(.vertical, Ink.Space.l)
            }
            .background(Ink.paper.ignoresSafeArea())
            .navigationTitle(L.t("casual.stickersTitle"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L.t("actions.done")) { showingStickers = false }
                }
            }
        }
    }
}

/// Process-wide single-shot cold-start coordinator for Casual Track outbox batches.
/// Ensures `reconcileOnColdStart()` runs strictly ONCE on app launch rather than every time a Casual page opens,
/// so opening companion B's Casual page can NEVER flip companion A's live `.inFlight` batch to `.needsReconcile`.
final class CasualColdStartCoordinator: @unchecked Sendable {
    static let shared = CasualColdStartCoordinator()

    private let lock = NSLock()
    private var hasReconciled = false
    private var pendingInitialByBot: [String: [CasualOutboxBatch]] = [:]

    func reconcileOnceOnLaunch(store: CasualTrackStore = CasualTrackController.sharedStore) {
        let shouldRun = lock.withLock { () -> Bool in
            guard !hasReconciled else { return false }
            hasReconciled = true
            return true
        }
        guard shouldRun else { return }
        let recovery = store.reconcileOnColdStart()
        let grouped = Dictionary(grouping: recovery.batchesReadyForInitialSend, by: \.botID)
        lock.withLock {
            pendingInitialByBot = grouped
        }
    }

    func takeRecoveredInitialBatches(for botID: String) -> [CasualOutboxBatch] {
        lock.withLock {
            pendingInitialByBot.removeValue(forKey: botID) ?? []
        }
    }

    func resetForTesting() {
        lock.withLock {
            hasReconciled = false
            pendingInitialByBot.removeAll()
        }
    }
}

/// Owns the per-`(botID, casualSessionID)` `CasualSendQueue` independently of keyboard/focus callbacks.
@MainActor
final class CasualTrackController: ObservableObject {
    nonisolated static let sharedStore: CasualTrackStore = {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dbURL = appSupport.appendingPathComponent("ClioIndex", isDirectory: true).appendingPathComponent("clio-casual.db")
        return CasualTrackStore(canonicalTeamDirectory: Disk.root, projectionDatabaseURL: dbURL, isWriteFrozen: { Disk.frozen })
    }()

    enum LiveStatus: Equatable {
        case none
        case streaming([String])
        case thinking(owner: String, text: String)
        case feedback(ChatWorkFeedback)
    }

    let botID: String
    let store: CasualTrackStore
    let queue: CasualSendQueue
    private let coldStartCoordinator: CasualColdStartCoordinator?
    @Published private(set) var entries: [CasualEntry] = []
    @Published private(set) var pendingBurstSegments: [String] = []
    @Published private(set) var pendingReplies = 0
    @Published private(set) var activeFeedback: ChatWorkFeedback?
    @Published private(set) var streamingText = ""
    @Published private(set) var streamingReasoning = ""
    @Published private(set) var sendNotice: String?
    @Published private(set) var burstCommitFailed = false
    @Published private(set) var reconcileBatches: [CasualOutboxBatch] = []
    @Published private(set) var stickersUsedInCurrentTurn = 0
    @Published var suggestedHandoffSummary: String?
    private var recoveredInitialBatches: [CasualOutboxBatch] = []
    private var activeBatchID: String?
    private var waitWatchTask: Task<Void, Never>?
    private var recoveryTask: Task<Void, Never>?
    private var activeDispatchTask: Task<Void, Never>?
    private struct QueuedDispatch {
        let batch: CasualOutboxBatch
        let team: TeamModel
        let bot: BotInfo
        let onSuggestHandoff: @MainActor (String) -> Void
    }
    private var queuedDispatches: [QueuedDispatch] = []
    private var userCancelledActive = false

    var liveStatus: LiveStatus {
        let segments = streamingText
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !segments.isEmpty {
            return .streaming(segments)
        }
        let reasoning = streamingReasoning.trimmingCharacters(in: .whitespacesAndNewlines)
        if !reasoning.isEmpty && pendingReplies > 0 {
            return .thinking(owner: activeBatchID ?? botID, text: reasoning)
        }
        if let feedback = activeFeedback {
            return .feedback(feedback)
        }
        if pendingReplies > 0 {
            return .feedback(ChatWorkFeedback(owner: activeBatchID ?? botID, phase: .waiting))
        }
        return .none
    }

    #if DEBUG
    func stageCasualShot(_ shot: String) {
        waitWatchTask?.cancel()
        entries = [
            CasualEntry(id: "shot-c-u1", botID: botID, role: .user, text: "刚下班好累啊，晚上吃点啥好"),
            CasualEntry(id: "shot-c-a1", botID: botID, role: .assistant, text: "辛苦啦！天有点凉，来碗热乎乎的番茄牛腩面或者小火锅最解乏。"),
            CasualEntry(id: "shot-c-u2", botID: botID, role: .user, text: "好像不错，帮我随便挑两家附近安静点的小馆子风格"),
        ]
        pendingBurstSegments = []
        sendNotice = nil
        reconcileBatches = []
        activeBatchID = "shot-c-u2"
        pendingReplies = 1
        if shot == "chat-casual-thinking" {
            streamingText = ""
            streamingReasoning = "先想想下班后想放松的氛围：\n最好灯光暖一点、不吵闹、适合一个人慢慢吃热汤面或者日式小锅。\n再给两种不同口味的选择，不给太大压力。"
            activeFeedback = ChatWorkFeedback(owner: "shot-c-u2", phase: .thinking)
        } else if shot == "chat-casual-streaming" {
            streamingReasoning = ""
            activeFeedback = nil
            streamingText = "可以往两个方向挑：\n\n一种是巷子里的暖光小面馆，汤头浓、安静不吵，吃完就能散步回家"
        } else {
            streamingText = ""
            streamingReasoning = ""
            activeFeedback = ChatWorkFeedback(owner: "shot-c-u2", phase: .waiting)
        }
    }
    #endif

    var canSendStickerInCurrentTurn: Bool {
        CasualTrackPolicy.allowsSticker(usedInCurrentTurn: stickersUsedInCurrentTurn, isCasualTrack: true)
    }

    init(
        botID: String,
        store: CasualTrackStore? = nil,
        coordinator: CasualColdStartCoordinator? = nil,
        mergeWindowSeconds: TimeInterval = CasualTrackPolicy.mergeWindowSeconds
    ) {
        self.botID = botID
        let resolvedStore = store ?? Self.sharedStore
        self.store = resolvedStore
        self.coldStartCoordinator = coordinator ?? (resolvedStore === Self.sharedStore ? CasualColdStartCoordinator.shared : nil)
        self.queue = CasualSendQueue(botID: botID, store: resolvedStore, mergeWindowSeconds: mergeWindowSeconds)
        reload()
    }

    func reload() {
        entries = store.entries(for: botID)
        if let coordinator = coldStartCoordinator {
            coordinator.reconcileOnceOnLaunch(store: store)
            let newlyClaimed = coordinator.takeRecoveredInitialBatches(for: botID)
            if !newlyClaimed.isEmpty {
                let existingIDs = Set(recoveredInitialBatches.map(\.batchID))
                recoveredInitialBatches.append(contentsOf: newlyClaimed.filter { !existingIDs.contains($0.batchID) })
            }
        } else {
            let queued = store.outboxBatches(for: botID).filter { $0.state == .queuedBeforeSend }
            let existingIDs = Set(recoveredInitialBatches.map(\.batchID))
            recoveredInitialBatches.append(contentsOf: queued.filter { !existingIDs.contains($0.batchID) })
        }
        reconcileBatches = store.outboxBatches(for: botID).filter { $0.state == .needsReconcile }
    }

    func restoreQuietDraftIfNeeded() -> String? {
        guard let draft = store.loadDraft(botID: botID), !draft.isEmpty else { return nil }
        return draft.combinedText
    }

    func saveComposerDraft(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try? store.saveDraft(CasualDraft(botID: botID, casualSessionID: queue.casualSessionID, segments: [trimmed]))
    }

    /// Cancels any active 2.5s burst countdown and preserves buffered + composer text quietly into the Canonical draft.
    func cancelForTrackSwitch(extraUnsentInput: String = "") {
        let buffered = queue.cancelForTrackSwitch()?.segments ?? []
        pendingBurstSegments = []
        let trimmedExtra = extraUnsentInput.trimmingCharacters(in: .whitespacesAndNewlines)
        var combined = buffered
        if !trimmedExtra.isEmpty && combined.last != trimmedExtra {
            combined.append(trimmedExtra)
        }
        if !combined.isEmpty {
            try? store.saveDraft(CasualDraft(botID: botID, casualSessionID: queue.casualSessionID, segments: combined))
        }
    }

    /// Cancels any active 2.5s burst countdown and returns only in-memory pending burst segments
    /// (never re-reading stale disk drafts). Persisted Canonical draft cleanup is deferred to the caller
    /// after Formal Chat persists the transferred text so a crash mid-handoff never loses text.
    func drainPendingBurstForHandoff() -> [String] {
        let pending = pendingBurstSegments
        _ = queue.cancelForTrackSwitch()
        pendingBurstSegments = []
        return pending
    }

    /// Cancels any active 2.5s burst countdown without re-persisting stale text during a handoff to Formal Chat.
    /// Canonical disk draft cleanup is performed by the caller only after Formal's atomic disk save succeeds.
    func discardDraftForHandoff() {
        _ = queue.cancelForTrackSwitch()
        pendingBurstSegments = []
    }

    func permanentlyDelete(entryID: String) {
        try? store.permanentlyDelete(entryID: entryID, botID: botID)
        entries = store.entries(for: botID)
    }

    @discardableResult
    func sendSticker(_ stickerID: String) -> Bool {
        guard canSendStickerInCurrentTurn else { return false }
        let entry = CasualEntry(botID: botID, role: .user, text: "", stickerID: stickerID)
        guard (try? store.appendEntry(entry)) == true else { return false }
        stickersUsedInCurrentTurn += 1
        entries = store.entries(for: botID)
        return true
    }

    @discardableResult
    func enqueueBurstMessage(
        _ text: String,
        team: TeamModel,
        bot: BotInfo,
        onSuggestHandoff: @escaping @MainActor (String) -> Void
    ) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        do {
            try queue.enqueue(trimmed, onCommitFailure: { [weak self] batch in
                await self?.handleCommitFailure(batch)
            }) { [weak self, weak team] batch in
                guard let self, let team else { return }
                await self.enqueueSerialDispatch(batch, team: team, bot: bot, onSuggestHandoff: onSuggestHandoff)
            }
            sendNotice = nil
            burstCommitFailed = false
            pendingBurstSegments = queue.bufferedSegments
            return true
        } catch {
            sendNotice = L.t("casual.draftWriteFailed")
            return false
        }
    }

    private func handleCommitFailure(_ batch: CasualOutboxBatch?) {
        pendingBurstSegments = queue.bufferedSegments
        if let batch {
            sendFailed(batch, key: "casual.sendWriteFailed")
        } else {
            burstCommitFailed = true
            sendNotice = L.t("casual.sendWriteFailed")
        }
    }

    func retryBufferedBurst(team: TeamModel, bot: BotInfo, onSuggestHandoff: @escaping @MainActor (String) -> Void) async {
        guard burstCommitFailed else { return }
        burstCommitFailed = false
        sendNotice = nil
        await queue.flushNow(onCommitFailure: { [weak self] batch in
            await self?.handleCommitFailure(batch)
        }) { [weak self] batch in
            await self?.enqueueSerialDispatch(batch, team: team, bot: bot, onSuggestHandoff: onSuggestHandoff)
        }
    }

    private func sendFailed(_ batch: CasualOutboxBatch, key: String) {
        sendNotice = L.t(key)
        if let saved = try? store.markOutboxNeedsReconcile(batchID: batch.batchID),
           !reconcileBatches.contains(where: { $0.batchID == saved.batchID }) {
            reconcileBatches.append(saved)
        }
    }

    /// Launches recovered cold-start batches on a controller-owned task so track switches never cancel recovery.
    func startRecoveredInitialBatchesIfNeeded(team: TeamModel, bot: BotInfo) {
        guard !recoveredInitialBatches.isEmpty, recoveryTask == nil else { return }
        recoveryTask = Task { @MainActor [weak self, weak team] in
            defer { self?.recoveryTask = nil }
            guard let self, let team else { return }
            await self.dispatchRecoveredInitialBatches(team: team, bot: bot) { [weak self] suggested in
                self?.suggestedHandoffSummary = suggested
            }
        }
    }

    /// Cold-start recovery for Window #2 (`queued_before_send`): advances each batch via Step 2 (`in_flight`)
    /// BEFORE launching network dispatch, sending at most once without dropping it.
    func dispatchRecoveredInitialBatches(
        team: TeamModel,
        bot: BotInfo,
        onSuggestHandoff: @escaping @MainActor (String) -> Void
    ) async {
        let batches = recoveredInitialBatches
        recoveredInitialBatches = []
        for queued in batches {
            guard let inFlight = try? store.commitStep2MarkInFlight(batchID: queued.batchID) else {
                handleCommitFailure(queued)
                continue
            }
            await enqueueSerialDispatch(inFlight, team: team, bot: bot, onSuggestHandoff: onSuggestHandoff)
        }
    }

    /// Cancels the currently running Casual Track reply (and pauses queued bursts cleanly for user resend).
    func stopActiveReply() {
        guard pendingReplies > 0 || activeDispatchTask != nil else { return }
        userCancelledActive = true
        waitWatchTask?.cancel()
        waitWatchTask = nil
        let remaining = queuedDispatches
        queuedDispatches.removeAll()
        for item in remaining {
            sendFailed(item.batch, key: "casual.requestFailed")
        }
        activeDispatchTask?.cancel()
    }

    private func enqueueSerialDispatch(
        _ batch: CasualOutboxBatch,
        team: TeamModel,
        bot: BotInfo,
        onSuggestHandoff: @escaping @MainActor (String) -> Void
    ) async {
        do { try recordUserBatchEntryIfNeeded(batch) }
        catch { sendFailed(batch, key: "casual.sendWriteFailed"); return }
        queuedDispatches.append(QueuedDispatch(batch: batch, team: team, bot: bot, onSuggestHandoff: onSuggestHandoff))
        if activeDispatchTask == nil {
            let task = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.drainDispatchQueue()
            }
            activeDispatchTask = task
            await task.value
        } else if let active = activeDispatchTask {
            await active.value
        }
    }

    private func drainDispatchQueue() async {
        defer { activeDispatchTask = nil }
        while !queuedDispatches.isEmpty {
            let next = queuedDispatches.removeFirst()
            userCancelledActive = false
            await dispatchBatch(next.batch, team: next.team, bot: next.bot, onSuggestHandoff: next.onSuggestHandoff)
        }
    }

    @discardableResult
    func explicitlyResendReconciledBatch(
        _ batch: CasualOutboxBatch,
        team: TeamModel,
        bot: BotInfo,
        dispatchNow: Bool = true,
        onSuggestHandoff: (@MainActor (String) -> Void)? = nil
    ) -> Bool {
        let fresh = CasualOutboxBatch(
            botID: botID,
            casualSessionID: queue.casualSessionID,
            segments: batch.segments,
            state: .queuedBeforeSend,
            trackEpoch: queue.currentTrackEpoch,
            supersedesBatchID: batch.batchID
        )
        // Atomically persist `fresh` AND close `batch` BEFORE dispatching; if closing fails, `fresh` is rolled back.
        let replacement: CasualOutboxBatch
        do {
            replacement = try store.replaceReconciledBatch(oldBatchID: batch.batchID, with: fresh)
        } catch {
            Diag.note("没能安全替换重发的闲谈批次（\(error.localizedDescription)），已保留原待核对记录。")
            sendNotice = L.t("casual.sendWriteFailed")
            return false
        }
        reconcileBatches.removeAll { $0.batchID == batch.batchID }
        if dispatchNow {
            Task { @MainActor [weak self, weak team] in
                guard let self, let team else { return }
                if let inFlight = try? self.store.commitStep2MarkInFlight(batchID: replacement.batchID) {
                    let handler: @MainActor (String) -> Void = onSuggestHandoff ?? { [weak self] suggested in
                        self?.suggestedHandoffSummary = suggested
                    }
                    await self.enqueueSerialDispatch(inFlight, team: team, bot: bot, onSuggestHandoff: handler)
                } else {
                    self.handleCommitFailure(replacement)
                }
            }
        }
        return true
    }

    func discardReconciledBatch(_ batch: CasualOutboxBatch) {
        guard (try? store.markOutboxCompleted(batchID: batch.batchID)) != nil else {
            sendNotice = L.t("casual.sendWriteFailed")
            return
        }
        reconcileBatches.removeAll { $0.batchID == batch.batchID }
        if reconcileBatches.isEmpty { sendNotice = nil }
    }

    private func recordUserBatchEntryIfNeeded(_ batch: CasualOutboxBatch) throws {
        pendingBurstSegments = queue.bufferedSegments
        let userEntryID = "u-\(batch.batchID)"
        guard !entries.contains(where: { $0.id == userEntryID }) else { return }
        let userEntry = CasualEntry(
            id: userEntryID,
            botID: botID,
            role: .user,
            text: batch.combinedText,
            batchID: batch.batchID
        )
        _ = try store.appendEntry(userEntry)
        entries = store.entries(for: botID)
    }

    private func dispatchBatch(
        _ batch: CasualOutboxBatch,
        team: TeamModel,
        bot: BotInfo,
        onSuggestHandoff: @escaping @MainActor (String) -> Void
    ) async {
        pendingReplies += 1
        activeBatchID = batch.batchID
        streamingText = ""
        streamingReasoning = ""
        activeFeedback = ChatWorkFeedback(owner: batch.batchID, phase: .waiting)
        waitWatchTask?.cancel()
        let watchedBatchID = batch.batchID
        waitWatchTask = Task { [weak self] in
            let milestones: [(Double, ChatWorkFeedback.Phase)] = [
                (20, .waitingLong),
                (60, .waitingRetry),
            ]
            var elapsed = 0.0
            for (after, phase) in milestones {
                do { try await Task.sleep(for: .seconds(after - elapsed)) } catch { return }
                guard let self, !Task.isCancelled, self.activeBatchID == watchedBatchID else { return }
                elapsed = after
                if self.streamingText.isEmpty && self.streamingReasoning.isEmpty,
                   self.activeFeedback?.phase == .waiting || self.activeFeedback?.phase == .waitingLong {
                    self.activeFeedback = ChatWorkFeedback(owner: watchedBatchID, phase: phase)
                }
            }
        }
        defer {
            waitWatchTask?.cancel()
            waitWatchTask = nil
            pendingReplies -= 1
            if activeBatchID == batch.batchID {
                activeBatchID = nil
                streamingText = ""
                streamingReasoning = ""
                activeFeedback = nil
            }
        }
        sendNotice = nil
        do { try recordUserBatchEntryIfNeeded(batch) }
        catch { sendFailed(batch, key: "casual.sendWriteFailed"); return }

        // Casual Track uses the companion's flagship/default model, filtered skills (no quiet-musing/user-guide),
        // and strictly ZERO automatic memory or experience writes.
        guard !Disk.frozen else { sendFailed(batch, key: "casual.sendWriteFailed"); return }
        guard let found = team.resolveActive(bot.model ?? team.settings.defaultModel)
                ?? team.resolveActive(team.settings.defaultModel),
              let recipient = found.endpoint.recipientIdentity else {
            sendFailed(batch, key: "casual.noModel")
            return
        }
        guard let apiKey = await team.readAPIKey(for: found.endpoint), !apiKey.isEmpty,
              !Disk.frozen,
              team.settings.endpoints.contains(where: { $0.isActiveProtocol && !$0.isPaused && $0.recipientIdentity == recipient }) else {
            sendFailed(batch, key: "casual.serviceUnavailable")
            return
        }

        let recentHistory = entries.prefix(while: { $0.id != "u-\(batch.batchID)" }).suffix(19).compactMap { item -> Message? in
            let body = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolved: String
            if !body.isEmpty {
                resolved = body
            } else if item.stickerID != nil {
                resolved = "[表情贴纸]"
            } else {
                return nil
            }
            return item.role == .user ? .user(resolved) : .assistant(resolved)
        }

        let allowedSkills = CasualTrackPolicy.filterSkills(SkillShelf.enabled, id: \.skill.name)
        let skillHint = allowedSkills.isEmpty ? "" : "\n可用技能：" + allowedSkills.map(\.skill.name).joined(separator: "、")
        let systemPrompt = "你是「\(bot.name)」，当前在轻松闲谈轨和用户聊天。语气温和自然、简短分句；禁止自动改写记忆或执行重型任务；如果用户提出需要写代码、改文件或长流程处理的事项，先友好回应并建议转入正式对话。" + skillHint

        let chatKey = TeamModel.key(bot: bot.id)
        let rawProvider = found.endpoint.provider(key: apiKey, stableSystemPrefix: systemPrompt)
        let loggedProvider = team.loggedAuxiliaryProvider(rawProvider, chat: chatKey, system: systemPrompt)
        let outbound = team.outboundProvider(loggedProvider, endpoint: found.endpoint, model: found.model, chat: chatKey)
        var agent = Agent(provider: outbound, model: found.model, system: systemPrompt, tools: [])
        agent.contractKey = found.endpoint.contractKey(for: found.model)
        agent.preserveNonToolReasoningTurns = found.endpoint.thinkingStyle == .deepseek || found.endpoint.kind.usesResponsesAPI
        let thinkingResolution = team.resolvedThinking(
            for: chatKey,
            endpoint: found.endpoint,
            model: found.model,
            intent: .userChat,
            snapshot: ModelsDev.currentSnapshot()
        )
        agent.isExplicitOff = thinkingResolution.requested.isExplicitOff
        switch thinkingResolution.fulfillment {
        case .fulfilled(let effective, _, _):
            agent.thinking = effective.approximateLegacyThinking
            agent.thinkingBodyFields = thinkingResolution.bodyFields
        case .unfulfilledExplicitOff:
            sendFailed(batch, key: "casual.serviceUnavailable")
            return
        case .unfulfilledSelection:
            agent.thinking = .auto
            agent.thinkingBodyFields = thinkingResolution.bodyFields
        }
        if Pref.temperature >= 0 { agent.temperature = Pref.temperature }
        if Pref.topP >= 0 { agent.topP = Pref.topP }
        if Pref.frequencyPenalty != 0 { agent.frequencyPenalty = Pref.frequencyPenalty }
        if Pref.presencePenalty != 0 { agent.presencePenalty = Pref.presencePenalty }
        agent.extraBody = ServiceExtras.extraBody(found.endpoint.id)
        agent.customHeaders = found.endpoint.customNonSecretHeaders

        final class ReplyBuffer: @unchecked Sendable {
            private let lock = NSLock()
            private var streamed = ""
            private var reasoned = ""
            private var finalMessage: String?
            private var lastFlush: TimeInterval = 0

            func appendText(_ chunk: String) -> (text: String, shouldFlush: Bool) {
                lock.withLock {
                    let wasEmpty = streamed.isEmpty
                    streamed += chunk
                    let now = ProcessInfo.processInfo.systemUptime
                    let flush = wasEmpty || (now - lastFlush >= 0.05)
                    if flush { lastFlush = now }
                    return (streamed, flush)
                }
            }

            func appendReasoning(_ chunk: String) -> (reasoning: String, shouldFlush: Bool) {
                lock.withLock {
                    let wasEmpty = reasoned.isEmpty
                    reasoned += chunk
                    if reasoned.count > 4000 { reasoned = String(reasoned.suffix(3000)) }
                    let now = ProcessInfo.processInfo.systemUptime
                    let flush = wasEmpty || (now - lastFlush >= 0.12)
                    if flush { lastFlush = now }
                    return (reasoned, flush)
                }
            }

            func setFinal(_ text: String) { lock.withLock { finalMessage = text } }
            var text: String { lock.withLock { finalMessage ?? streamed } }
        }

        let prompt = batch.combinedText
        let buffer = ReplyBuffer()
        let history = recentHistory + [.user(prompt)]
        do {
            try await agent.run(history: history) { [weak self] event in
                switch event {
                case .text(let chunk):
                    let snap = buffer.appendText(chunk)
                    if snap.shouldFlush {
                        await MainActor.run {
                            guard let self, self.activeBatchID == watchedBatchID else { return }
                            if !self.streamingReasoning.isEmpty { self.streamingReasoning = "" }
                            if self.activeFeedback != nil { self.activeFeedback = nil }
                            self.streamingText = snap.text
                        }
                    }
                case .reasoning(let chunk):
                    let snap = buffer.appendReasoning(chunk)
                    if snap.shouldFlush {
                        await MainActor.run {
                            guard let self, self.activeBatchID == watchedBatchID, self.streamingText.isEmpty else { return }
                            self.activeFeedback = ChatWorkFeedback(owner: watchedBatchID, phase: .thinking)
                            self.streamingReasoning = snap.reasoning
                        }
                    }
                case .retrying:
                    await MainActor.run {
                        guard let self, self.activeBatchID == watchedBatchID, self.streamingText.isEmpty else { return }
                        self.activeFeedback = ChatWorkFeedback(owner: watchedBatchID, phase: .reconnecting)
                    }
                case .message(let msg) where msg.role == .assistant && !msg.text.isEmpty:
                    buffer.setFinal(msg.text)
                default:
                    break
                }
            }
        } catch is CancellationError {
            if userCancelledActive {
                sendNotice = "已停下，可以点重发继续。"
                if let saved = try? store.markOutboxNeedsReconcile(batchID: batch.batchID),
                   !reconcileBatches.contains(where: { $0.batchID == saved.batchID }) {
                    reconcileBatches.append(saved)
                }
            } else {
                sendFailed(batch, key: "casual.requestFailed")
            }
            return
        } catch {
            sendFailed(batch, key: "casual.requestFailed")
            return
        }
        let reply = buffer.text
        guard !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            sendFailed(batch, key: "casual.emptyReply")
            return
        }
        guard persistReplyAndComplete(batchID: batch.batchID, reply: reply) else {
            sendFailed(batch, key: "casual.sendWriteFailed")
            return
        }

        let heavyHints = ["写代码", "改文件", "重型", "正式对话", "转入正式"]
        if heavyHints.contains(where: { prompt.contains($0) || reply.contains($0) }) {
            onSuggestHandoff(prompt)
        }
    }

    /// Atomically persists all reply segments BEFORE marking the outbox batch `.completed`.
    /// Returns `false` if persistence failed, leaving the outbox batch uncompleted so nothing is lost.
    @discardableResult
    func persistReplyAndComplete(batchID: String, reply: String) -> Bool {
        let segments = reply
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let replyEntries = segments.enumerated().map { idx, seg in
            CasualEntry(
                id: "a-\(batchID)-\(idx)",
                botID: botID,
                role: .assistant,
                text: seg,
                batchID: batchID
            )
        }
        do {
            _ = try store.appendEntriesAndCompleteOutbox(entries: replyEntries, batchID: batchID)
        } catch {
            Diag.note("没能保存闲谈回复（\(error.localizedDescription)），已保留发件箱待核对。")
            return false
        }
        stickersUsedInCurrentTurn = 0
        entries = store.entries(for: botID)
        return true
    }
}
