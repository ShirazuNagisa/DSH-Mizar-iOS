//
//  OnboardingBootstrapTransport.swift
//  DSH-Mizar
//
//  A bounded, read-only connection for one onboarding desktop.
//

import Foundation
import MizarKit

/// The result of one short onboarding read.
///
/// A supported catalog is preserved as the complete `JSONValue` returned by the
/// host. The readiness layer owns persistence and can store that value without
/// this transport inventing a narrower catalog model.
struct OnboardingBootstrapReading: Sendable, Equatable {
    let state: OnboardingReadinessState
    let snapshot: FirstScreenSnapshot?
    let timedOut: Bool
    let handshakeHostId: String?

    init(
        state: OnboardingReadinessState,
        snapshot: FirstScreenSnapshot?,
        timedOut: Bool = false,
        handshakeHostId: String? = nil,
    ) {
        self.state = state
        self.snapshot = snapshot
        self.timedOut = timedOut
        self.handshakeHostId = handshakeHostId
    }

    static func unavailable() -> Self {
        Self(state: .offline, snapshot: nil)
    }

    static func timeout() -> Self {
        Self(state: .offline, snapshot: nil, timedOut: true)
    }

    static func failed(
        _ failure: OnboardingReadFailure,
        handshakeHostId: String? = nil,
    ) -> Self {
        Self(
            state: .readFailed(failure),
            snapshot: nil,
            handshakeHostId: handshakeHostId,
        )
    }

    static func needsUpdate(
        _ hostCapability: String,
        handshakeHostId: String? = nil,
    ) -> Self {
        Self(
            state: .needsUpdate(hostCapability),
            snapshot: nil,
            handshakeHostId: handshakeHostId,
        )
    }

    static func unsupported(
        _ kind: AgentCapabilityKind,
        handshakeHostId: String? = nil,
    ) -> Self {
        Self(
            state: .agentUnsupported(kind),
            snapshot: nil,
            handshakeHostId: handshakeHostId,
        )
    }
}

/// One host-scoped discovery answer. Discovery may read only `host.info`.
enum OnboardingBootstrapDiscoveryResult: Sendable, Equatable {
    case discovered(agentId: String, handshakeHostId: String)
    case needsUpdate(String, handshakeHostId: String?)
    case failed(OnboardingReadFailure, handshakeHostId: String?)
    case unavailable
    case timedOut
}

/// One independent read-only connection, closed before this value returns.
enum OnboardingBootstrapTransport {
    private static let defaultTimeout: Duration = .seconds(15)

    /// Discover the host's authoritative first installed agent.
    ///
    /// The credential used here must be the desktop's host-only discovery
    /// token. This method asks `host.info` and nothing else, then closes.
    static func discoverDefaultAgent(
        host: PairedHost,
        accountId: String? = nil,
        relayHeaders: [String: String] = [:],
        routeSettings: LiveActivityHostConnection.RouteSettings = .persisted,
        scopeHostId: String? = nil,
        timeout: Duration = defaultTimeout,
    ) async -> OnboardingBootstrapDiscoveryResult {
        enum Event: Sendable {
            case result(OnboardingBootstrapDiscoveryResult)
            case timedOut
        }

        return await withTaskGroup(of: Event?.self) { group in
            group.addTask {
                .result(
                    await discoverOnce(
                        host: host,
                        accountId: accountId,
                        relayHeaders: relayHeaders,
                        routeSettings: routeSettings,
                        scopeHostId: scopeHostId,
                    ),
                )
            }
            group.addTask {
                do {
                    try await Task.sleep(for: timeout)
                    return Task.isCancelled ? nil : .timedOut
                } catch {
                    return nil
                }
            }

            let first = await group.next() ?? nil
            group.cancelAll()
            guard let first else { return .unavailable }
            switch first {
            case .result(let result): return result
            case .timedOut: return .timedOut
            }
        }
    }

    /// Read the first-screen facts for one desktop.
    ///
    /// This method does not install or replace the AppModel connection. It opens
    /// one route-selected connection, performs only the onboarding reads, and
    /// disconnects on every return path.
    static func read(
        host: PairedHost,
        accountId: String? = nil,
        relayHeaders: [String: String] = [:],
        routeSettings: LiveActivityHostConnection.RouteSettings = .persisted,
        scopeHostId: String? = nil,
        agentId: String? = nil,
        timeout: Duration = defaultTimeout,
        now: @escaping @Sendable () -> Date = { Date() },
    ) async -> OnboardingBootstrapReading {
        enum Event: Sendable {
            case reading(OnboardingBootstrapReading)
            case timedOut
        }

        return await withTaskGroup(of: Event?.self) { group in
            group.addTask {
                .reading(
                    await readOnce(
                        host: host,
                        accountId: accountId,
                        relayHeaders: relayHeaders,
                        routeSettings: routeSettings,
                        scopeHostId: scopeHostId,
                        agentId: agentId,
                        now: now,
                    ),
                )
            }
            group.addTask {
                do {
                    try await Task.sleep(for: timeout)
                    return Task.isCancelled ? nil : .timedOut
                } catch {
                    return nil
                }
            }

            let first = await group.next() ?? nil
            group.cancelAll()
            guard let first else { return .unavailable() }
            switch first {
            case .reading(let reading): return reading
            case .timedOut: return .timeout()
            }
        }
    }

    private static func readOnce(
        host: PairedHost,
        accountId: String?,
        relayHeaders: [String: String],
        routeSettings: LiveActivityHostConnection.RouteSettings,
        scopeHostId: String?,
        agentId: String?,
        now: @Sendable () -> Date,
    ) async -> OnboardingBootstrapReading {
        let opened = await LiveActivityHostConnection.open(
            host: host,
            relayHeaders: relayHeaders,
            accountId: accountId,
            routeSettings: routeSettings,
        )
        guard let connection = opened else {
            return .unavailable()
        }
        guard !Task.isCancelled else {
            await connection.disconnect()
            return .unavailable()
        }

        let result = await readOnConnection(
            connection,
            host: host,
            accountId: accountId,
            scopeHostId: scopeHostId,
            requestedAgentId: agentId,
            now: now,
        )
        await connection.disconnect()
        return result
    }

    private static func discoverOnce(
        host: PairedHost,
        accountId: String?,
        relayHeaders: [String: String],
        routeSettings: LiveActivityHostConnection.RouteSettings,
        scopeHostId: String?,
    ) async -> OnboardingBootstrapDiscoveryResult {
        let opened = await LiveActivityHostConnection.open(
            host: host,
            relayHeaders: relayHeaders,
            accountId: accountId,
            routeSettings: routeSettings,
        )
        guard let connection = opened else { return .unavailable }
        guard !Task.isCancelled else {
            await connection.disconnect()
            return .unavailable
        }

        let result = await discoverOnConnection(
            connection,
            scopeHostId: scopeHostId,
        )
        await connection.disconnect()
        return result
    }

    private static func discoverOnConnection(
        _ connection: MizarConnection,
        scopeHostId: String?,
    ) async -> OnboardingBootstrapDiscoveryResult {
        let info: BootstrapHostInfo
        do {
            info = try await connection.call("host.info", as: BootstrapHostInfo.self)
        } catch {
            return .failed(.connectionFailed, handshakeHostId: nil)
        }
        if let scopeHostId, scopeHostId != info.hostId {
            return .failed(.malformedSnapshot, handshakeHostId: info.hostId)
        }

        let hostCapabilities = Set(info.plugin?.capabilities ?? [])
        if !hostCapabilities.contains(OnboardingCapability.iosBootstrapV1) {
            return .needsUpdate(
                OnboardingCapability.iosBootstrapV1,
                handshakeHostId: info.hostId,
            )
        }
        if !hostCapabilities.contains(OnboardingCapability.agentCapabilitiesV1) {
            return .needsUpdate(
                OnboardingCapability.agentCapabilitiesV1,
                handshakeHostId: info.hostId,
            )
        }

        guard let agentId = defaultDiscoveredAgentId(in: info) else {
            return .failed(.agentCapabilitiesMissing, handshakeHostId: info.hostId)
        }
        return .discovered(
            agentId: agentId,
            handshakeHostId: info.hostId,
        )
    }

    static func defaultDiscoveredAgentId(
        in info: BootstrapHostInfo,
    ) -> String? {
        let recognized = info.engines.filter {
            AgentEngine(rawValue: $0.id) != nil
        }
        return (recognized.first(where: { $0.connected != false })
            ?? recognized.first)?.id
    }

    private static func readOnConnection(
        _ connection: MizarConnection,
        host: PairedHost,
        accountId: String?,
        scopeHostId: String?,
        requestedAgentId: String?,
        now: @Sendable () -> Date,
    ) async -> OnboardingBootstrapReading {
        let info: BootstrapHostInfo
        do {
            info = try await connection.call("host.info", as: BootstrapHostInfo.self)
        } catch {
            return .failed(.connectionFailed)
        }
        if let scopeHostId, scopeHostId != info.hostId {
            return .failed(.malformedSnapshot)
        }

        let hostCapabilities = Set(info.plugin?.capabilities ?? [])
        if !hostCapabilities.contains(OnboardingCapability.iosBootstrapV1) {
            return .needsUpdate(
                OnboardingCapability.iosBootstrapV1,
                handshakeHostId: info.hostId,
            )
        }
        if !hostCapabilities.contains(OnboardingCapability.agentCapabilitiesV1) {
            return .needsUpdate(
                OnboardingCapability.agentCapabilitiesV1,
                handshakeHostId: info.hostId,
            )
        }

        guard let agentId = defaultAgentId(
            for: host,
            info: info,
            requested: requestedAgentId,
        ),
              let agent = info.engines.first(where: { $0.id == agentId }),
              let capabilities = agent.capabilities
        else {
            return .failed(.agentCapabilitiesMissing, handshakeHostId: info.hostId)
        }

        if let unknown = capabilities.unknownCapabilities.first {
            return .failed(.agentCapabilityUnknown(unknown), handshakeHostId: info.hostId)
        }

        guard let workspacesSupport = capabilities.workspaces?.supported else {
            return .failed(.agentCapabilitiesMissing, handshakeHostId: info.hostId)
        }
        if !workspacesSupport {
            return .unsupported(.workspaces, handshakeHostId: info.hostId)
        }

        guard let sessionsSupport = capabilities.sessions?.supported else {
            return .failed(.agentCapabilitiesMissing, handshakeHostId: info.hostId)
        }
        if !sessionsSupport {
            return .unsupported(.sessions, handshakeHostId: info.hostId)
        }

        guard let statsSupport = capabilities.stats?.supported else {
            return .failed(.agentCapabilitiesMissing, handshakeHostId: info.hostId)
        }

        let payload = JSONValue.object(["bootstrapEngine": .string(agentId)])

        let sessions: SessionListResult
        do {
            sessions = try await connection.call(
                "session.list",
                payload: payload,
                as: SessionListResult.self,
            )
        } catch {
            return .failed(.sessionReadFailed, handshakeHostId: info.hostId)
        }

        let workspaces: WorkspaceListResult
        do {
            workspaces = try await connection.call(
                "workspace.list",
                payload: payload,
                as: WorkspaceListResult.self,
            )
        } catch {
            return .failed(.workspaceReadFailed, handshakeHostId: info.hostId)
        }
        guard workspaces.complete else {
            return .failed(.workspaceReadFailed, handshakeHostId: info.hostId)
        }

        let usage: FirstScreenUsage
        if statsSupport {
            do {
                usage = .supported(
                    try await connection.call(
                        "usage.overview",
                        payload: payload,
                        as: UsageOverview.self,
                    ),
                )
            } catch {
                return .failed(.usageReadFailed, handshakeHostId: info.hostId)
            }
        } else {
            usage = .unsupported
        }

        let modelCatalog: JSONValue?
        if capabilities.models?.supported == true {
            do {
                modelCatalog = try await connection.call(
                    "model.catalog",
                    payload: payload,
                    as: JSONValue.self,
                )
            } catch {
                return .failed(.modelCatalogReadFailed, handshakeHostId: info.hostId)
            }
        } else {
            modelCatalog = nil
        }

        let permissionsCatalog: JSONValue?
        if capabilities.permissions?.supported == true {
            do {
                permissionsCatalog = try await connection.call(
                    "permissions.catalog",
                    payload: payload,
                    as: JSONValue.self,
                )
            } catch {
                return .failed(.permissionsCatalogReadFailed, handshakeHostId: info.hostId)
            }
        } else {
            permissionsCatalog = nil
        }

        guard let scope = agentScope(
            host: host,
            accountId: accountId,
            hostId: scopeHostId ?? info.hostId,
            agentId: agentId,
        ) else {
            return OnboardingBootstrapReading(
                state: .quarantined,
                snapshot: nil,
                handshakeHostId: info.hostId,
            )
        }

        let agents = info.engines.map {
            FirstScreenAgent(
                id: $0.id,
                label: $0.label,
                capabilities: $0.capabilities,
            )
        }
        guard let snapshot = FirstScreenSnapshot(
            scope: scope,
            hostCapabilities: Array(hostCapabilities),
            agents: agents,
            sessions: sessions.items,
            workspaces: workspaces.items,
            usage: usage,
            modelCatalog: modelCatalog,
            permissionsCatalog: permissionsCatalog,
            savedAt: now(),
        ) else {
            return .failed(.malformedSnapshot, handshakeHostId: info.hostId)
        }

        return OnboardingBootstrapReading(
            state: .syncing,
            snapshot: snapshot,
            handshakeHostId: info.hostId,
        )
    }

    private static func defaultAgentId(
        for host: PairedHost,
        info: BootstrapHostInfo,
        requested: String?,
    ) -> String? {
        if let requested,
           info.engines.contains(where: { $0.id == requested }) {
            return requested
        }
        if let remembered = host.engine,
           info.engines.contains(where: { $0.id == remembered }) {
            return remembered
        }
        return info.engines.first(where: { $0.connected != false })?.id
            ?? info.engines.first?.id
    }

    private static func agentScope(
        host: PairedHost,
        accountId: String?,
        hostId: String,
        agentId: String,
    ) -> RemoteAgentScope? {
        let cleanAccount = accountId?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cleanAccount, !cleanAccount.isEmpty {
            return .official(
                accountId: cleanAccount,
                hostId: hostId,
                agentId: agentId,
            )
        }
        guard let baseURL = host.baseURL,
              let origin = RelayTier.canonicalOrigin(baseURL)
        else {
            return nil
        }
        return .selfHosted(
            origin: origin,
            hostId: hostId,
            agentId: agentId,
        )
    }
}
