//
//  SelfHostHTTPSTests.swift
//  DSH-MizarTests
//
//  Real TLS against a loopback relay stand-in. The suite skips when that
//  stand-in is not running, so a normal pre-merge does not require it.
//

import Foundation
import MizarKit
import Testing

@Suite("Self-hosted HTTPS")
struct SelfHostHTTPSTests {
    private static let origin = "https://127.0.0.1:47623"
    private static let pin = "e2e-pin"
    private static let authority = "127.0.0.1:47623"

    @Test(
        "trusted HTTPS probe, directory pairing, and an authoritative empty first screen",
        // This SDK's Testing module has no `Skip` error. The async trait is
        // the skip, and the comment is the string the harness looks for.
        .enabled("self-host fixture is not running") {
            let opened = await ServerProbe.check(
                origin: SelfHostHTTPSTests.origin,
                pin: SelfHostHTTPSTests.pin,
            )
            if case .failure(.network) = opened { return false }
            return true
        },
    )
    func trustedProbeDirectoryAndEmptyFirstScreen() async throws {
        let opened = await ServerProbe.check(origin: Self.origin, pin: Self.pin)
        guard case .success(let health) = opened else {
            Issue.record("ServerProbe did not accept the trusted origin: \(opened)")
            return
        }
        #expect(health.product == "dsh-mizar-relay")
        #expect(health.version == 1)
        #expect(health.requiresPin)

        let missingPin = await ServerProbe.check(origin: Self.origin, pin: "")
        #expect(missingPin == .failure(.pinRequired))
        let wrongPin = await ServerProbe.check(origin: Self.origin, pin: "not-the-pin")
        #expect(wrongPin == .failure(.pinInvalid))

        let directory = SelfHostedDirectoryClient(origin: Self.origin, pin: Self.pin)
        let wrongDirectory = await SelfHostedDirectoryClient(
            origin: Self.origin,
            pin: "not-the-pin",
        ).list()
        #expect(wrongDirectory == .failure(.pinInvalid))
        let listed = await directory.list()
        guard case .success(let desktops) = listed else {
            Issue.record("directory list failed: \(listed)")
            return
        }
        #expect(desktops.count == 1)
        #expect(desktops.first?.deviceId == "mock-host-0000-4000-8000-000000000000")
        #expect(desktops.first?.room == "selfhost-e2e")

        let paired = try await Self.pair()
        #expect(paired == "mz_mock_token")

        let reset = try await Self.get("/reset?onboarding=empty")
        #expect(reset.statusCode == 200)

        let connection = MizarConnection(
            configuration: .init(
                authority: Self.authority,
                token: paired,
                secure: true,
                engine: "dsh",
                subscribeToStateChanges: false,
                requestTimeout: .seconds(20),
                handshakeTimeout: .seconds(20),
            ),
        )
        _ = try await connection.connect()
        defer { Task { await connection.disconnect() } }

        let info = try await connection.call("host.info", as: HostInfoProbe.self)
        #expect(info.hostId == "mock-host-0000-4000-8000-000000000000")
        #expect(info.plugin?.capabilities?.contains("ios.bootstrap.v1") == true)

        let sessions = try await connection.call(
            "session.list",
            payload: .object(["bootstrapEngine": .string("dsh")]),
            as: ItemList.self,
        )
        let workspaces = try await connection.call(
            "workspace.list",
            payload: .object(["bootstrapEngine": .string("dsh")]),
            as: WorkspaceList.self,
        )
        #expect(sessions.items.isEmpty)
        #expect(workspaces.complete)
        #expect(workspaces.items.isEmpty)
    }

    private static func pair() async throws -> String {
        let url = try #require(URL(string: origin + "/mizar/v1/pair"))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(#"{"code":"MOCK-CODE"}"#.utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        let http = try #require(response as? HTTPURLResponse)
        #expect(http.statusCode == 200)
        let body = try JSONDecoder().decode(PairAnswer.self, from: data)
        return body.deviceToken
    }

    private static func get(_ path: String) async throws -> HTTPURLResponse {
        let url = try #require(URL(string: origin + path))
        let (_, response) = try await URLSession.shared.data(from: url)
        return try #require(response as? HTTPURLResponse)
    }

    private struct HostInfoProbe: Decodable {
        let hostId: String
        let plugin: Plugin?
        struct Plugin: Decodable {
            let capabilities: [String]?
        }
    }

    private struct ItemList: Decodable {
        let items: [Item]
        struct Item: Decodable {
            let sessionId: String?
        }
    }

    private struct WorkspaceList: Decodable {
        let items: [Item]
        let complete: Bool
        struct Item: Decodable {
            let workspaceId: String?
        }
    }

    private struct PairAnswer: Decodable {
        let deviceToken: String
    }
}
