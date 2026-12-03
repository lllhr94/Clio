import Foundation

/// Normalized positions and timing for the small status glyph. It has no dependency on the chat clock or layout.
enum ChatSignalNetwork {
    enum Mode: CaseIterable {
        case waiting, preparing, branching, writing, approval

        var period: TimeInterval {
            switch self {
            case .waiting: 1.64
            case .preparing: 1.50
            case .branching: 1.42
            case .writing: 1.26
            case .approval: 0
            }
        }

        fileprivate var activeNodes: [Int] {
            switch self {
            case .waiting: [0]
            case .preparing: [2, 3]
            case .branching: [3, 5, 6]
            case .writing: [5, 6]
            case .approval: [3]
            }
        }
    }

    struct Trail {
        let tail: CGPoint
        let head: CGPoint
        let intensity: CGFloat
        let moving: Bool
    }

    struct Frame {
        let charge: [CGFloat]
        let trails: [Trail]
    }

    /// Two inputs, three intermediate nodes, and two outputs. The stagger keeps the branches distinct at 28 pt.
    static let nodes: [CGPoint] = [
        .init(x: 0.14, y: 0.40), .init(x: 0.23, y: 0.73),
        .init(x: 0.46, y: 0.17), .init(x: 0.46, y: 0.47), .init(x: 0.51, y: 0.81),
        .init(x: 0.82, y: 0.29), .init(x: 0.84, y: 0.64),
    ]
    static let links = [(0, 2), (0, 3), (1, 3), (1, 4), (2, 5), (3, 5), (3, 6), (4, 6)]

    private struct Signal {
        let from: Int
        let to: Int
        let start: TimeInterval
        let strength: CGFloat

        init(_ from: Int, _ to: Int, _ start: TimeInterval, _ strength: CGFloat = 1) {
            self.from = from
            self.to = to
            self.start = start
            self.strength = strength
        }
    }

    private static let hop: TimeInterval = 0.34
    private static let wait: [Signal] = [.init(0, 3, 0, 0.84), .init(1, 3, 0.30, 0.68)]
    private static let prepare: [Signal] = [
        .init(0, 2, 0), .init(1, 3, 0.14, 0.92), .init(1, 4, 0.29, 0.7),
        .init(2, 5, hop, 0.68),
    ]
    private static let branch: [Signal] = [
        .init(0, 3, 0), .init(3, 5, hop), .init(3, 6, hop + 0.07),
        .init(1, 4, 0.16, 0.7), .init(4, 6, hop + 0.16, 0.7),
    ]
    private static let write: [Signal] = [
        .init(0, 2, 0), .init(2, 5, hop), .init(1, 4, 0.18, 0.8), .init(4, 6, hop + 0.18),
    ]

    static func frame(_ mode: Mode, time: TimeInterval?) -> Frame {
        var charge = Array(repeating: CGFloat.zero, count: nodes.count)
        guard let time, mode != .approval else {
            for index in mode.activeNodes { charge[index] = 0.75 }
            return Frame(charge: charge, trails: [])
        }

        let remainder = time.truncatingRemainder(dividingBy: mode.period)
        let localTime = remainder < 0 ? remainder + mode.period : remainder
        if mode == .waiting {
            let breath = (1 + cos(2 * .pi * localTime / mode.period)) / 2
            charge[0] = 0.12 + 0.18 * CGFloat(breath)
        }
        let signals: [Signal]
        switch mode {
        case .waiting: signals = wait
        case .preparing: signals = prepare
        case .branching: signals = branch
        case .writing: signals = write
        case .approval: signals = []
        }
        var trails: [Trail] = []
        for signal in signals {
            let progress = CGFloat((localTime - signal.start) / hop)
            let departure = max(0, 1 - abs(progress) / 0.40)
            let arrival = progress < 1 ? max(0, (progress - 0.84) / 0.16) : max(0, 1 - (progress - 1) / 0.64)
            charge[signal.from] = max(charge[signal.from], departure * signal.strength)
            charge[signal.to] = max(charge[signal.to], arrival * signal.strength)

            let trailLength: CGFloat = 0.52
            guard progress > 0, progress < 1 + trailLength else { continue }
            let head = min(1, progress)
            let tail = max(0, progress - trailLength)
            let fade = min(1, progress * 9, (1 + trailLength - progress) / trailLength)
            let from = nodes[signal.from]
            let to = nodes[signal.to]
            trails.append(Trail(
                tail: interpolate(from, to, fraction: tail),
                head: interpolate(from, to, fraction: head),
                intensity: fade * signal.strength,
                moving: progress < 1
            ))
        }
        return Frame(charge: charge, trails: trails)
    }

    private static func interpolate(_ from: CGPoint, _ to: CGPoint, fraction: CGFloat) -> CGPoint {
        CGPoint(x: from.x + (to.x - from.x) * fraction, y: from.y + (to.y - from.y) * fraction)
    }
}
