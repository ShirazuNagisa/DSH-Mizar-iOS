//
//  AppleMorphFlightOverlay.swift
//  DSH-Mizar
//
//  Apple Design's in-place morph: the words tint blue and turn white where the
//  operator typed them, while the media previews lift out of the capsule and
//  settle into the message's own geometry.
//

import MizarKit
import SwiftUI
import UIKit

/// The flying copy of an Apple Design send, driven by one animated progress.
struct AppleMorphFlightOverlay: View, @MainActor Animatable {
    var flight: AppleMorphFlight

    @Environment(\.colorScheme) private var colorScheme

    var animatableData: CGFloat {
        get { flight.progress }
        set { flight.progress = newValue }
    }

    var body: some View {
        let p = min(max(flight.progress, 0), 1)
        ZStack(alignment: .topLeading) {
            if let toMedia = flight.toMedia, !flight.drafts.isEmpty {
                mediaLayer(toMedia: toMedia, progress: p)
            }
            if !flight.isMediaOnly, let toBubble = flight.toBubble {
                textLayer(toBubble: toBubble, progress: p)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Media

    @ViewBuilder
    private func mediaLayer(toMedia: CGRect, progress: CGFloat) -> some View {
        let images = flight.drafts.filter(\.isImage)
        let files = flight.drafts.filter { !$0.isImage }
        if !images.isEmpty {
            if images.count == 1, let draft = images.first {
                if let from = visibleSource(draft) {
                    let rect = AppleMorphFlightMath.interpolatedMediaFrame(
                        from: from,
                        to: toMedia,
                        progress: progress,
                    )
                    let corner = 15 + (16 - 15) * progress
                    flyingCard(draft, cornerRadius: corner)
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                }
            } else {
                let capped = Array(images.prefix(4))
                let poseCount = capped.count
                let topSize = PhotoStackView.cardSize(forAspectRatio: images.first?.aspectRatio ?? 1)
                let targetLayer = CGRect(
                    x: toMedia.midX - topSize.width / 2,
                    y: toMedia.midY - topSize.height / 2,
                    width: topSize.width,
                    height: topSize.height,
                )
                ForEach(Array(capped.enumerated()), id: \.element.id) { index, draft in
                    if let from = visibleSource(draft) {
                        let rect = AppleMorphFlightMath.interpolatedMediaFrame(
                            from: from,
                            to: targetLayer,
                            progress: progress,
                        )
                        let pose = AppleMorphFlightMath.stackPose(
                            index: index,
                            count: poseCount,
                            progress: progress,
                        )
                        let corner = 15 + (16 - 15) * progress
                        flyingCard(draft, cornerRadius: corner)
                            .frame(width: rect.width, height: rect.height)
                            .scaleEffect(pose.scale)
                            .rotationEffect(.degrees(pose.angle))
                            .offset(x: pose.offsetX)
                            .position(x: rect.midX, y: rect.midY)
                            .zIndex(Double(10 - index))
                    }
                }
            }
        } else if !files.isEmpty {
            ForEach(Array(files.prefix(4))) { draft in
                if let from = visibleSource(draft) {
                    let rect = AppleMorphFlightMath.interpolatedMediaFrame(
                        from: from,
                        to: toMedia,
                        progress: progress,
                    )
                    let corner = 15 + (16 - 15) * progress
                    FileFlightCard(draft: draft, cornerRadius: corner)
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                }
            }
        }
    }

    private func visibleSource(_ draft: AttachmentDraft) -> CGRect? {
        guard let from = flight.fromAttachmentFrames[draft.id],
              AppleSendLaunchPayload.isVisibleInCapsule(from, capsule: flight.fromCapsule)
        else { return nil }
        return from
    }

    private func flyingCard(_ draft: AttachmentDraft, cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return ZStack {
            if let image = draft.thumbnail ?? UIImage(data: draft.data) {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
            } else {
                Color.primary.opacity(0.06)
                Image(systemName: draft.isImage ? "photo" : "doc")
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(.tertiary)
            }
        }
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(.quaternary, lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
    }

    // MARK: - Text

    private func textLayer(toBubble: CGRect, progress: CGFloat) -> some View {
        let frame = AppleMorphFlightMath.interpolatedTextFrame(
            fromField: flight.fromField,
            fromCapsule: flight.fromCapsule,
            toBubble: toBubble,
            progress: progress,
        )
        let tint = AppleMorphFlightMath.bubbleTintOpacity(progress: progress)
        let whiteOpacity = AppleMorphFlightMath.whiteTextOpacity(progress: progress)
        let radius = AppleMorphFlightMath.interpolatedTextCornerRadius(progress: progress)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let fill = colorScheme == .dark ? ConversationAppleMetrics.nightBubble : Color.accentColor
        let horizontalPadding = ConversationAppleMetrics.bubblePaddingH * progress
        let verticalPadding = ConversationAppleMetrics.bubblePaddingV * progress
        let content = flight.rawUserText.isEmpty ? flight.text : flight.rawUserText
        return ZStack {
            Text(content)
                .foregroundStyle(.primary)
                .opacity(1 - whiteOpacity)
                .fixedSize(horizontal: false, vertical: true)
            Text(content)
                .foregroundStyle(Color.white)
                .opacity(whiteOpacity)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, verticalPadding)
        .frame(width: frame.width, height: frame.height, alignment: .leading)
        .background {
            shape.fill(fill.opacity(tint))
        }
        .overlay {
            if colorScheme == .dark {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.42 * tint),
                            Color.white.opacity(0),
                        ],
                        startPoint: .top,
                        endPoint: .center,
                    ),
                    lineWidth: 0.5,
                )
            }
        }
        .clipShape(shape)
        .position(x: frame.midX, y: frame.midY)
    }
}

private struct FileFlightCard: View {
    let draft: AttachmentDraft
    let cornerRadius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        HStack(spacing: 8) {
            if draft.fileExtension == "pdf", let thumb = draft.thumbnail {
                Image(uiImage: thumb)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 24, height: 30)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            } else {
                Image(systemName: "doc.fill")
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(Theme.accentText)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: draft.name)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.045))
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
        }
    }

    private var detail: String {
        let ext = draft.fileExtension.uppercased()
        let size = draft.formattedByteSize
        return ext.isEmpty ? size : "\(ext) · \(size)"
    }
}

// MARK: - Pending Apple Design turn

/// The optimistic Apple Design stand-in: media and/or bubble, restrained
/// upload progress, and a light retry/edit bar when a send fails.
struct PendingOutgoingTurn: View {
    let message: OutgoingMessage
    let sessionId: String
    var onBubbleFrame: (UUID, CGRect) -> Void = { _, _ in }
    var onMediaFrame: (UUID, CGRect) -> Void = { _, _ in }
    var onRetry: (UUID) -> Void = { _ in }
    var onReturnToEditor: (UUID) -> Void = { _ in }

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 56)
            VStack(alignment: .trailing, spacing: 5) {
                mediaSection
                if !message.isMediaOnly {
                    bubble
                }
                if case .failed(let reason) = message.uploadState {
                    failureBar(reason)
                }
            }
        }
    }

    // MARK: Media

    @ViewBuilder
    private var mediaSection: some View {
        if !message.drafts.isEmpty {
            VStack(alignment: .trailing, spacing: 6) {
                let images = message.drafts.filter(\.isImage)
                let files = message.drafts.filter { !$0.isImage }
                if !images.isEmpty {
                    imageGroup(Array(images))
                        .opacity(message.landed ? 1 : 0)
                        .onGeometryChange(for: CGRect.self) { [space = SessionDetailView.space] proxy in
                            proxy.frame(in: .named(space))
                        } action: { frame in
                            onMediaFrame(message.id, frame)
                        }
                }
                if !files.isEmpty {
                    fileGroup(files)
                        .opacity(message.landed ? 1 : 0)
                        .onGeometryChange(for: CGRect.self) { [space = SessionDetailView.space] proxy in
                            proxy.frame(in: .named(space))
                        } action: { frame in
                            if images.isEmpty {
                                onMediaFrame(message.id, frame)
                            }
                        }
                }
            }
        }
    }

    @ViewBuilder
    private func imageGroup(_ images: [AttachmentDraft]) -> some View {
        if images.count == 1, let draft = images.first {
            let size = UserMediaSizing.singleImageSize(aspectRatio: draft.aspectRatio)
            let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
            ZStack {
                if let image = draft.thumbnail ?? UIImage(data: draft.data) {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .frame(width: size.width, height: size.height)
                        .clipped()
                } else {
                    shape.fill(Color.primary.opacity(0.06))
                    Image(systemName: "photo")
                        .font(.system(size: 22, weight: .light))
                        .foregroundStyle(.tertiary)
                }
                progressOverlay(cornerRadius: 16)
            }
            .frame(width: size.width, height: size.height)
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(.quaternary, lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
        } else {
            let capped = Array(images.prefix(4))
            let cards = capped.map { draft in
                PhotoStackCard(
                    id: draft.id.uuidString,
                    image: draft.thumbnail ?? UIImage(data: draft.data),
                    aspectRatio: draft.aspectRatio,
                    isLoading: false,
                    alt: draft.shortLabel,
                    uploadProgress: nil,
                )
            }
            let topSize = PhotoStackView.cardSize(forAspectRatio: capped.first?.aspectRatio ?? 1)
            ZStack {
                PhotoStackView(cards: cards, alignment: .trailing)
                progressOverlay(cornerRadius: 16)
                    .frame(width: topSize.width, height: topSize.height)
            }
        }
    }

    @ViewBuilder
    private func fileGroup(_ files: [AttachmentDraft]) -> some View {
        if files.count == 1, let draft = files.first {
            ZStack {
                fileCard(draft, grouped: false)
                progressOverlay(cornerRadius: 16)
            }
            .frame(maxWidth: 230, alignment: .leading)
        } else {
            let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
            ZStack {
                VStack(spacing: 0) {
                    ForEach(Array(files.enumerated()), id: \.element.id) { index, draft in
                        if index > 0 {
                            Rectangle()
                                .fill(Color.primary.opacity(0.12))
                                .frame(height: 0.5)
                                .padding(.leading, 54)
                        }
                        fileCard(draft, grouped: true)
                    }
                }
                .padding(5)
                .background(Color.primary.opacity(0.045), in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                progressOverlay(cornerRadius: 20)
            }
            .frame(maxWidth: 230, alignment: .leading)
        }
    }

    private func fileCard(_ draft: AttachmentDraft, grouped: Bool) -> some View {
        let radius: CGFloat = grouped ? 15 : 16
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return HStack(spacing: 11) {
            fileIcon(draft)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: draft.name)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: fileDetail(draft))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, grouped ? 9 : 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if !grouped {
                shape.fill(Color.primary.opacity(0.045))
            }
        }
        .overlay {
            if !grouped {
                shape.strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
            }
        }
        .contentShape(shape)
    }

    @ViewBuilder
    private func fileIcon(_ draft: AttachmentDraft) -> some View {
        if draft.fileExtension == "pdf", let thumb = draft.thumbnail {
            Image(uiImage: thumb)
                .resizable()
                .scaledToFill()
                .frame(width: 34, height: 42)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(.quaternary, lineWidth: 0.5)
                }
        } else {
            DeliveredFileIcon(kind: PreviewKind(fileName: draft.name), size: 34)
        }
    }

    private func fileDetail(_ draft: AttachmentDraft) -> String {
        let ext = draft.fileExtension.uppercased()
        let size = draft.formattedByteSize
        return ext.isEmpty ? size : "\(ext) · \(size)"
    }

    // MARK: Upload progress

    private var mediaProgress: Double? {
        guard !message.drafts.isEmpty else { return nil }
        switch message.uploadState {
        case .uploading(let value):
            return min(max(value, 0), 1)
        case .sending:
            return 0.05
        case .failed:
            return nil
        }
    }

    private var showsProgressOverlay: Bool {
        guard let value = mediaProgress else { return false }
        return value < 0.999
    }

    private func progressOverlay(cornerRadius: CGFloat) -> some View {
        UploadProgressOverlay(
            progress: mediaProgress ?? 0,
            cornerRadius: cornerRadius,
        )
        .opacity(showsProgressOverlay ? 1 : 0)
        .animation(.easeOut(duration: 0.22), value: showsProgressOverlay)
        .animation(.easeOut(duration: 0.18), value: mediaProgress)
    }

    // MARK: Bubble

    private var bubble: some View {
        let radius = ConversationAppleMetrics.bubbleRadius
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let fill = colorScheme == .dark
            ? ConversationAppleMetrics.nightBubble
            : Color.accentColor
        let content = message.rawUserText.isEmpty ? message.text : message.rawUserText
        return Text(content)
            .foregroundStyle(Color.white)
            .tint(.white)
            .padding(.horizontal, ConversationAppleMetrics.bubblePaddingH)
            .padding(.vertical, ConversationAppleMetrics.bubblePaddingV)
            .background {
                shape.fill(fill)
            }
            .overlay {
                if colorScheme == .dark {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.42), Color.white.opacity(0)],
                            startPoint: .top,
                            endPoint: .center,
                        ),
                        lineWidth: 0.5,
                    )
                }
            }
            .opacity(message.landed ? 1 : 0)
            .onGeometryChange(for: CGRect.self) { [space = SessionDetailView.space] proxy in
                proxy.frame(in: .named(space))
            } action: { frame in
                onBubbleFrame(message.id, frame)
            }
            .accessibilityHidden(true)
    }

    // MARK: Failure

    private func failureBar(_ reason: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.caption)
                .foregroundStyle(Theme.failed)
            Text(reason)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Button {
                onRetry(message.id)
            } label: {
                Text("Retry")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                    .overlay {
                        Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("message.pending.retry")
            Button {
                onReturnToEditor(message.id)
            } label: {
                Text("Edit")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                    .overlay {
                        Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("message.pending.edit")
        }
        .padding(.trailing, 2)
        .frame(maxWidth: 300, alignment: .trailing)
    }
}

private struct UploadProgressOverlay: View {
    let progress: Double
    let cornerRadius: CGFloat

    var body: some View {
        let clamped = max(0.08, min(max(progress, 0), 1))
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            shape.fill(Color.black.opacity(0.18))
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.28), lineWidth: 2.5)
                Circle()
                    .trim(from: 0, to: clamped)
                    .stroke(
                        Color.white,
                        style: StrokeStyle(lineWidth: 2.5, lineCap: .round),
                    )
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 24, height: 24)
        }
        .allowsHitTesting(false)
    }
}
