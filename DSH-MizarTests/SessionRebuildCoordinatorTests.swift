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
    /// Listing comes first: the clear is only safe once the computer has proved
    /// it can list what the rebuild is going to put back.
    @Test("a rebuild goes listing, clearing, rebuilding, finishing, done")
    func phasesInOrder() async throws {
        let coordinator = SessionRebuildCoordinator()
        let phases = Recorder()

        let run = coordinator.start(
            .init(
                preflight: {
                    phases.phases.append(coordinator.progress?.phase ?? .failed)
                    return true
                },
                clear: { phases.phases.append(coordinator.progress?.phase ?? .failed) },
                list: {
                    phases.phases.append(coordinator.progress?.phase ?? .failed)
                    return 37
                },
                rebuild: { report in
                    phases.phases.append(coordinator.progress?.phase ?? .failed)
                    report(12, 37, "dsh-mizar")
                    report(37, 37, "dsh-mizar")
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

        #expect(phases.phases == [.listing, .clearing, .clearing, .rebuilding, .finishing])
        #expect(coordinator.progress?.phase == .done)
    }

    /// "已重建 N 个会话" is N sessions as the read counted them, not how many
    /// conversation pages this run happened to fetch.
    @Test("the completion count is the session count the reload brought back")
    func completionCountComesFromTheRead() async throws {
        let coordinator = SessionRebuildCoordinator()

        let run = coordinator.start(
            .init(
                preflight: { true },
                clear: {},
                list: { 9 },
                rebuild: { report in
                    report(4, 9, "alpha")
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

    /// Leaving the page cannot start a second rebuild: the first one's clearing
    /// would delete the second one's answers.
    @Test("a second start while one is running is ignored")
    func secondStartIsIgnored() async throws {
        let coordinator = SessionRebuildCoordinator()
        let steps = SessionRebuildCoordinator.Steps(
            preflight: { true },
            clear: {},
            list: { 3 },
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

    /// A list the computer did not answer never reaches the clear. This is the
    /// whole point of the preflight: the phone's stored pages are the only
    /// answer an offline operator has, and a rebuild that cannot see the
    /// computer has nothing to put back.
    @Test("an unanswered list aborts before anything is cleared")
    func unansweredListKeepsWhatIsStored() async throws {
        let coordinator = SessionRebuildCoordinator()
        let cleared = Recorder()

        let run = coordinator.start(
            .init(
                preflight: { false },
                clear: { cleared.phases.append(.clearing) },
                list: {
                    cleared.phases.append(.listing)
                    return 1
                },
                rebuild: { report in
                    cleared.phases.append(.rebuilding)
                    report(1, 1, nil)
                    return 1
                },
                finish: {
                    cleared.phases.append(.finishing)
                    return AppModel.MetadataReload(sessions: 0, conversations: 0, reached: true)
                },
            ),
        )
        await run?.value

        #expect(cleared.phases.isEmpty, "the rebuild cleared data it could not replace")
        #expect(coordinator.progress?.phase == .failed)
        #expect(coordinator.progress?.isRunning == false)
        #expect(coordinator.progress?.failure != nil)
    }

    /// A computer that stops answering ends the run as failed and keeps the
    /// count it did finish -- that number is what the page offers to preserve.
    @Test("a run the computer did not answer ends failed with its count kept")
    func failureKeepsTheCount() async throws {
        let coordinator = SessionRebuildCoordinator()

        let run = coordinator.start(
            .init(
                preflight: { true },
                clear: {},
                list: { 5 },
                rebuild: { report in
                    report(2, 5, "beta")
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
