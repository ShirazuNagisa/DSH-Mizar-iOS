//
//  AppFlowLaunchTests.swift
//  DSH-MizarUITests
//
//  Methods moved verbatim from AppFlowTests.swift (launch / pairing / settings).
//

import XCTest

final class AppFlowLaunchTests: AppFlowTestBase {
    /// This class's own mock-host pair, from the MockPorts table.
    override class var mockPort: Int { MockPorts.port(for: String(describing: self)) }
    // MARK: - Sessions

    func testSessionListNamesTheHostAndOffersANewSession() {
        let app = launch(session: nil)
        openSidebar(app)
        expect(app.staticTexts["Mock Mac (fixture)"], "the host's name is not shown")
        expect(app.buttons["sessions.new"], "there is no way to start a session")
        expect(app.buttons["sessions.refresh"], "there is no way to refresh")
        // The row is titled by its directory, which is what tells two sessions
        // apart when neither has a title yet.
        expect(app.staticTexts["demo"], "the session row is missing")
    }

    /// A cold launch is the app's own page, not the folder list.
    ///
    /// The six readings come from `usage.overview` on the connected computer:
    /// the fixture answers 3 sessions, 20 messages, 3,000 tokens, 2 active
    /// days, the 14:00 hour and one model. If the connection only triggered a
    /// read when the home screen appeared, the fields would still be empty.
    func testColdLaunchOpensOnTheHomePageWithTheHostFigures() {
        let app = launch(session: nil, running: false)

        let readings = app.descendants(matching: .any)["home.readings"]
        expect(readings, "the home page's readings are missing")
        XCTAssertFalse(app.buttons["sessions.new"].isHittable, "the sidebar opened on a cold launch")

        let sessions = app.descendants(matching: .any)["home.reading.Sessions"]
        let messages = app.descendants(matching: .any)["home.reading.Messages"]
        expect(sessions, "the sessions reading is missing")
        expect(messages, "the messages reading is missing")
        XCTAssertTrue(sessions.label.contains("3"), "sessions reading was \(sessions.label)")
        XCTAssertTrue(messages.label.contains("20"), "messages reading was \(messages.label)")
    }

    /// A cold launch is the home page, even after the previous run was in a
    /// conversation. Backgrounding is different: the process keeps its window.
    func testAColdLaunchDoesNotReopenTheLastConversation() {
        let first = launch(session: "first", running: false)
        expect(first.textViews["composer.field"], "the conversation never opened")
        first.terminate()

        let reopened = launch(session: nil, running: false, freshStart: false)
        expect(reopened.descendants(matching: .any)["home.readings"],
               "a cold launch reopened the last conversation instead of the home page")
        XCTAssertFalse(reopened.buttons["sessions.new"].isHittable,
                       "a cold launch opened the sidebar")
        XCTAssertFalse(reopened.textViews["composer.field"].exists,
                       "a cold launch still shows the last conversation")
    }

    /// Suspending and returning keeps the conversation, including through the
    /// transient disconnect a return performs when the LAN does not answer.
    func testReturningFromTheBackgroundKeepsTheConversation() {
        let app = launch(session: "first", running: false)
        expect(app.textViews["composer.field"], "the conversation never opened")
        Self.setMockOffline(true)
        defer { Self.setMockOffline(false) }
        XCUIDevice.shared.press(.home)
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        app.activate()
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        expect(app.textViews["composer.field"], "returning from the background lost the conversation")
        XCTAssertFalse(
            app.staticTexts["Pick up where you left off"].exists,
            "returning from the background landed on the home page",
        )
        XCTAssertFalse(
            app.buttons["sessions.new"].isHittable,
            "returning from the background opened the sidebar",
        )
    }

    /// The home figures survive a failed refresh: the stored copy is shown,
    /// with when it was read, instead of six dashes.
    func testTheHomePageFallsBackToCachedFiguresWhenRefreshFails() {
        let first = launch(session: nil, running: false)
        let sessions = first.descendants(matching: .any)["home.reading.Sessions"]
        expect(sessions, "the home readings never arrived")
        XCTAssertNotEqual(sessions.label, "—", "the first read showed a placeholder, not figures")
        let firstComputer = first.descendants(matching: .any)["home.computer"]
        expect(firstComputer, "the home page has no current-computer header")
        first.terminate()

        Self.setMockOffline(true)
        defer { Self.setMockOffline(false) }
        let reopened = launch(session: nil, running: false, freshStart: false)
        let cached = reopened.descendants(matching: .any)["home.reading.Sessions"]
        expect(cached, "the cached home figures never appeared")
        XCTAssertNotEqual(cached.label, "—", "an offline refresh cleared the cached figures")
        let computer = reopened.descendants(matching: .any)["home.computer"]
        XCTAssertTrue(computer.exists, "the current-computer header disappeared with the failed refresh")
        XCTAssertTrue(
            computer.label.contains("Updated"),
            "the cached figures do not say when they were read: \(computer.label)",
        )
   }

    /// The product no longer offers QR/code pairing. Whatever the launch's
    /// account state, the scanner identifier must be absent.
    func testTheUnpairedScreenNoLongerOffersScanning() {
        let app = launch(pairing: false, session: nil)
        let scanGone = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: app.buttons["unpaired.scan"],
        )
        XCTAssertEqual(
            XCTWaiter().wait(for: [scanGone], timeout: 10),
            .completed,
            "the QR pairing entrance is still in the product",
        )
    }

    func testAnUnpairedLaunchOffersPairing() throws {
        throw XCTSkip("migrated to snapshot: unpairedLaunch (HostListView golden + Sidebar contract); placeholder until map v2")
        let app = launch(pairing: false, session: nil)
        // A launch without a pairing URI either finds one stored from an earlier
        // launch and connects, or has none and shows the pairing screen. Both are
        // correct; what must not happen is neither.
        // A never-paired phone now says what to do rather than showing an empty
        // list, and offers the scanner directly.
        let unpaired = app.buttons["unpaired.scan"]
        let sessions = app.buttons["sessions.new"]
        let appeared = unpaired.waitForExistence(timeout: Self.patience)
            || sessions.waitForExistence(timeout: Self.patience)
        XCTAssertTrue(appeared, "the app reached neither the pairing screen nor the session list")
    }

    /// The settings: a directory of shelves, each with its page behind it.
    ///
    /// Opened from the gear at the foot of the sidebar, and asked for as a
    /// settings screen rather than a placeholder. The screen is a directory now,
    /// so what is asserted is the directory itself: the account row stays on the
    /// front page, the eight shelves are there in the order the screen declares
    /// them, and each one opens a page that carries what it always carried.
    /// Every shelf is opened and closed, because "the row is there" and "the row
    /// goes somewhere" are different claims.
    func testTheSidebarOpensSettings() {
        let app = launch(session: nil)
        openSettings(app)

        // 账户与计划 stays on the front page: who is signed in is a fact about
        // the person, not a shelf.
        expect(
            app.descendants(matching: .any).matching(identifier: "settings.account").firstMatch,
            "the settings screen has no account row",
        )

        // 消息发送偏好: whether a message sent into a running turn is guidance, or
        // waits for the end of that turn above the field.
        openSettingsTopic("sending", in: app)
        XCTAssertTrue(
            revealInSettings(settingControl("settings.send.guidedSend", in: app), in: app),
            "there is no guided-send switch",
        )
        XCTAssertTrue(
            revealInSettings(settingControl("settings.send.enhanceDesktop", in: app), in: app),
            "there is no prompt-enhancement switch",
        )
        closeSettingsTopic(app)

        // 通知与实时活动: the four switches, the system permission they sit under,
        // and the Live Activity below them.
        openSettingsTopic("notifications", in: app)
        expect(settingControl("settings.notify.turn-finished", in: app), "there is no 任务完成 switch")
        expect(settingControl("settings.notify.turn-interrupted", in: app), "there is no 任务中断 switch")
        expect(settingControl("settings.notify.question", in: app), "there is no 模型询问 switch")
        expect(settingControl("settings.notify.approval", in: app), "there is no 权限授予 switch")
        expect(
            app.descendants(matching: .any).matching(identifier: "settings.notify.authorization").firstMatch,
            "the system notification permission is not shown",
        )
        XCTAssertTrue(
            revealInSettings(settingControl("settings.liveActivity", in: app), in: app),
            "there is no live activity switch",
        )
        closeSettingsTopic(app)

        // 日志 and 关于与更多.
        openSettingsTopic("logs", in: app)
        XCTAssertTrue(
            revealInSettings(app.buttons["settings.logs.export"], in: app),
            "there is no log export button",
        )
        closeSettingsTopic(app)

        openSettingsTopic("about", in: app)
        XCTAssertTrue(
            revealInSettings(app.descendants(matching: .any)["settings.about.version"], in: app),
            "the about section is missing",
        )
        closeSettingsTopic(app)

        // 本地文件与缓存 carries the two ways to get the space back, including
        // the one that reads the sessions from the computer again.
        openSettingsTopic("files", in: app)
        XCTAssertTrue(
            revealInSettings(app.descendants(matching: .any)["settings.files.size"].firstMatch, in: app),
            "the files shelf has no cache figure",
        )
        XCTAssertTrue(
            revealInSettings(app.buttons["settings.sessions.rebuild"], in: app),
            "the files shelf has no way to rebuild the local session data",
        )
        closeSettingsTopic(app)

        // And it can be left from the directory, so a sheet that opened over a
        // screen it cannot close would not pass.
        let done = app.buttons["settings.done"]
        expect(done, "the settings cannot be closed")
        done.tap()
        expect(app.buttons["sessions.new"], "closing the settings did not go back to the sessions")
    }

    /// 本地文件与缓存: the button that empties what this phone kept about the
    /// sessions and rebuilds it.
    ///
    /// It asks first -- it throws away the list the screen is made of -- and then
    /// reports what the computer answered and how much it rebuilt, which is the
    /// part that makes it a rebuild rather than a delete.
    func testTheFilesShelfRebuildsTheSessionData() {
        let app = launch(session: nil, pending: false, running: false)
        openQuietLaunchSidebar(app)
        let settings = app.buttons["sidebar.settings"]
        waitForInteractiveButton(settings, failureMessage: "the settings control never became safe to tap")
        settings.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        if app.buttons["sidebar.settings.open"].waitForExistence(timeout: 2) {
            app.buttons["sidebar.settings.open"].tap()
        }
        XCTAssertTrue(
            app.buttons["settings.done"].waitForExistence(timeout: Self.patience),
            "the settings window did not open",
        )
        openSettingsTopic("files", in: app)

        let rebuild = app.buttons["settings.sessions.rebuild"]
        XCTAssertTrue(revealInSettings(rebuild, in: app), "there is no way to rebuild the local session data")
        rebuild.tap()

        let confirm = app.buttons["Rebuild"]
        expect(confirm, "the rebuild did not ask before emptying the phone")
        confirm.tap()

        // The rebuild reports its own progress in place, and only settles on a
        // count once every page has been read again: this is the part that
        // stays on the page instead of a modal that has to be dismissed.
        let status = app.descendants(matching: .any).matching(identifier: "settings.sessions.done").firstMatch
        XCTAssertTrue(
            status.waitForExistence(timeout: 120),
            "the rebuild never said what it read",
        )
        XCTAssertFalse(
            status.label.contains("did not answer"),
            "the mock host never answered the rebuild: \(status.label)",
        )

        // And the shelf is still reachable afterwards: a rebuild that threw the
        // operator out of the screen would be a different bug.
        closeSettingsTopic(app)
        XCTAssertTrue(
            revealInSettings(settingsTopicRow("files", in: app), in: app),
            "the files shelf disappeared after the reload",
        )
    }

    /// Open the launch suite's sidebar without borrowing the shared retry path.
    ///
    /// Wait for the drawer to be interactive before reading its link status.
    private func openQuietLaunchSidebar(_ app: XCUIApplication) {
        openSettledSidebar(app)
        let link = app.descendants(matching: .any)["sidebar.link"]
        XCTAssertTrue(
            link.waitForExistence(timeout: Self.patience),
            "the sidebar link status never appeared",
        )
        let direct = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "Link OK, direct"),
            object: link,
        )
        XCTAssertEqual(
            XCTWaiter().wait(for: [direct], timeout: Self.patience),
            .completed,
            "the sidebar link did not settle on the direct route: \(link.label)",
        )
    }

    private func openSettledSidebar(_ app: XCUIApplication) {
        openSidebar(app)
        let marker = app.buttons["sessions.new"]
        let leftEdge = app.frame.minX
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            marker.exists && marker.isHittable && marker.frame.minX >= leftEdge
        }, object: nil)
        XCTAssertEqual(
            XCTWaiter().wait(for: [settled], timeout: Self.patience),
            .completed,
            "the sidebar did not settle before interaction",
        )
    }

    private func waitForInteractiveButton(_ button: XCUIElement, failureMessage: String) {
        let ready = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND enabled == true AND hittable == true"),
            object: button,
        )
        XCTAssertEqual(
            XCTWaiter().wait(for: [ready], timeout: Self.patience),
            .completed,
            "\(failureMessage) (exists \(button.exists), enabled \(button.isEnabled), hittable \(button.isHittable))",
        )
    }

    /// A switch is a setting, not a picture of one.
    ///
    /// The value asserted is the one the switch moved to rather than its default,
    /// because the app's defaults outlive a test run -- `xcodebuild test`
    /// reinstalls the app but does not wipe its container, so a suite that
    /// insisted on "on" would fail on the second run and pass on the third.
    /// What matters is that the change survives the process, which is the whole
    /// difference between a switch and a decoration.
    func testANotificationSwitchSurvivesARelaunch() {
        let app = launch(session: nil)
        openSettings(app)
        openSettingsTopic("notifications", in: app)
        // The identifier is built from the notification kind's wire name, which
        // is hyphenated -- `settings.notify.turn-finished`, not `turnFinished`.
        let identifier = "settings.notify.turn-finished"
        let control = settingControl(identifier, in: app)
        expect(control, "there is no 任务完成 switch")
        let before = settingState(identifier, in: app)
        XCTAssertNotNil(
            before,
            "the switch reports no state to read: \(control.debugDescription)",
        )
        flip(control, in: app)
        XCTAssertTrue(
            settingChanges(identifier, in: app, from: before),
            "the switch did not move when it was tapped: \(control.debugDescription)",
        )
        let after = settingState(identifier, in: app)

        // The same phone, the same app, a new process. Nothing here is in memory
        // only, or this is where it shows.
        app.terminate()
        let reopened = launch(session: nil, freshStart: false)
        openSettings(reopened)
        openSettingsTopic("notifications", in: reopened)
        expect(settingControl(identifier, in: reopened), "the settings screen did not come back")
        XCTAssertEqual(
            settingState(identifier, in: reopened),
            after,
            "the switch did not survive a relaunch",
        )
        // Put it back, so the next run of this suite starts where this one did.
        flip(settingControl(identifier, in: reopened), in: reopened)
    }

    /// The export button produces a zip and offers it.
    ///
    /// The two things that must not be flaky: the file is made, and something
    /// offers it. The file is asserted first and always; the share sheet is the
    /// system's `UIActivityViewController`, so it is recognised rather than
    /// driven -- picking a destination in it is a test of iOS, not of this app.
    /// The archive itself is checked outside the test, by unzipping it from the
    /// app's container.
    func testTheLogExportMakesAZipAndOffersIt() {
        let app = launch(session: nil)
        openSettings(app)
        openSettingsTopic("logs", in: app)
        let export = app.buttons["settings.logs.export"]
        XCTAssertTrue(revealInSettings(export, in: app), "there is no log export button")
        export.tap()
        // The row that names the file, which is also what tells the operator the
        // export happened after the share sheet has been dismissed.
        let produced = app.descendants(matching: .any).matching(identifier: "settings.logs.lastArchive").firstMatch
        // The file's name as text as well, because a `List` row is a container
        // whose accessibility shape is the system's to decide: if the identifier
        // lands somewhere that is not an element, the name is still on screen.
        let named = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", ".zip")).firstMatch
        XCTAssertTrue(
            produced.waitForExistence(timeout: Self.patience) || named.exists,
            "the export produced no file",
        )
        XCTAssertTrue(
            named.waitForExistence(timeout: 5) || produced.label.contains(".zip"),
            "the export did not name the zip it made",
        )
        // And it is offered: the share sheet comes up on its own, without a
        // second tap. It is asserted and then left alone -- the first version of
        // this test swiped it away, and the swipe never came back from
        // "wait for the app to idle", which killed the test after every
        // assertion in it had already passed. Choosing a destination in that
        // sheet is a test of iOS, not of this app; the archive's contents are
        // checked outside the suite, by unzipping it from the app's container.
        XCTAssertTrue(
            app.otherElements["ActivityListView"].waitForExistence(timeout: Self.patience),
            "the export was made but nothing offered to share it",
        )
    }

    /// 关于: where it comes from, what it is, and who made it.
    func testTheAboutSectionShowsTheVersionAndBothCredits() {
        let app = launch(session: nil)
        openSettings(app)
        openSettingsTopic("about", in: app)
        let source = app.buttons["settings.about.source"]
        XCTAssertTrue(revealInSettings(source, in: app), "there is no source code button")
        XCTAssertTrue(source.isEnabled, "the source code button cannot be tapped")

        let version = labelled("settings.about.version", in: app, contains: ".")
        XCTAssertTrue(version.waitForExistence(timeout: 5), "the version is not shown")
        // A version, not a specific version: the release is cut elsewhere, and a
        // test that fails on a bump is a test somebody deletes.
        XCTAssertNotNil(
            version.label.range(of: #"[0-9]+\.[0-9]+"#, options: .regularExpression),
            "the version row does not show a version: \(version.label)",
        )

        // 开发者鸣谢: one row per person, fetched from GitHub (the suite runs a
        // fixed list). The text element of each row, not its avatar.
        let shirazu = labelled("settings.credits.row.ShirazuNagisa", in: app, contains: "ShirazuNagisa")
        let arowey = labelled("settings.credits.row.Arowey", in: app, contains: "Arowey")
        XCTAssertTrue(revealInSettings(arowey, in: app), "the credits are missing")
        XCTAssertTrue(shirazu.exists, "the first credit is missing")
        XCTAssertTrue(shirazu.label.contains("ShirazuNagisa"), "the first credit is mislabelled: \(shirazu.label)")
        XCTAssertTrue(arowey.label.contains("Arowey"), "the second credit is mislabelled: \(arowey.label)")
        XCTAssertNotEqual(
            shirazu.frame.origin.y,
            arowey.frame.origin.y,
            "the two credits are on one line, not one per row",
        )
        // The link is asserted and not tapped. Tapping it opens Safari, and every
        // assertion after that would be about Safari.
    }

    /// Chinese-first: the settings screen follows the phone's language.
    func testTheSettingsScreenFollowsTheLanguage() throws {
        throw XCTSkip("migrated to snapshot: settings language (zh/en goldens + identifier contract); placeholder until map v2")
        // The section headers, which are interface copy, in Chinese.
        let chinese = launch(session: nil, language: "zh-Hans")
        openSettings(chinese)
        expect(settingControl("settings.notify.turn-finished", in: chinese), "there is no notifications section")
        expect(chinese.staticTexts["通知"], "通知 is not on the settings screen")
        // The account row moved this section past the first screenful; swipe
        // the settings list itself rather than relying on the generic reveal
        // helper, whose drag starts over a row full of switches.
        for _ in 0..<4 where !chinese.staticTexts["实时活动"].exists {
            chinese.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.68))
                .press(forDuration: 0.05, thenDragTo: chinese.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.40)))
            Thread.sleep(forTimeInterval: 0.5)
        }
        expect(chinese.staticTexts["实时活动"], "实时活动 is not on the settings screen")
        XCTAssertTrue(
            revealInSettings(chinese.staticTexts["开发者鸣谢"], in: chinese),
            "关于 is not on the settings screen",
        )
        expect(chinese.staticTexts["源代码"], "源代码 is not translated")
        // A name is not translated, in either language. The credits are the last
        // rows of a small window, so the row is scrolled to rather than assumed
        // to have been built.
        let firstCredit = labelled("settings.credits.shirazu", in: chinese, contains: "ShirazuNagisa")
        XCTAssertTrue(revealInSettings(firstCredit, in: chinese), "the first credit is missing in Chinese")
        chinese.terminate()

        // The same screen in English, so a catalogue that lost one of the two
        // languages is caught rather than the other one being taken on trust.
        let english = launch(session: nil, language: "en")
        openSettings(english)
        expect(settingControl("settings.notify.turn-finished", in: english), "there is no notifications section")
        expect(english.staticTexts["Notifications"], "the notifications section did not translate")
        XCTAssertTrue(
            revealInSettings(english.staticTexts["Live Activity"].firstMatch, in: english),
            "the live activity section did not translate",
        )
        XCTAssertTrue(
            revealInSettings(english.staticTexts["Credits"], in: english),
            "the about section did not translate",
        )
        expect(english.staticTexts["Source code"], "the source link did not translate")
    }

    /// A first pairing downloads everything, and says how far along it is.
    ///
    /// Without the stalled mock this screen is invisible: a local host answers
    /// in milliseconds, so the whole download lives inside one runloop turn. The
    /// delay is what makes the assertion possible at all, and what it asserts is
    /// the thing that was asked for -- that the operator is shown progress
    /// rather than an empty app.
    func testAFirstPairingShowsAFullScreenDownload() {
        // A long stall, and the reason is the estimate rather than the counter.
        // The estimate exists only between one session finishing and the next --
        // `SyncProgress.remaining` refuses to guess before it has a sample -- so
        // the window this test has to catch is one session's worth of answers,
        // and at 500 ms that window is about a second wide. Measured: it was
        // missed on a loaded machine, in a suite where all 39 other tests passed.
        // 1.5 s makes the window three times wider and costs this one test eight
        // seconds.
        let app = launch(session: nil, slow: 1500, naming: false)
        XCTAssertTrue(
            app.staticTexts["firstload.title"].waitForExistence(timeout: Self.patience),
            "a first pairing downloaded the history with nothing on screen to say so",
        )
        // And it is a download, not a splash: it counts, and it says how much
        // longer. The estimate needs at least one session finished, which is
        // exactly the restraint being asserted -- a number invented before any
        // sample exists is a number that will change.
        XCTAssertTrue(
            app.staticTexts["firstload.counter"].waitForExistence(timeout: Self.patience),
            "the full-screen download showed no progress count",
        )
        XCTAssertTrue(
            app.staticTexts["firstload.eta"].waitForExistence(timeout: Self.patience),
            "the full-screen download showed no estimate",
        )
        // And it gets out of the way when it is done, handing over to the naming
        // prompt rather than sitting under it.
        dismissNamingIfPresented(app)
        XCTAssertTrue(
            app.buttons["sessions.new"].waitForExistence(timeout: Self.patience * 3),
            "the download never finished",
        )
    }

    /// A refresh reports itself in a window, with an estimate.
    ///
    /// The sheet existed and nothing presented it, so tapping refresh was a
    /// spinner in the toolbar and no idea how long the wait was.
    func testRefreshingShowsAProgressWindow() {
        let app = launch(session: nil, pending: false, running: false)
        // A phone opens on the home page with the sidebar closed. The refresh
        // button is in that sidebar; tapping it while it is off screen hits
        // nothing and the progress window never appears.
        openQuietLaunchSidebar(app)
        // The first download has to be finished first: the refresh button is
        // disabled while it runs, and a disabled button that does nothing would
        // fail this test for the wrong reason.
        expect(app.buttons["sessions.new"], "the session list never arrived")
        expect(app.staticTexts["demo"], "the session list is empty")

        // Slowed now, not at launch, and deliberately: the window exists to say
        // how long something is taking, so a host that answers instantly leaves
        // nothing to look at.
        Self.stallMockHost(1200)
        defer { Self.stallMockHost(0) }

        let refresh = app.buttons["sessions.refresh"]
        waitForInteractiveButton(refresh, failureMessage: "there is no enabled refresh control in the sidebar")
        refresh.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()

        XCTAssertTrue(
            app.descendants(matching: .any)["sync.panel"].waitForExistence(timeout: Self.patience),
            "tapping refresh did not show the progress window",
        )
        // The window is the point: it says how far along, and how much longer.
        XCTAssertTrue(
            app.staticTexts["sync.counter"].waitForExistence(timeout: Self.patience),
            "the progress window showed no count",
        )
        // An estimate needs one session finished and another still waiting.
        // A refresh of history this phone already stored finishes in one step,
        // and the sheet then says the stored copy is complete instead of
        // inventing a duration. Either sentence is the window doing its job;
        // staying on "Syncing 0 of N" is not.
        let estimate = app.staticTexts["sync.eta"]
        if !estimate.waitForExistence(timeout: 3) {
            XCTAssertTrue(
                app.staticTexts["Up to date"].waitForExistence(timeout: Self.patience),
                "the progress window neither estimated the remaining download nor said the stored history was up to date",
            )
        }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72)).tap()
    }

    /// An unreachable computer does not take away what this phone already has.
    ///
    /// The other half of the local storage: reading a conversation is entirely
    /// local once it has been synced, so a failure screen that replaces the list
    /// does not report a problem, it destroys an answer. And the phone is opened
    /// on trains, in lifts, and on the far side of a relay having a bad day.
    ///
    /// The same run also exercises the modern catalog revision path against the
    /// two cached sessions. A cursorless catalog read must first establish the
    /// BASELINE_CURSOR reset with no revision tokens; only a later exact
    /// BASELINE_CURSOR read may name the target's new `contentRevision`,
    /// re-read exactly that older body, and leave the other session alone. A
    /// REVISION_CURSOR read must then be the complete empty delta, with no
    /// second body read. Both intended bodies stay readable after a cold
    /// offline start, and the legacy `session.catalog` answer stays the default
    /// for every other test.
    func testAnUnreachableMacKeepsTheStoredSessions() {
        let sessionId = "session-mock-0001"
        let transcript = "The parser is now two files."
        let targetId = "session-mock-orphan"
        let targetGroup = "workspace.not-in-a-workspace"
        let originalTargetBody = "A different session, a different answer."
        let revisedTargetBody = "The older conversation body was reread and revised."

        // First: open both fixture conversations once so their rows and bodies
        // are stored. The target is the older session whose body the modern
        // catalog delta will revise.
        let first = launch(session: "first", pending: false, running: false)
        expect(
            first.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", transcript)).firstMatch,
            "the fixture transcript was not cached online",
        )
        first.terminate()
        let seededTarget = relaunchSameContainer(session: targetId)
        expect(seededTarget.staticTexts[originalTargetBody], "the second fixture body was not cached online")
        seededTarget.terminate()

        // A connected host may answer session.list with no items while still
        // naming the workspace. That empty upsert must keep the locally cached
        // live row, not retire it before the host becomes unreachable.
        Self.resetMockHost(pending: false, running: false)
        let listAnswersBefore = Self.sessionListAnswerCount()
        XCTAssertTrue(
            Self.setSessionListFixture("empty"),
            "the mock did not switch to an empty session list",
        )
        let connected = relaunchSameContainer()
        openSidebar(connected)
        let connectedWorkspace = connected.buttons["workspace./Users/you/projects/demo"]
        let connectedSession = connected.buttons["session.live.\(sessionId)"]
        XCTAssertTrue(
            expand(connectedWorkspace, revealing: connectedSession),
            "the connected empty list retired the previously cached live session",
        )
        let connectedLink = connected.descendants(matching: .any)["sidebar.link"]
        expect(connectedLink, "the connected empty-list fixture has no link status")
        XCTAssertEqual(
            connectedLink.label,
            "Link OK, direct",
            "the connected empty-list fixture did not use the direct route",
        )
        // Do not take the host away until the *connected* list answer has
        // actually been sent. The cached row is on screen before the read lands,
        // so the row alone cannot prove the online half of this test happened.
        XCTAssertTrue(
            Self.waitForSessionListAnswer(atLeast: listAnswersBefore + 1),
            "the online phase went offline before the connected session.list answer landed",
        )
        connected.terminate()

        // Enable the retained snapshot fixture. This launch's first catalog
        // read is cursorless and must serve the C0 reset: both rows, and no
        // revision token on either. The distinct workspace title is visible
        // state from that answered catalog, so it proves the app adopted the
        // baseline before the test asks for the serialized C0 delta.
        let readsBefore = Self.sessionMessageReads()
        let targetReadsBefore = readsBefore[targetId, default: 0]
        let unrelatedReadsBefore = readsBefore[sessionId, default: 0]
        XCTAssertTrue(
            Self.setModernSessionCatalog(true),
            "the mock did not enable the modern session-catalog fixture",
        )
        let cursorlessResetsBefore = Self.sessionCatalogCounter("cursorlessResets")
        let revisionDeltaResponsesBefore = Self.sessionCatalogCounter("revisionDeltaResponses")
        let baseline = relaunchSameContainer()
        XCTAssertGreaterThanOrEqual(
            Self.waitForSessionCatalogCounter(
                "cursorlessResets",
                atLeast: cursorlessResetsBefore + 1,
            ),
            cursorlessResetsBefore + 1,
            "the cursorless session.catalog read never served the C0 reset baseline",
        )

        // The reset itself must have been the real baseline: both rows, no
        // revision token, and no body read at the instant it was served. The
        // snapshot is taken by the mock when it sends the reset, so a follow-up
        // C0 delta cannot hide a body read that already happened.
        let resetStatus = Self.sessionCatalogStatus()
        let lastReset = resetStatus?["lastReset"] as? [String: Any]
        XCTAssertEqual(
            (lastReset?["rowCount"] as? NSNumber)?.intValue,
            2,
            "the cursorless catalog did not serve both fixture session rows",
        )
        XCTAssertEqual(
            (lastReset?["contentRevisionCount"] as? NSNumber)?.intValue,
            0,
            "the cursorless catalog baseline carried a contentRevision token",
        )
        XCTAssertEqual(
            lastReset?["cursor"] as? String,
            resetStatus?["baselineCursor"] as? String,
            "the cursorless catalog did not serve the base cursor",
        )
        let readsAtReset = (lastReset?["reads"] as? [String: Any])?
            .compactMapValues { ($0 as? NSNumber)?.intValue } ?? [:]
        XCTAssertEqual(
            readsAtReset[targetId, default: 0],
            targetReadsBefore,
            "the C0 reset itself re-read the target body",
        )
        XCTAssertEqual(
            readsAtReset[sessionId, default: 0],
            unrelatedReadsBefore,
            "the C0 reset itself re-read the unrelated session",
        )

        openSidebar(baseline)
        expect(
            baseline.staticTexts["Modern baseline"],
            "the app did not adopt the cursorless modern catalog baseline",
        )
        baseline.terminate()
        let catalogued = relaunchSameContainer()

        // This launch sends the persisted C0. Only that exact retained
        // baseline may serve the one-row revision delta.
        XCTAssertGreaterThanOrEqual(
            Self.waitForSessionCatalogCounter(
                "revisionDeltaResponses",
                atLeast: revisionDeltaResponsesBefore + 1,
            ),
            revisionDeltaResponsesBefore + 1,
            "the exact BASELINE_CURSOR request never served the modern revision delta",
        )
        let readsAfter = Self.waitForSessionMessageRead(
            targetId,
            atLeast: targetReadsBefore + 1,
        )
        XCTAssertGreaterThanOrEqual(
            readsAfter[targetId, default: 0],
            targetReadsBefore + 1,
            "the catalog's changed content revision did not re-read the target body",
        )
        XCTAssertEqual(
            readsAfter[sessionId, default: 0],
            unrelatedReadsBefore,
            "the catalog re-read a body whose content revision did not change",
        )
        if catalogued.descendants(matching: .any)["sync.panel"].exists {
            catalogued.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72)).tap()
        }

        let cataloguedTarget = catalogued.buttons["session.live.\(targetId)"]
        XCTAssertTrue(
            expand(catalogued.buttons[targetGroup], revealing: cataloguedTarget),
            "the target session disappeared after the catalog delta",
        )
        cataloguedTarget.tap()
        expect(
            catalogued.staticTexts[revisedTargetBody],
            "the re-read target never drew its revised body",
        )
        XCTAssertFalse(
            catalogued.staticTexts[originalTargetBody].exists,
            "the target's old body survived the verified replacement",
        )

        // The unrelated session's cached body is still exactly what it was.
        openSidebar(catalogued)
        let cataloguedWorkspace = catalogued.buttons["workspace./Users/you/projects/demo"]
        let cataloguedSession = catalogued.buttons["session.live.\(sessionId)"]
        XCTAssertTrue(
            expand(cataloguedWorkspace, revealing: cataloguedSession),
            "the unrelated session disappeared after the catalog delta",
        )
        cataloguedSession.tap()
        expect(
            catalogued.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", transcript)).firstMatch,
            "the unrelated session's cached body changed",
        )
        let revisionDeltaResponsesAfterRevision = Self.sessionCatalogCounter(
            "revisionDeltaResponses",
        )
        catalogued.terminate()
        let readsBeforeEmptyDelta = Self.sessionMessageReads()
        let emptyDeltaResponsesBefore = Self.sessionCatalogCounter("emptyDeltaResponses")

        // The serialized REVISION_CURSOR is now the persisted cursor. A launch
        // with it must observe the complete empty delta -- no repeated
        // revision, no body re-read -- rather than the same one-row delta again.
        let emptyDelta = relaunchSameContainer()
        XCTAssertGreaterThanOrEqual(
            Self.waitForSessionCatalogCounter(
                "emptyDeltaResponses",
                atLeast: emptyDeltaResponsesBefore + 1,
            ),
            emptyDeltaResponsesBefore + 1,
            "the REVISION_CURSOR read never served the complete empty delta",
        )
        XCTAssertEqual(
            Self.sessionCatalogCounter("revisionDeltaResponses"),
            revisionDeltaResponsesAfterRevision,
            "a current-cursor read re-emitted the revision delta",
        )
        let readsAfterEmptyDelta = Self.sessionMessageReads()
        XCTAssertEqual(
            readsAfterEmptyDelta[targetId, default: 0],
            readsBeforeEmptyDelta[targetId, default: 0],
            "the empty delta re-read the target body",
        )
        XCTAssertEqual(
            readsAfterEmptyDelta[sessionId, default: 0],
            readsBeforeEmptyDelta[sessionId, default: 0],
            "the empty delta re-read the unrelated session",
        )
        emptyDelta.terminate()

        Self.setMockOffline(true)
        defer { Self.setMockOffline(false) }

        // Second: the same pairing, the same stored data, and a computer that has
        // stopped answering.
        let app = relaunchSameContainer()
        openSidebar(app)
        let workspace = app.buttons["workspace./Users/you/projects/demo"]
        let stored = app.buttons["session.live.\(sessionId)"]
        XCTAssertTrue(
            expand(workspace, revealing: stored),
            "an unreachable computer hid the session this phone already had",
        )
        // And it says so rather than pretending everything is fine: the link
        // bar marks the segment, in place of the error row that used to spell
        // the failure out. The bar is a status, not a control -- there is no
        // Retry on it, and the recovery is the gesture the list already has.
        let link = app.descendants(matching: .any)["sidebar.link"]
        XCTAssertTrue(
            link.waitForExistence(timeout: Self.patience),
            "the app did not say the computer was unreachable",
        )
        XCTAssertEqual(
            link.label,
            "Could not reach this computer",
            "the link bar did not mark the link as broken",
        )
        XCTAssertFalse(
            app.buttons["Retry"].exists,
            "the list still offers a Retry control; the recovery is the list's own gesture",
        )

        // A refresh while unreachable must not report an all-clear, and it must
        // not open a progress window that has nothing to report: the window fills
        // in, and a window that can only ever fill in is a window that lies. The
        // button says the one thing the operator can act on, where they tapped.
        let refresh = app.buttons["sessions.refresh"]
        expect(refresh, "there is no way to refresh")
        refresh.tap()
        XCTAssertTrue(
            app.staticTexts["refresh.unreachable"].waitForExistence(timeout: Self.patience),
            "tapping refresh against an unreachable computer said nothing",
        )
        XCTAssertFalse(
            app.descendants(matching: .any)["sync.panel"].waitForExistence(timeout: 2),
            "a refresh with no socket opened a progress window anyway",
        )
        // Anywhere else puts the note away: it is a sentence, not a decision.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62)).tap()
        XCTAssertTrue(
            app.staticTexts["refresh.unreachable"].waitForNonExistence(timeout: 5),
            "the note stayed up after a tap somewhere else",
        )

        // The body is local too: opening the stored live row with the computer
        // offline reads the same cached answer rather than a connection failure.
        stored.tap()
        expect(
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", transcript)).firstMatch,
            "opening the previous session did not read the cached transcript",
        )

        // The target's revised body is durable as well, so the cold offline
        // start still shows both intended conversations.
        openSidebar(app)
        let offlineTarget = app.buttons["session.live.\(targetId)"]
        XCTAssertTrue(
            expand(app.buttons[targetGroup], revealing: offlineTarget),
            "the offline launch lost the revised target session",
        )
        offlineTarget.tap()
        expect(
            app.staticTexts[revisedTargetBody],
            "the offline launch did not read the revised target body from its cache",
        )
        XCTAssertFalse(
            app.staticTexts[originalTargetBody].exists,
            "the offline launch fell back to the target's old body",
        )

        // And when the computer comes back, the list recovers through the gesture it
        // already has. Pull to refresh lands in `refreshSessions`, which opens a
        // socket when there is none -- the recovery the old Retry button did by
        // hand, now on the path the operator already uses.
        Self.setMockOffline(false)
        // A new process with the host answering again is the recovery this test
        // can state without depending on drawer gesture mechanics.
        app.terminate()
        let recoveredApp = relaunchSameContainer()
        openSidebar(recoveredApp)
        let recoveredWorkspace = recoveredApp.buttons["workspace./Users/you/projects/demo"]
        let recoveredSession = recoveredApp.buttons["session.live.\(sessionId)"]
        XCTAssertTrue(
            expand(recoveredWorkspace, revealing: recoveredSession),
            "the recovered launch lost the stored session",
        )
        let recoveredLink = recoveredApp.descendants(matching: .any)["sidebar.link"]
        expect(recoveredLink, "the recovered launch has no link bar")
        XCTAssertEqual(
            recoveredLink.label,
            "Link OK, direct",
            "a recovered launch did not mark the link as OK",
        )
    }

    /// Relaunch without the normal fixture reset, so state written by the prior
    /// online visit and the mock's session-list variant survive the process.
    private func relaunchSameContainer(session: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = Self.arguments(
            pairing: true,
            session: session,
            language: "en",
            freshStart: false,
        )
        app.launch()
        dismissSystemAlertIfPresent(app)
        return app
    }

    private static func setSessionListFixture(_ items: String) -> Bool {
        guard let url = URL(string: "http://127.0.0.1:\(mockPort)/session-list?items=\(items)") else {
            return false
        }
        let done = DispatchSemaphore(value: 0)
        let box = Box()
        URLSession.shared.dataTask(with: url) { data, response, error in
            defer { done.signal() }
            guard error == nil,
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let data,
                  let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  payload["items"] as? String == items
            else { return }
            box.value = 1
        }.resume()
        return done.wait(timeout: .now() + 6) == .success && box.value == 1
    }

    /// Turn the mock's modern `session.catalog` fixture on or off.
    ///
    /// Checked rather than assumed: every broader assertion depends on the
    /// delta actually being served, and a knob that did not take would turn the
    /// rest of the test into an assertion about the legacy path.
    private static func setModernSessionCatalog(_ enabled: Bool) -> Bool {
        guard let url = URL(
            string: "http://\(mockHost):\(mockPort)/session-catalog?on=\(enabled ? 1 : 0)",
        ) else { return false }
        let done = DispatchSemaphore(value: 0)
        let box = Box()
        URLSession.shared.dataTask(with: url) { data, response, error in
            defer { done.signal() }
            guard error == nil,
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let data,
                  let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  payload["enabled"] as? Bool == enabled
            else { return }
            box.value = 1
        }.resume()
        return done.wait(timeout: .now() + 6) == .success && box.value == 1
    }

    /// The mock's catalog fixture status: whether it is on, and its wire counts.
    private static func sessionCatalogStatus() -> [String: Any]? {
        guard let url = URL(string: "http://\(mockHost):\(mockPort)/session-catalog") else {
            return nil
        }
        let done = DispatchSemaphore(value: 0)
        let box = Box()
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        URLSession.shared.dataTask(with: request) { data, _, error in
            defer { done.signal() }
            guard error == nil, let data else { return }
            box.object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }.resume()
        _ = done.wait(timeout: .now() + 6)
        return box.object
    }

    /// `session.list` answers the mock has actually sent since its last reset.
    private static func sessionListAnswerCount() -> Int {
        (sessionCatalogStatus()?["sessionListAnswers"] as? NSNumber)?.intValue ?? 0
    }

    /// One of the catalog state machine's served-answer counters.
    ///
    /// `cursorlessResets`, `revisionDeltaResponses` and
    /// `emptyDeltaResponses` are the wire proof that the baseline, the exact
    /// BASELINE_CURSOR delta and the REVISION_CURSOR empty delta were each
    /// actually served, rather than inferred from the screen.
    private static func sessionCatalogCounter(_ key: String) -> Int {
        (sessionCatalogStatus()?[key] as? NSNumber)?.intValue ?? 0
    }

    /// Wait until one catalog counter reaches `atLeast`.
    private static func waitForSessionCatalogCounter(
        _ key: String,
        atLeast: Int,
        timeout: TimeInterval = 20,
    ) -> Int {
        let deadline = Date().addingTimeInterval(timeout)
        var latest = sessionCatalogCounter(key)
        while latest < atLeast, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.2)
            latest = sessionCatalogCounter(key)
        }
        return latest
    }

    /// Wait until the mock has sent at least `atLeast` connected list answers.
    ///
    /// This is deliberately the wire, not the screen: the sidebar can draw a
    /// stored row before the fresh answer lands, and taking the host away then
    /// would test the cached row instead of the connected read.
    private static func waitForSessionListAnswer(
        atLeast: Int,
        timeout: TimeInterval = 20,
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if sessionListAnswerCount() >= atLeast { return true }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return sessionListAnswerCount() >= atLeast
    }

    /// Successful `session.messages` answers per session since the last reset.
    private static func sessionMessageReads() -> [String: Int] {
        guard let raw = sessionCatalogStatus()?["sessionMessageReads"] as? [String: Any] else {
            return [:]
        }
        return raw.compactMapValues { ($0 as? NSNumber)?.intValue }
    }

    /// Wait until the mock has answered at least this many body reads for one session.
    private static func waitForSessionMessageRead(
        _ sessionId: String,
        atLeast: Int,
        timeout: TimeInterval = 20,
    ) -> [String: Int] {
        let deadline = Date().addingTimeInterval(timeout)
        var latest = sessionMessageReads()
        while (latest[sessionId] ?? 0) < atLeast, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.2)
            latest = sessionMessageReads()
        }
        return latest
    }

}
