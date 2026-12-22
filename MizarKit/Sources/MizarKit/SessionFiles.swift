//
//  SessionFiles.swift
//  MizarKit
//
//  One session's own files: what it delivered, what it wrote or edited, and
//  what the operator has already opened. The page that draws them is a view;
//  the decisions that would be wrong — which path is the same file, which row
//  wins, which history item is still on disk — live here as values.
//

import Foundation

/// One file this session produced or changed.
public struct SessionOutputFile: Identifiable, Equatable, Sendable {
    /// Normalized path, or a fallback key when a legacy host named only a basename.
    public let id: String
    /// The best known path for display.
    public let path: String
    /// A path `file.stat` / `file.read` can ask for.
    ///
    /// `nil` only for a basename-only modified action that matched neither a
    /// delivered file nor a single git path.
    public let previewPath: String?
    public let fileName: String
    public let directory: String?
    public let kind: PreviewKind
    public let delivered: DeliveredFile?
    public let isModified: Bool
    public let isCreated: Bool
    public let addedLines: Int
    public let deletedLines: Int
    public let latestTurn: Int?

    public var isDelivered: Bool { delivered != nil }
    public var detail: String? { delivered?.detail }

    public init(
        id: String,
        path: String,
        previewPath: String?,
        fileName: String,
        directory: String?,
        kind: PreviewKind,
        delivered: DeliveredFile?,
        isModified: Bool,
        isCreated: Bool,
        addedLines: Int,
        deletedLines: Int,
        latestTurn: Int?,
    ) {
        self.id = id
        self.path = path
        self.previewPath = previewPath
        self.fileName = fileName
        self.directory = directory
        self.kind = kind
        self.delivered = delivered
        self.isModified = isModified
        self.isCreated = isCreated
        self.addedLines = addedLines
        self.deletedLines = deletedLines
        self.latestTurn = latestTurn
    }
}

/// One remembered preview, plus whether its bytes are still on this phone.
public struct SessionPreviewRecord: Identifiable, Equatable, Sendable {
    public let item: PreviewHistoryItem
    public let isCachedOffline: Bool

    public var id: String { item.id }

    public init(item: PreviewHistoryItem, isCachedOffline: Bool) {
        self.item = item
        self.isCachedOffline = isCachedOffline
    }
}

/// The files page's model: outputs first, then the preview history.
public struct SessionFilesSnapshot: Equatable, Sendable {
    public let outputs: [SessionOutputFile]
    public let previewHistory: [SessionPreviewRecord]

    public init(outputs: [SessionOutputFile], previewHistory: [SessionPreviewRecord]) {
        self.outputs = outputs
        self.previewHistory = previewHistory
    }

    public static let empty = SessionFilesSnapshot(outputs: [], previewHistory: [])

    public var deliveredOutputs: [SessionOutputFile] { outputs.filter(\.isDelivered) }
    public var modifiedOutputs: [SessionOutputFile] {
        outputs.filter { $0.isModified || $0.isCreated }
    }

    public var deliveredCount: Int { deliveredOutputs.count }
    public var modifiedCount: Int { modifiedOutputs.count }
    public var previewCount: Int { previewHistory.count }
}

/// Pure folding of a session's turns, narrative, and preview history.
public enum SessionFilesAggregator {
    /// A path the phone can compare across a delivered card, a narrative action,
    /// and a git entry.
    ///
    /// Spaces go, a leading `./` goes, and a non-empty workspace root is stripped
    /// so `/repo/a/b.swift` and `a/b.swift` are the same file.
    public static func normalizePath(_ raw: String, workspaceRoot: String? = nil) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasPrefix("./") {
            value.removeFirst(2)
        }
        if let root = normalizedRoot(workspaceRoot) {
            if value == root {
                return ""
            }
            let prefix = root + "/"
            if value.hasPrefix(prefix) {
                value = String(value.dropFirst(prefix.count))
            }
        }
        while value.hasPrefix("./") {
            value.removeFirst(2)
        }
        return value
    }

    /// The git entry a preview path names, when it names one.
    ///
    /// Exact after normalization wins. An absolute preview path may also match
    /// the suffix `/<entry.path>` when the workspace root was not available to
    /// strip. Several suffix hits resolve to the longest unique path.
    public static func matchGitPath(
        _ previewPath: String,
        in entries: [WorkspaceGitFileEntry],
        workspaceRoot: String? = nil,
    ) -> WorkspaceGitFileEntry? {
        let normalized = normalizePath(previewPath, workspaceRoot: workspaceRoot)
        if !normalized.isEmpty,
           let exact = entries.first(where: {
               normalizePath($0.path, workspaceRoot: workspaceRoot) == normalized
           }) {
            return exact
        }
        let raw = previewPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard raw.hasPrefix("/") else { return nil }
        let matches = entries.filter { entry in
            let entryPath = entry.path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !entryPath.isEmpty else { return false }
            return raw.hasSuffix("/" + entryPath)
        }
        guard let longest = matches.max(by: { $0.path.count < $1.path.count }) else { return nil }
        let tied = matches.filter { $0.path.count == longest.path.count }
        return tied.count == 1 ? longest : nil
    }

    /// Fold one session into the files page's snapshot.
    ///
    /// Delivered files and write/edit actions that share a normalized path
    /// become one row. Delivered rows come first, most recent delivery first;
    /// modified-only rows follow, most recent action first. Preview history is
    /// copied in the order it was given and tagged with the cache set.
    public static func aggregate(
        turns: [ConversationTurn],
        narrative: NarrativeState?,
        previewHistory: [PreviewHistoryItem],
        cachedIds: Set<String>,
        workspaceRoot: String? = nil,
        gitPaths: [String] = [],
    ) -> SessionFilesSnapshot {
        var buckets: [String: Bucket] = [:]
        var appearance = 0

        for turn in turns {
            let turnNumber = turn.turn ?? turn.lastTurn
            for file in turn.files {
                appearance += 1
                let normalized = normalizePath(file.path, workspaceRoot: workspaceRoot)
                let key = normalized.isEmpty ? fallbackKey(file.name) : normalized
                var bucket = buckets[key] ?? Bucket(key: key)
                let display = displayPath(normalized: normalized, raw: file.path)
                bucket.path = display
                bucket.previewPath = display
                bucket.delivered = newerDetail(bucket.delivered, file, appearance: appearance, previous: bucket.deliveryAppearance)
                bucket.deliveryTurn = later(bucket.deliveryTurn, turnNumber)
                bucket.deliveryAppearance = appearance
                bucket.latestTurn = later(bucket.latestTurn, turnNumber)
                buckets[key] = bucket
            }
        }

        if let narrative {
            for segment in narrative.orderedSegments {
                record(
                    actions: segment.items,
                    turn: segment.turn,
                    workspaceRoot: workspaceRoot,
                    gitPaths: gitPaths,
                    buckets: &buckets,
                    appearance: &appearance,
                )
            }
        }

        let outputs = ordered(Array(buckets.values))
        let history = previewHistory.map { item in
            SessionPreviewRecord(item: item, isCachedOffline: cachedIds.contains(item.id))
        }
        return SessionFilesSnapshot(outputs: outputs, previewHistory: history)
    }

    // MARK: - Folding

    private struct Bucket {
        var key: String
        var path: String = ""
        var previewPath: String?
        var delivered: DeliveredFile?
        var isModified = false
        var isCreated = false
        var addedLines = 0
        var deletedLines = 0
        var latestTurn: Int?
        var deliveryTurn: Int?
        var deliveryAppearance = 0
        var touchTurn: Int?
        var touchAppearance = 0
    }

    private static func record(
        actions: [NarrativeAction],
        turn: Int?,
        workspaceRoot: String?,
        gitPaths: [String],
        buckets: inout [String: Bucket],
        appearance: inout Int,
    ) {
        for action in actions {
            if action.kind == .write || action.kind == .edit {
                appearance += 1
                apply(
                    action,
                    turn: turn,
                    appearance: appearance,
                    workspaceRoot: workspaceRoot,
                    gitPaths: gitPaths,
                    buckets: &buckets,
                )
            }
            if !action.children.isEmpty {
                record(
                    actions: action.children,
                    turn: turn,
                    workspaceRoot: workspaceRoot,
                    gitPaths: gitPaths,
                    buckets: &buckets,
                    appearance: &appearance,
                )
            }
        }
    }

    private static func apply(
        _ action: NarrativeAction,
        turn: Int?,
        appearance: Int,
        workspaceRoot: String?,
        gitPaths: [String],
        buckets: inout [String: Bucket],
    ) {
        let resolved = resolve(
            action,
            workspaceRoot: workspaceRoot,
            sessionPaths: buckets.values.map(\.path),
            gitPaths: gitPaths,
        )
        var bucket = buckets[resolved.key] ?? Bucket(key: resolved.key)
        if bucket.path.isEmpty {
            bucket.path = resolved.display
        }
        if bucket.previewPath == nil {
            bucket.previewPath = resolved.previewPath
        }
        if action.kind == .write {
            bucket.isCreated = true
        }
        if action.kind == .edit {
            bucket.isModified = true
        }
        bucket.addedLines += action.addedLines ?? 0
        bucket.deletedLines += action.deletedLines ?? 0
        bucket.latestTurn = later(bucket.latestTurn, turn)
        bucket.touchTurn = later(bucket.touchTurn, turn)
        bucket.touchAppearance = appearance
        if bucket.delivered == nil, let preview = resolved.previewPath {
            bucket.path = displayPath(
                normalized: normalizePath(preview, workspaceRoot: workspaceRoot),
                raw: preview,
            )
        }
        buckets[resolved.key] = bucket
    }

    private struct ResolvedPath {
        var key: String
        var display: String
        var previewPath: String?
    }

    private static func resolve(
        _ action: NarrativeAction,
        workspaceRoot: String?,
        sessionPaths: [String],
        gitPaths: [String],
    ) -> ResolvedPath {
        if let filePath = action.filePath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !filePath.isEmpty {
            return pathResult(filePath, workspaceRoot: workspaceRoot)
        }
        if let target = action.target?.trimmingCharacters(in: .whitespacesAndNewlines),
           !target.isEmpty,
           target.contains("/") {
            return pathResult(target, workspaceRoot: workspaceRoot)
        }
        let basename = action.target?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !basename.isEmpty,
           let match = uniquePath(matching: basename, in: sessionPaths, workspaceRoot: workspaceRoot)
            ?? uniquePath(matching: basename, in: gitPaths, workspaceRoot: workspaceRoot) {
            return pathResult(match, workspaceRoot: workspaceRoot)
        }
        let name = basename.isEmpty ? "file" : basename
        return ResolvedPath(key: fallbackKey(name), display: name, previewPath: nil)
    }

    private static func pathResult(_ raw: String, workspaceRoot: String?) -> ResolvedPath {
        let normalized = normalizePath(raw, workspaceRoot: workspaceRoot)
        let display = displayPath(normalized: normalized, raw: raw)
        let key = normalized.isEmpty ? fallbackKey((raw as NSString).lastPathComponent) : normalized
        return ResolvedPath(key: key, display: display, previewPath: display)
    }

    private static func uniquePath(
        matching basename: String,
        in candidates: [String],
        workspaceRoot: String?,
    ) -> String? {
        var matches: [String: String] = [:]
        for candidate in candidates {
            let normalized = normalizePath(candidate, workspaceRoot: workspaceRoot)
            guard !normalized.isEmpty else { continue }
            guard (normalized as NSString).lastPathComponent == basename else { continue }
            if matches[normalized] == nil {
                matches[normalized] = candidate
            }
        }
        guard matches.count == 1, let path = matches.values.first else { return nil }
        return path
    }

    private static func ordered(_ buckets: [Bucket]) -> [SessionOutputFile] {
        let delivered = buckets
            .filter { $0.delivered != nil }
            .sorted { lhs, rhs in
                compareRecency(
                    turn: lhs.deliveryTurn,
                    appearance: lhs.deliveryAppearance,
                    otherTurn: rhs.deliveryTurn,
                    otherAppearance: rhs.deliveryAppearance,
                )
            }
        let modified = buckets
            .filter { $0.delivered == nil && ($0.isModified || $0.isCreated) }
            .sorted { lhs, rhs in
                compareRecency(
                    turn: lhs.touchTurn,
                    appearance: lhs.touchAppearance,
                    otherTurn: rhs.touchTurn,
                    otherAppearance: rhs.touchAppearance,
                )
            }
        return (delivered + modified).map(output(from:))
    }

    /// Newest turn first. The same turn keeps the later appearance first.
    private static func compareRecency(
        turn: Int?,
        appearance: Int,
        otherTurn: Int?,
        otherAppearance: Int,
    ) -> Bool {
        let left = turn ?? .min
        let right = otherTurn ?? .min
        if left != right { return left > right }
        return appearance > otherAppearance
    }

    private static func output(from bucket: Bucket) -> SessionOutputFile {
        let path = bucket.path.isEmpty ? bucket.key : bucket.path
        let parts = split(path)
        return SessionOutputFile(
            id: bucket.key,
            path: path,
            previewPath: bucket.previewPath,
            fileName: parts.fileName,
            directory: parts.directory,
            kind: PreviewKind(fileName: parts.fileName),
            delivered: bucket.delivered,
            isModified: bucket.isModified,
            isCreated: bucket.isCreated,
            addedLines: bucket.addedLines,
            deletedLines: bucket.deletedLines,
            latestTurn: bucket.latestTurn,
        )
    }

    private static func split(_ path: String) -> (fileName: String, directory: String?) {
        let value = path.hasSuffix("/") ? String(path.dropLast()) : path
        let fileName = (value as NSString).lastPathComponent
        let directory = (value as NSString).deletingLastPathComponent
        let shownDirectory = directory.isEmpty || directory == "." ? nil : directory
        return (fileName.isEmpty ? path : fileName, shownDirectory)
    }

    private static func displayPath(normalized: String, raw: String) -> String {
        if !normalized.isEmpty { return normalized }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? raw : trimmed
    }

    private static func newerDetail(
        _ existing: DeliveredFile?,
        _ incoming: DeliveredFile,
        appearance: Int,
        previous: Int,
    ) -> DeliveredFile {
        guard let existing else { return incoming }
        if appearance >= previous {
            let detail = incoming.detail ?? existing.detail
            return DeliveredFile(path: incoming.path, detail: detail)
        }
        let detail = existing.detail ?? incoming.detail
        return DeliveredFile(path: existing.path, detail: detail)
    }

    private static func later(_ current: Int?, _ next: Int?) -> Int? {
        switch (current, next) {
        case let (current?, next?): return max(current, next)
        case let (current?, nil): return current
        case let (nil, next?): return next
        case (nil, nil): return nil
        }
    }

    private static func fallbackKey(_ name: String) -> String {
        "name:" + name
    }

    private static func normalizedRoot(_ workspaceRoot: String?) -> String? {
        guard var root = workspaceRoot?.trimmingCharacters(in: .whitespacesAndNewlines), !root.isEmpty else {
            return nil
        }
        while root.hasSuffix("/"), root.count > 1 {
            root.removeLast()
        }
        while root.hasPrefix("./") {
            root.removeFirst(2)
        }
        return root.isEmpty ? nil : root
    }
}
