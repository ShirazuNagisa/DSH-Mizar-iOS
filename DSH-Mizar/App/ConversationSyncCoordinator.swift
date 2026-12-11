import Foundation
import Observation
import MizarKit

/// Plans and runs one bounded history synchronization pass.
@MainActor
@Observable
final class ConversationSyncCoordinator {
    struct Progress: Sendable, Equatable {
        var current: String
        var completed: Int
        var total: Int
        var startedAt: Date = Date()
        var fraction: Double { total == 0 ? 0 : Double(completed) / Double(total) }
        var remaining: TimeInterval? {
            guard completed > 0, total > completed else { return nil }
            let elapsed = Date().timeIntervalSince(startedAt)
            guard elapsed > 0 else { return nil }
            return elapsed / Double(completed) * Double(total - completed)
        }
    }

    struct RunIdentity: Sendable, Equatable {
        let hostId: String
        let invalidation: UInt64
    }

    struct Entry: Sendable {
        let session: SessionRow
        let cursor: SessionMessagesCursor
        let coveredAt: Double
        /// The verified revision the cache held when ``cursor`` was chosen.
        ///
        /// Captured from the same load as the cursor, because the cursor and
        /// the revision describe one moment: a page that echoes no revision is
        /// only safe to fold in when this token is still the stored one.
        let baselineRevision: String?
    }

    enum Batch: Sendable {
        case answered(SessionSyncResult)
        case unsupported
        case failed(String)
    }

    enum Preflight: Sendable {
        case ready([SessionRow])
        case disconnected(String)
        case empty(String)
        case stale
    }

    typealias Validity = @MainActor () -> Bool

    struct Operations {
        var identity: @MainActor () -> RunIdentity?
        var initialTotal: @MainActor () -> Int
        var isConnected: @MainActor () -> Bool
        var preflight: @MainActor (RunIdentity) async -> Preflight
        var load: @MainActor (String) async -> CachedConversation?
        var nextCursor: @MainActor (CachedConversation?) -> SessionMessagesCursor
        var batch: @MainActor (RunIdentity, [Entry]) async -> Batch
        var fallback: @MainActor (RunIdentity, [Entry]) async -> [String: SessionMessagesResult]
        /// A nil page asks AppModel to use its ordinary reconnect-capable single-session path.
        var applyPage: @MainActor (Entry, SessionMessagesResult?, @escaping Validity) async -> Void
        var markUnchanged: @MainActor (Entry, @escaping Validity) async -> Void
        var finish: @MainActor (RunIdentity, @escaping Validity) async -> String?
        var log: @MainActor (String) -> Void
    }

    enum ReplacementFailure: Error, Sendable, Equatable {
        case cancelled
        case staleIdentity
        case pageFailed(String)
        case stageFailed(ConversationReplacementStageError)
        case commitRefused
    }

    enum ReplacementOutcome: Sendable, Equatable {
        case replaced(CachedConversation)
        case merged(CachedConversation, reason: String)
        case preserved(ReplacementFailure)
    }

    /// One opt-in rebuild of one conversation.
    ///
    /// AppModel supplies the existing paged message reads. The coordinator owns
    /// the lease, staging and commit, while the cache itself is never cleared.
    struct ReplacementOperations {
        var identity: @MainActor () -> RunIdentity?
        var cache: any ConversationCache
        var leases: ConversationWriteCoordinator
        var target: ConversationReplacementTarget
        var mode: ConversationReplacementMode
        var pageLimit: Int = 512
        var loadPage: @MainActor (
            ConversationReplacementPageRequest,
            @escaping Validity
        ) async throws -> SessionMessagesResult
        var log: @MainActor (String) -> Void
    }

    static let windowSize = 24
    static let maxBytes = 600_000
    static let pageSize = 200

    private(set) var progress: Progress?
    private(set) var problem: String?
    var isSyncing: Bool { progress != nil }

    func sync(using operations: Operations) async {
        guard progress == nil else {
            operations.log("history sync: already running, second request ignored")
            return
        }
        operations.log("history sync: starting")
        let startedAt = Date()
        progress = Progress(current: "", completed: 0, total: operations.initialTotal(), startedAt: startedAt)
        problem = nil
        defer { progress = nil }

        guard !Task.isCancelled else { return }
        guard let identity = operations.identity() else {
            problem = "Not connected to the computer."
            return
        }
        guard valid(identity, operations) else { return }
        let preflight = await operations.preflight(identity)
        guard valid(identity, operations) else { return }
        let sessions: [SessionRow]
        switch preflight {
        case .ready(let rows): sessions = rows
        case .disconnected(let message):
            operations.log("history sync: skipped, not connected to the computer")
            problem = message
            return
        case .empty(let message):
            operations.log("history sync: the computer listed no sessions, or the list could not be read")
            problem = message
            return
        case .stale: return
        }
        guard valid(identity, operations) else { return }

        let runnable = sessions.filter { !$0.isSubagent }
        progress = Progress(current: "", completed: 0, total: runnable.count, startedAt: startedAt)
        operations.log("history sync: \(runnable.count) sessions to fetch")

        var queue: [Entry] = []
        var completed = 0
        for session in runnable {
            guard valid(identity, operations) else { return }
            let cached = await operations.load(session.sessionId)
            guard valid(identity, operations) else { return }
            if HistorySyncPolicy.isCurrent(cached, updatedAt: session.updatedAt) {
                completed += 1
                progress?.completed = completed
                operations.log("history sync: \(session.sessionId) unchanged")
                continue
            }
            let cursor = operations.nextCursor(cached)
            // Whitespace is the host saying "no revision": a token needs text.
            // Kept literal otherwise -- the admission rule compares strings.
            let baseline = cached?.contentRevision.flatMap { revision -> String? in
                let text = revision.trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : revision
            }
            queue.append(Entry(
                session: session,
                cursor: cursor,
                coveredAt: cached?.syncedUpdatedAt ?? 0,
                baselineRevision: baseline,
            ))
        }

        var unsupported = false
        while !queue.isEmpty {
            guard valid(identity, operations) else { return }
            guard operations.isConnected() else {
                operations.log("history sync: stopped with \(queue.count) session(s) unread, not connected")
                break
            }
            let window = Array(queue.prefix(Self.windowSize))
            let rest = Array(queue.dropFirst(window.count))
            var handled = Set<String>()

            if !unsupported {
                let outcome = await operations.batch(identity, window)
                guard valid(identity, operations) else { return }
                switch outcome {
                case .unsupported:
                    unsupported = true
                    operations.log("history sync: this computer does not answer batched reads; one request per session")
                case .failed(let message):
                    operations.log("history sync: batch read failed (\(message)); reading this window one by one")
                case .answered(let result):
                    for item in result.items {
                        guard let entry = window.first(where: { $0.session.sessionId == item.sessionId }),
                              handled.insert(item.sessionId).inserted else { continue }
                        guard valid(identity, operations) else { return }
                        progress?.current = Self.label(for: entry.session)
                        if item.unchanged == true {
                            await operations.markUnchanged(entry, { self.valid(identity, operations) })
                        } else if let page = item.messages {
                            await operations.applyPage(entry, page, { self.valid(identity, operations) })
                        } else {
                            operations.log("history sync: \(entry.session.sessionId) in batch failed: \(item.error?.message ?? "no answer")")
                            await operations.applyPage(entry, nil, { self.valid(identity, operations) })
                        }
                        guard valid(identity, operations) else { return }
                        completed += 1
                        setProgress(entry.session, completed, runnable.count, startedAt)
                    }
                    if handled.isEmpty {
                        operations.log("history sync: the batch answered no sessions; reading this window one by one")
                    } else {
                        queue = window.filter { !handled.contains($0.session.sessionId) } + rest
                        continue
                    }
                }
            }

            let pages = await operations.fallback(identity, window)
            guard valid(identity, operations) else { return }
            completed = await fallbackWindow(
                window,
                pages: pages,
                identity: identity,
                operations: operations,
                total: runnable.count,
                startedAt: startedAt,
                completed: completed,
            )
            guard valid(identity, operations) else { return }
            queue = rest
        }

        guard valid(identity, operations) else { return }
        let finishProblem = await operations.finish(identity, { self.valid(identity, operations) })
        guard valid(identity, operations) else { return }
        problem = finishProblem
        operations.log(String(format: "history sync: finished in %.1f s", Date().timeIntervalSince(startedAt)))
    }

    /// Stage and commit one exact target, retaining the stored copy until the
    /// final checked update.
    ///
    /// A page, network or validation failure returns `.preserved` and performs
    /// no cache write. A host without a trusted revision reaches the merge
    /// branch, preserving local-only records.
    func replaceConversation(using operations: ReplacementOperations) async -> ReplacementOutcome {
        guard !Task.isCancelled else { return .preserved(.cancelled) }
        guard let identity = operations.identity() else {
            return .preserved(.staleIdentity)
        }
        let valid: Validity = {
            !Task.isCancelled && operations.identity() == identity
        }

        guard let lease = await operations.leases.acquire(
            scopeId: operations.target.scopeId,
            sessionId: operations.target.sessionId,
            purpose: .replacement,
        ) else {
            return .preserved(.cancelled)
        }

        func preserve(_ failure: ReplacementFailure) async -> ReplacementOutcome {
            await operations.leases.release(lease)
            return .preserved(failure)
        }

        let baseline = await operations.cache.load(sessionId: operations.target.sessionId)
        var stager = ConversationReplacementStager(
            target: operations.target,
            pageLimit: operations.pageLimit,
        )
        while let request = stager.request {
            guard !Task.isCancelled else {
                return await preserve(.cancelled)
            }
            guard valid() else {
                return await preserve(.staleIdentity)
            }
            do {
                let page = try await operations.loadPage(request, valid)
                guard !Task.isCancelled, valid() else {
                    return await preserve(.staleIdentity)
                }
                try stager.append(page, expectedRequest: request)
            } catch let error as ConversationReplacementStageError {
                return await preserve(.stageFailed(error))
            } catch {
                return await preserve(.pageFailed(String(describing: error)))
            }
        }

        let candidate: ConversationReplacementCandidate
        do {
            candidate = try stager.finish()
        } catch let error as ConversationReplacementStageError {
            return await preserve(.stageFailed(error))
        } catch {
            return await preserve(.pageFailed(String(describing: error)))
        }
        guard !Task.isCancelled, valid() else {
            return await preserve(.staleIdentity)
        }

        let result = await ConversationReplacementCommit.apply(
            candidate,
            baseline: baseline,
            mode: operations.mode,
            cache: operations.cache,
            lease: lease,
            leases: operations.leases,
        )
        await operations.leases.release(lease)

        switch result {
        case .replaced(let conversation):
            operations.log(
                "conversation \(operations.target.sessionId): replaced \(conversation.items.count) items from \(candidate.pageCount) pages",
            )
            return .replaced(conversation)
        case .merged(let conversation, let reason):
            operations.log(
                "conversation \(operations.target.sessionId): merged \(candidate.pageCount) pages (\(reason))",
            )
            return .merged(conversation, reason: reason)
        case .retry(_, let reason):
            operations.log("conversation \(operations.target.sessionId): kept the newer cache (\(reason))")
            return .preserved(.commitRefused)
        case .preserved:
            return .preserved(.commitRefused)
        }
    }

    private func fallbackWindow(
        _ entries: [Entry],
        pages: [String: SessionMessagesResult],
        identity: RunIdentity,
        operations: Operations,
        total: Int,
        startedAt: Date,
        completed: Int,
    ) async -> Int {
        var completed = completed
        for entry in entries {
            guard !Task.isCancelled, valid(identity, operations) else { return completed }
            progress?.current = Self.label(for: entry.session)
            await operations.applyPage(entry, pages[entry.session.sessionId], { self.valid(identity, operations) })
            guard !Task.isCancelled, valid(identity, operations) else { return completed }
            completed += 1
            setProgress(entry.session, completed, total, startedAt)
        }
        return completed
    }

    private func setProgress(_ session: SessionRow, _ completed: Int, _ total: Int, _ startedAt: Date) {
        progress = Progress(
            current: Self.label(for: session),
            completed: completed,
            total: total,
            startedAt: startedAt,
        )
    }

    private static func label(for session: SessionRow) -> String {
        session.cwd.map { ($0 as NSString).lastPathComponent } ?? session.sessionId
    }

    private func valid(_ identity: RunIdentity, _ operations: Operations) -> Bool {
        !Task.isCancelled && operations.identity() == identity
    }
}
