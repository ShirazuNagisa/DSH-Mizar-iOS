//
//  RemoteDelegationPortal.swift
//  DSH-Mizar
//
//  Where an AGI Mizar Remote hop should land.
//
//  The decision is pure: the same inputs always pick the same hop, and the
//  model is the only thing that opens a host, an engine or a session. A second
//  connection state machine here would race the one the rest of the app
//  already trusts.
//

import Foundation
import MizarKit

/// One side of a delegation hop, caller or callee.
struct RemoteDelegationEndpoint: Equatable, Sendable {
    var hostId: String?
    var hostName: String
    var engine: String
    var sessionId: String
    var archived: Bool
}

/// What the model should do with a hop. It does not open anything itself.
enum RemoteDelegationDecision: Equatable, Sendable {
    /// Already on this host and engine. Select the session, archived or not.
    case selectSession(sessionId: String, archived: Bool)
    /// This host, a different engine.
    case switchEngine(engine: String, sessionId: String, archived: Bool)
    /// A different host that can be reached.
    case switchHost(hostId: String, engine: String, sessionId: String, archived: Bool)
    /// A different host is offline and this phone already has the transcript.
    case openOfflineCache(hostId: String, engine: String, sessionId: String, hostName: String)
    /// A different host is offline and there is nothing local to open. Stay.
    case stayOffline(hostName: String)
}

/// The hop rules shared by the caller arrow and the return arrow.
enum RemoteDelegationPortal {
    static func endpoint(from target: DelegationTarget) -> RemoteDelegationEndpoint {
        RemoteDelegationEndpoint(
            hostId: blankToNil(target.targetHostId),
            hostName: target.targetHostName,
            engine: target.targetEngine,
            sessionId: target.targetSessionId,
            archived: target.archived,
        )
    }

    static func endpoint(from provenance: DelegationProvenance) -> RemoteDelegationEndpoint {
        RemoteDelegationEndpoint(
            hostId: blankToNil(provenance.callerHostId),
            hostName: provenance.callerHostName,
            engine: provenance.callerEngine,
            sessionId: provenance.callerSessionId,
            archived: false,
        )
    }

    /// Pick the hop.
    ///
    /// A missing destination host means "this machine". Offline and the cache
    /// only matter once the host id is a different computer: an archived
    /// session on the computer already open is still opened by its id.
    static func decide(
        currentHostId: String?,
        currentEngine: String,
        destination: RemoteDelegationEndpoint,
        hostOnline: Bool,
        cacheAvailable: Bool,
    ) -> RemoteDelegationDecision {
        var destination = destination
        let resolvedEngine = destination.engine.trimmingCharacters(in: .whitespacesAndNewlines)
        if resolvedEngine.isEmpty {
            destination.engine = currentEngine
        }
        let currentHost = blankToNil(currentHostId)
        let destinationHost = blankToNil(destination.hostId)
        let sameHost = destinationHost == nil || destinationHost == currentHost
        if sameHost {
            if sameEngine(destination.engine, currentEngine) {
                return .selectSession(
                    sessionId: destination.sessionId,
                    archived: destination.archived,
                )
            }
            return .switchEngine(
                engine: destination.engine,
                sessionId: destination.sessionId,
                archived: destination.archived,
            )
        }
        let hostId = destinationHost ?? ""
        let hostName = displayName(destination)
        if hostOnline {
            return .switchHost(
                hostId: hostId,
                engine: destination.engine,
                sessionId: destination.sessionId,
                archived: destination.archived,
            )
        }
        if cacheAvailable {
            return .openOfflineCache(
                hostId: hostId,
                engine: destination.engine,
                sessionId: destination.sessionId,
                hostName: hostName,
            )
        }
        return .stayOffline(hostName: hostName)
    }

    static func sameEngine(_ lhs: String, _ rhs: String) -> Bool {
        let left = lhs.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let right = rhs.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !left.isEmpty && left == right
    }

    /// The route word on the detail card: this device, the LAN, or a remote link.
    static func routeTitle(_ route: String) -> String {
        switch route {
        case "local": return String(localized: "On this device")
        case "lan": return String(localized: "Local network")
        case "wan": return String(localized: "Remote")
        default:
            let trimmed = route.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? String(localized: "Remote") : trimmed
        }
    }

    static func engineTitle(_ raw: String) -> String {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return AgentEngine(rawValue: key)?.title ?? raw
    }

    /// The one line in the peek capsule.
    static func peekLine(provenance: DelegationProvenance) -> String {
        if provenance.route == "local" {
            return String(
                format: String(localized: "Remote Subagent · from this device's %@"),
                engineTitle(provenance.callerEngine),
            )
        }
        let name = provenance.callerHostName.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = name.isEmpty ? engineTitle(provenance.callerEngine) : name
        return String(format: String(localized: "Remote Subagent · from %@"), host)
    }

    static func offlineNotice(hostName: String) -> String {
        String(format: String(localized: "Target host %@ is currently offline"), hostName)
    }

    static func offlineCacheNotice(hostName: String) -> String {
        String(format: String(localized: "Showing a saved copy. %@ is offline."), hostName)
    }

    private static func displayName(_ destination: RemoteDelegationEndpoint) -> String {
        let name = destination.hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return name }
        return blankToNil(destination.hostId) ?? ""
    }

    private static func blankToNil(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
