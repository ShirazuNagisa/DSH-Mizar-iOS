//
//  AppleComposerMetrics.swift
//  DSH-Mizar
//
//  The numbers the Apple Design composer is built from, and nothing that draws
//  glass. Layout tests and the geometry plate both read this file, so a change
//  to the 44pt rail or the concentric send circle fails in one place.
//

import SwiftUI

/// Which composer a screen draws. Production reads ``ComposerStyle`` from
/// `AppStorage`; tests inject this so a simulator that already stored Classic
/// cannot flip a height assertion.
struct ComposerStyleOverrideKey: EnvironmentKey {
    static let defaultValue: ComposerStyle? = nil
}

extension EnvironmentValues {
    var composerStyleOverride: ComposerStyle? {
        get { self[ComposerStyleOverrideKey.self] }
        set { self[ComposerStyleOverrideKey.self] = newValue }
    }
}

/// The Apple Design composer's fixed sizes.
///
/// Resting height is the 44pt island plus the 6pt bottom inset. The send
/// circle is concentric with the capsule corner: corner 22, inset 5, so the
/// circle's own radius is 17 and its diameter is 34. That inset is from the
/// right and the bottom, so a taller capsule does not move the circle.
enum AppleComposerMetrics {
    static let island: CGFloat = 44
    /// Breathing room between the capsule glass and the editor viewport.
    static let fieldVerticalInset: CGFloat = 10
    static let islandGap: CGFloat = 8
    static let horizontalMargin: CGFloat = 12
    static let bottomPadding: CGFloat = 6
    static let capsuleCorner: CGFloat = 22
    static let sendDiameter: CGFloat = 34
    static let sendInset: CGFloat = 5
    static let railHeight: CGFloat = 32
    static let railGap: CGFloat = 8
    static let railSpacing: CGFloat = 6
    static let cardRadius: CGFloat = 28
    static let listInset: CGFloat = 6
    static let formInset: CGFloat = 16
    static let quietMark: CGFloat = 18
    static let dictationCorner: CGFloat = 22
    static let attachmentGap: CGFloat = 6
    static let cardGap: CGFloat = 8
    static let cardMargin: CGFloat = 12
    // Media gallery inside the Apple Design capsule.
    static let mediaImageRowHeight: CGFloat = 152
    static let mediaFileOnlyRowHeight: CGFloat = 80
    static let mediaInset: CGFloat = 7
    static let mediaCornerRadius: CGFloat = Theme.concentric(capsuleCorner, inset: mediaInset)
    static let mediaSpacing: CGFloat = 8
    static let mediaDividerVerticalGap: CGFloat = 6
    /// A file card beside images matches the image row's 152pt height.
    static let mediaFileCardVerticalWidth: CGFloat = 116
    /// A file-only row is 80pt tall, so its card is wider than tall.
    static let mediaFileCardHorizontalWidth: CGFloat = 196
    /// A context ring appears beside send only from this occupancy up.
    static let quietContextPercent = 75
    /// Only full access counts as the resting high-risk hint.
    static let highRiskPermission = "danger-full-access"

    /// Only a high context occupancy shows a mark inside the capsule; the
    /// permission state has its own rail control and no resting icon.
    static func quietMark(contextPercent: Int?, permission: String?) -> AppleQuietMark {
        if (contextPercent ?? 0) >= quietContextPercent { return .context }
        return .hidden
    }
    /// 44pt island + 6pt bottom inset. The parent owns the home indicator.
    static let restingHeight: CGFloat = island + bottomPadding

    static var listRadius: CGFloat { Theme.concentric(cardRadius, inset: listInset) }
    static var formRadius: CGFloat { Theme.concentric(cardRadius, inset: formInset) }

    /// The media row's height: image rows are 152pt, file-only rows 80pt.
    static func mediaRowHeight(hasImage: Bool) -> CGFloat {
        hasImage ? mediaImageRowHeight : mediaFileOnlyRowHeight
    }

    /// An image card's width at the current row height, clamped so a very wide
    /// image leaves a sliver of the next card visible and a very tall one stays
    /// tappable.
    static func mediaImageWidth(aspectRatio: CGFloat, visibleWidth: CGFloat) -> CGFloat {
        let ratio = aspectRatio.isFinite && aspectRatio > 0 ? aspectRatio : 1
        let ideal = mediaImageRowHeight * ratio
        let maximum = max(120, visibleWidth * 0.84)
        return min(max(ideal, 64), maximum)
    }

    /// The tallest the Apple Design capsule may grow. With the keyboard up it
    /// leaves most of the conversation visible; at rest it may take more.
    static func maxCapsuleHeight(availableHeight: CGFloat, keyboardVisible: Bool) -> CGFloat {
        let height = availableHeight.isFinite ? max(0, availableHeight) : 0
        let fraction: CGFloat = keyboardVisible ? 0.58 : 0.70
        return max(160, height * fraction)
    }

    /// The send circle, bottom-trailing inside a capsule of `bounds`.
    static func sendFrame(in bounds: CGRect) -> CGRect {
        CGRect(
            x: bounds.maxX - sendInset - sendDiameter,
            y: bounds.maxY - sendInset - sendDiameter,
            width: sendDiameter,
            height: sendDiameter,
        )
    }

    static func preferredCardWidth(_ card: AppleComposerCard) -> CGFloat {
        switch card {
        case .commands: 300
        case .model: 320
        case .context: 280
        case .permission: 300
        case .enhance: 300
        }
    }

    /// A card growing up from `anchor`, clamped inside `container`.
    ///
    /// `height` is the card's measured height. The bottom edge sits `cardGap`
    /// above the anchor. Leading cards share the anchor's leading edge;
    /// trailing cards share its trailing edge.
    static func cardFrame(
        anchor: CGRect,
        container: CGRect,
        safeTop: CGFloat,
        preferredWidth: CGFloat,
        height: CGFloat,
        alignsLeading: Bool,
    ) -> CGRect {
        let width = min(preferredWidth, max(160, container.width - cardMargin * 2))
        let available = max(80, anchor.maxY - (container.minY + safeTop + 8))
        let usedHeight = min(max(height, 80), available)
        var x = alignsLeading ? anchor.minX : anchor.maxX - width
        let minX = container.minX + cardMargin
        let maxX = container.maxX - cardMargin - width
        x = min(max(x, minX), max(minX, maxX))
        var y = anchor.maxY - usedHeight
        let minY = container.minY + safeTop + 8
        if y < minY { y = minY }
        return CGRect(x: x, y: y, width: width, height: usedHeight)
    }
}

/// Which morph card is open. One at a time.
enum AppleQuietMark: Equatable, Sendable {
    case hidden
    case context
    case permission
}

enum AppleComposerCard: Hashable, Sendable {
    case commands
    case model
    case context
    case permission
    case enhance

    var glassID: String {
        switch self {
        case .commands: "apple.commands"
        case .model: "apple.model"
        case .context: "apple.context"
        case .permission: "apple.permission"
        case .enhance: "apple.enhance"
        }
    }

    /// Only the left-hand `+` card grows from the leading edge. The rail's
    /// model, context, permission and enhance cards all sit on the right and
    /// grow up from their trailing edge.
    var alignsLeading: Bool { self == .commands }

    /// The rail cards leave with the keyboard. The `+` card does not: the
    /// button that owns it is still on screen.
    var livesOnRail: Bool { self != .commands }
}

/// What the one round button means. Shared so the chrome and a snapshot can
/// draw it without the composer's state machine.
enum AppleComposerSendMode: Equatable, Sendable {
    case idle
    case send
    case stop
}

/// A solid drawing of the resting, focused, and expanded geometry.
///
/// Glass and the text view rasterise differently every run. This plate is the
/// snapshot: the same rects the metrics promise, in flat color.
struct AppleComposerGeometryPlate: View {
    enum Mode: Sendable {
        case resting
        case focused
        case expanded
    }

    var mode: Mode

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let rowHeight = mode == .expanded ? max(AppleComposerMetrics.island, height - topReserve - AppleComposerMetrics.bottomPadding) : AppleComposerMetrics.island
            let rowY = height - AppleComposerMetrics.bottomPadding - rowHeight
            let plus = CGRect(
                x: AppleComposerMetrics.horizontalMargin,
                y: rowY + rowHeight - AppleComposerMetrics.island,
                width: AppleComposerMetrics.island,
                height: AppleComposerMetrics.island,
            )
            let capsuleX = plus.maxX + AppleComposerMetrics.islandGap
            let capsule = CGRect(
                x: capsuleX,
                y: rowY,
                width: width - AppleComposerMetrics.horizontalMargin - capsuleX,
                height: rowHeight,
            )
            let send = AppleComposerMetrics.sendFrame(in: capsule)
            ZStack(alignment: .topLeading) {
                if mode != .resting {
                    Capsule()
                        .fill(Color(white: 0.78))
                        .frame(width: width - AppleComposerMetrics.horizontalMargin * 2, height: AppleComposerMetrics.railHeight)
                        .offset(x: AppleComposerMetrics.horizontalMargin, y: rowY - AppleComposerMetrics.railGap - AppleComposerMetrics.railHeight)
                }
                Circle()
                    .fill(Color(white: 0.62))
                    .frame(width: plus.width, height: plus.height)
                    .offset(x: plus.minX, y: plus.minY)
                RoundedRectangle(cornerRadius: AppleComposerMetrics.capsuleCorner, style: .continuous)
                    .fill(Color(white: 0.86))
                    .frame(width: capsule.width, height: capsule.height)
                    .offset(x: capsule.minX, y: capsule.minY)
                Circle()
                    .fill(Color.black)
                    .frame(width: send.width, height: send.height)
                    .offset(x: send.minX, y: send.minY)
            }
        }
    }

    private var topReserve: CGFloat {
        mode == .resting ? 0 : AppleComposerMetrics.railHeight + AppleComposerMetrics.railGap
    }
}
