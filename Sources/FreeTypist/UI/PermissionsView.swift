import AppKit
import SwiftUI

public struct PermissionsView: View {
    @ObservedObject private var permissions = PermissionManager.shared
    @State private var showRecovery = false
    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: permissions.isReady ? "checkmark.shield.fill" : "hand.raised.fill")
                    .font(.title2).foregroundStyle(permissions.isReady ? Color.green : .accentColor)
                Text(title).font(.headline)
                Spacer()
                if permissions.isReady {
                    Button("System Settings…") { AccessibilityService.openSystemSettingsAccessibility() }
                }
            }
            if !permissions.isReady {
                if permissions.readiness == .needsAccess {
                    Text("Accessibility lets FreeTypist read the text around your cursor and insert suggestions you accept.")
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Allow Accessibility…") { permissions.requestAccess() }.buttonStyle(.borderedProminent)
                        Button("System Settings…") { AccessibilityService.openSystemSettingsAccessibility() }
                        Button("Recheck") { permissions.refresh() }
                    }
                } else {
                    Button("Quit and Reopen FreeTypist") { permissions.relaunch() }
                }
                DisclosureGroup("Trouble enabling access?", isExpanded: $showRecovery) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Remove any old FreeTypist entry in System Settings. Drag this copy into the list and turn it on.")
                        HStack(spacing: 12) {
                            AppFileDragIcon(appURL: permissions.appURL).frame(width: 44, height: 44)
                            Text(permissions.appURL.path).font(.caption.monospaced())
                                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button("Show in Finder") { permissions.revealApp() }
                        }
                        if permissions.signingTeam == nil {
                            Text("Rebuilding this copy may reset access.").foregroundStyle(.secondary)
                        }
                        if permissions.readiness == .needsAccess {
                            Button("Quit and Reopen FreeTypist") { permissions.relaunch() }
                        }
                    }.padding(.top, 10).font(.callout)
                }
            }
            if let error = permissions.relaunchError { Text(error).foregroundStyle(.red).font(.callout) }
        }
        .onAppear { permissions.startMonitoring() }
        .onChange(of: permissions.hasRequestedAccess) { _, requested in
            if requested && !permissions.isReady { showRecovery = true }
        }
    }

    private var title: String {
        switch permissions.readiness {
        case .ready: "Accessibility enabled"
        case .needsAccess: "Allow Accessibility"
        case .needsKeyboardHook: "Restart to enable keyboard shortcuts"
        }
    }
}

/// Export the running app as a file URL, like dragging it from Finder. Only
/// copying is offered so a drop cannot move the installed application.
private struct AppFileDragIcon: NSViewRepresentable {
    let appURL: URL

    func makeNSView(context: Context) -> DragImageView { DragImageView(appURL: appURL) }
    func updateNSView(_ view: DragImageView, context: Context) { view.appURL = appURL }

    final class DragImageView: NSImageView, NSDraggingSource {
        var appURL: URL {
            didSet { image = NSWorkspace.shared.icon(forFile: appURL.path) }
        }

        init(appURL: URL) {
            self.appURL = appURL
            super.init(frame: NSRect(x: 0, y: 0, width: 48, height: 48))
            image = NSWorkspace.shared.icon(forFile: appURL.path)
            imageScaling = .scaleProportionallyUpOrDown
            setAccessibilityElement(true)
            setAccessibilityRole(.image)
            setAccessibilityLabel("FreeTypist app, drag to System Settings")
            setAccessibilityHelp("Drag this app into the Accessibility app list. Show in Finder is also available beside this icon.")
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func mouseDown(with event: NSEvent) { }

        override func mouseDragged(with event: NSEvent) {
            let item = NSDraggingItem(pasteboardWriter: appURL as NSURL)
            item.setDraggingFrame(bounds, contents: image)
            let session = beginDraggingSession(with: [item], event: event, source: self)
            session.animatesToStartingPositionsOnCancelOrFail = true
        }

        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
        func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }
    }
}
