# DSH-Mizar iOS — notes for coding agents

Read the project's `README.md` §四 for the plain commands. This file only lists
rules that keep the test loop cheap and safe. Current state, measured numbers,
blockers and rollback: `docs/test-pipeline-handover.md` (2026-10-20).

## Building and testing on a machine with a nested sandbox

`xcodebuild`'s Swift macro plugin (`swift-plugin-server`) sandboxes itself, and
that fails under a sandboxed shell with `produced malformed response`. Pass the
flag through to the compiler:

```sh
OTHER_SWIFT_FLAGS='-disable-sandbox' scripts/ios.sh build
OTHER_SWIFT_FLAGS='-disable-sandbox' scripts/ios.sh test-fast
```

Without it, every `@Observable`/`@State` in the app target fails to compile and
the errors point at "cannot find `$foo` in scope" -- which is the macro failing,
not the view.

## Test loop

```sh
scripts/test-select.sh              # default: diff vs origin/main + worktree, run only what it can prove is affected
scripts/test-select.sh --dry-run    # print the selection plan and the reasons, run nothing
scripts/test-select.sh --full       # ignore selection: unit suite + whole UI suite
scripts/test-select.sh --files a,b  # selection hook for a synthetic diff (verification)
```

- The MizarKit unit suite always runs whole (`scripts/swift.sh test`, host,
  ~6s). Do not try to select inside it.
- The UI suite is 152 XCTest methods (the count lives in
  `test/test-routing.json` as `expectedUiTests`) and takes 45–60 minutes whole
  on this Mac. **A whole run belongs in Xcode Cloud, not here** — see below.
  It is only narrowed when `test/impact-map.json` (generated from a real full
  run) or an explicit route in `test/test-routing.json` names the tests that
  reach the changed file.
- Anything that is not provably local to one screen falls back to the whole
  suite ("fallback:" lines in the output). Do not silence that.
- Layering: the default run is the replay layer (`MIZAR_TEST_MODE=replay`,
  exported by `test-select.sh`). Live tests skip loudly unless the run is
  explicitly live (`scripts/test-select.sh --live`). Never make a default run
  hit a real host or a live model.
- If the model picks a subset by hand, it must still list the tests it did not
  run in the reply. Never imply a subset was a full run.
- **One simulator run at a time, and put the device away.** Two `xcodebuild`
  runs at once wedge testmanagerd, and a device left booted floods
  `~/Library/Logs/DiagnosticReports` with simulator-side watchdog kills
  (`MobileCal`, `intelligencetasksd`, `AppIntentsLiveEntityService`, the
  XCUITest runner) that read like Mac crashes. `scripts/ios.sh test|test-fast|
  screenshot` and `scripts/pre-merge.sh` now shut down the device they booted
  (`trap`); `ios.sh run` leaves it on purpose. Before handing off, the two
  lines below must both be ✓:
  `node tools/workspace/ws.mjs doctor` → `simulators` (0 booted) and
  `sim crash logs` (0 in 24 h).

## Whole UI runs: Xcode Cloud, not this Mac

A full UI run is the one thing that must not happen locally by default: it is
45–60 minutes of wall clock, it boots simulators next to everything else, and
it competes with the one-simulator-at-a-time rule above.

```sh
node scripts/xcode-cloud.mjs ui      # trigger ios-ui on the current branch, wait, exit code = result
node scripts/xcode-cloud.mjs doctor  # first run: are the ASC key and issuer wired up?
node scripts/xcode-cloud.mjs status  # latest ios-ui build
```

- Xcode Cloud builds the **pushed** commit. The script refuses to start when
  `HEAD` differs from `origin/<branch>` (exit 2): push first, or pass
  `--allow-stale` knowingly.
- Exit codes: 0 success, 2 not pushed, 3 failed (the failing actions' issues
  are printed with file:line), 4 cancelled, 5 timed out, 1 credentials/API.
- Fall back to `scripts/test-select.sh --full` only when the cloud lane is
  unavailable (quota, Apple outage, key not set up), and say in the report that
  it was a local run.
- Setup, both workflows' exact settings, the fixture-host behaviour and the
  rollback: `docs/xcode-cloud.md`.

The snapshot suite is the other half: a pull request starts `ios-snapshots` on
Xcode Cloud with Xcode 27, which is what makes it a gate at all (the GitHub
Actions runner cannot build it yet). Local `scripts/pre-merge.sh` keeps running
snapshots — that is the fast pre-commit loop, not the gate.

## Forced-full triggers (already enforced by test-select.sh)

Changes under: the Xcode project/schemes/test plans, `MizarKit/Sources`,
`MizarKit/Package.swift`, `protocol/`, `scripts/`, `test/`, `package.json`,
`DSH-Mizar/App/`, `DSH-Mizar/Design/`, localization/asset/plist/entitlement/
storekit resources, the Live Activity target, or any unknown file. Also when the
UI test count no longer matches `expectedUiTests` in `test/test-routing.json`
(new or removed tests) or the impact map mentions tests that no longer exist.
`DSH-MizarTests/` changes are not mapped by `test-select.sh` yet, so they hit the
unknown-file full fallback until the snapshot target is wired in (phase 3).

## Snapshot suite (layout/copy, no app launch)

`DSH-MizarTests` (scheme `DSH-Mizar-Snapshots`, separate from `DSH-Mizar`) renders
leaf SwiftUI views with `ImageRenderer` and compares reference PNGs in
`DSH-MizarTests/Snapshots/__Snapshots__/`. 16 test files / 35 references (some
parameterised) execute in well under a second, against 22.6 s per XCUITest. Record only deliberately with
`MIZAR_SNAPSHOT_RECORD=1`; a missing reference fails and a mismatch never
rewrites one. Command and limits: `docs/snapshots.md`. XCUITest keeps the key
business flows; the migration plan (80 -> <=16 kept) is `docs/phase2-triage.md`.

## Replay: no real network

HTTP is replayed from HAR fixtures in `protocol/fixtures/http/` by
`MizarKit`'s `HTTPReplayTransport` (`docs/http-replay.md`); regenerate
deterministically with `scripts/record-http-fixtures.sh`. A miss throws — there
is no network fallback. The app's default transport is still the real
`URLSessionHTTPTransport`; selecting replay inside the app is opt-in and not
wired yet. The UI suite talks to the local mock host on 127.0.0.1:19395/19396.

## Live layer

Preserved and explicitly triggerable: MizarKit's `LiveNetworkTests` (and future
UI live tests) skip unless `MIZAR_TEST_MODE=live` plus the environment values
(`MIZAR_LIVE_BASE_URL`; UI live tests would use `MIZAR_LIVE_PAIRING_URI`).
`scripts/test-select.sh --live` sets both the runner variable and its
`TEST_RUNNER_` copy. The default regression must never run the live layer.

## Adding coverage for a new screen

1. Add/extend a UI test class (`DSH-MizarUITests/…`), run the full suite once.
2. Regenerate `test/impact-map.json` with `scripts/record-impact-map.sh`
   (per-test coverage; one-time, ~30–40 min).
3. Bump `expectedUiTests` in `test/test-routing.json` if tests were added.
4. Re-run `scripts/test-select.sh --dry-run --files <changed path>` and check
   that the class shows up under "mapped:".

Until a file is in the impact map, changing it means a full run — that is the
zero-miss default, not a bug.

## Rollback

Phase commits are single-purpose commits on `main`; revert with
`git revert <sha>` (no data migration, no project-file edits).

## Workspace wiki

- 工作区根有本地预编译 Wiki：动 iOS 代码前先 `wiki search "<模块/错误关键词>" --scope ios`（等价 `node ../tools/wiki/bin/wiki.mjs search "..." --scope ios`）。
- 规则、状态含义与 MCP 配置见根 `AGENTS.md` 的「本地 Wiki」节与 `docs/wiki/quickstart.md`（工作区根下）。
