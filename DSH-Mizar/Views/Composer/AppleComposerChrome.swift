//
//  AppleComposerChrome.swift
//  DSH-Mizar
//
//  The Apple Design composer's layout: a 44pt plus, a capsule that holds the
//  one text view and a concentric send circle, and the rail that floats above
//  them while the keyboard is up. Glass surfaces here are siblings. The morph
//  cards live in ``AppleComposerMorphOverlay``; the controls below are the
//  layout placeholders those cards measure from.
//

import MizarKit
import SwiftUI

/// The send / stop circle. Opaque, so the capsule's glass cannot morph it
/// off the corner it is inset from.
struct AppleComposerSendButton: View {
    var mode: AppleComposerSendMode
    var busy: Bool
    var sends: Int
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Image(systemName: mode == .stop ? "stop.fill" : "arrow.up")
                    .font(.system(size: mode == .stop ? 13 : 15, weight: .bold))
                    .foregroundStyle(foreground)
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.bounce.up, value: sends)
                    .opacity(busy ? 0 : 1)
                if busy {
                    ProgressView()
                        .controlSize(.small)
                        .tint(foreground)
                }
            }
            .frame(width: AppleComposerMetrics.sendDiameter, height: AppleComposerMetrics.sendDiameter)
            .background {
                Circle()
                    .fill(fill)
                    .shadow(color: mode == .idle ? .clear : fill.opacity(0.35), radius: 6, y: 2)
                    // The shadow radius and offset are constants; keep the
                    // layer from recomputing its shadow on every transition
                    // frame. The button's scale and opacity still animate.
                    .animation(nil, value: mode)
            }
            .scaleEffect(mode == .idle ? 0.8 : 1)
            .opacity(mode == .idle ? 0.4 : 1)
            .contentShape(.circle)
        }
        .buttonStyle(.pressable(scale: 0.88))
        .disabled(mode == .idle || busy)
        .animation(.mizarSnappy, value: mode)
        .accessibilityLabel(mode == .stop ? "Stop" : "Send")
        .accessibilityIdentifier(mode == .stop ? "composer.stop" : "composer.send")
    }

    private var fill: Color {
        switch mode {
        case .stop: Theme.failed
        case .send: .accentColor
        case .idle: Color(.tertiarySystemFill)
        }
    }

    private var foreground: Color {
        switch mode {
        case .stop: .white
        case .send: Theme.onAccent
        case .idle: .secondary
        }
    }
}

struct ApplePlusGlyph: View {
    var open: Bool

    var body: some View {
        Image(systemName: "plus")
            .font(.system(size: 18, weight: .semibold))
            .rotationEffect(.degrees(open ? 45 : 0))
            .frame(width: AppleComposerMetrics.island, height: AppleComposerMetrics.island)
            .animation(Motion.pick(.mizarSnappy), value: open)
    }
}

struct AppleModelGlyph: View {
    var label: String

    var body: some View {
        Text(verbatim: label)
            .font(.caption.weight(.medium))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 10)
            .frame(minHeight: AppleComposerMetrics.railHeight)
    }
}

struct AppleContextGlyph: View {
    var percent: Int?

    var body: some View {
        HStack(spacing: 5) {
            ContextRing(percent: percent, size: 15, lineWidth: 2)
            Text(verbatim: percent.map { "\($0)%" } ?? "—")
                .font(.caption.monospacedDigit().weight(.medium))
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .frame(minHeight: AppleComposerMetrics.railHeight)
    }
}

struct ApplePermissionGlyph: View {
    var preset: String?
    var title: String

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: PermissionAppearance.symbol(for: preset))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(PermissionAppearance.tint(for: preset))
            Text(verbatim: title)
                .font(.caption.weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 8)
        .frame(minHeight: AppleComposerMetrics.railHeight)
    }
}

struct AppleEnhanceGlyph: View {
    var busy: Bool

    var body: some View {
        ZStack {
            if busy {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: "sparkles")
                    .font(.system(size: 14, weight: .bold))
            }
        }
        .frame(width: AppleComposerMetrics.railHeight, height: AppleComposerMetrics.railHeight)
    }
}

struct AppleExpandGlyph: View {
    var expanded: Bool

    var body: some View {
        Image(systemName: expanded
            ? "arrow.down.right.and.arrow.up.left"
            : "arrow.up.left.and.arrow.down.right")
            .font(.system(size: 13, weight: .semibold))
            .contentTransition(.symbolEffect(.replace))
            .frame(width: AppleComposerMetrics.railHeight, height: AppleComposerMetrics.railHeight)
    }
}

/// Layout for the Apple Design composer. `Field` is the one text view.
struct AppleComposerChrome<Field: View>: View {
    var expanded: Bool
    var showsRail: Bool
    var commandsOpen: Bool
    var restingFieldHeight: CGFloat
    var sendMode: AppleComposerSendMode
    var sendBusy: Bool
    var sends: Int
    var blankDraft: Bool
    var modelLabel: String
    var contextPercent: Int?
    var showsQuietContext: Bool
    var permissionPreset: String?
    var permissionTitle: String
    var canUseAgentControls: Bool
    var enhancing: Bool
    var bridge: AppleComposerBridge
    var dictation: ComposerDictator?
    var dictationCancelling: Bool
    var onOpenDictationSettings: () -> Void
    var onDismissDictation: () -> Void
    var showQueue: Bool
    var queue: [SessionQueuedOperation]
    var onCancelQueue: (SessionQueuedOperation) async -> Void
    var onReviewPermission: () -> Void
    var onReviewModel: () -> Void
    var attachments: [AttachmentDraft]
    var uploadProgress: AttachmentProgress
    var onRemoveAttachment: (UUID) -> Void
    var attachmentError: String?
    var onPresent: (AppleComposerCard) -> Void
    var onFocusField: () -> Void = {}
    var onExpand: () -> Void
    var onSend: () -> Void
    @ViewBuilder var field: () -> Field

    @Environment(\.dynamicTypeSize) private var dynamicType

    private var handedOff: (AppleComposerCard) -> Bool { { bridge.anchors.handedOff($0) } }
    private var accessibilityRail: Bool { dynamicType.isAccessibilitySize }

    var body: some View {
        VStack(spacing: 0) {
            top
                .anchorPreference(key: ComposerRestingBoundsKey.self, value: .bounds) {
                    ComposerRestingBounds(chrome: $0)
                }
                .anchorPreference(key: ComposerShellBoundsKey.self, value: .bounds) {
                    ComposerShellMeasurement(chrome: $0)
                }
            row
                .frame(maxHeight: expanded ? .infinity : nil, alignment: .bottom)
        }
        .frame(maxWidth: .infinity, maxHeight: expanded ? .infinity : nil, alignment: .top)
        .animation(Motion.pick(showsRail ? .mizarMorphIn : .mizarMorphOut), value: showsRail)
        .animation(Motion.pick(.mizarSnappy), value: blankDraft)
        .animation(Motion.pick(.mizarSnappy), value: restingFieldHeight)
    }

    private var hasTop: Bool {
        showsRail || showQueue || !attachments.isEmpty || attachmentError != nil
    }

    /// 8pt when the rail (or the dictation bar) is the last thing above the
    /// capsule; 6pt when a strip sits between them.
    private var topGap: CGFloat {
        guard hasTop else { return 0 }
        let somethingBelowRail = showQueue || !attachments.isEmpty || attachmentError != nil
        if showsRail, !somethingBelowRail { return AppleComposerMetrics.railGap }
        return AppleComposerMetrics.attachmentGap
    }

    @ViewBuilder
    private var top: some View {
        if hasTop {
            VStack(spacing: AppleComposerMetrics.attachmentGap) {
                if showsRail {
                    rail
                        .transition(FromBelowTransition(distance: 8, scale: 0.98, blur: 0))
                }
                if showQueue {
                    QueuedComposerMessagesView(
                        operations: queue,
                        onCancel: onCancelQueue,
                        onReviewPermission: onReviewPermission,
                        onReviewModel: onReviewModel,
                    )
                }
                if !attachments.isEmpty {
                    AttachmentStrip(drafts: attachments, progress: uploadProgress, onRemove: onRemoveAttachment)
                }
                if let attachmentError {
                    Label(attachmentError, systemImage: "exclamationmark.triangle")
                        .font(.caption2)
                        .foregroundStyle(Theme.failed)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("composer.attachment.error")
                }
            }
            .padding(.bottom, topGap)
        } else {
            Color.clear.frame(height: 0)
        }
    }

    private var row: some View {
        HStack(alignment: .bottom, spacing: AppleComposerMetrics.islandGap) {
            plus
            capsule
        }
    }

    private var plus: some View {
        placeholder(.commands, shape: .circle, side: AppleComposerMetrics.island) {
            ApplePlusGlyph(open: commandsOpen)
        } action: {
            onPresent(.commands)
        }
        .accessibilityLabel(Text("Commands and attachments"))
        .accessibilityIdentifier("composer.commands")
        .interfaceTourAnchor(.commands)
    }

    private var capsule: some View {
        let quiet = showsQuietContext
        let dictating = dictation.map { $0.phase != .idle } ?? false
        let dictationBlocksField: Bool = {
            guard let phase = dictation?.phase else { return false }
            switch phase {
            case .permissionDenied, .failed, .unsupported: return true
            case .idle, .preparing, .recording, .assets: return false
            }
        }()
        let trailing = AppleComposerMetrics.sendInset
            + AppleComposerMetrics.sendDiameter
            + (quiet ? AppleComposerMetrics.quietMark + 8 : 0)
            + 8
        return ZStack(alignment: .bottomTrailing) {
            field()
                .frame(maxWidth: .infinity, maxHeight: expanded ? .infinity : nil, alignment: .topLeading)
                .frame(height: expanded ? nil : restingFieldHeight, alignment: .topLeading)
                .anchorPreference(key: ComposerRestingBoundsKey.self, value: .bounds) {
                    ComposerRestingBounds(editor: $0)
                }
                .padding(.leading, 16)
                .padding(.trailing, trailing)
                .padding(.vertical, AppleComposerMetrics.fieldVerticalInset)
                .opacity(dictating ? 0 : 1)
                .allowsHitTesting(!dictationBlocksField)
                .accessibilityIdentifier("composer.field")
                .interfaceTourAnchor(.composerField)
            HStack(spacing: 4) {
                if quiet {
                    quietMark
                }
                AppleComposerSendButton(mode: sendMode, busy: sendBusy, sends: sends, action: onSend)
            }
            .padding(.trailing, AppleComposerMetrics.sendInset)
            .padding(.bottom, AppleComposerMetrics.sendInset)
            .opacity(dictating ? 0 : 1)
            .allowsHitTesting(!dictating)
        }
        .frame(maxWidth: .infinity, maxHeight: expanded ? .infinity : nil, alignment: .bottom)
        .overlay {
            if let dictation, dictation.phase != .idle {
                AppleDictationCapsule(
                    phase: dictation.phase,
                    liveText: dictation.liveText,
                    level: dictation.level,
                    elapsed: dictation.elapsed,
                    cancelling: dictationCancelling,
                    onOpenSettings: onOpenDictationSettings,
                    onDismiss: onDismissDictation,
                )
                .transition(.opacity.combined(with: .scale(scale: 0.98)))
            }
        }
        .background {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    if !dictating { onFocusField() }
                }
        }
        .modifier(AppleCapsuleGlass(tint: dictationTint))
        .animation(Motion.pick(.mizarSnappy), value: dictating)
        .animation(Motion.pick(.mizarSnappy), value: dictationCancelling)
    }

    private var dictationTint: Color? {
        guard let dictation, dictation.phase != .idle else { return nil }
        switch dictation.phase {
        case .recording:
            return dictationCancelling ? Theme.failed.opacity(0.26) : Color.accentColor.opacity(0.18)
        case .preparing, .assets:
            return Color.accentColor.opacity(0.10)
        case .permissionDenied, .failed:
            return Theme.failed.opacity(0.12)
        case .unsupported, .idle:
            return nil
        }
    }

    private var quietMark: some View {
        Button {
            onPresent(.context)
        } label: {
            ContextRing(percent: contextPercent, size: AppleComposerMetrics.quietMark, lineWidth: 2)
            .frame(width: AppleComposerMetrics.quietMark, height: AppleComposerMetrics.quietMark)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Context"))
    }

    private var rail: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            ViewThatFits(in: .horizontal) {
                railItems
                ScrollView(.horizontal) {
                    railItems
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .defaultScrollAnchor(.trailing)
            }
            .frame(height: accessibilityRail ? nil : AppleComposerMetrics.railHeight)
            .fixedSize(horizontal: false, vertical: accessibilityRail)
        }
        .frame(height: accessibilityRail ? nil : AppleComposerMetrics.railHeight)
    }

    private var railItems: some View {
        HStack(spacing: AppleComposerMetrics.railSpacing) {
            if canUseAgentControls {
                placeholder(.model, shape: .capsule, side: nil) {
                    AppleModelGlyph(label: modelLabel)
                } action: {
                    onPresent(.model)
                }
                .accessibilityLabel("Model, \(modelLabel)")
                .accessibilityIdentifier("composer.model")
                .interfaceTourAnchor(.model)
            } else {
                Text(conversationSettingsCopy("Agent unavailable"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Theme.failed)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .frame(minHeight: AppleComposerMetrics.railHeight)
                    .glassCapsule()
                    .accessibilityIdentifier("composer.agentUnavailable")
            }
            placeholder(.context, shape: .capsule, side: nil) {
                AppleContextGlyph(percent: contextPercent)
            } action: {
                onPresent(.context)
            }
            .accessibilityLabel(Text("Context"))
            .accessibilityIdentifier("composer.context")
            placeholder(.permission, shape: .capsule, side: nil) {
                ApplePermissionGlyph(preset: permissionPreset, title: permissionTitle)
            } action: {
                onPresent(.permission)
            }
            .accessibilityLabel(Text(verbatim: "\(String(localized: "Permissions")), \(permissionTitle)"))
            .accessibilityIdentifier("composer.permissions")
            enhance
            expand
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var enhance: some View {
        placeholder(.enhance, shape: .circle, side: AppleComposerMetrics.railHeight) {
            AppleEnhanceGlyph(busy: enhancing)
        } action: {
            onPresent(.enhance)
        }
        .accessibilityLabel(Text("Improve prompt"))
        .accessibilityIdentifier("composer.enhance")
        .interfaceTourAnchor(.enhance)
    }

    private var expand: some View {
        let railCardOpen = bridge.openCard?.livesOnRail == true
        return GlassEffectContainer(spacing: 0) {
            Button(action: onExpand) {
                AppleExpandGlyph(expanded: expanded)
            }
            .buttonStyle(.plain)
            .frame(width: AppleComposerMetrics.railHeight, height: AppleComposerMetrics.railHeight)
            .glassEffect(.regular.interactive(), in: .circle)
        }
        .opacity(railCardOpen ? 0 : 1)
        .allowsHitTesting(!railCardOpen)
        .accessibilityLabel(Text(expanded ? "Collapse the composer" : "Expand the composer"))
        .accessibilityIdentifier("composer.expand")
    }

    private func placeholder<Label: View>(
        _ card: AppleComposerCard,
        shape: ApplePlaceholderShape,
        side: CGFloat?,
        @ViewBuilder label: () -> Label,
        action: @escaping () -> Void,
    ) -> some View {
        let hidden = handedOff(card)
        return Button(action: action) {
            label()
                .frame(width: side, height: side)
        }
        .buttonStyle(.plain)
        .modifier(AppleGlassPlaceholder(shape: shape, glass: !hidden))
        .opacity(hidden ? 0 : 1)
        .allowsHitTesting(!hidden)
        .accessibilityHidden(hidden)
        .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .named(SessionDetailView.space))
        } action: { frame in
            bridge.anchors.updateFrame(card, frame)
        }
    }
}

/// The Apple Design dictation state, drawn inside the composer capsule itself.
/// The text field underneath stays mounted so the long-press gesture that
/// started dictation is never dropped, and the capsule keeps its 44pt resting
/// height on every phase.
struct AppleDictationCapsule: View {
    let phase: ComposerDictator.Phase
    let liveText: String
    let level: Double
    let elapsed: TimeInterval
    let cancelling: Bool
    var onOpenSettings: (() -> Void)?
    var onDismiss: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if phase == .recording {
                recording
            } else {
                explanation
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(allowsHitTesting)
        .accessibilityIdentifier("composer.dictation.strip")
    }

    private var allowsHitTesting: Bool {
        switch phase {
        case .permissionDenied, .failed, .unsupported:
            true
        case .idle, .preparing, .recording, .assets:
            false
        }
    }

    private var recording: some View {
        HStack(spacing: 8) {
            Image(systemName: cancelling ? "xmark.circle.fill" : "mic.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(cancelling ? Theme.failed : Color.accentColor)
                .symbolEffect(.pulse, options: .repeat(.continuous), isActive: !cancelling && !reduceMotion)
                .accessibilityHidden(true)
            if cancelling {
                Text("Release to cancel")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.failed)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            } else {
                if liveText.isEmpty {
                    HStack(spacing: 4) {
                        Text("Listening…")
                        Text(verbatim: "·")
                        Text("Slide up to cancel")
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                } else {
                    Text(liveText)
                        .font(.subheadline)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                Spacer(minLength: 4)
                AppleDictationLevel(level: level, active: !reduceMotion)
                Text(ComposerDictationStrip.clock(elapsed))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .animation(Motion.pick(.mizarSnappy), value: cancelling)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(cancelling ? String(localized: "Release to cancel") : String(localized: "Recording"))
        .accessibilityValue(liveText)
    }

    private var explanation: some View {
        HStack(spacing: 8) {
            if phase == .preparing || isDownloading {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: symbol)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(phase == .failed || phase == .permissionDenied ? Theme.failed : .secondary)
            }
            Text(message)
                .font(.subheadline)
                .lineLimit(1)
                .truncationMode(.tail)
                .minimumScaleFactor(0.72)
                .frame(maxWidth: .infinity, alignment: .leading)
            if case .assets(let progress) = phase, let progress {
                Text(progress, format: .percent.precision(.fractionLength(0)))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if phase == .permissionDenied, let onOpenSettings {
                Button(action: onOpenSettings) {
                    Text("Open Settings")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .fixedSize()
                }
                .buttonStyle(.pressable(scale: 0.95))
                .accessibilityIdentifier("composer.dictation.settings")
            }
            if phase == .failed || phase == .unsupported, let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 30)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Dismiss"))
                .accessibilityIdentifier("composer.dictation.dismiss")
            }
        }
    }

    private var isDownloading: Bool {
        if case .assets(nil) = phase { return true }
        return false
    }

    private var symbol: String {
        switch phase {
        case .permissionDenied: "mic.slash"
        case .unsupported: "waveform.slash"
        case .assets: "arrow.down.circle"
        case .preparing: "waveform"
        case .failed: "exclamationmark.triangle"
        case .recording, .idle: "waveform"
        }
    }

    private var message: String {
        switch phase {
        case .permissionDenied:
            String(localized: "Allow microphone access to dictate.")
        case .unsupported:
            String(localized: "Dictation is not available on this device.")
        case .assets:
            String(localized: "Downloading the speech model…")
        case .preparing:
            String(localized: "Getting the microphone ready…")
        case .failed:
            String(localized: "Dictation stopped. Your draft is unchanged.")
        case .recording, .idle:
            String(localized: "Listening…")
        }
    }
}

/// Three soft bars that answer the microphone level; decoration only.
private struct AppleDictationLevel: View {
    let level: Double
    let active: Bool

    var body: some View {
        let clamped = min(1, max(0, level))
        HStack(alignment: .center, spacing: 2) {
            ForEach(0..<3, id: \.self) { index in
                Capsule()
                    .fill(Color.accentColor.opacity(0.72))
                    .frame(width: 2.5, height: barHeight(clamped, index))
            }
        }
        .frame(width: 13, height: 14)
        .animation(active ? Motion.pick(.mizarSnappy) : nil, value: level)
        .accessibilityHidden(true)
    }

    private func barHeight(_ level: Double, _ index: Int) -> CGFloat {
        let factors: [Double] = [0.55, 1.0, 0.75]
        let shaped = min(1, max(0.15, level * factors[index] + (1 - factors[index]) * 0.25))
        return 4 + shaped * 10
    }
}

/// The input capsule's own glass. The send circle is an opaque child, not a
/// second glass surface, so the two never nest.
private struct AppleCapsuleGlass: ViewModifier {
    var tint: Color?

    func body(content: Content) -> some View {
        GlassEffectContainer(spacing: 0) {
            content.glassEffect(
                .regular.tint(tint).interactive(),
                in: RoundedRectangle(cornerRadius: AppleComposerMetrics.capsuleCorner, style: .continuous),
            )
        }
    }
}

private enum ApplePlaceholderShape { case circle, capsule }

private struct AppleGlassPlaceholder: ViewModifier {
    var shape: ApplePlaceholderShape
    var glass: Bool

    func body(content: Content) -> some View {
        if glass {
            GlassEffectContainer(spacing: 0) {
                glassed(content)
            }
        } else {
            content
        }
    }

    @ViewBuilder
    private func glassed(_ content: Content) -> some View {
        switch shape {
        case .circle:
            content.glassEffect(.regular.interactive(), in: .circle)
        case .capsule:
            content.glassEffect(.regular.interactive(), in: .capsule)
        }
    }
}

private extension View {
    func glassCapsule() -> some View {
        GlassEffectContainer(spacing: 0) {
            self.glassEffect(.regular.interactive(), in: .capsule)
        }
    }
}
