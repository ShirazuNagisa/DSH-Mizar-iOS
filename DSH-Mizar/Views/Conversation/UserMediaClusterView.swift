//
//  UserMediaClusterView.swift
//  DSH-Mizar
//
//  The operator's sent media in Apple Design: one restrained photo card, a
//  right-aligned Photo Stack for several photos, and a rich file card or
//  concentric group card for documents. Classic never draws this.
//

import MizarKit
import SwiftUI
import UIKit

/// The restrained geometry for an operator's single sent photo.
enum UserMediaSizing {
    static let maxWidth: CGFloat = 165
    static let maxHeight: CGFloat = 200
    static let minEdge: CGFloat = 64

    /// Fit the photo's shape inside 165 × 200pt, never smaller than 64pt on
    /// either edge. The image itself fills this box, so extreme shapes crop
    /// softly rather than dominating the conversation.
    static func singleImageSize(aspectRatio: CGFloat) -> CGSize {
        let ratio = aspectRatio.isFinite && aspectRatio > 0 ? aspectRatio : 1
        var width = maxWidth
        var height = width / ratio
        if height > maxHeight {
            height = maxHeight
            width = height * ratio
        }
        width = min(max(width, minEdge), maxWidth)
        height = min(max(height, minEdge), maxHeight)
        return CGSize(width: width, height: height)
    }
}

struct UserMediaClusterView: View {
    let itemId: String
    let bundle: SentMediaBundle
    let sessionId: String

    @Environment(\.mediaGalleryController) private var gallery
    @Environment(\.mediaGalleryNamespace) private var galleryNamespace

    private var imageItems: [SentMediaItem] {
        bundle.items.filter(\.isImage)
    }

    private var fileItems: [SentMediaItem] {
        bundle.items.filter { !$0.isImage }
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if imageItems.count == 1, let item = imageItems.first {
                singleImage(item)
            } else if imageItems.count > 1 {
                imageStack(imageItems)
            }
            if !fileItems.isEmpty {
                UserSentFilesView(items: fileItems, sessionId: sessionId, itemId: itemId)
            }
        }
    }

    // MARK: - Images

    private func resolvedImage(for item: SentMediaItem) -> UIImage? {
        let store = SentMediaStore.shared
        return store.displayImage(for: item, sessionId: sessionId)
            ?? store.thumbnailImage(for: item, sessionId: sessionId)
    }

    private func aspectRatio(for item: SentMediaItem, image: UIImage?) -> CGFloat {
        if item.pixelWidth != nil, item.pixelHeight != nil { return item.aspectRatio }
        guard let image, image.size.height > 0 else { return 1 }
        return image.size.width / image.size.height
    }

    private func mediaGalleryItem(for item: SentMediaItem) -> MediaGalleryItem? {
        guard let image = resolvedImage(for: item) else { return nil }
        let width = item.pixelWidth ?? Double(image.size.width)
        let height = item.pixelHeight ?? Double(image.size.height)
        return MediaGalleryItem(
            id: "sent.\(item.id.uuidString)",
            image: image,
            title: item.name,
            pixelSize: CGSize(width: width, height: height),
            draftId: nil,
        )
    }

    private func singleImage(_ item: SentMediaItem) -> some View {
        let image = resolvedImage(for: item)
        let size = UserMediaSizing.singleImageSize(
            aspectRatio: aspectRatio(for: item, image: image),
        )
        let sourceID = "user.single.\(itemId).\(item.id.uuidString)"
        return Button {
            presentGallery(items: [item], initialIndex: 0, sourceID: sourceID)
        } label: {
            ZStack {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .frame(width: size.width, height: size.height)
                        .clipped()
                } else {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                    Image(systemName: "photo")
                        .font(.system(size: 22, weight: .light))
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(.quaternary, lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
        }
        .buttonStyle(.plain)
        .mediaGalleryTransitionSource(id: sourceID, in: galleryNamespace)
        .accessibilityIdentifier("user.media.image")
        .accessibilityLabel(Text(item.name))
        .accessibilityHint(Text("Opens the picture full screen"))
    }

    private func imageStack(_ items: [SentMediaItem]) -> some View {
        let sourcePrefix = "user.stack.\(itemId)"
        let cards = items.map { item -> PhotoStackCard in
            let image = resolvedImage(for: item)
            return PhotoStackCard(
                id: item.id.uuidString,
                image: image,
                aspectRatio: aspectRatio(for: item, image: image),
                isLoading: false,
                alt: item.name,
                uploadProgress: nil,
            )
        }
        return PhotoStackView(
            cards: cards,
            alignment: .trailing,
            sourcePrefix: sourcePrefix,
        ) { index, sourceID in
            presentGallery(items: items, initialIndex: index, sourceID: sourceID)
        }
        .accessibilityIdentifier("user.media.stack")
    }

    private func presentGallery(items: [SentMediaItem], initialIndex: Int, sourceID: String) {
        let pairs = items.enumerated().compactMap { index, item -> (Int, MediaGalleryItem)? in
            guard let galleryItem = mediaGalleryItem(for: item) else { return nil }
            return (index, galleryItem)
        }
        guard !pairs.isEmpty else { return }
        let index = pairs.firstIndex(where: { $0.0 == initialIndex }) ?? 0
        gallery?.present(
            items: pairs.map(\.1),
            initialIndex: index,
            sourceID: sourceID,
        )
    }
}

// MARK: - Files

private struct UserSentFilesView: View {
    let items: [SentMediaItem]
    let sessionId: String
    let itemId: String

    @Environment(PreviewCenter.self) private var preview: PreviewCenter?
    @State private var opens = 0

    var body: some View {
        Group {
            if items.count == 1, let item = items.first {
                card(item, index: 0, grouped: false)
                    .frame(maxWidth: 230, alignment: .leading)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 {
                            Rectangle()
                                .fill(Color.primary.opacity(0.12))
                                .frame(height: 0.5)
                                .padding(.leading, 54)
                        }
                        card(item, index: index, grouped: true)
                    }
                }
                .padding(5)
                .background(
                    Color.primary.opacity(0.045),
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous),
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5),
                )
                .frame(maxWidth: 230, alignment: .leading)
            }
        }
        .mizarFeedback(.selection, trigger: opens)
    }

    private func card(_ item: SentMediaItem, index: Int, grouped: Bool) -> some View {
        let radius: CGFloat = grouped ? 15 : 16
        return Button {
            open(item)
        } label: {
            HStack(spacing: 11) {
                fileIcon(item)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: item.name)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(verbatim: detail(item))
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
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(Color.primary.opacity(0.045))
                }
            }
            .overlay {
                if !grouped {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        }
        .buttonStyle(UserSentFilePressStyle(radius: radius, grouped: grouped))
        .accessibilityLabel(Text(verbatim: "\(item.name), \(detail(item))"))
        .accessibilityHint(Text("Opens the preview"))
        .accessibilityIdentifier("user.media.file.\(index)")
    }

    @ViewBuilder
    private func fileIcon(_ item: SentMediaItem) -> some View {
        let thumb = SentMediaStore.shared.thumbnailImage(for: item, sessionId: sessionId)
        if item.fileExtension == "pdf", let thumb {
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
            DeliveredFileIcon(kind: PreviewKind(fileName: item.name), size: 34)
        }
    }

    private func detail(_ item: SentMediaItem) -> String {
        let ext = item.fileExtension.uppercased()
        let size = item.formattedByteSize
        return ext.isEmpty ? size : "\(ext) · \(size)"
    }

    private func open(_ item: SentMediaItem) {
        guard let url = SentMediaStore.shared.localFileURL(for: item, sessionId: sessionId) else {
            return
        }
        preview?.presentLocalFile(url: url, name: item.name, sessionId: sessionId)
        opens += 1
    }
}

private struct UserSentFilePressStyle: ButtonStyle {
    var radius: CGFloat
    var grouped: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                if grouped, configuration.isPressed {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                }
            }
            .scaleEffect(!grouped && configuration.isPressed ? 0.96 : 1)
            .animation(
                configuration.isPressed ? .easeOut(duration: 0.08) : .mizarBouncy,
                value: configuration.isPressed,
            )
    }
}
