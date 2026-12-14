import ServiceManagement
import SwiftUI

enum SettingsPane: Int, Identifiable, CaseIterable {
    case playground, general, writing, apps, activity, models, typing, shortcuts, privacy, history

    var id: Int { rawValue }
    var title: String {
        switch self {
        case .playground: "Playground"
        case .general: "General"
        case .writing: "Writing Style"
        case .apps: "App Rules"
        case .activity: "Activity"
        case .models: "Models"
        case .typing: "Suggestions"
        case .shortcuts: "Shortcuts"
        case .privacy: "Privacy"
        case .history: "Writing History"
        }
    }

    var icon: String {
        switch self {
        case .playground: "character.cursor.ibeam"
        case .general: "gearshape"
        case .writing: "text.quote"
        case .apps: "macwindow.on.rectangle"
        case .activity: "chart.bar"
        case .models: "cpu"
        case .typing: "text.append"
        case .shortcuts: "keyboard"
        case .privacy: "hand.raised"
        case .history: "clock.arrow.circlepath"
        }
    }
}

@MainActor
final class SettingsNavigation: ObservableObject {
    @Published var pane: SettingsPane
    init(_ pane: SettingsPane) { self.pane = pane }
}

public struct SettingsView: View {
    @ObservedObject var navigation: SettingsNavigation
    @StateObject private var draft = PlaygroundDraft()
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var permissions = PermissionManager.shared

    init(navigation: SettingsNavigation) { self.navigation = navigation }

    public var body: some View {
        NavigationSplitView {
            List(selection: $navigation.pane) {
                rows([.playground, .activity])
                Section("Typing") { rows([.typing, .writing, .shortcuts, .apps]) }
                Section("Settings") { rows([.general, .models, .privacy, .history]) }
            }
            .listStyle(.sidebar)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    Divider()
                    HStack(spacing: 9) {
                        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 32, height: 32)
                            .clipShape(RoundedRectangle(cornerRadius: 7))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("FreeTypist").font(.headline)
                            Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        Toggle("Suggestions", isOn: $settings.isEnabled).labelsHidden()
                            .toggleStyle(.switch).controlSize(.small)
                    }.padding(12)
                }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 270)
        } detail: {
            detail
                .frame(minWidth: 538, maxWidth: .infinity, minHeight: 460, maxHeight: .infinity)
                .navigationTitle(navigation.pane.title)
        }
        .navigationSplitViewStyle(.balanced)
        .onChange(of: navigation.pane) { _, pane in
            let restore = pane == .history ? SettingsPane.playground : pane
            AppStorage.defaults.set(restore.rawValue, forKey: "ft_lastPane")
        }
    }

    private var status: String {
        if !settings.isEnabled || settings.isAppExcluded(bundleIdentifier: "com.freetypist.playground") { return "Paused" }
        if settings.activeProvider == .tailscale { return "Tailscale" }
        if settings.playgroundOnly || !permissions.isReady { return "Playground only" }
        return "On this Mac"
    }

    private func rows(_ panes: [SettingsPane]) -> some View {
        ForEach(panes) { pane in
            Label(pane.title, systemImage: pane.icon).tag(pane)
        }
    }

    @ViewBuilder private var detail: some View {
        switch navigation.pane {
        case .playground: PlaygroundView(draft: draft)
        case .general: GeneralSettings()
        case .typing: SuggestionSettings()
        case .shortcuts: ShortcutSettings()
        case .writing: WritingSettings()
        case .apps: AppRulesView()
        case .models: ModelSettings()
        case .privacy: PrivacySettings()
        case .history: HistoryView()
        case .activity: ActivityView()
        }
    }
}

private struct GeneralSettings: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var menuBar = MenuBarController.shared
    @ObservedObject private var updater = AppUpdater.shared
    @ObservedObject private var migrator = CotypistMigrator.shared
    @State private var loginStatus = SMAppService.mainApp.status
    @State private var loginError: String?
    @State private var changingLogin = false
    @State private var confirmImport = false

    var body: some View {
        Form {
            Section {
                Toggle("Open at login", isOn: Binding(
                    get: { loginStatus == .enabled || loginStatus == .requiresApproval },
                    set: changeLoginItem
                )).disabled(changingLogin)
                if loginStatus == .requiresApproval {
                    LabeledContent("Approval required") {
                        Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
                if let loginError { Text(loginError).foregroundStyle(.red) }
                Toggle("Show in menu bar", isOn: Binding(get: { menuBar.isVisibleInMenuBar },
                                                        set: menuBar.setVisibleInMenuBar))
                if menuBar.isVisibleInMenuBar {
                    Toggle("Show today’s word count", isOn: $settings.showWordCountInMenuBar)
                        .disabled(!settings.recordUsageStatistics)
                } else {
                    Text("Open FreeTypist from Applications or Spotlight to return to Settings.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Set Up FreeTypist…") { menuBar.openSetup() }
                    if !menuBar.isVisibleInMenuBar {
                        Spacer()
                        Button("Quit FreeTypist") { NSApp.terminate(nil) }
                    }
                }
            }

            Section("Access") {
                Toggle("Playground only", isOn: $settings.playgroundOnly)
                if !settings.playgroundOnly { PermissionsView() }
            }

            CotypistStatusView()
            if migrator.isCotypistInstalled {
                Section("Cotypist") {
                    Button(migrator.isMigrating ? "Importing…" : "Import from Cotypist…") { confirmImport = true }
                        .disabled(migrator.isMigrating)
                    if let result = migrator.lastMigrationReport { Text(result.statusMessage).foregroundStyle(.secondary) }
                }
                .confirmationDialog("Import writing history, statistics, preferences and app rules?",
                                    isPresented: $confirmImport, titleVisibility: .visible) {
                    Button("Import") { _ = migrator.migrateAllFromCotypist(includeDatabaseKeychainUnlock: true) }
                } message: { Text("Matching preferences and app rules will be replaced.") }
            }
            Section("Updates") {
                LabeledContent("FreeTypist \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")") {
                    Button("Check for Updates…") { updater.checkForUpdates() }.disabled(!updater.canCheckForUpdates)
                }
                Toggle("Check automatically", isOn: Binding(get: { updater.automaticallyChecksForUpdates },
                    set: updater.setAutomaticChecks)).disabled(updater.controller == nil)
            }
        }
        .formStyle(.grouped)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginStatus = SMAppService.mainApp.status
        }
    }

    private func changeLoginItem(_ enabled: Bool) {
        guard !changingLogin else { return }
        changingLogin = true
        loginError = nil
        Task { @MainActor in
            do {
                if enabled { try SMAppService.mainApp.register() }
                else { try await SMAppService.mainApp.unregister() }
            } catch { loginError = error.localizedDescription }
            loginStatus = SMAppService.mainApp.status
            settings.launchAtLogin = loginStatus == .enabled
            changingLogin = false
        }
    }
}

struct CompletionLengthPicker: View {
    @ObservedObject private var settings = AppSettings.shared
    var body: some View {
        Picker("Length", selection: $settings.completionLength) {
            ForEach(CompletionLengthPreset.allCases) { preset in
                Text(preset.lengthLabel)
                    .tag(preset)
            }
        }
    }
}

private struct SuggestionSettings: View {
    @ObservedObject private var settings = AppSettings.shared
    var body: some View {
        Form {
            Section {
                CompletionLengthPicker()
                Stepper("Delay  \(settings.debounceMs) ms", value: $settings.debounceMs, in: 0...800, step: 10)
                Stepper("Minimum characters  \(settings.minTriggerCharacters)", value: $settings.minTriggerCharacters, in: 1...20)
                Toggle("Suggest in the middle of a line", isOn: $settings.enableMidLineCompletions)
                Toggle("Play a sound on acceptance", isOn: $settings.playSoundOnAccept)
            }
            Section("Spelling") {
                Toggle("Suggest spelling and contraction fixes", isOn: $settings.showSuggestedTypoFixes)
                Toggle("Pause predictions on possible typos", isOn: $settings.hideCompletionsOnSuspectedTypo)
            }
            Section("Appearance") {
                HStack(spacing: 0) {
                    Text("Looking forward to ")
                    Text("hearing from you.").foregroundStyle(settings.ghostTextColorPreset.swiftUIColor)
                        .opacity(settings.ghostTextOpacity)
                        .font(.system(size: 16 + settings.ghostFontSizeOffset))
                    Spacer()
                    if settings.showShortcutBadges { Text("⇥").font(.headline).foregroundStyle(.secondary) }
                }.font(.system(size: 16)).padding(.vertical, 10).lineLimit(1)
                Picker("Text colour", selection: $settings.ghostTextColorPreset) {
                    ForEach(GhostColorPreset.allCases) { colour in
                        Text(colour == .systemGray ? "System grey" : colour.rawValue).tag(colour)
                    }
                }
                Slider(value: $settings.ghostTextOpacity, in: 0.25...1, step: 0.05) { Text("Opacity") }
                Stepper("Text size  \(Int(settings.ghostFontSizeOffset).formatted(.number.sign(strategy: .always()))) pt",
                        value: $settings.ghostFontSizeOffset, in: -3...6)
                Toggle("Show shortcut badges", isOn: $settings.showShortcutBadges)
            }
            Section("Emoji") {
                Toggle("Suggest emoji for shortcodes", isOn: $settings.enableEmojiSuggestions)
                Toggle("Suggest emoji for emoticons", isOn: $settings.suggestEmojiFromEmoticons)
                Picker("Skin tone", selection: $settings.preferredEmojiSkinTone) {
                    ForEach(EmojiSkinTone.allCases) { tone in Text(tone.rawValue).tag(tone) }
                }
                if settings.preferredEmojiSkinTone != .neutral {
                    Toggle("Include neutral variants", isOn: $settings.includeNeutralEmojiVariant)
                }
            }
            Section("Playground") {
                Toggle("Show alternative completions", isOn: $settings.enableWordAlternatives)
                Toggle("Show synonyms for selected words", isOn: $settings.enableContextualSynonyms)
            }
        }.formStyle(.grouped)
    }
}

struct ShortcutSettings: View {
    @ObservedObject private var settings = AppSettings.shared
    var body: some View {
        Form {
            Section("Keyboard") {
                LabeledContent("Accept suggestion", value: "Tab")
                LabeledContent("Accept next word", value: "⌥ Tab")
                Toggle("Request suggestion  ⌃⇧Space", isOn: $settings.requestCompletionShortcutEnabled)
                    .disabled(settings.batteryOnlyOnDemand)
                Toggle("Check paragraph spelling  ⌃⌥S", isOn: $settings.paragraphSpellingShortcutEnabled)
                Picker("Escape", selection: $settings.escapeBehavior) {
                    Text("Dismiss").tag(EscapeKeyBehavior.dismissThenPassToApp)
                    Text("Pause for 15 seconds").tag(EscapeKeyBehavior.pauseBriefly)
                    Text("Pause until switching apps").tag(EscapeKeyBehavior.offUntilAppSwitch)
                    Text("Pass to app").tag(EscapeKeyBehavior.passToApp)
                }
            }
            Section("Next word") {
                Toggle("Include trailing space", isOn: $settings.includeTrailingSpaceOnWordAccept)
                Toggle("Include punctuation", isOn: $settings.includeTrailingPunctuationOnWordAccept)
            }
            Section("Abbreviations") { SnippetList(values: $settings.personalDictionary, slash: false) }
            Section("Slash commands") {
                Toggle("Enable slash commands", isOn: $settings.enableSlashCommands)
                if settings.enableSlashCommands { SnippetList(values: $settings.slashCommands, slash: true) }
            }
        }.formStyle(.grouped)
    }
}

private struct SnippetList: View {
    @Binding var values: [String: String]
    let slash: Bool
    @State private var key = ""
    @State private var expansion = ""
    @State private var editing: String?
    @State private var showingEditor = false

    var body: some View {
        ForEach(values.keys.sorted(), id: \.self) { item in
            HStack(spacing: 12) {
                Text(item).monospaced().frame(minWidth: 72, alignment: .leading)
                Text(values[item] ?? "").lineLimit(1).foregroundStyle(.secondary)
                Spacer()
                Button("Edit…") {
                    key = item
                    expansion = values[item] ?? ""
                    editing = item
                    showingEditor = true
                }
            }
        }
        Button(slash ? "Add Command…" : "Add Abbreviation…") {
            key = ""
            expansion = ""
            editing = nil
            showingEditor = true
        }
        .sheet(isPresented: $showingEditor) {
            VStack(alignment: .leading, spacing: 14) {
                Text(slash ? "Slash Command" : "Abbreviation").font(.title2.bold())
                TextField(slash ? "/shortcut" : "Shortcut", text: $key)
                TextEditor(text: $expansion).font(.body).frame(height: 100)
                if duplicate { Text("That shortcut is already in use.").foregroundStyle(.red) }
                HStack {
                    if let editing {
                        Button("Delete", role: .destructive) { values[editing] = nil; showingEditor = false }
                    }
                    Spacer()
                    Button("Cancel") { showingEditor = false }.keyboardShortcut(.cancelAction)
                    Button("Save") {
                        if let editing { values[editing] = nil }
                        values[trigger] = expansion
                        showingEditor = false
                    }.keyboardShortcut(.defaultAction).disabled(!valid)
                }
            }.padding(24).frame(width: 450)
        }
    }

    private var trigger: String {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return slash && !trimmed.hasPrefix("/") ? "/" + trimmed : trimmed
    }
    private var duplicate: Bool {
        values.keys.contains { $0 != editing && $0.caseInsensitiveCompare(trigger) == .orderedSame }
    }
    private var valid: Bool {
        guard !trigger.isEmpty, !trigger.contains(where: \.isWhitespace), !duplicate,
              !expansion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return !slash || ((2...24).contains(trigger.count) && !trigger.dropFirst().contains("/"))
    }
}
