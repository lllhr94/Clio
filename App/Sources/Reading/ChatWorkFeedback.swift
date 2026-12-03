import Observation
import SwiftUI
import UIKit

/// Single-layer coordinator ensuring at most ONE active ink-orb status row appears in the chat at any moment:
/// live thinking / live tool steps / idle folding absorb the orb directly into their leading icon instead of
/// stacking a redundant second orb row underneath.
enum ChatWorkOrbHost: Equatable {
    case none
    case liveThinking(ChatWorkFeedback?)
    case liveSteps(lineID: String, ChatWorkFeedback?)
    case standalone(ChatWorkFeedback)
    case liveFolding

    static func resolve(
        rows: [ChatLine],
        workFeedback: ChatWorkFeedback?,
        isCompressing: Bool,
        streamPulse: String,
        streamReasoning: String,
        working: Bool,
        hasStreaming: Bool,
        historyInView: Bool,
        ownerPresentInChat: Bool = false
    ) -> Self {
        guard !historyInView else { return .none }
        let ownedFeedback: ChatWorkFeedback? = {
            guard let feedback = workFeedback,
                  ownerPresentInChat || rows.contains(where: { $0.id == feedback.owner }) else { return nil }
            return feedback
        }()

        // Terminal outcomes (.complete / .stopped / .error) settle briefly on their own row after work ends.
        if let feedback = ownedFeedback, feedback.phase.orbMode.isTerminal {
            return .standalone(feedback)
        }

        let activeLiveThinking = !streamReasoning.isEmpty && !hasStreaming && working
        let liveStepsID: String? = (!hasStreaming && rows.last?.kind == .steps && rows.last?.live == true)
            ? rows.last?.id
            : nil

        // Urgent notices (.approval / .reconnecting) win: attach to live steps if present, otherwise standalone.
        if let feedback = ownedFeedback, feedback.phase.isUrgentNotice {
            if let liveStepsID {
                return .liveSteps(lineID: liveStepsID, feedback)
            }
            return .standalone(feedback)
        }

        // Large tool argument composition (.toolWriting) supersedes prior reasoning once tool call authoring begins.
        if let feedback = ownedFeedback, case .toolWriting = feedback.phase, !hasStreaming {
            if let liveStepsID {
                return .liveSteps(lineID: liveStepsID, feedback)
            }
            return .standalone(feedback)
        }

        // Active live thinking absorbs the orb directly into its header.
        if activeLiveThinking {
            return .liveThinking(ownedFeedback)
        }

        // Active live tool steps absorb the orb directly into the step summary row.
        if let liveStepsID {
            return .liveSteps(lineID: liveStepsID, ownedFeedback)
        }

        // While live inner pulse is writing (before prose begins), avoid stacking "waiting for model" beneath it.
        if !streamPulse.isEmpty && !hasStreaming && working {
            return .none
        }

        // Standalone orb only during empty waiting gaps (preparing / waiting / toolWriting / interjected).
        if let feedback = ownedFeedback, !hasStreaming {
            return .standalone(feedback)
        }

        // Background context folding only shows when the turn itself isn't already occupying a live status row.
        if isCompressing, !working, !hasStreaming {
            return .liveFolding
        }

        return .none
    }
}

/// Cells hosting a native `ChatWorkOrbSurface` participate in unified scroll/window visibility pausing.
@MainActor
protocol ChatOrbHostingCell: AnyObject {
    func setOrbVisible(_ visible: Bool)
}

struct ChatWorkFeedback: Equatable {
    enum Phase: Equatable {
        case preparing, waiting, waitingLong, waitingRetry
        case thinking, betweenSteps
        case search, browse, read, look, write, shell, code, remote
        case weather, schedule, memory, mail, draw, health, skill, connector, connecting, tool
        case toolWriting(characters: Int)
        case writing, approval, reconnecting, interjected, organizing
        case complete, stopped, error

        static func tool(_ name: String) -> Self {
            switch name {
            case "web_search", "search_docs":
                return .search
            case "web_read", "open_link":
                return .browse
            case "read_file", "read_pdf", "list_dir", "glob", "grep", "drive_search", "drive_read", "clipboard_read":
                return .read
            case "view_image", "photo_text", "photos_recent", "photos_save":
                return .look
            case "write_file", "edit_file", "desk_delete", "make_document", "clipboard_write":
                return .write
            case "shell":
                return .shell
            case "run_js":
                return .code
            case "ssh_run", "ssh_add_host":
                return .remote
            case "weather", "where_am_i", "place_lookup":
                return .weather
            case "calendar_events", "calendar_add", "reminders", "reminder_add",
                 "schedule_task", "scheduled_tasks", "cancel_task", "message_later":
                return .schedule
            case "remember", "forget", "recall", "search_history", "record_experience", "recall_experience":
                return .memory
            case "gmail_search", "gmail_read", "gmail_draft", "gmail_send", "contacts_search", "contacts_add":
                return .mail
            case "generate_image":
                return .draw
            case "steps", "device_status":
                return .health
            case "use_skill", "update_plan":
                return .skill
            case "ask_companion":
                return .connecting
            case "vault_list", "ask_user":
                return .connector
            default:
                if name.hasPrefix("browser_") { return .browse }
                if name.hasPrefix("den_") { return .shell }
                if name.hasPrefix("ssh_") || name.hasPrefix("hill_") { return .remote }
                if name.hasPrefix("health_") { return .health }
                if name.hasPrefix("mcp_") { return .connector }
                if name.hasPrefix("desk_") { return .write }
                return .tool
            }
        }

        /// Fallback classification from a localized step label (e.g. "搜索：重庆天气", "终端：ls") when no tool name is cached.
        static func fromStepLabel(_ label: String?) -> Self {
            guard let label, !label.isEmpty else { return .tool }
            let prefix = label.split(separator: "：", maxSplits: 1).first.map(String.init) ?? label
            switch Trace.icon(for: prefix) {
            case "magnifyingglass": return .search
            case "globe": return .browse
            case "terminal": return .shell
            case "mountain.2": return .remote
            case "calendar", "bell": return .schedule
            case "bookmark": return .memory
            case "envelope": return .mail
            case "photo": return .look
            case "paintbrush": return .draw
            case "cloud.sun": return .weather
            case "figure.walk", "heart": return .health
            case "list.bullet": return .skill
            case "person.2": return .connecting
            default: break
            }
            if prefix.contains("搜") { return .search }
            if prefix.contains("浏览") || prefix.contains("网页") { return .browse }
            if prefix.contains("天气") || prefix.contains("地点") { return .weather }
            if prefix.contains("终端") || prefix.contains("命令") { return .shell }
            if prefix.contains("远程") || prefix.contains("SSH") { return .remote }
            if prefix.contains("日历") || prefix.contains("提醒") || prefix.contains("定时") { return .schedule }
            if prefix.contains("记忆") { return .memory }
            if prefix.contains("邮件") || prefix.contains("通讯录") { return .mail }
            if prefix.contains("相册") || prefix.contains("看图") { return .look }
            if prefix.contains("画") || prefix.contains("绘图") { return .draw }
            if prefix.contains("步数") || prefix.contains("健康") || prefix.contains("手机") { return .health }
            if prefix.contains("技能") || prefix.contains("计划") { return .skill }
            if prefix.contains("同伴") { return .connecting }
            if prefix.contains("读") || prefix.contains("翻看") || prefix.contains("找") { return .read }
            if prefix.contains("写") || prefix.contains("改") || prefix.contains("删") { return .write }
            if label.contains("：读 ") || label.contains("：翻看 ") || label.contains("：找 ") || label.contains("：搜 ") { return .read }
            if label.contains("：写 ") || label.contains("：改 ") { return .write }
            return .tool
        }

        var isUrgentNotice: Bool {
            self == .approval || self == .reconnecting
        }

        var isToolActivity: Bool {
            switch self {
            case .search, .browse, .read, .look, .write, .shell, .code, .remote,
                 .weather, .schedule, .memory, .mail, .draw, .health, .skill,
                 .connector, .connecting, .tool:
                return true
            default:
                return false
            }
        }

        var orbMode: ChatWorkOrbMotion.Mode {
            switch self {
            case .waiting, .waitingLong, .waitingRetry, .betweenSteps:
                return .waiting
            case .preparing, .thinking, .interjected, .memory, .skill:
                return .thinking
            case .search, .browse, .look, .weather:
                return .searching
            case .read, .shell, .code, .schedule, .health, .tool, .organizing:
                return .working
            case .writing, .write, .draw, .toolWriting:
                return .writing
            case .connecting, .connector, .remote, .mail, .reconnecting:
                return .connecting
            case .approval:
                return .approval
            case .complete:
                return .complete
            case .stopped:
                return .stopped
            case .error:
                return .error
            }
        }

        var toneKey: String {
            switch self {
            case .preparing: return "chatWork.preparing"
            case .waiting: return "chatWork.waiting"
            case .waitingLong: return "chatWork.waitingLong"
            case .waitingRetry: return "chatWork.waitingRetry"
            case .thinking: return "chatWork.thinking"
            case .betweenSteps: return "chatWork.betweenSteps"
            case .search: return "chatWork.search"
            case .browse: return "chatWork.browse"
            case .read: return "chatWork.read"
            case .look: return "chatWork.look"
            case .write: return "chatWork.write"
            case .shell: return "chatWork.shell"
            case .code: return "chatWork.code"
            case .remote: return "chatWork.remote"
            case .weather: return "chatWork.weather"
            case .schedule: return "chatWork.schedule"
            case .memory: return "chatWork.memory"
            case .mail: return "chatWork.mail"
            case .draw: return "chatWork.draw"
            case .health: return "chatWork.health"
            case .skill: return "chatWork.skill"
            case .connector: return "chatWork.connector"
            case .connecting: return "chatWork.connecting"
            case .tool: return "chatWork.tool"
            case .toolWriting(let characters):
                return characters > 0 ? "chatWork.toolWritingAmount" : "chatWork.toolWriting"
            case .writing: return "chatWork.writing"
            case .approval: return "chatWork.approval"
            case .reconnecting: return "chatWork.reconnecting"
            case .interjected: return "chatWork.interjected"
            case .organizing: return "chatWork.organizing"
            case .complete: return "chatWork.complete"
            case .stopped: return "chatWork.stopped"
            case .error: return "chatWork.error"
            }
        }

        var variantCount: Int {
            ChatWorkFeedback.variants(for: toneKey).count
        }

        var label: String {
            label(seed: 0)
        }

        func label(seed: Int) -> String {
            switch self {
            case .toolWriting(let characters) where characters > 0:
                let template = ChatWorkFeedback.pickPhrase(key: "chatWork.toolWritingAmount", seed: seed)
                return String(format: template, characters)
            default:
                return ChatWorkFeedback.pickPhrase(key: toneKey, seed: seed)
            }
        }
    }

    let owner: String
    let phase: Phase

    /// Stable FNV-1a seed so a given message + phase + step picks one consistent playful phrase without flicker.
    static func stableSeed(owner: String, salt: String = "", step: Int = 0) -> Int {
        var hash: UInt64 = 14695981039346656037
        for byte in owner.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        for byte in salt.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        hash ^= UInt64(bitPattern: Int64(step)) &* 0x9E3779B97F4A7C15
        return Int(hash & 0x7FFF_FFFF)
    }

    static func variants(for key: String) -> [String] {
        let raw = L.t(key)
        let parts = raw.split(separator: "|", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? [raw] : parts
    }

    static func pickPhrase(key: String, seed: Int) -> String {
        let pool = variants(for: key)
        guard pool.count > 1 else { return pool[0] }
        let positive = seed == Int.min ? 0 : abs(seed)
        return pool[positive % pool.count]
    }

    func label(step: Int = 0, rotation: Int = 0) -> String {
        let seed = Self.stableSeed(owner: owner, salt: phase.toneKey, step: step) &+ rotation
        return phase.label(seed: seed)
    }

    /// Lively single-line heading for active streaming thinking; gently advances every ~360 characters without timers.
    static func thinkingHeader(characterCount: Int, owner: String?) -> String {
        let bucket = max(0, characterCount) / 360
        let seed = stableSeed(owner: owner ?? "thinking", salt: Phase.thinking.toneKey, step: bucket)
        let phrase = Phase.thinking.label(seed: seed)
        return "\(phrase) · \(characterCount) 字"
    }

    /// Lively single-line label for background context folding when idle.
    static func organizingLabel(seed: String = "folding") -> String {
        Phase.organizing.label(seed: stableSeed(owner: seed, salt: Phase.organizing.toneKey))
    }

    /// Unified single-line caption for an active live `.steps` row so the step count, playful verb, and concrete target
    /// live harmoniously beside the native ink orb without needing a second row below.
    static func liveStepSummary(line: ChatLine, feedback: ChatWorkFeedback?) -> String {
        let stepCount = line.tools.count
        let owner = feedback?.owner ?? line.id
        let phase = feedback?.phase ?? Phase.fromStepLabel(line.tools.last)

        // Urgent/meta phases (approval, reconnecting, writing tool args, waiting between steps, interjected)
        // take priority over the previous step's label so the user always sees what is actually happening right now.
        if !phase.isToolActivity {
            let phrase = phase.label(seed: stableSeed(owner: owner, salt: phase.toneKey, step: stepCount))
            if stepCount > 0 {
                return "第 \(stepCount) 步 · \(phrase)"
            }
            return phrase
        }

        let phrase = phase.label(seed: stableSeed(owner: owner, salt: phase.toneKey, step: stepCount))
        let target = concreteTarget(from: line.tools.last, phase: phase)
        if let target, !target.isEmpty {
            if stepCount > 1 {
                return "第 \(stepCount) 步 · \(phrase) · \(target)"
            }
            return "\(phrase) · \(target)"
        }
        if stepCount > 1 {
            return "第 \(stepCount) 步 · \(phrase)"
        }
        return phrase
    }

    private static func concreteTarget(from rawLabel: String?, phase: Phase) -> String? {
        guard let rawLabel else { return nil }
        let localized = Words.t(rawLabel)
        let parts = localized.split(separator: "：", maxSplits: 1).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard parts.count == 2 else { return nil }
        var detail = parts[1]
        guard !detail.isEmpty, detail != "看看在哪", detail != "翻看", detail != "读", detail != "看看状态" else { return nil }
        let redundantPrefixes: [String]
        switch phase {
        case .read: redundantPrefixes = ["读 ", "翻看 ", "找 ", "搜 "]
        case .write: redundantPrefixes = ["写 ", "改 ", "删 ", "新建 "]
        case .look: redundantPrefixes = ["看图 ", "翻最近的"]
        case .search: redundantPrefixes = ["搜 ", "查 "]
        case .weather: redundantPrefixes = ["查 ", "看看 "]
        default: redundantPrefixes = []
        }
        for prefix in redundantPrefixes where detail.hasPrefix(prefix) {
            let trimmed = String(detail.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { detail = trimmed }
            break
        }
        return detail.isEmpty ? nil : detail
    }
}

struct ChatWorkFeedbackView: View {
    let phase: ChatWorkFeedback.Phase
    let reduced: Bool
    var owner: String = ""
    var collectionVisible: Bool? = nil
    var horizontalPadding: CGFloat? = nil
    @State private var scrollVisible = false
    @State private var rotationOffset = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static var rowHeight: CGFloat {
        max(Ink.Bar.height, Ink.Size.small * 2.8 + Ink.Space.xs)
    }

    private var rotationTaskKey: String {
        let activeVisible = collectionVisible ?? scrollVisible
        let tier = RuntimeBudgetGovernor.shared.snapshot.tier
        let staticOrb = reduced || Ink.Motion.prefersReduced(reduceMotion) || tier == .critical
        return "\(owner)|\(phase.toneKey)|\(activeVisible)|\(staticOrb)"
    }

    var body: some View {
        let mode = phase.orbMode
        let tier = RuntimeBudgetGovernor.shared.snapshot.tier
        let staticOrb = reduced || Ink.Motion.prefersReduced(reduceMotion) || tier == .critical
        let fps = staticOrb ? 0 : (tier == .conserve ? 18 : 30)
        let size = Ink.Space.xl + Ink.Space.xs
        let visibleNow = collectionVisible ?? scrollVisible
        let seed = ChatWorkFeedback.stableSeed(owner: owner, salt: phase.toneKey) &+ rotationOffset
        let caption = phase.label(seed: seed)
        HStack(spacing: Ink.Space.s) {
            ChatWorkOrbView(mode: mode, tint: mode.pigment, visible: visibleNow, framesPerSecond: fps)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
            Text(caption)
                .font(Ink.footnote)
                .foregroundStyle(Ink.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(.opacity)
        }
        .padding(.horizontal, horizontalPadding ?? Ink.Space.page)
        .frame(maxWidth: .infinity, minHeight: Self.rowHeight, alignment: .leading)
        .accessibilityElement(children: .combine)
        .onScrollVisibilityChange(threshold: 0.01) { visible in
            if collectionVisible == nil { scrollVisible = visible }
        }
        .task(id: rotationTaskKey) {
            rotationOffset = 0
            let isVisible = collectionVisible ?? scrollVisible
            let isStatic = reduced || Ink.Motion.prefersReduced(reduceMotion) || RuntimeBudgetGovernor.shared.snapshot.tier == .critical
            guard isVisible, !isStatic, !phase.orbMode.isTerminal, phase.variantCount > 1 else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(5500)) } catch { return }
                guard !Task.isCancelled else { return }
                withAnimation(Ink.Motion.quick) {
                    rotationOffset &+= 1
                }
            }
        }
    }
}

/// Keep a single host through phase updates so its particles can move to their next positions.
final class ChatWorkStatusCell: UICollectionViewCell, ChatOrbHostingCell {
    static let reuseID = "ChatWorkStatus"

    @MainActor @Observable
    fileprivate final class Presentation {
        var feedback: ChatWorkFeedback?
        var reduced = false
        var visible = false
    }

    private struct Content: View {
        let presentation: Presentation

        var body: some View {
            if let feedback = presentation.feedback {
                ChatWorkFeedbackView(
                    phase: feedback.phase,
                    reduced: presentation.reduced,
                    owner: feedback.owner,
                    collectionVisible: presentation.visible
                )
                .id(feedback.owner)
            }
        }
    }

    private let presentation = Presentation()

    override init(frame: CGRect) {
        super.init(frame: frame)
        let state = presentation
        contentConfiguration = UIHostingConfiguration { Content(presentation: state) }.margins(.all, 0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ feedback: ChatWorkFeedback?, reduced: Bool) {
        if presentation.feedback != feedback { presentation.feedback = feedback }
        if presentation.reduced != reduced { presentation.reduced = reduced }
    }

    func setVisible(_ visible: Bool) {
        if presentation.visible != visible { presentation.visible = visible }
    }

    func setOrbVisible(_ visible: Bool) {
        setVisible(visible)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        setVisible(false)
        presentation.feedback = nil
    }
}
