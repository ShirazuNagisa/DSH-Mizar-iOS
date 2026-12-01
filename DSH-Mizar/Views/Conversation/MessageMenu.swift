//
//  MessageMenu.swift
//  DSH-Mizar
//
//  The menu a held message opens: the bubble shrinks and steps aside, the screen
//  dims behind it, and four things can be done with the words -- copy them, put
//  them back in the field, select them in place, or share them.
//
//  The lift is arithmetic, not animation: where the bubble goes and how far it
//  shrinks is worked out once from its frame and the room the screen has, so the
//  menu and the copy land inside the container whatever the message's height.
//  That is why ``MessageMenuLayout`` is pure and tested without a screen.
//

import SwiftUI
import UIKit

// MARK: - What the menu is about

/// One held message, and where it was when it was held.
struct MessageMenuRequest: Equatable, Identifiable {
    let id: String
    let text: String
    /// When the message was said, so the menu can date itself.
    let at: Date
    let frame: CGRect
}

/// What a bubble may ask of the screen that hosts the menu.
///
/// A value in the environment rather than a callback threaded through the rows:
/// every user bubble reads it, and the rows are rebuilt while the page settles.
/// The closures are main-actor on purpose: they write the screen's own state,
/// and an environment default has to be safe to share.
struct MessageMenuPresenter {
    var open: (@MainActor (MessageMenuRequest) -> Void) = { _ in }
    var select: (@MainActor (String) -> Void) = { _ in }
}

// MARK: - Environment

/// How a bubble opens the menu, injected by the screen.
private struct MessageMenuPresenterKey: EnvironmentKey {
    static let defaultValue = MessageMenuPresenter()
}

/// The message whose menu is open, so its bubble can hide under the copy.
private struct MessageMenuActiveIdKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

/// The message being selected in place, if one is.
private struct SelectingMessageIdKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

/// Called when the operator is finished selecting.
private struct EndMessageSelectionKey: EnvironmentKey {
    static let defaultValue: @MainActor () -> Void = {}
}

extension EnvironmentValues {
    /// How a bubble opens the menu, injected by the screen.
    var messageMenuPresenter: MessageMenuPresenter {
        get { self[MessageMenuPresenterKey.self] }
        set { self[MessageMenuPresenterKey.self] = newValue }
    }

    /// The message whose menu is open, so its bubble can hide under the copy.
    var messageMenuActiveId: String? {
        get { self[MessageMenuActiveIdKey.self] }
        set { self[MessageMenuActiveIdKey.self] = newValue }
    }

    /// The message being selected in place, if one is.
    var selectingMessageId: String? {
        get { self[SelectingMessageIdKey.self] }
        set { self[SelectingMessageIdKey.self] = newValue }
    }

    /// Called when the operator is finished selecting.
    var endMessageSelection: @MainActor () -> Void {
        get { self[EndMessageSelectionKey.self] }
        set { self[EndMessageSelectionKey.self] = newValue }
    }
}

/// Where a bubble was last laid out, read once when it is held.
///
/// Not `@Observable` on purpose: a frame is written on every layout pass, and
/// nothing needs to redraw when it changes -- the same reasoning as
/// ``FlightFrames``.
final class MessageFrameBox {
    var frame: CGRect = .zero
}

// MARK: - Where everything goes

/// Which side of the bubble the menu sits on.
enum MessageMenuPlacement: Equatable {
    case above
    case below
}

/// Where the lifted bubble and its menu go, worked out once from the bubble's
/// frame and the room the screen has. Pure, so the arithmetic is tested
/// without a screen.
struct MessageMenuLayout: Equatable {
    var bubbleOrigin: CGPoint
    var scale: CGFloat
    var menuOrigin: CGPoint
    var placement: MessageMenuPlacement

    // MARK: The card's own measurements

    /// The card's width. Everything below is laid out inside it.
    static let menuWidth: CGFloat = 248
    /// The card's continuous corner, matched by its glass.
    static let menuCornerRadius: CGFloat = 26
    /// Above the timestamp.
    static let timestampTop: CGFloat = 10
    /// The timestamp's own line box: the .caption type sits at its top, the
    /// extra room is the breath between it and the first action.
    static let timestampHeight: CGFloat = 26
    /// Below the timestamp.
    static let timestampBottom: CGFloat = 6
    /// One action.
    static let rowHeight: CGFloat = 38
    /// The row's leading inset.
    static let rowLeading: CGFloat = 22
    /// The row's trailing inset.
    static let rowTrailing: CGFloat = 16

    /// 10 + 26 + 6 + 4 x 38 = 194.
    static let menuSize = CGSize(
        width: menuWidth,
        height: timestampTop + timestampHeight + timestampBottom + 4 * rowHeight,
    )

    // MARK: The lift

    /// How far the held bubble shrinks. Fixed rather than "as much as fits":
    /// the copy is meant to read as a small echo of the message, not as the
    /// message with a menu next to it.
    static let liftedScale: CGFloat = 0.567
    static let gap: CGFloat = 8
    static let margin: CGFloat = 12
    static let sideMargin: CGFloat = 16
    static let minimumScale: CGFloat = 0.2

    /// - Parameters:
    ///   - source: the bubble's frame, in the container's coordinates.
    ///   - container: the area the menu may use.
    ///   - menu: the menu's size.
    static func place(
        source: CGRect,
        container: CGRect,
        menu: CGSize = menuSize,
    ) -> MessageMenuLayout {
        // The copy shrinks to 0.567, and further only when that still would not
        // leave room for the menu on a short screen.
        let room = container.height - 2 * margin - menu.height - gap
        let scale = min(liftedScale, max(minimumScale, room / max(source.height, 1)))
        let height = source.height * scale
        let width = source.width * scale
        // The trailing edge stays where it was: the bubble shrinks towards
        // the side it is anchored to, the way it was laid out.
        let x = source.maxX - width
        let desired = source.midY - height / 2

        func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
            min(max(value, low), max(low, high))
        }

        // Prefer above; take below only when the bubble's own position leaves
        // no room up there. The fallback keeps both on screen when neither
        // side has the whole menu's height to give.
        let roomAbove = source.minY - container.minY - margin
        let roomBelow = container.maxY - margin - source.maxY
        let placement: MessageMenuPlacement
        if roomAbove >= menu.height + gap {
            placement = .above
        } else if roomBelow >= menu.height + gap {
            placement = .below
        } else {
            placement = roomAbove >= roomBelow ? .above : .below
        }

        let aboveY = clamp(
            desired,
            container.minY + margin + menu.height + gap,
            container.maxY - margin - height,
        )
        let belowY = clamp(
            desired,
            container.minY + margin,
            container.maxY - margin - menu.height - gap - height,
        )
        let y = placement == .above ? aboveY : belowY

        let menuX = clamp(
            source.maxX - menu.width,
            container.minX + sideMargin,
            container.maxX - sideMargin - menu.width,
        )
        let menuY = placement == .above ? y - gap - menu.height : y + height + gap

        return MessageMenuLayout(
            bubbleOrigin: CGPoint(x: x, y: y),
            scale: scale,
            menuOrigin: CGPoint(x: menuX, y: menuY),
            placement: placement,
        )
    }
}

// MARK: - The timestamp

/// The menu's top line: the message's own time, said the way a person says it.
///
/// "今天 09:05", "昨天 22:26", and a date for anything older. The day words are
/// branched on the render locale rather than resolved through `String(localized:)`
/// so a snapshot pinned to en_US says "Today" even when the simulator runs in
/// Chinese; the rest is Foundation's own locale data.
enum MessageMenuTimestamp {
    static func text(
        for date: Date,
        now: Date = .now,
        calendar: Calendar = .current,
        locale: Locale = .current,
    ) -> String {
        let time = timeFormatter(locale).string(from: date)
        if calendar.isDate(date, inSameDayAs: now) {
            return "\(dayWord(today: true, locale: locale)) \(time)"
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "\(dayWord(today: false, locale: locale)) \(time)"
        }
        return "\(dateFormatter("MMMd", locale: locale).string(from: date)) \(time)"
    }

    /// The day word for the operator's language.
    ///
    /// Only the two languages the app ships are named; anything else gets the
    /// English words, which is also what the snapshot harness pins.
    static func dayWord(today: Bool, locale: Locale) -> String {
        if locale.language.languageCode?.identifier == "zh" {
            return today ? "今天" : "昨天"
        }
        return today ? "Today" : "Yesterday"
    }

    private static func timeFormatter(_ locale: Locale) -> DateFormatter {
        dateFormatter("Hm", locale: locale)
    }

    private static func dateFormatter(_ template: String, locale: Locale) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = .current
        formatter.dateFormat = DateFormatter.dateFormat(
            fromTemplate: template,
            options: 0,
            locale: locale,
        )
        return formatter
    }
}

// MARK: - The menu

/// The menu itself: a timestamp and four actions on one sheet of glass. No
/// environment beyond the locale, so a snapshot can own it.
struct MessageMenuCard: View {
    /// The message's time.
    let date: Date
    /// What "today" is for the timestamp; injectable so a snapshot can pin it.
    var now: Date = .now
    let onCopy: () -> Void
    let onEdit: () -> Void
    let onSelect: () -> Void
    let onShare: () -> Void

    @Environment(\.locale) private var locale

    var body: some View {
        VStack(spacing: 0) {
            Text(verbatim: MessageMenuTimestamp.text(for: date, now: now, locale: locale))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: MessageMenuLayout.timestampHeight, alignment: .leading)
                .padding(.leading, MessageMenuLayout.rowLeading)
                .padding(.top, MessageMenuLayout.timestampTop)
                .padding(.bottom, MessageMenuLayout.timestampBottom)
                .accessibilityIdentifier("message.menu.timestamp")

            row(
                symbol: "doc.on.doc",
                title: Text("Copy"),
                identifier: "message.menu.copy",
                action: onCopy,
            )
            row(
                symbol: "pencil",
                title: Text("Edit"),
                identifier: "message.menu.edit",
                action: onEdit,
            )
            row(
                symbol: "text.cursor",
                title: Text("Select Text"),
                identifier: "message.menu.select",
                action: onSelect,
            )
            row(
                symbol: "square.and.arrow.up",
                title: Text("Share Prompt"),
                identifier: "message.menu.share",
                action: onShare,
            )
        }
        .frame(width: MessageMenuLayout.menuWidth)
        .glassEffect(
            .regular,
            in: RoundedRectangle(
                cornerRadius: MessageMenuLayout.menuCornerRadius,
                style: .continuous,
            ),
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Message actions"))
        .accessibilityIdentifier("message.menu")
    }

    private func row(
        symbol: String,
        title: Text,
        identifier: String,
        action: @escaping () -> Void,
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: .regular))
                    .frame(width: 24, height: 24)
                title
                    .font(.body)
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
            }
            .padding(.leading, MessageMenuLayout.rowLeading)
            .padding(.trailing, MessageMenuLayout.rowTrailing)
            .frame(height: MessageMenuLayout.rowHeight)
            .contentShape(.rect)
        }
        .buttonStyle(.pressable(scale: 0.98, dims: true))
        .accessibilityIdentifier(identifier)
    }
}

// MARK: - The overlay

/// The dim, the lifted copy of the bubble, and the menu.
struct MessageMenuOverlay: View {
    let request: MessageMenuRequest
    let onCopy: () -> Void
    let onEdit: () -> Void
    let onSelect: () -> Void
    let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var presented = false

    var body: some View {
        GeometryReader { geo in
            let layout = MessageMenuLayout.place(
                source: request.frame,
                container: CGRect(origin: .zero, size: geo.size),
            )
            ZStack(alignment: .topLeading) {
                Theme.scrim
                    .ignoresSafeArea()
                    .opacity(presented ? 1 : 0)
                    .contentShape(.rect)
                    .onTapGesture { dismiss(then: onDismiss) }

                // The bubble, lifted and shrunk. It is the same look the
                // conversation draws, so the eye reads one bubble moving rather
                // than two bubbles. Reduce Motion keeps it where it was and lets
                // the dim and the menu fade in on their own.
                SentBubbleBody(text: request.text)
                    .frame(width: request.frame.width, height: request.frame.height)
                    .scaleEffect(
                        presented && !reduceMotion ? layout.scale : 1,
                        anchor: .topLeading,
                    )
                    .offset(
                        x: presented && !reduceMotion ? layout.bubbleOrigin.x : request.frame.minX,
                        y: presented && !reduceMotion ? layout.bubbleOrigin.y : request.frame.minY,
                    )
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                if presented {
                    MessageMenuCard(
                        date: request.at,
                        onCopy: {
                            UIPasteboard.general.string = request.text
                            dismiss(then: onCopy)
                        },
                        onEdit: { dismiss(then: onEdit) },
                        onSelect: { dismiss(then: onSelect) },
                        onShare: {
                            dismiss(then: { MessageMenuShare.present(text: request.text) })
                        },
                    )
                    .offset(x: layout.menuOrigin.x, y: layout.menuOrigin.y)
                    .transition(
                        .messageMenu(
                            anchor: layout.placement == .above ? .bottomTrailing : .topTrailing,
                        ),
                    )
                }
            }
        }
        .onAppear {
            withMizarAnimation(.mizarMorphIn) { presented = true }
        }
    }

    private func dismiss(then: @escaping () -> Void) {
        withAnimation(Motion.pick(.mizarMorphOut)) {
            presented = false
        } completion: {
            then()
        }
    }
}

// MARK: - Sharing

/// The system share sheet for a held prompt.
///
/// Presented from UIKit rather than as a SwiftUI sheet: the overlay is torn
/// down the moment the action is chosen, and a sheet owned by it would leave
/// with it.
enum MessageMenuShare {
    @MainActor
    static func present(text: String) {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })
            ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
            let root = (scene.windows.first(where: \.isKeyWindow) ?? scene.windows.first)?.rootViewController
        else { return }

        var presenter = root
        while let presented = presenter.presentedViewController {
            presenter = presented
        }

        let activity = UIActivityViewController(
            activityItems: [text],
            applicationActivities: nil,
        )
        if let popover = activity.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(
                x: presenter.view.bounds.midX,
                y: presenter.view.bounds.midY,
                width: 1,
                height: 1,
            )
            popover.permittedArrowDirections = []
        }
        presenter.present(activity, animated: true)
    }
}

// MARK: - Coming and going

/// The menu growing out of the bubble it belongs to.
struct MessageMenuTransition: Transition {
    var anchor: UnitPoint

    func body(content: Content, phase: TransitionPhase) -> some View {
        MessageMenuEffect(identity: phase.isIdentity, anchor: anchor) { content }
    }
}

private struct MessageMenuEffect<Wrapped: View>: View {
    let identity: Bool
    let anchor: UnitPoint
    @ViewBuilder var wrapped: Wrapped
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        wrapped
            .opacity(identity ? 1 : 0)
            .scaleEffect(identity || reduceMotion ? 1 : 0.6, anchor: anchor)
            .blur(radius: identity || reduceMotion ? 0 : 6)
    }
}

extension Transition where Self == MessageMenuTransition {
    static func messageMenu(anchor: UnitPoint) -> Self {
        MessageMenuTransition(anchor: anchor)
    }
}

#if DEBUG
/// The one-shot gate for `-mizarMessageMenuFixture`.
///
/// Every user bubble sees the launch argument; only the first one that has a
/// laid-out frame gets to open the menu, so a session with six prompts does not
/// open and close six menus.
@MainActor
enum DebugMessageMenuFixture {
    private static var opened = false

    static func claim() -> Bool {
        guard !opened else { return false }
        opened = true
        return true
    }
}
#endif
