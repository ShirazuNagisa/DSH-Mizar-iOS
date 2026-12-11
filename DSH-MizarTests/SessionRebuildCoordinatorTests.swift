//
//  SessionRebuildCoordinatorTests.swift
//  DSH-MizarTests
//
//  The order the files page's rebuild runs in, and the two promises the page
//  makes about it: the completion count comes from what the read brought back,
//  and a second start while one is running does nothing.
//
//  The coordinator is tested rather than `AppModel` because the phase order is
//  the contract and the model's steps need a desktop behind them. The steps here
//  are scripted, so "did the page see .listing before its numbers" is an
//  assertion rather than a lucky ordering.
//

import Foundation
import Testing
@testable import DSH_Mizar

@MainActor
@Suite("Session rebuild")
struct SessionRebuildCoordinatorTests {
    /// A box rather than a captured local: the steps are `@MainActor` closures,
    /// so they may not mutate a local `var` of the test that schedules them.
    @MainActor
    final class Recorder {
        var phases: [AppModel.SessionRebuildProgress.Phase] = []
    }

    /// The phase each step must be running under, in the order they are called.
    /// Listing comes first, then preparation snapshots the active targets before
    /// any conversation body is read.
    @Test("a rebuild goes listing, preparing, rebuilding, finishing, done")
    func phasesInOrder() async throws {
        let coordinator = SessionRebuildCoordinator()
        let phases = Recorder()

        let run = coordinator.start(
            .init(
                preflight: {
                    phases.phases.append(coordinator.progress?.phase ?? .failed)
                    return true
                },
                list: {
                    phases.phases.append(coordinator.progress?.phase ?? .failed)
                    return 37
                },
                prepare: {
                    phases.phases.append(coordinator.progress?.phase ?? .failed)
                    return 37
                },
                rebuild: { report in
                    phases.phases.append(coordinator.progress?.phase ?? .failed)
                    report(12, 37, "dsh-mizar", nil)
                    report(37, 37, "dsh-mizar", nil)
                    return 37
                },
                finish: {
                    phases.phases.append(coordinator.progress?.phase ?? .failed)
                    return AppModel.MetadataReload(sessions: 37, conversations: 37, reached: true)
                },
            ),
        )

        #expect(run != nil)
        await run?.value

        #expect(phases.phases == [.listing, .listing, .preparing, .rebuilding, .finishing])
        #expect(coordinator.progress?.phase == .done)
    }

    /// The completed count is what the rebuild reports after durable commits,
    /// and the result carries the same completed count.
    @Test("the completion count comes from durable replacement progress")
    func completionCountComesFromTheRead() async throws {
        let coordinator = SessionRebuildCoordinator()

        let run = coordinator.start(
            .init(
                preflight: { true },
                list: { 9 },
                prepare: { 9 },
                rebuild: { report in
                    report(4, 9, "alpha", nil)
                    return 4
                },
                finish: {
                    AppModel.MetadataReload(sessions: 9, conversations: 4, reached: true)
                },
            ),
        )
        await run?.value

        #expect(coordinator.progress?.result?.sessions == 9)
        #expect(coordinator.progress?.completed == 4)
        #expect(coordinator.progress?.total == 9)
        #expect(coordinator.progress?.isRunning == false)
    }

    /// Leaving the page cannot start a second rebuild: two runs would compete
    /// for the same staged replacement targets.
    @Test("a second start while one is running is ignored")
    func secondStartIsIgnored() async throws {
        let coordinator = SessionRebuildCoordinator()
        let steps = SessionRebuildCoordinator.Steps(
            preflight: { true },
            list: { 3 },
            prepare: { 3 },
            rebuild: { _ in 0 },
            finish: { AppModel.MetadataReload(sessions: 3, conversations: 0, reached: true) },
        )

        let first = coordinator.start(steps)
        let startedAt = coordinator.progress?.startedAt
        let second = coordinator.start(steps)

        #expect(first != nil)
        #expect(second == nil)
        #expect(coordinator.progress?.startedAt == startedAt)
        #expect(coordinator.progress?.phase == .listing)

        await first?.value
        #expect(coordinator.progress?.phase == .done)
    }

    /// A list the computer did not answer never reaches preparation or rebuild.
    /// The phone's stored pages are the only answer an offline operator has.
    @Test("an unanswered list aborts before preparation")
    func unansweredListKeepsWhatIsStored() async throws {
        let coordinator = SessionRebuildCoordinator()
        let called = Recorder()

        let run = coordinator.start(
            .init(
                preflight: { false },
                list: {
                    called.phases.append(.listing)
                    return 1
                },
                prepare: {
                    called.phases.append(.preparing)
                    return 1
                },
                rebuild: { report in
                    called.phases.append(.rebuilding)
                    report(1, 1, nil, nil)
                    return 1
                },
                finish: {
                    called.phases.append(.finishing)
                    return AppModel.MetadataReload(sessions: 0, conversations: 0, reached: true)
                },
            ),
        )
        await run?.value

        #expect(called.phases.isEmpty, "the rebuild touched work after preflight failed")
        #expect(coordinator.progress?.phase == .failed)
        #expect(coordinator.progress?.isRunning == false)
        #expect(coordinator.progress?.failure != nil)
    }

    @Test("the total is the captured active target count")
    func totalComesFromPreparation() async throws {
        let coordinator = SessionRebuildCoordinator()

        let run = coordinator.start(
            .init(
                preflight: { true },
                list: { 9 },
                prepare: { 4 },
                rebuild: { report in
                    report(2, 4, "alpha", nil)
                    return 2
                },
                finish: {
                    AppModel.MetadataReload(sessions: 9, conversations: 2, reached: true)
                },
            ),
        )
        await run?.value

        #expect(coordinator.progress?.total == 4)
        #expect(coordinator.progress?.completed == 2)
        #expect(coordinator.progress?.phase == .done)
    }

    @Test("a reported failure settles failed even when finish reached")
    func reportedFailureWinsOverReached() async throws {
        let coordinator = SessionRebuildCoordinator()

        let run = coordinator.start(
            .init(
                preflight: { true },
                list: { 2 },
                prepare: { 2 },
                rebuild: { report in
                    report(1, 2, "alpha", "page failed; saved copy kept")
                    return 1
                },
                finish: {
                    AppModel.MetadataReload(sessions: 2, conversations: 1, reached: true)
                },
            ),
        )
        await run?.value

        #expect(coordinator.progress?.phase == .failed)
        #expect(coordinator.progress?.completed == 1)
        #expect(coordinator.progress?.failure == "page failed; saved copy kept")
    }

    /// A computer that stops answering ends the run as failed and keeps the
    /// count it did finish -- that number is what the page offers to preserve.
    @Test("a run the computer did not answer ends failed with its count kept")
    func failureKeepsTheCount() async throws {
        let coordinator = SessionRebuildCoordinator()

        let run = coordinator.start(
            .init(
                preflight: { true },
                list: { 5 },
                prepare: { 5 },
                rebuild: { report in
                    report(2, 5, "beta", nil)
                    return 2
                },
                finish: {
                    AppModel.MetadataReload(sessions: 5, conversations: 2, reached: false)
                },
            ),
        )
        await run?.value

        #expect(coordinator.progress?.phase == .failed)
        #expect(coordinator.progress?.completed == 2)
        #expect(coordinator.progress?.failure != nil)
    }
}
