//
//  AboutSettingsView.swift
//  DSH-Mizar
//
//  What this build is, where its community is, who wrote it, and -- behind the
//  same shelf -- the tools that only exist for testing.
//
//  The order is the order of the questions: where it comes from, what it is,
//  who made it. The developer section is the "and more" of 关于与更多: pairing
//  with a code is the old way in, kept for a developer machine, a relay that has
//  not been flipped to accounts, and a UI test.
//

import MizarKit
import SwiftUI
import UIKit

struct AboutSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(InterfaceTourCoordinator.self) private var interfaceTour: InterfaceTourCoordinator?
    /// Closes the settings sheet this page was pushed in.
    var onDone: (() -> Void)?
    /// Restarts the hero's one-shot assembly when the sheet opens again.
    var animationToken: Int = 0
    /// The system's browser opener, for the source link.
    @Environment(\.openURL) private var openURL

    @AppStorage(OnboardingKeys.replayRequested) private var replayRequested = false
    /// The pairing sheet, kept here as a developer tool while accounts replace it.
    @State private var showingPairing = false
    /// Whether the experimental relay is on, mirrored so the switch can wait for
    /// the warning before it changes.
    @State private var developerMode = DeveloperRelay.isEnabled()
    /// The warning between the tap and the change.
    @State private var showingDeveloperModeWarning = false
    @AppStorage(ComposerStyle.storageKey) private var designStyle: ComposerStyle = .appleDesign

    var body: some View {
        SettingsPage(title: "About & More", onDone: onDone) {
            List {
                if designStyle == .appleDesign {
                    brandHero
                }
                aboutSection
                surveysSection
                creditsSection
                developerSection
            }
            .refreshable { await model.credits.refresh() }
            .task { await model.credits.start() }
            .alert(
                Text("Do not turn this on unless you are debugging the app"),
                isPresented: $showingDeveloperModeWarning,
            ) {
                Button("Turn On") {
                    applyDeveloperMode(true)
                }
                .accessibilityIdentifier("settings.about.developerMode.enable")
                Button("Don't Turn On", role: .cancel) {
                    // The switch may have animated on before the alert; the
                    // relay is still off, so putting the row back is enough.
                    developerMode = DeveloperRelay.isEnabled()
                }
                .accessibilityIdentifier("settings.about.developerMode.cancel")
            } message: {
                Text("Turning this on connects the phone to the developer server (experimental relay).")
            }
        }
    }

    // MARK: - 关于

    /// The mark that used to head the directory. Apple Design keeps the
    /// directory for accounts and shelves, and puts the brand here.
    private var brandHero: some View {
        Section {
            VStack(spacing: 8) {
                MizarIconTile(size: 72, motion: .assembling, animationToken: animationToken)
                Text(verbatim: "DSH-Mizar")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.primary)
                Text(AppModel.versionLine)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Text(SettingsPairingLine.text(
                    isLocalAgent: model.isLocalAgentMode,
                    hostName: model.host?.displayName,
                ))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    private var aboutSection: some View {
        Section {
            Button {
                openSource()
            } label: {
                LabeledContent {
                    Image(systemName: "arrow.up.right")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } label: {
                    SettingsRowLabel("Source code", systemImage: "chevron.left.forwardslash.chevron.right")
                }
            }
            .accessibilityIdentifier("settings.about.source")

            Button {
                interfaceTour?.requestReplay()
                onDone?()
            } label: {
                SettingsRowLabel("Interface tour", systemImage: "rectangle.inset.filled.and.person.filled")
            }
            .accessibilityIdentifier("settings.about.interfaceTour")

            Button {
                replayRequested = true
                onDone?()
            } label: {
                SettingsRowLabel("Replay welcome", systemImage: "sparkles")
            }
            .accessibilityIdentifier("settings.about.replayOnboarding")

            // 兑换邀请码 lives on the account screen, next to the plan it pays
            // for: an invite is an account thing, and About is about the build.
            LabeledContent {
                Text(AppModel.versionLine)
                    .monospacedDigit()
            } label: {
                SettingsRowLabel("Version", systemImage: "number")
            }
            .accessibilityIdentifier("settings.about.version")
        } header: {
            SettingsSectionHeader("About")
        }
    }

    // MARK: - 问卷

    /// The operator's questionnaires, one row in and one shelf further.
    ///
    /// It lives on this page because a questionnaire is about the product the
    /// way "about" is: the operator asks, the operator pays in paid days, and
    /// nothing about using the app changes while one is open.
    private var surveysSection: some View {
        Section {
            NavigationLink {
                SurveysView()
            } label: {
                SettingsRowLabel("Questionnaires", systemImage: "checklist")
            }
            .accessibilityIdentifier("settings.about.surveys")
        } header: {
            SettingsSectionHeader("Questionnaires")
        } footer: {
            Text("Fill one in and the reward it carries is added to your account. Each account can answer each questionnaire once.")
        }
    }

    // MARK: - 鸣谢

    /// The contributors, one row each, tappable to their GitHub profile.
    private var creditsSection: some View {
        Section {
            if model.credits.contributors.isEmpty {
                HStack(spacing: 10) {
                    if case .loading = model.credits.state {
                        ProgressView().controlSize(.small)
                    }
                    Text(creditsEmptyText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("settings.credits.empty")
                }
                .padding(.vertical, 4)
            } else {
                ForEach(model.credits.contributors) { contributor in
                    Link(destination: contributor.profileURL) {
                        ContributorRow(
                            contributor: contributor,
                            avatar: model.credits.avatar(for: contributor.login),
                        )
                    }
                    .accessibilityIdentifier("settings.credits.row.\(contributor.login)")
                }
            }
        } header: {
            SettingsSectionHeader("Credits")
        }
    }

    /// What an empty list says, by state.
    private var creditsEmptyText: String {
        switch model.credits.state {
        case .failed:
            // The technical detail is for the log, not for a settings row: it
            // is raw GitHub English and says nothing the operator can act on.
            String(localized: "The contributor list is unavailable right now.")
        case .loading: String(localized: "Loading contributors…")
        default: String(localized: "No contributors to show yet.")
        }
    }

    /// Open the project in the default browser.
    private func openSource() {
        // The system's own opener, so the operator's browser choice is honoured
        // and nothing here pretends to be a browser view.
        guard let url = URL(string: "https://github.com/ShirazuNagisa/DSH-Mizar") else { return }
        openURL(url)
    }

    // MARK: - 开发者

    /// The tools that only exist for testing or for a host without an account.
    ///
    /// Developer mode is visible and guarded by a warning: it moves the device
    /// token to another server, so it must not be reachable by accident. Pairing
    /// is the old way in -- accounts replaced it for everyday use, but a
    /// developer machine, a relay that has not been flipped to accounts, and a
    /// UI test all still need the code path.
    private var developerSection: some View {
        Section {
            Toggle(isOn: developerModeBinding) {
                SettingsRowLabel("Developer Mode", systemImage: "hammer")
            }
            .settingsAccentTint(enabled: designStyle == .classic)
            .accessibilityIdentifier("settings.about.developerMode")
            .accessibilityValue(developerMode ? Text("On") : Text("Off"))
            if AppModel.showsManualPairing {
                Button("Pair a computer") {
                    showingPairing = true
                }
                .settingsAccentTint(enabled: designStyle == .classic)
                .accessibilityIdentifier("settings.pair")
            }
        } header: {
            SettingsSectionHeader("Developer")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("Turns on the experimental relay for debugging. The phone redials through it as soon as the switch changes.")
                if AppModel.showsManualPairing {
                    Text("Pairing with a code is kept for development; sign in above to find your computers by account.")
                }
            }
        }
        .sheet(isPresented: $showingPairing) {
            PairingSheet()
        }
    }

    /// The switch reads the relay and only writes it after the warning's "Turn
    /// On"; a tap that opens the warning leaves the row off.
    private var developerModeBinding: Binding<Bool> {
        Binding(
            get: { developerMode },
            set: { wantsOn in
                if wantsOn {
                    showingDeveloperModeWarning = true
                } else {
                    applyDeveloperMode(false)
                }
            },
        )
    }

    /// Write the switch, then make the open connection follow it.
    ///
    /// `setEnabled` rather than `toggle`: the alert can be confirmed after the
    /// row's own tap, and a blind toggle would turn the mode back off.
    private func applyDeveloperMode(_ enabled: Bool) {
        DeveloperRelay.setEnabled(enabled)
        // An environment override wins over the stored value; the row shows what
        // the next dial will actually use.
        developerMode = DeveloperRelay.isEnabled()
        Task { await model.developerRelayChanged() }
    }
}

/// One contributor: avatar, name, what they did, and the way to their profile.
struct ContributorRow: View {
    let contributor: Contributor
    let avatar: UIImage?

    /// Built as `Text`, not `String`: the row has to follow the environment's
    /// language (the snapshot suite renders both), while `String(localized:)`
    /// follows the process locale and returned Chinese inside an English view.
    ///
    /// Pieces are interpolated rather than added. `Text` + `Text` is deprecated
    /// on iOS 26, and interpolation keeps each piece's own catalogue key.
    private var detailText: Text {
        let commits: Text? = if contributor.commits > 0 {
            contributor.commits == 1
                ? Text("1 commit")
                : Text("\(contributor.commits) commits")
        } else {
            nil
        }
        let coauthored: Text? = if contributor.coAuthored > 0 {
            contributor.coAuthored == 1
                ? Text("1 co-authored")
                : Text("\(contributor.coAuthored) co-authored")
        } else {
            nil
        }
        switch (commits, coauthored) {
        case let (commits?, coauthored?):
            return Text("\(commits) · \(coauthored)")
        case let (commits?, nil):
            return commits
        case let (nil, coauthored?):
            return coauthored
        case (nil, nil):
            return Text("Contributor")
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            avatarView
                .frame(width: 32, height: 32)
                .clipShape(Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(contributor.name ?? contributor.login)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                (contributor.name == nil
                    ? detailText
                    : Text("\(Text(verbatim: "@\(contributor.login)")) · \(detailText)"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Image(systemName: "arrow.up.right")
                .font(.footnote)
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var avatarView: some View {
        if let avatar {
            Image(uiImage: avatar).resizable().scaledToFill()
        } else {
            ZStack {
                Circle().fill(.fill.tertiary)
                Image(systemName: "person.fill")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
    }
}
