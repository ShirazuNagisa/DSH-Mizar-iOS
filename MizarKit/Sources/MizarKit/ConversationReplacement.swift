//
//  ConversationReplacement.swift
//  MizarKit
//
//  Stage a complete conversation beside the live cache, then replace or merge
//  it in one checked write. The old file remains readable throughout staging.
//

import Foundation

/// The one conversation and remote scope a rebuild may touch.
public struct ConversationReplacementTarget: Sendable, Equatable {
    public let sessionId: String
    public let scopeId: String
    public let sourceUpdatedAt: Double?
    /// The source content revision this target was requested for, when the row
    /// supplied one. A nonempty value makes every staged page echo it and makes
    /// a complete candidate eligible to record it after a checked write.
    public let sourceContentRevision: String?

    public init(
        sessionId: String,
        scopeId: String,
        sourceUpdatedAt: Double? = nil,
        sourceContentRevision: String? = nil,
    ) {
        self.sessionId = sessionId
        self.scopeId = scopeId
        self.sourceUpdatedAt = sourceUpdatedAt
        self.sourceContentRevision = sourceContentRevision
    }
}

public enum ConversationReplacementPageRequest: Sendable, Equatable {
    case head
    case before(Int)
}

public enum ConversationReplacementStageError: Error, Sendable, Equatable {
    case wrongSession
    case emptyScope
    case missingSequence
    case nonPositiveSequence
    case nonIncreasingCursor(previous: Int, next: Int)
    case pageCutAheadOfHead
    case duplicateSequenceWithDifferentContent(seq: Int)
    case duplicateId(String)
    case incomplete(nextCursor: Int?, pageCount: Int)
    case pageLimitReached(Int)
    case contentRevisionMismatch(expected: String, actual: String?)
}

/// A validated page set waiting beside the live cache.
public struct ConversationReplacementCandidate: Sendable, Equatable {
    public let target: ConversationReplacementTarget
    public let items: [ConversationItem]
    public let turns: [ConversationTurn]?
    public let cutSeq: Int?
    public let oldestSeq: Int?
    public let newestDeliveredSeq: Int?
    public let latestContext: ContextPressure?
    public let pageCount: Int
    public let complete: Bool

    public init(
        target: ConversationReplacementTarget,
        items: [ConversationItem],
        turns: [ConversationTurn]?,
        cutSeq: Int?,
        oldestSeq: Int?,
        newestDeliveredSeq: Int?,
        latestContext: ContextPressure?,
        pageCount: Int,
        complete: Bool,
    ) {
        self.target = target
        self.items = items
        self.turns = turns
        self.cutSeq = cutSeq
        self.oldestSeq = oldestSeq
        self.newestDeliveredSeq = newestDeliveredSeq
        self.latestContext = latestContext
        self.pageCount = pageCount
        self.complete = complete
    }
}

/// Accumulate newest-to-oldest pages and validate their sequence identities.
public struct ConversationReplacementStager: Sendable {
    private let target: ConversationReplacementTarget
    private let pageLimit: Int
    private var pages: [SessionMessagesResult] = []
    private var headCut: Int?
    private var before: Int?
    private var lowestRawSeq: Int?
    private var newestDeliveredSeq: Int?
    private var recordsBySeq: [Int: SessionRecord] = [:]
    private var itemIds: Set<String> = []

    public init(target: ConversationReplacementTarget, pageLimit: Int = 512) {
        self.target = target
        self.pageLimit = max(1, pageLimit)
    }

    public var request: ConversationReplacementPageRequest? {
        if pages.isEmpty { return .head }
        guard pages.last?.hasMore == true, let before else { return nil }
        return .before(before)
    }

    public mutating func append(
        _ page: SessionMessagesResult,
        expectedRequest: ConversationReplacementPageRequest,
    ) throws {
        guard request == expectedRequest else {
            if case .before(let requested) = expectedRequest {
                throw ConversationReplacementStageError.nonIncreasingCursor(
                    previous: requested,
                    next: page.oldestRawSeq ?? page.oldestSeq ?? requested,
                )
            }
            throw ConversationReplacementStageError.pageCutAheadOfHead
        }
        guard pages.count < pageLimit else {
            throw ConversationReplacementStageError.pageLimitReached(pageLimit)
        }
        guard page.sessionId == target.sessionId else {
            throw ConversationReplacementStageError.wrongSession
        }
        if let expected = target.sourceContentRevision,
           !expected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           page.contentRevision != expected {
            throw ConversationReplacementStageError.contentRevisionMismatch(
                expected: expected,
                actual: page.contentRevision,
            )
        }

        let seqs = try page.records.map { record -> Int in
            guard let seq = record.seq else {
                throw ConversationReplacementStageError.missingSequence
            }
            guard seq > 0 else {
                throw ConversationReplacementStageError.nonPositiveSequence
            }
            return seq
        }
        if let before {
            for seq in seqs where seq >= before {
                throw ConversationReplacementStageError.nonIncreasingCursor(
                    previous: before,
                    next: seq,
                )
            }
        }
        if pages.isEmpty {
            headCut = page.asOfSeq
        } else {
            if let headCut, let cut = page.asOfSeq, cut > headCut {
                throw ConversationReplacementStageError.pageCutAheadOfHead
            }
        }

        for (record, seq) in zip(page.records, seqs) {
            if let known = recordsBySeq[seq] {
                guard known == record else {
                    throw ConversationReplacementStageError.duplicateSequenceWithDifferentContent(seq: seq)
                }
                continue
            }
            recordsBySeq[seq] = record
            for item in record.conversationItems() {
                guard itemIds.insert(item.id).inserted else {
                    throw ConversationReplacementStageError.duplicateId(item.id)
                }
            }
        }

        let low = page.oldestRawSeq ?? page.oldestSeq ?? seqs.min()
        if page.hasMore {
            guard let low else {
                throw ConversationReplacementStageError.incomplete(
                    nextCursor: nil,
                    pageCount: pages.count + 1,
                )
            }
            if let lowestRawSeq, low >= lowestRawSeq {
                throw ConversationReplacementStageError.nonIncreasingCursor(
                    previous: lowestRawSeq,
                    next: low,
                )
            }
            before = low
        } else {
            before = nil
        }

        pages.append(page)
        lowestRawSeq = [lowestRawSeq, low].compactMap { $0 }.min()
        newestDeliveredSeq = [newestDeliveredSeq, seqs.max()].compactMap { $0 }.max()
    }

    public func finish() throws -> ConversationReplacementCandidate {
        guard !target.scopeId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ConversationReplacementStageError.emptyScope
        }
        guard let head = pages.first, pages.last?.hasMore == false else {
            throw ConversationReplacementStageError.incomplete(
                nextCursor: before,
                pageCount: pages.count,
            )
        }

        var items: [ConversationItem] = []
        var turns: [ConversationTurn] = []
        for page in pages.reversed() {
            items = mergeConversations(cached: items, fresh: page.conversationItems())
            turns = mergeTurns(cached: turns, fresh: page.conversationTurns())
        }
        return ConversationReplacementCandidate(
            target: target,
            items: items,
            turns: turns.isEmpty ? nil : turns,
            cutSeq: headCut,
            oldestSeq: lowestRawSeq,
            newestDeliveredSeq: newestDeliveredSeq,
            latestContext: head.context,
            pageCount: pages.count,
            complete: headCut != nil && pages.last?.hasMore == false,
        )
    }
}

public enum ConversationReplacementMode: Sendable, Equatable {
    /// Merge by id, retaining local-only records. A complete target revision
    /// lets the source win same-id collisions.
    case merge
    /// A source that supplied an independently trusted revision token.
    case verifiedFull(revision: String)
}

public enum ConversationReplacementCommitResult: Sendable, Equatable {
    /// A verified rebuild completed. The staged source won every id it carried;
    /// records unique to the local cache were retained.
    case replaced(CachedConversation)
    /// An additive or revision-targeted merge completed.
    case merged(CachedConversation, reason: String)
    /// The baseline moved while staging. Nothing was written over the current
    /// value; the caller can reload and stage again.
    case retry(CachedConversation, reason: String)
    case preserved
}

/// Compare against the staging baseline and atomically install the result.
public enum ConversationReplacementCommit {
    public static func apply(
        _ candidate: ConversationReplacementCandidate,
        baseline: CachedConversation?,
        mode: ConversationReplacementMode,
        cache: any ConversationCache,
        lease: ConversationWriteLease,
        leases: ConversationWriteCoordinator,
        now: Date = Date(),
    ) async -> ConversationReplacementCommitResult {
        guard lease.purpose == .replacement,
              lease.sessionId == candidate.target.sessionId,
              lease.scopeId == candidate.target.scopeId,
              await leases.isCurrent(lease)
        else { return .preserved }

        let targetRevision = nonempty(candidate.target.sourceContentRevision)
        let modeRevision: String?
        switch mode {
        case .merge:
            modeRevision = nil
        case .verifiedFull(let revision):
            modeRevision = nonempty(revision)
        }
        // Two independent claims about the source must name the same revision.
        // If they disagree, neither proves which bytes were staged.
        if let targetRevision, let modeRevision, targetRevision != modeRevision {
            return .preserved
        }
        // Only a complete candidate may record the revision its pages echoed.
        let validatedRevision = candidate.complete
            ? (targetRevision ?? modeRevision)
            : nil
        let revisionBacked = targetRevision != nil || modeRevision != nil
        let explicitFullRebuild = candidate.complete && modeRevision != nil

        let current = await cache.load(sessionId: candidate.target.sessionId)
        // A baseline that has since been deleted is a deletion, not an empty
        // slot waiting for the staged candidate. Recreating it would resurrect
        // data the operator removed.
        if baseline != nil, current == nil { return .preserved }

        if revisionBacked, current != baseline {
            // The row pinned a revision and the cache moved while the pages
            // were being read. Keep the newer value; the caller can stage
            // again against it.
            guard let current else { return .preserved }
            return .retry(current, reason: "baseline changed during staging")
        }

        let plan = plan(
            candidate,
            current: current,
            now: now,
            baselineUnchanged: current == baseline,
            explicitFullRebuild: explicitFullRebuild,
            sourceVerified: candidate.complete && targetRevision != nil,
            validatedRevision: validatedRevision,
            mergeReason: mergeReason(mode: mode, modeRevision: modeRevision, complete: candidate.complete),
        )

        let result = await cache.compareAndWrite(
            sessionId: candidate.target.sessionId,
            expected: current,
            replacement: plan.conversation,
        )
        // Revalidated even when the write landed: a value written while another
        // writer owns the session is no longer this commit's result.
        guard await leases.isCurrent(lease) else { return .preserved }
        switch result {
        case .stored(let stored):
            if plan.replaces { return .replaced(stored) }
            return .merged(
                stored,
                reason: plan.reason ?? "cache changed during staging",
            )
        case .changed(let newer):
            // The cache moved between the fresh read and the checked write.
            // Nothing was written; a removed cache stays removed.
            guard let newer else { return .preserved }
            return .retry(newer, reason: "cache changed during staging")
        case .failed:
            return .preserved
        }
    }

    private struct WritePlan {
        let conversation: CachedConversation
        let replaces: Bool
        let reason: String?
    }

    private static func plan(
        _ candidate: ConversationReplacementCandidate,
        current: CachedConversation?,
        now: Date,
        baselineUnchanged: Bool,
        explicitFullRebuild: Bool,
        sourceVerified: Bool,
        validatedRevision: String?,
        mergeReason: String,
    ) -> WritePlan {
        // A full rebuild is only safe against the exact baseline it was staged
        // from; a moved cache keeps its own correction. Even then, local-only
        // records are retained -- see `rebuilt`.
        if explicitFullRebuild, baselineUnchanged {
            return WritePlan(
                conversation: rebuilt(
                    candidate,
                    current: current,
                    now: now,
                    contentRevision: validatedRevision ?? current?.contentRevision,
                ),
                replaces: true,
                reason: nil,
            )
        }
        // A nonempty target revision with a complete candidate proves the
        // source is current, so its same-ID values win. Without that proof the
        // live cache wins collisions and the page may only add new ids.
        let sourceWins = sourceVerified && baselineUnchanged
        return WritePlan(
            conversation: merge(
                candidate,
                current: current,
                now: now,
                sourceWins: sourceWins,
                contentRevision: sourceWins
                    ? (validatedRevision ?? current?.contentRevision)
                    : current?.contentRevision,
            ),
            replaces: false,
            reason: baselineUnchanged ? mergeReason : "cache changed during staging",
        )
    }

    /// A complete verified rebuild, with the source winning every id it carries.
    ///
    /// Local-only records survive: a full copy of the host's history is not
    /// evidence that a record the phone wrote and the host has not echoed yet
    /// should disappear. Everything the source does carry wins its id, which is
    /// what makes this a rebuild rather than an ordinary merge.
    private static func rebuilt(
        _ candidate: ConversationReplacementCandidate,
        current: CachedConversation?,
        now: Date,
        contentRevision: String?,
    ) -> CachedConversation {
        CachedConversation(
            sessionId: candidate.target.sessionId,
            items: mergeConversations(
                cached: current?.items ?? [],
                fresh: candidate.items,
            ),
            throughSeq: candidate.cutSeq,
            syncedAt: current?.syncedAt ?? now,
            hasMore: false,
            turns: mergedTurns(cached: current?.turns, fresh: candidate.turns),
            oldestSeq: candidate.oldestSeq,
            historyCursor: candidate.oldestSeq,
            stats: stats(candidate.latestContext, over: current?.stats),
            deliveredSeq: candidate.newestDeliveredSeq,
            syncedUpdatedAt: candidate.target.sourceUpdatedAt ?? current?.syncedUpdatedAt,
            contentRevision: contentRevision,
            narratives: current?.narratives,
            provenance: current?.provenance,
            seqPrecisionFixed: current?.seqPrecisionFixed,
        )
    }

    private static func merge(
        _ candidate: ConversationReplacementCandidate,
        current: CachedConversation?,
        now: Date,
        sourceWins: Bool,
        contentRevision: String?,
    ) -> CachedConversation {
        let items = sourceWins
            ? mergeConversations(cached: current?.items ?? [], fresh: candidate.items)
            : mergeConversations(cached: candidate.items, fresh: current?.items ?? [])
        let turns = sourceWins
            ? mergedTurns(cached: current?.turns, fresh: candidate.turns)
            : mergedTurns(cached: candidate.turns, fresh: current?.turns)
        // Only a verified write may advance what the row's `updatedAt` covers.
        let syncedUpdatedAt = sourceWins
            ? (candidate.target.sourceUpdatedAt ?? current?.syncedUpdatedAt)
            : current?.syncedUpdatedAt
        return CachedConversation(
            sessionId: candidate.target.sessionId,
            items: items,
            throughSeq: [current?.throughSeq, candidate.cutSeq].compactMap { $0 }.max(),
            syncedAt: current?.syncedAt ?? now,
            hasMore: false,
            turns: turns,
            oldestSeq: [current?.oldestSeq, candidate.oldestSeq].compactMap { $0 }.min(),
            historyCursor: [current?.historyCursor, candidate.oldestSeq].compactMap { $0 }.min(),
            stats: stats(candidate.latestContext, over: current?.stats),
            deliveredSeq: [current?.deliveredSeq, candidate.newestDeliveredSeq]
                .compactMap { $0 }
                .max(),
            syncedUpdatedAt: syncedUpdatedAt,
            contentRevision: contentRevision,
            narratives: current?.narratives,
            provenance: current?.provenance,
            seqPrecisionFixed: current?.seqPrecisionFixed,
        )
    }

    /// Fold two optional turn lists without turning "no turns" into `[]`.
    ///
    /// The distinction matters to the checked write: an empty array is not
    /// equal to `nil`, so a merge that invented one would rewrite a file to
    /// say something different while storing the same conversation.
    private static func mergedTurns(
        cached: [ConversationTurn]?,
        fresh: [ConversationTurn]?,
    ) -> [ConversationTurn]? {
        guard cached != nil || fresh != nil else { return nil }
        let merged = mergeTurns(cached: cached ?? [], fresh: fresh ?? [])
        return merged.isEmpty ? nil : merged
    }

    private static func stats(
        _ context: ContextPressure?,
        over previous: SessionStatsFrame?,
    ) -> SessionStatsFrame? {
        guard let context else { return previous }
        return SessionStatsFrame(context: context).merging(previous)
    }

    private static func mergeReason(
        mode: ConversationReplacementMode,
        modeRevision: String?,
        complete: Bool,
    ) -> String {
        switch mode {
        case .merge:
            return "merge requested"
        case .verifiedFull:
            if modeRevision == nil { return "revision missing" }
            if !complete { return "source incomplete" }
            return "cache changed during staging"
        }
    }

    private static func nonempty(_ value: String?) -> String? {
        guard let value else { return nil }
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}
