import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct WritingSettings: View {
    @ObservedObject private var settings = AppSettings.shared
    @State private var word = ""
    @State private var reset = false

    var body: some View {
        Form {
            Section("Local suggestions") {
                Picker("Tone", selection: $settings.selectedTone) {
                    ForEach(TonePreset.allCases) { tone in Text(tone.rawValue).tag(tone) }
                }
                TextField("Writing instructions", text: $settings.personaDescription, axis: .vertical)
                    .lineLimit(2...8)
                Button("Restore Default Instructions") { settings.personaDescription = AppSettings.defaultStyle }
                    .disabled(settings.personaDescription == AppSettings.defaultStyle)
                if settings.selectedTone == .custom || !settings.customToneInstructions.isEmpty {
                    TextField("Custom tone", text: $settings.customToneInstructions, axis: .vertical).lineLimit(2...6)
                }
                Picker("Personalisation from history", selection: $settings.personalizationStrength) {
                    ForEach(PersonalizationStrength.allCases) { level in Text(level.rawValue).tag(level) }
                }
            }
            Section("Spelling") {
                Toggle("Learn from accepted and dismissed corrections", isOn: $settings.learnSpellingPreferences)
                if !settings.spellingFeedback.isEmpty {
                    LabeledContent("\(settings.spellingFeedback.count) spelling choices") {
                        Button("Reset Learning…") { reset = true }
                    }.confirmationDialog("Forget spelling choices?", isPresented: $reset, titleVisibility: .visible) {
                        Button("Reset Learning", role: .destructive) { settings.resetSpellingLearning() }
                    }
                }
            }
            Section("Words to always keep") {
                HStack {
                    TextField("Word", text: $word).onSubmit(addWord)
                    Button("Add", action: addWord).disabled(!canAdd)
                }
                if !word.isEmpty && AppSettings.spellingKey(word) == nil {
                    Text("Use 2–48 letters.").foregroundStyle(.secondary)
                }
                ForEach(settings.rememberedSpellings.sorted(), id: \.self) { spelling in
                    LabeledContent(spelling) {
                        Button("Remove") { settings.forgetSpelling(spelling) }
                    }
                }
            }
        }.formStyle(.grouped)
    }

    private var canAdd: Bool {
        guard let key = AppSettings.spellingKey(word) else { return false }
        return !settings.rememberedSpellings.contains(key)
    }

    private func addWord() {
        if settings.rememberSpelling(word) { word = "" }
    }
}

struct AppRulesView: View {
    @ObservedObject private var settings = AppSettings.shared
    @State private var expanded: UUID?
    @State private var remove: AppRule?
    @State private var manual = false
    @State private var name = ""
    @State private var identifier = ""
    @State private var invalidApp = false

    var body: some View {
        Form {
            Section {
                HStack {
                    Button("Choose App…", action: chooseApp)
                    Button("Add by Bundle ID…") { manual = true }
                }
                if invalidApp { Text("Choose an app with a bundle identifier.").foregroundStyle(.red) }
            }
            Section {
                ForEach($settings.appRules) { $rule in
                    DisclosureGroup(isExpanded: Binding(
                        get: { expanded == rule.id },
                        set: { expanded = $0 ? rule.id : nil }
                    )) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(rule.bundleIdentifier).font(.caption.monospaced()).foregroundStyle(.secondary)
                                .textSelection(.enabled)
                            Toggle("Exclude app", isOn: $rule.isExcluded)
                            if !rule.isExcluded {
                                Toggle("Keep suggestions on this Mac", isOn: Binding(
                                    get: { rule.localOnly == true }, set: { rule.localOnly = $0 }))
                                Toggle("Don’t record writing or spelling choices", isOn: $rule.stopRecordingWriting)
                                Toggle("Disable spelling fixes", isOn: $rule.disableAutocorrect)
                                Toggle("Disable mid-line predictions", isOn: $rule.disableMidLineCompletions)
                                Toggle("Leave Tab to the app", isOn: $rule.disableTabKey)
                                Picker("Tone", selection: $rule.customTone) {
                                    Text("Use default").tag(nil as TonePreset?)
                                    ForEach(TonePreset.allCases) { tone in Text(tone.rawValue).tag(Optional(tone)) }
                                }
                                TextField("Writing instructions", text: $rule.customInstructions, axis: .vertical)
                                    .lineLimit(1...5)
                            }
                            Button("Remove Rule…", role: .destructive) { remove = rule }
                        }.padding(.vertical, 8)
                    } label: {
                        HStack {
                            AppIcon(bundleID: rule.bundleIdentifier)
                            Text(rule.appName)
                            Spacer()
                            Text(rule.isExcluded ? "Excluded" : (rule.localOnly == true ? "This Mac" : rule.customTone?.rawValue ?? "Custom"))
                                .foregroundStyle(.secondary)
                        }.lineLimit(1)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $manual) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Add App Rule").font(.title2.bold())
                TextField("App name", text: $name)
                TextField("Bundle ID", text: $identifier)
                HStack {
                    Spacer()
                    Button("Cancel") { manual = false }.keyboardShortcut(.cancelAction)
                    Button("Add") {
                        add(name: name.trimmingCharacters(in: .whitespacesAndNewlines), id: identifier)
                        name = ""
                        identifier = ""
                        manual = false
                    }.keyboardShortcut(.defaultAction)
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                  identifier.isEmpty || identifier.contains(where: \.isWhitespace))
                }
            }.frame(width: 360).padding(24)
        }
        .confirmationDialog("Remove the rule for \(remove?.appName ?? "this app")?",
                            isPresented: Binding(get: { remove != nil }, set: { if !$0 { remove = nil } }),
                            titleVisibility: .visible, presenting: remove) { rule in
            Button("Remove Rule", role: .destructive) {
                expanded = nil
                settings.appRules.removeAll { $0.id == rule.id }
            }
        } message: { _ in Text("The default suggestions and privacy settings will apply.") }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Add"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier else { invalidApp = true; return }
        let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? url.deletingPathExtension().lastPathComponent
        add(name: name, id: id)
    }

    private func add(name: String, id: String) {
        invalidApp = false
        if let existing = settings.rule(for: id) { expanded = existing.id; return }
        let rule = AppRule(bundleIdentifier: id, appName: name)
        settings.appRules.insert(rule, at: 0)
        expanded = rule.id
    }
}

private struct AppIcon: View {
    let bundleID: String
    @State private var icon: NSImage?
    var body: some View {
        Group {
            if let icon { Image(nsImage: icon).resizable() }
            else { Image(systemName: "app.dashed").foregroundStyle(.secondary) }
        }
        .frame(width: 24, height: 24)
        .task(id: bundleID) {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                icon = NSWorkspace.shared.icon(forFile: url.path)
            }
        }
    }
}
