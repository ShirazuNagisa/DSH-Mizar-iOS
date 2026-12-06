//
//  OnboardingCanonicalHostMapTests.swift
//  DSH-MizarTests
//

import Foundation
import Testing
@testable import DSH_Mizar

@MainActor
@Suite("Onboarding canonical host map")
struct OnboardingCanonicalHostMapTests {
    @Test("account device id resolves to welcome host id without crossing account")
    func accountDirectoryIdentityDifference() {
        let account = "account-\(UUID().uuidString)"
        let otherAccount = "account-\(UUID().uuidString)"
        let defaultsKey = "mizar.onboarding.canonicalHost." + account
        let otherKey = "mizar.onboarding.canonicalHost." + otherAccount
        defer {
            UserDefaults.standard.removeObject(forKey: defaultsKey)
            UserDefaults.standard.removeObject(forKey: otherKey)
        }

        #expect(
            OnboardingCanonicalHostMap.remember(
                accountId: account,
                directoryDeviceId: "account-device-id",
                canonicalHostId: "welcome-host-id",
            ),
        )
        #expect(
            OnboardingCanonicalHostMap.canonicalHostId(
                accountId: account,
                directoryDeviceId: "account-device-id",
            ) == "welcome-host-id",
        )
        #expect(
            OnboardingCanonicalHostMap.canonicalHostId(
                accountId: otherAccount,
                directoryDeviceId: "account-device-id",
            ) == nil,
        )
    }

    @Test("a later different canonical id is refused and cannot replace the binding")
    func conflictingCanonicalIdentity() {
        let account = "account-\(UUID().uuidString)"
        let defaultsKey = "mizar.onboarding.canonicalHost." + account
        defer { UserDefaults.standard.removeObject(forKey: defaultsKey) }

        #expect(
            OnboardingCanonicalHostMap.remember(
                accountId: account,
                directoryDeviceId: "account-device-id",
                canonicalHostId: "first-welcome-host",
            ),
        )
        #expect(
            OnboardingCanonicalHostMap.remember(
                accountId: account,
                directoryDeviceId: "account-device-id",
                canonicalHostId: "second-welcome-host",
            ) == false,
        )
        #expect(
            OnboardingCanonicalHostMap.canonicalHostId(
                accountId: account,
                directoryDeviceId: "account-device-id",
            ) == "first-welcome-host",
        )
    }
}
