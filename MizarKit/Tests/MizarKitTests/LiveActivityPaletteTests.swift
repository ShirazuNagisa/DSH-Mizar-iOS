//
//  LiveActivityPaletteTests.swift
//  MizarKitTests
//
//  The Lock Screen card's colours, frozen.
//
//  These are not style preferences: the light card's black text and blue accent,
//  the dark card's white-on-`#1C1C1E`, and the Island's separation from both are
//  what the last design round approved, and every one of them is invisible until
//  somebody looks at a Lock Screen. As values they are checked here.
//

import Foundation
import Testing
@testable import MizarKit

@Suite("Live Activity palette")
struct LiveActivityPaletteTests {
    @Test func theLightCardIsWhiteWithBlackInk() {
        let light = LiveActivityCardPalette.light
        #expect(light.background.hex == "#FFFFFF")
        #expect(light.background.alpha == 1)
        #expect(light.ink.hex == "#000000")
        #expect(light.buttonInk.hex == "#000000")
        #expect(light.buttonBackground.hex == "#F2F2F7")
    }

    @Test func theLightAccentIsTheProductsOwnBlue() {
        // The same value as `Theme.accentText` in the light appearance. The
        // widget target has no `AccentColor` asset, so this is the only place
        // the value can come from.
        #expect(LiveActivityCardPalette.light.accent.hex == "#0A78AE")
        #expect(LiveActivityCardPalette.accentBlue.hex == "#0A78AE")
    }

    @Test func theDarkCardIsNeutralGreyWithWhiteInk() {
        let dark = LiveActivityCardPalette.dark
        #expect(dark.background.hex == "#1C1C1E")
        #expect(dark.ink.hex == "#FFFFFF")
        #expect(dark.background.alpha == 1)
        // The action capsule is one step lighter than the card, with white text.
        #expect(dark.buttonBackground.hex == "#3A3A3C")
        #expect(dark.buttonInk.hex == "#FFFFFF")
    }

    @Test func theIslandIsNotTheLightCardsPalette() {
        let island = LiveActivityCardPalette.island
        #expect(island.ink.hex == "#FFFFFF")
        // No ground of its own: the system draws the island's black.
        #expect(island.background.alpha == 0)
        #expect(island.background != LiveActivityCardPalette.light.background)
        #expect(island != LiveActivityCardPalette.light)
        #expect(island != LiveActivityCardPalette.dark)
    }

    @Test func theLockScreenPaletteFollowsTheAppearance() {
        #expect(LiveActivityCardPalette.lockScreen(.light) == LiveActivityCardPalette.light)
        #expect(LiveActivityCardPalette.lockScreen(.dark) == LiveActivityCardPalette.dark)
    }

    @Test func aHexTokenRoundTrips() {
        let token = LiveActivityColorToken(hex: "#0A78AE")
        #expect(token.hex == "#0A78AE")
        #expect(abs(token.red - 10.0 / 255) < 0.000_001)
    }
}

@Suite("Live Activity device appearance")
struct LiveActivityDeviceAppearanceTests {
    /// A private suite per test, so one test's record cannot answer another's.
    private func suite() -> String {
        "test.liveactivity.appearance.\(UUID().uuidString)"
    }

    @Test func anEmptyGroupFallsBackToTheAttributes() {
        let name = suite()
        defer { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        #expect(LiveActivityDeviceAppearanceStore.read(suite: name) == nil)
        #expect(LiveActivityDeviceAppearanceStore.resolved(attributes: .dark, suite: name) == .dark)
        #expect(LiveActivityDeviceAppearanceStore.resolved(attributes: .light, suite: name) == .light)
    }

    @Test func aRecordedAppearanceWinsOverTheAttributes() {
        let name = suite()
        defer { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        // The push-to-start case: attributes are `{}` (decoded as dark) and the
        // phone is in light mode.
        #expect(LiveActivityDeviceAppearanceStore.write(.light, at: Date(timeIntervalSince1970: 100), suite: name))
        #expect(LiveActivityDeviceAppearanceStore.resolved(attributes: .dark, suite: name) == .light)
        #expect(LiveActivityDeviceAppearanceStore.read(suite: name)?.revision == 100)
    }

    @Test func writingTheSameAppearanceIsNotAChange() {
        let name = suite()
        defer { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        #expect(LiveActivityDeviceAppearanceStore.write(.dark, at: Date(timeIntervalSince1970: 100), suite: name))
        // Nothing to redraw for, so the caller must not ask the widget to.
        #expect(LiveActivityDeviceAppearanceStore.write(.dark, at: Date(timeIntervalSince1970: 200), suite: name) == false)
        #expect(LiveActivityDeviceAppearanceStore.read(suite: name)?.revision == 200)
        #expect(LiveActivityDeviceAppearanceStore.write(.light, at: Date(timeIntervalSince1970: 300), suite: name))
    }

    @Test func anOldEncodedValueStillDecodes() throws {
        // A record written by the first build of this store: the same JSON shape.
        let name = suite()
        defer { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        let json = #"{"appearance":"light","revision":42}"#
        UserDefaults(suiteName: name)?.set(Data(json.utf8), forKey: LiveActivityDeviceAppearanceStore.key)
        #expect(LiveActivityDeviceAppearanceStore.read(suite: name)?.appearance == .light)
        #expect(LiveActivityDeviceAppearanceStore.read(suite: name)?.revision == 42)
    }

    @Test func aGarbageValueIsNotAClaim() {
        let name = suite()
        defer { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        UserDefaults(suiteName: name)?.set(Data("not json".utf8), forKey: LiveActivityDeviceAppearanceStore.key)
        #expect(LiveActivityDeviceAppearanceStore.read(suite: name) == nil)
        #expect(LiveActivityDeviceAppearanceStore.resolved(attributes: .dark, suite: name) == .dark)
    }
}
