import Foundation
import Testing
@testable import MizarKit

@Suite("Session directory")
struct SessionDirectoryTests {
    private let oldDate = Date(timeIntervalSince1970: 1_000)
    private let newDate = Date(timeIntervalSince1970: 2_000)

    private func row(
        _ id: String,
        updatedAt: Double,
        running: Bool = false,
        blank: Bool = false,
        agentAvailable: Bool = true,
        cwd: String? = "/Users/you/project",
        parentSessionId: String? = nil,
        origin: String? = nil,
        source: String? = nil,
        title: String? = nil,
        model: String? = nil,
        context: ContextPressure? = nil,
        turnStartedAt: Double? = nil,
        contentRevision: String? = nil,
    ) -> SessionRow {
        SessionRow(
            sessionId: id,
            updatedAt: updatedAt,
            running: running,
            blank: blank,
            agentAvailable: agentAvailable,
            cwd: cwd,
            parentSessionId: parentSessionId,
            origin: origin,
            source: source,
            title: title,
            model: model,
            context: context,
            turnStartedAt: turnStartedAt,
            contentRevision: contentRevision,
        )
    }

    private func workspace(
        _ id: String,
        title: String,
        sessionIds: [String]?,
        engine: String? = nil,
    ) -> WorkspaceRow {
        WorkspaceRow(
            workspaceId: id,
            path: "/Users/you/\(id)",
            title: title,
            sessionIds: sessionIds,
            engine: engine,
        )
    }

    @Test("catalog decoding requires the negotiated fields and a complete cursor")
    func catalogDecoding() throws {
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(
                SessionCatalogResult.self,
                from: Data(#"{"cursor":null}"#.utf8),
            )
        }
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(
                SessionCatalogResult.self,
                from: Data(
                    #"""
                    {
                      "cursor":" ",
                      "complete":true,
                      "reset":true,
                      "items":[],
                      "workspaceItems":[],
                      "retiredSessionIds":[],
                      "removedWorkspaceIds":[]
                    }
                    """#.utf8,
                ),
            )
        }

        let incomplete = try JSONDecoder().decode(
            SessionCatalogResult.self,
            from: Data(
                #"""
                {
                  "complete":false,
                  "reset":false,
                  "items":[],
                  "workspaceItems":[],
                  "retiredSessionIds":[],
                  "removedWorkspaceIds":[]
                }
                """#.utf8,
            ),
        )
        #expect(incomplete.cursor == nil)
        #expect(!incomplete.complete)
        #expect(!incomplete.reset)
        #expect(incomplete.items.isEmpty)
        #expect(incomplete.workspaceItems.isEmpty)
        #expect(incomplete.retiredSessionIds.isEmpty)
        #expect(incomplete.removedWorkspaceIds.isEmpty)
    }

    @Test("legacy rows merge additively and keep the newest known fields")
    func legacyMerge() throws {
        let retainedContext = ContextPressure(
            window: 100,
            pressureTokens: 50,
            projectedTokens: 60,
            percent: 60,
            breakdown: nil,
        )
        let index = SessionIndex(
            hostId: "host-1",
            sessions: [
                row(
                    "s1",
                    updatedAt: 100,
                    cwd: "/old",
                    parentSessionId: "parent",
                    origin: "subagent",
                    source: "codex_desktop",
                    title: "Keep me",
                    model: "old-model",
                    context: retainedContext,
                    turnStartedAt: 7,
                ),
                row("s2", updatedAt: 90),
            ],
            titles: ["s1": "Keep me"],
            workspaces: [workspace("w1", title: "One", sessionIds: ["s1"])],
            updatedAt: oldDate,
            historicalSessions: [row("archived", updatedAt: 50, title: "Archived")],
            catalogCursor: "sc1.opaque.1",
        )
        let legacy = [
            row(
                "s1",
                updatedAt: 200,
                running: true,
                cwd: "   ",
                title: "",
            ),
            row("new", updatedAt: 300, title: "New"),
            row("archived", updatedAt: 999),
        ]

        let merged = SessionDirectory.mergingLegacy(
            legacy,
            into: index,
            agentId: nil,
            at: newDate,
        )

        #expect(merged.sessions.map(\.sessionId) == ["new", "s1", "s2"])
        let s1 = try #require(merged.sessions.first { $0.sessionId == "s1" })
        #expect(s1.running == true)
        #expect(s1.cwd == "/old")
        #expect(s1.title == "Keep me")
        #expect(s1.model == "old-model")
        #expect(s1.context == retainedContext)
        #expect(s1.turnStartedAt == 7)
        #expect(s1.parentSessionId == "parent")
        #expect(merged.historicalSessions?.map(\.sessionId) == ["archived"])
        #expect(merged.historicalSessions?.first?.updatedAt == 50)
        #expect(merged.workspaces == index.workspaces)
        #expect(merged.catalogCursor == index.catalogCursor)
        #expect(merged.updatedAt == newDate)

        let noOp = SessionDirectory.mergingLegacy(
            [row("archived", updatedAt: 1_000)],
            into: merged,
            agentId: nil,
            at: Date(timeIntervalSince1970: 3_000),
        )
        #expect(noOp == merged)
    }

    @Test("a legacy list that still covers the stored rows retires the ones it omits")
    func legacyListRetiresACoveredOmission() {
        let index = SessionIndex(
            hostId: "host-1",
            sessions: [
                row("dsh:keep", updatedAt: 30),
                row("dsh:session-5dab7b97-b764-459d-96f0-37073f276091", updatedAt: 20),
                row("dsh:other", updatedAt: 10),
            ],
            workspaces: [
                workspace(
                    "w1",
                    title: "DSH-Mizar",
                    sessionIds: [
                        "dsh:keep",
                        "dsh:session-5dab7b97-b764-459d-96f0-37073f276091",
                        "dsh:other",
                    ],
                ),
            ],
            updatedAt: oldDate,
        )
        let applied = SessionDirectory.applyingLegacyList(
            [row("dsh:keep", updatedAt: 40), row("dsh:other", updatedAt: 15)],
            to: index,
            agentId: "dsh",
            at: newDate,
        )
        #expect(applied.sessions.map(\.sessionId) == ["dsh:keep", "dsh:other"])
        #expect(
            applied.historicalSessions?.map(\.sessionId)
                == ["dsh:session-5dab7b97-b764-459d-96f0-37073f276091"],
        )
        #expect(applied.workspaces?.first?.sessionIds == ["dsh:keep", "dsh:other"])
        #expect(applied.catalogCursor == nil)
    }

    @Test("a listed historical row returns when the same legacy list covers the directory")
    func legacyListRestoresARowTheHostListsAgain() {
        let index = SessionIndex(
            hostId: "host-1",
            sessions: [row("dsh:keep", updatedAt: 30), row("dsh:other", updatedAt: 10)],
            updatedAt: oldDate,
            historicalSessions: [row("dsh:back", updatedAt: 5, title: "Back")],
        )
        let applied = SessionDirectory.applyingLegacyList(
            [
                row("dsh:keep", updatedAt: 31),
                row("dsh:other", updatedAt: 11),
                row("dsh:back", updatedAt: 40, title: ""),
            ],
            to: index,
            agentId: nil,
            at: newDate,
        )
        #expect(applied.sessions.map(\.sessionId) == ["dsh:back", "dsh:keep", "dsh:other"])
        #expect(applied.sessions.first { $0.sessionId == "dsh:back" }?.title == "Back")
        #expect(applied.historicalSessions == nil || applied.historicalSessions?.isEmpty == true)
    }

    @Test("an empty or short legacy list does not retire stored rows")
    func legacyListKeepsRowsWhenTheAnswerDoesNotCoverThem() {
        let index = SessionIndex(
            hostId: "host-1",
            sessions: [
                row("a", updatedAt: 40),
                row("b", updatedAt: 30),
                row("c", updatedAt: 20),
                row("d", updatedAt: 10),
            ],
            updatedAt: oldDate,
            historicalSessions: [row("old", updatedAt: 1)],
        )
        #expect(
            SessionDirectory.applyingLegacyList([], to: index, agentId: nil, at: newDate) == index,
        )
        let short = SessionDirectory.applyingLegacyList(
            [row("a", updatedAt: 50), row("fresh", updatedAt: 60)],
            to: index,
            agentId: nil,
            at: newDate,
        )
        #expect(short.sessions.map(\.sessionId) == ["fresh", "a", "b", "c", "d"])
        #expect(short.historicalSessions?.map(\.sessionId) == ["old"])
    }

    @Test("archiving moves one active row and removes its workspace membership")
    func archive() {
        let index = SessionIndex(
            hostId: "host-1",
            sessions: [row("a", updatedAt: 20), row("b", updatedAt: 10)],
            titles: ["a": "A"],
            workspaces: [
                workspace("w1", title: "One", sessionIds: ["a", "b"]),
                workspace("w2", title: "Two", sessionIds: nil),
            ],
            updatedAt: oldDate,
        )

        let archived = SessionDirectory.archiving(
            sessionId: "a",
            in: index,
            at: newDate,
        )
        #expect(archived.sessions.map(\.sessionId) == ["b"])
        #expect(archived.historicalSessions?.map(\.sessionId) == ["a"])
        #expect(archived.titles["a"] == "A")
        #expect(archived.workspaces?[0].sessionIds == ["b"])
        #expect(archived.workspaces?[1].sessionIds == nil)
        #expect(archived.updatedAt == newDate)

        let noOp = SessionDirectory.archiving(
            sessionId: "a",
            in: archived,
            at: Date(timeIntervalSince1970: 3_000),
        )
        #expect(noOp == archived)
        #expect(
            SessionDirectory.archiving(sessionId: "missing", in: index, at: newDate)
                == index,
        )
    }

    @Test("complete reset replaces active and workspaces while retaining old active rows")
    func completeReset() {
        let index = SessionIndex(
            hostId: "host-1",
            sessions: [row("a", updatedAt: 30), row("b", updatedAt: 20)],
            titles: ["a": "A", "c": "Old C"],
            workspaces: [
                workspace("w1", title: "One", sessionIds: ["a"]),
                workspace("w2", title: "Two", sessionIds: ["b"]),
            ],
            updatedAt: oldDate,
            historicalSessions: [
                row(
                    "c",
                    updatedAt: 1,
                    cwd: "/historic-c",
                    source: "codex_desktop",
                    title: "Old C",
                ),
            ],
            catalogCursor: "sc1.old.1",
        )
        let result = SessionCatalogResult(
            cursor: "sc1.new.2",
            complete: true,
            reset: true,
            items: [
                row("c", updatedAt: 50, cwd: "  "),
                row("d", updatedAt: 50, title: "D"),
            ],
            workspaceItems: [
                workspace("w3", title: "Three", sessionIds: ["d"]),
            ],
            retiredSessionIds: [],
            removedWorkspaceIds: [],
        )

        let applied = SessionDirectory.applyingCatalog(
            result,
            to: index,
            agentId: nil,
            at: newDate,
        )
        #expect(applied.sessions.map(\.sessionId) == ["c", "d"])
        #expect(applied.historicalSessions?.map(\.sessionId) == ["a", "b"])
        #expect(applied.workspaces?.map(\.workspaceId) == ["w3"])
        #expect(applied.titles["a"] == "A")
        #expect(applied.titles["c"] == "Old C")
        #expect(applied.titles["d"] == "D")
        #expect(applied.sessions[0].cwd == "/historic-c")
        #expect(applied.sessions[0].source == "codex_desktop")
        #expect(applied.sessions[0].title == "Old C")
        #expect(applied.catalogCursor == "sc1.new.2")
        #expect(applied.updatedAt == newDate)
    }

    @Test("empty legacy and no-change deltas return the original index")
    func emptyNoOps() {
        let index = SessionIndex(
            hostId: "host-1",
            sessions: [row("a", updatedAt: 10)],
            updatedAt: oldDate,
            catalogCursor: "sc1.current.2",
        )
        #expect(SessionDirectory.mergingLegacy([], into: index, agentId: nil) == index)

        let emptyDelta = SessionCatalogResult(
            cursor: "sc1.current.2",
            complete: true,
            reset: false,
            items: [],
            workspaceItems: [],
            retiredSessionIds: [],
            removedWorkspaceIds: [],
        )
        #expect(SessionDirectory.applyingCatalog(emptyDelta, to: index, agentId: nil) == index)

        let nextCursor = SessionCatalogResult(
            cursor: "sc1.current.3",
            complete: true,
            reset: false,
            items: [],
            workspaceItems: [],
            retiredSessionIds: [],
            removedWorkspaceIds: [],
        )
        let advanced = SessionDirectory.applyingCatalog(
            nextCursor,
            to: index,
            agentId: nil,
            at: newDate,
        )
        #expect(advanced.catalogCursor == "sc1.current.3")
        #expect(advanced.updatedAt == newDate)
        #expect(advanced.sessions == index.sessions)

        let emptyIncomplete = SessionCatalogResult(
            cursor: "ignored",
            complete: false,
            reset: true,
            items: [],
            workspaceItems: [],
            retiredSessionIds: ["a"],
            removedWorkspaceIds: [],
        )
        #expect(
            SessionDirectory.applyingCatalog(emptyIncomplete, to: index, agentId: nil)
                == index,
        )
    }

    @Test("a non-authoritative complete reset is merged as an incomplete update")
    func incompleteResetDefense() {
        let index = SessionIndex(
            hostId: "host-1",
            sessions: [row("old", updatedAt: 10)],
            workspaces: [workspace("w1", title: "One", sessionIds: ["old"])],
            updatedAt: oldDate,
            catalogCursor: "sc1.current.2",
        )
        let result = SessionCatalogResult(
            cursor: nil,
            complete: true,
            reset: true,
            items: [row("new", updatedAt: 20)],
            workspaceItems: [],
            retiredSessionIds: ["old"],
            removedWorkspaceIds: ["w1"],
        )
        let applied = SessionDirectory.applyingCatalog(
            result,
            to: index,
            agentId: nil,
            at: newDate,
        )
        #expect(applied.sessions.map(\.sessionId) == ["new", "old"])
        #expect(applied.historicalSessions == nil)
        #expect(applied.workspaces == index.workspaces)
        #expect(applied.catalogCursor == index.catalogCursor)
        #expect(applied.updatedAt == newDate)
    }

    @Test("complete deltas upsert, reconfirm, retire, and update workspaces")
    func completeDelta() {
        let index = SessionIndex(
            hostId: "host-1",
            sessions: [row("a", updatedAt: 10, title: "Old A"), row("d", updatedAt: 5)],
            titles: ["a": "Old A"],
            workspaces: [
                workspace("w1", title: "One", sessionIds: ["a", "d"]),
                workspace("w3", title: "Three", sessionIds: []),
            ],
            updatedAt: oldDate,
            historicalSessions: [row("b", updatedAt: 1)],
            catalogCursor: "sc1.old.1",
        )
        let result = SessionCatalogResult(
            cursor: "sc1.new.2",
            complete: true,
            reset: false,
            items: [
                row("a", updatedAt: 20, running: true),
                row("b", updatedAt: 15, title: "Restored"),
                row("c", updatedAt: 12),
            ],
            workspaceItems: [
                workspace("w1", title: "One plus", sessionIds: nil),
                workspace("w2", title: "Two", sessionIds: ["c"]),
            ],
            retiredSessionIds: ["d", "a"],
            removedWorkspaceIds: ["w3"],
        )

        let applied = SessionDirectory.applyingCatalog(
            result,
            to: index,
            agentId: nil,
            at: newDate,
        )
        #expect(applied.sessions.map(\.sessionId) == ["a", "b", "c"])
        #expect(applied.sessions.first { $0.sessionId == "a" }?.title == "Old A")
        #expect(applied.historicalSessions?.map(\.sessionId) == ["d"])
        #expect(applied.workspaces?.map(\.workspaceId) == ["w1", "w2"])
        #expect(applied.workspaces?.first?.title == "One plus")
        #expect(applied.workspaces?.first?.sessionIds == ["a", "d"])
        #expect(applied.catalogCursor == "sc1.new.2")
        #expect(applied.updatedAt == newDate)
    }

    @Test("incomplete catalogs only upsert active rows and additive workspaces")
    func incompleteCatalog() {
        let index = SessionIndex(
            hostId: "host-1",
            sessions: [row("a", updatedAt: 10), row("d", updatedAt: 5)],
            workspaces: [
                workspace("w1", title: "One", sessionIds: ["a"]),
                workspace("w3", title: "Three", sessionIds: []),
            ],
            updatedAt: oldDate,
            historicalSessions: [row("b", updatedAt: 1)],
            catalogCursor: "sc1.old.1",
        )
        let result = SessionCatalogResult(
            cursor: "sc1.new.2",
            complete: false,
            reset: true,
            items: [
                row("a", updatedAt: 20, running: true),
                row("b", updatedAt: 99),
                row("c", updatedAt: 12),
            ],
            workspaceItems: [
                workspace("w2", title: "Two", sessionIds: ["c"]),
            ],
            retiredSessionIds: ["d"],
            removedWorkspaceIds: ["w1"],
        )

        let applied = SessionDirectory.applyingCatalog(
            result,
            to: index,
            agentId: nil,
            at: newDate,
        )
        #expect(applied.sessions.map(\.sessionId) == ["a", "c", "d"])
        #expect(applied.historicalSessions?.map(\.sessionId) == ["b"])
        #expect(applied.historicalSessions?.first?.updatedAt == 1)
        #expect(applied.workspaces?.map(\.workspaceId) == ["w1", "w3", "w2"])
        #expect(applied.catalogCursor == "sc1.old.1")
        #expect(applied.updatedAt == newDate)
    }

    @Test("a complete delta without a baseline cannot retire rows or accept a cursor")
    func completeDeltaWithoutBaseline() {
        let index = SessionIndex(
            hostId: "host-1",
            sessions: [row("keep", updatedAt: 10), row("retire-me", updatedAt: 5)],
            workspaces: [
                workspace("w1", title: "One", sessionIds: ["keep", "retire-me"]),
            ],
            updatedAt: oldDate,
        )
        let result = SessionCatalogResult(
            cursor: "sc1.untrusted.2",
            complete: true,
            reset: false,
            items: [row("new", updatedAt: 20)],
            workspaceItems: [
                workspace("w2", title: "Two", sessionIds: ["new"]),
            ],
            retiredSessionIds: ["retire-me"],
            removedWorkspaceIds: ["w1"],
        )

        let applied = SessionDirectory.applyingCatalog(
            result,
            to: index,
            agentId: nil,
            at: newDate,
        )

        #expect(applied.sessions.map(\.sessionId) == ["new", "keep", "retire-me"])
        #expect(applied.workspaces?.map(\.workspaceId) == ["w1", "w2"])
        #expect(applied.catalogCursor == nil)
        #expect(applied.updatedAt == newDate)
    }

    @Test("scoped migration keeps active and archived rows but drops an unproven cursor")
    func scopedMigration() async throws {
        let base = InMemorySessionIndexStore()
        let legacy = SessionIndex(
            hostId: "host-1",
            sessions: [row("dsh:active", updatedAt: 20), row("claude:active", updatedAt: 10)],
            titles: [
                "dsh:active": "Active",
                "dsh:old": "Old",
                "claude:active": "Other",
                "claude:old": "Other old",
            ],
            workspaces: [
                workspace("dsh:w", title: "DSH", sessionIds: ["dsh:active"], engine: "dsh"),
                workspace("claude:w", title: "Claude", sessionIds: [], engine: "claude"),
                workspace("bare:w", title: "Bare", sessionIds: []),
            ],
            updatedAt: oldDate,
            historicalSessions: [
                row("dsh:active", updatedAt: 99),
                row("dsh:old", updatedAt: 5, title: "Old"),
                row("claude:old", updatedAt: 4, title: "Other old"),
            ],
            catalogCursor: "sc1.\(UUID().uuidString.replacingOccurrences(of: "-", with: "")).9",
        )
        await base.save(legacy)
        let server = try #require(
            RemoteServerScope(
                serverMode: .selfHosted,
                canonicalOrigin: "https://relay-a.example.com",
            ),
        )
        let scope = try #require(
            RemoteStorageScope(server: server, hostId: "host-1", agentId: "dsh"),
        )
        let scoped = ScopedSessionIndexStore(
            base: base,
            scope: scope,
            legacyBindings: [
                LegacyHostBinding(
                    server: server,
                    legacyHostId: "host-1",
                    canonicalHostId: "host-1",
                    engine: "dsh",
                ),
            ],
        )

        let migrated = try #require(await scoped.load(hostId: "host-1"))
        #expect(migrated.sessions.map(\.sessionId) == ["dsh:active"])
        #expect(migrated.historicalSessions?.map(\.sessionId) == ["dsh:old"])
        #expect(migrated.titles.keys.sorted() == ["dsh:active", "dsh:old"])
        #expect(migrated.workspaces?.map(\.workspaceId) == ["dsh:w", "bare:w"])
        #expect(migrated.catalogCursor == nil)
    }

    @Test("partial merges carry a content revision until a nonblank one arrives")
    func partialContentRevision() {
        let index = SessionIndex(
            hostId: "host-1",
            sessions: [row("a", updatedAt: 10, contentRevision: "rev-1")],
            updatedAt: oldDate,
        )

        let blankLegacy = SessionDirectory.mergingLegacy(
            [row("a", updatedAt: 20, contentRevision: "   ")],
            into: index,
            agentId: nil,
            at: newDate,
        )
        #expect(blankLegacy.sessions.first?.contentRevision == "rev-1")

        let missingLegacy = SessionDirectory.mergingLegacy(
            [row("a", updatedAt: 30)],
            into: blankLegacy,
            agentId: nil,
            at: newDate,
        )
        #expect(missingLegacy.sessions.first?.contentRevision == "rev-1")

        let replacedLegacy = SessionDirectory.mergingLegacy(
            [row("a", updatedAt: 40, contentRevision: "rev-2")],
            into: missingLegacy,
            agentId: nil,
            at: newDate,
        )
        #expect(replacedLegacy.sessions.first?.contentRevision == "rev-2")

        let incomplete = SessionCatalogResult(
            cursor: nil,
            complete: false,
            reset: true,
            items: [row("a", updatedAt: 50)],
            workspaceItems: [],
            retiredSessionIds: [],
            removedWorkspaceIds: [],
        )
        let partialCatalog = SessionDirectory.applyingCatalog(
            incomplete,
            to: index,
            agentId: nil,
            at: newDate,
        )
        #expect(partialCatalog.sessions.first?.contentRevision == "rev-1")
    }

    @Test("an authoritative catalog clears a carried content revision it does not supply")
    func authoritativeContentRevision() {
        let index = SessionIndex(
            hostId: "host-1",
            sessions: [
                row("a", updatedAt: 10, contentRevision: "rev-a"),
                row("b", updatedAt: 9, contentRevision: "rev-b"),
                row("retired", updatedAt: 8, contentRevision: "rev-retired"),
            ],
            updatedAt: oldDate,
            historicalSessions: [row("c", updatedAt: 1, contentRevision: "rev-old-c")],
            catalogCursor: "sc1.old.1",
        )
        let result = SessionCatalogResult(
            cursor: "sc1.new.2",
            complete: true,
            reset: false,
            items: [
                row("a", updatedAt: 20),
                row("b", updatedAt: 20, contentRevision: "  "),
                row("c", updatedAt: 20),
                row("d", updatedAt: 20, contentRevision: "rev-d"),
            ],
            workspaceItems: [],
            retiredSessionIds: ["retired"],
            removedWorkspaceIds: [],
        )

        let applied = SessionDirectory.applyingCatalog(
            result,
            to: index,
            agentId: nil,
            at: newDate,
        )
        #expect(applied.sessions.map(\.sessionId) == ["a", "b", "c", "d"])
        #expect(applied.sessions[0].contentRevision == nil)
        #expect(applied.sessions[1].contentRevision == nil)
        #expect(applied.sessions[2].contentRevision == nil)
        #expect(applied.sessions[3].contentRevision == "rev-d")
        #expect(applied.historicalSessions?.map(\.sessionId) == ["retired"])
        #expect(applied.historicalSessions?.first?.contentRevision == "rev-retired")

        let resurrected = SessionDirectory.mergingLegacy(
            [row("retired", updatedAt: 99, contentRevision: "bogus")],
            into: applied,
            agentId: nil,
            at: newDate,
        )
        #expect(resurrected == applied)
    }

    @Test("an authoritative reset takes the revision supplied for rows restored from history")
    func resetContentRevision() {
        let index = SessionIndex(
            hostId: "host-1",
            sessions: [row("a", updatedAt: 30, contentRevision: "rev-a")],
            updatedAt: oldDate,
            historicalSessions: [row("c", updatedAt: 1, contentRevision: "rev-old-c")],
            catalogCursor: "sc1.old.1",
        )
        let result = SessionCatalogResult(
            cursor: "sc1.new.2",
            complete: true,
            reset: true,
            items: [
                row("a", updatedAt: 40, contentRevision: "rev-a2"),
                row("c", updatedAt: 40),
                row("d", updatedAt: 40, contentRevision: "rev-d"),
            ],
            workspaceItems: [],
            retiredSessionIds: [],
            removedWorkspaceIds: [],
        )

        let applied = SessionDirectory.applyingCatalog(
            result,
            to: index,
            agentId: nil,
            at: newDate,
        )
        #expect(applied.sessions.map(\.sessionId) == ["a", "c", "d"])
        #expect(applied.sessions[0].contentRevision == "rev-a2")
        #expect(applied.sessions[1].contentRevision == nil)
        #expect(applied.sessions[2].contentRevision == "rev-d")
        #expect(applied.historicalSessions == [])
    }

    @Test("same-id rows in one input still fold into one row")
    func duplicateRows() {
        let index = SessionIndex(hostId: "host-1", sessions: [], updatedAt: oldDate)
        let applied = SessionDirectory.mergingLegacy(
            [
                row("a", updatedAt: 10, cwd: "/first", contentRevision: "rev-1"),
                row("a", updatedAt: 20, cwd: nil),
                row("a", updatedAt: 30, cwd: nil, contentRevision: "rev-2"),
            ],
            into: index,
            agentId: nil,
            at: newDate,
        )
        #expect(applied.sessions.map(\.sessionId) == ["a"])
        #expect(applied.sessions.first?.updatedAt == 30)
        #expect(applied.sessions.first?.cwd == "/first")
        #expect(applied.sessions.first?.contentRevision == "rev-2")
    }
}
