//
//  MediaGalleryLightbox.swift
//  DSH-Mizar
//
//  The shared multi-image gallery behind every picture in Apple Design: a
//  composer draft, a sent photo, a Photo Stack card and an inline answer image.
//  It presents with the system's own zoom transition when a source and a
//  namespace are available, and falls back to an ordinary presentation when a
//  snapshot or a unit test has neither.
//

import Observation
import SwiftUI
import UIKit

// MARK: - Model

struct MediaGalleryItem: Identifiable, Equatable {
    let id: String
    let image: UIImage
    let title: String?
    let pixelSize: CGSize
    let draftId: UUID?

    static func == (lhs: MediaGalleryItem, rhs: MediaGalleryItem) -> Bool {
        lhs.id == rhs.id
            && lhs.image === rhs.image
            && lhs.title == rhs.title
            && lhs.pixelSize == rhs.pixelSize
            && lhs.draftId == rhs.draftId
    }
}

struct MediaGalleryPresentation: Identifiable, Equatable {
    let id: UUID
    let items: [MediaGalleryItem]
    let initialIndex: Int
    let sourceID: String
    let onDeleteDraft: ((UUID) -> Void)?

    static func == (lhs: MediaGalleryPresentation, rhs: MediaGalleryPresentation) -> Bool {
        lhs.id == rhs.id
            && lhs.items == rhs.items
            && lhs.initialIndex == rhs.initialIndex
            && lhs.sourceID == rhs.sourceID
    }
}

/// The one gallery every conversation surface presents through.
@MainActor
@Observable
final class MediaGalleryController {
    var active: MediaGalleryPresentation?

    func present(
        items: [MediaGalleryItem],
        initialIndex: Int,
        sourceID: String,
        onDeleteDraft: ((UUID) -> Void)? = nil,
    ) {
        guard !items.isEmpty else { return }
        let clamped = min(max(0, initialIndex), items.count - 1)
        active = MediaGalleryPresentation(
            id: UUID(),
            items: items,
            initialIndex: clamped,
            sourceID: sourceID,
            onDeleteDraft: onDeleteDraft,
        )
    }

    func dismiss() {
        active = nil
    }
}

// MARK: - Environment

private struct MediaGalleryControllerKey: EnvironmentKey {
    static let defaultValue: MediaGalleryController? = nil
}

private struct MediaGalleryNamespaceKey: EnvironmentKey {
    static let defaultValue: Namespace.ID? = nil
}

extension EnvironmentValues {
    var mediaGalleryController: MediaGalleryController? {
        get { self[MediaGalleryControllerKey.self] }
        set { self[MediaGalleryControllerKey.self] = newValue }
    }

    var mediaGalleryNamespace: Namespace.ID? {
        get { self[MediaGalleryNamespaceKey.self] }
        set { self[MediaGalleryNamespaceKey.self] = newValue }
    }
}

extension View {
    /// Attach the zoom-transition source when a namespace exists; otherwise this
    /// is the untouched view, so snapshots and unit tests never need one.
    @ViewBuilder
    func mediaGalleryTransitionSource(
        id: String,
        in namespace: Namespace.ID?,
    ) -> some View {
        if let namespace {
            matchedTransitionSource(id: id, in: namespace)
        } else {
            self
        }
    }
}

// MARK: - Lightbox

struct MediaGalleryLightbox: View {
    let presentation: MediaGalleryPresentation
    let namespace: Namespace.ID?
    let onDismiss: () -> Void

    @State private var items: [MediaGalleryItem]
    @State private var currentIndex: Int
    @State private var dragDismiss: CGFloat = 0

    init(
        presentation: MediaGalleryPresentation,
        namespace: Namespace.ID? = nil,
        onDismiss: @escaping () -> Void,
    ) {
        self.presentation = presentation
        self.namespace = namespace
        self.onDismiss = onDismiss
        let items = presentation.items
        let index = min(max(0, presentation.initialIndex), max(0, items.count - 1))
        _items = State(initialValue: items)
        _currentIndex = State(initialValue: index)
    }

    private var currentItem: MediaGalleryItem? {
        guard items.indices.contains(currentIndex) else { return items.first }
        return items[currentIndex]
    }

    var body: some View {
        if let namespace {
            content
                .navigationTransition(.zoom(sourceID: presentation.sourceID, in: namespace))
        } else {
            content
        }
    }

    private var content: some View {
        ZStack {
            Color.black
                .opacity(max(0.55, 0.97 - Double(max(0, dragDismiss)) / 2400))
                .ignoresSafeArea()

            TabView(selection: $currentIndex) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    MediaGalleryPage(
                        item: item,
                        dragDismiss: $dragDismiss,
                        onDismiss: onDismiss,
                    )
                    .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 0)
                bottomCaption
            }
        }
        .statusBarHidden()
        .accessibilityIdentifier("mediaGallery.lightbox")
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            if items.count > 1 {
                Text(verbatim: "\(currentIndex + 1) / \(items.count)")
                    .font(.footnote.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay {
                        Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.5)
                    }
                    .accessibilityIdentifier("mediaGallery.page")
            }
            Spacer(minLength: 0)
            if canDeleteCurrent {
                circleButton(
                    symbol: "trash",
                    identifier: "mediaGallery.delete",
                    label: Text("Delete"),
                    action: deleteCurrentDraft,
                )
            }
            circleButton(
                symbol: "xmark",
                identifier: "mediaGallery.close",
                label: Text("Close"),
                action: onDismiss,
            )
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var bottomCaption: some View {
        VStack(spacing: 2) {
            if let title = currentItem?.title, !title.isEmpty {
                Text(title)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            if let size = currentItem?.pixelSize {
                Text(verbatim: "\(Int(size.width)) × \(Int(size.height))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 20)
    }

    private var canDeleteCurrent: Bool {
        presentation.onDeleteDraft != nil && currentItem?.draftId != nil
    }

    private func circleButton(
        symbol: String,
        identifier: String,
        label: Text,
        action: @escaping () -> Void,
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(.ultraThinMaterial, in: Circle())
                .overlay {
                    Circle().strokeBorder(.white.opacity(0.18), lineWidth: 0.5)
                }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
        .accessibilityLabel(label)
    }

    private func deleteCurrentDraft() {
        guard let onDeleteDraft = presentation.onDeleteDraft,
              let item = currentItem,
              let draftId = item.draftId,
              items.indices.contains(currentIndex) else { return }
        let removedIndex = currentIndex
        onDeleteDraft(draftId)
        withMizarAnimation(.mizarSmooth) {
            items.remove(at: removedIndex)
            if !items.isEmpty {
                currentIndex = min(removedIndex, items.count - 1)
            }
        }
        if items.isEmpty {
            onDismiss()
        }
    }
}

// MARK: - One page

private struct MediaGalleryPage: View {
    let item: MediaGalleryItem
    @Binding var dragDismiss: CGFloat
    let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scale: CGFloat = 1
    @State private var committedScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var committedOffset: CGSize = .zero

    private var isZoomed: Bool { scale > 1.01 }

    var body: some View {
        Image(uiImage: item.image)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .scaleEffect(scale)
            .offset(x: offset.width, y: offset.height + dragDismiss)
            .contentShape(.rect)
            .gesture(zoom)
            .simultaneousGesture(pan)
            .onTapGesture(count: 2) { toggleZoom() }
            .accessibilityLabel(Text(item.title ?? ""))
            .accessibilityIdentifier("mediaGallery.page.image")
    }

    private var zoom: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                scale = min(4, max(1, committedScale * value.magnification))
            }
            .onEnded { _ in
                committedScale = scale
                if !isZoomed {
                    resetPan()
                    committedScale = 1
                    scale = 1
                }
            }
    }

    private var pan: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                if isZoomed {
                    offset = CGSize(
                        width: committedOffset.width + value.translation.width,
                        height: committedOffset.height + value.translation.height,
                    )
                } else if abs(value.translation.height) >= abs(value.translation.width) || dragDismiss > 0 {
                    dragDismiss = max(0, value.translation.height)
                }
            }
            .onEnded { value in
                if isZoomed {
                    committedOffset = offset
                    return
                }
                if value.translation.height > 120 || value.predictedEndTranslation.height > 260 {
                    onDismiss()
                } else if dragDismiss != 0 {
                    withMizarAnimation(.mizarSmooth) { dragDismiss = 0 }
                }
            }
    }

    private func toggleZoom() {
        withMizarAnimation(reduceMotion ? .mizarFade : .mizarSmooth) {
            if isZoomed {
                scale = 1
                committedScale = 1
                resetPan()
            } else {
                scale = 2.5
                committedScale = 2.5
            }
        }
    }

    private func resetPan() {
        offset = .zero
        committedOffset = .zero
    }
}
