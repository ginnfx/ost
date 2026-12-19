import SwiftUI

struct ListeningAssistantView: View {
    let store: AppStore
    var onClose: (() -> Void)? = nil
    var compact = false
    @State private var assistant = ListeningAssistant.shared
    @State private var question = ""
    @State private var confirmFallback = false
    @State private var actionToApprove: UUID?
    @State private var confirmAction = false
    private var actionQueue: AssistantActionQueue { .shared }
    @State private var followsLatest = true
    @State private var selectedDestination: AssistantDestination?
    @FocusState private var inputFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ListeningAssistantPreferences.providerKey) private var provider = ListeningAssistantPreferences.defaultProvider
    @AppStorage(MLXAssistantConfiguration.directoryKey) private var mlxDirectory = ""
    @AppStorage(ListeningAssistantPreferences.ollamaURLKey) private var ollamaURL = ListeningAssistantPreferences.defaultOllamaURL
    @AppStorage(ListeningAssistantPreferences.ollamaModelKey) private var ollamaModel = ListeningAssistantPreferences.defaultOllamaModel
    @AppStorage(ListeningAssistantPreferences.instructionsKey) private var additionalInstructions = ListeningAssistantPreferences.defaultInstructions
    @AppStorage(ListeningAssistantPreferences.styleKey) private var responseStyle = "balanced"
    @AppStorage(ListeningAssistantPreferences.includeNotesKey) private var includeNotes = true
    @AppStorage(ListeningAssistantPreferences.includeHistoryKey) private var includeHistory = true

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if assistant.messages.isEmpty {
                            intro
                                .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
                        }
                        ForEach(assistant.messages) { message in
                            if message.role == .user || !message.text.isEmpty {
                                messageBubble(message)
                                    .modifier(AssistantMessageEntrance(reduceMotion: reduceMotion))
                                    .id(message.id)
                                    .transition(.asymmetric(
                                        insertion: .offset(x: message.role == .user ? 18 : -10, y: 8)
                                            .combined(with: .scale(scale: 0.98, anchor: message.role == .user ? .trailing : .leading))
                                            .combined(with: .opacity),
                                        removal: .opacity
                                    ))
                            }
                        }
                        if isWorking {
                            thinkingCard
                                .id("thinking")
                                .transition(.offset(y: 10).combined(with: .scale(scale: 0.98, anchor: .top)).combined(with: .opacity))
                        }
                        ForEach(actionQueue.items) { item in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(item.summary).font(.ostBody(12))
                                Text(item.status).font(.ostMono(10)).foregroundStyle(Theme.textDim)
                                if item.pending {
                                    HStack {
                                        Button("Review & apply") { actionToApprove = item.id; confirmAction = true }
                                        Button("Decline") { actionQueue.reject(item.id) }
                                    }.buttonStyle(.bordered)
                                }
                            }.padding(12).background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: 9))
                        }
                        if case .failed(let text) = assistant.state {
                            Label(text, systemImage: "exclamationmark.triangle")
                                .font(.ostBody(12)).foregroundStyle(Theme.rust)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(12)
                                .background(Theme.rust.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
                                .transition(.move(edge: .top).combined(with: .opacity))
                            Button("Use another local model…") { confirmFallback = true }
                                .buttonStyle(.bordered)
                        }
                    }
            .frame(maxWidth: 620, alignment: .leading)
                    .padding(16)
                    .frame(maxWidth: .infinity)
                    .animation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.86),
                               value: assistant.messages.count)
                    .animation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.86),
                               value: assistant.messages.last?.text.isEmpty)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: isWorking)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.20), value: isFailed)
                }
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentSize.height - geometry.visibleRect.maxY < 72
                } action: { _, atBottom in
                    followsLatest = atBottom
                }
                .onChange(of: assistant.messages.count) { _, _ in
                    // A newly submitted question should always bring its own reply into view.
                    followsLatest = true
                    guard let last = assistant.messages.last else { return }
                    if reduceMotion {
                        if isWorking { proxy.scrollTo("thinking", anchor: .bottom) }
                        else { proxy.scrollTo(last.id, anchor: .bottom) }
                    } else {
                        withAnimation(.easeOut(duration: 0.22)) {
                            if isWorking { proxy.scrollTo("thinking", anchor: .bottom) }
                            else { proxy.scrollTo(last.id, anchor: .bottom) }
                        }
                    }
                }
                .onChange(of: assistant.messages.last?.text) { _, _ in
                    guard followsLatest else { return }
                    guard let last = assistant.messages.last else { return }
                    if reduceMotion {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    } else {
                        withAnimation(.easeOut(duration: 0.18)) { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
            }
            composer
        }
        .background(Theme.bg)
        .sheet(item: $selectedDestination) { destination in
            Group {
                switch destination {
                case .ost(let entry):
                    DetailView(store: store, ostID: entry.ost.id) { selectedDestination = nil }
                case .history(let entry):
                    HistoryView(store: store, initialSearch: entry.title, focusedEntryID: entry.id)
                }
            }
                #if os(iOS)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .presentationBackground(Theme.bgRaised)
                #else
                .frame(minWidth: 620, maxWidth: 920, minHeight: 520, maxHeight: 800)
                #endif
        }
        .task {
            assistant.refreshAvailability()
            if compact {
                await Task.yield()
                inputFocused = true
            }
        }
        .confirmationDialog("Switch models? Your visible conversation is kept.", isPresented: $confirmFallback, titleVisibility: .visible) {
            ForEach(AssistantModelID.selectable.filter { $0 != assistant.activeModel }) { model in
                Button(model.title) { Task { await assistant.selectModel(model) } }
            }
        }
        .confirmationDialog("Apply this change?", isPresented: $confirmAction, titleVisibility: .visible) {
            if let id = actionToApprove {
                Button("Apply approved change") { Task { await actionQueue.approve(id, store: store) } }
            }
        } message: {
            Text(actionQueue.items.first { $0.id == actionToApprove }?.summary ?? "")
        }
        .onChange(of: provider) { _, value in
            if let model = AssistantModelID(rawValue: value) { Task { await assistant.selectModel(model) } }
        }
        .onChange(of: mlxDirectory) { _, _ in assistant.newConversation() }
        .onChange(of: ollamaURL) { _, _ in assistant.stop(); assistant.refreshAvailability() }
        .onChange(of: ollamaModel) { _, _ in assistant.stop(); assistant.refreshAvailability() }
        .onChange(of: includeHistory) { _, _ in assistant.newConversation() }
        .onChange(of: includeNotes) { _, _ in assistant.newConversation() }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text("Listening assistant")
                    .font(.ostDisplay(19, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                Menu {
                    ForEach(AssistantModelID.selectable) { model in
                        Button { Task { await assistant.selectModel(model) } } label: {
                            Label(model.title, systemImage: model == assistant.activeModel ? "checkmark" : "circle")
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text("Model: \(assistant.activeModel.shortTitle)")
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                    }.font(.ostBody(11)).foregroundStyle(Theme.accent)
                }.menuStyle(.borderlessButton).fixedSize().disabled(assistant.isSwitching)
                Text("Conversation stays visible; provider context is bounded.").font(.ostMono(9)).foregroundStyle(Theme.textDim)
            }
            Spacer()
            Button("New chat", systemImage: "square.and.pencil") { assistant.newConversation() }
                .labelStyle(.iconOnly)
                .help("Start a new conversation")
                .disabled(assistant.messages.isEmpty)
            if let onClose {
                Button("Close assistant", systemImage: "xmark", action: onClose)
                    .labelStyle(.iconOnly)
                    .help("Close assistant")
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 13)
        .background(Theme.bgRaised)
        .overlay(alignment: .bottom) { Theme.separator.frame(height: 1) }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "waveform.and.magnifyingglass")
                .font(.system(size: 27)).foregroundStyle(Theme.accent)
            Text("Ask your OST library")
                .font(.ostDisplay(18, weight: .semibold)).foregroundStyle(Theme.textPrimary)
            Text("Search the full roster and History, inspect individual ratings, compare batches, or explore your stats and saved notes.")
                .font(.ostBody(13)).foregroundStyle(Theme.textDim)
            HStack(spacing: 8) {
                suggestion("What’s near the top of my ranking?")
                suggestion("Find a saved idea to revisit")
            }
        }
        .padding(18)
        .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.separator, lineWidth: 1))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var thinkingCard: some View {
        HStack(spacing: 12) {
            TimelineView(.animation(minimumInterval: 1.0 / 12.0, paused: reduceMotion)) { timeline in
                let phase = timeline.date.timeIntervalSinceReferenceDate * 3.2
                ZStack {
                    Circle()
                        .fill(Theme.accent.opacity(reduceMotion ? 0.14 : 0.10 + 0.07 * (0.5 + 0.5 * sin(phase))))
                        .frame(width: 38, height: 38)
                    Image(systemName: "waveform")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .scaleEffect(reduceMotion ? 1 : 0.94 + 0.08 * (0.5 + 0.5 * sin(phase)))
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text("Thinking")
                        .font(.ostBody(13, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                    if !reduceMotion {
                        TimelineView(.animation(minimumInterval: 1.0 / 8.0)) { timeline in
                            let phase = timeline.date.timeIntervalSinceReferenceDate * 4
                            HStack(spacing: 3) {
                                ForEach(0..<3) { index in
                                    let wave = 0.5 + 0.5 * sin(phase - Double(index) * 0.8)
                                    Circle()
                                        .fill(Theme.accent.opacity(0.3 + 0.65 * wave))
                                        .frame(width: 4, height: 4)
                                        .offset(y: -2 * wave)
                                }
                            }
                            .accessibilityHidden(true)
                        }
                    }
                }
                Text(assistant.activity)
                    .font(.ostBody(11)).foregroundStyle(Theme.textDim)
                    .contentTransition(.opacity)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: assistant.activity)
            }
            Spacer(minLength: 8)
            Button { assistant.stop() } label: {
                Label("Stop", systemImage: "stop.fill")
                    .font(.ostBody(11, weight: .semibold))
                    .padding(.horizontal, 11).padding(.vertical, 8)
                    .background(Theme.cardSurface, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Cancels the current response")
        }
        .padding(12)
        .background {
            RoundedRectangle(cornerRadius: 11)
                .fill(Theme.bgRaised)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2).fill(Theme.accent).frame(width: 3)
                }
        }
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(Theme.accent.opacity(0.18), lineWidth: 1))
        .accessibilityElement(children: .contain)
    }

    private func suggestion(_ text: String) -> some View {
        Button(text) { send(text) }
            .font(.ostBody(11, weight: .medium)).foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(Theme.cardSurface, in: Capsule())
            .buttonStyle(.plain)
            .scaleEffect(isAvailable ? 1 : 0.98)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isAvailable)
            .disabled(!isAvailable)
    }

    private func messageBubble(_ message: ListeningAssistant.Message) -> some View {
        let linkedEntries = message.role == .assistant ? matchingEntries(for: message) : []
        let linkedHistory = message.role == .assistant ? matchingHistory(for: message) : []
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                if message.role == .user { Spacer(minLength: 50) }
                Group {
                    if message.role == .user { Text(verbatim: message.text.isEmpty ? "…" : message.text) }
                    else { renderedMessageText(message.text.isEmpty ? "…" : message.text) }
                }
                    .font(.ostBody(13)).foregroundStyle(Theme.textPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
                    .background(message.role == .user ? Theme.accent.opacity(0.2) : Theme.bgRaised,
                                in: RoundedRectangle(cornerRadius: 10))
                    .overlay(alignment: message.role == .user ? .trailing : .leading) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(message.role == .user ? Theme.accent : Theme.accent.opacity(0.55))
                            .frame(width: 2)
                            .padding(.vertical, 8)
                    }
                if message.role == .assistant { Spacer(minLength: 50) }
            }
            if !linkedEntries.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(linkedEntries) { entry in
                        relatedOSTCard(entry)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                .padding(.leading, 2)
                .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.84),
                           value: linkedEntries.map(\.id))
            }
            if !linkedHistory.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(linkedHistory) { entry in historyResultCard(entry) }
                }
                .padding(.leading, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func matchingEntries(for message: ListeningAssistant.Message) -> [RankEntry] {
        Array(store.leaderboard.filter { message.ostIDs.contains($0.id) && message.text.localizedCaseInsensitiveContains($0.ost.title) }.prefix(6))
    }

    private func matchingHistory(for message: ListeningAssistant.Message) -> [HistoryEntry] {
        Array(store.history.filter { message.historyIDs.contains($0.id) && message.text.localizedCaseInsensitiveContains($0.title) }.prefix(20))
    }

    private func historyResultCard(_ entry: HistoryEntry) -> some View {
        Button { selectedDestination = .history(entry) } label: {
            HStack(spacing: 12) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 17, weight: .medium)).foregroundStyle(Theme.accent)
                    .frame(width: 54, height: 54)
                    .background(Theme.cardSurface, in: RoundedRectangle(cornerRadius: 7))
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.title).font(.ostBody(13, weight: .semibold)).foregroundStyle(Theme.textPrimary).lineLimit(2)
                    Text([entry.source, entry.batchLabel].compactMap { $0 }.joined(separator: " · "))
                        .font(.ostBody(11)).foregroundStyle(Theme.textDim).lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.textDim)
            }
            .padding(9)
            .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.separator, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open historical entry for \(entry.title)")
    }

    private func relatedOSTCard(_ entry: RankEntry) -> some View {
        Button {
            selectedDestination = .ost(entry)
        } label: {
            HStack(spacing: 12) {
                CoverImage(path: entry.ost.coverImagePath, epoch: store.coverEpoch(for: entry.ost.id))
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 62, height: 62)
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.ost.title)
                        .font(.ostBody(13, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(2)
                    Text([entry.ost.source, entry.rank.map { "#\($0)" }].compactMap { $0 }.joined(separator: " · "))
                        .font(.ostBody(11)).foregroundStyle(Theme.textDim).lineLimit(1)
                    if let average = entry.average {
                        Label("\(average.scoreLabel)/10 · \(entry.ratingCount) \(entry.ratingCount == 1 ? "vote" : "votes")",
                              systemImage: "star.fill")
                            .font(.ostBody(10, weight: .medium)).foregroundStyle(Theme.accent)
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.textDim)
            }
            .padding(9)
            .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.separator, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open \(entry.ost.title), ratings and details")
        .accessibilityHint("Shows the soundtrack cover and rating breakdown")
    }

    private func inlineMessageText(_ source: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        if let richText = try? AttributedString(markdown: source, options: options) { return Text(richText) }
        return Text(source)
    }

    private func renderedMessageText(_ source: String) -> some View {
        let blocks = ListeningAssistantMarkdown.blocks(source)
        return VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block.kind {
                case .paragraph:
                    inlineMessageText(block.text).lineSpacing(3)
                case .heading(let level):
                    inlineMessageText(block.text)
                        .font(.ostBody(level == 1 ? 17 : 15, weight: .semibold))
                        .padding(.top, 2)
                case .list(let marker):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(marker == "-" || marker == "*" ? "•" : marker)
                            .foregroundStyle(Theme.accent)
                        inlineMessageText(block.text).lineSpacing(3)
                    }
                case .quote:
                    HStack(alignment: .top, spacing: 9) {
                        Rectangle().fill(Theme.accent.opacity(0.6)).frame(width: 2)
                        inlineMessageText(block.text).lineSpacing(3).foregroundStyle(Theme.textDim)
                    }.fixedSize(horizontal: false, vertical: true)
                case .code:
                    ScrollView(.horizontal) {
                        Text(verbatim: block.text).font(.ostMono(12)).textSelection(.enabled)
                            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .background(Theme.bgRaised.opacity(0.8), in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if case .unavailable(let text) = assistant.state {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "info.circle").foregroundStyle(Theme.accent)
                    Text(text).font(.ostBody(12)).foregroundStyle(Theme.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Check again") { assistant.refreshAvailability() }
                        .font(.ostBody(11, weight: .semibold))
                }
            }
            HStack(alignment: .bottom, spacing: 10) {
                TextField("Ask about your listening…", text: $question, axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.plain)
                    .font(.ostBody(13))
                    .focused($inputFocused)
                    .submitLabel(.send)
                    .onTapGesture { inputFocused = true }
                    .onSubmit { send(question) }
                    .accessibilityLabel("Ask the listening assistant")
                Button { send(question) } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 29)).foregroundStyle(isAvailable ? Theme.accent : Theme.textDim)
                }
                .buttonStyle(.plain)
                .disabled(!isAvailable || question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .opacity(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.55 : 1)
                .scaleEffect(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.92 : 1)
                .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.8), value: question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("Send question")
            }
            .padding(11)
            .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).stroke(inputFocused ? Theme.accent.opacity(0.6) : Theme.separator, lineWidth: 1))
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: inputFocused)
            .contentShape(RoundedRectangle(cornerRadius: 11))
            .simultaneousGesture(TapGesture().onEnded { inputFocused = true })
            Text("\(assistant.activeModel.shortTitle) · shared tools · chat stays in memory")
                .font(.ostBody(10)).foregroundStyle(Theme.textDim)
            if !assistant.performanceSummary.isEmpty {
                Text(assistant.performanceSummary).font(.ostMono(9)).foregroundStyle(Theme.textDim)
            }
        }
        .frame(maxWidth: compact ? 300 : 460)
        .padding(14)
        .frame(maxWidth: .infinity)
        .background(Theme.bgRaised.opacity(0.65))
    }

    private var isAvailable: Bool {
        switch assistant.state {
        case .ready, .failed: true
        case .working, .unavailable: false
        }
    }

    private var isWorking: Bool {
        if case .working = assistant.state { return true }
        return false
    }

    private var isFailed: Bool {
        if case .failed = assistant.state { return true }
        return false
    }

    private func send(_ text: String) {
        guard isAvailable else {
            inputFocused = true
            return
        }
        assistant.ask(text, store: store,
                      additionalInstructions: additionalInstructions, responseStyle: responseStyle,
                      includeNotes: includeNotes, includeHistory: includeHistory)
        question = ""
        inputFocused = true
    }
}

private enum AssistantDestination: Identifiable {
    case ost(RankEntry)
    case history(HistoryEntry)
    var id: String {
        switch self {
        case .ost(let entry): "ost-\(entry.ost.id)"
        case .history(let entry): "history-\(entry.id)"
        }
    }
}


/// Animate each newly visible message independently, including the first streamed chunk.
private struct AssistantMessageEntrance: ViewModifier {
    let reduceMotion: Bool
    @State private var appeared = false
    func body(content: Content) -> some View {
        content
            .opacity(appeared || reduceMotion ? 1 : 0)
            .offset(y: appeared || reduceMotion ? 0 : 14)
            .scaleEffect(appeared || reduceMotion ? 1 : 0.97, anchor: .bottomLeading)
            .onAppear {
                if reduceMotion { appeared = true }
                else { withAnimation(.spring(response: 0.48, dampingFraction: 0.78)) { appeared = true } }
            }
    }
}
