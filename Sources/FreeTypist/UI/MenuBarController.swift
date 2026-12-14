import Cocoa
import Combine
import SwiftUI

@MainActor
public final class MenuBarController: NSObject, NSMenuItemValidation, ObservableObject {
    public static let shared = MenuBarController()

    private var statusItem: NSStatusItem!
    @Published private(set) var isVisibleInMenuBar = true
    private var settingsWindow: NSWindow?
    private let navigation = SettingsNavigation(.playground)
    private var setupWindow: NSWindow?
    private var cancellables = Set<AnyCancellable>()
    private var pauseTimer: Timer?

    private var isTemporarilyPaused: Bool {
        if let until = AppSettings.shared.pausedUntilDate, Date() < until {
            return true
        }
        return false
    }

    public func setup() {
        setupApplicationMenu()
        let name = ProcessInfo.processInfo.environment["FREETYPIST_DEFAULTS_SUITE"] ?? "FreeTypist"
        attachStatusItem(NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength), name: name)

        updateStatusButton()
        rebuildMenu()

        // Observe stats & settings changes to update menu bar badge dynamically
        StatsManager.shared.$todayWordsSaved
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateStatusButton()
                self?.rebuildMenu()
            }
            .store(in: &cancellables)

        AppSettings.shared.$showWordCountInMenuBar
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateStatusButton()
            }
            .store(in: &cancellables)

        AppSettings.shared.$isEnabled
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateStatusButton()
                self?.rebuildMenu()
            }
            .store(in: &cancellables)

        AppSettings.shared.$pausedUntilDate
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateStatusButton()
                self?.rebuildMenu()
            }
            .store(in: &cancellables)
        AppSettings.shared.$recordUsageStatistics.combineLatest(AppSettings.shared.$playgroundOnly)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateStatusButton(); self?.rebuildMenu() }
            .store(in: &cancellables)
        pauseTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            Task { @MainActor in
                if let until = AppSettings.shared.pausedUntilDate, until <= Date() {
                    AppSettings.shared.pausedUntilDate = nil
                }
            }
        }
    }

    func attachStatusItem(_ item: NSStatusItem, name: String) {
        // AppKit persists both position and visibility, including Command-drag
        // removal. Keep the same item and menu alive while hidden.
        statusItem = item
        item.behavior = .removalAllowed
        item.autosaveName = name
        item.publisher(for: \.isVisible, options: [.initial, .new])
            .removeDuplicates()
            .sink { [weak self] visible in self?.isVisibleInMenuBar = visible }
            .store(in: &cancellables)
    }

    func setVisibleInMenuBar(_ visible: Bool) {
        statusItem?.isVisible = visible
    }

    func reopen() {
        if !isVisibleInMenuBar {
            openSettings(tab: SettingsPane.general.rawValue)
        } else if let window = setupWindow, window.isVisible || window.isMiniaturized {
            NSApp.activate(ignoringOtherApps: true)
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
        } else if SetupState.shared.isCompleted {
            openSettings(tab: AppStorage.defaults.integer(forKey: "ft_lastPane"))
        } else {
            openSetup()
        }
    }

    private func setupApplicationMenu() {
        let menu = NSMenu()
        let appItem = NSMenuItem(title: "FreeTypist", action: nil, keyEquivalent: "")
        let appMenu = NSMenu(title: "FreeTypist")
        let settings = NSMenuItem(title: "Settings…", action: #selector(openAISettings), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(settings)
        let setup = NSMenuItem(title: "Set Up FreeTypist…", action: #selector(showSetup), keyEquivalent: "")
        setup.target = self
        appMenu.addItem(setup)
        appMenu.addItem(updateMenuItem())
        appMenu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit FreeTypist", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        appMenu.addItem(quit)
        appItem.submenu = appMenu
        menu.addItem(appItem)

        let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        let editMenu = NSMenu(title: "Edit")
        for (title, action, key) in [("Undo", "undo:", "z"), ("Cut", "cut:", "x"),
                                     ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            editMenu.addItem(NSMenuItem(title: title, action: Selector(action), keyEquivalent: key))
        }
        editItem.submenu = editMenu
        menu.addItem(editItem)
        NSApp.mainMenu = menu
    }

    public func updateStatusButton() {
        guard let button = statusItem?.button else { return }
        let settings = AppSettings.shared
        let stats = StatsManager.shared

        let effectivelyActive = settings.isEnabled && !isTemporarilyPaused
        let symbolName = effectivelyActive ? "character.cursor.ibeam" : "pause.circle"
        button.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "FreeTypist")
        button.image?.isTemplate = true
        button.imagePosition = .imageLeading

        if settings.recordUsageStatistics && settings.showWordCountInMenuBar && stats.todayWordsSaved > 0 {
            button.title = " \(stats.todayWordsSaved)w"
        } else {
            button.title = ""
        }
    }

    public func rebuildMenu() {
        guard statusItem != nil else { return }
        let menu = NSMenu()
        let settings = AppSettings.shared
        let stats = StatsManager.shared
        let monitor = SystemResourceMonitor.shared

        // Clean Status Header (Zero Emojis)
        let statusTitle: String
        if !settings.isEnabled {
            statusTitle = "FreeTypist paused"
        } else if isTemporarilyPaused {
            statusTitle = "Suggestions snoozed"
        } else if settings.playgroundOnly {
            statusTitle = "Playground only"
        } else if PermissionManager.shared.readiness == .needsAccess {
            statusTitle = "Accessibility required"
        } else if !PermissionManager.shared.isReady {
            statusTitle = "Keyboard access required"
        } else if monitor.isSecureInputActive {
            statusTitle = "Protected field"
        } else {
            statusTitle = "FreeTypist active"
        }
        let statusHeaderItem = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        statusHeaderItem.isEnabled = false
        menu.addItem(statusHeaderItem)
        let remote = settings.activeProvider == .tailscale
        let source = remote ? "Tailscale · " + settings.tailscalePeerName : "Models"
        let model = NSMenuItem(title: source + "…", action: #selector(openModels), keyEquivalent: "")
        model.target = self
        menu.addItem(model)
        if remote {
            let local = NSMenuItem(title: "Use This Mac Only", action: #selector(useThisMac), keyEquivalent: "")
            local.target = self
            menu.addItem(local)
        }

        let statsItem = NSMenuItem(
            title: "\(stats.todayCompletionsAccepted) completions today (\(stats.todayWordsSaved) words saved)",
            action: #selector(openStats),
            keyEquivalent: ""
        )
        statsItem.target = self
        if settings.recordUsageStatistics && stats.todayCompletionsAccepted > 0 { menu.addItem(statsItem) }

        menu.addItem(NSMenuItem.separator())

        // Quick Toggle
        let toggleItem = NSMenuItem(
            title: settings.isEnabled ? "Pause Completions" : "Resume Completions",
            action: #selector(toggleEnabled),
            keyEquivalent: ""
        )
        toggleItem.target = self
        menu.addItem(toggleItem)

        // Snooze 15m
        let snoozeItem = NSMenuItem(
            title: isTemporarilyPaused ? "Resume from Snooze" : "Snooze for 15 Minutes",
            action: #selector(toggleSnooze15m),
            keyEquivalent: ""
        )
        snoozeItem.target = self
        menu.addItem(snoozeItem)

        menu.addItem(NSMenuItem.separator())

        let spellingItem = NSMenuItem(title: "Check Paragraph Spelling", action: #selector(checkParagraphSpelling), keyEquivalent: "s")
        spellingItem.keyEquivalentModifierMask = [.control, .option]
        spellingItem.target = self
        menu.addItem(spellingItem)

        // Playground
        let playgroundItem = NSMenuItem(title: "Playground…", action: #selector(openPlayground), keyEquivalent: "p")
        playgroundItem.target = self
        menu.addItem(playgroundItem)

        // Settings
        let prefsItem = NSMenuItem(title: "Settings…", action: #selector(openAISettings), keyEquivalent: ",")
        prefsItem.target = self
        menu.addItem(prefsItem)
        let setupItem = NSMenuItem(title: "Set Up FreeTypist…", action: #selector(showSetup), keyEquivalent: "")
        setupItem.target = self
        menu.addItem(setupItem)
        menu.addItem(updateMenuItem())

        menu.addItem(NSMenuItem.separator())

        // Quit
        let quitItem = NSMenuItem(title: "Quit FreeTypist", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        self.statusItem.menu = menu
    }

    private func updateMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func checkForUpdates() {
        AppUpdater.shared.checkForUpdates()
    }

    @objc private func checkParagraphSpelling() {
        // Let the menu close and return AX focus to the app's text field first.
        Task { @MainActor in
            await Task.yield()
            _ = KeyboardHook.shared.checkParagraphSpelling()
        }
    }

    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem.action != #selector(checkForUpdates) || AppUpdater.shared.canCheckForUpdates
    }

    @objc private func toggleEnabled() {
        AppSettings.shared.isEnabled.toggle()
        AppSettings.shared.pausedUntilDate = nil
        updateStatusButton()
        rebuildMenu()
    }

    @objc private func toggleSnooze15m() {
        if isTemporarilyPaused {
            AppSettings.shared.pausedUntilDate = nil
        } else {
            AppSettings.shared.pausedUntilDate = Date().addingTimeInterval(15 * 60)
        }
        updateStatusButton()
        rebuildMenu()
    }

    @objc public func openPlayground() {
        openSettings(tab: 0)
    }

    @objc private func openAISettings() {
        openSettings(tab: 1)
    }

    @objc private func openModels() { openSettings(tab: SettingsPane.models.rawValue) }
    @objc private func useThisMac() { ModelSelection.activate(.localEmbedded) }

    @objc private func openStats() {
        openSettings(tab: 4)
    }

    @objc private func showSetup() { openSetup() }

    public func openSetup() {
        if setupWindow?.isVisible != true && SetupState.shared.isCompleted {
            SetupState.shared.step = .welcome
            SetupState.shared.didAcceptCompletion = false
        }
        if setupWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 580),
                                  styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            window.title = "Set up FreeTypist"
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.center()
            window.isReleasedWhenClosed = false
            setupWindow = window
        }
        setupWindow?.contentView = NSHostingView(rootView: SetupView(onFinish: { [weak self] in
            self?.setupWindow?.close()
            self?.openSettings(tab: 0)
        }))
        NSApp.activate(ignoringOtherApps: true)
        setupWindow?.makeKeyAndOrderFront(nil)
    }

    @objc public func openSettings(tab: Int = 0) {
        if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let iconImg = NSImage(contentsOf: iconURL) {
            NSApplication.shared.applicationIconImage = iconImg
        } else if let fallbackImg = NSImage(contentsOfFile: "Resources/AppIcon.icns") {
            NSApplication.shared.applicationIconImage = fallbackImg
        }

        navigation.pane = SettingsPane(rawValue: tab) ?? .playground
        if settingsWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 924, height: 650),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.minSize = NSSize(width: 780, height: 550)
            window.title = "FreeTypist"
            let host = NSHostingController(rootView: SettingsView(navigation: navigation))
            host.sizingOptions = [.minSize]
            window.contentViewController = host
            window.setContentSize(NSSize(width: 924, height: 650))
            window.toolbarStyle = .unified
            window.center()
            window.setFrameAutosaveName("FreeTypistSettings")
            window.isReleasedWhenClosed = false
            self.settingsWindow = window
        }

        NSApp.activate(ignoringOtherApps: true)
        if settingsWindow?.isMiniaturized == true { settingsWindow?.deminiaturize(nil) }
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}
