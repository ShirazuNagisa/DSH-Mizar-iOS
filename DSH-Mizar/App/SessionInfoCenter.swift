//
//  SessionInfoCenter.swift
//  DSH-Mizar
//
//  The drawer's read-only view of one conversation's statistics.
//
//  Why this is not `SessionDetailView`'s state: the drawer and the conversation
//  card are different hosting roots (see `MizarShell.makeRoots`), so the card's
//  private `@State stats` cannot be read from the plane. Copying that state into
//  the page would give the app two readers of `session.stats` and two ideas of
//  which session is on screen.
//
//  So the one writer is `AppModel` -- the same object every root already shares,
//  and already the owner of the merged frame and its cache. It hands this centre
//  a `Ticket` when a read starts; the read publishes with it; and the ticket is
//  refused if the selection or the computer moved while the read was in flight.
//  That is the whole fence: `A -> B -> A` is three different epochs, so a stale
//  answer cannot land on a fresh selection even though its identity matches.
//
//  The page reads `frame` plus the model's list row and workspace registry. It
//  never asks the network, never polls, and never writes the frame back.
//

import Foundation
import MizarKit
import Observation

@MainActor
@Observable
final class SessionInfoCenter {
    /// The conversation the current frame describes.
    private(set) var identity: SessionInfoIdentity?
    /// The merged frame the host last answered with, for the current identity.
    private(set) var frame: SessionStatsFrame?
    /// The log cursor that frame reflects, when the host said.
    private(set) var asOfSeq: Double?
    /// When this phone last read it successfully.
    private(set) var lastReadAt: Date?
    /// Whether the most recent read for this identity failed. The page says
    /// "尚未刷新" from it; the figures already on screen stay.
    private(set) var lastReadFailed = false

    /// Which focus a publish belongs to.
    ///
    /// Not a `task` token: it has to survive being passed into a read that was
    /// started before the focus it will be measured against, and to be cheap to
    /// compare after every `await`.
    struct Ticket: Sendable, Equatable {
        let identity: SessionInfoIdentity?
        let epoch: UInt64
    }

    /// Bumped by every focus -- including a focus on the same identity, because
    /// leaving a conversation and coming back is a new claim about the screen.
    private(set) var epoch: UInt64 = 0

    /// Aim the projection at a conversation, withdrawing anything that belonged
    /// to a different one.
    ///
    /// - Parameter identity: the `(host, session)` pair, or `nil` for no
    ///   selection.
    /// - Returns: the ticket a read started now must publish with.
    @discardableResult
    func focus(_ identity: SessionInfoIdentity?) -> Ticket {
        epoch &+= 1
        let valid = identity.flatMap { $0.isValid ? $0 : nil }
        if valid != self.identity {
            // Withdrawn, not kept: a frame from another conversation is the
            // exact wrong answer, and the page draws an empty state until the
            // new one's read lands.
            self.identity = valid
            frame = nil
            asOfSeq = nil
            lastReadAt = nil
            lastReadFailed = false
        }
        return Ticket(identity: valid, epoch: epoch)
    }

    /// The ticket for a read starting now.
    func ticket() -> Ticket { Ticket(identity: identity, epoch: epoch) }

    /// Publish a merged frame, if the ticket still describes the screen.
    ///
    /// - Parameters:
    ///   - fresh: the frame the host's answer merged into. `nil` says the read
    ///     produced nothing; the known figures are kept.
    ///   - ticket: the ticket taken when the read started.
    ///   - asOfSeq: the log cursor, when the answer carried one.
    ///   - now: the read's completion time.
    /// - Returns: whether the frame was published.
    @discardableResult
    func publish(
        _ fresh: SessionStatsFrame?,
        for ticket: Ticket,
        asOfSeq: Double? = nil,
        at now: Date = Date(),
    ) -> Bool {
        guard accepts(ticket) else { return false }
        if let fresh {
            // Merged rather than replaced, for the same reason the model merges:
            // a cold session answers with a frame that has no title, no model
            // and no context, and assigning that over what is on screen is the
            // figures-vanish bug. `.merging` keeps the known values.
            frame = fresh.merging(frame)
            if let asOfSeq { self.asOfSeq = asOfSeq }
            lastReadAt = now
        }
        lastReadFailed = false
        return true
    }

    /// Record that the read for this identity failed.
    ///
    /// Keeps the known frame: offline is a reason to show the last data, not a
    /// reason to erase it.
    ///
    /// - Parameters:
    ///   - ticket: the ticket the failed read carried.
    ///   - now: when it failed.
    /// - Returns: whether the failure was recorded.
    @discardableResult
    func noteFailure(for ticket: Ticket, at now: Date = Date()) -> Bool {
        guard accepts(ticket) else { return false }
        lastReadFailed = true
        return true
    }

    /// Everything the page needs, resolved against the model's list data.
    ///
    /// - Parameters:
    ///   - hostId: the computer in front.
    ///   - row: the session's list row, when the list has one.
    ///   - workspaceTitle: the registry's name for the session's workspace.
    ///   - knownTitle: the app's remembered title for the id.
    ///   - chosenModel: the model this phone agreed with the host about.
    ///   - awaitingApproval: whether a request addressed to this session is
    ///     pending.
    ///   - lastTurn: the conversation's newest turn, when the phone holds one.
    ///   - offline: whether the computer is unreachable right now.
    /// - Returns: the snapshot, or `nil` when no session is selected.
    func snapshot(
        hostId: String,
        row: SessionRow?,
        workspaceTitle: String?,
        knownTitle: String?,
        chosenModel: String?,
        awaitingApproval: Bool,
        lastTurn: ConversationTurn?,
        offline: Bool,
    ) -> SessionInfoSnapshot? {
        guard let identity, identity.isValid, identity.hostId == hostId else { return nil }
        let merged = frame
        return SessionInfoSnapshot(
            identity: identity,
            workspace: SessionInfoResolver.workspace(
                registryTitle: workspaceTitle,
                cwd: row?.cwd,
            ),
            sessionTitle: SessionInfoResolver.sessionTitle(
                rowTitle: row?.title,
                knownTitle: knownTitle,
                frameTitle: merged?.title,
            ),
            model: SessionInfoResolver.model(
                isRunning: row?.running ?? (lastTurn?.isRunning ?? false),
                chosen: chosenModel,
                reported: merged?.model,
                rowModel: row?.model,
            ),
            status: SessionInfoResolver.status(
                awaitingApproval: awaitingApproval,
                isRunning: row?.running ?? false,
                lastTurn: lastTurn,
                hasEvidence: row != nil || merged != nil,
            ),
            // The list's fallback only when the frame has none: the detail read
            // is newer than the row, and a row's snapshot must not overwrite a
            // fresher reading.
            context: merged?.context ?? row?.context,
            tokenUsage: merged?.tokenUsage,
            asOfSeq: asOfSeq,
            lastReadAt: lastReadAt,
            offline: offline,
        )
    }

    /// Whether a ticket still describes a real selection on screen.
    ///
    /// A ticket taken while nothing was selected is refused outright: "no
    /// conversation" is not a screen a frame can belong to, and accepting one
    /// would put a read's figures on the empty state.
    private func accepts(_ ticket: Ticket) -> Bool {
        guard let identity = ticket.identity, identity.isValid else { return false }
        return ticket.epoch == epoch && identity == self.identity
    }
}
