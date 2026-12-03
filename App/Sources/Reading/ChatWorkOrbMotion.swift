import Foundation

/// The approved orb shapes share the same particles in a unit sphere. Projection and paint use a square unit canvas.
struct ChatWorkOrbMotion {
    enum Mode: CaseIterable {
        case waiting, thinking, searching, working, writing, connecting, approval, complete, stopped, error

        var isTerminal: Bool {
            self == .complete || self == .stopped || self == .error
        }
    }

    struct Particle {
        var position: SIMD3<Double>
        var opacity: Double
        var radius: Double
        var light: Double

        mutating func move(toward target: Self, by amount: Double) {
            position += (target.position - position) * amount
            opacity += (target.opacity - opacity) * amount
            radius += (target.radius - radius) * amount
            light += (target.light - light) * amount
        }
    }

    struct Projection {
        let point: CGPoint
        let depth: Double
        let radius: Double
        let opacity: Double
        let light: Double

        init(_ particle: Particle) {
            let z = particle.position.z
            depth = Self.unit((z + 1) * 0.5)
            let scale = 0.417 / (1 - 0.17 * z)
            point = CGPoint(x: 0.5 + scale * particle.position.x, y: 0.5 + scale * particle.position.y)
            radius = particle.radius * (0.61 + 0.64 * depth)
            opacity = particle.opacity * (0.28 + 0.72 * pow(depth, 1.25))
            light = particle.light
        }

        private static func unit(_ value: Double) -> Double { min(1, max(0, value)) }
    }

    struct Link {
        let from: Int
        let to: Int
        var strength: Double
        var opacity: Double = 0
        var pulses = false
    }

    private struct Seed {
        let index: Int
        let latitude: Double
        let longitude: Double
        let row: Double
        let y: Double
        let jitter: Double
        let phase: Double
        let grain: Double
    }

    private struct Rotation {
        let cy: Double
        let sy: Double
        let cx: Double
        let sx: Double

        init(tilt: Double, yaw: Double) {
            cy = cos(yaw)
            sy = sin(yaw)
            cx = cos(tilt)
            sx = sin(tilt)
        }

        func apply(_ x: Double, _ y: Double, _ z: Double) -> SIMD3<Double> {
            let forward = z * cy - x * sy
            return SIMD3(x * cy + z * sy, y * cx - forward * sx, y * sx + forward * cx)
        }

        func sphere(_ y: Double, _ longitude: Double, _ radius: Double,
                    opacity: Double, grain: Double, light: Double) -> Particle {
            let band = radius * sqrt(max(0, 1 - y * y))
            return Particle(position: apply(band * cos(longitude), y * radius, band * sin(longitude)),
                            opacity: opacity, radius: grain, light: light)
        }
    }

    static let morphDuration = 1.24
    private static let count = 120
    private static let nodeCount = 22
    private static let turn = 2 * Double.pi
    private static let goldenAngle = Double.pi * (3 - sqrt(5.0))
    private static let seeds = (0..<count).map { index in
        let row = Double(index / 15)
        return Seed(index: index, latitude: cos((row + 0.57) * .pi / 8.1),
                    longitude: Double(index % 15) / 15 * turn, row: row,
                    y: 1 - 2 * ((Double(index) + 0.5) / Double(count)),
                    jitter: hash(index, 1), phase: hash(index, 3) * turn,
                    grain: 0.009 + hash(index, 4) * 0.010)
    }

    private(set) var mode: Mode
    private(set) var particles: [Particle] = []
    private(set) var links: [Link] = []
    private(set) var scanOpacity = 0.0
    private(set) var time = 0.74
    private var age = morphDuration
    private var nextLinkRefresh = 0.0

    var needsFrame: Bool { !mode.isTerminal || age < Self.morphDuration }

    init(mode: Mode) {
        self.mode = mode
        settle()
    }

    mutating func change(to next: Mode) {
        guard mode != next else { return }
        mode = next
        age = 0
        nextLinkRefresh = 0
    }

    mutating func replayReveal() {
        age = 0
        nextLinkRefresh = 0
    }

    mutating func settle() {
        age = Self.morphDuration
        let rotation = orientation
        for seed in Self.seeds {
            let point = target(seed, rotation: rotation)
            if seed.index < particles.count { particles[seed.index] = point }
            else { particles.append(point) }
        }
        scanOpacity = mode == .searching ? 1 : 0
        links.removeAll(keepingCapacity: true)
        if mode == .connecting {
            refreshLinks()
            for index in links.indices { links[index].opacity = links[index].strength }
        }
    }

    mutating func advance(by seconds: Double) {
        guard needsFrame else { return }
        let dt = min(0.06, max(0, seconds))
        time += dt
        age += dt
        if !needsFrame { settle(); return }

        let amount = 1 - exp(-dt * 7.4)
        let rotation = orientation
        for seed in Self.seeds {
            let point = target(seed, rotation: rotation)
            particles[seed.index].move(toward: point, by: amount)
        }
        let scanTarget = mode == .searching ? 1.0 : 0.0
        scanOpacity += (scanTarget - scanOpacity) * amount
        if mode == .connecting, time >= nextLinkRefresh { refreshLinks() }
        for index in links.indices {
            let link = links[index]
            let goal = mode == .connecting ? link.strength : 0
            let fade = 1 - exp(-dt * (goal > link.opacity ? 6.7 : 4.5))
            links[index].opacity += (goal - link.opacity) * fade
        }
        let connecting = mode == .connecting
        links.removeAll { (!connecting || $0.strength == 0) && $0.opacity < 0.008 }
    }

    func scanPoint(_ index: Int) -> Projection {
        let latitude = 0.30 + Double(index) / 26 * (.pi - 0.60)
        let span = 0.94 * sin(latitude)
        let angle = time * 2.20
        let position = SIMD3(span * sin(angle), 0.94 * cos(latitude), span * cos(angle))
        return Projection(Particle(position: position, opacity: 1, radius: 0.009, light: 1))
    }

    private var orientation: Rotation {
        switch mode {
        case .waiting: Rotation(tilt: 0.20, yaw: 0.19 * sin(time * 0.64))
        case .thinking: Rotation(tilt: 0.34, yaw: time * 0.43)
        case .searching: Rotation(tilt: 0.23, yaw: time * 0.66)
        case .working: Rotation(tilt: 0.53, yaw: time * 0.51)
        case .writing: Rotation(tilt: 0.27, yaw: time * 0.48)
        case .connecting: Rotation(tilt: 0.28, yaw: time * 0.52)
        default: Rotation(tilt: 0, yaw: 0)
        }
    }

    private func target(_ seed: Seed, rotation: Rotation) -> Particle {
        let i = seed.index, fraction = Double(i), grain = seed.grain
        let turn = Self.turn, golden = Self.goldenAngle
        switch mode {
        case .waiting:
            let outer = i < 72
            let progress = outer ? fraction / 72 : (fraction - 72) / 48
            let angle = turn * progress + time * (outer ? 0.34 : -0.44)
            let breath = sin(time * 1.8)
            let radius = outer ? 0.89 + 0.057 * breath : 0.58 - 0.071 * breath
            let sheen = Self.wave(angle * 2 - time * (outer ? 1.15 : -1.35))
            let position = rotation.apply(radius * cos(angle), radius * sin(angle), 0.038 * sin(3 * angle + seed.phase))
            return Particle(position: position,
                            opacity: (outer ? 0.78 : 0.62) + 0.16 * sheen,
                            radius: grain * (1.06 + 0.16 * sheen),
                            light: (outer ? 0.44 : 0.56) + 0.30 * sheen)
        case .thinking:
            let direction = Int(seed.row).isMultiple(of: 2) ? -1.0 : 1.0
            let angle = seed.longitude + direction * (time * 0.53 + 0.15 * sin(time * 1.17))
            let shimmer = Self.wave(angle + seed.phase * 0.26)
            return rotation.sphere(seed.latitude, angle, 0.94,
                                   opacity: 0.72 + 0.22 * Self.wave(seed.row * 0.80 - time * 1.65),
                                   grain: grain * (1.06 + 0.16 * shimmer),
                                   light: 0.36 + 0.54 * shimmer)
        case .searching:
            var point = rotation.sphere(seed.y, fraction * golden, 0.94, opacity: 0.34, grain: grain, light: 0)
            let longitude = atan2(point.position.x, point.position.z)
            let shine = pow(max(0, cos(longitude - time * 2.20)), 16)
            point.opacity += 0.59 * shine
            point.radius *= 1 + 0.54 * shine
            point.light = 0.17 + 0.83 * shine
            return point
        case .working:
            let arm = Double(i % 3) / 3
            let progress = Double(i / 3) / 39
            let y = -0.92 + progress * 1.84 + 0.034 * sin(time * 2.9 + seed.phase)
            let twist = turn * (arm + 0.97 * progress) + time * (1.11 + 0.48 * cos(progress * turn))
            let pulse = Self.wave(twist - time * 2.8)
            return rotation.sphere(y, twist, 0.91 + 0.08 * sin(twist * 2), opacity: 0.44 + 0.46 * pulse,
                                   grain: grain * (1 + 0.36 * pulse), light: 0.35 + 0.65 * pulse)
        case .writing:
            let angle = fraction * golden + 0.15 * sin(time * 1.7 + seed.phase * 0.33)
            let ripple = sin(2.22 * angle + seed.y * 3.2 - time * 3.9)
            let radius = 0.94 + 0.165 * ripple * sqrt(1 - seed.y * seed.y)
            let crest = max(0, ripple) * max(0, ripple)
            return rotation.sphere(seed.y, angle, radius, opacity: 0.38 + 0.52 * crest,
                                   grain: grain * (1 + 0.41 * crest), light: 0.19 + 0.81 * crest)
        case .connecting:
            if i < Self.nodeCount {
                let y = 0.91 - (fraction + 0.5) / Double(Self.nodeCount) * 1.82 + 0.12 * sin(time * 1.13 + seed.phase)
                let radius = 0.69 + seed.jitter * 0.14 + 0.035 * sin(time * 1.31 + seed.phase)
                let angle = fraction * golden + time * (0.22 + seed.jitter * 0.23)
                return rotation.sphere(y, angle, radius, opacity: 0.86, grain: 0.017 + 0.007 * seed.jitter, light: 0.90)
            }
            let dustIndex = Double(i - Self.nodeCount)
            let y = 1 - 2 * (dustIndex + 0.5) / Double(Self.count - Self.nodeCount)
            let dustRotation = Rotation(tilt: 0.27, yaw: time * 0.68)
            let radius = 0.97 + 0.023 * sin(time * 1.9 + seed.phase)
            return dustRotation.sphere(y, dustIndex * golden, radius, opacity: 0.34 + 0.15 * seed.jitter,
                                       grain: grain, light: 0.11)
        case .approval:
            if i < 94 {
                let angle = Double(i % 2) * .pi + 0.22 + Double(i / 2) / 46 * (.pi - 0.44)
                let radius = 0.84 + 0.027 * sin(time * 1.8)
                return Particle(position: SIMD3(radius * cos(angle), radius * sin(angle), 0.12 + 0.06 * cos(angle)),
                                opacity: 0.53, radius: 0.010 + grain * 0.31, light: 0.75)
            }
            let n = i - 94
            let x = n.isMultiple(of: 2) ? -0.13 : 0.13
            return Particle(position: SIMD3(x, (Double(n / 2) - 5.5) * 0.045, 0.31),
                            opacity: 0.75, radius: 0.022, light: 1)
        case .complete, .stopped, .error:
            return terminal(seed)
        }
    }

    private func terminal(_ seed: Seed) -> Particle {
        let rimCount = 84
        let n = seed.index - rimCount
        if n < 0 {
            // All rim particles span an entire turn, including the upper-right quadrant of the error ring.
            let angle = Self.turn * (Double(seed.index) + 0.5) / Double(rimCount)
            let spread = mode == .error ? (seed.jitter - 0.5) * 0.084 : 0
            let spring = needsFrame ? sin(age * 6.4) * exp(-age * 3.6) * 0.06 : 0
            let radius = 0.79 + spread + spring
            func shape(_ value: Double) -> Double {
                mode == .stopped ? copysign(pow(abs(value), 0.62), value) : value
            }
            return Particle(position: SIMD3(radius * shape(cos(angle)), radius * shape(sin(angle)), 0.14),
                            opacity: mode == .stopped ? 0.68 : 0.51,
                            radius: seed.grain * (mode == .stopped ? 0.96 : 0.88),
                            light: mode == .stopped ? 0.62 : 0.73)
        }
        switch mode {
        case .complete:
            let progress = (Double(n) + 0.5) / Double(Self.count - rimCount)
            let down = min(1, progress / 0.38), up = max(0, (progress - 0.38) / 0.62)
            let point = SIMD3(-0.34 + 0.24 * down + 0.47 * up, 0.01 + 0.22 * down - 0.51 * up, 0.32)
            return Particle(position: point, opacity: 0.91, radius: 0.015 + seed.grain * 0.22, light: 1)
        case .stopped:
            return Particle(position: SIMD3((Double(n % 6) - 2.5) * 0.086, (Double(n / 6) - 2.5) * 0.086, 0.30),
                            opacity: 0.80, radius: 0.015, light: 0.94)
        default:
            if n < 26 {
                let x = n.isMultiple(of: 2) ? -0.023 : 0.023
                return Particle(position: SIMD3(x, -0.38 + Double(n / 2) * 0.036, 0.34),
                                opacity: 0.80, radius: 0.015, light: 1)
            }
            let dot = n - 26
            return Particle(position: SIMD3(Double(dot % 3 - 1) * 0.036, 0.30 + Double(dot / 3) * 0.034, 0.34),
                            opacity: dot == 9 ? 0 : 0.80, radius: 0.015, light: 1)
        }
    }

    private mutating func refreshLinks() {
        let join = 0.68 * 0.68, leave = 0.86 * 0.86
        var slots = 18
        var pairs: [Int: Int] = [:]
        for index in links.indices {
            let link = links[index]
            pairs[link.from * Self.nodeCount + link.to] = index
            let distance = squaredDistance(link.from, link.to)
            if link.strength > 0, distance < leave {
                links[index].strength = Self.linkStrength(distance, limit: leave)
                slots -= 1
            } else {
                links[index].strength = 0
            }
        }

        if slots > 0 {
            var candidates: [(from: Int, to: Int, key: Int, distance: Double)] = []
            for from in 0..<(Self.nodeCount - 1) {
                for to in (from + 1)..<Self.nodeCount {
                    let key = from * Self.nodeCount + to
                    if let index = pairs[key], links[index].strength > 0 { continue }
                    let distance = squaredDistance(from, to)
                    if distance < join { candidates.append((from, to, key, distance)) }
                }
            }
            candidates.sort { ($0.distance, $0.key) < ($1.distance, $1.key) }
            for candidate in candidates.prefix(slots) {
                let strength = Self.linkStrength(candidate.distance, limit: leave)
                if let index = pairs[candidate.key] {
                    links[index].strength = strength
                } else {
                    links.append(Link(from: candidate.from, to: candidate.to, strength: strength))
                }
            }
        }

        var pulses = 0
        for index in links.indices where links[index].pulses {
            if links[index].strength > 0 || links[index].opacity > 0.10 { pulses += 1 }
            else { links[index].pulses = false }
        }
        for index in links.indices where pulses < 4 && links[index].strength > 0 && !links[index].pulses {
            links[index].pulses = true
            pulses += 1
        }
        nextLinkRefresh = time + 0.13
    }

    private func squaredDistance(_ a: Int, _ b: Int) -> Double {
        let delta = particles[a].position - particles[b].position
        return delta.x * delta.x + delta.y * delta.y + delta.z * delta.z
    }

    private static func linkStrength(_ distance: Double, limit: Double) -> Double {
        0.24 + 0.76 * min(1, max(0, (limit - distance) / 0.62))
    }

    private static func wave(_ angle: Double) -> Double { (1 + sin(angle)) * 0.5 }

    private static func hash(_ index: Int, _ salt: Int) -> Double {
        let multiplier = salt * 8 + 19
        let offset = salt * 23 + 11
        let bucket = (index * multiplier + offset) % 127
        return Double(bucket) / 127.0
    }
}
