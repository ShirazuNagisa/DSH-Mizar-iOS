import Foundation
import Testing
@testable import MizarKit

@Suite("Conversation replacement")
struct ConversationReplacementTests {
    private func page(_ json: String) throws -> SessionMessagesResult {
        try JSONDecoder().decode(SessionMessagesResult.self, from: Data(json.utf8))
    }

    private func directory() -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("mizar-replacement-\(UUID().uuidString)")
    }

    private func item(_ seq: Int, _ text: String) -> ConversationItem {
        .message(
            id: "seq-\(seq)",
            role: .user,
            text: text,
            at: Date(timeIntervalSince1970: Double(seq)),
        )
    }

    @Test("backward page cuts may descend and verified full rebuild overwrites same ids while keeping local-only records")
    func verifiedFullReplacement() async throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = FileConversationCache(directory: dir)
        await cache.save(
            CachedConversation(
                sessionId: "s1",
                items: [item(100, "old"), item(999, "local only")],
                throughSeq: 300,
            ),
        )
        let baseline = try #require(await cache.load(sessionId: "s1"))
        let target = ConversationReplacementTarget(sessionId: "s1", scopeId: "host/agent")
        var stager = ConversationReplacementStager(target: target)

        let head = try page("""
        {"sessionId":"s1","asOfSeq":120,"oldestRawSeq":100,"hasMore":true,"records":[
          {"type":"event","event":{"type":"user/message","seq":100,"time":100,
            "data":{"content":[{"type":"text","text":"new"}],"source":{"kind":"user"}}}}
        ]}
        """)
        try stager.append(head, expectedRequest: .head)
        #expect(stager.request == .before(100))

        let older = try page("""
        {"sessionId":"s1","asOfSeq":80,"oldestRawSeq":50,"hasMore":false,"records":[
          {"type":"event","event":{"type":"user/message","seq":50,"time":50,
            "data":{"content":[{"type":"text","text":"first"}],"source":{"kind":"user"}}}}
        ]}
        """)
        try stager.append(older, expectedRequest: .before(100))
        let candidate = try stager.finish()
        #expect(candidate.complete)

        let leases = ConversationWriteCoordinator()
        let lease = try #require(
            await leases.acquire(
                scopeId: target.scopeId,
                sessionId: target.sessionId,
                purpose: .replacement,
            ),
        )
        let result = await ConversationReplacementCommit.apply(
            candidate,
            baseline: baseline,
            mode: .verifiedFull(revision: "revision-2"),
            cache: cache,
            lease: lease,
            leases: leases,
        )
        await leases.release(lease)

        guard case .replaced(let stored) = result else {
            Issue.record("expected verified rebuild, got \(result)")
            return
        }
        #expect(stored.items.map(\.id) == ["seq-50", "seq-100", "seq-999"])
        guard case .message(_, _, let text, _) = stored.items[1] else {
            Issue.record("expected the changed message")
            return
        }
        #expect(text == "new")
        #expect(stored.throughSeq == 120)
        #expect(stored.contentRevision == "revision-2")
        #expect(await cache.load(sessionId: "s1") == stored)
    }

    @Test("ordinary speculative merge keeps local-only records and never overwrites a current id")
    func speculativeMergeIsNonDestructive() async throws {
        let cache = InMemoryConversationCache()
        await cache.save(
            CachedConversation(
                sessionId: "s1",
                items: [item(20, "old"), item(999, "local only")],
                throughSeq: 20,
            ),
        )
        let baseline = try #require(await cache.load(sessionId: "s1"))
        let target = ConversationReplacementTarget(sessionId: "s1", scopeId: "host/agent")
        var stager = ConversationReplacementStager(target: target)
        let source = try page("""
        {"sessionId":"s1","asOfSeq":30,"oldestRawSeq":20,"hasMore":false,"records":[
          {"type":"event","event":{"type":"user/message","seq":20,"time":20,
            "data":{"content":[{"type":"text","text":"untrusted new"}],"source":{"kind":"user"}}}},
          {"type":"event","event":{"type":"user/message","seq":30,"time":30,
            "data":{"content":[{"type":"text","text":"added"}],"source":{"kind":"user"}}}}
        ]}
        """)
        try stager.append(source, expectedRequest: .head)
        let candidate = try stager.finish()

        let leases = ConversationWriteCoordinator()
        let lease = try #require(
            await leases.acquire(
                scopeId: target.scopeId,
                sessionId: target.sessionId,
                purpose: .replacement,
            ),
        )
        let result = await ConversationReplacementCommit.apply(
            candidate,
            baseline: baseline,
            mode: .merge,
            cache: cache,
            lease: lease,
            leases: leases,
        )
        await leases.release(lease)

        guard case .merged(let stored, _) = result else {
            Issue.record("expected merge, got \(result)")
            return
        }
        #expect(stored.items.map(\.id) == ["seq-20", "seq-30", "seq-999"])
        guard case .message(_, _, let text, _) = stored.items.first else {
            Issue.record("expected the current record")
            return
        }
        #expect(text == "old")
    }

    @Test("incomplete pages fail before the cache is touched")
    func incompletePreservesBaseline() async throws {
        let cache = InMemoryConversationCache()
        let original = CachedConversation(sessionId: "s1", items: [item(9, "keep")], throughSeq: 9)
        await cache.save(original)
        var stager = ConversationReplacementStager(
            target: ConversationReplacementTarget(sessionId: "s1", scopeId: "host/agent"),
        )
        let head = try page("""
        {"sessionId":"s1","asOfSeq":9,"hasMore":true,"records":[]}
        """)

        do {
            try stager.append(head, expectedRequest: .head)
            Issue.record("expected an incomplete page")
        } catch let error as ConversationReplacementStageError {
            #expect(error == .incomplete(nextCursor: nil, pageCount: 1))
        }
        #expect(await cache.load(sessionId: "s1") == original)
    }

    @Test("the same sequence with different content is rejected")
    func duplicateSequenceChangeIsRejected() throws {
        var stager = ConversationReplacementStager(
            target: ConversationReplacementTarget(sessionId: "s1", scopeId: "host/agent"),
        )
        let source = try page("""
        {"sessionId":"s1","asOfSeq":1,"oldestRawSeq":1,"hasMore":false,"records":[
          {"type":"event","event":{"type":"user/message","seq":1,"time":1,
            "data":{"content":[{"type":"text","text":"one"}],"source":{"kind":"user"}}}},
          {"type":"event","event":{"type":"user/message","seq":1,"time":2,
            "data":{"content":[{"type":"text","text":"changed"}],"source":{"kind":"user"}}}}
        ]}
        """)

        do {
            try stager.append(source, expectedRequest: .head)
            Issue.record("expected changed sequence rejection")
        } catch let error as ConversationReplacementStageError {
            #expect(error == .duplicateSequenceWithDifferentContent(seq: 1))
        }
    }

    @Test("a changed baseline falls back to merge instead of dropping its writer")
    func checkedBaseline() async throws {
        let cache = InMemoryConversationCache()
        await cache.save(
            CachedConversation(
                sessionId: "s1",
                items: [item(10, "baseline"), item(999, "local only")],
                throughSeq: 10,
            ),
        )
        let baseline = try #require(await cache.load(sessionId: "s1"))
        _ = await cache.update(sessionId: "s1") { current in
            CachedConversation(
                sessionId: "s1",
                items: (current?.items ?? []) + [self.item(11, "arrived after baseline")],
                throughSeq: 11,
            )
        }

        let target = ConversationReplacementTarget(sessionId: "s1", scopeId: "host/agent")
        var stager = ConversationReplacementStager(target: target)
        let source = try page("""
        {"sessionId":"s1","asOfSeq":10,"oldestRawSeq":10,"hasMore":false,"records":[
          {"type":"event","event":{"type":"user/message","seq":10,"time":10,
            "data":{"content":[{"type":"text","text":"source"}],"source":{"kind":"user"}}}}
        ]}
        """)
        try stager.append(source, expectedRequest: .head)
        let candidate = try stager.finish()
        let leases = ConversationWriteCoordinator()
        let lease = try #require(
            await leases.acquire(
                scopeId: target.scopeId,
                sessionId: target.sessionId,
                purpose: .replacement,
            ),
        )
        let result = await ConversationReplacementCommit.apply(
            candidate,
            baseline: baseline,
            mode: .merge,
            cache: cache,
            lease: lease,
            leases: leases,
        )
        await leases.release(lease)

        guard case .merged(let stored, let reason) = result else {
            Issue.record("expected checked merge, got \(result)")
            return
        }
        #expect(reason == "cache changed during staging")
        #expect(stored.items.map(\.id) == ["seq-10", "seq-11", "seq-999"])
        guard case .message(_, _, let text, _) = stored.items[0] else {
            Issue.record("expected the live cache's correction")
            return
        }
        #expect(text == "baseline")
        #expect(await cache.load(sessionId: "s1") == stored)
    }

    @Test("a verified rebuild refuses to merge over a baseline that moved")
    func verifiedRebuildRetriesMovedBaseline() async throws {
        let cache = InMemoryConversationCache()
        await cache.save(
            CachedConversation(sessionId: "s1", items: [item(10, "baseline")], throughSeq: 10),
        )
        let baseline = try #require(await cache.load(sessionId: "s1"))
        let fresher = await cache.update(sessionId: "s1") { current in
            CachedConversation(
                sessionId: "s1",
                items: (current?.items ?? []) + [self.item(11, "local correction")],
                throughSeq: 11,
            )
        }

        let target = ConversationReplacementTarget(sessionId: "s1", scopeId: "host/agent")
        var stager = ConversationReplacementStager(target: target)
        let source = try page("""
        {"sessionId":"s1","asOfSeq":10,"oldestRawSeq":10,"hasMore":false,"records":[
          {"type":"event","event":{"type":"user/message","seq":10,"time":10,
            "data":{"content":[{"type":"text","text":"source"}],"source":{"kind":"user"}}}}
        ]}
        """)
        try stager.append(source, expectedRequest: .head)
        let candidate = try stager.finish()
        let leases = ConversationWriteCoordinator()
        let lease = try #require(
            await leases.acquire(
                scopeId: target.scopeId,
                sessionId: target.sessionId,
                purpose: .replacement,
            ),
        )
        let result = await ConversationReplacementCommit.apply(
            candidate,
            baseline: baseline,
            mode: .verifiedFull(revision: "revision-2"),
            cache: cache,
            lease: lease,
            leases: leases,
        )
        await leases.release(lease)

        guard case .retry(let current, let reason) = result else {
            Issue.record("expected retry, got \(result)")
            return
        }
        #expect(reason == "baseline changed during staging")
        #expect(current == fresher)
        #expect(await cache.load(sessionId: "s1") == fresher)
    }

    @Test("a verified rebuild racing a removal cannot recreate the cache")
    func removedCacheIsNotResurrected() async throws {
        let base = InMemoryConversationCache()
        await base.save(
            CachedConversation(sessionId: "s1", items: [item(10, "old body")], throughSeq: 10),
        )
        // The wrapper removes the session after the commit read its baseline but
        // before the checked write runs, which is the window a removal races.
        let cache = RemovingBeforeWriteCache(base)
        let baseline = try #require(await cache.load(sessionId: "s1"))
        let target = ConversationReplacementTarget(
            sessionId: "s1",
            scopeId: "host/agent",
            sourceContentRevision: "rev-2",
        )
        var stager = ConversationReplacementStager(target: target)
        let source = try page("""
        {"sessionId":"s1","asOfSeq":20,"oldestRawSeq":20,"hasMore":false,
         "contentRevision":"rev-2","records":[
          {"type":"event","event":{"type":"user/message","seq":20,"time":20,
            "data":{"content":[{"type":"text","text":"replacement body"}],"source":{"kind":"user"}}}}
        ]}
        """)
        try stager.append(source, expectedRequest: .head)
        let candidate = try stager.finish()
        #expect(candidate.complete)

        let leases = ConversationWriteCoordinator()
        let lease = try #require(
            await leases.acquire(
                scopeId: target.scopeId,
                sessionId: target.sessionId,
                purpose: .replacement,
            ),
        )
        let result = await ConversationReplacementCommit.apply(
            candidate,
            baseline: baseline,
            mode: .verifiedFull(revision: "rev-2"),
            cache: cache,
            lease: lease,
            leases: leases,
        )
        await leases.release(lease)

        #expect(result == .preserved)
        #expect(await base.load(sessionId: "s1") == nil)
        #expect(await cache.load(sessionId: "s1") == nil)
    }

    @Test("page, older-page and stash writers wait behind a replacement lease")
    func leaseSerializesWriters() async throws {
        let leases = ConversationWriteCoordinator()
        let first = try #require(
            await leases.acquire(
                scopeId: "scope",
                sessionId: "s1",
                purpose: .replacement,
            ),
        )
        let waiting = Task {
            await leases.acquire(scopeId: "scope", sessionId: "s1", purpose: .olderPage)
        }
        for _ in 0..<20 { await Task.yield() }
        await leases.release(first)
        let second = try #require(await waiting.value)
        #expect(second.purpose == .olderPage)
        await leases.release(second)
    }

    @Test("a cancelled waiter does not take the lease")
    func cancelledWaiter() async throws {
        let leases = ConversationWriteCoordinator()
        let owner = try #require(
            await leases.acquire(
                scopeId: "scope",
                sessionId: "s1",
                purpose: .replacement,
            ),
        )
        let waiting = Task {
            await leases.acquire(scopeId: "scope", sessionId: "s1", purpose: .stash)
        }
        for _ in 0..<20 { await Task.yield() }
        waiting.cancel()
        #expect(await waiting.value == nil)

        await leases.release(owner)
        let next = try #require(
            await leases.acquire(scopeId: "scope", sessionId: "s1", purpose: .page),
        )
        #expect(next.purpose == .page)
        await leases.release(next)
    }

    @Test("a replacement whose cache write cannot persist keeps the old readable body")
    func unpersistedWritePreservesOldBody() async throws {
        // The cache's write is the only thing that makes a replacement real. When
        // it cannot land, the old body is still what `load` returns, and the commit
        // must say so rather than claim a replacement the next launch will lose.
        let original = CachedConversation(
            sessionId: "s1",
            items: [item(10, "old body")],
            throughSeq: 10,
        )
        let cache = RejectingConversationCache(original)
        let baseline = try #require(await cache.load(sessionId: "s1"))
        let target = ConversationReplacementTarget(sessionId: "s1", scopeId: "host/agent")
        var stager = ConversationReplacementStager(target: target)
        let source = try page("""
        {"sessionId":"s1","asOfSeq":20,"oldestRawSeq":20,"hasMore":false,"records":[
          {"type":"event","event":{"type":"user/message","seq":20,"time":20,
            "data":{"content":[{"type":"text","text":"replacement body"}],"source":{"kind":"user"}}}}
        ]}
        """)
        try stager.append(source, expectedRequest: .head)
        let candidate = try stager.finish()
        #expect(candidate.complete)

        let leases = ConversationWriteCoordinator()
        let lease = try #require(
            await leases.acquire(
                scopeId: target.scopeId,
                sessionId: target.sessionId,
                purpose: .replacement,
            ),
        )
        let result = await ConversationReplacementCommit.apply(
            candidate,
            baseline: baseline,
            mode: .verifiedFull(revision: "revision-2"),
            cache: cache,
            lease: lease,
            leases: leases,
        )
        await leases.release(lease)

        #expect(result == .preserved)
        let kept = try #require(await cache.load(sessionId: "s1"))
        #expect(kept == original)
        #expect(kept.items.map(\.id) == ["seq-10"])
        guard case .message(_, _, let text, _) = try #require(kept.items.first) else {
            Issue.record("expected the old message body")
            return
        }
        #expect(text == "old body")
    }

    @Test("compareAndWrite refuses a moved expectation and reports an identical value as stored")
    func compareAndWriteIsChecked() async throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = FileConversationCache(directory: dir)
        let original = CachedConversation(
            sessionId: "s1",
            items: [item(10, "old")],
            throughSeq: 10,
        )
        await cache.save(original)

        #expect(
            await cache.compareAndWrite(
                sessionId: "s1",
                expected: original,
                replacement: original,
            ) == .stored(original),
        )

        let stale = CachedConversation(
            sessionId: "s1",
            items: [item(10, "stale")],
            throughSeq: 10,
        )
        #expect(
            await cache.compareAndWrite(
                sessionId: "s1",
                expected: stale,
                replacement: stale,
            ) == .changed(original),
        )
        #expect(await cache.load(sessionId: "s1") == original)

        let next = CachedConversation(
            sessionId: "s1",
            items: [item(10, "new")],
            throughSeq: 10,
        )
        #expect(
            await cache.compareAndWrite(
                sessionId: "s1",
                expected: original,
                replacement: next,
            ) == .stored(next),
        )
        #expect(await cache.load(sessionId: "s1") == next)
    }

    // MARK: - Content revisions

    @Test("an absent content revision decodes as nil and a present one is kept")
    func wireContentRevision() throws {
        let row = try JSONDecoder().decode(SessionRow.self, from: Data("""
        {"sessionId":"s1","updatedAt":10,"running":false,"blank":false,"agentAvailable":true}
        """.utf8))
        #expect(row.contentRevision == nil)

        let revisedRow = try JSONDecoder().decode(SessionRow.self, from: Data("""
        {"sessionId":"s1","updatedAt":10,"running":false,"blank":false,
         "agentAvailable":true,"contentRevision":"rev-7"}
        """.utf8))
        #expect(revisedRow.contentRevision == "rev-7")

        let messages = try page("""
        {"sessionId":"s1","records":[],"hasMore":false}
        """)
        #expect(messages.contentRevision == nil)

        let revisedMessages = try page("""
        {"sessionId":"s1","records":[],"hasMore":false,"contentRevision":"rev-7"}
        """)
        #expect(revisedMessages.contentRevision == "rev-7")
    }

    @Test("the conversation file round trips its revision and an older file decodes as nil")
    func cacheContentRevision() async throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = FileConversationCache(directory: dir)

        let revised = CachedConversation(
            sessionId: "s1",
            items: [item(1, "one")],
            throughSeq: 1,
            contentRevision: "rev-7",
        )
        await cache.save(revised)
        #expect(await cache.load(sessionId: "s1") == revised)

        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let older = """
        {"sessionId":"older","items":[],"syncedAt":0,"hasMore":false}
        """
        try Data(older.utf8).write(to: dir.appendingPathComponent("older.json"))
        let decoded = try #require(await cache.load(sessionId: "older"))
        #expect(decoded.contentRevision == nil)
    }

    @Test("staging requires an identical revision echo on every page")
    func stagerRequiresRevisionEcho() async throws {
        let cache = InMemoryConversationCache()
        let original = CachedConversation(sessionId: "s1", items: [item(1, "keep")], throughSeq: 1)
        await cache.save(original)
        let target = ConversationReplacementTarget(
            sessionId: "s1",
            scopeId: "host/agent",
            sourceContentRevision: "rev-1",
        )
        var stager = ConversationReplacementStager(target: target)
        let head = try page("""
        {"sessionId":"s1","asOfSeq":120,"oldestRawSeq":100,"hasMore":true,
         "contentRevision":"rev-1","records":[
          {"type":"event","event":{"type":"user/message","seq":100,"time":100,
            "data":{"content":[{"type":"text","text":"new"}],"source":{"kind":"user"}}}}
        ]}
        """)
        try stager.append(head, expectedRequest: .head)
        let older = try page("""
        {"sessionId":"s1","asOfSeq":80,"oldestRawSeq":50,"hasMore":false,
         "contentRevision":"rev-1","records":[
          {"type":"event","event":{"type":"user/message","seq":50,"time":50,
            "data":{"content":[{"type":"text","text":"first"}],"source":{"kind":"user"}}}}
        ]}
        """)
        try stager.append(older, expectedRequest: .before(100))
        let candidate = try stager.finish()
        #expect(candidate.complete)
        #expect(candidate.target.sourceContentRevision == "rev-1")

        func mismatch(_ json: String) throws -> ConversationReplacementStageError? {
            var strict = ConversationReplacementStager(target: target)
            let page = try page(json)
            do {
                try strict.append(page, expectedRequest: .head)
                return nil
            } catch let error as ConversationReplacementStageError {
                return error
            }
        }

        #expect(try mismatch("""
        {"sessionId":"s1","asOfSeq":1,"oldestRawSeq":1,"hasMore":false,"records":[]}
        """) == .contentRevisionMismatch(expected: "rev-1", actual: nil))
        #expect(try mismatch("""
        {"sessionId":"s1","asOfSeq":1,"oldestRawSeq":1,"hasMore":false,
         "contentRevision":"rev-2","records":[]}
        """) == .contentRevisionMismatch(expected: "rev-1", actual: "rev-2"))
        #expect(await cache.load(sessionId: "s1") == original)
    }

    @Test("a revision-targeted complete merge updates same ids, keeps local-only ids and records the revision")
    func revisionTargetedMerge() async throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = FileConversationCache(directory: dir)
        await cache.save(
            CachedConversation(
                sessionId: "s1",
                items: [item(20, "old"), item(999, "local only")],
                throughSeq: 20,
                syncedUpdatedAt: 100,
                contentRevision: "old-rev",
            ),
        )
        let baseline = try #require(await cache.load(sessionId: "s1"))
        let target = ConversationReplacementTarget(
            sessionId: "s1",
            scopeId: "host/agent",
            sourceUpdatedAt: 200,
            sourceContentRevision: "rev-2",
        )
        var stager = ConversationReplacementStager(target: target)
        let source = try page("""
        {"sessionId":"s1","asOfSeq":20,"oldestRawSeq":20,"hasMore":false,
         "contentRevision":"rev-2","records":[
          {"type":"event","event":{"type":"user/message","seq":20,"time":20,
            "data":{"content":[{"type":"text","text":"new"}],"source":{"kind":"user"}}}}
        ]}
        """)
        try stager.append(source, expectedRequest: .head)
        let candidate = try stager.finish()

        let leases = ConversationWriteCoordinator()
        let lease = try #require(
            await leases.acquire(
                scopeId: target.scopeId,
                sessionId: target.sessionId,
                purpose: .replacement,
            ),
        )
        let result = await ConversationReplacementCommit.apply(
            candidate,
            baseline: baseline,
            mode: .merge,
            cache: cache,
            lease: lease,
            leases: leases,
        )
        await leases.release(lease)

        guard case .merged(let stored, _) = result else {
            Issue.record("expected revision merge, got \(result)")
            return
        }
        #expect(stored.items.map(\.id) == ["seq-20", "seq-999"])
        guard case .message(_, _, let text, _) = stored.items.first else {
            Issue.record("expected the changed source record")
            return
        }
        #expect(text == "new")
        #expect(stored.contentRevision == "rev-2")
        #expect(stored.syncedUpdatedAt == 200)
        #expect(await cache.load(sessionId: "s1") == stored)
    }

    @Test("an incomplete candidate keeps the baseline revision instead of claiming a new one")
    func incompleteCandidateKeepsRevision() async throws {
        let cache = InMemoryConversationCache()
        await cache.save(
            CachedConversation(
                sessionId: "s1",
                items: [item(5, "old")],
                throughSeq: 5,
                contentRevision: "old-rev",
            ),
        )
        let baseline = try #require(await cache.load(sessionId: "s1"))
        let target = ConversationReplacementTarget(
            sessionId: "s1",
            scopeId: "host/agent",
            sourceUpdatedAt: 200,
            sourceContentRevision: "rev-2",
        )
        var stager = ConversationReplacementStager(target: target)
        let source = try page("""
        {"sessionId":"s1","hasMore":false,"oldestRawSeq":5,
         "contentRevision":"rev-2","records":[
          {"type":"event","event":{"type":"user/message","seq":5,"time":5,
            "data":{"content":[{"type":"text","text":"new"}],"source":{"kind":"user"}}}}
        ]}
        """)
        try stager.append(source, expectedRequest: .head)
        let candidate = try stager.finish()
        #expect(!candidate.complete)

        let leases = ConversationWriteCoordinator()
        let lease = try #require(
            await leases.acquire(
                scopeId: target.scopeId,
                sessionId: target.sessionId,
                purpose: .replacement,
            ),
        )
        let result = await ConversationReplacementCommit.apply(
            candidate,
            baseline: baseline,
            mode: .merge,
            cache: cache,
            lease: lease,
            leases: leases,
        )
        await leases.release(lease)

        guard case .merged(let stored, _) = result else {
            Issue.record("expected merge, got \(result)")
            return
        }
        #expect(stored.contentRevision == "old-rev")
        #expect(stored.syncedUpdatedAt == nil)
    }

    @Test("a revision-targeted commit refuses a moved baseline and keeps the fresher value")
    func revisionTargetedRetry() async throws {
        let cache = InMemoryConversationCache()
        await cache.save(
            CachedConversation(
                sessionId: "s1",
                items: [item(10, "baseline")],
                throughSeq: 10,
                syncedUpdatedAt: 100,
                contentRevision: "old-rev",
            ),
        )
        let baseline = try #require(await cache.load(sessionId: "s1"))
        let fresher = await cache.update(sessionId: "s1") { current in
            CachedConversation(
                sessionId: "s1",
                items: [self.item(10, "fresher")],
                throughSeq: current?.throughSeq,
                syncedUpdatedAt: 150,
                contentRevision: current?.contentRevision,
            )
        }

        let target = ConversationReplacementTarget(
            sessionId: "s1",
            scopeId: "host/agent",
            sourceUpdatedAt: 200,
            sourceContentRevision: "rev-2",
        )
        var stager = ConversationReplacementStager(target: target)
        let source = try page("""
        {"sessionId":"s1","asOfSeq":10,"oldestRawSeq":10,"hasMore":false,
         "contentRevision":"rev-2","records":[
          {"type":"event","event":{"type":"user/message","seq":10,"time":10,
            "data":{"content":[{"type":"text","text":"source"}],"source":{"kind":"user"}}}}
        ]}
        """)
        try stager.append(source, expectedRequest: .head)
        let candidate = try stager.finish()

        let leases = ConversationWriteCoordinator()
        let lease = try #require(
            await leases.acquire(
                scopeId: target.scopeId,
                sessionId: target.sessionId,
                purpose: .replacement,
            ),
        )
        let result = await ConversationReplacementCommit.apply(
            candidate,
            baseline: baseline,
            mode: .merge,
            cache: cache,
            lease: lease,
            leases: leases,
        )
        await leases.release(lease)

        guard case .retry(let current, let reason) = result else {
            Issue.record("expected retry, got \(result)")
            return
        }
        #expect(reason == "baseline changed during staging")
        #expect(current == fresher)
        #expect(current.contentRevision == "old-rev")
        guard case .message(_, _, let text, _) = current.items.first else {
            Issue.record("expected the fresher record")
            return
        }
        #expect(text == "fresher")
        #expect(await cache.load(sessionId: "s1") == fresher)
    }

    @Test("history current requires an exact revision only when the row supplies one")
    func historyRevisionPolicy() {
        let prudent = CachedConversation(
            sessionId: "s1",
            items: [],
            throughSeq: nil,
            syncedUpdatedAt: 10,
            contentRevision: "rev-a",
        )
        #expect(HistorySyncPolicy.isCurrent(prudent, updatedAt: 10))
        #expect(HistorySyncPolicy.isCurrent(prudent, updatedAt: 10, contentRevision: "rev-a"))
        #expect(!HistorySyncPolicy.isCurrent(prudent, updatedAt: 10, contentRevision: "rev-b"))
        #expect(HistorySyncPolicy.isCurrent(prudent, updatedAt: 10, contentRevision: "  "))
        #expect(!HistorySyncPolicy.isCurrent(prudent, updatedAt: 11, contentRevision: "rev-a"))

        let unproven = CachedConversation(
            sessionId: "s1",
            items: [],
            throughSeq: nil,
            syncedUpdatedAt: 10,
        )
        #expect(!HistorySyncPolicy.isCurrent(unproven, updatedAt: 10, contentRevision: "rev-a"))
    }

    @Test("stash replay synthesis preserves the cached content revision")
    func stashPreservesRevision() async throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = InMemoryConversationCache()
        let process = StashReplayStore(directory: dir)
        await cache.save(
            CachedConversation(
                sessionId: "s1",
                items: [item(1, "old")],
                throughSeq: 1,
                contentRevision: "rev-9",
            ),
        )
        let turn = StashBundle.Turn(
            sessionId: "s1",
            turn: 3,
            startedAt: 1_000,
            endedAt: 2_000,
            state: 1,
            interval: 0,
            textSeq: 0,
            truncated: false,
            entries: [.init(interval: 0, state: 1, text: "answer", final: true)],
        )
        let bundle = StashBundle(
            bundleId: "b1",
            room: "r",
            hostId: "h",
            deviceId: "d",
            createdAt: 2_000,
            turns: [turn],
        )
        let result = await StashIngest.apply(
            bundle: bundle,
            hostId: "h",
            conversations: cache,
            process: process,
        )
        #expect(!result.synthesized.isEmpty)
        let stored = try #require(await cache.load(sessionId: "s1"))
        #expect(stored.contentRevision == "rev-9")
    }
}

/// A cache whose reads succeed and whose checked write is rejected.
///
/// It mirrors `FileConversationCache` in the one way these tests need: `load`
/// keeps returning the bytes that were there before, and `compareAndWrite`
/// reports that it could not prove the replacement durable.
private actor RejectingConversationCache: ConversationCache {
    private let stored: CachedConversation

    init(_ conversation: CachedConversation) {
        stored = conversation
    }

    func load(sessionId: String) async -> CachedConversation? { stored }

    func save(_ conversation: CachedConversation) async {}

    func update(
        sessionId: String,
        _ transform: @Sendable (CachedConversation?) -> CachedConversation,
    ) async -> CachedConversation {
        transform(stored)
    }

    func compareAndWrite(
        sessionId: String,
        expected: CachedConversation?,
        replacement: CachedConversation,
    ) async -> ConversationCacheWriteResult {
        .failed
    }

    func remove(sessionId: String) async {}

    func clear() async {}

    func count() async -> Int { 1 }
}

/// A cache that removes the session after the commit reads its baseline and
/// before the checked write runs.
private actor RemovingBeforeWriteCache: ConversationCache {
    private let base: InMemoryConversationCache

    init(_ base: InMemoryConversationCache) {
        self.base = base
    }

    func load(sessionId: String) async -> CachedConversation? {
        await base.load(sessionId: sessionId)
    }

    func save(_ conversation: CachedConversation) async {
        await base.save(conversation)
    }

    func update(
        sessionId: String,
        _ transform: @Sendable (CachedConversation?) -> CachedConversation,
    ) async -> CachedConversation {
        await base.update(sessionId: sessionId, transform)
    }

    func compareAndWrite(
        sessionId: String,
        expected: CachedConversation?,
        replacement: CachedConversation,
    ) async -> ConversationCacheWriteResult {
        await base.remove(sessionId: sessionId)
        return await base.compareAndWrite(
            sessionId: sessionId,
            expected: expected,
            replacement: replacement,
        )
    }

    func remove(sessionId: String) async { await base.remove(sessionId: sessionId) }
    func clear() async { await base.clear() }
    func count() async -> Int { await base.count() }
}
