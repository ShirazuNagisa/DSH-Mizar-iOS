//
//  SessionRebuildStatusView.swift
//  DSH-Mizar
//
//  One rebuild of the local session data, as the files page draws it.
//
//  This used to be a sheet with a spinner. The rebuild keeps saved pages
//  readable while each conversation is staged, commits each successful page
//  after it completes, and leaves a failed session's existing pages unchanged.
//  Over a relay that takes minutes, the page also needs to say how much is left.
//
//  A leaf view on purpose -- one value in, no model, no environment -- for two
//  reasons that point the same way. The snapshot suite can render its three
//  states without an app launch (`docs/snapshots.md`), and leaving the page is
//  safe: the view is thrown away with the page while the run lives in
//  `AppModel`. Coming back draws the same run from the same value.
//

import SwiftUI

/// A running, finished or failed rebuild.
struct SessionRebuildStatusView: View {
    /// The run to draw.
    let progress: AppModel.SessionRebuildProgress
    /// A fixed clock for a snapshot. `nil` ticks with the page -- an elapsed
    /// time that only moves when the next session finishes sits on a number
    /// that is wrong.
    var now: Date?
    /// Closes the settings sheet.
    var onDone: (() -> Void)?
    /// Starts another rebuild after a failure.
    var onRetry: (() -> Void)?

    var body: some View {
        Group {
            if let now {
                content(at: now)
            } else {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    content(at: context.date)
                }
            }
        }
    }

    @ViewBuilder
    private func content(at instant: Date) -> some View {
        switch progress.phase {
        case .preparing, .listing, .rebuilding, .finishing:
            running(at: instant)
        case .done:
            done
        case .failed:
            failed
        }
    }

    // MARK: - Running

    private func running(at instant: Date) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            Text("Rebuilding local session data")
                .font(.headline)
            SessionRebuildProgressBar(fraction: progress.fraction)
                .frame(height: 6)
            phaseText
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("settings.sessions.phase")
            countText(at: instant)
                .font(.footnote)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("settings.sessions.count")
        }
        .padding(.vertical, Theme.Space.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        // The container is the progress element: the bar and the two lines are
        // its children, not three separate facts for VoiceOver.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings.sessions.progress")
    }

    /// What the pass is doing, in one line.
    @ViewBuilder
    private var phaseText: some View {
        switch progress.phase {
        case .preparing:
            Text("Preparing a safe rebuild")
        case .listing:
            Text("Reading the session list")
        case .rebuilding:
            if let title = progress.currentTitle, !title.isEmpty {
                Text("Rebuilding conversation pages \(progress.completed)/\(progress.total) · \(title)")
                    .lineLimit(1)
            } else {
                Text("Rebuilding conversation pages \(progress.completed)/\(progress.total)")
            }
        case .finishing:
            Text("Saving completed conversation pages")
        case .done, .failed:
            EmptyView()
        }
    }

    /// "12/37 · 18 s elapsed".
    ///
    /// Seconds under a minute, minutes above it, matching `spellDuration`'s
    /// coarseness -- but built from localised whole phrases so the snapshot's
    /// pinned locale decides every word of it.
    private func countText(at instant: Date) -> Text {
        let seconds = max(
            0,
            Int((progress.finishedAt ?? instant).timeIntervalSince(progress.startedAt).rounded()),
        )
        if seconds < 60 {
            return Text("\(progress.completed)/\(progress.total) · \(seconds) s elapsed")
        }
        return Text("\(progress.completed)/\(progress.total) · \(seconds / 60) min \(seconds % 60) s elapsed")
    }

    // MARK: - Done

    private var done: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            Text("\(successfulConversations) conversations rebuilt")
                .font(.headline)
                .accessibilityIdentifier("settings.sessions.done")
            Text("The updated conversations are available offline.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Leave this page") { onDone?() }
                .font(.callout)
                .accessibilityIdentifier("settings.sessions.exit")
        }
        .padding(.vertical, Theme.Space.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Failed

    private var failed: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            Text(progress.failure ?? String(localized: "The rebuild could not finish."))
                .font(.footnote)
                .foregroundStyle(Theme.failed)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("settings.sessions.failed")
            Text("\(successfulConversations) conversations rebuilt. Your saved copies are still available.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Theme.Space.xl) {
                Button("Retry") { onRetry?() }
                    .accessibilityIdentifier("settings.sessions.retry")
                Button("Leave this page") { onDone?() }
                    .accessibilityIdentifier("settings.sessions.exit")
            }
            .font(.callout)
        }
        .padding(.vertical, Theme.Space.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Conversations successfully saved by this run.
    private var successfulConversations: Int {
        progress.result?.conversations ?? progress.completed
    }
}

// MARK: - Bar

/// The rebuild's bar.
///
/// Drawn rather than `ProgressView(value:)`: this view is rendered by the
/// snapshot suite with `ImageRenderer`, which photographs UIKit-backed
/// controls as an empty rectangle (`docs/snapshots.md`, "What can and cannot be
/// snapshotted"). A bar that is blank in its own reference is not coverage.
private struct SessionRebuildProgressBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.18))
                Capsule()
                    .fill(Theme.accentText)
                    .frame(width: max(0, min(1, fraction)) * proxy.size.width)
            }
        }
        .accessibilityHidden(true)
    }
}
