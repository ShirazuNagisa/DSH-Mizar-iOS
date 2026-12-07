//
//  LiveActivityFreshness.swift
//  MizarKit
//
//  How long a Live Activity is allowed to claim it is current.
//
//  The card's elapsed time is drawn by the system's `.timer`, which keeps
//  counting even after the computer has stopped talking to the phone. The only
//  thing that can tell the widget "nobody is maintaining this any more" without
//  another push is the system's own stale date.
//
//  These values are shared by the app's local `ActivityContent`, the relay's
//  APNs `stale-date`, and the desktop's heartbeat. They are deliberately small
//  and boring: a 60-second heartbeat, three missed beats before the card is
//  stale, and the three-second grace the disconnect sweep already uses for a
//  Wi-Fi handover.
//

import Foundation

/// The one set of freshness values for a Live Activity.
public enum LiveActivityFreshness {
    /// How often the host republishes an unchanged card while one is up.
    public static let heartbeat: TimeInterval = 60

    /// How long a card stays fresh without an update.
    public static let staleAfter: TimeInterval = 180

    /// How long a dropped link is treated as a handover rather than a failure.
    public static let disconnectGrace: TimeInterval = 3

    /// The instant a card updated at `now` stops being fresh.
    ///
    /// - Parameter now: the instant the update is made.
    /// - Returns: the system stale date to put on the activity content.
    public static func staleDate(from now: Date = Date()) -> Date {
        now.addingTimeInterval(staleAfter)
    }
}
