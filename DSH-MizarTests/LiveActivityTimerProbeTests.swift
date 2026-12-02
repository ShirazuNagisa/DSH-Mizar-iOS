//
//  LiveActivityTimerProbeTests.swift
//  DSH-MizarTests
//
//  A host probe for the compact clock's width, run on a simulator rather than
//  inside WidgetKit.
//
//  What it can prove: that the width the leaf reserves for each tier, measured
//  with the widget's own font and type size, is at least as wide as the value
//  the card will be showing on the other side of the boundary -- so a crossing
//  does not lose a digit to the reserved box.
//
//  What it cannot prove: that the WidgetKit host re-measures, or widens the
//  system capsule, after the archive. That question is answered on a physical
//  device (see the handoff's §1.7), and this file deliberately does not claim it.
//

import MizarKit
import Testing
import UIKit

@Suite("Compact clock width probe")
struct LiveActivityTimerProbeTests {
    /// The widget's own measurement: caption, monospaced digits, semibold.
    private func width(of text: String, size: CGFloat = 12) -> CGFloat {
        let font = UIFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold)
        return ((text as NSString).size(withAttributes: [.font: font]).width * 10).rounded() / 10
    }

    @Test func theReservedWidthGrowsWithTheTiersDigits() {
        let widths = LiveActivityClockTier.allCases.map { width(of: $0.widestSample()) }
        // A wider sample must reserve a wider box, or the tier does not buy
        // anything: the whole mechanism is "reserve what the next digits need".
        #expect(widths == widths.sorted())
        #expect(widths.first! > 0)
        // The tier boundaries are where the digits grow, so they must grow the
        // box too -- minutes to two-digit minutes, hours, two-digit hours.
        #expect(widths[0] < widths[1])
        #expect(widths[1] < widths[2])
        #expect(widths[2] < widths[3])
    }

    @Test func everyBoundaryFitsTheWidthItsTierReserves() {
        // The three crossings the design names, measured as the system draws
        // them: the value at the boundary against the width reserved just before
        // it, plus the design's 6 pt inset.
        let crossings: [(before: String, after: String, tier: LiveActivityClockTier)] = [
            ("9:59", "10:00", .hour),
            ("59:59", "1:00:00", .hours),
            ("9:59:59", "10:00:00", .manyHours),
        ]
        for crossing in crossings {
            let reserved = width(of: crossing.tier.widestSample()) + 6
            let needed = width(of: crossing.after)
            #expect(
                reserved >= needed,
                "\(crossing.before) -> \(crossing.after) reserves \(reserved) pt but needs \(needed) pt",
            )
            // And the boundary is actually inside the tier the clock is in when
            // it happens, so the reservation is the one in force.
            #expect(LiveActivityClockTier.at(seconds(for: crossing.after)) == crossing.tier
                || LiveActivityClockTier.at(seconds(for: crossing.after) - 1) == crossing.tier)
        }
    }

    /// Seconds after the turn began at which the clock shows `value`.
    private func seconds(for value: String) -> TimeInterval {
        let parts = value.split(separator: ":").compactMap { Int($0) }
        switch parts.count {
        case 2: return TimeInterval(parts[0] * 60 + parts[1])
        case 3: return TimeInterval(parts[0] * 3_600 + parts[1] * 60 + parts[2])
        default: return 0
        }
    }

    @Test func aDigitChangeIsWiderThanTheSameShape() {
        // The premise of the whole fix: the system clock's intrinsic width moves
        // when a digit appears. Without this, the reservation would be pointless.
        #expect(width(of: "10:00") > width(of: "9:59"))
        #expect(width(of: "1:00:00") > width(of: "59:59"))
        #expect(width(of: "10:00:00") > width(of: "9:59:59"))
    }

}
