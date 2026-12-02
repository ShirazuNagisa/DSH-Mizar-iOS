//
//  SessionInfoTests.swift
//  MizarKitTests
//
//  The session-info page's arithmetic and fallbacks.
//
//  The page is read-only, so the only way it can be wrong is in what it claims:
//  a percentage computed from the wrong denominator, a composition that folds
//  its rounding difference into the messages, a usage total invented from
//  inconsistent fields, or a status guessed where the evidence says nothing.
//  Each of those has a test below, in both directions -- including the cases the
//  page must answer "unknown" for.
//

import Foundation
import Testing
@testable import MizarKit

@Suite("Session info projection")
struct SessionInfoTests {
    // MARK: - Occupancy

    @Test func theHostsOwnPercentageIsUsedAsItIs() {
        let pressure = ContextPressure(
            window: 1_000_000,
            pressureTokens: 100_000,
            projectedTokens: 200_000,
            percent: 42,
            breakdown: nil,
        )
        let occupancy = SessionInfoMath.occupancy(of: pressure)
        #expect(occupancy.percent == 42)
        #expect(occupancy.used == 200_000)
        #expect(occupancy.window == 1_000_000)
    }

    @Test func theProjectedOccupancyWinsOverThePressureSample() {
        let pressure = ContextPressure(
            window: 1_000_000,
            pressureTokens: 900_000,
            projectedTokens: 365_000,
            percent: nil,
            breakdown: nil,
        )
        let occupancy = SessionInfoMath.occupancy(of: pressure)
        // Used is the projection, and the percentage follows it, not the sample.
        #expect(occupancy.used == 365_000)
        #expect(occupancy.percent == 37)
    }

    @Test func thePressureSampleStandsInWhenNoProjectionExists() {
        let pressure = ContextPressure(
            window: 400_000,
            pressureTokens: 100_000,
            projectedTokens: nil,
            percent: nil,
            breakdown: nil,
        )
        #expect(SessionInfoMath.occupancy(of: pressure).percent == 25)
    }

    @Test func aMissingFrameIsNotZero() {
        let occupancy = SessionInfoMath.occupancy(of: nil)
        #expect(occupancy.used == nil)
        #expect(occupancy.window == nil)
        #expect(occupancy.percent == nil)
        #expect(occupancy.isKnown == false)
    }

    @Test func aZeroWindowIsUnknownRatherThanADivision() {
        let pressure = ContextPressure(
            window: 0,
            pressureTokens: 10,
            projectedTokens: 10,
            percent: nil,
            breakdown: nil,
        )
        let occupancy = SessionInfoMath.occupancy(of: pressure)
        #expect(occupancy.window == nil)
        #expect(occupancy.percent == nil)
    }

    @Test func thePercentageIsClampedToAHundred() {
        let over = ContextPressure(
            window: 100,
            pressureTokens: 500,
            projectedTokens: nil,
            percent: nil,
            breakdown: nil,
        )
        #expect(SessionInfoMath.occupancy(of: over).percent == 100)
        let hostOver = ContextPressure(
            window: 100,
            pressureTokens: 120,
            projectedTokens: nil,
            percent: 118,
            breakdown: nil,
        )
        #expect(SessionInfoMath.occupancy(of: hostOver).percent == 100)
    }

    @Test func realZeroStaysZero() {
        let empty = ContextPressure(
            window: 1_000,
            pressureTokens: 0,
            projectedTokens: 0,
            percent: nil,
            breakdown: nil,
        )
        let occupancy = SessionInfoMath.occupancy(of: empty)
        #expect(occupancy.percent == 0)
        #expect(occupancy.used == 0)
        #expect(occupancy.remaining == 1_000)
    }

    // MARK: - Composition

    private func pressure(
        window: Int,
        used: Int,
        breakdown: ContextBreakdown?,
    ) -> ContextPressure {
        ContextPressure(
            window: window,
            pressureTokens: used,
            projectedTokens: nil,
            percent: nil,
            breakdown: breakdown,
        )
    }

    @Test func theGapBetweenTheSampleAndTheOccupancyIsNotGivenToMessages() {
        let composition = SessionInfoMath.composition(of: pressure(
            window: 1_000,
            used: 500,
            breakdown: ContextBreakdown(systemTokens: 100, toolsTokens: 100, messageTokens: 100),
        ))
        let result = try? #require(composition)
        #expect(result?.sampleExceedsOccupancy == false)
        #expect(result?.tokens(of: .messages) == 100)
        #expect(result?.tokens(of: .unclassified) == 200)
        #expect(result?.tokens(of: .remaining) == 500)
        #expect(result?.fractionTotal == 1)
    }

    @Test func aSampleLargerThanTheOccupancyIsScaledIntoTheUsedRegion() {
        let composition = SessionInfoMath.composition(of: pressure(
            window: 1_000,
            used: 300,
            breakdown: ContextBreakdown(systemTokens: 200, toolsTokens: 200, messageTokens: 200),
        ))
        let result = try? #require(composition)
        #expect(result?.sampleExceedsOccupancy == true)
        #expect(result?.knownTokens == 600)
        // The three parts still add up to exactly the occupancy, and no
        // "unclassified" segment is invented.
        let known = (result?.fraction(of: .system) ?? 0)
            + (result?.fraction(of: .tools) ?? 0)
            + (result?.fraction(of: .messages) ?? 0)
        #expect(abs(known - 0.3) < 0.000_001)
        #expect(result?.tokens(of: .unclassified) == nil)
        #expect(result?.tokens(of: .remaining) == 700)
    }

    @Test func noSampleMeansNoFakeZeroSegments() {
        let composition = SessionInfoMath.composition(of: pressure(
            window: 1_000,
            used: 250,
            breakdown: nil,
        ))
        let result = try? #require(composition)
        #expect(result?.segments.map(\.kind) == [.unclassified, .remaining])
        #expect(result?.tokens(of: .unclassified) == 250)
        #expect(result?.tokens(of: .remaining) == 750)
    }

    @Test func anUnknownOccupancyDrawsNoBar() {
        #expect(SessionInfoMath.composition(of: nil) == nil)
        #expect(SessionInfoMath.composition(of: pressure(window: 0, used: 10, breakdown: nil)) == nil)
        let unknownUsed = ContextPressure(
            window: 1_000,
            pressureTokens: nil,
            projectedTokens: nil,
            percent: 20,
            breakdown: nil,
        )
        #expect(SessionInfoMath.composition(of: unknownUsed) == nil)
    }

    @Test func usedIsClampedToTheWindowBeforeDrawing() {
        let composition = SessionInfoMath.composition(of: pressure(
            window: 1_000,
            used: 4_000,
            breakdown: ContextBreakdown(systemTokens: 10, toolsTokens: 10, messageTokens: 10),
        ))
        let result = try? #require(composition)
        #expect(result?.used == 1_000)
        #expect(result?.tokens(of: .remaining) == nil)
        #expect((result?.fractionTotal ?? 0) <= 1.000_001)
    }

    // MARK: - Usage

    @Test func aMissingMeterIsUnknownEverywhere() {
        let totals = SessionInfoMath.totals(of: nil)
        #expect(totals.uncachedInput == nil)
        #expect(totals.total == nil)
        #expect(totals.inconsistent == false)
        #expect(totals.isEmpty)
    }

    @Test func aConsistentMeterTotalsBilledInputPlusOutput() {
        let usage = TokenUsage(
            uncachedInputTokens: 100,
            outputTokens: 40,
            cacheReadTokens: 1_000,
            cacheWriteTokens: 200,
            billedInputTokens: 1_300,
        )
        let totals = SessionInfoMath.totals(of: usage)
        #expect(totals.inconsistent == false)
        #expect(totals.total == 1_340)
    }

    @Test func aBilledInputThatDisagreesWithItsPartsHasNoTotal() {
        let usage = TokenUsage(
            uncachedInputTokens: 100,
            outputTokens: 40,
            cacheReadTokens: 1_000,
            cacheWriteTokens: 200,
            billedInputTokens: 9_999,
        )
        let totals = SessionInfoMath.totals(of: usage)
        #expect(totals.inconsistent == true)
        #expect(totals.total == nil)
        // The parts are still shown: the operator asked for them, and they are
        // what the host said.
        #expect(totals.uncachedInput == 100)
    }

    @Test func anOverflowingSumHasNoTotal() {
        let usage = TokenUsage(
            uncachedInputTokens: Int.max,
            outputTokens: Int.max,
            cacheReadTokens: 0,
            cacheWriteTokens: 0,
            billedInputTokens: Int.max,
        )
        let totals = SessionInfoMath.totals(of: usage)
        #expect(totals.inconsistent == true)
        #expect(totals.total == nil)
    }

    @Test func aRealZeroIsShownAsZero() {
        let usage = TokenUsage(
            uncachedInputTokens: 0,
            outputTokens: 0,
            cacheReadTokens: 0,
            cacheWriteTokens: 0,
            billedInputTokens: 0,
        )
        let totals = SessionInfoMath.totals(of: usage)
        #expect(totals.uncachedInput == 0)
        #expect(totals.total == 0)
        #expect(totals.inconsistent == false)
    }

    // MARK: - Fallbacks

    @Test func theRegistryNameWinsOverTheDirectoryName() {
        #expect(SessionInfoResolver.workspace(registryTitle: "DSH-Mizar", cwd: "/tmp/other") == "DSH-Mizar")
        #expect(SessionInfoResolver.workspace(registryTitle: nil, cwd: "/Users/x/Project") == "Project")
        #expect(SessionInfoResolver.workspace(registryTitle: "", cwd: nil) == nil)
    }

    @Test func theRowTitleWinsAndAnEmptyTitleIsNotAName() {
        #expect(SessionInfoResolver.sessionTitle(
            rowTitle: "Row",
            knownTitle: "Known",
            frameTitle: "Frame",
        ) == "Row")
        #expect(SessionInfoResolver.sessionTitle(
            rowTitle: nil,
            knownTitle: "Known",
            frameTitle: "Frame",
        ) == "Known")
        #expect(SessionInfoResolver.sessionTitle(
            rowTitle: "",
            knownTitle: "",
            frameTitle: "Frame",
        ) == "Frame")
        #expect(SessionInfoResolver.sessionTitle(rowTitle: nil, knownTitle: nil, frameTitle: nil) == nil)
    }

    @Test func aRunningConversationNamesTheModelItIsActuallyUsing() {
        let pair = ModelSelectionPair(
            lastUsed: ModelSelection(provider: "p", model: "used"),
            next: ModelSelection(provider: "p", model: "next"),
        )
        #expect(SessionInfoResolver.model(
            isRunning: true,
            chosen: "chosen",
            reported: pair,
            rowModel: "row",
        ) == "used")
        #expect(SessionInfoResolver.model(
            isRunning: false,
            chosen: "chosen",
            reported: pair,
            rowModel: "row",
        ) == "chosen")
    }

    @Test func anIdleConversationPrefersTheAgreedChangeToTheLastUsedModel() {
        let pair = ModelSelectionPair(
            lastUsed: ModelSelection(provider: "p", model: "used"),
            next: ModelSelection(provider: "p", model: "next"),
        )
        #expect(SessionInfoResolver.model(
            isRunning: false,
            chosen: nil,
            reported: pair,
            rowModel: "row",
        ) == "next")
        #expect(SessionInfoResolver.model(
            isRunning: false,
            chosen: nil,
            reported: ModelSelectionPair(lastUsed: ModelSelection(provider: "p", model: "used")),
            rowModel: "row",
        ) == "used")
        #expect(SessionInfoResolver.model(
            isRunning: false,
            chosen: nil,
            reported: nil,
            rowModel: "row",
        ) == "row")
        #expect(SessionInfoResolver.model(
            isRunning: true,
            chosen: "",
            reported: nil,
            rowModel: nil,
        ) == nil)
    }

    @Test func anApprovalForThisSessionOutranksRunning() {
        #expect(SessionInfoResolver.status(
            awaitingApproval: true,
            isRunning: true,
            lastTurn: nil,
            hasEvidence: true,
        ) == .awaitingApproval)
    }

    @Test func aRunningRowIsReplying() {
        #expect(SessionInfoResolver.status(
            awaitingApproval: false,
            isRunning: true,
            lastTurn: nil,
            hasEvidence: true,
        ) == .replying)
    }

    @Test func aRecordedSuccessfulEndIsCompleted() {
        let turn = completedTurn(endSeq: 42, endInferred: false, reason: "completed")
        #expect(SessionInfoResolver.status(
            awaitingApproval: false,
            isRunning: false,
            lastTurn: turn,
            hasEvidence: true,
        ) == .completed)
    }

    @Test func anInferredOrUnrecordedEndIsNotCompleted() {
        // The log never said how the turn ended: the page must not claim it
        // finished successfully.
        let inferred = completedTurn(endSeq: nil, endInferred: true, reason: "completed")
        #expect(SessionInfoResolver.status(
            awaitingApproval: false,
            isRunning: false,
            lastTurn: inferred,
            hasEvidence: true,
        ) == .idle)
        let failed = completedTurn(endSeq: 42, endInferred: false, reason: "error")
        #expect(SessionInfoResolver.status(
            awaitingApproval: false,
            isRunning: false,
            lastTurn: failed,
            hasEvidence: true,
        ) == .idle)
    }

    @Test func noEvidenceIsUnknownRatherThanIdle() {
        #expect(SessionInfoResolver.status(
            awaitingApproval: false,
            isRunning: false,
            lastTurn: nil,
            hasEvidence: false,
        ) == .unknown)
    }

    private func completedTurn(endSeq: Int?, endInferred: Bool?, reason: String) -> ConversationTurn {
        ConversationTurn(
            turn: 1,
            prompts: [],
            steps: [],
            startedAt: Date(timeIntervalSince1970: 1_000),
            endedAt: Date(timeIntervalSince1970: 1_010),
            endedReason: reason,
            firstSeq: 1,
            endInferred: endInferred,
            endSeq: endSeq,
        )
    }

    // MARK: - Formatting

    @Test func compactFiguresAreSpelledInTheOperatorsLocale() {
        let english = SessionInfoFormat.compactTokens(6_900_000, locale: Locale(identifier: "en_US"))
        #expect(english.contains("M"))
        let chinese = SessionInfoFormat.compactTokens(6_900_000, locale: Locale(identifier: "zh_Hans_CN"))
        #expect(chinese != english)
        let plain = SessionInfoFormat.fullTokens(1_234, locale: Locale(identifier: "en_US"))
        #expect(plain == "1,234")
    }
}
