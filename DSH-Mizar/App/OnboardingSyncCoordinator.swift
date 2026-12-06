//
//  OnboardingSyncCoordinator.swift
//  DSH-Mizar
//
//  The single state writer for finishing first-screen synchronization across
//  every required remote desktop.
//
//  The coordinator does not open connections. Its caller supplies two
//  short-lived reads: one for the current roster and one for a selected agent.
//  The coordinator owns ordering, retries, cancellation, stale-result checks,
//  checkpoint recovery and the final "every required desktop is ready" gate.
//

import CryptoKit
import Foundation
import MizarKit
import Observation
import os

@MainActor
@Observable
final class OnboardingSyncCoordinator {
    enum Page: String, Codable, Sendable {
        case idle
        case restoring
        case readingRoster
        case syncing
        case ready
        case blocked
    }

    enum RosterObservation: String, Codable, Sendable {
        case notLoaded
        case complete
        case failed
    }

    enum RosterFailure: String, Codable, Equatable, Sendable {
        case unavailable
        case unauthorized
        case timedOut
        case malformedResponse
    }

    enum CheckpointProblem: String, Codable, Equatable, Sendable {
        case unreadable
        case scopeMismatch
        case writeFailed
        case readBackMismatch
    }

    enum RosterResult: Sendable {
        case complete([Candidate])
        case failed(RosterFailure)
    }

    enum AgentReadFailure: Error, Codable, Equatable, Sendable {
        case unavailable
        case timedOut
        case needsUpdate(String)
        case unsupported(AgentCapabilityKind)
        case failed(OnboardingReadFailure)
        case cancelled
    }

    enum AgentReadOutcome: Equatable, Sendable {
        case snapshot(FirstScreenSnapshot)
        case failure(AgentReadFailure)
    }

    enum ReadPhase: String, Codable, Sendable {
        case connecting
        case readingCapabilities
        case readingAgents
        case readingWorkspaces
        case readingSessions
        case readingUsage
        case readingCatalogs
        case reading
    }

    typealias AgentPhaseReporter =
        @MainActor @Sendable (ReadPhase) -> Void

    enum Stage: Codable, Equatable, Sendable {
        case registered
        case verifying
        case syncing(ReadPhase)
        case saving
        case ready
        case offline
        case timedOut
        case readFailed(OnboardingReadFailure)
        case needsUpdate(String)
        case agentUnsupported(AgentCapabilityKind)
        case cancelled
        case revoked
        case quarantined
    }

    enum CandidateSource: String, Codable, Sendable {
        case officialDirectory
        case selfHostedPairing
    }

    struct CandidateID: Codable, Hashable, Sendable {
        let server: RemoteServerScope
        let directoryDeviceId: String
    }

    struct Candidate: Codable, Equatable, Sendable, Identifiable {
        let server: RemoteServerScope
        let directoryDeviceId: String
        let displayName: String
        let platform: String?
        let deviceKind: String?
        /// The verified host id for a self-hosted pairing. Official directory
        /// rows leave this `nil` until `host.info` proves the canonical id.
        let expectedHostId: String?
        /// A proven prior user selection. `nil` asks the read layer to discover
        /// the host's authoritative default before binding a durable snapshot.
        let expectedAgentId: String?
        let online: Bool
        let revoked: Bool
        let required: Bool
        let source: CandidateSource
        /// Set only when the account directory or an explicit local unpair is
        /// the authority for removing this row. Absence from a successful read
        /// is not a removal marker.
        let authoritativeRemoval: Bool

        init(
            server: RemoteServerScope,
            directoryDeviceId: String,
            displayName: String,
            platform: String?,
            deviceKind: String?,
            expectedHostId: String?,
            expectedAgentId: String?,
            online: Bool,
            revoked: Bool,
            required: Bool,
            source: CandidateSource,
            authoritativeRemoval: Bool = false,
        ) {
            self.server = server
            self.directoryDeviceId = directoryDeviceId
            self.displayName = displayName
            self.platform = platform
            self.deviceKind = deviceKind
            self.expectedHostId = expectedHostId
            self.expectedAgentId = expectedAgentId
            self.online = online
            self.revoked = revoked
            self.required = required
            self.source = source
            self.authoritativeRemoval = authoritativeRemoval
        }

        func bindingExpectedAgentId(_ agentId: String) -> Candidate {
            Candidate(
                server: server,
                directoryDeviceId: directoryDeviceId,
                displayName: displayName,
                platform: platform,
                deviceKind: deviceKind,
                expectedHostId: expectedHostId,
                expectedAgentId: agentId,
                online: online,
                revoked: revoked,
                required: required,
                source: source,
                authoritativeRemoval: authoritativeRemoval,
            )
        }

        var id: CandidateID {
            CandidateID(
                server: server,
                directoryDeviceId: directoryDeviceId,
            )
        }
    }

    struct Device: Codable, Equatable, Sendable, Identifiable {
        var candidate: Candidate
        /// Populated only from a verified first-screen snapshot. It is never
        /// synthesized from an official directory device id.
        var verifiedScope: RemoteAgentScope?
        /// Whether the latest successful roster contained this required row.
        /// A retained offline row keeps its cache, but cannot satisfy a fresh
        /// completion.
        var isPresentInLatestRoster: Bool
        var stage: Stage
        var hasCachedSnapshot: Bool
        var attempts: Int

        var id: CandidateID { candidate.id }
        var isReady: Bool {
            stage == .ready
                && hasCachedSnapshot
                && verifiedScope != nil
                && isPresentInLatestRoster
        }
    }

    /// One exact first-screen entry choice: the frozen candidate, the verified
    /// scope it proved, and the durable snapshot. Callers must pass this value
    /// through unchanged so entry cannot rederive the machine from a host id.
    struct FirstScreenEntry: Equatable, Sendable {
        let candidateID: CandidateID
        let candidate: Candidate
        let verifiedScope: RemoteAgentScope
        let snapshot: FirstScreenSnapshot

        var directoryDeviceId: String { candidate.directoryDeviceId }
    }

    struct Progress: Equatable, Sendable {
        let completed: Int
        let total: Int
        let active: Int
        let failed: Int

        var fraction: Double {
            total == 0 ? 0 : Double(completed) / Double(total)
        }
    }

    struct Input {
        let server: RemoteServerScope
        let readRoster: @MainActor @Sendable () async -> RosterResult
        let readAgentWithProgress:
            @MainActor @Sendable (
                Candidate,
                AgentPhaseReporter
            ) async -> AgentReadOutcome

        init(
            server: RemoteServerScope,
            readRoster: @escaping @MainActor @Sendable () async -> RosterResult,
            readAgent: @escaping @MainActor @Sendable (Candidate) async -> AgentReadOutcome,
        ) {
            self.server = server
            self.readRoster = readRoster
            self.readAgentWithProgress = { candidate, _ in
                await readAgent(candidate)
            }
        }

        init(
            server: RemoteServerScope,
            readRoster: @escaping @MainActor @Sendable () async -> RosterResult,
            readAgentWithProgress:
                @escaping
                @MainActor @Sendable (
                    Candidate,
                    AgentPhaseReporter
                ) async -> AgentReadOutcome,
        ) {
            self.server = server
            self.readRoster = readRoster
            self.readAgentWithProgress = readAgentWithProgress
        }
    }

    private(set) var page = Page.idle
    private(set) var devices: [Device] = []
    private(set) var rosterObservation = RosterObservation.notLoaded
    private(set) var rosterProblem: RosterFailure?
    private(set) var checkpointProblem: CheckpointProblem?
    private(set) var completedAt: Date?
    private(set) var firstCandidateID: CandidateID?
    private(set) var configuredServer: RemoteServerScope?
    private(set) var completionEligible = false

    var progress: Progress {
        let required = devices.filter(\.candidate.required)
        return Progress(
            completed: required.filter(\.isReady).count,
            total: required.count,
            active: required.filter { device in
                switch device.stage {
                case .verifying, .syncing, .saving: true
                default: false
                }
            }.count,
            failed: required.filter { device in
                switch device.stage {
                case .readFailed, .timedOut: true
                default: false
                }
            }.count,
        )
    }

    var isRosterEmpty: Bool {
        rosterObservation == .complete
            && completionEligible
            && devices.noneRequired
    }

    var canContinue: Bool {
        guard checkpointHealthy, rosterObservation == .complete else { return false }
        let required = devices.filter(\.candidate.required)
        guard !required.isEmpty else { return false }
        guard required.allSatisfy({ !$0.candidate.revoked }) else { return false }
        if completedAt != nil {
            return required.allSatisfy {
                $0.hasCachedSnapshot && $0.verifiedScope != nil
            }
        }
        return completionEligible && required.allSatisfy(\.isReady)
    }

    var firstCandidate: Candidate? {
        guard canContinue, let firstCandidateID else { return nil }
        return devices.first { $0.id == firstCandidateID }?.candidate
    }

    @ObservationIgnored private let portfolioStore: OnboardingReadinessStore
    @ObservationIgnored private let checkpointStore: any OnboardingSyncCheckpointStoring
    @ObservationIgnored private let maxConcurrentReads: Int

    @ObservationIgnored private var input: Input?
    @ObservationIgnored private var runID: UUID?
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var retryTasks: [CandidateID: Task<Void, Never>] = [:]
    @ObservationIgnored private var inFlight: Set<CandidateID> = []
    @ObservationIgnored private var checkpointHealthy = true
    @ObservationIgnored private let logger = Logger(
        subsystem: "com.shirazu.dsh-mizar",
        category: "onboarding-sync",
    )

    init(
        portfolioStore: OnboardingReadinessStore = OnboardingReadinessStore(),
        checkpointStore: any OnboardingSyncCheckpointStoring =
            FileOnboardingSyncCheckpointStore(),
        maxConcurrentReads: Int = 3,
    ) {
        self.portfolioStore = portfolioStore
        self.checkpointStore = checkpointStore
        self.maxConcurrentReads = max(1, maxConcurrentReads)
    }

    /// Restore a persisted page without starting a network read.
    func restore(for server: RemoteServerScope) async {
        configuredServer = server
        page = .restoring
        checkpointHealthy = true
        checkpointProblem = nil

        do {
            guard let checkpoint = try checkpointStore.load(for: server) else {
                devices = []
                rosterObservation = .notLoaded
                page = .idle
                return
            }
            try await apply(checkpoint, for: server, restoreCaches: true)
        } catch {
            devices = []
            rosterObservation = .notLoaded
            checkpointHealthy = false
            checkpointProblem = safeCheckpointProblem(error)
            logger.error(
                "onboarding checkpoint restore failed: \(String(describing: error), privacy: .private)",
            )
            page = .blocked
        }
    }

    /// Start or retry a complete onboarding synchronization pass.
    ///
    /// The method returns immediately. A newer server or account cancels the
    /// prior owner and makes every suspended result stale.
    func start(_ input: Input) {
        let previousServer = configuredServer
        self.input = input
        configuredServer = input.server

        let nextRun = UUID()
        runID = nextRun
        runTask?.cancel()
        retryTasks.values.forEach { $0.cancel() }
        retryTasks.removeAll()
        inFlight.removeAll()

        if previousServer != input.server {
            devices = []
            rosterObservation = .notLoaded
            rosterProblem = nil
            completedAt = nil
            firstCandidateID = nil
            completionEligible = false
        }
        page = previousServer == input.server ? .readingRoster : .restoring
        checkpointHealthy = true
        checkpointProblem = nil

        runTask = Task { [weak self] in
            await self?.run(input, runID: nextRun)
        }
    }

    /// Retry one row. A running copy of the same row is left alone.
    func retry(_ candidateID: CandidateID) {
        guard let input,
              configuredServer == input.server,
              let runID,
              devices.contains(where: { $0.id == candidateID && !$0.isReady }),
              !inFlight.contains(candidateID)
        else { return }

        inFlight.insert(candidateID)
        retryTasks[candidateID]?.cancel()
        retryTasks[candidateID] = Task { [weak self] in
            await self?.retryOne(candidateID, input: input, runID: runID)
        }
    }

    /// Re-read the roster and retry every row that is not already ready.
    func retryAll() {
        guard let input else { return }
        start(input)
    }

    /// Cancel the current owner while preserving the last durable checkpoint.
    func cancel() {
        runID = nil
        runTask?.cancel()
        runTask = nil
        retryTasks.values.forEach { $0.cancel() }
        retryTasks.removeAll()
        inFlight.removeAll()

        for index in devices.indices where !devices[index].isReady {
            devices[index].stage = .cancelled
        }
        persistCheckpoint()
    }

    /// Update a previously ready row after a later connection health check.
    func markOffline(_ candidateID: CandidateID) {
        guard let index = devices.firstIndex(where: { $0.id == candidateID }) else {
            return
        }
        devices[index].stage = .offline
        persistCheckpoint()
    }

    /// Return the first frozen-order cached first screen that may be opened.
    ///
    /// Continued entry after a ready row disconnects still reads its snapshot
    /// from durable storage, so disconnection cannot turn the snapshot into an
    /// empty or fabricated first screen. The result carries the exact frozen
    /// candidate id and directory device; callers never rederive either from
    /// the snapshot's canonical host id.
    func firstScreenForEntry() async -> FirstScreenEntry? {
        guard canContinue, let firstCandidateID,
              let device = devices.first(where: { $0.id == firstCandidateID }),
              device.candidate.required,
              device.hasCachedSnapshot,
              let scope = device.verifiedScope,
              scope.serverScope == device.candidate.server
        else { return nil }

        let restored = await portfolioStore.restore(scope: scope)
        guard restored?.state == .ready,
              let snapshot = restored?.snapshot,
              snapshot.scope == scope
        else { return nil }
        return FirstScreenEntry(
            candidateID: device.id,
            candidate: device.candidate,
            verifiedScope: scope,
            snapshot: snapshot,
        )
    }

    /// Tests and the owning view can await the current whole-roster owner and
    /// any one-row retries it already owns.
    func waitForCurrentRun() async {
        await runTask?.value
        let retries = Array(retryTasks.values)
        for retry in retries {
            await retry.value
        }
    }

    private func run(_ input: Input, runID: UUID) async {
        guard isCurrent(runID, server: input.server) else { return }

        if devices.isEmpty {
            await restoreCheckpointIfPresent(for: input.server)
            guard isCurrent(runID, server: input.server) else { return }
        }

        page = .readingRoster
        let roster = await input.readRoster()
        guard isCurrent(runID, server: input.server) else { return }

        switch roster {
        case .failed(let failure):
            if input.server.serverMode == .official {
                _ = await portfolioStore.applyOfficialDirectory(
                    .failed(failure.rawValue),
                    for: input.server,
                )
            }
            rosterObservation = .failed
            rosterProblem = failure
            page = .blocked
            persistCheckpoint()
            return
        case .complete(let members):
            let reconciled = reconcile(members, for: input.server)
            rosterObservation = .complete
            rosterProblem = nil
            completionEligible = reconciled.completionEligible
            devices = reconciled.devices

            if input.server.serverMode == .official {
                let entries = uniqueOfficialEntries(from: devices)
                _ = await portfolioStore.applyOfficialDirectory(
                    .authoritative(entries),
                    for: input.server,
                )
            }
            guard isCurrent(runID, server: input.server) else { return }

            persistCheckpoint()
            guard checkpointHealthy else {
                page = .blocked
                return
            }

            let pending = devices.filter {
                $0.candidate.required && !$0.isReady
                    && $0.isPresentInLatestRoster
                    && $0.stage != .revoked
            }.map(\.id)
            if !pending.isEmpty {
                page = .syncing
                await sync(
                    pending,
                    input: input,
                    runID: runID,
                )
                guard isCurrent(runID, server: input.server) else { return }
            }
            settlePage()
        }
    }

    private func retryOne(
        _ candidateID: CandidateID,
        input: Input,
        runID: UUID,
    ) async {
        defer {
            inFlight.remove(candidateID)
            retryTasks[candidateID] = nil
        }
        guard isCurrent(runID, server: input.server),
              let device = devices.first(where: { $0.id == candidateID })
        else { return }

        await readAndCommit(
            device.candidate,
            input: input,
            runID: runID,
        )
        settlePage()
    }

    private func sync(
        _ candidateIDs: [CandidateID],
        input: Input,
        runID: UUID,
    ) async {
        let candidates = candidateIDs.compactMap { id in
            devices.first(where: { $0.id == id })?.candidate
        }
        guard !candidates.isEmpty else { return }

        await withTaskGroup(
            of: (CandidateID, AgentReadOutcome).self,
            returning: Void.self,
        ) { group in
            var next = 0
            var started = 0
            while started < maxConcurrentReads, next < candidates.count {
                let candidate = candidates[next]
                next += 1
                guard startReading(candidate, input: input, runID: runID) else {
                    continue
                }
                started += 1
                group.addTask {
                    (
                        candidate.id,
                        await input.readAgentWithProgress(candidate) { [weak self] phase in
                            self?.receive(
                                phase,
                                for: candidate.id,
                                runID: runID,
                            )
                        }
                    )
                }
            }

            while let (candidateID, outcome) = await group.next() {
                guard isCurrent(runID, server: input.server) else {
                    group.cancelAll()
                    return
                }
                await commit(outcome, for: candidateID, runID: runID)
                if next < candidates.count {
                    let candidate = candidates[next]
                    next += 1
                    if startReading(candidate, input: input, runID: runID) {
                        group.addTask {
                            (
                                candidate.id,
                                await input.readAgentWithProgress(candidate) { [weak self] phase in
                                    self?.receive(
                                        phase,
                                        for: candidate.id,
                                        runID: runID,
                                    )
                                }
                            )
                        }
                    }
                }
            }
        }
    }

    private func startReading(
        _ candidate: Candidate,
        input: Input,
        runID: UUID,
    ) -> Bool {
        guard isCurrent(runID, server: input.server),
              let index = devices.firstIndex(where: { $0.id == candidate.id })
        else { return false }
        if inFlight.contains(candidate.id), isActivelyReading(devices[index].stage) {
            return false
        }

        inFlight.insert(candidate.id)
        devices[index].attempts += 1
        devices[index].stage = .syncing(.reading)
        return true
    }

    private func receive(
        _ phase: ReadPhase,
        for candidateID: CandidateID,
        runID: UUID,
    ) {
        guard inFlight.contains(candidateID),
              let server = configuredServer,
              isCurrent(runID, server: server),
              let index = devices.firstIndex(where: { $0.id == candidateID })
        else { return }
        devices[index].stage = .syncing(phase)
    }

    private func readAndCommit(
        _ candidate: Candidate,
        input: Input,
        runID: UUID,
    ) async {
        guard startReading(candidate, input: input, runID: runID) else { return }
        let outcome = await input.readAgentWithProgress(candidate) { [weak self] phase in
            self?.receive(
                phase,
                for: candidate.id,
                runID: runID,
            )
        }
        guard isCurrent(runID, server: input.server) else {
            inFlight.remove(candidate.id)
            return
        }
        await commit(outcome, for: candidate.id, runID: runID)
    }

    private func commit(
        _ outcome: AgentReadOutcome,
        for candidateID: CandidateID,
        runID: UUID,
    ) async {
        defer { inFlight.remove(candidateID) }
        guard let index = devices.firstIndex(where: { $0.id == candidateID }) else {
            return
        }
        let candidate = devices[index].candidate
        guard candidate.server == configuredServer else {
            devices[index].stage = .quarantined
            persistCheckpoint()
            return
        }

        switch outcome {
        case .failure(let failure):
            devices[index].stage = stage(for: failure)
            persistCheckpoint()
        case .snapshot(let snapshot):
            guard snapshot.scope.serverScope == candidate.server else {
                devices[index].stage = .readFailed(.malformedSnapshot)
                persistCheckpoint()
                return
            }
            if let expectedAgentId = candidate.expectedAgentId {
                guard snapshot.scope.agentId == expectedAgentId else {
                    devices[index].stage = .readFailed(.malformedSnapshot)
                    persistCheckpoint()
                    return
                }
            } else {
                guard AgentEngine(rawValue: snapshot.scope.agentId) != nil else {
                    devices[index].stage = .readFailed(.malformedSnapshot)
                    persistCheckpoint()
                    return
                }
                devices[index].candidate =
                    candidate.bindingExpectedAgentId(snapshot.scope.agentId)
            }
            if candidate.source == .selfHostedPairing {
                guard let expectedHostId = candidate.expectedHostId,
                      snapshot.scope.hostId == expectedHostId,
                      snapshot.scope.canonicalOrigin == candidate.server.canonicalOrigin
                else {
                    devices[index].stage = .readFailed(.malformedSnapshot)
                    persistCheckpoint()
                    return
                }
            }

            if candidate.source == .officialDirectory {
                let bound = await portfolioStore.bindAgent(
                    snapshot.scope,
                    to: candidate.directoryDeviceId,
                    in: candidate.server,
                )
                guard bound else {
                    devices[index].stage = .quarantined
                    persistCheckpoint()
                    return
                }
                guard let configuredServer,
                      isCurrent(runID, server: configuredServer)
                else { return }
            }

            devices[index].stage = .saving
            persistCheckpoint()
            let record = await portfolioStore.completeFirstScreen(snapshot)
            guard let currentIndex = devices.firstIndex(where: { $0.id == candidateID }),
                  let configuredServer,
                  isCurrent(runID, server: configuredServer)
            else { return }
            devices[currentIndex].stage = stage(for: record.state)
            devices[currentIndex].hasCachedSnapshot =
                record.state == .ready && record.snapshot != nil
            if record.state == .ready, record.snapshot != nil {
                devices[currentIndex].verifiedScope = snapshot.scope
            }
            persistCheckpoint()
        }
    }

    private func stage(for failure: AgentReadFailure) -> Stage {
        switch failure {
        case .unavailable: .offline
        case .timedOut: .timedOut
        case .needsUpdate(let capability): .needsUpdate(capability)
        case .unsupported(let kind): .agentUnsupported(kind)
        case .failed(let failure): .readFailed(failure)
        case .cancelled: .cancelled
        }
    }

    private func stage(for state: OnboardingReadinessState) -> Stage {
        switch state {
        case .registered: .registered
        case .verifying: .verifying
        case .needsUpdate(let capability): .needsUpdate(capability)
        case .syncing: .syncing(.reading)
        case .ready: .ready
        case .offline: .offline
        case .readFailed(let failure): .readFailed(failure)
        case .agentUnsupported(let kind): .agentUnsupported(kind)
        case .revoked: .revoked
        case .quarantined: .quarantined
        }
    }

    private func reconcile(
        _ incoming: [Candidate],
        for server: RemoteServerScope,
    ) -> (devices: [Device], completionEligible: Bool) {
        let oldByID = Dictionary(uniqueKeysWithValues: devices.map { ($0.id, $0) })
        let oldIDs = Set(oldByID.keys)
        let matching = incoming.filter { candidate in
            candidate.server == server
                && candidateMatches(candidate, server: server)
        }
        let removalIDs = Set(
            matching.filter(\.authoritativeRemoval).map(\.id),
        )
        let active = matching.filter { !$0.authoritativeRemoval }

        // Authority order, not a display name and not a Set iteration order.
        // The first successful roster freezes the directory's own order; later
        // rechecks keep that frozen order and append genuinely new rows in the
        // order the authority just supplied.
        var seen = Set<CandidateID>()
        let orderedActive = active.filter { candidate in
            seen.insert(candidate.id).inserted
        }
        let unique = Dictionary(
            orderedActive.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first },
        )
        let activeIDs = Set(unique.keys)
        let omittedKnown = oldIDs
            .subtracting(activeIDs)
            .subtracting(removalIDs)
        let removedKnown = oldIDs.intersection(removalIDs)
        let survivingOldIDs = oldIDs.subtracting(removalIDs)
        let frozenOldOrder = devices.map(\.id).filter {
            survivingOldIDs.contains($0)
        }
        let frozenOldIDSet = Set(frozenOldOrder)
        let newIDs = activeIDs.subtracting(frozenOldIDSet)
        let newDevices = orderedActive.compactMap { candidate -> Device? in
            guard newIDs.contains(candidate.id) else { return nil }
            return Device(
                candidate: candidate,
                verifiedScope: nil,
                isPresentInLatestRoster: true,
                stage: candidate.revoked ? .revoked : .registered,
                hasCachedSnapshot: false,
                attempts: 0,
            )
        }

        let preserved = frozenOldOrder.compactMap { id -> Device? in
            guard var old = oldByID[id] else {
                guard let candidate = unique[id] else { return nil }
                return Device(
                    candidate: candidate,
                    verifiedScope: nil,
                    isPresentInLatestRoster: true,
                    stage: candidate.revoked ? .revoked : .registered,
                    hasCachedSnapshot: false,
                    attempts: 0,
                )
            }
            guard let candidate = unique[id] else {
                // A successful list that omits a known member is not an
                // authoritative removal. Keep the row and its cache visible,
                // but it cannot satisfy a fresh completion until a later roster
                // proves the member again.
                if old.stage != .revoked {
                    old.stage = .offline
                }
                old.isPresentInLatestRoster = false
                return old
            }
            old.isPresentInLatestRoster = true
            var effectiveCandidate = candidate
            if effectiveCandidate.expectedAgentId == nil,
               effectiveCandidate.source == .officialDirectory,
               let verifiedAgentId = old.verifiedScope?.agentId,
               AgentEngine(rawValue: verifiedAgentId) != nil {
                effectiveCandidate =
                    effectiveCandidate.bindingExpectedAgentId(verifiedAgentId)
            }
            let expectedBindingStillMatches =
                old.verifiedScope?.agentId == effectiveCandidate.expectedAgentId
                && (
                    effectiveCandidate.source == .officialDirectory
                    || old.verifiedScope?.hostId == effectiveCandidate.expectedHostId
                )
            old.candidate = effectiveCandidate
            if !expectedBindingStillMatches {
                old.verifiedScope = nil
                old.hasCachedSnapshot = false
                old.stage = .registered
            } else if effectiveCandidate.revoked {
                old.stage = .revoked
            }
            return old
        }

        let next = preserved + newDevices
        let nextIDs = Set(next.filter(\.candidate.required).map(\.id))
        let previousRequired = Set(devices.filter(\.candidate.required).map(\.id))
        if oldIDs.isEmpty || nextIDs != previousRequired {
            completedAt = nil
            firstCandidateID = nil
        }
        return (
            devices: next,
            completionEligible:
                omittedKnown.isEmpty && removedKnown.isEmpty,
        )
    }

    private func candidateMatches(
        _ candidate: Candidate,
        server: RemoteServerScope,
    ) -> Bool {
        switch (server.serverMode, candidate.source) {
        case (.official, .officialDirectory),
             (.selfHosted, .selfHostedPairing):
            true
        default:
            false
        }
    }

    private func uniqueOfficialEntries(
        from devices: [Device],
    ) -> [OfficialDesktopDirectoryEntry] {
        var seen = Set<String>()
        return devices.compactMap { device in
            guard device.candidate.source == .officialDirectory,
                  seen.insert(device.candidate.directoryDeviceId).inserted
            else { return nil }
            return OfficialDesktopDirectoryEntry(
                deviceId: device.candidate.directoryDeviceId,
                displayName: device.candidate.displayName,
                platform: device.candidate.platform,
                deviceKind: device.candidate.deviceKind,
                online: device.candidate.online,
                revoked: device.candidate.revoked,
            )
        }
    }

    private func settlePage() {
        let required = devices.filter(\.candidate.required)
        guard !required.isEmpty else {
            completedAt = nil
            firstCandidateID = nil
            page = .syncing
            persistCheckpoint()
            return
        }
        if required.allSatisfy(\.isReady) {
            completedAt = completedAt ?? Date()
            // Frozen roster order is the only order: the first ready required
            // row wins regardless of which read completed first.
            firstCandidateID = required.first(where: \.isReady)?.id
            page = .ready
        } else {
            page = .syncing
        }
        persistCheckpoint()
    }

    private func isActivelyReading(_ stage: Stage) -> Bool {
        switch stage {
        case .verifying, .syncing, .saving: true
        default: false
        }
    }

    private func restoreCheckpointIfPresent(for server: RemoteServerScope) async {
        do {
            guard let checkpoint = try checkpointStore.load(for: server) else {
                return
            }
            try await apply(checkpoint, for: server, restoreCaches: true)
        } catch {
            checkpointHealthy = false
            checkpointProblem = safeCheckpointProblem(error)
            logger.error(
                "onboarding checkpoint load failed: \(String(describing: error), privacy: .private)",
            )
            page = .blocked
        }
    }

    private func apply(
        _ checkpoint: OnboardingSyncCheckpoint,
        for server: RemoteServerScope,
        restoreCaches: Bool,
    ) async throws {
        guard checkpoint.schemaVersion == OnboardingSyncCheckpoint.currentSchemaVersion,
              checkpoint.server == server
        else {
            throw OnboardingSyncCheckpointError.scopeMismatch
        }

        devices = checkpoint.devices.map { stored in
            var device = stored
            switch device.stage {
            case .verifying, .syncing, .saving:
                device.stage = .registered
            default:
                break
            }
            return device
        }
        rosterObservation = checkpoint.rosterObservation
        rosterProblem = checkpoint.rosterProblem
        completedAt = checkpoint.completedAt
        firstCandidateID = checkpoint.firstCandidateID
        completionEligible = checkpoint.completionEligible

        if restoreCaches {
            for index in devices.indices where devices[index].hasCachedSnapshot {
                guard let scope = devices[index].verifiedScope else {
                    devices[index].stage = .readFailed(.malformedSnapshot)
                    devices[index].hasCachedSnapshot = false
                    continue
                }
                let restored = await portfolioStore.restore(scope: scope)
                if restored?.state == .ready, restored?.snapshot != nil {
                    devices[index].stage = .ready
                    devices[index].hasCachedSnapshot = true
                } else {
                    devices[index].stage = .readFailed(.persistenceFailed)
                    devices[index].hasCachedSnapshot = false
                }
            }
        }

        switch rosterObservation {
        case .failed:
            page = .blocked
        case .complete where devices.noneRequired:
            page = .syncing
        case .complete where canContinue:
            page = .ready
        case .complete:
            page = .syncing
        case .notLoaded:
            page = .idle
        }
    }

    private func persistCheckpoint() {
        guard let server = configuredServer else { return }
        let checkpoint = OnboardingSyncCheckpoint(
            server: server,
            rosterObservation: rosterObservation,
            rosterProblem: rosterProblem,
            devices: devices,
            completedAt: completedAt,
            firstCandidateID: firstCandidateID,
            completionEligible: completionEligible,
            updatedAt: Date(),
        )
        do {
            try checkpointStore.save(checkpoint)
            guard try checkpointStore.load(for: server) == checkpoint else {
                throw OnboardingSyncCheckpointError.readBackMismatch
            }
            checkpointHealthy = true
            checkpointProblem = nil
        } catch {
            checkpointHealthy = false
            checkpointProblem = safeCheckpointProblem(
                error,
                fallback: .writeFailed,
            )
            logger.error(
                "onboarding checkpoint save failed: \(String(describing: error), privacy: .private)",
            )
            page = .blocked
        }
    }

    private func safeCheckpointProblem(
        _ error: any Error,
        fallback: CheckpointProblem = .unreadable,
    ) -> CheckpointProblem {
        guard let error = error as? OnboardingSyncCheckpointError else {
            return fallback
        }
        switch error {
        case .scopeMismatch: return .scopeMismatch
        case .readBackMismatch: return .readBackMismatch
        }
    }

    private func isCurrent(
        _ expectedRunID: UUID,
        server: RemoteServerScope?,
    ) -> Bool {
        !Task.isCancelled
            && runID == expectedRunID
            && configuredServer == server
    }
}

struct OnboardingSyncCheckpoint: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 4

    let schemaVersion: Int
    let server: RemoteServerScope
    let rosterObservation: OnboardingSyncCoordinator.RosterObservation
    let rosterProblem: OnboardingSyncCoordinator.RosterFailure?
    let devices: [OnboardingSyncCoordinator.Device]
    let completedAtMilliseconds: Int64?
    let firstCandidateID: OnboardingSyncCoordinator.CandidateID?
    let completionEligible: Bool
    let updatedAtMilliseconds: Int64

    var completedAt: Date? {
        completedAtMilliseconds.map {
            Date(timeIntervalSince1970: Double($0) / 1_000)
        }
    }

    var updatedAt: Date {
        Date(timeIntervalSince1970: Double(updatedAtMilliseconds) / 1_000)
    }

    init(
        server: RemoteServerScope,
        rosterObservation: OnboardingSyncCoordinator.RosterObservation,
        rosterProblem: OnboardingSyncCoordinator.RosterFailure?,
        devices: [OnboardingSyncCoordinator.Device],
        completedAt: Date?,
        firstCandidateID: OnboardingSyncCoordinator.CandidateID?,
        completionEligible: Bool,
        updatedAt: Date,
    ) {
        self.schemaVersion = Self.currentSchemaVersion
        self.server = server
        self.rosterObservation = rosterObservation
        self.rosterProblem = rosterProblem
        self.devices = devices
        self.completedAtMilliseconds = completedAt.map(Self.milliseconds)
        self.firstCandidateID = firstCandidateID
        self.completionEligible = completionEligible
        self.updatedAtMilliseconds = Self.milliseconds(updatedAt)
    }

    private static func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1_000).rounded())
    }
}

enum OnboardingSyncCheckpointError: Error, Equatable {
    case scopeMismatch
    case readBackMismatch
}

protocol OnboardingSyncCheckpointStoring: Sendable {
    func load(for server: RemoteServerScope) throws -> OnboardingSyncCheckpoint?
    func save(_ checkpoint: OnboardingSyncCheckpoint) throws
}

struct FileOnboardingSyncCheckpointStore: OnboardingSyncCheckpointStoring {
    let directory: URL

    init(directory: URL? = nil) {
        if let directory {
            self.directory = directory
        } else {
            let base = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
            ).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
            self.directory = base
                .appendingPathComponent("MizarIOS", isDirectory: true)
                .appendingPathComponent("onboarding", isDirectory: true)
        }
    }

    func load(for server: RemoteServerScope) throws -> OnboardingSyncCheckpoint? {
        let file = url(for: server)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        let checkpoint = try decoder.decode(
            OnboardingSyncCheckpoint.self,
            from: Data(contentsOf: file),
        )
        guard checkpoint.server == server else {
            throw OnboardingSyncCheckpointError.scopeMismatch
        }
        return checkpoint
    }

    func save(_ checkpoint: OnboardingSyncCheckpoint) throws {
        let folder = checkpointURL(for: checkpoint.server)
        try FileManager.default.createDirectory(
            at: folder,
            withIntermediateDirectories: true,
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        let data = try encoder.encode(checkpoint)
        try data.write(
            to: url(for: checkpoint.server),
            options: .atomic,
        )
    }

    private func url(for server: RemoteServerScope) -> URL {
        checkpointURL(for: server)
            .appendingPathComponent("sync-checkpoint.json")
    }

    private func checkpointURL(for server: RemoteServerScope) -> URL {
        let identity = StableScopeKey.string(for: server)
        let digest = SHA256.hash(data: Data(identity.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return directory.appendingPathComponent(digest, isDirectory: true)
    }
}

private enum StableScopeKey {
    static func string(for server: RemoteServerScope) -> String {
        [
            server.serverMode.rawValue,
            server.canonicalOrigin,
            server.accountId ?? "-",
        ].map { "\($0.utf8.count):\($0)" }
            .joined(separator: "|")
    }
}

private extension Array where Element == OnboardingSyncCoordinator.Device {
    var noneRequired: Bool {
        !contains { $0.candidate.required }
    }
}
