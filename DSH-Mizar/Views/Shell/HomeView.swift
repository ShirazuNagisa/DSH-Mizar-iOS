//
//  HomeView.swift
//  DSH-Mizar
//
//  The conversation pane with no conversation in it.
//
//  Opening the app answers "what have I been doing" before it offers a field.
//  Home always draws the Apple Design year card, the bento readings and the
//  recent conversations; the Classic interface-style choice applies only to
//  the conversation view and the left sidebar.
//

import SwiftUI
import MizarKit

struct HomeView: View {
    @Environment(AppModel.self) private var model
    @State private var showingHosts = false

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
            runningSessions: runningSessions,
            engineDisplayName: model.agentTarget?.title,
        )
        .overlay {
            HomeNewSessionMorphOverlay()
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingHosts = true
                } label: {
                    statusPill
                }
                .accessibilityIdentifier("home.status.pill")
            }
        }
        .sheet(isPresented: $showingHosts) {
            HostListView()
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .task(id: model.host?.hostId) {
            await model.loadUsageOverview()
        }
    }

    private var statusPill: some View {
        let dot: Color = model.isConnected
            ? Theme.running
            : (model.reconnecting ? Theme.waiting : .secondary)
        let text = model.isConnected
            ? SidebarConnectionCopy.shortRoute(for: model)
            : SidebarConnectionCopy.status(for: model)
        return HStack(spacing: 6) {
            Circle()
                .fill(dot)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            Text(text)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(.horizontal, 4)
    }

    /// Running top-level conversations, newest first.
    private var runningSessions: [SessionRow] {
        model.sessions
            .filter { $0.running && !$0.isSubagent }
            .sorted { $0.updatedAt > $1.updatedAt }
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
/// app. The margins, the cards and the rows are the page; the model only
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
    var runningSessions: [SessionRow] = []
    var engineDisplayName: String? = nil

    @State private var insightsCache = HomeInsightsCache()

    var body: some View {
        appleScroll
    }

    /// The Apple Fitness + Health cards and the grouped recent rows.
    private var appleScroll: some View {
        let figures = insightsCache.figures(for: overview, loading: loading)
        let insights = insightsCache.insights(for: overview)
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                identity
                if !runningSessions.isEmpty {
                    HomeRunningCard(
                        sessions: runningSessions,
                        titles: titles,
                        fallbackEngine: fallbackEngine,
                        open: openSession,
                    )
                }
                HomeYearCard(overview: overview, loading: loading)
                HomeInsightsBento(
                    overview: overview,
                    loading: loading,
                    figures: figures,
                    insights: insights,
                )
                recent
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 88)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .scrollEdgeEffectStyle(.soft, for: .vertical)
        .background(Color(.systemGroupedBackground))
    }

    private var agentName: String {
        engineDisplayName ?? fallbackEngine.title
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: isPhone ? "iphone" : "desktopcomputer")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                HStack(spacing: 4) {
                    AgentMark(engine: fallbackEngine, size: 12)
                    Text(agentName)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.primary.opacity(0.06)))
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
            Text(computerName)
                .font(.system(size: 30, weight: .bold))
                .tracking(-0.5)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("home.computer")
    }

    private var recent: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Pick up where you left off")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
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

/// Lazily folds the insights and figures once per `(overview, loading)` so
/// `HomePage.body` never re-reduces the history on every layout pass.
@MainActor
private final class HomeInsightsCache {
    private var lastInsightsOverview: UsageOverview?
    private var hasInsights = false
    private var storedInsights = HomeInsightsData.empty
    private var lastFiguresOverview: UsageOverview?
    private var lastFiguresLoading: Bool?
    private var storedFigures: HomeUsageFigures?

    func insights(for overview: UsageOverview?) -> HomeInsightsData {
        if hasInsights, lastInsightsOverview == overview { return storedInsights }
        let next = HomeInsightsData.make(overview: overview)
        lastInsightsOverview = overview
        hasInsights = true
        storedInsights = next
        return next
    }

    func figures(for overview: UsageOverview?, loading: Bool) -> HomeUsageFigures {
        if let storedFigures,
           lastFiguresOverview == overview,
           lastFiguresLoading == loading {
            return storedFigures
        }
        let next = HomeUsageFigures.make(overview: overview, loading: loading)
        lastFiguresOverview = overview
        lastFiguresLoading = loading
        storedFigures = next
        return next
    }
}
