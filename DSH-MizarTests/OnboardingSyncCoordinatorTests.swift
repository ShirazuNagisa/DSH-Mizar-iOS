import Foundation
import MizarKit
import Testing
@testable import DSH_Mizar

@MainActor
@Suite("Onboarding sync coordinator")
struct OnboardingSyncCoordinatorTests {
    @Test("host discovery selects the first connected recognized engine")
    func discoverySelectsHostDefaultEngine() throws {
        let data = Data(#"""
        {
          "hostId": "canonical-host",
          "engines": [
            {"id": "unrecognized", "connected": true},
            {"id": "dsh", "connected": false},
            {"id": "codex", "connected": true},
            {"id": "claude", "connected": true}
          ]
        }
        """#.utf8)
        let info = try JSONDecoder().decode(BootstrapHostInfo.self, from: data)

        #expect(
            OnboardingBootstrapTransport.defaultDiscoveredAgentId(in: info)
                == "codex",
        )
    }

    @Test("frozen incoming order selects Alpha even when Zulu finishes first and a recheck renames Alpha")
    func frozenIncomingOrderBeatsCompletionAndNames() async throws {
        let server = try officialServer("account-1")
        // The visible names deliberately sort in the opposite order. The
        // authoritative directory order is Alpha then Zulu, and that order is
        // what the first run must freeze.
        let alpha = try candidate(
            server: server,
            device: "desktop-alpha",
            host: "host-alpha",
            name: "Zulu Desk",
        )
        let zulu = try candidate(
            server: server,
            device: "desktop-zulu",
            host: "host-zulu",
            name: "Alpha Desk",
        )
        let releaseAlpha = TestSignal()
        let rosterCalls = CallCounter()
        let coordinator = makeCoordinator()

        coordinator.start(
            OnboardingSyncCoordinator.Input(
                server: server,
                readRoster: {
                    if await rosterCalls.next() == 1 {
                        return .complete([alpha, zulu])
                    }
                    // The recheck returns the rows in the opposite order and
                    // refreshes Alpha back to "no proven default yet".
                    let refreshedAlpha = OnboardingSyncCoordinator.Candidate(
                        server: alpha.server,
                        directoryDeviceId: alpha.directoryDeviceId,
                        displayName: "Renamed Alpha",
                        platform: alpha.platform,
                        deviceKind: alpha.deviceKind,
                        expectedHostId: alpha.expectedHostId,
                        expectedAgentId: nil,
                        online: alpha.online,
                        revoked: alpha.revoked,
                        required: alpha.required,
                        source: alpha.source,
                    )
                    return .complete([zulu, refreshedAlpha])
                },
                readAgent: { readCandidate in
                    if readCandidate.id == zulu.id {
                        return .snapshot(snapshot(candidate: readCandidate))
                    }
                    await releaseAlpha.wait()
                    return .snapshot(snapshot(candidate: readCandidate))
                },
            ),
        )

        // Zulu's read returns before the coordinator commits it. Sleep so that
        // commit can run while Alpha stays suspended. Neither completion order
        // nor the visible names may move Alpha off the frozen first slot.
        var zuluStage: OnboardingSyncCoordinator.Stage?
        for _ in 0..<40 {
            zuluStage = coordinator.devices.first(where: { $0.id == zulu.id })?.stage
            if zuluStage == .ready { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(zuluStage == .ready)
        #expect(coordinator.devices.first { $0.id == alpha.id }?.stage != .ready)

        await releaseAlpha.open()
        await coordinator.waitForCurrentRun()

        #expect(coordinator.devices.map(\.id) == [alpha.id, zulu.id])
        #expect(coordinator.firstCandidateID == alpha.id)
        #expect(coordinator.firstCandidate?.directoryDeviceId == "desktop-alpha")
        let firstScreen = await coordinator.firstScreenForEntry()
        #expect(firstScreen?.candidateID == alpha.id)
        #expect(firstScreen?.snapshot.scope.hostId == "agi-host-desktop-alpha")

        // A recheck in reverse order, with Alpha renamed and refreshed, must
        // keep the frozen order and the same exact selection.
        coordinator.retryAll()
        await coordinator.waitForCurrentRun()

        let rosterCount = await rosterCalls.count
        #expect(rosterCount == 2)
        #expect(coordinator.devices.map(\.id) == [alpha.id, zulu.id])
        #expect(coordinator.firstCandidateID == alpha.id)
        #expect(coordinator.firstCandidate?.directoryDeviceId == "desktop-alpha")
        let recheckedScreen = await coordinator.firstScreenForEntry()
        #expect(recheckedScreen?.candidateID == alpha.id)
        #expect(recheckedScreen?.snapshot.scope.hostId == "agi-host-desktop-alpha")
    }

    @Test("stable natural ordering is frozen while roster rechecks update rows")
    func stableOrdering() async throws {
        let server = try officialServer("account-1")
        let ten = try candidate(
            server: server,
            device: "device-10",
            host: "host-10",
            name: "Desk 10",
        )
        let twoA = try candidate(
            server: server,
            device: "device-2a",
            host: "host-2a",
            name: "desk 2",
        )
        let twoB = try candidate(
            server: server,
            device: "device-2b",
            host: "host-2b",
            name: "Desk 2",
        )
        let rosterCalls = CallCounter()
        let coordinator = makeCoordinator()
        let input = OnboardingSyncCoordinator.Input(
            server: server,
            readRoster: {
                if await rosterCalls.next() == 1 {
                    return .complete([ten, twoB, twoA])
                }
                let renamedTen = OnboardingSyncCoordinator.Candidate(
                    server: ten.server,
                    directoryDeviceId: ten.directoryDeviceId,
                    displayName: "Alpha",
                    platform: ten.platform,
                    deviceKind: ten.deviceKind,
                    expectedHostId: ten.expectedHostId,
                    expectedAgentId: ten.expectedAgentId,
                    online: ten.online,
                    revoked: ten.revoked,
                    required: ten.required,
                    source: ten.source,
                )
                return .complete(Array([ten, twoA, twoB].map {
                    $0.id == renamedTen.id ? renamedTen : $0
                }.reversed()))
            },
            readAgent: { candidate in
                .snapshot(snapshot(candidate: candidate))
            },
        )

        coordinator.start(input)
        await coordinator.waitForCurrentRun()

        // The first authoritative roster freezes its own order; visible names
        // never sort it.
        #expect(coordinator.devices.map(\.id) == [ten.id, twoB.id, twoA.id])
        #expect(coordinator.canContinue)
        #expect(coordinator.firstCandidate?.directoryDeviceId == ten.directoryDeviceId)

        let frozen = coordinator.devices.map(\.id)
        coordinator.retryAll()
        await coordinator.waitForCurrentRun()

        let rosterCount = await rosterCalls.count
        #expect(rosterCount == 2)
        // The recheck is reversed and Desk 10 is renamed "Alpha": neither may
        // move a frozen row.
        #expect(coordinator.devices.map(\.id) == frozen)
        #expect(coordinator.devices.first?.candidate.displayName == "Alpha")
        #expect(coordinator.firstCandidate?.directoryDeviceId == ten.directoryDeviceId)
    }

    @Test("a complete zero roster and a failed roster remain different pages")
    func emptyAndFailure() async throws {
        let server = try officialServer("account-1")
        let empty = makeCoordinator()
        empty.start(
            OnboardingSyncCoordinator.Input(
                server: server,
                readRoster: { .complete([]) },
                readAgent: { _ in
                    Issue.record("an empty roster must not open a connection")
                    return .failure(.unavailable)
                },
            ),
        )
        await empty.waitForCurrentRun()

        #expect(empty.isRosterEmpty)
        #expect(!empty.canContinue)
        #expect(empty.progress.total == 0)

        let failed = makeCoordinator()
        failed.start(
            OnboardingSyncCoordinator.Input(
                server: server,
                readRoster: { .failed(.timedOut) },
                readAgent: { _ in
                    Issue.record("a failed roster must not open a connection")
                    return .failure(.unavailable)
                },
            ),
        )
        await failed.waitForCurrentRun()

        #expect(!failed.isRosterEmpty)
        #expect(failed.rosterObservation == .failed)
        #expect(failed.rosterProblem == .timedOut)
        #expect(failed.page == .blocked)
        #expect(!failed.canContinue)
    }

    @Test("a known official row omitted by a later list is retained and blocks fresh completion")
    func omissionRetainsKnownRow() async throws {
        let server = try officialServer("account-1")
        let alpha = try candidate(
            server: server,
            device: "device-a",
            host: "host-a",
            name: "Alpha",
        )
        let beta = try candidate(
            server: server,
            device: "device-b",
            host: "host-b",
            name: "Beta",
        )
        let rosterCalls = CallCounter()
        let coordinator = makeCoordinator()
        let input = OnboardingSyncCoordinator.Input(
            server: server,
            readRoster: {
                if await rosterCalls.next() == 1 {
                    return .complete([alpha, beta])
                }
                return .complete([beta])
            },
            readAgent: { candidate in
                if candidate.id == alpha.id {
                    return .failure(.unavailable)
                }
                return .snapshot(snapshot(candidate: candidate))
            },
        )

        coordinator.start(input)
        await coordinator.waitForCurrentRun()
        coordinator.retryAll()
        await coordinator.waitForCurrentRun()

        #expect(coordinator.devices.map(\.candidate.directoryDeviceId) == [
            "device-a",
            "device-b",
        ])
        #expect(coordinator.devices.first?.stage == .offline)
        #expect(!coordinator.completionEligible)
        #expect(!coordinator.canContinue)
    }

    @Test("absence, explicit removal and a true zero roster stay distinct")
    func absentRemovalAndZero() async throws {
        let server = try officialServer("account-1")
        let member = try candidate(
            server: server,
            device: "device-a",
            host: "host-a",
            name: "Studio",
        )
        let removal = OnboardingSyncCoordinator.Candidate(
            server: server,
            directoryDeviceId: member.directoryDeviceId,
            displayName: member.displayName,
            platform: member.platform,
            deviceKind: member.deviceKind,
            expectedHostId: nil,
            expectedAgentId: member.expectedAgentId,
            online: false,
            revoked: false,
            required: true,
            source: .officialDirectory,
            authoritativeRemoval: true,
        )
        let rosterCalls = CallCounter()
        let coordinator = makeCoordinator()
        let input = OnboardingSyncCoordinator.Input(
            server: server,
            readRoster: {
                switch await rosterCalls.next() {
                case 1: .complete([member])
                case 2: .complete([])
                case 3: .complete([removal])
                default: .complete([])
                }
            },
            readAgent: { candidate in
                .snapshot(snapshot(candidate: candidate))
            },
        )

        coordinator.start(input)
        await coordinator.waitForCurrentRun()
        #expect(coordinator.canContinue)

        coordinator.retryAll()
        await coordinator.waitForCurrentRun()
        #expect(coordinator.devices.map(\.candidate.directoryDeviceId) == ["device-a"])
        #expect(coordinator.devices.first?.stage == .offline)
        #expect(!coordinator.isRosterEmpty)
        #expect(coordinator.canContinue)

        coordinator.retryAll()
        await coordinator.waitForCurrentRun()
        #expect(coordinator.devices.isEmpty)
        #expect(!coordinator.completionEligible)
        #expect(!coordinator.isRosterEmpty)
        #expect(!coordinator.canContinue)

        coordinator.retryAll()
        await coordinator.waitForCurrentRun()
        #expect(coordinator.devices.isEmpty)
        #expect(coordinator.completionEligible)
        #expect(coordinator.isRosterEmpty)
        #expect(!coordinator.canContinue)

        let fresh = makeCoordinator()
        fresh.start(
            OnboardingSyncCoordinator.Input(
                server: server,
                readRoster: { .complete([]) },
                readAgent: { _ in .failure(.unavailable) },
            ),
        )
        await fresh.waitForCurrentRun()
        #expect(fresh.isRosterEmpty)
    }

    @Test("a latched completion still blocks when a required row is revoked")
    func revocationBlocksLatchedCompletion() async throws {
        let server = try officialServer("account-1")
        let alpha = try candidate(
            server: server,
            device: "device-a",
            host: "host-a",
            name: "Alpha",
        )
        let beta = try candidate(
            server: server,
            device: "device-b",
            host: "host-b",
            name: "Beta",
        )
        let revokedAlpha = OnboardingSyncCoordinator.Candidate(
            server: alpha.server,
            directoryDeviceId: alpha.directoryDeviceId,
            displayName: alpha.displayName,
            platform: alpha.platform,
            deviceKind: alpha.deviceKind,
            expectedHostId: alpha.expectedHostId,
            expectedAgentId: alpha.expectedAgentId,
            online: false,
            revoked: true,
            required: true,
            source: alpha.source,
        )
        let rosterCalls = CallCounter()
        let coordinator = makeCoordinator()
        let input = OnboardingSyncCoordinator.Input(
            server: server,
            readRoster: {
                if await rosterCalls.next() == 1 {
                    return .complete([alpha, beta])
                }
                return .complete([revokedAlpha, beta])
            },
            readAgent: { candidate in
                .snapshot(snapshot(candidate: candidate))
            },
        )

        coordinator.start(input)
        await coordinator.waitForCurrentRun()
        #expect(coordinator.canContinue)

        coordinator.retryAll()
        await coordinator.waitForCurrentRun()
        #expect(coordinator.completedAt != nil)
        #expect(coordinator.devices.first { $0.id == alpha.id }?.stage == .revoked)
        #expect(!coordinator.canContinue)
    }

    @Test("restart restores ready rows from the snapshot store and keeps offline entry")
    func restartAndOfflineEntry() async throws {
        let server = try officialServer("account-1")
        let member = try candidate(
            server: server,
            device: "device-a",
            host: "host-a",
            name: "Studio",
        )
        let checkpointDirectory = temporaryDirectory()
        let snapshotDirectory = temporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: checkpointDirectory)
            try? FileManager.default.removeItem(at: snapshotDirectory)
        }
        let checkpointStore = FileOnboardingSyncCheckpointStore(
            directory: checkpointDirectory,
        )
        let firstPortfolio = makePortfolio(snapshotDirectory)
        let first = OnboardingSyncCoordinator(
            portfolioStore: firstPortfolio,
            checkpointStore: checkpointStore,
        )
        first.start(immediateInput(server: server, candidates: [member]))
        await first.waitForCurrentRun()
        #expect(first.page == .ready)
        #expect(first.canContinue)

        let secondPortfolio = makePortfolio(snapshotDirectory)
        let restored = OnboardingSyncCoordinator(
            portfolioStore: secondPortfolio,
            checkpointStore: checkpointStore,
        )
        await restored.restore(for: server)
        #expect(restored.page == .ready)
        #expect(restored.devices.first?.stage == .ready)
        let firstScreenBeforeOffline = await restored.firstScreenForEntry()
        #expect(firstScreenBeforeOffline != nil)

        restored.markOffline(member.id)
        #expect(restored.devices.first?.stage == .offline)
        #expect(restored.canContinue)
        #expect(restored.firstCandidate?.id == member.id)
        let firstScreenAfterOffline = await restored.firstScreenForEntry()
        #expect(firstScreenAfterOffline != nil)
    }

    @Test("partial checkpoint restore keeps each persisted row state")
    func partialRestoreKeepsStates() async throws {
        let server = try officialServer("account-1")
        let failed = try candidate(
            server: server,
            device: "device-a",
            host: "host-a",
            name: "Alpha",
        )
        let ready = try candidate(
            server: server,
            device: "device-b",
            host: "host-b",
            name: "Beta",
        )
        let checkpointDirectory = temporaryDirectory()
        let snapshotDirectory = temporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: checkpointDirectory)
            try? FileManager.default.removeItem(at: snapshotDirectory)
        }
        let checkpointStore = FileOnboardingSyncCheckpointStore(
            directory: checkpointDirectory,
        )
        let first = OnboardingSyncCoordinator(
            portfolioStore: makePortfolio(snapshotDirectory),
            checkpointStore: checkpointStore,
        )
        first.start(
            OnboardingSyncCoordinator.Input(
                server: server,
                readRoster: { .complete([failed, ready]) },
                readAgent: { candidate in
                    if candidate.id == failed.id {
                        return .failure(.timedOut)
                    }
                    return .snapshot(snapshot(candidate: candidate))
                },
            ),
        )
        await first.waitForCurrentRun()
        #expect(first.devices.first { $0.id == failed.id }?.stage == .timedOut)

        let restored = OnboardingSyncCoordinator(
            portfolioStore: makePortfolio(snapshotDirectory),
            checkpointStore: checkpointStore,
        )
        await restored.restore(for: server)

        #expect(restored.page == .syncing)
        #expect(restored.devices.first { $0.id == failed.id }?.stage == .timedOut)
        #expect(restored.devices.first { $0.id == ready.id }?.stage == .ready)
        #expect(restored.completionEligible)
        #expect(!restored.canContinue)
    }

    @Test("official directory id binds a different canonical host id across restart")
    func officialDirectoryAndHostIdsAreDistinct() async throws {
        let server = try officialServer("account-1")
        let member = try candidate(
            server: server,
            device: "directory-device-42",
            host: "directory-placeholder",
            name: "Studio",
        )
        let checkpointDirectory = temporaryDirectory()
        let snapshotDirectory = temporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: checkpointDirectory)
            try? FileManager.default.removeItem(at: snapshotDirectory)
        }
        let checkpointStore = FileOnboardingSyncCheckpointStore(
            directory: checkpointDirectory,
        )
        let coordinator = OnboardingSyncCoordinator(
            portfolioStore: makePortfolio(snapshotDirectory),
            checkpointStore: checkpointStore,
        )

        coordinator.start(
            OnboardingSyncCoordinator.Input(
                server: server,
                readRoster: { .complete([member]) },
                readAgent: { readCandidate in
                    #expect(readCandidate.expectedHostId == nil)
                    #expect(readCandidate.directoryDeviceId == "directory-device-42")
                    return .snapshot(snapshot(candidate: readCandidate))
                },
            ),
        )
        await coordinator.waitForCurrentRun()

        let verified = try #require(coordinator.devices.first?.verifiedScope)
        #expect(verified.hostId == "agi-host-directory-device-42")
        #expect(verified.hostId != member.directoryDeviceId)
        #expect(verified.agentId == member.expectedAgentId)

        let restored = OnboardingSyncCoordinator(
            portfolioStore: makePortfolio(snapshotDirectory),
            checkpointStore: checkpointStore,
        )
        await restored.restore(for: server)
        #expect(restored.devices.first?.verifiedScope == verified)
        #expect(restored.page == .ready)
    }

    @Test("an unbound official row binds the agent proved by its snapshot")
    func unboundOfficialRowBindsDiscoveredAgent() async throws {
        let server = try officialServer("account-1")
        let member = try candidate(
            server: server,
            device: "codex-only",
            host: "directory-placeholder",
            name: "Codex Station",
            agent: nil,
        )
        let coordinator = makeCoordinator()

        coordinator.start(
            OnboardingSyncCoordinator.Input(
                server: server,
                readRoster: { .complete([member]) },
                readAgent: { readCandidate in
                    #expect(readCandidate.expectedAgentId == nil)
                    return .snapshot(snapshot(
                        candidate: readCandidate,
                        agent: "codex",
                    ))
                },
            ),
        )
        await coordinator.waitForCurrentRun()

        let bound = try #require(coordinator.devices.first)
        #expect(bound.candidate.expectedAgentId == "codex")
        #expect(bound.verifiedScope?.agentId == "codex")
        #expect(bound.stage == .ready)
        #expect(coordinator.canContinue)
    }

    @Test("a proven official engine selection remains an exact match")
    func officialAgentMismatchIsRejected() async throws {
        let server = try officialServer("account-1")
        let member = try candidate(
            server: server,
            device: "codex-desktop",
            host: "directory-placeholder",
            name: "Codex Station",
            agent: "codex",
        )
        let coordinator = makeCoordinator()

        coordinator.start(
            OnboardingSyncCoordinator.Input(
                server: server,
                readRoster: { .complete([member]) },
                readAgent: { readCandidate in
                    .snapshot(snapshot(
                        candidate: readCandidate,
                        agent: "dsh",
                    ))
                },
            ),
        )
        await coordinator.waitForCurrentRun()

        #expect(
            coordinator.devices.first?.stage
                == .readFailed(.malformedSnapshot),
        )
        #expect(coordinator.devices.first?.verifiedScope == nil)
    }

    @Test("switching account after a suspended read discards the old reply")
    func staleReplyAfterAccountSwitch() async throws {
        let serverA = try officialServer("account-a")
        let serverB = try officialServer("account-b")
        let memberA = try candidate(
            server: serverA,
            device: "same-device",
            host: "same-host",
            name: "Studio",
        )
        let memberB = try candidate(
            server: serverB,
            device: "same-device",
            host: "same-host",
            name: "Studio",
        )
        let entered = TestSignal()
        let release = TestSignal()
        let completed = TestSignal()
        let coordinator = makeCoordinator()

        coordinator.start(
            OnboardingSyncCoordinator.Input(
                server: serverA,
                readRoster: { .complete([memberA]) },
                readAgent: { candidate in
                    await entered.open()
                    await release.wait()
                    await completed.open()
                    return .snapshot(snapshot(candidate: candidate))
                },
            ),
        )
        await entered.wait()

        coordinator.start(immediateInput(server: serverB, candidates: [memberB]))
        await release.open()
        await completed.wait()
        await coordinator.waitForCurrentRun()

        #expect(coordinator.configuredServer == serverB)
        #expect(coordinator.devices.map(\.candidate.id) == [memberB.id])
        #expect(coordinator.page == .ready)
        #expect(coordinator.devices.allSatisfy { $0.candidate.id != memberA.id })
    }

    @Test("the same host and device ids stay independent across accounts and origins")
    func scopeIsolation() async throws {
        let accountA = try officialServer("account-a")
        let accountB = try officialServer("account-b")
        let originA = try selfHostedServer("https://relay-a.example.com")
        let originB = try selfHostedServer("https://relay-b.example.com")
        let checkpointDirectory = temporaryDirectory()
        let snapshotDirectory = temporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: checkpointDirectory)
            try? FileManager.default.removeItem(at: snapshotDirectory)
        }
        let checkpointStore = FileOnboardingSyncCheckpointStore(
            directory: checkpointDirectory,
        )
        let portfolio = makePortfolio(snapshotDirectory)
        let coordinator = OnboardingSyncCoordinator(
            portfolioStore: portfolio,
            checkpointStore: checkpointStore,
        )

        for server in [accountA, accountB, originA, originB] {
            let member = try candidate(
                server: server,
                device: "same-device",
                host: "same-host",
                name: "Studio",
            )
            coordinator.start(immediateInput(server: server, candidates: [member]))
            await coordinator.waitForCurrentRun()
            #expect(coordinator.page == .ready)
            #expect(coordinator.devices.first?.candidate.server == server)
        }

        for server in [accountA, accountB, originA, originB] {
            let restored = OnboardingSyncCoordinator(
                portfolioStore: makePortfolio(snapshotDirectory),
                checkpointStore: checkpointStore,
            )
            await restored.restore(for: server)
            #expect(restored.page == .ready)
            #expect(restored.devices.first?.candidate.server == server)
        }
    }

    @Test("a self-hosted read must match the paired origin and host id exactly")
    func selfHostedExactIdentity() async throws {
        let server = try selfHostedServer("https://relay-a.example.com")
        let member = try candidate(
            server: server,
            device: "host-a",
            host: "host-a",
            name: "Studio",
        )
        let coordinator = makeCoordinator()

        coordinator.start(
            OnboardingSyncCoordinator.Input(
                server: server,
                readRoster: { .complete([member]) },
                readAgent: { readCandidate in
                    let wrong = OnboardingSyncCoordinator.Candidate(
                        server: readCandidate.server,
                        directoryDeviceId: readCandidate.directoryDeviceId,
                        displayName: readCandidate.displayName,
                        platform: readCandidate.platform,
                        deviceKind: readCandidate.deviceKind,
                        expectedHostId: "another-host",
                        expectedAgentId: readCandidate.expectedAgentId,
                        online: readCandidate.online,
                        revoked: readCandidate.revoked,
                        required: readCandidate.required,
                        source: readCandidate.source,
                    )
                    return .snapshot(snapshot(candidate: wrong))
                },
            ),
        )
        await coordinator.waitForCurrentRun()

        #expect(
            coordinator.devices.first?.stage
                == .readFailed(.malformedSnapshot),
        )
        #expect(!coordinator.canContinue)
    }

    @Test("self-hosted TLS origin with a PIN and authoritative empty first screen is ready")
    func selfHostedTLSOriginAndTrueEmpty() async throws {
        let selection = ServerSelection(
            mode: .selfHosted,
            origin: "https://127.0.0.1:19443",
            pin: "PIN-IS-A-RELAY-CREDENTIAL",
        )
        let origin = try #require(selection.normalizedOrigin)
        let server = try selfHostedServer(origin)
        let member = try candidate(
            server: server,
            device: "self-hosted-host",
            host: "self-hosted-host",
            name: "Local HTTPS fixture",
        )
        let coordinator = makeCoordinator()

        #expect(origin == "https://127.0.0.1:19443")
        #expect(selection.pin == "PIN-IS-A-RELAY-CREDENTIAL")

        coordinator.start(immediateInput(server: server, candidates: [member]))
        await coordinator.waitForCurrentRun()

        #expect(coordinator.page == .ready)
        #expect(coordinator.canContinue)
        #expect(coordinator.firstCandidate?.id == member.id)
        #expect(coordinator.devices.first?.candidate.server.canonicalOrigin == origin)
        #expect(coordinator.devices.first?.verifiedScope?.hostId == "self-hosted-host")

        let entry = await coordinator.firstScreenForEntry()
        #expect(entry?.candidateID == member.id)
        let snapshot = entry?.snapshot
        #expect(snapshot?.sessionIndex.sessions == [])
        #expect(snapshot?.sessionIndex.workspaces == [])
        #expect(snapshot?.usage == .unsupported)
    }

    @Test("whole-roster reads never exceed the configured concurrency")
    func boundedConcurrency() async throws {
        let server = try officialServer("account-1")
        let members = try (0..<7).map { index in
            try candidate(
                server: server,
                device: "device-\(index)",
                host: "host-\(index)",
                name: "Desk \(index)",
            )
        }
        let counter = ActiveReadCounter()
        let coordinator = makeCoordinator(maxConcurrentReads: 2)

        coordinator.start(
            OnboardingSyncCoordinator.Input(
                server: server,
                readRoster: { .complete(members) },
                readAgent: { candidate in
                    await counter.enter()
                    try? await Task.sleep(for: .milliseconds(5))
                    await counter.leave()
                    return .snapshot(snapshot(candidate: candidate))
                },
            ),
        )
        await coordinator.waitForCurrentRun()

        let maximum = await counter.maximum
        #expect(maximum == 2)
        #expect(coordinator.progress.completed == members.count)
        #expect(coordinator.canContinue)
    }

    @Test("a Lorentz phase callback updates the row without inventing a percentage")
    func phaseProgress() async throws {
        let server = try officialServer("account-1")
        let member = try candidate(
            server: server,
            device: "device-a",
            host: "host-a",
            name: "Studio",
        )
        let reported = TestSignal()
        let release = TestSignal()
        let coordinator = makeCoordinator()
        coordinator.start(
            OnboardingSyncCoordinator.Input(
                server: server,
                readRoster: { .complete([member]) },
                readAgentWithProgress: { candidate, report in
                    report(.connecting)
                    report(.readingWorkspaces)
                    await reported.open()
                    await release.wait()
                    return .snapshot(snapshot(candidate: candidate))
                },
            ),
        )
        await reported.wait()

        #expect(
            coordinator.devices.first?.stage
                == .syncing(.readingWorkspaces),
        )
        #expect(coordinator.progress.fraction == 0)

        await release.open()
        await coordinator.waitForCurrentRun()
        #expect(coordinator.page == .ready)
        #expect(coordinator.progress.fraction == 1)
    }

    @Test("a single retry reads only the failed row and can unblock continue")
    func singleRetry() async throws {
        let server = try officialServer("account-1")
        let failedMember = try candidate(
            server: server,
            device: "device-a",
            host: "host-a",
            name: "Alpha",
        )
        let readyMember = try candidate(
            server: server,
            device: "device-b",
            host: "host-b",
            name: "Beta",
        )
        let attempts = ScopeCallCounter()
        let coordinator = makeCoordinator(maxConcurrentReads: 2)

        coordinator.start(
            OnboardingSyncCoordinator.Input(
                server: server,
                readRoster: { .complete([failedMember, readyMember]) },
                readAgent: { candidate in
                    let attempt = await attempts.next(candidate.id)
                    if candidate.directoryDeviceId == "device-a", attempt == 1 {
                        return .failure(.timedOut)
                    }
                    return .snapshot(snapshot(candidate: candidate))
                },
            ),
        )
        await coordinator.waitForCurrentRun()

        #expect(coordinator.progress.completed == 1)
        #expect(!coordinator.canContinue)
        #expect(coordinator.devices.first { $0.id == failedMember.id }?.stage == .timedOut)

        coordinator.retry(failedMember.id)
        await coordinator.waitForCurrentRun()

        let failedAttempts = await attempts.count(for: failedMember.id)
        let readyAttempts = await attempts.count(for: readyMember.id)
        #expect(failedAttempts == 2)
        #expect(readyAttempts == 1)
        #expect(coordinator.canContinue)
        #expect(coordinator.page == .ready)
    }

    private func makeCoordinator(
        maxConcurrentReads: Int = 3,
    ) -> OnboardingSyncCoordinator {
        let checkpointDirectory = temporaryDirectory()
        let snapshotDirectory = temporaryDirectory()
        return OnboardingSyncCoordinator(
            portfolioStore: makePortfolio(snapshotDirectory),
            checkpointStore: FileOnboardingSyncCheckpointStore(
                directory: checkpointDirectory,
            ),
            maxConcurrentReads: maxConcurrentReads,
        )
    }

    private func makePortfolio(_ directory: URL) -> OnboardingReadinessStore {
        OnboardingReadinessStore(
            snapshotStore: FileFirstScreenSnapshotStore(directory: directory),
        )
    }

    private func immediateInput(
        server: RemoteServerScope,
        candidates: [OnboardingSyncCoordinator.Candidate],
    ) -> OnboardingSyncCoordinator.Input {
        OnboardingSyncCoordinator.Input(
            server: server,
            readRoster: { .complete(candidates) },
            readAgent: { candidate in
                .snapshot(snapshot(candidate: candidate))
            },
        )
    }

    private func officialServer(_ account: String) throws -> RemoteServerScope {
        try #require(
            RemoteServerScope(
                serverMode: .official,
                canonicalOrigin: RemoteServerScope.officialOrigin,
                accountId: account,
            ),
        )
    }

    private func selfHostedServer(_ origin: String) throws -> RemoteServerScope {
        try #require(
            RemoteServerScope(
                serverMode: .selfHosted,
                canonicalOrigin: origin,
            ),
        )
    }

    private func candidate(
        server: RemoteServerScope,
        device: String,
        host: String,
        name: String,
        agent: String? = "dsh",
    ) throws -> OnboardingSyncCoordinator.Candidate {
        let source: OnboardingSyncCoordinator.CandidateSource
        let expectedHostId: String?
        switch server.serverMode {
        case .official:
            source = .officialDirectory
            expectedHostId = nil
        case .selfHosted:
            source = .selfHostedPairing
            expectedHostId = host
        case .local:
            Issue.record("the remote onboarding coordinator does not queue local agents")
            source = .selfHostedPairing
            expectedHostId = host
        }
        return OnboardingSyncCoordinator.Candidate(
            server: server,
            directoryDeviceId: device,
            displayName: name,
            platform: server.serverMode == .official ? "macos" : "windows",
            deviceKind: "desktop",
            expectedHostId: expectedHostId,
            expectedAgentId: agent,
            online: true,
            revoked: false,
            required: true,
            source: source,
        )
    }

    private func snapshot(
        candidate: OnboardingSyncCoordinator.Candidate,
        agent: String? = nil,
    ) -> FirstScreenSnapshot {
        let hostId = candidate.expectedHostId
            ?? "agi-host-\(candidate.directoryDeviceId)"
        let agentId = agent ?? candidate.expectedAgentId ?? "dsh"
        let scope: RemoteAgentScope?
        switch candidate.server.serverMode {
        case .official:
            scope = .official(
                accountId: candidate.server.accountId ?? "missing-account",
                hostId: hostId,
                agentId: agentId,
            )
        case .selfHosted:
            scope = .selfHosted(
                origin: candidate.server.canonicalOrigin,
                hostId: hostId,
                agentId: agentId,
            )
        case .local:
            scope = .local(
                hostId: hostId,
                agentId: agentId,
            )
        }
        guard let scope else {
            Issue.record("the test candidate must produce a valid scope")
            fatalError("invalid onboarding test scope")
        }
        let capabilities = AgentCapabilities(
            workspaces: AgentCapabilitySupport(supported: true),
            sessions: AgentCapabilitySupport(supported: true),
            stats: AgentCapabilitySupport(supported: false),
            models: AgentCapabilitySupport(supported: true),
            reasoningEffort: AgentCapabilitySupport(supported: true),
            permissions: AgentCapabilitySupport(supported: true),
        )
        guard let snapshot = FirstScreenSnapshot(
            scope: scope,
            hostCapabilities: [
                OnboardingCapability.iosBootstrapV1,
                OnboardingCapability.agentCapabilitiesV1,
            ],
            agents: [
                FirstScreenAgent(
                    id: scope.agentId,
                    label: "DSH",
                    capabilities: capabilities,
                ),
            ],
            sessions: [],
            workspaces: [],
            usage: .unsupported,
            modelCatalog: .object(["providers": .array([])]),
            permissionsCatalog: .object(["presets": .array([])]),
            savedAt: Date(timeIntervalSince1970: 1_700_000_000),
        ) else {
            Issue.record("the test snapshot must be constructible")
            fatalError("invalid onboarding test snapshot")
        }
        return snapshot
    }

    private func stableCandidateOrder(
        _ lhs: OnboardingSyncCoordinator.Candidate,
        _ rhs: OnboardingSyncCoordinator.Candidate,
    ) -> Bool {
        let order = lhs.displayName.compare(
            rhs.displayName,
            options: [.caseInsensitive, .widthInsensitive, .numeric],
        )
        if order != .orderedSame { return order == .orderedAscending }
        return lhs.id.directoryDeviceId < rhs.id.directoryDeviceId
    }
}

private func temporaryDirectory() -> URL {
    URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("mizar-sync-\(UUID().uuidString)")
}

private actor CallCounter {
    private var value = 0
    var count: Int { value }

    func next() -> Int {
        value += 1
        return value
    }
}

private actor ScopeCallCounter {
    private var values: [OnboardingSyncCoordinator.CandidateID: Int] = [:]

    func next(_ candidate: OnboardingSyncCoordinator.CandidateID) -> Int {
        let next = (values[candidate] ?? 0) + 1
        values[candidate] = next
        return next
    }

    func count(for candidate: OnboardingSyncCoordinator.CandidateID) -> Int {
        values[candidate] ?? 0
    }
}

private actor ActiveReadCounter {
    private var active = 0
    private var highest = 0
    var maximum: Int { highest }

    func enter() {
        active += 1
        highest = max(highest, active)
    }

    func leave() {
        active -= 1
    }
}

private actor TestSignal {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func open() {
        guard !isOpen else { return }
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }
}
