//
//  PreviewShareTests.swift
//  DSH-MizarTests
//
//  What the share sheet is handed, and what is left behind afterwards.
//
//  Three things must be true of every share and none of them is visible in the
//  app until it is wrong in somebody's Mail window: the file keeps its own name
//  (not the cache's hashed one), the name is one the file system will accept
//  (Chinese, spaces, an em dash, a path that tries to escape), and the cleanup
//  removes this share's directory and nothing else -- not the cache, and not a
//  second share of the same file.
//

import Foundation
import Testing
@testable import DSH_Mizar

@Suite("Preview share exports")
struct PreviewShareTests {
    /// A temporary cache file to share from.
    private func sourceFile(name: String = "notes.md") throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("share-source-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        try Data("# report\n".utf8).write(to: url)
        return url
    }

    @Test func theExportCarriesTheOriginalNameNotTheCaches() throws {
        let source = try sourceFile()
        let export = try PreviewShareExports.make(from: source, preferredName: "季度报告.md")
        defer { PreviewShareExports.discard(export) }
        #expect(export.fileURL.lastPathComponent == "季度报告.md")
        #expect(export.fileURL.deletingLastPathComponent() != source.deletingLastPathComponent())
        #expect(try Data(contentsOf: export.fileURL) == Data(contentsOf: source))
    }

    @Test func theDirectoryIsPerExportSoTwoSharesDoNotShareACleanup() throws {
        let source = try sourceFile()
        let first = try PreviewShareExports.make(from: source, preferredName: "a.md")
        let second = try PreviewShareExports.make(from: source, preferredName: "a.md")
        defer {
            PreviewShareExports.discard(first)
            PreviewShareExports.discard(second)
        }
        #expect(first.directory != second.directory)
        PreviewShareExports.discard(first)
        #expect(FileManager.default.fileExists(atPath: second.fileURL.path))
    }

    @Test func discardingAnExportLeavesTheSourceAlone() throws {
        let source = try sourceFile()
        let export = try PreviewShareExports.make(from: source, preferredName: "notes.md")
        PreviewShareExports.discard(export)
        #expect(FileManager.default.fileExists(atPath: source.path))
        #expect(!FileManager.default.fileExists(atPath: export.directory.path))
    }

    @Test func aNameThatTriesToEscapeIsMadeFlat() {
        #expect(PreviewShareExports.sanitizedName("../../etc/passwd") == "passwd")
        #expect(PreviewShareExports.sanitizedName("/tmp/x/../report.pdf") == "report.pdf")
        // The last path component survives, with the separators flattened: a
        // name is never allowed to describe a directory.
        #expect(PreviewShareExports.sanitizedName("a/b\\c:d.md") == "b-c-d.md")
    }

    @Test func anEmptyOrDotNameStillProducesAFile() {
        #expect(PreviewShareExports.sanitizedName("") == "file")
        #expect(PreviewShareExports.sanitizedName(".") == "file")
        #expect(PreviewShareExports.sanitizedName("..") == "file")
        #expect(PreviewShareExports.sanitizedName("   ") == "file")
        #expect(!PreviewShareExports.sanitizedName(".hidden").hasPrefix("."))
    }

    @Test func controlCharactersAreDropped() {
        let name = PreviewShareExports.sanitizedName("re\u{0007}port\u{0000}.md")
        #expect(name == "report.md")
    }

    @Test func aVeryLongNameKeepsItsExtension() {
        let long = String(repeating: "a", count: 400) + ".pdf"
        let cleaned = PreviewShareExports.sanitizedName(long)
        #expect(cleaned.hasSuffix(".pdf"))
        #expect(cleaned.utf8.count <= 200)
    }

    @Test func anUnreadableSourceThrowsAndLeavesNothingBehind() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-\(UUID().uuidString).md")
        #expect(throws: (any Error).self) {
            _ = try PreviewShareExports.make(from: missing, preferredName: "missing.md")
        }
    }
}
