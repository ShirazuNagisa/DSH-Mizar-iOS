//
//  ServerSettingsView.swift
//  DSH-Mizar
//
//  Which relay this phone talks to, and where a self-hosted one lives.
//
//  Apple Settings-style single menu row: choosing the official server applies
//  immediately, and a self-hosted choice applies automatically as soon as its
//  address answers the probe. There is no separate Save button.
//
//  Verification is the guide's check, not a second rule: the same
//  ``ServerProbe`` and the same PIN header. A self-hosted choice cannot be
//  saved until its own address has answered.
//

import MizarKit
import SwiftUI

struct ServerSettingsView: View {
    @Environment(AppModel.self) private var model
    /// Closes the settings sheet this page was pushed in.
    var onDone: (() -> Void)?

    @State private var mode: ServerMode = .official
    @State private var origin = ""
    @State private var pin = ""
    @State private var check: ServerCheck = .idle
    /// The origin and PIN the last successful check was made with. Together
    /// they are what "verified" means on this page; an edit that changes
    /// either stops it matching, with no change handler to keep in step.
    @State private var verifiedOrigin: String?
    @State private var verifiedPin = ""
    @State private var checkTask: Task<Void, Never>?
    /// What the last save said, until the page is left.
    @State private var notice: String?

    private enum ServerCheck: Equatable {
        case idle
        case checking
        case success
        case failure(String)
    }

    var body: some View {
        SettingsPage(title: "Server", onDone: onDone) {
            List {
                SettingsFeatureHeader(topic: .server)
                serverSection
                if mode == .selfHosted {
                    addressSection
                }
            }
            .appleSettingsListStyle(enabled: true)
        }
        .onAppear(perform: loadCurrentSelection)
        .onChange(of: mode) { _, newMode in
            handleModeChange(newMode)
        }
    }

    // MARK: - Sections

    /// The one Apple Settings menu row: which server this phone talks to.
    private var serverSection: some View {
        Section {
            Picker("Select server", selection: $mode) {
                Text("Official server").tag(ServerMode.official)
                Text("Self-hosted server").tag(ServerMode.selfHosted)
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("settings.server.mode")

            if let notice {
                Text(verbatim: PublicErrorPresenter.message(
                    from: notice,
                    fallback: String(localized: "The server setting changed, but its details could not be read. Reopen this page."),
                    context: .server,
                ))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("settings.server.notice")
            }
        } header: {
            SettingsSectionHeader("Server")
        } footer: {
            if requiresRepair {
                Text("Pair your computer again after switching servers.")
            } else {
                Text("Plans and push are official-server only.")
            }
        }
    }

    /// The self-hosted address, its PIN, and the check that it answers.
    private var addressSection: some View {
        Section {
            TextField("relay.example.com", text: $origin)
                .textContentType(.URL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("settings.server.origin")

            SecureField("PIN (optional)", text: $pin)
                .textContentType(.password)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("settings.server.pin")

            Button {
                verify()
            } label: {
                HStack(spacing: 8) {
                    if check == .checking { ProgressView().controlSize(.small) }
                    Text(check == .checking ? "Verifying…" : "Verify & Connect")
                }
            }
            .disabled(origin.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || check == .checking)
            .accessibilityIdentifier("settings.server.verify")

            checkStatus
        } header: {
            SettingsSectionHeader("Self-hosted server")
        } footer: {
            SettingsFootnote(
                apple: "A host:port; https:// is added automatically.",
            )
        }
    }

    /// What the last check said.
    @ViewBuilder
    private var checkStatus: some View {
        HStack(alignment: .top, spacing: 8) {
            switch effectiveCheck {
            case .idle:
                Text("Not verified yet.")
                    .foregroundStyle(.secondary)
            case .checking:
                Text("Checking the server…")
                    .foregroundStyle(.secondary)
            case .success:
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Theme.accentText)
                Text("Connected to your relay.")
            case .failure(let message):
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(verbatim: PublicErrorPresenter.message(
                    from: message,
                    fallback: String(localized: "The server could not be verified. Check the address and try again."),
                    context: .server,
                ))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.footnote)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings.server.status")
    }

    // MARK: - State

    /// The check as it applies to the fields as they stand.
    ///
    /// A success from an earlier origin or PIN is not a statement about these;
    /// it is dropped here rather than through a change handler, so no edit can
    /// leave a stale "Connected" behind.
    private var effectiveCheck: ServerCheck {
        if verificationMatches { return .success }
        switch check {
        case .checking: return .checking
        case .failure: return check
        case .idle, .success: return .idle
        }
    }

    private var normalizedDraftOrigin: String? {
        ServerSelection(mode: .selfHosted, origin: origin).normalizedOrigin
    }

    private var verificationMatches: Bool {
        guard mode == .selfHosted,
              let normalized = normalizedDraftOrigin,
              let verifiedOrigin
        else { return false }
        return verifiedOrigin == normalized && verifiedPin == pin
    }

    /// Whether applying the current choice would move the phone to a server
    /// that cannot answer for the pairings it already has.
    private var requiresRepair: Bool {
        if mode != model.serverSelection.mode { return true }
        guard mode == .selfHosted else { return false }
        return normalizedDraftOrigin != model.serverSelection.normalizedOrigin
    }

    // MARK: - Actions

    private func loadCurrentSelection() {
        mode = model.serverSelection.mode
        origin = model.serverSelection.origin
        self.pin = model.serverSelection.pin
        notice = nil
        if model.serverSelection.isSelfHosted {
            verifiedOrigin = model.serverSelection.normalizedOrigin
            verifiedPin = model.serverSelection.pin
        }
    }

    /// Auto-apply the server menu choice. A self-hosted selection waits for the
    /// probe; the official server needs no address and applies at once.
    private func handleModeChange(_ newMode: ServerMode) {
        guard newMode != model.serverSelection.mode else { return }
        switch newMode {
        case .official:
            applyOfficial()
        case .selfHosted:
            checkTask?.cancel()
            check = .idle
            verifiedOrigin = nil
            verifiedPin = ""
            notice = nil
        }
    }

    private func applyOfficial() {
        guard model.updateServerSelection(.official) else { return }
        notice = model.serverChangeNotice ?? String(localized: "Saved.")
        model.clearServerChangeNotice()
    }

    private func verify() {
        checkTask?.cancel()
        check = .checking
        let origin = origin
        let pin = pin
        checkTask = Task {
            let result = await ServerProbe.check(origin: origin, pin: pin)
            guard !Task.isCancelled else { return }
            switch result {
            case .success:
                guard let normalized = ServerSelection(mode: .selfHosted, origin: origin).normalizedOrigin else {
                    check = .failure(String(localized: "Enter the server's address, for example relay.example.com."))
                    return
                }
                verifiedOrigin = normalized
                verifiedPin = pin
                applySelfHosted(normalizedOrigin: normalized, pin: pin)
            case .failure(let error):
                verifiedOrigin = nil
                verifiedPin = ""
                PublicErrorPresenter.record(error, context: .server)
                check = .failure(Self.message(for: error))
            }
        }
    }

    /// Auto-save a verified self-hosted server and apply it immediately.
    private func applySelfHosted(normalizedOrigin: String, pin: String) {
        let selection = ServerSelection(mode: .selfHosted, origin: normalizedOrigin, pin: pin)
        guard model.updateServerSelection(selection) else {
            verifiedOrigin = nil
            verifiedPin = ""
            check = .failure(String(localized: "Enter the server's address, for example relay.example.com."))
            return
        }
        check = .success
        notice = model.serverChangeNotice ?? String(localized: "Saved.")
        model.clearServerChangeNotice()
        // Show what was actually stored: normalisation may have changed the
        // text.
        mode = model.serverSelection.mode
        origin = model.serverSelection.origin
        self.pin = model.serverSelection.pin
        if model.serverSelection.isSelfHosted {
            verifiedOrigin = model.serverSelection.normalizedOrigin
            verifiedPin = model.serverSelection.pin
        }
    }

    /// The operator-readable sentence for a failed check.
    /// - Parameter error: the probe's answer.
    /// - Returns: a sentence that names what to fix.
    private static func message(for error: ServerProbeError) -> String {
        switch error {
        case .invalidOrigin:
            String(localized: "Enter the server's address, for example relay.example.com.")
        case .network:
            String(localized: "Could not reach the server. Check the address, the certificate and the port.")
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
}

#Preview {
    NavigationStack {
        ServerSettingsView().environment(AppModel())
    }
}
