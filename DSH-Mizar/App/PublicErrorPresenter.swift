//
//  PublicErrorPresenter.swift
//  DSH-Mizar
//
//  A short localised sentence for an operator. Full technical errors stay in the
//  structured activity log.
//

import Foundation
import MizarKit

@MainActor
enum PublicErrorPresenter {
    enum Context: String {
        case account
        case localAgent
        case workspace
        case branch
        case preview
        case server
        case subscription
        case connection
    }

    /// Preserve a short sentence that already reads like product copy. A raw
    /// platform error dump is replaced by the caller's localised fallback.
    static func message(
        from raw: String?,
        fallback: String,
        context: Context,
    ) -> String {
        guard let raw else { return fallback }
        let cleaned = ActivityLog.scrub(raw)
            .replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        let lower = cleaned.lowercased()
        let technical = lower.contains("error domain=")
            || lower.contains("userinfo=")
            || lower.contains(" nserror")
            || lower.contains("osstatus")
            || lower.contains("optional(")
            || lower.contains(" at /")
            || cleaned.count > 240
        guard !cleaned.isEmpty, !technical else {
            ActivityLog.shared.add(
                .app,
                "public error context=\(context.rawValue) unstructured text omitted",
            )
            return fallback
        }
        return cleaned
    }

    /// Keep stable identity facts in the structured log. The description, which
    /// may contain response bodies or paths, is not copied into a log line.
    static func message(
        for error: any Error,
        preferred: String? = nil,
        fallback: String,
        context: Context,
    ) -> String {
        record(error, context: context)
        let nsError = error as NSError
        return message(
            from: preferred
                ?? (error as? LocalizedError)?.errorDescription
                ?? nsError.localizedDescription,
            fallback: fallback,
            context: context,
        )
    }

    /// Keep stable identity facts without copying a free-form description into
    /// the public log record.
    static func record(_ error: any Error, context: Context) {
        let nsError = error as NSError
        var fields = [
            "context=\(context.rawValue)",
            "type=\(String(reflecting: type(of: error)))",
            "domain=\(nsError.domain)",
            "code=\(nsError.code)",
        ]
        if let account = error as? AccountError {
            fields.append("accountCode=\(account.code)")
            fields.append("status=\(account.status)")
        }
        if let mizar = error as? MizarError {
            fields.append("mizarCode=\(mizar.code)")
            fields.append("retryable=\(mizar.retryable)")
        }
        ActivityLog.shared.add(.app, "public error " + fields.joined(separator: " "))
    }
}
