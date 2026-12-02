//
//  LiveActivityClock.swift
//  MizarKit
//
//  The compact island's clock: which digit tier it is in, and how wide that
//  tier's widest value is.
//
//  The measurement itself needs UIKit (a font), so it lives in the widget. What
//  lives here is the part that decides *what* to measure, because that part is
//  arithmetic and the arithmetic is what has to be proven:
//
//    * the tier boundaries (`9:59 -> 10:00`, `59:59 -> 1:00:00`,
//      `9:59:59 -> 10:00:00`),
//    * the early rollover window, so a card archived just before a boundary
//      already reserves the next one's digits,
//    * and, per tier, a sample value whose **digits and separators cover every
//      value the tier can reach** -- which is the invariant the unit test
//      pins. A tier that reserved fewer digits than it could display is
//      exactly the "10:00" that gets clipped.
//
//  The system's `.timer` text keeps ticking after the widget is archived, and
//  WidgetKit cannot run this layout again. So the reserved width has to be an
//  upper bound chosen *before* the crossing: that is why the sample is the
//  tier's widest value and why the last two minutes use the next tier.
//

import Foundation

/// How many digit groups the compact clock can be showing.
public enum LiveActivityClockTier: String, Sendable, CaseIterable, Equatable {
    /// `0:00` through `9:59` -- minutes and seconds.
    case minutes
    /// `10:00` through `59:59` -- two-digit minutes.
    case hour
    /// `1:00:00` through `9:59:59` -- an hours field.
    case hours
    /// `10:00:00` and up -- a two-digit hours field.
    case manyHours

    /// How close to a boundary the next tier is used.
    ///
    /// The card is archived with one width and then crosses the boundary on the
    /// system's own clock. Reserving the next tier's digits a little early is
    /// what makes that crossing fit; two minutes is the window the leaf has
    /// always used, and the widths it costs are one glyph.
    public static let rolloverLead: TimeInterval = 120

    /// The tier a card showing `elapsed` seconds belongs in.
    ///
    /// - Parameter elapsed: seconds since the turn began, never negative.
    /// - Returns: the tier whose width the clock should reserve.
    public static func at(_ elapsed: TimeInterval) -> LiveActivityClockTier {
        let elapsed = max(0, elapsed)
        if elapsed < 600 {
            if 600 - elapsed <= rolloverLead { return .hour }
            return .minutes
        }
        if elapsed < 3_600 {
            if 3_600 - elapsed <= rolloverLead { return .hours }
            return .hour
        }
        if elapsed < 36_000 {
            if 36_000 - elapsed <= rolloverLead { return .manyHours }
            return .hours
        }
        return .manyHours
    }

    /// The widest value this tier can draw, in the phone's own numerals.
    ///
    /// - Parameter locale: the locale whose digits and separators to use. The
    ///   system timer follows the locale, so a measurement has to as well.
    /// - Returns: the sample to measure.
    public func widestSample(locale: Locale = .current) -> String {
        let colon = ":"
        switch self {
        case .minutes:
            return LiveActivityClockFormat.digits(9, width: 1, locale: locale) + colon
                + LiveActivityClockFormat.digits(59, width: 2, locale: locale)
        case .hour:
            return LiveActivityClockFormat.digits(59, width: 2, locale: locale) + colon
                + LiveActivityClockFormat.digits(59, width: 2, locale: locale)
        case .hours:
            return LiveActivityClockFormat.digits(9, width: 1, locale: locale) + colon
                + LiveActivityClockFormat.digits(59, width: 2, locale: locale) + colon
                + LiveActivityClockFormat.digits(59, width: 2, locale: locale)
        case .manyHours:
            return LiveActivityClockFormat.digits(99, width: 2, locale: locale) + colon
                + LiveActivityClockFormat.digits(59, width: 2, locale: locale) + colon
                + LiveActivityClockFormat.digits(59, width: 2, locale: locale)
        }
    }

    /// The value a card shows the instant it enters the next tier.
    ///
    /// This is what the reserved width has to fit: the boundary is the one
    /// moment the digits grow without a layout pass.
    ///
    /// - Returns: the first value of the next tier, or `nil` for the last tier.
    public var nextTierBoundary: String? {
        switch self {
        case .minutes: return "10:00"
        case .hour: return "1:00:00"
        case .hours: return "10:00:00"
        case .manyHours: return nil
        }
    }

    /// How many digit characters a string holds.
    ///
    /// The clock's font is monospaced-digit, so digits are what the width is
    /// made of; separators are counted separately because they are narrower and
    /// never change count.
    static func digitCount(_ value: String) -> Int {
        value.unicodeScalars.filter { CharacterSet.decimalDigits.contains($0) }.count
    }

    /// The sample's digit count. See ``digitCount(_:)``.
    public var sampleDigitCount: Int { Self.digitCount(widestSample()) }
}

/// Formats a number the way the system timer does: locale digits, no grouping,
/// a fixed minimum width.
public enum LiveActivityClockFormat {
    /// - Parameters:
    ///   - value: the number.
    ///   - width: the fewest digits to print.
    ///   - locale: the locale whose numerals to use.
    /// - Returns: the string.
    public static func digits(_ value: Int, width: Int, locale: Locale = .current) -> String {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.minimumIntegerDigits = width
        formatter.maximumFractionDigits = 0
        return formatter.string(from: NSNumber(value: value))
            ?? String(format: "%0\(width)d", value)
    }
}
