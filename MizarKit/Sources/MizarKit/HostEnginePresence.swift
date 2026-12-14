//
//  HostEnginePresence.swift
//  MizarKit
//
//  Engine status arrives in two shapes. `host.info` lists snapshot rows keyed
//  by `id`, while `engine_status` events serialize the host's EngineStatus with
//  the key `engine`. Keeping the event model separate from HostEngine prevents
//  a live event from failing to decode merely because it is not a snapshot row.
//

import Foundation

/// The capability fields carried beside a live engine status.
///
/// EngineStatus embeds the host's full capability record. Presence only needs
/// the attachment answer today, and unknown booleans remain harmless because
/// Codable ignores keys that are not declared here.
public struct HostEngineStatusCapabilities: Codable, Sendable, Equatable {
    public let attachments: Bool?

    public init(attachments: Bool? = nil) {
        self.attachments = attachments
    }
}

/// One engine in an `engine_status` event's `data.status`.
public struct HostEngineStatus: Decodable, Sendable, Equatable, Identifiable {
    public let engine: String
    public let connected: Bool?
    public let engaged: Bool?
    public let available: Bool?
    public let configured: Bool?
    public let detail: String?
    public let capabilities: HostEngineStatusCapabilities?
    public let sessions: Int?

    public var id: String { engine }

    private enum CodingKeys: String, CodingKey {
        case engine, id
        case connected, engaged, available, configured, detail, capabilities, sessions
    }

    /// Decodes the current `engine` key and the older `id` spelling.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if let engine = try values.decodeIfPresent(String.self, forKey: .engine) {
            self.engine = engine
        } else if let id = try values.decodeIfPresent(String.self, forKey: .id) {
            engine = id
        } else {
            throw DecodingError.keyNotFound(
                CodingKeys.engine,
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "engine status has neither engine nor id",
                ),
            )
        }
        connected = try values.decodeIfPresent(Bool.self, forKey: .connected)
        engaged = try values.decodeIfPresent(Bool.self, forKey: .engaged)
        available = try values.decodeIfPresent(Bool.self, forKey: .available)
        configured = try values.decodeIfPresent(Bool.self, forKey: .configured)
        detail = try values.decodeIfPresent(String.self, forKey: .detail)
        capabilities = try values.decodeIfPresent(
            HostEngineStatusCapabilities.self,
            forKey: .capabilities,
        )
        sessions = try values.decodeIfPresent(Int.self, forKey: .sessions)
    }

    /// Folds a live event over the matching `host.info` row.
    ///
    /// The event owns bridge fields. The snapshot still owns fields the event
    /// has never carried, including its product label and read capabilities.
    public func merged(into previous: HostEngine?) -> HostEngine {
        HostEngine(
            id: engine,
            label: previous?.label,
            connected: connected ?? previous?.connected,
            engaged: engaged ?? previous?.engaged,
            available: available ?? previous?.available,
            configured: configured ?? previous?.configured,
            detail: detail ?? previous?.detail,
            attachments: capabilities?.attachments ?? previous?.attachments,
            capabilities: previous?.capabilities,
        )
    }
}

/// The payload of `ApiEvent::EngineStatus`.
public struct HostEngineStatusEvent: Decodable, Sendable, Equatable {
    public let status: HostEngineStatus

    public init(status: HostEngineStatus) {
        self.status = status
    }
}

/// Orders snapshots and live events for one connection.
///
/// `host.info` is a request, so its answer can arrive after an event that was
/// emitted while it was in flight. A snapshot token is taken before the request
/// starts. An event received after that token wins over the eventual snapshot,
/// while the snapshot still supplies fields the event does not carry. Tokens
/// also prevent two overlapping snapshots from applying out of order.
public struct HostEnginePresenceState: Sendable, Equatable {
    private var rows: [String: HostEngine] = [:]
    private var lastEvent: [String: UInt64] = [:]
    private var lastSnapshot: UInt64 = 0
    private var clock: UInt64 = 0

    public init() {}

    /// Clear all ordering and presence facts when the socket changes.
    public mutating func reset() {
        // Keep the clock monotonic so an already-started snapshot for the old
        // socket cannot collide with the replacement connection's tokens.
        clock &+= 1
        lastSnapshot = clock
        rows.removeAll()
        lastEvent.removeAll()
    }

    /// The current rows in stable engine-name order.
    public var engines: [HostEngine] {
        rows.keys.sorted().compactMap { rows[$0] }
    }

    /// Marks the instant a `host.info` request starts.
    public mutating func beginSnapshot() -> UInt64 {
        clock &+= 1
        return clock
    }

    /// Merge one live event and return the row now visible for its engine.
    @discardableResult
    public mutating func apply(_ event: HostEngineStatusEvent) -> HostEngine {
        clock &+= 1
        let status = event.status
        lastEvent[status.engine] = clock
        let engine = status.merged(into: rows[status.engine])
        rows[status.engine] = engine
        return engine
    }

    /// Apply a snapshot that started at `token`.
    ///
    /// An older snapshot is ignored. For a current snapshot, an event received
    /// after the request started is folded over the snapshot row so its newer
    /// bridge state survives while the snapshot fills label and capabilities.
    public mutating func applySnapshot(_ engines: [HostEngine], startedAt token: UInt64) {
        guard token >= lastSnapshot else { return }
        lastSnapshot = token

        let eventRows = rows.filter { engine, _ in
            (lastEvent[engine] ?? 0) > token
        }
        let snapshotIDs = Set(engines.map(\.id))
        rows = engines.reduce(into: [:]) { result, snapshot in
            if let event = eventRows[snapshot.id] {
                result[snapshot.id] = event.merging(snapshot: snapshot)
            } else {
                result[snapshot.id] = snapshot
            }
        }
        // A live event may name an engine the late snapshot predates. Keeping
        // it is what lets a newly started fourth engine appear immediately.
        for (id, event) in eventRows where !snapshotIDs.contains(id) {
            rows[id] = event
        }
    }
}

private extension HostEngine {
    /// Keep this row's bridge state while filling gaps from a snapshot.
    func merging(snapshot: HostEngine) -> HostEngine {
        HostEngine(
            id: snapshot.id,
            label: snapshot.label ?? label,
            connected: connected ?? snapshot.connected,
            engaged: engaged ?? snapshot.engaged,
            available: available ?? snapshot.available,
            configured: configured ?? snapshot.configured,
            detail: detail ?? snapshot.detail,
            attachments: attachments ?? snapshot.attachments,
            capabilities: snapshot.capabilities ?? capabilities,
        )
    }
}
