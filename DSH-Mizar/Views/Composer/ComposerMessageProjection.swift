//
//  ComposerMessageProjection.swift
//  DSH-Mizar
//
//  The visible state of the messages this phone has not yet delivered.
//

import MizarKit
import SwiftUI

/// The visible delivery stage of one durable composer message.
enum QueuedComposerMessageProjectionState: Equatable {
    case savedLocally
    case sending
    case checking
    case waitingForDesktop
    case completed
    case rejected
    case conflict
    case confirmBeforeSending
    case permissionReduced
    case permissionReview
    case paused

    static func resolve(_ operation: SessionQueuedOperation) -> Self {
        switch operation.state {
        case .localIntent, .ready:
            return .savedLocally
        case .submitting:
            return .sending
        case .awaitingQuery:
            return .checking
        case .accepted, .executing:
            return .waitingForDesktop
        case .completed:
            return .completed
        case .rejected:
            return .rejected
        case .conflict:
            return .conflict
        case .awaitingConfirmation:
            return .confirmBeforeSending
        case .paused(.permissionDowngraded):
            return .permissionReduced
        case .paused(.permissionVerificationRequired):
            return .permissionReview
        case .paused:
            return .paused
        case .canceled:
            return .paused
        }
    }
}

/// A receipt that can only exist after the computer names the turn it accepted.
/// An accepted or running operation without a turn id is deliberately not
/// representable.
struct ConfirmedComposerTurnReceipt: Equatable, Sendable {
    let operationID: SessionOperationID
    let turnID: String

    init?(operationID: SessionOperationID, turnID: String?) {
        let clean = turnID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !clean.isEmpty else { return nil }
        self.operationID = operationID
        self.turnID = clean
    }

    var receipt: ComposerReceipt {
        ComposerReceipt(
            text: String(
                format: conversationSettingsCopy("Turn %@ accepted"),
                turnID,
            ),
            allowed: true,
        )
    }
}

func conversationSettingsCopy(_ key: String.LocalizationValue) -> String {
    String(localized: key, table: "ConversationSettings")
}
