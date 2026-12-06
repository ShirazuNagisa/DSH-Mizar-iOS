//
//  AccountDiagnosticsTests.swift
//  DSH-MizarTests
//
//  Account failures are shown by kind and kept as one scrubbed diagnostic
//  chain, including across a process restart.
//

import Foundation
import MizarKit
import Testing
@testable import DSH_Mizar

@MainActor
struct AccountDiagnosticsTests {
    @Test("account diagnostics reuse one id, survive reload, and close on success")
    func diagnosticChain() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "account-diagnostics-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storageURL = directory.appending(path: "log.json")

        let firstLog = ActivityLog(limit: 20, storageURL: storageURL)
        let first = firstLog.beginDiagnostic(
            stage: AccountOperation.login.rawValue,
            code: AccountErrorCode.unauthenticated,
            status: 401,
            retryable: false,
            detail: "UNAUTHENTICATED",
        )
        let repeated = firstLog.beginDiagnostic(
            stage: AccountOperation.login.rawValue,
            code: AccountErrorCode.unauthenticated,
            status: 401,
            retryable: false,
            detail: "UNAUTHENTICATED",
        )
        #expect(first.id == repeated.id)
        #expect(repeated.retryCount == 2)

        let restoredLog = ActivityLog(limit: 20, storageURL: storageURL)
        #expect(restoredLog.records.contains { $0.message.contains(first.id) })
        await firstLog.flush()
        let afterRestart = restoredLog.beginDiagnostic(
            stage: AccountOperation.login.rawValue,
            code: AccountErrorCode.unauthenticated,
            status: 401,
            retryable: false,
            detail: "UNAUTHENTICATED",
        )
        #expect(afterRestart.id == first.id)
        #expect(afterRestart.retryCount == 3)

        restoredLog.endDiagnostic(stage: AccountOperation.login.rawValue)
        let newChain = restoredLog.beginDiagnostic(
            stage: AccountOperation.login.rawValue,
            code: AccountErrorCode.unauthenticated,
            status: 401,
            retryable: false,
            detail: "UNAUTHENTICATED",
        )
        #expect(newChain.id != first.id)
        #expect(newChain.id.hasPrefix("MZ-"))
        await restoredLog.flush()
    }

    @Test("activity text is scrubbed before it is stored")
    func scrub() {
        let stored = "alice@example.com password=hunter2 /Users/alice/private/file "
            + "Bearer abcdefghijklmnop mz_secretvalue"
        let cleaned = ActivityLog.scrub(stored)
        #expect(!cleaned.contains("alice@example.com"))
        #expect(!cleaned.contains("hunter2"))
        #expect(!cleaned.contains("/Users/alice"))
        #expect(!cleaned.contains("abcdefghijklmnop"))
        #expect(!cleaned.contains("mz_secretvalue"))
        #expect(cleaned.contains("<redacted-email>"))
        #expect(cleaned.contains("<redacted-path>"))
    }

    @Test("structured request errors keep only a stable category and survive reload")
    func structuredRequestSanitization() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "account-request-log-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storageURL = directory.appending(path: "log.json")

        let log = ActivityLog(limit: 20, storageURL: storageURL)
        log.add(
            .request,
            "request failed",
            request: RequestDetail(
                method: "session.prompt",
                arguments: ["text", "password=leaked"],
                durationMs: 18,
                outcome: .failed,
                errorCode: "mz_secret-token",
                errorMessage: "The API echoed this private response body and token=secret",
            ),
        )

        let stored = try #require(log.records.last?.request)
        #expect(stored.method == "session.prompt")
        #expect(stored.arguments == ["text"])
        #expect(stored.errorCode == nil)
        #expect(stored.errorMessage == "<omitted: unstructured error text>")

        await log.flush()
        let restored = ActivityLog(limit: 20, storageURL: storageURL)
        let restoredRequest = try #require(restored.records.last?.request)
        #expect(restoredRequest == stored)

        restored.add(
            .request,
            "stable protocol refusal",
            request: RequestDetail(
                method: "file.read",
                outcome: .failed,
                errorCode: "FILE_UNKNOWN",
                errorMessage: "not found",
            ),
        )
        let stable = try #require(restored.records.last?.request)
        #expect(stable.errorCode == "FILE_UNKNOWN")
    }

    @Test("login credentials and an expired session are presented separately")
    func errorContexts() throws {
        let controller = AccountController(
            store: InMemoryAccountStore(),
            client: AccountClient(baseURL: try #require(URL(string: "https://example.invalid/account/v1"))),
            log: ActivityLog(storageURL: nil),
        )
        let unauthorized = AccountError(
            code: AccountErrorCode.unauthenticated,
            status: 401,
            message: "Unauthorized",
        )
        let credentials = controller.message(for: unauthorized, stage: .login)
        let expired = controller.message(for: unauthorized, stage: .sessionRefresh)
        #expect(credentials == String(localized: "The username, email, or password is incorrect."))
        #expect(expired == String(localized: "Your session expired. Sign in again."))
        #expect(credentials != expired)
    }
}
