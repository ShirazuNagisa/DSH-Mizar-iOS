//
//  OnboardingView.swift
//  DSH-Mizar
//
//  The first-run route for an on-device agent or a computer on an official or
//  self-hosted relay.
//

import MizarKit
import SwiftUI
import UIKit

/// Where first-run answers live.
enum OnboardingKeys {
    static let done = "mizar.onboarding.done"
    static let started = "mizar.onboarding.started"
    static let version = "mizar.onboarding.version"
    static let location = "mizar.onboarding.location"
    static let lastStep = "mizar.onboarding.lastStep"
    static let replayRequested = "mizar.onboarding.replayRequested"

    /// The guide this build records when it finishes.
    ///
    /// Version numbers change only by explicit release instruction. The value is
    /// completion metadata, not the gate that forces completed users to replay.
    static let requiredVersion = "0.9.11"

    static func isComplete(storedVersion: String?) -> Bool {
        guard let storedVersion, !storedVersion.isEmpty else { return false }
        return storedVersion.compare(requiredVersion, options: .numeric) != .orderedAscending
    }
}

struct OnboardingView: View {
    var isUpdate = false
    var onExit: () -> Void = {}
    let onShowDemo: () -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @AppStorage(OnboardingKeys.done) private var done = false
    @AppStorage(OnboardingKeys.started) private var started = false
    @AppStorage(OnboardingKeys.version) private var guideVersion = ""
    @AppStorage(OnboardingKeys.location) private var storedLocation: OnboardingAgentLocation = .computer
    @AppStorage(OnboardingKeys.lastStep) private var lastStepRaw = OnboardingStep.welcome.rawValue

    @State private var location: OnboardingAgentLocation = .computer
    @State private var step: OnboardingStep = .welcome
    @State private var direction = 1
    @State private var restoredInitialStep = false
    @State private var appeared = false
    @State private var accountSheet: AccountSheet?
    @State private var showingModels = false
    @State private var showingDeviceManagement = false

    @State private var serverChoice: ServerMode = .official
    @State private var serverDomain = ""
    @State private var serverPin = ""
    @State private var serverCheck: OnboardingServerCheck = .idle
    @State private var verifiedOrigin: String?
    @State private var checkTask: Task<Void, Never>?

    @State private var directory: DirectoryState = .loading
    @State private var selectedDesktop: SelfHostedDesktop?
    @State private var pairingCode = ""
    @State private var pairingInFlight = false
    @State private var pairedName: String?
    @State private var pairFailure: String?
    @State private var releaseLinkCopied = false

    @State private var syncCoordinator = OnboardingSyncCoordinator()
    @State private var bootstrapEnvironment: OnboardingBootstrapEnvironment?
    @State private var syncSetupProblem: String?
    @State private var finishProblem: String?
    @State private var localBootAttempted = false
    @State private var notificationPermission: NotificationPermission?
    @State private var localNetworkPermission: LocalNetworkPermissionObservation?

    private struct AccountSheet: Identifiable {
        let id = UUID()
        let mode: AccountScreen.Mode
    }

    private enum DirectoryState: Equatable {
        case loading
        case loaded([SelfHostedDesktop])
        case failed(String)
    }

    private static let desktopReleaseURL = URL(
        string: "https://github.com/ShirazuNagisa/AGI-Mizar/releases",
    )!

    private var visibleSteps: [OnboardingStep] {
        OnboardingNavigation.visibleSteps(
            location: location,
            serverMode: serverChoice,
        )
    }

    private var stepIndex: Int {
        OnboardingNavigation.progressIndex(for: step, in: visibleSteps)
    }

    var body: some View {
        ZStack {
            background
            VStack(spacing: 0) {
                progress
                ScrollView {
                    page
                        .id(step)
                        .transition(pageTransition)
                        .frame(maxWidth: 640)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, Theme.Space.xxl)
                        .padding(.top, Theme.Space.xxl)
                        .padding(.bottom, Theme.Space.xxl)
                }
                .scrollBounceBehavior(.basedOnSize)
                footer
            }
            .padding(.top, Theme.Space.sm)
        }
        .environment(\.colorScheme, .dark)
        .opacity(appeared ? 1 : 0)
        .onAppear { prepareInitialState() }
        .onChange(of: step) { _, next in
            guard !isUpdate else { return }
            lastStepRaw = next.rawValue
        }
        .onChange(of: model.account.isLoggedIn) { _, signedIn in
            if signedIn { accountSheet = nil }
        }
        .onChange(of: model.serverSelection.mode) { _, mode in
            serverChoice = mode
            step = OnboardingNavigation.coherentStep(
                step,
                location: location,
                serverMode: mode,
            )
            if mode == .selfHosted {
                accountSheet = nil
            }
        }
        .sheet(item: $accountSheet) { sheet in
            NavigationStack {
                AccountScreen(
                    onDone: { accountSheet = nil },
                    presentation: .onboarding(sheet.mode),
                )
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showingModels) {
            NavigationStack {
                LocalAgentModelsView(
                    agent: model.localAgent,
                    onChanged: { model.localAgent.refreshKeyPresence() },
                )
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") {
                            showingModels = false
                            model.localAgent.refreshKeyPresence()
                        }
                    }
                }
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showingDeviceManagement) {
            NavigationStack {
                HostListView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showingDeviceManagement = false }
                        }
                    }
            }
            .presentationDetents([.large])
        }
        .task(id: onboardingObservationKey) {
            switch step {
            case .sync:
                await prepareSyncPage()
            case .summary where location == .computer:
                await restoreSyncState()
            default:
                break
            }
        }
    }

    // MARK: Chrome

    private var background: some View {
        ZStack {
            LinearGradient(
                colors: [Theme.navy, Theme.navyDeep],
                startPoint: .top,
                endPoint: .bottom,
            )
            .ignoresSafeArea()
            RadialGradient(
                colors: [Color.accentColor.opacity(0.22), .clear],
                center: .init(x: 0.5, y: 0.22),
                startRadius: 10,
                endRadius: 420,
            )
            .ignoresSafeArea()
        }
    }

    private var progress: some View {
        HStack(spacing: Theme.Space.sm) {
            if stepIndex > 0 {
                Button(action: goBack) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 38, height: 38)
                }
                .buttonStyle(.glass)
                .accessibilityLabel(Text("Back"))
                .accessibilityIdentifier("onboarding.back")
            }

            HStack(spacing: 5) {
                ForEach(Array(visibleSteps.enumerated()), id: \.element.id) { index, item in
                    Capsule()
                        .fill(index <= stepIndex ? Color.accentColor : Color.white.opacity(0.16))
                        .frame(width: item == step ? 22 : 6, height: 4)
                }
            }
            .accessibilityHidden(true)

            Spacer(minLength: 0)

            Text(verbatim: "\(stepIndex + 1) / \(visibleSteps.count)")
                .font(.caption.weight(.medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.55))
                .accessibilityIdentifier("onboarding.step")

            if isUpdate {
                Button(action: exitReplay) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.glass)
                .accessibilityLabel(Text("Close"))
                .accessibilityIdentifier("onboarding.close")
            }
        }
        .frame(maxWidth: 640)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, Theme.Space.xxl)
        .padding(.top, Theme.Space.md)
        .padding(.bottom, Theme.Space.sm)
    }

    @ViewBuilder
    private var page: some View {
        switch step {
        case .welcome:
            welcomePage
        case .location:
            locationPage
        case .server:
            serverPage
        case .desktop:
            desktopPage
        case .account:
            accountPage
        case .connect:
            connectPage
        case .sync:
            syncPage
        case .network:
            networkPage
        case .localSetup:
            localSetupPage
        case .summary:
            summaryPage
        }
    }

    private var footer: some View {
        VStack(spacing: Theme.Space.md) {
            if step == .welcome || (step == .account && !model.account.isLoggedIn) {
                OfflineDemoButton(action: onShowDemo)
                    .accessibilityIdentifier("onboarding.demo")
            }
            if let finishProblem, step == .summary {
                Text(verbatim: finishProblem)
                    .font(.footnote)
                    .foregroundStyle(Theme.failed)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button(action: advanceOrFinish) {
                Text(primaryButtonTitle)
                    .font(.headline)
                    .foregroundStyle(Theme.onAccent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.extraLarge)
            .disabled(!canAdvance)
            .opacity(canAdvance ? 1 : 0.45)
            .accessibilityIdentifier(step == .summary ? "onboarding.done" : "onboarding.next")
        }
        .frame(maxWidth: 640)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, Theme.Space.xxl)
        .padding(.top, Theme.Space.md)
        .padding(.bottom, Theme.Space.lg)
    }

    // MARK: Welcome

    private var welcomePage: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xxl) {
            MizarIconTile(size: 88, motion: .assembling, animationToken: 1)
                .frame(maxWidth: .infinity, alignment: .leading)

            pageHeader(
                icon: nil,
                title: "Welcome to DSH-Mizar",
                subtitle: "Use an agent on this iPhone, or control an agent on your computer.",
            )

            VStack(alignment: .leading, spacing: Theme.Space.md) {
                featureRow(
                    icon: "desktopcomputer",
                    title: "On a computer",
                    detail: "Your Mac or PC keeps the sessions, files and models.",
                )
                featureRow(
                    icon: "iphone.gen3",
                    title: "On this iPhone",
                    detail: "Runs here without an account, server or desktop app.",
                )
                featureRow(
                    icon: "lock.shield",
                    title: "You choose the scope",
                    detail: "Local sessions never inherit a remote account or connection.",
                )
            }
        }
    }

    // MARK: Location

    private var locationPage: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xxl) {
            pageHeader(
                icon: "square.stack.3d.up",
                title: "Where does the agent run?",
                subtitle: "The computer is the default. The on-device agent is available without another device.",
            )

            choiceCard(
                selected: location == .computer,
                icon: "desktopcomputer",
                title: "On a computer",
                detail: "Use AGI Mizar on a Mac or PC through an official or self-hosted server.",
                identifier: "onboarding.location.computer",
            ) {
                selectLocation(.computer)
            }

            choiceCard(
                selected: location == .local,
                icon: "iphone.gen3",
                title: "On this iPhone",
                detail: "No account, server, desktop installation or remote sync.",
                identifier: "onboarding.location.local",
            ) {
                selectLocation(.local)
            }
        }
    }

    // MARK: Server

    private var serverPage: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xxl) {
            pageHeader(
                icon: "server.rack",
                title: "Which server does the computer use?",
                subtitle: "The server connects this phone to AGI Mizar on your computer.",
            )

            choiceCard(
                selected: serverChoice == .official,
                icon: "cloud",
                title: "AGI Mizar Official",
                detail: "Use an official account and its registered computers.",
                identifier: "onboarding.server.official",
            ) {
                chooseServer(.official)
            }

            choiceCard(
                selected: serverChoice == .selfHosted,
                icon: "server.rack",
                title: "My own server",
                detail: "Connect only to computers paired under this exact server.",
                identifier: "onboarding.server.self",
            ) {
                chooseServer(.selfHosted)
            }

            if serverChoice == .selfHosted {
                card {
                    VStack(alignment: .leading, spacing: Theme.Space.lg) {
                        labelledField(
                            title: "Server address",
                            hint: "A domain or host:port. HTTPS is added when omitted.",
                        ) {
                            TextField("relay.example.com", text: $serverDomain)
                                .textContentType(.URL)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .foregroundStyle(.white)
                                .accessibilityLabel(Text("Server address"))
                                .accessibilityIdentifier("onboarding.server.domain")
                                .onChange(of: serverDomain) { _, _ in invalidateServerCheck() }
                        }

                        labelledField(
                            title: "Server PIN",
                            hint: "Only when the server was installed with a PIN.",
                        ) {
                            SecureField("Optional PIN", text: $serverPin)
                                .textContentType(.password)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .foregroundStyle(.white)
                                .accessibilityLabel(Text("Server PIN"))
                                .accessibilityIdentifier("onboarding.server.pin")
                                .onChange(of: serverPin) { _, _ in invalidateServerCheck() }
                        }

                        Button(action: verifyServer) {
                            HStack(spacing: 8) {
                                if serverCheck == .checking {
                                    ProgressView().controlSize(.small)
                                }
                                Text(serverCheck == .checking ? "Verifying…" : "Verify and continue")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                        }
                        .buttonStyle(.glass)
                        .disabled(
                            serverDomain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                || serverCheck == .checking,
                        )
                        .accessibilityLabel(Text("Verify server origin"))
                        .accessibilityIdentifier("onboarding.server.verify")

                        serverCheckStatus
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var serverCheckStatus: some View {
        HStack(alignment: .top, spacing: 8) {
            switch serverCheck {
            case .idle:
                Text("Not verified yet.")
            case .checking:
                Text("Checking the server…")
            case .success:
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Color.accentColor)
                Text("Connected to this exact server.")
            case .failure(let message):
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.waiting)
                Text(verbatim: message)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.footnote)
        .foregroundStyle(.white.opacity(0.72))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("onboarding.server.status")
    }

    // MARK: Desktop install

    private var desktopPage: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xxl) {
            pageHeader(
                icon: "desktopcomputer",
                title: "Install AGI Mizar on your computer",
                subtitle: "Download and open it. The next step uses the same \(serverChoice == .selfHosted ? "self-hosted server" : "official account") on this phone and that computer.",
            )

            card {
                VStack(alignment: .leading, spacing: Theme.Space.lg) {
                    desktopStep(1, title: "Download", detail: "Choose the installer for your computer.")
                    desktopStep(2, title: "Install and open it", detail: "Leave AGI Mizar running on the computer.")
                    desktopStep(3, title: "Return here", detail: "The next page proves the account or pairing.")
                }
            }

            Text(verbatim: Self.desktopReleaseURL.absoluteString)
                .font(.caption.monospaced())
                .foregroundStyle(.white.opacity(0.62))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("onboarding.desktop.url")

            HStack(spacing: Theme.Space.md) {
                Button {
                    openURL(Self.desktopReleaseURL)
                } label: {
                    Label("Open download page", systemImage: "arrow.up.right")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .accessibilityIdentifier("onboarding.desktop.open")

                Button {
                    UIPasteboard.general.string = Self.desktopReleaseURL.absoluteString
                    releaseLinkCopied = true
                    Task {
                        try? await Task.sleep(for: .seconds(2))
                        releaseLinkCopied = false
                    }
                } label: {
                    Label(
                        releaseLinkCopied ? "Link copied" : "Copy link",
                        systemImage: releaseLinkCopied ? "checkmark" : "doc.on.doc",
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .accessibilityIdentifier("onboarding.desktop.copy")
            }
        }
    }

    // MARK: Account

    private var accountPage: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xxl) {
            pageHeader(
                icon: "person.crop.circle",
                title: "Sign in",
                subtitle: "Use the same official account on the phone and on AGI Mizar.",
            )

            if model.account.isLoggedIn {
                card {
                    HStack(spacing: Theme.Space.lg) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.title2)
                            .foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: model.account.user?.username ?? String(localized: "Signed in"))
                                .font(.headline)
                            if let email = model.account.user?.email, !email.isEmpty {
                                Text(verbatim: email)
                                    .font(.subheadline)
                                    .foregroundStyle(.white.opacity(0.58))
                            }
                        }
                    }
                }
                .accessibilityIdentifier("onboarding.account.signedIn")
            } else {
                card {
                    VStack(spacing: Theme.Space.md) {
                        Button {
                            accountSheet = AccountSheet(mode: .login)
                        } label: {
                            Label("Sign in", systemImage: "person.crop.circle")
                                .font(.headline)
                                .foregroundStyle(Theme.onAccent)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.glassProminent)
                        .accessibilityIdentifier("onboarding.account.signIn")

                        Button {
                            accountSheet = AccountSheet(mode: .register)
                        } label: {
                            Text("Create account")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.glass)
                        .accessibilityIdentifier("onboarding.account.register")
                    }
                }
            }

            if let error = model.account.lastError {
                AccountInlineErrorView(message: error, diagnostic: model.account.lastDiagnostic)
            }
        }
    }

    // MARK: Self-hosted pairing

    private var connectPage: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xxl) {
            pageHeader(
                icon: "link",
                title: "Connect the same server",
                subtitle: "Only computers paired under this exact server count. At least one is required.",
            )

            switch directory {
            case .loading:
                progressCard("Reading computers on this server…")
            case .failed(let message):
                errorCard(message, retry: { Task { await loadDirectory() } })
            case .loaded(let desktops):
                if desktops.isEmpty {
                    emptyDirectoryCard
                } else {
                    VStack(spacing: Theme.Space.md) {
                        ForEach(desktops) { desktop in
                            desktopRow(desktop)
                        }
                    }
                }
            }

            if !isUpdate, let selectedDesktop, pairedName == nil {
                pairingCard(selectedDesktop)
            }

            if !isUpdate, let pairedName {
                card {
                    Label(
                        String(format: String(localized: "Paired with %@"), pairedName),
                        systemImage: "checkmark.circle.fill",
                    )
                    .font(.headline)
                    .foregroundStyle(.white)
                }
                .accessibilityIdentifier("onboarding.connect.paired")
            }

            if let pairFailure {
                Text(verbatim: pairFailure)
                    .font(.footnote)
                    .foregroundStyle(Theme.failed)
                    .accessibilityIdentifier("onboarding.connect.failure")
            }
        }
        .task { await loadDirectory() }
    }

    private var emptyDirectoryCard: some View {
        card {
            VStack(alignment: .leading, spacing: Theme.Space.md) {
                Text("No computer is online on this server.")
                    .font(.headline)
                Text("Open AGI Mizar on the computer, connect it to this exact server, and pair it here.")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.58))
                Button("Try again") {
                    Task { await loadDirectory() }
                }
                .font(.subheadline.weight(.semibold))
                .accessibilityIdentifier("onboarding.connect.retry")
            }
        }
        .accessibilityIdentifier("onboarding.connect.empty")
    }

    private func desktopRow(_ desktop: SelfHostedDesktop) -> some View {
        let selected = selectedDesktop?.id == desktop.id
        return Button {
            selectedDesktop = desktop
            pairingCode = ""
            pairFailure = nil
        } label: {
            HStack(spacing: Theme.Space.lg) {
                Image(systemName: desktop.platform == "windows" ? "pc" : "desktopcomputer")
                    .font(.title3)
                    .foregroundStyle(selected ? Theme.onAccent : Color.accentColor)
                    .frame(width: 38, height: 38)
                    .background(
                        selected ? Color.accentColor : Color.accentColor.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous),
                    )
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: desktop.name)
                        .font(.headline)
                    Text(verbatim: desktop.platformLabel ?? String(localized: "Online"))
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.55))
                }
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : .white.opacity(0.28))
            }
            .padding(Theme.Space.xl)
            .background(.white.opacity(selected ? 0.10 : 0.06), in: RoundedRectangle(cornerRadius: Theme.Radius.card))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("onboarding.connect.desktop.\(desktop.id)")
    }

    private func pairingCard(_ desktop: SelfHostedDesktop) -> some View {
        card {
            VStack(alignment: .leading, spacing: Theme.Space.md) {
                Text(String(format: String(localized: "Enter the code shown on %@."), desktop.name))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)

                TextField("Pairing code", text: $pairingCode)
                    .font(.body.monospaced().weight(.semibold))
                    .textContentType(.oneTimeCode)
                    .keyboardType(.asciiCapable)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .foregroundStyle(.white)
                    .padding(.horizontal, Theme.Space.md)
                    .padding(.vertical, Theme.Space.sm)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: Theme.Radius.sm))
                    .accessibilityIdentifier("onboarding.connect.code")
                    .onChange(of: pairingCode) { _, value in
                        var normalized = AppModel.normalizedPairingCode(value)
                        if normalized.count > 12 { normalized = String(normalized.prefix(12)) }
                        if normalized != value { pairingCode = normalized }
                        pairFailure = nil
                    }

                Button {
                    pair(desktop)
                } label: {
                    HStack(spacing: 8) {
                        if pairingInFlight { ProgressView().controlSize(.small) }
                        Text(pairingInFlight ? "Pairing…" : "Pair")
                            .font(.headline)
                            .foregroundStyle(Theme.onAccent)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .disabled(
                    pairingInFlight
                        || !AppModel.isPlausiblePairingCode(AppModel.normalizedPairingCode(pairingCode)),
                )
                .accessibilityIdentifier("onboarding.connect.pair")
            }
        }
    }

    // MARK: Sync

    private var syncPage: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xxl) {
            pageHeader(
                icon: "arrow.triangle.2.circlepath",
                title: "Computers and sync",
                subtitle: "Every required computer needs a verified, durable first screen before setup can continue.",
            )

            if let syncSetupProblem {
                errorCard(syncSetupProblem, retry: requestSync)
            }

            if isUpdate {
                card {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Current synchronization status")
                                .font(.headline)
                            Text(syncSummaryText)
                                .font(.footnote)
                                .foregroundStyle(.white.opacity(0.55))
                        }
                        Spacer()
                        Button("Sync now", action: requestSync)
                            .buttonStyle(.glass)
                            .accessibilityIdentifier("onboarding.sync.now")
                    }
                }
            }

            switch syncCoordinator.rosterObservation {
            case .notLoaded:
                progressCard("Reading the computer directory…")
            case .failed:
                errorCard(rosterProblemText, retry: requestSync)
            case .complete where syncCoordinator.isRosterEmpty:
                emptyRosterCard
            case .complete:
                syncProgressCard
                VStack(spacing: Theme.Space.md) {
                    ForEach(syncCoordinator.devices) { device in
                        syncDeviceRow(device)
                    }
                }
            }

            Button {
                showingDeviceManagement = true
            } label: {
                Label("Manage computers", systemImage: "desktopcomputer")
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.glass)
            .accessibilityIdentifier("onboarding.sync.manage")
        }
    }

    private var syncProgressCard: some View {
        card {
            VStack(alignment: .leading, spacing: Theme.Space.md) {
                HStack {
                    Text("Required computers")
                        .font(.headline)
                    Spacer()
                    Text(
                        String(
                            format: String(localized: "%lld of %lld ready"),
                            syncCoordinator.progress.completed,
                            syncCoordinator.progress.total,
                        ),
                    )
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.65))
                }
                ProgressView(value: syncCoordinator.progress.fraction)
                    .tint(Color.accentColor)
                Text("First-screen history continues in the background after a computer is ready.")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.5))
            }
        }
        .accessibilityIdentifier("onboarding.sync.progress")
    }

    private var emptyRosterCard: some View {
        card {
            VStack(alignment: .leading, spacing: Theme.Space.md) {
                Label("No registered computers", systemImage: "desktopcomputer.trianglebadge.exclamationmark")
                    .font(.headline)
                Text("Install AGI Mizar, sign in with the same account, open it, then check again.")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.58))
                Button("Check again", action: requestSync)
                    .font(.subheadline.weight(.semibold))
            }
        }
        .accessibilityIdentifier("onboarding.sync.empty")
    }

    private func syncDeviceRow(_ device: OnboardingSyncCoordinator.Device) -> some View {
        card {
            VStack(alignment: .leading, spacing: Theme.Space.md) {
                VStack(alignment: .leading, spacing: Theme.Space.md) {
                    HStack(alignment: .top, spacing: Theme.Space.md) {
                        Image(systemName: device.isReady ? "checkmark.circle.fill" : "desktopcomputer")
                            .font(.title3)
                            .foregroundStyle(device.isReady ? Color.accentColor : .white.opacity(0.62))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: device.candidate.displayName)
                                .font(.headline)
                            Text(verbatim: device.candidate.directoryDeviceId)
                                .font(.caption.monospaced())
                                .foregroundStyle(.white.opacity(0.46))
                                .textSelection(.enabled)
                            if let agentId = device.candidate.expectedAgentId {
                                Text(String(format: String(localized: "Agent: %@"), agentId))
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.58))
                            }
                        }
                        Spacer()
                        Text(stageTitle(device.stage))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(device.isReady ? Color.accentColor : .white.opacity(0.62))
                    }

                    if let detail = stageDetail(device.stage) {
                        Text(verbatim: detail)
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.62))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("onboarding.sync.device.\(device.candidate.directoryDeviceId)")

                HStack {
                    Text(String(format: String(localized: "Attempt %lld"), device.attempts))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.44))
                    Spacer()
                    if !device.isReady, device.stage != .revoked {
                        Button("Retry") {
                            if isUpdate {
                                requestSync()
                            } else {
                                syncCoordinator.retry(device.id)
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .accessibilityIdentifier("onboarding.sync.retry.\(device.candidate.directoryDeviceId)")
                    }
                }
            }
        }
    }

    // MARK: Local setup

    private var localSetupPage: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xxl) {
            pageHeader(
                icon: "iphone.gen3",
                title: "Prepare the on-device agent",
                subtitle: "This route uses no account, server, desktop installation or remote sync.",
            )

            card {
                VStack(alignment: .leading, spacing: Theme.Space.lg) {
                    localStatusRow(
                        icon: "cpu",
                        title: "Agent",
                        value: localAgentStateText,
                        ready: model.localAgent.state == .running,
                    )
                    Divider().overlay(.white.opacity(0.10))
                    localStatusRow(
                        icon: "key",
                        title: "Model",
                        value: model.localAgent.hasConfiguredProvider
                            ? String(localized: "Ready")
                            : String(localized: "Configure a model"),
                        ready: model.localAgent.hasConfiguredProvider,
                    )
                    Divider().overlay(.white.opacity(0.10))
                    localStatusRow(
                        icon: "folder",
                        title: "Workspace",
                        value: model.workspaceChoices.isEmpty
                            ? String(localized: "Preparing workspace")
                            : String(
                                format: String(localized: "%lld available"),
                                model.workspaceChoices.count,
                            ),
                        ready: !model.workspaceChoices.isEmpty,
                    )
                }
            }
            .accessibilityIdentifier("onboarding.local.status")

            HStack(spacing: Theme.Space.md) {
                Button("Configure model") {
                    showingModels = true
                }
                .buttonStyle(.glass)
                .accessibilityIdentifier("onboarding.local.models")

                Button("Try agent again") {
                    Task { await startLocalAgent() }
                }
                .buttonStyle(.glass)
                .disabled(model.localAgent.state == .starting)
                .accessibilityIdentifier("onboarding.local.retry")
            }

            if case .failed(let message) = model.localAgent.state {
                Text(verbatim: PublicErrorPresenter.message(
                    from: message,
                    fallback: String(localized: "The on-device agent could not start. Try again."),
                    context: .localAgent,
                ))
                    .font(.footnote)
                    .foregroundStyle(Theme.failed)
            }
        }
        .task(id: localSetupTaskKey) {
            guard !localBootAttempted else { return }
            localBootAttempted = true
            await startLocalAgent()
        }
    }

    // MARK: Network and notifications

    private var networkPage: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xxl) {
            pageHeader(
                icon: "network",
                title: "Network and notifications",
                subtitle: "These choices affect reaching the computer. A refusal does not erase a saved first screen.",
            )

            VStack(spacing: Theme.Space.md) {
                toggleCard(
                    icon: "wifi",
                    title: "Local network first",
                    detail: "Use the same network when the computer is reachable there.",
                    isOn: Binding(
                        get: { model.settings.values.localNetworkFirst },
                        set: { enabled in
                            model.settings.values.localNetworkFirst = enabled
                            if enabled {
                                Task {
                                    localNetworkPermission = await Permissions.requestLocalNetwork()
                                }
                            } else {
                                localNetworkPermission = nil
                            }
                        },
                    ),
                    identifier: "onboarding.network.lan",
                )

                toggleCard(
                    icon: "bell",
                    title: "Notifications",
                    detail: "Task completion, approvals and questions.",
                    isOn: Binding(
                        get: { model.settings.values.notifications.suppressed.isEmpty },
                        set: { enabled in
                            for kind in NotificationKind.allCases {
                                model.settings.values.notifications.set(enabled, for: kind)
                            }
                            if enabled {
                                Task {
                                    await Permissions.requestNotifications()
                                    await model.ensurePushRegistration()
                                }
                            }
                        },
                    ),
                    identifier: "onboarding.alerts.notifications",
                )
            }

            card {
                VStack(spacing: Theme.Space.md) {
                    HStack {
                        Label("Notification permission", systemImage: "checkmark.shield")
                            .font(.subheadline)
                        Spacer()
                        Text(verbatim: notificationPermission?.description ?? String(localized: "Unknown"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.68))
                    }
                    HStack {
                        Label("Local network permission", systemImage: "wifi.shield")
                            .font(.subheadline)
                        Spacer()
                        Text(verbatim: localNetworkPermissionText)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.68))
                    }
                }
                .accessibilityIdentifier("onboarding.alerts.permission")
            }

            if model.isSelfHosted {
                Label(
                    "Self-hosted servers do not use official account push registration.",
                    systemImage: "bell.slash",
                )
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.58))
                .accessibilityIdentifier("onboarding.alerts.selfHosted")
            }
        }
        .task {
            notificationPermission = await NotificationPermission.current()
            if !isUpdate, model.settings.values.localNetworkFirst {
                localNetworkPermission = await Permissions.requestLocalNetwork()
            }
        }
    }

    // MARK: Summary

    private var summaryPage: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xxl) {
            pageHeader(
                icon: "checkmark.circle",
                title: location == .local ? "The on-device agent is ready" : "Your computers are ready",
                subtitle: location == .local
                    ? "The agent, model and workspace are ready on this iPhone."
                    : "The first cached computer will open when you continue.",
            )

            VStack(spacing: 0) {
                if location == .local {
                    summaryRow(icon: "iphone.gen3", title: "Agent", value: String(localized: "This iPhone"))
                    divider
                    summaryRow(icon: "key", title: "Model", value: String(localized: "Ready"))
                    divider
                    summaryRow(icon: "folder", title: "Workspace", value: String(localized: "Ready"))
                } else {
                    summaryRow(
                        icon: "server.rack",
                        title: "Server",
                        value: serverChoice == .official
                            ? String(localized: "AGI Mizar Official")
                            : model.selfHostedOrigin ?? String(localized: "Self-hosted server"),
                    )
                    divider
                    summaryRow(
                        icon: "desktopcomputer",
                        title: "Ready computers",
                        value: "\(syncCoordinator.progress.completed)",
                    )
                    divider
                    summaryRow(
                        icon: "cpu",
                        title: "Agents",
                        value: "\(readyAgentCount)",
                    )
                    divider
                    summaryRow(
                        icon: "doc.text.magnifyingglass",
                        title: "First screens",
                        value: "\(readySnapshotCount)",
                    )
                }
            }
            .padding(.vertical, Theme.Space.xs)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: Theme.Radius.card))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.card)
                    .strokeBorder(.white.opacity(0.10), lineWidth: 1),
            )
        }
    }

    // MARK: State

    private var canAdvance: Bool {
        switch step {
        case .welcome, .location, .desktop, .network:
            true
        case .server:
            OnboardingNavigation.serverContinue(
                choice: serverChoice,
                check: serverCheck,
                verifiedOrigin: verifiedOrigin,
                draft: serverSelectionDraft,
            )
        case .account:
            OnboardingNavigation.accountContinue(isSignedIn: model.account.isLoggedIn)
        case .connect:
            OnboardingNavigation.connectContinue(pairedComputers: pairedComputerCount)
        case .sync:
            OnboardingNavigation.syncContinue(
                rosterObservation: syncCoordinator.rosterObservation,
                canContinue: syncCoordinator.canContinue,
            )
        case .localSetup:
            localReady
        case .summary:
            location == .local
                ? localReady
                : syncCoordinator.canContinue && syncCoordinator.firstCandidate != nil
        }
    }

    private var primaryButtonTitle: LocalizedStringKey {
        switch step {
        case .welcome:
            "Set up"
        case .summary:
            location == .local ? "Enter on-device agent" : "Start using DSH-Mizar"
        default:
            "Continue"
        }
    }

    private var serverSelectionDraft: ServerSelection {
        ServerSelection(mode: serverChoice, origin: serverDomain, pin: serverPin)
    }

    private var pairedComputerCount: Int {
        guard let origin = model.selfHostedOrigin else { return 0 }
        return model.hosts.filter {
            $0.baseURL.flatMap(RelayTier.canonicalOrigin) == origin
        }.count
    }

    private var localReady: Bool {
        model.localAgent.state == .running
            && model.localAgent.hasConfiguredProvider
            && !model.workspaceChoices.isEmpty
            && model.isLocalAgentMode
            && model.phase == .ready
    }

    private var localAgentStateText: String {
        switch model.localAgent.state {
        case .idle:
            String(localized: "Not started")
        case .starting:
            String(localized: "Starting…")
        case .running:
            String(localized: "Ready")
        case .failed(let message):
            PublicErrorPresenter.message(
                from: message,
                fallback: String(localized: "The on-device agent could not start. Try again."),
                context: .localAgent,
            )
        }
    }

    private var localNetworkPermissionText: String {
        guard model.settings.values.localNetworkFirst else {
            return String(localized: "Not needed")
        }
        return switch localNetworkPermission {
        case .allowed?: String(localized: "Allowed")
        case .denied?: String(localized: "Off in iOS Settings")
        case .unknown?: String(localized: "Could not determine")
        case nil: String(localized: "Not checked yet")
        }
    }

    private var readyAgentCount: Int {
        Set(
            syncCoordinator.devices
                .filter(\.isReady)
                .map(\.candidate.expectedAgentId),
        ).count
    }

    private var readySnapshotCount: Int {
        syncCoordinator.devices.filter(\.isReady).count
    }

    private var rosterProblemText: String {
        switch syncCoordinator.rosterProblem {
        case .unavailable?:
            String(localized: "The directory is unavailable. Check the network and try again.")
        case .unauthorized?:
            String(localized: "The session expired. Sign in again.")
        case .timedOut?:
            String(localized: "The directory did not answer in time.")
        case .malformedResponse?:
            String(localized: "The directory answer could not be read.")
        case nil:
            String(localized: "The directory could not be read.")
        }
    }

    private var syncSummaryText: String {
        switch syncCoordinator.page {
        case .ready:
            String(localized: "Every required computer has a saved first screen.")
        case .blocked:
            String(localized: "A saved checkpoint or directory read needs attention.")
        case .idle, .restoring:
            String(localized: "No synchronization has run in this replay yet.")
        case .readingRoster, .syncing:
            String(localized: "Synchronization status is available below.")
        }
    }

    private var onboardingObservationKey: String {
        [
            step.rawValue.description,
            model.account.user?.id ?? "-",
            model.serverSelection.mode.rawValue,
            model.selfHostedOrigin ?? "-",
        ].joined(separator: "|")
    }

    private var localSetupTaskKey: String {
        "\(step.rawValue)|\(model.localAgent.state)"
    }

    // MARK: Actions

    private func prepareInitialState() {
        guard !restoredInitialStep else { return }
        restoredInitialStep = true
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-mizarFreshStart")
            || ProcessInfo.processInfo.arguments.contains("-mizarResetOnboarding") {
            storedLocation = .computer
            lastStepRaw = OnboardingStep.welcome.rawValue
        }
        #endif
        started = true
        location = storedLocation
        serverChoice = model.serverSelection.mode
        serverDomain = model.serverSelection.origin
        serverPin = model.serverSelection.pin
        if serverChoice == .selfHosted, let normalized = model.serverSelection.normalizedOrigin {
            verifiedOrigin = normalized
            serverCheck = .success
        }

        let requestedStep: OnboardingStep
        if let debug = Self.debugInitialStep {
            requestedStep = debug
        } else if !isUpdate,
                  let saved = OnboardingStep(rawValue: lastStepRaw) {
            requestedStep = saved
        } else {
            requestedStep = .welcome
        }
        step = OnboardingNavigation.coherentStep(
            requestedStep,
            location: location,
            serverMode: serverChoice,
        )
        withMizarAnimation(.mizarGentle) { appeared = true }
    }

    private func selectLocation(_ next: OnboardingAgentLocation) {
        guard !isUpdate else { return }
        location = next
        storedLocation = next
        checkTask?.cancel()
        serverCheck = .idle
        verifiedOrigin = nil
        if next == .computer {
            model.serverSelection = serverChoice == .official
                ? .official
                : serverSelectionDraft
        }
    }

    private func chooseServer(_ mode: ServerMode) {
        guard !isUpdate else { return }
        guard mode != serverChoice else { return }
        serverChoice = mode
        checkTask?.cancel()
        verifiedOrigin = nil
        serverCheck = .idle
        model.serverSelection = mode == .official
            ? .official
            : serverSelectionDraft
    }

    private func invalidateServerCheck() {
        guard serverChoice == .selfHosted else { return }
        checkTask?.cancel()
        verifiedOrigin = nil
        serverCheck = .idle
        model.serverSelection = serverSelectionDraft
    }

    private func verifyServer() {
        checkTask?.cancel()
        serverCheck = .checking
        let origin = serverDomain
        let pin = serverPin
        checkTask = Task {
            let result = await ServerProbe.check(origin: origin, pin: pin)
            guard !Task.isCancelled else { return }
            switch result {
            case .success:
                guard let normalized = ServerSelection(mode: .selfHosted, origin: origin).normalizedOrigin else {
                    serverCheck = .failure(String(localized: "Enter the server's address, for example relay.example.com."))
                    return
                }
                verifiedOrigin = normalized
                serverCheck = .success
                model.serverSelection = ServerSelection(mode: .selfHosted, origin: normalized, pin: pin)
            case .failure(let error):
                verifiedOrigin = nil
                PublicErrorPresenter.record(error, context: .server)
                serverCheck = .failure(Self.message(for: error))
            }
        }
    }

    private func loadDirectory() async {
        directory = .loading
        switch await model.selfHostedDesktops() {
        case .success(let desktops):
            directory = .loaded(desktops)
        case .failure(let error):
            directory = .failed(Self.message(for: error))
        }
    }

    private func pair(_ desktop: SelfHostedDesktop) {
        pairingInFlight = true
        pairFailure = nil
        Task {
            let result = await model.pairSelfHosted(desktop: desktop, code: pairingCode)
            pairingInFlight = false
            switch result {
            case .success(let paired):
                pairedName = paired.hostName
                pairingCode = ""
            case .failure(let error):
                switch error {
                case .notConfigured:
                    pairFailure = String(localized: "No self-hosted server is configured.")
                case .invalidCode:
                    pairFailure = String(localized: "That code is not six or more letters and digits.")
                case .pairingFailed(let message):
                    pairFailure = PublicErrorPresenter.message(
                        from: message,
                        fallback: String(localized: "The pairing could not be completed. Check the code and try again."),
                        context: .connection,
                    )
                }
            }
        }
    }

    private func runSync() async {
        syncSetupProblem = nil
        guard location == .computer else { return }
        guard let environment = model.onboardingBootstrapEnvironment() else {
            syncSetupProblem = serverChoice == .official
                ? String(localized: "Sign in with a valid official account before syncing computers.")
                : String(localized: "Verify the self-hosted server before syncing computers.")
            return
        }
        bootstrapEnvironment = environment
        syncCoordinator.start(environment.coordinatorInput)
        await syncCoordinator.waitForCurrentRun()
    }

    private func prepareSyncPage() async {
        if isUpdate {
            await restoreSyncState()
        } else {
            await runSync()
        }
    }

    /// Direct entry to Sync or Summary after a relaunch restores the durable
    /// checkpoint without touching the network. Fresh onboarding then owns the
    /// explicit read; replay waits for the operator's "Sync now" action.
    private func restoreSyncState() async {
        syncSetupProblem = nil
        guard location == .computer else { return }
        guard let environment = model.onboardingBootstrapEnvironment() else {
            syncSetupProblem = serverChoice == .official
                ? String(localized: "Sign in with a valid official account before reading saved synchronization.")
                : String(localized: "Verify the self-hosted server before reading saved synchronization.")
            return
        }
        bootstrapEnvironment = environment
        await syncCoordinator.restore(for: environment.server)
    }

    private func requestSync() {
        Task {
            await runSync()
        }
    }

    private func startLocalAgent() async {
        model.localAgent.refreshKeyPresence()
        if !model.isLocalAgentMode || model.phase != .ready {
            await model.enterLocalAgent()
        }
        model.localAgent.refreshKeyPresence()
    }

    private func advanceOrFinish() {
        guard canAdvance else { return }
        if step == .summary {
            Task { await finish() }
            return
        }
        if step == .network {
            Task { await requestNetworkPermissionsThenAdvance() }
            return
        }
        guard let next = OnboardingNavigation.nextStep(after: step, in: visibleSteps) else { return }
        direction = 1
        withMizarAnimation(pageAnimation) { step = next }
    }

    private func requestNetworkPermissionsThenAdvance() async {
        if isUpdate {
            if model.settings.values.notifications.suppressed.isEmpty {
                await Permissions.requestNotifications()
            }
            if model.settings.values.localNetworkFirst {
                localNetworkPermission = await Permissions.requestLocalNetwork()
            }
        } else {
            await model.requestFirstRunPermissions()
            if model.settings.values.localNetworkFirst {
                localNetworkPermission = await Permissions.requestLocalNetwork()
            }
        }
        notificationPermission = await NotificationPermission.current()
        guard let next = OnboardingNavigation.nextStep(after: .network, in: visibleSteps) else {
            return
        }
        direction = 1
        withMizarAnimation(pageAnimation) { step = next }
    }

    private func finish() async {
        finishProblem = nil
        if isUpdate {
            completeReplay()
            return
        }
        switch location {
        case .local:
            await startLocalAgent()
            guard localReady else {
                finishProblem = String(localized: "Configure a model and prepare a workspace before entering the on-device agent.")
                return
            }
        case .computer:
            guard syncCoordinator.canContinue,
                  let environment = bootstrapEnvironment,
                  let entry = await syncCoordinator.firstScreenForEntry(),
                  await environment.enter(entry)
            else {
                finishProblem = String(localized: "The first computer's saved first screen could not be reopened. Resolve the row error and retry.")
                return
            }
        }
        completeGuide()
    }

    private func completeReplay() {
        lastStepRaw = OnboardingStep.welcome.rawValue
        started = false
        done = true
        onExit()
    }

    private func completeGuide() {
        guideVersion = OnboardingKeys.requiredVersion
        storedLocation = location
        lastStepRaw = OnboardingStep.welcome.rawValue
        started = false
        withMizarAnimation(.mizarSmooth) { done = true }
        if isUpdate { onExit() }
    }

    private func exitReplay() {
        started = false
        done = true
        onExit()
    }

    private func goBack() {
        guard let previous = OnboardingNavigation.previousStep(before: step, in: visibleSteps) else {
            return
        }
        direction = -1
        withMizarAnimation(pageAnimation) { step = previous }
    }

    // MARK: Stage copy

    private func stageTitle(_ stage: OnboardingSyncCoordinator.Stage) -> String {
        switch stage {
        case .registered:
            String(localized: "Waiting to verify")
        case .verifying:
            String(localized: "Verifying")
        case .syncing:
            String(localized: "Syncing")
        case .saving:
            String(localized: "Saving")
        case .ready:
            String(localized: "Ready")
        case .offline:
            String(localized: "Offline")
        case .timedOut:
            String(localized: "Timed out")
        case .readFailed:
            String(localized: "Read failed")
        case .needsUpdate:
            String(localized: "Update required")
        case .agentUnsupported:
            String(localized: "Unsupported")
        case .cancelled:
            String(localized: "Stopped")
        case .revoked:
            String(localized: "Sign in again")
        case .quarantined:
            String(localized: "Identity not confirmed")
        }
    }

    private func stageDetail(_ stage: OnboardingSyncCoordinator.Stage) -> String? {
        switch stage {
        case .registered:
            String(localized: "Waiting for the computer to answer.")
        case .verifying:
            String(localized: "Reading the computer identity and capabilities.")
        case .syncing(let phase):
            syncPhaseText(phase)
        case .saving:
            String(localized: "Writing and verifying the first screen.")
        case .ready:
            String(localized: "The saved first screen can open without the network.")
        case .offline:
            String(localized: "Start AGI Mizar on the computer, then retry.")
        case .timedOut:
            String(localized: "The computer did not answer in time.")
        case .readFailed(let failure):
            readFailureText(failure)
        case .needsUpdate(_):
            String(localized: "Update AGI Mizar on this computer.")
        case .agentUnsupported(let kind):
            String(format: String(localized: "This agent does not support %@."), kind.rawValue)
        case .cancelled:
            String(localized: "The read was stopped.")
        case .revoked:
            String(localized: "This computer needs to sign in again.")
        case .quarantined:
            String(localized: "The computer identity does not match its directory entry.")
        }
    }

    private func syncPhaseText(_ phase: OnboardingSyncCoordinator.ReadPhase) -> String {
        switch phase {
        case .connecting:
            String(localized: "Opening a read-only connection.")
        case .readingCapabilities:
            String(localized: "Reading capabilities.")
        case .readingAgents:
            String(localized: "Reading agents.")
        case .readingWorkspaces:
            String(localized: "Reading workspaces.")
        case .readingSessions:
            String(localized: "Reading the session list.")
        case .readingUsage:
            String(localized: "Reading usage.")
        case .readingCatalogs:
            String(localized: "Reading model and permission catalogs.")
        case .reading:
            String(localized: "Reading the first screen.")
        }
    }

    private func readFailureText(_ failure: OnboardingReadFailure) -> String {
        switch failure {
        case .hostCapabilityMissing(let capability):
            String(format: String(localized: "The computer is missing %@."), capability)
        case .agentCapabilitiesMissing:
            String(localized: "The computer did not declare the required agent capabilities.")
        case .agentCapabilityUnknown(let kind):
            String(format: String(localized: "The computer did not declare %@ capability."), kind.rawValue)
        case .sessionReadFailed:
            String(localized: "The session list could not be read.")
        case .workspaceReadFailed:
            String(localized: "The workspace list could not be read.")
        case .usageReadFailed:
            String(localized: "Usage could not be read.")
        case .modelCatalogReadFailed:
            String(localized: "The model catalog could not be read.")
        case .permissionsCatalogReadFailed:
            String(localized: "The permission catalog could not be read.")
        case .malformedSnapshot:
            String(localized: "The first screen answer was incomplete.")
        case .persistenceFailed:
            String(localized: "The first screen could not be saved and read back.")
        case .connectionFailed:
            String(localized: "The read-only connection could not be opened.")
        }
    }

    // MARK: Messages

    private static func message(for error: ServerProbeError) -> String {
        switch error {
        case .invalidOrigin:
            String(localized: "Enter the server's address, for example relay.example.com.")
        case .network:
            String(localized: "Could not reach the server. Check the address, certificate and port.")
        case .notRelay:
            String(localized: "That address answered, but it is not a DSH-Mizar relay.")
        case .protocolTooOld:
            String(localized: "That relay is too old for this app. Update it and try again.")
        case .pinRequired:
            String(localized: "This server needs its PIN.")
        case .pinInvalid:
            String(localized: "That PIN is not right.")
        case .rateLimited:
            String(localized: "Too many wrong PINs. Wait a few minutes and try again.")
        case .http(let code):
            String(format: String(localized: "The server answered HTTP %lld."), code)
        }
    }

    static func message(for error: SelfHostedDirectoryError) -> String {
        switch error {
        case .invalidOrigin:
            String(localized: "No self-hosted server is configured.")
        case .network:
            String(localized: "Could not reach the server. Check the address, certificate and port.")
        case .pinRequired:
            String(localized: "This server needs its PIN.")
        case .pinInvalid:
            String(localized: "That PIN is not right.")
        case .rateLimited:
            String(localized: "Too many wrong PINs. Wait a few minutes and try again.")
        case .http(let code):
            String(format: String(localized: "The server answered HTTP %lld."), code)
        case .invalidResponse:
            String(localized: "That address answered, but it is not a DSH-Mizar relay.")
        }
    }

    // MARK: Building blocks

    private var pageAnimation: Animation {
        reduceMotion ? .mizarFade : .mizarSmooth
    }

    private var pageTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .asymmetric(
            insertion: .move(edge: direction > 0 ? .trailing : .leading).combined(with: .opacity),
            removal: .move(edge: direction > 0 ? .leading : .trailing).combined(with: .opacity),
        )
    }

    private func pageHeader(
        icon: String?,
        title: LocalizedStringKey,
        subtitle: LocalizedStringKey,
    ) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            if let icon {
                Image(systemName: icon)
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
            }
            Text(title)
                .font(.system(size: 32, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            Text(subtitle)
                .font(.body)
                .foregroundStyle(.white.opacity(0.62))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func featureRow(
        icon: String,
        title: LocalizedStringKey,
        detail: LocalizedStringKey,
    ) -> some View {
        HStack(alignment: .top, spacing: Theme.Space.lg) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 24, height: 24)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func choiceCard(
        selected: Bool,
        icon: String,
        title: LocalizedStringKey,
        detail: LocalizedStringKey,
        identifier: String,
        action: @escaping () -> Void,
    ) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: Theme.Space.lg) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(selected ? Theme.onAccent : Color.accentColor)
                    .frame(width: 40, height: 40)
                    .background(
                        selected ? Color.accentColor : Color.accentColor.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 11),
                    )
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : .white.opacity(0.28))
            }
            .padding(Theme.Space.xl)
            .background(.white.opacity(selected ? 0.10 : 0.06), in: RoundedRectangle(cornerRadius: Theme.Radius.card))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.card)
                    .strokeBorder(selected ? Color.accentColor.opacity(0.72) : .white.opacity(0.10)),
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }

    private func labelledField<Content: View>(
        title: LocalizedStringKey,
        hint: LocalizedStringKey,
        @ViewBuilder content: () -> Content,
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white.opacity(0.62))
            content()
                .font(.body)
                .padding(.horizontal, Theme.Space.md)
                .padding(.vertical, Theme.Space.sm)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: Theme.Radius.sm))
            Text(hint)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.45))
        }
    }

    private func desktopStep(
        _ number: Int,
        title: LocalizedStringKey,
        detail: LocalizedStringKey,
    ) -> some View {
        HStack(alignment: .top, spacing: Theme.Space.lg) {
            Text(verbatim: "\(number)")
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(Theme.onAccent)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.accentColor))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
    }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(Theme.Space.xl)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: Theme.Radius.card))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.card)
                    .strokeBorder(.white.opacity(0.10), lineWidth: 1),
            )
    }

    private func progressCard(_ text: LocalizedStringKey) -> some View {
        card {
            HStack(spacing: Theme.Space.lg) {
                ProgressView().tint(Color.accentColor)
                Text(text)
                    .font(.subheadline.weight(.semibold))
            }
        }
    }

    private func errorCard(_ message: String, retry: @escaping () -> Void) -> some View {
        card {
            VStack(alignment: .leading, spacing: Theme.Space.md) {
                Label {
                    Text(verbatim: message)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.failed)
                }
                .font(.footnote)
                Button("Try again", action: retry)
                    .font(.subheadline.weight(.semibold))
            }
        }
    }

    private func toggleCard(
        icon: String,
        title: LocalizedStringKey,
        detail: LocalizedStringKey,
        isOn: Binding<Bool>,
        identifier: String,
    ) -> some View {
        card {
            HStack(spacing: Theme.Space.lg) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.55))
                }
                Spacer()
                Toggle("", isOn: isOn)
                    .labelsHidden()
                    .tint(.gray)
                    .accessibilityIdentifier(identifier)
            }
        }
    }

    private func localStatusRow(
        icon: String,
        title: LocalizedStringKey,
        value: String,
        ready: Bool,
    ) -> some View {
        HStack(spacing: Theme.Space.md) {
            Image(systemName: icon)
                .frame(width: 28)
                .foregroundStyle(ready ? Color.accentColor : .white.opacity(0.52))
            Text(title)
                .font(.subheadline)
            Spacer()
            Text(verbatim: value)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(ready ? Color.accentColor : .white.opacity(0.62))
        }
    }

    private func summaryRow(icon: String, title: LocalizedStringKey, value: String) -> some View {
        HStack(spacing: Theme.Space.md) {
            Image(systemName: icon)
                .frame(width: 28)
                .foregroundStyle(Color.accentColor)
            Text(title)
                .font(.subheadline)
            Spacer()
            Text(verbatim: value)
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .padding(.horizontal, Theme.Space.lg)
        .padding(.vertical, Theme.Space.md)
    }

    private var divider: some View {
        Divider()
            .overlay(.white.opacity(0.08))
            .padding(.leading, 52)
    }

    private static var debugInitialStep: OnboardingStep? {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-mizarOnboardingStep"),
              arguments.indices.contains(index + 1),
              let raw = Int(arguments[index + 1])
        else { return nil }
        return OnboardingStep(rawValue: raw)
        #else
        return nil
        #endif
    }
}
