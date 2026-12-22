//
//  SessionBackgroundTask.swift
//  MizarKit
//
//  The host's `session.backgroundTasks` frame: one session's background
//  work, as a read-only census. Dates travel as epoch milliseconds.
//

import Foundation

/// How far a background task has got.
///
/// Unknown wire values degrade to ``failed`` so a newer host cannot throw
/// the whole frame away, and cannot be drawn as still running.
public enum SessionBackgroundTaskStatus: String, Codable, Sendable, Equatable {
    case running
    case completed
    case failed
    case killed

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch raw {
        case "running", "in_progress", "in-progress", "pending", "started":
            self = .running
        case "completed", "complete", "done", "success", "succeeded":
            self = .completed
        case "killed", "cancelled", "canceled", "stopped", "terminated":
            self = .killed
        case "failed", "error", "failure":
            self = .failed
        default:
            self = .failed
        }
    }
}

/// One background task the host is running, or has finished, for a session.
public struct SessionBackgroundTask: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var kind: String
    public var label: String
    public var status: SessionBackgroundTaskStatus
    public var startedAt: Date
    public var finishedAt: Date?
    public var detail: String?
    public var exitCode: Int?

    public var isRunning: Bool { status == .running }

    public init(
        id: String,
        kind: String,
        label: String,
        status: SessionBackgroundTaskStatus,
        startedAt: Date,
        finishedAt: Date? = nil,
        detail: String? = nil,
        exitCode: Int? = nil,
    ) {
        self.id = id
        self.kind = kind
        self.label = label
        self.status = status
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.detail = detail
        self.exitCode = exitCode
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, label, status, startedAt, finishedAt, detail, exitCode
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? ""
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? ""
        status = try container.decodeIfPresent(SessionBackgroundTaskStatus.self, forKey: .status) ?? .failed
        startedAt = Self.date(from: container, forKey: .startedAt) ?? .distantPast
        finishedAt = Self.date(from: container, forKey: .finishedAt)
        let detailText = try container.decodeIfPresent(String.self, forKey: .detail)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        detail = (detailText?.isEmpty == false) ? detailText : nil
        exitCode = Self.int(from: container, forKey: .exitCode)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(kind, forKey: .kind)
        try container.encode(label, forKey: .label)
        try container.encode(status, forKey: .status)
        try container.encode(startedAt.timeIntervalSince1970 * 1000, forKey: .startedAt)
        if let finishedAt {
            try container.encode(finishedAt.timeIntervalSince1970 * 1000, forKey: .finishedAt)
        }
        try container.encodeIfPresent(detail, forKey: .detail)
        try container.encodeIfPresent(exitCode, forKey: .exitCode)
    }

    /// Running tasks first, newest start first; finished tasks by end time.
    public static func ordered(_ tasks: [SessionBackgroundTask]) -> [SessionBackgroundTask] {
        let running = tasks.filter(\.isRunning).sorted { $0.startedAt > $1.startedAt }
        let finished = tasks.filter { !$0.isRunning }.sorted {
            ($0.finishedAt ?? $0.startedAt) > ($1.finishedAt ?? $1.startedAt)
        }
        return running + finished
    }

    private static func date(
        from container: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys,
    ) -> Date? {
        guard container.contains(key) else { return nil }
        if let seconds = try? container.decode(Double.self, forKey: key) {
            return Date(timeIntervalSince1970: seconds / 1000)
        }
        if let seconds = try? container.decode(Int64.self, forKey: key) {
            return Date(timeIntervalSince1970: Double(seconds) / 1000)
        }
        return nil
    }

    private static func int(
        from container: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys,
    ) -> Int? {
        if let value = try? container.decode(Int.self, forKey: key) { return value }
        if let value = try? container.decode(Double.self, forKey: key) { return Int(value) }
        return nil
    }
}

/// The `session.backgroundTasks` response.
public struct SessionBackgroundTasksFrame: Decodable, Sendable, Equatable {
    public var sessionId: String
    public var tasks: [SessionBackgroundTask]

    public init(sessionId: String, tasks: [SessionBackgroundTask]) {
        self.sessionId = sessionId
        self.tasks = tasks
    }

    private enum CodingKeys: String, CodingKey {
        case sessionId, tasks
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = try container.decodeIfPresent(String.self, forKey: .sessionId) ?? ""
        tasks = try container.decodeIfPresent([SessionBackgroundTask].self, forKey: .tasks) ?? []
    }
}
