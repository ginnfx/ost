import SwiftUI
#if os(macOS)
import AppKit
#endif

struct CollectorView: View {
    let store: AppStore
    @State private var collector = CollectorStore.shared
    @State private var showImportConfirmation = false
    @State private var rollbackID: String?
    @State private var error: String?
    @State private var selectedBatch = 1

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("COLLECTOR").font(.ostDisplay(22, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                        Text("Stage Instagram Question Sticker ratings for host review.").font(.ostBody(12)).foregroundStyle(Theme.textDim)
                    }
                    Spacer()
                    Text(collector.state.uppercased()).font(.ostMono(10, weight: .bold)).foregroundStyle(Theme.accent)
                }
                snapshotPicker
                workflowStatus
                card("IPHONE MIRRORING", symbol: "iphone.gen3.radiowaves.left.and.right") {
                    status("Window", collector.discovery); status("Capture", collector.captureStatus); status("Input", collector.inputStatus)
                    HStack {
                        #if os(macOS)
                        Button("Test connection") { Task { await collector.testConnection(store: store) } }.buttonStyle(.bordered)
                        Button("Test scroll") { Task { await collector.testScroll(store: store) } }.buttonStyle(.bordered)
                        Menu("Permissions") {
                            Button("Request Screen Recording") { collector.requestCapturePermission() }
                            Button("Request Accessibility") { collector.requestInputPermission() }
                        }.menuStyle(.borderlessButton)
                        #endif
                    }
                }
                card("COLLECTION PROGRESS", symbol: "chart.bar.xaxis") {
                    let ids = collector.snapshot?.ostIDs ?? []
                    Text("OSTs reviewed: \(ids.filter { collector.document.completeOSTs.contains($0) }.count) / \(ids.count) · Responses staged: \(collector.document.observations.count) · Needs review: \(collector.document.observations.filter { !$0.confident && !$0.dismissed }.count)")
                        .font(.ostBody(12)).foregroundStyle(Theme.textPrimary)
                    Text("Story navigation is manual. Scans stay incomplete until you verify and mark each Story complete.")
                        .font(.ostBody(11)).foregroundStyle(Theme.textDim)
                    HStack {
                        #if os(macOS)
                        Button("Capture one frame") { Task { await collector.captureOne(store: store) } }.buttonStyle(.borderedProminent).disabled(collector.isRunning || collector.isCapturing)
                        Button(collector.isRunning ? "Pause" : "Start scan") { collector.isRunning ? collector.pause() : collector.start(store: store) }.buttonStyle(.bordered).disabled(collector.isCapturing)
                        Button("Stop") { collector.stop() }.buttonStyle(.bordered).disabled(!collector.isRunning)
                        Button("Confirm current Story") { do { try collector.assignLastFrame(store: store) } catch { self.error = error.localizedDescription } }.buttonStyle(.bordered).disabled(collector.isRunning || collector.isCapturing || collector.lastFrameID == nil)
                        #else
                        Text("Open Collector on the Mac to capture Story responses.").font(.ostBody(11)).foregroundStyle(Theme.textDim)
                        #endif
                    }
                }
                #if os(macOS)
                if let image = collector.preview {
                    Image(nsImage: NSImage(cgImage: image, size: .zero)).resizable().scaledToFit().frame(maxHeight: 420)
                        .clipShape(RoundedRectangle(cornerRadius: 9))
                }
                #endif
                reviewSection
                card("IMPORT / RECOVERY", symbol: "checkmark.shield") {
                    Button("Approve clear, conflict-free ratings") { do { try collector.approveClear(store: store) } catch { self.error = error.localizedDescription } }.buttonStyle(.bordered)
                    Button("Import approved ratings…") { showImportConfirmation = true }.buttonStyle(.borderedProminent)
                    ForEach(collector.document.imports, id: \.self) { id in
                        HStack { Text("Import \(id.prefix(8))").font(.ostMono(10)); Spacer(); Button("Rollback…") { rollbackID = id }.buttonStyle(.bordered) }
                    }
                }
                if let error { Text(error).font(.ostBody(12)).foregroundStyle(Theme.rust) }
                Text(collector.message).font(.ostBody(11)).foregroundStyle(Theme.textDim).textSelection(.enabled)
            }
            .padding(24).frame(maxWidth: 1000, alignment: .leading).frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(Theme.bg)
        .confirmationDialog("Import the approved ratings? Existing ratings will be checked again before any write.", isPresented: $showImportConfirmation, titleVisibility: .visible) {
            Button("Import approved ratings", role: .destructive) { Task { do { try await collector.importApproved(store: store) } catch { self.error = error.localizedDescription } } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Roll back this imported batch? Later edits are protected.", isPresented: Binding(get: { rollbackID != nil }, set: { if !$0 { rollbackID = nil } }), titleVisibility: .visible) {
            Button("Roll back", role: .destructive) { if let id = rollbackID { Task { do { try await collector.rollback(id, store: store) } catch { self.error = error.localizedDescription } }; rollbackID = nil } }
            Button("Cancel", role: .cancel) { rollbackID = nil }
        }
    }

    private var workflowStatus: some View {
        card("CURRENT STORY", symbol: "list.clipboard") {
            if let snapshot = collector.snapshot {
                let slot = collector.selectedSlot
                let title = snapshot.titles.indices.contains(slot - 1) ? snapshot.titles[slot - 1] : "Unavailable"
                let id = snapshot.ostID(slot: slot)
                let rows = collector.document.observations.filter { $0.snapshotID == snapshot.id && $0.ostID == id && !$0.dismissed }
                Text("Batch \(snapshot.batch) · Story \(slot) of \(snapshot.ostIDs.count) · \(title)")
                    .font(.ostBody(12, weight: .semibold)).foregroundStyle(Theme.textPrimary).textSelection(.enabled)
                Text("\(rows.count) responses · \(rows.filter { !$0.confident || $0.audioVerified != true }.count) need review · \(id.map { collector.document.completeOSTs.contains($0) } == true ? "Complete" : "Incomplete")")
                    .font(.ostBody(11)).foregroundStyle(Theme.textDim)
                Text(collector.isCapturing ? "Keep this Story open while capture and track recognition finish." : "Open this Story’s response list, then capture. Review uncertain responses before marking the Story complete.")
                    .font(.ostBody(11)).foregroundStyle(Theme.textDim)
            } else {
                Text("Select a batch and save its posted order to begin.").font(.ostBody(11)).foregroundStyle(Theme.textDim)
            }
        }
    }

    private var snapshotPicker: some View {
        card("POSTED ORDER SNAPSHOT", symbol: "list.number") {
            HStack {
                Picker("Batch", selection: $selectedBatch) {
                    ForEach(store.batches) { batch in Text("Day \(batch.day) · Batch \(batch.index) · \(batch.slots.count) OSTs").tag(batch.index) }
                }.labelsHidden().accessibilityLabel("Batch").frame(maxWidth: 260)
                Picker("Saved Story order", selection: Binding(get: { collector.selectedSnapshot ?? collector.document.snapshots.last?.id ?? UUID() }, set: { collector.selectedSnapshot = $0 })) {
                    ForEach(collector.document.snapshots) { snapshot in Text("\(snapshot.ranking) · Batch \(snapshot.batch) · \(snapshot.createdAt.formatted(date: .abbreviated, time: .shortened))").tag(snapshot.id) }
                }.labelsHidden().accessibilityLabel("Saved Story order").frame(maxWidth: 520)
                Button("Save current batch order") {
                    guard let batch = store.batches.first(where: { $0.index == selectedBatch }) else { error = "Choose an existing batch before saving its posted order."; return }
                    do { try collector.recordPostedOrder(batch, store: store) } catch { self.error = error.localizedDescription }
                }.buttonStyle(.bordered)
            }
            .disabled(collector.isRunning || collector.isCapturing)
            if let snapshot = collector.snapshot { Text("\(snapshot.ostIDs.count) OSTs · captured order is kept for matching posted Stories").font(.ostBody(11)).foregroundStyle(Theme.textDim) }
            #if os(macOS)
            Stepper("Current Story: OST \(collector.selectedSlot)", value: $collector.selectedSlot, in: 1...max(1, collector.snapshot?.ostIDs.count ?? 1))
                .disabled(collector.isRunning || collector.isCapturing)
            #endif
        }
    }

    private var reviewSection: some View {
        card("BATCH REVIEW", symbol: "text.magnifyingglass") {
            #if os(macOS)
            if let snapshot = collector.snapshot, let ostID = snapshot.ostID(slot: collector.selectedSlot),
               let entry = store.leaderboard.first(where: { $0.id == ostID }) {
                Text("OST \(collector.selectedSlot) · \(entry.ost.title) · \(entry.ost.source ?? "Unknown franchise")")
                    .font(.ostBody(12, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                ForEach(store.people) { person in
                    HStack {
                        Text(person.name).font(.ostBody(11)).foregroundStyle(Theme.textDim)
                        Spacer()
                        if let score = store.scores[ostID]?[person.id] {
                            Text("Rated \(score.scoreLabel)").font(.ostMono(10)).foregroundStyle(Theme.accent)
                        } else {
                            Text("Missing rating").font(.ostMono(10)).foregroundStyle(Theme.rust)
                        }
                    }
                }
            }
            #endif
            if collector.document.observations.isEmpty { Text("No responses staged yet.").font(.ostBody(12)).foregroundStyle(Theme.textDim) }
            ForEach(collector.document.observations) { row in
                CollectorReviewRow(row: row, people: store.people, entries: store.leaderboard, scores: store.scores,
                    resolve: { person, ost, score, overwrite in
                        do { try collector.resolve(row.id, personID: person, ostID: ost, score: score, approve: true, allowReplacement: overwrite, store: store) }
                        catch { self.error = error.localizedDescription }
                    }, dismiss: {
                        do { try collector.dismiss(row.id) } catch { self.error = error.localizedDescription }
                    })
            }
            if collector.snapshot != nil { Button("Mark selected Story complete") { do { try collector.markComplete() } catch { self.error = error.localizedDescription } }.buttonStyle(.bordered).padding(.top, 5) }
        }
    }

    private func status(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top) { Text(title).font(.ostMono(10)).foregroundStyle(Theme.textDim).frame(width: 65, alignment: .leading); Text(value).font(.ostBody(11)).foregroundStyle(Theme.textPrimary).textSelection(.enabled) }
    }
    private func card<Content: View>(_ title: String, symbol: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: symbol).font(.ostMono(10, weight: .bold)).tracking(1).foregroundStyle(Theme.accent)
            content()
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading).background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: 10)).overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.separator, lineWidth: 1))
    }
}

private struct CollectorReviewRow: View {
    let row: CollectorObservation
    let people: [Person]
    let entries: [RankEntry]
    let scores: [Int: [Int: Double]]
    let resolve: (Int?, Int?, Double?, Bool) -> Void
    let dismiss: () -> Void
    @State private var personID: Int?
    @State private var ostID: Int?
    @State private var scoreText: String
    @State private var confirmOverwrite = false
    init(row: CollectorObservation, people: [Person], entries: [RankEntry], scores: [Int: [Int: Double]], resolve: @escaping (Int?, Int?, Double?, Bool) -> Void, dismiss: @escaping () -> Void) {
        self.row = row; self.people = people; self.entries = entries; self.scores = scores; self.resolve = resolve; self.dismiss = dismiss
        _personID = State(initialValue: row.personID); _ostID = State(initialValue: row.ostID)
        _scoreText = State(initialValue: row.score.map { String($0) } ?? "")
    }
    private var score: Double? { Double(scoreText.replacingOccurrences(of: ",", with: ".")) }
    private var existingScore: Double? { guard let ostID, let personID else { return nil }; return scores[ostID]?[personID] }
    private var conflict: Bool { existingScore != nil && existingScore != score }
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack { Text(row.username).font(.ostBody(12, weight: .semibold)).foregroundStyle(Theme.textPrimary); Text(row.response).font(.ostBody(12)).foregroundStyle(Theme.textDim).lineLimit(2); Spacer(); Text(row.confident ? "High confidence" : "Review").font(.ostMono(10, weight: .bold)).foregroundStyle(row.confident ? Theme.accent : Theme.rust) }
            Text(row.reason).font(.ostBody(10)).foregroundStyle(Theme.textDim).fixedSize(horizontal: false, vertical: true)
            if !row.imported {
                HStack {
                    Picker("Participant", selection: $personID) { Text("Choose participant").tag(Int?.none); ForEach(people) { Text($0.name).tag(Int?.some($0.id)) } }.frame(maxWidth: 180)
                    Picker("OST", selection: $ostID) { Text("Choose OST").tag(Int?.none); ForEach(entries) { Text("\($0.rank.map(String.init) ?? "–") · \($0.ost.title)").tag(Int?.some($0.id)) } }.frame(maxWidth: 300)
                    TextField("Rating 0–10", text: $scoreText).frame(width: 90).textFieldStyle(.roundedBorder)
                }.font(.ostBody(10))
                HStack {
                    Button("Approve") { if conflict { confirmOverwrite = true } else { resolve(personID, ostID, score, false) } }
                        .buttonStyle(.bordered).disabled(personID == nil || ostID == nil || score == nil || !(0...10).contains(score ?? -1))
                    if conflict { Text("Existing: \(existingScore?.scoreLabel ?? "?")").font(.ostMono(10)).foregroundStyle(Theme.rust) }
                    Button("Dismiss", action: dismiss).buttonStyle(.bordered)
                    #if os(macOS)
                    Button("Show source") { NSWorkspace.shared.open(CollectorStore.directory.appending(path: row.screenshot)) }.buttonStyle(.plain).font(.ostBody(10)).foregroundStyle(Theme.accent)
                    #endif
                }
            } else { Text("Imported · \(row.importedScore?.scoreLabel ?? "rating")").font(.ostMono(10)).foregroundStyle(Theme.accent) }
        }.padding(10).background(Theme.bg, in: RoundedRectangle(cornerRadius: 8))
        .confirmationDialog("Replace the existing rating?", isPresented: $confirmOverwrite, titleVisibility: .visible) {
            Button("Replace rating") { resolve(personID, ostID, score, true) }
            Button("Keep existing", role: .cancel) {}
        } message: { Text("The current score is \(existingScore?.scoreLabel ?? "missing"). Confirm only if this staged response is correct.") }
    }
}
