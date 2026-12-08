import SwiftUI

/// About B, Seed drift (docs/DESIGN.md › About): five seeds from the icon bob slowly under the name. Dragging
/// through a seed sends it up on its silk; it drifts down, swaying, and settles. Reduce Motion: no bob, and a
/// touched seed fades out and back in.
struct SeedDrift: View {
    /// A seed's place in the 340 × 120 pod (the mockup's positions), its size, lean and opacity.
    private struct Seed {
        let x, y, width, angle, opacity: Double
        /// Offsets the bob so the seeds never move in step.
        let phase: Double
    }

    private static let seeds: [Seed] = [
        Seed(x: 136, y: 36, width: 64, angle: -8, opacity: 1, phase: 0),
        Seed(x: 58, y: 12, width: 40, angle: -24, opacity: 0.9, phase: 1.3),
        Seed(x: 244, y: 4, width: 36, angle: 22, opacity: 0.85, phase: 2.6),
        Seed(x: 92, y: 74, width: 30, angle: -12, opacity: 0.8, phase: 3.9),
        Seed(x: 212, y: 74, width: 30, angle: 12, opacity: 0.8, phase: 5.2)
    ]
    private static let size = CGSize(width: 340, height: 120)
    /// Up on the silk, then the drift back down.
    private static let rise = 1.1, fall = 2.6

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    /// When each seed was last sent up; nil while it rests.
    @State private var lifted: [Int: Date] = [:]

    var body: some View {
        TimelineView(.animation(paused: reduceMotion && lifted.isEmpty)) { context in
            let now = context.date
            ZStack(alignment: .topLeading) {
                ForEach(Self.seeds.indices, id: \.self) { index in
                    let seed = Self.seeds[index]
                    let motion = self.motion(of: seed, index: index, at: now)
                    SeedShape(silk: silk, pod: pod)
                        .frame(width: seed.width, height: seed.width)
                        .rotationEffect(.degrees(seed.angle + motion.turn))
                        .opacity(seed.opacity * motion.opacity)
                        .offset(x: seed.x + motion.dx, y: seed.y + motion.dy)
                }
            }
            .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { touch($0.location) }
        )
        .accessibilityElement()
        .accessibilityLabel("Milkweed seeds")
        .accessibilityAddTraits(.isImage)
    }

    private var silk: Color { colorScheme == .dark ? Color(hex: 0xA8D65A) : Color(hex: 0x6CA215) }
    private var pod: Color { colorScheme == .dark ? Color(hex: 0x8FCC2C) : Color(hex: 0x4C7D0E) }

    /// Sends up every resting seed under the pointer.
    private func touch(_ point: CGPoint) {
        let now = Date()
        for (index, seed) in Self.seeds.enumerated() where lifted[index] == nil {
            let frame = CGRect(x: seed.x, y: seed.y, width: seed.width, height: seed.width).insetBy(dx: -6, dy: -6)
            guard frame.contains(point) else { continue }
            lifted[index] = now
            let total = reduceMotion ? 0.9 : Self.rise + Self.fall
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(total))
                if lifted[index] == now { lifted[index] = nil }
            }
        }
    }

    private func motion(of seed: Seed, index: Int, at now: Date) -> (dx: Double, dy: Double, turn: Double, opacity: Double) {
        let t = now.timeIntervalSinceReferenceDate
        let bob = reduceMotion ? 0 : sin(t * 0.9 + seed.phase) * 2.5
        let lean = reduceMotion ? 0 : sin(t * 0.6 + seed.phase) * 2
        guard let start = lifted[index] else { return (0, bob, lean, 1) }
        let elapsed = now.timeIntervalSince(start)
        if reduceMotion {
            // Out in 0.3 s, back in 0.6 s.
            let opacity = elapsed < 0.3 ? 1 - elapsed / 0.3 : min(1, (elapsed - 0.3) / 0.6)
            return (0, 0, 0, opacity)
        }
        // Height scales with the seed: the big one climbs 70 pt, the small ones a little less.
        let height = 40 + seed.width * 0.5
        let up: Double
        let sway: Double
        if elapsed < Self.rise {
            let p = elapsed / Self.rise
            up = height * (1 - pow(1 - p, 3))                  // ease out
            sway = sin(p * .pi) * 6
        } else {
            let p = min(1, (elapsed - Self.rise) / Self.fall)
            up = height * (1 - (p * p * (3 - 2 * p)))          // smoothstep down
            sway = sin(p * .pi * 3) * 10 * (1 - p)
        }
        return (sway, bob * (1 - up / height) - up, lean + sway * 0.8, 1)
    }
}

/// The icon's seed: a pod under seven strands of silk, drawn in a 200 × 200 box (the mockup's SVG).
private struct SeedShape: View {
    let silk: Color
    let pod: Color

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width, size.height) / 200
            context.scaleBy(x: scale, y: scale)
            var strands = Path()
            for (start, c1, c2, end) in Self.strands {
                strands.move(to: start)
                strands.addCurve(to: end, control1: c1, control2: c2)
            }
            context.stroke(strands, with: .color(silk), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
            var body = Path()
            body.move(to: CGPoint(x: 80, y: 128))
            body.addCurve(to: CGPoint(x: 88, y: 168), control1: CGPoint(x: 92, y: 134), control2: CGPoint(x: 96, y: 150))
            body.addCurve(to: CGPoint(x: 58, y: 174), control1: CGPoint(x: 82, y: 182), control2: CGPoint(x: 64, y: 186))
            body.addCurve(to: CGPoint(x: 80, y: 128), control1: CGPoint(x: 52, y: 162), control2: CGPoint(x: 62, y: 140))
            body.closeSubpath()
            context.fill(body, with: .color(pod))
        }
    }

    private static let strands: [(CGPoint, CGPoint, CGPoint, CGPoint)] = [
        (.init(x: 78, y: 128), .init(x: 70, y: 90), .init(x: 62, y: 60), .init(x: 58, y: 30)),
        (.init(x: 80, y: 126), .init(x: 78, y: 88), .init(x: 80, y: 58), .init(x: 86, y: 26)),
        (.init(x: 82, y: 125), .init(x: 88, y: 90), .init(x: 100, y: 62), .init(x: 114, y: 34)),
        (.init(x: 84, y: 125), .init(x: 98, y: 96), .init(x: 118, y: 74), .init(x: 140, y: 54)),
        (.init(x: 86, y: 126), .init(x: 106, y: 106), .init(x: 130, y: 94), .init(x: 158, y: 84)),
        (.init(x: 87, y: 128), .init(x: 110, y: 120), .init(x: 136, y: 118), .init(x: 164, y: 118)),
        (.init(x: 76, y: 130), .init(x: 62, y: 98), .init(x: 46, y: 74), .init(x: 30, y: 56))
    ]
}

private extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}
