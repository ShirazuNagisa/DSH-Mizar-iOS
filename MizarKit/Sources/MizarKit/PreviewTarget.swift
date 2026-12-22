//
//  PreviewTarget.swift
//  MizarKit
//
//  What each session's preview page is showing.
//
//  The preview page belongs to the drawer, and the drawer outlives the session
//  whose conversation is in front of it: switching conversations, closing the
//  drawer, even relaunching the app all pass through the same page. The rule the
//  operator asked for is the simple one — come back to the page and it shows the
//  last file you opened *in this conversation* — so the answer has to be kept per
//  session rather than in the view's own state.
//
//  It is written to disk for the same reason the conversation cache is: a phone
//  that was killed in the background should not come back to an empty preview
//  page for a file it still has on disk.
//

import Foundation

/// One session's preview: which file, from which computer.
public struct PreviewTarget: Codable, Sendable, Equatable, Identifiable {
    /// The conversation it belongs to.
    public let sessionId: String
    /// The computer it was read from: the same path on another machine is
    /// another file, and the cache is keyed the same way.
    public let hostId: String
    /// The file itself.
    public let file: DeliveredFile

    public var path: String { file.path }
    public var name: String { file.name }
    public var detail: String? { file.detail }
    public var kind: PreviewKind { file.kind }

    public var id: String { "\(hostId)|\(sessionId)|\(path)" }

    public init(sessionId: String, hostId: String, file: DeliveredFile) {
        self.sessionId = sessionId
        self.hostId = hostId
        self.file = file
    }

    /// The cache key this target reads through.
    public var cacheKey: PreviewCacheKey {
        PreviewCacheKey(hostId: hostId, sessionId: sessionId, path: path)
    }
}

/// One file the operator opened in a session, newest view first in the store.
public struct PreviewHistoryItem: Codable, Sendable, Equatable, Identifiable {
    public let target: PreviewTarget
    public let viewedAt: Date

    public var id: String { target.id }

    public init(target: PreviewTarget, viewedAt: Date) {
        self.target = target
        self.viewedAt = viewedAt
    }
}

/// The preview history per session, kept across launches.
///
/// Each conversation keeps an ordered list, newest `viewedAt` first, capped at
/// 50. A file opened again moves to the front; it does not become a second row.
/// Clearing a session removes that list only. The bytes in ``FilePreviewCache``
/// stay where the settings screen manages them.
public actor PreviewHistoryStore {
    /// How many opens one session remembers.
    public static let limit = 50

    private let file: URL
    private var entries: [String: [PreviewHistoryItem]]?

    /// - Parameter directory: where to keep the index. Defaults to Application
    ///   Support, beside the cache it describes.
    public init(directory: URL? = nil) {
        file = (directory ?? PreviewStore.directory).appendingPathComponent("index.json")
    }

    /// What a session was last showing.
    ///
    /// - Parameter sessionId: the conversation.
    /// - Returns: the newest target, or `nil` when nothing has been opened there.
    public func last(for sessionId: String) -> PreviewTarget? {
        list(for: sessionId).first?.target
    }

    /// The session's opens, newest first.
    ///
    /// - Parameter sessionId: the conversation.
    /// - Returns: the remembered opens. Empty when the session has none.
    public func list(for sessionId: String) -> [PreviewHistoryItem] {
        load()[sessionId] ?? []
    }

    /// Record that a file was opened.
    ///
    /// An existing row with the same target id, or the same normalized path in
    /// this session, is removed before the new row is placed first. The list
    /// is then trimmed to ``limit``.
    ///
    /// - Parameters:
    ///   - target: the file that was opened.
    ///   - date: when it was opened. Defaults to now.
    public func remember(_ target: PreviewTarget, at date: Date = .now) {
        var all = load()
        var items = all[target.sessionId] ?? []
        let path = SessionFilesAggregator.normalizePath(target.path)
        items.removeAll { item in
            item.id == target.id
                || SessionFilesAggregator.normalizePath(item.target.path) == path
        }
        items.insert(PreviewHistoryItem(target: target, viewedAt: date), at: 0)
        if items.count > Self.limit {
            items.removeLast(items.count - Self.limit)
        }
        all[target.sessionId] = items
        entries = all
        write(all)
    }

    /// Drop one remembered open. The cached bytes are left alone.
    ///
    /// - Parameters:
    ///   - id: ``PreviewHistoryItem/id``, which is the target's id.
    ///   - sessionId: the conversation the row belongs to.
    public func remove(id: String, in sessionId: String) {
        var all = load()
        guard var items = all[sessionId] else { return }
        let before = items.count
        items.removeAll { $0.id == id }
        guard items.count != before else { return }
        if items.isEmpty {
            all.removeValue(forKey: sessionId)
        } else {
            all[sessionId] = items
        }
        entries = all
        write(all)
    }

    /// Forget one session's preview history.
    ///
    /// The same operation as ``forget(sessionId:)``. It rewrites the index and
    /// does not delete anything in ``FilePreviewCache``.
    ///
    /// - Parameter sessionId: the conversation.
    public func clear(sessionId: String) {
        forget(sessionId: sessionId)
    }

    /// Forget one session's preview, for a conversation that no longer exists.
    ///
    /// - Parameter sessionId: the conversation.
    public func forget(sessionId: String) {
        var all = load()
        guard all.removeValue(forKey: sessionId) != nil else { return }
        entries = all
        write(all)
    }

    /// Forget every session's preview history.
    ///
    /// Called when the file cache is cleared: the index names files that no
    /// longer exist, and a page that remembered one would show a broken preview
    /// instead of its empty state.
    public func forgetAll() {
        entries = [:]
        try? FileManager.default.removeItem(at: file)
    }

    private func load() -> [String: [PreviewHistoryItem]] {
        if let entries { return entries }
        guard let data = try? Data(contentsOf: file) else {
            entries = [:]
            return [:]
        }
        let decoder = JSONDecoder()
        if let decoded = try? decoder.decode([String: [PreviewHistoryItem]].self, from: data) {
            entries = decoded
            return decoded
        }
        // A build that stored one target per session wrote `[String: PreviewTarget]`.
        // Each of those becomes a single history row so the last file still opens.
        if let legacy = try? decoder.decode([String: PreviewTarget].self, from: data) {
            var migrated: [String: [PreviewHistoryItem]] = [:]
            for (sessionId, target) in legacy {
                migrated[sessionId] = [PreviewHistoryItem(target: target, viewedAt: .distantPast)]
            }
            entries = migrated
            write(migrated)
            return migrated
        }
        entries = [:]
        return [:]
    }

    private func write(_ all: [String: [PreviewHistoryItem]]) {
        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true,
            )
            let data = try JSONEncoder().encode(all)
            try data.write(to: file, options: .atomic)
        } catch {
            // An index that cannot be written is an index that does not exist,
            // not a failure the operator should see: the preview still works,
            // it just will not be remembered across launches.
        }
    }
}
