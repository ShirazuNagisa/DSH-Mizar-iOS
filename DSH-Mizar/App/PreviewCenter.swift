//
//  PreviewCenter.swift
//  DSH-Mizar
//
//  What the preview sheet is showing, and how a file gets there.
//
//  Two kinds of state live here, and keeping them apart is the whole point of
//  this file:
//
//    * **The modal request.** One file, one request id, one host and one
//      session. It is created by a tap and cleared by the close button, a
//      system swipe, or the conversation going away. While it is nil nothing is
//      presented and no late answer may put anything on screen.
//    * **The cache.** Files already read, which outlive every request. Closing
//      the sheet keeps them; the settings screen is the only thing that clears
//      them.
//
//  The trip itself: the file lives on the computer, so the phone has to learn
//  whether it may read it and what it is (`file.stat`), reuse the copy it already
//  has when that copy is current, otherwise read it in slices and keep it, and
//  finally hand a *local* URL to a viewer.
//
//  Every one of those steps is an `await`, and the operator can close the sheet,
//  open another file, or switch computers while one is in flight. So each read
//  carries a ``Fence`` -- request id, generation, host id, session id -- and
//  re-checks it after every `await` before writing *anything* the screen can see.
//  A fence is cheap; a stale frame landing on a new file is not.
//

import Foundation
import MizarKit
import SwiftUI

/// One presented file, with the identity it was opened for.
///
/// `id` is the request id, not the file's: opening the same file twice is two
/// requests, and the older one's late answers must not be mistaken for the newer
/// one's.
struct PreviewRequest: Identifiable, Equatable {
    let id: Int
    let hostId: String
    let sessionId: String
    let target: PreviewTarget
}

/// The preview sheet's state, and the cache behind it.
@MainActor
@Observable
final class PreviewCenter {
    /// What the sheet draws.
    enum State: Equatable {
        /// Nothing is presented.
        case empty
        /// Reading it now. `nil` progress is "we do not know how big it is yet".
        case loading(progress: Double?)
        /// A local file to draw, and whether it is being shown without the
        /// computer confirming it is still current.
        case ready(url: URL, unconfirmed: Bool)
        /// A file the app has no viewer for.
        case unsupported
        /// Something went wrong, said in a sentence the operator can act on.
        case failed(String)
    }

    private(set) var state: State = .empty
    /// The file the sheet is about, when one is presented.
    private(set) var presented: PreviewRequest?
    /// Bytes the cache holds, for the settings screen.
    private(set) var cacheBytes = 0
    /// Files the cache holds.
    private(set) var cacheFiles = 0
    /// Bumped after a history or cache change the files page should redraw.
    ///
    /// The page's `.task` reads this. It moves only after the store has
    /// finished the write, on the main actor.
    private(set) var historyRevision: Int = 0

    /// The file the sheet is about, whether or not it is on screen yet.
    var current: PreviewTarget? { presented?.target }

    /// How to reach the computer. Set once the shell knows which computer it is.
    @ObservationIgnored private var reader: FileReader?
    @ObservationIgnored private var hostId = ""
    @ObservationIgnored private var cache = FilePreviewCache()
    @ObservationIgnored private var history = PreviewHistoryStore()
    /// Bumped by every request, every dismissal and every host change. A read
    /// whose generation is no longer the current one owns nothing on screen.
    @ObservationIgnored private var generation = 0
    /// Monotonic, so two requests for the same file are still two requests.
    @ObservationIgnored private var requestCounter = 0
    @ObservationIgnored private var loading: Task<Void, Never>?

    init() {
        #if DEBUG
        // A test that asserts on what a *first* look does has to say it wants a
        // first look. The cache is meant to survive relaunches and, in the
        // simulator, reinstalls of the same bundle -- which makes a UI test lie
        // about exactly the thing it is measuring: one run's downloaded file
        // answered the next run's open, and "the sheet starts closed" found a
        // document from the previous test.
        if ProcessInfo.processInfo.arguments.contains("-mizarFreshPreviews") {
            PreviewStore.wipe()
        }
        #endif
    }

    // MARK: - Wiring

    /// Point the centre at the computer the shell is talking to.
    ///
    /// A *different* computer invalidates everything: the reader closure
    /// captures the old connection, and a request opened against the old host
    /// must not be answered with the new one's files. Invalidating before the
    /// reader is replaced is what stops a late `file.stat` from the old path
    /// being delivered to the new host.
    ///
    /// - Parameters:
    ///   - hostId: the computer's id, which scopes the cache.
    ///   - call: how to dispatch one bridge method.
    func attach(hostId: String, call: @escaping FileReader.Call) {
        if self.hostId != hostId {
            presented = nil
            state = .empty
            loading?.cancel()
            loading = nil
            generation &+= 1
        }
        self.hostId = hostId
        reader = FileReader(call: call)
    }

    // MARK: - Presenting

    /// Present a file. The only way a sheet ever opens.
    ///
    /// - Parameters:
    ///   - file: the file the operator tapped.
    ///   - sessionId: the conversation it was delivered in.
    func present(_ file: DeliveredFile, sessionId: String) {
        guard !sessionId.isEmpty else { return }
        requestCounter &+= 1
        generation &+= 1
        let target = PreviewTarget(sessionId: sessionId, hostId: hostId, file: file)
        let request = PreviewRequest(
            id: requestCounter,
            hostId: hostId,
            sessionId: sessionId,
            target: target,
        )
        presented = request
        let store = history
        Task { @MainActor in
            await store.remember(target)
            historyRevision &+= 1
        }
        load(request)
    }

    /// Present a file that already lives in this phone's own storage.
    ///
    /// No host request is made: the local copy is the file. The generation and
    /// request id still advance so any remote read that was in flight cannot
    /// write over this sheet. Dismissing only clears presentation state and
    /// never deletes the file, which belongs to ``SentMediaStore``.
    ///
    /// - Parameters:
    ///   - url: the local file URL to show.
    ///   - name: the display name used to choose a viewer.
    ///   - sessionId: the conversation the media belongs to.
    func presentLocalFile(url: URL, name: String, sessionId: String) {
        requestCounter &+= 1
        generation &+= 1
        loading?.cancel()
        loading = nil
        guard FileManager.default.fileExists(atPath: url.path) else {
            presented = nil
            state = .failed(String(localized: "The file is no longer on this phone."))
            return
        }
        let displayName = name.isEmpty ? url.lastPathComponent : name
        let localHostId = hostId.isEmpty ? "local" : hostId
        let target = PreviewTarget(
            sessionId: sessionId,
            hostId: localHostId,
            file: DeliveredFile(path: displayName),
        )
        presented = PreviewRequest(
            id: requestCounter,
            hostId: localHostId,
            sessionId: sessionId,
            target: target,
        )
        state = PreviewKind(fileName: displayName).isPreviewable
            ? .ready(url: url, unconfirmed: false)
            : .unsupported
        // A picture or file the operator sent is not a file they previewed.
        // Preview history stays limited to opens of the computer's files.
    }

    /// Close the sheet, whichever way it was closed.
    ///
    /// Idempotent, and scoped to one request: a system swipe that finishes after
    /// a newer file was presented must not close the newer one.
    ///
    /// - Parameter requestId: the request being dismissed, or `nil` to close
    ///   whatever is presented.
    func dismiss(requestId: Int? = nil) {
        if let requestId, presented?.id != requestId { return }
        presented = nil
        loading?.cancel()
        loading = nil
        generation &+= 1
        state = .empty
        // The cache and the history stay: closing a window is not clearing a
        // cache. `clearCache` is the only thing that deletes files.
    }

    /// Try the same file again, after a failure the operator can fix.
    func retry() {
        guard let presented else { return }
        load(presented)
    }

    /// The session's preview history, newest first.
    func historyItems(for sessionId: String) async -> [PreviewHistoryItem] {
        await history.list(for: sessionId)
    }

    /// Which of these history rows still have bytes in ``FilePreviewCache``.
    func cachedItemIds(for items: [PreviewHistoryItem]) async -> Set<String> {
        var cached: Set<String> = []
        for item in items {
            if await cache.cached(item.target.cacheKey) != nil {
                cached.insert(item.id)
            }
        }
        return cached
    }

    /// Drop one history row. Cached bytes stay.
    func removeHistoryItem(id: String, sessionId: String) async {
        await history.remove(id: id, in: sessionId)
        historyRevision &+= 1
    }

    /// Drop one session's history list. Cached bytes stay.
    func clearHistory(for sessionId: String) async {
        await history.clear(sessionId: sessionId)
        historyRevision &+= 1
    }

    // MARK: - The fence

    /// What one read was started for.
    ///
    /// All four fields, not just the generation: a generation alone would make
    /// the code depend on every path remembering to bump it, and the host and
    /// session are the two facts the request is *about*.
    private struct Fence: Equatable {
        let requestId: Int
        let generation: Int
        let hostId: String
        let sessionId: String
    }

    /// Whether a read still owns the screen.
    private func isCurrent(_ fence: Fence) -> Bool {
        fence.generation == generation
            && fence.hostId == hostId
            && presented?.id == fence.requestId
            && presented?.sessionId == fence.sessionId
    }

    // MARK: - Loading

    /// Read a request, or show the copy already on disk.
    private func load(_ request: PreviewRequest) {
        let fence = Fence(
            requestId: request.id,
            generation: generation,
            hostId: request.hostId,
            sessionId: request.sessionId,
        )
        loading?.cancel()
        guard request.target.kind.isPreviewable else {
            state = .unsupported
            return
        }
        state = .loading(progress: nil)
        loading = Task { [weak self] in
            await self?.run(request, fence: fence)
        }
    }

    /// The trip itself: ask, reuse, or read.
    private func run(_ request: PreviewRequest, fence: Fence) async {
        let target = request.target
        let key = target.cacheKey

        // 1. What is it now? One small frame, and the answer decides everything
        //    else: whether the cached copy is current, and whether the file may
        //    be read at all.
        let facts: FileFacts
        do {
            facts = try await stat(target, fence: fence)
        } catch {
            guard isCurrent(fence) else { return }
            // Offline, or the computer went away: a copy already on disk is
            // still the right thing to show, and the sheet says so.
            let fallback = await cache.cached(key)
            guard isCurrent(fence) else { return }
            if let fallback, !Self.isRefusal(error) {
                state = .ready(url: fallback, unconfirmed: true)
                return
            }
            state = .failed(Self.describe(error))
            return
        }

        guard isCurrent(fence) else { return }
        let confirmed = await cache.cached(key, matching: facts)
        guard isCurrent(fence) else { return }
        if let confirmed {
            // Confirmed by the host just now: this is the current file, however
            // it got here.
            state = .ready(url: confirmed, unconfirmed: false)
            return
        }

        // 2. Read it, slice by slice, reporting as it goes.
        do {
            let data = try await read(target, facts: facts, fence: fence) { fraction in
                Task { @MainActor [weak self] in
                    guard let self, self.isCurrent(fence) else { return }
                    self.state = .loading(progress: fraction)
                }
            }
            guard isCurrent(fence) else { return }
            guard let url = await materialize(data, for: key, facts: facts) else {
                guard isCurrent(fence) else { return }
                state = .failed(String(localized: "The file could not be saved on this phone."))
                return
            }
            guard isCurrent(fence) else { return }
            state = .ready(url: url, unconfirmed: false)
            await refreshCacheUsage()
        } catch {
            guard isCurrent(fence) else { return }
            // A read that failed half way still has the copy from last time, if
            // there is one. A file the host refused is not the same thing: the
            // copy on disk may be exactly what was refused.
            let fallback = await cache.cached(key)
            guard isCurrent(fence) else { return }
            if let fallback, !Self.isRefusal(error) {
                state = .ready(url: fallback, unconfirmed: true)
                return
            }
            state = .failed(Self.describe(error))
        }
    }

    /// `file.stat`, guarded at the reader boundary.
    ///
    /// The check is immediately before the call and there is no `await` between
    /// them, so a host change cannot slip in between the decision and the frame.
    private func stat(_ target: PreviewTarget, fence: Fence) async throws -> FileFacts {
        guard fence.hostId == hostId else { throw CancellationError() }
        guard let reader else {
            throw MizarError(code: "NO_CONNECTION", message: "not connected")
        }
        return try await reader.stat(sessionId: target.sessionId, path: target.path)
    }

    /// `file.read`, guarded at the reader boundary, whatever the fence state
    /// was when the read was decided.
    private func read(
        _ target: PreviewTarget,
        facts: FileFacts,
        fence: Fence,
        progress: @escaping @Sendable (Double) -> Void,
    ) async throws -> Data {
        guard fence.hostId == hostId else { throw CancellationError() }
        guard let reader else {
            throw MizarError(code: "NO_CONNECTION", message: "not connected")
        }
        return try await reader.read(
            sessionId: target.sessionId,
            path: target.path,
            expectedSize: facts.byteSize,
        ) { fraction in
            // The progress closure is re-fenced by the caller as well; this
            // stops an old request's slices from even scheduling a write.
            progress(fraction)
        }
    }

    /// Put the bytes somewhere a viewer can open them.
    ///
    /// The cache is the usual home. When it cannot be written — a full disk, a
    /// protected container — the file still has to be drawable, so a temporary
    /// copy is made and the preview works for this visit only.
    private func materialize(_ data: Data, for key: PreviewCacheKey, facts: FileFacts) async -> URL? {
        if let url = await cache.store(data, for: key, facts: facts) { return url }
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("mizar-preview", isDirectory: true)
        try? FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        let url = temporary.appendingPathComponent(facts.name.isEmpty ? "file" : facts.name)
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    // MARK: - Cache

    /// Read the cache's size for the settings screen.
    func refreshCacheUsage() async {
        cacheBytes = await cache.totalSize()
        cacheFiles = await cache.fileCount()
    }

    /// Delete every cached file, and close whatever is presented.
    ///
    /// The remembered targets go with them: the index names files that no
    /// longer exist, and a page that restored one would show a broken preview
    /// where the empty state belongs.
    func clearCache() async {
        await cache.clear()
        await history.forgetAll()
        historyRevision &+= 1
        await refreshCacheUsage()
        presented = nil
        loading?.cancel()
        loading = nil
        generation &+= 1
        state = .empty
    }

    // MARK: - Sentences

    /// Whether a failure is the host refusing this file, rather than the link
    /// failing. A refusal must not fall back to a cached copy: the copy may be
    /// exactly what the host just declined to hand over.
    private static func isRefusal(_ error: any Error) -> Bool {
        guard let mizar = error as? MizarError else { return false }
        return mizar.code.hasPrefix("FILE_")
    }

    /// One failure, as the sentence the sheet shows.
    ///
    /// The codes come from `bridge/files.ts` on the computer; each one names a
    /// different fix, so each one gets its own sentence.
    ///
    /// - Parameter error: what the read threw.
    /// - Returns: the sentence.
    private static func describe(_ error: any Error) -> String {
        guard let mizar = error as? MizarError else {
            return PublicErrorPresenter.message(
                for: error,
                fallback: String(localized: "The file could not be read."),
                context: .preview,
            )
        }
        PublicErrorPresenter.record(error, context: .preview)
        switch mizar.code {
        case "NOT_IMPLEMENTED":
            return String(localized: "This computer's Mizar plugin is too old to send files. Update it to preview delivered files.")
        case "FILE_UNKNOWN":
            return String(localized: "The file is no longer on the computer.")
        case "FILE_FORBIDDEN":
            return String(localized: "This file is outside the session's working folder, or is not a document the app may read.")
        case "FILE_TOO_LARGE":
            return String(localized: "The file is larger than 32 MB, so it is not previewed here.")
        case "MALFORMED_FRAME":
            return String(localized: "This computer's plugin answered a preview request in a way this app does not understand. Update both.")
        case "SOCKET_CLOSED", "NO_CONNECTION", "CONNECTION_CLOSED":
            return String(localized: "The computer is not connected.")
        default:
            return PublicErrorPresenter.message(
                from: mizar.message,
                fallback: String(localized: "The file could not be read."),
                context: .preview,
            )
        }
    }
}
