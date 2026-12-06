import Foundation
import Testing
@testable import MizarKit

private func officialAgent(
    account: String = "account-1",
    host: String = "host-1",
    agent: String = "dsh",
) throws -> RemoteAgentScope {
    try #require(
        RemoteAgentScope.official(
            accountId: account,
            hostId: host,
            agentId: agent,
        ),
    )
}

private func completeCapabilities(
    statsSupported: Bool = false,
) -> AgentCapabilities {
    AgentCapabilities(
        workspaces: AgentCapabilitySupport(supported: true),
        sessions: AgentCapabilitySupport(supported: true),
        stats: AgentCapabilitySupport(supported: statsSupported),
        models: AgentCapabilitySupport(supported: true),
        reasoningEffort: AgentCapabilitySupport(supported: true),
        permissions: AgentCapabilitySupport(supported: true),
    )
}

private func snapshot(
    scope: RemoteAgentScope,
    sessions: [SessionRow] = [],
    workspaces: [WorkspaceRow] = [],
    usage: FirstScreenUsage = .unsupported,
    capabilities: AgentCapabilities? = completeCapabilities(),
    modelCatalog: JSONValue? = nil,
    permissionsCatalog: JSONValue? = nil,
    includeSupportedCatalogs: Bool = true,
    hostCapabilities: [String] = [
        OnboardingCapability.iosBootstrapV1,
        OnboardingCapability.agentCapabilitiesV1,
    ],
    savedAt: Date = Date(timeIntervalSince1970: 1_700_000_000),
) throws -> FirstScreenSnapshot {
    let modelCatalog = modelCatalog ?? (
        includeSupportedCatalogs && capabilities?.models?.supported == true
            ? JSONValue.object(["providers": .array([]), "default": .null])
            : nil
    )
    let permissionsCatalog = permissionsCatalog ?? (
        includeSupportedCatalogs && capabilities?.permissions?.supported == true
            ? JSONValue.object(["presets": .array([])])
            : nil
    )
    return try #require(
        FirstScreenSnapshot(
            scope: scope,
            hostCapabilities: hostCapabilities,
            agents: [
                FirstScreenAgent(
                    id: scope.agentId,
                    label: "DSH",
                    capabilities: capabilities,
                ),
            ],
            sessions: sessions,
            workspaces: workspaces,
            usage: usage,
            modelCatalog: modelCatalog,
            permissionsCatalog: permissionsCatalog,
            savedAt: savedAt,
        ),
    )
}

private func temporaryDirectory() -> URL {
    URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("mizar-onboarding-\(UUID().uuidString)")
}

private struct FailingSnapshotStore: FirstScreenSnapshotStore {
    func save(_ snapshot: FirstScreenSnapshot) throws {
        throw CocoaError(.fileWriteUnknown)
    }

    func load(for scope: RemoteAgentScope) throws -> FirstScreenSnapshot? {
        nil
    }
}

@Suite("Onboarding scope identity")
struct OnboardingScopeIdentityTests {
    @Test("official scopes require one stable account id and canonical origin")
    func official() throws {
        let preferred = try officialAgent()
        let equivalent = try #require(
            RemoteAgentScope(
                serverMode: .official,
                canonicalOrigin: "https://DSHMIZAR-1.SHIRAZU-NAGISA.COM/",
                accountId: "account-1",
                hostId: "host-1",
                agentId: "dsh",
            ),
        )
        let anotherAccount = try officialAgent(account: "account-2")

        #expect(preferred == equivalent)
        #expect(preferred != anotherAccount)
        #expect(preferred.accountId == "account-1")
        #expect(preferred.canonicalOrigin == RemoteServerScope.officialOrigin)
    }

    @Test("self-hosted scopes use the exact normalized origin")
    func selfHosted() throws {
        let originA = try #require(
            RemoteAgentScope.selfHosted(
                origin: "relay.example.com/",
                hostId: "host-1",
                agentId: "dsh",
            ),
        )
        let equivalent = try #require(
            RemoteAgentScope.selfHosted(
                origin: "https://RELAY.EXAMPLE.COM",
                hostId: "host-1",
                agentId: "dsh",
            ),
        )
        let originB = try #require(
            RemoteAgentScope.selfHosted(
                origin: "https://other.example.com",
                hostId: "host-1",
                agentId: "dsh",
            ),
        )

        #expect(originA == equivalent)
        #expect(originA.canonicalOrigin == "https://relay.example.com")
        #expect(originA != originB)
        #expect(RemoteAgentScope(
            serverMode: .selfHosted,
            canonicalOrigin: "http://relay.example.com",
            hostId: "host-1",
            agentId: "dsh",
        ) == nil)
    }

    @Test("local scopes are independent of every remote account")
    func local() throws {
        let local = try #require(
            RemoteAgentScope.local(hostId: "this-iphone", agentId: "dsh"),
        )
        #expect(local.serverMode == .local)
        #expect(local.accountId == nil)
        #expect(local.canonicalOrigin == RemoteServerScope.localOrigin)
    }

    @Test("the full agent and session identities survive a round trip")
    func coding() throws {
        let agent = try officialAgent()
        let session = RemoteSessionScope(agent: agent, sessionId: "session-1")
        let decoded = try JSONDecoder().decode(
            RemoteSessionScope.self,
            from: JSONEncoder().encode(session),
        )
        #expect(decoded == session)
    }

    @Test("an invalid serialized server scope is rejected")
    func rejectsInvalidCoding() throws {
        let json = """
        {
          "serverMode": "selfHosted",
          "canonicalOrigin": "http://relay.example.com"
        }
        """
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(
                RemoteServerScope.self,
                from: Data(json.utf8),
            )
        }
    }
}

@Suite("Onboarding host capability decoding")
struct OnboardingCapabilityDecodingTests {
    @Test("host.info decodes per-agent declarations and leaves omitted values unknown")
    func hostInfo() throws {
        let json = """
        {
          "hostId": "host-1",
          "hostName": "Studio",
          "plugin": {
            "id": "dsh-mizar",
            "capabilities": ["ios.bootstrap.v1", "agent.capabilities.v1"]
          },
          "engines": [
            {
              "id": "dsh",
              "label": "DSH",
              "connected": true,
              "capabilities": {
                "workspaces": { "supported": true },
                "sessions": { "supported": true },
                "stats": { "supported": false },
                "permissions": { "supported": true, "risk": "known" }
              }
            }
          ]
        }
        """

        let info = try JSONDecoder().decode(
            BootstrapHostInfo.self,
            from: Data(json.utf8),
        )
        let capabilities = try #require(info.engines.first?.capabilities)

        #expect(info.supportsIOSBootstrap)
        #expect(capabilities.workspaces?.supported == true)
        #expect(capabilities.stats?.supported == false)
        #expect(capabilities.models == nil)
        #expect(capabilities.reasoningEffort == nil)
        #expect(capabilities.unknownCapabilities == [.models, .reasoningEffort])
        #expect(OnboardingCapability.iosBootstrapV1 == "ios.bootstrap.v1")
        #expect(OnboardingCapability.agentCapabilitiesV1 == "agent.capabilities.v1")
    }

    @Test("an older host without plugin or engine capabilities still decodes")
    func oldHost() throws {
        let info = try JSONDecoder().decode(
            BootstrapHostInfo.self,
            from: Data(#"{"hostId":"old"}"#.utf8),
        )
        #expect(!info.supportsIOSBootstrap)
        #expect(info.engines.isEmpty)
    }
}

@Suite("Onboarding official roster")
struct OnboardingOfficialRosterTests {
    private func server() throws -> RemoteServerScope {
        try #require(
            RemoteServerScope(
                serverMode: .official,
                canonicalOrigin: RemoteServerScope.officialOrigin,
                accountId: "account-1",
            ),
        )
    }

    @Test("authoritative additions and removals preserve the other known rows")
    func additionsAndRemovals() async throws {
        let server = try server()
        let writer = OnboardingReadinessStore(
            snapshotStore: FailingSnapshotStore(),
        )

        let one = await writer.applyOfficialDirectory(
            .authoritative([
                OfficialDesktopDirectoryEntry(
                    deviceId: "desktop-a",
                    platform: "macos",
                ),
            ]),
            for: server,
        )
        let two = await writer.applyOfficialDirectory(
            .authoritative([
                OfficialDesktopDirectoryEntry(
                    deviceId: "desktop-a",
                    platform: "macos",
                ),
                OfficialDesktopDirectoryEntry(
                    deviceId: "desktop-b",
                    deviceKind: "desktop",
                ),
                OfficialDesktopDirectoryEntry(
                    deviceId: "phone",
                    platform: "ios",
                ),
                OfficialDesktopDirectoryEntry(
                    deviceId: "android",
                    platform: "android",
                ),
            ]),
            for: server,
        )
        let removed = await writer.applyOfficialDirectory(
            .authoritative([
                OfficialDesktopDirectoryEntry(
                    deviceId: "desktop-b",
                    deviceKind: "desktop",
                ),
            ]),
            for: server,
        )

        #expect(one.members.map(\.deviceId) == ["desktop-a"])
        #expect(two.members.map(\.deviceId) == ["desktop-a", "desktop-b"])
        #expect(removed.members.map(\.deviceId) == ["desktop-b"])
    }

    @Test("zero desktops and a failed read remain different conclusions")
    func zeroAndFailure() async throws {
        let server = try server()
        let writer = OnboardingReadinessStore(
            snapshotStore: FailingSnapshotStore(),
        )
        _ = await writer.applyOfficialDirectory(
            .authoritative([
                OfficialDesktopDirectoryEntry(
                    deviceId: "desktop-a",
                    platform: "macos",
                ),
            ]),
            for: server,
        )

        let failed = await writer.applyOfficialDirectory(
            .failed("directory timeout"),
            for: server,
        )
        #expect(failed.observation == .failed)
        #expect(failed.members.map(\.deviceId) == ["desktop-a"])
        #expect(failed.lastError == "directory timeout")

        let zero = await writer.applyOfficialDirectory(
            .authoritative([]),
            for: server,
        )
        #expect(zero.observation == .authoritative)
        #expect(zero.members.isEmpty)
        #expect(zero.lastError == nil)
    }

    @Test("a directory refresh keeps an existing agent state")
    func preservesReadyState() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let server = try server()
        let agent = try officialAgent()
        let writer = OnboardingReadinessStore(
            snapshotStore: FileFirstScreenSnapshotStore(directory: directory),
        )
        _ = await writer.applyOfficialDirectory(
            .authoritative([
                OfficialDesktopDirectoryEntry(
                    deviceId: "desktop-a",
                    platform: "macos",
                ),
            ]),
            for: server,
        )
        #expect(
            await writer.bindAgent(
                agent,
                to: "desktop-a",
                in: server,
            ),
        )
        let ready = await writer.completeFirstScreen(try snapshot(scope: agent))
        #expect(ready.state == .ready)

        let refreshed = await writer.applyOfficialDirectory(
            .authoritative([
                OfficialDesktopDirectoryEntry(
                    deviceId: "desktop-a",
                    platform: "macos",
                ),
                OfficialDesktopDirectoryEntry(
                    deviceId: "desktop-b",
                    platform: "windows",
                ),
            ]),
            for: server,
        )
        #expect(
            refreshed.members.first { $0.deviceId == "desktop-a" }?
                .agentStates[agent] == .ready,
        )
        #expect(
            refreshed.members.first { $0.deviceId == "desktop-b" }?
                .agentStates.isEmpty == true,
        )
    }

    @Test("a reliable revocation retains the member and cached snapshot")
    func revocationPreservesCache() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let server = try server()
        let agent = try officialAgent()
        let writer = OnboardingReadinessStore(
            snapshotStore: FileFirstScreenSnapshotStore(directory: directory),
        )
        _ = await writer.applyOfficialDirectory(
            .authoritative([
                OfficialDesktopDirectoryEntry(
                    deviceId: "desktop-a",
                    platform: "macos",
                ),
            ]),
            for: server,
        )
        _ = await writer.bindAgent(agent, to: "desktop-a", in: server)
        let ready = await writer.completeFirstScreen(
            try snapshot(scope: agent),
        )
        #expect(ready.snapshot != nil)

        let revoked = await writer.applyOfficialDirectory(
            .authoritative([
                OfficialDesktopDirectoryEntry(
                    deviceId: "desktop-a",
                    platform: "macos",
                    revoked: true,
                ),
            ]),
            for: server,
        )
        let record = try #require(await writer.record(for: agent))

        #expect(revoked.members.map(\.deviceId) == ["desktop-a"])
        #expect(revoked.members.first?.revoked == true)
        #expect(record.state == .revoked)
        #expect(record.snapshot == ready.snapshot)
    }
}

@Suite("Onboarding first-screen readiness")
struct OnboardingFirstScreenReadinessTests {
    @Test("authoritative empty sessions and workspaces plus unsupported usage are ready")
    func authoritativeEmptyAndUnsupportedUsage() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let scope = try officialAgent()
        let store = FileFirstScreenSnapshotStore(directory: directory)
        let writer = OnboardingReadinessStore(snapshotStore: store)

        let record = await writer.completeFirstScreen(
            try snapshot(scope: scope),
        )

        #expect(record.state == .ready)
        #expect(record.snapshot?.sessionIndex.sessions.isEmpty == true)
        #expect(record.snapshot?.sessionIndex.workspaces == [])
        #expect(record.snapshot?.modelCatalog != nil)
        #expect(record.snapshot?.permissionsCatalog != nil)
        #expect(try store.load(for: scope) == record.snapshot)
    }

    @Test("supported stats require a real usage overview")
    func supportedUsage() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let scope = try officialAgent()
        let writer = OnboardingReadinessStore(
            snapshotStore: FileFirstScreenSnapshotStore(directory: directory),
        )
        let usage = UsageOverview(sessions: 0, days: [])

        let ready = await writer.completeFirstScreen(
            try snapshot(
                scope: scope,
                usage: .supported(usage),
                capabilities: completeCapabilities(statsSupported: true),
            ),
        )
        #expect(ready.state == .ready)
    }

    @Test("a sub-millisecond saved date survives the atomic round trip")
    func savedDateRoundTrip() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let scope = try officialAgent()
        let writer = OnboardingReadinessStore(
            snapshotStore: FileFirstScreenSnapshotStore(directory: directory),
        )
        let date = Date(timeIntervalSince1970: 1_700_000_000.123_456)
        let record = await writer.completeFirstScreen(
            try snapshot(scope: scope, savedAt: date),
        )
        #expect(record.state == .ready)
        #expect(record.snapshot?.savedAt == Date(timeIntervalSince1970: 1_700_000_000.123))
    }

    @Test("a stats declaration that contradicts the usage answer cannot become ready")
    func contradictoryUsage() async throws {
        let scope = try officialAgent()
        let writer = OnboardingReadinessStore(
            snapshotStore: FailingSnapshotStore(),
        )
        let record = await writer.completeFirstScreen(
            try snapshot(
                scope: scope,
                usage: .unsupported,
                capabilities: completeCapabilities(statsSupported: true),
            ),
        )
        #expect(record.state == .readFailed(.usageReadFailed))
    }

    @Test("an omitted per-agent declaration remains a retryable read failure")
    func unknownCapability() async throws {
        let scope = try officialAgent()
        let writer = OnboardingReadinessStore(
            snapshotStore: FailingSnapshotStore(),
        )
        let partial = AgentCapabilities(
            workspaces: AgentCapabilitySupport(supported: true),
            sessions: AgentCapabilitySupport(supported: true),
        )
        let record = await writer.completeFirstScreen(
            try snapshot(scope: scope, capabilities: partial),
        )
        #expect(
            record.state == .readFailed(.agentCapabilityUnknown(.stats)),
        )
    }

    @Test("a missing per-agent capability object is not a desktop-update verdict")
    func missingAgentCapabilities() async throws {
        let scope = try officialAgent()
        let writer = OnboardingReadinessStore(
            snapshotStore: FailingSnapshotStore(),
        )
        let record = await writer.completeFirstScreen(
            try snapshot(scope: scope, capabilities: nil),
        )
        #expect(
            record.state == .readFailed(.agentCapabilitiesMissing),
        )
    }

    @Test("a supported catalogue is required in the snapshot")
    func supportedCatalogRequired() throws {
        let scope = try officialAgent()
        let built = FirstScreenSnapshot(
            scope: scope,
            hostCapabilities: [
                OnboardingCapability.iosBootstrapV1,
                OnboardingCapability.agentCapabilitiesV1,
            ],
            agents: [
                FirstScreenAgent(
                    id: scope.agentId,
                    capabilities: completeCapabilities(),
                ),
            ],
            sessions: [],
            workspaces: [],
            usage: .unsupported,
            modelCatalog: nil,
            permissionsCatalog: JSONValue.object(["presets": .array([])]),
            savedAt: Date(timeIntervalSince1970: 1_700_000_000),
        )
        #expect(
            built == nil,
        )
    }

    @Test("only a missing host bootstrap marker asks for a desktop update")
    func hostCapabilityMissing() async throws {
        let scope = try officialAgent()
        let writer = OnboardingReadinessStore(
            snapshotStore: FailingSnapshotStore(),
        )
        let record = await writer.completeFirstScreen(
            try snapshot(
                scope: scope,
                hostCapabilities: [OnboardingCapability.iosBootstrapV1],
            ),
        )
        #expect(
            record.state == .needsUpdate(
                OnboardingCapability.agentCapabilitiesV1,
            ),
        )
    }

    @Test("explicitly unsupported catalogues stay absent and still allow ready")
    func unsupportedCatalogs() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let scope = try officialAgent()
        let capabilities = AgentCapabilities(
            workspaces: AgentCapabilitySupport(supported: true),
            sessions: AgentCapabilitySupport(supported: true),
            stats: AgentCapabilitySupport(supported: false),
            models: AgentCapabilitySupport(supported: false),
            reasoningEffort: AgentCapabilitySupport(supported: true),
            permissions: AgentCapabilitySupport(supported: false),
        )
        let writer = OnboardingReadinessStore(
            snapshotStore: FileFirstScreenSnapshotStore(directory: directory),
        )
        let record = await writer.completeFirstScreen(
            try snapshot(
                scope: scope,
                capabilities: capabilities,
            ),
        )
        #expect(record.state == .ready)
        #expect(record.snapshot?.modelCatalog == nil)
        #expect(record.snapshot?.permissionsCatalog == nil)
    }

    @Test("an explicit unsupported first-screen read is not a transient failure")
    func explicitUnsupported() async throws {
        let scope = try officialAgent()
        let writer = OnboardingReadinessStore(
            snapshotStore: FailingSnapshotStore(),
        )
        let unsupportedWorkspaces = AgentCapabilities(
            workspaces: AgentCapabilitySupport(supported: false),
            sessions: AgentCapabilitySupport(supported: true),
            stats: AgentCapabilitySupport(supported: false),
            models: AgentCapabilitySupport(supported: true),
            reasoningEffort: AgentCapabilitySupport(supported: true),
            permissions: AgentCapabilitySupport(supported: true),
        )
        let record = await writer.completeFirstScreen(
            try snapshot(
                scope: scope,
                capabilities: unsupportedWorkspaces,
            ),
        )
        #expect(record.state == .agentUnsupported(.workspaces))
    }

    @Test("a failed write or read-back never publishes ready")
    func persistenceFailure() async throws {
        let scope = try officialAgent()
        let writer = OnboardingReadinessStore(
            snapshotStore: FailingSnapshotStore(),
        )
        let record = await writer.completeFirstScreen(
            try snapshot(scope: scope),
        )
        #expect(record.state == .readFailed(.persistenceFailed))
    }

    @Test("offline and read failures keep the last persisted first screen")
    func retainsCacheOnFailure() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let scope = try officialAgent()
        let writer = OnboardingReadinessStore(
            snapshotStore: FileFirstScreenSnapshotStore(directory: directory),
        )
        _ = await writer.completeFirstScreen(
            try snapshot(scope: scope),
        )

        let offline = await writer.setState(.offline, for: scope)
        #expect(offline.state == .offline)
        #expect(offline.snapshot != nil)

        let failed = await writer.recordReadFailure(
            .sessionReadFailed,
            for: scope,
        )
        #expect(failed.state == .readFailed(.sessionReadFailed))
        #expect(failed.snapshot == offline.snapshot)
    }

    @Test("the same host id under two self-hosted origins has two cache slots")
    func originIsolation() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FileFirstScreenSnapshotStore(directory: directory)
        let firstScope = try #require(
            RemoteAgentScope.selfHosted(
                origin: "https://relay-a.example.com",
                hostId: "host-1",
                agentId: "dsh",
            ),
        )
        let secondScope = try #require(
            RemoteAgentScope.selfHosted(
                origin: "https://relay-b.example.com",
                hostId: "host-1",
                agentId: "dsh",
            ),
        )
        try store.save(try snapshot(scope: firstScope))
        #expect(try store.load(for: secondScope) == nil)
    }
}
