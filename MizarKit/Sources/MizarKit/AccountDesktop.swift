//
//  AccountDesktop.swift
//  MizarKit
//
//  The computers an account can reach, and what it takes to open one.
//
//  Discovery is the relay's answer, not something the phone derives: a computer
//  is online because its tunnel is up, and the room is where that tunnel
//  answers. The token is minted by the computer itself, at the relay's request,
//  when the phone asks to connect — it is the same kind of credential pairing
//  issues, so the rest of the client treats it the same way.
//

import Foundation

/// One computer of the signed-in account.
public struct AccountDesktop: Codable, Sendable, Equatable, Identifiable {
    /// The computer's device id in the account.
    public let deviceId: String
    /// What the computer calls itself.
    public let name: String
    /// The hardware model, e.g. `Mac16,10`.
    public let model: String
    /// `macos`, `windows`, … as the computer reported it.
    public let platform: String
    /// The relay's stable kind. Old caches and relay responses omit it.
    public let deviceKind: String?
    /// Whether its tunnel is connected right now.
    public let online: Bool
    /// The relay room it answers in, once it has one.
    public let room: String?
    /// When the account revoked this device's login, in epoch milliseconds on
    /// the wire. Absence is the old-cache default and means no revocation has
    /// been reported, not that the device was removed.
    public let revokedAt: Date?

    private enum CodingKeys: String, CodingKey {
        case deviceId
        case name
        case model
        case platform
        case deviceKind
        case online
        case room
        case revokedAt
    }

    public var id: String { deviceId }

    /// Whether the reported platform is a phone or tablet.
    ///
    /// This check deliberately precedes desktop-role checks. A mobile client
    /// that misreports `deviceKind` must not enter the desktop roster.
    public var isMobile: Bool {
        ["ios", "android", "ipados"].contains(
            platform.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
        )
    }

    /// Whether this row belongs in the desktop roster.
    public var isDesktopMember: Bool {
        if isMobile { return false }
        let kind = deviceKind?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if kind == "desktop" { return true }
        return ["macos", "windows", "linux"].contains(
            platform.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
        )
    }

    public init(
        deviceId: String,
        name: String,
        model: String = "",
        platform: String = "macos",
        deviceKind: String? = nil,
        online: Bool,
        room: String? = nil,
        revokedAt: Date? = nil,
    ) {
        self.deviceId = deviceId
        self.name = name
        self.model = model
        self.platform = platform
        self.deviceKind = deviceKind
        self.online = online
        self.room = room
        self.revokedAt = revokedAt
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        deviceId = try values.decode(String.self, forKey: .deviceId)
        name = try values.decode(String.self, forKey: .name)
        model = try values.decodeIfPresent(String.self, forKey: .model) ?? ""
        platform = try values.decodeIfPresent(String.self, forKey: .platform) ?? "macos"
        deviceKind = try values.decodeIfPresent(String.self, forKey: .deviceKind)
        online = try values.decodeIfPresent(Bool.self, forKey: .online) ?? false
        room = try values.decodeIfPresent(String.self, forKey: .room)
        revokedAt = try values.decodeIfPresent(Date.self, forKey: .revokedAt)
    }
}

/// The complete official desktop directory.
///
/// `complete` is required. A relay that omits it, sends `false`, or omits the
/// `desktops` array cannot authorize the phone to interpret that answer as an
/// authoritative zero-desktop roster.
public struct AccountDesktopDirectory: Codable, Sendable, Equatable {
    public let complete: Bool
    public let desktops: [AccountDesktop]
    /// Explicit account removals. Absence from `desktops` alone is never an
    /// authoritative removal, and older relays default this to empty.
    public let removedDesktopIds: [String]

    public init(
        complete: Bool,
        desktops: [AccountDesktop],
        removedDesktopIds: [String] = [],
    ) {
        self.complete = complete
        self.desktops = desktops.filter(\.isDesktopMember)
        self.removedDesktopIds = removedDesktopIds
    }

    /// The rows that are required desktops. Membership still comes from the
    /// complete directory, so mobile and unknown devices cannot enter by
    /// accident.
    public var requiredDesktops: [AccountDesktop] {
        desktops
    }

    private enum CodingKeys: String, CodingKey {
        case complete
        case desktops
        case removedDesktopIds
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        complete = try values.decode(Bool.self, forKey: .complete)
        desktops = try values.decode([AccountDesktop].self, forKey: .desktops)
            .filter(\.isDesktopMember)
        removedDesktopIds = try values.decodeIfPresent(
            [String].self,
            forKey: .removedDesktopIds,
        ) ?? []
    }
}

/// What `/account/v1/connect` hands back: where the computer is, and the token
/// it just minted for this phone.
public struct DesktopConnection: Codable, Sendable, Equatable {
    /// The relay room, as the relay named it.
    public let room: String
    /// The Mizar token to present on the socket.
    public let token: String

    public init(room: String, token: String) {
        self.room = room
        self.token = token
    }
}

/// A short-lived read-only onboarding connection.
public struct BootstrapReadConnection: Codable, Sendable, Equatable {
    /// Host-only discovery scope used before selecting an installed engine.
    public static let discoveryEngine = "discovery"

    public let room: String
    public let token: String
    public let mode: String
    public let expiresInMs: Int

    public init(room: String, token: String, mode: String, expiresInMs: Int) {
        self.room = room
        self.token = token
        self.mode = mode
        self.expiresInMs = expiresInMs
    }
}
