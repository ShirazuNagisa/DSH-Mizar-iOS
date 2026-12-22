//
//  ConversationNoticeFold.swift
//  DSH-Mizar
//
//  The stream draws a centred rule for four moments only: compaction in
//  flight, compaction finished, a model change, and a reasoning change.
//  Every other notice is dropped. A compaction that later finishes or is
//  cancelled takes its in-flight line with it. Neighbouring model and
//  effort changes inside the window become one line.
//

import Foundation
import MizarKit

/// Which glyph a folded notice line wears.
enum ConversationNoticeStyle: Equatable, Sendable {
    case compacting
    case compacted
    case model
    case effort
}

/// Localized copy and lifecycle folding for `notice` records.
enum ConversationNoticeFold {
    /// Neighbouring model or effort notices inside this window fold together.
    /// Repeated compaction results do too.
    static let window: TimeInterval = 5

    /// Drop unrecognized notices, retire in-flight compaction, and fold bursts.
    static func fold(_ items: [ConversationItem]) -> [ConversationItem] {
        var out: [ConversationItem] = []
        var openCompacting: Int?
        var lastCompactedAt: Date?
        var lastSelection: (index: Int, kind: ConversationNoticeKind, at: Date)?

        for item in items {
            guard case .notice(let id, let text, let at) = item else {
                out.append(item)
                lastSelection = nil
                continue
            }
            let kind = ConversationNoticeClassifier.kind(of: text)
            switch kind {
            case .other:
                continue
            case .compactionCancelled:
                if let index = openCompacting, out.indices.contains(index) {
                    out.remove(at: index)
                }
                openCompacting = nil
                lastSelection = nil
            case .compacting:
                guard openCompacting == nil else { continue }
                guard let line = phrase(.compacting) else { continue }
                out.append(.notice(id: id, text: line, at: at))
                openCompacting = out.count - 1
                lastSelection = nil
            case .compacted:
                if let index = openCompacting, out.indices.contains(index) {
                    out.remove(at: index)
                }
                openCompacting = nil
                lastSelection = nil
                if let last = lastCompactedAt, at.timeIntervalSince(last) <= window, at.timeIntervalSince(last) >= 0 {
                    continue
                }
                guard let line = phrase(.compacted) else { continue }
                lastCompactedAt = at
                out.append(.notice(id: id, text: line, at: at))
            case .modelChanged, .effortChanged, .modelAndEffortChanged:
                if let previous = lastSelection,
                   at.timeIntervalSince(previous.at) <= window,
                   at.timeIntervalSince(previous.at) >= 0,
                   let merged = merge(previous.kind, kind),
                   let line = phrase(merged),
                   out.indices.contains(previous.index) {
                    let kept = out[previous.index]
                    if case .notice(let keptID, _, let keptAt) = kept {
                        out[previous.index] = .notice(id: keptID, text: line, at: keptAt)
                        lastSelection = (previous.index, merged, keptAt)
                        continue
                    }
                }
                guard let line = phrase(kind) else { continue }
                out.append(.notice(id: id, text: line, at: at))
                lastSelection = (out.count - 1, kind, at)
            }
        }
        return out
    }

    /// Notices that belong at the bottom of the stream and are not already
    /// represented by the host's own records: in-memory model switches, and
    /// the live compaction line while the host is still working.
    static func supplemental(
        history: [ConversationItem],
        supplements: [ConversationItem],
        liveCompacting: Bool,
        now: Date = Date(),
    ) -> [ConversationItem] {
        let known = history.compactMap { item -> ConversationNoticeKind? in
            guard case .notice(_, let text, _) = item else { return nil }
            let kind = ConversationNoticeClassifier.kind(of: text)
            return kind == .other ? nil : kind
        }
        let fresh = supplements.filter { item in
            guard case .notice(_, let text, _) = item else { return false }
            let kind = ConversationNoticeClassifier.kind(of: text)
            return !alreadyShown(kind, in: known)
        }
        var rows = fold(fresh)
        let tailIsCompacting: Bool = {
            guard let last = history.last, case .notice(_, let text, _) = last else { return false }
            // A folded line is already the localized sentence. The wire form
            // still classifies, including after a later turn has not retired it.
            return text == phrase(.compacting)
                || ConversationNoticeClassifier.kind(of: text) == .compacting
        }()
        if liveCompacting, !tailIsCompacting, let line = phrase(.compacting) {
            rows.append(.notice(id: "live.compacting", text: line, at: now))
        }
        return rows
    }

    /// Drop in-flight compaction lines once a later turn has settled them.
    ///
    /// Each turn folds on its own, so a `.compacting` notice that lives in an
    /// earlier turn never sees the `.compacted` or cancellation that follows.
    static func retiringCompacting(
        _ items: [ConversationItem],
        becauseLaterSettled: Bool,
    ) -> [ConversationItem] {
        guard becauseLaterSettled else { return items }
        return items.filter { item in
            guard case .notice(_, let text, _) = item else { return true }
            if text == phrase(.compacting) { return false }
            return ConversationNoticeClassifier.kind(of: text) != .compacting
        }
    }

    /// Whether a turn after `index` already recorded a finished or cancelled compaction.
    static func laterTurnSettledCompaction(after index: Int, turns: [ConversationTurn]) -> Bool {
        guard turns.indices.contains(index) else { return false }
        for turn in turns.dropFirst(index + 1) {
            for item in turn.orderedItems {
                guard case .notice(_, let text, _) = item else { continue }
                let kind = ConversationNoticeClassifier.kind(of: text)
                if kind == .compacted || kind == .compactionCancelled { return true }
            }
        }
        return false
    }

    /// The glyph for a line this fold has already localized.
    static func style(forDisplayText text: String) -> ConversationNoticeStyle {
        if text == phrase(.compacting) { return .compacting }
        if text == phrase(.compacted) { return .compacted }
        let effortPrefix = formatPrefix(String(localized: "Reasoning set to %@"))
        if text.hasPrefix(effortPrefix) { return .effort }
        return .model
    }

    static func phrase(_ kind: ConversationNoticeKind) -> String? {
        switch kind {
        case .compacting:
            return String(localized: "Compacting history…")
        case .compacted:
            return String(localized: "History compacted")
        case .modelChanged(let model):
            return String(format: String(localized: "Switched to %@"), model)
        case .effortChanged(let effort):
            return String(format: String(localized: "Reasoning set to %@"), effortTitle(effort))
        case .modelAndEffortChanged(let model, let effort):
            return String(
                format: String(localized: "Switched to %@ · %@ reasoning"),
                model,
                effortTitle(effort),
            )
        case .compactionCancelled, .other:
            return nil
        }
    }

    static func effortTitle(_ token: String) -> String {
        switch ConversationNoticeClassifier.normalizedEffort(token) {
        case "off": String(localized: "Off")
        case "minimal": String(localized: "Minimal")
        case "low": String(localized: "Low")
        case "medium": String(localized: "Medium")
        case "high": String(localized: "High")
        case "max": String(localized: "Max")
        default: token
        }
    }

    private static func merge(
        _ older: ConversationNoticeKind,
        _ newer: ConversationNoticeKind,
    ) -> ConversationNoticeKind? {
        switch (older, newer) {
        case (.modelChanged(let model), .effortChanged(let effort)),
             (.effortChanged(let effort), .modelChanged(let model)):
            return .modelAndEffortChanged(model: model, effort: effort)
        case (.modelChanged, .modelChanged(let model)):
            return .modelChanged(model: model)
        case (.effortChanged, .effortChanged(let effort)):
            return .effortChanged(effort: effort)
        case (.modelAndEffortChanged(_, let effort), .modelChanged(let model)):
            return .modelAndEffortChanged(model: model, effort: effort)
        case (.modelAndEffortChanged(let model, _), .effortChanged(let effort)):
            return .modelAndEffortChanged(model: model, effort: effort)
        case (_, .modelAndEffortChanged(let model, let effort)):
            return .modelAndEffortChanged(model: model, effort: effort)
        default:
            return nil
        }
    }

    private static func alreadyShown(
        _ kind: ConversationNoticeKind,
        in known: [ConversationNoticeKind],
    ) -> Bool {
        switch kind {
        case .modelChanged(let model):
            return known.contains { candidate in
                switch candidate {
                case .modelChanged(let other): other == model
                case .modelAndEffortChanged(let other, _): other == model
                default: false
                }
            }
        case .effortChanged(let effort):
            return known.contains { candidate in
                switch candidate {
                case .effortChanged(let other): other == effort
                case .modelAndEffortChanged(_, let other): other == effort
                default: false
                }
            }
        case .modelAndEffortChanged(let model, let effort):
            if known.contains(where: { $0 == .modelAndEffortChanged(model: model, effort: effort) }) {
                return true
            }
            let hasModel = known.contains { candidate in
                switch candidate {
                case .modelChanged(let other): other == model
                case .modelAndEffortChanged(let other, _): other == model
                default: false
                }
            }
            let hasEffort = known.contains { candidate in
                switch candidate {
                case .effortChanged(let other): other == effort
                case .modelAndEffortChanged(_, let other): other == effort
                default: false
                }
            }
            return hasModel && hasEffort
        default:
            return known.contains(kind)
        }
    }

    private static func formatPrefix(_ format: String) -> String {
        guard let range = format.range(of: "%@") else { return format }
        return String(format[..<range.lowerBound])
    }
}
