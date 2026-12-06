//
//  OnboardingReadiness.swift
//  MizarKit
//
//  The identity and durable facts an iOS bootstrap can safely build from.
//
//  A host id is not enough to identify a desktop: the same self-hosted host can
//  appear under two relay origins, and the same agent id can exist on several
//  computers. A first screen is ready only after its complete snapshot has been
//  written under that full identity and read back successfully.
//

import CryptoKit
import Foundation

// MARK: - Scope

/// The three places in which bootstrap state can live.
public enum RemoteServerMode: String, Codable, Hashable, Sendable, CaseIterable {
    /// The account-backed relay.
    case official
    /// A relay addressed by one exact normalized origin.
    case selfHosted
    /// The on-device agent, which has no remote credentials.
    case local
}

/// The server part of every remote identity.
public struct RemoteServerScope: Codable, Hashable, Sendable {
    public let serverMode: RemoteServerMode
    public let canonicalOrigin: String
    public let accountId: String?

    /// Build a server scope after validating the combination of fields.
    ///
    /// Official scopes require a stable account id. Self-hosted scopes require
    /// one exact HTTPS origin and deliberately carry no account id. Local scopes
    /// use the fixed on-device origin and also carry no remote account.
    public init?(
        serverMode: RemoteServerMode,
        canonicalOrigin: String,
        accountId: String? = nil,
    ) {
        let cleanAccount = accountId?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nonEmpty

        switch serverMode {
        case .official:
            guard let official = RelayTier.canonicalOrigin(RelayTier.unifiedBaseURL),
                  let origin = RelayTier.canonicalOrigin(canonicalOrigin),
                  origin == official,
                  let cleanAccount
            else { return nil }
            self.serverMode = serverMode
            self.canonicalOrigin = origin
            self.accountId = cleanAccount
        case .selfHosted:
            guard cleanAccount == nil,
                  let origin = ServerSelection(
                    mode: .selfHosted,
                    origin: canonicalOrigin,
                  ).normalizedOrigin
            else { return nil }
            self.serverMode = serverMode
            self.canonicalOrigin = origin
            self.accountId = nil
        case .local:
            guard cleanAccount == nil,
                  canonicalOrigin == Self.localOrigin
            else { return nil }
            self.serverMode = serverMode
            self.canonicalOrigin = canonicalOrigin
            self.accountId = nil
        }
    }

    /// The stable local-server identifier.
    public static let localOrigin = "local://on-device"

    /// The exact origin of the official account relay.
    public static var officialOrigin: String {
        RelayTier.canonicalOrigin(RelayTier.unifiedBaseURL) ?? RelayTier.unifiedBaseURL
    }

    private enum CodingKeys: String, CodingKey {
        case serverMode
        case canonicalOrigin
        case accountId
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let decoded = Self(
            serverMode: try values.decode(RemoteServerMode.self, forKey: .serverMode),
            canonicalOrigin: try values.decode(String.self, forKey: .canonicalOrigin),
            accountId: try values.decodeIfPresent(String.self, forKey: .accountId),
        )
        guard let decoded else {
            throw DecodingError.dataCorrupted(
                .init(
                    codingPath: decoder.codingPath,
                    debugDescription: "The remote server scope is incomplete or not canonical.",
                ),
            )
        }
        self = decoded
    }

    fileprivate var storageIdentity: String {
        ScopeIdentity.storageString(
            serverMode.rawValue,
            canonicalOrigin,
            accountId,
        )
    }
}

/// The compound identity of one agent on one computer.
///
/// `accountId` is part of the official index. It is `nil` for self-hosted and
/// local scopes, where `canonicalOrigin` and the host identity carry the
/// distinction instead.
public struct RemoteAgentScope: Codable, Hashable, Sendable {
    public let serverMode: RemoteServerMode
    public let canonicalOrigin: String
    public let accountId: String?
    public let hostId: String
    public let agentId: String

    /// Build an agent scope with a validated server and non-empty host and
    /// agent ids.
    public init?(
        serverMode: RemoteServerMode,
        canonicalOrigin: String,
        accountId: String? = nil,
        hostId: String,
        agentId: String,
    ) {
        guard let server = RemoteServerScope(
            serverMode: serverMode,
            canonicalOrigin: canonicalOrigin,
            accountId: accountId,
        ),
            let cleanHost = hostId.nonEmpty,
            let cleanAgent = agentId.nonEmpty
        else { return nil }

        self.serverMode = server.serverMode
        self.canonicalOrigin = server.canonicalOrigin
        self.accountId = server.accountId
        self.hostId = cleanHost
        self.agentId = cleanAgent
    }

    /// An agent on the official account relay.
    public static func official(
        accountId: String,
        hostId: String,
        agentId: String,
    ) -> Self? {
        Self(
            serverMode: .official,
            canonicalOrigin: RemoteServerScope.officialOrigin,
            accountId: accountId,
            hostId: hostId,
            agentId: agentId,
        )
    }

    /// An agent on one exact self-hosted relay origin.
    public static func selfHosted(
        origin: String,
        hostId: String,
        agentId: String,
    ) -> Self? {
        Self(
            serverMode: .selfHosted,
            canonicalOrigin: origin,
            hostId: hostId,
            agentId: agentId,
        )
    }

    /// The agent running inside this app.
    public static func local(hostId: String, agentId: String) -> Self? {
        Self(
            serverMode: .local,
            canonicalOrigin: RemoteServerScope.localOrigin,
            hostId: hostId,
            agentId: agentId,
        )
    }

    /// The server portion of this identity.
    public var serverScope: RemoteServerScope? {
        RemoteServerScope(
            serverMode: serverMode,
            canonicalOrigin: canonicalOrigin,
            accountId: accountId,
        )
    }

    private enum CodingKeys: String, CodingKey {
        case serverMode
        case canonicalOrigin
        case accountId
        case hostId
        case agentId
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let decoded = Self(
            serverMode: try values.decode(RemoteServerMode.self, forKey: .serverMode),
            canonicalOrigin: try values.decode(String.self, forKey: .canonicalOrigin),
            accountId: try values.decodeIfPresent(String.self, forKey: .accountId),
            hostId: try values.decode(String.self, forKey: .hostId),
            agentId: try values.decode(String.self, forKey: .agentId),
        )
        guard let decoded else {
            throw DecodingError.dataCorrupted(
                .init(
                    codingPath: decoder.codingPath,
                    debugDescription: "The remote agent scope is incomplete or not canonical.",
                ),
            )
        }
        self = decoded
    }

    fileprivate var storageIdentity: String {
        ScopeIdentity.storageString(
            serverMode.rawValue,
            canonicalOrigin,
            accountId,
            hostId,
            agentId,
        )
    }
}

/// The compound identity of one session.
public struct RemoteSessionScope: Codable, Hashable, Sendable {
    public let agent: RemoteAgentScope
    public let sessionId: String

    public init(agent: RemoteAgentScope, sessionId: String) {
        self.agent = agent
        self.sessionId = sessionId
    }
}

private enum ScopeIdentity {
    static func storageString(_ components: String?...) -> String {
        components.map { value in
            guard let value else { return "-" }
            return "\(value.utf8.count):\(value)"
        }.joined(separator: "|")
    }
}

private extension String {
    var nonEmpty: String? {
        let clean = trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : clean
    }
}

// MARK: - Host capability contract

/// Capability names that gate the first-screen protocol.
public enum OnboardingCapability {
    /// The host-level first-screen contract.
    public static let iosBootstrapV1 = "ios.bootstrap.v1"
    /// The per-agent settings and catalogue contract.
    public static let agentCapabilitiesV1 = "agent.capabilities.v1"
}

/// The capabilities whose declaration is required for every agent row.
public enum AgentCapabilityKind: String, Codable, Hashable, Sendable, CaseIterable {
    case workspaces
    case sessions
    case stats
    case models
    case reasoningEffort
    case permissions
}

/// One declared capability.
///
/// A missing declaration is represented by the enclosing optional being
/// `nil`. It is not the same answer as `supported: false`.
public struct AgentCapabilitySupport: Codable, Hashable, Sendable {
    public let supported: Bool

    public init(supported: Bool) {
        self.supported = supported
    }
}

/// The per-agent capability object in `host.info.engines[].capabilities`.
///
/// Unknown members are omitted. Older hosts omit the whole object, which these
/// optionals preserve instead of converting it into six `false` answers.
public struct AgentCapabilities: Codable, Hashable, Sendable {
    public let workspaces: AgentCapabilitySupport?
    public let sessions: AgentCapabilitySupport?
    public let stats: AgentCapabilitySupport?
    public let models: AgentCapabilitySupport?
    public let reasoningEffort: AgentCapabilitySupport?
    public let permissions: AgentCapabilitySupport?

    public init(
        workspaces: AgentCapabilitySupport? = nil,
        sessions: AgentCapabilitySupport? = nil,
        stats: AgentCapabilitySupport? = nil,
        models: AgentCapabilitySupport? = nil,
        reasoningEffort: AgentCapabilitySupport? = nil,
        permissions: AgentCapabilitySupport? = nil,
    ) {
        self.workspaces = workspaces
        self.sessions = sessions
        self.stats = stats
        self.models = models
        self.reasoningEffort = reasoningEffort
        self.permissions = permissions
    }

    public func support(for kind: AgentCapabilityKind) -> AgentCapabilitySupport? {
        switch kind {
        case .workspaces: workspaces
        case .sessions: sessions
        case .stats: stats
        case .models: models
        case .reasoningEffort: reasoningEffort
        case .permissions: permissions
        }
    }

    /// The list of declarations a current host omitted.
    public var unknownCapabilities: [AgentCapabilityKind] {
        AgentCapabilityKind.allCases.filter { support(for: $0) == nil }
    }
}

/// One `host.info.engines[]` row with the bootstrap capability contract.
///
/// This is a separate decode surface so the new contract can be adopted by the
/// connection layer without changing the existing `HostInfo` model in this
/// slice.
public struct BootstrapHostEngine: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let label: String?
    public let connected: Bool?
    public let detail: String?
    public let capabilities: AgentCapabilities?

    public init(
        id: String,
        label: String? = nil,
        connected: Bool? = nil,
        detail: String? = nil,
        capabilities: AgentCapabilities? = nil,
    ) {
        self.id = id
        self.label = label
        self.connected = connected
        self.detail = detail
        self.capabilities = capabilities
    }
}

/// The `host.info` fields bootstrap needs, including plugin capabilities.
public struct BootstrapHostInfo: Decodable, Equatable, Sendable {
    public let hostId: String
    public let hostName: String?
    public let plugin: HostPlugin?
    public let engines: [BootstrapHostEngine]

    private enum CodingKeys: String, CodingKey {
        case hostId
        case hostName
        case plugin
        case engines
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        hostId = try values.decode(String.self, forKey: .hostId)
        hostName = try values.decodeIfPresent(String.self, forKey: .hostName)
        plugin = try values.decodeIfPresent(HostPlugin.self, forKey: .plugin)
        engines = try values.decodeIfPresent([BootstrapHostEngine].self, forKey: .engines) ?? []
    }

    /// Whether the host advertises both host-level bootstrap capabilities.
    public var supportsIOSBootstrap: Bool {
        guard let plugin else { return false }
        let capabilities = Set(plugin.capabilities)
        return capabilities.contains(OnboardingCapability.iosBootstrapV1)
            && capabilities.contains(OnboardingCapability.agentCapabilitiesV1)
    }
}

// MARK: - Ready first screen

/// The usage answer stored with a first screen.
///
/// A read failure is never represented here. It is recorded as a readiness
/// failure and cannot produce a snapshot.
public enum FirstScreenUsage: Codable, Equatable, Sendable {
    case supported(UsageOverview)
    case unsupported
}

/// One agent in the persisted first-screen roster.
public struct FirstScreenAgent: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let label: String?
    public let capabilities: AgentCapabilities?

    public init(
        id: String,
        label: String? = nil,
        capabilities: AgentCapabilities? = nil,
    ) {
        self.id = id
        self.label = label
        self.capabilities = capabilities
    }
}

/// Everything needed to draw the first screen without the network.
public struct FirstScreenSnapshot: Codable, Equatable, Sendable {
    public let scope: RemoteAgentScope
    public let hostCapabilities: [String]
    public let agents: [FirstScreenAgent]
    public let sessionIndex: SessionIndex
    public let usage: FirstScreenUsage
    /// The default agent's complete model catalogue, kept as its decoded JSON
    /// value so this foundation does not create a second typed model contract.
    ///
    /// `nil` means the agent explicitly declared `models.supported == false`.
    public let modelCatalog: JSONValue?
    /// The default agent's complete permission catalogue. `nil` is reserved for
    /// an explicit `permissions.supported == false`.
    public let permissionsCatalog: JSONValue?
    public let savedAt: Date

    /// Build a snapshot only from successful, authoritative reads.
    ///
    /// Empty `sessions` and `workspaces` arrays are valid answers. Passing
    /// `nil` for either is unknown and is rejected rather than stored as empty.
    public init?(
        scope: RemoteAgentScope,
        hostCapabilities: [String],
        agents: [FirstScreenAgent],
        sessions: [SessionRow],
        titles: [String: String] = [:],
        workspaces: [WorkspaceRow],
        usage: FirstScreenUsage,
        modelCatalog: JSONValue?,
        permissionsCatalog: JSONValue?,
        savedAt: Date,
    ) {
        guard agents.contains(where: { $0.id == scope.agentId }),
              sessions.allSatisfy({ !$0.sessionId.isEmpty })
        else { return nil }

        let capabilities = agents.first(where: { $0.id == scope.agentId })?.capabilities
        guard Self.hasExpectedCatalog(
            capabilities?.models?.supported,
            value: modelCatalog,
        ),
            Self.hasExpectedCatalog(
                capabilities?.permissions?.supported,
                value: permissionsCatalog,
            )
        else { return nil }

        self.scope = scope
        self.hostCapabilities = hostCapabilities
        self.agents = agents
        self.sessionIndex = SessionIndex(
            hostId: scope.hostId,
            sessions: sessions,
            titles: titles,
            workspaces: workspaces,
            updatedAt: Self.millisecondDate(savedAt),
        )
        self.usage = usage
        self.modelCatalog = modelCatalog
        self.permissionsCatalog = permissionsCatalog
        self.savedAt = Self.millisecondDate(savedAt)
    }

    /// A supported capability needs a value. An explicit unsupported capability
    /// needs no value. An omitted declaration is unknown, and validation moves
    /// to the readiness writer so it can publish a retryable read failure.
    private static func hasExpectedCatalog(
        _ supported: Bool?,
        value: JSONValue?,
    ) -> Bool {
        switch supported {
        case true?: value?.objectValue != nil
        case false?: value == nil
        case nil: true
        }
    }

    private static func millisecondDate(_ date: Date) -> Date {
        Date(
            timeIntervalSince1970:
                (date.timeIntervalSince1970 * 1_000).rounded() / 1_000,
        )
    }
}

/// Why an agent row cannot currently become ready.
public enum OnboardingReadFailure: Codable, Hashable, Sendable {
    case hostCapabilityMissing(String)
    case agentCapabilitiesMissing
    case agentCapabilityUnknown(AgentCapabilityKind)
    case sessionReadFailed
    case workspaceReadFailed
    case usageReadFailed
    case modelCatalogReadFailed
    case permissionsCatalogReadFailed
    case malformedSnapshot
    case persistenceFailed
    case connectionFailed
}

/// The first-screen states the bootstrap surface can publish.
public enum OnboardingReadinessState: Codable, Hashable, Sendable {
    case registered
    case verifying
    case needsUpdate(String)
    case syncing
    case ready
    case offline
    case readFailed(OnboardingReadFailure)
    case agentUnsupported(AgentCapabilityKind)
    case revoked
    case quarantined
}

/// One agent's state and its last successfully persisted first screen.
public struct OnboardingReadinessRecord: Codable, Equatable, Sendable {
    public let state: OnboardingReadinessState
    public let snapshot: FirstScreenSnapshot?

    public init(
        state: OnboardingReadinessState,
        snapshot: FirstScreenSnapshot? = nil,
    ) {
        self.state = state
        self.snapshot = snapshot
    }
}

// MARK: - Official directory roster

/// One desktop as the official directory describes it.
public struct OfficialDesktopDirectoryEntry: Codable, Hashable, Sendable {
    public let deviceId: String
    public let displayName: String?
    public let platform: String?
    public let deviceKind: String?
    public let online: Bool
    public let revoked: Bool

    public init(
        deviceId: String,
        displayName: String? = nil,
        platform: String? = nil,
        deviceKind: String? = nil,
        online: Bool = false,
        revoked: Bool = false,
    ) {
        self.deviceId = deviceId
        self.displayName = displayName
        self.platform = platform
        self.deviceKind = deviceKind
        self.online = online
        self.revoked = revoked
    }

    fileprivate var isRequiredDesktop: Bool {
        if let kind = deviceKind?.lowercased() {
            if kind == "desktop" { return true }
            if ["macos", "windows", "linux", "ios", "android"].contains(kind) {
                return ["macos", "windows", "linux"].contains(kind)
            }
        }
        guard let platform = platform?.lowercased() else { return false }
        return ["macos", "windows", "linux"].contains(platform)
    }
}

/// The result of one official-directory read.
///
/// `.authoritative([])` is a successful zero-desktop answer. `.failed` retains
/// the roster that was already known.
public enum OfficialDesktopDirectoryObservation: Equatable, Sendable {
    case authoritative([OfficialDesktopDirectoryEntry])
    case failed(String)
}

public enum OfficialDesktopRosterObservation: String, Codable, Hashable, Sendable {
    case notLoaded
    case authoritative
    case failed
}

/// A required desktop in the official account's roster.
public struct OfficialDesktopMember: Codable, Equatable, Sendable, Identifiable {
    public let deviceId: String
    public let displayName: String?
    public let platform: String?
    public let deviceKind: String?
    public let online: Bool
    public let revoked: Bool
    public private(set) var agentStates: [RemoteAgentScope: OnboardingReadinessState]

    public var id: String { deviceId }

    public init(
        deviceId: String,
        displayName: String? = nil,
        platform: String? = nil,
        deviceKind: String? = nil,
        online: Bool = false,
        revoked: Bool = false,
        agentStates: [RemoteAgentScope: OnboardingReadinessState] = [:],
    ) {
        self.deviceId = deviceId
        self.displayName = displayName
        self.platform = platform
        self.deviceKind = deviceKind
        self.online = online
        self.revoked = revoked
        self.agentStates = agentStates
    }

    fileprivate mutating func setState(
        _ state: OnboardingReadinessState,
        for scope: RemoteAgentScope,
    ) {
        agentStates[scope] = revoked ? .revoked : state
    }
}

/// The single value the bootstrap roster writer publishes for one account.
public struct OfficialDesktopRoster: Codable, Equatable, Sendable {
    public let members: [OfficialDesktopMember]
    public let observation: OfficialDesktopRosterObservation
    public let lastError: String?

    public init(
        members: [OfficialDesktopMember] = [],
        observation: OfficialDesktopRosterObservation = .notLoaded,
        lastError: String? = nil,
    ) {
        self.members = members
        self.observation = observation
        self.lastError = lastError
    }
}

// MARK: - Durable first-screen storage

/// Durable storage for one first screen per full agent scope.
public protocol FirstScreenSnapshotStore: Sendable {
    func save(_ snapshot: FirstScreenSnapshot) throws
    func load(for scope: RemoteAgentScope) throws -> FirstScreenSnapshot?
}

/// An atomic JSON store under `Application Support/MizarIOS/first-screen`.
public struct FileFirstScreenSnapshotStore: FirstScreenSnapshotStore {
    public let directory: URL

    public init(directory: URL? = nil) {
        if let directory {
            self.directory = directory
        } else {
            let base = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
            ).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
            self.directory = base
                .appendingPathComponent("MizarIOS", isDirectory: true)
                .appendingPathComponent("first-screen", isDirectory: true)
        }
    }

    public func save(_ snapshot: FirstScreenSnapshot) throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        let data = try encoder.encode(snapshot)
        try data.write(to: url(for: snapshot.scope), options: .atomic)
    }

    public func load(for scope: RemoteAgentScope) throws -> FirstScreenSnapshot? {
        let file = url(for: scope)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        let snapshot = try decoder.decode(
            FirstScreenSnapshot.self,
            from: Data(contentsOf: file),
        )
        guard snapshot.scope == scope else {
            throw FirstScreenSnapshotStoreError.scopeMismatch
        }
        return snapshot
    }

    private func url(for scope: RemoteAgentScope) -> URL {
        let digest = SHA256.hash(data: Data(scope.storageIdentity.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return directory.appendingPathComponent("\(digest).json")
    }
}

public enum FirstScreenSnapshotStoreError: Error, Equatable {
    case scopeMismatch
}

// MARK: - Single writer

/// The only writer for roster and first-screen readiness state.
///
/// Its mutating methods are actor-isolated and synchronous, so a directory
/// replacement, a read failure and a disk commit cannot interleave halfway
/// through one another. Network work happens before these methods are called.
public actor OnboardingReadinessStore {
    private let snapshotStore: any FirstScreenSnapshotStore
    private var rosters: [RemoteServerScope: OfficialDesktopRoster] = [:]
    private var records: [RemoteAgentScope: OnboardingReadinessRecord] = [:]

    public init(
        snapshotStore: any FirstScreenSnapshotStore = FileFirstScreenSnapshotStore(),
    ) {
        self.snapshotStore = snapshotStore
    }

    /// Apply one official directory read.
    ///
    /// Only a successful authoritative array changes membership. A failed read
    /// preserves every known member, and an authoritative empty array is the
    /// separate conclusion that the account has no required desktops.
    @discardableResult
    public func applyOfficialDirectory(
        _ observation: OfficialDesktopDirectoryObservation,
        for server: RemoteServerScope,
    ) -> OfficialDesktopRoster {
        guard server.serverMode == .official, server.accountId != nil else {
            let current = rosters[server]
                ?? OfficialDesktopRoster()
            let failed = OfficialDesktopRoster(
                members: current.members,
                observation: .failed,
                lastError: "The roster scope is not an official account.",
            )
            rosters[server] = failed
            return failed
        }

        let current = rosters[server] ?? OfficialDesktopRoster()
        let next: OfficialDesktopRoster
        switch observation {
        case .failed(let reason):
            next = OfficialDesktopRoster(
                members: current.members,
                observation: .failed,
                lastError: reason,
            )
        case .authoritative(let entries):
            let existing = Dictionary(
                uniqueKeysWithValues: current.members.map { ($0.deviceId, $0) },
            )
            var seen = Set<String>()
            let members = entries.compactMap { entry -> OfficialDesktopMember? in
                let deviceId = entry.deviceId.trimmingCharacters(
                    in: .whitespacesAndNewlines,
                )
                guard !deviceId.isEmpty,
                      entry.isRequiredDesktop,
                      seen.insert(deviceId).inserted
                else { return nil }

                if var known = existing[deviceId] {
                    if entry.revoked {
                        for scope in known.agentStates.keys {
                            records[scope] = OnboardingReadinessRecord(
                                state: .revoked,
                                snapshot: records[scope]?.snapshot,
                            )
                        }
                    }
                    known = OfficialDesktopMember(
                        deviceId: known.deviceId,
                        displayName: entry.displayName ?? known.displayName,
                        platform: entry.platform ?? known.platform,
                        deviceKind: entry.deviceKind ?? known.deviceKind,
                        online: entry.online,
                        revoked: entry.revoked,
                        agentStates: entry.revoked
                            ? known.agentStates.mapValues { _ in .revoked }
                            : known.agentStates,
                    )
                    return known
                }

                return OfficialDesktopMember(
                    deviceId: deviceId,
                    displayName: entry.displayName,
                    platform: entry.platform,
                    deviceKind: entry.deviceKind,
                    online: entry.online,
                    revoked: entry.revoked,
                )
            }.sorted { $0.deviceId < $1.deviceId }

            next = OfficialDesktopRoster(
                members: members,
                observation: .authoritative,
            )
        }
        rosters[server] = next
        return next
    }

    /// Attach the verified scope learned from `host.info` to a directory row.
    @discardableResult
    public func bindAgent(
        _ scope: RemoteAgentScope,
        to deviceId: String,
        in server: RemoteServerScope,
    ) -> Bool {
        guard let roster = rosters[server],
              let index = roster.members.firstIndex(where: { $0.deviceId == deviceId }),
              scope.serverScope == server
        else { return false }

        var members = roster.members
        var member = members[index]
        let state = member.revoked
            ? OnboardingReadinessState.revoked
            : records[scope]?.state ?? .registered
        member.setState(state, for: scope)
        members[index] = member
        rosters[server] = OfficialDesktopRoster(
            members: members,
            observation: roster.observation,
            lastError: roster.lastError,
        )
        return true
    }

    /// Publish an offline or in-progress state without deleting a prior ready
    /// snapshot.
    @discardableResult
    public func setState(
        _ state: OnboardingReadinessState,
        for scope: RemoteAgentScope,
    ) -> OnboardingReadinessRecord {
        precondition(
            state != .ready,
            "ready can only be published after a first screen survives a disk round trip",
        )
        return publish(
            OnboardingReadinessRecord(
                state: state,
                snapshot: records[scope]?.snapshot,
            ),
            for: scope,
        )
    }

    /// Record a failed read while preserving the last good snapshot.
    @discardableResult
    public func recordReadFailure(
        _ failure: OnboardingReadFailure,
        for scope: RemoteAgentScope,
    ) -> OnboardingReadinessRecord {
        setState(.readFailed(failure), for: scope)
    }

    /// Validate, atomically write, read back, and only then publish `ready`.
    @discardableResult
    public func completeFirstScreen(
        _ snapshot: FirstScreenSnapshot,
    ) -> OnboardingReadinessRecord {
        let scope = snapshot.scope
        guard scope.serverScope != nil else {
            return setState(.quarantined, for: scope)
        }
        guard snapshot.sessionIndex.hostId == scope.hostId,
              snapshot.sessionIndex.workspaces != nil,
              snapshot.agents.contains(where: { $0.id == scope.agentId })
        else {
            return recordReadFailure(.malformedSnapshot, for: scope)
        }

        let capabilities = Set(snapshot.hostCapabilities)
        guard capabilities.contains(OnboardingCapability.iosBootstrapV1) else {
            return setState(
                .needsUpdate(OnboardingCapability.iosBootstrapV1),
                for: scope,
            )
        }
        guard capabilities.contains(OnboardingCapability.agentCapabilitiesV1) else {
            return setState(
                .needsUpdate(OnboardingCapability.agentCapabilitiesV1),
                for: scope,
            )
        }
        guard let agent = snapshot.agents.first(where: { $0.id == scope.agentId }) else {
            return recordReadFailure(.malformedSnapshot, for: scope)
        }
        guard let agentCapabilities = agent.capabilities else {
            return recordReadFailure(.agentCapabilitiesMissing, for: scope)
        }
        if let missing = agentCapabilities.unknownCapabilities.first {
            return recordReadFailure(.agentCapabilityUnknown(missing), for: scope)
        }
        guard agentCapabilities.support(for: .workspaces)?.supported == true else {
            return setState(.agentUnsupported(.workspaces), for: scope)
        }
        guard agentCapabilities.support(for: .sessions)?.supported == true else {
            return setState(.agentUnsupported(.sessions), for: scope)
        }

        let statsSupported = agentCapabilities.support(for: .stats)?.supported == true
        let modelsSupported = agentCapabilities.support(for: .models)?.supported == true
        let permissionsSupported = agentCapabilities.support(for: .permissions)?.supported == true
        switch (statsSupported, snapshot.usage) {
        case (true, .unsupported), (false, .supported):
            return recordReadFailure(.usageReadFailed, for: scope)
        default:
            break
        }
        if modelsSupported, snapshot.modelCatalog?.objectValue == nil {
            return recordReadFailure(.modelCatalogReadFailed, for: scope)
        }
        if !modelsSupported, snapshot.modelCatalog != nil {
            return recordReadFailure(.malformedSnapshot, for: scope)
        }
        if permissionsSupported, snapshot.permissionsCatalog?.objectValue == nil {
            return recordReadFailure(.permissionsCatalogReadFailed, for: scope)
        }
        if !permissionsSupported, snapshot.permissionsCatalog != nil {
            return recordReadFailure(.malformedSnapshot, for: scope)
        }

        _ = publish(.init(state: .syncing, snapshot: records[scope]?.snapshot), for: scope)
        do {
            try snapshotStore.save(snapshot)
            guard try snapshotStore.load(for: scope) == snapshot else {
                throw FirstScreenSnapshotStoreError.scopeMismatch
            }
        } catch {
            return recordReadFailure(.persistenceFailed, for: scope)
        }

        return publish(
            OnboardingReadinessRecord(state: .ready, snapshot: snapshot),
            for: scope,
        )
    }

    public func record(for scope: RemoteAgentScope) -> OnboardingReadinessRecord? {
        records[scope]
    }

    public func firstScreen(for scope: RemoteAgentScope) -> FirstScreenSnapshot? {
        records[scope]?.snapshot
    }

    /// Restore one durable first screen after process restart.
    ///
    /// A checkpoint naming a cached row is not enough to call it ready. The
    /// snapshot file must decode under the same full scope, after which this
    /// actor publishes the same `ready` value as a fresh read-back.
    public func restore(scope: RemoteAgentScope) -> OnboardingReadinessRecord? {
        if let record = records[scope] {
            return record
        }
        guard let snapshot = try? snapshotStore.load(for: scope),
              snapshot.scope == scope
        else {
            return nil
        }
        return publish(
            OnboardingReadinessRecord(state: .ready, snapshot: snapshot),
            for: scope,
        )
    }

    public func roster(for server: RemoteServerScope) -> OfficialDesktopRoster {
        rosters[server] ?? OfficialDesktopRoster()
    }

    private func publish(
        _ record: OnboardingReadinessRecord,
        for scope: RemoteAgentScope,
    ) -> OnboardingReadinessRecord {
        records[scope] = record
        if let server = scope.serverScope,
           let roster = rosters[server],
           let index = roster.members.firstIndex(where: {
               $0.agentStates.keys.contains(scope)
           }) {
            var members = roster.members
            var member = members[index]
            member.setState(record.state, for: scope)
            members[index] = member
            rosters[server] = OfficialDesktopRoster(
                members: members,
                observation: roster.observation,
                lastError: roster.lastError,
            )
        }
        return record
    }
}
