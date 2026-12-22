//
//  ConversationNotice.swift
//  MizarKit
//
//  A few events about the conversation itself arrive as `notice` records.
//  The phone draws a centred rule for exactly four of them: compaction
//  starting, compaction finished, a model change, and a reasoning-effort
//  change. Everything else — synthetic messages, background jobs, subagent
//  settlements, working-directory notes — is classified and then dropped.
//

import Foundation

/// What a `notice` record is about.
public enum ConversationNoticeKind: Sendable, Equatable {
    /// Compaction is in flight. Drawn until a later result retires it.
    case compacting
    /// The host abandoned an in-flight compaction. Never drawn; it only
    /// retires an earlier ``compacting`` line.
    case compactionCancelled
    /// History was replaced by a summary.
    case compacted
    /// The session's model changed.
    case modelChanged(model: String)
    /// The session's reasoning effort changed.
    case effortChanged(effort: String)
    /// Model and reasoning effort changed together.
    case modelAndEffortChanged(model: String, effort: String)
    /// Anything the stream must not draw as a rule.
    case other

    /// The family used when neighbouring notices fold.
    public enum Category: Sendable, Equatable {
        case compaction
        case model
        case effort
        case other
    }

    public var category: Category {
        switch self {
        case .compacting, .compactionCancelled, .compacted:
            .compaction
        case .modelChanged, .modelAndEffortChanged:
            .model
        case .effortChanged:
            .effort
        case .other:
            .other
        }
    }
}

/// Classify the harness's notice text.
///
/// The host's projection keeps only `data.text`. These prefixes are the
/// stable part of the four rules the stream is allowed to draw. An
/// unrecognised text is ``ConversationNoticeKind/other`` and is not drawn.
public enum ConversationNoticeClassifier {
    /// A turn body is re-evaluated many times while the page lays out.
    /// Classification is a pile of substring scans; the text is the key.
    private final class CachedKind {
        let kind: ConversationNoticeKind
        init(_ kind: ConversationNoticeKind) { self.kind = kind }
    }

    nonisolated(unsafe) private static let cache: NSCache<NSString, CachedKind> = {
        let cache = NSCache<NSString, CachedKind>()
        cache.countLimit = 2048
        return cache
    }()

    public static func kind(of text: String) -> ConversationNoticeKind {
        let key = text as NSString
        if let cached = cache.object(forKey: key) { return cached.kind }
        let kind = classify(text)
        cache.setObject(CachedKind(kind), forKey: key)
        return kind
    }

    /// Drop a leading `provider/` segment and the quotes a sentence wraps
    /// around a model id. `opencode-go/deepseek-v4` becomes `deepseek-v4`.
    public static func cleanModelName(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`"))
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix(".") || text.hasSuffix(",") {
            text.removeLast()
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let parts = text.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: true)
        if parts.count == 2 {
            let rest = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            if !rest.isEmpty { return String(rest) }
        }
        return text
    }

    /// Canonical effort token. Unknown levels pass through trimmed.
    public static func normalizedEffort(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`"))
        let lower = text.lowercased()
        if let range = lower.range(of: "set to ") {
            text = String(text[range.upperBound...])
        } else if lower.hasPrefix("to ") {
            text = String(text.dropFirst(3))
        } else if lower.hasPrefix(":") {
            text = String(text.dropFirst(1))
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`"))
        while text.hasSuffix(".") || text.hasSuffix(",") {
            text.removeLast()
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch text.lowercased() {
        case "none", "off": return "off"
        case "minimal", "min": return "minimal"
        case "low": return "low"
        case "medium", "med": return "medium"
        case "high": return "high"
        case "xhigh", "x-high", "max": return "max"
        default: return text
        }
    }

    private static func classify(_ text: String) -> ConversationNoticeKind {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if let tagged = tagged(trimmed, lower: lower) { return tagged }
        if let compaction = compaction(lower) { return compaction }
        if let selection = selection(trimmed, lower: lower) { return selection }
        return .other
    }

    private static func tagged(_ trimmed: String, lower: String) -> ConversationNoticeKind? {
        if lower.hasPrefix("mizar:compaction-cancelled") { return .compactionCancelled }
        if lower.hasPrefix("mizar:compacting") { return .compacting }
        if lower.hasPrefix("mizar:compacted") { return .compacted }
        if lower.hasPrefix("mizar:model-effort:") {
            let payload = String(trimmed.dropFirst("mizar:model-effort:".count))
            let parts = payload.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
            let model = cleanModelName(String(parts.first ?? ""))
            guard !model.isEmpty else { return .other }
            let effort = normalizedEffort(parts.count > 1 ? String(parts[1]) : "")
            return .modelAndEffortChanged(model: model, effort: effort)
        }
        if lower.hasPrefix("mizar:model:") {
            let model = cleanModelName(String(trimmed.dropFirst("mizar:model:".count)))
            guard !model.isEmpty else { return .other }
            return .modelChanged(model: model)
        }
        if lower.hasPrefix("mizar:effort:") {
            let effort = normalizedEffort(String(trimmed.dropFirst("mizar:effort:".count)))
            guard !effort.isEmpty else { return .other }
            return .effortChanged(effort: effort)
        }
        return nil
    }

    private static func compaction(_ lower: String) -> ConversationNoticeKind? {
        if lower.contains("auto_compact_completed") { return .compacted }
        if lower.contains("compaction cancelled")
            || lower.contains("compaction canceled")
            || lower.contains("compaction failed")
            || lower.contains("compaction error") {
            return .compactionCancelled
        }
        if let status = token(after: "compaction:", in: lower) {
            switch status {
            case "failed", "error", "cancelled", "canceled":
                return .compactionCancelled
            case "running", "pending", "started", "in_progress":
                return .compacting
            case "completed", "done", "compaction":
                return .compacted
            default:
                break
            }
        }
        if lower.hasPrefix("compacting") || lower.contains(" compacting") {
            return .compacting
        }
        if lower.contains("context compacted") { return .compacted }
        if lower.contains("compacted") && lower.contains("history items") {
            return .compacted
        }
        return nil
    }

    private static func selection(_ trimmed: String, lower: String) -> ConversationNoticeKind? {
        if lower.hasPrefix("model:") {
            let payload = String(trimmed.dropFirst("model:".count))
            let model = modelPayload(payload)
            guard !model.isEmpty else { return nil }
            return .modelChanged(model: model)
        }
        if lower.contains("model switched to") || lower.contains("model changed to") {
            let marker = lower.contains("model switched to") ? "model switched to" : "model changed to"
            let name = capture(after: marker, in: trimmed)
            let model = cleanModelName(name)
            guard !model.isEmpty else { return nil }
            return .modelChanged(model: model)
        }
        if lower.contains("model-selection") && (lower.contains("switched") || lower.contains("changed")) {
            if let name = lastQuotedOrTrailingToken(in: trimmed) {
                let model = cleanModelName(name)
                if !model.isEmpty { return .modelChanged(model: model) }
            }
        }
        if lower.contains("reasoning effort") {
            let effort = normalizedEffort(capture(after: "reasoning effort", in: trimmed))
            guard !effort.isEmpty else { return nil }
            return .effortChanged(effort: effort)
        }
        return nil
    }

    /// `model: deepseek-v4`, `model: provider/model`, or a JSON object
    /// `{"providerID":"…","modelID":"…"}`.
    private static func modelPayload(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{"),
           let data = trimmed.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let modelID = (object["modelID"] as? String)
                ?? (object["modelId"] as? String)
                ?? (object["model"] as? String)
                ?? ""
            if !modelID.isEmpty { return cleanModelName(modelID) }
        }
        return cleanModelName(trimmed)
    }

    private static func token(after marker: String, in lower: String) -> String? {
        guard let range = lower.range(of: marker) else { return nil }
        let rest = lower[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = rest.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "." || $0 == ";" }).first else {
            return nil
        }
        let token = String(first)
        return token.isEmpty ? nil : token
    }

    private static func capture(after marker: String, in text: String) -> String {
        let lower = text.lowercased()
        guard let range = lower.range(of: marker) else { return "" }
        return String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The text inside the last pair of double quotes, else the last word.
    ///
    /// The end quote is found first. Searching forward from the last quote
    /// never finds a second one, so a `model-selection` sentence that names
    /// the model in quotes used to fall through to the trailing token.
    private static func lastQuotedOrTrailingToken(in text: String) -> String? {
        if let end = text.lastIndex(of: "\""),
           let start = text[..<end].lastIndex(of: "\""),
           text.index(after: start) < end {
            let slice = text[text.index(after: start)..<end]
            if !slice.isEmpty { return String(slice) }
        }
        return text.split(separator: " ").last.map(String.init)
    }
}
