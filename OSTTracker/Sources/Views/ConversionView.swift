#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ConversionView: View {
    let store: AppStore

    @State private var drafts: [ConversionDraft] = []
    @State private var isImporting = false
    @State private var isConverting = false
    @State private var conversionTask: Task<Void, Never>?
    @State private var importerError: String?
    @State private var scopedURLs: Set<URL> = []
    @State private var isDropTargeted = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                instructions
                if drafts.isEmpty {
                    emptyState
                } else {
                    VStack(spacing: 10) {
                        ForEach($drafts) { $draft in
                            ConversionDraftCard(draft: $draft, people: store.people,
                                                isConverting: isConverting,
                                                duplicateMessage: duplicateMessage(for: draft)) {
                                remove(draft)
                            }
                        }
                    }
                }
                if let importerError {
                    Label(importerError, systemImage: "exclamationmark.triangle.fill")
                        .font(.ostBody(12)).foregroundStyle(Theme.rust)
                        .fixedSize(horizontal: false, vertical: true)
                }
                footer
            }
            .padding(24)
            .frame(maxWidth: 980, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(Theme.bg)
        .onDrop(of: [UTType.fileURL], isTargeted: $isDropTargeted, perform: acceptDrop)
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.movie], allowsMultipleSelection: true) { result in
            importerError = nil
            do {
                let selected = try result.get()
                for url in selected {
                    let identity = url.standardizedFileURL
                    guard !drafts.contains(where: { $0.sourceURL.standardizedFileURL == identity }) else { continue }
                    if url.startAccessingSecurityScopedResource() { scopedURLs.insert(url) }
                    drafts.append(ConversionDraft(sourceURL: url,
                                                  title: url.deletingPathExtension().lastPathComponent))
                }
            } catch {
                importerError = error.localizedDescription
            }
        }
        .onDisappear {
            conversionTask?.cancel()
            releaseScopedURLs()
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Conversion").font(.ostDisplay(22, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                Text("Prepare participant videos for blind listening")
                    .font(.ostBody(12)).foregroundStyle(Theme.textDim)
            }
            Spacer()
            Button { isImporting = true } label: {
                Label("Add videos", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .disabled(isConverting)
        }
    }

    private var instructions: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "lock.fill").foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 5) {
                Text("Audio stays intact. Video becomes a square black slate with the OST title, franchise, batch, and submitter.")
                    .font(.ostBody(13, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                Text("Add videos with the button or drag them into this tab. Enter each OST title, franchise, and submitter. OSTTracker flags matching titles in this list, Roster, or History before importing. Square MP4s are saved in ~/Desktop/OST Conversions.")
                    .font(.ostBody(12)).foregroundStyle(Theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.separator, lineWidth: 1))
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "film").font(.system(size: 28)).foregroundStyle(Theme.accent)
            Text(isDropTargeted ? "Drop videos to add them" : "Add or drop one or more videos").font(.ostDisplay(16, weight: .semibold)).foregroundStyle(Theme.textPrimary)
            Text("macOS-supported movie formats can be selected together. Unsupported files will be reported individually.")
                .font(.ostBody(12)).foregroundStyle(Theme.textDim).multilineTextAlignment(.center)
            Button("Choose videos…") { isImporting = true }.buttonStyle(.bordered)
                .disabled(isConverting)
        }
        .frame(maxWidth: .infinity)
        .padding(32)
        .background(isDropTargeted ? Theme.accent.opacity(0.12) : Theme.bgRaised, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(isDropTargeted ? Theme.accent : Theme.separator, style: StrokeStyle(lineWidth: 1, dash: [7, 4])))
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button {
                let folder = ConvertedMediaLibrary.outputDirectory
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                NSWorkspace.shared.open(folder)
            } label: {
                Label("Open output folder", systemImage: "folder")
            }
            .buttonStyle(.bordered)
            Spacer()
            if isConverting {
                ProgressView().controlSize(.small)
                Text("Converting videos one at a time…").font(.ostBody(11)).foregroundStyle(Theme.textDim)
                Button("Stop", systemImage: "stop.fill") { conversionTask?.cancel() }
                    .buttonStyle(.bordered)
            } else if !drafts.isEmpty {
                Button {
                    conversionTask = Task { await convertPending() }
                } label: {
                    Label("Convert and add to roster", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!drafts.contains(where: { $0.status == .queued && duplicateMessage(for: $0) == nil }))
            }
        }
        .padding(.top, 4)
    }

    private func duplicateMessage(for draft: ConversionDraft) -> String? {
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let franchise = draft.franchise.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty { return "Enter an OST title." }
        if franchise.isEmpty { return "Enter the franchise/source." }
        if draft.submitterName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Enter or choose a submitter."
        }
        if let match = AddOstRules.historyConflict(title: title, source: franchise, history: store.history) {
            return "Already in History under \(match.batchLabel ?? "a previous ranking")."
        }
        if store.leaderboard.contains(where: { $0.ost.title.localizedCaseInsensitiveCompare(title) == .orderedSame && ($0.ost.source ?? "").localizedCaseInsensitiveCompare(franchise) == .orderedSame }) {
            return "This title and franchise already exist in the current Roster."
        }
        let duplicatesBefore = drafts.prefix { $0.id != draft.id }
        if duplicatesBefore.contains(where: {
            $0.title.trimmingCharacters(in: .whitespacesAndNewlines).localizedCaseInsensitiveCompare(title) == .orderedSame
                && $0.franchise.trimmingCharacters(in: .whitespacesAndNewlines).localizedCaseInsensitiveCompare(franchise) == .orderedSame
        }) {
            return "Another video in this set has the same OST and franchise."
        }
        return nil
    }

    private func acceptDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !isConverting else { return false }
        let accepted = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        for provider in accepted {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                DispatchQueue.main.async { addVideo(url) }
            }
        }
        return !accepted.isEmpty
    }

    private func addVideo(_ url: URL) {
        let identity = url.standardizedFileURL
        guard !drafts.contains(where: { $0.sourceURL.standardizedFileURL == identity }) else { return }
        if url.startAccessingSecurityScopedResource() { scopedURLs.insert(url) }
        drafts.append(ConversionDraft(sourceURL: url, title: url.deletingPathExtension().lastPathComponent))
    }

    private func remove(_ draft: ConversionDraft) {
        guard !isConverting else { return }
        drafts.removeAll { $0.id == draft.id }
        if scopedURLs.contains(draft.sourceURL) {
            draft.sourceURL.stopAccessingSecurityScopedResource()
            scopedURLs.remove(draft.sourceURL)
        }
    }

    private func convertPending() async {
        guard !isConverting else { return }
        isConverting = true
        defer {
            isConverting = false
            conversionTask = nil
            releaseScopedURLs()
        }

        let pendingIDs = drafts.filter { $0.status == .queued }.map(\.id)
        for id in pendingIDs {
            if Task.isCancelled { break }
            guard let index = drafts.firstIndex(where: { $0.id == id }) else { continue }
            if let issue = duplicateMessage(for: drafts[index]) {
                drafts[index].status = .failed(issue)
                continue
            }

            let item = drafts[index]
            drafts[index].status = .processing
            let name = item.submitterName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !store.people.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
                await store.addPerson(name: name)
            }
            guard let person = store.people.first(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
                setFailed(id, "Couldn’t add or find participant \(name).")
                continue
            }

            let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let franchise = item.franchise.trimmingCharacters(in: .whitespacesAndNewlines)
            guard await store.addOst(title: title, source: franchise, submitterID: person.id, link: nil),
                  let entry = store.leaderboard.first(where: {
                      $0.ost.title.localizedCaseInsensitiveCompare(title) == .orderedSame
                          && ($0.ost.source ?? "").localizedCaseInsensitiveCompare(franchise) == .orderedSame
                          && $0.ost.submitterId == person.id
                  }) else {
                setFailed(id, store.lastError ?? "Couldn’t add this OST to the roster.")
                continue
            }

            if store.batches.isEmpty { await store.randomizeBatches() }
            guard let batch = store.batches.first(where: { $0.slots.contains(where: { $0.ost.id == entry.ost.id }) }) else {
                setFailed(id, "Added to Roster and History, but a batch wasn’t available. Try again after creating batches.")
                continue
            }

            do {
                let folder = ConvertedMediaLibrary.outputDirectory
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let batchSlot = batch.slots.first(where: { $0.ost.id == entry.ost.id })?.slot ?? 1
                let output = uniqueOutputURL(folder: folder, title: title,
                                             franchise: franchise, submitter: name,
                                             batch: batch.index, batchSlot: batchSlot)
                try await VideoConversionService.convert(input: item.sourceURL, output: output,
                                                         title: title, franchise: franchise,
                                                         batch: batch.index, batchSlot: batchSlot,
                                                         submitter: name)
                try CollectorStore.shared.recordPostedOrder(batch, store: store)
                store.registerConvertedMedia(output, for: entry.ost)
                setComplete(id, output)
            } catch is CancellationError {
                setFailed(id, "Conversion stopped. This OST is in Roster and History; its video wasn’t exported.")
                break
            } catch {
                setFailed(id, "Added to Roster and History, but video export failed: \(error.localizedDescription)")
            }
        }
    }

    private func uniqueOutputURL(folder: URL, title: String, franchise: String,
                                 submitter: String, batch: Int, batchSlot: Int) -> URL {
        let stem = ["Batch \(batch)", "OST \(batchSlot)"]
            .joined(separator: " — ")
            .unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || " -_.—".unicodeScalars.contains($0) ? Character($0) : "-" }
            .reduce(into: "") { $0.append($1) }
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var candidate = folder.appending(path: "\(stem).mp4")
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appending(path: "\(stem) (\(suffix)).mp4")
            suffix += 1
        }
        return candidate
    }

    private func setFailed(_ id: UUID, _ message: String) {
        guard let index = drafts.firstIndex(where: { $0.id == id }) else { return }
        drafts[index].status = .failed(message)
    }

    private func setComplete(_ id: UUID, _ output: URL) {
        guard let index = drafts.firstIndex(where: { $0.id == id }) else { return }
        drafts[index].status = .complete(output)
    }

    private func releaseScopedURLs() {
        for url in scopedURLs { url.stopAccessingSecurityScopedResource() }
        scopedURLs.removeAll()
    }
}

private struct ConversionDraft: Identifiable {
    enum Status: Equatable {
        case queued
        case processing
        case complete(URL)
        case failed(String)
    }

    let id = UUID()
    let sourceURL: URL
    var title: String
    var franchise = ""
    var submitterName = ""
    var status: Status = .queued
}

private struct ConversionDraftCard: View {
    @Binding var draft: ConversionDraft
    let people: [Person]
    let isConverting: Bool
    let duplicateMessage: String?
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "film").foregroundStyle(Theme.accent)
                Text(draft.sourceURL.lastPathComponent).font(.ostBody(12, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary).lineLimit(1)
                Spacer()
                Button("Remove video", systemImage: "xmark.circle.fill", action: remove)
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Theme.textDim)
                    .disabled(isConverting)
            }
            HStack(alignment: .top, spacing: 12) {
                field("OST NAME", text: $draft.title, placeholder: "OST title")
                field("FRANCHISE", text: $draft.franchise, placeholder: "Game, film, or series")
                VStack(alignment: .leading, spacing: 6) {
                    Text("SUBMITTER").font(.ostMono(10, weight: .semibold)).tracking(1).foregroundStyle(Theme.textDim)
                    HStack(spacing: 4) {
                        TextField("Participant name", text: $draft.submitterName)
                            .textFieldStyle(.plain).font(.ostBody(12)).disabled(isConverting)
                        Menu {
                            ForEach(people) { person in
                                Button(person.name) { draft.submitterName = person.name }
                            }
                        } label: {
                            Image(systemName: "person.crop.circle.badge.checkmark")
                                .foregroundStyle(Theme.accent).frame(width: 24, height: 24)
                        }
                        .menuStyle(.borderlessButton)
                        .help("Choose an existing participant")
                    }
                    .padding(9)
                    .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(Theme.separator, lineWidth: 1))
                }
            }
            HStack(spacing: 8) {
                Image(systemName: statusIcon).foregroundStyle(statusColor)
                Text(statusText).font(.ostBody(11)).foregroundStyle(statusColor)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                if case .complete(let output) = draft.status {
                    Button("Show file") { NSWorkspace.shared.activateFileViewerSelecting([output]) }
                        .font(.ostBody(11, weight: .semibold)).buttonStyle(.plain).foregroundStyle(Theme.accent)
                }
            }
        }
        .padding(14)
        .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.separator, lineWidth: 1))
    }

    private func field(_ label: String, text: Binding<String>, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.ostMono(10, weight: .semibold)).tracking(1).foregroundStyle(Theme.textDim)
            TextField(placeholder, text: text).textFieldStyle(.plain).font(.ostBody(12)).disabled(isConverting)
                .padding(9).background(Theme.bg, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(Theme.separator, lineWidth: 1))
        }
    }

    private var statusText: String {
        switch draft.status {
        case .queued: duplicateMessage ?? "Batch will be assigned automatically."
        case .processing: "Adding entry, assigning batch, and converting…"
        case .complete: "Added to Roster, Batches, and History. MP4 saved to Desktop."
        case .failed(let message): message
        }
    }

    private var statusIcon: String {
        switch draft.status {
        case .queued: duplicateMessage == nil ? "circle.dashed" : "exclamationmark.triangle.fill"
        case .processing: "arrow.triangle.2.circlepath"
        case .complete: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        }
    }

    private var statusColor: Color {
        switch draft.status {
        case .complete: Theme.accent
        case .failed: Theme.rust
        case .processing: Theme.accent
        case .queued: duplicateMessage == nil ? Theme.textDim : Theme.rust
        }
    }
}
#endif
