//
//  CommandSkillPaletteView.swift
//  DSH-Mizar
//
//  The command palette: the two commands the phone owns, and every skill the
//  connected computer synced, in one searchable page.
//
//  It replaced two rows in the `+` popover. The popover is a small window about
//  what to put in the message; the palette is a page, opened from that window or
//  from the lone `/` typed in the field, where a machine's whole skill list can
//  be searched without a second trip through the popover.
//
//  The view reads no environment and no `AppModel`: everything it draws is
//  handed in from `SessionDetailView`, so the snapshot suite can pin every
//  support state from a fixture. It is split in two on purpose -- the leaf with
//  no navigation chrome (`CommandSkillPalette`) is what a snapshot renders, and
//  the sheet is the thin `NavigationStack` around it.
//
//  One deliberate shape: the rows are a plain `VStack` inside a `ScrollView`
//  rather than a `List`. Two reasons, both measured in this repo --
//  `ImageRenderer` draws nothing inside a `List` (``HomeModelSnapshotTests``),
//  so a `List` here would make the palette's reference an empty rectangle; and
//  `CommandList` already records that taps on `List` rows with a plain button
//  style were not delivered, while the same rows in a `VStack` were. The
//  snapshot renderer cannot draw a `ScrollView` either, so `scrolls: false`
//  lays the same cards out in a `VStack` with the search capsule pinned to the
//  bottom, and draws that capsule's placeholder as static text. A UIKit-backed
//  `TextField` is what `ImageRenderer` paints as its yellow "unsupported view"
//  marker. The live field's identifier and key are pinned by the snapshot
//  test's source contract.
//
//  The search capsule floats at the bottom, in the thumb's reach, via
//  `safeAreaBar`. iOS 26's soft scroll-edge effect feathers content under
//  both that capsule and the navigation bar. Nothing opaque sits on top of the
//  scroller.
//

import MizarKit
import SwiftUI
import UIKit

// MARK: - Skill filtering

/// Pure skill-list decisions the palette and its tests share.
///
/// The view owns the selection and the expansion. This enum only answers
/// "which engines exist", "what to call one", "which skills match" and "which
/// symbol a name earns", so a unit test can pin them without rendering.
enum SkillPaletteFilter {
    /// Distinct, trimmed, non-empty engines.
    ///
    /// Known engines keep the wire order `dsh`, `claude`, `codex`, `opencode`,
    /// `grok`, `antigravity`. Anything else follows, alphabetically. Matching
    /// is case-insensitive and the returned ids are lowercase, so `DSH` and
    /// `dsh` are one chip.
    static func availableEngines(in skills: [AgentSkill]) -> [String] {
        var seen = Set<String>()
        var engines: [String] = []
        for skill in skills {
            guard let canonical = canonicalEngine(skill.engine) else { continue }
            if seen.insert(canonical).inserted {
                engines.append(canonical)
            }
        }
        return engines.sorted { lhs, rhs in
            switch (canonicalIndex(lhs), canonicalIndex(rhs)) {
            case let (left?, right?) where left != right:
                return left < right
            case (.some, nil):
                return true
            case (nil, .some):
                return false
            default:
                return lhs < rhs
            }
        }
    }

    /// The chip and the row tag. Unknown engines fall back to a capitalized word.
    static func displayName(forEngine engine: String) -> String {
        switch canonicalEngine(engine) ?? "" {
        case "dsh": "DSH"
        case "claude": "Claude"
        case "codex": "Codex"
        case "opencode": "OpenCode"
        case "grok": "Grok"
        case "antigravity": "Antigravity"
        default:
            engine.trimmingCharacters(in: .whitespacesAndNewlines).capitalized
        }
    }

    /// Skills whose engine matches `engine` (when one is selected) and whose
    /// name, description or engine contains `query`. Alphabetical by name.
    static func filterSkills(
        _ skills: [AgentSkill],
        query: String,
        engine: String?,
    ) -> [AgentSkill] {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let selected = canonicalEngine(engine)
        return skills
            .filter { skill in
                if let selected {
                    guard canonicalEngine(skill.engine) == selected else { return false }
                }
                guard !trimmedQuery.isEmpty else { return true }
                return [skill.name, skill.description, skill.engine ?? ""].contains { field in
                    field.range(of: trimmedQuery, options: .caseInsensitive) != nil
                }
            }
            .sorted { lhs, rhs in
                if lhs.name != rhs.name { return lhs.name < rhs.name }
                return lhs.id < rhs.id
            }
    }

    /// The engine strip is a choice. One engine is not a choice, and a computer
    /// that has not synced skills has nothing to filter.
    static func showsEngineFilter(
        support: CommandSkillPalette.Support,
        skills: [AgentSkill],
    ) -> Bool {
        support == .ready && availableEngines(in: skills).count >= 2
    }

    /// A restrained symbol and tint read off the skill's name.
    static func symbolAndTint(for skill: AgentSkill) -> (symbol: String, color: Color) {
        let name = skill.name.lowercased()
        if matches(name, keywords: ["icon", "design", "ui"]) {
            return ("sparkles", .pink)
        }
        if matches(name, keywords: ["glass", "animate"]) {
            return ("sparkles", .indigo)
        }
        if matches(name, keywords: ["git", "pr", "branch", "diff"]) {
            return ("arrow.triangle.branch", .orange)
        }
        if matches(name, keywords: ["diagnos", "profil"]) {
            return ("stethoscope", .orange)
        }
        if matches(name, keywords: ["debug", "bug"]) {
            return ("ant", .red)
        }
        if matches(name, keywords: ["test", "tdd", "review"]) {
            return ("checkmark.shield", .green)
        }
        if matches(name, keywords: ["swift", "code", "refactor", "concurrency"]) {
            return ("chevron.left.forwardslash.chevron.right", .blue)
        }
        if matches(name, keywords: ["research", "doc", "wiki", "search"]) {
            return ("doc.text.magnifyingglass", .teal)
        }
        if matches(name, keywords: ["plan", "goal", "grill"]) {
            return ("target", Theme.accentText)
        }
        return ("wand.and.stars", Theme.accentText)
    }

    private static func canonicalEngine(_ engine: String?) -> String? {
        guard let trimmed = engine?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else { return nil }
        return trimmed.lowercased()
    }

    private static func canonicalIndex(_ engine: String) -> Int? {
        switch engine {
        case "dsh": 0
        case "claude": 1
        case "codex": 2
        case "opencode": 3
        case "grok": 4
        case "antigravity": 5
        default: nil
        }
    }

    /// Short tokens match whole words, so `pr` does not light up `preview`.
    /// Longer keywords match a substring, so `diagnos` covers `diagnosing`.
    private static func matches(_ name: String, keywords: [String]) -> Bool {
        let tokens = name.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        for keyword in keywords {
            if keyword.count <= 2 {
                if tokens.contains(keyword) { return true }
            } else if keyword.count == 3 {
                if tokens.contains(where: { $0 == keyword || $0.hasPrefix(keyword) }) {
                    return true
                }
            } else if name.contains(keyword) {
                return true
            }
        }
        return false
    }
}

// MARK: - Palette

/// The palette's content, without a `NavigationStack` or a sheet around it.
///
/// A leaf view for the same reason as `CommandList`: it takes plain values and
/// closures, owns no environment, and can be rendered from fixtures. The search
/// box is deliberately not focused on appearance: opening the palette to read
/// the list should not raise the keyboard over it.
struct CommandSkillPalette: View {
    /// How skills are available on this connection.
    enum Support: Equatable {
        /// `host.info` advertises `agent.skills.v1`.
        case ready
        /// The computer is older than the skill catalogue, or answered
        /// `NOT_IMPLEMENTED`.
        case unsupported
        /// The on-device agent: it has no agents' skill directories to read.
        case localMode
    }

    let support: Support
    let skills: [AgentSkill]
    /// Called with the literal to put in the field (`/goal`, `/icon-draw`).
    let onPick: (String) -> Void
    /// Whether the page scrolls. Production does; a snapshot passes `false`
    /// because `ImageRenderer` cannot draw a `ScrollView`, and the cards are
    /// the part worth pinning. It also switches the search box's `TextField`
    /// to a static placeholder, for the same renderer limitation.
    let scrolls: Bool

    @Environment(\.colorScheme) private var colorScheme
    @State private var query: String
    @State private var selectedEngine: String?
    @State private var expandedSkillIDs: Set<String>

    init(
        support: Support,
        skills: [AgentSkill],
        onPick: @escaping (String) -> Void,
        scrolls: Bool = true,
        initiallyExpandedSkillIDs: Set<String> = [],
    ) {
        self.support = support
        self.skills = skills
        self.onPick = onPick
        self.scrolls = scrolls
        _query = State(initialValue: "")
        _selectedEngine = State(initialValue: nil)
        _expandedSkillIDs = State(initialValue: initiallyExpandedSkillIDs)
    }

    var body: some View {
        paletteBody
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Color(uiColor: .systemGroupedBackground))
    }

    @ViewBuilder
    private var paletteBody: some View {
        if scrolls {
            ScrollView {
                listBody
            }
            .scrollEdgeEffectStyle(.soft, for: .vertical)
            .scrollDismissesKeyboard(.interactively)
            .safeAreaBar(edge: .bottom, spacing: 0) {
                searchField
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 10)
            }
        } else {
            // The snapshot path. Same cards, same bottom capsule, no
            // `ScrollView` and no `TextField` for `ImageRenderer` to skip or
            // paint yellow.
            VStack(spacing: 0) {
                listBody
                Spacer(minLength: 0)
                    .layoutPriority(1)
                searchField
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
            }
        }
    }

    // MARK: Search

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.secondary)
            if scrolls {
                TextField("Search commands and skills", text: $query)
                    .font(.body)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.search)
                    .accessibilityIdentifier("palette.search")
            } else {
                Text("Search commands and skills")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !query.isEmpty {
                Button {
                    withMizarAnimation(.mizarSnappy) { query = "" }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .transition(.pop)
                .accessibilityLabel(Text("Clear search"))
            }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
        .frame(height: 46)
        .glassEffect(.regular.interactive(), in: .capsule)
        .animation(.mizarSnappy, value: query.isEmpty)
    }

    // MARK: List

    private var listBody: some View {
        VStack(alignment: .leading, spacing: 22) {
            if matchesNothing {
                emptyCard
            } else {
                if !filteredCommands.isEmpty {
                    commandSection
                }
                skillsSection
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    private var commandSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Commands")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 6)
            if filteredCommands.count == 1, let only = filteredCommands.first {
                commandCard(only)
            } else {
                // `GridRow` gives the two bentos one height, so a Chinese summary
                // that wraps and an English one that does not still share a card.
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
                    ForEach(Array(commandRows.enumerated()), id: \.offset) { _, row in
                        GridRow(alignment: .top) {
                            ForEach(row) { command in
                                commandCard(command)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            }
                            if row.count < 2 {
                                Color.clear
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                }
            }
        }
    }

    /// The skills half: rows when there are some, the engine strip when there
    /// is a real choice, and one sentence when there are none for a reason the
    /// operator can act on.
    @ViewBuilder
    private var skillsSection: some View {
        switch support {
        case .ready:
            if showsSkillsBlock {
                readySkills
            }
        case .unsupported:
            skillStatus(
                "This computer's AGI Mizar doesn't sync skills yet. Update the desktop app and they'll appear here.",
                identifier: "palette.unsupported",
                symbol: "desktopcomputer",
            )
        case .localMode:
            skillStatus(
                "The on-device agent has no skills. Connect a computer to browse them.",
                identifier: "palette.localMode",
                symbol: "iphone",
            )
        }
    }

    private var readySkills: some View {
        VStack(alignment: .leading, spacing: 10) {
            skillsHeader
            if showsEngineFilter {
                engineStrip
            }
            if !filteredSkills.isEmpty {
                skillsCard
            } else if trimmedQuery.isEmpty && selectedEngine == nil {
                statusRow(
                    "No skills have been synced yet.",
                    identifier: "palette.noSkills",
                    symbol: "tray",
                )
            }
        }
    }

    /// A search that misses every skill hides the block, unless the engine
    /// strip is the way back to a list the query currently excludes.
    private var showsSkillsBlock: Bool {
        !filteredSkills.isEmpty
            || showsEngineFilter
            || (trimmedQuery.isEmpty && selectedEngine == nil)
    }

    private var showsEngineFilter: Bool {
        SkillPaletteFilter.showsEngineFilter(support: support, skills: skills)
    }

    private var skillsHeader: some View {
        HStack(spacing: 8) {
            Text("Skills")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            if support == .ready, !filteredSkills.isEmpty {
                Text("\(filteredSkills.count)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 6)
    }

    @ViewBuilder
    private var engineStrip: some View {
        if scrolls {
            // A horizontal scroller inside the page otherwise offers its whole
            // height and the chips float in a tall empty band.
            ScrollView(.horizontal, showsIndicators: false) {
                engineChips
            }
            .fixedSize(horizontal: false, vertical: true)
        } else {
            engineChips
        }
    }

    private var engineChips: some View {
        HStack(spacing: 8) {
            engineChip(title: Text("All"), engine: nil)
            ForEach(availableEngines, id: \.self) { engine in
                engineChip(
                    title: Text(verbatim: SkillPaletteFilter.displayName(forEngine: engine)),
                    engine: engine,
                )
            }
        }
        .animation(Motion.pick(.mizarSnappy), value: selectedEngine)
        .mizarFeedback(.selection, trigger: selectedEngine)
    }

    private func engineChip(title: Text, engine: String?) -> some View {
        let selected = selectedEngine == engine
        return Button {
            withMizarAnimation(.mizarSnappy) { selectedEngine = engine }
        } label: {
            title
                .font(.caption.weight(.semibold))
                .foregroundStyle(selected ? Color(.systemBackground) : Color.primary)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background {
                    Capsule()
                        .fill(selected ? Color.primary : Color(.secondarySystemGroupedBackground))
                }
                .overlay {
                    if !selected {
                        Capsule()
                            .strokeBorder(
                                Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.05),
                                lineWidth: 0.5,
                            )
                    }
                }
        }
        .buttonStyle(.plain)
    }

    private var skillsCard: some View {
        VStack(spacing: 0) {
            ForEach(Array(filteredSkills.enumerated()), id: \.element.id) { index, skill in
                if index > 0 {
                    Divider()
                        .opacity(0.45)
                        .padding(.leading, 60)
                }
                skillRow(skill)
            }
        }
        .modifier(PaletteCardSurface(radius: 26, borderDark: 0.08, borderLight: 0.045, shadowRadius: 12))
    }

    private func commandCard(_ command: ComposerCommand) -> some View {
        let tint = commandTint(command)
        return Button {
            onPick(command.literal)
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 0) {
                    tintedBadge(symbol: command.symbol, tint: tint, pointSize: 15, fillOpacity: 0.15)
                    Spacer(minLength: 4)
                    Text(command.literal)
                        .font(.caption2.weight(.semibold).monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(command.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(command.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .modifier(PaletteCardSurface(radius: 24, borderDark: 0.09, borderLight: 0.05, shadowRadius: 10))
            .contentShape(.rect)
        }
        .buttonStyle(.pressable(scale: 0.97, dims: false))
        .accessibilityIdentifier("palette.command.\(command.name)")
    }

    private func commandTint(_ command: ComposerCommand) -> Color {
        switch command.name {
        case "goal": Theme.accentText
        case "plan": Color.indigo
        default: Theme.accentText
        }
    }

    private func skillRow(_ skill: AgentSkill) -> some View {
        let expanded = expandedSkillIDs.contains(skill.id)
        let style = SkillPaletteFilter.symbolAndTint(for: skill)
        let showsExpander = skill.description.count > 72
        let literal = "/" + skill.name
        return HStack(alignment: .top, spacing: 12) {
            Button {
                onPick(literal)
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    tintedBadge(
                        symbol: style.symbol,
                        tint: style.color,
                        pointSize: 14.5,
                        fillOpacity: 0.14,
                    )
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(verbatim: skill.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if showsEngineTags, let engine = trimmedEngine(skill) {
                                Text(verbatim: SkillPaletteFilter.displayName(forEngine: engine))
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color(.tertiarySystemFill), in: Capsule())
                                    .layoutPriority(1)
                            }
                        }
                        Text(verbatim: skill.description)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(expanded ? nil : 2)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.pressable(scale: 0.98, dims: false))
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("palette.skill.\(skill.id)")

            if showsExpander {
                Button {
                    toggleExpanded(skill.id)
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(expanded ? Theme.accentText : Color.secondary)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                        .frame(width: 28, height: 28)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(expanded ? "Hide full description" : "Show full description"))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .contextMenu {
            Button {
                onPick(literal)
            } label: {
                Label {
                    Text(verbatim: String(format: String(localized: "Insert %@"), literal))
                } icon: {
                    Image(systemName: "plus")
                }
            }
            Button {
                toggleExpanded(skill.id)
            } label: {
                if expanded {
                    Label("Hide full description", systemImage: "chevron.up")
                } else {
                    Label("Show full description", systemImage: "info.circle")
                }
            }
        }
    }

    private func skillStatus(
        _ message: LocalizedStringKey,
        identifier: String,
        symbol: String,
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            skillsHeader
            statusRow(message, identifier: identifier, symbol: symbol)
        }
    }

    private func statusRow(
        _ message: LocalizedStringKey,
        identifier: String,
        symbol: String,
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 34, height: 34)
                .background(
                    Color.primary.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 11, style: .continuous),
                )
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .modifier(PaletteCardSurface(radius: 26, borderDark: 0.08, borderLight: 0.045, shadowRadius: 12))
        .accessibilityIdentifier(identifier)
    }

    private var emptyCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 34, height: 34)
                .background(
                    Color.primary.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 11, style: .continuous),
                )
            Text("No commands or skills match.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 16)
        .modifier(PaletteCardSurface(radius: 26, borderDark: 0.08, borderLight: 0.045, shadowRadius: 12))
        .accessibilityIdentifier("palette.empty")
    }

    private func tintedBadge(
        symbol: String,
        tint: Color,
        pointSize: CGFloat,
        fillOpacity: Double,
    ) -> some View {
        Image(systemName: symbol)
            .font(.system(size: pointSize, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 34, height: 34)
            .background(
                tint.opacity(fillOpacity),
                in: RoundedRectangle(cornerRadius: 11, style: .continuous),
            )
    }

    private func toggleExpanded(_ id: String) {
        withMizarAnimation(.mizarSnappy) {
            if expandedSkillIDs.contains(id) {
                expandedSkillIDs.remove(id)
            } else {
                expandedSkillIDs.insert(id)
            }
        }
    }

    // MARK: Filtering

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var availableEngines: [String] {
        SkillPaletteFilter.availableEngines(in: skills)
    }

    private var showsEngineTags: Bool {
        availableEngines.count >= 2
    }

    private func trimmedEngine(_ skill: AgentSkill) -> String? {
        guard let engine = skill.engine?.trimmingCharacters(in: .whitespacesAndNewlines),
              !engine.isEmpty
        else { return nil }
        return engine
    }

    /// Case-insensitive, over both the raw catalogue keys and the strings they
    /// resolve to, so `目标`, `goal` and `Goal` all find `/goal`.
    private var filteredCommands: [ComposerCommand] {
        guard !trimmedQuery.isEmpty else { return ComposerCommand.all }
        return ComposerCommand.all.filter {
            $0.searchText.range(of: trimmedQuery, options: .caseInsensitive) != nil
        }
    }

    private var filteredSkills: [AgentSkill] {
        SkillPaletteFilter.filterSkills(skills, query: trimmedQuery, engine: selectedEngine)
    }

    private var commandRows: [[ComposerCommand]] {
        stride(from: 0, to: filteredCommands.count, by: 2).map { start in
            Array(filteredCommands[start..<min(start + 2, filteredCommands.count)])
        }
    }

    private var matchesNothing: Bool {
        filteredCommands.isEmpty && filteredSkills.isEmpty
    }
}

// MARK: - Sheet

/// The palette as a sheet: a navigation bar with a title and Done around the
/// leaf above.
///
/// The `.sheet`, its detents and its drag indicator belong to the caller, so
/// this type stays a plain page that a snapshot could host too. The soft
/// vertical edge effect is applied here so content feathers under the bar as
/// well as under the bottom search capsule.
struct CommandSkillPaletteSheet: View {
    let support: CommandSkillPalette.Support
    let skills: [AgentSkill]
    let onDone: () -> Void
    let onPick: (String) -> Void
    /// Seeds an expanded description for a hosted audit. Production leaves it empty.
    var initiallyExpandedSkillIDs: Set<String> = []

    var body: some View {
        NavigationStack {
            CommandSkillPalette(
                support: support,
                skills: skills,
                onPick: onPick,
                initiallyExpandedSkillIDs: initiallyExpandedSkillIDs,
            )
            .navigationTitle(Text("Commands & Skills"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: onDone)
                        .accessibilityIdentifier("palette.done")
                }
            }
            .scrollEdgeEffectStyle(.soft, for: .vertical)
        }
    }
}

// MARK: - Surface

/// Grouped paper, a hairline edge and a whisper of light-mode shadow.
///
/// The same recipe as `HomeCardSurface`, with the radius and the hairline
/// passed in so a command bento (`R=24`) and a skills card (`R=26`) can share it.
private struct PaletteCardSurface: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var radius: CGFloat
    var borderDark: Double
    var borderLight: Double
    var shadowRadius: CGFloat

    func body(content: Content) -> some View {
        content
            .background(
                Color(.secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: radius, style: .continuous),
            )
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        Color.primary.opacity(colorScheme == .dark ? borderDark : borderLight),
                        lineWidth: 0.5,
                    )
            }
            .shadow(
                color: colorScheme == .dark ? .clear : Color.black.opacity(0.035),
                radius: shadowRadius,
                y: 4,
            )
    }
}
