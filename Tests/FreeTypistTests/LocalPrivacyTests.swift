import XCTest
@testable import FreeTypist

final class LocalPrivacyTests: XCTestCase {
    private func fixture() throws -> (settings: AppSettings, defaults: UserDefaults, url: URL) {
        let suite = "com.freetypist.privacy.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        return (AppSettings(defaults: defaults), defaults, directory.appendingPathComponent("test.json"))
    }

    func testUpgradeRequiresConsentAndRemembersNewChoices() throws {
        let (_, defaults, _) = try fixture()
        for key in ["ft_recordWriting", "ft_recordUnaccepted", "ft_useWindowContext"] {
            defaults.set(true, forKey: key)
        }
        defaults.set(false, forKey: "ft_sanitizeSecretsLocally")
        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.activeProvider, .localEmbedded)
        XCTAssertFalse(settings.recordWritingForPersonalization)
        XCTAssertFalse(settings.recordUnacceptedWriting)
        XCTAssertFalse(settings.useWindowEnvironmentContext)
        XCTAssertFalse(settings.useClipboardContext)
        XCTAssertTrue(settings.sanitizeSecretsLocally)
        settings.recordWritingForPersonalization = true
        settings.recordUnacceptedWriting = true
        settings.useWindowEnvironmentContext = true
        settings.playgroundOnly = true
        let restored = AppSettings(defaults: defaults)
        XCTAssertTrue(restored.recordWritingForPersonalization)
        XCTAssertTrue(restored.recordUnacceptedWriting)
        XCTAssertTrue(restored.useWindowEnvironmentContext)
        XCTAssertTrue(restored.isAppExcluded(bundleIdentifier: nil))
        XCTAssertTrue(restored.isAppExcluded(bundleIdentifier: "test.editor"))
        XCTAssertFalse(restored.isAppExcluded(bundleIdentifier: "com.freetypist.playground"))
    }

    func testRemoteSelectionAndAppRestrictionsSurviveRelaunchAndImport() throws {
        let (settings, defaults, _) = try fixture()
        settings.activeProvider = .tailscale
        settings.tailscalePeerID = "device"
        settings.modelName = "writer"
        XCTAssertEqual(AppSettings(defaults: defaults).activeProvider, .localEmbedded)
        settings.tailscalePeerName = "Desktop"
        var rule = AppRule(bundleIdentifier: "test.editor", appName: "Editor", isExcluded: false,
                           stopRecordingWriting: true)
        rule.localOnly = true
        settings.appRules = [rule, AppRule(bundleIdentifier: "test.private", appName: "Private")]
        settings.mergeImportedAppRule(AppRule(bundleIdentifier: "TEST.EDITOR", appName: "Editor", isExcluded: false))
        settings.mergeImportedAppRule(AppRule(bundleIdentifier: "test.private", appName: "Private", isExcluded: false))
        let restored = AppSettings(defaults: defaults)
        XCTAssertEqual(restored.provider(for: "test.mail"), .tailscale)
        XCTAssertEqual(restored.tailscalePeerID, "device")
        XCTAssertEqual(restored.provider(for: "test.editor"), .mock)
        XCTAssertEqual(restored.provider(for: nil), .mock)
        XCTAssertEqual(restored.provider(for: ""), .mock)
        XCTAssertTrue(restored.isAppExcluded(bundleIdentifier: "test.private"))
        XCTAssertTrue(restored.isAppRecordingExcluded(bundleIdentifier: "test.editor"))
        XCTAssertFalse(restored.canUseWritingHistory(in: "test.mail"))
        restored.activeProvider = .localEmbedded
        XCTAssertFalse(restored.canUseWritingHistory(in: "test.editor"))
        XCTAssertFalse(restored.canUseWritingHistory(in: "com.freetypist.playground"))
        XCTAssertTrue(restored.canUseWritingHistory(in: "test.mail"))
    }

    func testCredentialDetectionCoversAssignmentsAndUnfinishedKeys() {
        for sample in [
            #"{"password": "first second"}"#,
            "Authorization: Bearer abcdefgh12345678",
            "Cookie: test=abc; token=123",
            "https://example.invalid/find?access_token=private",
            "github_pat_abcdefghijkl_mnop0123",
            "-----BEGIN OPENSSH PRIVATE KEY-----\nabcdefghijkl"
        ] {
            XCTAssertTrue(SecretSanitizer.containsSecrets(sample))
            let result = SecretSanitizer.sanitize(sample)
            XCTAssertTrue(result.sanitized.hasSuffix("[REDACTED]"))
            XCTAssertFalse(result.redactedTypes.isEmpty)
        }
        XCTAssertFalse(SecretSanitizer.containsSecrets("Use the basic settings to reset your password."))
    }

    func testRecordingRequiresOptInAndAnAllowedWindow() throws {
        let (settings, _, url) = try fixture()
        let history = LearningEngine(storageURL: url, settings: settings)
        func record(_ bundleId: String? = "test.app", title: String? = nil) {
            history.recordPassiveTyping(text: "The first draft is ready for review.", appName: "Test",
                                        bundleId: bundleId, windowTitle: title)
            history.recordAcceptedCompletion(precedingText: "Please review the ", acceptedText: "latest changes.",
                                             appName: "Test", bundleId: bundleId, windowTitle: title)
        }
        record()
        XCTAssertFalse(settings.recordWritingForPersonalization)
        settings.recordWritingForPersonalization = true
        settings.recordUnacceptedWriting = true
        settings.isEnabled = false
        record()
        settings.isEnabled = true
        settings.playgroundOnly = true
        record()
        settings.playgroundOnly = false
        settings.pausedUntilDate = Date().addingTimeInterval(60)
        record()
        settings.pausedUntilDate = nil
        settings.pausedAppBundleId = "test.app"
        record()
        settings.pausedAppBundleId = nil
        settings.appRules.append(AppRule(bundleIdentifier: "test.sensitive", appName: "Test",
                                         isExcluded: false, stopRecordingWriting: true))
        record("TEST.SENSITIVE")
        record("com.apple.Passwords")
        record(nil)
        record(title: "Search — Private Browsing")
        record(title: "Mail - InPrivate")
        record(title: "Incognito")
        record(title: "Private Window")
        history.flushPendingWrites()
        XCTAssertTrue(history.historyRecords.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))

        settings.recordUnacceptedWriting = false
        record(title: "Quarterly report")
        XCTAssertEqual(history.historyRecords.count, 1)
        XCTAssertNil(history.historyRecords.first?.windowTitle)
    }

    func testSecretsCannotStraddleTheCursorOrHistoryLimit() throws {
        let (settings, _, url) = try fixture()
        let history = LearningEngine(storageURL: url, settings: settings)
        settings.recordWritingForPersonalization = true
        settings.recordUnacceptedWriting = true
        settings.sanitizeSecretsLocally = false
        history.recordAcceptedCompletion(precedingText: "password", acceptedText: "=shared-secret",
                                         appName: "Test", bundleId: "test.app")
        history.recordPassiveTyping(text: "secret=" + String(repeating: "a", count: 500) + ".",
                                    appName: "Test", bundleId: "test.app")
        history.trainOnCustomCorpus("Authorization: Bearer shared-secret.known.hidden")
        let imported = WritingHistoryRecord(appBundleIdentifier: "test.app", appName: "Test",
                                            textUpToCursor: "My access_token", acceptedCompletion: "=shared-secret")
        XCTAssertEqual(history.importMigratedRecords([imported]).recordsAdded, 0)
        XCTAssertTrue(history.historyRecords.isEmpty)
        XCTAssertTrue(history.vocabularyCounts.isEmpty)
    }

    func testRuleChangesStopReusingWritingWithoutDeletingIt() throws {
        let (settings, _, url) = try fixture()
        settings.recordWritingForPersonalization = true
        let history = LearningEngine(storageURL: url, settings: settings)
        history.recordAcceptedCompletion(precedingText: "Check the current ", acceptedText: "project schedule.",
                                         appName: "Test", bundleId: "test.app")
        func samples() -> [String] {
            history.relevantWritingSamples(for: "project schedule", appBundleId: "other.app", domain: nil, strength: .strong)
        }
        XCTAssertEqual(samples().count, 1)
        XCTAssertEqual(history.predictFromLearnedHistory(precedingText: "proje", strength: .strong), "ct")
        settings.appRules.append(AppRule(bundleIdentifier: "TEST.APP", appName: "Test"))
        XCTAssertTrue(samples().isEmpty)
        XCTAssertNil(history.predictFromLearnedHistory(precedingText: "Check the current ", strength: .strong))
        XCTAssertEqual(history.historyRecords.count, 1)
        settings.appRules.removeLast()
        XCTAssertEqual(samples().count, 1)
        settings.personalizationStrength = .off
        XCTAssertTrue(samples().isEmpty)
        XCTAssertNil(history.predictFromLearnedHistory(precedingText: "proje", strength: .strong))
    }

    func testHistorySearchKeepsRankingAndDropsReplacedOrDeletedWords() throws {
        let (settings, _, url) = try fixture()
        settings.recordWritingForPersonalization = true
        let history = LearningEngine(storageURL: url, settings: settings)
        func lookup(_ query: String) -> [String] {
            history.relevantWritingSamples(for: query, appBundleId: "test.editor", domain: nil, strength: .gentle)
        }
        let records = (0..<5).map { index in
            WritingHistoryRecord(updatedAt: Date(timeIntervalSince1970: Double(index)),
                appBundleIdentifier: index == 0 ? "test.editor" : "other.app", appName: "Test",
                textUpToCursor: "Check the project schedule for week \(index).")
        }
        _ = history.importMigratedRecords(records)
        XCTAssertEqual(lookup("project schedule"), [records[0].textUpToCursor, records[4].textUpToCursor])
        XCTAssertTrue(lookup("project project").isEmpty)
        history.deleteRecord(id: records[0].id)
        XCTAssertEqual(lookup("project schedule"), [records[4].textUpToCursor, records[3].textUpToCursor])
        history.deleteRecords(forAppBundleId: "other.app")
        XCTAssertTrue(lookup("project schedule").isEmpty)

        let start = "Check the project "
        history.recordAcceptedCompletion(precedingText: start, acceptedText: "plan",
                                         appName: "Editor", bundleId: "test.editor")
        XCTAssertEqual(lookup("project plan"), [start + "plan"])
        history.recordAcceptedCompletion(precedingText: start + "plan", acceptedText: "ning notes.",
                                         appName: "Editor", bundleId: "test.editor")
        XCTAssertTrue(lookup("project plan").isEmpty)
        XCTAssertEqual(lookup("project planning"), [start + "planning notes."])
        history.eraseAllHistory()
        XCTAssertTrue(lookup("project planning").isEmpty)
    }

    func testHistorySearchEvictsTheOldestEntryAtCapacity() throws {
        let (settings, _, url) = try fixture()
        settings.recordWritingForPersonalization = true
        var records = (0..<1499).map { index in
            WritingHistoryRecord(appBundleIdentifier: "test.editor", appName: "Editor",
                                 textUpToCursor: "Review the agenda for meeting \(index).")
        }
        records.append(WritingHistoryRecord(appBundleIdentifier: "test.editor", appName: "Editor",
                                            textUpToCursor: "Send the furniture invoice tomorrow."))
        try JSONEncoder().encode(records).write(to: url)
        let history = LearningEngine(storageURL: url, settings: settings)
        func lookup(_ query: String) -> [String] {
            history.relevantWritingSamples(for: query, appBundleId: "test.editor", domain: nil, strength: .gentle)
        }
        XCTAssertEqual(lookup("furniture invoice").count, 1)
        history.recordAcceptedCompletion(precedingText: "Send the meeting agenda ",
                                         acceptedText: "this afternoon.", appName: "Editor", bundleId: "test.editor")
        XCTAssertTrue(lookup("furniture invoice").isEmpty)
        XCTAssertEqual(lookup("meeting agenda"), ["Send the meeting agenda this afternoon.", records[0].textUpToCursor])
        history.flushPendingWrites()
    }

    @MainActor
    func testDeletionIsDurableBeforeAnotherSaveAndDoesNotKeepWindowMetadata() throws {
        let (settings, _, url) = try fixture()
        settings.recordWritingForPersonalization = true
        let history = LearningEngine(storageURL: url, settings: settings)
        history.recordAcceptedCompletion(precedingText: "Complete the ", acceptedText: "sentence.",
                                         appName: "Test", bundleId: "test.app", domain: "private.example",
                                         windowTitle: "Personal spreadsheet")
        history.flushPendingWrites()
        let data = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(data.contains("private.example"))
        XCTAssertFalse(data.contains("Personal spreadsheet"))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int, 0o600)

        let id = try XCTUnwrap(history.historyRecords.first?.id)
        history.recordAcceptedCompletion(precedingText: "A second ", acceptedText: "draft.",
                                         appName: "Other", bundleId: "other.app")
        history.deleteRecord(id: id)
        XCTAssertEqual(LearningEngine(storageURL: url, settings: settings).historyRecords.map(\.appName), ["Other"])
        history.deleteRecords(forAppBundleId: "other.app")
        XCTAssertTrue(LearningEngine(storageURL: url, settings: settings).historyRecords.isEmpty)
        XCTAssertTrue(history.vocabularyCounts.isEmpty)
    }

    func testStorageFailureSurfacesWithoutOverwritingAnotherFile() throws {
        let (settings, _, url) = try fixture()
        let directory = url.deletingLastPathComponent()
        let history = LearningEngine(storageURL: directory, settings: settings)
        history.eraseAllHistory()
        XCTAssertTrue(history.persistenceFailed)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
    }

    func testUnreadableHistorySurvivesUntilAnExplicitErase() throws {
        let (settings, _, url) = try fixture()
        let original = Data(#"{"futureFormat":true}"#.utf8)
        try original.write(to: url)
        let history = LearningEngine(storageURL: url, settings: settings)
        XCTAssertTrue(history.persistenceFailed)
        history.trainOnCustomCorpus("A new sample for the writer.")
        history.flushPendingWrites()
        XCTAssertEqual(try Data(contentsOf: url), original)
        history.eraseAllHistory()
        XCTAssertFalse(history.persistenceFailed)
        XCTAssertTrue(LearningEngine(storageURL: url, settings: settings).historyRecords.isEmpty)
    }

    @MainActor
    func testClipboardAndWindowContextObeySourceAndDestinationRestrictions() throws {
        let (settings, _, _) = try fixture()
        let context = DeepContextCollector(settings: settings, monitoring: false)
        func record() {
            context.recordClipboardEntry("A source excerpt", appName: "Source", bundleId: "test.source")
            context.recordCrossAppSnapshot(appName: "Source", bundleId: "test.source", windowTitle: "Editor",
                                           domainOrURL: "https://example.invalid/path?token=secret#private",
                                           snippet: "Text from another window")
        }
        func summary(_ bundleId: String = "test.dest") -> String {
            context.buildSynthesizedContextSummary(currentAppName: "Test", currentBundleId: bundleId, activeFieldText: "")
        }
        record()
        XCTAssertTrue(context.clipboardHistory.isEmpty)
        XCTAssertTrue(context.crossAppTrail.isEmpty)
        settings.useClipboardContext = true
        settings.trackCrossAppContext = true
        context.recordClipboardEntry("password=secret", appName: "Source", bundleId: "test.source")
        context.recordClipboardEntry("Sensitive", appName: "Passwords", bundleId: "com.apple.Passwords")
        context.recordCrossAppSnapshot(appName: "Source", bundleId: "test.source", windowTitle: "Private Window",
                                       domainOrURL: nil, snippet: "Private text")
        XCTAssertTrue(context.clipboardHistory.isEmpty)
        XCTAssertTrue(context.crossAppTrail.isEmpty)
        record()
        XCTAssertEqual(context.crossAppTrail.first?.domainOrURL, "https://example.invalid/path")
        XCTAssertTrue(summary().contains("another window"))
        XCTAssertTrue(summary().contains("source excerpt"))
        XCTAssertTrue(summary("com.apple.Passwords").isEmpty)
        XCTAssertTrue(summary("com.freetypist.playground").isEmpty)
        settings.activeProvider = .tailscale
        XCTAssertTrue(summary().isEmpty)
        XCTAssertTrue(context.clipboardSnippets(for: "test.dest").isEmpty)
        settings.activeProvider = .localEmbedded
        settings.playgroundOnly = true
        XCTAssertTrue(summary().isEmpty)
        settings.playgroundOnly = false
        settings.appRules.append(AppRule(bundleIdentifier: "test.source", appName: "Source"))
        XCTAssertTrue(summary().isEmpty)
        XCTAssertTrue(context.clipboardSnippets(for: "test.dest").isEmpty)
    }

    func testAnalyticsOptOutAndReset() throws {
        let (settings, defaults, url) = try fixture()
        let stats = StatsManager(userDefaults: defaults, statsFileURL: url, settings: settings)
        settings.recordUsageStatistics = false
        stats.recordShown(latencyMs: 12)
        stats.recordAccepted(text: "A private draft")
        XCTAssertTrue(stats.dailyHistory.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertNil(defaults.object(forKey: "ft_stats_wordsSaved"))
        settings.recordUsageStatistics = true
        stats.recordAccepted(text: "A private draft")
        XCTAssertFalse(try String(contentsOf: url, encoding: .utf8).contains("private draft"))
        XCTAssertEqual(stats.totalWordsSaved, 3)
        settings.recordUsageStatistics = false
        stats.resetStats()
        let reloaded = StatsManager(userDefaults: defaults, statsFileURL: url, settings: settings)
        XCTAssertTrue(reloaded.dailyHistory.isEmpty)
        XCTAssertEqual(reloaded.totalWordsSaved, 0)
    }
}
