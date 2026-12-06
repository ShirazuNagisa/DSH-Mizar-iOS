import Foundation
import Testing
@testable import MizarKit

@Suite("Scoped remote storage")
struct ScopedRemoteStorageTests {
    private func server(_ origin: String) throws -> RemoteServerScope {
        try #require(
            RemoteServerScope(
                serverMode: .selfHosted,
                canonicalOrigin: origin,
            ),
        )
    }

    @Test("same host and session ids remain separate across self-hosted origins")
    func conversationsAndIndexesAreOriginScoped() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstScope = try #require(
            RemoteStorageScope(
                server: server("https://relay-a.example.com"),
                hostId: "host-1",
                agentId: "dsh",
            ),
        )
        let secondScope = try #require(
            RemoteStorageScope(
                server: server("https://relay-b.example.com"),
                hostId: "host-1",
                agentId: "dsh",
            ),
        )
        let otherAgentScope = try #require(
            RemoteStorageScope(
                server: server("https://relay-a.example.com"),
                hostId: "host-1",
                agentId: "claude",
            ),
        )
        let baseConversations = FileConversationCache(
            directory: directory.appendingPathComponent("conversations", isDirectory: true),
        )
        let firstConversations = ScopedConversationCache(
            base: baseConversations,
            scope: firstScope,
        )
        let secondConversations = ScopedConversationCache(
            base: baseConversations,
            scope: secondScope,
        )
        let otherAgentConversations = ScopedConversationCache(
            base: baseConversations,
            scope: otherAgentScope,
        )
        await firstConversations.save(
            CachedConversation(
                sessionId: "session-1",
                items: [],
                throughSeq: 1,
                syncedAt: Date(timeIntervalSince1970: 100),
            ),
        )
        await secondConversations.save(
            CachedConversation(
                sessionId: "session-1",
                items: [],
                throughSeq: 2,
                syncedAt: Date(timeIntervalSince1970: 200),
            ),
        )
        await otherAgentConversations.save(
            CachedConversation(
                sessionId: "session-1",
                items: [],
                throughSeq: 3,
                syncedAt: Date(timeIntervalSince1970: 300),
            ),
        )

        #expect(await firstConversations.load(sessionId: "session-1")?.throughSeq == 1)
        #expect(await secondConversations.load(sessionId: "session-1")?.throughSeq == 2)
        #expect(await otherAgentConversations.load(sessionId: "session-1")?.throughSeq == 3)

        let baseIndexes = FileSessionIndexStore(
            directory: directory.appendingPathComponent("indexes", isDirectory: true),
        )
        let firstIndexes = ScopedSessionIndexStore(base: baseIndexes, scope: firstScope)
        let secondIndexes = ScopedSessionIndexStore(base: baseIndexes, scope: secondScope)
        let otherAgentIndexes = ScopedSessionIndexStore(base: baseIndexes, scope: otherAgentScope)
        await firstIndexes.save(
            SessionIndex(
                hostId: "host-1",
                sessions: [],
                updatedAt: Date(timeIntervalSince1970: 100),
            ),
        )
        await secondIndexes.save(
            SessionIndex(
                hostId: "host-1",
                sessions: [],
                updatedAt: Date(timeIntervalSince1970: 200),
            ),
        )
        await otherAgentIndexes.save(
            SessionIndex(
                hostId: "host-1",
                sessions: [],
                updatedAt: Date(timeIntervalSince1970: 300),
            ),
        )

        #expect(
            await firstIndexes.load(hostId: "host-1")?.updatedAt
                == Date(timeIntervalSince1970: 100),
        )
        #expect(
            await secondIndexes.load(hostId: "host-1")?.updatedAt
                == Date(timeIntervalSince1970: 200),
        )
        #expect(
            await otherAgentIndexes.load(hostId: "host-1")?.updatedAt
                == Date(timeIntervalSince1970: 300),
        )
    }

    @Test("legacy unscoped entries are never returned as scoped cache")
    func legacyIsolation() async throws {
        let baseConversations = InMemoryConversationCache()
        await baseConversations.save(
            CachedConversation(
                sessionId: "session-1",
                items: [],
                throughSeq: 9,
            ),
        )
        let scope = try #require(
            RemoteStorageScope(
                server: server("https://relay-a.example.com"),
                hostId: "host-1",
                agentId: "dsh",
            ),
        )
        let scoped = ScopedConversationCache(
            base: baseConversations,
            scope: scope,
        )
        #expect(await scoped.load(sessionId: "session-1") == nil)
    }

    @Test("same pairing host id survives under two exact self-hosted origins")
    func pairingCredentialsAreOriginScoped() async throws {
        let store = InMemoryCredentialStore()
        let first = PairedHost(
            hostId: "host-1",
            hostName: "First",
            authority: nil,
            deviceId: "device-1",
            deviceToken: "token-a",
            baseURL: "https://relay-a.example.com/r/ROOM-A",
        )
        let second = PairedHost(
            hostId: "host-1",
            hostName: "Second",
            authority: nil,
            deviceId: "device-1",
            deviceToken: "token-b",
            baseURL: "https://relay-b.example.com/r/ROOM-B",
        )
        try await store.save(first)
        try await store.save(second)
        #expect(Set(try await store.loadAll().map(\.deviceToken)) == ["token-a", "token-b"])

        try await store.remove(second)
        let remaining = try await store.loadAll()
        #expect(remaining.count == 1)
        #expect(remaining.first?.deviceToken == "token-a")
    }

    @Test("proven local index migrates without deleting its legacy source")
    func provenLocalMigration() async throws {
        let base = InMemorySessionIndexStore()
        let legacy = SessionIndex(
            hostId: "local-kernel",
            sessions: [],
            updatedAt: Date(timeIntervalSince1970: 123),
        )
        await base.save(legacy)
        let localServer = try #require(
            RemoteServerScope(
                serverMode: .local,
                canonicalOrigin: RemoteServerScope.localOrigin,
            ),
        )
        let scope = try #require(
            RemoteStorageScope(
                server: localServer,
                hostId: "local-kernel",
                agentId: "dsh",
            ),
        )
        let scoped = ScopedSessionIndexStore(
            base: base,
            scope: scope,
            provenLegacyHostId: "local-kernel",
        )
        #expect(await scoped.load(hostId: "local-kernel")?.updatedAt == legacy.updatedAt)
        #expect(await base.load(hostId: "local-kernel") == legacy)

        // The remote migrator must leave the local path alone.
        let migrator = LegacyRemoteStorageMigrator(
            baseConversations: InMemoryConversationCache(),
            baseIndexes: base,
        )
        let report = await migrator.migrate(
            to: scope,
            bindings: [
                LegacyHostBinding(
                    server: localServer,
                    legacyHostId: "local-kernel",
                    canonicalHostId: "local-kernel",
                    engine: "dsh",
                ),
            ],
        )
        #expect(!report.migratedIndex)
        #expect(report.migratedConversationIds.isEmpty)
        #expect(report.ambiguousSessionIds.isEmpty)
        #expect(await base.load(hostId: "local-kernel") == legacy)
    }
    // MARK: - Legacy remote migrator

    private func sessionRow(
        _ sessionId: String,
        updatedAt: Double = 1_000,
        title: String? = nil,
    ) -> SessionRow {
        SessionRow(
            sessionId: sessionId,
            updatedAt: updatedAt,
            running: false,
            blank: false,
            agentAvailable: true,
            cwd: nil,
            title: title,
        )
    }

    @Test("same host id under two origins migrates nothing")
    func migratorRefusesSameHostIdUnderTwoOrigins() async throws {
        let baseConversations = InMemoryConversationCache()
        let baseIndexes = InMemorySessionIndexStore()
        let legacyConversation = CachedConversation(
            sessionId: "session-1",
            items: [],
            throughSeq: 7,
        )
        let legacyIndex = SessionIndex(
            hostId: "host-1",
            sessions: [sessionRow("session-1")],
            updatedAt: Date(timeIntervalSince1970: 41),
        )
        await baseConversations.save(legacyConversation)
        await baseIndexes.save(legacyIndex)

        let firstServer = try server("https://relay-a.example.com")
        let secondServer = try server("https://relay-b.example.com")
        let bindings = ScopedRemoteLegacyEvidence.hostBindings(
            pairedHosts: [
                PairedHost(
                    hostId: "host-1",
                    hostName: "First",
                    authority: nil,
                    deviceId: "device-1",
                    deviceToken: "token-a",
                    baseURL: "https://relay-a.example.com/r/ROOM-A",
                    engine: "dsh",
                ),
                PairedHost(
                    hostId: "host-1",
                    hostName: "Second",
                    authority: nil,
                    deviceId: "device-1",
                    deviceToken: "token-b",
                    baseURL: "https://relay-b.example.com/r/ROOM-B",
                    engine: "dsh",
                ),
            ],
            officialAccountId: nil,
        )
        let migrator = LegacyRemoteStorageMigrator(
            baseConversations: baseConversations,
            baseIndexes: baseIndexes,
        )

        for remote in [firstServer, secondServer] {
            let scope = try #require(
                RemoteStorageScope(server: remote, hostId: "host-1", agentId: "dsh"),
            )
            let report = await migrator.migrate(to: scope, bindings: bindings)
            #expect(!report.migratedIndex)
            #expect(report.migratedConversationIds.isEmpty)

            let scopedIndexes = ScopedSessionIndexStore(
                base: baseIndexes,
                scope: scope,
                legacyBindings: bindings,
            )
            let scopedConversations = ScopedConversationCache(
                base: baseConversations,
                scope: scope,
                legacyIndexStore: baseIndexes,
                legacyBindings: bindings,
                currentHostEngine: "dsh",
            )
            #expect(await scopedIndexes.load(hostId: "host-1") == nil)
            #expect(await scopedConversations.load(sessionId: "session-1") == nil)
        }

        #expect(await baseIndexes.load(hostId: "host-1") == legacyIndex)
        #expect(await baseConversations.load(sessionId: "session-1") == legacyConversation)
    }

    @Test("official canonical mapping proves the legacy directory key")
    func officialCanonicalMappingProvesLegacyKey() async throws {
        let serverScope = try #require(
            RemoteServerScope(
                serverMode: .official,
                canonicalOrigin: RemoteServerScope.officialOrigin,
                accountId: "account-1",
            ),
        )
        let scope = try #require(
            RemoteStorageScope(
                server: serverScope,
                hostId: "directory-1",
                agentId: "dsh",
            ),
        )
        let bindings = ScopedRemoteLegacyEvidence.hostBindings(
            pairedHosts: [
                PairedHost(
                    hostId: "directory-1",
                    hostName: "Desktop",
                    authority: nil,
                    deviceId: "directory-1",
                    deviceToken: "",
                    baseURL: "\(RemoteServerScope.officialOrigin)/r/ROOM-1",
                    engine: "dsh",
                ),
            ],
            officialAccountId: "account-1",
            officialCanonicalHostIds: ["directory-1": "canonical-1"],
        )

        #expect(bindings.first?.canonicalHostId == "canonical-1")
        #expect(
            ScopedRemoteLegacyEvidence.provenLegacyHostIds(
                for: scope,
                bindings: bindings,
            ) == ["canonical-1", "directory-1"],
        )
    }

    @Test("two legacy host files under one binding leave the session ambiguous")
    func migratorRefusesDuplicateLegacyIndexFiles() async throws {
        let baseConversations = InMemoryConversationCache()
        let baseIndexes = InMemorySessionIndexStore()
        let legacyConversation = CachedConversation(
            sessionId: "session-1",
            items: [],
            throughSeq: 3,
        )
        let legacyIndex = SessionIndex(
            hostId: "host-1",
            sessions: [sessionRow("session-1")],
            updatedAt: Date(timeIntervalSince1970: 51),
        )
        let canonicalIndex = SessionIndex(
            hostId: "canonical-1",
            sessions: [sessionRow("session-1")],
            updatedAt: Date(timeIntervalSince1970: 52),
        )
        await baseConversations.save(legacyConversation)
        await baseIndexes.save(legacyIndex)
        await baseIndexes.save(canonicalIndex)

        let remote = try server("https://relay-a.example.com")
        let binding = LegacyHostBinding(
            server: remote,
            legacyHostId: "host-1",
            canonicalHostId: "canonical-1",
            engine: "dsh",
        )
        let scope = try #require(
            RemoteStorageScope(server: remote, hostId: "host-1", agentId: "dsh"),
        )
        let migrator = LegacyRemoteStorageMigrator(
            baseConversations: baseConversations,
            baseIndexes: baseIndexes,
        )

        let report = await migrator.migrate(to: scope, bindings: [binding])
        #expect(!report.migratedIndex)
        #expect(report.migratedConversationIds.isEmpty)
        #expect(report.ambiguousSessionIds == ["session-1"])

        let scopedIndexes = ScopedSessionIndexStore(base: baseIndexes, scope: scope)
        let scopedConversations = ScopedConversationCache(
            base: baseConversations,
            scope: scope,
        )
        #expect(await scopedIndexes.load(hostId: "host-1") == nil)
        #expect(await scopedConversations.load(sessionId: "session-1") == nil)
        #expect(await baseIndexes.load(hostId: "host-1") == legacyIndex)
        #expect(await baseIndexes.load(hostId: "canonical-1") == canonicalIndex)
        #expect(await baseConversations.load(sessionId: "session-1") == legacyConversation)
    }

    @Test("unique same-origin binding migrates index and conversations once")
    func migratorCopiesProvenSameOriginEntries() async throws {
        let baseConversations = InMemoryConversationCache()
        let baseIndexes = InMemorySessionIndexStore()
        let namedConversation = CachedConversation(
            sessionId: "dsh:session-1",
            items: [],
            throughSeq: 11,
        )
        let bareConversation = CachedConversation(
            sessionId: "session-2",
            items: [],
            throughSeq: 22,
        )
        let legacyIndex = SessionIndex(
            hostId: "host-1",
            sessions: [
                sessionRow("dsh:session-1", title: "Named"),
                sessionRow("session-2", title: "Bare"),
                sessionRow("claude:session-3", title: "Other agent"),
            ],
            titles: [
                "dsh:session-1": "Named",
                "session-2": "Bare",
                "claude:session-3": "Other agent",
            ],
            workspaces: [
                WorkspaceRow(workspaceId: "a", path: "a", title: "A"),
                WorkspaceRow(workspaceId: "b", path: "b", title: "B", engine: "dsh"),
                WorkspaceRow(workspaceId: "c", path: "c", title: "C", engine: "claude"),
            ],
            updatedAt: Date(timeIntervalSince1970: 61),
        )
        await baseConversations.save(namedConversation)
        await baseConversations.save(bareConversation)
        await baseIndexes.save(legacyIndex)

        let remote = try server("https://relay-a.example.com")
        let binding = LegacyHostBinding(
            server: remote,
            legacyHostId: "host-1",
            canonicalHostId: "host-1",
            engine: "dsh",
        )
        let scope = try #require(
            RemoteStorageScope(server: remote, hostId: "host-1", agentId: "dsh"),
        )
        let scopedIndexes = ScopedSessionIndexStore(
            base: baseIndexes,
            scope: scope,
            legacyBindings: [binding],
        )
        let scopedConversations = ScopedConversationCache(
            base: baseConversations,
            scope: scope,
            legacyIndexStore: baseIndexes,
            legacyBindings: [binding],
            currentHostEngine: "dsh",
        )
        let migratedIndex = try #require(await scopedIndexes.load(hostId: "host-1"))
        #expect(Set(migratedIndex.sessions.map(\.sessionId)) == ["dsh:session-1", "session-2"])
        #expect(migratedIndex.titles.keys.sorted() == ["dsh:session-1", "session-2"])
        #expect(migratedIndex.workspaces?.map(\.workspaceId) == ["a", "b"])
        #expect(migratedIndex.updatedAt == legacyIndex.updatedAt)
        #expect(await scopedConversations.load(sessionId: "dsh:session-1")?.throughSeq == 11)
        #expect(await scopedConversations.load(sessionId: "session-2")?.throughSeq == 22)
        #expect(await scopedConversations.load(sessionId: "claude:session-3") == nil)

        // Originals stay exactly where they were, and stay loadable.
        #expect(await baseIndexes.load(hostId: "host-1") == legacyIndex)
        #expect(await baseConversations.load(sessionId: "dsh:session-1") == namedConversation)
        #expect(await baseConversations.load(sessionId: "session-2") == bareConversation)

        // Pre-seed the scoped destination with sentinel data; a second pass must
        // not overwrite it.
        await scopedIndexes.save(
            SessionIndex(
                hostId: "host-1",
                sessions: [sessionRow("scoped-sentinel")],
                updatedAt: Date(timeIntervalSince1970: 999),
            ),
        )
        await scopedConversations.save(
            CachedConversation(
                sessionId: "dsh:session-1",
                items: [],
                throughSeq: 99,
            ),
        )

        let migrator = LegacyRemoteStorageMigrator(
            baseConversations: baseConversations,
            baseIndexes: baseIndexes,
        )
        let second = await migrator.migrate(to: scope, bindings: [binding])
        #expect(!second.migratedIndex)
        #expect(second.migratedConversationIds.isEmpty)
        #expect(
            await scopedIndexes.load(hostId: "host-1")?.updatedAt
                == Date(timeIntervalSince1970: 999),
        )
        #expect(await scopedConversations.load(sessionId: "dsh:session-1")?.throughSeq == 99)
    }
}
