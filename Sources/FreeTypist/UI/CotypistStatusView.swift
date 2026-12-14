import SwiftUI

struct CotypistStatusView: View {
    @ObservedObject var monitor: CotypistMonitor = .shared
    var compact = false

    var body: some View {
        if monitor.isRunning {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Cotypist can also intercept Tab.").font(.headline)
                    Spacer()
                    quitButton
                    if !compact {
                        Button("Manage Login Items…") { monitor.openLoginItems() }
                    }
                }
                if let error = monitor.actionError { Text(error).font(.callout).foregroundStyle(.red) }
            }
        }
    }

    private var quitButton: some View {
        Button(monitor.isQuitting ? "Quitting Cotypist…" : "Quit Cotypist") { monitor.quitCotypist() }
            .buttonStyle(.borderedProminent).disabled(monitor.isQuitting)
    }
}
