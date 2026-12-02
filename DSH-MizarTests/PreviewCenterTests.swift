//
//  PreviewCenterTests.swift
//  DSH-MizarTests
//
//  The preview sheet's fence: a read that no longer owns the screen may not
//  write to it.
//
//  Every one of these is a bug that was possible before the request id and the
//  host id joined the guard: a file pressed and closed showed up a second later
//  over the conversation, the first of two quickly-tapped files replaced the
//  second when its `file.stat` came back, and a computer switch let the previous
//  computer's cached copy into the new one's sheet.
//

import Foundation
import MizarKit
import Testing
@testable import DSH_Mizar

/// A host that answers `file.stat` and `file.read`, and can be made to answer
/// slowly so a test can close the sheet in between.
private actor FakeFileHost {
    private var suspended: CheckedContinuation<Void, Never>?
    private(set) var statCount = 0
    private(set) var readCount = 0
    /// When true the next stat waits for ``release()``.
    var stallNextStat = false
    /// Which host this answers for, so a test can prove the old reader is not
    /// called after a switch.
    var name = "h1"

    func handle(_ method: String, _ payload: JSONValue) async throws -> JSONValue? {
        switch method {
        case "file.stat":
            statCount += 1
            if stallNextStat {
                stallNextStat = false
                await withCheckedContinuation { self.suspended = $0 }
            }
            let path = payload["path"]?.stringValue ?? "file.md"
            return .object([
                "path": .string(path),
                "name": .string((path as NSString).lastPathComponent),
                "byteSize": .number(Double(data.count)),
                "modifiedAt": .number(1_000),
                "mediaType": .string("text/markdown"),
                "previewable": .bool(true),
            ])
        case "file.read":
            readCount += 1
            let offset = Int(payload["offset"]?.numberValue ?? 0)
            let slice = data.suffix(from: min(offset, data.count))
            return .object([
                "offset": .number(Double(offset)),
                "length": .number(Double(slice.count)),
                "byteSize": .number(Double(data.count)),
                "data": .string(Data(slice).base64EncodedString()),
                "eof": .bool(true),
            ])
        default:
            throw MizarError(code: "NOT_IMPLEMENTED", message: method)
        }
    }

    func setStall(_ value: Bool) { stallNextStat = value }

    func release() {
        suspended?.resume()
        suspended = nil
    }

    private var data: Data { Data("# hello\n".utf8) }
}

@MainActor
@Suite("Preview sheet fence", .serialized)
struct PreviewCenterTests {
    init() {
        // A preview test must not read the previous run's cache: the cached copy
        // is exactly what makes a "read it again" assertion pass for the wrong
        // reason.
        PreviewStore.wipe()
    }

    /// Wait for the centre's background read to settle, without a fixed sleep.
    private func settle(_ centre: PreviewCenter, until condition: () -> Bool) async {
        for _ in 0..<200 {
            if condition() { return }
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func closingWhileTheStatIsInFlightLeavesNothingOnScreen() async {
        let host = FakeFileHost()
        let centre = PreviewCenter()
        centre.attach(hostId: "h1") { method, payload in
            try await host.handle(method, payload)
        }
        await host.setStall(true)
        centre.present(DeliveredFile(path: "notes.md"), sessionId: "s1")
        #expect(centre.state == .loading(progress: nil))
        let id = centre.presented?.id
        centre.dismiss(requestId: id)
        await host.release()
        await settle(centre) { centre.state == .empty }
        #expect(centre.state == .empty)
        #expect(centre.presented == nil)
    }

    @Test func theFirstOfTwoQuickTapsCannotReplaceTheSecond() async {
        let host = FakeFileHost()
        let centre = PreviewCenter()
        centre.attach(hostId: "h1") { method, payload in
            try await host.handle(method, payload)
        }
        await host.setStall(true)
        centre.present(DeliveredFile(path: "a.md"), sessionId: "s1")
        let first = centre.presented?.id
        centre.present(DeliveredFile(path: "b.md"), sessionId: "s1")
        #expect(centre.presented?.id != first)
        await host.release()
        await settle(centre) {
            if case .ready = centre.state { return true }
            if case .failed = centre.state { return true }
            return false
        }
        #expect(centre.current?.name == "b.md")
        if case .failed(let reason) = centre.state {
            Issue.record("the second file should be ready, not failed: \(reason)")
        }
    }

    @Test func aHostSwitchClearsTheSheetAndRefusesTheOldAnswer() async {
        let host = FakeFileHost()
        let centre = PreviewCenter()
        centre.attach(hostId: "h1") { method, payload in
            try await host.handle(method, payload)
        }
        await host.setStall(true)
        centre.present(DeliveredFile(path: "notes.md"), sessionId: "s1")
        #expect(centre.presented != nil)
        // A different computer: everything in flight is invalidated before the
        // reader is replaced.
        centre.attach(hostId: "h2") { method, payload in
            try await host.handle(method, payload)
        }
        #expect(centre.presented == nil)
        #expect(centre.state == .empty)
        await host.release()
        await settle(centre) { centre.state != .empty }
        #expect(centre.state == .empty)
    }

    @Test func anOlderDismissalDoesNotCloseTheNewerFile() {
        let host = FakeFileHost()
        let centre = PreviewCenter()
        centre.attach(hostId: "h1") { method, payload in
            try await host.handle(method, payload)
        }
        centre.present(DeliveredFile(path: "a.md"), sessionId: "s1")
        let first = centre.presented?.id
        centre.present(DeliveredFile(path: "b.md"), sessionId: "s1")
        let second = centre.presented?.id
        // The system swipe that belongs to the first sheet finishes late.
        centre.dismiss(requestId: first)
        #expect(centre.presented?.id == second)
        centre.dismiss(requestId: second)
        #expect(centre.presented == nil)
    }

    @Test func aSecondOpenReadsAgainButDoesNotDownloadWhatItHas() async {
        let host = FakeFileHost()
        let centre = PreviewCenter()
        centre.attach(hostId: "h1") { method, payload in
            try await host.handle(method, payload)
        }
        centre.present(DeliveredFile(path: "notes.md"), sessionId: "s1")
        await settle(centre) {
            if case .ready = centre.state { return true }
            return false
        }
        let firstReads = await host.readCount
        let firstStats = await host.statCount
        centre.dismiss(requestId: centre.presented?.id)
        #expect(centre.state == .empty)
        centre.present(DeliveredFile(path: "notes.md"), sessionId: "s1")
        await settle(centre) {
            if case .ready = centre.state { return true }
            return false
        }
        // A second look asks the host whether the file is still current (one
        // more stat) and answers from the cache (no more reads).
        #expect(await host.statCount == firstStats + 1)
        #expect(await host.readCount == firstReads)
        #expect(centre.cacheFiles >= 1)
    }

    @Test func aFileWithNoViewerIsUnsupportedWithoutARequest() {
        let host = FakeFileHost()
        let centre = PreviewCenter()
        centre.attach(hostId: "h1") { method, payload in
            try await host.handle(method, payload)
        }
        centre.present(DeliveredFile(path: "archive.zip"), sessionId: "s1")
        #expect(centre.state == .unsupported)
    }
}

/// Small helpers the fake host needs from the payload.
private extension JSONValue {
    var numberValue: Double? {
        if case .number(let value) = self { return value }
        return nil
    }
}
