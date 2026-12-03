//
//  SessionRebuildStatusSnapshotTests.swift
//  DSH-MizarTests
//
//  The files page's rebuild in its three states: running, done, failed.
//
//  These are the copy and layout the settings screen shows instead of a sheet,
//  and the states are what the page can say. The view takes its clock as a
//  value, so "8 s elapsed" is an assertion rather than whatever the wall clock
//  said while the renderer ran.
//

import Foundation
import SwiftUI
import Testing
@testable import DSH_Mizar

@MainActor
struct SessionRebuildStatusSnapshotTests {
    private static let startedAt = Date(timeIntervalSince1970: 1_780_000_000)

    /// A run at the moment the test wants it drawn.
    private static func progress(
        phase: AppModel.SessionRebuildProgress.Phase,
        completed: Int = 0,
        total: Int = 0,
        currentTitle: String? = nil,
        result: AppModel.MetadataReload? = nil,
        failure: String? = nil,
    ) -> AppModel.SessionRebuildProgress {
        AppModel.SessionRebuildProgress(
            phase: phase,
            completed: completed,
            total: total,
            currentTitle: currentTitle,
            startedAt: startedAt,
            finishedAt: phase.isRunning ? nil : startedAt.addingTimeInterval(8),
            result: result,
            failure: failure,
        )
    }

    @Test
    func rebuilding() throws {
        let snapshot = try SnapshotHarness.assertSnapshot(
            of: SessionRebuildStatusView(
                progress: Self.progress(
                    phase: .rebuilding,
                    completed: 12,
                    total: 37,
                    currentTitle: "dsh-mizar",
                ),
                now: Self.startedAt.addingTimeInterval(8),
            )
            .padding(16),
            named: "SessionRebuildStatus-rebuilding",
            size: CGSize(width: 360, height: 132),
        )

        #expect(snapshot.pixelWidth == 720)
        #expect(snapshot.pixelHeight == 264)
    }

    @Test
    func done() throws {
        let snapshot = try SnapshotHarness.assertSnapshot(
            of: SessionRebuildStatusView(
                progress: Self.progress(
                    phase: .done,
                    completed: 37,
                    total: 37,
                    result: AppModel.MetadataReload(sessions: 37, conversations: 37, reached: true),
                ),
                now: Self.startedAt.addingTimeInterval(8),
            )
            .padding(16),
            named: "SessionRebuildStatus-done",
            size: CGSize(width: 360, height: 132),
        )

        #expect(snapshot.pixelWidth == 720)
        #expect(snapshot.pixelHeight == 264)
    }

    @Test
    func failed() throws {
        let snapshot = try SnapshotHarness.assertSnapshot(
            of: SessionRebuildStatusView(
                progress: Self.progress(
                    phase: .failed,
                    completed: 12,
                    total: 37,
                    result: AppModel.MetadataReload(sessions: 37, conversations: 12, reached: false),
                    failure: "Your computer did not answer.",
                ),
                now: Self.startedAt.addingTimeInterval(8),
            )
            .padding(16),
            named: "SessionRebuildStatus-failed",
            size: CGSize(width: 360, height: 132),
        )

        #expect(snapshot.pixelWidth == 720)
        #expect(snapshot.pixelHeight == 264)
    }
}
