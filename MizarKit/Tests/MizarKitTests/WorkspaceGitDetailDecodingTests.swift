//
//  WorkspaceGitDetailDecodingTests.swift
//  MizarKitTests
//
//  Wire contract for `session.workspaceGitDetail` and
//  `session.workspaceGitDiff`. The detail list is optional and may carry
//  unknown future statuses; a newer host must not blank the card.
//

import Foundation
import Testing
@testable import MizarKit

@Suite("WorkspaceGitDetailDecoding")
struct WorkspaceGitDetailDecodingTests {
    private func decodeDetail(_ json: String) throws -> SessionWorkspaceGitDetailResult {
        try JSONDecoder().decode(SessionWorkspaceGitDetailResult.self, from: Data(json.utf8))
    }

    private func decodeDiff(_ json: String) throws -> SessionWorkspaceGitDiffResult {
        try JSONDecoder().decode(SessionWorkspaceGitDiffResult.self, from: Data(json.utf8))
    }

    @Test("decodes the full detail answer")
    func decodesFullDetail() throws {
        let result = try decodeDetail(#"""
        {
          "sessionId": "dsh:session-1",
          "detail": {
            "branch": "main",
            "detached": false,
            "head": "447f6cc",
            "files": 3,
            "additions": 42,
            "deletions": 9,
            "truncated": false,
            "entries": [
              {
                "path": "src/main.rs",
                "oldPath": null,
                "status": "modified",
                "additions": 30,
                "deletions": 9,
                "isBinary": false
              },
              {
                "path": "src/lib.rs",
                "oldPath": null,
                "status": "added",
                "additions": 12,
                "deletions": 0,
                "isBinary": false
              },
              {
                "path": "assets/logo.png",
                "oldPath": null,
                "status": "untracked",
                "additions": 0,
                "deletions": 0,
                "isBinary": true
              }
            ]
          }
        }
        """#)
        #expect(result.sessionId == "dsh:session-1")
        let detail = try #require(result.detail)
        #expect(detail.branch == "main")
        #expect(detail.detached == false)
        #expect(detail.head == "447f6cc")
        #expect(detail.files == 3)
        #expect(detail.additions == 42)
        #expect(detail.deletions == 9)
        #expect(detail.truncated == false)
        #expect(detail.summary == WorkspaceGitStatus(files: 3, additions: 42, deletions: 9))
        #expect(detail.entries.count == 3)
        #expect(detail.entries[0].id == "src/main.rs")
        #expect(detail.entries[0].status == .modified)
        #expect(detail.entries[1].status == .added)
        #expect(detail.entries[2].isBinary)
        #expect(detail.entries[2].status == .untracked)
    }

    @Test("empty change list and null detail both decode")
    func decodesEmptyAndNull() throws {
        let empty = try decodeDetail(#"""
        {"sessionId":"s-1","detail":{"branch":"trunk","detached":false,"head":"abc1234","files":0,"additions":0,"deletions":0,"truncated":false,"entries":[]}}
        """#)
        #expect(empty.detail?.entries.isEmpty == true)
        #expect(empty.detail?.files == 0)

        let noRepo = try decodeDetail(#"{"sessionId":"s-1","detail":null}"#)
        #expect(noRepo.sessionId == "s-1")
        #expect(noRepo.detail == nil)

        let absent = try decodeDetail(#"{"sessionId":"s-1"}"#)
        #expect(absent.detail == nil)
    }

    @Test("unknown statuses fall back to modified")
    func unknownStatusFallsBack() throws {
        let result = try decodeDetail(#"""
        {
          "sessionId": "s-1",
          "detail": {
            "branch": null,
            "detached": true,
            "head": null,
            "files": 1,
            "additions": 1,
            "deletions": 1,
            "truncated": true,
            "entries": [
              {
                "path": "future.txt",
                "oldPath": null,
                "status": "typechanged",
                "additions": 1,
                "deletions": 1,
                "isBinary": false
              }
            ]
          }
        }
        """#)
        let detail = try #require(result.detail)
        #expect(detail.branch == nil)
        #expect(detail.detached)
        #expect(detail.head == nil)
        #expect(detail.truncated)
        #expect(detail.entries.first?.status == .modified)
    }

    @Test("rename carries oldPath")
    func decodesRename() throws {
        let result = try decodeDetail(#"""
        {
          "sessionId": "s-1",
          "detail": {
            "branch": "feature/diff",
            "detached": false,
            "head": "deadbee",
            "files": 1,
            "additions": 0,
            "deletions": 0,
            "truncated": false,
            "entries": [
              {
                "path": "Sources/New.swift",
                "oldPath": "Sources/Old.swift",
                "status": "renamed",
                "additions": 0,
                "deletions": 0,
                "isBinary": false
              }
            ]
          }
        }
        """#)
        let entry = try #require(result.detail?.entries.first)
        #expect(entry.oldPath == "Sources/Old.swift")
        #expect(entry.status == .renamed)
        #expect(entry.additions == 0)
        #expect(entry.deletions == 0)
    }

    @Test("decodes all known statuses")
    func decodesKnownStatuses() throws {
        let statuses: [WorkspaceGitFileStatus] = [
            .modified, .added, .deleted, .renamed, .copied, .untracked,
        ]
        for status in statuses {
            let json = #"{"path":"a","oldPath":null,"status":"\#(status.rawValue)","additions":0,"deletions":0,"isBinary":false}"#
            let entry = try JSONDecoder().decode(WorkspaceGitFileEntry.self, from: Data(json.utf8))
            #expect(entry.status == status)
        }
    }

    @Test("decodes a normal diff")
    func decodesDiff() throws {
        let result = try decodeDiff(#"""
        {
          "sessionId": "dsh:session-1",
          "diff": {
            "path": "src/main.rs",
            "status": "modified",
            "additions": 30,
            "deletions": 9,
            "isBinary": false,
            "truncated": false,
            "patch": "diff --git a/src/main.rs b/src/main.rs\n--- a/src/main.rs\n+++ b/src/main.rs\n@@ -1 +1 @@\n-old\n+new\n"
          }
        }
        """#)
        #expect(result.sessionId == "dsh:session-1")
        let diff = try #require(result.diff)
        #expect(diff.path == "src/main.rs")
        #expect(diff.status == .modified)
        #expect(diff.additions == 30)
        #expect(diff.deletions == 9)
        #expect(!diff.isBinary)
        #expect(!diff.truncated)
        #expect(diff.patch.contains("@@ -1 +1 @@"))
    }

    @Test("null diff, binary and truncated diff decode")
    func decodesDiffVariants() throws {
        let none = try decodeDiff(#"{"sessionId":"s-1","diff":null}"#)
        #expect(none.diff == nil)

        let binary = try decodeDiff(#"""
        {
          "sessionId": "s-1",
          "diff": {
            "path": "logo.png",
            "status": "added",
            "additions": 0,
            "deletions": 0,
            "isBinary": true,
            "truncated": false,
            "patch": ""
          }
        }
        """#)
        #expect(binary.diff?.isBinary == true)
        #expect(binary.diff?.patch.isEmpty == true)

        let truncated = try decodeDiff(#"""
        {
          "sessionId": "s-1",
          "diff": {
            "path": "big.txt",
            "status": "modified",
            "additions": 5000,
            "deletions": 20,
            "isBinary": false,
            "truncated": true,
            "patch": "@@ -1 +1 @@\n-a\n+b"
          }
        }
        """#)
        #expect(truncated.diff?.truncated == true)
        #expect(truncated.diff?.additions == 5000)
    }
}
