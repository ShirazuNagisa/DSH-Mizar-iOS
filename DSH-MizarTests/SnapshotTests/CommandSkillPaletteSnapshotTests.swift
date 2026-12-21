//
//  CommandSkillPaletteSnapshotTests.swift
//  DSH-MizarTests
//
//  The command and skill palette in every state that is not just "a list of
//  names": the ready catalogue (one ordinary description and one long one that
//  must truncate at two lines), a computer that has synced nothing yet, an old
//  computer without `agent.skills.v1`, and the on-device agent.
//
//  `CommandSkillPalette` is a leaf with no `AppModel` and no navigation chrome,
//  so each state is drawn from a fixture. `scrolls: false` is the snapshot
//  path: the production page puts the same rows in a `ScrollView`, and
//  `ImageRenderer` draws nothing inside a UIKit-backed scroller (the
//  `MarkdownTableGrid` precedent in docs/snapshots.md), so snapshot mode draws
//  the rows without the `ScrollView` and substitutes a static placeholder for
//  the UIKit-backed `TextField` (`ImageRenderer` paints that as a yellow
//  "unsupported view" marker). The identifier and copy contract below pins the
//  live search field and the rows' identifiers.
//

import MizarKit
import SwiftUI
import Testing
import UIKit
@testable import DSH_Mizar

@MainActor
struct CommandSkillPaletteSnapshotTests {
    /// Two skills, one with a description long enough to hit the two-line
    /// clamp. Sorted by name by the view, so this order is not the draw order.
    private static let skills = [
        AgentSkill(
            id: "grilling",
            name: "grilling",
            description: "Stress-test a plan or a decision before committing to it.",
            fingerprint: "fixture-grilling",
            engine: "dsh",
        ),
        AgentSkill(
            id: "icon-draw",
            name: "icon-draw",
            description: "Draw a minimalist app or OSS package icon as a master SVG, then review the pixels at 512, 64, 32 and 16 px before the assets ship.",
            fingerprint: "fixture-icon-draw",
            engine: "dsh",
        ),
    ]

    /// The identifiers and copy the UI suite and the palette's own control
    /// contract depend on. `ImageRenderer` discards accessibility, so this is
    /// the half the pixels cannot prove.
    @Test
    func paletteIdentifiersAndCopyAreAddressable() throws {
        try AppSourceContract.expectFragments(
            [
                #".accessibilityIdentifier("palette.done")"#,
                #".navigationTitle(Text("Commands & Skills"))"#,
                #"TextField("Search commands and skills", text: $query)"#,
                #".accessibilityIdentifier("palette.search")"#,
                #".accessibilityIdentifier("palette.empty")"#,
                #"identifier: "palette.noSkills""#,
                #"identifier: "palette.unsupported""#,
                #"identifier: "palette.localMode""#,
                #""palette.command.\(command.name)""#,
                #""palette.skill.\(skill.id)""#,
            ],
            in: "DSH-Mizar/Views/Commands/CommandSkillPaletteView.swift",
            describing: "palette identifier and copy contract",
        )
    }

    @Test
    func ready() throws {
        let snapshot = try SnapshotHarness.assertSnapshot(
            of: CommandSkillPalette(
                support: .ready,
                skills: Self.skills,
                onPick: { _ in },
                scrolls: false,
            ),
            named: "CommandSkillPalette-ready",
            size: CGSize(width: 390, height: 600),
        )
        #expect(snapshot.pixelWidth == 780)
        #expect(snapshot.pixelHeight == 1200)
    }

    @Test
    func readyWithoutSkills() throws {
        let snapshot = try SnapshotHarness.assertSnapshot(
            of: CommandSkillPalette(
                support: .ready,
                skills: [],
                onPick: { _ in },
                scrolls: false,
            ),
            named: "CommandSkillPalette-noSkills",
            size: CGSize(width: 390, height: 600),
        )
        #expect(snapshot.pixelWidth == 780)
        #expect(snapshot.pixelHeight == 1200)
    }

    @Test
    func unsupportedComputer() throws {
        let snapshot = try SnapshotHarness.assertSnapshot(
            of: CommandSkillPalette(
                support: .unsupported,
                skills: [],
                onPick: { _ in },
                scrolls: false,
            ),
            named: "CommandSkillPalette-unsupported",
            size: CGSize(width: 390, height: 600),
        )
        #expect(snapshot.pixelWidth == 780)
        #expect(snapshot.pixelHeight == 1200)
    }

    @Test
    func localMode() throws {
        let snapshot = try SnapshotHarness.assertSnapshot(
            of: CommandSkillPalette(
                support: .localMode,
                skills: [],
                onPick: { _ in },
                scrolls: false,
            ),
            named: "CommandSkillPalette-localMode",
            size: CGSize(width: 390, height: 600),
        )
        #expect(snapshot.pixelWidth == 780)
        #expect(snapshot.pixelHeight == 1200)
    }

    /// The Chinese page, from the same fixture: the section headers, the two
    /// commands' titles and summaries, and the status sentence all resolve
    /// through the catalogue.
    @Test
    func readyInChinese() throws {
        let snapshot = try SnapshotHarness.assertSnapshot(
            of: CommandSkillPalette(
                support: .ready,
                skills: Self.skills,
                onPick: { _ in },
                scrolls: false,
            ),
            named: "CommandSkillPalette-zh-Hans",
            size: CGSize(width: 390, height: 600),
            locale: Locale(identifier: "zh-Hans"),
        )
        #expect(snapshot.pixelWidth == 780)
        #expect(snapshot.pixelHeight == 1200)
    }

    // MARK: - Filter

    @Test
    func skillPaletteFilterOrdersEnginesAndCombinesQuery() {
        let skills = [
            Self.skill("zeta", engine: " grok "),
            Self.skill("open", engine: "opencode"),
            Self.skill("beta", engine: "DSH"),
            Self.skill("gamma", engine: "claude"),
            Self.skill("codex-review", description: "Review a diff", engine: "codex"),
            Self.skill("glass", engine: "antigravity"),
            Self.skill("alpha-extra", engine: "alpha-engine"),
            Self.skill("zeta-extra", engine: "zeta-engine"),
            Self.skill("blank", engine: " "),
            Self.skill("none", engine: nil),
            Self.skill("again", engine: "dsh"),
            Self.skill("icon-draw", description: "Draws an icon", engine: "dsh"),
            Self.skill("claude-notes", description: "Notes", engine: "Claude"),
        ]

        #expect(SkillPaletteFilter.availableEngines(in: skills) == [
            "dsh", "claude", "codex", "opencode", "grok", "antigravity", "alpha-engine", "zeta-engine",
        ])
        #expect(SkillPaletteFilter.displayName(forEngine: "dsh") == "DSH")
        #expect(SkillPaletteFilter.displayName(forEngine: "claude") == "Claude")
        #expect(SkillPaletteFilter.displayName(forEngine: "codex") == "Codex")
        #expect(SkillPaletteFilter.displayName(forEngine: "opencode") == "OpenCode")
        #expect(SkillPaletteFilter.displayName(forEngine: "grok") == "Grok")
        #expect(SkillPaletteFilter.displayName(forEngine: "antigravity") == "Antigravity")
        #expect(SkillPaletteFilter.displayName(forEngine: "alpha-engine") == "Alpha-Engine")

        let byEngineAndQuery = SkillPaletteFilter.filterSkills(skills, query: "ICON", engine: "dsh")
        #expect(byEngineAndQuery.map(\.name) == ["icon-draw"])

        let byEngineText = SkillPaletteFilter.filterSkills(skills, query: "claude", engine: nil)
        #expect(byEngineText.map(\.name) == ["claude-notes", "gamma"])

        let dshOnly = SkillPaletteFilter.filterSkills(
            [
                Self.skill("zeta", engine: "dsh"),
                Self.skill("alpha", engine: "dsh"),
                Self.skill("mid", engine: "claude"),
            ],
            query: "",
            engine: "DSH",
        )
        #expect(dshOnly.map(\.name) == ["alpha", "zeta"])

        let oneEngine = [Self.skill("only", engine: "dsh")]
        #expect(SkillPaletteFilter.availableEngines(in: oneEngine) == ["dsh"])
        #expect(SkillPaletteFilter.showsEngineFilter(support: .ready, skills: oneEngine) == false)
        #expect(SkillPaletteFilter.showsEngineFilter(support: .ready, skills: skills) == true)
        #expect(SkillPaletteFilter.showsEngineFilter(support: .unsupported, skills: skills) == false)
        #expect(SkillPaletteFilter.showsEngineFilter(support: .localMode, skills: skills) == false)
    }

    @Test
    func skillPaletteSymbolsFollowTheName() {
        #expect(SkillPaletteFilter.symbolAndTint(for: Self.skill("icon-draw")).symbol == "sparkles")
        #expect(SkillPaletteFilter.symbolAndTint(for: Self.skill("icon-draw")).color == .pink)
        #expect(SkillPaletteFilter.symbolAndTint(for: Self.skill("liquid-glass")).symbol == "sparkles")
        #expect(SkillPaletteFilter.symbolAndTint(for: Self.skill("liquid-glass")).color == .indigo)
        #expect(SkillPaletteFilter.symbolAndTint(for: Self.skill("git-diff")).symbol == "arrow.triangle.branch")
        #expect(SkillPaletteFilter.symbolAndTint(for: Self.skill("git-diff")).color == .orange)
        #expect(SkillPaletteFilter.symbolAndTint(for: Self.skill("diagnosing-bugs")).symbol == "stethoscope")
        #expect(SkillPaletteFilter.symbolAndTint(for: Self.skill("debug-session")).symbol == "ant")
        #expect(SkillPaletteFilter.symbolAndTint(for: Self.skill("debug-session")).color == .red)
        #expect(SkillPaletteFilter.symbolAndTint(for: Self.skill("code-review")).symbol == "checkmark.shield")
        #expect(SkillPaletteFilter.symbolAndTint(for: Self.skill("code-review")).color == .green)
        #expect(SkillPaletteFilter.symbolAndTint(for: Self.skill("swift-concurrency")).symbol == "chevron.left.forwardslash.chevron.right")
        #expect(SkillPaletteFilter.symbolAndTint(for: Self.skill("swift-concurrency")).color == .blue)
        #expect(SkillPaletteFilter.symbolAndTint(for: Self.skill("research-docs")).symbol == "doc.text.magnifyingglass")
        #expect(SkillPaletteFilter.symbolAndTint(for: Self.skill("research-docs")).color == .teal)
        #expect(SkillPaletteFilter.symbolAndTint(for: Self.skill("grilling")).symbol == "target")
        #expect(SkillPaletteFilter.symbolAndTint(for: Self.skill("something-else")).symbol == "wand.and.stars")
    }

    @Test
    func paletteScrollEdgeAndBottomSearchAreDeclared() throws {
        try AppSourceContract.expectFragments(
            [
                ".scrollEdgeEffectStyle(.soft, for: .vertical)",
                ".safeAreaBar(edge: .bottom, spacing: 0)",
                ".glassEffect(.regular.interactive(), in: .capsule)",
                "SkillPaletteFilter.showsEngineFilter",
                "SkillPaletteFilter.filterSkills",
            ],
            in: "DSH-Mizar/Views/Commands/CommandSkillPaletteView.swift",
            describing: "palette dual-edge blur and bottom search capsule",
        )
    }

    // MARK: - Env-gated 3x visual audit

    /// Renders three hosted sheets when `MIZAR_PALETTE_AUDIT_DIR` is set.
    /// A normal test run leaves the variable empty and returns without a window.
    @Test
    func renderPaletteAuditIfRequested() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MIZAR_PALETTE_AUDIT_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty
        else { return }
        let output = URL(fileURLWithPath: raw, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        let multi = Self.auditSkills
        let single = [
            Self.skill(
                "animate-ui",
                description: "Shape motion in the interface and keep the result calm.",
                engine: "dsh",
            ),
            Self.skill("grilling", description: "Stress-test a plan before committing to it.", engine: "dsh"),
            Self.skill(
                "icon-draw",
                description: "Draw a minimalist app icon as a master SVG, then review the pixels.",
                engine: "dsh",
            ),
        ]
        let frames: [(String, CommandSkillPalette.Support, [AgentSkill], Set<String>, Locale, UIUserInterfaceStyle, CGSize)] = [
            (
                "01-palette-dark-multi-engine.png",
                .ready,
                multi,
                [],
                Locale(identifier: "en"),
                .dark,
                CGSize(width: 390, height: 760),
            ),
            (
                "02-palette-light-expanded.png",
                .ready,
                multi,
                ["animate-ui"],
                Locale(identifier: "zh-Hans"),
                .light,
                CGSize(width: 390, height: 760),
            ),
            (
                "03-palette-dark-single-engine.png",
                .ready,
                single,
                [],
                Locale(identifier: "en"),
                .dark,
                CGSize(width: 390, height: 660),
            ),
        ]
        for (name, support, skills, expanded, locale, style, size) in frames {
            let sheet = CommandSkillPaletteSheet(
                support: support,
                skills: skills,
                onDone: {},
                onPick: { _ in },
                initiallyExpandedSkillIDs: expanded,
            )
            .environment(\.locale, locale)
            .environment(\.colorScheme, style == .dark ? .dark : .light)
            .environment(\.dynamicTypeSize, .large)
            try await writeAuditPNG(
                sheet,
                style: style,
                size: size,
                to: output.appendingPathComponent(name),
            )
        }
    }

    private static func skill(
        _ name: String,
        description: String = "A skill.",
        engine: String? = nil,
    ) -> AgentSkill {
        AgentSkill(
            id: name,
            name: name,
            description: description,
            fingerprint: "audit-\(name)",
            engine: engine,
        )
    }

    /// Eight skills across four engines. `animate-ui` sorts first and is long
    /// enough to expand in place.
    private static let auditSkills: [AgentSkill] = [
        skill(
            "animate-ui",
            description: "Shape motion in the interface: decide whether it should move, which property, which spring, and how a gesture hands off, then keep the result calm at 120 fps on the phone.",
            engine: "dsh",
        ),
        skill("git-diff", description: "Read a branch diff and say what changed before it lands.", engine: "claude"),
        skill("diagnosing-bugs", description: "Trace a failing path from the symptom back to the write that caused it.", engine: "claude"),
        skill("code-review", description: "Review a change for the spec and for the house style.", engine: "codex"),
        skill("research-docs", description: "Gather primary sources and write a short cited note.", engine: "codex"),
        skill("swift-concurrency", description: "Keep Swift 6 isolation explicit and the main actor free of blocking work.", engine: "antigravity"),
        skill("liquid-glass", description: "Use system glass only on what floats above the content.", engine: "antigravity"),
        skill("grilling", description: "Stress-test a plan before committing to it.", engine: "dsh"),
    ]

    private func writeAuditPNG<V: View>(
        _ view: V,
        style: UIUserInterfaceStyle,
        size: CGSize,
        to url: URL,
    ) async throws {
        let controller = UIHostingController(rootView: view)
        controller.overrideUserInterfaceStyle = style
        controller.safeAreaRegions = []
        controller.view.backgroundColor = .clear
        controller.view.frame = CGRect(origin: .zero, size: size)
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow(frame: CGRect(origin: .zero, size: size))
        }
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = style
        window.backgroundColor = style == .dark ? .black : .systemGroupedBackground
        window.rootViewController = controller
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        try await Task.sleep(for: .milliseconds(300))
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 3
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            window.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: true)
        }
        let data = try #require(image.pngData(), "Could not encode \(url.lastPathComponent)")
        try data.write(to: url, options: .atomic)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }
}
