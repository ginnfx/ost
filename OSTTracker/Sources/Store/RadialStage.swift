// Geometry, motion and colour rules for the radial visualiser, kept free of
// SwiftUI so they can be tested.

import Foundation

/// Where the cover and the bars go inside a space of any shape. The bars start
/// outside the cover and end inside the square, at every size.
nonisolated struct RadialStageMetrics: Equatable, Sendable {
    /// Largest scale the cover reaches when it pulses with the bass.
    static let artPulse: CGFloat = 0.02

    let side: CGFloat
    let artRadius: CGFloat
    let innerRadius: CGFloat
    let maxBarLength: CGFloat
    let barCount: Int
    let barWidth: CGFloat

    /// Furthest point any bar or peak dot can reach from the centre.
    var outerExtent: CGFloat { innerRadius + maxBarLength + barWidth * 1.5 }

    static func fitting(_ size: CGSize) -> RadialStageMetrics {
        let side = max(0, min(size.width, size.height))
        let half = side / 2
        let artRadius = half * 0.58
        let innerRadius = artRadius + max(half * 0.06, 4)
        let perHalf = min(max(Int((.pi * innerRadius / 9).rounded()), 30), 64)
        let count = perHalf * 2
        let width = max(1, 2 * .pi * innerRadius / CGFloat(count) * 0.56)
        // Room for the peak dot and the glow beyond the longest bar.
        let length = max(0, half - innerRadius - width * 1.5 - half * 0.03)
        return RadialStageMetrics(
            side: side, artRadius: artRadius, innerRadius: innerRadius,
            maxBarLength: length, barCount: count, barWidth: width
        )
    }

    /// Bar heights mirrored about the vertical axis: bass at the top, treble at
    /// the bottom.
    static func mirrored(_ bands: [Float], barCount: Int) -> [Float] {
        let half = barCount / 2
        guard half > 1, bands.count > 1 else { return [Float](repeating: 0, count: max(barCount, 0)) }
        let side = (0..<half).map { index -> Float in
            let position = Float(index) / Float(half - 1) * Float(bands.count - 1)
            let lower = min(Int(position), bands.count - 2)
            let blend = position - Float(lower)
            return bands[lower] * (1 - blend) + bands[lower + 1] * blend
        }
        return side + side.reversed()
    }
}

/// Display-rate motion: bars rise fast, fall slowly, and leave a falling peak.
nonisolated struct LevelSmoother: Equatable, Sendable {
    static let attack: Float = 0.035
    static let release: Float = 0.28
    static let peakFallPerSecond: Float = 0.45

    private(set) var levels: [Float]
    private(set) var peaks: [Float]

    init(count: Int) {
        levels = [Float](repeating: 0, count: count)
        peaks = levels
    }

    func stepped(toward targets: [Float], elapsed: Float) -> LevelSmoother {
        guard targets.count == levels.count else {
            return LevelSmoother(count: targets.count).stepped(toward: targets, elapsed: elapsed)
        }
        var next = self
        next.levels = zip(levels, targets).map { current, target in
            SpectrumFollower.next(
                from: current, toward: min(max(target, 0), 1), elapsed: elapsed,
                attack: Self.attack, release: Self.release
            )
        }
        let fall = Self.peakFallPerSecond * max(0, elapsed)
        next.peaks = zip(peaks, next.levels).map { peak, level in max(level, peak - fall) }
        return next
    }
}

/// A track accent that stays readable on the dark background.
nonisolated struct VisualizerTint: Equatable, Sendable {
    static let minimumLuminance = 0.22

    let red: Double
    let green: Double
    let blue: Double

    var luminance: Double {
        func linear(_ channel: Double) -> Double {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// Nil for anything that is not "#RRGGBB".
    init?(hex: String) {
        guard hex.count == 7, hex.hasPrefix("#"), let value = Int(hex.dropFirst(), radix: 16) else { return nil }
        self.init(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }

    func mixedWithWhite(_ amount: Double) -> VisualizerTint {
        VisualizerTint(
            red: red + (1 - red) * amount,
            green: green + (1 - green) * amount,
            blue: blue + (1 - blue) * amount
        )
    }

    /// Lightens a very dark cover colour until the bars can be seen.
    var readable: VisualizerTint {
        var tint = self
        while tint.luminance < Self.minimumLuminance { tint = tint.mixedWithWhite(0.08) }
        return tint
    }
}
