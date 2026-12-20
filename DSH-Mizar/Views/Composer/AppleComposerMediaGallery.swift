//
//  AppleComposerMediaGallery.swift
//  DSH-Mizar
//
//  The Apple Design composer's single-container media gallery. It lives at the
//  top of the capsule, inside the editor's own scroll axis, and shows photos
//  and files as one horizontal row of previews with a two-stage mist-dissolve
//  removal.
//

import MizarKit
import SwiftUI
import UIKit

struct AppleComposerMediaGallery: View {
    var drafts: [AttachmentDraft]
    var progress: AttachmentProgress?
    var onRemove: (UUID) -> Void
    var onPreview: ((AttachmentDraft) -> Void)?
    /// The session gallery's namespace, when this nested hosting controller is
    /// handed one. Cards use it to match their zoom-transition source.
    var galleryNamespace: Namespace.ID? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var removingIDs: Set<UUID> = []

    /// The full media header height (gallery row + divider) the editor reserves
    /// as `contentInset.top`.
    static func headerHeight(for drafts: [AttachmentDraft]) -> CGFloat {
        guard !drafts.isEmpty else { return 0 }
        let row = AppleComposerMetrics.mediaRowHeight(
            hasImage: drafts.contains(where: \.isImage),
        )
        return AppleComposerMetrics.mediaInset
            + row
            + AppleComposerMetrics.mediaDividerVerticalGap
            + 0.5
    }

    private var hasImage: Bool { drafts.contains(where: \.isImage) }
    private var rowHeight: CGFloat { AppleComposerMetrics.mediaRowHeight(hasImage: hasImage) }

    var body: some View {
        VStack(spacing: AppleComposerMetrics.mediaDividerVerticalGap) {
            GeometryReader { proxy in
                let visibleWidth = max(0, proxy.size.width - AppleComposerMetrics.mediaInset * 2)
                ScrollViewReader { reader in
                    ScrollView(.horizontal) {
                        HStack(spacing: AppleComposerMetrics.mediaSpacing) {
                            ForEach(drafts) { draft in
                                card(draft, visibleWidth: visibleWidth)
                                    .id(draft.id)
                            }
                        }
                        .padding(.horizontal, AppleComposerMetrics.mediaInset)
                        .padding(.top, AppleComposerMetrics.mediaInset)
                        .animation(
                            reduceMotion ? nil : .spring(duration: 0.34, bounce: 0),
                            value: drafts.map(\.id),
                        )
                    }
                    .scrollIndicators(.hidden)
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                    .onChange(of: drafts.count) { old, new in
                        guard new > old, let last = drafts.last else { return }
                        withAnimation(reduceMotion ? nil : .spring(duration: 0.34, bounce: 0)) {
                            reader.scrollTo(last.id, anchor: .trailing)
                        }
                    }
                }
            }
            .frame(height: rowHeight + AppleComposerMetrics.mediaInset)

            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(height: 0.5)
                .padding(.horizontal, 14)
        }
    }

    // MARK: - Cards

    private func card(_ draft: AttachmentDraft, visibleWidth: CGFloat) -> some View {
        let width = cardWidth(draft, visibleWidth: visibleWidth)
        let removing = removingIDs.contains(draft.id)
        let radius = AppleComposerMetrics.mediaCornerRadius
        return ZStack(alignment: .topTrailing) {
            previewButton(draft)
                .frame(width: width, height: rowHeight)

            removeButton(draft)
                .padding(6)
        }
        .frame(width: width, height: rowHeight)
        .background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(Color(.tertiarySystemFill)),
        )
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(.quaternary, lineWidth: 0.5)
        }
        .overlay(alignment: .bottom) {
            progressBar(draft)
        }
        .mediaGalleryTransitionSource(
            id: draft.isImage ? "composer.draft.\(draft.id.uuidString)" : "",
            in: draft.isImage ? galleryNamespace : nil,
        )
        .scaleEffect(removing && !reduceMotion ? 0.78 : 1)
        .blur(radius: removing && !reduceMotion ? 14 : 0)
        .opacity(removing ? 0 : 1)
        .animation(.easeOut(duration: 0.19), value: removing)
        .onGeometryChange(for: CGRect.self) { proxy in
            // Measured in global space and shifted by the container's origin,
            // so the result is in `named(SessionDetailView.space)` even across
            // this nested UIHostingController boundary.
            proxy.frame(in: .global)
        } action: { global in
            guard !removing else { return }
            let origin = ComposerGeometry.shared.sessionOriginInGlobal
            ComposerGeometry.shared.attachmentFrames[draft.id] = CGRect(
                x: global.minX - origin.x,
                y: global.minY - origin.y,
                width: global.width,
                height: global.height,
            )
        }
        .onDisappear {
            ComposerGeometry.shared.attachmentFrames[draft.id] = nil
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer.attachment")
    }

    private func cardWidth(_ draft: AttachmentDraft, visibleWidth: CGFloat) -> CGFloat {
        if draft.isImage {
            return AppleComposerMetrics.mediaImageWidth(
                aspectRatio: draft.aspectRatio,
                visibleWidth: visibleWidth,
            )
        }
        return hasImage
            ? AppleComposerMetrics.mediaFileCardVerticalWidth
            : AppleComposerMetrics.mediaFileCardHorizontalWidth
    }

    @ViewBuilder
    private func previewButton(_ draft: AttachmentDraft) -> some View {
        if let onPreview {
            Button {
                onPreview(draft)
            } label: {
                cardContent(draft)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: draft.shortLabel))
        } else {
            cardContent(draft)
        }
    }

    @ViewBuilder
    private func cardContent(_ draft: AttachmentDraft) -> some View {
        if draft.isImage {
            imageContent(draft)
        } else if hasImage {
            verticalFileContent(draft)
        } else {
            horizontalFileContent(draft)
        }
    }

    @ViewBuilder
    private func imageContent(_ draft: AttachmentDraft) -> some View {
        if let thumbnail = draft.thumbnail {
            Image(uiImage: thumbnail)
                .resizable()
                .scaledToFill()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .accessibilityLabel(Text(verbatim: draft.shortLabel))
        } else {
            Image(systemName: "photo")
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(Theme.accentText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel(Text(verbatim: draft.shortLabel))
        }
    }

    private func verticalFileContent(_ draft: AttachmentDraft) -> some View {
        let isPDF = draft.mediaType == "application/pdf" || draft.fileExtension == "pdf"
        return VStack(spacing: 0) {
            if isPDF, let thumbnail = draft.thumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity)
                    .frame(height: 92)
                    .clipped()
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "doc.richtext.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(4)
                            .background(.black.opacity(0.45), in: Circle())
                            .padding(5)
                    }
            } else {
                Image(systemName: fileSymbol(draft))
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(fileTint(draft))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: draft.name)
                    .font(.caption2.weight(.medium))
                    .lineLimit(2)
                    .truncationMode(.middle)
                Text(verbatim: fileSubtitle(draft))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(.ultraThinMaterial)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func horizontalFileContent(_ draft: AttachmentDraft) -> some View {
        let isPDF = draft.mediaType == "application/pdf" || draft.fileExtension == "pdf"
        return HStack(spacing: 10) {
            if isPDF, let thumbnail = draft.thumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 44, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .stroke(.quaternary, lineWidth: 0.5)
                    }
            } else {
                Image(systemName: fileSymbol(draft))
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(fileTint(draft))
                    .frame(width: 44, height: 56)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: draft.name)
                    .font(.footnote.weight(.medium))
                    .lineLimit(2)
                    .truncationMode(.middle)
                Text(verbatim: fileSubtitle(draft))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 10)
        .padding(.trailing, 28)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    // MARK: - Remove & progress

    private func removeButton(_ draft: AttachmentDraft) -> some View {
        Button {
            guard !removingIDs.contains(draft.id) else { return }
            removingIDs.insert(draft.id)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.19) {
                ComposerGeometry.shared.attachmentFrames[draft.id] = nil
                onRemove(draft.id)
            }
        } label: {
            ZStack {
                Circle().fill(.ultraThinMaterial)
                Circle().fill(Color.black.opacity(0.48))
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: 22, height: 22)
            .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(format: String(localized: "Remove %@"), draft.shortLabel))
        .accessibilityIdentifier("composer.attachment.remove")
    }

    @ViewBuilder
    private func progressBar(_ draft: AttachmentDraft) -> some View {
        if let value = progress?.value(for: draft.id), value > 0, value < 1 {
            GeometryReader { geometry in
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: max(2, geometry.size.width * value))
            }
            .frame(height: 3)
            .padding(.horizontal, 4)
            .padding(.bottom, 4)
            .accessibilityHidden(true)
        }
    }

    // MARK: - File presentation

    private func fileSubtitle(_ draft: AttachmentDraft) -> String {
        let ext = draft.fileExtension.uppercased()
        let size = draft.formattedByteSize
        return ext.isEmpty ? size : "\(ext) · \(size)"
    }

    private func fileSymbol(_ draft: AttachmentDraft) -> String {
        switch draft.fileExtension {
        case "pdf": "doc.richtext.fill"
        case "zip", "gz", "tar", "rar", "7z": "doc.zipper"
        case "swift", "js", "ts", "py", "go", "rs", "rb", "java", "c", "h", "cpp", "json", "yml", "yaml", "xml", "html", "css":
            "chevron.left.forwardslash.chevron.right"
        case "txt", "md", "rtf", "csv", "log": "doc.text.fill"
        case "png", "jpg", "jpeg", "heic", "gif", "webp": "photo.fill"
        default: "doc.fill"
        }
    }

    private func fileTint(_ draft: AttachmentDraft) -> Color {
        switch draft.fileExtension {
        case "pdf": .red
        case "zip", "gz", "tar", "rar", "7z": .orange
        case "swift", "js", "ts", "py", "go", "rs", "rb", "java", "c", "h", "cpp", "json", "yml", "yaml", "xml", "html", "css":
            .purple
        case "txt", "md", "rtf", "csv", "log": Theme.accentText
        case "png", "jpg", "jpeg", "heic", "gif", "webp": .green
        default: Theme.accentText
        }
    }
}
