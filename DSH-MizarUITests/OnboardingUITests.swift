import XCTest

final class OnboardingUITests: AppFlowTestBase {
    private static let launchArguments = [
        "-mizarSkipSplash",
        "-mizarSkipPermissionPrompts",
        "-mizarAccountFreshStart",
        "-mizarAccountURL", "http://127.0.0.1:1",
    ]

    func testFreshLaunchChoosesAgentLocationBeforeServer() {
        let app = XCUIApplication()
        app.launchArguments = ["-mizarFreshStart", "-mizarResetOnboarding"]
            + Self.launchArguments
        app.launch()

        let next = app.buttons["onboarding.next"]
        XCTAssertTrue(next.waitForExistence(timeout: 25))
        XCTAssertTrue(next.isEnabled)
        next.tap()

        XCTAssertTrue(app.buttons["onboarding.location.computer"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["onboarding.location.local"].exists)
        XCTAssertTrue(next.isEnabled, "choosing computer or local is always a valid location step")

        next.tap()
        XCTAssertTrue(app.buttons["onboarding.server.official"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["onboarding.server.self"].exists)
        XCTAssertTrue(next.isEnabled, "the official server needs no probe")
        app.terminate()
    }

    func testLocalLocationDoesNotEnterAccountOrDesktopPages() {
        let app = XCUIApplication()
        app.launchArguments = ["-mizarFreshStart", "-mizarResetOnboarding"]
            + Self.launchArguments
            + ["-mizarOnboardingStep", "1"]
        app.launch()

        let local = app.buttons["onboarding.location.local"]
        XCTAssertTrue(local.waitForExistence(timeout: 25))
        local.tap()

        let next = app.buttons["onboarding.next"]
        XCTAssertTrue(next.waitForExistence(timeout: 6))
        next.tap()

        XCTAssertTrue(
            app.descendants(matching: .any)["onboarding.local.status"].waitForExistence(timeout: 6),
            "the local route did not open model/workspace preparation",
        )
        XCTAssertFalse(app.buttons["onboarding.account.signIn"].exists)
        XCTAssertFalse(app.buttons["onboarding.server.official"].exists)
        XCTAssertFalse(app.buttons["onboarding.desktop.open"].exists)
        app.terminate()
    }

    func testSelfHostedServerCannotContinueUntilTheExactOriginVerifies() {
        let app = XCUIApplication()
        app.launchArguments = ["-mizarFreshStart", "-mizarResetOnboarding"]
            + Self.launchArguments
            + ["-mizarOnboardingStep", "2"]
        app.launch()

        let official = app.buttons["onboarding.server.official"]
        XCTAssertTrue(official.waitForExistence(timeout: 25))
        app.buttons["onboarding.server.self"].tap()

        let domain = app.textFields["onboarding.server.domain"]
        XCTAssertTrue(domain.waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["onboarding.next"].isEnabled)

        domain.tap()
        domain.typeText("http://relay.example.com")
        app.buttons["onboarding.server.verify"].tap()

        let status = app.descendants(matching: .any)["onboarding.server.status"]
        XCTAssertTrue(status.waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["onboarding.next"].isEnabled)
        app.terminate()
    }

    func testDirectEntryToSummaryRestoresWithoutInventingReadyState() {
        let app = XCUIApplication()
        app.launchArguments = ["-mizarFreshStart", "-mizarResetOnboarding"]
            + Self.launchArguments
            + ["-mizarOnboardingStep", "8"]
        app.launch()

        let done = app.buttons["onboarding.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 25))
        XCTAssertFalse(done.isEnabled, "summary invented readiness without a saved checkpoint")
        app.terminate()
    }

    func testReplayOverlayCanCloseWithoutReturningToSetup() {
        let app = XCUIApplication()
        app.launchArguments = ["-mizarFreshStart"] + Self.launchArguments + [
            "-mizarSkipOnboarding",
            "-mizarSkipLoginGate",
            "-mizarReplayOnboarding",
        ]
        app.launch()

        let close = app.buttons["onboarding.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 25), "replay did not present over the mounted app")
        close.tap()
        XCTAssertFalse(
            app.buttons["onboarding.next"].waitForExistence(timeout: 2),
            "closing replay returned to the first-run route",
        )
        app.terminate()
    }

    /// Fresh official setup, two directory rows, one old desktop updated while
    /// the error is on screen, one-row retry, summary, then first frozen name.
    func testFreshOfficialMultiComputerRetryThenOpensFirstFrozenName() throws {
        // Durable onboarding checkpoints are scoped by account id and outlive
        // `-mizarFreshStart`. A per-execution id gives this case an empty
        // checkpoint even when the previous run left Zulu ready; the fixture
        // keeps `shirazu` / `mizar-test-password` as the login contract.
        let fixtureAccountId = UUID().uuidString.lowercased()
        Self.resetMockHost(
            pending: false,
            running: false,
            onboarding: .fresh,
        )
        XCTAssertTrue(
            Self.configureMockOnboardingFixture(.fresh, accountId: fixtureAccountId),
            "the primary mock did not enter the fresh onboarding fixture for \(fixtureAccountId)",
        )
        XCTAssertEqual(
            Self.mockOnboardingStatus()?["accountId"] as? String,
            fixtureAccountId,
            "the fixture account kept another case's durable scope",
        )

        let app = XCUIApplication()
        app.launchArguments = [
            "-mizarFreshStart",
            "-mizarResetOnboarding",
            "-mizarSkipSplash",
            "-mizarSkipPermissionPrompts",
            "-mizarAccountFreshStart",
            "-mizarAccountURL", "http://127.0.0.1:19395",
        ]
        app.launch()

        let next = app.buttons["onboarding.next"]
        XCTAssertTrue(next.waitForExistence(timeout: 25))
        XCTAssertTrue(next.isEnabled)
        next.tap()

        let computer = app.buttons["onboarding.location.computer"]
        XCTAssertTrue(computer.waitForExistence(timeout: 8))
        computer.tap()
        XCTAssertTrue(next.isEnabled)
        next.tap()

        let official = app.buttons["onboarding.server.official"]
        XCTAssertTrue(official.waitForExistence(timeout: 8))
        official.tap()
        XCTAssertTrue(next.isEnabled)
        next.tap()

        XCTAssertTrue(
            app.buttons["onboarding.desktop.open"].waitForExistence(timeout: 8),
        )
        XCTAssertTrue(next.isEnabled)
        next.tap()

        let signIn = app.buttons["onboarding.account.signIn"]
        XCTAssertTrue(signIn.waitForExistence(timeout: 8))
        signIn.tap()

        let identifierField = app.textFields["account.identifier"]
        let identifierCandidate = identifierField.waitForExistence(timeout: 8)
            ? identifierField
            : nil
        if identifierCandidate == nil {
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "official-account-sheet-missing-identifier"
            screenshot.lifetime = .keepAlways
            add(screenshot)
        }
        let identifier = try XCTUnwrap(
            identifierCandidate,
            "the official account sheet did not expose account.identifier after a fresh account reset",
        )
        identifier.tap()
        identifier.typeText("shirazu")
        let password = app.secureTextFields["account.password"]
        XCTAssertTrue(password.waitForExistence(timeout: 4))
        password.tap()
        password.typeText("mizar-test-password")
        app.buttons["account.submit"].tap()

        XCTAssertTrue(
            app.descendants(matching: .any)["onboarding.account.signedIn"]
                .waitForExistence(timeout: 12),
            "official sign-in did not return to the account step",
        )

        XCTAssertTrue(next.isEnabled)
        next.tap()

        let alpha = app.descendants(matching: .any)["onboarding.sync.device.desktop-alpha"]
        let zulu = app.descendants(matching: .any)["onboarding.sync.device.desktop-zulu"]
        XCTAssertTrue(alpha.waitForExistence(timeout: 20))
        XCTAssertTrue(zulu.waitForExistence(timeout: 20))

        var zuluIsUpdate = false
        for _ in 0..<100 {
            let label = zulu.label.lowercased()
            if label.contains("update required") || zulu.label.contains("需要更新") {
                zuluIsUpdate = true
                break
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTAssertTrue(
            zuluIsUpdate,
            "the legacy desktop did not reach the localized update-required state: \(zulu.label)",
        )

        let retry = app.buttons["onboarding.sync.retry.desktop-zulu"]
        XCTAssertTrue(
            retry.waitForExistence(timeout: 5),
            "the legacy desktop did not expose its Retry action",
        )

        XCTAssertTrue(
            Self.configureMockOnboardingDesktop(
                "desktop-zulu",
                fixture: .fresh,
            ),
            "the mock did not upgrade only the legacy desktop",
        )
        retry.tap()

        var becameEnabled = false
        for _ in 0..<125 {
            if next.isEnabled {
                becameEnabled = true
                break
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTAssertTrue(
            becameEnabled,
            "the guide did not become continuable after the single-row retry",
        )
        XCTAssertFalse(
            app.buttons["onboarding.sync.retry.desktop-zulu"].exists,
            "the row remained retryable after its successful single-row retry",
        )

        next.tap()
        let network = app.descendants(matching: .any)["onboarding.network.lan"].firstMatch
        XCTAssertTrue(
            network.waitForExistence(timeout: 20),
            "the guide did not reach network and notifications",
        )
        next.tap()

        let done = app.buttons["onboarding.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 20))
        XCTAssertTrue(done.isEnabled, "the summary is blocked after both rows became ready")
        done.tap()

        let homeComputer = app.descendants(matching: .any)["home.computer"]
        XCTAssertTrue(homeComputer.waitForExistence(timeout: 20))
        XCTAssertTrue(
            homeComputer.label.contains("Alpha Ready"),
            "the first frozen display-name order did not open Alpha Ready: \(homeComputer.label)",
        )

        // The wire, not the screen, is where "one writable adoption" and "no
        // fallback write" are facts. Wait until the adoption mint has landed,
        // then hold the whole fixture log still while asserting it.
        let status = try XCTUnwrap(
            onboardingStatusAfterAdoption(),
            "the mock did not report the official onboarding log",
        )
        XCTAssertEqual(
            status["accountId"] as? String,
            fixtureAccountId,
            "the official session was not scoped to this case's fixture account",
        )
        let desktops = try XCTUnwrap(status["desktops"] as? [[String: Any]])
        XCTAssertEqual(
            Set(desktops.compactMap { $0["deviceId"] as? String }),
            Set(["desktop-alpha", "desktop-zulu"]),
            "the official directory did not expose two distinct devices",
        )
        let connects = try XCTUnwrap(status["connectRequests"] as? [[String: Any]])
        let addressed = Set(connects.compactMap { $0["deviceId"] as? String })
        XCTAssertEqual(
            addressed,
            Set(["desktop-alpha", "desktop-zulu"]),
            "the official path did not read both devices under the same account scope",
        )

        let alphaMints = connects.filter {
            $0["deviceId"] as? String == "desktop-alpha"
                && $0["outcome"] as? String == "read-only-minted"
        }
        XCTAssertTrue(
            alphaMints.contains { $0["requestMode"] as? String == "bootstrap-read" },
            "the first computer was not read through a scoped bootstrap token",
        )
        XCTAssertTrue(
            connects.contains {
                $0["deviceId"] as? String == "desktop-zulu"
                    && $0["outcome"] as? String == "DESKTOP_NEEDS_UPDATE"
            },
            "the legacy computer was never reported as update-required",
        )
        XCTAssertTrue(
            connects.contains {
                $0["deviceId"] as? String == "desktop-zulu"
                    && $0["outcome"] as? String == "read-only-minted"
            },
            "the retried legacy computer was not read through a scoped token",
        )

        let scopedReads = try XCTUnwrap(status["scopedReads"] as? [[String: Any]])
        XCTAssertEqual(
            Set(scopedReads.compactMap { $0["deviceId"] as? String }),
            Set(["desktop-alpha", "desktop-zulu"]),
            "the scoped reads did not use a separate scope for each device",
        )
        XCTAssertTrue(
            scopedReads.allSatisfy {
                ($0["tokenMode"] as? String)?.hasPrefix("bootstrap-read") == true
            },
            "a scoped read used a writable token: \(scopedReads)",
        )

        let normalMints = connects.filter { $0["outcome"] as? String == "normal-minted" }
        XCTAssertEqual(
            normalMints.count,
            1,
            "first-computer adoption minted writable credentials \(normalMints.count) times: \(normalMints)",
        )
        XCTAssertEqual(
            normalMints.first?["deviceId"] as? String,
            "desktop-alpha",
            "a device other than the first frozen computer was adopted",
        )
        XCTAssertEqual(
            normalMints.first?["tokenMode"] as? String,
            "normal",
            "the adoption mint did not use a normal writable token",
        )
        XCTAssertFalse(
            connects.contains { $0["requestMode"] as? String == "legacy-connect-with-mode" },
            "the scoped path fell back to the legacy writable connect route",
        )
        XCTAssertFalse(
            connects.contains {
                $0["deviceId"] as? String == "desktop-zulu"
                    && $0["outcome"] as? String == "normal-minted"
            },
            "the legacy computer received writable credentials after its retry",
        )
        app.terminate()
    }

    /// The mock's onboarding log once the first writable adoption has landed.
    ///
    /// The adoption is the one write this test allows, so waiting for it is
    /// bounded and explicit rather than a sleep before a single snapshot.
    private func onboardingStatusAfterAdoption() -> [String: Any]? {
        var latest = Self.mockOnboardingStatus()
        for _ in 0..<50 {
            let connects = latest?["connectRequests"] as? [[String: Any]] ?? []
            if connects.contains(where: { $0["outcome"] as? String == "normal-minted" }) {
                return latest
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            latest = Self.mockOnboardingStatus()
        }
        return latest
    }
}
