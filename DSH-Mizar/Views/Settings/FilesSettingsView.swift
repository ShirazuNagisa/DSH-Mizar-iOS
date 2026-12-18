//
//  FilesSettingsView.swift
//  DSH-Mizar
//
//  What this phone keeps, and the two ways to get the space and the staleness
//  back.
//
//  Two different kinds of stored data live behind this one shelf, and they are
//  kept apart on purpose. The file cache is a copy: nothing in the app depends
//  on it, every file can be read from the computer again, so clearing it needs
//  no confirmation. The session data is the list of conversations and the pages
//  behind them: the current pages stay readable while staged replacements are
//  fetched, and each session commits only after its page succeeds.
//
//  A cache the operator cannot see is a cache they cannot trust: the numbers are
//  here so "why is the app 300 MB" has an answer on the screen, and the buttons
//  are here because the answer to that question should be one tap away.
//

import MizarKit
import SwiftUI

struct FilesSettingsView: View {
    @Environment(AppModel.self) private var model
    /// Closes the settings sheet this page was pushed in.
    var onDone: (() -> Void)?
    /// The preview cache. Optional because the snapshot suite renders settings
    /// views without the shell's environment around them.
    @Environment(PreviewCenter.self) private var preview: PreviewCenter?

    /// Bumped after the cache is cleared, so the tap has a haptic to play on.
    @State private var mizarSuccess = false
    /// Whether the safe rebuild confirmation is up.
    @State private var confirmingSessionRebuild = false
    /// What the on-device storage bar is showing.
    @State private var storage = SettingsStorageBreakdown.empty

    var body: some View {
        SettingsPage(title: "Files & Cache", onDone: onDone) {
            List {
                Section {
                    SettingsStorageBar(breakdown: storage)
                } header: {
                    SettingsSectionHeader("Storage")
                }
                filesSection
                sessionDataSection
            }
            .appleSettingsListStyle(enabled: true)
            .task { await refreshStorage() }
        }
    }

    // MARK: - 文件

    private var filesSection: some View {
        Section {
            LabeledContent {
                Text(cacheSummary)
                    .monospacedDigit()
                    .accessibilityIdentifier("settings.files.size")
            } label: {
                SettingsRowLabel("Previewed files and pictures", systemImage: "doc.text.magnifyingglass")
            }

            Button(role: .destructive) {
                Task {
                    await preview?.clearCache()
                    await refreshStorage()
                    mizarSuccess = true
                }
            } label: {
                Label("Clear cached files", systemImage: "trash")
            }
            .disabled((preview?.cacheFiles ?? 0) == 0)
            .accessibilityIdentifier("settings.files.clear")
            .mizarFeedback(.success, trigger: mizarSuccess)
        } header: {
            SettingsSectionHeader("Files")
        } footer: {
            SettingsFootnote(
                apple: "Frees space used by cached files.",
                classic: String(
                    localized: "Files the model delivered, and pictures shown in answers, are kept on this phone so a second look does not send them again — and so they survive losing the computer. Clearing them frees the space; the next look reads them from the computer.",
                ),
            )
        }
    }

    /// What the cache holds, as one line.
    private var cacheSummary: String {
        let files = preview?.cacheFiles ?? 0
        guard files > 0 else { return String(localized: "Empty") }
        let bytes = preview?.cacheBytes ?? 0
        return String(format: String(localized: "%lld files · %@"), files, Self.size(bytes))
    }

    /// A byte count, the way the log export says it.
    ///
    /// - Parameter bytes: how many bytes.
    /// - Returns: a short human figure.
    static func size(_ bytes: Int) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(bytes))
    }

    // MARK: - 会话数据

    /// Rebuild the phone's stored sessions in place from the computer.
    ///
    /// The current pages stay readable while the model fetches staged
    /// replacements. Each session's successful page replaces its saved copy only
    /// after that page completes; a failed page leaves that session's existing
    /// copy unchanged.
    ///
    /// This is the button the guide's refresh step does by itself, made
    /// available afterwards: an operator whose list or conversation pages have
    /// drifted from what the computer says should not have to walk the guide
    /// again to make the phone agree with it. Unlike the guide's refresh, this
    /// one rebuilds every conversation page, not just the one that is open.
    ///
    /// The rebuild itself belongs to the model, so the progress stays on this
    /// page -- and survives leaving it. What the page does is draw the run and
    /// refuse a second tap while one is going.
    private var sessionDataSection: some View {
        Section {
            Button {
                confirmingSessionRebuild = true
            } label: {
                HStack(spacing: 8) {
                    Label("Rebuild local session data", systemImage: "arrow.triangle.2.circlepath")
                    Spacer(minLength: 4)
                    if rebuild?.isRunning == true {
                        ProgressView().controlSize(.small)
                    }
                }
            }
            .disabled(rebuild?.isRunning == true)
            .accessibilityIdentifier("settings.sessions.rebuild")

            if let rebuild {
                SessionRebuildStatusView(
                    progress: rebuild,
                    onDone: onDone,
                    onRetry: { model.rebuildLocalSessionData() },
                )
                .listRowSeparator(.hidden)
            }
        } header: {
            SettingsSectionHeader("Session data")
        } footer: {
            SettingsFootnote(
                apple: "Re-syncs local sessions from your computer.",
                classic: String(
                    localized: "Current conversation copies stay readable while rebuilding. Successful pages replace their saved copy only after completion; failed pages keep their existing copy. Nothing on your computer changes.",
                ),
            )
        }
        .confirmationDialog(
            Text("Rebuild local session data"),
            isPresented: $confirmingSessionRebuild,
            titleVisibility: .visible,
        ) {
            Button("Rebuild") {
                model.rebuildLocalSessionData()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Current conversation copies stay readable while rebuilding. Successful pages replace their saved copy only after completion; failed pages keep their existing copy. Nothing on your computer changes.")
        }
    }

    /// The rebuild the model is running, or the last one it ran.
    ///
    /// Read through the model in ``body`` rather than copied into `@State`: the
    /// run outlives this page, so the page must not be the thing holding it.
    private var rebuild: AppModel.SessionRebuildProgress? {
        model.sessionRebuild
    }

    /// Refresh the storage figures off the main render path.
    private func refreshStorage() async {
        await preview?.refreshCacheUsage()
        let previewBytes = Int64(preview?.cacheBytes ?? 0)
        let localAgentBytes = max(0, model.localAgent.storedByteCount ?? 0)
        storage = await Task.detached(priority: .utility) {
            SettingsStorageBreakdown.measureDisk(
                previewBytes: previewBytes,
                localAgentBytes: localAgentBytes,
            )
        }.value
    }
}

// MARK: - Storage bar

/// The four things this phone keeps on disk, in bytes.
struct SettingsStorageBreakdown: Equatable, Sendable {
    var previewBytes: Int64
    var localAgentBytes: Int64
    var sessionsBytes: Int64
    var logsBytes: Int64

    static let empty = SettingsStorageBreakdown(
        previewBytes: 0,
        localAgentBytes: 0,
        sessionsBytes: 0,
        logsBytes: 0,
    )

    var totalBytes: Int64 {
        previewBytes + localAgentBytes + sessionsBytes + logsBytes
    }

    var segments: [SettingsStorageSegment] {
        [
            SettingsStorageSegment(
                id: "preview",
                title: "Preview cache",
                bytes: max(0, previewBytes),
                color: .blue,
            ),
            SettingsStorageSegment(
                id: "agent",
                title: "On-Device Agent",
                bytes: max(0, localAgentBytes),
                color: .indigo,
            ),
            SettingsStorageSegment(
                id: "sessions",
                title: "Local sessions",
                bytes: max(0, sessionsBytes),
                color: .teal,
            ),
            SettingsStorageSegment(
                id: "logs",
                title: "Logs",
                bytes: max(0, logsBytes),
                color: .orange,
            ),
        ]
    }

    /// Measure the directories this phone owns. Every file-system read is
    /// optional and bounded to the app's own folders, so a simulator or test
    /// process with none of them simply gets zeroes.
    static func measureDisk(previewBytes: Int64, localAgentBytes: Int64) -> SettingsStorageBreakdown {
        let fileManager = FileManager.default
        let support = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
        ).first
        let sessions = support?.appendingPathComponent("MizarConversations", isDirectory: true)
        let logs = support?.appendingPathComponent("DSH-Mizar", isDirectory: true)
        return SettingsStorageBreakdown(
            previewBytes: max(0, previewBytes),
            localAgentBytes: max(0, localAgentBytes),
            sessionsBytes: directoryBytes(sessions, fileManager: fileManager),
            logsBytes: directoryBytes(logs, fileManager: fileManager),
        )
    }

    static func directoryBytes(_ url: URL?, fileManager: FileManager = .default) -> Int64 {
        guard let url, fileManager.fileExists(atPath: url.path) else { return 0 }
        guard let enumerator = fileManager.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(
                forKeys: [.isRegularFileKey, .fileSizeKey],
            ), values.isRegularFile == true else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }
}

struct SettingsStorageSegment: Identifiable, Equatable {
    let id: String
    let title: LocalizedStringKey
    let bytes: Int64
    let color: Color
}

/// iOS Settings' storage bar: one proportional rounded track, a total above
/// it, and a two-column colour-dot legend below.
struct SettingsStorageBar: View {
    let breakdown: SettingsStorageBreakdown

    init(breakdown: SettingsStorageBreakdown = .empty) {
        self.breakdown = breakdown
    }

    private var segments: [SettingsStorageSegment] {
        breakdown.segments
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Total")
                    .font(.headline)
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                Text(FilesSettingsView.size(Int(breakdown.totalBytes)))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("settings.files.storageTotal")
            }

            GeometryReader { proxy in
                let visible = segments.filter { $0.bytes > 0 }
                let total = max(1, breakdown.totalBytes)
                let separators = CGFloat(max(0, visible.count - 1)) * 2
                let available = max(0, proxy.size.width - separators)
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(0.08))
                    HStack(spacing: 2) {
                        ForEach(visible) { segment in
                            let fraction = Double(segment.bytes) / Double(total)
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(segment.color)
                                .frame(width: max(2, available * CGFloat(fraction)))
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
            }
            .frame(height: 14)

            LazyVGrid(
                columns: [
                    GridItem(.flexible(minimum: 96), spacing: 12, alignment: .leading),
                    GridItem(.flexible(minimum: 96), spacing: 12, alignment: .leading),
                ],
                alignment: .leading,
                spacing: 8,
            ) {
                ForEach(segments) { segment in
                    HStack(spacing: 6) {
                        Circle()
                            .fill(segment.color)
                            .frame(width: 7, height: 7)
                        Text(segment.title)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        Spacer(minLength: 4)
                        Text(FilesSettingsView.size(Int(segment.bytes)))
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityIdentifier("settings.files.storageBar")
    }
}
