//
//  FlightOverlay.swift
//  DSH-Mizar
//
//  A send, travelling.
//
//  When the operator sends, the words lift out of the field and fly up into the
//  place their bubble will take, turning from typed text into a sent message on
//  the way. It is the one moment in the app that is pure motion, and it earns
//  its place: it says "that went" at the instant of the tap, a round trip before
//  the host can say so.
//
//  It is honest about being a promise. The bubble it lands in is a stand-in --
//  hidden from VoiceOver and from anything reading the screen -- and it gives
//  way to the conversation's own copy the moment the host's record is read
//  back. If the host refuses the message, the stand-in goes and the text is
//  back in the field.
//

import MizarKit
import SwiftUI

/// How an optimistic Apple Design send is getting on.
enum OutgoingUploadState: Equatable, Sendable {
    /// Text-only send, or a send about to start uploading.
    case sending
    /// Aggregate upload progress, 0...1.
    case uploading(Double)
    /// The upload or prompt was refused; the reason sits beside the card.
    case failed(String)
}

/// What the composer hands the conversation at the instant of a send.
struct AppleSendLaunchPayload: Equatable {
    let id: UUID
    /// Display text, matching the host's placeholder for a media-only send.
    let text: String
    /// What the operator actually typed; empty for a media-only send.
    let rawUserText: String
    let drafts: [AttachmentDraft]
    let fromCapsule: CGRect
    let fromField: CGRect
    /// Composer preview cards, in `SessionDetailView.space`.
    let fromAttachmentFrames: [UUID: CGRect]

    /// Whether the send carries media and no words.
    var isMediaOnly: Bool {
        rawUserText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !drafts.isEmpty
    }

    /// Whether a composer preview card is still inside the capsule viewport.
    ///
    /// A very long draft can push an image above the capsule's top edge; that
    /// card has no source to fly from, so the media lands with its bubble instead.
    static func isVisibleInCapsule(_ rect: CGRect, capsule: CGRect) -> Bool {
        guard !rect.isNull, !capsule.isNull,
              rect.width > 0, rect.height > 0,
              capsule.width > 0, capsule.height > 0 else { return false }
        let overlap = rect.intersection(capsule)
        guard !overlap.isNull else { return false }
        return overlap.width > 0.5 && overlap.height > 0.5
            && overlap.width * overlap.height > 0.5
    }
}

/// A composer draft restored after a failed send returns to the field.
struct RestoredComposerDraft: Identifiable, Equatable {
    let id: UUID
    let text: String
    let drafts: [AttachmentDraft]
}

/// A failed Apple Design send described as a sentence for the card's bar.
struct AppleSendFailure: Error, Equatable {
    let message: String
}

/// A message sent and not yet read back.
struct OutgoingMessage: Identifiable, Equatable {
    var id: UUID
    var text: String
    /// The operator's own words; empty when the send was media-only.
    var rawUserText: String
    var drafts: [AttachmentDraft]
    var uploadState: OutgoingUploadState
    /// Retained so a retry uses the same delivery mode as the first attempt.
    var mode: PromptMode
    /// Whether the flight has arrived, so the stand-in can show.
    var landed: Bool

    init(
        id: UUID = UUID(),
        text: String,
        rawUserText: String? = nil,
        drafts: [AttachmentDraft] = [],
        uploadState: OutgoingUploadState = .sending,
        mode: PromptMode = .queue,
        landed: Bool = false,
    ) {
        self.id = id
        self.text = text
        self.rawUserText = rawUserText ?? text
        self.drafts = drafts
        self.uploadState = uploadState
        self.mode = mode
        self.landed = landed
    }

    var isMediaOnly: Bool {
        rawUserText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !drafts.isEmpty
    }
}

/// An Apple Design send travelling in-place from capsule to message.
struct AppleMorphFlight: Equatable {
    let id: UUID
    let text: String
    let rawUserText: String
    let drafts: [AttachmentDraft]
    let fromCapsule: CGRect
    let fromField: CGRect
    let fromAttachmentFrames: [UUID: CGRect]
    var toBubble: CGRect?
    var toMedia: CGRect?
    var progress: CGFloat = 0

    var isMediaOnly: Bool {
        rawUserText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !drafts.isEmpty
    }
}

/// Pure interpolation for the Apple Design morph, kept separate so it can be
/// tested without a host, a window, or a running clock.
enum AppleMorphFlightMath {
    /// The text layer's journey: straight from the capsule's visible text width
    /// to the landed bubble, with no parabolic arc.
    static func interpolatedTextFrame(
        fromField: CGRect,
        fromCapsule: CGRect,
        toBubble: CGRect,
        progress: CGFloat,
    ) -> CGRect {
        let p = min(max(progress, 0), 1)
        let start = textStartFrame(fromField: fromField, fromCapsule: fromCapsule, toBubble: toBubble)
        if p <= 0 { return start }
        if p >= 1 { return toBubble }
        return CGRect(
            x: start.minX + (toBubble.minX - start.minX) * p,
            y: start.minY + (toBubble.minY - start.minY) * p,
            width: start.width + (toBubble.width - start.width) * p,
            height: start.height + (toBubble.height - start.height) * p,
        )
    }

    /// The bubble's corner sweeps from the capsule's 22pt to the bubble's 20pt.
    static func interpolatedTextCornerRadius(progress: CGFloat) -> CGFloat {
        let p = min(max(progress, 0), 1)
        return 22 + (ConversationAppleMetrics.bubbleRadius - 22) * p
    }

    /// How blue the bubble is: quick fill during the first 35% of the morph.
    static func bubbleTintOpacity(progress: CGFloat) -> Double {
        let p = min(max(progress, 0), 1)
        let ramp = min(max(p / 0.35, 0), 1)
        let eased = ramp * ramp * (3 - 2 * ramp)
        return 0.15 + (1 - 0.15) * Double(eased)
    }

    /// How white the words are: cross-fade during the first 30% of the morph.
    static func whiteTextOpacity(progress: CGFloat) -> Double {
        let p = min(max(progress, 0), 1)
        let ramp = min(max(p / 0.30, 0), 1)
        return Double(ramp * ramp * (3 - 2 * ramp))
    }

    /// A media card's straight path from its composer frame to its landed frame.
    static func interpolatedMediaFrame(
        from: CGRect,
        to: CGRect,
        progress: CGFloat,
    ) -> CGRect {
        let p = min(max(progress, 0), 1)
        if p <= 0 { return from }
        if p >= 1 { return to }
        return CGRect(
            x: from.minX + (to.minX - from.minX) * p,
            y: from.minY + (to.minY - from.minY) * p,
            width: from.width + (to.width - from.width) * p,
            height: from.height + (to.height - from.height) * p,
        )
    }

    /// The pose of one card inside a multi-photo stack in flight.
    ///
    /// At progress 0 every card is upright and centred; at progress 1 each
    /// matches the resting `PhotoStackView` layer so the handoff is seamless.
    static func stackPose(index: Int, count: Int, progress: CGFloat) -> (angle: Double, offsetX: CGFloat, scale: CGFloat) {
        let p = min(max(progress, 0), 1)
        let visibleCount = min(max(count, 0), 4)
        guard visibleCount >= 2 else { return (0, 0, 1) }
        let clampedIndex = min(max(index, 0), visibleCount - 1)
        // Mirrors PhotoStackView.angles/offsets(for: .trailing).
        let angles: [Double] = [0, -4.5, 5.5, -7.5]
        let offsets: [CGFloat] = [0, -6, 5, -9]
        let scales: [CGFloat] = [1.0, 0.96, 0.92, 0.88]
        let targetAngle = angles[min(clampedIndex, angles.count - 1)]
        let targetOffset = offsets[min(clampedIndex, offsets.count - 1)]
        let targetScale = scales[min(clampedIndex, scales.count - 1)]
        if p <= 0 { return (0, 0, 1) }
        if p >= 1 { return (targetAngle, targetOffset, targetScale) }
        return (
            targetAngle * Double(p),
            targetOffset * p,
            1.0 + (targetScale - 1.0) * p,
        )
    }

    private static func textStartFrame(
        fromField: CGRect,
        fromCapsule: CGRect,
        toBubble: CGRect,
    ) -> CGRect {
        let capsule = fromCapsule.width > 0 && fromCapsule.height > 0 ? fromCapsule : fromField
        let field = fromField.width > 0 && fromField.height > 0 ? fromField : capsule
        let horizontalInset: CGFloat = 16
        let capsuleTextWidth = max(0, capsule.width - horizontalInset * 2)
        let width = max(1, min(field.width, capsuleTextWidth > 0 ? capsuleTextWidth : field.width))
        let height = field.height > 0 ? field.height : min(toBubble.height, 24)
        let x = field.minX >= capsule.minX
            ? min(field.minX, max(capsule.minX, capsule.maxX - horizontalInset - width))
            : capsule.minX + horizontalInset
        let y = field.height > 0
            ? field.minY
            : capsule.midY - height / 2
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

/// Collects per-draft upload fractions into one aggregate progress value.
@MainActor
final class AppleUploadProgressReporter: @unchecked Sendable {
    let id: UUID
    let total: Int
    private let onProgress: ((UUID, Double) -> Void)?

    init(id: UUID, total: Int, onProgress: ((UUID, Double) -> Void)?) {
        self.id = id
        self.total = max(total, 0)
        self.onProgress = onProgress
    }

    func report(index: Int, value: Double) {
        let clamped = min(max(value, 0), 1)
        let aggregate: Double
        if total > 0 {
            aggregate = (Double(index) + clamped) / Double(total)
        } else {
            aggregate = clamped
        }
        onProgress?(id, min(max(aggregate, 0), 1))
    }

    func finish() {
        onProgress?(id, 1)
    }
}

/// Where the newest optimistic Apple Design turn was last laid out.
@MainActor
final class AppleMorphFrames {
    var bubble: [UUID: CGRect] = [:]
    var media: [UUID: CGRect] = [:]
    var scheduled: Set<UUID> = []
}

/// The ghost's journey.
struct Flight: Equatable {
    let id: UUID
    let text: String
    /// The field, where it starts.
    let from: CGRect
    /// The stand-in bubble, where it ends, once it has been laid out.
    var to: CGRect?
    var progress: CGFloat = 0
}

/// Where each stand-in was last laid out, read once when its flight starts.
///
/// Not state: the frame moves on every layout pass while the conversation
/// settles, and nothing needs to redraw when it does.
@MainActor
final class FlightFrames {
    static let shared = FlightFrames()
    var frames: [UUID: CGRect] = [:]
    var scheduled: Set<UUID> = []
}

/// The stand-in, in the conversation.
struct PendingBubble: View {
    let text: String
    let visible: Bool

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 56)
            SentBubbleBody(text: text)
        }
        .opacity(visible ? 0.85 : 0)
        .accessibilityHidden(true)
        .accessibilityIdentifier("message.pending")
    }
}

/// The look of a sent message, shared by the stand-in and the ghost.
struct SentBubbleBody: View {
    let text: String

    var body: some View {
        Text(text)
            .foregroundStyle(Theme.onAccent)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background {
                RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                    .fill(Color.accentColor.gradient)
            }
    }
}

/// The words in flight.
struct FlightGhost: View {
    let flight: Flight

    var body: some View {
        if let to = flight.to {
            let p = flight.progress
            // Laid out at the bubble's own width from the start, so the text
            // does not reflow mid-air; it lifts from the field's leading edge,
            // sitting on the field's baseline, and travels to the bubble.
            let start = CGPoint(x: flight.from.minX, y: flight.from.maxY - to.height)
            let x = start.x + (to.minX - start.x) * p
            let y = start.y + (to.minY - start.y) * p
            SentBubbleBody(text: flight.text)
                .frame(width: to.width, height: to.height)
                // A little arc: up and out first, then down into place.
                .scaleEffect(0.86 + 0.14 * p, anchor: .bottomLeading)
                .offset(x: x, y: y - sin(p * .pi) * 18)
                .opacity(Double(min(1, p * 4)))
                .shadow(color: Color.accentColor.opacity(0.35 * (1 - p)), radius: 14, y: 6)
        }
    }
}

/// The way back to the newest message, when the operator has scrolled away.
struct JumpToLatest: View {
    /// Messages that arrived below since.
    let unseen: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                GlassCircleLabel(size: 28) {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 11, weight: .semibold))
                        .symbolEffect(.bounce.down, value: unseen)
                }
                if unseen > 0 {
                    Text("\(unseen)")
                        .font(.system(size: 9, weight: .bold).monospacedDigit())
                        .foregroundStyle(Theme.onAccent)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 14, minHeight: 14)
                        .background(Color.accentColor, in: Capsule())
                        .offset(x: 3, y: -3)
                        .contentTransition(.numericText())
                        .transition(.pop)
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(.rect)
            .animation(.mizarBouncy, value: unseen)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Jump to the latest message"))
        .accessibilityIdentifier("conversation.jumpToLatest")
    }
}
