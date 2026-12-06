//
//  OnboardingBootstrapEnvironment.swift
//  DSH-Mizar
//
//  The AppModel-facing bridge for onboarding roster and snapshot reads.
//

import Foundation
import MizarKit

/// Non-secret mapping from an official directory device to the canonical host
/// ID that a trusted account connection verified in `host.info`.
@MainActor
enum OnboardingCanonicalHostMap {
    private static let prefix = "mizar.onboarding.canonicalHost."

    static func canonicalHostId(
        accountId: String,
        directoryDeviceId: String,
    ) -> String? {
        mappings(accountId: accountId)[directoryDeviceId]
    }

    /// Remember one verified alias. A conflicting canonical ID is refused so a
    /// second computer cannot silently inherit the first one's durable scope.
    static func remember(
        accountId: String,
        directoryDeviceId: String,
        canonicalHostId: String,
    ) -> Bool {
        guard !accountId.isEmpty,
              !directoryDeviceId.isEmpty,
              !canonicalHostId.isEmpty
        else { return false }

        var current = mappings(accountId: accountId)
        if let existing = current[directoryDeviceId] {
            return existing == canonicalHostId
        }
        current[directoryDeviceId] = canonicalHostId
        UserDefaults.standard.set(current, forKey: key(accountId))
        return true
    }

    /// Every verified alias for one exact account. Adoption validates against
    /// this table instead of asking a dictionary for its first matching key.
    static func canonicalHostIds(accountId: String) -> [String: String] {
        mappings(accountId: accountId)
    }

    private static func mappings(accountId: String) -> [String: String] {
        UserDefaults.standard.dictionary(forKey: key(accountId)) as? [String: String] ?? [:]
    }

    private static func key(_ accountId: String) -> String {
        let safe = accountId.replacingOccurrences(
            of: "[^A-Za-z0-9._-]",
            with: "_",
            options: .regularExpression,
        )
        return prefix + safe
    }
}

/// One AppModel-backed onboarding environment for either the verified official
/// account or the exact current self-hosted origin.
@MainActor
final class OnboardingBootstrapEnvironment {
    private weak var model: AppModel?
    let server: RemoteServerScope
    private(set) var removedDesktopIds: Set<String> = []

    private var officialDesktops: [String: AccountDesktop] = [:]

    init?(model: AppModel) {
        let server: RemoteServerScope
        switch model.serverSelection.mode {
        case .official:
            guard let accountId = model.account.session?.profile.id,
                  let scope = RemoteServerScope(
                      serverMode: .official,
                      canonicalOrigin: RemoteServerScope.officialOrigin,
                      accountId: accountId,
                  )
            else { return nil }
            server = scope
        case .selfHosted:
            guard let origin = model.selfHostedOrigin,
                  let scope = RemoteServerScope(
                      serverMode: .selfHosted,
                      canonicalOrigin: origin,
                  )
            else { return nil }
            server = scope
        }

        self.model = model
        self.server = server
    }

    /// The closure-only interface consumed by `OnboardingSyncCoordinator`.
    var coordinatorInput: OnboardingSyncCoordinator.Input {
        OnboardingSyncCoordinator.Input(
            server: server,
            readRoster: { [weak self] in
                guard let self else { return .failed(.unavailable) }
                return await self.readRoster()
            },
            readAgent: { [weak self] candidate in
                guard let self else { return .failure(.unavailable) }
                return await self.readAgent(candidate)
            },
        )
    }

    /// Read a complete official directory or the exact-origin self-hosted
    /// pairing roster for the view and coordinator.
    func readRoster() async -> OnboardingSyncCoordinator.RosterResult {
        switch server.serverMode {
        case .official:
            return await readOfficialRoster()
        case .selfHosted:
            return readSelfHostedRoster()
        case .local:
            return .failed(.unavailable)
        }
    }

    /// Read one row over a temporary, read-only connection. This never installs
    /// the connection in AppModel and never writes last-active state.
    func readAgent(
        _ candidate: OnboardingSyncCoordinator.Candidate,
    ) async -> OnboardingSyncCoordinator.AgentReadOutcome {
        guard candidate.server == server else {
            return .failure(.failed(.malformedSnapshot))
        }
        switch server.serverMode {
        case .official:
            return await readOfficialAgent(candidate)
        case .selfHosted:
            return await readSelfHostedAgent(candidate)
        case .local:
            return .failure(.unavailable)
        }
    }

    /// Apply the first durably ready snapshot to the existing home/cache path.
    /// No network is required here, so a disconnected first desktop still opens
    /// its cached first screen.
    ///
    /// The exact coordinator selection is the only identity input. This method
    /// validates that selection's scope and canonical ownership before it mints
    /// a credential or persists a snapshot, and it reuses an already adopted
    /// exact host instead of minting a second writable credential on reentry.
    func enter(
        _ entry: OnboardingSyncCoordinator.FirstScreenEntry,
    ) async -> Bool {
        guard let model,
              let host = await authorityHostForEntry(entry, model: model)
        else { return false }
        return await model.applyOnboardingFirstScreen(
            entry.snapshot,
            host: host,
            fromVerifiedEntry: true,
        )
    }

    /// Authorize one discovered self-hosted computer without adopting it.
    /// Existing `pairSelfHosted` remains the full pairing-and-open path.
    func prepareSelfHostedPairing(
        desktop: SelfHostedDesktop,
        code: String,
    ) async -> Result<PairedHost, AppModel.SelfHostedPairFailure> {
        guard server.serverMode == .selfHosted,
              let model,
              let origin = model.selfHostedOrigin,
              RelayTier.canonicalOrigin(origin) == server.canonicalOrigin
        else { return .failure(.notConfigured) }

        let cleanCode = AppModel.normalizedPairingCode(code)
        guard AppModel.isPlausiblePairingCode(cleanCode),
              let target = PairingURI.selfHosted(
                  origin: origin,
                  room: desktop.room,
                  code: cleanCode,
                  name: desktop.name,
              )
        else { return .failure(.invalidCode) }

        guard let paired = await model.prepareOnboardingPairing(
            with: target,
            deviceName: AppModel.deviceName,
        ) else {
            return .failure(
                .pairingFailed(
                    String(localized: "The computer could not be paired. Check the code and try again."),
                ),
            )
        }
        return .success(paired)
    }

    private func readOfficialRoster() async -> OnboardingSyncCoordinator.RosterResult {
        guard let model,
              server.accountId == model.account.session?.profile.id,
              let session = model.account.session,
              session.isUsable
        else {
            return .failed(.unauthorized)
        }

        do {
            let client = AccountClient(
                baseURL: AccountController.resolvedBaseURL,
                clientId: model.account.installId,
            )
            let directory = try await client.desktopDirectory(token: session.token)
            removedDesktopIds = Set(directory.removedDesktopIds)
            officialDesktops = Dictionary(
                directory.desktops.map { ($0.deviceId, $0) },
                uniquingKeysWith: { first, _ in first },
            )
            var candidates = directory.desktops.compactMap { desktop -> OnboardingSyncCoordinator.Candidate? in
                let knownHost = model.hostsOnCurrentServer.first {
                    $0.hostId == desktop.deviceId
                }
                let agentId = knownHost?.engine.flatMap(AgentEngine.init(rawValue:))
                return OnboardingSyncCoordinator.Candidate(
                    server: server,
                    directoryDeviceId: desktop.deviceId,
                    displayName: model.accountLabel(for: desktop.deviceId) ?? desktop.name,
                    platform: desktop.platform,
                    deviceKind: desktop.deviceKind ?? "desktop",
                    expectedHostId: nil,
                    expectedAgentId: agentId?.wireName,
                    online: desktop.online,
                    revoked: desktop.revokedAt != nil,
                    required: true,
                    source: .officialDirectory,
                )
            }
            let activeIds = Set(candidates.map(\.directoryDeviceId))
            candidates.append(contentsOf: directory.removedDesktopIds
                .filter { !activeIds.contains($0) }
                .map { deviceId in
                    OnboardingSyncCoordinator.Candidate(
                        server: server,
                        directoryDeviceId: deviceId,
                        displayName: deviceId,
                        platform: nil,
                        deviceKind: "desktop",
                        expectedHostId: nil,
                        expectedAgentId: nil,
                        online: false,
                        revoked: false,
                        required: false,
                        source: .officialDirectory,
                        authoritativeRemoval: true,
                    )
                })
            return .complete(candidates)
        } catch {
            return .failed(Self.rosterFailure(for: error))
        }
    }

    private func readSelfHostedRoster() -> OnboardingSyncCoordinator.RosterResult {
        guard let model else { return .failed(.unavailable) }
        removedDesktopIds = []
        let candidates = model.hostsOnCurrentServer.compactMap { host -> OnboardingSyncCoordinator.Candidate? in
            guard let baseURL = host.baseURL,
                  RelayTier.canonicalOrigin(baseURL) == server.canonicalOrigin
            else { return nil }
            return OnboardingSyncCoordinator.Candidate(
                server: server,
                directoryDeviceId: host.hostId,
                displayName: host.displayName,
                platform: host.desktop?.os,
                deviceKind: "desktop",
                expectedHostId: host.hostId,
                expectedAgentId: host.engine
                    ?? host.knownEngines?.first
                    ?? AgentEngine.dsh.rawValue,
                online: true,
                revoked: false,
                required: true,
                source: .selfHostedPairing,
            )
        }
        return .complete(candidates)
    }

    private func readOfficialAgent(
        _ candidate: OnboardingSyncCoordinator.Candidate,
    ) async -> OnboardingSyncCoordinator.AgentReadOutcome {
        guard let model,
              let accountId = server.accountId,
              accountId == model.account.session?.profile.id
        else {
            return .failure(.failed(.connectionFailed))
        }

        guard candidate.source == .officialDirectory,
              let desktop = officialDesktops[candidate.directoryDeviceId]
        else {
            return .failure(.failed(.agentCapabilitiesMissing))
        }

        let existing = model.hostsOnCurrentServer.first(where: {
            $0.hostId == desktop.deviceId
        })

        let engine: AgentEngine
        if let expectedAgentId = candidate.expectedAgentId {
            guard let parsed = AgentEngine(rawValue: expectedAgentId) else {
                return .failure(.failed(.agentCapabilitiesMissing))
            }
            engine = parsed
        } else {
            let discoveryCredential: BootstrapReadConnection
            do {
                discoveryCredential = try await model.account.bootstrapDiscover(
                    to: desktop,
                )
            } catch {
                if (error as? AccountError)?.code == "DESKTOP_NEEDS_UPDATE" {
                    return .failure(.needsUpdate("bootstrap-read.v1"))
                }
                return .failure(.failed(.connectionFailed))
            }

            let discoveryHost = temporaryOfficialHost(
                desktop: desktop,
                credential: discoveryCredential,
                existing: existing,
                engine: nil,
            )
            let discovery = await OnboardingBootstrapTransport.discoverDefaultAgent(
                host: discoveryHost,
                accountId: accountId,
                relayHeaders: model.liveActivityRelayHeaders,
                routeSettings: routeSettings,
            )
            switch discovery {
            case .discovered(let agentId, let canonicalHostId):
                guard let discovered = AgentEngine(rawValue: agentId) else {
                    return .failure(.failed(.agentCapabilitiesMissing))
                }
                _ = OnboardingCanonicalHostMap.remember(
                    accountId: accountId,
                    directoryDeviceId: desktop.deviceId,
                    canonicalHostId: canonicalHostId,
                )
                engine = discovered
            case .needsUpdate(let capability, _):
                return .failure(.needsUpdate(capability))
            case .failed(let failure, _):
                return .failure(.failed(failure))
            case .unavailable:
                return .failure(.unavailable)
            case .timedOut:
                return .failure(.timedOut)
            }
        }

        let credential: BootstrapReadConnection
        do {
            credential = try await model.account.bootstrapRead(
                to: desktop,
                engine: engine,
            )
        } catch {
            if (error as? AccountError)?.code == "DESKTOP_NEEDS_UPDATE" {
                return .failure(.needsUpdate("bootstrap-read.v1"))
            }
            return .failure(.failed(.connectionFailed))
        }
        let host = temporaryOfficialHost(
            desktop: desktop,
            credential: credential,
            existing: existing,
            engine: engine.wireName,
        )
        let reading = await OnboardingBootstrapTransport.read(
            host: host,
            accountId: accountId,
            relayHeaders: model.liveActivityRelayHeaders,
            routeSettings: routeSettings,
            agentId: engine.wireName,
        )
        if let canonical = reading.handshakeHostId {
            _ = OnboardingCanonicalHostMap.remember(
                accountId: accountId,
                directoryDeviceId: desktop.deviceId,
                canonicalHostId: canonical,
            )
        }
        return outcome(reading)
    }

    private func temporaryOfficialHost(
        desktop: AccountDesktop,
        credential: BootstrapReadConnection,
        existing: PairedHost?,
        engine: String?,
    ) -> PairedHost {
        PairedHost(
            hostId: desktop.deviceId,
            hostName: existing?.hostName ?? desktop.name,
            authority: existing?.authority,
            deviceId: desktop.deviceId,
            deviceToken: credential.token,
            baseURL: accountRoomURL(room: credential.room),
            label: model?.accountLabel(for: desktop.deviceId),
            netEndpointId: existing?.netEndpointId,
            desktop: existing?.desktop,
            engine: engine,
            knownEngines: existing?.knownEngines,
        )
    }

    private func readSelfHostedAgent(
        _ candidate: OnboardingSyncCoordinator.Candidate,
    ) async -> OnboardingSyncCoordinator.AgentReadOutcome {
        guard let model,
              candidate.source == .selfHostedPairing,
              let expectedHostId = candidate.expectedHostId,
              let host = model.hostsOnCurrentServer.first(where: {
                  $0.hostId == expectedHostId
                      && $0.baseURL.flatMap(RelayTier.canonicalOrigin) == server.canonicalOrigin
              })
        else {
            return .failure(.unavailable)
        }

        let reading = await OnboardingBootstrapTransport.read(
            host: host,
            relayHeaders: model.liveActivityRelayHeaders,
            routeSettings: routeSettings,
            scopeHostId: host.hostId,
            agentId: candidate.expectedAgentId,
        )
        if let canonical = reading.handshakeHostId, canonical != host.hostId {
            return .failure(.failed(.malformedSnapshot))
        }
        return outcome(reading)
    }

    private func outcome(
        _ reading: OnboardingBootstrapReading,
    ) -> OnboardingSyncCoordinator.AgentReadOutcome {
        if let snapshot = reading.snapshot {
            return .snapshot(snapshot)
        }
        if reading.timedOut {
            return .failure(.timedOut)
        }
        switch reading.state {
        case .offline:
            return .failure(.unavailable)
        case .needsUpdate(let capability):
            return .failure(.needsUpdate(capability))
        case .agentUnsupported(let kind):
            return .failure(.unsupported(kind))
        case .readFailed(let failure):
            return .failure(.failed(failure))
        case .quarantined:
            return .failure(.failed(.malformedSnapshot))
        case .registered, .verifying, .syncing, .ready, .revoked:
            return .failure(.failed(.malformedSnapshot))
        }
    }

    private var routeSettings: LiveActivityHostConnection.RouteSettings {
        guard let model else {
            return .init(localNetworkFirst: false, directConnection: false)
        }
        return .init(
            localNetworkFirst: model.settings.values.localNetworkFirst,
            directConnection: model.settings.values.directConnection,
        )
    }

    private func authorityHostForEntry(
        _ entry: OnboardingSyncCoordinator.FirstScreenEntry,
        model: AppModel,
    ) async -> PairedHost? {
        switch server.serverMode {
        case .official:
            guard let accountId = server.accountId else { return nil }
            let directoryDeviceIds = Set(officialDesktops.keys)
                .union(model.account.desktops.map(\.deviceId))
            let resolution: OnboardingAdoptionAuthority.Resolution
            switch OnboardingAdoptionAuthority.resolveOfficial(
                entry: entry,
                server: server,
                directoryDeviceIds: directoryDeviceIds,
                canonicalHostIds: OnboardingCanonicalHostMap.canonicalHostIds(
                    accountId: accountId,
                ),
            ) {
            case .success(let resolved):
                resolution = resolved
            case .failure:
                return nil
            }

            let directoryDeviceId = resolution.directoryDeviceId
            // Reentry after a completed adoption keeps the exact host and its
            // already-minted token. It must not ask the relay for a second
            // writable credential for the same machine.
            if let adopted = model.hostsOnCurrentServer.first(where: {
                ($0.deviceId == directoryDeviceId
                    || $0.hostId == directoryDeviceId)
                    && !$0.deviceToken.isEmpty
            }) {
                return adopted
            }

            guard let desktop = officialDesktop(
                for: directoryDeviceId,
                model: model,
            ) else { return nil }
            guard let engine = AgentEngine(rawValue: entry.snapshot.scope.agentId)
            else { return nil }

            do {
                let connection = try await model.account.connect(
                    to: desktop,
                    engine: engine,
                )
                return PairedHost(
                    hostId: directoryDeviceId,
                    hostName: desktop.name,
                    authority: nil,
                    deviceId: directoryDeviceId,
                    deviceToken: connection.token,
                    baseURL: accountRoomURL(room: connection.room),
                    label: model.accountLabel(for: directoryDeviceId),
                    engine: entry.snapshot.scope.agentId,
                )
            } catch {
                // The exact row is still the only machine this entry may open.
                // A failed mint leaves the cached first screen usable offline;
                // it never becomes a different directory row.
                return PairedHost(
                    hostId: directoryDeviceId,
                    hostName: desktop.name,
                    authority: nil,
                    deviceId: directoryDeviceId,
                    deviceToken: "",
                    baseURL: nil,
                    label: model.accountLabel(for: directoryDeviceId),
                    engine: entry.snapshot.scope.agentId,
                )
            }
        case .selfHosted:
            let knownHostIds = Set(model.hostsOnCurrentServer.map(\.hostId))
            switch OnboardingAdoptionAuthority.resolveSelfHosted(
                entry: entry,
                server: server,
                knownHostIds: knownHostIds,
            ) {
            case .success(let hostId):
                return model.hostsOnCurrentServer.first(where: {
                    $0.hostId == hostId
                        && $0.baseURL.flatMap(RelayTier.canonicalOrigin)
                        == server.canonicalOrigin
                })
            case .failure:
                return nil
            }
        case .local:
            return nil
        }
    }

    private func officialDesktop(
        for directoryDeviceId: String,
        model: AppModel,
    ) -> AccountDesktop? {
        if let desktop = officialDesktops[directoryDeviceId] {
            return desktop
        }
        return model.account.desktops.first {
            $0.deviceId == directoryDeviceId
        }
    }

    private func accountRoomURL(room: String) -> String {
        AccountController.origin
            .appendingPathComponent("r")
            .appendingPathComponent(room)
            .absoluteString
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private static func rosterFailure(
        for error: any Error,
    ) -> OnboardingSyncCoordinator.RosterFailure {
        if let account = error as? AccountError {
            if account.requiresReauthentication { return .unauthorized }
            if account.status == 0 || account.retryable { return .unavailable }
            if account.code == AccountErrorCode.malformedResponse {
                return .malformedResponse
            }
        }
        if error is URLError { return .unavailable }
        return .malformedResponse
    }
}
