// Level maths for the spectrum, free of audio and UI types so it can be tested.
// Everything is `nonisolated`: the tap calls it from the realtime audio thread,
// where a MainActor assertion traps. Nothing here allocates after creation.

import Foundation

/// Log-spaced bands expressed in (fractional) FFT bins.
nonisolated enum SpectrumBands {
    struct Edge: Equatable, Sendable {
        let lower: Float
        let upper: Float
    }

    static let lowestHz = 40.0
    static let highestHz = 14_000.0

    static func edges(sampleRate: Double, fftSize: Int, count: Int) -> [Edge] {
        let binHz = sampleRate / Double(fftSize)
        let high = min(highestHz, sampleRate / 2 - binHz)
        func bin(_ step: Int) -> Float {
            Float(lowestHz * pow(high / lowestHz, Double(step) / Double(count)) / binHz)
        }
        return (0..<count).map { Edge(lower: bin($0), upper: bin($0 + 1)) }
    }

    static func centerHz(band: Int, count: Int) -> Float {
        Float(lowestHz * pow(highestHz / lowestHz, (Double(band) + 0.5) / Double(count)))
    }

    /// Bands narrower than a bin are interpolated, so neighbouring bass bands
    /// don't all read the same bin and draw a flat shelf.
    static func magnitude(_ bins: UnsafeBufferPointer<Float>, in edge: Edge) -> Float {
        guard bins.count > 1 else { return bins.first ?? 0 }
        let last = bins.count - 1
        if edge.upper - edge.lower < 1 {
            let center = min(max((edge.lower + edge.upper) / 2, 0), Float(last))
            let index = min(Int(center), last - 1)
            let blend = center - Float(index)
            return bins[index] * (1 - blend) + bins[index + 1] * blend
        }
        let first = min(max(Int(edge.lower), 0), last)
        let end = min(max(Int(edge.upper.rounded(.up)), first + 1), last + 1)
        var sum: Float = 0
        for index in first..<end { sum += bins[index] }
        return sum / Float(end - first)
    }
}

/// Turns band decibels into 0...1 with headroom. The ceiling jumps up to a new
/// peak at once and falls slowly, so loud masters are turned down instead of
/// pinning every bar, and quiet passages are only boosted so far.
nonisolated struct SpectrumNormalizer: Sendable {
    static let tiltPerOctave: Float = 3
    static let headroomDB: Float = 4
    static let minimumCeilingDB: Float = -34
    static let ceilingFallPerSecond: Float = 8
    static let narrowestRangeDB: Float = 18
    static let widestRangeDB: Float = 48
    static let contrast: Float = 1.5

    private(set) var ceiling = SpectrumNormalizer.minimumCeilingDB

    /// Music falls off towards the treble; this lifts it back so highs move too.
    static func tilt(band: Int, count: Int) -> Float {
        tiltPerOctave * log2(SpectrumBands.centerHz(band: band, count: count) / 1_000)
    }

    /// `values` holds band decibels on entry and levels on return.
    mutating func normalize(_ values: inout [Float], elapsed: Float) {
        guard !values.isEmpty else { return }
        var peak = -Float.infinity
        for value in values where value.isFinite { peak = max(peak, value) }
        ceiling = max(peak, ceiling - Self.ceilingFallPerSecond * max(0, elapsed), Self.minimumCeilingDB)

        let quietest = ceiling - Self.widestRangeDB
        var sum: Float = 0
        for value in values { sum += value.isFinite ? max(value, quietest) : quietest }
        // A dense spectrum raises the floor, which keeps the shape readable.
        let average = sum / Float(values.count)
        let floor = min(max(average - 10, quietest), ceiling - Self.narrowestRangeDB)
        let span = ceiling + Self.headroomDB - floor

        for index in values.indices {
            let unit = values[index].isFinite ? min(max((values[index] - floor) / span, 0), 1) : 0
            values[index] = powf(unit, Self.contrast)
        }
    }
}

/// Fast attack, slow decay, independent of how often it is called.
nonisolated enum SpectrumFollower {
    static func next(
        from current: Float, toward target: Float, elapsed: Float, attack: Float, release: Float
    ) -> Float {
        let time = target > current ? attack : release
        let blend = 1 - exp(-max(0, elapsed) / max(time, 0.001))
        return current + (target - current) * blend
    }
}
