import Foundation
import SwiftUI

public enum AIProviderType: String, CaseIterable, Identifiable, Codable, Sendable {
    case localEmbedded = "On-Device Engine (Local Metal)"
    case ollama = "Ollama (Local)"
    case mock = "Built-in Instant Predictor"
    case tailscale = "Ollama over Tailscale"

    public var id: String { rawValue }

    var title: String {
        switch self {
        case .localEmbedded: "On this Mac"
        case .mock: "Built-in predictor"
        case .ollama: "Ollama on this Mac"
        case .tailscale: "Tailscale"
        }
    }

    public var defaultModel: String {
        switch self {
        case .localEmbedded: return "default"
        case .ollama: return "qwen2.5:1.5b"
        case .mock: return "offline-predictive"
        case .tailscale: return ""
        }
    }

}

public enum CompletionLengthPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case short = "Short (~ 1–2 words)"
    case medium = "Medium (~ 2–4 words)"
    case long = "Long (~ 4–7 words)"
    case veryLong = "Very Long (~ 7–10 words)"
    case ultraLong = "Ultra Long (~ 10–15 words)"

    public var id: String { rawValue }

    var lengthLabel: String {
        switch self {
        case .short: "1–2 words"
        case .medium: "2–4 words"
        case .long: "4–7 words"
        case .veryLong: "7–10 words"
        case .ultraLong: "10–15 words"
        }
    }

    public var maxTokens: Int {
        switch self {
        case .short: return 8
        case .medium: return 16
        case .long: return 28
        case .veryLong: return 40
        case .ultraLong: return 60
        }
    }

    public var maxWords: Int {
        switch self {
        case .short: return 2
        case .medium: return 4
        case .long: return 7
        case .veryLong: return 10
        case .ultraLong: return 15
        }
    }
}

public enum GhostColorPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case systemGray = "System Gray (Classic)"
    case electricIndigo = "Electric Indigo"
    case cyanGlow = "Cyan Glow"
    case emerald = "Emerald Green"
    case amberGold = "Amber Gold"

    public var id: String { rawValue }

    public var swiftUIColor: Color {
        switch self {
        case .systemGray: return .secondary
        case .electricIndigo: return .indigo
        case .cyanGlow: return .cyan
        case .emerald: return .mint
        case .amberGold: return .orange
        }
    }
}

public enum EscapeKeyBehavior: String, CaseIterable, Identifiable, Codable, Sendable {
    case dismissThenPassToApp = "Dismiss suggestion (second press goes to app)"
    case pauseBriefly = "Pause completions for 15 seconds"
    case offUntilAppSwitch = "Turn completions off until I switch apps"
    case passToApp = "Do nothing (always send Escape to the app)"

    public var id: String { rawValue }
}

public enum TonePreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case natural = "Natural & Balanced"
    case professional = "Professional & Formal"
    case casual = "Casual & Friendly"
    case concise = "Concise & Direct"
    case technical = "Technical & Code-Aware"
    case bulletPoints = "Bullet Points / Structured"
    case executive = "Executive & Persuasive"
    case custom = "Custom Instructions"

    public var id: String { rawValue }

    public var promptInstruction: String {
        switch self {
        case .natural:
            return ""
        case .professional:
            return "Use clear, professional, respectful, and well-structured business language."
        case .casual:
            return "Keep it relaxed, friendly, and conversational with natural phrasing."
        case .concise:
            return "Keep it brief."
        case .technical:
            return "Use precise technical terminology, exact syntax, and standard engineering terminology."
        case .bulletPoints:
            return "Structure completions in neat, organized points or crisp phrases."
        case .executive:
            return "Write with high-impact, action-oriented executive clarity and strategic focus."
        case .custom:
            return ""
        }
    }
}

public struct AppRule: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID = UUID()
    public var bundleIdentifier: String
    public var appName: String
    public var isExcluded: Bool
    public var customTone: TonePreset?
    public var customInstructions: String
    public var disableTabKey: Bool
    public var disableAutocorrect: Bool
    public var stopRecordingWriting: Bool
    public var disableMidLineCompletions: Bool
    // Optional for rules saved before Tailscale support.
    public var localOnly: Bool?

    public init(
        bundleIdentifier: String,
        appName: String,
        isExcluded: Bool = true,
        customTone: TonePreset? = nil,
        customInstructions: String = "",
        disableTabKey: Bool = false,
        disableAutocorrect: Bool = false,
        stopRecordingWriting: Bool = false,
        disableMidLineCompletions: Bool = false
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
        self.isExcluded = isExcluded
        self.customTone = customTone
        self.customInstructions = customInstructions
        self.disableTabKey = disableTabKey
        self.disableAutocorrect = disableAutocorrect
        self.stopRecordingWriting = stopRecordingWriting
        self.disableMidLineCompletions = disableMidLineCompletions
    }
}

public final class AppSettings: ObservableObject, @unchecked Sendable {
    public static let shared = AppSettings()
    static let defaultStyle = "Match the tone, wording and capitalisation of what I type."
    private static let previousDefaultStyle = "Write in a friendly, professional and empathetic voice. Keep your sentences short, concise and readable."

    // General & Completion Settings (Cotypist GeneralSettingsPane)
    @Published public var isEnabled: Bool { didSet { save() } }
    @Published public var playgroundOnly: Bool { didSet { save() } }
    @Published public var launchAtLogin: Bool { didSet { save() } }
    @Published public var showWordCountInMenuBar: Bool { didSet { save() } }
    @Published public var completionLength: CompletionLengthPreset { didSet { save() } }
    @Published public var enableMidLineCompletions: Bool { didSet { save() } }
    @Published public var hideCompletionsOnSuspectedTypo: Bool { didSet { save() } }
    @Published public var showSuggestedTypoFixes: Bool { didSet { save() } }
    @Published public var requestCompletionShortcutEnabled: Bool { didSet { save() } }
    @Published public var recordUsageStatistics: Bool { didSet { save() } }
    @Published public var paragraphSpellingShortcutEnabled: Bool { didSet { save() } }
    @Published public var debounceMs: Int { didSet { save() } }
    @Published public var minTriggerCharacters: Int { didSet { save() } }
    @Published public var playSoundOnAccept: Bool { didSet { save() } }
    @Published public var showShortcutBadges: Bool { didSet { save() } }
    @Published public var ghostTextOpacity: Double { didSet { save() } }
    @Published public var ghostTextColorPreset: GhostColorPreset { didSet { save() } }
    @Published public var ghostFontSizeOffset: Double { didSet { save() } }
    @Published public var autoSpaceAfterAccept: Bool { didSet { save() } }

    // Model, AI Provider & Granular Sampling / Hardware Controls
    @Published public var activeProvider: AIProviderType { didSet { save() } }
    @Published public var tailscalePeerID: String { didSet { save() } }
    @Published public var tailscalePeerName: String { didSet { save() } }
    @Published public var modelName: String { didSet { save() } }
    @Published public var maxTokens: Int { didSet { save() } }
    @Published public var temperature: Double { didSet { save() } }
    @Published public var topP: Double { didSet { save() } }
    @Published public var topK: Int { didSet { save() } }
    @Published public var repeatPenalty: Double { didSet { save() } }
    @Published public var contextWindowSize: Int { didSet { save() } }
    @Published public var gpuLayers: Int { didSet { save() } }
    @Published public var cpuThreads: Int { didSet { save() } }
    @Published public var kvCacheQuantization: String { didSet { save() } }
    @Published public var selectedLoRAAdapterPath: String { didSet { save() } }

    // Personalization & Constant Learning (Cotypist PersonalizationSettingsPane)
    @Published public var personaDescription: String { didSet { save() } }
    @Published public var selectedTone: TonePreset { didSet { save() } }
    @Published public var customToneInstructions: String { didSet { save() } }
    @Published public var personalizationStrength: PersonalizationStrength { didSet { save() } }
    @Published public var recordWritingForPersonalization: Bool { didSet { save() } }
    @Published public var recordUnacceptedWriting: Bool { didSet { save() } }
    @Published public var personalDictionary: [String: String] { didSet { save() } }
    @Published public var learnSpellingPreferences: Bool { didSet { save() } }
    @Published public private(set) var spellingFeedback: [String: SpellingFeedback] {
        didSet {
            if let data = try? JSONEncoder().encode(spellingFeedback) {
                defaults.set(data, forKey: "ft_spellingFeedback")
            }
        }
    }
    @Published public private(set) var rememberedSpellings: Set<String> { didSet { save() } }

    // Slash Commands & Dynamic Snippets (Power-User Extra)
    @Published public var enableSlashCommands: Bool { didSet { save() } }
    @Published public var slashCommands: [String: String] { didSet { save() } }

    // Deep Local Context Awareness (100% On-Device)
    @Published public var useClipboardContext: Bool { didSet { save() } }
    @Published public var useWindowEnvironmentContext: Bool { didSet { save() } }
    @Published public var readSurroundingWindowText: Bool { didSet { save() } }
    @Published public var trackCrossAppContext: Bool { didSet { save() } }
    @Published public var trackMultiClipboardHistory: Bool { didSet { save() } }
    @Published public var includeSystemAndUserMetadata: Bool { didSet { save() } }
    @Published public var sanitizeSecretsLocally: Bool { didSet { save() } }

    // Emoji Settings (Cotypist EmojiSettingsPane)
    @Published public var enableEmojiSuggestions: Bool { didSet { save() } }
    @Published public var suggestEmojiFromEmoticons: Bool { didSet { save() } }
    @Published public var preferredEmojiSkinTone: EmojiSkinTone { didSet { save() } }
    @Published public var includeNeutralEmojiVariant: Bool { didSet { save() } }
    @Published public var preferredEmojiGender: EmojiGenderPreference { didSet { save() } }

    // Cotypist Labs Settings (Word Alternatives & Contextual Thesaurus)
    @Published public var enableWordAlternatives: Bool { didSet { save() } }
    @Published public var enableContextualSynonyms: Bool { didSet { save() } }

    // Battery & Performance Settings (Cotypist BatterySettingsPane)
    @Published public var batteryOnlyOnDemand: Bool { didSet { save() } }
    @Published public var batteryShorterCompletions: Bool { didSet { save() } }
    @Published public var batteryUseSmallerModel: Bool { didSet { save() } }
    @Published public var idleEngineSleepMinutes: Int { didSet { save() } }

    // Shortcuts & Behavior (Cotypist ShortcutsSettingsPane)
    @Published public var acceptAllKey: String { didSet { save() } }
    @Published public var acceptWordKey: String { didSet { save() } }
    @Published public var dismissKey: String { didSet { save() } }
    @Published public var escapeBehavior: EscapeKeyBehavior { didSet { save() } }
    @Published public var includeTrailingSpaceOnWordAccept: Bool { didSet { save() } }
    @Published public var includeTrailingPunctuationOnWordAccept: Bool { didSet { save() } }

    // App Rules
    @Published public var appRules: [AppRule] { didSet { save() } }

    // Runtime Temporary Pause State
    @Published public var pausedUntilDate: Date?
    @Published public var pausedAppBundleId: String?

    private let defaults: UserDefaults

    init(defaults: UserDefaults = AppStorage.defaults) {
        self.defaults = defaults

        self.isEnabled = defaults.object(forKey: "ft_isEnabled") as? Bool ?? true
        self.playgroundOnly = defaults.bool(forKey: "ft_setupPlaygroundOnly")
        self.launchAtLogin = defaults.object(forKey: "ft_launchAtLogin") as? Bool ?? false
        self.showWordCountInMenuBar = defaults.object(forKey: "ft_showWordCountInMenuBar") as? Bool ?? true

        let lenRaw = defaults.string(forKey: "ft_completionLength") ?? CompletionLengthPreset.medium.rawValue
        self.completionLength = CompletionLengthPreset(rawValue: lenRaw) ?? .medium
        self.enableMidLineCompletions = defaults.object(forKey: "ft_enableMidLineCompletions") as? Bool ?? true
        self.hideCompletionsOnSuspectedTypo = defaults.object(forKey: "ft_hideOnTypo") as? Bool ?? true
        self.showSuggestedTypoFixes = defaults.object(forKey: "ft_showTypoFixes") as? Bool ?? true
        self.requestCompletionShortcutEnabled = defaults.object(forKey: "ft_requestCompletionShortcutEnabled") as? Bool ?? true
        self.recordUsageStatistics = defaults.object(forKey: "ft_recordUsageStatistics") as? Bool ?? true
        self.paragraphSpellingShortcutEnabled = defaults.object(forKey: "ft_paragraphSpellingShortcutEnabled") as? Bool ?? true

        self.debounceMs = defaults.object(forKey: "ft_debounceMs") as? Int ?? 80
        self.minTriggerCharacters = defaults.object(forKey: "ft_minTriggerCharacters") as? Int ?? 2
        self.playSoundOnAccept = defaults.object(forKey: "ft_playSoundOnAccept") as? Bool ?? false
        self.showShortcutBadges = defaults.object(forKey: "ft_showInlineBadges_v2") as? Bool ?? false
        self.ghostTextOpacity = defaults.object(forKey: "ft_ghostTextOpacity") as? Double ?? 0.65
        let colorRaw = defaults.string(forKey: "ft_ghostColorPreset") ?? GhostColorPreset.systemGray.rawValue
        self.ghostTextColorPreset = GhostColorPreset(rawValue: colorRaw) ?? .systemGray
        self.ghostFontSizeOffset = defaults.object(forKey: "ft_ghostFontSizeOffset") as? Double ?? 0.0
        self.autoSpaceAfterAccept = defaults.object(forKey: "ft_autoSpaceAfterAccept") as? Bool ?? true

        let providerRaw = defaults.string(forKey: "ft_activeProvider") ?? AIProviderType.localEmbedded.rawValue
        let provider = AIProviderType(rawValue: providerRaw) ?? .localEmbedded
        let peerID = defaults.string(forKey: "ft_tailscalePeerID") ?? ""
        let peerName = defaults.string(forKey: "ft_tailscalePeerName") ?? ""
        let model = defaults.string(forKey: "ft_modelName") ?? provider.defaultModel
        let completeSelection = !peerID.isEmpty && !peerName.isEmpty && !model.isEmpty
        self.activeProvider = provider == .tailscale && !completeSelection ? .localEmbedded : provider
        self.tailscalePeerID = provider == .tailscale && completeSelection ? peerID : ""
        self.tailscalePeerName = provider == .tailscale && completeSelection ? peerName : ""
        self.modelName = model
        self.maxTokens = defaults.object(forKey: "ft_maxTokens") as? Int ?? 24
        self.temperature = defaults.object(forKey: "ft_temperature") as? Double ?? 0.1
        self.topP = defaults.object(forKey: "ft_topP") as? Double ?? 0.90
        self.topK = defaults.object(forKey: "ft_topK") as? Int ?? 40
        self.repeatPenalty = defaults.object(forKey: "ft_repeatPenalty") as? Double ?? 1.10
        self.contextWindowSize = defaults.object(forKey: "ft_contextWindowSize") as? Int ?? 4096
        self.gpuLayers = defaults.object(forKey: "ft_gpuLayers") as? Int ?? 99
        self.cpuThreads = defaults.object(forKey: "ft_cpuThreads") as? Int ?? 2
        self.kvCacheQuantization = defaults.string(forKey: "ft_kvCacheQuant") ?? "q8_0"
        self.selectedLoRAAdapterPath = defaults.string(forKey: "ft_selectedLoRA") ?? ""

        let savedStyle = defaults.string(forKey: "ft_personaDescription") ?? Self.defaultStyle
        self.personaDescription = savedStyle == Self.previousDefaultStyle ? Self.defaultStyle : savedStyle
        let toneRaw = defaults.string(forKey: "ft_selectedTone") ?? TonePreset.natural.rawValue
        self.selectedTone = TonePreset(rawValue: toneRaw) ?? .natural
        self.customToneInstructions = defaults.string(forKey: "ft_customToneInstructions") ?? ""

        let strengthRaw = defaults.string(forKey: "ft_personalizationStrength") ?? PersonalizationStrength.strong.rawValue
        self.personalizationStrength = PersonalizationStrength(rawValue: strengthRaw) ?? .strong
        // Older versions saved both defaults as true even if the user never opted in.
        self.recordWritingForPersonalization = defaults.bool(forKey: "ft_recordWritingOptIn")
        self.recordUnacceptedWriting = defaults.bool(forKey: "ft_recordUnacceptedOptIn")
        self.learnSpellingPreferences = defaults.object(forKey: "ft_learnSpellingPreferences") as? Bool ?? true
        self.spellingFeedback = defaults.data(forKey: "ft_spellingFeedback")
            .flatMap { try? JSONDecoder().decode([String: SpellingFeedback].self, from: $0) } ?? [:]
        self.rememberedSpellings = Set((defaults.stringArray(forKey: "ft_rememberedSpellings") ?? [])
            .compactMap(Self.spellingKey))
        self.personalDictionary = (defaults.dictionary(forKey: "ft_personalDictionary") as? [String: String]) ?? [
            "btw": "by the way",
            "lmk": "let me know if you have any questions",
            "imo": "in my opinion",
            "fyi": "for your information",
            "tl;dr": "too long; didn't read — summary:",
            "wfh": "working from home today",
            "eod": "by the end of the day",
            "asap": "as soon as possible"
        ]

        self.enableSlashCommands = defaults.object(forKey: "ft_enableSlashCommands") as? Bool ?? true
        self.slashCommands = (defaults.dictionary(forKey: "ft_slashCommands_v2") as? [String: String]) ?? [
            "/sig": "Best regards,\n\(NSFullUserName().isEmpty ? "Alex" : NSFullUserName())",
            "/followup": "Just following up on my previous message to see if you had any thoughts or questions.",
            "/lgtm": "Looks good to me. Approved and ready to merge.",
            "/cal": "Feel free to grab any time on my calendar that works best for you.",
            "/standup": "Yesterday: Completed core implementation & tests. Today: Polishing UI & benchmarks. Blockers: None.",
            "/review": "Thanks for putting this together. I've reviewed the changes and left a few comments inline.",
            "/meeting": "Let's sync briefly on this tomorrow afternoon to align on next steps."
        ]

        self.useClipboardContext = defaults.object(forKey: "ft_useClipboardContext") as? Bool ?? false
        self.useWindowEnvironmentContext = defaults.bool(forKey: "ft_windowTitleOptIn")
        self.readSurroundingWindowText = defaults.object(forKey: "ft_readSurroundingWindowText") as? Bool ?? false
        self.trackCrossAppContext = defaults.object(forKey: "ft_trackCrossAppContext") as? Bool ?? false
        self.trackMultiClipboardHistory = defaults.object(forKey: "ft_trackMultiClipboardHistory") as? Bool ?? false
        self.includeSystemAndUserMetadata = defaults.object(forKey: "ft_includeSystemMetadata") as? Bool ?? false
        self.sanitizeSecretsLocally = defaults.object(forKey: "ft_redactSecrets") as? Bool ?? true

        self.enableEmojiSuggestions = defaults.object(forKey: "ft_enableEmoji_v3") as? Bool ?? true
        self.suggestEmojiFromEmoticons = defaults.object(forKey: "ft_emojiEmoticons_v3") as? Bool ?? false
        let skinRaw = defaults.string(forKey: "ft_emojiSkinTone") ?? EmojiSkinTone.neutral.rawValue
        self.preferredEmojiSkinTone = EmojiSkinTone(rawValue: skinRaw) ?? .neutral
        self.includeNeutralEmojiVariant = defaults.object(forKey: "ft_emojiNeutralVar") as? Bool ?? true
        let genderRaw = defaults.string(forKey: "ft_emojiGender") ?? EmojiGenderPreference.neutral.rawValue
        self.preferredEmojiGender = EmojiGenderPreference(rawValue: genderRaw) ?? .neutral

        self.enableWordAlternatives = defaults.object(forKey: "ft_enableWordAlternatives") as? Bool ?? true
        self.enableContextualSynonyms = defaults.object(forKey: "ft_enableSynonyms") as? Bool ?? true

        self.batteryOnlyOnDemand = defaults.object(forKey: "ft_batteryOnDemand") as? Bool ?? false
        self.batteryShorterCompletions = defaults.object(forKey: "ft_batteryShorter") as? Bool ?? true
        self.batteryUseSmallerModel = defaults.object(forKey: "ft_batterySmallerModel") as? Bool ?? false
        self.idleEngineSleepMinutes = defaults.object(forKey: "ft_idleSleepMins") as? Int ?? 15

        self.acceptAllKey = defaults.string(forKey: "ft_acceptAllKey") ?? "Tab"
        self.acceptWordKey = defaults.string(forKey: "ft_acceptWordKey") ?? "⌥ Tab / `"
        self.dismissKey = defaults.string(forKey: "ft_dismissKey") ?? "Esc"
        let escRaw = defaults.string(forKey: "ft_escapeBehavior") ?? EscapeKeyBehavior.dismissThenPassToApp.rawValue
        self.escapeBehavior = EscapeKeyBehavior(rawValue: escRaw) ?? .dismissThenPassToApp
        self.includeTrailingSpaceOnWordAccept = defaults.object(forKey: "ft_wordTrailingSpace") as? Bool ?? true
        self.includeTrailingPunctuationOnWordAccept = defaults.object(forKey: "ft_wordTrailingPunct") as? Bool ?? true

        if let data = defaults.data(forKey: "ft_appRules_v2"),
           let rules = try? JSONDecoder().decode([AppRule].self, from: data) {
            self.appRules = rules
        } else {
            self.appRules = [
                AppRule(bundleIdentifier: "com.agilebits.onepassword", appName: "1Password", isExcluded: true, stopRecordingWriting: true),
                AppRule(bundleIdentifier: "com.1password.1password", appName: "1Password 8", isExcluded: true, stopRecordingWriting: true),
                AppRule(bundleIdentifier: "com.apple.keychainaccess", appName: "Keychain Access", isExcluded: true, stopRecordingWriting: true),
                AppRule(bundleIdentifier: "com.apple.Passwords", appName: "Apple Passwords", isExcluded: true, stopRecordingWriting: true),
                AppRule(bundleIdentifier: "com.bitwarden.desktop", appName: "Bitwarden", isExcluded: true, stopRecordingWriting: true),
                AppRule(bundleIdentifier: "com.tinyspeck.slackmacgap", appName: "Slack", isExcluded: false, customTone: .casual, customInstructions: "Keep messages concise, friendly, and conversational."),
                AppRule(bundleIdentifier: "com.apple.mail", appName: "Apple Mail", isExcluded: false, customTone: .professional, customInstructions: "Write clear, polite, well-structured email responses."),
                AppRule(bundleIdentifier: "com.apple.Notes", appName: "Apple Notes", isExcluded: false, customTone: .natural, customInstructions: "Use clean, structured sentences and action items.")
            ]
        }
    }

    public func save() {
        defaults.set(isEnabled, forKey: "ft_isEnabled")
        defaults.set(playgroundOnly, forKey: "ft_setupPlaygroundOnly")
        defaults.set(launchAtLogin, forKey: "ft_launchAtLogin")
        defaults.set(showWordCountInMenuBar, forKey: "ft_showWordCountInMenuBar")
        defaults.set(completionLength.rawValue, forKey: "ft_completionLength")
        defaults.set(enableMidLineCompletions, forKey: "ft_enableMidLineCompletions")
        defaults.set(hideCompletionsOnSuspectedTypo, forKey: "ft_hideOnTypo")
        defaults.set(showSuggestedTypoFixes, forKey: "ft_showTypoFixes")
        defaults.set(requestCompletionShortcutEnabled, forKey: "ft_requestCompletionShortcutEnabled")
        defaults.set(recordUsageStatistics, forKey: "ft_recordUsageStatistics")
        defaults.set(paragraphSpellingShortcutEnabled, forKey: "ft_paragraphSpellingShortcutEnabled")
        defaults.removeObject(forKey: "ft_correctSentenceOnEnter")

        defaults.set(debounceMs, forKey: "ft_debounceMs")
        defaults.set(minTriggerCharacters, forKey: "ft_minTriggerCharacters")
        defaults.set(playSoundOnAccept, forKey: "ft_playSoundOnAccept")
        defaults.set(showShortcutBadges, forKey: "ft_showInlineBadges_v2")
        defaults.set(ghostTextOpacity, forKey: "ft_ghostTextOpacity")
        defaults.set(ghostTextColorPreset.rawValue, forKey: "ft_ghostColorPreset")
        defaults.set(ghostFontSizeOffset, forKey: "ft_ghostFontSizeOffset")
        defaults.set(autoSpaceAfterAccept, forKey: "ft_autoSpaceAfterAccept")

        defaults.set(activeProvider.rawValue, forKey: "ft_activeProvider")
        defaults.set(tailscalePeerID, forKey: "ft_tailscalePeerID")
        defaults.set(tailscalePeerName, forKey: "ft_tailscalePeerName")
        defaults.set(modelName, forKey: "ft_modelName")
        defaults.set(maxTokens, forKey: "ft_maxTokens")
        defaults.set(temperature, forKey: "ft_temperature")
        defaults.set(topP, forKey: "ft_topP")
        defaults.set(topK, forKey: "ft_topK")
        defaults.set(repeatPenalty, forKey: "ft_repeatPenalty")
        defaults.set(contextWindowSize, forKey: "ft_contextWindowSize")
        defaults.set(gpuLayers, forKey: "ft_gpuLayers")
        defaults.set(cpuThreads, forKey: "ft_cpuThreads")
        defaults.set(kvCacheQuantization, forKey: "ft_kvCacheQuant")
        defaults.set(selectedLoRAAdapterPath, forKey: "ft_selectedLoRA")

        defaults.set(personaDescription, forKey: "ft_personaDescription")
        defaults.set(selectedTone.rawValue, forKey: "ft_selectedTone")
        defaults.set(customToneInstructions, forKey: "ft_customToneInstructions")
        defaults.set(personalizationStrength.rawValue, forKey: "ft_personalizationStrength")
        defaults.set(recordWritingForPersonalization, forKey: "ft_recordWritingOptIn")
        defaults.set(recordUnacceptedWriting, forKey: "ft_recordUnacceptedOptIn")
        defaults.set(personalDictionary, forKey: "ft_personalDictionary")
        defaults.set(learnSpellingPreferences, forKey: "ft_learnSpellingPreferences")
        defaults.set(rememberedSpellings.sorted(), forKey: "ft_rememberedSpellings")

        defaults.set(enableSlashCommands, forKey: "ft_enableSlashCommands")
        defaults.set(slashCommands, forKey: "ft_slashCommands_v2")

        defaults.set(useClipboardContext, forKey: "ft_useClipboardContext")
        defaults.set(useWindowEnvironmentContext, forKey: "ft_windowTitleOptIn")
        defaults.set(readSurroundingWindowText, forKey: "ft_readSurroundingWindowText")
        defaults.set(trackCrossAppContext, forKey: "ft_trackCrossAppContext")
        defaults.set(trackMultiClipboardHistory, forKey: "ft_trackMultiClipboardHistory")
        defaults.set(includeSystemAndUserMetadata, forKey: "ft_includeSystemMetadata")
        defaults.set(sanitizeSecretsLocally, forKey: "ft_redactSecrets")

        defaults.set(enableEmojiSuggestions, forKey: "ft_enableEmoji_v3")
        defaults.set(suggestEmojiFromEmoticons, forKey: "ft_emojiEmoticons_v3")
        defaults.set(preferredEmojiSkinTone.rawValue, forKey: "ft_emojiSkinTone")
        defaults.set(includeNeutralEmojiVariant, forKey: "ft_emojiNeutralVar")
        defaults.set(preferredEmojiGender.rawValue, forKey: "ft_emojiGender")

        defaults.set(enableWordAlternatives, forKey: "ft_enableWordAlternatives")
        defaults.set(enableContextualSynonyms, forKey: "ft_enableSynonyms")

        defaults.set(batteryOnlyOnDemand, forKey: "ft_batteryOnDemand")
        defaults.set(batteryShorterCompletions, forKey: "ft_batteryShorter")
        defaults.set(batteryUseSmallerModel, forKey: "ft_batterySmallerModel")
        defaults.set(idleEngineSleepMinutes, forKey: "ft_idleSleepMins")

        defaults.set(acceptAllKey, forKey: "ft_acceptAllKey")
        defaults.set(acceptWordKey, forKey: "ft_acceptWordKey")
        defaults.set(dismissKey, forKey: "ft_dismissKey")
        defaults.set(escapeBehavior.rawValue, forKey: "ft_escapeBehavior")
        defaults.set(includeTrailingSpaceOnWordAccept, forKey: "ft_wordTrailingSpace")
        defaults.set(includeTrailingPunctuationOnWordAccept, forKey: "ft_wordTrailingPunct")

        if let encoded = try? JSONEncoder().encode(appRules) {
            defaults.set(encoded, forKey: "ft_appRules_v2")
        }
    }

    /// Explicit spelling preferences are separate from recorded writing and never
    /// change the system dictionary. Only complete words can be remembered.
    static func spellingKey(_ word: String) -> String? {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (2...48).contains(trimmed.count), trimmed.allSatisfy(\.isLetter) else { return nil }
        return trimmed.precomposedStringWithCanonicalMapping.lowercased()
    }

    @discardableResult
    func rememberSpelling(_ word: String) -> Bool {
        guard let key = Self.spellingKey(word), !rememberedSpellings.contains(key) else { return false }
        rememberedSpellings.insert(key)
        return true
    }

    func forgetSpelling(_ word: String) {
        guard let key = Self.spellingKey(word) else { return }
        rememberedSpellings.remove(key)
    }

    var activeSpellingFeedback: [String: SpellingFeedback] {
        learnSpellingPreferences ? spellingFeedback : [:]
    }

    func recordSpellingFeedback(_ corrections: [(String, String)], accepted: Bool, at date: Date = Date()) {
        guard learnSpellingPreferences else { return }
        var updated = spellingFeedback.filter { abs($0.value.weight(at: date)) >= 0.05 }
        for (word, correction) in corrections {
            guard let (original, replacement) = SpellingFeedback.words(word, correction: correction),
                  let key = SpellingFeedback.key(original, correction: replacement) else { continue }
            let previous = updated[key]?.weight(at: date) ?? 0
            let weight = min(3, max(-2, previous + (accepted ? -1.5 : 1)))
            updated[key] = SpellingFeedback(word: original, correction: replacement, weight: weight, updatedAt: date)
        }
        // Retain a bounded vocabulary, not a history of what was typed.
        if updated.count > 512 {
            updated = Dictionary(uniqueKeysWithValues: updated.sorted { $0.value.updatedAt > $1.value.updatedAt }
                .prefix(512).map { ($0.key, $0.value) })
        }
        spellingFeedback = updated
    }

    func resetSpellingLearning() {
        spellingFeedback = [:]
    }

    public func rule(for bundleIdentifier: String?) -> AppRule? {
        guard let bundleIdentifier = bundleIdentifier, !bundleIdentifier.isEmpty else { return nil }
        return appRules.first { $0.bundleIdentifier.lowercased() == bundleIdentifier.lowercased() }
    }

    public func mergeImportedAppRule(_ rule: AppRule) {
        if let idx = appRules.firstIndex(where: { $0.bundleIdentifier.lowercased() == rule.bundleIdentifier.lowercased() }) {
            var merged = rule
            // An import must never weaken an existing privacy choice.
            let existing = appRules[idx]
            merged.isExcluded = existing.isExcluded || rule.isExcluded
            merged.stopRecordingWriting = existing.stopRecordingWriting || rule.stopRecordingWriting
            if existing.localOnly == true { merged.localOnly = true }
            appRules[idx] = merged
        } else {
            appRules.append(rule)
        }
        save()
    }

    public func isAppExcluded(bundleIdentifier: String?) -> Bool {
        if playgroundOnly && bundleIdentifier != "com.freetypist.playground" { return true }
        if let until = pausedUntilDate, Date() < until {
            return true
        }
        if let pausedApp = pausedAppBundleId, let bid = bundleIdentifier, pausedApp == bid {
            return true
        }
        return rule(for: bundleIdentifier)?.isExcluded ?? false
    }

    public func isAppRecordingExcluded(bundleIdentifier: String?) -> Bool {
        guard let r = rule(for: bundleIdentifier) else { return false }
        return r.isExcluded || r.stopRecordingWriting
    }

    func provider(for bundleIdentifier: String?) -> AIProviderType {
        if activeProvider == .tailscale {
            guard let bundleIdentifier, !bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  rule(for: bundleIdentifier)?.localOnly != true else { return .mock }
        }
        return activeProvider
    }

    func canUseWritingHistory(in bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else { return false }
        return activeProvider != .tailscale && bundleIdentifier != "com.freetypist.playground"
            && !isAppRecordingExcluded(bundleIdentifier: bundleIdentifier)
    }

    public func effectiveTone(for bundleIdentifier: String?) -> TonePreset {
        if let r = rule(for: bundleIdentifier), let tone = r.customTone {
            return tone
        }
        return selectedTone
    }

    public func effectiveCustomInstructions(for bundleIdentifier: String?) -> String {
        var parts: [String] = []
        if !personaDescription.isEmpty && personaDescription != Self.defaultStyle {
            parts.append(personaDescription)
        }
        if let r = rule(for: bundleIdentifier), !r.customInstructions.isEmpty {
            parts.append("App-specific instructions (\(r.appName)): \(r.customInstructions)")
        }
        return parts.joined(separator: " ")
    }

    public func exportProfileJSON() -> String {
        let payload: [String: Any] = [
            "personaDescription": personaDescription,
            "selectedTone": selectedTone.rawValue,
            "personalizationStrength": personalizationStrength.rawValue,
            "personalDictionary": personalDictionary,
            "learnSpellingPreferences": learnSpellingPreferences,
            "rememberedSpellings": rememberedSpellings.sorted(),
            "slashCommands": slashCommands
        ]
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]),
           let str = String(data: data, encoding: .utf8) {
            return str
        }
        return "{}"
    }
}
