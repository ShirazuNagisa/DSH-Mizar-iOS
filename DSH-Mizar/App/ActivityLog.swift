//
//  ActivityLog.swift
//  DSH-Mizar
//
//  What this app has been doing, kept so it can be handed over.
//
//  Two destinations, and both are needed. `os.Logger` is what a developer looks
//  at while the phone is plugged in -- free when nobody is streaming, structured,
//  and visible in Console.app next to everything else the system is saying. The
//  ring buffer is what the operator can *send*: a device log needs a computer, a cable
//  and a person who knows `log collect`, and the report that matters arrives as
//  "here is the zip" from somebody who has none of those.
//
//  The buffer is bounded because this is a phone. A fortnight of uptime with a
//  request log is a few thousand lines; keeping all of it would grow without
//  limit in a process that is suspended and resumed rather than restarted, so the
//  oldest records are dropped and the newest are what a report contains. The
//  export header says how many there are, so nobody has to guess whether they
//  are looking at everything.
//
//  Nothing here writes a credential. The scrubber in `MizarKit` is the second
//  line of defence for the archive; the first is that the token is never passed
//  to a log line in the first place -- the device token is recorded as "present,
//  64 characters" and never as itself.
//

import Foundation
import MizarKit
import os
import Security

/// One account failure chain that can be quoted in a report.
struct ActivityDiagnostic: Identifiable, Equatable, Sendable {
    let id: String
    let stage: String
    let code: String
    let status: Int
    let retryCount: Int
}

private struct PersistedActivityRecords: Codable, Sendable {
    var records: [LogRecord]
}

/// Serial disk writer for ordinary records. Diagnostics use their own tiny,
/// synchronously written journal so a quoted identifier survives an immediate
/// relaunch without forcing every normal log line through a full-file write.
private actor ActivityLogRecordWriter {
    let storageURL: URL

    init(storageURL: URL) {
        self.storageURL = storageURL
    }

    func write(_ records: [LogRecord]) {
        do {
            let directory = storageURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
            )
            let data = try JSONEncoder().encode(PersistedActivityRecords(records: records))
            try data.write(to: storageURL, options: .atomic)
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: storageURL.path,
            )
        } catch {
            // The current-process records and os.Logger remain available.
        }
    }
}

/// The app's activity log.
@MainActor
final class ActivityLog {
    /// The log the app writes to.
    static let shared = ActivityLog()

    /// How many records are kept. See the note above about why it is bounded.
    static let defaultLimit = 4000

    /// The records, oldest first.
    private(set) var records: [LogRecord] = []

    private let limit: Int
    private let storageURL: URL?
    private let diagnosticURL: URL?
    private let recordWriter: ActivityLogRecordWriter?
    private let logger = Logger(subsystem: "me.shirazu.dshmizar", category: "app")
    private var activeDiagnostic: PersistedDiagnostic?
    private var pendingWrite: Task<Void, Never>?

    private struct PersistedDiagnostic: Codable, Equatable {
        var id: String
        var fingerprint: String
        var stage: String
        var code: String
        var status: Int
        var retryable: Bool
        var retryCount: Int
        var detail: String
        var at: Date
    }

    /// - Parameters:
    ///   - limit: how many records to keep.
    ///   - storageURL: the durable record file. `nil` keeps a test log in memory.
    init(limit: Int = ActivityLog.defaultLimit, storageURL: URL? = ActivityLog.defaultStorageURL) {
        self.limit = max(1, limit)
        self.storageURL = storageURL
        self.diagnosticURL = storageURL?
            .deletingLastPathComponent()
            .appending(path: "active-diagnostic.json")
        self.recordWriter = storageURL.map(ActivityLogRecordWriter.init(storageURL:))
        load()
    }

    /// Write one record.
    ///
    /// - Parameters:
    ///   - category: what kind of thing happened.
    ///   - message: what happened, written for a person reading a file later.
    ///   - request: the call it is about, when it is about one.
    func add(_ category: LogRecord.Category, _ message: String, request: RequestDetail? = nil) {
        let cleaned = Self.scrub(message)
        records.append(LogRecord(
            category: category,
            message: cleaned,
            request: request.map(Self.sanitized),
        ))
        if records.count > limit {
            records.removeFirst(records.count - limit)
        }
        scheduleRecordWrite()
        // The message goes to the device log as it is. It is the app's own text
        // and the app never puts a token in it; the alternative -- redacting
        // every interpolation -- makes the one log a developer reads while
        // debugging unreadable, which is how a logging system gets abandoned.
        //
        // `info` rather than `debug`, and that is the difference between a mirror
        // somebody can read and one they cannot: debug-level messages are not
        // kept, so `log show` on a simulator prints nothing at all for them --
        // measured, not assumed. `info` is in memory for the life of the log and
        // in Console.app with no flags.
        logger.info("[\(category.rawValue, privacy: .public)] \(cleaned, privacy: .public)")
        #if DEBUG
        // The device console (`devicectl ... --console`) is the only channel a
        // cable-attached test has while no one is watching Console.app. os_log
        // alone is invisible there, and "the route was never attempted" is
        // exactly the kind of fact that has to be readable at the moment it
        // happens.
        print("[\(category.rawValue)] \(cleaned)")
        #endif
    }

    /// Record an account failure and return the identifier a person can quote.
    ///
    /// A repeated failure with the same stage, public code and HTTP status is
    /// the same chain. It keeps its identifier and increments the retry count;
    /// a success ends the chain, and a later failure starts a new one.
    func beginDiagnostic(
        stage: String,
        code: String,
        status: Int,
        retryable: Bool,
        detail: String,
    ) -> ActivityDiagnostic {
        let safeStage = Self.stableSymbol(stage) ?? "unknown"
        let safeCode = Self.stableCode(code) ?? "UNKNOWN"
        let fingerprint = "\(safeStage)|\(safeCode)|\(status)"
        let retryCount: Int
        if let activeDiagnostic, activeDiagnostic.fingerprint == fingerprint {
            retryCount = activeDiagnostic.retryCount + 1
        } else {
            retryCount = 1
        }
        let id = activeDiagnostic?.fingerprint == fingerprint
            ? activeDiagnostic?.id ?? Self.makeDiagnosticID()
            : Self.makeDiagnosticID()
        let state = PersistedDiagnostic(
            id: id,
            fingerprint: fingerprint,
            stage: safeStage,
            code: safeCode,
            status: status,
            retryable: retryable,
            retryCount: retryCount,
            detail: Self.safeDetail(detail),
            at: Date(),
        )
        activeDiagnostic = state
        persistDiagnostic()
        add(
            .app,
            Self.diagnosticMessage(state),
        )
        return ActivityDiagnostic(
            id: id,
            stage: safeStage,
            code: safeCode,
            status: status,
            retryCount: retryCount,
        )
    }

    /// Close the active failure chain after a later success.
    func endDiagnostic(stage: String? = nil) {
        guard let activeDiagnostic else { return }
        guard stage == nil || stage == activeDiagnostic.stage else { return }
        self.activeDiagnostic = nil
        persistDiagnostic()
    }

    /// Await the current bounded snapshot being written. Export reads the
    /// in-memory snapshot, while tests and callers that need the next process to
    /// see ordinary records use this before relaunching.
    func flush() async {
        pendingWrite?.cancel()
        pendingWrite = nil
        guard let recordWriter else { return }
        await recordWriter.write(records)
    }

    /// How many records are held.
    var count: Int { records.count }

    /// Forget everything, for a fresh start after unpairing.
    func clear() {
        records.removeAll()
        activeDiagnostic = nil
        persistDiagnostic()
        scheduleRecordWrite()
    }

    /// Remove personal data and credentials before anything reaches disk or the
    /// archive. `LogScrubber` covers credential shapes. The patterns here add
    /// email addresses and filesystem paths, which account errors can echo.
    nonisolated static func scrub(_ text: String) -> String {
        var output = LogScrubber.redact(text)
        output = replacing(
            #"(?i)[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#,
            with: "<redacted-email>",
            in: output,
        )
        output = replacing(
            #"(?:/Users|/private|/var/folders|/tmp)/[^\s"'<>]+"#,
            with: "<redacted-path>",
            in: output,
        )
        output = replacing(
            #"\b[A-Za-z]:\\[^\s"'<>]+"#,
            with: "<redacted-path>",
            in: output,
        )
        output = replacing(
            #"(?i:(?:password|passwd|pin|verificationCode|oneTimeCode|attachment|prompt|content)\s*[:=]\s*)[^\s,;"'}]+"#,
            with: "<redacted-sensitive-value>",
            in: output,
        )
        return output
    }

    private nonisolated static func replacing(
        _ pattern: String,
        with replacement: String,
        in text: String,
    ) -> String {
        guard let expression = try? NSRegularExpression(pattern: pattern) else {
            return text
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return expression.stringByReplacingMatches(
            in: text,
            range: range,
            withTemplate: replacement,
        )
    }

    /// Request details use a field whitelist. In particular, an error message
    /// from the network or a host is not written back at all unless it can be
    /// reduced to a known failure class.
    private static func sanitized(_ request: RequestDetail) -> RequestDetail {
        RequestDetail(
            method: stableSymbol(request.method) ?? "unknown",
            arguments: request.arguments.compactMap(stableSymbol).sorted(),
            durationMs: request.durationMs,
            outcome: request.outcome,
            errorCode: request.errorCode.flatMap(stableCode),
            errorMessage: request.errorMessage.flatMap(safeRequestError),
        )
    }

    private static func stableSymbol(_ text: String) -> String? {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let expression = try? NSRegularExpression(
            pattern: #"^[A-Za-z][A-Za-z0-9_.-]{0,63}$"#,
        ), expression.firstMatch(in: text, range: range) != nil else {
            return nil
        }
        return text
    }

    /// Error codes are identifiers published by the protocol, not arbitrary
    /// bearer-like strings. Keep uppercase protocol codes while refusing
    /// credential prefixes and mixed-case credential-shaped values.
    private static func stableCode(_ text: String) -> String? {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let expression = try? NSRegularExpression(
            pattern: #"^[A-Z][A-Z0-9_-]{1,63}$"#,
        ), expression.firstMatch(in: text, range: range) != nil else {
            return nil
        }
        let lower = text.lowercased()
        guard !lower.hasPrefix("mz_"),
              !lower.hasPrefix("eyj"),
              !lower.hasPrefix("bearer")
        else {
            return nil
        }
        return text
    }

    /// Keep coarse, stable failure classes. The original sentence may contain a
    /// prompt, response, email, token or echoed request body, so unknown text is
    /// omitted rather than partially scrubbed.
    private static func safeRequestError(_ text: String) -> String? {
        if let status = firstCapture(#"\bHTTP\s+([1-5][0-9]{2})\b"#, in: text) {
            return "HTTP \(status)"
        }
        let lowered = text.lowercased()
        if lowered.contains("timed out") || lowered.contains("timeout") {
            return "timeout"
        }
        if lowered.contains("cancel") {
            return "cancelled"
        }
        if lowered.contains("unauthorized") || lowered.contains("authentication") {
            return "authentication"
        }
        if lowered.contains("forbidden") {
            return "forbidden"
        }
        if lowered.contains("not found") {
            return "not found"
        }
        if lowered.contains("not implemented") || lowered.contains("method not found") {
            return "not implemented"
        }
        if lowered.contains("rate limit") {
            return "rate limited"
        }
        if lowered.contains("offline")
            || lowered.contains("network")
            || lowered.contains("connection")
            || lowered.contains("socket") {
            return "connection"
        }
        return "<omitted: unstructured error text>"
    }

    private static func firstCapture(_ pattern: String, in text: String) -> String? {
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(
                in: text,
                range: NSRange(text.startIndex..<text.endIndex, in: text),
              ),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text)
        else {
            return nil
        }
        return String(text[range])
    }

    /// Diagnostic detail is built by `AccountController` from type, domain and
    /// numeric code fields. Cap it anyway so a future caller cannot turn the
    /// small durable record into an unbounded error transcript.
    private static func safeDetail(_ text: String) -> String {
        let cleaned = scrub(text)
        guard cleaned.count <= 240 else {
            return "<omitted: diagnostic detail exceeded limit>"
        }
        return cleaned
    }

    private static func diagnosticMessage(_ diagnostic: PersistedDiagnostic) -> String {
        "account \(diagnostic.stage): \(diagnostic.code), HTTP \(diagnostic.status), "
            + "retryable \(diagnostic.retryable), attempt \(diagnostic.retryCount), "
            + "diagnostic \(diagnostic.id); \(diagnostic.detail)"
    }

    private static var defaultStorageURL: URL? {
        guard let directory = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
        ).first else {
            return nil
        }
        return directory
            .appending(path: "DSH-Mizar", directoryHint: .isDirectory)
            .appending(path: "activity-log.json")
    }

    private func load() {
        guard let storageURL,
              let data = try? Data(contentsOf: storageURL),
              let stored = try? JSONDecoder().decode(PersistedActivityRecords.self, from: data)
        else {
            loadDiagnostic()
            return
        }
        records = Array(stored.records.suffix(limit)).map {
            LogRecord(
                at: $0.at,
                category: $0.category,
                message: Self.scrub($0.message),
                request: $0.request.map(Self.sanitized),
            )
        }
        loadDiagnostic()
    }

    private func loadDiagnostic() {
        guard let diagnosticURL,
              let data = try? Data(contentsOf: diagnosticURL)
        else {
            return
        }
        guard let stored = try? JSONDecoder().decode(PersistedDiagnostic.self, from: data) else {
            return
        }
        activeDiagnostic = stored
        if !records.contains(where: { $0.message.contains(stored.id) }) {
            records.append(LogRecord(
                at: stored.at,
                category: .app,
                message: Self.diagnosticMessage(stored),
            ))
            if records.count > limit {
                records.removeFirst(records.count - limit)
            }
        }
    }

    /// The active diagnostic is under a kilobyte. Write it synchronously with
    /// `Data.WritingOptions.atomic`; this is the path that keeps an immediate
    /// relaunch recoverable. Ordinary records take the serial batched path.
    private func persistDiagnostic() {
        guard let diagnosticURL else { return }
        do {
            let directory = diagnosticURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
            )
            if let activeDiagnostic {
                let data = try JSONEncoder().encode(activeDiagnostic)
                try data.write(to: diagnosticURL, options: .atomic)
                try? FileManager.default.setAttributes(
                    [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                    ofItemAtPath: diagnosticURL.path,
                )
            } else if FileManager.default.fileExists(atPath: diagnosticURL.path) {
                try FileManager.default.removeItem(at: diagnosticURL)
            }
        } catch {
            // The in-memory identifier remains usable for this process.
        }
    }

    /// Debounce ordinary records behind one serial writer. The snapshot is
    /// bounded to `limit`, and a newer snapshot cancels an unstarted older one.
    private func scheduleRecordWrite() {
        guard let recordWriter else { return }
        pendingWrite?.cancel()
        let snapshot = records
        pendingWrite = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await recordWriter.write(snapshot)
        }
    }

    private static func makeDiagnosticID(now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd"
        var bytes = [UInt8](repeating: 0, count: 4)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            bytes = withUnsafeBytes(of: UUID().uuid) { Array($0.prefix(bytes.count)) }
        }
        let suffix = bytes.map { String(format: "%02X", $0) }.joined()
        return "MZ-\(formatter.string(from: now))-\(suffix)"
    }
}
