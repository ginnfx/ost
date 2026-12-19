// Settings embedded in the main app navigation.

import SwiftUI
#if os(macOS)
import AppKit
import SystemConfiguration
#endif

struct SettingsView: View {
    @AppStorage(Theme.presetKey) private var presetID = "emerald"
    @AppStorage(Theme.customAccentKey) private var customAccentHex = ""
    @AppStorage(Theme.fxDefaultsKey) private var fxEnabled = true
    @AppStorage(Theme.fxIntensityKey) private var fxIntensity = 1.0
    @AppStorage(Theme.visualizerKey) private var visualizerEnabled = false
    @AppStorage(Theme.motionKey) private var motionMode = MotionMode.subtle.rawValue
    @AppStorage(SoundKit.mutedDefaultsKey) private var uiSoundsMuted = false
    @AppStorage(AttractModeController.enabledKey) private var attractEnabled = true
    @AppStorage(AttractModeController.idleSecondsKey) private var attractIdle = AttractModeController.defaultIdleSeconds
    @AppStorage(ListeningAssistantPreferences.providerKey) private var assistantProvider = ListeningAssistantPreferences.defaultProvider
    @AppStorage(MLXAssistantConfiguration.smallDirectoryKey) private var mlxSmallDirectory = ""
    @AppStorage(MLXAssistantConfiguration.directoryKey) private var mlxDirectory = ""
    @State private var mlxStatus = ""
    @State private var category: SettingsCategory = .general
    @State private var hoveredCategory: SettingsCategory?
    @Namespace private var categorySelection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ListeningAssistantPreferences.ollamaURLKey) private var ollamaURL = ListeningAssistantPreferences.defaultOllamaURL
    @AppStorage(ListeningAssistantPreferences.ollamaModelKey) private var ollamaModel = ListeningAssistantPreferences.defaultOllamaModel
    @State private var ollamaModels: [String] = []
    @State private var ollamaStatus = ""
    @State private var checkingOllama = false
    @AppStorage(ListeningAssistantPreferences.instructionsKey) private var assistantInstructions = ListeningAssistantPreferences.defaultInstructions
    @AppStorage(ListeningAssistantPreferences.styleKey) private var assistantStyle = "balanced"
    @AppStorage(ListeningAssistantPreferences.includeNotesKey) private var assistantIncludesNotes = true
    @AppStorage(ListeningAssistantPreferences.includeHistoryKey) private var assistantIncludesHistory = true
    #if os(macOS)
    @AppStorage("ost.lan.enabled") private var lanEnabled = false
    #endif

    // Working color for the custom picker; seeded from whatever accent is live.
    @State private var customColor = Theme.accent
    @State private var roundStatus: RoundStatus?
    @State private var retireChallenge: RetireChallenge?
    @State private var typedWord = ""
    @State private var roundActionInFlight = false
    @State private var showingBackupExporter = false
    @State private var showingBackupImporter = false
    @State private var backupDocument = OSTBackupDocument(data: Data())
    @State private var backupMessage: String?
    @State private var backupError: String?
    @State private var pendingBackupSnapshot: Data?
    @State private var showingRestoreConfirmation = false

    private var usingCustom: Bool { !customAccentHex.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            settingsHeader
            categoryBar
                .padding(.top, 22)
            settingsContent
                .assistantClearance()
                .id(category)
                .transition(categoryTransition)
                .padding(.top, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
            .frame(maxWidth: 820, maxHeight: .infinity, alignment: .top)
        .padding(.horizontal, 24)
        .padding(.top, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.bg)
        .tint(Theme.accent)
        .animation(Theme.motion(.navigation, reduceMotion: reduceMotion), value: category)
        .task { roundStatus = await AppStore.shared.roundStatus() }
        .fileExporter(isPresented: $showingBackupExporter, document: backupDocument,
                      contentType: .json, defaultFilename: "OSTTracker-Backup") { result in
            switch result {
            case .success: backupMessage = "Backup saved. Keep it somewhere outside this app, such as Files or iCloud Drive."
            case .failure(let error): backupError = error.localizedDescription
            }
        }
        .fileImporter(isPresented: $showingBackupImporter, allowedContentTypes: [.json],
                      allowsMultipleSelection: false) { result in
            Task {
                do {
                    let urls = try result.get()
                    guard let url = urls.first else { return }
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    let data = try Data(contentsOf: url)
                    let portable = try JSONDecoder().decode(PortableBackup.self, from: data)
                    pendingBackupSnapshot = try portable.validatedSnapshot()
                    showingRestoreConfirmation = true
                } catch {
                    backupError = error.localizedDescription
                }
            }
        }
        .alert("Backup", isPresented: Binding(get: { backupMessage != nil }, set: { if !$0 { backupMessage = nil } })) {
            Button("OK") { backupMessage = nil }
        } message: { Text(backupMessage ?? "") }
        .alert("Couldn’t use backup", isPresented: Binding(get: { backupError != nil }, set: { if !$0 { backupError = nil } })) {
            Button("OK") { backupError = nil }
        } message: { Text(backupError ?? "") }
        .confirmationDialog("Restore this backup?", isPresented: $showingRestoreConfirmation,
                            titleVisibility: .visible) {
            Button("Replace app data and sync", role: .destructive) {
                guard let snapshot = pendingBackupSnapshot else { return }
                Task {
                    do {
                        try await AppStore.shared.restoreBackupSnapshot(snapshot)
                        backupMessage = "Backup restored. OST Tracker is syncing the restored data to your account."
                    } catch { backupError = error.localizedDescription }
                    pendingBackupSnapshot = nil
                }
            }
            Button("Cancel", role: .cancel) { pendingBackupSnapshot = nil }
        } message: {
            Text("This replaces the data on this device and then syncs it to Supabase and your other devices.")
        }
        #if os(macOS)
        .onChange(of: lanEnabled) { _, _ in
            Task { await AppStore.shared.reconfigureLAN() }
        }
        #endif
        .sheet(item: $retireChallenge) { challenge in
            VStack(alignment: .leading, spacing: 16) {
                Text("Retire this ranking?").font(.title2.bold())
                Text("Current OSTs move to History. You can restore their ratings and batches while the roster is empty. People and notes stay.")
                    .font(.callout)
                Text("Type \(challenge.word) to confirm")
                    .font(.headline.monospaced())
                TextField("Confirmation word", text: $typedWord)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                HStack {
                    Button("Cancel") { retireChallenge = nil; typedWord = "" }
                    Spacer()
                    Button("Retire ranking", role: .destructive) {
                        roundActionInFlight = true
                        Task {
                            let succeeded = await AppStore.shared.retireRound(challengeId: challenge.challengeId, word: typedWord)
                            roundActionInFlight = false
                            if succeeded {
                                retireChallenge = nil
                                typedWord = ""
                                roundStatus = await AppStore.shared.roundStatus()
                            }
                        }
                    }
                    .disabled(typedWord != challenge.word || roundActionInFlight)
                }
            }
            .padding(24)
            .frame(maxWidth: 410)
        }
    }

    private var categoryTransition: AnyTransition {
        if reduceMotion || motionMode == MotionMode.minimal.rawValue { return .identity }
        return .opacity.combined(with: .offset(y: 6))
    }

    private var settingsHeader: some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 14)
                    .fill(Theme.accent.opacity(0.12))
                    .frame(width: 48, height: 48)
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Theme.accent)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("Settings").font(.ostDisplay(24, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                Text("Make OST Tracker feel like yours.")
                    .font(.ostBody(12)).foregroundStyle(Theme.textDim)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var categoryBar: some View {
        GeometryReader { geometry in
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(SettingsCategory.allCases) { item in
                    Button {
                        withAnimation(Theme.motion(.navigation, reduceMotion: reduceMotion)) { category = item }
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: item.icon).font(.system(size: 12, weight: .semibold))
                            Text(item.rawValue).font(.ostBody(12, weight: .semibold)).lineLimit(1)
                        }
                        .foregroundStyle(category == item ? Theme.textPrimary : Theme.textDim)
                        .frame(maxWidth: .infinity)
                        .frame(minWidth: item == .account ? 130 : 105, minHeight: 42)
                        .background {
                            if category == item {
                                RoundedRectangle(cornerRadius: 9)
                                    .fill(Theme.cardSurface)
                                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.separator.opacity(0.8), lineWidth: 1))
                                    .matchedGeometryEffect(id: "settingsSelection", in: categorySelection)
                            } else if hoveredCategory == item {
                                RoundedRectangle(cornerRadius: 9).fill(Theme.cardSurface.opacity(0.45))
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        withAnimation(Theme.motion(.feedback, reduceMotion: reduceMotion)) { hoveredCategory = hovering ? item : nil }
                    }
                    .accessibilityAddTraits(category == item ? .isSelected : [])
                }
            }
            .padding(5)
            .frame(minWidth: geometry.size.width)
          }
        }
        .frame(height: 52)
        .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.separator.opacity(0.45), lineWidth: 1))
    }

    private var settingsContent: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(category.rawValue).font(.ostDisplay(18, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                    Text(category.detail).font(.ostBody(12)).foregroundStyle(Theme.textDim)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 3)
            }
            switch category {
            case .general:
                appearance
                effects
                screensaver
                sound
            case .assistant:
                assistantSettings
            case .ranking:
                competition
                roundManagement
            case .account:
                CloudAccountSection()
                #if os(macOS)
                CompetitionAccountSection()
                #endif
                backupSection
            case .connections:
                localNetwork
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    private var backupSection: some View {
        Section("Data & recovery") {
            Text("Save a backup of your OSTs, ratings, notes and history, or restore one to this device.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button {
                Task {
                    do {
                        let snapshot = try await AppStore.shared.makeBackupSnapshot()
                        let portable = PortableBackup(snapshot: snapshot)
                        let encoder = JSONEncoder()
                        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                        backupDocument = OSTBackupDocument(data: try encoder.encode(portable))
                        showingBackupExporter = true
                    } catch { backupError = error.localizedDescription }
                }
            } label: {
                Label("Save backup to Files…", systemImage: "square.and.arrow.down")
            }
            Button { showingBackupImporter = true } label: {
                Label("Restore from backup…", systemImage: "arrow.counterclockwise")
            }
            .foregroundStyle(.orange)
        }
    }

    private var assistantSettings: some View {
        settingsGroup("AI assistant") {
            Picker("Default assistant model", selection: $assistantProvider) {
                ForEach(AssistantModelID.selectable) { model in Text(model.title).tag(model.rawValue) }
            }
            .onChange(of: assistantProvider) { _, value in
                if let model = AssistantModelID(rawValue: value) { Task { await ListeningAssistant.shared.selectModel(model, makeDefault: true) } }
            }
            Text("All models share library tools. Additions and rating changes are staged for explicit approval before saving. Changing models keeps the visible conversation.")
                .font(.caption).foregroundStyle(.secondary)
            #if os(macOS)
            if assistantProvider == "mlx" || assistantProvider == "mlx4b" {
                Text("Qwen runs locally on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
                DisclosureGroup("Advanced model options") {
                TextField("9B model folder (blank uses Application Support)", text: $mlxDirectory)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                TextField("4B model folder (blank uses Application Support)", text: $mlxSmallDirectory).textFieldStyle(.roundedBorder)
                Text(MLXAssistantConfiguration.directory(for: AssistantModelID(rawValue: assistantProvider) ?? .qwen9b).path)
                    .font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
                HStack {
                    Button("Check model files") {
                        mlxStatus = MLXAssistantConfiguration.isInstalled(at: MLXAssistantConfiguration.directory(for: AssistantModelID(rawValue: assistantProvider) ?? .qwen9b)) ? "Selected Qwen checkpoint is installed and ready."
                            : "The model download is incomplete or the folder is incorrect."
                        ListeningAssistant.shared.refreshAvailability()
                    }
                    Button("Unload model to free memory") {
                        Task {
                            await MLXAssistantClient.shared.unload()
                            mlxStatus = "Idle model released. It will reload on the next question."
                        }
                    }
                    .disabled(ListeningAssistant.shared.state == .working)
                }
                if !mlxStatus.isEmpty { Text(mlxStatus).font(.caption).foregroundStyle(.secondary) }
                Text("Retrieved OST records stay on this device.")
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
            #endif
            if assistantProvider == "ollama" {
                TextField("Ollama server URL", text: $ollamaURL)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                TextField("Downloaded model", text: $ollamaModel)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                HStack {
                    Button(checkingOllama ? "Checking…" : "Check server and list models") {
                        checkingOllama = true
                        let address = ollamaURL
                        Task {
                            defer { checkingOllama = false }
                            do {
                                let models = try await OllamaAssistant.models(at: address)
                                guard address == ollamaURL else { return }
                                ollamaModels = models
                                ollamaStatus = models.isEmpty ? "Connected. Download a tool-capable model in Ollama first." : "Connected. Select an installed model below."
                            } catch {
                                ollamaModels = []
                                ollamaStatus = "Couldn’t connect: \(error.localizedDescription)"
                            }
                        }
                    }
                    .disabled(checkingOllama)
                    if checkingOllama { ProgressView().controlSize(.small) }
                }
                if !ollamaModels.isEmpty {
                    Picker("Installed models", selection: $ollamaModel) {
                        if !ollamaModels.contains(ollamaModel) { Text(ollamaModel).tag(ollamaModel) }
                        ForEach(ollamaModels, id: \.self) { Text($0).tag($0) }
                    }
                }
                if !ollamaStatus.isEmpty { Text(ollamaStatus).font(.caption).foregroundStyle(.secondary) }
                Text("Run Ollama on your Mac and download a tool-capable model, for example: ollama pull qwen3.5:9b. The model download is several GB. On iPhone, enter the Mac’s LAN address instead of localhost; Ollama must accept LAN connections.")
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                Text("Questions, recent chat, and retrieved records—including names and individual ratings—are sent to the configured Ollama server. A server on this Mac keeps inference local. Chat is retained in memory until New chat or the app exits.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if assistantProvider == "apple" {
                Text("Apple runs on-device. Its small context window can limit complex questions; Ollama can support larger models and conversations.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Picker("Response style", selection: $assistantStyle) {
                Text("Balanced").tag("balanced")
                Text("Concise").tag("concise")
                Text("Detailed").tag("detailed")
            }
            Toggle("Use saved notes", isOn: $assistantIncludesNotes)
            Toggle("Use History and archived ratings", isOn: $assistantIncludesHistory)
            VStack(alignment: .leading, spacing: 6) {
                Text("Additional instructions").font(.subheadline.weight(.medium))
                TextEditor(text: $assistantInstructions)
                    .font(.system(.body, design: .rounded))
                    .frame(minHeight: 84, maxHeight: 150)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: 8))
                    .onChange(of: assistantInstructions) { _, value in
                        if value.count > 1200 { assistantInstructions = String(value.prefix(1200)) }
                    }
                Text("Up to 1,200 characters. Add tone or formatting preferences; these cannot change what data the assistant may access.")
                    .font(.caption2).foregroundStyle(.secondary)
                if assistantInstructions != ListeningAssistantPreferences.defaultInstructions {
                    Button("Use recommended instructions") {
                        assistantInstructions = ListeningAssistantPreferences.defaultInstructions
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func settingsGroup<Content: View>(
        _ title: String,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        #if os(iOS)
        DisclosureGroup(title, content: content)
        #else
        Section(title, content: content)
        #endif
    }

    // MARK: Competition

    @ViewBuilder
    private var localNetwork: some View {
        #if os(macOS)
        Section("iPhone connection") {
            Toggle("Allow iPhone access on this local network", isOn: $lanEnabled)
                .disabled(AppStore.shared.isReconfiguringLAN)
            if lanEnabled, let code = AppStore.shared.lanPairingCode {
                let host = (SCDynamicStoreCopyLocalHostName(nil) as String?) ?? ProcessInfo.processInfo.hostName
                let localHost = host.hasSuffix(".local") ? host : "\(host).local"
                let address = "http://\(localHost):8765"
                LabeledContent("Mac address", value: address)
                LabeledContent("Pairing code", value: code)
                    .textSelection(.enabled)
                Button("Copy connection") {
                    var link = URLComponents()
                    link.scheme = "osttracker"
                    link.host = "pair"
                    link.queryItems = [
                        URLQueryItem(name: "address", value: address),
                        URLQueryItem(name: "token", value: code),
                    ]
                    if let text = link.string {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        // The link carries the full-access token; don't leave it lying around.
                        let copied = NSPasteboard.general.changeCount
                        Task {
                            try? await Task.sleep(for: .seconds(120))
                            guard NSPasteboard.general.changeCount == copied else { return }
                            NSPasteboard.general.clearContents()
                        }
                    }
                }
                Text("Paste the connection on your iPhone within 2 minutes, after which it is cleared from the clipboard. Keep this Mac and the app running while connected.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if lanEnabled {
                Text("Starting local network access…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        #else
        Section("Mac connection") {
            if let address = UserDefaults.standard.string(forKey: LANConnection.addressKey) {
                LabeledContent("Connected to", value: address)
            }
            Button("Reconnect to Mac") { Task { await AppStore.shared.start() } }
            Button("Forget this Mac") { AppStore.shared.disconnectFromMac() }
        }
        #endif
    }

    /// The one server-backed preference here: the elimination threshold lives in
    /// Python's app_settings (it changes competition results), so this reads and
    /// writes the store rather than UserDefaults.
    private var competition: some View {
        settingsGroup("Competition") {
            Stepper(value: thresholdBinding, in: 1...20) {
                LabeledContent("Eliminate at", value: "\(threshold) OSTs out")
            }
            Text("Number of fallen OSTs needed to eliminate a person in Slices.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var threshold: Int { AppStore.shared.elimination?.threshold ?? 5 }

    private var thresholdBinding: Binding<Int> {
        Binding(
            get: { threshold },
            set: { new in Task { await AppStore.shared.setEliminationThreshold(new) } }
        )
    }

    private var roundManagement: some View {
        settingsGroup("Rankings") {
            LabeledContent("Current ranking", value: "\(roundStatus?.currentName ?? "None") · \(roundStatus?.activeOstCount ?? 0) OSTs")
            Button("Retire current ranking…") {
                Task {
                    typedWord = ""
                    retireChallenge = await AppStore.shared.retireChallenge()
                }
            }
            .disabled((roundStatus?.activeOstCount ?? 0) == 0 || roundActionInFlight)
            if let roundStatus {
                ForEach(roundStatus.archives.filter { $0.restoredAt == nil }) { archive in
                    HStack {
                        Text("\(archive.name) · \(archive.ostCount) OSTs")
                            .font(.caption)
                        Spacer()
                        Button("Restore") {
                            roundActionInFlight = true
                            Task {
                                let succeeded = await AppStore.shared.restoreRound(id: archive.id)
                                roundActionInFlight = false
                                if succeeded { self.roundStatus = await AppStore.shared.roundStatus() }
                            }
                        }
                        .disabled(roundStatus.activeOstCount != 0 || roundActionInFlight)
                    }
                }
            }
            Text("Restore requires an empty current ranking.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Appearance

    private var appearance: some View {
        settingsGroup("Appearance") {
            Picker("Motion", selection: $motionMode) {
                ForEach(MotionMode.allCases) { mode in
                    Text(mode.title).tag(mode.rawValue)
                }
            }
            .pickerStyle(.segmented)
            Text("macOS Reduce Motion overrides this setting.")
                .font(.caption)
                .foregroundStyle(.secondary)
            LabeledContent("Accent theme") {
                HStack(spacing: 10) {
                    ForEach(Theme.presets) { preset in
                        Button { selectPreset(preset.id) } label: {
                            Circle()
                                .fill(Color(hex: preset.accentHex))
                                .frame(width: 24, height: 24)
                                .overlay {
                                    if !usingCustom, presetID == preset.id {
                                        Circle().strokeBorder(.primary, lineWidth: 2)
                                    }
                                }
                                .frame(width: 32, height: 32)
                        }
                        .buttonStyle(.plain)
                        .help(preset.name)
                        .accessibilityLabel("\(preset.name) accent")
                    }
                }
            }
            ColorPicker("Custom accent", selection: $customColor, supportsOpacity: false)
                .onChange(of: customColor) { _, new in applyCustom(new) }
            if usingCustom {
                Button("Reset to preset") {
                    customAccentHex = ""
                    customColor = Theme.accent
                }
                .font(.callout)
            }
        }
    }

    private func selectPreset(_ id: String) {
        customAccentHex = ""       // preset wins only when no custom is set
        presetID = id
        customColor = Color(hex: Theme.presets.first { $0.id == id }?.accentHex ?? Theme.defaultAccentHex)
    }

    private func applyCustom(_ color: Color) {
        let hex = PlatformColor(color).srgbHexString
        guard Theme.isValidHex(hex), hex != customAccentHex else { return }
        customAccentHex = hex
    }

    // MARK: Effects

    private var effects: some View {
        settingsGroup("Visual effects") {
            Toggle("Audio visualizer", isOn: $visualizerEnabled)
            Text("Show the spectrum beneath artwork when lyrics aren't available.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle("Music-reactive effects", isOn: $fxEnabled)
            Picker("Spectrum intensity", selection: $fxIntensity) {
                Text("Subtle").tag(0.5)
                Text("Default").tag(1.0)
                Text("Vivid").tag(1.5)
            }
            .pickerStyle(.segmented)
            .disabled(!visualizerEnabled)
        }
    }

    // MARK: Screensaver

    private var screensaver: some View {
        settingsGroup("Screensaver") {
            Toggle("Idle attract mode", isOn: $attractEnabled)
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent("Idle timeout", value: idleLabel)
                Slider(value: $attractIdle, in: 30...300, step: 15)
                    .disabled(!attractEnabled)
            }
        }
    }

    private var idleLabel: String {
        let secs = Int(attractIdle)
        return secs < 60 ? "\(secs)s" : String(format: "%.1f min", attractIdle / 60)
    }

    // MARK: Sound

    private var sound: some View {
        settingsGroup("Sound") {
            Toggle("Mute UI sounds", isOn: $uiSoundsMuted)
        }
    }
}


private enum SettingsCategory: String, CaseIterable, Identifiable {
    case general = "General", assistant = "Assistant", ranking = "Rankings", account = "Account & Data", connections = "Connections"
    var id: String { rawValue }

    var icon: String {
        switch self {
        case .general: "paintpalette"
        case .assistant: "waveform.and.magnifyingglass"
        case .ranking: "list.number"
        case .account: "person.crop.circle"
        case .connections: "network"
        }
    }

    var detail: String {
        switch self {
        case .general: "Appearance, motion, and sound."
        case .assistant: "Choose a model and personalize your assistant."
        case .ranking: "Manage rankings and competition rules."
        case .account: "Your accounts, backups, and recovery."
        case .connections: "Connect your devices on the local network."
        }
    }
}
