//
//  WorkspaceGit.swift
//  MizarKit
//
//  A session's working tree, as the host counts it.
//
//  `session.workspaceGit` is the optional read behind the composer's Git
//  capsule. It answers about the directory the host's own session record
//  names, not about a path the phone chose: the phone has no way to know
//  which of a machine's worktrees a conversation belongs to, and it should
//  not have to. The host discovers the repository the way Git does, counts
//  the worktree against HEAD and answers a plain summary.
//
//  A host from before this method answers `NOT_IMPLEMENTED`. That is a
//  normal answer for an old computer, not a failure to show: the caller
//  stops asking for the rest of the connection and draws no capsule.
//

import Foundation

/// One working tree's distance from HEAD.
///
/// The three numbers are already net: a file staged and then edited again is
/// one file, and a line added and removed again is neither. Binary files
/// count as files but contribute no lines.
public struct WorkspaceGitStatus: Codable, Sendable, Equatable {
    /// How many paths differ from HEAD, including untracked files.
    public let files: Int
    /// Lines added across those paths.
    public let additions: Int
    /// Lines removed across those paths.
    public let deletions: Int

    public init(files: Int, additions: Int, deletions: Int) {
        self.files = files
        self.additions = additions
        self.deletions = deletions
    }
}

/// The host's answer to `session.workspaceGit`.
public struct SessionWorkspaceGitResult: Decodable, Sendable, Equatable {
    /// The session the answer is about, echoed back.
    public let sessionId: String
    /// The working tree's figures, or `nil` when the session's directory is
    /// not inside a repository -- which is not the same answer as a failure,
    /// and is why this field is optional rather than three zeroes.
    public let git: WorkspaceGitStatus?

    public init(sessionId: String, git: WorkspaceGitStatus?) {
        self.sessionId = sessionId
        self.git = git
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = try container.decodeIfPresent(String.self, forKey: .sessionId) ?? ""
        // `null`, an absent field and an answer from a host whose repository
        // disappeared all read the same way: no worktree to report.
        git = try container.decodeIfPresent(WorkspaceGitStatus.self, forKey: .git)
    }

    private enum CodingKeys: String, CodingKey {
        case sessionId
        case git
    }
}

/// One changed file's kind of change against HEAD.
///
/// Future hosts may add statuses this build does not know; an unknown raw
/// value decodes as ``modified`` so a newer computer does not blank the list.
public enum WorkspaceGitFileStatus: String, Codable, Sendable, Equatable, CaseIterable {
    case modified
    case added
    case deleted
    case renamed
    case copied
    case untracked

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = WorkspaceGitFileStatus(rawValue: raw) ?? .modified
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// One file in a working tree's change list.
public struct WorkspaceGitFileEntry: Codable, Sendable, Equatable, Identifiable {
    public var id: String { path }
    public let path: String
    /// The source path for a rename or copy; `nil` otherwise.
    public let oldPath: String?
    public let status: WorkspaceGitFileStatus
    public let additions: Int
    public let deletions: Int
    public let isBinary: Bool

    public init(
        path: String,
        oldPath: String? = nil,
        status: WorkspaceGitFileStatus = .modified,
        additions: Int = 0,
        deletions: Int = 0,
        isBinary: Bool = false,
    ) {
        self.path = path
        self.oldPath = oldPath
        self.status = status
        self.additions = additions
        self.deletions = deletions
        self.isBinary = isBinary
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        path = try container.decodeIfPresent(String.self, forKey: .path) ?? ""
        oldPath = try container.decodeIfPresent(String.self, forKey: .oldPath)
        status = try container.decodeIfPresent(WorkspaceGitFileStatus.self, forKey: .status) ?? .modified
        additions = try container.decodeIfPresent(Int.self, forKey: .additions) ?? 0
        deletions = try container.decodeIfPresent(Int.self, forKey: .deletions) ?? 0
        isBinary = try container.decodeIfPresent(Bool.self, forKey: .isBinary) ?? false
    }

    private enum CodingKeys: String, CodingKey {
        case path
        case oldPath
        case status
        case additions
        case deletions
        case isBinary
    }
}

/// The detailed working-tree answer behind `session.workspaceGitDetail`.
public struct WorkspaceGitDetail: Codable, Sendable, Equatable {
    public let branch: String?
    public let detached: Bool
    public let head: String?
    public let files: Int
    public let additions: Int
    public let deletions: Int
    public let truncated: Bool
    public let entries: [WorkspaceGitFileEntry]

    public init(
        branch: String? = nil,
        detached: Bool = false,
        head: String? = nil,
        files: Int = 0,
        additions: Int = 0,
        deletions: Int = 0,
        truncated: Bool = false,
        entries: [WorkspaceGitFileEntry] = [],
    ) {
        self.branch = branch
        self.detached = detached
        self.head = head
        self.files = files
        self.additions = additions
        self.deletions = deletions
        self.truncated = truncated
        self.entries = entries
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        branch = try container.decodeIfPresent(String.self, forKey: .branch)
        detached = try container.decodeIfPresent(Bool.self, forKey: .detached) ?? false
        head = try container.decodeIfPresent(String.self, forKey: .head)
        files = try container.decodeIfPresent(Int.self, forKey: .files) ?? 0
        additions = try container.decodeIfPresent(Int.self, forKey: .additions) ?? 0
        deletions = try container.decodeIfPresent(Int.self, forKey: .deletions) ?? 0
        truncated = try container.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
        entries = try container.decodeIfPresent([WorkspaceGitFileEntry].self, forKey: .entries) ?? []
    }

    /// The same figures in the summary shape the composer capsule already uses.
    public var summary: WorkspaceGitStatus {
        WorkspaceGitStatus(files: files, additions: additions, deletions: deletions)
    }

    private enum CodingKeys: String, CodingKey {
        case branch
        case detached
        case head
        case files
        case additions
        case deletions
        case truncated
        case entries
    }
}

/// The host's answer to `session.workspaceGitDetail`.
public struct SessionWorkspaceGitDetailResult: Decodable, Sendable, Equatable {
    public let sessionId: String
    /// `nil` when the session's directory is not inside a repository.
    public let detail: WorkspaceGitDetail?

    public init(sessionId: String, detail: WorkspaceGitDetail?) {
        self.sessionId = sessionId
        self.detail = detail
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = try container.decodeIfPresent(String.self, forKey: .sessionId) ?? ""
        detail = try container.decodeIfPresent(WorkspaceGitDetail.self, forKey: .detail)
    }

    private enum CodingKeys: String, CodingKey {
        case sessionId
        case detail
    }
}

/// One file's unified patch, as the host computed it.
public struct WorkspaceGitFileDiff: Codable, Sendable, Equatable {
    public let path: String
    public let status: WorkspaceGitFileStatus
    public let additions: Int
    public let deletions: Int
    public let isBinary: Bool
    public let truncated: Bool
    public let patch: String

    public init(
        path: String,
        status: WorkspaceGitFileStatus = .modified,
        additions: Int = 0,
        deletions: Int = 0,
        isBinary: Bool = false,
        truncated: Bool = false,
        patch: String = "",
    ) {
        self.path = path
        self.status = status
        self.additions = additions
        self.deletions = deletions
        self.isBinary = isBinary
        self.truncated = truncated
        self.patch = patch
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        path = try container.decodeIfPresent(String.self, forKey: .path) ?? ""
        status = try container.decodeIfPresent(WorkspaceGitFileStatus.self, forKey: .status) ?? .modified
        additions = try container.decodeIfPresent(Int.self, forKey: .additions) ?? 0
        deletions = try container.decodeIfPresent(Int.self, forKey: .deletions) ?? 0
        isBinary = try container.decodeIfPresent(Bool.self, forKey: .isBinary) ?? false
        truncated = try container.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
        patch = try container.decodeIfPresent(String.self, forKey: .patch) ?? ""
    }

    private enum CodingKeys: String, CodingKey {
        case path
        case status
        case additions
        case deletions
        case isBinary
        case truncated
        case patch
    }
}

/// The host's answer to `session.workspaceGitDiff`.
public struct SessionWorkspaceGitDiffResult: Decodable, Sendable, Equatable {
    public let sessionId: String
    /// `nil` when the file has no diff to report.
    public let diff: WorkspaceGitFileDiff?

    public init(sessionId: String, diff: WorkspaceGitFileDiff?) {
        self.sessionId = sessionId
        self.diff = diff
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = try container.decodeIfPresent(String.self, forKey: .sessionId) ?? ""
        diff = try container.decodeIfPresent(WorkspaceGitFileDiff.self, forKey: .diff)
    }

    private enum CodingKeys: String, CodingKey {
        case sessionId
        case diff
    }
}

// MARK: - The call

public extension MizarConnection {
    /// Read one session's working-tree figures.
    ///
    /// - Parameter sessionId: the session whose directory the host should
    ///   inspect.
    /// - Returns: the summary, or `nil` under `git` when there is no
    ///   repository.
    /// - Throws: ``MizarError`` when the host refuses. An older host answers
    ///   `NOT_IMPLEMENTED`, which callers treat as "no capsule" rather than
    ///   as an error worth showing.
    func sessionWorkspaceGit(sessionId: String) async throws -> SessionWorkspaceGitResult {
        try await call(
            "session.workspaceGit",
            payload: .object(["sessionId": .string(sessionId)]),
            as: SessionWorkspaceGitResult.self,
        )
    }

    /// Read one session's detailed working-tree change list.
    func sessionWorkspaceGitDetail(sessionId: String) async throws -> SessionWorkspaceGitDetailResult {
        try await call(
            "session.workspaceGitDetail",
            payload: .object(["sessionId": .string(sessionId)]),
            as: SessionWorkspaceGitDetailResult.self,
        )
    }

    /// Read one file's unified diff for a session's working tree.
    func sessionWorkspaceGitDiff(sessionId: String, path: String) async throws -> SessionWorkspaceGitDiffResult {
        try await call(
            "session.workspaceGitDiff",
            payload: .object([
                "sessionId": .string(sessionId),
                "path": .string(path),
            ]),
            as: SessionWorkspaceGitDiffResult.self,
        )
    }
}
