import SwiftUI

/// Apply the destination last. Browsing a list of machines must never route a draft to one.
@MainActor
enum ModelSelection {
    static func activate(_ provider: AIProviderType, server: OllamaServer? = nil, model: String? = nil) {
        let settings = AppSettings.shared
        if provider == .tailscale {
            guard let server, !server.id.isEmpty, let model, server.models.contains(model) else { return }
        }
        if provider == .ollama, model?.isEmpty != false { return }
        CompletionEngine.shared.dismiss()
        OllamaStatus.shared.reset()
        if settings.activeProvider == .tailscale { settings.activeProvider = .mock }
        settings.tailscalePeerID = server?.id ?? ""
        settings.tailscalePeerName = server?.name ?? ""
        settings.modelName = model ?? provider.defaultModel
        settings.activeProvider = provider
        SetupState.shared.useBasicCompletions = provider == .mock
        if provider == .localEmbedded, let path = LocalModelManager.shared.activeModelPath() {
            LocalInferenceService.shared.startServer(for: path)
        } else {
            LocalInferenceService.shared.stopServer()
        }
        MenuBarController.shared.rebuildMenu()
    }
}

struct ModelSettings: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var models = LocalModelManager.shared
    @ObservedObject private var ollama = OllamaStatus.shared
    @State private var choosing: AIProviderType?

    var body: some View {
        Form {
            Section("Suggestions") {
                Picker("Source", selection: Binding(get: { settings.activeProvider }, set: choose)) {
                    ForEach([AIProviderType.localEmbedded, .mock, .ollama, .tailscale]) { type in
                        Text(type.title).tag(type)
                    }
                }.disabled(models.isDownloading)

                switch settings.activeProvider {
                case .localEmbedded:
                    LocalModelControls()
                case .mock:
                    EmptyView()
                case .ollama, .tailscale:
                    if settings.activeProvider == .tailscale {
                        LabeledContent("Device", value: settings.tailscalePeerName)
                        Text("This device receives up to 320 characters before the cursor on the current line.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    LabeledContent("Model", value: settings.modelName)
                    if let error = ollama.fallbackReason {
                        Label("\(error) Using the built-in predictor.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Button("Change Model…") { choosing = settings.activeProvider }
                        if settings.activeProvider == .tailscale {
                            Button("Use This Mac Only") { ModelSelection.activate(.localEmbedded) }
                        }
                    }
                }
            }
            if settings.activeProvider == .localEmbedded {
                Section("This Mac") {
                    LabeledContent(SystemResourceMonitor.shared.cpuChipName,
                                   value: "\(SystemResourceMonitor.shared.totalSystemMemoryGB) GB memory")
                    Button("Show Models in Finder") { models.revealInFinder() }
                }
            }
            Section("On battery") {
                Toggle("Suggest only on request  ⌃⇧Space", isOn: $settings.batteryOnlyOnDemand)
                    .onChange(of: settings.batteryOnlyOnDemand) { _, enabled in
                        if enabled { settings.requestCompletionShortcutEnabled = true }
                    }
                if settings.activeProvider == .localEmbedded {
                    Toggle("Shorten suggestions", isOn: $settings.batteryShorterCompletions)
                    Picker("Unload idle model", selection: $settings.idleEngineSleepMinutes) {
                        Text("Never").tag(0)
                        ForEach([1, 5, 10, 15, 30, 60], id: \.self) { Text("After \($0) minutes").tag($0) }
                    }
                }
            }
        }.formStyle(.grouped)
        .sheet(item: $choosing) { type in OllamaChooser(remote: type == .tailscale) }
    }

    private func choose(_ type: AIProviderType) {
        switch type {
        case .localEmbedded, .mock: ModelSelection.activate(type)
        case .ollama, .tailscale: choosing = type
        }
    }
}

struct LocalModelControls: View {
    var inSetup = false
    @ObservedObject private var models = LocalModelManager.shared
    @ObservedObject private var engine = LocalInferenceService.shared

    var body: some View {
        Picker("Model", selection: $models.selectedModel) {
            ForEach(models.availableModels) { model in
                let label = model.id == models.recommendedModel.id ? " · Recommended"
                    : model.id == "qwen-3.5-0.8b" ? " · Fast" : ""
                Text(model.displayName + label).tag(model)
            }
        }
        .disabled(models.isDownloading)
        .onChange(of: models.selectedModel) { _, _ in
            SetupState.shared.verifiedModelID = nil
            ModelSelection.activate(.localEmbedded)
        }
        if models.isDownloading {
            HStack {
                VStack(alignment: .leading) {
                    ProgressView(value: models.downloadProgress)
                    Text(models.downloadStatusMessage).font(.caption).foregroundStyle(.secondary)
                }
                Button("Cancel") { models.cancelDownload() }
            }
        } else if let path = models.activeModelPath() {
            if !inSetup || !engine.isServerRunning {
                HStack {
                    if engine.isStarting { ProgressView().controlSize(.small) }
                    Text(engine.serverStatus).foregroundStyle(.secondary)
                    Spacer()
                    if engine.isServerRunning {
                        Button("Unload Model") { engine.stopServer(reason: "Loads on next use") }
                    } else if !engine.isStarting {
                        Button("Load Model") { engine.startServer(for: path) }
                    }
                }
            }
        } else {
            HStack {
                Text(inSetup ? "One-time download" : "Using the built-in predictor").foregroundStyle(.secondary)
                Spacer()
                Button("Download \(models.selectedModel.sizeText)") {
                    ModelSelection.activate(.localEmbedded)
                    models.startDownload(model: models.selectedModel)
                }.buttonStyle(.borderedProminent)
            }
            if let error = models.downloadError { Text(error).foregroundStyle(.red) }
        }
    }
}

private struct OllamaChooser: View {
    let remote: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var servers: [OllamaServer] = []
    @State private var peer = ""
    @State private var model = ""
    @State private var loading = true
    @State private var error: String?
    @State private var refresh = 0

    private var selected: OllamaServer? { servers.first { $0.id == peer } }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(remote ? "Ollama over Tailscale" : "Ollama on this Mac").font(.title2.weight(.semibold))
            if loading {
                HStack { ProgressView().controlSize(.small); Text("Looking for installed models…") }
            } else if let error {
                Label(error, systemImage: "exclamationmark.triangle")
            } else if servers.isEmpty {
                Text(remote ? "No online devices with Ollama models on port 11434." : "No local models installed in Ollama.")
            } else {
                Form {
                    if remote {
                        Picker("Device", selection: $peer) {
                            Text("Choose a device").tag("")
                            ForEach(servers) { server in
                                Text(server.name).tag(server.id)
                            }
                        }.onChange(of: peer) { _, _ in model = selected?.models.first ?? "" }
                    }
                    if let selected {
                        Picker("Model", selection: $model) {
                            ForEach(selected.models, id: \.self) { Text($0).tag($0) }
                        }
                    }
                }
            }
            if remote {
                Text("Choose a device you trust. It can read up to 320 characters before the cursor on the current line. Clipboard contents, window context and saved history stay on this Mac.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Refresh") { refresh += 1 }.disabled(loading)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(remote ? "Use This Device" : "Use Model") {
                    guard let selected, selected.models.contains(model) else { return }
                    ModelSelection.activate(remote ? .tailscale : .ollama, server: remote ? selected : nil, model: model)
                    dismiss()
                }.buttonStyle(.borderedProminent).disabled(loading || selected?.models.contains(model) != true)
            }
        }
        .frame(width: 440).padding(24)
        .task(id: refresh) {
            loading = true
            servers = []
            peer = ""
            model = ""
            error = nil
            do {
                let discovery = OllamaDiscovery.shared
                if remote {
                    let found = try await discovery.discoverTailnet()
                    try Task.checkCancellation()
                    servers = found
                } else {
                    let names = try await discovery.localModels()
                    try Task.checkCancellation()
                    if let first = names.first {
                        peer = "loopback"
                        servers = [OllamaServer(id: peer, name: "This Mac", models: names)]
                        model = first
                    }
                }
            } catch {
                if Task.isCancelled { return }
                self.error = error.localizedDescription
            }
            loading = false
        }
    }
}
