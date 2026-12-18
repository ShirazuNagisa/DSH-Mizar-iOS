//
//  SettingsDemoCards.swift
//  DSH-Mizar
//
//  Apple Wallet–style inline education cards and live interface style previews
//  for Settings.
//
//  Every illustration follows strict concentric corner math
//  (`R_inner = max(2, R_outer - inset)`), an even spacing grid, and pure
//  SwiftUI vector geometry — sharp at every scale, adaptive to Light and Dark
//  appearances, faithful to the live iOS app chrome, and automatically paused
//  under Reduce Motion.
//

import SwiftUI

// MARK: - Shared geometry & motion math

private enum DemoMetrics {
    static let stageWidth: CGFloat = 112
    static let stageHeight: CGFloat = 84
    static let stageRadius: CGFloat = 16
    static let stageInset: CGFloat = 8

    static func concentric(_ outer: CGFloat, inset: CGFloat) -> CGFloat {
        max(2, outer - inset)
    }
}

private struct DemoPalette {
    let dark: Bool

    init(_ scheme: ColorScheme) {
        self.dark = scheme == .dark
    }

    var stageFill: Color { dark ? Color.white.opacity(0.065) : Color.black.opacity(0.038) }
    var stageBorder: Color { dark ? Color.white.opacity(0.09) : Color.black.opacity(0.06) }

    var surface: Color { dark ? Color(white: 0.14) : Color.white }
    var surfaceElevated: Color { dark ? Color(white: 0.19) : Color.white }
    var surfaceBorder: Color { dark ? Color.white.opacity(0.14) : Color.black.opacity(0.08) }

    var glassFill: Color { dark ? Color.white.opacity(0.14) : Color.white.opacity(0.86) }
    var glassBorder: Color { dark ? Color.white.opacity(0.24) : Color.black.opacity(0.09) }
    var glassCardFill: Color { dark ? Color.white.opacity(0.18) : Color.white.opacity(0.94) }

    var inkStrong: Color { dark ? Color.white.opacity(0.86) : Color.black.opacity(0.76) }
    var inkLine: Color { dark ? Color.white.opacity(0.26) : Color.black.opacity(0.18) }
    var inkSubtle: Color { dark ? Color.white.opacity(0.14) : Color.black.opacity(0.09) }

    var blue: Color { Color.blue }
    var green: Color { Color.green }
    var cyan: Color { Color.cyan }
}

/// Hermite interpolation clamped to `0...1`.
private func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
    guard edge1 != edge0 else { return x < edge0 ? 0 : 1 }
    let t = min(max((x - edge0) / (edge1 - edge0), 0), 1)
    return t * t * (3 - 2 * t)
}

/// Normalized progress of `phase` inside `start...end`, clamped to `0...1`.
private func segment(_ phase: Double, start: Double, end: Double) -> Double {
    guard end != start else { return phase >= end ? 1 : 0 }
    return min(max((phase - start) / (end - start), 0), 1)
}

/// Quadratic Bezier point at `t` in `0...1`.
private func quadPoint(_ p0: CGPoint, _ c: CGPoint, _ p1: CGPoint, t: CGFloat) -> CGPoint {
    let u = 1 - t
    return CGPoint(
        x: u * u * p0.x + 2 * u * t * c.x + t * t * p1.x,
        y: u * u * p0.y + 2 * u * t * c.y + t * t * p1.y,
    )
}

// MARK: - Shared container & clock

/// One inline education row: concise copy on the left, a 112×84 looping
/// vector stage on the right. Stacks vertically at accessibility type sizes.
struct SettingsDemoCard<Illustration: View>: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    @ViewBuilder let illustration: () -> Illustration

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(
        title: LocalizedStringKey,
        subtitle: LocalizedStringKey,
        @ViewBuilder illustration: @escaping () -> Illustration,
    ) {
        self.title = title
        self.subtitle = subtitle
        self.illustration = illustration
    }

    var body: some View {
        let palette = DemoPalette(colorScheme)
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 12) {
                    copy
                    stage(palette: palette)
                }
            } else {
                HStack(alignment: .center, spacing: 14) {
                    copy
                    stage(palette: palette)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var copy: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Text(subtitle)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineSpacing(1.5)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func stage(palette: DemoPalette) -> some View {
        illustration()
            .frame(width: DemoMetrics.stageWidth, height: DemoMetrics.stageHeight)
            .background(
                palette.stageFill,
                in: RoundedRectangle(cornerRadius: DemoMetrics.stageRadius, style: .continuous),
            )
            .overlay {
                RoundedRectangle(cornerRadius: DemoMetrics.stageRadius, style: .continuous)
                    .strokeBorder(palette.stageBorder, lineWidth: 0.75)
            }
            .clipShape(RoundedRectangle(cornerRadius: DemoMetrics.stageRadius, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Drives a normalized `0..<1` phase without timers. `previewPhase` renders a
/// deterministic frame for snapshots; Reduce Motion or `active == false` holds
/// on `staticPhase`.
struct SettingsDemoStage<Content: View>: View {
    let cycle: TimeInterval
    let active: Bool
    let staticPhase: Double
    let previewPhase: Double?
    let content: (Double) -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var visible = false

    init(
        cycle: TimeInterval,
        active: Bool = true,
        staticPhase: Double = 0.42,
        previewPhase: Double? = nil,
        @ViewBuilder content: @escaping (Double) -> Content,
    ) {
        self.cycle = cycle
        self.active = active
        self.staticPhase = staticPhase
        self.previewPhase = previewPhase
        self.content = content
    }

    var body: some View {
        if let previewPhase {
            content(previewPhase)
        } else if !active || reduceMotion {
            content(staticPhase)
        } else {
            TimelineView(.animation(paused: !visible || scenePhase != .active)) { context in
                content(phase(at: context.date))
                    .drawingGroup(opaque: false)
            }
            .onAppear { visible = true }
            .onDisappear { visible = false }
        }
    }

    private func phase(at date: Date) -> Double {
        let remainder = date.timeIntervalSinceReferenceDate
            .truncatingRemainder(dividingBy: cycle)
        let normalized = remainder / cycle
        return normalized < 0 ? normalized + 1 : normalized
    }
}

// MARK: - Reusable concentric composer primitives

/// Faithful miniature of the Apple Design 44pt dual-island composer:
/// `+` glass circle + rounded capsule with a concentric send circle inset.
private struct MiniAppleComposer: View {
    let palette: DemoPalette
    var height: CGFloat = 18
    var sendActive: Bool = true
    var placeholderWidth: CGFloat = 26

    var body: some View {
        let radius = height / 2
        let sendInset: CGFloat = max(2, (height * 5 / 44).rounded(.toNearestOrAwayFromZero))
        let sendDiameter = max(6, height - sendInset * 2)

        HStack(spacing: 4) {
            Circle()
                .fill(palette.glassFill)
                .overlay {
                    Circle().strokeBorder(palette.glassBorder, lineWidth: 0.6)
                    Image(systemName: "plus")
                        .font(.system(size: height * 0.42, weight: .semibold))
                        .foregroundStyle(palette.inkStrong.opacity(0.8))
                }
                .frame(width: height, height: height)

            ZStack(alignment: .trailing) {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(palette.glassFill)
                    .overlay {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(palette.glassBorder, lineWidth: 0.6)
                    }
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(palette.inkLine)
                            .frame(width: placeholderWidth, height: max(2.5, height * 0.16))
                            .padding(.leading, max(5, height * 0.36))
                    }

                Circle()
                    .fill(sendActive ? palette.blue : palette.inkSubtle)
                    .frame(width: sendDiameter, height: sendDiameter)
                    .overlay {
                        Image(systemName: "arrow.up")
                            .font(.system(size: max(4.5, sendDiameter * 0.48), weight: .bold))
                            .foregroundStyle(sendActive ? Color.white : palette.inkLine)
                    }
                    .padding(.trailing, sendInset)
            }
            .frame(maxWidth: .infinity)
            .frame(height: height)
        }
    }
}

// MARK: - 1. Appearance style demo (112×84)

/// Apple Design shows the dual-island composer with a right-aligned floating
/// rail that morphs in place from its bottom edge into a concentric card.
/// Classic shows the two-storey composer slab with typing & send feedback.
struct AppearanceStyleDemo: View {
    let style: ComposerStyle
    let previewPhase: Double?

    init(style: ComposerStyle, previewPhase: Double? = nil) {
        self.style = style
        self.previewPhase = previewPhase
    }

    var body: some View {
        switch style {
        case .appleDesign:
            SettingsDemoStage(cycle: 4.0, staticPhase: 0.48, previewPhase: previewPhase) { phase in
                AppleComposerDemoStage(phase: phase)
            }
        case .classic:
            SettingsDemoStage(cycle: 3.8, staticPhase: 0.52, previewPhase: previewPhase) { phase in
                ClassicComposerDemoStage(phase: phase)
            }
        }
    }
}

private struct AppleComposerDemoStage: View {
    let phase: Double
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let p = DemoPalette(colorScheme)
        let railIn = smoothstep(0.05, 0.24, phase) * (1 - smoothstep(0.80, 0.96, phase))
        let morph = smoothstep(0.32, 0.48, phase) * (1 - smoothstep(0.68, 0.82, phase))

        ZStack(alignment: .bottom) {
            LinearGradient(
                colors: [
                    p.blue.opacity(p.dark ? 0.16 : 0.12),
                    p.cyan.opacity(p.dark ? 0.06 : 0.05),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing,
            )

            VStack(spacing: 0) {
                // Quiet conversation preview at the top.
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Spacer(minLength: 0)
                        Capsule()
                            .fill(p.blue.opacity(p.dark ? 0.45 : 0.72))
                            .frame(width: 30, height: 8)
                    }
                    Capsule().fill(p.inkLine).frame(width: 52, height: 3.5)
                    Capsule().fill(p.inkSubtle).frame(width: 36, height: 3.5)
                }
                .opacity(1 - morph * 0.55)

                Spacer(minLength: 4)

                // Right-aligned floating rail / in-place morphed concentric card.
                ZStack(alignment: .bottomTrailing) {
                    // Right-aligned 3-pill rail.
                    HStack(spacing: 3) {
                        Spacer(minLength: 0)
                        Capsule()
                            .fill(p.glassFill)
                            .overlay { Capsule().strokeBorder(p.glassBorder, lineWidth: 0.55) }
                            .overlay { Capsule().fill(p.inkLine).frame(width: 14, height: 2.5) }
                            .frame(width: 24, height: 11)
                        Capsule()
                            .fill(p.glassFill)
                            .overlay { Capsule().strokeBorder(p.glassBorder, lineWidth: 0.55) }
                            .overlay { Circle().strokeBorder(p.blue.opacity(0.8), lineWidth: 1.2).frame(width: 5.5, height: 5.5) }
                            .frame(width: 15, height: 11)
                        Circle()
                            .fill(p.glassFill)
                            .overlay { Circle().strokeBorder(p.glassBorder, lineWidth: 0.55) }
                            .frame(width: 11, height: 11)
                    }
                    .offset(y: (1 - railIn) * 5)
                    .opacity(railIn * (1 - morph * 0.92))

                    // In-place bottom-trailing concentric morph card (R=9, inset=3 -> inner R=6).
                    VStack(alignment: .leading, spacing: 3) {
                        RoundedRectangle(cornerRadius: DemoMetrics.concentric(9, inset: 3), style: .continuous)
                            .fill(p.blue.opacity(p.dark ? 0.28 : 0.16))
                            .overlay(alignment: .leading) {
                                Capsule().fill(p.blue.opacity(0.85)).frame(width: 24, height: 3)
                                    .padding(.leading, 5)
                            }
                            .frame(height: 10)
                        RoundedRectangle(cornerRadius: DemoMetrics.concentric(9, inset: 3), style: .continuous)
                            .fill(p.inkSubtle)
                            .overlay(alignment: .leading) {
                                Capsule().fill(p.inkLine).frame(width: 18, height: 3)
                                    .padding(.leading, 5)
                            }
                            .frame(height: 10)
                    }
                    .padding(3)
                    .frame(width: 56)
                    .background(
                        p.glassCardFill,
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous),
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(p.glassBorder, lineWidth: 0.65)
                    }
                    .scaleEffect(0.76 + 0.24 * morph, anchor: .bottomTrailing)
                    .opacity(morph)
                }
                .padding(.bottom, 5)

                MiniAppleComposer(palette: p, height: 17, sendActive: true, placeholderWidth: 24)
            }
            .padding(8)
        }
        .frame(width: DemoMetrics.stageWidth, height: DemoMetrics.stageHeight)
    }
}

private struct ClassicComposerDemoStage: View {
    let phase: Double
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let p = DemoPalette(colorScheme)
        let typeGrow = smoothstep(0.08, 0.54, phase) * (1 - smoothstep(0.76, 0.92, phase))
        let sendPulse = smoothstep(0.56, 0.68, phase) * (1 - smoothstep(0.70, 0.84, phase))

        VStack(spacing: 0) {
            // Classic conversation rows.
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Spacer(minLength: 0)
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(p.blue.opacity(0.8))
                        .frame(width: 28, height: 8)
                }
                Capsule().fill(p.inkLine).frame(width: 56, height: 3.5)
                Capsule().fill(p.inkSubtle).frame(width: 40, height: 3.5)
            }

            Spacer(minLength: 6)

            // Classic two-storey composer slab (R=10, inset=4 -> inner R=6).
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 3) {
                    Capsule()
                        .fill(p.inkLine)
                        .frame(width: 14 + 34 * typeGrow, height: 3.5)
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(p.blue)
                        .frame(width: 1.5, height: 8)
                        .opacity(typeGrow > 0.05 && sendPulse < 0.3 ? 1 : 0)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 4)
                .padding(.top, 2)

                HStack(spacing: 4) {
                    ForEach(0..<3, id: \.self) { index in
                        Capsule()
                            .fill(p.inkSubtle)
                            .frame(width: index == 1 ? 16 : 10, height: 7)
                    }
                    Spacer(minLength: 0)
                    Circle()
                        .fill(p.blue)
                        .frame(width: 12, height: 12)
                        .overlay {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 5.5, weight: .bold))
                                .foregroundStyle(Color.white)
                        }
                        .scaleEffect(1 + 0.14 * sendPulse)
                }
            }
            .padding(4)
            .background(
                p.surfaceElevated,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous),
            )
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(p.surfaceBorder, lineWidth: 0.7)
            }
        }
        .padding(8)
        .frame(width: DemoMetrics.stageWidth, height: DemoMetrics.stageHeight)
    }
}

// MARK: - 2. Guided send demo (112×84)

/// Guided ON: outgoing bubble glides into the active streaming turn and steers
/// the next line. Guided OFF: bubble docks into a concentric queued pill above
/// the composer until the turn finishes.
struct GuidedSendDemo: View {
    let guided: Bool
    let previewPhase: Double?

    init(guided: Bool, previewPhase: Double? = nil) {
        self.guided = guided
        self.previewPhase = previewPhase
    }

    var body: some View {
        SettingsDemoStage(
            cycle: 3.8,
            staticPhase: guided ? 0.42 : 0.50,
            previewPhase: previewPhase,
        ) { phase in
            GuidedSendStage(guided: guided, phase: phase)
        }
    }
}

private struct GuidedSendStage: View {
    let guided: Bool
    let phase: Double
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let p = DemoPalette(colorScheme)
        let streamGrow = segment(phase, start: 0.0, end: 0.92)
        let launch = smoothstep(0.14, 0.36, phase) * (1 - smoothstep(0.78, 0.94, phase))
        let steered = guided
            ? smoothstep(0.38, 0.56, phase) * (1 - smoothstep(0.80, 0.94, phase))
            : 0

        VStack(spacing: 0) {
            // Streaming assistant response at the top.
            VStack(alignment: .leading, spacing: 4) {
                Capsule().fill(p.inkLine).frame(width: 62, height: 3.5)
                HStack(spacing: 3) {
                    Capsule()
                        .fill(p.inkLine)
                        .frame(width: 24 + 28 * streamGrow, height: 3.5)
                    Circle()
                        .fill(p.blue.opacity(0.85))
                        .frame(width: 4, height: 4)
                }

                // When guided is ON, the user's steering bubble joins the stream directly.
                if guided {
                    HStack {
                        Spacer(minLength: 0)
                        Capsule()
                            .fill(p.blue)
                            .overlay {
                                Capsule().fill(Color.white.opacity(0.85)).frame(width: 14, height: 2.5)
                            }
                            .frame(width: 28, height: 9)
                            .offset(y: (1 - launch) * 18)
                            .opacity(launch)
                    }
                    Capsule()
                        .fill(p.blue.opacity(0.45))
                        .frame(width: 44 * steered + 1, height: 3.5)
                        .opacity(steered)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 4)

            // When guided is OFF, the message docks neatly in a concentric queued pill above the composer.
            if !guided {
                HStack(spacing: 4) {
                    Image(systemName: "clock.fill")
                        .font(.system(size: 6.5, weight: .semibold))
                        .foregroundStyle(p.blue)
                    Capsule()
                        .fill(p.inkLine)
                        .frame(width: 28, height: 3)
                    Spacer(minLength: 0)
                    Circle()
                        .fill(p.blue)
                        .frame(width: 7, height: 7)
                }
                .padding(.horizontal, 6)
                .frame(height: 14)
                .background(
                    p.surfaceElevated,
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous),
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(p.blue.opacity(0.45), lineWidth: 0.7)
                }
                .offset(y: (1 - launch) * 10)
                .opacity(launch)
                .padding(.bottom, 4)
            }

            MiniAppleComposer(palette: p, height: 16, sendActive: true, placeholderWidth: 22)
        }
        .padding(8)
        .frame(width: DemoMetrics.stageWidth, height: DemoMetrics.stageHeight)
    }
}

// MARK: - 3. Hold to dictate demo (112×84)

/// Faithful to the real in-place `AppleDictationCapsule`: holding the composer
/// capsule tints it blue in-place with a live mic and three waveform bars
/// (no extra bar stacked on top), then releases into transcribed text.
struct HoldToDictateDemo: View {
    let enabled: Bool
    let previewPhase: Double?

    init(enabled: Bool, previewPhase: Double? = nil) {
        self.enabled = enabled
        self.previewPhase = previewPhase
    }

    var body: some View {
        SettingsDemoStage(
            cycle: 4.2,
            active: enabled,
            staticPhase: 0.44,
            previewPhase: previewPhase,
        ) { phase in
            HoldToDictateStage(enabled: enabled, phase: phase)
        }
    }
}

private struct HoldToDictateStage: View {
    let enabled: Bool
    let phase: Double
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let p = DemoPalette(colorScheme)
        let hold = enabled
            ? smoothstep(0.14, 0.24, phase) * (1 - smoothstep(0.62, 0.72, phase))
            : 0
        let transcribed = enabled
            ? smoothstep(0.70, 0.80, phase) * (1 - smoothstep(0.92, 1.0, phase))
            : 0
        let touchIn = enabled
            ? smoothstep(0.06, 0.16, phase) * (1 - smoothstep(0.64, 0.74, phase))
            : 0

        let capsuleHeight: CGFloat = 24
        let capsuleRadius = capsuleHeight / 2
        let sendInset: CGFloat = 3
        let sendDiameter = capsuleHeight - sendInset * 2

        ZStack {
            HStack(spacing: 5) {
                // Left `+` glass island.
                Circle()
                    .fill(p.glassFill)
                    .overlay {
                        Circle().strokeBorder(p.glassBorder, lineWidth: 0.65)
                        Image(systemName: "plus")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(p.inkStrong.opacity(enabled ? 0.82 : 0.45))
                    }
                    .frame(width: capsuleHeight, height: capsuleHeight)

                // Right composer capsule — morphs in-place during dictation.
                ZStack {
                    RoundedRectangle(cornerRadius: capsuleRadius, style: .continuous)
                        .fill(p.glassFill)
                        .overlay {
                            RoundedRectangle(cornerRadius: capsuleRadius, style: .continuous)
                                .fill(p.blue.opacity((p.dark ? 0.26 : 0.16) * hold))
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: capsuleRadius, style: .continuous)
                                .strokeBorder(
                                    hold > 0.15 ? p.blue.opacity(0.68) : p.glassBorder,
                                    lineWidth: hold > 0.15 ? 0.95 : 0.65,
                                )
                        }
                        .background {
                            RoundedRectangle(cornerRadius: capsuleRadius + 2.5, style: .continuous)
                                .stroke(p.blue.opacity((p.dark ? 0.28 : 0.20) * touchIn), lineWidth: 1.5)
                                .padding(-2.5)
                                .scaleEffect(0.98 + 0.03 * touchIn)
                        }

                    // Resting / disabled state.
                    HStack(spacing: 0) {
                        Capsule()
                            .fill(p.inkLine)
                            .frame(width: 26, height: 3)
                        Spacer(minLength: 0)
                        if enabled {
                            Circle()
                                .fill(p.inkSubtle)
                                .frame(width: sendDiameter, height: sendDiameter)
                                .overlay {
                                    Image(systemName: "arrow.up")
                                        .font(.system(size: 7.5, weight: .bold))
                                        .foregroundStyle(p.inkLine)
                                }
                        } else {
                            Image(systemName: "mic.slash")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(p.inkLine)
                                .padding(.trailing, 4)
                        }
                    }
                    .padding(.leading, 9)
                    .padding(.trailing, sendInset)
                    .opacity(max(0, 1 - hold - transcribed))

                    // In-place recording state (mic + 5 organic waveform bars).
                    HStack(spacing: 0) {
                        Image(systemName: "mic.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(p.blue)
                        Spacer(minLength: 4)
                        HStack(alignment: .center, spacing: 2.2) {
                            ForEach(0..<5, id: \.self) { index in
                                let wave = abs(sin(phase * .pi * 12 + Double(index) * 1.15))
                                Capsule()
                                    .fill(p.blue)
                                    .frame(width: 2.2, height: 3.5 + 8.5 * wave)
                            }
                        }
                        .frame(height: 13)
                    }
                    .padding(.horizontal, 9)
                    .opacity(hold)

                    // Transcribed state (text bars + active concentric send circle).
                    HStack(spacing: 0) {
                        VStack(alignment: .leading, spacing: 3) {
                            Capsule().fill(p.inkStrong.opacity(0.65)).frame(width: 26, height: 2.5)
                            Capsule().fill(p.inkLine).frame(width: 18, height: 2.5)
                        }
                        Spacer(minLength: 4)
                        Circle()
                            .fill(p.blue)
                            .frame(width: sendDiameter, height: sendDiameter)
                            .overlay {
                                Image(systemName: "arrow.up")
                                    .font(.system(size: 7.5, weight: .bold))
                                    .foregroundStyle(Color.white)
                            }
                            .scaleEffect(0.75 + 0.25 * transcribed)
                    }
                    .padding(.leading, 9)
                    .padding(.trailing, sendInset)
                    .opacity(transcribed)
                }
                .frame(maxWidth: .infinity)
                .frame(height: capsuleHeight)
            }
            .padding(.horizontal, 10)
            .opacity(enabled ? 1 : 0.72)
        }
        .frame(width: DemoMetrics.stageWidth, height: DemoMetrics.stageHeight)
    }
}

// MARK: - 4. Drawer swipe demo (112×84)

/// A strictly concentric miniature iPhone (`68×70`, `R=15` outer bezel,
/// `3.5pt` inset -> `R=11.5` inner viewport). Swiping right reveals the real
/// sidebar layout; swiping left reveals the vertical turn-index timeline.
/// When disabled, the front card stays centered with a subtle ring on the
/// top-left sidebar button.
struct DrawerSwipeDemo: View {
    let enabled: Bool
    let previewPhase: Double?

    init(enabled: Bool, previewPhase: Double? = nil) {
        self.enabled = enabled
        self.previewPhase = previewPhase
    }

    var body: some View {
        SettingsDemoStage(
            cycle: 4.6,
            active: enabled,
            staticPhase: 0.28,
            previewPhase: previewPhase,
        ) { phase in
            DrawerSwipeStage(enabled: enabled, phase: phase)
        }
    }
}

private struct DrawerSwipeStage: View {
    let enabled: Bool
    let phase: Double
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let p = DemoPalette(colorScheme)
        let rightReveal = enabled
            ? smoothstep(0.05, 0.34, phase) * (1 - smoothstep(0.38, 0.50, phase))
            : 0
        let leftReveal = enabled
            ? smoothstep(0.54, 0.82, phase) * (1 - smoothstep(0.86, 0.98, phase))
            : 0
        let shift: CGFloat = 23 * CGFloat(rightReveal - leftReveal)
        let revealAmount = max(rightReveal, leftReveal)
        let cardScale: CGFloat = 1 - 0.08 * CGFloat(revealAmount)
        let fingerOpacity = enabled ? min(1, revealAmount * 1.5) : 0

        let bezelW: CGFloat = 68
        let bezelH: CGFloat = 70
        let bezelR: CGFloat = 15
        let bezelInset: CGFloat = 3.5
        let screenW = bezelW - bezelInset * 2
        let screenH = bezelH - bezelInset * 2
        let screenR = DemoMetrics.concentric(bezelR, inset: bezelInset)

        ZStack {
            // Outer phone bezel.
            RoundedRectangle(cornerRadius: bezelR, style: .continuous)
                .fill(p.dark ? Color(white: 0.11) : Color(white: 0.92))
                .overlay {
                    RoundedRectangle(cornerRadius: bezelR, style: .continuous)
                        .strokeBorder(p.surfaceBorder, lineWidth: 0.85)
                }
                .frame(width: bezelW, height: bezelH)

            // Concentric inner phone viewport.
            ZStack {
                (p.dark ? Color(white: 0.08) : Color(white: 0.94))

                // Left sidebar layer.
                VStack(alignment: .leading, spacing: 4) {
                    Capsule().fill(p.blue.opacity(0.75)).frame(width: 16, height: 4)
                    ForEach(0..<3, id: \.self) { index in
                        HStack(spacing: 3) {
                            Circle()
                                .fill(index == 0 ? p.blue : p.inkLine)
                                .frame(width: 3.5, height: 3.5)
                            Capsule()
                                .fill(p.inkLine)
                                .frame(width: index == 1 ? 13 : 10, height: 2.5)
                        }
                    }
                    Spacer(minLength: 2)
                    HStack(spacing: 3) {
                        Capsule().fill(p.inkSubtle).frame(width: 14, height: 5)
                        Circle().fill(p.inkLine).frame(width: 5, height: 5)
                    }
                }
                .padding(5)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)

                // Right turn-index timeline layer.
                HStack(spacing: 3) {
                    ZStack {
                        Capsule()
                            .fill(p.inkSubtle)
                            .frame(width: 1, height: 30)
                        VStack(spacing: 6) {
                            ForEach(0..<4, id: \.self) { index in
                                Circle()
                                    .fill(index == 0 ? p.blue : p.green.opacity(0.7))
                                    .frame(width: index == 0 ? 4.5 : 3.5, height: index == 0 ? 4.5 : 3.5)
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(0..<4, id: \.self) { index in
                            Capsule()
                                .fill(index == 0 ? p.inkLine : p.inkSubtle)
                                .frame(width: index == 2 ? 12 : 9, height: 2.5)
                        }
                    }
                }
                .padding(.trailing, 5)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)

                // Front elevated conversation card (strictly centered when shift == 0).
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 4) {
                        ZStack {
                            Image(systemName: "line.3.horizontal")
                                .font(.system(size: 5.5, weight: .semibold))
                                .foregroundStyle(enabled ? p.inkLine : p.blue)
                            if !enabled {
                                Circle()
                                    .strokeBorder(p.blue.opacity(0.65), lineWidth: 0.9)
                                    .frame(width: 11, height: 11)
                            }
                        }
                        .frame(width: 10, height: 10)
                        Spacer(minLength: 0)
                        Capsule().fill(p.inkLine).frame(width: 16, height: 3)
                        Spacer(minLength: 0)
                        Color.clear.frame(width: 10, height: 10)
                    }

                    HStack {
                        Spacer(minLength: 0)
                        Capsule()
                            .fill(p.blue.opacity(0.85))
                            .frame(width: 22, height: 7)
                    }
                    Capsule().fill(p.inkLine).frame(width: 34, height: 3)
                    Capsule().fill(p.inkSubtle).frame(width: 24, height: 3)

                    Spacer(minLength: 2)

                    HStack(spacing: 3) {
                        Circle().fill(p.inkSubtle).frame(width: 7, height: 7)
                        Capsule().fill(p.inkSubtle).frame(height: 7)
                    }
                }
                .padding(5)
                .frame(width: screenW, height: screenH)
                .background(
                    p.surface,
                    in: RoundedRectangle(cornerRadius: screenR, style: .continuous),
                )
                .overlay {
                    RoundedRectangle(cornerRadius: screenR, style: .continuous)
                        .strokeBorder(p.surfaceBorder, lineWidth: 0.6)
                }
                .scaleEffect(cardScale)
                .offset(x: shift)
            }
            .frame(width: screenW, height: screenH)
            .clipShape(RoundedRectangle(cornerRadius: screenR, style: .continuous))

            // Touch indicator gliding horizontally with the card.
            if enabled {
                Circle()
                    .fill(p.blue.opacity(0.24))
                    .overlay {
                        Circle().strokeBorder(Color.white.opacity(0.75), lineWidth: 0.8)
                    }
                    .frame(width: 12, height: 12)
                    .offset(x: shift * 0.7, y: 16)
                    .opacity(fingerOpacity)
            }
        }
        .frame(width: DemoMetrics.stageWidth, height: DemoMetrics.stageHeight)
    }
}

// MARK: - 5. Live Activity demo (112×84)

/// Sleek dark Lock Screen & Dynamic Island miniature (`68×70`, `R=15` outer ->
/// `R=11.5` inner screen -> `R=8` concentric Live Activity card).
struct LiveActivityDemo: View {
    let enabled: Bool
    let previewPhase: Double?

    init(enabled: Bool, previewPhase: Double? = nil) {
        self.enabled = enabled
        self.previewPhase = previewPhase
    }

    var body: some View {
        SettingsDemoStage(
            cycle: 4.0,
            active: enabled,
            staticPhase: 0.78,
            previewPhase: previewPhase,
        ) { phase in
            LiveActivityStage(enabled: enabled, phase: phase)
        }
    }
}

private struct LiveActivityStage: View {
    let enabled: Bool
    let phase: Double

    var body: some View {
        let progress = smoothstep(0.06, 0.70, phase)
        let done = smoothstep(0.70, 0.80, phase) * (1 - smoothstep(0.92, 1.0, phase))
        let islandWidth: CGFloat = enabled ? 20 + 6 * CGFloat(smoothstep(0.08, 0.24, phase) * (1 - smoothstep(0.86, 0.98, phase))) : 18

        let bezelW: CGFloat = 68
        let bezelH: CGFloat = 70
        let bezelR: CGFloat = 15
        let inset: CGFloat = 3.5
        let screenR = DemoMetrics.concentric(bezelR, inset: inset)

        ZStack {
            RoundedRectangle(cornerRadius: bezelR, style: .continuous)
                .fill(Color(red: 0.11, green: 0.12, blue: 0.16))
                .overlay {
                    RoundedRectangle(cornerRadius: bezelR, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8)
                }
                .frame(width: bezelW, height: bezelH)

            VStack(spacing: 4) {
                // Dynamic Island pill.
                Capsule()
                    .fill(Color.black)
                    .overlay {
                        if enabled {
                            HStack(spacing: 0) {
                                Circle()
                                    .fill(done > 0.4 ? Color.green : Color.cyan)
                                    .frame(width: 2.5, height: 2.5)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 3)
                        }
                    }
                    .frame(width: islandWidth, height: 5.5)
                    .padding(.top, 3)

                Text(verbatim: "9:41")
                    .font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(enabled ? 0.90 : 0.36))

                if enabled {
                    // Concentric Live Activity card (R=8, padding=4 -> inner elements R=4).
                    HStack(spacing: 5) {
                        ZStack {
                            Circle()
                                .stroke(Color.white.opacity(0.18), lineWidth: 1.5)
                            Circle()
                                .trim(from: 0, to: max(0.18, progress))
                                .stroke(
                                    done > 0.4 ? Color.green : Color.cyan,
                                    style: StrokeStyle(lineWidth: 1.6, lineCap: .round),
                                )
                                .rotationEffect(.degrees(-90 + phase * 360 * (1 - done)))
                                .opacity(1 - done)
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(Color.green)
                                .scaleEffect(0.6 + 0.4 * done)
                                .opacity(done)
                        }
                        .frame(width: 12, height: 12)

                        let barWidth: CGFloat = bezelW - inset * 2 - 35
                        VStack(alignment: .leading, spacing: 3) {
                            Capsule()
                                .fill(Color.white.opacity(0.75))
                                .frame(width: 20, height: 2.5)
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.16))
                                Capsule()
                                    .fill(done > 0.4 ? Color.green : Color.cyan)
                                    .frame(width: max(4, barWidth * progress))
                            }
                            .frame(width: barWidth, height: 3)
                        }
                    }
                    .padding(.horizontal, 5)
                    .padding(.vertical, 4)
                    .frame(width: bezelW - inset * 2 - 8)
                    .background(
                        Color.white.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous),
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6)
                    }
                }

                Spacer(minLength: 0)
            }
            .frame(width: bezelW - inset * 2, height: bezelH - inset * 2)
            .background(
                LinearGradient(
                    colors: [
                        Color(red: 0.06, green: 0.08, blue: 0.13),
                        Color(red: 0.03, green: 0.04, blue: 0.07),
                    ],
                    startPoint: .top,
                    endPoint: .bottom,
                ),
                in: RoundedRectangle(cornerRadius: screenR, style: .continuous),
            )
        }
        .frame(width: DemoMetrics.stageWidth, height: DemoMetrics.stageHeight)
    }
}

// MARK: - 6. Transfer route demo (112×84)

/// Symmetric three-route topology between iPhone and Mac:
/// top Cloud Relay arc, middle blue LAN beam, bottom green P2P arc.
struct TransferRouteDemo: View {
    let localNetworkFirst: Bool
    let directConnection: Bool
    let previewPhase: Double?

    init(
        localNetworkFirst: Bool,
        directConnection: Bool,
        previewPhase: Double? = nil,
    ) {
        self.localNetworkFirst = localNetworkFirst
        self.directConnection = directConnection
        self.previewPhase = previewPhase
    }

    var body: some View {
        SettingsDemoStage(cycle: 3.0, staticPhase: 0.45, previewPhase: previewPhase) { phase in
            TransferRouteStage(
                localNetworkFirst: localNetworkFirst,
                directConnection: directConnection,
                phase: phase,
            )
        }
    }
}

private struct TransferRouteStage: View {
    let localNetworkFirst: Bool
    let directConnection: Bool
    let phase: Double
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let p = DemoPalette(colorScheme)
        let leftEdge = CGPoint(x: 28, y: 42)
        let rightEdge = CGPoint(x: 84, y: 42)
        let topCtrl = CGPoint(x: 56, y: 6)
        let bottomCtrl = CGPoint(x: 56, y: 78)

        let relayPrimary = !localNetworkFirst && !directConnection
        let p2pPrimary = !localNetworkFirst && directConnection
        let p2pSecondary = localNetworkFirst && directConnection

        let t = CGFloat(phase)

        ZStack {
            // Top Cloud Relay dashed arc.
            Path { path in
                path.move(to: leftEdge)
                path.addQuadCurve(to: rightEdge, control: topCtrl)
            }
            .stroke(
                relayPrimary ? p.cyan.opacity(0.85) : p.inkSubtle,
                style: StrokeStyle(lineWidth: relayPrimary ? 1.5 : 1.0, dash: [3, 2.5]),
            )

            // Middle LAN straight beam.
            Path { path in
                path.move(to: leftEdge)
                path.addLine(to: rightEdge)
            }
            .stroke(
                localNetworkFirst ? p.blue.opacity(0.92) : p.inkSubtle,
                style: StrokeStyle(lineWidth: localNetworkFirst ? 1.7 : 1.0, lineCap: .round),
            )

            // Bottom P2P direct arc.
            Path { path in
                path.move(to: leftEdge)
                path.addQuadCurve(to: rightEdge, control: bottomCtrl)
            }
            .stroke(
                p2pPrimary
                    ? p.green.opacity(0.92)
                    : (p2pSecondary ? p.green.opacity(0.45) : p.inkSubtle),
                style: StrokeStyle(lineWidth: p2pPrimary ? 1.7 : 1.0, lineCap: .round),
            )

            // Active traveling light packet on the primary route.
            if localNetworkFirst {
                let x = leftEdge.x + (rightEdge.x - leftEdge.x) * t
                packetDot(color: p.blue).position(x: x, y: 42)
            } else if p2pPrimary {
                let pt = quadPoint(leftEdge, bottomCtrl, rightEdge, t: t)
                packetDot(color: p.green).position(pt)
            } else {
                let pt = quadPoint(leftEdge, topCtrl, rightEdge, t: t)
                packetDot(color: p.cyan).position(pt)
            }

            // Three centered route badges.
            routeBadge(
                symbol: "cloud.fill",
                active: relayPrimary,
                tint: p.cyan,
                palette: p,
            )
            .position(x: 56, y: 20)

            routeBadge(
                symbol: "wifi",
                active: localNetworkFirst,
                tint: p.blue,
                palette: p,
            )
            .position(x: 56, y: 42)

            routeBadge(
                symbol: "bolt.horizontal.fill",
                active: directConnection,
                tint: p.green,
                palette: p,
            )
            .position(x: 56, y: 64)

            // Left iPhone & right Mac endpoints.
            endpointTile(symbol: "iphone", palette: p).position(x: 18, y: 42)
            endpointTile(symbol: "laptopcomputer", palette: p).position(x: 94, y: 42)
        }
        .frame(width: DemoMetrics.stageWidth, height: DemoMetrics.stageHeight)
    }

    private func endpointTile(symbol: String, palette: DemoPalette) -> some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(palette.surfaceElevated)
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(palette.surfaceBorder, lineWidth: 0.7)
            }
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(palette.inkStrong)
            }
            .frame(width: 22, height: 26)
    }

    private func routeBadge(
        symbol: String,
        active: Bool,
        tint: Color,
        palette: DemoPalette,
    ) -> some View {
        Circle()
            .fill(active ? tint.opacity(palette.dark ? 0.28 : 0.16) : palette.surface)
            .overlay {
                Circle().strokeBorder(active ? tint.opacity(0.65) : palette.surfaceBorder, lineWidth: 0.65)
            }
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: 7.5, weight: .semibold))
                    .foregroundStyle(active ? tint : palette.inkLine)
            }
            .frame(width: 15, height: 15)
    }

    private func packetDot(color: Color) -> some View {
        ZStack {
            Circle()
                .fill(color.opacity(0.28))
                .frame(width: 9, height: 9)
            Circle()
                .fill(color)
                .frame(width: 5, height: 5)
        }
    }
}

// MARK: - 7 & 8. Animated Global Interface Picker Previews (for ComposerStylePicker)

/// Live miniature animation of the current Apple Design conversation + sidebar
/// chrome inside the Appearance style picker card (`R=13` outer -> `6pt` inset
/// -> `R=7` concentric inner panes).
struct AppleDesignInterfaceDemo: View {
    var previewPhase: Double? = nil

    var body: some View {
        SettingsDemoStage(cycle: 4.2, staticPhase: 0.42, previewPhase: previewPhase) { phase in
            AppleInterfaceThumbnailStage(phase: phase)
        }
    }
}

private struct AppleInterfaceThumbnailStage: View {
    let phase: Double
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let p = DemoPalette(colorScheme)
        let railRise = smoothstep(0.10, 0.30, phase) * (1 - smoothstep(0.74, 0.92, phase))
        let bubbleIn = smoothstep(0.42, 0.60, phase) * (1 - smoothstep(0.84, 0.96, phase))

        ZStack {
            LinearGradient(
                colors: [
                    p.blue.opacity(p.dark ? 0.16 : 0.13),
                    p.cyan.opacity(p.dark ? 0.06 : 0.05),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing,
            )

            VStack(spacing: 6) {
                HStack(alignment: .top, spacing: 6) {
                    // Miniature Apple Liquid Glass sidebar column (R=8, padding=4 -> inner R=4).
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 3) {
                            Circle().fill(p.blue).frame(width: 5, height: 5)
                            Capsule().fill(p.inkStrong.opacity(0.55)).frame(width: 11, height: 3)
                        }
                        Capsule().fill(p.inkLine).frame(width: 17, height: 3)
                        Capsule().fill(p.inkSubtle).frame(width: 13, height: 3)
                        Spacer(minLength: 2)
                        HStack(spacing: 2.5) {
                            Capsule().fill(p.glassFill).frame(height: 5)
                            Circle().fill(p.glassFill).frame(width: 5, height: 5)
                        }
                    }
                    .padding(4.5)
                    .frame(width: 28)
                    .frame(maxHeight: .infinity)
                    .background(
                        p.glassFill,
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous),
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(p.glassBorder, lineWidth: 0.6)
                    }

                    // Miniature Apple Conversation card + right-aligned floating rail.
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Spacer(minLength: 0)
                            Capsule()
                                .fill(p.blue.opacity(p.dark ? 0.55 : 0.80))
                                .frame(width: 28, height: 8)
                        }
                        Capsule().fill(p.inkLine).frame(width: 44, height: 3.5)
                        Capsule().fill(p.inkSubtle).frame(width: 30, height: 3.5)
                        Capsule()
                            .fill(p.blue.opacity(0.45))
                            .frame(width: 24 * bubbleIn + 1, height: 3.5)
                            .opacity(bubbleIn)
                        Spacer(minLength: 0)
                        // Right-aligned floating glass rail pills rising above the composer.
                        let railFill = p.dark ? p.glassCardFill : p.blue.opacity(0.11)
                        let railStroke = p.dark ? p.glassBorder : p.blue.opacity(0.28)
                        HStack(spacing: 2.5) {
                            Spacer(minLength: 0)
                            Capsule()
                                .fill(railFill)
                                .overlay { Capsule().strokeBorder(railStroke, lineWidth: 0.55) }
                                .frame(width: 18, height: 8)
                            Capsule()
                                .fill(railFill)
                                .overlay { Capsule().strokeBorder(railStroke, lineWidth: 0.55) }
                                .frame(width: 12, height: 8)
                            Circle()
                                .fill(railFill)
                                .overlay { Circle().strokeBorder(railStroke, lineWidth: 0.55) }
                                .frame(width: 8, height: 8)
                        }
                        .offset(y: (1 - railRise) * 4)
                        .opacity(railRise)
                    }
                    .padding(6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(
                        p.surface.opacity(p.dark ? 0.72 : 0.78),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous),
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(p.glassBorder, lineWidth: 0.6)
                    }
                }
                .frame(maxHeight: .infinity)

                // Signature bottom dual glass islands with concentric send circle.
                MiniAppleComposer(palette: p, height: 17, sendActive: true, placeholderWidth: 28)
            }
            .padding(6)
        }
        .accessibilityHidden(true)
    }
}

/// Live miniature animation of the Classic sidebar + Classic two-storey
/// composer inside the Appearance style picker card.
struct ClassicInterfaceDemo: View {
    var previewPhase: Double? = nil

    var body: some View {
        SettingsDemoStage(cycle: 4.0, staticPhase: 0.48, previewPhase: previewPhase) { phase in
            ClassicInterfaceThumbnailStage(phase: phase)
        }
    }
}

private struct ClassicInterfaceThumbnailStage: View {
    let phase: Double
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let p = DemoPalette(colorScheme)
        let typeGrow = smoothstep(0.08, 0.56, phase) * (1 - smoothstep(0.78, 0.94, phase))
        let sendPulse = smoothstep(0.58, 0.70, phase) * (1 - smoothstep(0.72, 0.86, phase))

        VStack(spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                // Miniature Classic sidebar column with accent dots.
                VStack(alignment: .leading, spacing: 5) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(p.blue.opacity(0.85))
                        .frame(width: 10, height: 10)
                    ForEach(0..<3, id: \.self) { index in
                        HStack(spacing: 3) {
                            Circle()
                                .fill(p.blue.opacity(index == 0 ? 0.85 : 0.45))
                                .frame(width: 4, height: 4)
                            Capsule()
                                .fill(p.inkLine)
                                .frame(width: index == 1 ? 10 : 12, height: 2.5)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(4.5)
                .frame(width: 26)
                .frame(maxHeight: .infinity)
                .background(
                    p.surface.opacity(p.dark ? 0.55 : 0.7),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous),
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(p.surfaceBorder, lineWidth: 0.6)
                }

                // Classic conversation pane.
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Spacer(minLength: 0)
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(p.blue.opacity(0.82))
                            .frame(width: 26, height: 8)
                    }
                    Capsule().fill(p.inkLine).frame(width: 42, height: 3.5)
                    Capsule().fill(p.inkSubtle).frame(width: 28, height: 3.5)
                    Spacer(minLength: 0)
                }
                .padding(6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(
                    p.surface.opacity(p.dark ? 0.65 : 0.85),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous),
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(p.surfaceBorder, lineWidth: 0.6)
                }
            }
            .frame(maxHeight: .infinity)

            // Classic two-storey composer slab (R=8, inset=3.5 -> concentric send D=11).
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 2.5) {
                    Capsule()
                        .fill(p.inkLine)
                        .frame(width: 16 + 34 * typeGrow, height: 3)
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(p.blue)
                        .frame(width: 1.5, height: 7)
                        .opacity(typeGrow > 0.05 && sendPulse < 0.3 ? 1 : 0)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 3)
                .padding(.top, 1)

                HStack(spacing: 4) {
                    ForEach(0..<3, id: \.self) { index in
                        Capsule()
                            .fill(p.inkSubtle)
                            .frame(width: index == 1 ? 15 : 9, height: 6)
                    }
                    Spacer(minLength: 0)
                    Circle()
                        .fill(p.blue)
                        .frame(width: 11, height: 11)
                        .overlay {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 5, weight: .bold))
                                .foregroundStyle(Color.white)
                        }
                        .scaleEffect(1 + 0.14 * sendPulse)
                }
            }
            .padding(3.5)
            .background(
                p.surfaceElevated,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous),
            )
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(p.surfaceBorder, lineWidth: 0.65)
            }
        }
        .padding(6)
        .accessibilityHidden(true)
    }
}

// MARK: - Catalog

/// The six education cards with their copy and default combinations. The
/// Settings pages call these factories so the title, caption and demo cannot
/// drift apart.
@MainActor
enum SettingsDemoCatalog {
    static func appearance(
        style: ComposerStyle = .appleDesign,
        previewPhase: Double? = nil,
    ) -> SettingsDemoCard<AppearanceStyleDemo> {
        appearanceStyle(style: style, previewPhase: previewPhase)
    }

    static func appearanceStyle(
        style: ComposerStyle = .appleDesign,
        previewPhase: Double? = nil,
    ) -> SettingsDemoCard<AppearanceStyleDemo> {
        SettingsDemoCard(
            title: "Two interface languages",
            subtitle: "Switch between Apple Design and Classic anytime.",
        ) {
            AppearanceStyleDemo(style: style, previewPhase: previewPhase)
        }
    }

    static func guidedSend(
        guided: Bool = true,
        previewPhase: Double? = nil,
    ) -> SettingsDemoCard<GuidedSendDemo> {
        SettingsDemoCard(
            title: "Guide while running",
            subtitle: "Send directly into an active turn, or hold until it finishes.",
        ) {
            GuidedSendDemo(guided: guided, previewPhase: previewPhase)
        }
    }

    static func holdToDictate(
        enabled: Bool = true,
        previewPhase: Double? = nil,
    ) -> SettingsDemoCard<HoldToDictateDemo> {
        SettingsDemoCard(
            title: "Hold to speak",
            subtitle: "Press and hold the input field to dictate, slide up to cancel.",
        ) {
            HoldToDictateDemo(enabled: enabled, previewPhase: previewPhase)
        }
    }

    static func drawerSwipe(
        enabled: Bool = true,
        previewPhase: Double? = nil,
    ) -> SettingsDemoCard<DrawerSwipeDemo> {
        SettingsDemoCard(
            title: "Swipe for sidebars",
            subtitle: "Swipe across the screen to open workspaces or turns.",
        ) {
            DrawerSwipeDemo(enabled: enabled, previewPhase: previewPhase)
        }
    }

    static func liveActivity(
        enabled: Bool = true,
        previewPhase: Double? = nil,
    ) -> SettingsDemoCard<LiveActivityDemo> {
        SettingsDemoCard(
            title: "Track on the Lock Screen",
            subtitle: "Follow a running task from the Lock Screen and Dynamic Island.",
        ) {
            LiveActivityDemo(enabled: enabled, previewPhase: previewPhase)
        }
    }

    static func transferRoute(
        localNetworkFirst: Bool = true,
        directConnection: Bool = true,
        previewPhase: Double? = nil,
    ) -> SettingsDemoCard<TransferRouteDemo> {
        SettingsDemoCard(
            title: "Automatic fastest route",
            subtitle: "Use local network or direct links first, falling back to relay.",
        ) {
            TransferRouteDemo(
                localNetworkFirst: localNetworkFirst,
                directConnection: directConnection,
                previewPhase: previewPhase,
            )
        }
    }
}
