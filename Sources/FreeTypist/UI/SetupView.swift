import SwiftUI

struct SetupView: View {
    @ObservedObject private var setup = SetupState.shared
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var models = LocalModelManager.shared
    @ObservedObject private var engine = LocalInferenceService.shared
    @ObservedObject private var permissions = PermissionManager.shared
    @StateObject private var draft = PlaygroundDraft()
    @State private var isTestingModel = false
    @State private var modelTestMessage: String?
    @State private var modelTestError: String?
    @State private var modelTestTask: Task<Void, Never>?
    let onFinish: () -> Void

    private var engineReady: Bool {
        engine.isServerRunning && models.activeModelPath() != nil && engine.currentLoadedModelPath == models.activeModelPath()
    }
    private var modelChecked: Bool { engineReady && setup.verifiedModelID == models.selectedModel.id }
    private var canProceedWithModel: Bool {
        settings.activeProvider != .localEmbedded || modelChecked
    }
    private var hasAccess: Bool { permissions.isReady || settings.playgroundOnly }
    private var canContinue: Bool {
        switch setup.step {
        case .welcome: true
        case .model: canProceedWithModel
        case .accessibility: hasAccess
        case .tryTyping: setup.didAcceptCompletion && canProceedWithModel && hasAccess
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            stepIndicator.padding(.horizontal, 36).padding(.vertical, 20)
            CotypistStatusView(compact: true).padding(.horizontal, 32)
            Group {
                switch setup.step {
                case .welcome: welcome
                case .model: modelSetup
                case .accessibility: accessibilitySetup
                case .tryTyping: typingCheck
                }
            }
            .padding(.horizontal, 34).padding(.vertical, 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                if let previous = SetupStep(rawValue: setup.step.rawValue - 1) {
                    Button("Back") { setup.step = previous }
                }
                Spacer()
                if setup.step == .tryTyping && !setup.didAcceptCompletion {
                    Button("Skip Test") {
                        if setup.finish(skipTypingTest: true) { onFinish() }
                    }.disabled(!canProceedWithModel || !hasAccess)
                }
                Button(setup.step == .tryTyping ? "Finish" : "Continue") {
                    if setup.step == .tryTyping {
                        if setup.finish() { onFinish() }
                    } else if let next = SetupStep(rawValue: setup.step.rawValue + 1) {
                        setup.step = next
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent).disabled(!canContinue)
            }.controlSize(.large).padding(20)
        }
        .frame(width: 700, height: 580)
        .onAppear {
            permissions.startMonitoring()
            if setup.useBasicCompletions && settings.activeProvider == .localEmbedded && models.activeModelPath() == nil {
                ModelSelection.activate(.mock)
            }
        }
        .onChange(of: models.selectedModel) { _, _ in
            setup.verifiedModelID = nil
            modelTestMessage = nil
            modelTestError = nil
            modelTestTask?.cancel()
            isTestingModel = false
        }
        .onDisappear { modelTestTask?.cancel() }
    }

    private var stepIndicator: some View {
        HStack(spacing: 12) {
            ForEach(SetupStep.allCases, id: \.rawValue) { step in
                let current = step == setup.step
                let completed = step.rawValue < setup.step.rawValue
                if step != .welcome {
                    Rectangle().fill(.quaternary).frame(height: 1).accessibilityHidden(true)
                }
                HStack(spacing: 6) {
                    Image(systemName: completed ? "checkmark.circle.fill" : "\(step.rawValue + 1).circle\(current ? ".fill" : "")")
                        .font(.title3).foregroundStyle(current || completed ? Color.accentColor : Color.secondary)
                    Text(step.title).fontWeight(current ? .semibold : .regular)
                        .foregroundStyle(current ? .primary : .secondary)
                }.fixedSize().accessibilityElement(children: .combine)
                    .accessibilityAddTraits(current ? .isSelected : [])
            }
        }
    }

    private var welcome: some View {
        VStack(spacing: 20) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 90, height: 90)
                .clipShape(RoundedRectangle(cornerRadius: 20)).accessibilityHidden(true)
            VStack(spacing: 6) {
                Text("Welcome to FreeTypist").font(.largeTitle.bold())
                Text(settings.activeProvider == .tailscale
                     ? "Suggestions use \(settings.tailscalePeerName) over Tailscale."
                     : "Suggestions run on this Mac.").font(.title3).foregroundStyle(.secondary)
            }
            VStack(spacing: 12) {
                preference("Inline suggestions", enabled: $settings.isEnabled)
                Divider()
                preference("Spelling and contraction fixes", enabled: $settings.showSuggestedTypoFixes)
                Divider()
                preference("Emoji shortcuts", enabled: $settings.enableEmojiSuggestions)
            }
            .toggleStyle(.switch).frame(width: 360).padding(.top, 12)
        }
    }

    private func preference(_ label: String, enabled: Binding<Bool>) -> some View {
        Toggle(isOn: enabled) {
            Text(label).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var modelSetup: some View {
        VStack(spacing: 18) {
            Text("Choose a model").font(.largeTitle.bold())
            if settings.activeProvider == .localEmbedded {
                Text("\(SystemResourceMonitor.shared.cpuChipName) · \(SystemResourceMonitor.shared.totalSystemMemoryGB) GB memory")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 18) {
                    LocalModelControls(inSetup: true).disabled(isTestingModel)
                    if isTestingModel {
                        HStack { ProgressView().controlSize(.small); Text("Checking suggestions…") }
                    } else if let error = modelTestError {
                        Text(error).foregroundStyle(.red)
                        Button("Try Again") { testModel() }.disabled(!engineReady)
                    } else if modelChecked {
                        Label(modelTestMessage ?? "Model ready", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                    Divider()
                    Button("Use Built-in Predictor") { ModelSelection.activate(.mock) }
                        .disabled(models.isDownloading || isTestingModel)
                }
                .frame(maxWidth: 480).padding(.top, 12)
                .onChange(of: engineReady, initial: true) { _, ready in
                    if ready && !modelChecked && !isTestingModel { testModel() }
                }
            } else {
                Text(settings.activeProvider == .mock ? "Built-in predictor" : settings.modelName).font(.title3)
                if settings.activeProvider == .tailscale { Text(settings.tailscalePeerName).foregroundStyle(.secondary) }
                Button("Choose a Model on This Mac…") { ModelSelection.activate(.localEmbedded) }
            }
        }
    }

    private var accessibilitySetup: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("Typing in other apps").font(.largeTitle.bold())
                if !settings.playgroundOnly { PermissionsView() }
                Divider()
                preference("Playground only", enabled: $settings.playgroundOnly).toggleStyle(.switch)
            }.frame(maxWidth: 500).padding(.vertical, 34).frame(maxWidth: .infinity)
        }
    }

    private var typingCheck: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Try a suggestion").font(.title.bold())
                Spacer()
                if setup.didAcceptCompletion {
                    Label("Accepted", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else if !settings.isEnabled {
                    Button("Enable Suggestions") { settings.isEnabled = true }
                }
            }
            PlaygroundView(draft: draft, isSetup: true, onAccepted: { setup.didAcceptCompletion = true })
            if !canProceedWithModel { Button("Check Model") { setup.step = .model } }
            if !hasAccess { Button("Check Accessibility") { setup.step = .accessibility } }
        }
    }

    private func testModel() {
        guard engineReady else { return }
        let modelID = models.selectedModel.id
        isTestingModel = true; modelTestError = nil; modelTestMessage = nil
        modelTestTask = Task { @MainActor in
            defer { if models.selectedModel.id == modelID { isTestingModel = false } }
            let suite = "com.freetypist.setup-check.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let testSettings = AppSettings(defaults: defaults)
            testSettings.personalizationStrength = .off
            do {
                let result = try await EmbeddedLocalProvider(allowFallback: false).complete(
                    context: PromptContext(precedingText: "Thank you for ", maxWords: 4), settings: testSettings)
                try Task.checkCancellation()
                guard models.selectedModel.id == modelID, engineReady, settings.activeProvider == .localEmbedded else { return }
                guard !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    modelTestError = "No suggestion returned. Try again or choose another model."
                    return
                }
                setup.verifiedModelID = modelID
                setup.useBasicCompletions = false
                modelTestMessage = "Model ready · \(result.latencyMs) ms"
            } catch is CancellationError { }
            catch { if models.selectedModel.id == modelID { modelTestError = error.localizedDescription } }
        }
    }
}
