//
//  NotificationsSettingsView.swift
//  DSH-Mizar
//
//  What this phone will tell you: the four kinds of notification, whether a
//  running turn shows on the Lock Screen, per-agent alerts and the content
//  filter.
//
//  Every switch here is wired to something that reads it, and that is the
//  whole reason this page is not a list of preferences: 通知 asks
//  ``NotificationKind`` what arrived and ``PushAppDelegate`` refuses what the
//  operator switched off; 实时活动 is ``AppModel/liveActivitiesEnabled``,
//  which the activity reads. Haptics belongs to Sending's Gestures & Feedback
//  shelf beside the other interaction controls.
//

import MizarKit
import SwiftUI
import UIKit

struct NotificationsSettingsView: View {
    @Environment(AppModel.self) private var model
    /// Closes the settings sheet this page was pushed in.
    var onDone: (() -> Void)?

    /// What iOS thinks of this app's notifications, read when the page opens.
    @State private var permission: NotificationPermission?
    /// The keyword being typed for the content filter.
    @State private var newKeyword = ""

    var body: some View {
        SettingsPage(title: "Notifications & Live Activity", onDone: onDone) {
            List {
                liveActivitySection
                notificationKindsSection
                perAgentSection
                contentFilterSection
            }
            .appleSettingsListStyle(enabled: true)
            .task {
                // Asked here rather than at launch: this is the page where the
                // answer is meaningful, and reading it is a call into the
                // notification centre that nothing else needs.
                permission = await NotificationPermission.current()
            }
        }
    }

    // MARK: - 实时活动

    private var liveActivitySection: some View {
        Section {
            SettingsDemoCatalog.liveActivity(enabled: model.settings.values.liveActivitiesEnabled)
            Toggle(isOn: Binding(
                get: { model.settings.values.liveActivitiesEnabled },
                set: { model.settings.values.liveActivitiesEnabled = $0 },
            )) {
                SettingsRowLabel("Live Activity", systemImage: "bolt.horizontal.circle")
            }
            .accessibilityIdentifier("settings.liveActivity")
        } header: {
            SettingsSectionHeader("Live Activity")
        } footer: {
            SettingsFootnote(
                apple: "Shows running tasks on the Lock Screen and Dynamic Island.",
                classic: String(
                    localized: "Shows a running turn on the Lock Screen. Switching it off takes an activity that is up down with it and stops a new one from starting; it does not touch the conversation.",
                ),
            )
        }
    }

    // MARK: - 通知

    private var notificationKindsSection: some View {
        Section {
            ForEach(NotificationKind.allCases, id: \.self) { kind in
                Toggle(isOn: binding(for: kind)) {
                    SettingsRowLabel(title(for: kind), systemImage: symbol(for: kind))
                }
                .accessibilityIdentifier(identifier(for: kind))
            }
            Button {
                openNotificationSettings()
            } label: {
                HStack(spacing: 8) {
                    SettingsRowLabel("iOS notifications", systemImage: "bell.badge")
                    Spacer(minLength: 8)
                    Text(permission?.description ?? String(localized: "Checking…"))
                        .foregroundStyle(Color.secondary)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings.notify.authorization")
        } header: {
            SettingsSectionHeader("Notifications")
        } footer: {
            // `String(localized:)` rather than a literal, and the whole sentence
            // in one piece: `Text` given a concatenation of literals resolves to
            // the `StringProtocol` overload, which is not localized -- and a
            // Chinese screen with an English paragraph in the middle of it is
            // exactly what that looks like. Apple Design keeps the rule and
            // drops the essay.
            SettingsFootnote(
                apple: "Muted types are not shown.",
                classic: String(
                    localized: "A notification whose kind is switched off is dropped when it arrives, whatever iOS is set to. The line above is the system permission: if it says notifications are off, no switch here can bring them back.",
                ),
            )
        }
    }

    /// The switch for one kind, written straight through to the stored value.
    ///
    /// Built by hand rather than projected with `@Bindable`, because a kind is an
    /// argument and not a property: there is no key path to a `Bool`. The write
    /// goes through `values`, whose `didSet` persists it and logs it, so a switch
    /// flipped here is on disk before the finger is off the screen.
    ///
    /// - Parameter kind: the notification kind.
    /// - Returns: a binding for its switch.
    private func binding(for kind: NotificationKind) -> Binding<Bool> {
        Binding(
            get: { model.settings.values.notifications.isEnabled(kind) },
            set: { enabled in
                model.settings.values.notifications.set(enabled, for: kind)
                if enabled {
                    Task {
                        await Permissions.requestNotifications()
                        await model.ensurePushRegistration()
                    }
                }
            },
        )
    }

    private func openNotificationSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    /// What one kind is called on screen.
    /// - Parameter kind: the notification kind.
    /// - Returns: its label.
    private func title(for kind: NotificationKind) -> LocalizedStringKey {
        switch kind {
        case .turnFinished: "Task complete"
        case .turnInterrupted: "Task interrupted"
        case .question: "Model question"
        case .approval: "Permission needed"
        }
    }

    /// The symbol for one kind.
    /// - Parameter kind: the notification kind.
    /// - Returns: an SF Symbol name.
    private func symbol(for kind: NotificationKind) -> String {
        switch kind {
        case .turnFinished: "checkmark.circle"
        case .turnInterrupted: "exclamationmark.triangle"
        case .question: "questionmark.bubble"
        case .approval: "hand.raised"
        }
    }

    /// The accessibility identifier for one kind's switch.
    ///
    /// Built from the kind's *wire* name rather than from its Swift case name, so
    /// the identifier is one derivation in one place: `settings.notify.turn-finished`,
    /// not `settings.notify.turnFinished`. A UI test asks for the hyphenated form,
    /// and asking for the other one finds nothing at all -- which is how this was
    /// learned.
    ///
    /// - Parameter kind: the notification kind.
    /// - Returns: the identifier a UI test looks for.
    private func identifier(for kind: NotificationKind) -> String {
        "settings.notify.\(kind.rawValue)"
    }

    // MARK: - 按 Agent 通知

    private var perAgentSection: some View {
        Section {
            ForEach(AgentEngine.allCases) { engine in
                AgentNotificationRow(
                    engine: engine,
                    isOn: Binding(
                        get: { model.settings.values.agentNotifications.isEnabled(for: engine.rawValue) },
                        set: { model.settings.values.agentNotifications.set($0, for: engine.rawValue) },
                    ),
                )
            }
        } header: {
            SettingsSectionHeader("Per-Agent Alerts")
        } footer: {
            SettingsFootnote(
                apple: "Mute alerts when connected to specific agents.",
                classic: String(localized: "Mute alerts when connected to specific agents."),
            )
        }
    }

    // MARK: - 通知内容过滤

    private var contentFilterSection: some View {
        Section {
            Picker("Filter mode", selection: filterModeBinding) {
                Text("Show all").tag(NotificationContentFilterMode.all)
                Text("Hide sensitive").tag(NotificationContentFilterMode.hideSensitive)
                Text("Mute keywords").tag(NotificationContentFilterMode.mutedKeywords)
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("settings.notify.filterMode")

            if model.settings.values.notificationContentFilter.mode == .mutedKeywords {
                HStack(spacing: 8) {
                    TextField("Add keyword", text: $newKeyword)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit(addKeyword)
                        .accessibilityIdentifier("settings.notify.filterKeywordInput")
                    Button("Add", action: addKeyword)
                        .disabled(
                            newKeyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                        )
                        .accessibilityIdentifier("settings.notify.filterKeywordAdd")
                }

                let keywords = model.settings.values.notificationContentFilter.mutedKeywords
                if !keywords.isEmpty {
                    NotificationFilterChips(keywords: keywords) { keyword in
                        withMizarAnimation(.mizarSnappy) {
                            model.settings.values.notificationContentFilter.removeKeyword(keyword)
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 10, trailing: 12))
                }
            }
        } header: {
            SettingsSectionHeader("Content Filter")
        } footer: {
            SettingsFootnote(
                apple: "Filter foreground alerts by sensitivity or keywords.",
                classic: String(
                    localized: "Show every foreground alert, hide alerts that look like they carry a credential, or mute alerts containing any of your keywords.",
                ),
            )
        }
        .mizarFeedback(.selection, trigger: model.settings.values.notificationContentFilter.mode)
    }

    private var filterModeBinding: Binding<NotificationContentFilterMode> {
        Binding(
            get: { model.settings.values.notificationContentFilter.mode },
            set: { newValue in
                guard model.settings.values.notificationContentFilter.mode != newValue else { return }
                withMizarAnimation(.mizarSnappy) {
                    model.settings.values.notificationContentFilter.mode = newValue
                }
            },
        )
    }

    private func addKeyword() {
        let keyword = newKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return }
        withMizarAnimation(.mizarSnappy) {
            model.settings.values.notificationContentFilter.addKeyword(keyword)
            newKeyword = ""
        }
    }

}

/// One agent's notification switch with its own brand mark.
struct AgentNotificationRow: View {
    let engine: AgentEngine
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(spacing: 8) {
                AgentMark(engine: engine, size: 20)
                Text(engine.title)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        }
        .accessibilityIdentifier("settings.notify.agent.\(engine.rawValue)")
    }
}

/// Removable capsule chips for the muted keyword list.
struct NotificationFilterChips: View {
    let keywords: [String]
    let onRemove: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(keywords, id: \.self) { keyword in
                    Button {
                        onRemove(keyword)
                    } label: {
                        HStack(spacing: 5) {
                            Text(keyword)
                                .font(.footnote.weight(.medium))
                                .lineLimit(1)
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                        }
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(
                            Capsule().fill(Color.primary.opacity(0.07)),
                        )
                        .overlay {
                            Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.6)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: "\(keyword), remove"))
                    .accessibilityIdentifier("settings.notify.filterKeyword.\(keyword)")
                }
            }
            .padding(.vertical, 1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
