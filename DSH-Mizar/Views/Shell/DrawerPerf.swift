//
//  DrawerPerf.swift
//  DSH-Mizar
//
//  Opt-in drawer instrumentation for Instruments.
//

import Foundation
import os

@MainActor
final class DrawerPerf {
    struct Span {
        fileprivate let name: StaticString
        fileprivate let signpostID: OSSignpostID
        fileprivate let generation: Int
    }

    let enabled: Bool
    let interactionThreshold: CGFloat
    private(set) var generation = 0

    private let log: OSLog

    init(arguments: [String] = ProcessInfo.processInfo.arguments) {
        let enabled = arguments.contains("-mizarDrawerPerf")
        self.enabled = enabled
        interactionThreshold = Self.interactionThreshold(arguments, enabled: enabled)
        log = OSLog(
            subsystem: Bundle.main.bundleIdentifier ?? "me.shirazu.dshmizar.drawer-perf",
            category: .pointsOfInterest,
        )
    }

    func nextGesture() {
        generation &+= 1
    }

    func event(_ name: StaticString, _ first: Int = 0, _ second: Int = 0) {
        guard enabled else { return }
        os_signpost(
            .event,
            log: log,
            name: name,
            "generation=%{public}ld first=%{public}ld second=%{public}ld",
            generation,
            first,
            second,
        )
    }

    func begin(_ name: StaticString) -> Span? {
        guard enabled else { return nil }
        let signpostID = OSSignpostID(log: log)
        os_signpost(
            .begin,
            log: log,
            name: name,
            signpostID: signpostID,
            "generation=%{public}ld first=0 second=0",
            generation,
        )
        return Span(name: name, signpostID: signpostID, generation: generation)
    }

    func end(_ span: Span?) {
        guard enabled, let span else { return }
        os_signpost(
            .end,
            log: log,
            name: span.name,
            signpostID: span.signpostID,
            "generation=%{public}ld first=0 second=0",
            span.generation,
        )
    }

    private static func interactionThreshold(_ arguments: [String], enabled: Bool) -> CGFloat {
        guard enabled,
              let flag = arguments.firstIndex(of: "-mizarDrawerThreshold")
        else {
            return 0.5
        }
        let value = arguments.index(after: flag)
        guard value < arguments.endIndex else { return 0.5 }
        switch arguments[value] {
        case "35":
            return 0.35
        case "65":
            return 0.65
        default:
            return 0.5
        }
    }
}
