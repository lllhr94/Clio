import SwiftUI

struct ChatWorkFeedback: Equatable {
    enum Phase: Equatable {
        case preparing, waiting, waitingLong, waitingRetry, search, read, tool, writing, approval, reconnecting, interjected
        case toolWriting(characters: Int)

        static func tool(_ name: String) -> Self {
            switch name {
            case "web_search", "web_fetch", "browser_open", "weather": return .search
            case "read_file", "read_pdf", "load_image": return .read
            default: return .tool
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
            case .interjected: L.t("chatWork.interjected")
            case .toolWriting(let characters):
                characters > 0 ? L.format("chatWork.toolWritingAmount", characters) : L.t("chatWork.toolWriting")
            }
        }

        fileprivate var signalMode: ChatSignalNetwork.Mode {
            switch self {
            case .preparing, .interjected: .preparing
            case .waiting, .waitingLong, .waitingRetry, .reconnecting: .waiting
            case .search, .read, .tool: .branching
            case .writing, .toolWriting: .writing
            case .approval: .approval
            }
        }
    }

    let owner: String
    let phase: Phase
}

@MainActor @Observable
final class ChatWorkFeedbackVisibility {
    var isVisible = false
}

struct ChatWorkFeedbackView: View {
    let phase: ChatWorkFeedback.Phase
    let reduced: Bool
    var visibility: ChatWorkFeedbackVisibility? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var inScrollViewport = false

    static var rowHeight: CGFloat {
        max(Ink.Bar.height, Ink.Size.small * 2.8 + Ink.Space.xs)
    }

    var body: some View {
        if let visibility {
            status(visible: visibility.isVisible)
        } else {
            status(visible: inScrollViewport)
                .onScrollVisibilityChange(threshold: 0.05) { inScrollViewport = $0 }
        }
    }

    private func status(visible: Bool) -> some View {
        let mode = phase.signalMode
        return HStack(spacing: Ink.Space.s) {
            Group {
                if let interval = frameInterval(visible: visible) {
                    TimelineView(.animation(minimumInterval: interval)) { context in
                        network(mode, time: context.date.timeIntervalSinceReferenceDate)
                    }
                } else {
                    network(mode, time: nil)
                }
            }
            .frame(width: Ink.Space.xl + Ink.Space.xs, height: Ink.Space.xl + Ink.Space.xs)
            .accessibilityHidden(true)
            Text(phase.label)
                .font(Ink.footnote)
                .foregroundStyle(Ink.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, Ink.Space.page)
        .frame(maxWidth: .infinity, minHeight: Self.rowHeight, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func frameInterval(visible: Bool) -> TimeInterval? {
        guard visible, scenePhase == .active, !reduced, !reduceMotion, phase != .approval else { return nil }
        switch RuntimeBudgetGovernor.shared.snapshot.tier {
        case .full: return 1.0 / 30
        case .conserve: return 1.0 / 18
        case .critical: return nil
        }
    }

    private func network(_ mode: ChatSignalNetwork.Mode, time: TimeInterval?) -> some View {
        let pigment = mode == .approval ? Ink.warn : Ink.accent
        let quietLink = Ink.inkSoft.opacity(0.37)
        let quietNode = Ink.inkSoft.opacity(0.59)
        return Canvas { context, size in
            let unit = min(size.width, size.height)
            let frame = ChatSignalNetwork.frame(mode, time: time)
            func point(_ position: CGPoint) -> CGPoint {
                CGPoint(x: position.x * unit, y: position.y * unit)
            }
            func dot(_ center: CGPoint, radius: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
            }
            let nodes = ChatSignalNetwork.nodes.map(point)
            let links = Path { path in
                for (from, to) in ChatSignalNetwork.links {
                    path.move(to: nodes[from])
                    path.addLine(to: nodes[to])
                }
            }
            context.stroke(links, with: .color(quietLink), style: StrokeStyle(lineWidth: unit * 0.035, lineCap: .round))
            for trail in frame.trails {
                let tail = point(trail.tail)
                let head = point(trail.head)
                let ink = pigment.opacity(trail.intensity)
                let line = Path { path in
                    path.move(to: tail)
                    path.addLine(to: head)
                }
                context.stroke(line, with: .linearGradient(
                    Gradient(colors: [ink.opacity(0.15), ink]), startPoint: tail, endPoint: head
                ), style: StrokeStyle(lineWidth: unit * 0.066, lineCap: .round))
                if trail.moving {
                    context.fill(dot(head, radius: unit * 0.061), with: .color(ink))
                }
            }
            for (index, node) in nodes.enumerated() {
                let charge = frame.charge[index]
                let radius = unit * (0.051 + charge * 0.037)
                context.fill(dot(node, radius: unit * 0.051), with: .color(quietNode))
                if charge > 0 {
                    context.fill(dot(node, radius: radius + unit * 0.055), with: .color(pigment.opacity(charge * 0.17)))
                    context.fill(dot(node, radius: radius), with: .color(pigment.opacity(charge)))
                }
            }
        }
    }
}
