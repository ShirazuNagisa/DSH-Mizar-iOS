//
//  NarrativeModels.swift
//  MizarKit
//
//  The narrative.v1 and delegation.portal.v1 wire models.
//
//  One shape covers the live push, the reconnect snapshot, the history page
//  and the on-disk cache. Field names match the contract verbatim.
//

import Foundation

/// The phone's interface language as the handshake reports it.
public enum MizarClientLocale {
    /// `"zh"` when the language code starts with `zh`, otherwise `"en"`.
    public static func wireCode(for locale: Locale = .current) -> String {
        let code = locale.language.languageCode?.identifier ?? "en"
        return code.hasPrefix("zh") ? "zh" : "en"
    }
}

/// Where a narrative segment is in its life.
public enum NarrativePhase: String, Codable, Sendable, Equatable, CaseIterable {
    case starting
    case running
    case waitingApproval = "waiting_approval"
    case waitingUser = "waiting_user"
    case completed
    case interrupted
    case stalled
}

/// What one micro-action is.
public enum NarrativeActionKind: String, Codable, Sendable, Equatable, CaseIterable {
    case read
    case write
    case edit
    case search
    case command
    case browser
    case remote
    case subagent
    case tool
    case group
}

/// Whether a micro-action is still going, and how it ended.
public enum NarrativeActionStatus: String, Codable, Sendable, Equatable, CaseIterable {
    case running
    case done
    case failed
    case rejected
    case interrupted
}

/// A quiet thinking gap at the bottom of the action list.
public struct NarrativeThinking: Codable, Sendable, Equatable {
    public var active: Bool
    public var startedAt: Int64?
    public var elapsedMs: Int64?

    public init(active: Bool, startedAt: Int64? = nil, elapsedMs: Int64? = nil) {
        self.active = active
        self.startedAt = startedAt
        self.elapsedMs = elapsedMs
    }
}

/// Where an AGI Mizar Remote delegation went, as seen from the caller.
public struct DelegationTarget: Codable, Sendable, Equatable {
    public var delegationId: String
    public var route: String
    /// Absent when the delegation stays on this phone. A required string would
    /// reject the desktop's `null` and drop the whole action.
    public var targetHostId: String?
    public var targetHostName: String
    public var targetEngine: String
    public var targetSessionId: String
    public var archived: Bool

    public init(
        delegationId: String,
        route: String,
        targetHostId: String?,
        targetHostName: String,
        targetEngine: String,
        targetSessionId: String,
        archived: Bool,
    ) {
        self.delegationId = delegationId
        self.route = route
        self.targetHostId = targetHostId
        self.targetHostName = targetHostName
        self.targetEngine = targetEngine
        self.targetSessionId = targetSessionId
        self.archived = archived
    }

    private enum CodingKeys: String, CodingKey {
        case delegationId, route, targetHostId, targetHostName, targetEngine, targetSessionId, archived
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        delegationId = try container.decode(String.self, forKey: .delegationId)
        route = try container.decode(String.self, forKey: .route)
        targetHostId = try container.decodeIfPresent(String.self, forKey: .targetHostId)
        targetHostName = try container.decode(String.self, forKey: .targetHostName)
        targetEngine = try container.decode(String.self, forKey: .targetEngine)
        targetSessionId = try container.decode(String.self, forKey: .targetSessionId)
        archived = try container.decodeIfPresent(Bool.self, forKey: .archived) ?? false
    }
}

/// Where a delegated sub-agent session came from.
public struct DelegationProvenance: Codable, Sendable, Equatable {
    public var delegationId: String
    public var route: String
    public var callerHostId: String
    public var callerHostName: String
    public var callerEngine: String
    public var callerSessionId: String
    /// The caller's session title. Desktop omits it when the session is still unnamed.
    public var callerTitle: String?
    /// A short preview of the delegated prompt. Omitted when the desktop has none.
    public var promptPreview: String?

    public init(
        delegationId: String,
        route: String,
        callerHostId: String,
        callerHostName: String,
        callerEngine: String,
        callerSessionId: String,
        callerTitle: String? = nil,
        promptPreview: String? = nil,
    ) {
        self.delegationId = delegationId
        self.route = route
        self.callerHostId = callerHostId
        self.callerHostName = callerHostName
        self.callerEngine = callerEngine
        self.callerSessionId = callerSessionId
        self.callerTitle = callerTitle
        self.promptPreview = promptPreview
    }

    private enum CodingKeys: String, CodingKey {
        case delegationId, route, callerHostId, callerHostName, callerEngine, callerSessionId
        case callerTitle, promptPreview
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        delegationId = try container.decode(String.self, forKey: .delegationId)
        route = try container.decode(String.self, forKey: .route)
        callerHostId = try container.decode(String.self, forKey: .callerHostId)
        callerHostName = try container.decode(String.self, forKey: .callerHostName)
        callerEngine = try container.decode(String.self, forKey: .callerEngine)
        callerSessionId = try container.decode(String.self, forKey: .callerSessionId)
        callerTitle = try container.decodeIfPresent(String.self, forKey: .callerTitle)
        promptPreview = try container.decodeIfPresent(String.self, forKey: .promptPreview)
    }
}

/// One micro-action, or a deterministic group of them.
public struct NarrativeAction: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var kind: NarrativeActionKind
    public var status: NarrativeActionStatus
    public var presentText: String
    public var pastText: String
    public var target: String?
    /// Workspace path for a file action, when the host sent one.
    ///
    /// `target` stays the short name the process row reads aloud. Older hosts
    /// omit this key; a missing path is not a failed action.
    public var filePath: String?
    public var fileExt: String?
    public var lineRange: String?
    public var addedLines: Int?
    public var deletedLines: Int?
    public var startedAt: Int64?
    public var endedAt: Int64?
    public var longRunning: Bool
    public var delegation: DelegationTarget?
    public var children: [NarrativeAction]

    public init(
        id: String,
        kind: NarrativeActionKind,
        status: NarrativeActionStatus,
        presentText: String,
        pastText: String,
        target: String? = nil,
        filePath: String? = nil,
        fileExt: String? = nil,
        lineRange: String? = nil,
        addedLines: Int? = nil,
        deletedLines: Int? = nil,
        startedAt: Int64? = nil,
        endedAt: Int64? = nil,
        longRunning: Bool = false,
        delegation: DelegationTarget? = nil,
        children: [NarrativeAction] = [],
    ) {
        self.id = id
        self.kind = kind
        self.status = status
        self.presentText = presentText
        self.pastText = pastText
        self.target = target
        self.filePath = filePath
        self.fileExt = fileExt
        self.lineRange = lineRange
        self.addedLines = addedLines
        self.deletedLines = deletedLines
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.longRunning = longRunning
        self.delegation = delegation
        self.children = children
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, status, presentText, pastText, target, filePath, fileExt, lineRange
        case addedLines, deletedLines, startedAt, endedAt, longRunning, delegation, children
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        kind = Self.kind(from: container)
        status = Self.status(from: container)
        presentText = try container.decodeIfPresent(String.self, forKey: .presentText) ?? ""
        pastText = try container.decodeIfPresent(String.self, forKey: .pastText) ?? ""
        target = try container.decodeIfPresent(String.self, forKey: .target)
        filePath = try container.decodeIfPresent(String.self, forKey: .filePath)
        fileExt = try container.decodeIfPresent(String.self, forKey: .fileExt)
        lineRange = try container.decodeIfPresent(String.self, forKey: .lineRange)
        addedLines = try container.decodeIfPresent(Int.self, forKey: .addedLines)
        deletedLines = try container.decodeIfPresent(Int.self, forKey: .deletedLines)
        startedAt = try container.decodeIfPresent(Int64.self, forKey: .startedAt)
        endedAt = try container.decodeIfPresent(Int64.self, forKey: .endedAt)
        longRunning = try container.decodeIfPresent(Bool.self, forKey: .longRunning) ?? false
        delegation = try container.decodeIfPresent(DelegationTarget.self, forKey: .delegation)
        children = try container.decodeIfPresent([NarrativeAction].self, forKey: .children) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(kind, forKey: .kind)
        try container.encode(status, forKey: .status)
        try container.encode(presentText, forKey: .presentText)
        try container.encode(pastText, forKey: .pastText)
        try container.encodeIfPresent(target, forKey: .target)
        try container.encodeIfPresent(filePath, forKey: .filePath)
        try container.encodeIfPresent(fileExt, forKey: .fileExt)
        try container.encodeIfPresent(lineRange, forKey: .lineRange)
        try container.encodeIfPresent(addedLines, forKey: .addedLines)
        try container.encodeIfPresent(deletedLines, forKey: .deletedLines)
        try container.encodeIfPresent(startedAt, forKey: .startedAt)
        try container.encodeIfPresent(endedAt, forKey: .endedAt)
        try container.encode(longRunning, forKey: .longRunning)
        try container.encodeIfPresent(delegation, forKey: .delegation)
        try container.encode(children, forKey: .children)
    }

    private static func kind(from container: KeyedDecodingContainer<CodingKeys>) -> NarrativeActionKind {
        let raw = (try? container.decode(String.self, forKey: .kind)) ?? ""
        return NarrativeActionKind(rawValue: raw) ?? .tool
    }

    private static func status(from container: KeyedDecodingContainer<CodingKeys>) -> NarrativeActionStatus {
        let raw = (try? container.decode(String.self, forKey: .status)) ?? ""
        return NarrativeActionStatus(rawValue: raw) ?? .done
    }

    /// Whether this row has settled and should leave the active cluster.
    public var isSettled: Bool { status != .running }
}

/// One process row and the actions that belong under it.
public struct TurnNarrativeSegment: Codable, Sendable, Equatable, Identifiable {
    public var segmentId: String
    /// Absent for an engine that does not number turns.
    public var turn: Int?
    /// Absent on the segment that was just opened, before its prompt has a log position.
    public var anchorSeq: Int?
    public var phase: NarrativePhase
    public var focus: String
    public var summary: String?
    public var startedAt: Int64
    public var endedAt: Int64?
    public var thinking: NarrativeThinking?
    public var items: [NarrativeAction]

    public var id: String { segmentId }

    public init(
        segmentId: String,
        turn: Int? = nil,
        anchorSeq: Int? = nil,
        phase: NarrativePhase,
        focus: String,
        summary: String? = nil,
        startedAt: Int64,
        endedAt: Int64? = nil,
        thinking: NarrativeThinking? = nil,
        items: [NarrativeAction] = [],
    ) {
        self.segmentId = segmentId
        self.turn = turn
        self.anchorSeq = anchorSeq
        self.phase = phase
        self.focus = focus
        self.summary = summary
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.thinking = thinking
        self.items = items
    }

    /// Reading order: a known anchor first, an unanchored segment after it, then id.
    public static func readingOrder(_ lhs: TurnNarrativeSegment, _ rhs: TurnNarrativeSegment) -> Bool {
        switch (lhs.anchorSeq, rhs.anchorSeq) {
        case let (left?, right?) where left != right:
            return left < right
        case (.some, .none):
            return true
        case (.none, .some):
            return false
        default:
            return lhs.segmentId < rhs.segmentId
        }
    }

    private enum CodingKeys: String, CodingKey {
        case segmentId, turn, anchorSeq, phase, focus, summary, startedAt, endedAt, thinking, items
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        segmentId = try container.decode(String.self, forKey: .segmentId)
        turn = try container.decodeIfPresent(Int.self, forKey: .turn)
        anchorSeq = try container.decodeIfPresent(Int.self, forKey: .anchorSeq)
        let rawPhase = try container.decode(String.self, forKey: .phase)
        phase = NarrativePhase(rawValue: rawPhase) ?? .running
        focus = try container.decodeIfPresent(String.self, forKey: .focus) ?? ""
        summary = try container.decodeIfPresent(String.self, forKey: .summary)
        startedAt = try container.decodeIfPresent(Int64.self, forKey: .startedAt) ?? 0
        endedAt = try container.decodeIfPresent(Int64.self, forKey: .endedAt)
        thinking = try container.decodeIfPresent(NarrativeThinking.self, forKey: .thinking)
        items = try container.decodeIfPresent([NarrativeAction].self, forKey: .items) ?? []
    }

    /// Whether the header should still shimmer.
    public var isLive: Bool {
        switch phase {
        case .starting, .running, .waitingApproval, .waitingUser: true
        case .completed, .interrupted, .stalled: false
        }
    }
}

/// The formal answer growing under one segment.
///
/// `full` is the wire flag: `true` means `delta` replaces the answer, `false`
/// means `delta` is appended. A host that still sends the whole text in a
/// string `full` is read as one replacement so the phone does not drop the frame.
public struct NarrativeAnswerEvent: Codable, Sendable, Equatable {
    public var sessionId: String
    public var segmentId: String
    public var turn: Int?
    public var delta: String
    public var full: Bool
    public var final: Bool

    public init(
        sessionId: String,
        segmentId: String,
        turn: Int? = nil,
        delta: String,
        full: Bool,
        final: Bool,
    ) {
        self.sessionId = sessionId
        self.segmentId = segmentId
        self.turn = turn
        self.delta = delta
        self.full = full
        self.final = final
    }

    private enum CodingKeys: String, CodingKey {
        case sessionId, segmentId, turn, delta, text, full, final
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Desktop's snapshot answer omits `sessionId`. The snapshot fills it
        // back in from the outer session. A live event still carries one.
        sessionId = try container.decodeIfPresent(String.self, forKey: .sessionId) ?? ""
        segmentId = try container.decode(String.self, forKey: .segmentId)
        turn = try container.decodeIfPresent(Int.self, forKey: .turn)
        final = try container.decodeIfPresent(Bool.self, forKey: .final) ?? false
        // LocalKernel sends `delta`. Desktop's `activeAnswer` sends the same
        // bytes as `text` and no `delta`. Missing `delta` means that string is
        // the whole answer, not a fragment to append.
        let usedDesktopText: Bool
        var decodedDelta: String
        if container.contains(.delta), try container.decodeNil(forKey: .delta) == false {
            decodedDelta = try container.decode(String.self, forKey: .delta)
            usedDesktopText = false
        } else if let text = try container.decodeIfPresent(String.self, forKey: .text) {
            decodedDelta = text
            usedDesktopText = true
        } else {
            decodedDelta = ""
            usedDesktopText = false
        }
        var sawFullFlag = false
        if container.contains(.full), try container.decodeNil(forKey: .full) == false {
            sawFullFlag = true
            if let flag = try? container.decode(Bool.self, forKey: .full) {
                full = flag
            } else if let replacement = try? container.decode(String.self, forKey: .full), !replacement.isEmpty {
                full = true
                decodedDelta = replacement
            } else {
                full = false
            }
        } else {
            full = false
        }
        if usedDesktopText, !sawFullFlag {
            full = true
        }
        delta = decodedDelta
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sessionId, forKey: .sessionId)
        try container.encode(segmentId, forKey: .segmentId)
        try container.encodeIfPresent(turn, forKey: .turn)
        try container.encode(delta, forKey: .delta)
        try container.encode(full, forKey: .full)
        try container.encode(final, forKey: .final)
    }
}

/// A live `"narrative.update"` push.
public struct NarrativeUpdateEvent: Codable, Sendable, Equatable {
    public var sessionId: String
    public var revision: Int
    public var segment: TurnNarrativeSegment
    public var provenance: DelegationProvenance?

    public init(
        sessionId: String,
        revision: Int,
        segment: TurnNarrativeSegment,
        provenance: DelegationProvenance? = nil,
    ) {
        self.sessionId = sessionId
        self.revision = revision
        self.segment = segment
        self.provenance = provenance
    }
}

/// The `"session.narrative"` snapshot.
public struct SessionNarrativeSnapshot: Codable, Sendable, Equatable {
    public var sessionId: String
    public var revision: Int
    public var segments: [TurnNarrativeSegment]
    public var activeAnswer: NarrativeAnswerEvent?
    public var provenance: DelegationProvenance?

    public init(
        sessionId: String,
        revision: Int,
        segments: [TurnNarrativeSegment],
        activeAnswer: NarrativeAnswerEvent? = nil,
        provenance: DelegationProvenance? = nil,
    ) {
        self.sessionId = sessionId
        self.revision = revision
        self.segments = segments
        self.activeAnswer = activeAnswer
        self.provenance = provenance
    }

    private enum CodingKeys: String, CodingKey {
        case sessionId, revision, segments, activeAnswer, provenance
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = try container.decode(String.self, forKey: .sessionId)
        revision = try container.decodeIfPresent(Int.self, forKey: .revision) ?? 0
        segments = try container.decodeIfPresent([TurnNarrativeSegment].self, forKey: .segments) ?? []
        activeAnswer = try container.decodeIfPresent(NarrativeAnswerEvent.self, forKey: .activeAnswer)
        if var answer = activeAnswer, answer.sessionId.isEmpty {
            answer.sessionId = sessionId
            activeAnswer = answer
        }
        provenance = try container.decodeIfPresent(DelegationProvenance.self, forKey: .provenance)
    }
}

/// The answer text accumulated for one segment.
public struct NarrativeAnswerState: Codable, Sendable, Equatable {
    public var segmentId: String
    public var turn: Int?
    public var text: String
    public var final: Bool

    public init(segmentId: String, turn: Int? = nil, text: String, final: Bool) {
        self.segmentId = segmentId
        self.turn = turn
        self.text = text
        self.final = final
    }
}

/// Everything the phone knows about one session's narrative.
public struct NarrativeState: Codable, Sendable, Equatable {
    public var sessionId: String
    public var revision: Int
    public var segments: [TurnNarrativeSegment]
    public var answers: [String: NarrativeAnswerState]
    public var provenance: DelegationProvenance?

    public init(
        sessionId: String,
        revision: Int = 0,
        segments: [TurnNarrativeSegment] = [],
        answers: [String: NarrativeAnswerState] = [:],
        provenance: DelegationProvenance? = nil,
    ) {
        self.sessionId = sessionId
        self.revision = revision
        self.segments = segments
        self.answers = answers
        self.provenance = provenance
    }

    /// Segments ordered for a stable reading: known anchor, then id.
    ///
    /// A segment that has not been anchored yet sorts after every anchored one,
    /// so a just-sent row does not jump above the history it follows.
    public var orderedSegments: [TurnNarrativeSegment] {
        segments.sorted(by: TurnNarrativeSegment.readingOrder)
    }
}

/// One inbound narrative fact.
public enum NarrativeEvent: Sendable, Equatable {
    case update(NarrativeUpdateEvent)
    case answer(NarrativeAnswerEvent)
    case snapshot(SessionNarrativeSnapshot)
}

/// Completed rows above, still-running rows pinned at the bottom.
public struct NarrativeFlowPartition: Sendable, Equatable {
    public var completedFlow: [NarrativeAction]
    public var activeCluster: [NarrativeAction]

    public init(completedFlow: [NarrativeAction], activeCluster: [NarrativeAction]) {
        self.completedFlow = completedFlow
        self.activeCluster = activeCluster
    }

    public var all: [NarrativeAction] { completedFlow + activeCluster }
}
