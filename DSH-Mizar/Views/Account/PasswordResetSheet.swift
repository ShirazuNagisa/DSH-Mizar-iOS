//
//  PasswordResetSheet.swift
//  DSH-Mizar
//
//  Getting back into an account without the old password.
//
//  Two steps in one sheet: the address and the new password, then the code the
//  server mails. The reset also signs this device in, so a forgotten password no
//  longer strands somebody at the login gate.
//

import MizarKit
import SwiftUI

struct PasswordResetSheet: View {
    private struct ResetChallenge: Identifiable {
        let id = UUID()
        let email: String
        let resendAfter: Int
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var email = ""
    @State private var password = ""
    @State private var challenge: ResetChallenge?
    @State private var error: String?
    @State private var working = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text("Reset your password")
                    .font(.title3.weight(.semibold))

                Text("We will email a 6-digit code to the address on your account.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                TextField("Email", text: $email)
                    .textContentType(.emailAddress)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .padding(.horizontal, 14)
                    .frame(height: 46)
                    .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
                    .accessibilityIdentifier("reset.email")

                SecureField("New password", text: $password)
                    .textContentType(.newPassword)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 14)
                    .frame(height: 46)
                    .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
                    .accessibilityIdentifier("reset.password")

                Button {
                    Task { await requestCode() }
                } label: {
                    ZStack {
                        Text("Send code").opacity(working ? 0 : 1)
                        if working { ProgressView().controlSize(.small) }
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .foregroundStyle(Theme.onAccent)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .disabled(working || email.isEmpty || password.count < 8)
                .accessibilityIdentifier("reset.send")

                if let error {
                    AccountInlineErrorView(
                        message: error,
                        diagnostic: model.account.lastDiagnostic,
                    )
                    .accessibilityIdentifier("reset.error")
                }

                Spacer(minLength: 0)
            }
            .padding(22)
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("reset.cancel")
                }
            }
        }
        .presentationDetents([.height(460)])
        .presentationDragIndicator(.visible)
        .onAppear { focused = true }
        .sheet(item: $challenge) { challenge in
            VerificationCodeSheet(
                purpose: .reset,
                email: challenge.email,
                initialResendAfter: challenge.resendAfter,
                submit: { code in
                    let changed = await model.account.completePasswordReset(
                        email: challenge.email,
                        code: code,
                        password: password,
                    )
                    guard changed else { return model.account.lastError }
                    password = ""
                    dismiss()
                    return nil
                },
                resend: {
                    await model.account.beginPasswordReset(email: challenge.email)
                },
            )
        }
    }

    private func requestCode() async {
        guard !working else { return }
        working = true
        error = nil
        defer { working = false }
        guard let challenge = await model.account.beginPasswordReset(email: email) else {
            error = model.account.lastError
            return
        }
        self.challenge = ResetChallenge(
            email: challenge.email,
            resendAfter: challenge.resendAfterSeconds,
        )
    }
}
