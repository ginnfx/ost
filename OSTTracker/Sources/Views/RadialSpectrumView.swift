import SwiftUI

/// The cover art with a spectrum radiating around it. Everything is laid out
/// from one centre, so it stays centred and clear of the art at any size.
struct RadialSpectrumView<Art: View>: View {
    let engine: SpectrumEngine
    let tint: Color
    let highlight: Color
    let isPlaying: Bool
    @ViewBuilder let art: () -> Art

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(Theme.visualizerKey) private var visualizerEnabled = false
    @AppStorage(Theme.fxIntensityKey) private var fxIntensity = 1.0
    @AppStorage(Theme.motionKey) private var motionSelection = MotionMode.subtle.rawValue
    /// True once the bars have had time to fall after playback stopped.
    @State private var settled = false
    @State private var motion = RadialMotion()

    private var allowsMotion: Bool {
        visualizerEnabled && !reduceMotion && motionSelection != MotionMode.minimal.rawValue
    }

    private var isRunning: Bool {
        allowsMotion && scenePhase != .background && (isPlaying || !settled)
    }

    var body: some View {
        GeometryReader { geometry in
            let metrics = RadialStageMetrics.fitting(geometry.size)
            ZStack {
                TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !isRunning)) { timeline in
                    let bars = levels(at: timeline.date, barCount: metrics.barCount)
                    Canvas { context, size in
                        draw(bars, metrics: metrics, in: &context, size: size)
                    }
                }
                .accessibilityHidden(true)
                Circle()
                    .strokeBorder(tint.opacity(0.28), lineWidth: 1)
                    .frame(width: (metrics.artRadius + metrics.innerRadius),
                           height: (metrics.artRadius + metrics.innerRadius))
                art()
                    .frame(width: metrics.artRadius * 2, height: metrics.artRadius * 2)
                    .clipShape(Circle())
                    .musicPulse(spectrum: engine, isPlaying: isPlaying && allowsMotion,
                                amount: RadialStageMetrics.artPulse)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .allowsHitTesting(false)
        .task(id: isPlaying) {
            settled = false
            guard !isPlaying else { return }
            try? await Task.sleep(for: .seconds(1.8))
            if !Task.isCancelled { settled = true }
        }
    }

    private func levels(at date: Date, barCount: Int) -> LevelSmoother {
        guard allowsMotion else { return LevelSmoother(count: barCount) }
        let gain = Float(fxIntensity)
        let targets = RadialStageMetrics.mirrored(engine.snapshot(), barCount: barCount).map { $0 * gain }
        return motion.step(toward: targets, at: date)
    }

    private func draw(
        _ frame: LevelSmoother, metrics: RadialStageMetrics, in context: inout GraphicsContext, size: CGSize
    ) {
        guard frame.levels.count == metrics.barCount, metrics.maxBarLength > 0 else { return }
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let width = metrics.barWidth
        var bars = Path()
        var dots = Path()
        for index in 0..<metrics.barCount {
            let angle = (CGFloat(index) + 0.5) / CGFloat(metrics.barCount) * 2 * .pi - .pi / 2
            let x = cos(angle), y = sin(angle)
            func point(_ radius: CGFloat) -> CGPoint {
                CGPoint(x: center.x + x * radius, y: center.y + y * radius)
            }
            // Round caps add half a width at each end; both stay inside the ring.
            let length = CGFloat(min(frame.levels[index], 1)) * metrics.maxBarLength
            let start = metrics.innerRadius + width / 2
            bars.move(to: point(start))
            bars.addLine(to: point(start + max(0.5, length - width)))

            let peak = CGFloat(min(frame.peaks[index], 1)) * metrics.maxBarLength
            guard peak > width * 2 else { continue }
            let dot = point(metrics.innerRadius + peak + width)
            dots.addEllipse(in: CGRect(x: dot.x - width * 0.3, y: dot.y - width * 0.3,
                                       width: width * 0.6, height: width * 0.6))
        }

        let shading = GraphicsContext.Shading.radialGradient(
            Gradient(colors: [tint.opacity(0.62), tint, highlight]),
            center: center, startRadius: metrics.innerRadius,
            endRadius: metrics.innerRadius + metrics.maxBarLength
        )
        let style = StrokeStyle(lineWidth: width, lineCap: .round)
        var glow = context
        glow.addFilter(.shadow(color: tint.opacity(0.45), radius: metrics.side * 0.012))
        glow.stroke(bars, with: shading, style: style)
        context.fill(dots, with: .color(highlight.opacity(0.75)))
    }
}

/// Frame-to-frame memory. Deliberately not observable: updating it while
/// drawing must never schedule another render.
private final class RadialMotion {
    private var smoother = LevelSmoother(count: 0)
    private var last: Date?

    func step(toward targets: [Float], at date: Date) -> LevelSmoother {
        let elapsed = last.map { min(max(date.timeIntervalSince($0), 0), 0.1) } ?? 1.0 / 60.0
        last = date
        smoother = smoother.stepped(toward: targets, elapsed: Float(elapsed))
        return smoother
    }
}
