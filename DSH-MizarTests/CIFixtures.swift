//
//  CIFixtures.swift
//  DSH-MizarTests
//
//  Where the tests find the files they read from the checkout.
//
//  Historically everything was resolved through `#filePath`: the snapshot
//  references under `Snapshots/__Snapshots__`, and the app sources that
//  `AppSourceContract` greps. That works locally and on a runner that has a
//  checkout for the whole test run, but Xcode Cloud's test action runs
//  `build-for-testing` and then `test-without-building`, and the second phase
//  has no checkout (Apple: "The source code isn't available when Xcode Cloud
//  runs your tests in the second phase"). On 2026-12-11 that turned the whole
//  snapshot suite red with `Missing snapshot reference at
//  /Volumes/workspace/repository/...`.
//
//  The "Copy CI fixtures" build phase (`scripts/copy-ci-fixtures.sh`) copies
//  the parts the tests read into the test bundle, which *is* carried into the
//  second phase. These lookups prefer that copy and fall back to the checkout,
//  so local runs behave exactly as before and a bundle without the copy (an
//  IDE run that skipped the phase) still works.
//

import Foundation

enum CIFixtures {
    /// `Bundle(for:)` needs a class that lives in this bundle.
    private final class Token {}

    static var bundleRoot: URL {
        Bundle(for: Token.self).bundleURL
    }

    /// A copy of the iOS checkout root: `<bundle>/ci-source`,
    /// so `DSH-Mizar/Views/…` resolves the same way it does from the repo.
    static var sourceRoot: URL? {
        let url = bundleRoot.appendingPathComponent("ci-source", isDirectory: true)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// The reference PNGs: `<bundle>/__Snapshots__`.
    static var snapshotDirectory: URL? {
        let url = bundleRoot.appendingPathComponent("__Snapshots__", isDirectory: true)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}
