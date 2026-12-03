import AVFoundation
import AgentKit
import CoreLocation
import Craft
import ImageIO
import PhotosUI
import Observation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import VisionKit

extension ChatPage {
    // MARK: Dock: the cards above the composer

    /// The cards that can sit above the composer, the most pressing first.
    enum DockCard: Hashable { case waiting, roam, working, away }

    var dockCards: [DockCard] {
        Self.dockCards(
            team: team,
            chatKey: chat.key,
            waiting: waiting,
            working: working,
            liveWords: liveWords,
            awayItems: awayState.items,
            hasStreaming: chat.hasStreaming,
            following: followState.following
        )
    }

    static func dockCards(
        team: TeamModel,
        chatKey: String,
        waiting: Approval?,
        working: Bool,
        liveWords: String?,
        awayItems: [Happening],
        hasStreaming: Bool = false,
        following: Bool = true
    ) -> [DockCard] {
        var cards: [DockCard] = []
        if waiting != nil { cards.append(.waiting) }
        // Only the conversation that asked for the takeover shows it.
        if team.browser.handoff != nil, team.browser.handoffChat == nil || team.browser.handoffChat == chatKey { cards.append(.roam) }
        if !awayItems.isEmpty, waiting == nil { cards.append(.away) }
        return cards
    }

    var dock: some View {
        ChatDockAreaView(
            chat: chat,
            team: team,
            bot: bot,
            awayState: awayState,
            workTimer: workTimer,
            calmPetMotion: calmPetMotion,
            dockOpen: $dockOpen,
            typing: $typing,
            roaming: $roaming,
            followState: followState,
            onPresentApproval: { approval in presentApproval(approval) },
            onToEnd: returnToLatest
        )
    }

    var draftField: some View {
        ChatDraftFieldView(
            draftState: draftState,
            chat: chat,
            team: team,
            dictationSlot: dictationSlot,
            botName: bot.name,
            largeText: largeText,
            typing: $typing,
            onPasteChange: { old, new in keepLongPaste(old, new) },
            onPasteImage: { data in
                Task {
                    if await addPhoto(data, revision: attachmentRevision) != nil {
                        ToastCenter.shared.show(L.t("chat.imagePasted"), symbol: "photo", tint: Ink.ok)
                    }
                }
            }
        )
    }

    var composer: some View {
        ChatSection { composerContents }
    }

    var composerContents: some View {
        ChatComposerBarView(
            chat: chat,
            team: team,
            bot: bot,
            chrome: chrome,
            petPerch: petPerch,
            dictationSlot: dictationSlot,
            draftState: draftState,
            followState: followState,
            notice: notice,
            awayState: awayState,
            contextMetrics: contextMetrics,
            workTimer: workTimer,
            historyInView: historyPage != nil,
            largeText: largeText,
            confirmStop: confirmStop,
            calmPetMotion: calmPetMotion,
            viewportMetrics: viewportMetrics,
            typing: $typing,
            usageOpen: $usageOpen,
            thinkingOverlayOpen: $thinkingOverlayOpen,
            attaching: $attaching,
            dockOpen: $dockOpen,
            askingStop: $askingStop,
            detailOpen: $detailOpen,
            roaming: $roaming,
            editing: $editing,
            quote: $quote,
            photos: $photos,
            files: $files,
            importingFileCount: importingFileCount,
            onPresentApproval: { approval in presentApproval(approval) },
            onToEnd: returnToLatest,
            onReturnToLatest: returnToLatest,
            onClearComposer: clearComposer,
            onListen: listen,
            onRedoFrom: { entry, text, photos in redo(from: entry, text: text, photos: photos) },
            onPasteChange: { old, new in keepLongPaste(old, new) },
            onPasteImage: { data in
                Task {
                    if await addPhoto(data, revision: attachmentRevision) != nil {
                        ToastCenter.shared.show(L.t("chat.imagePasted"), symbol: "photo", tint: Ink.ok)
                    }
                }
            },
            fileNote: { fileNote },
            outgoingText: { outgoing }
        )
    }

    var minimap: some View {
        ChatMinimapOverlay(
            chrome: chrome,
            viewport: viewport,
            chat: chat,
            historyPage: historyPage,
            shownCount: shownCount,
            onCancelHide: { hideJumps?.cancel() },
            onJump: { id, animated, label in jump(to: id, animated: animated, source: label) },
            onStepQuestion: { earlier in stepQuestion(earlier: earlier) },
            onPrewarm: { id in scroller?.prewarm(id) }
        )
    }

    func scheduleJumpSettle(to id: String, source: String, delayMs: Int) {
        let generation = viewport.navigationGeneration
        settleJump?.cancel()
        settleJump = Task { @MainActor in
            defer { if !Task.isCancelled { settleJump = nil } }
            do { try await Task.sleep(for: .milliseconds(delayMs)) } catch { return }
            guard !Task.isCancelled,
                  generation == viewport.navigationGeneration,
                  !touchScrolling, !viewport.isTouching, !following, historyPage == nil,
                  selecting.isEmpty, !listProxy.isSmoothJumpActive, !viewport.ids.contains(id) else { return }
            viewport.recordJump("\(source)落位")
            scroller?.scrollTo(id, anchor: .top, animated: false)
        }
    }

    func jump(to id: String, animated: Bool = true, source: String = "小地图") {
        Haptics.tick(0.4)
        chromeCoordinator.markProgrammaticScroll()
        following = false
        jumpedTo = id
        lingerJumpButtons()
        viewport.recordJump(source)
        if animated {
            withAnimation(Ink.Motion.settle) { scroller?.scrollTo(id, anchor: .top, animated: true) }
        } else {
            scroller?.scrollTo(id, anchor: .top, animated: false)
        }
        scheduleJumpSettle(to: id, source: source, delayMs: animated ? animatedRowSettleDelay : 120)
    }

    func lingerJumpButtons() {
        hideJumps?.cancel()
        hideJumps = Task {
            do { try await Task.sleep(for: .milliseconds(1400)) } catch { return }
            if chrome.jumpVisible {
                DiagTrail.record("隐藏跳转钮")
                chrome.jumpVisible = false
            }
        }
    }

    func stepQuestion(earlier: Bool) {
        guard let target = question(earlier: earlier) else { return }
        let label = earlier ? "点了上一句" : "点了下一句"
        Haptics.light()
        chromeCoordinator.markProgrammaticScroll()
        following = false
        jumpedTo = target
        lingerJumpButtons()
        viewport.recordJump(label)
        withAnimation(Ink.Motion.settle) { scroller?.scrollTo(target, anchor: .top, animated: true) }
        scheduleJumpSettle(to: target, source: label, delayMs: animatedRowSettleDelay)
    }

    func question(earlier: Bool) -> String? {
        let rows = historyPage.map { $0[...] } ?? chat.lines.suffix(shownCount)
        let visible = Set(viewport.ids)
        let center = jumpedTo.flatMap { id in rows.firstIndex { $0.id == id } }
            ?? rows.firstIndex { visible.contains($0.id) }
        guard let center else { return earlier ? rows.last(where: { $0.kind == .user })?.id : nil }
        if earlier { return rows[..<center].last(where: { $0.kind == .user })?.id }
        let after = rows.index(after: center)
        return rows[after...].first(where: { $0.kind == .user })?.id
    }

    func returnToLatest() {
        Haptics.light()
        chromeCoordinator.restore()
        chromeCoordinator.markProgrammaticScroll(duration: 0.45)
        followPending?.cancel()
        followPending = nil
        settleEnd?.cancel()
        settleJump?.cancel()
        viewport.advanceNavigation()
        viewport.recordJump("回到最新")
        let leavingHistory = historyPage != nil
        historyPage = nil
        following = true
        jumpedTo = nil
        if useUIKitChatList {
            listProxy.scrollToLatest()
        } else if leavingHistory {
            // Let the live rows replace the search page before scrolling to its footer.
            let generation = viewport.navigationGeneration
            followPending = Task { @MainActor in
                defer { if !Task.isCancelled { followPending = nil } }
                do { try await Task.sleep(for: .milliseconds(32)) } catch { return }
                guard generation == viewport.navigationGeneration else { return }
                toEnd(animated: true, explicit: true)
            }
        } else {
            toEnd(animated: true, explicit: true)
        }
    }

    static let end = "foot-of-page"

    static func resizeAnchor(following: Bool, inHistory: Bool, hasSelection: Bool) -> UnitPoint? {
        following && !inHistory && !hasSelection ? .bottom : nil
    }

    /// Distance to the resting bottom offset. A short page rests at its top inset.
    static func below(_ geometry: ScrollGeometry) -> CGFloat {
        let bottom = max(-geometry.contentInsets.top,
                         geometry.contentSize.height + geometry.contentInsets.bottom - geometry.containerSize.height)
        return bottom - geometry.contentOffset.y
    }

    /// Observe further drift without scheduling scrolls for every point of movement.
    static func endAlignment(_ geometry: ScrollGeometry) -> CGFloat {
        let distance = below(geometry)
        return abs(distance) <= 2 ? 0 : (distance / 16).rounded(.awayFromZero)
    }

    func endAlignmentChanged(_ alignment: CGFloat) {
        viewport.needsEndCorrection = alignment != 0
        if viewport.needsEndCorrection, followPending?.isCancelled != false { followToEnd(settle: false) }
    }

    func presentApproval(_ approval: Approval) {
        DiagTrail.record("开审批详情")
        followPending?.cancel()
        settleEnd?.cancel()
        settleJump?.cancel()
        viewport.advanceNavigation()
        setComposerFocused(false)
        approving = approval
    }

    func approvalInsetChanged() {
        followPending?.cancel()
        settleEnd?.cancel()
        approvalInsetTask?.cancel()
        let capturedEpoch = listProxy.currentInteractionEpoch
        approvalInsetTask = Task { @MainActor in
            // The system anchor follows the animated dock. Recheck only after it settles.
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            approvalInsetTask = nil
            if useUIKitChatList {
                listProxy.requestApprovalCardSettle(capturedEpoch: capturedEpoch)
            } else {
                followToEnd(settle: false)
            }
        }
    }

    func selectionChanged(_ id: UUID, _ started: Bool) {
        if started {
            if selecting.isEmpty { DiagTrail.record("开始选字") }
            selecting.insert(id)
            followPending?.cancel()
            settleJump?.cancel()
            viewport.advanceNavigation()
        } else if selecting.remove(id) != nil, selecting.isEmpty {
            DiagTrail.record("结束选字")
            if viewport.needsEndCorrection {
                followToEnd(settle: false)
            }
        }
    }

    /// Coalesce layout changes from the composer and a newly inserted row before moving the viewport.
    func followToEnd(settle: Bool = true) {
        guard historyPage == nil, following, !touchScrolling, selecting.isEmpty,
              approving == nil, approvalInsetTask == nil else { return }
        followPending?.cancel()
        followPending = Task { @MainActor in
            defer { if !Task.isCancelled { followPending = nil } }
            do { try await Task.sleep(for: .milliseconds(settle ? 32 : 16)) } catch { return }
            guard following, !touchScrolling, historyPage == nil, selecting.isEmpty,
                  approving == nil, approvalInsetTask == nil, viewport.needsEndCorrection else { return }
            toEnd()
        }
    }


    private var animatedRowSettleDelay: Int { useUIKitChatList ? nativeJumpSettleDelay : 380 }

    private var nativeJumpSettleDelay: Int {
        Int((ClioSmoothScrollSpring.defaultDuration * 1_000).rounded(.up)) + 50
    }

    func toEnd(animated: Bool = false, explicit: Bool = false) {
        guard historyPage == nil, explicit || selecting.isEmpty, let scroller,
              animated || !listProxy.isSmoothJumpActive else { return }
        chromeCoordinator.markProgrammaticScroll(duration: animated ? 0.45 : 0.16)
        settleJump?.cancel()
        viewport.advanceNavigation()
        if animated {
            withAnimation(Ink.Motion.settle) { scroller.scrollTo(Self.end, anchor: .bottom, animated: true) }
        } else {
            scroller.scrollTo(Self.end, anchor: .bottom)
        }
        // The first jump goes by guessed heights of rows not drawn yet; once they are drawn the foot may sit elsewhere.
        // Correct once if the real foot still differs after those rows have been drawn.
        settleEnd?.cancel()
        settleEnd = Task { @MainActor in
            let delay = animated ? (useUIKitChatList ? nativeJumpSettleDelay : 420) : 120
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            guard following, !touchScrolling, historyPage == nil, selecting.isEmpty,
                  approving == nil, approvalInsetTask == nil, viewport.needsEndCorrection,
                   !listProxy.isSmoothJumpActive else { return }
            scroller.scrollTo(Self.end, anchor: .bottom, animated: false)
        }
    }



    /// Writing something: the row of chips shows under the text field.
    var composing: Bool {
        let listening = dictationSlot.instance?.listening == true
        let transcribing = dictationSlot.instance?.transcribing == true
        return isComposerFocused || draftState.hasText || !photos.isEmpty || !files.isEmpty || editing != nil || quote != nil || listening || transcribing
    }

    var sendingBlocked: Bool {
        team.phase != .demo && !team.canAcceptInput(for: chat.key)
    }

    var canSend: Bool {
        draftState.hasSendableText || !photos.isEmpty || !files.isEmpty
    }

    var action: some View {
        ChatActionButtonView(
            chat: chat,
            team: team,
            dictationSlot: dictationSlot,
            draftState: draftState,
            confirmStop: confirmStop,
            askingStop: $askingStop,
            editing: $editing,
            quote: $quote,
            photos: photos,
            files: files,
            fileNote: { fileNote },
            outgoingText: { outgoing },
            onListen: listen,
            onClearComposer: clearComposer,
            onRedoFrom: { entry, text, photos in redo(from: entry, text: text, photos: photos) }
        )
    }
}

/// Bottom safe-area container hosting the floating pet perch, optional inline form, and either the find bar or composer.
struct ChatBottomStackView<FindBar: View>: View {
    let chat: ChatModel
    let team: TeamModel
    let bot: BotInfo
    let chrome: ChatChrome
    let chromeCoordinator: ChatChromeCoordinator
    let petPerch: PetPerch
    let asker: Asker
    let dictationSlot: ChatDictationSlot
    let draftState: ChatDraft
    let followState: ChatFollowState
    let idleMood: ChatIdleMood
    let notice: ChatComposerNotice
    let awayState: ChatAwayState
    let contextMetrics: ChatContextMetrics
    let workTimer: ChatWorkTimer

    let finding: Bool
    var multiSelectMode: Bool = false
    let historyInView: Bool
    let largeText: Bool
    let confirmStop: Bool
    let calmPetMotion: Bool
    let viewportMetrics: ChatViewportMetrics
    var effectiveBottomOcclusion: CGFloat = 0
    var hostViewportHeight: CGFloat = 0
    var topBarHeight: CGFloat = 0
    let coveredByPage: Bool
    let baseSheetOpen: Bool
    let typing: Binding<Bool>

    @Binding var usageOpen: Bool
    @Binding var thinkingOverlayOpen: Bool
    @Binding var attaching: Bool
    @Binding var dockOpen: Bool
    @Binding var askingStop: Bool
    @Binding var detailOpen: Bool
    @Binding var roaming: Bool
    @Binding var petSettingsOpen: Bool
    @Binding var editing: String?
    @Binding var quote: String?
    @Binding var photos: [Data]
    @Binding var files: [String]
    var importingFileCount: Int = 0

    let onPresentApproval: (Approval) -> Void
    var onResignFocusForSheet: (() -> Void)? = nil
    let onToEnd: () -> Void
    let onReturnToLatest: () -> Void
    let onClearComposer: () -> Void
    let onListen: () -> Void
    let onRedoFrom: (String, String, [Data]) -> Bool
    let onPasteChange: (String, String) -> Void
    var onPasteImage: ((Data) -> Void)? = nil
    let fileNote: () -> String
    let outgoingText: () -> String
    var onOpenPrompts: () -> Void = {}
    var onStartMultiSelect: () -> Void = {}
    var topHitHeadroom: CGFloat = 0
    var onHitHeadroomChanged: ((CGFloat) -> Void)? = nil
    var onHitRectChanged: ((Int, CGRect) -> Void)? = nil
    var onImmersiveModeChanged: ((Bool) -> Void)? = nil
    var multiSelectBar: (() -> AnyView)? = nil
    @ViewBuilder let findBar: () -> FindBar

    private var isRoom: Bool { chat.roomId != nil }
    private var petDockMotion: Animation {
        calmPetMotion ? .easeInOut(duration: 0.22) : Ink.Motion.unfold
    }

    private var estimatedComposerHeight: CGFloat {
        var h = ChatBarMetrics.height + 16 * UIScale.factor
        if !photos.isEmpty { h += 64 }
        if files.contains(where: PastedTextAttachment.path) {
            h += PastedTextAttachment.cardHeight(scale: UIScale.factor) + Ink.Space.s
        } else if !files.isEmpty || importingFileCount > 0 {
            h += 38
        }
        if quote != nil || editing != nil { h += 34 }
        return h
    }

    private var sharedCardBudget: ChatDockCardBudget.Allocation {
        let viewportH = hostViewportHeight > 0 ? hostViewportHeight : viewportMetrics.size.height
        let waiting = team.approvals.first { $0.chat == chat.key }
        let canInlineApproval = waiting.map {
            InlineApprovalPolicy.canAnswer(
                answerable: $0.answerable != false,
                forced: $0.forced == true,
                tool: $0.toolName,
                hasCode: $0.detail?.code?.isEmpty == false
            )
        } ?? false
        let hasInlineAsk: Bool = {
            guard let current = asker.current, current.inline,
                  current.chat == nil || current.chat == chat.key else { return false }
            return team.isWorking(chat.key)
        }()
        let hasPlan = team.plans[chat.key] != nil
        return ChatDockCardBudget.allocate(ChatDockCardBudget.Input(
            viewportHeight: viewportH,
            effectiveBottomOcclusion: effectiveBottomOcclusion,
            topBarHeight: max(topBarHeight, ChatBarMetrics.height),
            composerHeight: estimatedComposerHeight,
            minProseReadableHeight: 120,
            hasPendingApproval: waiting != nil,
            canInlineApproval: canInlineApproval,
            hasInlineAsk: hasInlineAsk,
            hasPlanCard: hasPlan
        ))
    }

    var body: some View {
        let p = chromeCoordinator.visualProgress
        let isImmersiveControls = p >= 0.5
        let fabAlpha = max(0, min(1, (Double(p) - 0.45) / 0.55))
        let budget = sharedCardBudget
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                ZStack(alignment: .bottom) {
                    VStack(spacing: 0) {
                        if topHitHeadroom > 0 {
                            Color.clear
                                .frame(height: topHitHeadroom)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                        PetPerchSpace(
                            face: nil,
                            viewport: CGSize(
                                width: viewportMetrics.size.width,
                                height: hostViewportHeight > 0 ? hostViewportHeight : viewportMetrics.size.height
                            )
                        )
                    }
                    if topHitHeadroom > 0 {
                        ChatDockedJumpOverlaySlot(
                            chatKey: chat.key,
                            team: team,
                            asker: asker,
                            chrome: chrome,
                            petPerch: petPerch,
                            inHistory: historyInView,
                            followState: followState,
                            useNegativeOffset: false,
                            onJumpHitRectChanged: { rect in
                                onHitRectChanged?(1, rect)
                            },
                            onLatest: onReturnToLatest
                        )
                        .padding(.bottom, Ink.Space.s)
                    }
                }
                VStack(spacing: 0) {
                    ChatDockedFormSlot(
                        chatKey: chat.key,
                        viewportMetrics: viewportMetrics,
                        calmPetMotion: calmPetMotion,
                        askLayout: budget.inlineAsk,
                        onResignFocusForSheet: {
                            typing.wrappedValue = false
                            onResignFocusForSheet?()
                        },
                        team: team,
                        asker: asker
                    )
                    if finding {
                        findBar()
                    } else if multiSelectMode, let multiSelectBar {
                        multiSelectBar()
                    } else {
                        ChatComposerBarView(
                            chat: chat,
                            team: team,
                            bot: bot,
                            chrome: chrome,
                            petPerch: petPerch,
                            dictationSlot: dictationSlot,
                            draftState: draftState,
                            followState: followState,
                            notice: notice,
                            awayState: awayState,
                            contextMetrics: contextMetrics,
                            workTimer: workTimer,
                            historyInView: historyInView,
                            largeText: largeText,
                            confirmStop: confirmStop,
                            calmPetMotion: calmPetMotion,
                            viewportMetrics: viewportMetrics,
                            cardBudget: budget,
                            typing: typing,
                            usageOpen: $usageOpen,
                            thinkingOverlayOpen: $thinkingOverlayOpen,
                            attaching: $attaching,
                            dockOpen: $dockOpen,
                            askingStop: $askingStop,
                            detailOpen: $detailOpen,
                            roaming: $roaming,
                            editing: $editing,
                            quote: $quote,
                            photos: $photos,
                            files: $files,
                            importingFileCount: importingFileCount,
                            onPresentApproval: onPresentApproval,
                            onToEnd: onToEnd,
                            onReturnToLatest: onReturnToLatest,
                            onClearComposer: onClearComposer,
                            onListen: onListen,
                            onRedoFrom: onRedoFrom,
                            onPasteChange: onPasteChange,
                            onPasteImage: onPasteImage,
                            fileNote: fileNote,
                            outgoingText: outgoingText,
                            onOpenPrompts: onOpenPrompts,
                            onStartMultiSelect: onStartMultiSelect
                        )
                    }
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("chatBottomDock")) } action: { rect in
                    onHitRectChanged?(0, rect)
                }
                .background(alignment: .bottom) {
                    FrostedEdgeMist(edge: .bottom)
                        .padding(.top, -26)
                        .padding(.bottom, -48)
                        .ignoresSafeArea(edges: .bottom)
                        .allowsHitTesting(false)
                }
                .overlay(alignment: .top) {
                    if topHitHeadroom <= 0 {
                        ChatDockedJumpOverlaySlot(
                            chatKey: chat.key,
                            team: team,
                            asker: asker,
                            chrome: chrome,
                            petPerch: petPerch,
                            inHistory: historyInView,
                            followState: followState,
                            onLatest: onReturnToLatest
                        )
                    }
                }
                .background(alignment: .top) {
                    ChatPetPerchAnchorView(
                        chat: chat,
                        team: team,
                        asker: asker,
                        dictationSlot: dictationSlot,
                        petPerch: petPerch,
                        face: nil,
                        baseSheetOpen: baseSheetOpen,
                        coveredByPage: coveredByPage,
                        quiet: p > 0.15,
                        onOpenSettings: { petSettingsOpen = true }
                    )
                }
            }
            .offset(y: calmPetMotion ? 0 : 96 * p)
            .opacity(max(0, 1 - Double(p) * 1.18))
            .allowsHitTesting(!isImmersiveControls)
            .accessibilityHidden(isImmersiveControls)

            ChatImmersiveBottomBar(
                chat: chat,
                team: team,
                chrome: chrome,
                confirmStop: confirmStop,
                askingStop: $askingStop,
                onRestore: { chromeCoordinator.restore() },
                onLatest: onReturnToLatest
            )
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("chatBottomDock")) } action: { rect in
                onHitRectChanged?(2, rect)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.trailing, Ink.Space.page)
            .padding(.bottom, 8 * ChatBarMetrics.scale)
            .opacity(fabAlpha)
            .offset(y: calmPetMotion ? 0 : CGFloat(1 - fabAlpha) * 12)
            .scaleEffect(calmPetMotion ? 1 : CGFloat(0.88 + 0.12 * fabAlpha))
            .allowsHitTesting(isImmersiveControls)
            .accessibilityHidden(!isImmersiveControls)
        }
        .coordinateSpace(name: "chatBottomDock")
        .onChange(of: topHitHeadroom, initial: true) { _, next in
            onHitHeadroomChanged?(next)
        }
        .onChange(of: isImmersiveControls, initial: true) { _, next in
            onImmersiveModeChanged?(next)
        }
        .animation(petDockMotion, value: finding)
        .confirmationDialog(L.t("chat.stopAsk"), isPresented: $askingStop, titleVisibility: .visible) {
            let activeSubs = team.subtasks.activeThreads(for: chat.key)
            let hasRemote = team.subtasks.hasActiveRemoteHillsTask(for: chat.key)
            if activeSubs.isEmpty {
                Button(L.t("chat.stopNow"), role: .destructive) {
                    Haptics.lock()
                    if team.workDetail(for: chat.key).words != nil || chat.hasStreaming {
                        chat.stop()
                    }
                }
            } else {
                Button(L.t("subtask.stopMainOnly"), role: .destructive) {
                    Haptics.lock()
                    if team.workDetail(for: chat.key).words != nil || chat.hasStreaming {
                        chat.stop()
                    }
                }
                if hasRemote {
                    Button(L.t("subtask.stopLocalOnly"), role: .destructive) {
                        Haptics.lock()
                        team.stopAll(chat.key, includeRemoteHills: false)
                    }
                    Button(L.t("subtask.stopAllIncludingRemote"), role: .destructive) {
                        Haptics.lock()
                        team.stopAll(chat.key, includeRemoteHills: true)
                    }
                } else {
                    Button(L.t("subtask.stopAllWithSubtasks"), role: .destructive) {
                        Haptics.lock()
                        team.stopAll(chat.key, includeRemoteHills: true)
                    }
                }
            }
            Button(L.t("actions.cancel"), role: .cancel) {}
        } message: {
            if team.subtasks.hasActiveRemoteHillsTask(for: chat.key) {
                Text(L.t("subtask.stopRemoteNotice"))
            } else if !team.subtasks.activeThreads(for: chat.key).isEmpty {
                Text(L.t("subtask.stopScopeNotice"))
            } else {
                Text(L.t("chat.stopAskNote"))
            }
        }
    }
}

private struct ChatDockedFormSlot: View {
    let chatKey: String
    let viewportMetrics: ChatViewportMetrics
    let calmPetMotion: Bool
    var askLayout: ChatDockCardBudget.InlineAskLayout = .none
    var onResignFocusForSheet: (() -> Void)? = nil
    @ObservedObject var team: TeamModel
    @ObservedObject var asker: Asker

    private var form: Asker.Form? {
        guard let current = asker.current, current.inline,
              current.chat == nil || current.chat == chatKey,
              team.isWorking(chatKey) else { return nil }
        return current
    }

    private var petDockMotion: Animation {
        calmPetMotion ? .easeInOut(duration: 0.22) : Ink.Motion.unfold
    }

    private func expandToDetailSheet(_ form: Asker.Form) {
        onResignFocusForSheet?()
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        Asker.shared.requestDetailSheet(form.id)
    }

    var body: some View {
        Group {
            if let form {
                switch askLayout {
                case .compactSummaryWithSheetFallback:
                    InlineAskCompactSummaryBar(form: form) {
                        expandToDetailSheet(form)
                    }
                    .id(form.id)
                    .padding(.horizontal, Ink.Bar.edge)
                    .padding(.bottom, Ink.Space.s)
                    .transition(.opacity)
                case .inline(let maxHeight):
                    PetDockSlip(availableHeight: viewportMetrics.size.height, explicitMaxHeight: maxHeight) {
                        InlineAsk(form: form) {
                            expandToDetailSheet(form)
                        }
                        .id(form.id)
                    }
                    .padding(.horizontal, Ink.Bar.edge)
                    .padding(.bottom, Ink.Space.s)
                    .transition(.opacity)
                case .none:
                    PetDockSlip(availableHeight: viewportMetrics.size.height) {
                        InlineAsk(form: form) {
                            expandToDetailSheet(form)
                        }
                        .id(form.id)
                    }
                    .padding(.horizontal, Ink.Bar.edge)
                    .padding(.bottom, Ink.Space.s)
                    .transition(.opacity)
                }
            }
        }
        .animation(petDockMotion, value: form?.id)
    }
}

private struct ChatPetPerchAnchorView: View {
    let chat: ChatModel
    @ObservedObject var team: TeamModel
    @ObservedObject var asker: Asker
    let dictationSlot: ChatDictationSlot
    let petPerch: PetPerch
    let face: String?
    let baseSheetOpen: Bool
    let coveredByPage: Bool
    let quiet: Bool
    let onOpenSettings: () -> Void

    private var doing: String? { team.workDetail(for: chat.key).words }
    private var working: Bool { doing != nil || chat.hasStreaming }
    private var waiting: Approval? { team.approvals.first { $0.chat == chat.key } }

    private var petMood: PetMood {
        if waiting != nil || (asker.current != nil && working) { return .waiting }
        if let doing, doing.contains("压缩") || doing.contains("提要") { return .sweeping }
        if chat.hasStreaming { return .writing }
        if working {
            if let doing, doing.contains("沉吟") || doing.contains("思考") { return .thinking }
            return .working(max(1, team.doing.count))
        }
        return .idle
    }

    var body: some View {
        let showingSheet = baseSheetOpen || (asker.current.map { !$0.inline } ?? false)
        if let dictation = dictationSlot.instance {
            ChatActivePetPerchAnchorView(
                dictation: dictation,
                perch: petPerch,
                mood: petMood,
                face: face,
                showingSheet: showingSheet,
                coveredByPage: coveredByPage,
                quiet: quiet,
                onOpenSettings: onOpenSettings
            )
        } else {
            PetPerchAnchor(
                perch: petPerch,
                mood: petMood,
                face: face,
                showingSheet: showingSheet,
                covered: coveredByPage,
                quiet: quiet,
                enabled: PetLibrary.shared.visible,
                openSettings: onOpenSettings
            )
            .frame(height: 1)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { _ in petPerch.layoutChanged() }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

private struct ChatActivePetPerchAnchorView: View {
    @ObservedObject var dictation: Dictation
    let perch: PetPerch
    let mood: PetMood
    let face: String?
    let showingSheet: Bool
    let coveredByPage: Bool
    let quiet: Bool
    let onOpenSettings: () -> Void

    var body: some View {
        PetPerchAnchor(
            perch: perch,
            mood: mood,
            face: face,
            showingSheet: showingSheet,
            covered: coveredByPage,
            quiet: quiet || dictation.listening,
            enabled: PetLibrary.shared.visible,
            openSettings: onOpenSettings
        )
        .frame(height: 1)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { _ in perch.layoutChanged() }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct ChatComposerBarView: View {
    let chat: ChatModel
    @ObservedObject var team: TeamModel
    let bot: BotInfo
    let chrome: ChatChrome
    let petPerch: PetPerch
    let dictationSlot: ChatDictationSlot
    let draftState: ChatDraft
    let followState: ChatFollowState
    let notice: ChatComposerNotice
    let awayState: ChatAwayState
    let contextMetrics: ChatContextMetrics
    let workTimer: ChatWorkTimer

    let historyInView: Bool
    let largeText: Bool
    let confirmStop: Bool
    let calmPetMotion: Bool
    let viewportMetrics: ChatViewportMetrics
    var cardBudget: ChatDockCardBudget.Allocation? = nil
    let typing: Binding<Bool>

    @Binding var usageOpen: Bool
    @Binding var thinkingOverlayOpen: Bool
    @Binding var attaching: Bool
    @Binding var dockOpen: Bool
    @Binding var askingStop: Bool
    @Binding var detailOpen: Bool
    @Binding var roaming: Bool
    @Binding var editing: String?
    @Binding var quote: String?
    @Binding var photos: [Data]
    @Binding var files: [String]
    var importingFileCount: Int = 0

    let onPresentApproval: (Approval) -> Void
    let onToEnd: () -> Void
    let onReturnToLatest: () -> Void
    let onClearComposer: () -> Void
    let onListen: () -> Void
    let onRedoFrom: (String, String, [Data]) -> Bool
    let onPasteChange: (String, String) -> Void
    var onPasteImage: ((Data) -> Void)? = nil
    let fileNote: () -> String
    let outgoingText: () -> String
    var onOpenPrompts: () -> Void = {}
    var onStartMultiSelect: () -> Void = {}
    @State private var showingSubtasks = false

    var body: some View {
        VStack(spacing: Ink.Space.s) {
            ChatDockAreaView(
                chat: chat,
                team: team,
                bot: bot,
                awayState: awayState,
                workTimer: workTimer,
                calmPetMotion: calmPetMotion,
                viewportMetrics: viewportMetrics,
                cardBudget: cardBudget,
                dockOpen: $dockOpen,
                showingSubtasks: $showingSubtasks,
                typing: typing,
                roaming: $roaming,
                followState: followState,
                onPresentApproval: onPresentApproval,
                onToEnd: onToEnd
            )
            ChatDictationProblemView(dictationSlot: dictationSlot)
            ChatComposerMainCard(
                chat: chat,
                team: team,
                bot: bot,
                dictationSlot: dictationSlot,
                draftState: draftState,
                notice: notice,
                contextMetrics: contextMetrics,
                largeText: largeText,
                confirmStop: confirmStop,
                typing: typing,
                usageOpen: $usageOpen,
                thinkingOverlayOpen: $thinkingOverlayOpen,
                attaching: $attaching,
                askingStop: $askingStop,
                detailOpen: $detailOpen,
                editing: $editing,
                quote: $quote,
                photos: $photos,
                files: $files,
                importingFileCount: importingFileCount,
                onPasteChange: onPasteChange,
                onPasteImage: onPasteImage,
                onListen: onListen,
                onClearComposer: onClearComposer,
                onRedoFrom: onRedoFrom,
                onReturnToLatest: onReturnToLatest,
                fileNote: fileNote,
                outgoingText: outgoingText,
                onOpenPrompts: onOpenPrompts,
                onStartMultiSelect: onStartMultiSelect
            )
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 8 * UIScale.factor)
        .sheet(isPresented: $showingSubtasks) {
            SubtaskThreadSheet(team: team, subtasks: team.subtasks, parentChat: chat.key)
                .detentPaperBackdrop(initial: .medium, detents: [.medium, .large])
        }
    }
}

private struct ChatDockAreaView: View {
    let chat: ChatModel
    @ObservedObject var team: TeamModel
    let bot: BotInfo
    let awayState: ChatAwayState
    let workTimer: ChatWorkTimer
    let calmPetMotion: Bool
    var viewportMetrics: ChatViewportMetrics? = nil
    var cardBudget: ChatDockCardBudget.Allocation? = nil

    @Binding var dockOpen: Bool
    var showingSubtasks: Binding<Bool>? = nil
    let typing: Binding<Bool>
    @Binding var roaming: Bool
    let followState: ChatFollowState

    let onPresentApproval: (Approval) -> Void
    let onToEnd: () -> Void

    private var chatViewportHeight: CGFloat {
        viewportMetrics?.size.height ?? 0
    }

    private var doing: String? { team.workDetail(for: chat.key).words }
    private var working: Bool { doing != nil || chat.hasStreaming }
    private var waiting: Approval? { team.approvals.first { $0.chat == chat.key } }
    private var liveWords: String? { Live.words(doing, name: bot.name, waiting: waiting != nil) }
    private var liveIcon: String {
        if waiting != nil { return "seal" }
        guard let doing else { return "ellipsis" }
        let name = doing.split(separator: "：", maxSplits: 1).first.map(String.init) ?? doing
        if doing.contains("：") { return Trace.icon(for: name) }
        return doing == "正在回复" ? "pencil.line" : "sparkles"
    }
    private var petDockMotion: Animation {
        calmPetMotion ? .easeInOut(duration: 0.22) : Ink.Motion.unfold
    }
    private var cards: [ChatPage.DockCard] {
        ChatPage.dockCards(
            team: team,
            chatKey: chat.key,
            waiting: waiting,
            working: working,
            liveWords: liveWords,
            awayItems: awayState.items,
            hasStreaming: chat.hasStreaming,
            following: followState.following
        )
    }

    var body: some View {
        let visibleSubtasks = team.subtasks.threads(for: chat.key).filter {
            $0.status.isActive || $0.status == .interrupted || $0.status == .interruptedNeedsReconcile
        }
        let hasPlanMode = team.isPlanModeActive(for: chat.key)
        let plan = team.plans[chat.key]
        let hasDockCards = !cards.isEmpty
        if !visibleSubtasks.isEmpty || hasPlanMode || plan != nil || hasDockCards {
            VStack(spacing: Ink.Space.xs) {
                if !visibleSubtasks.isEmpty {
                    SubtaskCapsuleCard(threads: visibleSubtasks) {
                        showingSubtasks?.wrappedValue = true
                    }
                }
                if hasPlanMode {
                    HStack(spacing: Ink.Space.xs) {
                        Image(systemName: "map")
                            .font(.system(size: Ink.Size.micro, weight: .semibold))
                            .foregroundStyle(Ink.accent)
                        Text(L.t("plan.statusCapsule"))
                            .font(.system(size: Ink.Size.micro, weight: .medium))
                            .foregroundStyle(Ink.inkSoft)
                        Spacer(minLength: 0)
                        if !team.livePlanModeLedger.isInheritedReadOnly(chat.key) {
                            Button {
                                Haptics.light()
                                team.setPlanMode(false, in: chat.key)
                            } label: {
                                Text(L.t("plan.exitAction"))
                                    .font(.system(size: Ink.Size.micro, weight: .semibold))
                                    .foregroundStyle(Ink.accent)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, Ink.Space.m)
                    .padding(.vertical, Ink.Space.xs)
                    .background(Ink.surfaceSubtle, in: Capsule(style: .continuous))
                    .overlay {
                        Capsule(style: .continuous)
                            .strokeBorder(Ink.accent.opacity(0.28), lineWidth: 0.5)
                            .allowsHitTesting(false)
                    }
                }
                if let plan {
                    let record = team.planRecords[chat.key]
                    let fallbackMax = chatViewportHeight > 0 ? max(160, chatViewportHeight * 0.38) : nil
                    let (resolvedPlanMax, forcePlanCollapsed): (CGFloat?, Bool) = {
                        switch cardBudget?.planCard {
                        case .expandable(let cap):
                            return (cap, false)
                        case .forcedCollapsedCapsule:
                            return (nil, true)
                        default:
                            return (fallbackMax, false)
                        }
                    }()
                    let canExecute = record.map {
                        team.canExecutePlan(chat: chat.key, revision: $0.revision, turnID: $0.turnID)
                    } ?? false
                    PlanCard(
                        steps: plan,
                        maxHeight: resolvedPlanMax,
                        forceCollapsed: forcePlanCollapsed,
                        planMode: canExecute,
                        revision: record?.revision ?? 0,
                        turnID: record?.turnID ?? "",
                        onExecutePlan: canExecute ? { rev, tid in
                            _ = team.unlockPlanAndExecute(chat: chat.key, revision: rev, turnID: tid)
                        } : nil,
                        onRequestExpandWhenSqueezed: {
                            typing.wrappedValue = false
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        }
                    ) {
                        team.clearPlan(chat.key)
                    }
                    .transition(calmPetMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
                if hasDockCards {
                    dockContent
                }
            }
            .padding(.horizontal, Ink.Space.page)
            .animation(petDockMotion, value: waiting?.id)
        }
    }

    @ViewBuilder
    private var dockContent: some View {
        let items = cards
        if items.count <= 1 || dockOpen {
            VStack(spacing: Ink.Space.s) {
                if items.count > 1 {
                    HStack {
                        Spacer()
                        Button {
                            Haptics.light()
                            withAnimation(Ink.Motion.settle) { dockOpen = false }
                        } label: {
                            Label("收起", systemImage: "chevron.down")
                                .font(.system(size: Ink.Size.small, weight: .medium))
                                .foregroundStyle(Ink.inkSoft)
                        }
                        .buttonStyle(TapStyle(grow: 8))
                    }
                }
                ForEach(items, id: \.self) { card in
                    dockCardView(card)
                }
            }
            .transition(.opacity)
        } else {
            ZStack(alignment: .top) {
                ForEach(Array(items.dropFirst().prefix(2).enumerated()), id: \.offset) { index, _ in
                    RoundedRectangle(cornerRadius: Ink.Radius.card, style: .continuous)
                        .fill(Ink.paperRaised)
                        .overlay(RoundedRectangle(cornerRadius: Ink.Radius.card, style: .continuous).strokeBorder(Ink.rule))
                        .frame(height: 40)
                        .scaleEffect(x: 1 - 0.05 * CGFloat(index + 1), y: 1, anchor: .top)
                        .opacity(1 - 0.25 * Double(index + 1))
                        .offset(y: -6 * CGFloat(index + 1))
                }
                dockCardView(items[0])
            }
            .padding(.top, 12)
            .overlay(alignment: .top) {
                Color.clear
                    .frame(height: 16)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        Haptics.light()
                        withAnimation(Ink.Motion.settle) { dockOpen = true }
                    }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel("展开另外 \(items.count - 1) 条")
            }
            .transition(.opacity)
        }
    }

    @ViewBuilder
    private func dockCardView(_ card: ChatPage.DockCard) -> some View {
        switch card {
        case .waiting:
            if let waiting {
                let canAnswerInline = InlineApprovalPolicy.canAnswer(
                    answerable: waiting.answerable != false,
                    forced: waiting.forced == true,
                    tool: waiting.toolName,
                    hasCode: waiting.detail?.code?.isEmpty == false
                )
                let forceSheetFallback = (cardBudget?.approval == .sheetFallbackOnly) || !canAnswerInline
                if forceSheetFallback {
                    Button {
                        Haptics.grab()
                        onPresentApproval(waiting)
                    } label: {
                        HStack(spacing: Ink.Space.m) {
                            Image(systemName: "seal").foregroundStyle(Ink.warn)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(Words.t("候印 · \(waiting.tool ?? "要你同意")"))
                                    .font(.system(size: Ink.Size.sub, weight: .semibold))
                                    .foregroundStyle(Ink.ink)
                                if let reason = waiting.reason {
                                    Text(reason).font(Ink.footnote).foregroundStyle(Ink.inkSoft).lineLimit(1)
                                }
                            }
                            Spacer(minLength: 0)
                            Text(Words.t("去落印"))
                                .font(.system(size: Ink.Size.small, weight: .semibold))
                                .foregroundStyle(Ink.accent)
                        }
                        .padding(Ink.Space.m)
                        .paperCard()
                    }
                    .buttonStyle(PressStyle())
                    .transition(calmPetMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                } else {
                    let approvalCap: CGFloat? = {
                        if case .inline(let maxH) = cardBudget?.approval { return maxH }
                        return nil
                    }()
                    InlineApproval(
                        approval: waiting,
                        team: team,
                        name: team.bots.first { $0.id == waiting.botId }?.name ?? bot.name
                    ) {
                        onPresentApproval(waiting)
                    }
                    .frame(maxHeight: approvalCap)
                    .id(waiting.id)
                    .transition(calmPetMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
        case .roam:
            RoamSlip(browser: team.browser) {
                typing.wrappedValue = false
                roaming = true
            }
        case .working:
            if let words = liveWords {
                WorkingBar(
                    words: words,
                    icon: liveIcon,
                    tools: team.toolCount[chat.key] ?? 0,
                    since: workTimer.since ?? Date(),
                    free: Grant.Preset.current == .free
                ) {
                    followState.following = true
                    onToEnd()
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        case .away:
            ChatAwayCardView(team: team, awayState: awayState)
        }
    }
}

private struct ChatDictationProblemView: View {
    let dictationSlot: ChatDictationSlot

    var body: some View {
        if let dictation = dictationSlot.instance {
            ChatActiveDictationProblemView(dictation: dictation)
        }
    }
}

private struct ChatActiveDictationProblemView: View {
    @ObservedObject var dictation: Dictation

    var body: some View {
        if let problem = dictation.problem {
            Text(problem)
                .font(Ink.footnote)
                .foregroundStyle(Ink.stop)
                .padding(.horizontal, Ink.Space.page)
                .onTapGesture { dictation.problem = nil }
        }
    }
}

private struct ChatComposerMainCard: View {
    let chat: ChatModel
    let team: TeamModel
    let bot: BotInfo
    let dictationSlot: ChatDictationSlot
    let draftState: ChatDraft
    let notice: ChatComposerNotice
    let contextMetrics: ChatContextMetrics
    let largeText: Bool
    let confirmStop: Bool
    let typing: Binding<Bool>

    @Binding var usageOpen: Bool
    @Binding var thinkingOverlayOpen: Bool
    @Binding var attaching: Bool
    @Binding var askingStop: Bool
    @Binding var detailOpen: Bool
    @Binding var editing: String?
    @Binding var quote: String?
    @Binding var photos: [Data]
    @Binding var files: [String]
    var importingFileCount: Int = 0

    let onPasteChange: (String, String) -> Void
    var onPasteImage: ((Data) -> Void)? = nil
    let onListen: () -> Void
    let onClearComposer: () -> Void
    let onRedoFrom: (String, String, [Data]) -> Bool
    var onReturnToLatest: () -> Void = {}
    let fileNote: () -> String
    let outgoingText: () -> String
    var onOpenPrompts: () -> Void = {}
    var onStartMultiSelect: () -> Void = {}

    private var baseComposing: Bool {
        typing.wrappedValue
            || draftState.hasText
            || !photos.isEmpty
            || !files.isEmpty
            || importingFileCount > 0
            || editing != nil
            || quote != nil
    }

    var body: some View {
        if let dictation = dictationSlot.instance {
            ChatActiveComposerMainCardContainer(dictation: dictation, baseComposing: baseComposing) { composing in
                cardBody(composing: composing)
            }
        } else {
            cardBody(composing: baseComposing)
        }
    }

    private func cardBody(composing: Bool) -> some View {
        let sidePadding = Ink.Space.page
        return VStack(alignment: .leading, spacing: Ink.Space.s) {
            ChatComposerQuoteBanner(quote: $quote)
            ChatComposerEditingBanner(editing: $editing, draftState: draftState)
            ChatComposerPhotosRow(photos: $photos)
            ChatComposerFilesRow(files: $files, importingCount: importingFileCount)
            ChatComposerSuggestionsView(
                draftState: draftState,
                chat: chat,
                team: team,
                files: $files,
                detailOpen: $detailOpen,
                onOpenPrompts: onOpenPrompts,
                onStartMultiSelect: onStartMultiSelect
            )
            ChatComposerAccessoryRow(
                chat: chat,
                team: team,
                bot: bot,
                dictationSlot: dictationSlot,
                draftState: draftState,
                notice: notice,
                contextMetrics: contextMetrics,
                largeText: largeText,
                confirmStop: confirmStop,
                typing: typing,
                usageOpen: $usageOpen,
                thinkingOverlayOpen: $thinkingOverlayOpen,
                attaching: $attaching,
                askingStop: $askingStop,
                editing: $editing,
                quote: $quote,
                photos: photos,
                files: files,
                importingFileCount: importingFileCount,
                onPasteChange: onPasteChange,
                onPasteImage: onPasteImage,
                onListen: onListen,
                onClearComposer: onClearComposer,
                onRedoFrom: onRedoFrom,
                onReturnToLatest: onReturnToLatest,
                fileNote: fileNote,
                outgoingText: outgoingText
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8 * ChatBarMetrics.scale)
        .padding(.vertical, 7 * ChatBarMetrics.scale)
        .frostedChatChrome(in: RoundedRectangle(cornerRadius: max(26 * ChatBarMetrics.scale, Ink.Radius.card), style: .continuous))
        .padding(.horizontal, sidePadding)
        .animation(ClioTransition.layoutAnimation, value: composing)
        .animation(ClioTransition.layoutAnimation, value: quote)
    }
}

private struct ChatActiveComposerMainCardContainer<Content: View>: View {
    @ObservedObject var dictation: Dictation
    let baseComposing: Bool
    @ViewBuilder let content: (Bool) -> Content

    var body: some View {
        content(baseComposing || dictation.listening || dictation.transcribing)
    }
}

private struct ChatComposerQuoteBanner: View {
    @Binding var quote: String?

    var body: some View {
        if let quote {
            HStack(alignment: .top, spacing: Ink.Space.s) {
                Rectangle().fill(Ink.accent).frame(width: 2)
                Text(quote).font(Ink.footnote).foregroundStyle(Ink.inkSoft).lineLimit(3)
                Spacer(minLength: 0)
                Button {
                    self.quote = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: Ink.Size.sub))
                        .foregroundStyle(Ink.inkFaint)
                }
                .buttonStyle(TapStyle(grow: 8))
                .accessibilityLabel("不引用了")
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, Ink.Space.xs)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }
}

private struct ChatComposerEditingBanner: View {
    @Binding var editing: String?
    let draftState: ChatDraft

    var body: some View {
        if editing != nil {
            HStack(spacing: Ink.Space.s) {
                Image(systemName: "pencil").font(.system(size: Ink.Size.small, weight: .semibold))
                Text("改了重发：之后的对话会重新来过").font(Ink.footnote)
                Spacer()
                Button(L.t("actions.cancel")) {
                    withAnimation(Ink.Motion.settle) {
                        editing = nil
                        draftState.text = ""
                    }
                }
                .font(Ink.footnote.weight(.semibold))
            }
            .foregroundStyle(Ink.accent)
            .padding(.top, Ink.Space.xs)
        }
    }
}

private struct ChatComposerPhotosRow: View {
    @Binding var photos: [Data]

    var body: some View {
        if !photos.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: Ink.Space.s) {
                    ForEach(Array(photos.enumerated()), id: \.offset) { index, data in
                        ZStack(alignment: .topTrailing) {
                            ChatComposerPhotoThumb(data: data)
                            Button {
                                withAnimation(Ink.Motion.settle) { _ = photos.remove(at: index) }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: Ink.Size.body))
                                    .foregroundStyle(Ink.paper, Ink.ink.opacity(0.6))
                            }
                            .accessibilityLabel("移除第 \(index + 1) 张照片")
                            .offset(x: 5, y: -5)
                        }
                    }
                }
                .padding(.top, 6)
            }
            .scrollIndicators(.hidden)
        }
    }
}

private struct ComposerPhotoThumbKey: Hashable, Sendable {
    let byteCount: Int
    let sampleHash: UInt64
    let pixelLimit: Int

    init(data: Data, pixelLimit: Int) {
        self.byteCount = data.count
        var hash: UInt64 = 14695981039346656037
        for byte in data.prefix(128) {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        for byte in data.suffix(128) {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        self.sampleHash = hash
        self.pixelLimit = pixelLimit
    }
}

private enum ComposerPhotoThumbCache {
    static let cache = BoundedLRUCache<ComposerPhotoThumbKey, UIImage>(countLimit: 32)
}

private struct ChatComposerPhotoThumb: View {
    let data: Data
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?

    private var pixelLimit: Int {
        max(1, Int((56 * max(1, displayScale)).rounded()))
    }

    private var cacheKey: ComposerPhotoThumbKey {
        ComposerPhotoThumbKey(data: data, pixelLimit: pixelLimit)
    }

    var body: some View {
        let shown = image ?? ComposerPhotoThumbCache.cache.get(cacheKey)
        Group {
            if let shown {
                Image(uiImage: shown).resizable().scaledToFill()
            } else {
                Ink.mine
            }
        }
        .frame(width: 56, height: 56)
        .clipShape(.rect(cornerRadius: Ink.Radius.small, style: .continuous))
        .task(id: cacheKey) {
            let key = cacheKey
            if let hit = ComposerPhotoThumbCache.cache.get(key) {
                if image !== hit { image = hit }
                return
            }
            let payload = data
            let maxPixel = key.pixelLimit
            let decoded: UIImage? = await Task.detached(priority: .userInitiated) {
                guard !Task.isCancelled else { return nil }
                return Self.decodeThumbnail(from: payload, maxPixelSize: maxPixel)
            }.value
            guard !Task.isCancelled, let decoded else { return }
            ComposerPhotoThumbCache.cache.set(decoded, for: key)
            image = decoded
        }
    }

    nonisolated private static func decodeThumbnail(from data: Data, maxPixelSize: Int) -> UIImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        if let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) {
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) {
                let raw = UIImage(cgImage: cgImage)
                return raw.preparingForDisplay() ?? raw
            }
        }
        guard let fallback = UIImage(data: data) else { return nil }
        return fallback.preparingForDisplay() ?? fallback
    }
}

private struct ChatComposerFilesRow: View {
    @Binding var files: [String]
    var importingCount: Int = 0
    @State private var reading: ChatPage.ReadingFile?

    var body: some View {
        if !files.isEmpty || importingCount > 0 {
            ScrollView(.horizontal) {
                HStack(spacing: Ink.Space.s) {
                    if importingCount > 0 {
                        HStack(spacing: Ink.Space.xs) {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(Ink.accent)
                            Text(L.format("chat.importingFiles", importingCount))
                                .font(.system(size: Ink.Size.small, weight: .medium))
                                .foregroundStyle(Ink.accent)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, Ink.Space.m)
                        .frame(height: 30)
                        .background(Ink.accentWash, in: Capsule(style: .continuous))
                        .accessibilityLabel(L.format("chat.importingFiles", importingCount))
                    }
                    ForEach(files, id: \.self) { path in
                        if PastedTextAttachment.path(path) {
                            HStack(spacing: Ink.Space.xs) {
                                PastedTextCard(path: path) {
                                    if let url = Workspace.resolve(path) {
                                        reading = ChatPage.ReadingFile(url: url)
                                    }
                                }
                                .frame(width: 200 * UIScale.factor)
                                Button {
                                    withAnimation(Ink.Motion.settle) { files.removeAll { $0 == path } }
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: Ink.Size.micro, weight: .bold))
                                        .foregroundStyle(Ink.inkSoft)
                                        .frame(width: Ink.Space.xxl, height: Ink.Space.xxl)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(L.t("pasteReader.remove"))
                            }
                        } else {
                            HStack(spacing: 4) {
                                Image(systemName: "doc")
                                    .font(.system(size: Ink.Size.small))
                                    .layoutPriority(1)
                                Text((path as NSString).lastPathComponent)
                                    .font(.system(size: Ink.Size.small, weight: .medium))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Button {
                                    withAnimation(Ink.Motion.settle) { files.removeAll { $0 == path } }
                                } label: {
                                    Image(systemName: "xmark").font(.system(size: Ink.Size.micro, weight: .bold))
                                }
                                .buttonStyle(TapStyle(grow: 8))
                                .layoutPriority(1)
                                .accessibilityLabel("移除文件：\((path as NSString).lastPathComponent)")
                            }
                            .foregroundStyle(Ink.ink)
                            .padding(.horizontal, Ink.Space.m)
                            .frame(height: 30)
                            .frame(maxWidth: 180 * UIScale.factor)
                            .background(Ink.mine, in: Capsule(style: .continuous))
                        }
                    }
                }
                .padding(.top, 6)
            }
            .scrollIndicators(.hidden)
            .sheet(item: $reading) { file in
                NavigationStack { StudyFile(url: file.url, showsDone: true) }
            }
        }
    }
}

private struct ChatComposerAccessoryRow: View {
    let chat: ChatModel
    @ObservedObject var team: TeamModel
    let bot: BotInfo
    let dictationSlot: ChatDictationSlot
    let draftState: ChatDraft
    let notice: ChatComposerNotice
    let contextMetrics: ChatContextMetrics
    let largeText: Bool
    let confirmStop: Bool
    let typing: Binding<Bool>

    @Binding var usageOpen: Bool
    @Binding var thinkingOverlayOpen: Bool
    @Binding var attaching: Bool
    @Binding var askingStop: Bool
    @Binding var editing: String?
    @Binding var quote: String?
    let photos: [Data]
    let files: [String]
    var importingFileCount: Int = 0

    let onPasteChange: (String, String) -> Void
    var onPasteImage: ((Data) -> Void)? = nil
    let onListen: () -> Void
    let onClearComposer: () -> Void
    let onRedoFrom: (String, String, [Data]) -> Bool
    var onReturnToLatest: () -> Void = {}
    let fileNote: () -> String
    let outgoingText: () -> String

    var body: some View {
        if let dictation = dictationSlot.instance {
            ChatActiveComposerAccessoryRow(
                dictation: dictation,
                chat: chat,
                team: team,
                bot: bot,
                dictationSlot: dictationSlot,
                draftState: draftState,
                notice: notice,
                contextMetrics: contextMetrics,
                largeText: largeText,
                confirmStop: confirmStop,
                typing: typing,
                usageOpen: $usageOpen,
                thinkingOverlayOpen: $thinkingOverlayOpen,
                attaching: $attaching,
                askingStop: $askingStop,
                editing: $editing,
                quote: $quote,
                photos: photos,
                files: files,
                importingFileCount: importingFileCount,
                onPasteChange: onPasteChange,
                onPasteImage: onPasteImage,
                onListen: onListen,
                onClearComposer: onClearComposer,
                onRedoFrom: onRedoFrom,
                onReturnToLatest: onReturnToLatest,
                fileNote: fileNote,
                outgoingText: outgoingText
            )
        } else {
            ChatComposerAccessoryCore(
                chat: chat,
                team: team,
                bot: bot,
                dictationSlot: dictationSlot,
                draftState: draftState,
                notice: notice,
                contextMetrics: contextMetrics,
                largeText: largeText,
                confirmStop: confirmStop,
                isDictating: false,
                typing: typing,
                usageOpen: $usageOpen,
                thinkingOverlayOpen: $thinkingOverlayOpen,
                attaching: $attaching,
                askingStop: $askingStop,
                editing: $editing,
                quote: $quote,
                photos: photos,
                files: files,
                importingFileCount: importingFileCount,
                onPasteChange: onPasteChange,
                onPasteImage: onPasteImage,
                onListen: onListen,
                onClearComposer: onClearComposer,
                onRedoFrom: onRedoFrom,
                onReturnToLatest: onReturnToLatest,
                fileNote: fileNote,
                outgoingText: outgoingText
            )
        }
    }
}

private struct ChatActiveComposerAccessoryRow: View {
    @ObservedObject var dictation: Dictation
    let chat: ChatModel
    @ObservedObject var team: TeamModel
    let bot: BotInfo
    let dictationSlot: ChatDictationSlot
    let draftState: ChatDraft
    let notice: ChatComposerNotice
    let contextMetrics: ChatContextMetrics
    let largeText: Bool
    let confirmStop: Bool
    let typing: Binding<Bool>

    @Binding var usageOpen: Bool
    @Binding var thinkingOverlayOpen: Bool
    @Binding var attaching: Bool
    @Binding var askingStop: Bool
    @Binding var editing: String?
    @Binding var quote: String?
    let photos: [Data]
    let files: [String]
    var importingFileCount: Int = 0

    let onPasteChange: (String, String) -> Void
    var onPasteImage: ((Data) -> Void)? = nil
    let onListen: () -> Void
    let onClearComposer: () -> Void
    let onRedoFrom: (String, String, [Data]) -> Bool
    var onReturnToLatest: () -> Void = {}
    let fileNote: () -> String
    let outgoingText: () -> String

    var body: some View {
        ChatComposerAccessoryCore(
            chat: chat,
            team: team,
            bot: bot,
            dictationSlot: dictationSlot,
            draftState: draftState,
            notice: notice,
            contextMetrics: contextMetrics,
            largeText: largeText,
            confirmStop: confirmStop,
            isDictating: dictation.listening || dictation.transcribing,
            typing: typing,
            usageOpen: $usageOpen,
            thinkingOverlayOpen: $thinkingOverlayOpen,
            attaching: $attaching,
            askingStop: $askingStop,
            editing: $editing,
            quote: $quote,
            photos: photos,
            files: files,
            importingFileCount: importingFileCount,
            onPasteChange: onPasteChange,
            onPasteImage: onPasteImage,
            onListen: onListen,
            onClearComposer: onClearComposer,
            onRedoFrom: onRedoFrom,
            onReturnToLatest: onReturnToLatest,
            fileNote: fileNote,
            outgoingText: outgoingText
        )
    }
}

private struct ChatComposerAccessoryCore: View {
    let chat: ChatModel
    @ObservedObject var team: TeamModel
    @ObservedObject private var hills = Hills.shared
    let bot: BotInfo
    let dictationSlot: ChatDictationSlot
    let draftState: ChatDraft
    let notice: ChatComposerNotice
    let contextMetrics: ChatContextMetrics
    let largeText: Bool
    let confirmStop: Bool
    let isDictating: Bool
    let typing: Binding<Bool>

    @Binding var usageOpen: Bool
    @Binding var thinkingOverlayOpen: Bool
    @Binding var attaching: Bool
    @Binding var askingStop: Bool
    @Binding var editing: String?
    @Binding var quote: String?
    let photos: [Data]
    let files: [String]
    var importingFileCount: Int = 0

    let onPasteChange: (String, String) -> Void
    var onPasteImage: ((Data) -> Void)? = nil
    let onListen: () -> Void
    let onClearComposer: () -> Void
    let onRedoFrom: (String, String, [Data]) -> Bool
    var onReturnToLatest: () -> Void = {}
    let fileNote: () -> String
    let outgoingText: () -> String

    private var composing: Bool {
        typing.wrappedValue
            || draftState.hasText
            || !photos.isEmpty
            || !files.isEmpty
            || importingFileCount > 0
            || editing != nil
            || quote != nil
            || isDictating
    }

    private var expanded: Bool {
        largeText || composing
    }

    var body: some View {
        ChatComposerAdaptiveLayout(
            expanded: expanded,
            horizontalSpacing: Ink.Space.s,
            verticalSpacing: Ink.Space.xs
        ) {
            ChatDraftFieldView(
                draftState: draftState,
                chat: chat,
                team: team,
                dictationSlot: dictationSlot,
                botName: bot.name,
                largeText: largeText,
                typing: typing,
                onPasteChange: onPasteChange,
                onPasteImage: onPasteImage
            )

            HStack(spacing: Ink.Space.s) {
                Button {
                    Haptics.light()
                    typing.wrappedValue = false
                    thinkingOverlayOpen = false
                    attaching = true
                } label: {
                    let lit = !photos.isEmpty || !files.isEmpty || importingFileCount > 0
                    Image(systemName: "plus")
                        .font(.system(size: ChatBarMetrics.iconFontSize, weight: .medium))
                        .foregroundStyle(lit ? Ink.accent : Ink.inkSoft)
                        .frame(width: ChatBarMetrics.controlHeight, height: ChatBarMetrics.controlHeight)
                        .background(lit ? Ink.accentWash : Color.clear, in: .circle)
                }
                .buttonStyle(PressStyle(haptic: false, grow: max(0, (44 - ChatBarMetrics.controlHeight) / 2)))
                .accessibilityLabel(Words.t("加照片、文件，或改这段絮语的设置"))
                if expanded, team.place(of: chat.key) != .desk || !hills.hosts.isEmpty {
                    ChatPlaceChipView(chatKey: chat.key, team: team, notice: notice)
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }

            HStack(spacing: Ink.Space.xs) {
                let ringShare = contextMetrics.estimate?.share ?? 0
                if ringShare >= 0.5 {
                    ChatContextRingButton(
                        contextMetrics: contextMetrics,
                        composing: composing
                    ) {
                        Haptics.light()
                        typing.wrappedValue = false
                        thinkingOverlayOpen = false
                        usageOpen = true
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }
                ChatThinkingGaugeButton(
                    chat: chat,
                    team: team,
                    bot: bot,
                    overlayOpen: $thinkingOverlayOpen
                )
                ChatActionButtonView(
                    chat: chat,
                    team: team,
                    dictationSlot: dictationSlot,
                    draftState: draftState,
                    confirmStop: confirmStop,
                    askingStop: $askingStop,
                    editing: $editing,
                    quote: $quote,
                    photos: photos,
                    files: files,
                    importingFileCount: importingFileCount,
                    fileNote: fileNote,
                    outgoingText: outgoingText,
                    onListen: onListen,
                    onClearComposer: onClearComposer,
                    onRedoFrom: onRedoFrom,
                    onReturnToLatest: onReturnToLatest
                )
            }
        }
        .animation(ClioTransition.shouldSimplifyMotion ? nil : Ink.Motion.settle, value: expanded)
    }
}

/// Minimal speedometer-dial thinking trigger sitting directly left of the send/mic button,
/// toggling `ChatPage`'s full-bleed frosted horizontal capsule slider without dismissing the keyboard.
private struct ChatThinkingGaugeButton: View {
    let chat: ChatModel
    @ObservedObject var team: TeamModel
    let bot: BotInfo
    @Binding var overlayOpen: Bool

    private var model: ThinkingSliderModel {
        ChatPage.thinkingSliderModel(in: chat, team: team, fallback: bot)
    }

    private var gaugeState: ThinkingDepthIndicator.GaugeState {
        let preview = team.thinkingDragPreview
        let proposed = overlayOpen && preview.chatKey == chat.key ? preview.selection : nil
        if let proposed, model.stops.contains(proposed) {
            return ThinkingDepthIndicator.gaugeState(offeredSelections: model.stops, savedSelection: proposed)
        }
        if model.blockedOff { return .unfulfilled }
        if let index = model.activeIndex {
            return ThinkingDepthIndicator.gaugeState(offeredSelections: model.stops, savedSelection: model.stops[index])
        }
        return .inheritDefault
    }

    var body: some View {
        if model.hasAdjustableStops || model.isUnfulfilled {
            let buttonSize = ChatBarMetrics.controlHeight
            Button {
                Haptics.tick(0.45)
                overlayOpen.toggle()
            } label: {
                ThinkingGaugeGlyph(
                    state: gaugeState,
                    highlighted: overlayOpen,
                    size: 20 * ChatBarMetrics.scale
                )
                .frame(width: buttonSize, height: buttonSize)
                .contentShape(Circle())
            }
            .buttonStyle(PressStyle(haptic: false, grow: max(0, (44 - buttonSize) / 2)))
            .accessibilityLabel(L.t("thinking.composerButton"))
            .accessibilityValue(model.headerTitle)
        }
    }
}

/// Top-level `ChatPage` overlay host connecting `TeamModel`'s live per-chat thinking state to
/// `CodexThinkingSliderOverlay` (zero bounce-back, live model stops, and page-scoped deduplicated disable probe).
struct ChatThinkingSliderOverlayHost: View {
    let chat: ChatModel
    @ObservedObject var team: TeamModel
    let bot: BotInfo
    @Binding var isOpen: Bool
    @Binding var probingModelKeys: Set<String>
    @Binding var probeNotesByModelKey: [String: String]

    private var model: ThinkingSliderModel {
        ChatPage.thinkingSliderModel(in: chat, team: team, fallback: bot)
    }

    private var canProbeDisable: Bool {
        team.canProbeThinkingDisable(in: chat.key, roomId: chat.roomId, fallback: bot)
    }

    private var activeModelKey: String {
        let speaker = ChatPage.speakerForModel(in: chat, team: team, fallback: bot)
        if let current = team.current(chat.key, bot: speaker) {
            return "\(current.endpoint.id)|\(current.model)"
        }
        return chat.key
    }

    private var activeModelLabel: String {
        let speaker = ChatPage.speakerForModel(in: chat, team: team, fallback: bot)
        if let current = team.current(chat.key, bot: speaker) {
            return current.endpoint.distinguishableDisplayName(for: current.model)
        }
        return L.t("settings.models")
    }

    private var isProbingActiveModel: Bool {
        probingModelKeys.contains(activeModelKey)
    }

    private var activeProbeNote: String? {
        probeNotesByModelKey[activeModelKey]
    }

    var body: some View {
        if model.hasAdjustableStops || model.isUnfulfilled {
            CodexThinkingSliderOverlay(
                model: model,
                modelLabel: activeModelLabel,
                canProbeDisable: canProbeDisable,
                isProbing: isProbingActiveModel,
                probeNote: activeProbeNote,
                onSelect: { next in
                    team.setThinkingSelection(next, in: chat.key)
                },
                onProbeDisable: runDisableProbe,
                onPreview: { selection in
                    let preview = team.thinkingDragPreview
                    if let selection {
                        preview.chatKey = chat.key
                        preview.selection = selection
                    } else if preview.chatKey == chat.key {
                        preview.chatKey = nil
                        preview.selection = nil
                    }
                },
                onDismiss: {
                    isOpen = false
                }
            )
            .id(activeModelKey)
        } else {
            Color.clear
                .onAppear { isOpen = false }
        }
    }

    private func runDisableProbe() {
        let modelKey = activeModelKey
        guard !probingModelKeys.contains(modelKey) else { return }
        probingModelKeys.insert(modelKey)
        probeNotesByModelKey.removeValue(forKey: modelKey)
        let chatKey = chat.key
        let roomId = chat.roomId
        let fallbackBot = bot
        let probingBinding = $probingModelKeys
        let notesBinding = $probeNotesByModelKey
        Task { @MainActor in
            let outcome = await team.probeDisableThinking(in: chatKey, roomId: roomId, fallback: fallbackBot)
            probingBinding.wrappedValue.remove(modelKey)
            notesBinding.wrappedValue[modelKey] = outcome.note
            if outcome.unlocked { Haptics.grab() }
        }
    }
}

/// Preserves exact `ChatDraftFieldView` (`ComposerUITextView`) structural identity while smoothly morphing
/// between a minimal 1-row idle pill (`+ | draft | mic`) and a full-width 2-row composing layout
/// (`draft` on top at 100% width; `+`, `✦ 思考`, and `send` along the bottom toolbar).
private struct ChatComposerAdaptiveLayout: Layout {
    let expanded: Bool
    let horizontalSpacing: CGFloat
    let verticalSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 3 else {
            return subviews.first?.sizeThatFits(proposal) ?? .zero
        }
        let draft = subviews[0]
        let leading = subviews[1]
        let trailing = subviews[2]

        let totalWidth: CGFloat
        if let w = proposal.width, w.isFinite, w > 0 {
            totalWidth = w
        } else {
            totalWidth = 320
        }
        let leadingSize = leading.sizeThatFits(.unspecified)
        let trailingSize = trailing.sizeThatFits(.unspecified)

        if expanded {
            let draftWidth = max(80, totalWidth - 12)
            let draftSize = draft.sizeThatFits(ProposedViewSize(width: draftWidth, height: nil))
            let row2Height = max(leadingSize.height, trailingSize.height)
            return CGSize(width: totalWidth, height: draftSize.height + verticalSpacing + row2Height)
        } else {
            let draftWidth = max(60, totalWidth - leadingSize.width - trailingSize.width - horizontalSpacing * 2)
            let draftSize = draft.sizeThatFits(ProposedViewSize(width: draftWidth, height: nil))
            let height = max(draftSize.height, max(leadingSize.height, trailingSize.height))
            return CGSize(width: totalWidth, height: height)
        }
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let draft = subviews[0]
        let leading = subviews[1]
        let trailing = subviews[2]

        let leadingSize = leading.sizeThatFits(.unspecified)
        let trailingSize = trailing.sizeThatFits(.unspecified)

        if expanded {
            let draftWidth = max(80, bounds.width - 12)
            let draftSize = draft.sizeThatFits(ProposedViewSize(width: draftWidth, height: nil))
            draft.place(
                at: CGPoint(x: bounds.minX + 6, y: bounds.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: draftWidth, height: draftSize.height)
            )
            let row2Top = bounds.minY + draftSize.height + verticalSpacing
            let row2Height = max(leadingSize.height, trailingSize.height)
            let row2MidY = row2Top + row2Height * 0.5
            let maxLeadingWidth = max(0, bounds.width - trailingSize.width - horizontalSpacing)
            leading.place(
                at: CGPoint(x: bounds.minX, y: row2MidY),
                anchor: .leading,
                proposal: ProposedViewSize(width: min(leadingSize.width, maxLeadingWidth), height: leadingSize.height)
            )
            trailing.place(
                at: CGPoint(x: bounds.maxX, y: row2MidY),
                anchor: .trailing,
                proposal: ProposedViewSize(width: trailingSize.width, height: trailingSize.height)
            )
        } else {
            let draftWidth = max(60, bounds.width - leadingSize.width - trailingSize.width - horizontalSpacing * 2)
            let draftSize = draft.sizeThatFits(ProposedViewSize(width: draftWidth, height: nil))
            let midY = bounds.midY
            leading.place(
                at: CGPoint(x: bounds.minX, y: midY),
                anchor: .leading,
                proposal: ProposedViewSize(width: leadingSize.width, height: leadingSize.height)
            )
            draft.place(
                at: CGPoint(x: bounds.minX + leadingSize.width + horizontalSpacing, y: midY),
                anchor: .leading,
                proposal: ProposedViewSize(width: draftWidth, height: draftSize.height)
            )
            trailing.place(
                at: CGPoint(x: bounds.maxX, y: midY),
                anchor: .trailing,
                proposal: ProposedViewSize(width: trailingSize.width, height: trailingSize.height)
            )
        }
    }
}

private struct ChatDraftFieldView: View {
    let draftState: ChatDraft
    let chat: ChatModel
    let team: TeamModel
    let dictationSlot: ChatDictationSlot
    let botName: String
    let largeText: Bool
    let typing: Binding<Bool>
    let onPasteChange: (String, String) -> Void
    var onPasteImage: ((Data) -> Void)? = nil

    var body: some View {
        if let dictation = dictationSlot.instance {
            ChatActiveDraftFieldView(
                dictation: dictation,
                draftState: draftState,
                chat: chat,
                team: team,
                botName: botName,
                largeText: largeText,
                typing: typing,
                onPasteChange: onPasteChange,
                onPasteImage: onPasteImage
            )
        } else {
            ChatDraftFieldCore(
                draftState: draftState,
                chat: chat,
                team: team,
                listening: false,
                transcribing: false,
                botName: botName,
                largeText: largeText,
                typing: typing,
                onPasteChange: onPasteChange,
                onPasteImage: onPasteImage
            )
        }
    }
}

private struct ChatActiveDraftFieldView: View {
    @ObservedObject var dictation: Dictation
    let draftState: ChatDraft
    let chat: ChatModel
    let team: TeamModel
    let botName: String
    let largeText: Bool
    let typing: Binding<Bool>
    let onPasteChange: (String, String) -> Void
    var onPasteImage: ((Data) -> Void)? = nil

    var body: some View {
        ChatDraftFieldCore(
            draftState: draftState,
            chat: chat,
            team: team,
            listening: dictation.listening,
            transcribing: dictation.transcribing,
            botName: botName,
            largeText: largeText,
            typing: typing,
            onPasteChange: onPasteChange,
            onPasteImage: onPasteImage
        )
    }
}

private struct ChatDraftFieldCore: View {
    let draftState: ChatDraft
    let chat: ChatModel
    let team: TeamModel
    let listening: Bool
    let transcribing: Bool
    let botName: String
    let largeText: Bool
    let typing: Binding<Bool>
    let onPasteChange: (String, String) -> Void
    var onPasteImage: ((Data) -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme

    private var working: Bool {
        team.workDetail(for: chat.key).words != nil || chat.hasStreaming
    }

    private var placeholder: String {
        if listening { return "正在听，说完点右边" }
        if transcribing { return "正在转写语音…" }
        if working { return "在做 · 可以直接插话" }
        return "同\(botName)说点什么…"
    }

    private var uiFont: UIFont {
        if largeText {
            return UIFont.preferredFont(forTextStyle: .body)
        }
        return UIFont.systemFont(ofSize: ChatBarMetrics.iconFontSize)
    }

    var body: some View {
        let traits = UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light)
        let inkColor = UIColor(Ink.ink).resolvedColor(with: traits)
        let placeholderColor = UIColor(Ink.inkSoft).resolvedColor(with: traits)
        let accentColor = UIColor(Ink.accent).resolvedColor(with: traits)
        ChatComposerTextView(
            text: Binding(get: { draftState.text }, set: { draftState.text = $0 }),
            placeholder: placeholder,
            font: uiFont,
            textColor: inkColor,
            placeholderColor: placeholderColor,
            tintColor: accentColor,
            minHeight: ChatBarMetrics.controlHeight,
            maxLines: largeText ? 4 : 6,
            isFocused: typing,
            accessibilityLabelText: "消息",
            onTextChange: { old, new in onPasteChange(old, new) },
            onPasteImage: onPasteImage
        )
        .id("chat-composer-text-field")
        .frame(maxWidth: .infinity, minHeight: ChatBarMetrics.controlHeight, alignment: .leading)
    }
}

private struct ChatContextRingButton: View {
    let contextMetrics: ChatContextMetrics
    let composing: Bool
    let onOpen: () -> Void

    var body: some View {
        let share = contextMetrics.estimate?.share ?? 0
        Button(action: onOpen) {
            ContextRing(share: share, showsNumber: !composing && share >= 0.5)
        }
        .buttonStyle(TapStyle())
        .accessibilityLabel("用量：下次请求约占上下文的 \(UsageSheet.percent(share))")
    }
}

private struct ChatActionButtonView: View {
    let chat: ChatModel
    @ObservedObject var team: TeamModel
    let dictationSlot: ChatDictationSlot
    let draftState: ChatDraft
    let confirmStop: Bool
    @Binding var askingStop: Bool
    @Binding var editing: String?
    @Binding var quote: String?
    let photos: [Data]
    let files: [String]
    var importingFileCount: Int = 0
    let fileNote: () -> String
    let outgoingText: () -> String
    let onListen: () -> Void
    let onClearComposer: () -> Void
    let onRedoFrom: (String, String, [Data]) -> Bool
    var onReturnToLatest: () -> Void = {}

    var body: some View {
        if let dictation = dictationSlot.instance {
            ChatActiveActionButtonView(
                dictation: dictation,
                chat: chat,
                team: team,
                draftState: draftState,
                confirmStop: confirmStop,
                askingStop: $askingStop,
                editing: $editing,
                quote: $quote,
                photos: photos,
                files: files,
                importingFileCount: importingFileCount,
                fileNote: fileNote,
                outgoingText: outgoingText,
                onListen: onListen,
                onClearComposer: onClearComposer,
                onRedoFrom: onRedoFrom,
                onReturnToLatest: onReturnToLatest
            )
        } else {
            ChatActionButtonCore(
                chat: chat,
                team: team,
                draftState: draftState,
                confirmStop: confirmStop,
                listening: false,
                transcribing: false,
                level: 0,
                askingStop: $askingStop,
                editing: $editing,
                quote: $quote,
                photos: photos,
                files: files,
                importingFileCount: importingFileCount,
                fileNote: fileNote,
                outgoingText: outgoingText,
                onStopDictation: {},
                onCancelDictation: {},
                onListen: onListen,
                onClearComposer: onClearComposer,
                onRedoFrom: onRedoFrom,
                onReturnToLatest: onReturnToLatest
            )
        }
    }
}

private struct ChatActiveActionButtonView: View {
    @ObservedObject var dictation: Dictation
    let chat: ChatModel
    @ObservedObject var team: TeamModel
    let draftState: ChatDraft
    let confirmStop: Bool
    @Binding var askingStop: Bool
    @Binding var editing: String?
    @Binding var quote: String?
    let photos: [Data]
    let files: [String]
    var importingFileCount: Int = 0
    let fileNote: () -> String
    let outgoingText: () -> String
    let onListen: () -> Void
    let onClearComposer: () -> Void
    let onRedoFrom: (String, String, [Data]) -> Bool
    var onReturnToLatest: () -> Void = {}

    var body: some View {
        ChatActionButtonCore(
            chat: chat,
            team: team,
            draftState: draftState,
            confirmStop: confirmStop,
            listening: dictation.listening,
            transcribing: dictation.transcribing,
            level: dictation.level,
            askingStop: $askingStop,
            editing: $editing,
            quote: $quote,
            photos: photos,
            files: files,
            importingFileCount: importingFileCount,
            fileNote: fileNote,
            outgoingText: outgoingText,
            onStopDictation: { dictation.stop() },
            onCancelDictation: { dictation.cancel() },
            onListen: onListen,
            onClearComposer: onClearComposer,
            onRedoFrom: onRedoFrom,
            onReturnToLatest: onReturnToLatest
        )
    }
}

private struct ChatActionButtonCore: View {
    let chat: ChatModel
    @ObservedObject var team: TeamModel
    let draftState: ChatDraft
    let confirmStop: Bool
    let listening: Bool
    let transcribing: Bool
    let level: CGFloat
    @Binding var askingStop: Bool
    @Binding var editing: String?
    @Binding var quote: String?
    let photos: [Data]
    let files: [String]
    var importingFileCount: Int = 0
    let fileNote: () -> String
    let outgoingText: () -> String
    let onStopDictation: () -> Void
    let onCancelDictation: () -> Void
    let onListen: () -> Void
    let onClearComposer: () -> Void
    let onRedoFrom: (String, String, [Data]) -> Bool
    var onReturnToLatest: () -> Void = {}

    private var working: Bool {
        team.workDetail(for: chat.key).words != nil || chat.hasStreaming
    }

    private var sendingBlocked: Bool {
        team.phase != .demo && !team.canAcceptInput(for: chat.key)
    }

    private var canSend: Bool {
        draftState.hasSendableText || !photos.isEmpty || !files.isEmpty
    }

    var body: some View {
        let mode: Int
        let symbol: String
        let fill: Color
        let label: String
        if listening {
            mode = 0; symbol = "waveform"; fill = Ink.stop; label = "说完了"
        } else if transcribing {
            mode = 4; symbol = "ellipsis"; fill = Ink.accentWash; label = L.t("voiceSettings.cancelTranscribe")
        } else if working && !canSend {
            mode = 1; symbol = "stop.fill"; fill = Ink.ink; label = "让它停下"
        } else if canSend {
            mode = 2; symbol = "arrow.up"; fill = Ink.accent; label = working ? "插话" : "发送"
        } else {
            mode = 3; symbol = "mic"; fill = .clear; label = "说话"
        }
        let action = Button {
            switch mode {
            case 0:
                Haptics.light()
                onStopDictation()
            case 4:
                Haptics.light()
                onCancelDictation()
            case 1:
                if confirmStop {
                    Haptics.light()
                    askingStop = true
                } else {
                    Haptics.lock()
                    chat.stop()
                }
            case 2:
                guard !sendingBlocked else { return }
                if importingFileCount > 0 {
                    Haptics.light()
                    ToastCenter.shared.show(
                        L.format("chat.importingFiles", importingFileCount),
                        symbol: "arrow.down.doc",
                        tint: Ink.accent,
                        dedupeKey: "chat.import.wait",
                        duration: 2.0
                    )
                    return
                }
                Haptics.grab()
                let accepted: Bool
                if let editing {
                    accepted = onRedoFrom(editing, draftState.text + fileNote(), photos)
                    if accepted { self.editing = nil }
                } else if let quote {
                    let quoted = quote.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n")
                    accepted = chat.send(quoted + "\n\n" + draftState.text + fileNote(), photos: photos)
                    if accepted { self.quote = nil }
                } else if working {
                    accepted = chat.interject(outgoingText(), photos: photos)
                } else {
                    accepted = chat.send(outgoingText(), photos: photos)
                }
                if accepted { onClearComposer() }
            default:
                onListen()
            }
        } label: {
            ZStack {
                if mode == 0 {
                    Circle().fill(Ink.stop.opacity(0.25)).scaleEffect(1 + level * 0.6)
                }
                if mode == 4 {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Ink.accent)
                        .frame(width: ChatBarMetrics.controlHeight, height: ChatBarMetrics.controlHeight)
                        .background(fill, in: .circle)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: ChatBarMetrics.titleFontSize, weight: mode == 3 ? .medium : .bold))
                        .foregroundStyle(mode == 3 ? Ink.inkSoft : Ink.paper)
                        .contentTransition(.symbolEffect(.replace))
                        .symbolEffect(.variableColor.iterative, isActive: mode == 0)
                        .frame(width: ChatBarMetrics.controlHeight, height: ChatBarMetrics.controlHeight)
                        .background(fill, in: .circle)
                }
            }
            .frame(width: ChatBarMetrics.controlHeight, height: ChatBarMetrics.controlHeight)
            .opacity(mode == 2 && sendingBlocked ? 0.45 : 1)
        }
        .disabled(mode == 2 && sendingBlocked)
        .buttonStyle(PressStyle(haptic: false, grow: max(0, (44 - ChatBarMetrics.controlHeight) / 2)))
        .animation(ClioTransition.shouldSimplifyMotion ? nil : Ink.Motion.press, value: mode)
        .accessibilityLabel(label)
        .contextMenu {
            if working && canSend && !sendingBlocked && importingFileCount == 0 && editing == nil && quote == nil {
                Button("插话：这一步做完就递给它", systemImage: "text.bubble") {
                    if chat.interject(outgoingText(), photos: photos) { onClearComposer() }
                }
                Button("中断并发送", systemImage: "bolt") {
                    Haptics.thud()
                    if chat.sendNow(outgoingText(), photos: photos) {
                        onClearComposer()
                        onReturnToLatest()
                    }
                }
                Button("排队：这轮做完再发", systemImage: "tray") {
                    if chat.send(outgoingText(), photos: photos) { onClearComposer() }
                }
            }
        }
        return HStack(spacing: Ink.Space.xs) {
            if working && Grant.Preset.current == .free {
                ChatFreeModeBadge()
            }
            action
        }
    }
}

private struct ChatDockedJumpOverlaySlot: View {
    let chatKey: String
    @ObservedObject var team: TeamModel
    @ObservedObject var asker: Asker
    let chrome: ChatChrome
    let petPerch: PetPerch
    let inHistory: Bool
    let followState: ChatFollowState
    var useNegativeOffset: Bool = true
    var onJumpHitRectChanged: ((CGRect) -> Void)? = nil
    let onLatest: () -> Void

    private var hasInlineAsk: Bool {
        guard let current = asker.current, current.inline,
              current.chat == nil || current.chat == chatKey else { return false }
        return team.isWorking(chatKey)
    }

    private var hasPendingApproval: Bool {
        team.approvals.contains { $0.chat == chatKey }
    }

    var body: some View {
        ChatFloatingJumpOverlay(
            chrome: chrome,
            petPerch: petPerch,
            inHistory: inHistory,
            following: followState.following,
            suppressed: hasInlineAsk || hasPendingApproval,
            useNegativeOffset: useNegativeOffset,
            onJumpHitRectChanged: onJumpHitRectChanged,
            onLatest: onLatest
        )
        .padding(.horizontal, Ink.Space.page)
    }
}

private struct ChatImmersiveBottomBar: View {
    let chat: ChatModel
    @ObservedObject var team: TeamModel
    let chrome: ChatChrome
    let confirmStop: Bool
    @Binding var askingStop: Bool
    let onRestore: () -> Void
    let onLatest: () -> Void

    private var working: Bool {
        team.workDetail(for: chat.key).words != nil || chat.hasStreaming
    }

    var body: some View {
        let fabSize = ChatBarMetrics.jumpSize
        HStack(spacing: Ink.Space.xs) {
            if working {
                if Grant.Preset.current == .free {
                    ChatFreeModeBadge()
                }
                Button {
                    if confirmStop {
                        Haptics.light()
                        askingStop = true
                    } else {
                        Haptics.lock()
                        chat.stop()
                    }
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: ChatBarMetrics.subTitleFontSize, weight: .semibold))
                        .foregroundStyle(Ink.stop)
                        .frame(width: fabSize, height: fabSize)
                        .frostedChatChrome(in: Circle())
                        .contentShape(Circle())
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle(haptic: false))
                .accessibilityLabel(L.t("chat.stopGenerating"))
            }

            Button {
                Haptics.light()
                onRestore()
                onLatest()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: ChatBarMetrics.titleFontSize, weight: .semibold))
                    .foregroundStyle(Ink.ink)
                    .frame(width: fabSize, height: fabSize)
                    .frostedChatChrome(in: Circle())
                    .contentShape(Circle())
                    .overlay(alignment: .topTrailing) {
                        if chrome.unreadCount > 0 {
                            ChatUnreadBadge(count: chrome.unreadCount)
                        }
                    }
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle(haptic: false))
            .accessibilityLabel(
                chrome.unreadCount > 0
                    ? "\(L.t("chat.latest"))，\(chrome.unreadCount)"
                    : L.t("chat.latest")
            )
            .accessibilityAction(named: L.t("chat.restoreControls")) {
                Haptics.selection()
                onRestore()
            }
        }
    }
}
