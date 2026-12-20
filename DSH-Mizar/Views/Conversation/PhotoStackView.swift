//
//  PhotoStackView.swift
//  DSH-Mizar
//
//  Apple Design's restrained Photo Stack: a compact held deck of photos with a
//  direct horizontal flick to rotate the top card to the back. Shared by the
//  operator's multi-photo send and an answer's consecutive images.
//

import SwiftUI
import UIKit

enum PhotoStackAlignment: Equatable {
    case trailing
    case leading
}

struct PhotoStackCard: Identifiable, Equatable {
    let id: String
    let image: UIImage?
    let aspectRatio: CGFloat
    let isLoading: Bool
    let alt: String?
    let uploadProgress: Double?

    init(
        id: String,
        image: UIImage?,
        aspectRatio: CGFloat = 1,
        isLoading: Bool = false,
        alt: String? = nil,
        uploadProgress: Double? = nil,
    ) {
        self.id = id
        self.image = image
        self.aspectRatio = aspectRatio
        self.isLoading = isLoading
        self.alt = alt
        self.uploadProgress = uploadProgress
    }

    static func == (lhs: PhotoStackCard, rhs: PhotoStackCard) -> Bool {
        lhs.id == rhs.id
            && lhs.image === rhs.image
            && lhs.aspectRatio == rhs.aspectRatio
            && lhs.isLoading == rhs.isLoading
            && lhs.alt == rhs.alt
            && lhs.uploadProgress == rhs.uploadProgress
    }
}

struct PhotoStackView: View {
    let cards: [PhotoStackCard]
    var alignment: PhotoStackAlignment = .trailing
    var sourcePrefix: String = "photoStack"
    var onTap: ((Int, String) -> Void)? = nil

    @Environment(\.mediaGalleryNamespace) private var galleryNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var activeIndex = 0
    @State private var dragX: CGFloat = 0
    @State private var flyingCardID: String?
    @State private var flyingX: CGFloat = 0
    @State private var isFlipping = false

    /// The restrained top-card size: about 152 × 176pt at its base, nudged by
    /// the photo's shape inside the 140...170 × 124...184pt envelope.
    static func cardSize(forAspectRatio aspectRatio: CGFloat) -> CGSize {
        let ratio = aspectRatio.isFinite && aspectRatio > 0 ? aspectRatio : 1
        var width = min(max(176 * ratio, 140), 170)
        var height = width / ratio
        if height > 184 {
            height = 184
            width = height * ratio
        }
        if height < 124 {
            height = 124
        }
        width = min(max(width, 140), 170)
        height = min(max(height, 124), 184)
        return CGSize(width: width, height: height)
    }

    static func angles(for alignment: PhotoStackAlignment) -> [Double] {
        alignment == .trailing
            ? [0, -4.5, 5.5, -7.5]
            : [0, 4.5, -5.5, 7.5]
    }

    static func offsets(for alignment: PhotoStackAlignment) -> [CGFloat] {
        alignment == .trailing ? [0, -6, 5, -9] : [0, 6, -5, 9]
    }

    private static let scales: [CGFloat] = [1.0, 0.96, 0.92, 0.88]

    private var cardCount: Int { cards.count }

    private var clampedIndex: Int {
        guard cardCount > 0 else { return 0 }
        return min(max(activeIndex, 0), cardCount - 1)
    }

    private var topCard: PhotoStackCard? {
        guard cardCount > 0 else { return nil }
        return cards[clampedIndex % cardCount]
    }

    private var topSize: CGSize {
        Self.cardSize(forAspectRatio: topCard?.aspectRatio ?? 1)
    }

    var body: some View {
        Group {
            if cardCount == 0 {
                EmptyView()
            } else if reduceMotion {
                reducedMotionContent
            } else {
                deck
            }
        }
        .mizarFeedback(.selection, trigger: activeIndex)
    }

    // MARK: - Deck

    private var deck: some View {
        let size = topSize
        let layers = visibleLayers
        let angles = Self.angles(for: alignment)
        let offsets = Self.offsets(for: alignment)
        return ZStack {
            ForEach(layers, id: \.card.id) { layer in
                let isTop = layer.layer == 0
                cardFace(layer.card, size: size)
                    .frame(width: size.width, height: size.height)
                    .clipShape(cardShape)
                    .overlay {
                        cardShape.strokeBorder(.quaternary, lineWidth: 0.5)
                    }
                    .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
                    .scaleEffect(Self.scales[min(layer.layer, Self.scales.count - 1)])
                    .rotationEffect(.degrees(rotation(layer, angles: angles)))
                    .offset(x: horizontalOffset(layer, offsets: offsets))
                    .zIndex(Double(10 - layer.layer))
                    .modifier(
                        TopCardChrome(
                            active: isTop,
                            sourceID: sourceID(for: layer.card),
                            namespace: galleryNamespace,
                            accessibilityLabel: layer.card.alt,
                            onTap: { tapTop() },
                            onDragChanged: dragChanged,
                            onDragEnded: dragEnded,
                        ),
                    )
            }
        }
        .frame(width: size.width, height: size.height)
        .overlay(alignment: .bottomTrailing) {
            if cardCount > 1 {
                pageBadge.padding(8)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private struct VisibleLayer {
        let layer: Int
        let card: PhotoStackCard
    }

    private var visibleLayers: [VisibleLayer] {
        let start = clampedIndex % max(1, cardCount)
        let count = min(4, cardCount)
        return (0..<count).map { layer in
            VisibleLayer(layer: layer, card: cards[(start + layer) % cardCount])
        }
    }

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
    }

    @ViewBuilder
    private func cardFace(_ card: PhotoStackCard, size: CGSize) -> some View {
        ZStack {
            if let image = card.image {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .clipped()
            } else {
                Color.primary.opacity(0.06)
                Image(systemName: card.isLoading ? "photo" : "photo.badge.exclamationmark")
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(.tertiary)
                if card.isLoading {
                    Color.clear.shimmering(active: true)
                }
            }
            if let progress = card.uploadProgress, progress > 0, progress < 1 {
                VStack {
                    Spacer()
                    GeometryReader { geometry in
                        Capsule()
                            .fill(Color.accentColor)
                            .frame(width: max(2, geometry.size.width * progress))
                    }
                    .frame(height: 3)
                    .padding(.horizontal, 5)
                    .padding(.bottom, 5)
                }
            }
        }
    }

    private var pageBadge: some View {
        Text(verbatim: "\(clampedIndex + 1)/\(cardCount)")
            .font(.caption2.monospacedDigit().weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(Color.black.opacity(0.56), in: Capsule())
            .overlay {
                Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.5)
            }
            .accessibilityHidden(true)
    }

    // MARK: - Reduced motion

    private var reducedMotionContent: some View {
        let card = cards[clampedIndex % cardCount]
        let size = topSize
        return cardFace(card, size: size)
            .frame(width: size.width, height: size.height)
            .clipShape(cardShape)
            .overlay {
                cardShape.strokeBorder(.quaternary, lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
            .id(card.id)
            .transition(.opacity)
            .contentShape(cardShape)
            .modifier(
                TopCardChrome(
                    active: true,
                    sourceID: sourceID(for: card),
                    namespace: galleryNamespace,
                    accessibilityLabel: card.alt,
                    onTap: { tapTop() },
                    onDragChanged: dragChanged,
                    onDragEnded: dragEnded,
                ),
            )
            .overlay(alignment: .bottomTrailing) {
                if cardCount > 1 {
                    pageBadge.padding(8)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .animation(.mizarFade, value: clampedIndex)
    }

    // MARK: - Pose

    private func rotation(_ layer: VisibleLayer, angles: [Double]) -> Double {
        let base = angles[min(layer.layer, angles.count - 1)]
        if layer.card.id == flyingCardID {
            return base + Double(flyingX / 18)
        }
        if layer.layer == 0 {
            return base + Double(dragX / 18)
        }
        return base
    }

    private func horizontalOffset(_ layer: VisibleLayer, offsets: [CGFloat]) -> CGFloat {
        let base = offsets[min(layer.layer, offsets.count - 1)]
        if layer.card.id == flyingCardID {
            return base + flyingX
        }
        if layer.layer == 0 {
            return base + dragX
        }
        return base
    }

    private func sourceID(for card: PhotoStackCard) -> String {
        "\(sourcePrefix).\(card.id)"
    }

    // MARK: - Actions

    private func tapTop() {
        let index = clampedIndex % max(1, cardCount)
        guard cardCount > 0, cards.indices.contains(index) else { return }
        let id = sourceID(for: cards[index])
        onTap?(index, id)
    }

    private func dragChanged(_ value: DragGesture.Value) {
        guard !isFlipping, cardCount > 1 else { return }
        dragX = value.translation.width
    }

    private func dragEnded(_ value: DragGesture.Value) {
        guard !isFlipping, cardCount > 1 else {
            dragX = 0
            return
        }
        let translation = value.translation.width
        let predicted = value.predictedEndTranslation.width
        let passed = abs(translation) > 58 || abs(predicted) > 110
        guard passed else {
            withAnimation(.spring(duration: 0.36, bounce: 0.12)) {
                dragX = 0
            }
            return
        }
        let direction: CGFloat = (translation != 0 ? translation : predicted) >= 0 ? 1 : -1
        advance(direction: direction)
    }

    private func advance(direction: CGFloat) {
        let next = (clampedIndex + 1) % cardCount
        if reduceMotion {
            withAnimation(.mizarFade) {
                activeIndex = next
                dragX = 0
            }
            return
        }
        guard let top = topCard else { return }
        isFlipping = true
        flyingCardID = top.id
        flyingX = dragX
        dragX = 0
        withAnimation(.spring(duration: 0.36, bounce: 0.12)) {
            flyingX = direction * 460
        } completion: {
            withAnimation(.spring(duration: 0.36, bounce: 0.12)) {
                activeIndex = next
                flyingCardID = nil
                flyingX = 0
            }
            isFlipping = false
        }
    }
}

/// The top card's tap, flick and zoom source; behind cards are decoration only.
private struct TopCardChrome: ViewModifier {
    let active: Bool
    let sourceID: String
    let namespace: Namespace.ID?
    let accessibilityLabel: String?
    let onTap: () -> Void
    let onDragChanged: (DragGesture.Value) -> Void
    let onDragEnded: (DragGesture.Value) -> Void

    func body(content: Content) -> some View {
        if active {
            content
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .mediaGalleryTransitionSource(id: sourceID, in: namespace)
                .onTapGesture(perform: onTap)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 10)
                        .onChanged(onDragChanged)
                        .onEnded(onDragEnded),
                )
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(Text(accessibilityLabel ?? String(localized: "Photo")))
                .accessibilityHint(Text("Opens the gallery; swipe sideways to flip the stack."))
        } else {
            content
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}
