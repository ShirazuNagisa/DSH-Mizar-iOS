//
//  LiveActivityClockTests.swift
//  MizarKitTests
//
//  The compact clock's tiers, and the one invariant that keeps the crossing
//  readable: the value a tier reserves width for must have at least as many
//  digits as the first value of the next tier.
//
//  The three boundaries the design names are pinned here by their elapsed
//  seconds, because they are the ones a card can cross while archived and
//  therefore the ones whose digits have to be pre-reserved.
//

import Foundation
import Testing
@testable import MizarKit

@Suite("Compact clock tiers")
struct LiveActivityClockTests {
    @Test func aFreshTurnIsInTheMinuteTier() {
        #expect(LiveActivityClockTier.at(0) == .minutes)
        #expect(LiveActivityClockTier.at(59) == .minutes)
        #expect(LiveActivityClockTier.at(470) == .minutes)
    }

    @Test func theMinuteTierHandsOverBeforeTenMinutes() {
        // 9:00 is the first second inside the two-minute lead window.
        #expect(LiveActivityClockTier.at(479) == .minutes)
        #expect(LiveActivityClockTier.at(480) == .hour)
        #expect(LiveActivityClockTier.at(599) == .hour)
        #expect(LiveActivityClockTier.at(600) == .hour)
    }

    @Test func theHourTierHandsOverBeforeAnHour() {
        // 58:00 is the first second inside the lead window for 59:59 -> 1:00:00.
        #expect(LiveActivityClockTier.at(3_479) == .hour)
        #expect(LiveActivityClockTier.at(3_480) == .hours)
        #expect(LiveActivityClockTier.at(3_599) == .hours)
        #expect(LiveActivityClockTier.at(3_600) == .hours)
    }

    @Test func theHoursTierHandsOverBeforeTenHours() {
        // 9:58:00 is the first second inside the lead window for 10:00:00.
        #expect(LiveActivityClockTier.at(35_879) == .hours)
        #expect(LiveActivityClockTier.at(35_880) == .manyHours)
        #expect(LiveActivityClockTier.at(35_999) == .manyHours)
        #expect(LiveActivityClockTier.at(36_000) == .manyHours)
    }

    @Test func theTierNeverGoesBackwardsAsTimePasses() {
        var last = LiveActivityClockTier.minutes
        let order = LiveActivityClockTier.allCases
        for seconds in stride(from: 0.0, through: 40_000, by: 7) {
            let tier = LiveActivityClockTier.at(seconds)
            let index = order.firstIndex(of: tier) ?? 0
            let lastIndex = order.firstIndex(of: last) ?? 0
            #expect(index >= lastIndex, "tier went backwards at \(seconds)")
            last = tier
        }
    }

    @Test func aNegativeElapsedIsTheFirstTier() {
        #expect(LiveActivityClockTier.at(-5) == .minutes)
    }

    /// The digits the system timer draws at `elapsed` seconds.
    ///
    /// `M:SS`, `MM:SS`, `H:MM:SS`, `HH:MM:SS` -- the four shapes the sample
    /// values above stand for.
    private func displayedDigits(at elapsed: TimeInterval) -> Int {
        let seconds = Int(max(0, elapsed))
        if seconds < 600 { return 3 }
        if seconds < 3_600 { return 4 }
        if seconds < 36_000 { return 5 }
        return 6
    }

    /// The invariant the rollover window exists for.
    ///
    /// A card is archived with one width and then keeps counting on the system's
    /// own clock. The tier is chosen `rolloverLead` seconds early, so whatever
    /// the card will be showing within that window fits the width it was given.
    ///
    /// It is deliberately *not* "every tier covers the next tier's first value":
    /// a card archived at 20:00 with the two-digit-minute width does not have
    /// room for `1:00:00` at 59:59, and the design accepts that (the widget
    /// cannot re-measure after archiving; a card left that long without an
    /// update is the unresolved device case the handoff records). What must hold
    /// is the window the lead buys.
    @Test func theRolloverLeadCoversEveryValueInItsWindow() {
        for step in stride(from: 0.0, through: 40_000, by: 7) {
            let tier = LiveActivityClockTier.at(step)
            let reserved = LiveActivityClockTier.digitCount(tier.widestSample())
            let soonest = displayedDigits(at: step + LiveActivityClockTier.rolloverLead)
            #expect(
                reserved >= soonest,
                "at \(Int(step))s the \(tier) tier reserves \(reserved) digits but \(soonest) arrive within the lead window",
            )
        }
    }

    @Test func eachTierDrawsTheSeparatorsItsOwnShapeNeeds() {
        // One colon for minutes and two-digit minutes, two once an hours field
        // exists. A sample with the wrong count would measure the wrong string.
        #expect(LiveActivityClockTier.minutes.widestSample().filter { $0 == ":" }.count == 1)
        #expect(LiveActivityClockTier.hour.widestSample().filter { $0 == ":" }.count == 1)
        #expect(LiveActivityClockTier.hours.widestSample().filter { $0 == ":" }.count == 2)
        #expect(LiveActivityClockTier.manyHours.widestSample().filter { $0 == ":" }.count == 2)
    }

    @Test func theThreeNamedCrossingsAreCoveredByTheirTier() {
        // 9:59 -> 10:00
        #expect(LiveActivityClockTier.at(599) == .hour)
        #expect(LiveActivityClockTier.digitCount(LiveActivityClockTier.hour.widestSample()) >= 4)
        // 59:59 -> 1:00:00
        #expect(LiveActivityClockTier.at(3_599) == .hours)
        #expect(LiveActivityClockTier.digitCount(LiveActivityClockTier.hours.widestSample()) >= 5)
        // 9:59:59 -> 10:00:00
        #expect(LiveActivityClockTier.at(35_999) == .manyHours)
        #expect(LiveActivityClockTier.digitCount(LiveActivityClockTier.manyHours.widestSample()) >= 6)
    }

    @Test func samplesUseTheOperatorsNumeralsWithoutGrouping() {
        let arabic = LiveActivityClockTier.hour.widestSample(locale: Locale(identifier: "ar_EG"))
        // Arabic-Indic digits are what the system timer draws there; grouping a
        // four-digit value would insert a separator and break the measurement.
        #expect(arabic.contains("\u{0669}") || arabic.contains("59"))
        #expect(!arabic.contains(","))
        let english = LiveActivityClockTier.hours.widestSample(locale: Locale(identifier: "en_US"))
        #expect(english == "9:59:59")
    }
}
