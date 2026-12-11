//
//  SessionIndexTests.swift
//  MizarKitTests
//
//  The store that decides whether the app has a session list before the network
//  does anything. Its failure modes are the interesting part: a file written for
//  one computer drawn under another's name, a session id that escapes the directory,
//  and a cache that will not write taking the app down with it.
//

import Foundation
import Testing
@testable import MizarKit

@Suite("Session index")
struct SessionIndexTests {
    private func directory() -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("mizar-index-\(UUID().uuidString)")
    }

    private func row(_ id: String) -> SessionRow {
        SessionRow(
            sessionId: id,
            updatedAt: 1_700_000_000_000,
            running: false,
            blank: false,
            agentAvailable: true,
            cwd: "/Users/you/projects/demo",
            parentSessionId: nil,
            origin: nil,
        )
    }

    @Test("the list, the titles and the workspaces survive a restart")
    func roundTrip() async throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FileSessionIndexStore(directory: dir)

        await store.save(
            SessionIndex(
                hostId: "host-1",
                sessions: [row("s1"), row("s2")],
                titles: ["s1": "Refactor the parser"],
                workspaces: [
                    WorkspaceRow(
                        workspaceId: "w1",
                        path: "/Users/you/projects/demo",
                        title: "demo",
                        sessionIds: ["s1"],
                    ),
                ],
            ),
        )

        let read = try #require(await store.load(hostId: "host-1"))
        #expect(read.sessions.map(\.sessionId) == ["s1", "s2"])
        #expect(read.titles["s1"] == "Refactor the parser")
        #expect(read.workspaces?.map(\.workspaceId) == ["w1"])
        #expect(read.workspaces?.first?.sessionIds == ["s1"])
        // `SessionRow` had to become `Codable` for this: a row is more than the
        // id, and a list that lost `running` would show every session as idle.
        #expect(read.sessions[0].cwd == "/Users/you/projects/demo")
    }

    @Test("a file written for another host is not this host's list")
    func refusesAnotherHost() async {
        // A phone with two computers. Drawing one machine's sessions under the
        // other's name is worse than drawing none, and the two files are one
        // escaping bug apart.
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FileSessionIndexStore(directory: dir)
        await store.save(SessionIndex(hostId: "host-2", sessions: [row("s1")]))
        #expect(await store.load(hostId: "host-1") == nil)
    }

    @Test("a host id that could escape the directory does not")
    func safeFileNames() async {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FileSessionIndexStore(directory: dir)
        await store.save(SessionIndex(hostId: "../../etc/passwd", sessions: [row("s1")]))
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        #expect(files.count == 1)
        #expect(!files[0].contains("/"))
        // And it is still readable back, which is what makes the escaping a
        // rename rather than a loss.
        #expect(await store.load(hostId: "../../etc/passwd")?.sessions.count == 1)
    }

    @Test("nothing stored reads as nothing, not as an empty list")
    func missingIsNil() async {
        // The distinction the app depends on: `nil` means "ask the host", an
        // empty list means "the host said there is nothing".
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(await FileSessionIndexStore(directory: dir).load(hostId: "host-1") == nil)
    }

    @Test("an unreadable file does not take the app down")
    func corruptFileIsAbsent() async throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: dir.appendingPathComponent("host-1.json"))
        #expect(await FileSessionIndexStore(directory: dir).load(hostId: "host-1") == nil)
    }

    @Test("removing a host removes its file")
    func remove() async {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FileSessionIndexStore(directory: dir)
        await store.save(SessionIndex(hostId: "host-1", sessions: [row("s1")]))
        await store.remove(hostId: "host-1")
        #expect(await store.load(hostId: "host-1") == nil)
    }

    @Test("every key survives a hostile round trip")
    func hostileFields() async throws {
        // Worst case rather than a realistic one: an emoji workspace name, a
        // session with no working directory, and a title that is only spaces.
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FileSessionIndexStore(directory: dir)
        let odd = SessionRow(
            sessionId: "session-😀-with-a-very-long-identifier-\(String(repeating: "x", count: 200))",
            updatedAt: 0,
            running: true,
            blank: true,
            agentAvailable: false,
            cwd: nil,
            parentSessionId: "parent",
            origin: "subagent",
        )
        await store.save(
            SessionIndex(
                hostId: "host-1",
                sessions: [odd],
                titles: [odd.sessionId: "   "],
                workspaces: [
                    WorkspaceRow(workspaceId: "w1", path: "/Users/you/项目/emoji 😀", title: "😀"),
                ],
            ),
        )
        let read = try #require(await store.load(hostId: "host-1"))
        #expect(read.sessions.first?.sessionId == odd.sessionId)
        #expect(read.sessions.first?.cwd == nil)
        #expect(read.sessions.first?.isSubagent == true)
        #expect(read.workspaces?.first?.path == "/Users/you/项目/emoji 😀")
    }

    @Test("old JSON decodes with no history or cursor, and new fields round trip")
    func indexCompatibilityAndRoundTrip() throws {
        let old = Data(
            """
            {"hostId":"host-1","sessions":[],"titles":{},"workspaces":null,"updatedAt":0}
            """.utf8,
        )
        let decoded = try JSONDecoder().decode(SessionIndex.self, from: old)
        #expect(decoded.historicalSessions == nil)
        #expect(decoded.catalogCursor == nil)
        #expect(SessionIndex(hostId: "host-2").historicalSessions == nil)
        #expect(SessionIndex(hostId: "host-2").catalogCursor == nil)

        let original = SessionIndex(
            hostId: "host-1",
            sessions: [row("s1")],
            updatedAt: Date(timeIntervalSince1970: 123),
            historicalSessions: [row("old")],
            catalogCursor: "sc1.opaque.7",
        )
        let roundTripped = try JSONDecoder().decode(
            SessionIndex.self,
            from: JSONEncoder().encode(original),
        )
        #expect(roundTripped == original)
    }

    @Test("checked file writes do not replace bytes for an unchanged index")
    func fileCheckedWrites() async throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FileSessionIndexStore(directory: dir)
        let first = SessionIndex(
            hostId: "host-1",
            sessions: [row("s1")],
            updatedAt: Date(timeIntervalSince1970: 10),
        )
        #expect(await store.saveChecked(first) == .persisted)
        let url = dir.appendingPathComponent("host-1.json")

        func inode() throws -> NSNumber? {
            try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? NSNumber
        }

        let before = try #require(try inode())
        #expect(await store.saveChecked(first) == .unchanged)
        #expect(try inode() == before)

        let changed = SessionIndex(
            hostId: "host-1",
            sessions: [row("s1"), row("s2")],
            updatedAt: Date(timeIntervalSince1970: 11),
        )
        #expect(await store.saveChecked(changed) == .persisted)
        #expect(try inode() != before)
        #expect(await store.load(hostId: "host-1") == changed)
    }

    @Test("in-memory and scoped checked writes distinguish changed from unchanged")
    func inMemoryAndScopedCheckedWrites() async throws {
        let memory = InMemorySessionIndexStore()
        let first = SessionIndex(
            hostId: "host-1",
            sessions: [row("s1")],
            updatedAt: Date(timeIntervalSince1970: 20),
        )
        #expect(await memory.saveChecked(first) == .persisted)
        #expect(await memory.saveChecked(first) == .unchanged)

        let server = try #require(
            RemoteServerScope(
                serverMode: .selfHosted,
                canonicalOrigin: "https://relay-a.example.com",
            ),
        )
        let scope = try #require(
            RemoteStorageScope(
                server: server,
                hostId: "host-1",
                agentId: "dsh",
            ),
        )
        let scoped = ScopedSessionIndexStore(base: memory, scope: scope)
        #expect(await scoped.saveChecked(first) == .persisted)
        #expect(await scoped.load(hostId: "host-1") == first)
        #expect(await scoped.saveChecked(first) == .unchanged)
    }

    @Test("a directory obstructed by a file reports the failed write")
    func obstructedDirectoryFailsCheckedWrite() async throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        // `createDirectory` cannot replace a regular file, so the store can neither
        // write nor claim the index is stored. It reports that instead of throwing.
        try Data("not a directory".utf8).write(to: dir)
        let store = FileSessionIndexStore(directory: dir)
        #expect(
            await store.saveChecked(SessionIndex(hostId: "host-1", sessions: [row("s1")]))
                == .failed,
        )
    }
}

@Suite("Conversation cache updates")
struct ConversationCacheUpdateTests {
    private func directory() -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("mizar-update-\(UUID().uuidString)")
    }

    private func item(_ id: String, _ at: Double) -> ConversationItem {
        .message(id: id, role: .assistant, text: id, at: Date(timeIntervalSince1970: at))
    }

    @Test("an update reads what is there, not what was there before the request")
    func updateSeesTheLatest() async throws {
        // The race the method exists to close: two readers of one session load
        // the file, both change it, and the second write wins with a snapshot
        // that predates the first. What is lost is a page somebody asked for.
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = FileConversationCache(directory: dir)
        await cache.save(CachedConversation(sessionId: "s1", items: [item("a", 1)], throughSeq: 1))

        // Both land while a stale copy is in hand, which is what the old
        // load-then-save shape did.
        await cache.update(sessionId: "s1") { current in
            CachedConversation(
                sessionId: "s1",
                items: mergeConversations(cached: current?.items ?? [], fresh: [item("b", 2)]),
                throughSeq: current?.throughSeq,
            )
        }
        let stored = await cache.update(sessionId: "s1") { current in
            CachedConversation(
                sessionId: "s1",
                items: mergeConversations(cached: current?.items ?? [], fresh: [item("c", 3)]),
                throughSeq: current?.throughSeq,
            )
        }

        #expect(stored.items.map(\.id) == ["a", "b", "c"])
    }

    @Test("an update on a session with nothing stored starts from nothing")
    func updateOnAMissingSession() async {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = FileConversationCache(directory: dir)
        let stored = await cache.update(sessionId: "s1") { current in
            #expect(current == nil)
            return CachedConversation(sessionId: "s1", items: [self.item("a", 1)], throughSeq: 1)
        }
        #expect(await cache.load(sessionId: "s1")?.items.count == 1)
        #expect(stored.throughSeq == 1)
    }

    @Test("an update that changes nothing rewrites nothing, and one that changes something does")
    func noOpUpdateSkipsTheWrite() async throws {
        // A background refresh re-reads pages the phone already has: the merge
        // comes out equal to what is stored, and the encode plus the atomic write
        // are pure cost at the moment the system is asking for the background task
        // back. The file's inode is the measurement -- an atomic write replaces the
        // file, so a write that did not happen leaves the old one in place.
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = FileConversationCache(directory: dir)
        let first = CachedConversation(sessionId: "s1", items: [item("a", 1)], throughSeq: 1)
        await cache.save(first)
        let url = dir.appendingPathComponent("s1.json")

        func inode() throws -> NSNumber? {
            try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? NSNumber
        }

        let before = try inode()
        #expect(before != nil)

        let same = await cache.update(sessionId: "s1") { _ in first }
        #expect(same == first)
        #expect(try inode() == before)

        let changed = await cache.update(sessionId: "s1") { current in
            CachedConversation(
                sessionId: "s1",
                items: mergeConversations(cached: current?.items ?? [], fresh: [self.item("b", 2)]),
                throughSeq: 2,
            )
        }
        #expect(changed.items.map(\.id) == ["a", "b"])
        #expect(try inode() != before)
        #expect(await cache.load(sessionId: "s1")?.items.map(\.id) == ["a", "b"])
    }
}
