//
//  MizarSettings.swift
//  MizarKit
//
//  What the operator has switched on, and where that is remembered.
//
//  Two rules shape this file.
//
//  **It is a value.** The whole of the app's preference state is one `struct`
//  with value semantics, so a test can hold two of them and compare, and the
//  store that owns the live one has exactly one place to persist from. The
//  alternative -- a `Bool` per switch scattered across the app -- is how a
//  switch ends up meaning one thing on the screen it is drawn on and another
//  where it is consulted.
//
//  **The decision is here, not in the view.** Which notification a push is, and
//  whether the operator wants it, are both answerable without UIKit, without a
//  notification centre and without a running app. That is the point: the screen
//  that draws the switches can only be as trustworthy as the function underneath
//  them, and this one is testable in a second with `swift test`.
//

import Foundation

// MARK: - What a push is about

/// A kind of notification the host sends.
///
/// Four, because four is how many decisions the operator can actually hold in
/// mind at once. A turn that finished is not the same news as a turn that died,
/// and neither is the same as a model waiting on an answer -- one is
/// informational, two are things somebody has to act on.
///
/// The wire, as the plugin's transport sends it, has three names:
/// `approval`, `question` and `turn-complete` (see `dsh/src/push/transport.ts`).
/// `turn-complete` deliberately covers both endings -- the wording in the title
/// says which -- so ``classify(kind:title:reason:)`` splits it here rather than
/// asking the operator to accept one switch for "a turn ended, somehow".
public enum NotificationKind: String, Sendable, CaseIterable, Codable {
    /// A turn ended the way it was meant to. 任务完成.
    case turnFinished = "turn-finished"
    /// A turn ended badly: an error, an abort, a stop. 任务中断.
    case turnInterrupted = "turn-interrupted"
    /// The model is blocked on a question. 模型询问.
    case question = "question"
    /// An approval is waiting. 权限授予.
    case approval = "approval"

    /// Wordings the plugin uses for a turn that did not finish.
    ///
    /// Taken from `turnWording` in `dsh/src/push/notifier.ts`, both languages,
    /// because the title is already localized by the time it reaches this phone
    /// and the app must not be the second place that decides what a Chinese
    /// string means. `任务已结束` / `Task finished` is *not* here: a turn that
    /// settled without a recorded reason is an ending, not a failure, and
    /// filing it under 任务中断 would make that switch mean "turns that ended in
    /// some way I did not expect".
    private static let interruptedWordings: Set<String> = [
        "任务出错", "任务已停止",
        "Task failed", "Task stopped",
    ]

    /// Reasons that mean the turn finished.
    private static let finishedReasons: Set<String> = [
        "completed", "complete", "done", "finished", "settled", "success", "ok",
    ]

    /// Reasons that mean the turn did not finish.
    ///
    /// Not sent by the transport today. Carried anyway: the relay passes a
    /// `reason` through untouched if a future plugin sends one, and a push that
    /// says `reason: "aborted"` should not need a new app build to be filed
    /// correctly.
    private static let interruptedReasons: Set<String> = [
        "error", "failed", "aborted", "interrupted", "stopped", "cancelled", "canceled", "timeout",
    ]

    /// Work out what a notification is about.
    ///
    /// - Parameters:
    ///   - kind: the `kind` from the notification's `userInfo`, as the relay
    ///     copied it from the plugin.
    ///   - title: the notification's title, which for `turn-complete` carries
    ///     the distinction the wire name does not.
    ///   - reason: a `reason` from the `userInfo`, when a host sends one.
    /// - Returns: the kind, or `nil` when this build does not know it.
    ///
    /// `nil` is an answer, and the caller is expected to show the notification
    /// for it. A push this build cannot name is a push from a newer host, and
    /// silently swallowing it because no switch mentions it would turn a future
    /// feature into a bug report about notifications that never arrive.
    public static func classify(
        kind: String?,
        title: String?,
        reason: String? = nil,
    ) -> NotificationKind? {
        guard let name = kind?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !name.isEmpty
        else { return nil }

        switch name {
        case "approval":
            return .approval
        case "question":
            return .question
        case "turn-interrupted", "turn-failed", "turn-aborted", "turn-stopped":
            return .turnInterrupted
        case "turn-finished", "turn-complete", "turn-completed":
            // A reason is a machine fact and beats a title, which is wording
            // somebody chose. An unknown reason falls through to the title
            // rather than being treated as either answer.
            switch reason?.lowercased() {
            case let reason? where interruptedReasons.contains(reason):
                return .turnInterrupted
            case let reason? where finishedReasons.contains(reason):
                return .turnFinished
            default:
                break
            }
            if let title, interruptedWordings.contains(title) {
                return .turnInterrupted
            }
            return .turnFinished
        default:
            return nil
        }
    }
}

// MARK: - Which of them the operator wants

/// The four switches, as one value.
///
/// Stored as the set that is *off* rather than the set that is on, and that is
/// the whole of the design: a kind this build has never heard of has no entry,
/// and an entry that is absent means "show it". Written the other way round, the
/// build that adds a fifth kind would ship it switched off on every phone that
/// had ever opened the settings screen -- which is a feature nobody would see and
/// nobody could explain.
public struct NotificationPreferences: Equatable, Sendable {
    /// The kinds that are switched off.
    private var off: Set<NotificationKind>

    /// Everything on. What a fresh install has.
    public static let allEnabled = NotificationPreferences()

    /// Build a preference set from the kinds that are off.
    /// - Parameter off: the kinds to suppress.
    public init(off: Set<NotificationKind> = []) {
        self.off = off
    }

    /// Whether a kind should be shown.
    /// - Parameter kind: the kind to ask about.
    /// - Returns: whether the operator wants it.
    public func isEnabled(_ kind: NotificationKind) -> Bool {
        !off.contains(kind)
    }

    /// Switch one kind on or off.
    /// - Parameters:
    ///   - enabled: whether to show it.
    ///   - kind: the kind to change.
    public mutating func set(_ enabled: Bool, for kind: NotificationKind) {
        if enabled { off.remove(kind) } else { off.insert(kind) }
    }

    /// The kinds currently suppressed, for a log line or a diagnosis.
    public var suppressed: Set<NotificationKind> { off }

    /// The kinds that are off, in the names the host's `push.register` uses.
    ///
    /// The switches were a local decision only, and that is enough for a push
    /// that arrives while the app is on screen: `willPresent` asks this phone
    /// and the app can drop it. It is *not* enough in the background, where iOS
    /// draws the banner itself and never asks. The host is the only other place
    /// that can decide, so the switch has to be carried to it -- that is what
    /// this array is for.
    ///
    /// Two of the four switches share one name on the wire, and the asymmetry is
    /// deliberate. A turn ends either way, so the host has a single
    /// `turn_end`; this phone splits the ending into "finished" and
    /// "interrupted" because the operator reads them as different news. When
    /// both are off the two models agree exactly, and `turn_end` is sent.
    /// When only one is off there is no wire name for "the endings that went
    /// well" or "the ones that did not", and both available answers are wrong:
    /// send `turn_end` and the host swallows the endings the operator still
    /// asked for, or say nothing and let the host send both kinds, one of which
    /// this phone will drop on arrival. The second is taken on purpose. An
    /// extra push that the app then suppresses is a banner somebody might
    /// notice on the Lock Screen for a moment; a push that never arrives is a
    /// bug report nobody can explain from the far side, because the host will
    /// truthfully say it did what it was told -- and the operator would have
    /// lost the notification they explicitly asked to keep.
    ///
    /// Sorted, so that one position of the switches produces one array. The
    /// value is compared in tests and may be cached by the host, and a `Set`'s
    /// order would make two equal settings look like two different
    /// registrations.
    public var mutedKinds: [String] {
        var names: Set<String> = []
        // One-to-one for these two: the wire name is the raw value, and both
        // sides mean the same thing by it.
        if !isEnabled(.approval) { names.insert("approval") }
        if !isEnabled(.question) { names.insert("question") }
        // One-to-two, and only when both halves agree. See above.
        if !isEnabled(.turnFinished), !isEnabled(.turnInterrupted) {
            names.insert("turn_end")
        }
        return names.sorted()
    }
}

extension NotificationPreferences: Codable {
    /// Written as one entry per kind, by name, rather than as the set of what is
    /// off.
    ///
    /// This is the file an operator reads when they are asking why a
    /// notification did not arrive, so it has to say `"question": false` rather
    /// than `{"off": ["question"]}` -- and a `true` per kind keeps a kind added
    /// in a later build visible as "on" instead of simply missing.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        for kind in NotificationKind.allCases {
            try container.encode(isEnabled(kind), forKey: Key(kind))
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        var off: Set<NotificationKind> = []
        for kind in NotificationKind.allCases {
            // Absent means on, the same rule as the storage: a kind this build's
            // archive reader has never seen must not read as switched off.
            if try container.decodeIfPresent(Bool.self, forKey: Key(kind)) == false {
                off.insert(kind)
            }
        }
        self.init(off: off)
    }

    /// The coding keys, one per kind.
    private struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }

        init(_ kind: NotificationKind) { stringValue = kind.rawValue }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }
}

// MARK: - Appearance

/// Which appearance the app draws in.
public enum AppearanceTheme: String, CaseIterable, Identifiable, Sendable, Codable, Hashable {
    /// Follow the system. The default, and what every build before this one did.
    case system
    case light
    case dark

    public var id: String { rawValue }
}

/// Which accent tint the app uses.
public enum AccentTint: String, CaseIterable, Identifiable, Sendable, Codable, Hashable {
    /// The asset catalogue's own accent. Leaving it untouched keeps the default
    /// look identical to every build before this one.
    case mizar
    case indigo
    case emerald
    case coral
    case graphite

    public var id: String { rawValue }
}

/// How large reading text is drawn.
public enum ReadingTextScale: String, CaseIterable, Identifiable, Sendable, Codable, Hashable {
    case compact
    case standard
    case comfortable

    public var id: String { rawValue }

    /// The multiplier applied to reading font sizes. `standard` is exactly 1,
    /// so the default drawing is byte-for-byte the same as before.
    public var scaleFactor: Double {
        switch self {
        case .compact: 0.92
        case .standard: 1.0
        case .comfortable: 1.12
        }
    }
}

// MARK: - Per-agent notifications

/// Which agents may send notifications.
///
/// Stored as the set that is *muted*, not the set that is enabled: an agent
/// this build has never heard of has no entry, and an absent entry means "show
/// it". A future agent therefore defaults on rather than shipping silently off.
public struct AgentNotificationPreferences: Equatable, Sendable, Codable, Hashable {
    /// The muted engine raw values, normalised lowercase and trimmed.
    private var muted: Set<String>

    /// Every agent enabled. What a fresh install has.
    public static let allEnabled = AgentNotificationPreferences()

    /// Build a preference set from the engines that are muted.
    public init(muted: Set<String> = []) {
        self.muted = Set(
            muted
                .map { Self.normalize($0) }
                .filter { !$0.isEmpty },
        )
    }

    private static func normalize(_ engine: String) -> String {
        engine.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Whether a notification from this agent should be shown.
    public func isEnabled(for engine: String) -> Bool {
        !muted.contains(Self.normalize(engine))
    }

    /// Mute or unmute one agent.
    public mutating func set(_ enabled: Bool, for engine: String) {
        let key = Self.normalize(engine)
        guard !key.isEmpty else { return }
        if enabled { muted.remove(key) } else { muted.insert(key) }
    }

    /// The agents currently muted, for a log line or a diagnosis.
    public var mutedEngines: Set<String> { muted }

    /// Work out which agent a push came from.
    ///
    /// Preferences an explicit `engine` in the payload, then a `sessionId` whose
    /// prefix names a known engine, and falls back to `dsh` -- the host's own
    /// default.
    public static func extractEngine(sessionId: String?, explicitEngine: String?) -> String {
        if let explicitEngine {
            let trimmed = explicitEngine.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed.lowercased() }
        }
        if let sessionId {
            let trimmed = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
            if let colon = trimmed.firstIndex(of: ":") {
                let prefix = trimmed[..<colon]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                if ["claude", "codex", "opencode", "grok", "antigravity", "dsh"].contains(prefix) {
                    return prefix
                }
            }
        }
        return "dsh"
    }

    private struct CodingKeys: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    /// Written as a sorted array of muted engine names.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(muted.sorted())
    }

    /// Reads a sorted array of muted engine names, or an object with a `muted`
    /// key for a file written by an earlier draft.
    public init(from decoder: any Decoder) throws {
        if let container = try? decoder.singleValueContainer(),
           let names = try? container.decode([String].self) {
            self.init(muted: Set(names))
            return
        }
        let keyed = try decoder.container(keyedBy: CodingKeys.self)
        let names = try keyed.decodeIfPresent([String].self, forKey: CodingKeys(stringValue: "muted")!) ?? []
        self.init(muted: Set(names))
    }
}

// MARK: - Notification content filter

/// How notification content is filtered before it is presented.
public enum NotificationContentFilterMode: String, CaseIterable, Identifiable, Sendable, Codable, Hashable {
    /// Show everything. The default, and the existing behaviour.
    case all
    /// Hide anything that looks like it carries a credential.
    case hideSensitive
    /// Hide anything containing one of the operator's muted keywords.
    case mutedKeywords

    public var id: String { rawValue }
}

/// What the content filter does.
public struct NotificationContentFilter: Equatable, Sendable, Codable, Hashable {
    /// Which rule to apply.
    public var mode: NotificationContentFilterMode
    /// Words that suppress a notification in `.mutedKeywords` mode.
    public var mutedKeywords: [String]

    /// Show everything. What a fresh install has.
    public static let allowAll = NotificationContentFilter()

    /// Substrings that suggest a notification carries a credential.
    public static let sensitivePatterns: [String] = [
        "token", "secret", "password", "api_key", "apikey",
        "bearer ", "sk-", "-----begin",
    ]

    public init(
        mode: NotificationContentFilterMode = .all,
        mutedKeywords: [String] = [],
    ) {
        self.mode = mode
        self.mutedKeywords = mutedKeywords
    }

    /// Whether a notification with this title and body should be presented.
    public func shouldPresent(title: String, body: String) -> Bool {
        let haystack = "\(title)\n\(body)".lowercased()
        switch mode {
        case .all:
            return true
        case .hideSensitive:
            return !Self.sensitivePatterns.contains { haystack.contains($0) }
        case .mutedKeywords:
            for keyword in mutedKeywords {
                let needle = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !needle.isEmpty else { continue }
                if haystack.contains(needle) { return false }
            }
            return true
        }
    }

    /// Add a keyword, trimming and ignoring empty or case-insensitive
    /// duplicates.
    public mutating func addKeyword(_ raw: String) {
        let keyword = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return }
        let lowered = keyword.lowercased()
        guard !mutedKeywords.contains(where: { $0.lowercased() == lowered }) else { return }
        mutedKeywords.append(keyword)
    }

    /// Remove a keyword, matching case-insensitively.
    public mutating func removeKeyword(_ keyword: String) {
        let needle = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return }
        mutedKeywords.removeAll { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == needle }
    }

    private enum CodingKeys: String, CodingKey {
        case mode
        case mutedKeywords
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let mode = try container.decodeIfPresent(NotificationContentFilterMode.self, forKey: .mode) ?? .all
        let keywords = try container.decodeIfPresent([String].self, forKey: .mutedKeywords) ?? []
        self.init(mode: mode, mutedKeywords: keywords)
    }
}

// MARK: - Where it is remembered

/// Somewhere a `Bool` can be kept.
///
/// A protocol and not `UserDefaults` directly, for the reason `CredentialStore`
/// is one: a test that has to write to the real defaults to check a default
/// value is a test that can only run on a machine that has them, and one that
/// leaves state behind for the next test to trip over.
///
/// Deliberately not `Sendable`. `UserDefaults` is not, and the app's settings
/// live on the main actor -- so the requirement would buy nothing and force an
/// `@unchecked` promise that nothing here can keep.
public protocol SettingsStorage {
    /// Read a stored flag.
    /// - Parameter key: the key.
    /// - Returns: the value, or `nil` when nothing has been stored.
    func bool(forKey key: String) -> Bool?

    /// Store a flag.
    /// - Parameters:
    ///   - value: the value.
    ///   - key: the key.
    func set(_ value: Bool, forKey key: String)

    /// Read a stored string.
    /// - Parameter key: the key.
    /// - Returns: the value, or `nil` when nothing has been stored.
    func string(forKey key: String) -> String?

    /// Store a string, or remove the entry when it is `nil`.
    /// - Parameters:
    ///   - value: the value.
    ///   - key: the key.
    func set(_ value: String?, forKey key: String)
}

/// `UserDefaults`, which is where the app's settings live.
///
/// Not the Keychain, and that is a decision rather than an oversight. A switch
/// position is not a secret, and the Keychain survives a reinstall -- which for
/// a preference means an app somebody reinstalled to get a clean slate comes
/// back with the notification switches they had forgotten about already off.
public struct UserDefaultsSettingsStorage: SettingsStorage {
    private let defaults: UserDefaults

    /// - Parameter defaults: the defaults to read and write.
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func bool(forKey key: String) -> Bool? {
        // `object(forKey:)` rather than `bool(forKey:)`: the latter answers
        // `false` for a key that was never written, which is indistinguishable
        // from an operator switching something off -- and the difference is the
        // whole point of ``NotificationPreferences`` storing what is off.
        defaults.object(forKey: key) as? Bool
    }

    public func set(_ value: Bool, forKey key: String) {
        defaults.set(value, forKey: key)
    }

    public func string(forKey key: String) -> String? {
        defaults.string(forKey: key)
    }

    public func set(_ value: String?, forKey key: String) {
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}

// MARK: - The settings themselves

/// Everything the Settings screen can change.
public struct MizarSettings: Equatable, Sendable, Codable {
    /// Whether the Live Activity may be started and kept up to date. 实时活动.
    ///
    /// Read through ``AppModel/liveActivitiesEnabled`` in the app, which is the
    /// single place that feature consults. Not consulted here: this value
    /// describes the operator's wish, not whether the activity is on screen.
    public var liveActivitiesEnabled: Bool

    /// Which pushes to show.
    public var notifications: NotificationPreferences

    /// Whether this phone may use the computer's own address at all. 局域网优先.
    ///
    /// A rule rather than a preference, and the difference is the reported bug:
    /// this used to decide only whether a reconnect *probed* the local network
    /// first, while the stored direct address stayed first in the pairing and
    /// was dialled whatever the switch said. A phone debugged over a cable (a
    /// link-local address that reads as the LAN) therefore kept reconnecting
    /// over it with the switch off.
    ///
    /// Off, the direct route is not planned, not probed, and not dialled, and a
    /// link that is using it is closed the moment the switch moves. Reconnects
    /// then go straight to the relay, which is also why they are faster: there
    /// is no scan and no six-second direct timeout to wait out.
    ///
    /// On, every reconnect the operator can see asks the LAN question first:
    /// manual refresh, returning to the app, the Reconnect button, and the
    /// automatic failover after a local socket dies. A hit switches the pairing
    /// to the direct address -- which is what unlocks the LAN-only features and
    /// keeps traffic off the relay -- and a miss falls back to the relay, so
    /// turning this on can make a reconnect slower but never unable to connect.
    public var localNetworkFirst: Bool

    /// Whether a reconnect may try the punched direct path before the relay.
    /// 直连.
    ///
    /// Off by default, and off is a deliberate rollout decision rather than a
    /// conservative one. The punched route is the one route whose success
    /// depends on the network in the middle: two cone NATs meet in well under a
    /// second, a symmetric one never meets at all, and which of those a given
    /// carrier hands out is not something this app can find out without trying.
    /// Until there is a measured success rate, a switch means the people who
    /// turn it on are the ones who pay for a failed punch's few seconds — and
    /// everybody else keeps reconnecting exactly as fast as they do today.
    ///
    /// On, the route list gains `.p2p` between the direct address and the relay,
    /// so a failed punch falls through to the relay inside the same reconnect.
    /// The relay is not removed, ever: it is the route that works from networks
    /// where UDP does not leave at all.
    ///
    /// Off is equally absolute: no punch is attempted (the punch's own signaling
    /// rides the relay, so attempting one while off would still spend a round
    /// trip), and a link that is up over the punched route is closed when the
    /// switch moves.
    public var directConnection: Bool

    /// Whether a message sent into a running turn is handed over as guidance at
    /// once. 默认引导发送.
    ///
    /// On, the prompt travels with `mode: "steer"`: the host feeds it to the
    /// model as it stands, inside the turn that is already running, and nothing
    /// is interrupted.
    ///
    /// Off -- the default -- the prompt does not leave the phone while a turn is
    /// running. It is held in a bar above the field, where it can still be sent
    /// as guidance by hand, put back in the field, or thrown away, and it is
    /// handed to the host once the running turn has ended. The holding is the
    /// phone's, not the host's queue: a message already queued at the host could
    /// not be called back, and calling it back is the whole point of the bar.
    ///
    /// The switch changes the ordinary send. A prompt carrying attachments is
    /// always handed over at once -- its files are already on the host by the
    /// time the text is -- and is queued unless this is on.
    public var guidedSendByDefault: Bool

    /// Whether prompt enhancement is done by the desktop session's model
    /// instead of Apple's on-device model.
    ///
    /// Off -- the default -- keeps the draft on the phone: the rewrite runs on
    /// the on-device model, and the draft never leaves the device. On, the
    /// composer sends the draft to the paired desktop, which answers with its
    /// session model; the payload is the draft and the intent's instructions,
    /// nothing else. This is an explicit choice because it changes where the
    /// operator's text goes, which is why it is a settings switch and not a
    /// silent fallback when the on-device model is unavailable.
    public var enhanceWithDesktopModel: Bool

    /// Which relay this phone uses: the official one, or the operator's own.
    ///
    /// Kept here with the other choices so the guide, the settings page and the
    /// relay tier all read one value. It decides much more than an address:
    /// accounts, plans and push are official-only, and a self-hosted relay is
    /// addressed by ``selfHostedOrigin`` instead of the built-in relay URLs.
    public var serverMode: ServerMode

    /// The self-hosted relay's origin, as the operator entered it.
    ///
    /// Stored unnormalised so the settings field shows what they typed; the
    /// form that is dialled is ``ServerSelection/normalizedOrigin``.
    public var selfHostedOrigin: String

    /// The self-hosted relay's PIN, empty when it does not require one.
    public var selfHostedPin: String

    // MARK: Appearance and reading

    /// Which appearance the app draws in. Defaults to following the system.
    public var appearanceTheme: AppearanceTheme
    /// Which accent tint the app uses. Defaults to the asset's own accent.
    public var accentTint: AccentTint
    /// How large reading text is drawn. Defaults to standard.
    public var readingScale: ReadingTextScale
    /// Whether a finished turn's process starts unfolded. Defaults to folded.
    public var expandThinkingByDefault: Bool
    /// Whether code blocks wrap instead of scrolling sideways. Defaults to the
    /// existing horizontal scroll.
    public var wrapCodeBlocks: Bool
    /// Whether a live answer reveals itself character by character. Defaults
    /// to the existing typewriter.
    public var typewriterStreaming: Bool

    // MARK: Composer and interaction

    /// Whether holding the resting composer starts dictation. Defaults on.
    public var holdToDictateEnabled: Bool
    /// Whether a finished dictation transcript is sent without a tap on send.
    public var dictationAutoSend: Bool
    /// Whether dragging the conversation dismisses the keyboard. Defaults on.
    public var scrollDismissesKeyboard: Bool
    /// Whether opening a live session puts the keyboard in the composer.
    public var autoFocusComposerOnOpen: Bool
    /// Whether a horizontal swipe from the resting closed shell opens a drawer.
    public var swipeToOpenDrawers: Bool

    // MARK: Notifications

    /// Which agents may send notifications.
    public var agentNotifications: AgentNotificationPreferences
    /// Which content is filtered out of notifications.
    public var notificationContentFilter: NotificationContentFilter

    /// Everything at its default: notifications on, live activity on, the local
    /// network looked for only when the operator asks for it, the punched
    /// route off until it has a success rate, a send into a running turn
    /// held for the end of that turn, and the official server.
    public init(
        liveActivitiesEnabled: Bool = true,
        notifications: NotificationPreferences = .allEnabled,
        localNetworkFirst: Bool = false,
        directConnection: Bool = false,
        guidedSendByDefault: Bool = false,
        enhanceWithDesktopModel: Bool = false,
        serverMode: ServerMode = .official,
        selfHostedOrigin: String = "",
        selfHostedPin: String = "",
        appearanceTheme: AppearanceTheme = .system,
        accentTint: AccentTint = .mizar,
        readingScale: ReadingTextScale = .standard,
        expandThinkingByDefault: Bool = false,
        wrapCodeBlocks: Bool = false,
        typewriterStreaming: Bool = true,
        holdToDictateEnabled: Bool = true,
        dictationAutoSend: Bool = false,
        scrollDismissesKeyboard: Bool = true,
        autoFocusComposerOnOpen: Bool = false,
        swipeToOpenDrawers: Bool = true,
        agentNotifications: AgentNotificationPreferences = .allEnabled,
        notificationContentFilter: NotificationContentFilter = .allowAll,
    ) {
        self.liveActivitiesEnabled = liveActivitiesEnabled
        self.notifications = notifications
        self.localNetworkFirst = localNetworkFirst
        self.directConnection = directConnection
        self.guidedSendByDefault = guidedSendByDefault
        self.enhanceWithDesktopModel = enhanceWithDesktopModel
        self.serverMode = serverMode
        self.selfHostedOrigin = selfHostedOrigin
        self.selfHostedPin = selfHostedPin
        self.appearanceTheme = appearanceTheme
        self.accentTint = accentTint
        self.readingScale = readingScale
        self.expandThinkingByDefault = expandThinkingByDefault
        self.wrapCodeBlocks = wrapCodeBlocks
        self.typewriterStreaming = typewriterStreaming
        self.holdToDictateEnabled = holdToDictateEnabled
        self.dictationAutoSend = dictationAutoSend
        self.scrollDismissesKeyboard = scrollDismissesKeyboard
        self.autoFocusComposerOnOpen = autoFocusComposerOnOpen
        self.swipeToOpenDrawers = swipeToOpenDrawers
        self.agentNotifications = agentNotifications
        self.notificationContentFilter = notificationContentFilter
    }

    /// The server choice as one value.
    ///
    /// The three fields are stored separately because two of them are a form
    /// somebody is halfway through typing (an origin with no PIN yet). This is
    /// the read the model and the verification use.
    public var serverSelection: ServerSelection {
        get {
            ServerSelection(
                mode: serverMode,
                origin: selfHostedOrigin,
                pin: selfHostedPin,
            )
        }
        set {
            serverMode = newValue.mode
            // Trimmed at the one place a whole selection is written: the form
            // fields can hold a trailing space while somebody is typing, and a
            // stored value is read back by another process.
            selfHostedOrigin = newValue.origin.trimmingCharacters(in: .whitespacesAndNewlines)
            selfHostedPin = newValue.pin.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// The key the live activity switch is stored under.
    public static let liveActivitiesKey = "mizar.settings.liveActivity"

    /// The key the LAN-priority switch is stored under.
    public static let localNetworkFirstKey = "mizar.settings.localNetworkFirst"

    /// The key the direct-connection switch is stored under.
    public static let directConnectionKey = "mizar.settings.directConnection"

    /// The key the guided-send switch is stored under.
    public static let guidedSendKey = "mizar.settings.guidedSend"
    /// Storage key for ``enhanceWithDesktopModel``.
    public static let enhanceWithDesktopKey = "mizar.settings.enhanceDesktop"

    /// The key the official/self-hosted choice is stored under.
    public static let serverModeKey = "mizar.settings.serverMode"

    /// The key the self-hosted origin is stored under.
    public static let selfHostedOriginKey = "mizar.settings.selfHostedOrigin"

    /// The key the self-hosted server PIN is stored under.
    public static let selfHostedPinKey = "mizar.settings.selfHostedPin"

    /// Storage key for ``appearanceTheme``.
    public static let appearanceThemeKey = "mizar.settings.appearanceTheme"
    /// Storage key for ``accentTint``.
    public static let accentTintKey = "mizar.settings.accentTint"
    /// Storage key for ``readingScale``.
    public static let readingScaleKey = "mizar.settings.readingScale"
    /// Storage key for ``expandThinkingByDefault``.
    public static let expandThinkingKey = "mizar.settings.expandThinking"
    /// Storage key for ``wrapCodeBlocks``.
    public static let wrapCodeBlocksKey = "mizar.settings.wrapCodeBlocks"
    /// Storage key for ``typewriterStreaming``.
    public static let typewriterStreamingKey = "mizar.settings.typewriterStreaming"
    /// Storage key for ``holdToDictateEnabled``.
    public static let holdToDictateKey = "mizar.settings.holdToDictate"
    /// Storage key for ``dictationAutoSend``.
    public static let dictationAutoSendKey = "mizar.settings.dictationAutoSend"
    /// Storage key for ``scrollDismissesKeyboard``.
    public static let scrollDismissesKeyboardKey = "mizar.settings.scrollDismissesKeyboard"
    /// Storage key for ``autoFocusComposerOnOpen``.
    public static let autoFocusComposerKey = "mizar.settings.autoFocusComposer"
    /// Storage key for ``swipeToOpenDrawers``.
    public static let swipeToOpenDrawersKey = "mizar.settings.swipeToOpenDrawers"
    /// Storage key for the muted agents, as a JSON-encoded string array.
    public static let agentNotificationMutedKey = "mizar.settings.agentNotifications.muted"
    /// Storage key for the content filter mode.
    public static let notificationFilterModeKey = "mizar.settings.notificationFilter.mode"
    /// Storage key for the muted keywords, as a JSON-encoded string array.
    public static let notificationFilterKeywordsKey = "mizar.settings.notificationFilter.keywords"

    /// The key one notification kind is stored under.
    /// - Parameter kind: the kind.
    /// - Returns: the storage key.
    public static func notificationsKey(_ kind: NotificationKind) -> String {
        "mizar.settings.notify.\(kind.rawValue)"
    }

    /// Read the settings as they were last written.
    ///
    /// Every read has a default, so a first launch -- and a storage that has
    /// been cleared -- produce a working app rather than four switches in an
    /// unknown state.
    ///
    /// - Parameter storage: where to read from.
    /// - Returns: the settings.
    public static func load(from storage: some SettingsStorage) -> MizarSettings {
        var notifications = NotificationPreferences()
        for kind in NotificationKind.allCases {
            // Only an explicit `false` switches something off. See
            // ``NotificationPreferences``: absent means on.
            if storage.bool(forKey: notificationsKey(kind)) == false {
                notifications.set(false, for: kind)
            }
        }
        return MizarSettings(
            // Stored as the switch itself, so it reads the same way round as the
            // screen it is drawn on: on by default, and `false` means the
            // operator turned it off.
            liveActivitiesEnabled: storage.bool(forKey: liveActivitiesKey) ?? true,
            notifications: notifications,
            // Off by default: the scan is a cost the operator opts into, and a
            // fresh install should reconnect as fast as it can.
            localNetworkFirst: storage.bool(forKey: localNetworkFirstKey) ?? false,
            // Off by default: see ``directConnection``.
            directConnection: storage.bool(forKey: directConnectionKey) ?? false,
            // Off by default: the host's queue has been the behaviour so far,
            // and guidance into a running turn is a change the operator asks
            // for. See ``guidedSendByDefault``.
            guidedSendByDefault: storage.bool(forKey: guidedSendKey) ?? false,
            // Off by default: the on-device rewrite keeps the draft on the
            // phone, and sending it to the desktop is a choice the operator
            // makes for a reason (see ``enhanceWithDesktopModel``).
            enhanceWithDesktopModel: storage.bool(forKey: enhanceWithDesktopKey) ?? false,
            // Official by default: the official path is the one that existed
            // before this field, and a default read must not change it.
            serverMode: ServerMode(rawValue: storage.string(forKey: serverModeKey) ?? "") ?? .official,
            // A stored origin is trimmed on the way in. Normalisation (scheme,
            // trailing slash) happens where it is dialled, so the settings field
            // keeps showing what the operator typed.
            selfHostedOrigin: (storage.string(forKey: selfHostedOriginKey) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines),
            selfHostedPin: (storage.string(forKey: selfHostedPinKey) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines),
            appearanceTheme: AppearanceTheme(
                rawValue: storage.string(forKey: appearanceThemeKey) ?? "",
            ) ?? .system,
            accentTint: AccentTint(rawValue: storage.string(forKey: accentTintKey) ?? "") ?? .mizar,
            readingScale: ReadingTextScale(rawValue: storage.string(forKey: readingScaleKey) ?? "") ?? .standard,
            expandThinkingByDefault: storage.bool(forKey: expandThinkingKey) ?? false,
            wrapCodeBlocks: storage.bool(forKey: wrapCodeBlocksKey) ?? false,
            typewriterStreaming: storage.bool(forKey: typewriterStreamingKey) ?? true,
            holdToDictateEnabled: storage.bool(forKey: holdToDictateKey) ?? true,
            dictationAutoSend: storage.bool(forKey: dictationAutoSendKey) ?? false,
            scrollDismissesKeyboard: storage.bool(forKey: scrollDismissesKeyboardKey) ?? true,
            autoFocusComposerOnOpen: storage.bool(forKey: autoFocusComposerKey) ?? false,
            swipeToOpenDrawers: storage.bool(forKey: swipeToOpenDrawersKey) ?? true,
            agentNotifications: AgentNotificationPreferences(
                muted: Set(Self.decodeStrings(storage.string(forKey: agentNotificationMutedKey))),
            ),
            notificationContentFilter: NotificationContentFilter(
                mode: NotificationContentFilterMode(
                    rawValue: storage.string(forKey: notificationFilterModeKey) ?? "",
                ) ?? .all,
                mutedKeywords: Self.decodeStrings(storage.string(forKey: notificationFilterKeywordsKey)),
            ),
        )
    }

    /// Write the settings down.
    /// - Parameter storage: where to write.
    public func save(to storage: some SettingsStorage) {
        storage.set(liveActivitiesEnabled, forKey: Self.liveActivitiesKey)
        storage.set(localNetworkFirst, forKey: Self.localNetworkFirstKey)
        storage.set(directConnection, forKey: Self.directConnectionKey)
        storage.set(guidedSendByDefault, forKey: Self.guidedSendKey)
        storage.set(enhanceWithDesktopModel, forKey: Self.enhanceWithDesktopKey)
        storage.set(serverMode.rawValue, forKey: Self.serverModeKey)
        storage.set(selfHostedOrigin, forKey: Self.selfHostedOriginKey)
        storage.set(selfHostedPin, forKey: Self.selfHostedPinKey)
        storage.set(appearanceTheme.rawValue, forKey: Self.appearanceThemeKey)
        storage.set(accentTint.rawValue, forKey: Self.accentTintKey)
        storage.set(readingScale.rawValue, forKey: Self.readingScaleKey)
        storage.set(expandThinkingByDefault, forKey: Self.expandThinkingKey)
        storage.set(wrapCodeBlocks, forKey: Self.wrapCodeBlocksKey)
        storage.set(typewriterStreaming, forKey: Self.typewriterStreamingKey)
        storage.set(holdToDictateEnabled, forKey: Self.holdToDictateKey)
        storage.set(dictationAutoSend, forKey: Self.dictationAutoSendKey)
        storage.set(scrollDismissesKeyboard, forKey: Self.scrollDismissesKeyboardKey)
        storage.set(autoFocusComposerOnOpen, forKey: Self.autoFocusComposerKey)
        storage.set(swipeToOpenDrawers, forKey: Self.swipeToOpenDrawersKey)
        storage.set(
            Self.encodeStrings(agentNotifications.mutedEngines.sorted()),
            forKey: Self.agentNotificationMutedKey,
        )
        storage.set(notificationContentFilter.mode.rawValue, forKey: Self.notificationFilterModeKey)
        storage.set(
            Self.encodeStrings(notificationContentFilter.mutedKeywords),
            forKey: Self.notificationFilterKeywordsKey,
        )
        for kind in NotificationKind.allCases {
            storage.set(notifications.isEnabled(kind), forKey: Self.notificationsKey(kind))
        }
    }

    /// JSON-encode a string array for storage, where the storage protocol only
    /// carries booleans and strings.
    private static func encodeStrings(_ values: [String]) -> String {
        guard let data = try? JSONEncoder().encode(values),
              let text = String(data: data, encoding: .utf8)
        else { return "[]" }
        return text
    }

    /// Decode a JSON string array written by ``encodeStrings(_:)``. Anything
    /// unreadable reads as an empty array, which is the all-enabled default.
    private static func decodeStrings(_ raw: String?) -> [String] {
        guard let raw, let data = raw.data(using: .utf8),
              let values = try? JSONDecoder().decode([String].self, from: data)
        else { return [] }
        return values
    }

    /// Which notification kinds the host should be told to skip for this agent.
    ///
    /// An agent the operator muted suppresses every kind; otherwise the
    /// operator's per-kind switches decide.
    public func effectiveMutedKinds(for engine: String?) -> [String] {
        if let engine, !agentNotifications.isEnabled(for: engine) {
            return ["approval", "question", "turn_end"]
        }
        return notifications.mutedKinds
    }

    /// Whether a notification should be presented at all.
    ///
    /// The kind switch, the per-agent switch and the content filter all have to
    /// agree. An unknown kind is shown, the same rule ``NotificationKind``
    /// states.
    public func shouldPresentNotification(
        kind: NotificationKind?,
        engine: String,
        title: String,
        body: String,
    ) -> Bool {
        (kind.map(notifications.isEnabled) ?? true)
            && agentNotifications.isEnabled(for: engine)
            && notificationContentFilter.shouldPresent(title: title, body: body)
    }

    private enum CodingKeys: String, CodingKey {
        case liveActivitiesEnabled, notifications, localNetworkFirst, directConnection
        case guidedSendByDefault, enhanceWithDesktopModel
        case serverMode, selfHostedOrigin, selfHostedPin
        case appearanceTheme, accentTint, readingScale
        case expandThinkingByDefault, wrapCodeBlocks, typewriterStreaming
        case holdToDictateEnabled, dictationAutoSend, scrollDismissesKeyboard
        case autoFocusComposerOnOpen, swipeToOpenDrawers
        case agentNotifications, notificationContentFilter
    }

    /// Reads every field, defaulting any absent one to the current behaviour.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            liveActivitiesEnabled: try container.decodeIfPresent(Bool.self, forKey: .liveActivitiesEnabled) ?? true,
            notifications: try container.decodeIfPresent(NotificationPreferences.self, forKey: .notifications) ?? .allEnabled,
            localNetworkFirst: try container.decodeIfPresent(Bool.self, forKey: .localNetworkFirst) ?? false,
            directConnection: try container.decodeIfPresent(Bool.self, forKey: .directConnection) ?? false,
            guidedSendByDefault: try container.decodeIfPresent(Bool.self, forKey: .guidedSendByDefault) ?? false,
            enhanceWithDesktopModel: try container.decodeIfPresent(Bool.self, forKey: .enhanceWithDesktopModel) ?? false,
            serverMode: try container.decodeIfPresent(ServerMode.self, forKey: .serverMode) ?? .official,
            selfHostedOrigin: try container.decodeIfPresent(String.self, forKey: .selfHostedOrigin) ?? "",
            selfHostedPin: try container.decodeIfPresent(String.self, forKey: .selfHostedPin) ?? "",
            appearanceTheme: try container.decodeIfPresent(AppearanceTheme.self, forKey: .appearanceTheme) ?? .system,
            accentTint: try container.decodeIfPresent(AccentTint.self, forKey: .accentTint) ?? .mizar,
            readingScale: try container.decodeIfPresent(ReadingTextScale.self, forKey: .readingScale) ?? .standard,
            expandThinkingByDefault: try container.decodeIfPresent(Bool.self, forKey: .expandThinkingByDefault) ?? false,
            wrapCodeBlocks: try container.decodeIfPresent(Bool.self, forKey: .wrapCodeBlocks) ?? false,
            typewriterStreaming: try container.decodeIfPresent(Bool.self, forKey: .typewriterStreaming) ?? true,
            holdToDictateEnabled: try container.decodeIfPresent(Bool.self, forKey: .holdToDictateEnabled) ?? true,
            dictationAutoSend: try container.decodeIfPresent(Bool.self, forKey: .dictationAutoSend) ?? false,
            scrollDismissesKeyboard: try container.decodeIfPresent(Bool.self, forKey: .scrollDismissesKeyboard) ?? true,
            autoFocusComposerOnOpen: try container.decodeIfPresent(Bool.self, forKey: .autoFocusComposerOnOpen) ?? false,
            swipeToOpenDrawers: try container.decodeIfPresent(Bool.self, forKey: .swipeToOpenDrawers) ?? true,
            agentNotifications: try container.decodeIfPresent(AgentNotificationPreferences.self, forKey: .agentNotifications) ?? .allEnabled,
            notificationContentFilter: try container.decodeIfPresent(NotificationContentFilter.self, forKey: .notificationContentFilter) ?? .allowAll,
        )
    }
}
