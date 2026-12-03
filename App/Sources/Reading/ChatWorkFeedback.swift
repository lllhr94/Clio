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
    }

    let owner: String
    let phase: Phase
}

struct ChatWorkFeedbackView: View {
    let phase: ChatWorkFeedback.Phase
    let reduced: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static var rowHeight: CGFloat {
        max(Ink.Bar.height, Ink.Size.small * 2.8 + Ink.Space.xs)
    }

    var body: some View {
        HStack(spacing: Ink.Space.s) {
            TimelineView(.animation(minimumInterval: 1.0 / 20,
                                    paused: reduced || reduceMotion || phase == .approval)) { context in
                nodes(time: reduced || reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate)
            }
            .frame(width: Ink.Size.title, height: Ink.Size.title)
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

    private func nodes(time: Double) -> some View {
        Canvas { context, size in
            let points = [
                CGPoint(x: size.width * 0.16, y: size.height * 0.54),
                CGPoint(x: size.width * 0.45, y: size.height * 0.30),
                CGPoint(x: size.width * 0.45, y: size.height * 0.76),
                CGPoint(x: size.width * 0.82, y: size.height * 0.52)
            ]
            var links = Path()
            for (start, end) in [(0, 1), (0, 2), (1, 3), (2, 3)] {
                links.move(to: points[start])
                links.addLine(to: points[end])
            }
            context.stroke(links, with: .color(Ink.inkSoft.opacity(0.35)), lineWidth: 0.8)
            let order: [Int]
            switch phase {
            case .search, .read, .tool: order = [0, 1, 3, 2]
            case .writing, .toolWriting: order = [0, 1, 2, 3]
            case .approval: order = [1]
            default: order = [1, 0, 2, 3]
            }
            let step = Int((time / 0.24).truncatingRemainder(dividingBy: Double(order.count)))
            for (index, point) in points.enumerated() {
                let active = index == order[step]
                let radius = size.width * (active ? 0.10 : 0.065)
                let dot = Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius,
                                               width: radius * 2, height: radius * 2))
                context.fill(dot, with: .color(active ? (phase == .approval ? Ink.warn : Ink.accent) : Ink.inkFaint))
            }
        }
    }
}
