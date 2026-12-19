#if os(macOS)
import AppKit
import SwiftUI
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

struct RankingGraphicsView: View {
    let store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var lowerRank = 1
    @State private var upperRank = 50
    @State private var includeSubmitter = false
    @State private var fontStyle = "Rounded"
    @State private var artworkAtTop = true
    @State private var titleScale = 0.075
    @State private var highQuality = false
    @State private var confirmIncomplete = false
    @State private var background = Color(red: 0.055, green: 0.065, blue: 0.075)
    @State private var textColor = Color.white
    @State private var output: URL?
    @State private var message: String?
    @State private var exporting = false

    private var ranked: [RankEntry] { store.leaderboard.filter { $0.rank != nil }.sorted { $0.rank! > $1.rank! } }
    private var selected: [RankEntry] { ranked.filter { ($0.rank ?? 0) >= lowerRank && ($0.rank ?? 0) <= upperRank } }
    private var previewEntry: RankEntry? { selected.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack { Text("RANKING GRAPHICS").font(.ostDisplay(20, weight: .semibold)).foregroundStyle(Theme.textPrimary); Spacer(); Button("Close") { dismiss() }.buttonStyle(.bordered) }
            HStack(alignment: .top, spacing: 18) {
                settings.frame(width: 310)
                if let previewEntry { RankingGraphicCard(entry: previewEntry, rank: previewEntry.rank ?? 0, total: ranked.count, includeSubmitter: includeSubmitter, background: background, textColor: textColor, fontStyle: fontStyle, artworkAtTop: artworkAtTop, titleScale: titleScale).frame(width: 270, height: 480).clipShape(RoundedRectangle(cornerRadius: 14)) }
            }
            if let message { Text(message).font(.ostBody(11)).foregroundStyle(Theme.textDim).textSelection(.enabled) }
            HStack { Spacer(); Button("Export \(selected.count) PNGs…") {
                if ranked.count < store.leaderboard.count { confirmIncomplete = true } else { chooseFolderAndExport() }
            }.buttonStyle(.borderedProminent).disabled(exporting || selected.isEmpty) }
        }
        .padding(22).frame(width: 650).preferredColorScheme(.dark)
        .onAppear { upperRank = max(1, min(50, ranked.count)) }
        .confirmationDialog("This ranking has OSTs without a rank. Those entries will not be exported.", isPresented: $confirmIncomplete, titleVisibility: .visible) {
            Button("Export ranked OSTs") { chooseFolderAndExport() }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(store.roundInfo?.currentName ?? "Current ranking").font(.ostBody(13, weight: .semibold)).foregroundStyle(Theme.textPrimary)
            Text("Use ranks from the current ranking. Files export in descending reveal order and group by ten.").font(.ostBody(11)).foregroundStyle(Theme.textDim)
            HStack { Stepper("From rank \(lowerRank)", value: $lowerRank, in: 1...max(1, ranked.count)); Stepper("to \(upperRank)", value: $upperRank, in: 1...max(1, ranked.count)) }.font(.ostBody(11))
                .onChange(of: lowerRank) { _, new in if new > upperRank { upperRank = new } }
                .onChange(of: upperRank) { _, new in if new < lowerRank { lowerRank = new } }
            Toggle("Show submitter", isOn: $includeSubmitter).font(.ostBody(12))
            ColorPicker("Background", selection: $background, supportsOpacity: false).font(.ostBody(12))
            ColorPicker("Text", selection: $textColor, supportsOpacity: false).font(.ostBody(12))
            Picker("Font", selection: $fontStyle) { Text("Rounded").tag("Rounded"); Text("Serif").tag("Serif"); Text("Monospaced").tag("Monospaced"); Text("System").tag("System") }.font(.ostBody(12))
            Picker("Artwork", selection: $artworkAtTop) { Text("Above details").tag(true); Text("Below details").tag(false) }.font(.ostBody(12))
            VStack(alignment: .leading) { Text("Title size").font(.ostBody(11)); Slider(value: $titleScale, in: 0.055...0.095) }
            Toggle("High quality supersampling", isOn: $highQuality).font(.ostBody(11))
            Text("1080 × 1920 PNG · artwork and scores come from the current ranking").font(.ostMono(9)).foregroundStyle(Theme.textDim)
            if ranked.count < store.leaderboard.count { Label("Entries without a rank are omitted.", systemImage: "exclamationmark.triangle").font(.ostBody(10)).foregroundStyle(Theme.rust) }
        }
    }

    private func chooseFolderAndExport() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true; panel.prompt = "Export here"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        exporting = true
        Task { @MainActor in
            do {
                try export(selected, to: folder)
                message = "Exported \(selected.count) graphics to \(folder.path)."
            } catch { message = "Export stopped: \(error.localizedDescription)" }
            exporting = false
        }
    }

    private func export(_ entries: [RankEntry], to folder: URL) throws {
        for entry in entries {
            guard let rank = entry.rank else { continue }
            let bandStart = ((rank - 1) / 10) * 10 + 1
            let bandEnd = min(ranked.count, bandStart + 9)
            let directory = folder.appending(path: "\(bandEnd)-\(bandStart)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let destination = directory.appending(path: "\(rank).png")
            guard !FileManager.default.fileExists(atPath: destination.path) else { throw NSError(domain: "RankingGraphics", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(destination.lastPathComponent) already exists in \(directory.lastPathComponent). Choose an empty folder to avoid overwriting exports."]) }
            let view = RankingGraphicCard(entry: entry, rank: rank, total: ranked.count, includeSubmitter: includeSubmitter, background: background, textColor: textColor, fontStyle: fontStyle, artworkAtTop: artworkAtTop, titleScale: titleScale).frame(width: 1080, height: 1920)
            let renderer = ImageRenderer(content: view); renderer.scale = highQuality ? 2 : 1
            guard let image = renderer.nsImage, let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { throw NSError(domain: "RankingGraphics", code: 2, userInfo: [NSLocalizedDescriptionKey: "Could not render PNG for rank \(rank)."] ) }
            let output: CGImage
            if highQuality {
                guard let context = CGContext(data: nil, width: 1080, height: 1920, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw NSError(domain: "RankingGraphics", code: 3, userInfo: [NSLocalizedDescriptionKey: "Could not prepare supersampled output."]) }
                context.interpolationQuality = .high; context.draw(source, in: CGRect(x: 0, y: 0, width: 1080, height: 1920))
                guard let resized = context.makeImage() else { throw NSError(domain: "RankingGraphics", code: 4, userInfo: [NSLocalizedDescriptionKey: "Could not resize the output."]) }; output = resized
            } else { output = source }
            guard output.width == 1080, output.height == 1920, let destinationImage = CGImageDestinationCreateWithURL(destination as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw NSError(domain: "RankingGraphics", code: 5, userInfo: [NSLocalizedDescriptionKey: "Could not create a 1080 × 1920 PNG."]) }
            CGImageDestinationAddImage(destinationImage, output, nil)
            guard CGImageDestinationFinalize(destinationImage) else { throw NSError(domain: "RankingGraphics", code: 6, userInfo: [NSLocalizedDescriptionKey: "Could not save PNG for rank \(rank)."] ) }
        }
    }
}

struct RankingGraphicCard: View {
    let entry: RankEntry
    let rank: Int
    let total: Int
    let includeSubmitter: Bool
    let background: Color
    let textColor: Color
    let fontStyle: String
    let artworkAtTop: Bool
    let titleScale: Double
    private var fontDesign: Font.Design { switch fontStyle { case "Serif": .serif; case "Monospaced": .monospaced; case "System": .default; default: .rounded } }
    var body: some View {
        GeometryReader { geometry in
            let art = AnyView(ZStack(alignment: .bottomLeading) {
                artwork.frame(width: geometry.size.width * 0.78, height: geometry.size.width * 0.78).clipShape(RoundedRectangle(cornerRadius: geometry.size.width * 0.035))
                Text(String(format: "%02d", rank)).font(.system(size: geometry.size.width * 0.22, weight: .black, design: fontDesign)).foregroundStyle(textColor).shadow(color: .black.opacity(0.5), radius: 14).offset(x: -20, y: 22)
            }.frame(maxHeight: .infinity))
            let details = AnyView(VStack(spacing: 18) {
                Text(entry.ost.title).font(.system(size: geometry.size.width * titleScale, weight: .bold, design: fontDesign)).multilineTextAlignment(.center).lineLimit(3).minimumScaleFactor(0.55).foregroundStyle(textColor).frame(maxWidth: .infinity)
                Text(entry.ost.source ?? "").font(.system(size: geometry.size.width * 0.04, weight: .medium, design: fontDesign)).multilineTextAlignment(.center).lineLimit(2).foregroundStyle(textColor.opacity(0.72))
                Text(entry.average.map { String(format: "%.2f", $0) } ?? "—").font(.system(size: geometry.size.width * 0.12, weight: .bold, design: fontDesign)).foregroundStyle(textColor)
                Text("\(entry.ratingCount) RATINGS · \(total) TRACKS").font(.system(size: geometry.size.width * 0.022, weight: .medium, design: .monospaced)).foregroundStyle(textColor.opacity(0.6))
                if includeSubmitter, let name = entry.ost.submitterName { Text("SUBMITTED BY \(name.uppercased())").font(.system(size: geometry.size.width * 0.024, weight: .semibold, design: fontDesign)).foregroundStyle(textColor.opacity(0.7)) }
            }.frame(height: geometry.size.height * 0.42).padding(.horizontal, geometry.size.width * 0.12))
            VStack(spacing: 0) {
                if artworkAtTop { art; details } else { details; art }
            }.frame(maxWidth: .infinity, maxHeight: .infinity).background(background.gradient)
        }
    }
    @ViewBuilder private var artwork: some View {
        if let path = entry.ost.coverImagePath, let image = NSImage(contentsOfFile: path) { Image(nsImage: image).resizable().scaledToFill() }
        else { Rectangle().fill(.white.opacity(0.07)).overlay(Image(systemName: "music.note").font(.system(size: 90)).foregroundStyle(textColor.opacity(0.35))) }
    }
}
#endif
