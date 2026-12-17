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
    @AppStorage(ComposerStyle.storageKey) private var designStyle: ComposerStyle = .appleDesign

    var body: some View {
        SettingsPage(title: "Files & Cache", onDone: onDone) {
            List {
                if designStyle == .appleDesign {
                    SettingsFeatureHeader(topic: .files)
                }
                filesSection
                sessionDataSection
            }
            .task { await preview?.refreshCacheUsage() }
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
                apple: "Cached files stay on this phone so a second look is local. Clearing them frees space.",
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
                apple: "Current copies stay readable. A page is replaced only after it succeeds. Nothing on your computer changes.",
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
}
