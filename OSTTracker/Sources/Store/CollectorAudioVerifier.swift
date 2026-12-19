#if os(macOS)
import Foundation
import ScreenCaptureKit
import ShazamKit
import AVFoundation
import CoreMedia

/// A fresh stream and recognition session for each frame prevents results from an earlier Story being reused.
/// Nonisolated because audio and Shazam callbacks arrive off the main thread; `lock` guards the result.
nonisolated final class CollectorAudioVerifier: NSObject, SCStreamOutput, SHSessionDelegate, @unchecked Sendable {
    private let session = SHSession()
    private let lock = NSLock()
    private var result: String?
    private var diagnostic = "No Shazam match"
    override init() { super.init(); session.delegate = self }

    func recognize(window: SCWindow) async -> (String?, String) {
        let config = SCStreamConfiguration()
        config.width = 2; config.height = 2
        config.capturesAudio = true
        config.sampleRate = 48000; config.channelCount = 2
        config.excludesCurrentProcessAudio = true
        let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: window), configuration: config, delegate: nil)
        do {
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: DispatchQueue(label: "collector.audio"))
            try await stream.startCapture()
            try await Task.sleep(for: .seconds(15))
            try await stream.stopCapture()
        } catch {
            try? await stream.stopCapture()
            return (nil, "Audio capture failed: \(error.localizedDescription)")
        }
        return readResult()
    }
    private func readResult() -> (String?, String) {
        lock.lock(); defer { lock.unlock() }
        return (result, diagnostic)
    }
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid,
              let description = sampleBuffer.formatDescription,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description),
              let format = AVAudioFormat(streamDescription: asbd),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sampleBuffer.numSamples)) else { return }
        buffer.frameLength = buffer.frameCapacity
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0, frameCount: Int32(buffer.frameLength), into: buffer.mutableAudioBufferList) == noErr else { return }
        session.matchStreamingBuffer(buffer, at: nil)
    }
    func session(_ session: SHSession, didFind match: SHMatch) {
        guard let item = match.mediaItems.first, let title = item.title else { return }
        lock.lock(); result = title; diagnostic = "Shazam: \(title) · \(item.artist ?? "Unknown artist")"; lock.unlock()
    }
    func session(_ session: SHSession, didNotFindMatchFor signature: SHSignature, error: Error?) {
        lock.lock(); if result == nil { diagnostic = error.map { "Shazam: \($0.localizedDescription)" } ?? "Shazam found no match" }; lock.unlock()
    }
}
#endif
