//
//  SessionDirectory.swift
//  MizarKit
//
//  Durable merge rules for the host's session and workspace directory.
//

import Foundation

private func nonblank(_ value: String?) -> String? {
    guard let value else { return nil }
    let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? nil : text
}

/// One `session.catalog` result.
public struct SessionCatalogResult: Decodable, Sendable, Equatable {
    public let cursor: String?
    public let complete: Bool
    public let reset: Bool
    public let items: [SessionRow]
    public let workspaceItems: [WorkspaceRow]
    public let retiredSessionIds: [String]
    public let removedWorkspaceIds: [String]

    public init(
        cursor: String?,
        complete: Bool,
        reset: Bool,
        items: [SessionRow],
        workspaceItems: [WorkspaceRow],
        retiredSessionIds: [String],
        removedWorkspaceIds: [String],
    ) {
        self.cursor = cursor
        self.complete = complete
        self.reset = reset
        self.items = items
        self.workspaceItems = workspaceItems
        self.retiredSessionIds = retiredSessionIds
        self.removedWorkspaceIds = removedWorkspaceIds
    }

    private enum CodingKeys: String, CodingKey {
        case cursor
        case complete
        case reset
        case items
        case workspaceItems
        case retiredSessionIds
        case removedWorkspaceIds
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedCursor = try container.decodeIfPresent(String.self, forKey: .cursor)
        cursor = nonblank(decodedCursor)
        complete = try container.decode(Bool.self, forKey: .complete)
        reset = try container.decode(Bool.self, forKey: .reset)
        items = try container.decode([SessionRow].self, forKey: .items)
        workspaceItems = try container.decode([WorkspaceRow].self, forKey: .workspaceItems)
        retiredSessionIds = try container.decode([String].self, forKey: .retiredSessionIds)
        removedWorkspaceIds = try container.decode(
            [String].self,
            forKey: .removedWorkspaceIds,
        )
        if complete, cursor == nil {
            throw DecodingError.dataCorruptedError(
                forKey: .cursor,
                in: container,
                debugDescription: "A complete session catalog needs a nonempty cursor.",
            )
        }
    }
}

/// Applies legacy rows, archives, and catalog changes to one durable index.
public enum SessionDirectory {
    public static func mergingLegacy(
        _ legacy: [SessionRow],
        into index: SessionIndex,
        agentId: String?,
        at: Date = Date(),
    ) -> SessionIndex {
        let scopedLegacy = WorkspaceCatalog.scoped(legacy, to: agentId)
        guard !scopedLegacy.isEmpty else { return index }

        var active = rowsByID(index.sessions)
        let historical = rowsByID(index.historicalSessions ?? [])
        var titles = index.titles

        for row in scopedLegacy {
            // A row the host already retired is not evidence that it became
            // active again. Only a complete catalog reset may reconfirm it.
            guard historical[row.sessionId] == nil else { continue }
            let merged: SessionRow
            if let current = active[row.sessionId] {
                merged = merge(current: current, incoming: row)
            } else {
                merged = row
            }
            active[row.sessionId] = merged
            recordTitle(from: merged, in: &titles)
        }

        return finalized(
            from: index,
            sessions: Array(active.values),
            historicalSessions: Array(historical.values),
            titles: titles,
            workspaces: index.workspaces,
            catalogCursor: index.catalogCursor,
            at: at,
        )
    }

    /// Apply one live `session.list` from a computer that has no `session.catalog`.
    ///
    /// The installed desktop answers archive by omitting the row. An empty
    /// answer, or one that no longer names most of the rows already stored,
    /// stays additive: those are the reads that used to wipe a directory.
    /// A list that still covers the stored rows is the current directory, so
    /// an omitted active row is retired and a listed historical row returns.
    public static func applyingLegacyList(
        _ legacy: [SessionRow],
        to index: SessionIndex,
        agentId: String?,
        at: Date = Date(),
    ) -> SessionIndex {
        let scoped = WorkspaceCatalog.scoped(legacy, to: agentId)
        guard !scoped.isEmpty else { return index }
        let activeIds = Set(
            index.sessions.map(\.sessionId).filter { isOwned($0, by: agentId) },
        )
        let incomingIds = Set(scoped.map(\.sessionId))
        guard listCoversStoredRows(activeIds: activeIds, incomingIds: incomingIds) else {
            return mergingLegacy(legacy, into: index, agentId: agentId, at: at)
        }

        var active = rowsByID(index.sessions)
        var historical = rowsByID(index.historicalSessions ?? [])
        var titles = index.titles
        var workspaces = index.workspaces

        for row in scoped {
            let previous = active[row.sessionId] ?? historical[row.sessionId]
            let merged = previous.map { merge(current: $0, incoming: row) } ?? row
            active[row.sessionId] = merged
            historical.removeValue(forKey: row.sessionId)
            recordTitle(from: merged, in: &titles)
        }
        for sessionId in activeIds where !incomingIds.contains(sessionId) {
            guard let retired = active.removeValue(forKey: sessionId) else { continue }
            historical[sessionId] = retired
            workspaces = removeMembership(sessionId, from: workspaces)
        }
        return finalized(
            from: index,
            sessions: Array(active.values),
            historicalSessions: Array(historical.values),
            titles: titles,
            workspaces: workspaces,
            catalogCursor: index.catalogCursor,
            at: at,
        )
    }

    /// Whether this legacy list still describes the rows the phone is showing.
    ///
    /// Coverage, not size alone: the list must name at least half of the stored
    /// active rows, and it must not omit more rows than it kept. An empty list
    /// and a short transitional list fail the test and cannot retire anyone.
    private static func listCoversStoredRows(
        activeIds: Set<String>,
        incomingIds: Set<String>,
    ) -> Bool {
        guard !incomingIds.isEmpty, !activeIds.isEmpty else { return false }
        let kept = activeIds.intersection(incomingIds).count
        let missing = activeIds.count - kept
        return kept * 2 >= activeIds.count && missing <= kept
    }

    public static func archiving(
        sessionId: String,
        in index: SessionIndex,
        at: Date = Date(),
    ) -> SessionIndex {
        var active = rowsByID(index.sessions)
        var historical = rowsByID(index.historicalSessions ?? [])
        guard let archived = active.removeValue(forKey: sessionId) else { return index }
        historical[sessionId] = archived
        let workspaces = removeMembership(sessionId, from: index.workspaces)
        return finalized(
            from: index,
            sessions: Array(active.values),
            historicalSessions: Array(historical.values),
            titles: index.titles,
            workspaces: workspaces,
            catalogCursor: index.catalogCursor,
            at: at,
        )
    }

    public static func applyingCatalog(
        _ result: SessionCatalogResult,
        to index: SessionIndex,
        agentId: String?,
        at: Date = Date(),
    ) -> SessionIndex {
        let items = WorkspaceCatalog.scoped(result.items, to: agentId)
        let workspaceItems = WorkspaceCatalog.scoped(result.workspaceItems, to: agentId)
        let retiredIds = result.retiredSessionIds.filter { isOwned($0, by: agentId) }
        let removedWorkspaceIds = result.removedWorkspaceIds.filter {
            isOwned($0, by: agentId)
        }
        let incomingIds = Set(items.map(\.sessionId))
        let resultCursor = nonblank(result.cursor)
        // A non-reset complete result is a delta from a retained request cursor.
        // Without that baseline it cannot prove any omission is a retirement or
        // that its cursor starts a resumable sequence.
        let hasDeltaBaseline = result.reset || nonblank(index.catalogCursor) != nil
        let isAuthoritative = result.complete && resultCursor != nil && hasDeltaBaseline

        if isAuthoritative,
           !result.reset,
           items.isEmpty,
           workspaceItems.isEmpty,
           retiredIds.isEmpty,
           removedWorkspaceIds.isEmpty {
            guard resultCursor != index.catalogCursor else { return index }
            var cursorOnly = index
            cursorOnly.catalogCursor = resultCursor
            cursorOnly.updatedAt = at
            return cursorOnly
        }
        if !isAuthoritative,
           items.isEmpty,
           workspaceItems.isEmpty {
            return index
        }

        var active = rowsByID(index.sessions)
        var historical = rowsByID(index.historicalSessions ?? [])
        var titles = index.titles
        var workspaces = index.workspaces
        var catalogCursor = index.catalogCursor

        guard isAuthoritative else {
            for row in items {
                guard active[row.sessionId] != nil || historical[row.sessionId] == nil else {
                    continue
                }
                let merged = active[row.sessionId].map {
                    merge(current: $0, incoming: row)
                } ?? row
                active[row.sessionId] = merged
                recordTitle(from: merged, in: &titles)
            }
            workspaces = upsertWorkspaces(
                workspaceItems,
                into: workspaces,
                removing: [],
            )
            return finalized(
                from: index,
                sessions: Array(active.values),
                historicalSessions: Array(historical.values),
                titles: titles,
                workspaces: workspaces,
                catalogCursor: catalogCursor,
                at: at,
            )
        }

        if result.reset {
            var replacement: [String: SessionRow] = [:]
            for row in items {
                let previous = active[row.sessionId]
                    ?? historical[row.sessionId]
                    ?? replacement[row.sessionId]
                replacement[row.sessionId] = previous.map {
                    merge(current: $0, incoming: row, contentRevision: .takeSupplied)
                } ?? row
            }

            for sessionId in replacement.keys {
                historical.removeValue(forKey: sessionId)
            }
            for row in active.values where replacement[row.sessionId] == nil {
                historical[row.sessionId] = row
            }
            active = replacement
            for row in replacement.values {
                recordTitle(from: row, in: &titles)
            }
            workspaces = replacingWorkspaces(workspaceItems, existing: workspaces)
        } else {
            for row in items {
                let previous = active[row.sessionId] ?? historical[row.sessionId]
                let merged = previous.map {
                    merge(current: $0, incoming: row, contentRevision: .takeSupplied)
                } ?? row
                active[row.sessionId] = merged
                historical.removeValue(forKey: row.sessionId)
                recordTitle(from: merged, in: &titles)
            }
            for sessionId in retiredIds where !incomingIds.contains(sessionId) {
                guard let row = active.removeValue(forKey: sessionId) else { continue }
                historical[sessionId] = row
            }
            workspaces = upsertWorkspaces(
                workspaceItems,
                into: workspaces,
                removing: Set(removedWorkspaceIds),
            )
        }

        if let cursor = resultCursor {
            catalogCursor = cursor
        }
        return finalized(
            from: index,
            sessions: Array(active.values),
            historicalSessions: Array(historical.values),
            titles: titles,
            workspaces: workspaces,
            catalogCursor: catalogCursor,
            at: at,
        )
    }

    private static func finalized(
        from index: SessionIndex,
        sessions: [SessionRow],
        historicalSessions: [SessionRow],
        titles: [String: String],
        workspaces: [WorkspaceRow]?,
        catalogCursor: String?,
        at: Date,
    ) -> SessionIndex {
        let orderedActive = sorted(sessions)
        let activeIds = Set(orderedActive.map(\.sessionId))
        let orderedHistorical = sorted(
            historicalSessions.filter { !activeIds.contains($0.sessionId) },
        )
        let historicalValue: [SessionRow]?
        if orderedHistorical.isEmpty {
            historicalValue = index.historicalSessions == nil ? nil : []
        } else {
            historicalValue = orderedHistorical
        }
        let candidate = SessionIndex(
            hostId: index.hostId,
            sessions: orderedActive,
            titles: titles,
            workspaces: workspaces,
            updatedAt: index.updatedAt,
            historicalSessions: historicalValue,
            catalogCursor: catalogCursor,
        )
        guard candidate != index else { return index }
        var updated = candidate
        updated.updatedAt = at
        return updated
    }

    /// How a row merge decides the carried `contentRevision`.
    private enum ContentRevisionPolicy {
        /// Legacy and partial catalogs: a blank or missing token is "unknown",
        /// so the token observed on the current row survives.
        case carryObserved
        /// A complete authoritative catalog speaks for every row it supplies,
        /// so its token (even nil) replaces the carried one.
        case takeSupplied
    }

    private static func merge(
        current: SessionRow,
        incoming: SessionRow,
        contentRevision: ContentRevisionPolicy = .carryObserved,
    ) -> SessionRow {
        let revision = nonblank(incoming.contentRevision)
        let carriedRevision: String?
        switch contentRevision {
        case .carryObserved:
            carriedRevision = revision ?? current.contentRevision
        case .takeSupplied:
            carriedRevision = revision
        }
        return SessionRow(
            sessionId: incoming.sessionId,
            updatedAt: incoming.updatedAt,
            running: incoming.running,
            blank: incoming.blank,
            agentAvailable: incoming.agentAvailable,
            cwd: named(incoming.cwd, current.cwd),
            parentSessionId: named(incoming.parentSessionId, current.parentSessionId),
            origin: named(incoming.origin, current.origin),
            source: named(incoming.source, current.source),
            title: named(incoming.title, current.title),
            model: named(incoming.model, current.model),
            context: incoming.context ?? current.context,
            turnStartedAt: incoming.turnStartedAt ?? current.turnStartedAt,
            contentRevision: carriedRevision,
            provenance: incoming.provenance ?? current.provenance,
        )
    }

    private static func merge(current: WorkspaceRow, incoming: WorkspaceRow) -> WorkspaceRow {
        WorkspaceRow(
            workspaceId: incoming.workspaceId,
            path: incoming.path,
            title: incoming.title,
            sessionIds: incoming.sessionIds ?? current.sessionIds,
            engine: incoming.engine ?? current.engine,
        )
    }

    private static func named(_ incoming: String?, _ current: String?) -> String? {
        nonblank(incoming) ?? current
    }

    private static func sorted(_ rows: [SessionRow]) -> [SessionRow] {
        rows.sorted {
            if $0.updatedAt != $1.updatedAt {
                return $0.updatedAt > $1.updatedAt
            }
            return $0.sessionId < $1.sessionId
        }
    }

    private static func rowsByID(_ rows: [SessionRow]) -> [String: SessionRow] {
        var byID: [String: SessionRow] = [:]
        for row in rows {
            if let current = byID[row.sessionId] {
                byID[row.sessionId] = merge(current: current, incoming: row)
            } else {
                byID[row.sessionId] = row
            }
        }
        return byID
    }

    private static func recordTitle(
        from row: SessionRow,
        in titles: inout [String: String],
    ) {
        guard let title = row.title,
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return }
        titles[row.sessionId] = title
    }

    private static func removeMembership(
        _ sessionId: String,
        from workspaces: [WorkspaceRow]?,
    ) -> [WorkspaceRow]? {
        workspaces?.map { workspace in
            guard let sessionIds = workspace.sessionIds,
                  sessionIds.contains(sessionId)
            else { return workspace }
            return WorkspaceRow(
                workspaceId: workspace.workspaceId,
                path: workspace.path,
                title: workspace.title,
                sessionIds: sessionIds.filter { $0 != sessionId },
                engine: workspace.engine,
            )
        }
    }

    private static func replacingWorkspaces(
        _ incoming: [WorkspaceRow],
        existing: [WorkspaceRow]?,
    ) -> [WorkspaceRow]? {
        let current = rowsByID(existing ?? [])
        var seen: Set<String> = []
        var replacement: [WorkspaceRow] = []
        var indexes: [String: Int] = [:]
        for row in incoming {
            let merged = current[row.workspaceId].map {
                merge(current: $0, incoming: row)
            } ?? row
            if seen.insert(row.workspaceId).inserted {
                indexes[row.workspaceId] = replacement.count
                replacement.append(merged)
            } else if let index = indexes[row.workspaceId] {
                replacement[index] = merge(current: replacement[index], incoming: merged)
            }
        }
        return replacement
    }

    private static func upsertWorkspaces(
        _ incoming: [WorkspaceRow],
        into existing: [WorkspaceRow]?,
        removing removedIds: Set<String>,
    ) -> [WorkspaceRow]? {
        guard existing != nil || !incoming.isEmpty else { return existing }
        var rows = (existing ?? []).filter { !removedIds.contains($0.workspaceId) }
        var indexes: [String: Int] = [:]
        for (index, row) in rows.enumerated() {
            indexes[row.workspaceId] = index
        }
        for row in incoming {
            if let index = indexes[row.workspaceId] {
                rows[index] = merge(current: rows[index], incoming: row)
            } else {
                indexes[row.workspaceId] = rows.count
                rows.append(row)
            }
        }
        return rows
    }

    private static func rowsByID(_ workspaces: [WorkspaceRow]) -> [String: WorkspaceRow] {
        var byID: [String: WorkspaceRow] = [:]
        for workspace in workspaces {
            byID[workspace.workspaceId] = workspace
        }
        return byID
    }

    private static func isOwned(_ id: String, by agentId: String?) -> Bool {
        guard let agentId,
              !agentId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let prefix = id.split(separator: ":", maxSplits: 1).first,
              prefix.count < id.count,
              WorkspaceCatalog.knownAgents.contains(String(prefix))
        else { return true }
        return String(prefix) == agentId
    }
}
