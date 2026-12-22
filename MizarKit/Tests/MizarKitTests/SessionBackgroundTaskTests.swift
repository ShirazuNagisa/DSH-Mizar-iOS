//
//  SessionBackgroundTaskTests.swift
//  MizarKitTests
//
//  The background-task frame is epoch milliseconds, and an unknown status
//  must not throw the list away.
//

import Foundation
import Testing
@testable import MizarKit

@Suite("Session background tasks")
struct SessionBackgroundTaskTests {
    @Test("A frame decodes epoch milliseconds and optional endings")
    func decodesFrame() throws {
        let json = """
        {
          "sessionId": "s1",
          "tasks": [
            {
              "id": "t1",
              "kind": "shell",
              "label": "npm test",
              "status": "running",
              "startedAt": 1700000000000
            },
            {
              "id": "t2",
              "kind": "shell",
              "label": "build",
              "status": "completed",
              "startedAt": 1700000000000,
              "finishedAt": 1700000005000,
              "detail": "ok",
              "exitCode": 0
            }
          ]
        }
        """
        let frame = try JSONDecoder().decode(SessionBackgroundTasksFrame.self, from: Data(json.utf8))
        #expect(frame.sessionId == "s1")
        #expect(frame.tasks.count == 2)
        #expect(frame.tasks[0].isRunning)
        #expect(frame.tasks[0].startedAt == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(frame.tasks[1].status == .completed)
        #expect(frame.tasks[1].finishedAt == Date(timeIntervalSince1970: 1_700_000_005))
        #expect(frame.tasks[1].exitCode == 0)
        #expect(frame.tasks[1].detail == "ok")
    }

    @Test("Unknown statuses degrade, and running tasks sort first")
    func unknownAndOrder() throws {
        let json = """
        {"id":"t","kind":"x","label":"odd","status":"banana","startedAt":10}
        """
        let task = try JSONDecoder().decode(SessionBackgroundTask.self, from: Data(json.utf8))
        #expect(task.status == .failed)
        #expect(!task.isRunning)

        let running = SessionBackgroundTask(
            id: "r", kind: "shell", label: "run", status: .running,
            startedAt: Date(timeIntervalSince1970: 20),
        )
        let older = SessionBackgroundTask(
            id: "a", kind: "shell", label: "old", status: .completed,
            startedAt: Date(timeIntervalSince1970: 1),
            finishedAt: Date(timeIntervalSince1970: 5),
        )
        let newer = SessionBackgroundTask(
            id: "b", kind: "shell", label: "new", status: .killed,
            startedAt: Date(timeIntervalSince1970: 2),
            finishedAt: Date(timeIntervalSince1970: 30),
        )
        #expect(SessionBackgroundTask.ordered([older, newer, running]).map(\.id) == ["r", "b", "a"])
    }
}
