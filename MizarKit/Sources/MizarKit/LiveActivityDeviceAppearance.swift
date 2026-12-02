//
//  LiveActivityDeviceAppearance.swift
//  MizarKit
//
//  The appearance the *app's* scene is really in, shared with the widget.
//
//  Why this exists at all: the widget cannot ask. A Lock Screen Live Activity is
//  drawn by WidgetKit in its vibrant presentation, so the widget's own
//  `colorScheme` says "dark" on a light phone. The activity's `attributes` carry
//  the appearance the card was *started* with, which is right for a card the app
//  created and empty (`{}`) for one the relay created with a push-to-start
//  payload -- and that lane may not grow a field without breaking older clients.
//
//  So the app writes what only it can know, into the App Group both processes
//  share, and the widget's order is: this store, then the attributes, then dark.
//  A push-to-start card on a light phone therefore draws light as soon as the app
//  has been seen in light at all, and falls back to dark when nothing has ever
//  been written.
//
//  The store is deliberately *not* the presentation store: that one is written
//  by several paths (approval selection, feedback) and adding a fifth writer to
//  it is how a stale approval id ends up deciding a card's colour.
//

import Foundation

/// What the app last recorded about the phone's appearance.
public struct LiveActivityDeviceAppearance: Codable, Sendable, Equatable {
    /// The appearance itself.
    public var appearance: LiveActivityAppearance
    /// When it was recorded, epoch seconds. Comparable, and readable in a log
    /// without decoding a date.
    public var revision: Double

    public init(appearance: LiveActivityAppearance, revision: Double) {
        self.appearance = appearance
        self.revision = revision
    }
}

/// The App Group record of the phone's appearance.
public enum LiveActivityDeviceAppearanceStore {
    /// The group the Live Activity already uses.
    public static let group = "group.me.shirazu.dshmizar.liveactivity"
    /// Its own key, not a field of the presentation payload. See the note above.
    public static let key = "activity.deviceAppearance.v1"

    /// The shared defaults, or `nil` when the group is not available (a
    /// simulator without the entitlement, a test host).
    ///
    /// - Parameter suite: an override for tests.
    /// - Returns: the defaults, when readable.
    public static func defaults(suite: String = group) -> UserDefaults? {
        UserDefaults(suiteName: suite)
    }

    /// What was last recorded, or `nil` when nothing was.
    ///
    /// - Parameter suite: an override for tests.
    /// - Returns: the record.
    public static func read(suite: String = group) -> LiveActivityDeviceAppearance? {
        guard let defaults = defaults(suite: suite),
              let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(LiveActivityDeviceAppearance.self, from: data)
    }

    /// Record the appearance, if the app can.
    ///
    /// Atomic from the reader's point of view: `UserDefaults` replaces the value
    /// whole, and the record is one encoded blob rather than two keys that could
    /// disagree for a frame.
    ///
    /// - Parameters:
    ///   - appearance: what the scene reports.
    ///   - at: when it was seen.
    ///   - suite: an override for tests.
    /// - Returns: whether the stored value changed. False on an unchanged
    ///   appearance, or when the group is not writable -- both of which mean
    ///   "do not ask the widget to redraw for this".
    @discardableResult
    public static func write(
        _ appearance: LiveActivityAppearance,
        at now: Date = Date(),
        suite: String = group,
    ) -> Bool {
        let previous = read(suite: suite)
        let record = LiveActivityDeviceAppearance(
            appearance: appearance,
            revision: now.timeIntervalSince1970,
        )
        guard let defaults = defaults(suite: suite),
              let data = try? JSONEncoder().encode(record) else { return false }
        // Rewritten even when the appearance is unchanged: the revision is the
        // evidence of when the app last looked, and a reader that asked "how
        // old is this" needs it. The *answer* says whether anything changed.
        defaults.set(data, forKey: key)
        return previous?.appearance != appearance
    }

    /// The appearance a card should be drawn in.
    ///
    /// - Parameters:
    ///   - attributes: the appearance the activity was started with.
    ///   - suite: an override for tests.
    /// - Returns: the store's value when there is one, else the attributes'.
    public static func resolved(
        attributes: LiveActivityAppearance,
        suite: String = group,
    ) -> LiveActivityAppearance {
        read(suite: suite)?.appearance ?? attributes
    }
}
