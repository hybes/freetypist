import Cocoa
import ApplicationServices
import Combine
import Foundation

public struct ClipboardHistoryEntry: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID = UUID()
    public let text: String
    public let sourceApp: String
    public let sourceBundleId: String?
    public let copiedAt: Date

    public init(id: UUID = UUID(), text: String, sourceApp: String, sourceBundleId: String? = nil, copiedAt: Date = Date()) {
        self.id = id
        self.text = text
        self.sourceApp = sourceApp
        self.sourceBundleId = sourceBundleId
        self.copiedAt = copiedAt
    }
}

public struct CrossAppContextEntry: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID = UUID()
    public let appName: String
    public let bundleId: String
    public let windowTitle: String
    public let domainOrURL: String?
    public let capturedSnippet: String
    public let timestamp: Date

    public init(
        id: UUID = UUID(),
        appName: String,
        bundleId: String,
        windowTitle: String,
        domainOrURL: String? = nil,
        capturedSnippet: String,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.appName = appName
        self.bundleId = bundleId
        self.windowTitle = windowTitle
        self.domainOrURL = domainOrURL
        self.capturedSnippet = capturedSnippet
        self.timestamp = timestamp
    }
}

/// Optional, in-memory context. Never backfill clipboard entries from before the user opted in.
@MainActor
public final class DeepContextCollector: ObservableObject {
    public static let shared = DeepContextCollector()

    @Published public private(set) var clipboardHistory: [ClipboardHistoryEntry] = []
    @Published public private(set) var crossAppTrail: [CrossAppContextEntry] = []
    @Published public private(set) var activeWindowSurroundingText: [String] = []
    @Published public private(set) var activeDocumentOrURL: String?
    @Published public private(set) var lastCapturedWindowTitle: String = ""
    @Published public private(set) var lastCapturedAppName: String = "FreeTypist"

    private var lastPasteboardChangeCount: Int?
    private let settings: AppSettings
    private let monitoring: Bool
    private var clipboardTimer: Timer?
    private var appSwitchObserver: NSObjectProtocol?
    private var settingsObserver: AnyCancellable?
    private var cachedWindowBundleID: String?
    private var windowCaptureTask: Task<Void, Never>?
    private var cachedWindowPID: pid_t?
    private var cachedWindowTimestamp: Date = .distantPast

    init(settings: AppSettings = .shared, monitoring: Bool = !AppStorage.isIsolated) {
        self.settings = settings
        self.monitoring = monitoring
        settingsObserver = settings.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.updateMonitoring() }
        updateMonitoring()
    }

    private var active: Bool {
        settings.isEnabled && !settings.playgroundOnly && settings.activeProvider != .tailscale
            && !settings.isAppExcluded(bundleIdentifier: nil)
    }

    private func canCollect(_ bundleId: String?) -> Bool {
        guard let bundleId, !bundleId.isEmpty, bundleId != "com.freetypist.playground",
              bundleId != Bundle.main.bundleIdentifier else { return false }
        return active && !settings.isAppExcluded(bundleIdentifier: bundleId)
            && !settings.isAppRecordingExcluded(bundleIdentifier: bundleId)
    }

    private func updateMonitoring() {
        let clipboardEnabled = active && settings.useClipboardContext
        let trackApps = active && settings.trackCrossAppContext
        if !clipboardEnabled {
            clipboardTimer?.invalidate()
            clipboardTimer = nil
            lastPasteboardChangeCount = nil
            clearClipboardHistory()
        } else {
            clipboardHistory.removeAll { !canCollect($0.sourceBundleId) }
            if !settings.trackMultiClipboardHistory && clipboardHistory.count > 1 {
                clipboardHistory.removeSubrange(1...)
            }
        }
        if !trackApps {
            clearCrossAppTrail()
        } else {
            crossAppTrail.removeAll { !canCollect($0.bundleId) }
        }
        if !active || !settings.readSurroundingWindowText || !canCollect(cachedWindowBundleID) {
            clearWindowContext()
        }
        guard monitoring else { return }
        if clipboardEnabled && clipboardTimer == nil {
            lastPasteboardChangeCount = NSPasteboard.general.changeCount
            let timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in await self?.checkPasteboardIfChanged() }
            }
            timer.tolerance = 0.1
            clipboardTimer = timer
        }
        guard clipboardEnabled || trackApps || (active && settings.readSurroundingWindowText) else {
            if let appSwitchObserver { NSWorkspace.shared.notificationCenter.removeObserver(appSwitchObserver) }
            appSwitchObserver = nil
            return
        }
        guard appSwitchObserver == nil else { return }
        appSwitchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil, queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            Task { @MainActor [weak self] in self?.handleAppSwitch(to: app) }
        }
    }

    private func checkPasteboardIfChanged() async {
        guard active, settings.useClipboardContext, let previous = lastPasteboardChangeCount else { return }
        let pb = NSPasteboard.general
        let change = pb.changeCount
        guard change != previous else { return }
        lastPasteboardChangeCount = change
        if !settings.trackMultiClipboardHistory { clipboardHistory.removeAll() }
        guard let app = NSWorkspace.shared.frontmostApplication, let bundleId = app.bundleIdentifier,
              canCollect(bundleId), let types = pb.types,
              !types.contains(.init("org.nspasteboard.ConcealedType")),
              !types.contains(.init("org.nspasteboard.TransientType")),
              !types.contains(.init("org.nspasteboard.AutoGeneratedType")) else { return }
        let pid = app.processIdentifier
        let allowed = await Task.detached(priority: .utility) {
            Self.permittedWindow(pid: pid) != nil
        }.value
        guard allowed, settings.useClipboardContext, canCollect(bundleId),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              lastPasteboardChangeCount == change, pb.changeCount == change,
              let raw = pb.string(forType: .string), pb.changeCount == change else { return }
        recordClipboardEntry(raw, appName: app.localizedName ?? "Clipboard", bundleId: bundleId)
    }

    nonisolated private static func permittedWindow(pid: pid_t) -> (window: AXUIElement, title: String)? {
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.025)
        var window: CFTypeRef?
        var title: CFTypeRef?
        var field: CFTypeRef?
        var subrole: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &window) == .success,
              let window, CFGetTypeID(window) == AXUIElementGetTypeID(),
              AXUIElementCopyAttributeValue(window as! AXUIElement, kAXTitleAttribute as CFString, &title) == .success,
              let text = title as? String, !SecretSanitizer.isPrivateWindow(text),
              !SecretSanitizer.containsSecrets(text),
              AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &field) == .success,
              let field, CFGetTypeID(field) == AXUIElementGetTypeID() else { return nil }
        AXUIElementCopyAttributeValue(field as! AXUIElement, kAXSubroleAttribute as CFString, &subrole)
        guard (subrole as? String) != "AXSecureTextField" else { return nil }
        return (window as! AXUIElement, text)
    }

    func recordClipboardEntry(_ raw: String, appName: String, bundleId: String) {
        guard settings.useClipboardContext, canCollect(bundleId), raw.utf8.count <= 16_384,
              !SecretSanitizer.containsSecrets(raw) else { return }
        let text = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(400))
        guard !text.isEmpty else { return }
        clipboardHistory.removeAll { $0.text == text }
        clipboardHistory.insert(ClipboardHistoryEntry(text: text, sourceApp: appName, sourceBundleId: bundleId), at: 0)
        let limit = settings.trackMultiClipboardHistory ? 10 : 1
        if clipboardHistory.count > limit { clipboardHistory.removeSubrange(limit...) }
    }

    func clipboardSnippets(for bundleId: String?) -> [String] {
        guard settings.useClipboardContext, canCollect(bundleId) else { return [] }
        return clipboardHistory.filter { canCollect($0.sourceBundleId) }
            .prefix(settings.trackMultiClipboardHistory ? 10 : 1).map(\.text)
    }

    private func clearWindowContext() {
        activeWindowSurroundingText = []
        activeDocumentOrURL = nil
        lastCapturedWindowTitle = ""
        lastCapturedAppName = ""
        cachedWindowBundleID = nil
        cachedWindowPID = nil
    }

    private func handleAppSwitch(to app: NSRunningApplication) {
        // Polling has no reliable source app. Discard changes that straddle a switch.
        if active && settings.useClipboardContext && lastPasteboardChangeCount != nil {
            lastPasteboardChangeCount = NSPasteboard.general.changeCount
        }
        windowCaptureTask?.cancel()
        windowCaptureTask = nil
        clearWindowContext()
        guard settings.trackCrossAppContext, let bundleId = app.bundleIdentifier, canCollect(bundleId) else { return }
        scheduleWindowCapture(pid: app.processIdentifier, appName: app.localizedName ?? "App", bundleId: bundleId)
    }

    private func scheduleWindowCapture(pid: pid_t, appName: String, bundleId: String) {
        guard windowCaptureTask == nil else { return }
        let worker = Task.detached(priority: .utility) {
            Self.captureFocusedWindowHierarchy(pid: pid)
        }
        windowCaptureTask = Task { [weak self] in
            let snapshot = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard let self, !Task.isCancelled else { return }
            self.windowCaptureTask = nil
            guard self.canCollect(bundleId), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
            if self.settings.readSurroundingWindowText {
                self.cachedWindowBundleID = bundleId
                self.cachedWindowPID = pid
                self.cachedWindowTimestamp = Date()
                self.lastCapturedAppName = appName
                self.activeWindowSurroundingText = snapshot.snippets
                self.activeDocumentOrURL = snapshot.documentOrURL
                self.lastCapturedWindowTitle = snapshot.windowTitle
            }
            if self.settings.trackCrossAppContext {
                self.recordCrossAppSnapshot(appName: appName, bundleId: bundleId,
                    windowTitle: snapshot.windowTitle, domainOrURL: snapshot.documentOrURL,
                    snippet: snapshot.snippets.prefix(2).joined(separator: " | "))
            }
        }
    }

    public func recordCrossAppSnapshot(
        appName: String,
        bundleId: String,
        windowTitle: String,
        domainOrURL: String?,
        snippet: String
    ) {
        guard settings.trackCrossAppContext, canCollect(bundleId),
              !SecretSanitizer.isPrivateWindow(windowTitle),
              !SecretSanitizer.containsSecrets(windowTitle), !SecretSanitizer.containsSecrets(snippet) else { return }
        let cleanSnippet = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSnippet.isEmpty || !windowTitle.isEmpty else { return }

        crossAppTrail.removeAll { $0.bundleId == bundleId && $0.windowTitle == windowTitle }
        crossAppTrail.insert(
            CrossAppContextEntry(
                appName: appName,
                bundleId: bundleId,
                windowTitle: windowTitle.isEmpty ? appName : windowTitle,
                domainOrURL: Self.publicURL(domainOrURL),
                capturedSnippet: String(cleanSnippet.prefix(320)),
                timestamp: Date()
            ),
            at: 0
        )
        if crossAppTrail.count > 8 {
            crossAppTrail.removeLast(crossAppTrail.count - 8)
        }
    }

    /// Captures visible text elements inside the active window (messages above reply box, email subject, headings, URLs)
    /// Uses a 2.5-second cache per window so rapid typing never re-walks the AX tree on every keystroke.
    private func gatherRichWindowContext(bundleId: String?, windowTitle: String?) -> (surroundingSnippets: [String], documentOrURL: String?) {
        guard monitoring, settings.readSurroundingWindowText,
              let frontApp = NSWorkspace.shared.frontmostApplication,
              let bundleId, frontApp.bundleIdentifier == bundleId, canCollect(bundleId) else { return ([], nil) }
        guard cachedWindowBundleID == bundleId, cachedWindowPID == frontApp.processIdentifier,
              lastCapturedWindowTitle == windowTitle,
              Date().timeIntervalSince(cachedWindowTimestamp) < 2.5 else {
            scheduleWindowCapture(pid: frontApp.processIdentifier, appName: frontApp.localizedName ?? "App",
                                  bundleId: bundleId)
            return ([], nil)
        }
        return (activeWindowSurroundingText, activeDocumentOrURL)
    }

    // A document path or signed URL can disclose more than the visible page.
    nonisolated private static func publicURL(_ raw: String?) -> String? {
        guard let raw, var url = URLComponents(string: raw),
              ["https", "http"].contains(url.scheme?.lowercased()), url.host != nil,
              url.user == nil, url.password == nil else { return nil }
        url.query = nil
        url.fragment = nil
        guard let result = url.string, !SecretSanitizer.containsSecrets(result) else { return nil }
        return result
    }

    nonisolated private static func captureFocusedWindowHierarchy(
        pid: pid_t
    ) -> (windowTitle: String, documentOrURL: String?, snippets: [String]) {
        let deadline = Date().addingTimeInterval(0.1)
        guard !Task.isCancelled, let (winAX, windowTitle) = permittedWindow(pid: pid) else { return ("", nil, []) }

        var docObj: AnyObject?
        AXUIElementCopyAttributeValue(winAX, kAXDocumentAttribute as CFString, &docObj)
        var documentOrURL = docObj as? String

        // Bounded BFS traversal of up to 65 AX nodes in the active window to extract visible labels/messages/headings
        var queue: [AXUIElement] = [winAX]
        var visited = 0
        let maxNodes = 65
        var collected: [String] = []

        while !Task.isCancelled && !queue.isEmpty && visited < maxNodes && collected.count < 10 && Date() < deadline {
            let current = queue.removeFirst()
            visited += 1
            AXUIElementSetMessagingTimeout(current, 0.025)

            var roleObj: AnyObject?
            AXUIElementCopyAttributeValue(current, kAXRoleAttribute as CFString, &roleObj)
            let role = (roleObj as? String) ?? ""

            var subroleObj: AnyObject?
            AXUIElementCopyAttributeValue(current, kAXSubroleAttribute as CFString, &subroleObj)
            if (subroleObj as? String) == "AXSecureTextField" || ["AXTextArea", "AXTextField", "AXComboBox"].contains(role) {
                continue
            }

            if documentOrURL == nil {
                var urlObj: AnyObject?
                if AXUIElementCopyAttributeValue(current, kAXURLAttribute as CFString, &urlObj) == .success {
                    if let url = urlObj as? URL {
                        documentOrURL = url.absoluteString
                    } else if let str = urlObj as? String {
                        documentOrURL = str
                    }
                }
            }

            // Extract text from StaticText, Heading, TextArea, Cell, Link, or WebArea description
            if ["AXStaticText", "AXHeading", "AXLink", "AXCell"].contains(role) {
                var valObj: AnyObject?
                if AXUIElementCopyAttributeValue(current, kAXValueAttribute as CFString, &valObj) == .success,
                   let str = (valObj as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   str.count >= 8,
                   str.utf8.count <= 4096, !SecretSanitizer.containsSecrets(str), !collected.contains(str) {
                    collected.append(String(str.prefix(240)))
                } else {
                    var descObj: AnyObject?
                    if AXUIElementCopyAttributeValue(current, kAXDescriptionAttribute as CFString, &descObj) == .success,
                       let desc = (descObj as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                       desc.count >= 10,
                       desc.utf8.count <= 4096, !SecretSanitizer.containsSecrets(desc), !collected.contains(desc) {
                        collected.append(String(desc.prefix(240)))
                    }
                }
            }

            var childrenObj: AnyObject?
            if AXUIElementCopyAttributeValue(current, kAXChildrenAttribute as CFString, &childrenObj) == .success,
               let children = childrenObj as? [AXUIElement] {
                for child in children.prefix(12) {
                    queue.append(child)
                }
            }
        }

        return (windowTitle, publicURL(documentOrURL), collected)
    }

    /// Synthesizes a compact, high-signal multi-source local context block for PromptBuilder and OfflinePredictor
    public func buildSynthesizedContextSummary(
        currentAppName: String,
        currentBundleId: String?,
        activeFieldText: String,
        windowTitle: String? = nil
    ) -> String {
        guard canCollect(currentBundleId), !SecretSanitizer.isPrivateWindow(windowTitle) else { return "" }
        var sections: [String] = []

        // 1. User & Temporal Environment
        if settings.includeSystemAndUserMetadata {
            let formatter = DateFormatter()
            formatter.dateFormat = "EEEE, MMM d, yyyy 'at' h:mm a"
            let nowStr = formatter.string(from: Date())
            let fullName = NSFullUserName()
            let userLabel = fullName.isEmpty ? NSUserName() : fullName
            sections.append("User: \(userLabel) | Local Time: \(nowStr)")
        }

        // 2. Surrounding Window Text / Conversation Thread
        if settings.readSurroundingWindowText {
            let (windowSnippets, docURL) = gatherRichWindowContext(bundleId: currentBundleId, windowTitle: windowTitle)
            if let url = docURL, !url.isEmpty {
                sections.append("Active Document/URL: \(url)")
            }
            if !windowSnippets.isEmpty {
                let joined = windowSnippets.prefix(4).joined(separator: " • ")
                sections.append("Visible Window / Thread Context: \(joined)")
            }
        }

        // 3. Cross-App Recent Activity Trail
        if settings.trackCrossAppContext {
            let recentOtherApps = crossAppTrail
                .filter { $0.bundleId != currentBundleId && canCollect($0.bundleId) }
                .prefix(3)
            if !recentOtherApps.isEmpty {
                let trailDesc = recentOtherApps.map { entry in
                    "[\(entry.appName) — \(entry.windowTitle): \(entry.capturedSnippet)]"
                }.joined(separator: " ; ")
                sections.append("Recent Cross-App Activity: \(trailDesc)")
            }
        }

        // 4. Multi-Clipboard Ring Buffer
        let snippets = clipboardSnippets(for: currentBundleId)
        if !snippets.isEmpty {
            let clips = snippets.prefix(3).enumerated().map { idx, item in
                "Clip #\(idx + 1): \(item)"
            }.joined(separator: " | ")
            sections.append("Clipboard Memory: \(clips)")
        }

        let summary = sections.joined(separator: "\n")
        return SecretSanitizer.sanitize(summary).sanitized
    }

    public func clearClipboardHistory() {
        clipboardHistory.removeAll()
    }

    public func clearCrossAppTrail() {
        crossAppTrail.removeAll()
    }
}
