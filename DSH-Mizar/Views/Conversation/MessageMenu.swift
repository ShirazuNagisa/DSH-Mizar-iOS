//
//  MessageMenu.swift
//  DSH-Mizar
//
//  What a held user bubble can ask of the screen around it.
//
//  The menu itself is the system's: a SwiftUI `.contextMenu` on the bubble body
//  means UIKit owns the dim, the placement, the preview's scale, the window it
//  draws in, and the dismissal. The one thing the system cannot own is the
//  receipt the composer shows afterwards, because that receipt is this screen's
//  state -- so a bubble reports the copy and the screen decides whether to
//  acknowledge it.
//

import SwiftUI

/// What copying a user message does after the text is on the pasteboard.
///
/// A value in the environment rather than a closure threaded through the rows:
/// every user bubble reads it, and the rows are rebuilt while the page settles.
/// The closure is main-actor on purpose -- it writes the screen's own state, and
/// an environment default has to be safe to share. The default is a no-op so a
/// bubble rendered outside a conversation still copies, it just has nobody to
/// tell.
struct MessageActions {
    /// Called once the raw text has reached the pasteboard.
    var didCopy: @MainActor () -> Void = {}
}

// MARK: - Environment

extension EnvironmentValues {
    /// What copying a user message does after the text is on the pasteboard.
    @Entry var messageActions = MessageActions()
}
