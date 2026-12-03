import Observation
import SwiftUI
import UIKit

struct ChatWorkFeedback: Equatable {
    enum Phase: Equatable {
        case preparing, waiting, waitingLong, waitingRetry, search, read, tool, writing, approval, reconnecting, interjected
        case toolWriting(characters: Int)
        case connecting, complete, stopped, error

        static func tool(_ name: String) -> Self {
            switch name {
            case "web_search", "web_read", "browser_open", "browser_read", "search_docs", "weather": return .search
            case "read_file", "read_pdf", "view_image": return .read
            case "ask_companion": return .connecting
            default: return .tool
            }
        }

        var orbMode: ChatWorkOrbMotion.Mode {
            switch self {
            case .waiting, .waitingLong, .waitingRetry: .waiting
            case .preparing, .interjected: .thinking
            case .search: .searching
            case .read, .tool: .working
            case .writing, .toolWriting: .writing
            case .connecting, .reconnecting: .connecting
            case .approval: .approval
            case .complete: .complete
            case .stopped: .stopped
            case .error: .error
            }
        }

        var label: String {
            switch self {
            case .preparing: L.t("chatWork.preparing")
            case .waiting: L.t("chatWork.waiting")
            case .waitingLong: L.t("chatWork.waitingLong")
            case .waitingRetry: L.t("chatWork.waitingRetry")
            case .search: L.t("chatWork.search")
            case .read: L.t("chatWork.read")
            case .tool: L.t("chatWork.tool")
            case .writing: L.t("chatWork.writing")
            case .approval: L.t("chatWork.approval")
            case .reconnecting: L.t("chatWork.reconnecting")
            case .connecting: L.t("chatWork.connecting")
            case .complete: L.t("chatWork.complete")
            case .stopped: L.t("chatWork.stopped")
            case .error: L.t("chatWork.error")
            case .interjected: L.t("chatWork.interjected")
            case .toolWriting(let characters):
                characters > 0 ? L.format("chatWork.toolWritingAmount", characters) : L.t("chatWork.toolWriting")
            }
        }
    }

    let owner: String
    let phase: Phase
}

struct ChatWorkFeedbackView: View {
    let phase: ChatWorkFeedback.Phase
    let reduced: Bool
    var collectionVisible: Bool? = nil
    @State private var scrollVisible = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static var rowHeight: CGFloat {
        max(Ink.Bar.height, Ink.Size.small * 2.8 + Ink.Space.xs)
    }

    var body: some View {
        let mode = phase.orbMode
        let tier = RuntimeBudgetGovernor.shared.snapshot.tier
        let staticOrb = reduced || reduceMotion || tier == .critical
        let fps = staticOrb ? 0 : (tier == .conserve ? 18 : 30)
        let size = Ink.Space.xl + Ink.Space.xs
        HStack(spacing: Ink.Space.s) {
            ChatWorkOrbView(mode: mode, tint: mode.pigment, visible: collectionVisible ?? scrollVisible, framesPerSecond: fps)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
            Text(phase.label)
                .font(Ink.footnote)
                .foregroundStyle(Ink.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, Ink.Space.page)
        .frame(maxWidth: .infinity, minHeight: Self.rowHeight, alignment: .leading)
        .accessibilityElement(children: .combine)
        .onScrollVisibilityChange(threshold: 0.01) { visible in
            if collectionVisible == nil { scrollVisible = visible }
        }
    }
}

/// Keep a single host through phase updates so its particles can move to their next positions.
final class ChatWorkStatusCell: UICollectionViewCell {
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
                ChatWorkFeedbackView(phase: feedback.phase, reduced: presentation.reduced,
                                     collectionVisible: presentation.visible)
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

    override func prepareForReuse() {
        super.prepareForReuse()
        setVisible(false)
        presentation.feedback = nil
    }
}
