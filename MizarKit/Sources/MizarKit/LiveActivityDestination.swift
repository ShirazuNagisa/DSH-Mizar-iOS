import Foundation

/// A destination always keeps the desktop identity alongside its session.
public enum LiveActivityDestination: Hashable, Sendable, Identifiable {
    case overview
    case session(hostId: String, sessionId: String)
    case approval(hostId: String, sessionId: String, requestId: String)

    public var id: String { url.absoluteString }
    public var url: URL {
        var components = URLComponents()
        components.scheme = "dshmizar"
        components.host = "activity"
        switch self {
        case .overview: components.path = "/overview"
        case let .session(host, session):
            components.path = "/session"
            components.queryItems = [.init(name: "host", value: host), .init(name: "session", value: session)]
        case let .approval(host, session, request):
            components.path = "/approval"
            components.queryItems = [.init(name: "host", value: host), .init(name: "session", value: session), .init(name: "request", value: request)]
        }
        return components.url!
    }
    public init?(url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "dshmizar", parts.host == "activity" else { return nil }
        func field(_ name: String) -> String? {
            let matches = (parts.queryItems ?? []).filter { $0.name == name }
            guard matches.count == 1, let value = matches[0].value, !value.isEmpty else { return nil }
            return value
        }
        switch parts.path {
        case "/overview": self = .overview
        case "/session":
            guard let host = field("host"), let session = field("session") else { return nil }
            self = .session(hostId: host, sessionId: session)
        case "/approval":
            guard let host = field("host"), let session = field("session"), let request = field("request") else { return nil }
            self = .approval(hostId: host, sessionId: session, requestId: request)
        default: return nil
        }
    }
}

public extension LiveActivityDestination {
    /// Where a tap on the activity's one focus should land.
    ///
    /// The rule is the card's own: a pending approval wins and names itself;
    /// when that request cannot be opened exactly (an older payload carries no
    /// request id) its session is the next best destination. Otherwise the card
    /// is about the session that has been running longest, or -- when nothing
    /// runs -- the first row it still draws. `.overview` is only the answer
    /// when no row carries the host identity an in-app selection needs, which
    /// includes payloads posted before multi-host sessions existed.
    static func focus(
        state: LiveActivityState,
        selectedApproval: LiveActivityApproval? = nil,
    ) -> LiveActivityDestination {
        if selectedApproval != nil || state.approvalCount > 0 {
            if let approval = selectedApproval {
                if !approval.hostId.isEmpty, !approval.sessionId.isEmpty, !approval.requestId.isEmpty {
                    return .approval(
                        hostId: approval.hostId,
                        sessionId: approval.sessionId,
                        requestId: approval.requestId,
                    )
                }
                if let row = state.rows.first(where: { $0.hostId == approval.hostId && $0.id == approval.sessionId }),
                   let destination = session(for: row) {
                    return destination
                }
            }
            return .overview
        }
        guard let row = runningRow(in: state) ?? state.rows.first else { return .overview }
        return session(for: row) ?? .overview
    }

    /// The conversation a row names, or `nil` when the row has no host identity
    /// to route with.
    static func session(for row: LiveActivityRow) -> LiveActivityDestination? {
        guard !row.hostId.isEmpty, !row.id.isEmpty else { return nil }
        return .session(hostId: row.hostId, sessionId: row.id)
    }

    /// The same "longest running, ties by collision-safe identity" rule the
    /// island uses to pick its heading.
    private static func runningRow(in state: LiveActivityState) -> LiveActivityRow? {
        state.rows.filter { $0.status == .running }.min {
            if $0.countingSince != $1.countingSince { return $0.countingSince < $1.countingSince }
            return $0.compositeId < $1.compositeId
        }
    }
}
