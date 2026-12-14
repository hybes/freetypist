import Charts
import SwiftUI

struct PrivacySettings: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var learning = LearningEngine.shared
    @ObservedObject private var stats = StatsManager.shared
    @State private var resetStats = false

    var body: some View {
        Form {
            Section("Suggestions") {
                if settings.activeProvider == .tailscale {
                    LabeledContent("Tailscale", value: settings.tailscalePeerName)
                    Text("Up to 320 characters before the cursor on the current line go to this device.")
                    Button("Use This Mac Only") { ModelSelection.activate(.localEmbedded) }
                } else {
                    LabeledContent("Processing", value: "This Mac")
                }
                Toggle("Redact recognised secrets in local prompts", isOn: $settings.sanitizeSecretsLocally)
            }
            Section {
                Toggle("Save accepted suggestions and nearby text", isOn: $settings.recordWritingForPersonalization)
                    .onChange(of: settings.recordWritingForPersonalization) { _, enabled in
                        if !enabled { settings.recordUnacceptedWriting = false }
                    }
                if settings.recordWritingForPersonalization {
                    Toggle("Also save writing without an accepted suggestion", isOn: $settings.recordUnacceptedWriting)
                }
                LabeledContent("Saved samples", value: learning.historyRecords.count.formatted())
            } header: { Text("Writing history") } footer: {
                if settings.recordWritingForPersonalization || !learning.historyRecords.isEmpty {
                    Text("History is stored as plain text on this Mac. Turning off recording keeps existing samples.")
                }
            }
            Section("Context on this Mac") {
                Toggle("Window title", isOn: $settings.useWindowEnvironmentContext)
                Toggle("Surrounding window text", isOn: $settings.readSurroundingWindowText)
                Toggle("Recent apps", isOn: $settings.trackCrossAppContext)
                Toggle("New clipboard text", isOn: $settings.useClipboardContext)
                if settings.useClipboardContext {
                    Toggle("Include earlier copies", isOn: $settings.trackMultiClipboardHistory)
                }
            }.disabled(settings.activeProvider == .tailscale || settings.playgroundOnly)
            Section("Activity") {
                Toggle("Count suggestions and words by app", isOn: $settings.recordUsageStatistics)
                if stats.totalCompletionsShown > 0 || stats.totalWordsSaved > 0 {
                    Button("Reset Activity…", role: .destructive) { resetStats = true }
                        .confirmationDialog("Delete all activity counts?", isPresented: $resetStats, titleVisibility: .visible) {
                            Button("Delete", role: .destructive) { stats.resetStats() }
                        }
                }
            }
        }.formStyle(.grouped)
    }
}

struct HistoryView: View {
    @ObservedObject private var learning = LearningEngine.shared
    @State private var search = ""
    @State private var filter = ""
    @State private var confirmErase = false

    private var matches: [WritingHistoryRecord] {
        learning.historyRecords.filter { record in
            (filter.isEmpty || record.appBundleIdentifier == filter) &&
            (search.isEmpty || record.appName.localizedCaseInsensitiveContains(search) ||
             (record.textUpToCursor + (record.acceptedCompletion ?? "")).localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if learning.persistenceFailed {
                Text("Couldn’t update writing history on disk.").foregroundStyle(.red).padding()
            }
            if learning.historyRecords.isEmpty {
                ContentUnavailableView("No saved writing", systemImage: "clock.arrow.circlepath")
            } else {
                HStack {
                    TextField("Search writing", text: $search).textFieldStyle(.roundedBorder)
                    Picker("App", selection: $filter) {
                        Text("All apps").tag("")
                        ForEach(learning.countByApp(), id: \.bundleId) { app in
                            Text(app.appName).tag(app.bundleId)
                        }
                    }.labelsHidden().frame(maxWidth: 180)
                    Button(filter.isEmpty ? "Clear History…" : "Clear App History…", role: .destructive) { confirmErase = true }
                }.padding()
                let results = matches
                List(results) { record in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(record.appName).fontWeight(.medium)
                                Text(record.updatedAt, format: .dateTime.day().month().hour().minute())
                                    .foregroundStyle(.secondary)
                            }.font(.callout)
                            Text(record.textUpToCursor + (record.acceptedCompletion ?? "")).lineLimit(3).textSelection(.enabled)
                        }
                        Spacer()
                        Button("Delete", systemImage: "trash", role: .destructive) {
                            learning.deleteRecord(id: record.id)
                        }.labelStyle(.iconOnly).buttonStyle(.borderless)
                    }.padding(.vertical, 6)
                }.overlay {
                    if results.isEmpty { ContentUnavailableView.search(text: search) }
                }
            }
        }
        .onChange(of: learning.historyRecords.count) { _, _ in
            if !learning.historyRecords.contains(where: { $0.appBundleIdentifier == filter }) { filter = "" }
        }
        .confirmationDialog(filter.isEmpty ? "Delete all saved writing?" : "Delete all writing from this app?",
                            isPresented: $confirmErase, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if filter.isEmpty { learning.eraseAllHistory() }
                else { learning.deleteRecords(forAppBundleId: filter); filter = "" }
            }
        } message: { Text("This includes samples outside the search results and their learned phrases.") }
    }
}

struct ActivityView: View {
    @ObservedObject private var stats = StatsManager.shared
    @State private var range = StatsTimeRange.last14Days
    @State private var metric = StatsMetricType.words

    var body: some View {
        if stats.totalCompletionsAccepted == 0 && stats.dailyHistory.allSatisfy({ $0.wordsSaved == 0 }) {
            ContentUnavailableView("No accepted suggestions", systemImage: "chart.bar")
        } else {
            Form {
                Section {
                    HStack {
                        Picker("Metric", selection: $metric) {
                            ForEach(StatsMetricType.allCases) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.segmented).labelsHidden()
                        Picker("Period", selection: $range) {
                            ForEach(StatsTimeRange.allCases) { Text($0.rawValue).tag($0) }
                        }.labelsHidden().fixedSize()
                    }
                    let records = stats.records(for: range)
                    VStack(alignment: .leading, spacing: 16) {
                        Text("\(records.reduce(0) { $0 + value($1) }) \(metric.rawValue.lowercased())")
                            .font(.title2.weight(.semibold)).monospacedDigit()
                        Chart(records) { day in
                            BarMark(x: .value("Date", day.dateString), y: .value(metric.rawValue, value(day)))
                                .cornerRadius(3)
                        }
                        .chartXAxis {
                            AxisMarks(values: records.enumerated().compactMap { $0.offset % max(1, range.daysCount / 5) == 0 ? $0.element.dateString : nil }) {
                                if let date = $0.as(String.self) { AxisValueLabel { Text(date.suffix(5)) } }
                            }
                        }
                        .frame(height: 160)
                    }.padding(.vertical, 12)
                }
                Section("All time") {
                    LabeledContent("Words accepted", value: stats.totalWordsSaved.formatted())
                    LabeledContent("Acceptance rate", value: "\(stats.acceptanceRatePercentage)%")
                    LabeledContent("Estimated time saved at 40 words per minute", value: stats.estimatedTimeSavedFormatted)
                    LabeledContent("Current streak", value: "\(stats.currentStreakDays) days")
                }
                Section("Words by app") {
                    ForEach(stats.appWordsBreakdown.keys.sorted(), id: \.self) { app in
                        LabeledContent(app, value: (stats.appWordsBreakdown[app] ?? 0).formatted())
                    }
                }
            }.formStyle(.grouped)
        }
    }

    private func value(_ day: DayStatsRecord) -> Int {
        switch metric {
        case .words: day.wordsSaved
        case .completions: day.completionsAccepted
        case .characters: day.charactersSaved
        }
    }
}
