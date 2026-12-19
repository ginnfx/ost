#if os(macOS)
import AppKit
import ScreenCaptureKit
import Vision
import ApplicationServices
import CryptoKit

@MainActor
final class MirroringCaptureService {
    struct Frame {
        let id: UUID
        let image: CGImage
        let lines: [CollectorOCRLine]
        let window: SCWindow
        var fingerprint: String { lines.map { "\($0.text.lowercased())@\(Int($0.y * 100))" }.joined(separator: "|") }
    }
    var discovery = "Not tested"
    var captureStatus = "Not tested"
    var inputStatus = "Not tested · manual navigation"
    private(set) var scrollVerified = false
    private var window: SCWindow?
    var capturePermission: Bool { CGPreflightScreenCaptureAccess() }
    var accessibilityPermission: Bool { AXIsProcessTrusted() }
    func requestCapturePermission() { _ = CGRequestScreenCaptureAccess() }
    func requestInputPermission() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }
    func discover() async throws {
        guard capturePermission else { throw AssistantToolError.message("Allow OSTTracker Screen Recording in System Settings, then retry. Capture is not yet available.") }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let candidates = content.windows.filter {
            $0.owningApplication?.bundleIdentifier == "com.apple.ScreenContinuity" && $0.frame.width > 150 && $0.frame.height > 300
        }
        guard candidates.count == 1, let found = candidates.first else {
            discovery = candidates.isEmpty ? "No iPhone Mirroring window found" : "Multiple windows; leave one iPhone Mirroring window open"
            window = nil
            throw AssistantToolError.message(discovery)
        }
        window = found
        discovery = "iPhone Mirroring window found"
    }
    func capture(people: [Person]) async throws -> Frame {
        try await discover()
        guard let window else { throw AssistantToolError.message("No mirroring window") }
        let configuration = SCStreamConfiguration()
        let scale = min(2.0, 1800 / window.frame.height)
        configuration.width = max(1, Int(window.frame.width * scale))
        configuration.height = max(1, Int(window.frame.height * scale))
        configuration.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration)
        let words = people.flatMap { [$0.instagramUsername].compactMap { $0 } + $0.instagramAliases }
        let lines = try await Self.recognize(image, words: words)
        guard !lines.isEmpty else {
            captureStatus = "Image captured, but no readable text. Mirroring content may be protected or the viewer is not visible."
            throw AssistantToolError.message(captureStatus)
        }
        captureStatus = "Available · readable frame captured"
        return Frame(id: UUID(), image: image, lines: lines, window: window)
    }
    nonisolated static func recognize(_ image: CGImage, words: [String]) async throws -> [CollectorOCRLine] {
        try await Task.detached(priority: .utility) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            request.customWords = words
            try VNImageRequestHandler(cgImage: image).perform([request])
            return (request.results ?? []).compactMap { result in
                guard let best = result.topCandidates(1).first else { return nil }
                let box = result.boundingBox
                return CollectorOCRLine(text: best.string, x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height, confidence: Double(best.confidence))
            }
        }.value
    }
    func testScroll(people: [Person]) async throws -> String {
        guard accessibilityPermission else { throw AssistantToolError.message("Accessibility permission is required to test synthetic input. Manual collection remains available.") }
        let before = try await capture(people: people)
        guard !CollectorOCRParser.rows(before.lines, people: people).isEmpty else { throw AssistantToolError.message("Open a response list with recognizable rows before testing scrolling.") }
        postScroll(window: before.window)
        try await Task.sleep(for: .milliseconds(1000))
        let after = try await capture(people: people)
        let moved = before.lines.contains { line in
            after.lines.contains { $0.text == line.text && abs($0.y - line.y) > 0.035 && abs($0.y - line.y) < 0.6 }
        }
        scrollVerified = moved
        inputStatus = moved ? "Scrolling visibly verified; Story navigation still manual" : "Input sent, no verified row movement · manual mode"
        return inputStatus
    }
    func scroll(_ frame: Frame) throws {
        guard scrollVerified, accessibilityPermission else { throw AssistantToolError.message("Scrolling has not been verified against iPhone Mirroring. Navigate manually.") }
        postScroll(window: frame.window)
    }
    private func postScroll(window: SCWindow) {
        guard let pid = window.owningApplication?.processID else { return }
        NSRunningApplication(processIdentifier: pid)?.activate(options: [])
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                            wheel1: -Int32(window.frame.height * 0.55), wheel2: 0, wheel3: 0)
        event?.location = CGPoint(x: window.frame.midX, y: window.frame.midY)
        event?.postToPid(pid)
    }
}
#endif
