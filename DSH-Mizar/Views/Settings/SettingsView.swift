//
//  SettingsView.swift
//  DSH-Mizar
//
//  The settings sheet: a directory of shelves, one page behind each of them.
//
//  Two drawings share this file, and the Appearance shelf picks which one is
//  on screen. Apple Design is the system's own Settings page: a large title,
//  a search field, an account card, and four groups of colour-badged rows.
//  Classic is the directory this app shipped before that pass: the icon
//  header, one accent-coloured list, and a summary under every title.
//  Appearance is the first row of both, so the operator can always get back.
//
//  The account row stays on the front page in both drawings, because "who is
//  signed in, and what plan is that" is not a preference. A self-hosted
//  server has no account service, so the card is absent there.
//

import MizarKit
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    /// Closes the sheet this screen is presented in.
    var onDone: (() -> Void)?
    /// Changes on every sheet presentation; the classic header's icon, and
    /// the About hero, use it so one load starts when the sheet opens.
    var animationToken: Int = 0
    /// The shelf to push as the sheet opens, when something outside asked for
    /// one (the announcement banner's button, today).
    var initialTopic: SettingsTopic?
    /// What is pushed above the directory. Empty is the front page.
    @State private var path: [SettingsTopic] = []
    /// The Apple Design search box. Classic has no search field.
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    @AppStorage(ComposerStyle.storageKey) private var designStyle: ComposerStyle = .appleDesign

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if designStyle == .appleDesign {
                    appleDirectory
                } else {
                    classicDirectory
                }
            }
            .navigationDestination(for: SettingsTopic.self) { topic in
                topic.page(onDone: onDone, animationToken: animationToken)
            }
            .onAppear {
                // An entry that named a page lands on it; the gear names none
                // and lands on the directory, as it always has.
                if let initialTopic, path.isEmpty {
                    path = [initialTopic]
                }
            }
        }
    }

    // MARK: - Apple Design

    private var appleDirectory: some View {
        List {
            if trimmedQuery.isEmpty, !model.isSelfHosted {
                appleAccountSection
            }
            if filteredGroups.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                ForEach(filteredGroups) { group in
                    Section {
                        ForEach(group.topics) { topic in
                            NavigationLink(value: topic) {
                                SettingsDirectoryRow(
                                    topic: topic,
                                    status: topic.statusLabel(in: statusContext).text,
                                )
                            }
                            .accessibilityIdentifier("settings.topic.\(topic.rawValue)")
                        }
                    }
                }
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.large)
        .scrollDismissesKeyboard(.interactively)
        .safeAreaBar(edge: .bottom, spacing: 0) {
            appleSearchBar
        }
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .toolbar { doneToolbar }
    }

    /// The system Settings search field, floated at the bottom in Liquid Glass
    /// so it rises with the keyboard instead of sitting above the content.
    private var appleSearchBar: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                searchField
                if searchFocused || !query.isEmpty {
                    Button {
                        withMizarAnimation(.mizarSnappy) {
                            query = ""
                            searchFocused = false
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 16, weight: .semibold))
                            .frame(width: 44, height: 44)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .liquidSurface(in: Circle(), interactive: true)
                    .accessibilityLabel(Text("Cancel search"))
                    .accessibilityIdentifier("settings.search.cancel")
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
                }
            }
            .animation(Motion.pick(.mizarSnappy), value: searchFocused || !query.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Search settings", text: $query)
                .textFieldStyle(.plain)
                .font(.body)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused($searchFocused)
                .accessibilityIdentifier("settings.search.field")
            if !query.isEmpty {
                Button {
                    withMizarAnimation(.mizarSnappy) { query = "" }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(.secondary)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Clear search"))
                .accessibilityIdentifier("settings.search.clear")
                .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .liquidCapsule(interactive: true)
        .animation(Motion.pick(.mizarSnappy), value: query.isEmpty)
    }

    /// The account card: who is signed in, and one line for the plan and the
    /// computer. The icon that used to sit above this list lives on About.
    private var appleAccountSection: some View {
        Section {
            NavigationLink {
                AccountScreen(onDone: onDone)
            } label: {
                HStack(spacing: 14) {
                    AccountAvatarView(user: model.account.user, image: model.account.customAvatar, size: 56)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(accountName)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .accessibilityIdentifier("settings.account.name")
                        Text(accountSubtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .accessibilityIdentifier("settings.account.plan")
                    }
                }
                .padding(.vertical, 6)
            }
            .accessibilityIdentifier("settings.account")
        } footer: {
            if let notice = model.account.noticeMessage, !notice.isEmpty {
                Text(verbatim: notice)
            }
        }
    }

    // MARK: - Classic

    /// The directory as it was: icon, account, one section of titled rows.
    private var classicDirectory: some View {
        List {
            classicHeader
            if !model.isSelfHosted {
                classicAccountSection
            }
            Section {
                ForEach(SettingsTopic.allCases) { topic in
                    NavigationLink(value: topic) {
                        SettingsTopicRow(topic: topic)
                    }
                    .accessibilityIdentifier("settings.topic.\(topic.rawValue)")
                }
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text("Settings")
                    .font(.headline)
                    .foregroundStyle(Theme.accentText)
            }
            doneToolbar
        }
    }

    /// What this is, before what it does: the icon, the name, the pairing.
    private var classicHeader: some View {
        Section {
            HStack(spacing: 16) {
                MizarIconTile(size: 64, motion: .assembling, animationToken: animationToken)
                    .shadow(color: Theme.navy.opacity(0.22), radius: 8, y: 3)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: "DSH-Mizar")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(Theme.accentText)
                    Text(pairingLine)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.vertical, 6)
            .listRowBackground(Color.clear)
        }
    }

    /// The account row Classic has always drawn, summary and all.
    private var classicAccountSection: some View {
        Section {
            NavigationLink {
                AccountScreen(onDone: onDone)
            } label: {
                HStack(spacing: 14) {
                    AccountAvatarView(user: model.account.user, image: model.account.customAvatar, size: 44)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(accountName)
                            .font(.body.weight(.medium))
                            .foregroundStyle(Theme.accentText)
                            .accessibilityIdentifier("settings.account.name")
                        Text(accountPlanName)
                            .font(.caption)
                            .foregroundStyle(model.account.isPaid ? Theme.accentText : Color.secondary)
                            .accessibilityIdentifier("settings.account.plan")
                    }
                }
                .padding(.vertical, 2)
            }
            .accessibilityIdentifier("settings.account")
        } header: {
            SettingsSectionHeader("Account")
        } footer: {
            if !model.account.isLoggedIn {
                Text("A Mizar account is required to use the app. It keeps every relay session attributable to one person.")
            } else if let notice = model.account.noticeMessage {
                Text(verbatim: notice)
            }
        }
    }

    // MARK: - Shared

    @ToolbarContentBuilder
    private var doneToolbar: some ToolbarContent {
        if let onDone {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done", action: onDone)
                    .settingsAccentTint(enabled: designStyle == .classic)
                    .accessibilityIdentifier("settings.done")
            }
        }
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredGroups: [TopicGroup] {
        SettingsTopic.filteredGroups(matching: query).map { TopicGroup(topics: $0) }
    }

    private var accountName: String {
        model.account.isLoggedIn ? model.account.displayName : String(localized: "Not signed in")
    }

    private var accountPlanName: String {
        model.account.isPaid ? String(localized: "Paid account") : String(localized: "Free account")
    }

    /// Plan and pairing on one line: "Paid account · Paired with MacBook Pro".
    private var accountSubtitle: String {
        "\(accountPlanName) · \(pairingLine)"
    }

    private var pairingLine: String {
        SettingsPairingLine.text(isLocalAgent: model.isLocalAgentMode, hostName: model.host?.displayName)
    }

    private var statusContext: SettingsStatusContext {
        let notifications = model.settings.values.notifications
        let enabled = NotificationKind.allCases.filter { notifications.isEnabled($0) }.count
        return SettingsStatusContext(
            style: designStyle,
            enabledNotifications: enabled,
            notificationCount: NotificationKind.allCases.count,
            guidedSend: model.settings.values.guidedSendByDefault,
            selfHosted: model.isSelfHosted,
            localNetworkFirst: model.settings.values.localNetworkFirst,
            directConnection: model.settings.values.directConnection,
            localAgentInUse: model.isLocalAgentMode,
        )
    }

    /// One Apple Design group, identified by the shelves still in it.
    private struct TopicGroup: Identifiable {
        let topics: [SettingsTopic]
        var id: String { topics.map(\.rawValue).joined(separator: ".") }
    }
}

#Preview {
    SettingsView().environment(AppModel())
}
