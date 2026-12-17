//
//  HomeView.swift
//  DSH-Mizar
//
//  The conversation pane with no conversation in it.
//
//  Opening the app answers "what have I been doing" before it offers a field.
//  Apple Design draws the year as one card. Classic draws the six readings,
//  the static year and the back-arrow rows this page used to be. Both read
//  the same appearance setting, so the switch on the Appearance shelf changes
//  this page on the next draw.
//

import SwiftUI
import MizarKit

struct HomeView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(ComposerStyle.storageKey) private var storedDesignStyle: ComposerStyle = .appleDesign
    @Environment(\.composerStyleOverride) private var composerStyleOverride
    /// Tests inject ``composerStyleOverride``. Production reads the setting.
    private var designStyle: ComposerStyle { composerStyleOverride ?? storedDesignStyle }

    var body: some View {
        HomePage(
            computerName: model.host.flatMap { model.accountLabel(for: $0.hostId) }
                ?? model.host?.displayName
                ?? String(localized: "This iPhone"),
            isPhone: model.isLocalAgentMode || model.host == nil,
            updatedAt: model.usageFromCache ? model.usageCachedAt : nil,
            overview: model.usageOverview,
            loading: model.usageLoading,
            sessions: recentSessions,
            titles: model.titles,
            fallbackEngine: model.agentTarget?.engine ?? .dsh,
            openSession: { model.selectedSessionId = $0 },
        )
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .animation(Motion.pick(.mizarSmooth), value: designStyle)
        .task(id: model.host?.hostId) {
            await model.loadUsageOverview()
        }
    }

    /// The four most recently touched conversations, newest first.
    private var recentSessions: [SessionRow] {
        Array(
            model.sessions
                .filter { !$0.blank && !$0.isSubagent }
                .sorted { $0.updatedAt > $1.updatedAt }
                .prefix(4),
        )
    }
}

/// The home page's scroll, given the figures rather than the model.
///
/// Split from ``HomeView`` so a render can draw the page without booting the
/// app. The margins, the card and the rows are the page; the model only
/// supplies them.
struct HomePage: View {
    var computerName: String
    var isPhone: Bool
    /// When the figures on screen were cached, and so should say so.
    var updatedAt: Date?
    var overview: UsageOverview?
    var loading: Bool
    var sessions: [SessionRow]
    var titles: [String: String]
    var fallbackEngine: AgentEngine
    var openSession: (String) -> Void

    @AppStorage(ComposerStyle.storageKey) private var storedDesignStyle: ComposerStyle = .appleDesign
    @Environment(\.composerStyleOverride) private var composerStyleOverride
    /// Tests inject ``composerStyleOverride``. Production reads the setting.
    private var designStyle: ComposerStyle { composerStyleOverride ?? storedDesignStyle }

    var body: some View {
        if designStyle == .classic {
            ClassicHomePage(
                computerName: computerName,
                updatedAt: updatedAt,
                overview: overview,
                loading: loading,
                sessions: sessions,
                titles: titles,
                openSession: openSession,
            )
        } else {
            appleScroll
        }
    }

    /// The Apple Fitness + Health year card and the grouped recent rows.
    private var appleScroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                identity
                HomeYearCard(overview: overview, loading: loading)
                recent
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
    }

    private var identity: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: isPhone ? "iphone" : "desktopcomputer")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(computerName)
                .font(.title2.weight(.bold))
                .tracking(-0.3)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Spacer(minLength: 8)
            if let updatedAt {
                Text(String(
                    format: String(localized: "Updated %@."),
                    updatedAt.formatted(.relative(presentation: .named)),
                ))
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .layoutPriority(1)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("home.computer")
    }

    private var recent: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Pick up where you left off")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("home.recent.title")
            HomeRecentCard(
                sessions: sessions,
                titles: titles,
                fallbackEngine: fallbackEngine,
                open: openSession,
            )
        }
    }
}
