import SwiftUI

private struct SubmissionCandidate: Identifiable {
    let id = UUID()
    var title: String
    var source: String
    var submitterID: Int?
    var include = true
    var catalogMessage: String?
}

struct SubmissionImportView: View {
    let store: AppStore
    let defaultSubmitterID: Int?
    @Environment(\.dismiss) private var dismiss
    @State private var pasted = ""
    @State private var candidates: [SubmissionCandidate] = []
    @State private var message: String?
    @State private var busy = false
    @State private var confirmImport = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("ASSISTED SUBMISSION IMPORT").font(.ostDisplay(18, weight: .semibold)).foregroundStyle(Theme.accent)
            Text("Paste participant names and one OST per line. Use “Title — Franchise”; entries are reviewed before the existing Add OST workflow saves them.").font(.ostBody(11)).foregroundStyle(Theme.textDim)
            TextEditor(text: $pasted).font(.ostBody(12)).frame(minHeight: 95).scrollContentBackground(.hidden).padding(8).background(Theme.bg, in: RoundedRectangle(cornerRadius: 8))
            HStack { Button("Parse preview") { parse() }.buttonStyle(.bordered); Text("Up to five entries per participant").font(.ostMono(9)).foregroundStyle(Theme.textDim) }
            ScrollView { VStack(spacing: 8) {
                ForEach($candidates) { $item in
                    VStack(alignment: .leading, spacing: 7) {
                        Toggle("Import this entry", isOn: $item.include).font(.ostBody(10))
                        TextField("OST title", text: $item.title).textFieldStyle(.roundedBorder)
                        TextField("Franchise", text: $item.source).textFieldStyle(.roundedBorder)
                        Picker("Submitter", selection: $item.submitterID) { Text("Choose participant").tag(Int?.none); ForEach(store.people) { Text($0.name).tag(Int?.some($0.id)) } }
                        HStack { Button("Search music catalog") { Task { await searchCatalog(item.id) } }.buttonStyle(.bordered); if let text = item.catalogMessage { Text(text).font(.ostBody(10)).foregroundStyle(Theme.textDim).lineLimit(2) } }
                        if duplicate(item) { Label("Possible duplicate in this or a previous ranking", systemImage: "exclamationmark.triangle.fill").font(.ostBody(10)).foregroundStyle(Theme.rust) }
                    }.padding(10).background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: 8))
                }
            } }
            if let message { Text(message).font(.ostBody(11)).foregroundStyle(Theme.textDim).textSelection(.enabled) }
            HStack { Button("Close") { dismiss() }.buttonStyle(.bordered); Spacer(); Button("Import selected…") { confirmImport = true }.buttonStyle(.borderedProminent).disabled(busy || candidates.isEmpty || !candidates.contains(where: \.include)) }
        }.padding(20).frame(minWidth: 560, minHeight: 590).preferredColorScheme(.dark)
            .confirmationDialog("Add the reviewed submissions using existing roster rules?", isPresented: $confirmImport, titleVisibility: .visible) {
                Button("Add selected submissions") { Task { await importSelected() } }; Button("Cancel", role: .cancel) {}
            }
    }
    private func duplicate(_ item: SubmissionCandidate) -> Bool {
        AddOstRules.historyConflict(title: item.title, source: item.source, history: store.history) != nil || store.leaderboard.contains { $0.ost.title.localizedCaseInsensitiveCompare(item.title) == .orderedSame && ($0.ost.source ?? "").localizedCaseInsensitiveCompare(item.source) == .orderedSame }
    }
    private func parse() {
        var personID = defaultSubmitterID; var rows: [SubmissionCandidate] = []
        for raw in pasted.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines); guard !line.isEmpty else { continue }
            if line.hasSuffix(":") { let name = String(line.dropLast()).trimmingCharacters(in: .whitespaces); personID = store.people.first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }?.id; continue }
            let dash = line.components(separatedBy: " — "); let pieces = dash.count > 1 ? dash : line.components(separatedBy: " - ")
            rows.append(SubmissionCandidate(title: pieces.first?.trimmingCharacters(in: .whitespaces) ?? line, source: pieces.dropFirst().joined(separator: " — ").trimmingCharacters(in: .whitespaces), submitterID: personID))
        }
        let counts = Dictionary(grouping: rows, by: { $0.submitterID.map(String.init) ?? "missing" })
        guard rows.count <= 100, counts.values.allSatisfy({ $0.count <= 5 }) else { message = "Limit is five per participant and 100 entries per review."; return }
        candidates = rows; message = "Parsed \(rows.count). Verify participant, franchise, duplicates, and any catalog suggestions before importing."
    }
    private func searchCatalog(_ id: UUID) async {
        guard let item = candidates.first(where: { $0.id == id }) else { return }
        do { let rows = try await store.searchCatalog("\(item.title) \(item.source)").prefix(3); let result = rows.map { "\($0.title) · \($0.collection)" }.joined(separator: "; "); if let i = candidates.firstIndex(where: { $0.id == id }) { candidates[i].catalogMessage = result.isEmpty ? "No catalog matches." : "Suggestions only: \(result)" } }
        catch { if let i = candidates.firstIndex(where: { $0.id == id }) { candidates[i].catalogMessage = error.localizedDescription } }
    }
    private func importSelected() async {
        busy = true; defer { busy = false }; var added = 0; var issues: [String] = []
        for item in candidates where item.include {
            let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines), source = item.source.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let id = item.submitterID, store.people.contains(where: { $0.id == id }), !title.isEmpty else { issues.append("\(title): choose a participant and title"); continue }
            guard !duplicate(item) else { issues.append("\(title): duplicate; skipped"); continue }
            if await store.addOst(title: title, source: source.isEmpty ? nil : source, submitterID: id, link: nil) { added += 1 } else { issues.append("\(title): \(store.lastError ?? "save failed")") }
        }
        message = "Added \(added). " + issues.joined(separator: " · "); if issues.isEmpty { dismiss() }
    }
}
