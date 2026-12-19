#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import OSTTracker

@Suite("Ranking graphic template") @MainActor
struct RankingGraphicsTests {
    @Test func templateRendersA1080By1920PNG() throws {
        let ost = Ost(id: 1, title: "Away of Life — Long title preview", source: "Persona 3 Portable", submitterId: 2, submitterName: "Fixture participant", coverImagePath: nil, coverAccentHex: nil, externalLink: nil, createdAt: "fixture")
        let entry = RankEntry(ost: ost, ratingCount: 8, average: 8.75, minimum: 6, maximum: 10, stddev: 1.2, rank: 4)
        let card = RankingGraphicCard(entry: entry, rank: 4, total: 12, includeSubmitter: true, background: Color.black, textColor: Color.white, fontStyle: "Rounded", artworkAtTop: true, titleScale: 0.075).frame(width: 1080, height: 1920)
        let renderer = ImageRenderer(content: card); renderer.scale = 1
        guard let image = renderer.nsImage, let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { Issue.record("Template failed to render"); return }
        #expect(cgImage.width == 1080)
        #expect(cgImage.height == 1920)
        let png = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:])
        let path = URL(fileURLWithPath: "/private/tmp/ost-ranking-preview.png")
        try #require(png).write(to: path, options: .atomic)
    }
}
#endif
