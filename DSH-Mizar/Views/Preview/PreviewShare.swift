//
//  PreviewShare.swift
//  DSH-Mizar
//
//  One share, one file, one directory that is cleaned up afterwards.
//
//  The file the cache holds is *not* the file the operator should see in AirDrop
//  or Mail: its name carries a hash prefix (`PreviewCache.fileURL`), and handing
//  that over is handing over an implementation detail. So a share copies the
//  bytes into its own directory under the app's temporary folder, using the
//  original file name, and removes exactly that directory when the system's
//  share sheet reports back -- whatever the outcome, and even if the same file
//  is shared again before the first callback arrives (that is why the directory
//  is per-export, not per-file).
//
//  Nothing here is presented by SwiftUI: `UIActivityViewController` comes up
//  from the view controller that is already on screen (the preview sheet), with
//  its iPad popover anchored to the share button itself.
//

import SwiftUI
import UIKit

/// The export directories a preview's shares live in.
///
/// `nonisolated` on purpose: the copy and its cleanup are file work, and the
/// sheet runs them off the main thread so a large document does not stall the
/// window it is being shared from.
enum PreviewShareExports {
    /// One prepared copy.
    struct Export: Identifiable, Equatable {
        /// Unique per share, so a second share of the same file cannot have its
        /// copy removed by the first one's completion handler.
        let id: UUID
        let directory: URL
        let fileURL: URL
    }

    /// The app's own temporary area for these copies.
    static var root: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("MizarShareExports", isDirectory: true)
    }

    /// Copy a cached file into a share directory under its own name.
    ///
    /// - Parameters:
    ///   - source: the cached file.
    ///   - preferredName: the file's name as the conversation knows it. Never a
    ///     server path, an inline path string or an error.
    ///   - fileManager: the file manager to use.
    /// - Returns: the export, whose directory the caller must discard.
    /// - Throws: a read or write failure. A partial file is never handed over:
    ///   the bytes go to disk atomically.
    static func make(
        from source: URL,
        preferredName: String,
        fileManager: FileManager = .default,
    ) throws -> Export {
        let id = UUID()
        let directory = root.appendingPathComponent(id.uuidString, isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(sanitizedName(preferredName))
        do {
            let data = try Data(contentsOf: source)
            try data.write(to: destination, options: .atomic)
        } catch {
            try? fileManager.removeItem(at: directory)
            throw error
        }
        return Export(id: id, directory: directory, fileURL: destination)
    }

    /// Remove one export's directory, and nothing else.
    ///
    /// - Parameters:
    ///   - export: the export to remove.
    ///   - fileManager: the file manager to use.
    static func discard(_ export: Export, fileManager: FileManager = .default) {
        try? fileManager.removeItem(at: export.directory)
    }

    /// A file name that is safe to write and still recognisable.
    ///
    /// Separators, control characters and the two dot names are removed; the
    /// extension survives so the destination app can still open the file. The
    /// result is never empty and never starts with a dot.
    ///
    /// - Parameter name: the conversation's name for the file.
    /// - Returns: the name to write.
    static func sanitizedName(_ name: String) -> String {
        let base = (name as NSString).lastPathComponent
        var cleaned = ""
        for scalar in base.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F {
                continue
            }
            if scalar == "/" || scalar == "\\" || scalar == ":" {
                cleaned.unicodeScalars.append("-")
            } else {
                cleaned.unicodeScalars.append(scalar)
            }
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            return "file"
        }
        // A name the file system will accept. Counted in UTF-8 bytes, because
        // that is the limit the file system enforces.
        let limit = 200
        if cleaned.utf8.count > limit {
            let ext = (cleaned as NSString).pathExtension
            let suffix = ext.isEmpty ? "" : "." + ext
            let stemLimit = max(1, limit - suffix.utf8.count)
            var stem = String(cleaned.dropLast(suffix.count))
            while stem.utf8.count > stemLimit, !stem.isEmpty {
                stem.removeLast()
            }
            cleaned = stem + suffix
        }
        return cleaned.hasPrefix(".") ? "file" + cleaned : cleaned
    }
}

/// Presents a system share sheet from the context that is on screen.
@MainActor
enum SharePresenter {
    /// Show `UIActivityViewController` over whatever is presented, anchored to
    /// `anchor` on iPad.
    ///
    /// - Parameters:
    ///   - items: what to share. A file URL in this app's use of it.
    ///   - anchor: the view the popover points at. Its window is also how the
    ///     presenting controller is found.
    ///   - completion: called after the system reports the outcome.
    static func present(
        items: [Any],
        anchoredTo anchor: UIView,
        completion: @escaping @MainActor () -> Void,
    ) {
        guard let controller = anchor.mizarTopmostViewController else { return }
        let activity = UIActivityViewController(activityItems: items, applicationActivities: nil)
        // iPad asks for an anchor, and a share sheet with no anchor is the one
        // crash this API still allows. The share button's own view is the
        // anchor: it is where the operator is looking.
        if let popover = activity.popoverPresentationController {
            popover.sourceView = anchor
            popover.sourceRect = anchor.bounds
            popover.permittedArrowDirections = .any
        }
        activity.completionWithItemsHandler = { _, _, _, _ in
            Task { @MainActor in completion() }
        }
        controller.present(activity, animated: true)
    }
}

extension UIView {
    /// The view controller a window is currently showing, topmost first.
    ///
    /// Walked from the *window*, never from `UIApplication.shared.keyWindow`:
    /// the preview sheet is presented by a hosting controller, and a share has
    /// to come up from inside it rather than from a scene the app guessed.
    var mizarTopmostViewController: UIViewController? {
        var top = window?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        // A navigation controller's visible page is the one a reader expects
        // the sheet to belong to.
        if let navigation = top as? UINavigationController {
            return navigation.visibleViewController ?? navigation
        }
        return top
    }
}

/// A transparent view pinned behind a SwiftUI control, so a UIKit popover has
/// something real to anchor to.
struct ShareAnchorView: UIViewRepresentable {
    /// Handed the anchor once it is in a window.
    let onResolve: (UIView) -> Void

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        // Published on the next runloop turn: assigning SwiftUI state during a
        // view update is the "modifying state during view update" warning.
        Task { @MainActor in onResolve(uiView) }
    }
}
