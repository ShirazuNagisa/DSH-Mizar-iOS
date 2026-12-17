//
//  AppleComposerMorphOverlay.swift
//  DSH-Mizar
//
//  The five Apple Design cards. Each one morphs from its own button inside a
//  GlassEffectContainer, the same way the sidebar does. The overlay lives
//  inside the session's own SwiftUI view tree and measures in
//  `SessionDetailView.space`, so it travels and scales with the conversation
//  card while the drawers move. Taps outside every composer control collapse
//  the open card through OutsideWindowTouchObserver.
//

import MizarKit
import SwiftUI
import UIKit

// MARK: - Anchors

@MainActor
@Observable
final class AppleComposerAnchorStore {
    var frames: [AppleComposerCard: CGRect] = [:]
    var cardRect: CGRect = .zero
    var overlayReady = false

    func updateFrame(_ card: AppleComposerCard, _ frame: CGRect) {
        guard frame.width > 1, frame.height > 1 else { return }
        if let existing = frames[card], !Self.differs(existing, frame) { return }
        frames[card] = frame
    }

    func updateCardRect(_ frame: CGRect) {
        guard frame.width > 1, frame.height > 1 else { return }
        if cardRect != .zero, !Self.differs(cardRect, frame) { return }
        cardRect = frame
    }

    func handedOff(_ card: AppleComposerCard) -> Bool {
        overlayReady && frames[card] != nil
    }

    /// Session-local rects the pass-through view may hit, plus the open card.
    func hitGlobals(open: AppleComposerCard?, showsRail: Bool, showsEnhance: Bool) -> [CGRect] {
        var rects: [CGRect] = []
        if let commands = frames[.commands] { rects.append(commands) }
        if showsRail {
            for card in [AppleComposerCard.model, .context, .permission] {
                if let frame = frames[card] { rects.append(frame) }
            }
            if showsEnhance, let frame = frames[.enhance] { rects.append(frame) }
        }
        if open != nil {
            if cardRect != .zero {
                rects.append(cardRect)
            } else if let anchor = open.flatMap({ frames[$0] }) {
                let width = AppleComposerMetrics.preferredCardWidth(open ?? .commands)
                rects.append(CGRect(x: anchor.minX, y: anchor.minY - 280, width: width, height: 280))
            }
        }
        return rects
    }

    /// One rect in overlay-local space covering every control a tap must not dismiss.
    func excludedLocalRect(open: AppleComposerCard?, showsRail: Bool, showsEnhance: Bool) -> CGRect {
        let locals = hitGlobals(open: open, showsRail: showsRail, showsEnhance: showsEnhance)
        guard var union = locals.first else { return .zero }
        for rect in locals.dropFirst() { union = union.union(rect) }
        return union.insetBy(dx: -8, dy: -8)
    }

    private static func differs(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) > 0.5 || abs(a.minY - b.minY) > 0.5
            || abs(a.width - b.width) > 0.5 || abs(a.height - b.height) > 0.5
    }
}

// MARK: - Bridge

struct AppleComposerOverlayInput: Equatable {
    var sessionId = ""
    var stats: SessionStatsFrame?
    var showingCommands = false
    var showingModel = false
    var showingContext = false
    var showingPermission = false
    var showingEnhance = false
    var showsRail = false
    var blankDraft = true
    var modelLabel = ""
    var contextPercent: Int?
    var permissionPreset: String?
    var permissionTitle = ""
    var canUseAgentControls = true
    var attachment = ComposerAttachmentAvailability.engineUnknown
    var enhanceAvailability = ComposerEnhanceAvailability.unknown
}

@MainActor
@Observable
final class AppleComposerBridge {
    let anchors = AppleComposerAnchorStore()
    var sessionId = ""
    var stats: SessionStatsFrame?
    var showingCommands = false
    var showingModel = false
    var showingContext = false
    var showingPermission = false
    var showingEnhance = false
    var showsRail = false
    var blankDraft = true
    var modelLabel = ""
    var contextPercent: Int?
    var permissionPreset: String?
    var permissionTitle = ""
    var canUseAgentControls = true
    var attachment = ComposerAttachmentAvailability.engineUnknown
    var enhanceAvailability = ComposerEnhanceAvailability.unknown

    @ObservationIgnored var onPresent: (AppleComposerCard) -> Void = { _ in }
    @ObservationIgnored var onDismiss: () -> Void = {}
    @ObservationIgnored var onOpenDrawer: () -> Void = {}
    @ObservationIgnored var onBrowse: () -> Void = {}
    @ObservationIgnored var onAttachment: (AttachmentPickerKind) -> Void = { _ in }
    @ObservationIgnored var onLocked: () -> Void = {}
    @ObservationIgnored var onApplied: () async -> Void = {}
    @ObservationIgnored var onContextChanged: () async -> Void = {}
    @ObservationIgnored var onEnhance: (ComposerEnhanceIntent) -> Void = { _ in }
    @ObservationIgnored var onOpenSettings: () -> Void = {}

    var openCard: AppleComposerCard? {
        if showingCommands { return .commands }
        if showingModel { return .model }
        if showingContext { return .context }
        if showingPermission { return .permission }
        if showingEnhance { return .enhance }
        return nil
    }

    func apply(_ input: AppleComposerOverlayInput) {
        assign(\.sessionId, input.sessionId)
        assign(\.stats, input.stats)
        assign(\.showingCommands, input.showingCommands)
        assign(\.showingModel, input.showingModel)
        assign(\.showingContext, input.showingContext)
        assign(\.showingPermission, input.showingPermission)
        assign(\.showingEnhance, input.showingEnhance)
        assign(\.showsRail, input.showsRail)
        assign(\.blankDraft, input.blankDraft)
        assign(\.modelLabel, input.modelLabel)
        assign(\.contextPercent, input.contextPercent)
        assign(\.permissionPreset, input.permissionPreset)
        assign(\.permissionTitle, input.permissionTitle)
        assign(\.canUseAgentControls, input.canUseAgentControls)
        assign(\.attachment, input.attachment)
        assign(\.enhanceAvailability, input.enhanceAvailability)
    }

    private func assign<T: Equatable>(_ keyPath: ReferenceWritableKeyPath<AppleComposerBridge, T>, _ value: T) {
        if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
    }
}

// MARK: - Overlay

struct AppleComposerOverlay: View {
    var bridge: AppleComposerBridge

    var body: some View {
        GeometryReader { proxy in
            let frame = proxy.frame(in: .named(SessionDetailView.space))
            let origin = frame.origin
            let size = proxy.size
            let safeTop = proxy.safeAreaInsets.top
            ZStack {
                if let anchor = bridge.anchors.frames[.commands] {
                    slot(.commands, anchor: local(anchor, origin), size: size, safeTop: safeTop) {
                        ApplePlusGlyph(open: bridge.showingCommands)
                    } card: {
                        AppleCommandsCard(bridge: bridge)
                    }
                }
                if bridge.showsRail, let anchor = bridge.anchors.frames[.model] {
                    slot(.model, anchor: local(anchor, origin), size: size, safeTop: safeTop) {
                        AppleModelGlyph(label: bridge.modelLabel)
                    } card: {
                        AppleModelCard(bridge: bridge)
                    }
                    .transition(FromBelowTransition(distance: 8, scale: 0.98, blur: 4))
                }
                if bridge.showsRail, let anchor = bridge.anchors.frames[.context] {
                    slot(.context, anchor: local(anchor, origin), size: size, safeTop: safeTop) {
                        AppleContextGlyph(percent: bridge.contextPercent)
                    } card: {
                        AppleContextCard(bridge: bridge)
                    }
                    .transition(FromBelowTransition(distance: 8, scale: 0.98, blur: 4))
                }
                if bridge.showsRail, let anchor = bridge.anchors.frames[.permission] {
                    slot(.permission, anchor: local(anchor, origin), size: size, safeTop: safeTop) {
                        ApplePermissionGlyph(preset: bridge.permissionPreset, title: bridge.permissionTitle)
                    } card: {
                        ApplePermissionCard(bridge: bridge)
                    }
                    .transition(FromBelowTransition(distance: 8, scale: 0.98, blur: 4))
                }
                if bridge.showsRail, !bridge.blankDraft, let anchor = bridge.anchors.frames[.enhance] {
                    slot(.enhance, anchor: local(anchor, origin), size: size, safeTop: safeTop) {
                        AppleEnhanceGlyph(busy: false)
                    } card: {
                        AppleEnhanceCard(bridge: bridge)
                    }
                    .transition(.pop)
                }
            }
            .frame(width: size.width, height: size.height)
            .animation(Motion.pick(bridge.showsRail ? .mizarMorphIn : .mizarMorphOut), value: bridge.showsRail)
            .animation(Motion.pick(.mizarSnappy), value: bridge.blankDraft)
        }
        .onAppear { bridge.anchors.overlayReady = true }
        .onDisappear {
            bridge.anchors.overlayReady = false
            bridge.anchors.cardRect = .zero
        }
        .mizarFeedback(.impact(flexibility: .soft), trigger: bridge.openCard)
        .background {
            OutsideWindowTouchObserver(
                excludedLocalRectProvider: {
                    bridge.anchors.excludedLocalRect(
                        open: bridge.openCard,
                        showsRail: bridge.showsRail,
                        showsEnhance: !bridge.blankDraft,
                    )
                },
                isActive: bridge.openCard != nil,
                onOutsideTouch: { bridge.onDismiss() },
            )
        }
    }

    private func local(_ global: CGRect, _ origin: CGPoint) -> CGRect {
        CGRect(x: global.minX - origin.x, y: global.minY - origin.y, width: global.width, height: global.height)
    }

    private func slot<Label: View, Card: View>(
        _ card: AppleComposerCard,
        anchor: CGRect,
        size: CGSize,
        safeTop: CGFloat,
        @ViewBuilder label: @escaping () -> Label,
        @ViewBuilder card cardContent: @escaping () -> Card,
    ) -> some View {
        let railCardOpen = bridge.openCard?.livesOnRail == true
        return AppleMorphSlot(
            card: card,
            anchor: anchor,
            container: size,
            safeTop: safeTop,
            expanded: bridge.openCard == card,
            occluded: railCardOpen && bridge.openCard != card && card.livesOnRail,
            onTap: { bridge.onPresent(card) },
            onCardRect: { bridge.anchors.updateCardRect($0) },
            label: label,
            cardContent: cardContent,
        )
    }
}

private struct AppleMorphSlot<Label: View, Card: View>: View {
    let card: AppleComposerCard
    let anchor: CGRect
    let container: CGSize
    let safeTop: CGFloat
    let expanded: Bool
    let occluded: Bool
    let onTap: () -> Void
    let onCardRect: (CGRect) -> Void
    @ViewBuilder var label: () -> Label
    @ViewBuilder var cardContent: () -> Card
    @Namespace private var glass

    var body: some View {
        let width = min(
            AppleComposerMetrics.preferredCardWidth(card),
            max(160, container.width - AppleComposerMetrics.cardMargin * 2),
        )
        let maxHeight = max(80, anchor.maxY - safeTop - 8)
        let bottom = max(0, container.height - anchor.maxY)
        ZStack(alignment: card.alignsLeading ? .bottomLeading : .bottomTrailing) {
            GlassEffectContainer(spacing: 0) {
                if expanded {
                    cardContent()
                        .frame(width: width, alignment: .topLeading)
                        .frame(maxHeight: maxHeight, alignment: .top)
                        .fixedSize(horizontal: false, vertical: true)
                        .glassEffect(.regular, in: .rect(cornerRadius: AppleComposerMetrics.cardRadius, style: .continuous))
                        .glassEffectID(card.glassID, in: glass)
                        .glassEffectTransition(.matchedGeometry)
                        .onGeometryChange(for: CGRect.self) { proxy in
                            proxy.frame(in: .named(SessionDetailView.space))
                        } action: { frame in
                            onCardRect(frame)
                        }
                } else {
                    Button(action: onTap) { label() }
                        .buttonStyle(.plain)
                        .frame(width: anchor.width, height: anchor.height)
                        .modifier(AppleSlotGlass(circle: card == .commands || card == .enhance))
                        .glassEffectID(card.glassID, in: glass)
                        .glassEffectTransition(.matchedGeometry)
                        .modifier(AppleSlotIdentity(card: card))
                }
            }
            .padding(.leading, card.alignsLeading ? leading(width) : 0)
            .padding(.trailing, card.alignsLeading ? 0 : trailing(width))
            .padding(.bottom, bottom)
            .opacity(occluded ? 0 : 1)
            .allowsHitTesting(!occluded)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: card.alignsLeading ? .bottomLeading : .bottomTrailing)
        .animation(Motion.pick(expanded ? .mizarMorphIn : .mizarMorphOut), value: expanded)
        .animation(Motion.pick(.mizarSnappy), value: occluded)
        .zIndex(expanded ? 2 : 0)
    }

    private func leading(_ width: CGFloat) -> CGFloat {
        guard expanded else { return anchor.minX }
        let limit = max(AppleComposerMetrics.cardMargin, container.width - AppleComposerMetrics.cardMargin - width)
        return min(max(anchor.minX, AppleComposerMetrics.cardMargin), limit)
    }

    private func trailing(_ width: CGFloat) -> CGFloat {
        let raw = container.width - anchor.maxX
        guard expanded else { return raw }
        let limit = max(AppleComposerMetrics.cardMargin, container.width - AppleComposerMetrics.cardMargin - width)
        return min(max(raw, AppleComposerMetrics.cardMargin), limit)
    }
}

private struct AppleSlotGlass: ViewModifier {
    var circle: Bool
    func body(content: Content) -> some View {
        if circle {
            content.glassEffect(.regular.interactive(), in: .circle)
        } else {
            content.glassEffect(.regular.interactive(), in: .capsule)
        }
    }
}

private struct AppleSlotIdentity: ViewModifier {
    var card: AppleComposerCard
    func body(content: Content) -> some View {
        switch card {
        case .commands:
            content.accessibilityLabel(Text("Commands and attachments")).accessibilityIdentifier("composer.commands")
        case .model:
            content.accessibilityIdentifier("composer.model")
        case .context:
            content.accessibilityLabel(Text("Context")).accessibilityIdentifier("composer.context")
        case .permission:
            content.accessibilityIdentifier("composer.permissions")
        case .enhance:
            content.accessibilityLabel(Text("Improve prompt")).accessibilityIdentifier("composer.enhance")
        }
    }
}

// MARK: - Cards

private struct AppleCommandsCard: View {
    var bridge: AppleComposerBridge

    var body: some View {
        let canAttach = bridge.attachment.canAttach
        VStack(alignment: .leading, spacing: 0) {
            PopoverHeader(title: "Commands and attachments", systemImage: "plus.circle")
            HStack(spacing: 8) {
                attachment("Add photo", "photo.on.rectangle", "composer.attach.photo", .photo, canAttach)
                attachment("Add file", "doc.badge.plus", "composer.attach.file", .file, canAttach)
            }
            .padding(.horizontal, AppleComposerMetrics.listInset)
            .padding(.bottom, canAttach ? 8 : 4)
            if !canAttach {
                HStack(spacing: 5) {
                    Image(systemName: "lock.fill").font(.system(size: 9, weight: .semibold))
                    Text(bridge.attachment.appleHelp ?? String(localized: "Paid accounts only"))
                        .font(.caption2)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, AppleComposerMetrics.formInset)
                .padding(.bottom, 8)
                .accessibilityIdentifier("composer.attach.locked")
            }
            Button {
                bridge.onBrowse()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "text.magnifyingglass")
                        .font(.body.weight(.medium))
                        .foregroundStyle(Theme.accentText)
                        .frame(width: 28)
                    Text("Open commands and skills")
                        .font(.subheadline)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, AppleComposerMetrics.formInset)
                .frame(minHeight: 50)
                .background(
                    RoundedRectangle(cornerRadius: AppleComposerMetrics.listRadius, style: .continuous)
                        .fill(Color(.quaternarySystemFill)),
                )
            }
            .buttonStyle(.pressable(scale: 0.98, dims: true))
            .padding(.horizontal, AppleComposerMetrics.listInset)
            .padding(.bottom, 12)
            .accessibilityIdentifier("composer.browseCommands")
        }
    }

    private func attachment(
        _ title: LocalizedStringKey,
        _ symbol: String,
        _ identifier: String,
        _ kind: AttachmentPickerKind,
        _ canAttach: Bool,
    ) -> some View {
        Button { bridge.onAttachment(kind) } label: {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(canAttach ? Theme.accentText : .secondary)
                Text(title)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(canAttach ? Color.primary : Color.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: AppleComposerMetrics.listRadius, style: .continuous)
                    .fill(Color(.quaternarySystemFill)),
            )
        }
        .buttonStyle(.pressable(scale: 0.97, dims: true))
        .accessibilityIdentifier(identifier)
    }
}

private extension ComposerAttachmentAvailability {
    var appleHelp: String? {
        switch self {
        case .available, .paidAccountRequired: nil
        case .localAgentUnsupported:
            conversationSettingsCopy("The on-device agent cannot take attachments yet.")
        case .engineUnsupported:
            conversationSettingsCopy("Choose an agent this computer offers before adding attachments.")
        case .agentAttachmentsUnsupported:
            conversationSettingsCopy("This agent cannot take attachments.")
        case .engineUnknown:
            conversationSettingsCopy("Wait until this computer confirms which agent serves the conversation before adding attachments.")
        case .hostQueueMissing:
            conversationSettingsCopy("Update AGI Mizar on the computer to add attachments.")
        case .agentQueueUnsupported:
            conversationSettingsCopy("This agent does not support queued attachments.")
        case .queueUnknown:
            conversationSettingsCopy("This computer has not reported durable send support. Reconnect to check before adding attachments.")
        }
    }
}

private struct AppleModelCard: View {
    var bridge: AppleComposerBridge

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if bridge.canUseAgentControls {
                ComposerEffortStrip(
                    sessionId: bridge.sessionId,
                    stats: bridge.stats,
                    onClose: { bridge.onDismiss() },
                    onOpenDrawer: { bridge.onOpenDrawer() },
                )
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxHeight: 360)
                Button { bridge.onOpenDrawer() } label: {
                    Text("Choose a model")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .padding(.horizontal, AppleComposerMetrics.formInset)
            } else {
                Text(conversationSettingsCopy("Agent unavailable"))
                    .font(.headline)
                Text(conversationSettingsCopy("This conversation belongs to an agent this computer does not currently advertise. Your draft is preserved. Return to the session list and choose an agent that this computer offers."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, AppleComposerMetrics.formInset)
            }
        }
        .padding(.bottom, 16)
        .padding(.top, 8)
    }
}

private struct AppleContextCard: View {
    var bridge: AppleComposerBridge
    @Environment(AppModel.self) private var model
    @State private var failure: String?
    @State private var completed = false

    private var compacting: Bool { model.isCompacting(bridge.sessionId) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                ContextRing(percent: bridge.contextPercent, size: 44, lineWidth: 5)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: bridge.contextPercent.map { "\($0)%" } ?? "—")
                        .font(.title2.monospacedDigit().weight(.bold))
                    Text("of the context window in use")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, AppleComposerMetrics.formInset)
            Button {
                Task { await compact() }
            } label: {
                HStack(spacing: 7) {
                    if compacting { ProgressView().controlSize(.small) }
                    Text(compacting ? "Compacting…" : "Compact context")
                        .font(.subheadline.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .disabled(compacting || bridge.contextPercent == nil)
            .padding(.horizontal, AppleComposerMetrics.formInset)
            .accessibilityIdentifier("context.compact")
            if let failure {
                Text(failure)
                    .font(.caption)
                    .foregroundStyle(Theme.failed)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, AppleComposerMetrics.formInset)
                    .accessibilityIdentifier("context.compact.error")
            } else if completed {
                Text("Context compacted.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, AppleComposerMetrics.formInset)
                    .accessibilityIdentifier("context.compact.done")
            }
        }
        .padding(.vertical, 16)
    }

    private func compact() async {
        guard !compacting else { return }
        failure = nil
        completed = false
        do {
            try await model.compactSession(bridge.sessionId)
            await bridge.onContextChanged()
            completed = true
        } catch {
            failure = conversationSettingsCopy("Could not compact the context. Check the connection and try again.")
        }
    }
}

private struct ApplePermissionCard: View {
    var bridge: AppleComposerBridge
    @Environment(AppModel.self) private var model
    @State private var confirming: PermissionOption?
    @State private var applying: String?
    @State private var failure: String?

    var body: some View {
        let catalog = model.permissionCatalog
        let current = model.permissionPreset(for: bridge.sessionId, reported: bridge.stats?.permissionPreset)
        VStack(alignment: .leading, spacing: 8) {
            PopoverHeader(title: "Permissions", systemImage: "checkmark.shield")
            if let catalog {
                VStack(spacing: 4) {
                    ForEach(catalog.options) { option in
                        VStack(spacing: 0) {
                            Button {
                                guard applying == nil else { return }
                                if option.isDangerous {
                                    withMizarAnimation(.mizarSmooth) {
                                        confirming = confirming == option ? nil : option
                                    }
                                } else {
                                    Task { await apply(option) }
                                }
                            } label: {
                                row(option, current: current)
                            }
                            .buttonStyle(.pressable(scale: 0.98))
                            .disabled(applying != nil && applying != option.value)
                            .accessibilityIdentifier("permission.row.\(option.value)")
                            if confirming == option {
                                confirm(option)
                            }
                        }
                    }
                }
                .padding(.horizontal, AppleComposerMetrics.listInset)
                if let failure {
                    Text(failure)
                        .font(.caption)
                        .foregroundStyle(Theme.waiting)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, AppleComposerMetrics.formInset)
                        .accessibilityIdentifier("permission.error")
                }
            } else {
                Text(conversationSettingsCopy("No cached permission list"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, AppleComposerMetrics.formInset)
            }
        }
        .padding(.bottom, 12)
        .task { await model.loadCatalogs() }
    }

    private func row(_ option: PermissionOption, current: String?) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(option.title)
                    .font(.body.weight(option.value == current ? .semibold : .regular))
                if let detail = option.detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if applying == option.value {
                ProgressView().controlSize(.mini)
            } else if option.value == current {
                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.accentText)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: AppleComposerMetrics.listRadius, style: .continuous)
                .fill(Color(.quaternarySystemFill)),
        )
    }

    private func confirm(_ option: PermissionOption) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Allow full access?")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.waiting)
            Text("The agent will run commands and change files anywhere on this computer without asking.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                Task { await apply(option) }
            } label: {
                Text("Allow").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .tint(Theme.waiting)
            .accessibilityIdentifier("permission.confirm")
        }
        .padding(12)
    }

    private func apply(_ option: PermissionOption) async {
        guard applying == nil else { return }
        confirming = nil
        failure = nil
        applying = option.value
        let result = await model.setPermission(option.value, sessionId: bridge.sessionId)
        applying = nil
        if !model.isLocalAgentMode, model.pendingSessionSettings?.permissionPreset == option.value {
            await bridge.onApplied()
            bridge.onDismiss()
            return
        }
        guard let result, result.commandResult.succeeded else {
            let hostSaid = result?.commandResult.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            failure = hostSaid.isEmpty
                ? String(localized: "The permission did not change. Try again.")
                : hostSaid
            return
        }
        await bridge.onApplied()
        bridge.onDismiss()
    }
}

private struct AppleEnhanceCard: View {
    var bridge: AppleComposerBridge

    var body: some View {
        ComposerEnhancePanel(
            availability: bridge.enhanceAvailability,
            onPick: { bridge.onEnhance($0) },
            onOpenSettings: { bridge.onOpenSettings() },
            width: nil,
        )
    }
}
