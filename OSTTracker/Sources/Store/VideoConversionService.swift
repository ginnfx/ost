#if os(macOS)
import AppKit
@preconcurrency import AVFoundation
import CoreMedia
import QuartzCore

enum VideoConversionError: LocalizedError {
    case noVideoTrack
    case noAudioTrack
    case cannotCreateExporter
    case mp4Unavailable
    case outputExists

    var errorDescription: String? {
        switch self {
        case .noVideoTrack: "This file doesn’t contain a supported video track."
        case .noAudioTrack: "This file doesn’t contain an audio track."
        case .cannotCreateExporter: "macOS can’t convert this video with the available codecs."
        case .mp4Unavailable: "macOS can’t export this video as an MP4."
        case .outputExists: "The output file already exists. Choose another name or remove the old export."
        }
    }
}

/// Uses AVFoundation's installed codecs. The original audio tracks are carried
/// through the export while a full-frame black layer replaces every source
/// video frame and a centered slate identifies the entry.
@MainActor
enum VideoConversionService {
    static func convert(
        input: URL,
        output: URL,
        title: String,
        franchise: String,
        batch: Int,
        batchSlot: Int,
        submitter: String,
        anonymous: Bool = false
    ) async throws {
        let asset = AVURLAsset(url: input)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let videoTrack = videoTracks.first else { throw VideoConversionError.noVideoTrack }
        guard !audioTracks.isEmpty else { throw VideoConversionError.noAudioTrack }
        guard !FileManager.default.fileExists(atPath: output.path) else { throw VideoConversionError.outputExists }

        let duration = try await asset.load(.duration)
        let naturalSize = try await videoTrack.load(.naturalSize)
        let preferredTransform = try await videoTrack.load(.preferredTransform)
        let nominalFrameRate = try await videoTrack.load(.nominalFrameRate)
        let transformedBounds = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
        let squareDimension = evenDimension(max(abs(transformedBounds.width), abs(transformedBounds.height)))
        let renderSize = CGSize(
            width: squareDimension,
            height: squareDimension
        )
        let adjustedTransform = preferredTransform.concatenating(
            CGAffineTransform(translationX: -transformedBounds.minX, y: -transformedBounds.minY)
        )

        let fps = max(1, min(60, Int(nominalFrameRate.rounded())))
        var layerConfiguration = AVVideoCompositionLayerInstruction.Configuration(assetTrack: videoTrack)
        layerConfiguration.setTransform(adjustedTransform, at: .zero)
        let layerInstruction = AVVideoCompositionLayerInstruction(configuration: layerConfiguration)
        let instructionConfiguration = AVVideoCompositionInstruction.Configuration(
            layerInstructions: [layerInstruction],
            timeRange: CMTimeRange(start: .zero, duration: duration)
        )
        let instruction = AVVideoCompositionInstruction(configuration: instructionConfiguration)
        let animationTool = makeSlate(
            size: renderSize,
            text: anonymous ? "Batch \(batch) · OST \(batchSlot)" : "\(title)\n\(franchise)\nBatch \(batch) · OST \(batchSlot)\nSubmitted by \(submitter)"
        )
        let compositionConfiguration = AVVideoComposition.Configuration(
            animationTool: animationTool,
            frameDuration: CMTime(value: 1, timescale: CMTimeScale(fps)),
            instructions: [instruction],
            renderSize: renderSize
        )
        let composition = AVVideoComposition(configuration: compositionConfiguration)

        guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            throw VideoConversionError.cannotCreateExporter
        }
        guard exporter.supportedFileTypes.contains(.mp4) else { throw VideoConversionError.mp4Unavailable }
        exporter.videoComposition = composition
        exporter.shouldOptimizeForNetworkUse = true
        try await exporter.export(to: output, as: .mp4)
    }

    private static func evenDimension(_ value: CGFloat) -> CGFloat {
        max(2, ceil(value / 2) * 2)
    }

    private static func makeSlate(size: CGSize, text: String) -> AVVideoCompositionCoreAnimationTool {
        let canvas = CALayer()
        canvas.frame = CGRect(origin: .zero, size: size)
        canvas.isGeometryFlipped = true

        let video = CALayer()
        video.frame = canvas.bounds
        canvas.addSublayer(video)

        let textRect = CGRect(x: size.width * 0.14, y: size.height * 0.18,
                              width: size.width * 0.72, height: size.height * 0.64)
        let fontSize = max(12, min(24, size.width / 56))
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineSpacing = fontSize * 0.25
        let attributedText = NSAttributedString(
            string: text,
            attributes: [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .medium),
                .foregroundColor: NSColor.white,
                .paragraphStyle: paragraph,
            ]
        )
        let measured = attributedText.boundingRect(
            with: CGSize(width: textRect.width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let drawRect = CGRect(x: textRect.minX, y: (size.height - measured.height) / 2,
                              width: textRect.width, height: measured.height)
        let slate = NSImage(size: size)
        slate.lockFocus()
        NSColor.black.setFill()
        NSBezierPath(rect: CGRect(origin: .zero, size: size)).fill()
        attributedText.draw(with: drawRect, options: [.usesLineFragmentOrigin, .usesFontLeading])
        slate.unlockFocus()

        let slateLayer = CALayer()
        slateLayer.frame = canvas.bounds
        slateLayer.contents = slate.cgImage(forProposedRect: nil, context: nil, hints: nil)
        slateLayer.contentsGravity = .resizeAspect
        slateLayer.contentsScale = 2
        canvas.addSublayer(slateLayer)

        let configuration = AVVideoCompositionCoreAnimationTool.Configuration(
            postProcessingAsVideoLayer: video,
            containingLayer: canvas
        )
        return AVVideoCompositionCoreAnimationTool(configuration: configuration)
    }
}
#endif
