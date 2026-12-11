//
//  StashSessionOverlayStore.swift
//  MizarKit
//
//  Sessions the phone learned from the offline stash but the host has not listed
//  yet. Kept beside the replay cache, not in SessionIndex.
//

import CryptoKit
import Foundation

/// One inferred list row, keyed by `(hostId, scopeKey, sessionId)` in storage.
public struct StashSessionOverlayEntry: Codable, Sendable, Equatable {
    public let sessionId: String
    /// Last activity, epoch milliseconds (same unit as ``SessionRow/updatedAt``).
    public let updatedAt: Double
    /// Title derived from the replayed answer's first non-empty line.
    public let title: String
    /// When this phone wrote the record.
    ///
    /// Kept for ordering and diagnosis only. Overlay metadata is durable and
    /// this timestamp never expires an entry: only the host naming a session
    /// within the same exact scope does.
    public let storedAt: Date

    public init(sessionId: String, updatedAt: Double, title: String, storedAt: Date = Date()) {
        self.sessionId = sessionId
        self.updatedAt = updatedAt
        self.title = title
        self.storedAt = storedAt
    }
}

/// Rows the session list may draw when the host index does not name them yet.
public enum StashSessionOverlay {
    /// Truncate inferred titles to this length (desktop session ids allow 80).
    public static let titleCharacterLimit = 80

    /// First non-empty line of the answer body, truncated for the sidebar.
    public static func title(fromAnswerBody body: String) -> String {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let firstLine = trimmed
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })
            ?? trimmed
        guard firstLine.count > titleCharacterLimit else { return firstLine }
        return String(firstLine.prefix(titleCharacterLimit))
    }

    /// Build a list row from one overlay entry.
    public static func sessionRow(for entry: StashSessionOverlayEntry) -> SessionRow {
        SessionRow(
            sessionId: entry.sessionId,
            updatedAt: entry.updatedAt,
            running: false,
            blank: false,
            agentAvailable: true,
            cwd: nil,
            title: entry.title,
        )
    }

    /// Host rows plus overlay rows the host does not already show, newest first.
    public static func mergedList(host: [SessionRow], overlay: [SessionRow]) -> [SessionRow] {
        let hostIds = Set(host.map(\.sessionId))
        let extra = overlay.filter { !hostIds.contains($0.sessionId) }
        return (host + extra).sorted { $0.updatedAt > $1.updatedAt }
    }

    /// Overlay candidates from one decrypted bundle.
    ///
    /// Only ended turns with answer text count, and only for sessions the host
    /// list does not already name.
    public static func entries(
        from bundle: StashBundle,
        excludingHostSessionIds hostSessionIds: Set<String>,
        storedAt: Date = Date(),
    ) -> [StashSessionOverlayEntry] {
        var latest: [String: (updatedAt: Double, title: String)] = [:]
        for turn in bundle.turns {
            guard turn.endedAt > 0, !turn.sessionId.isEmpty else { continue }
            guard !hostSessionIds.contains(turn.sessionId) else { continue }
            guard let body = turn.bodyText else { continue }
            let title = title(fromAnswerBody: body)
            let updatedAt = Double(turn.endedAt)
            if let existing = latest[turn.sessionId], existing.updatedAt >= updatedAt { continue }
            latest[turn.sessionId] = (updatedAt, title)
        }
        return latest.map { sessionId, value in
            StashSessionOverlayEntry(
                sessionId: sessionId,
                updatedAt: value.updatedAt,
                title: value.title,
                storedAt: storedAt,
            )
        }
    }
}

/// On-disk overlay beside ``StashReplayStore``.
///
/// One file per `(hostId, scopeKey)`. The scope key carries the stable server,
/// account, host and agent identity, so the same host id under another identity
/// can never read, prune or publish this file. Entries do not expire: only the
/// host listing a session inside the same exact scope removes one.
public actor StashSessionOverlayStore {
    private let directory: URL

    public init(directory: URL? = nil) {
        if let directory {
            self.directory = directory
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            self.directory = base.appendingPathComponent("MizarStash", isDirectory: true)
                .appendingPathComponent("overlay", isDirectory: true)
        }
    }

    /// The file for one exact overlay scope.
    ///
    /// Both path components are SHA-256 digests. Escaping alone is not
    /// injective: different same-length scope keys can collapse onto one
    /// filename when punctuation becomes `_`.
    private func url(hostId: String, scopeKey: String) -> URL {
        directory
            .appendingPathComponent(Self.digest(hostId), isDirectory: true)
            .appendingPathComponent("\(Self.digest(scopeKey)).json")
    }

    /// The pre-scope filename. It remains readable as candidate-id evidence,
    /// but its title and timestamps are not attributed to any scope.
    private func legacyURL(hostId: String) -> URL {
        let safe = hostId.replacingOccurrences(
            of: "[^A-Za-z0-9._-]",
            with: "_",
            options: .regularExpression,
        )
        return directory.appendingPathComponent("\(safe.isEmpty ? "unnamed" : safe).json")
    }

    private static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    public func load(hostId: String, scopeKey: String) async -> [StashSessionOverlayEntry] {
        read(hostId: hostId, scopeKey: scopeKey)
    }

    /// Read only candidate ids from the old host-only file.
    ///
    /// The caller must prove each body in its current scope before migrating an
    /// ID. The shared file is never rewritten or deleted here.
    public func loadLegacy(hostId: String) async -> [StashSessionOverlayEntry] {
        guard let data = try? Data(contentsOf: legacyURL(hostId: hostId)) else {
            return []
        }
        return (try? JSONDecoder().decode([StashSessionOverlayEntry].self, from: data)) ?? []
    }

    /// Drop sessions the host now lists inside this exact scope.
    ///
    /// Age is never a reason to delete: a row whose session the host has not
    /// listed yet stays until it does, however long that takes.
    public func prune(
        hostId: String,
        scopeKey: String,
        knownSessionIds: Set<String>,
    ) async -> [StashSessionOverlayEntry] {
        let stored = read(hostId: hostId, scopeKey: scopeKey)
        let entries = stored.filter { !knownSessionIds.contains($0.sessionId) }
        if entries.count != stored.count {
            write(entries, hostId: hostId, scopeKey: scopeKey)
        }
        return entries
    }

    public func upsert(
        hostId: String,
        scopeKey: String,
        newEntries: [StashSessionOverlayEntry],
    ) async -> [StashSessionOverlayEntry] {
        var entries = read(hostId: hostId, scopeKey: scopeKey)
        guard !newEntries.isEmpty else { return entries }
        for entry in newEntries {
            entries.removeAll { $0.sessionId == entry.sessionId }
            entries.append(entry)
        }
        write(entries, hostId: hostId, scopeKey: scopeKey)
        return entries
    }

    public func remove(hostId: String, scopeKey: String) async {
        try? FileManager.default.removeItem(at: url(hostId: hostId, scopeKey: scopeKey))
    }

    private func read(hostId: String, scopeKey: String) -> [StashSessionOverlayEntry] {
        guard let data = try? Data(contentsOf: url(hostId: hostId, scopeKey: scopeKey)) else {
            return []
        }
        return (try? JSONDecoder().decode([StashSessionOverlayEntry].self, from: data)) ?? []
    }

    private func write(
        _ entries: [StashSessionOverlayEntry],
        hostId: String,
        scopeKey: String,
    ) {
        do {
            let file = url(hostId: hostId, scopeKey: scopeKey)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true,
            )
            let data = try JSONEncoder().encode(entries)
            try data.write(to: file, options: .atomic)
        } catch {
            // Overlay rows are optional chrome; a failed write is not fatal.
        }
    }
}
