//
//  ScopedRemoteStorage.swift
//  MizarKit
//
//  Scoped conversation and session-index stores.
//

import CryptoKit
import Foundation

/// The durable server-and-desktop identity shared by conversation and index
/// caches.
public struct RemoteStorageScope: Codable, Hashable, Sendable {
    public let server: RemoteServerScope
    public let hostId: String
    public let agentId: String?

    public init?(
        server: RemoteServerScope,
        hostId: String,
        agentId: String? = nil,
    ) {
        let clean = hostId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        let cleanAgent = agentId?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.server = server
        self.hostId = clean
        self.agentId = cleanAgent?.isEmpty == false ? cleanAgent : nil
    }

    fileprivate var identity: String {
        [
            server.serverMode.rawValue,
            server.canonicalOrigin,
            server.accountId ?? "",
            hostId,
            agentId ?? "",
        ].map { "\($0.utf8.count):\($0)" }.joined(separator: "|")
    }
}

// MARK: - Legacy evidence

/// One paired-host record, read as evidence about where an unscoped legacy
/// cache may have come from.
///
/// `server` is `nil` when the record does not prove an exact origin or account
/// -- a direct-address pairing, an official pairing without the exact signed-in
/// account, or an unreadable relay URL. Such a binding is deliberately kept in
/// the list: it still means "this host id exists", which is what makes a legacy
/// key ambiguous when the same id appears under another origin.
public struct LegacyHostBinding: Sendable, Hashable {
    /// The exact server identity this pairing proves, when it proves one.
    public let server: RemoteServerScope?
    /// The id the old unscoped cache was filed under.
    public let legacyHostId: String
    /// The canonical host id the exact account maps this legacy id to.
    ///
    /// Equal to ``legacyHostId`` for a self-hosted pairing. `nil` means the
    /// official map could not link the two ids unambiguously, so no migration
    /// may use this binding.
    public let canonicalHostId: String?
    /// The agent recorded on the pairing, when it recorded one.
    public let engine: String?

    public init(
        server: RemoteServerScope?,
        legacyHostId: String,
        canonicalHostId: String?,
        engine: String? = nil,
    ) {
        self.server = server
        self.legacyHostId = legacyHostId
        self.canonicalHostId = canonicalHostId
        self.engine = engine
    }

    /// Every nonempty host-file key this binding can own.
    public var aliases: Set<String> {
        var keys: Set<String> = []
        for value in [legacyHostId, canonicalHostId] {
            guard let value else { continue }
            let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty { keys.insert(clean) }
        }
        return keys
    }
}

/// Turn known pairing records into proof for (or against) migrating old
/// unscoped caches.
///
/// Nothing here guesses an origin or an account. An official record is only
/// evidence for the exact account that is signed in, and only when the relay
/// origin matches the official origin exactly. A self-hosted record is only
/// evidence for the exact normalized origin in its own `baseURL`.
public enum ScopedRemoteLegacyEvidence {
    /// The bindings represented by every known pairing.
    ///
    /// - Parameters:
    ///   - pairedHosts: every pairing this install knows, across all servers.
    ///   - officialAccountId: the exact signed-in account, or `nil` when none.
    ///   - officialCanonicalHostIds: the verified directory-id-to-host-id map
    ///     for that exact account. Never pass another account's map here.
    public static func hostBindings(
        pairedHosts: [PairedHost],
        officialAccountId: String?,
        officialCanonicalHostIds: [String: String] = [:],
    ) -> [LegacyHostBinding] {
        let account = cleaned(officialAccountId)
        var bindings: [LegacyHostBinding] = []
        for paired in pairedHosts {
            guard let legacyHostId = cleaned(paired.hostId) else { continue }
            let origin = paired.baseURL.flatMap { RelayTier.canonicalOrigin($0) }

            if let origin,
               origin == RemoteServerScope.officialOrigin,
               let account,
               let server = RemoteServerScope(
                   serverMode: .official,
                   canonicalOrigin: origin,
                   accountId: account,
               ) {
                let aliases = [legacyHostId, cleaned(paired.deviceId)]
                    .compactMap { $0 }
                let mapped = Set(aliases.compactMap { officialCanonicalHostIds[$0] })
                let canonical: String?
                switch mapped.count {
                case 0: canonical = legacyHostId
                case 1: canonical = mapped.first
                default: canonical = nil
                }
                bindings.append(
                    LegacyHostBinding(
                        server: server,
                        legacyHostId: legacyHostId,
                        canonicalHostId: canonical,
                        engine: cleaned(paired.engine),
                    ),
                )
                continue
            }

            if let origin,
               origin != RemoteServerScope.officialOrigin,
               let server = RemoteServerScope(
                   serverMode: .selfHosted,
                   canonicalOrigin: origin,
               ) {
                bindings.append(
                    LegacyHostBinding(
                        server: server,
                        legacyHostId: legacyHostId,
                        canonicalHostId: legacyHostId,
                        engine: cleaned(paired.engine),
                    ),
                )
                continue
            }

            bindings.append(
                LegacyHostBinding(
                    server: nil,
                    legacyHostId: legacyHostId,
                    canonicalHostId: nil,
                    engine: cleaned(paired.engine),
                ),
            )
        }
        // `PairedHost` is a value and a store may briefly hold the same record
        // twice while one copy is being replaced. Identical records are one
        // binding, not an ambiguity.
        return Array(Set(bindings)).sorted {
            if $0.legacyHostId != $1.legacyHostId {
                return $0.legacyHostId < $1.legacyHostId
            }
            return ($0.server?.canonicalOrigin ?? "") < ($1.server?.canonicalOrigin ?? "")
        }
    }

    /// The one legacy index key that this exact scope may migrate, if any.
    ///
    /// The rule is deliberately strict: the binding must prove the exact
    /// server, must match the scope's host by canonical or legacy id, and the
    /// legacy key must not occur under any other server identity. One host id
    /// under two self-hosted origins therefore returns no key at all -- the old
    /// cache cannot be attributed, so it stays where it is.
    public static func provenLegacyHostIds(
        for scope: RemoteStorageScope,
        bindings: [LegacyHostBinding],
    ) -> [String] {
        var proven: Set<String> = []
        for binding in bindings {
            guard binding.server == scope.server,
                  binding.canonicalHostId == scope.hostId
                    || binding.legacyHostId == scope.hostId
            else { continue }
            let sameKey = bindings.filter { $0.legacyHostId == binding.legacyHostId }
            guard sameKey.count == 1,
                  let only = sameKey.first,
                  only.server == scope.server,
                  only.aliases.contains(scope.hostId)
            else { continue }
            proven.formUnion(binding.aliases)
        }
        // Two distinct legacy keys for one canonical host are two possible
        // sources, not one: copying either would be a guess.
        return Array(proven).sorted()
    }

    /// Every legacy index key the known pairings can name.
    ///
    /// Used to notice a session id claimed by two old indexes, even when only
    /// one of them is attributable to the scope being migrated.
    public static func allLegacyHostIds(in bindings: [LegacyHostBinding]) -> [String] {
        Array(Set(bindings.flatMap(\.aliases))).sorted()
    }

    private static func cleaned(_ value: String?) -> String? {
        guard let value else { return nil }
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

/// A conversation store whose physical keys include the full remote scope.
///
/// The wrapper intentionally does not read the legacy unscoped filenames on its
/// own. A legacy conversation is copied only when the supplied pairing evidence
/// proves one exact host, one exact server and one agent.
public actor ScopedConversationCache: ConversationCache {
    private let base: any ConversationCache
    private let scope: RemoteStorageScope
    private let legacyIndexStore: (any SessionIndexStore)?
    private let legacyBindings: [LegacyHostBinding]
    private let provenLegacyHostIds: [String]
    private let allLegacyHostIds: [String]
    private let currentHostEngine: String?
    private var legacyIndexes: [String: SessionIndex]?
    private var knownKeys: Set<String> = []

    public init(
        base: any ConversationCache,
        scope: RemoteStorageScope,
        legacyIndexStore: (any SessionIndexStore)? = nil,
        legacyBindings: [LegacyHostBinding] = [],
        currentHostEngine: String? = nil,
    ) {
        self.base = base
        self.scope = scope
        self.legacyIndexStore = legacyIndexStore
        self.legacyBindings = legacyBindings
        self.provenLegacyHostIds = ScopedRemoteLegacyEvidence.provenLegacyHostIds(
            for: scope,
            bindings: legacyBindings,
        )
        self.allLegacyHostIds = ScopedRemoteLegacyEvidence.allLegacyHostIds(
            in: legacyBindings,
        )
        self.currentHostEngine = currentHostEngine
    }

    public func load(sessionId: String) async -> CachedConversation? {
        let key = storageKey(sessionId)
        knownKeys.insert(key)
        if let stored = await base.load(sessionId: key) {
            return stored.renamed(to: sessionId)
        }
        return await migrateLegacyConversation(sessionId: sessionId)
    }

    /// Copy one legacy conversation only when the proof is exact.
    ///
    /// The session must occur exactly once across every old index the known
    /// pairings name. Repeating it in a second index is an ambiguity, not a
    /// duplicate to deduplicate: the same id can belong to another computer.
    private func migrateLegacyConversation(sessionId: String) async -> CachedConversation? {
        guard let legacyIndexStore,
              !provenLegacyHostIds.isEmpty
        else { return nil }

        let indexes = await loadLegacyIndexes(from: legacyIndexStore)
        var claimed: (hostId: String, row: SessionRow)?
        for (hostId, index) in indexes {
            let rows = index.sessions.filter { $0.sessionId == sessionId }
            guard !rows.isEmpty else { continue }
            guard rows.count == 1, claimed == nil else { return nil }
            claimed = (hostId, rows[0])
        }
        guard let claimed,
              provenLegacyHostIds.contains(claimed.hostId),
              let agent = provenAgent(for: claimed.row, hostId: claimed.hostId),
              agent == scope.agentId,
              let legacy = await base.load(sessionId: sessionId)
        else { return nil }

        let key = storageKey(sessionId)
        // `update` makes "already scoped wins" atomic even if a save lands
        // between the load above and this copy.
        let stored = await base.update(sessionId: key) { current in
            current ?? legacy.renamed(to: key)
        }
        knownKeys.insert(key)
        guard stored.sessionId == key else { return nil }
        return stored.renamed(to: sessionId)
    }

    /// Every old index the known pairings can name, loaded at most once.
    private func loadLegacyIndexes(
        from store: any SessionIndexStore,
    ) async -> [String: SessionIndex] {
        if let legacyIndexes { return legacyIndexes }
        var loaded: [String: SessionIndex] = [:]
        for hostId in allLegacyHostIds {
            if let index = await store.load(hostId: hostId), index.hostId == hostId {
                loaded[hostId] = index
            }
        }
        legacyIndexes = loaded
        return loaded
    }

    /// The agent an old index row proves, or `nil` when it proves none.
    ///
    /// A row's own prefix is authoritative. A bare id may use the one engine
    /// recorded on the unique validated pairing, or the current host's engine,
    /// but only when those do not disagree.
    private func provenAgent(for row: SessionRow, hostId: String) -> String? {
        if let named = row.namedEngine { return named }
        let bindingEngines = legacyBindings
            .filter { $0.aliases.contains(hostId) && $0.server == scope.server }
            .compactMap(\.engine)
        let candidates = Set(
            (bindingEngines + [currentHostEngine].compactMap { clean($0) })
                .map { clean($0) }
                .compactMap { $0 },
        )
        return candidates.count == 1 ? candidates.first : nil
    }

    private func clean(_ value: String?) -> String? {
        guard let value else { return nil }
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    public func save(_ conversation: CachedConversation) async {
        let key = storageKey(conversation.sessionId)
        knownKeys.insert(key)
        await base.save(conversation.renamed(to: key))
    }

    @discardableResult
    public func update(
        sessionId: String,
        _ transform: @Sendable (CachedConversation?) -> CachedConversation,
    ) async -> CachedConversation {
        let key = storageKey(sessionId)
        knownKeys.insert(key)
        let stored = await base.update(sessionId: key) { current in
            transform(current?.renamed(to: sessionId)).renamed(to: key)
        }
        return stored.renamed(to: sessionId)
    }

    public func compareAndWrite(
        sessionId: String,
        expected: CachedConversation?,
        replacement: CachedConversation,
    ) async -> ConversationCacheWriteResult {
        guard replacement.sessionId == sessionId,
              expected?.sessionId == nil || expected?.sessionId == sessionId
        else { return .failed }
        let key = storageKey(sessionId)
        knownKeys.insert(key)
        let result = await base.compareAndWrite(
            sessionId: key,
            expected: expected?.renamed(to: key),
            replacement: replacement.renamed(to: key),
        )
        switch result {
        case .stored(let stored):
            return .stored(stored.renamed(to: sessionId))
        case .changed(let current):
            return .changed(current?.renamed(to: sessionId))
        case .failed:
            return .failed
        }
    }

    public func remove(sessionId: String) async {
        let key = storageKey(sessionId)
        knownKeys.remove(key)
        await base.remove(sessionId: key)
    }

    public func clear() async {
        for key in knownKeys {
            await base.remove(sessionId: key)
        }
        knownKeys.removeAll()
    }

    public func count() async -> Int {
        knownKeys.count
    }

    private func storageKey(_ sessionId: String) -> String {
        scopedDigest(scope: scope.identity, item: sessionId)
    }
}

/// A session-index store whose physical host key includes the remote server.
public actor ScopedSessionIndexStore: SessionIndexStore {
    private let base: any SessionIndexStore
    private let scope: RemoteStorageScope
    private let provenLegacyHostId: String?
    private let provenRemoteLegacyHostIds: [String]
    private var knownKeys: Set<String> = []

    public init(
        base: any SessionIndexStore,
        scope: RemoteStorageScope,
        provenLegacyHostId: String? = nil,
        legacyBindings: [LegacyHostBinding] = [],
    ) {
        self.base = base
        self.scope = scope
        self.provenLegacyHostId = provenLegacyHostId
        self.provenRemoteLegacyHostIds = ScopedRemoteLegacyEvidence.provenLegacyHostIds(
            for: scope,
            bindings: legacyBindings,
        )
    }

    public func load(hostId: String) async -> SessionIndex? {
        let key = storageKey(hostId)
        knownKeys.insert(key)
        guard var index = await base.load(hostId: key) else {
            // The proven-local path is unchanged from the version that only
            // knew about the on-device kernel.
            if let provenLegacyHostId,
               provenLegacyHostId == hostId,
               var legacy = await base.load(hostId: provenLegacyHostId) {
                legacy.hostId = hostId
                await save(legacy)
                return legacy
            }
            return await migrateRemoteLegacyIndex(hostId: hostId)
        }
        index.hostId = hostId
        return index
    }

    /// Copy one old index once its host and origin are proven unique.
    ///
    /// The decoded `hostId` must match the key it was read from: a file whose
    /// own record names another machine is not evidence about this one. The
    /// source is never removed, and an already-scoped copy wins.
    private func migrateRemoteLegacyIndex(hostId: String) async -> SessionIndex? {
        for legacyHostId in provenRemoteLegacyHostIds {
            guard let legacy = await base.load(hostId: legacyHostId),
                  legacy.hostId == legacyHostId
            else { continue }
            let key = storageKey(hostId)
            if var existing = await base.load(hostId: key) {
                existing.hostId = hostId
                return existing
            }
            let migrated = scopedIndex(legacy, hostId: hostId)
            await save(migrated)
            return migrated
        }
        return nil
    }

    /// Keep only the rows and names that still make sense for this agent.
    private func scopedIndex(_ legacy: SessionIndex, hostId: String) -> SessionIndex {
        let sessions = WorkspaceCatalog.scoped(legacy.sessions, to: scope.agentId)
        let activeIds = Set(sessions.map(\.sessionId))
        let historicalSessions = WorkspaceCatalog.scoped(
            legacy.historicalSessions ?? [],
            to: scope.agentId,
        ).filter { !activeIds.contains($0.sessionId) }
        let sessionIds = activeIds.union(historicalSessions.map(\.sessionId))
        let workspaces = legacy.workspaces.map {
            WorkspaceCatalog.scoped($0, to: scope.agentId)
        }
        return SessionIndex(
            hostId: hostId,
            sessions: sessions,
            titles: legacy.titles.filter { sessionIds.contains($0.key) },
            workspaces: workspaces,
            updatedAt: legacy.updatedAt,
            historicalSessions: legacy.historicalSessions == nil
                ? nil
                : historicalSessions,
            // Only the issuing catalog scope can resume an opaque cursor.
            catalogCursor: nil,
        )
    }

    public func save(_ index: SessionIndex) async {
        _ = await saveChecked(index)
    }

    public func saveChecked(_ index: SessionIndex) async -> SessionIndexWriteResult {
        let key = storageKey(index.hostId)
        knownKeys.insert(key)
        var stored = index
        stored.hostId = key
        return await base.saveChecked(stored)
    }

    public func remove(hostId: String) async {
        let key = storageKey(hostId)
        knownKeys.remove(key)
        await base.remove(hostId: key)
    }

    public func clear() async {
        for key in knownKeys {
            await base.remove(hostId: key)
        }
        knownKeys.removeAll()
    }

    private func storageKey(_ hostId: String) -> String {
        scopedDigest(scope: scope.identity, item: hostId)
    }
}

// MARK: - Legacy remote migration

/// What one migration pass did, and what it refused to guess.
public struct LegacyRemoteStorageMigrationReport: Sendable, Equatable {
    /// Whether a scoped index was written by this pass.
    public let migratedIndex: Bool
    /// Public session ids whose conversation was copied into the target scope.
    public let migratedConversationIds: Set<String>
    /// Session ids claimed more than once across the legacy indexes.
    public let ambiguousSessionIds: Set<String>

    public init(
        migratedIndex: Bool = false,
        migratedConversationIds: Set<String> = [],
        ambiguousSessionIds: Set<String> = [],
    ) {
        self.migratedIndex = migratedIndex
        self.migratedConversationIds = migratedConversationIds
        self.ambiguousSessionIds = ambiguousSessionIds
    }
}

/// Copies proven unscoped legacy caches into one scoped destination.
///
/// The migrator is deliberately additive: it never removes or rewrites a legacy
/// entry, and an already-scoped destination always wins. A source is used only
/// when exactly one pairing, one host file, one origin and one agent prove it.
public actor LegacyRemoteStorageMigrator {
    private let baseConversations: any ConversationCache
    private let baseIndexes: any SessionIndexStore

    public init(
        baseConversations: any ConversationCache,
        baseIndexes: any SessionIndexStore,
    ) {
        self.baseConversations = baseConversations
        self.baseIndexes = baseIndexes
    }

    public func migrate(
        to scope: RemoteStorageScope,
        bindings: [LegacyHostBinding],
    ) async -> LegacyRemoteStorageMigrationReport {
        let empty = LegacyRemoteStorageMigrationReport()

        // The on-device kernel has its own proven path. Touching it here would
        // duplicate that path and could attribute its cache to a remote origin.
        guard scope.server.serverMode != .local else { return empty }
        guard let agentId = clean(scope.agentId) else { return empty }

        // Exactly one pairing may claim the scope's host id, and it must prove
        // the exact origin. The same id under relay A and relay B is two
        // pairings, hence no attribution at all.
        let matching = bindings.filter { $0.aliases.contains(scope.hostId) }
        guard matching.count == 1, let binding = matching.first,
              binding.server == scope.server
        else { return empty }

        // A canonical id claimed by another pairing -- as its canonical id or as
        // an alias -- is the same collision by another spelling: the old key
        // cannot be attributed to one computer.
        if let canonical = clean(binding.canonicalHostId) {
            let otherClaimants = bindings.filter { other in
                guard other != binding else { return false }
                return other.aliases.contains(canonical)
                    || clean(other.canonicalHostId) == canonical
            }
            guard otherClaimants.isEmpty else { return empty }
        }

        let candidateKeys = binding.aliases.sorted()
        guard !candidateKeys.isEmpty else { return empty }

        // Load every candidate, then build claims over every binding alias so a
        // duplicate session under an unattributable index still counts.
        var indexesByKey: [String: SessionIndex] = [:]
        let allKeys = Set(bindings.flatMap(\.aliases)).sorted()
        for key in allKeys {
            guard let index = await baseIndexes.load(hostId: key), index.hostId == key
            else { continue }
            indexesByKey[key] = index
        }

        var claims: [String: [(key: String, row: SessionRow, agent: String?)]] = [:]
        for (key, index) in indexesByKey {
            for row in index.sessions {
                let agent = provenAgent(for: row, indexKey: key, bindings: bindings)
                claims[row.sessionId, default: []].append((key, row, agent))
            }
        }
        let ambiguous = Set(claims.compactMap { id, occurrences in
            occurrences.count > 1 ? id : nil
        })

        // Exactly one decoded candidate index is required. Two historical host
        // files for one pairing are two possible sources, not one.
        let sources = candidateKeys.compactMap { key -> (key: String, index: SessionIndex)? in
            guard let index = indexesByKey[key] else { return nil }
            return (key, index)
        }
        guard sources.count == 1, let source = sources.first else {
            return LegacyRemoteStorageMigrationReport(
                ambiguousSessionIds: ambiguous,
            )
        }

        let targetRows = source.index.sessions.filter { row in
            provenAgent(for: row, indexKey: source.key, bindings: bindings) == agentId
        }
        let targetIds = Set(targetRows.map(\.sessionId))
        let targetWorkspaces = source.index.workspaces.map {
            WorkspaceCatalog.scoped($0, to: agentId)
        }
        let targetIndex = SessionIndex(
            hostId: scopedDigest(scope: scope.identity, item: scope.hostId),
            sessions: targetRows,
            titles: source.index.titles.filter { targetIds.contains($0.key) },
            workspaces: targetWorkspaces,
            updatedAt: source.index.updatedAt,
        )
        let targetIndexKey = scopedDigest(scope: scope.identity, item: scope.hostId)

        var migratedIndex = false
        if await baseIndexes.load(hostId: targetIndexKey) == nil {
            await baseIndexes.save(targetIndex)
            migratedIndex = true
        }

        var migratedConversations: Set<String> = []
        for row in targetRows {
            let sessionId = row.sessionId
            guard let occurrences = claims[sessionId],
                  occurrences.count == 1,
                  occurrences[0].agent == agentId,
                  let legacy = await baseConversations.load(sessionId: sessionId)
            else { continue }
            let targetKey = scopedDigest(scope: scope.identity, item: sessionId)
            // An already-scoped conversation wins, and is never overwritten.
            guard await baseConversations.load(sessionId: targetKey) == nil else {
                continue
            }
            await baseConversations.save(legacy.renamed(to: targetKey))
            migratedConversations.insert(sessionId)
        }

        return LegacyRemoteStorageMigrationReport(
            migratedIndex: migratedIndex,
            migratedConversationIds: migratedConversations,
            ambiguousSessionIds: ambiguous,
        )
    }

    /// The agent a row proves: its own prefix first, else the pairing that owns
    /// the exact host file it was read from. Never the current scope.
    private func provenAgent(
        for row: SessionRow,
        indexKey: String,
        bindings: [LegacyHostBinding],
    ) -> String? {
        if let named = row.namedEngine { return named }
        let agents = Set(
            bindings
                .filter { $0.aliases.contains(indexKey) }
                .compactMap { clean($0.engine) },
        )
        return agents.count == 1 ? agents.first : nil
    }

    private func clean(_ value: String?) -> String? {
        guard let value else { return nil }
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

private func scopedDigest(scope: String, item: String) -> String {
    let data = Data("\(scope.utf8.count):\(scope)\(item.utf8.count):\(item)".utf8)
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

private extension CachedConversation {
    func renamed(to sessionId: String) -> CachedConversation {
        CachedConversation(
            sessionId: sessionId,
            items: items,
            throughSeq: throughSeq,
            syncedAt: syncedAt,
            hasMore: hasMore,
            turns: turns,
            oldestSeq: oldestSeq,
            historyCursor: historyCursor,
            stats: stats,
            deliveredSeq: deliveredSeq,
            syncedUpdatedAt: syncedUpdatedAt,
            contentRevision: contentRevision,
            narratives: narratives,
            provenance: provenance,
            seqPrecisionFixed: seqPrecisionFixed,
        )
    }
}
