//
//  SessionInfo.swift
//  MizarKit
//
//  The arithmetic and the fallbacks behind the drawer's session-info page.
//
//  The page is a *read-only projection*: it draws what the app already knows
//  about one conversation, and it must never become a second loader. So the
//  half of it that can be wrong -- which field wins, how a percentage is
//  computed, how the composition bar is split, how five token figures add up --
//  lives here as pure values, where it can be tested without a host, a socket or
//  a view. The page itself only formats and draws.
//
//  Three rules shape everything below.
//
//    * **Unknown is not zero.** A missing usage frame, a window the host did not
//      send and a real `0` are three different answers, and the projection keeps
//      them apart all the way to the view. That is why the fields are optional
//      rather than defaulted.
//    * **The host's percentage wins.** When `ContextPressure.percent` is present
//      it is the host's own occupancy reading, computed by the same rule the
//      desktop uses; recomputing it here from two other fields would let the
//      phone and the computer disagree about the same session.
//    * **The composition is approximate and says so.** `ContextBreakdown` is a
//      sample, not a decomposition: the three parts do not have to add up to the
//      occupancy, and the difference is drawn as "used but unclassified" rather
//      than quietly attributed to the messages.
//

import Foundation

// MARK: - Identity

/// Which session a snapshot belongs to.
///
/// The pair, not the id: session ids are the host's, and two computers can
/// legitimately hand out the same one. Every fence in the app compares this
/// value rather than a bare string.
public struct SessionInfoIdentity: Hashable, Sendable {
    public let hostId: String
    public let sessionId: String

    public init(hostId: String, sessionId: String) {
        self.hostId = hostId
        self.sessionId = sessionId
    }

    /// Whether the pair names a session at all. An empty session id is "no
    /// session", never a key that a snapshot could be stored under.
    public var isValid: Bool { !sessionId.isEmpty }
}

// MARK: - Status

/// What the conversation is doing, as far as this phone has evidence.
///
/// Deliberately not a boolean: "waiting for an approval", "running", "finished",
/// "idle" and "we cannot tell" are five states with five different sentences,
/// and the old two-way running flag made the last two indistinguishable.
public enum SessionInfoStatus: String, Sendable, Equatable {
    /// A turn is executing.
    case replying
    /// A request addressed to this session is waiting for the operator.
    case awaitingApproval
    /// The last turn ended in the log with a successful terminal reason.
    case completed
    /// Known not to be running, with no unfinished business.
    case idle
    /// There is not enough evidence to say.
    case unknown
}

// MARK: - The snapshot

/// Everything the session-info page draws, already resolved.
///
/// A value rather than a view model: the only writer is `AppModel`, and the page
/// reads it. `offline` is kept beside `status` instead of replacing it, because
/// the page says "离线，上次：回复中" -- it needs both facts.
public struct SessionInfoSnapshot: Equatable, Sendable {
    public var identity: SessionInfoIdentity
    /// The workspace's title, or the working directory's last path component.
    public var workspace: String?
    /// The conversation's stable title.
    public var sessionTitle: String?
    /// The model id in force, when one is known.
    public var model: String?
    public var status: SessionInfoStatus
    /// The host's merged context reading, or the list row's fallback.
    public var context: ContextPressure?
    /// The host's merged cumulative usage, when it sent one.
    public var tokenUsage: TokenUsage?
    /// The log cursor the frame reflects, when the host said.
    public var asOfSeq: Double?
    /// When this phone last read the frame successfully.
    public var lastReadAt: Date?
    /// Whether the computer is reachable right now.
    public var offline: Bool

    public init(
        identity: SessionInfoIdentity,
        workspace: String? = nil,
        sessionTitle: String? = nil,
        model: String? = nil,
        status: SessionInfoStatus = .unknown,
        context: ContextPressure? = nil,
        tokenUsage: TokenUsage? = nil,
        asOfSeq: Double? = nil,
        lastReadAt: Date? = nil,
        offline: Bool = false,
    ) {
        self.identity = identity
        self.workspace = workspace
        self.sessionTitle = sessionTitle
        self.model = model
        self.status = status
        self.context = context
        self.tokenUsage = tokenUsage
        self.asOfSeq = asOfSeq
        self.lastReadAt = lastReadAt
        self.offline = offline
    }

    /// The occupancy the page's context card draws.
    public var occupancy: ContextOccupancy { SessionInfoMath.occupancy(of: context) }
    /// The composition bar's segments, or `nil` when they cannot be computed.
    public var composition: ContextComposition? {
        SessionInfoMath.composition(of: context)
    }
    /// The usage card's five figures.
    public var usage: UsageTotals { SessionInfoMath.totals(of: tokenUsage) }
}

// MARK: - Occupancy

/// How full the context window is, with the window itself.
///
/// Every field is optional because every one of them is something the host can
/// decline to answer: a local-kernel session has no `context` at all, and a cold
/// DSH session answers with a window but no sample.
public struct ContextOccupancy: Equatable, Sendable {
    /// The occupancy the bar and the "used" figure draw: `projectedTokens` when
    /// the host projected one, otherwise its pressure sample.
    public let used: Int?
    /// The window those tokens are measured against, when it is a positive
    /// number. A zero window is "unknown", not a window of zero.
    public let window: Int?
    /// The occupancy percentage, clamped to `0...100`.
    public let percent: Int?

    public init(used: Int?, window: Int?, percent: Int?) {
        self.used = used
        self.window = window
        self.percent = percent
    }

    /// Whether the page can say how full the window is.
    public var isKnown: Bool { percent != nil }

    /// Tokens still free, when both ends are known.
    public var remaining: Int? {
        guard let used, let window else { return nil }
        return max(window - used, 0)
    }

    /// How much of the window the used region fills, clamped, or `nil` when the
    /// bar cannot be drawn at all.
    public var usedFraction: Double? {
        guard let used, let window, window > 0 else { return nil }
        return min(max(Double(used) / Double(window), 0), 1)
    }
}

// MARK: - Composition

/// The segmented bar's segments.
///
/// Fractions are of the **whole window**, so the bar's total width is the window
/// and the used region is the occupancy. They are also approximate: the three
/// known parts are a sample of the context, not a breakdown of `used`.
public struct ContextComposition: Equatable, Sendable {
    public enum Kind: String, Sendable, Equatable {
        case system
        case tools
        case messages
        /// Occupancy the breakdown does not account for. Never folded into the
        /// messages: that would claim the messages were bigger than the host
        /// says they are.
        case unclassified
        case remaining
    }

    public struct Segment: Equatable, Sendable {
        public let kind: Kind
        /// The tokens this segment stands for. For the scaled case this is the
        /// sample's own count, not a recomputed one.
        public let tokens: Int
        /// This segment's part of the whole window, in `0...1`.
        public let fraction: Double
    }

    public let window: Int
    /// The occupancy the bar draws, clamped to the window.
    public let used: Int
    /// The three known parts' sample total, when the host sent a breakdown.
    public let knownTokens: Int?
    /// True when the sample is larger than the occupancy, so the three known
    /// parts were scaled into the used region. The card says so.
    public let sampleExceedsOccupancy: Bool
    public let segments: [Segment]

    public init(
        window: Int,
        used: Int,
        knownTokens: Int?,
        sampleExceedsOccupancy: Bool,
        segments: [Segment],
    ) {
        self.window = window
        self.used = used
        self.knownTokens = knownTokens
        self.sampleExceedsOccupancy = sampleExceedsOccupancy
        self.segments = segments
    }

    /// The segments' fractions added up. Rounding to whole percentages for the
    /// legend can leave this a hundredth off one; that is accepted rather than
    /// hidden by adjusting a token count.
    public var fractionTotal: Double { segments.reduce(0) { $0 + $1.fraction } }

    public func fraction(of kind: Kind) -> Double {
        segments.first { $0.kind == kind }?.fraction ?? 0
    }

    public func tokens(of kind: Kind) -> Int? {
        segments.first { $0.kind == kind }?.tokens
    }
}

// MARK: - Usage

/// The usage card's five figures.
///
/// `total` is `billedInputTokens + outputTokens`, and it is `nil` -- not a
/// plausible-looking number -- when the host's own billed input disagrees with
/// its three components, or when any addition overflows. A wrong total is worse
/// than "合计不可用", which at least says what is wrong.
public struct UsageTotals: Equatable, Sendable {
    public let uncachedInput: Int?
    public let output: Int?
    public let cacheRead: Int?
    public let cacheWrite: Int?
    public let total: Int?
    /// Whether the components and the billed input disagreed, or a sum
    /// overflowed. The card says "合计不可用" when this is true.
    public let inconsistent: Bool

    public init(
        uncachedInput: Int?,
        output: Int?,
        cacheRead: Int?,
        cacheWrite: Int?,
        total: Int?,
        inconsistent: Bool,
    ) {
        self.uncachedInput = uncachedInput
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
        self.total = total
        self.inconsistent = inconsistent
    }

    /// Whether the host said nothing at all, so all five rows read "未知".
    public var isEmpty: Bool { uncachedInput == nil && output == nil && total == nil }
}

// MARK: - The math

public enum SessionInfoMath {
    /// Read the occupancy out of a context reading.
    ///
    /// - Parameter pressure: the merged frame's context, or `nil`.
    /// - Returns: the used/window/percent triple, with `nil` where the host's
    ///   answer does not support a number.
    public static func occupancy(of pressure: ContextPressure?) -> ContextOccupancy {
        guard let pressure else { return ContextOccupancy(used: nil, window: nil, percent: nil) }
        // A window of zero, or a negative one, is not a window. Dividing by it
        // is how a card ends up saying "NaN%".
        let window = pressure.window.flatMap { $0 > 0 ? $0 : nil }
        let used = pressure.projectedTokens ?? pressure.pressureTokens
        let percent: Int?
        if let host = pressure.percent {
            // The host's own reading, kept as it is apart from the clamp the
            // desktop applies: it is the same number the computer shows.
            percent = min(max(host, 0), 100)
        } else if let used, let window {
            percent = min(max(Int((Double(used) / Double(window) * 100).rounded()), 0), 100)
        } else {
            percent = nil
        }
        return ContextOccupancy(used: used, window: window, percent: percent)
    }

    /// Split the occupancy into the bar's segments.
    ///
    /// Returns `nil` when there is nothing honest to draw: no window, an unknown
    /// occupancy, or a zero window. A bar made of three fake zero-width parts is
    /// worse than no bar.
    ///
    /// - Parameter pressure: the merged frame's context.
    /// - Returns: the segments, or `nil`.
    public static func composition(of pressure: ContextPressure?) -> ContextComposition? {
        let occupancy = occupancy(of: pressure)
        guard let window = occupancy.window, let used = occupancy.used else { return nil }
        let occupancyWidth = min(max(used, 0), window)
        let remaining = max(window - occupancyWidth, 0)

        guard let breakdown = pressure?.breakdown else {
            // No sample: one used ground and the remainder. No invented parts.
            var segments: [ContextComposition.Segment] = []
            if occupancyWidth > 0 {
                segments.append(.init(
                    kind: .unclassified,
                    tokens: occupancyWidth,
                    fraction: Double(occupancyWidth) / Double(window),
                ))
            }
            if remaining > 0 {
                segments.append(.init(
                    kind: .remaining,
                    tokens: remaining,
                    fraction: Double(remaining) / Double(window),
                ))
            }
            return ContextComposition(
                window: window,
                used: occupancyWidth,
                knownTokens: nil,
                sampleExceedsOccupancy: false,
                segments: segments,
            )
        }

        let known = breakdown.systemTokens
            + breakdown.toolsTokens
            + breakdown.messageTokens
        // `known <= used`: the three parts are drawn at their own size and the
        // difference is named "used but unclassified".
        if known <= occupancyWidth {
            var segments: [ContextComposition.Segment] = [
                .init(
                    kind: .system,
                    tokens: breakdown.systemTokens,
                    fraction: Double(breakdown.systemTokens) / Double(window),
                ),
                .init(
                    kind: .tools,
                    tokens: breakdown.toolsTokens,
                    fraction: Double(breakdown.toolsTokens) / Double(window),
                ),
                .init(
                    kind: .messages,
                    tokens: breakdown.messageTokens,
                    fraction: Double(breakdown.messageTokens) / Double(window),
                ),
            ]
            let gap = occupancyWidth - known
            if gap > 0 {
                segments.append(.init(
                    kind: .unclassified,
                    tokens: gap,
                    fraction: Double(gap) / Double(window),
                ))
            }
            if remaining > 0 {
                segments.append(.init(
                    kind: .remaining,
                    tokens: remaining,
                    fraction: Double(remaining) / Double(window),
                ))
            }
            return ContextComposition(
                window: window,
                used: occupancyWidth,
                knownTokens: known,
                sampleExceedsOccupancy: false,
                segments: segments,
            )
        }

        // The sample is larger than the occupancy. Scale it into the used
        // region rather than growing the bar past the window; the card admits
        // the sample is bigger than the occupancy.
        let scale = Double(occupancyWidth) / Double(known)
        var segments: [ContextComposition.Segment] = [
            .init(
                kind: .system,
                tokens: breakdown.systemTokens,
                fraction: Double(breakdown.systemTokens) * scale / Double(window),
            ),
            .init(
                kind: .tools,
                tokens: breakdown.toolsTokens,
                fraction: Double(breakdown.toolsTokens) * scale / Double(window),
            ),
            .init(
                kind: .messages,
                tokens: breakdown.messageTokens,
                fraction: Double(breakdown.messageTokens) * scale / Double(window),
            ),
        ]
        if remaining > 0 {
            segments.append(.init(
                kind: .remaining,
                tokens: remaining,
                fraction: Double(remaining) / Double(window),
            ))
        }
        return ContextComposition(
            window: window,
            used: occupancyWidth,
            knownTokens: known,
            sampleExceedsOccupancy: true,
            segments: segments,
        )
    }

    /// Read the usage card's five figures out of a token meter.
    ///
    /// - Parameter usage: the merged frame's cumulative usage, or `nil`.
    /// - Returns: the figures, with `nil` where the host said nothing.
    public static func totals(of usage: TokenUsage?) -> UsageTotals {
        guard let usage else {
            return UsageTotals(
                uncachedInput: nil,
                output: nil,
                cacheRead: nil,
                cacheWrite: nil,
                total: nil,
                inconsistent: false,
            )
        }
        let (cachePart, cacheOverflow) = usage.cacheReadTokens
            .addingReportingOverflow(usage.cacheWriteTokens)
        let (components, sumOverflow) = usage.uncachedInputTokens
            .addingReportingOverflow(cachePart)
        let consistent = !cacheOverflow && !sumOverflow && components == usage.billedInputTokens
        let total: Int?
        if consistent {
            let (sum, overflow) = usage.billedInputTokens.addingReportingOverflow(usage.outputTokens)
            total = overflow ? nil : sum
        } else {
            total = nil
        }
        return UsageTotals(
            uncachedInput: usage.uncachedInputTokens,
            output: usage.outputTokens,
            cacheRead: usage.cacheReadTokens,
            cacheWrite: usage.cacheWriteTokens,
            total: total,
            inconsistent: !consistent || total == nil,
        )
    }
}

// MARK: - Fallbacks

/// Which of several sources names the session, the model and its state.
///
/// Every rule here is an order, not a merge: the first source that has an answer
/// is the answer. Written once so the page and its tests cannot drift.
public enum SessionInfoResolver {
    /// The workspace's name: the host's registry first, then the directory.
    ///
    /// - Parameters:
    ///   - workspaceTitle: the title the workspace registry gives the session's
    ///     workspace, when the session is in one.
    ///   - cwd: the session's working directory.
    /// - Returns: the name, or `nil` when neither source has one.
    public static func workspace(registryTitle: String?, cwd: String?) -> String? {
        if let registryTitle, !registryTitle.isEmpty { return registryTitle }
        guard let cwd, !cwd.isEmpty else { return nil }
        let name = (cwd as NSString).lastPathComponent
        return name.isEmpty ? nil : name
    }

    /// The conversation's title: row, then known titles, then the frame's.
    ///
    /// - Parameters:
    ///   - rowTitle: `SessionRow.title`.
    ///   - knownTitle: the app's remembered title for this id.
    ///   - frameTitle: `SessionStatsFrame.title`.
    /// - Returns: the title, or `nil` when the page should say "Untitled".
    public static func sessionTitle(
        rowTitle: String?,
        knownTitle: String?,
        frameTitle: String?,
    ) -> String? {
        for candidate in [rowTitle, knownTitle, frameTitle] {
            if let candidate, !candidate.isEmpty { return candidate }
        }
        return nil
    }

    /// The model in force.
    ///
    /// A running turn is on the model it is actually using (`lastUsed`); an idle
    /// conversation is on the one this phone last agreed with the host about,
    /// which the host reports as `next` until it runs. That is the same
    /// precedence the composer's pill uses.
    ///
    /// - Parameters:
    ///   - isRunning: whether the conversation has a running turn.
    ///   - chosen: the model this phone had accepted for the session.
    ///   - reported: the host's pair from the stats frame.
    ///   - rowModel: `SessionRow.model`, the list's own fallback.
    /// - Returns: the model id, or `nil`.
    public static func model(
        isRunning: Bool,
        chosen: String?,
        reported: ModelSelectionPair?,
        rowModel: String?,
    ) -> String? {
        var candidates: [String?]
        if isRunning {
            candidates = [reported?.lastUsed?.model, chosen, reported?.next?.model, rowModel]
        } else {
            candidates = [chosen, reported?.next?.model, reported?.lastUsed?.model, rowModel]
        }
        for candidate in candidates {
            if let candidate, !candidate.isEmpty { return candidate }
        }
        return nil
    }

    /// What the conversation is doing.
    ///
    /// - Parameters:
    ///   - awaitingApproval: whether a request addressed to *this* session is
    ///     pending. A request with no session id is somebody else's.
    ///   - isRunning: `SessionRow.running`.
    ///   - lastTurn: the conversation's newest turn, when the phone has one.
    ///   - hasEvidence: whether this phone knows the session at all (a row or a
    ///     frame). Without it the answer is "unknown", not "idle".
    /// - Returns: the status.
    public static func status(
        awaitingApproval: Bool,
        isRunning: Bool,
        lastTurn: ConversationTurn?,
        hasEvidence: Bool,
    ) -> SessionInfoStatus {
        if awaitingApproval { return .awaitingApproval }
        if isRunning { return .replying }
        if let lastTurn,
           lastTurn.endSeq != nil,
           lastTurn.isEndInferred == false,
           lastTurn.endedReason == "completed" {
            return .completed
        }
        if hasEvidence { return .idle }
        return .unknown
    }
}

// MARK: - Formatting

/// The numbers the page draws, in the operator's own locale.
public enum SessionInfoFormat {
    /// A token count in compact form: `6.9M`, `655K`, `1.2万`.
    ///
    /// Compact notation is the locale's, not a fixed "k/m": the card sits in
    /// Chinese and English alike, and the same figure has two correct spellings.
    ///
    /// - Parameters:
    ///   - value: the count.
    ///   - locale: the locale to spell it in.
    /// - Returns: the compact string.
    public static func compactTokens(_ value: Int, locale: Locale = .current) -> String {
        value.formatted(
            .number
                .notation(.compactName)
                .precision(.fractionLength(0...1))
                .locale(locale),
        )
    }

    /// A count in full digits, grouped the locale's way.
    ///
    /// - Parameters:
    ///   - value: the count.
    ///   - locale: the locale to group it in.
    /// - Returns: the string.
    public static func fullTokens(_ value: Int, locale: Locale = .current) -> String {
        value.formatted(.number.locale(locale))
    }
}
