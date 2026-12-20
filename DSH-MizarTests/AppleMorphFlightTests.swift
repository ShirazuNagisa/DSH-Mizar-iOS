//
//  AppleMorphFlightTests.swift
//  DSH-MizarTests
//
//  The pure geometry and timing contracts behind Apple Design's in-place send
//  morph: straight-line convergence, early tint/ink cross-fade, Photo Stack
//  landing poses, viewport visibility, and the source-level zero-delay rule.
//

import Foundation
import SwiftUI
import Testing
import UIKit
@testable import DSH_Mizar

@MainActor
@Suite("Apple Design morph flight")
struct AppleMorphFlightTests {
    private func imageDraft() -> AttachmentDraft {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 30)).image { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        }
        let data = image.jpegData(compressionQuality: 0.8) ?? Data([0xFF, 0xD8, 0xFF, 0xD9])
        return AttachmentDraft(
            kind: .image,
            name: "photo.jpg",
            mediaType: "image/jpeg",
            data: data,
            thumbnail: image,
            pixelSize: CGSize(width: 40, height: 30),
        )
    }

    private func fileDraft() -> AttachmentDraft {
        AttachmentDraft(
            kind: .file,
            name: "notes.pdf",
            mediaType: "application/pdf",
            data: Data("pdf".utf8),
            thumbnail: nil,
            pixelSize: nil,
        )
    }

    @Test("text frame starts at the capsule's visible width and lands exactly")
    func textFrameInterpolation() {
        let capsule = CGRect(x: 12, y: 760, width: 312, height: 44)
        let field = CGRect(x: 28, y: 770, width: 280, height: 24)
        let bubble = CGRect(x: 170, y: 480, width: 190, height: 40)

        let start = AppleMorphFlightMath.interpolatedTextFrame(
            fromField: field,
            fromCapsule: capsule,
            toBubble: bubble,
            progress: 0,
        )
        #expect(abs(start.width - (capsule.width - 32)) < 0.001)
        #expect(abs(start.height - field.height) < 0.001)

        let end = AppleMorphFlightMath.interpolatedTextFrame(
            fromField: field,
            fromCapsule: capsule,
            toBubble: bubble,
            progress: 1,
        )
        #expect(end == bubble)

        let middle = AppleMorphFlightMath.interpolatedTextFrame(
            fromField: field,
            fromCapsule: capsule,
            toBubble: bubble,
            progress: 0.5,
        )
        let expectedY = start.minY + (bubble.minY - start.minY) * 0.5
        let expectedX = start.minX + (bubble.minX - start.minX) * 0.5
        let expectedWidth = start.width + (bubble.width - start.width) * 0.5
        #expect(abs(middle.minY - expectedY) < 0.001, "no parabolic bump mid-flight")
        #expect(abs(middle.minX - expectedX) < 0.001)
        #expect(abs(middle.width - expectedWidth) < 0.001)
        #expect(middle.minY >= min(start.minY, bubble.minY))
        #expect(middle.minY <= max(start.minY, bubble.minY))
    }

    @Test("bubble tint and white ink converge monotonically")
    func opacities() {
        #expect(abs(AppleMorphFlightMath.bubbleTintOpacity(progress: 0) - 0.15) < 0.0001)
        #expect(abs(AppleMorphFlightMath.bubbleTintOpacity(progress: 0.35) - 1) < 0.0001)
        #expect(AppleMorphFlightMath.bubbleTintOpacity(progress: 1) == 1)
        #expect(AppleMorphFlightMath.whiteTextOpacity(progress: 0) == 0)
        #expect(abs(AppleMorphFlightMath.whiteTextOpacity(progress: 0.30) - 1) < 0.0001)
        #expect(AppleMorphFlightMath.whiteTextOpacity(progress: 1) == 1)

        var previousTint = -1.0
        var previousWhite = -1.0
        for step in 0...20 {
            let p = CGFloat(step) / 20
            let tint = AppleMorphFlightMath.bubbleTintOpacity(progress: p)
            let white = AppleMorphFlightMath.whiteTextOpacity(progress: p)
            #expect(tint >= previousTint)
            #expect(white >= previousWhite)
            #expect(tint >= 0.15 && tint <= 1)
            #expect(white >= 0 && white <= 1)
            previousTint = tint
            previousWhite = white
        }
    }

    @Test("media frame interpolates straight between endpoints")
    func mediaFrameInterpolation() {
        let from = CGRect(x: 40, y: 700, width: 100, height: 80)
        let to = CGRect(x: 200, y: 420, width: 140, height: 120)
        #expect(AppleMorphFlightMath.interpolatedMediaFrame(from: from, to: to, progress: 0) == from)
        #expect(AppleMorphFlightMath.interpolatedMediaFrame(from: from, to: to, progress: 1) == to)
        let half = AppleMorphFlightMath.interpolatedMediaFrame(from: from, to: to, progress: 0.5)
        #expect(abs(half.midX - (from.midX + to.midX) / 2) < 0.001)
        #expect(abs(half.midY - (from.midY + to.midY) / 2) < 0.001)
        #expect(abs(half.width - (from.width + to.width) / 2) < 0.001)
        #expect(abs(half.height - (from.height + to.height) / 2) < 0.001)
    }

    @Test("stack pose matches PhotoStackView poses at the landing frame")
    func stackPose() {
        let single = AppleMorphFlightMath.stackPose(index: 0, count: 1, progress: 0.5)
        #expect(single.angle == 0)
        #expect(single.offsetX == 0)
        #expect(single.scale == 1)

        let angles = PhotoStackView.angles(for: .trailing)
        let offsets = PhotoStackView.offsets(for: .trailing)
        let scales: [CGFloat] = [1.0, 0.96, 0.92, 0.88]
        for index in 0..<4 {
            let start = AppleMorphFlightMath.stackPose(index: index, count: 4, progress: 0)
            #expect(start.angle == 0)
            #expect(start.offsetX == 0)
            #expect(start.scale == 1)

            let end = AppleMorphFlightMath.stackPose(index: index, count: 4, progress: 1)
            #expect(end.angle == angles[index])
            #expect(end.offsetX == offsets[index])
            #expect(end.scale == scales[index])
        }
    }

    @Test("capsule visibility rejects cards scrolled above the viewport")
    func capsuleVisibility() {
        let capsule = CGRect(x: 12, y: 740, width: 312, height: 44)
        let visible = CGRect(x: 24, y: 720, width: 80, height: 60)
        let scrolledOut = CGRect(x: 24, y: -120, width: 80, height: 60)
        #expect(AppleSendLaunchPayload.isVisibleInCapsule(visible, capsule: capsule))
        #expect(!AppleSendLaunchPayload.isVisibleInCapsule(scrolledOut, capsule: capsule))
        #expect(!AppleSendLaunchPayload.isVisibleInCapsule(.zero, capsule: capsule))
    }

    @Test("media-only is true for attachments without words")
    func mediaOnly() {
        let image = imageDraft()
        let file = fileDraft()
        #expect(OutgoingMessage(text: "[Photo]", rawUserText: "", drafts: [image]).isMediaOnly)
        #expect(OutgoingMessage(text: "[File: notes.pdf]", rawUserText: "  ", drafts: [file]).isMediaOnly)
        #expect(!OutgoingMessage(text: "look", rawUserText: "look", drafts: [image]).isMediaOnly)
        #expect(!OutgoingMessage(text: "hello", rawUserText: "hello").isMediaOnly)
        #expect(!OutgoingMessage(text: "[Photo]", rawUserText: "").isMediaOnly)
    }

    @Test("Apple path has no fixed delay or parabola; Classic and overlays remain")
    func sourceContract() throws {
        let session = try AppSourceContract.text(at: "DSH-Mizar/Views/Conversation/SessionDetailView.swift")
        let overlay = try AppSourceContract.text(at: "DSH-Mizar/Views/Conversation/AppleMorphFlightOverlay.swift")
        let flight = try AppSourceContract.text(at: "DSH-Mizar/Views/Conversation/FlightOverlay.swift")

        let appleStart = try #require(session.range(of: "private func launchApple"))
        let appleEnd = try #require(
            session.range(of: "/// The stand-in has a place on screen", range: appleStart.upperBound..<session.endIndex),
        )
        let appleSection = String(session[appleStart.lowerBound..<appleEnd.lowerBound])
        #expect(!appleSection.contains("milliseconds(70)"))
        #expect(!appleSection.contains("sin(p * .pi)"))
        #expect(appleSection.contains("Task.yield()"))
        let readyStart = try #require(session.range(of: "private func startAppleFlightIfReady"))
        let readyEnd = try #require(
            session.range(
                of: "private func updateOutgoingUploadProgress",
                range: readyStart.upperBound..<session.endIndex,
            ),
        )
        let readySection = String(session[readyStart.lowerBound..<readyEnd.lowerBound])
        #expect(!readySection.contains("Task.sleep"))
        #expect(readySection.contains("Task.yield()"))
        #expect(!overlay.contains("milliseconds(70)"))
        #expect(!overlay.contains("sin(p * .pi)"))
        #expect(session.contains("AppleMorphFlightOverlay"))
        #expect(session.contains("PendingOutgoingTurn"))
        #expect(session.contains("FlightGhost"))
        #expect(session.contains("PendingBubble"))
        #expect(flight.contains("struct FlightGhost"))
        #expect(flight.contains("struct PendingBubble"))
        #expect(overlay.contains("struct AppleMorphFlightOverlay"))
        #expect(overlay.contains("struct PendingOutgoingTurn"))
    }
}
