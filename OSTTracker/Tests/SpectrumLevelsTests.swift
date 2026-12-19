// Level, geometry, motion and colour maths behind the visualiser.

import AVFoundation
import Testing
@testable import OSTTracker

private let bandCount = SpectrumEngine.bandCount
private let frame: Float = 2048 / 44_100

private func normalized(_ decibels: [Float], _ normalizer: inout SpectrumNormalizer) -> [Float] {
    var values = decibels
    normalizer.normalize(&values, elapsed: frame)
    return values
}

/// A spectrum shaped like music: a few strong bands over a quieter bed.
private func musicShaped(peak: Float) -> [Float] {
    (0..<bandCount).map { peak - ($0 % 11 == 3 ? 0 : 14 + Float($0 % 5) * 3) }
}

@Suite("Spectrum normaliser")
struct SpectrumNormalizerTests {
    @Test("the loudest input still leaves headroom", arguments: [0.0, 20, 60] as [Float])
    func headroom(peak: Float) {
        var normalizer = SpectrumNormalizer()
        for input in [musicShaped(peak: peak), [Float](repeating: peak, count: bandCount)] {
            let levels = normalized(input, &normalizer)
            #expect(levels.allSatisfy { $0 >= 0 && $0 < 0.92 })
            #expect(levels.max()! > 0.6)
        }
    }

    @Test("louder masters draw the same shape")
    func gainIndependent() {
        var quiet = SpectrumNormalizer(), loud = SpectrumNormalizer()
        let a = normalized(musicShaped(peak: -20), &quiet)
        let b = normalized(musicShaped(peak: 4), &loud)
        #expect(zip(a, b).allSatisfy { abs($0 - $1) < 0.001 })
    }

    @Test("peaks stand well clear of the bed")
    func contrast() {
        var normalizer = SpectrumNormalizer()
        let levels = normalized(musicShaped(peak: -10), &normalizer)
        #expect(levels[3] - levels[0] > 0.35)
    }

    @Test("silence and broken samples draw nothing")
    func silence() {
        var normalizer = SpectrumNormalizer()
        #expect(normalized([Float](repeating: -180, count: bandCount), &normalizer).allSatisfy { $0 == 0 })
        var broken = [Float](repeating: -180, count: bandCount)
        broken[0] = .nan
        broken[1] = .infinity
        #expect(normalized(broken, &normalizer).allSatisfy { $0 == 0 })
    }

    @Test("the ceiling rises at once and recovers slowly")
    func ceiling() {
        var normalizer = SpectrumNormalizer()
        _ = normalized(musicShaped(peak: 0), &normalizer)
        #expect(normalizer.ceiling == 0)
        _ = normalized(musicShaped(peak: -30), &normalizer)
        #expect(normalizer.ceiling < 0 && normalizer.ceiling > -1)
        for _ in 0..<300 { _ = normalized(musicShaped(peak: -30), &normalizer) }
        #expect(normalizer.ceiling == -30)
    }

    @Test("treble is lifted relative to bass")
    func tilt() {
        #expect(SpectrumNormalizer.tilt(band: 0, count: bandCount) < 0)
        #expect(SpectrumNormalizer.tilt(band: bandCount - 1, count: bandCount) > 0)
    }
}

@Suite("Spectrum bands")
struct SpectrumBandsTests {
    @Test("neighbouring bass bands read different values")
    func bassIsNotAShelf() {
        let edges = SpectrumBands.edges(sampleRate: 44_100, fftSize: 2048, count: bandCount)
        let ramp = (0..<1024).map { Float($0) }
        let values = ramp.withUnsafeBufferPointer { bins in edges.prefix(10).map { SpectrumBands.magnitude(bins, in: $0) } }
        #expect(zip(values, values.dropFirst()).allSatisfy { $0 < $1 })
    }

    @Test("every band stays inside the FFT", arguments: [8_000.0, 22_050, 44_100, 96_000])
    func inBounds(rate: Double) {
        let ones = [Float](repeating: 1, count: 1024)
        let edges = SpectrumBands.edges(sampleRate: rate, fftSize: 2048, count: bandCount)
        #expect(edges.count == bandCount)
        #expect(ones.withUnsafeBufferPointer { bins in edges.allSatisfy { SpectrumBands.magnitude(bins, in: $0) == 1 } })
    }
}

@Suite("Spectrum engine")
struct SpectrumEngineTests {
    private func levels(after samples: [Float]) -> [Float] {
        let engine = SpectrumEngine()
        var samples = samples
        for _ in 0..<20 {
            samples.withUnsafeMutableBytes { raw in
                var list = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress)
                )
                engine.consume(&list, frameCount: raw.count / MemoryLayout<Float>.size)
            }
        }
        return engine.snapshot()
    }

    @Test("full-scale noise and square waves never pin the bars")
    func worstCase() {
        var random = SystemRandomNumberGenerator()
        let noise = (0..<2048).map { _ in Float.random(in: -1...1, using: &random) }
        let square: [Float] = (0..<2048).map { ($0 / 50) % 2 == 0 ? 1 : -1 }
        for samples in [noise, square] {
            let bands = levels(after: samples)
            #expect(bands.max()! > 0.3)
            #expect(bands.max()! < 0.92)
        }
    }

    @Test("silence stays flat")
    func silent() {
        #expect(levels(after: [Float](repeating: 0, count: 2048)).allSatisfy { $0 == 0 })
    }
}

@Suite("Radial stage")
struct RadialStageTests {
    @Test("bars stay between the cover and the edge at any size", arguments: [
        CGSize(width: 120, height: 120), CGSize(width: 345, height: 330), CGSize(width: 390, height: 190),
        CGSize(width: 900, height: 420), CGSize(width: 2400, height: 1300), CGSize(width: 500, height: 900),
    ])
    func fits(size: CGSize) {
        let metrics = RadialStageMetrics.fitting(size)
        #expect(metrics.artRadius * (1 + RadialStageMetrics.artPulse) < metrics.innerRadius)
        #expect(metrics.outerExtent <= min(size.width, size.height) / 2)
        #expect(metrics.maxBarLength > metrics.side * 0.1)
        #expect(metrics.barCount.isMultiple(of: 2))
    }

    @Test("an empty space draws nothing")
    func empty() {
        let metrics = RadialStageMetrics.fitting(.zero)
        #expect(metrics.maxBarLength == 0)
        #expect(metrics.artRadius == 0)
    }

    @Test("bars mirror about the vertical axis")
    func mirrored() {
        let bars = RadialStageMetrics.mirrored((0..<bandCount).map { Float($0) / 100 }, barCount: 64)
        #expect(bars.count == 64)
        #expect(bars == bars.reversed())
        #expect(bars[0] == 0)
        #expect(abs(bars[31] - 0.47) < 0.0001)
    }

    @Test("bars rise quickly, fall slowly and leave a peak")
    func motion() {
        let up = LevelSmoother(count: 4).stepped(toward: [1, 1, 1, 1], elapsed: 1.0 / 60)
        let full = up.stepped(toward: [1, 1, 1, 1], elapsed: 1)
        let down = full.stepped(toward: [0, 0, 0, 0], elapsed: 1.0 / 60)
        #expect(up.levels[0] > 0.3)
        #expect(full.levels[0] - down.levels[0] < up.levels[0])
        #expect(down.peaks[0] > down.levels[0])
    }

    @Test("motion does not depend on the frame rate")
    func frameRate() {
        var fast = LevelSmoother(count: 1), slow = LevelSmoother(count: 1)
        for _ in 0..<60 { fast = fast.stepped(toward: [1], elapsed: 1.0 / 60) }
        for _ in 0..<30 { slow = slow.stepped(toward: [1], elapsed: 1.0 / 30) }
        #expect(abs(fast.levels[0] - slow.levels[0]) < 0.0001)
    }
}

@Suite("Visualiser tint")
struct VisualizerTintTests {
    @Test("dark cover colours are lightened until visible", arguments: ["#000000", "#10102A", "#3A0505"])
    func dark(hex: String) {
        let tint = VisualizerTint(hex: hex)!.readable
        #expect(tint.luminance >= VisualizerTint.minimumLuminance)
    }

    @Test("bright colours are left alone")
    func bright() {
        let tint = VisualizerTint(hex: "#35D58C")!
        #expect(tint.readable == tint)
    }

    @Test("malformed colours are rejected", arguments: ["", "35D58C", "#35D58", "#GGGGGG"])
    func malformed(hex: String) {
        #expect(VisualizerTint(hex: hex) == nil)
    }
}
