<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="DSH-Mizar/Assets.xcassets/AppIcon.appiconset/AppIcon-1024-dark.png">
  <img src="DSH-Mizar/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png" width="116" alt="DSH-Mizar App Icon">
</picture>

# DSH-Mizar

### The coding agent on your computer, right in your pocket: watch it work, steer it, approve it.

<sub>Built natively in SwiftUI · Crafted for iOS / iPadOS 26+ Liquid Glass &amp; 120Hz ProMotion</sub>

<p>
  <a href="https://apps.apple.com/app/dsh-mizar/id6822806461"><img alt="Download on the App Store" src="https://img.shields.io/badge/App_Store-Download_DSH--Mizar-0071E3?style=for-the-badge&logo=apple&logoColor=white"></a>
</p>

<p>
  <img alt="iOS 26+" src="https://img.shields.io/badge/iOS-26%2B-1C2033?style=flat-square&logo=apple&logoColor=white">
  <img alt="iPadOS 26+" src="https://img.shields.io/badge/iPadOS-26%2B-1C2033?style=flat-square&logo=apple&logoColor=white">
  <img alt="Liquid Glass" src="https://img.shields.io/badge/UI-Liquid_Glass-4D6BFE?style=flat-square">
  <a href="LICENSE"><img alt="GPL-3.0" src="https://img.shields.io/badge/License-GPL--3.0-4D6BFE?style=flat-square"></a>
  <a href="https://github.com/DSH-Mizar-Dev/DSH-Mizar-iOS/stargazers"><img alt="GitHub Stars" src="https://img.shields.io/github/stars/DSH-Mizar-Dev/DSH-Mizar-iOS?style=flat-square&logo=github&label=Stars&color=4D6BFE"></a>
</p>

[Interface &amp; Craft](#showcase) · [Quick Start](#start) · [Capabilities](#features) · [Transport](#link) · [Lock Screen &amp; Local Agent](#platform) · [Account &amp; Privacy](#account) · [Ecosystem](#repos) · [Development](#dev)

<sub><a href="README.md">简体中文</a> · English</sub>

</div>

<br>

<table align="center">
  <tr>
    <td align="center" width="33%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="media/home-dark.png">
        <img src="media/home-light.png" width="248" alt="DSH-Mizar Home Dashboard: live running task, 3-month token heatmap, 24-hour rhythm and top models">
      </picture>
    </td>
    <td align="center" width="33%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="media/conversation-dark.png">
        <img src="media/conversation-light.png" width="248" alt="DSH-Mizar Conversation Stream: editorial Markdown, Swift code card, delivered file card and concentric Liquid Glass composer">
      </picture>
    </td>
    <td align="center" width="33%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="media/sidebar-dark.png">
        <img src="media/sidebar-light.png" width="248" alt="DSH-Mizar Liquid Glass Sidebar: workspace groups, connection and balance capsules, and tucked conversation card">
      </picture>
    </td>
  </tr>
  <tr>
    <td align="center"><b>Home &amp; Insights</b><br><sub>Live runs · Heatmap · 24h rhythm &amp; model share</sub></td>
    <td align="center"><b>Stream &amp; Glass Composer</b><br><sub>Partial text selection · Deliverables · Concentric capsule</sub></td>
    <td align="center"><b>Sidebar &amp; Workspaces</b><br><sub>Multi-workspace nav · Route &amp; balance · Tucked depth</sub></td>
  </tr>
</table>

<p align="center"><sub>Screenshots automatically adapt to your GitHub light or dark theme.</sub></p>

<br>

<a id="showcase"></a>

## Interface &amp; Craft

DSH-Mizar ships with **Apple Design** as its default interface — built around **iOS 26+ Liquid Glass**, strict concentric corner geometry, and **120Hz ProMotion** motion. Prefer the earlier layout? Switch the conversation and sidebar back to **Classic** anytime in Appearance settings.

### In-Place Liquid Glass Morphs, Decisions &amp; Native Preview

<table align="center">
  <tr>
    <td align="center" width="33%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="media/composer-morph-dark.png">
        <img src="media/composer-morph-light.png" width="248" alt="In-place Liquid Glass composer morph: model and reasoning effort card expanding above the keyboard">
      </picture>
    </td>
    <td align="center" width="33%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="media/approval-dark.png">
        <img src="media/approval-light.png" width="248" alt="Docked approval card stack above the Liquid Glass composer with reject and allow once actions">
      </picture>
    </td>
    <td align="center" width="33%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="media/preview-dark.png">
        <img src="media/preview-light.png" width="248" alt="Native delivered Markdown preview sheet with table, code block and share sheet">
      </picture>
    </td>
  </tr>
  <tr>
    <td align="center"><b>Floating Rail &amp; In-Place Morph</b><br><sub>Model, reasoning effort, context &amp; prompt enhance<br>grow directly from their buttons — never full-screen</sub></td>
    <td align="center"><b>Docked Approvals &amp; Questions</b><br><sub>One decision card at a time above the composer,<br>stacked cleanly — and answerable on the Lock Screen</sub></td>
    <td align="center"><b>Native Deliverable Preview</b><br><sub>Read Markdown, PDF, Word, images &amp; 12 languages<br>with native text selection right inside the app</sub></td>
  </tr>
</table>

<br>

### Light &amp; Dark · Apple Design Settings &amp; Live Micro-Animations

Settings is organized as a native grouped directory with a bottom floating Liquid Glass search capsule and **8 custom interactive micro-animations** illustrating interface styles, gestures, and sending behavior at a glance.

<table align="center">
  <tr>
    <td align="center" width="25%"><img src="media/settings-light.png" width="192" alt="Apple Design Settings in Light Mode: account card, grouped SF Symbol badges and bottom Liquid Glass search bar"></td>
    <td align="center" width="25%"><img src="media/settings-dark.png" width="192" alt="Apple Design Settings in Dark Mode: OLED contrast and layered Liquid Glass surfaces"></td>
    <td align="center" width="25%"><img src="media/appearance-light.png" width="192" alt="Appearance Settings in Light Mode: Apple Design vs Classic live micro-animations, themes and 5 accent colors"></td>
    <td align="center" width="25%"><img src="media/appearance-dark.png" width="192" alt="Appearance Settings in Dark Mode: dual interface language previews and accent palette"></td>
  </tr>
  <tr>
    <td align="center" colspan="2"><sub><b>Settings Directory (Light / Dark)</b> · Grouped badges · Bottom glass search</sub></td>
    <td align="center" colspan="2"><sub><b>Appearance &amp; Micro-Animations (Light / Dark)</b> · Live style previews · 5 accents</sub></td>
  </tr>
</table>

<br>

### Native Multi-Pane iPadOS Workspace

On iPad, the interface opens up into a spacious studio layout: the conversation stream and floating Liquid Glass composer sit beside a persistent **Turns / Subagents / Info** inspector column with timeline progress bars. Collapse the inspector and it becomes a tactile edge ruler for rapid turn scrubbing.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="media/ipad-dark.png">
    <img src="media/ipad-light.png" width="760" alt="iPadOS landscape split workspace with rich Markdown stream, floating Liquid Glass composer, and right-hand Turn Index column">
  </picture>
</p>

<br>

<a id="start"></a>

## Get Started in Three Steps

> **The phone is the remote control, not the machine.** Your computer runs the agent (via desktop host AGI Mizar); your iPhone or iPad watches progress, sends guidance, and signs off on actions from anywhere.

**Install:**
- **App Store (Recommended)**: [**Download DSH-Mizar**](https://apps.apple.com/app/dsh-mizar/id6822806461) (requires iOS / iPadOS 26 or later)
- **Desktop Host**: Install [**AGI Mizar**](https://github.com/DSH-Mizar-Dev/AGI-Mizar) on macOS or Windows, add the `dsh-mizar` plugin, and restart DSH
- **Early Beta (Optional)**: [TestFlight channel](https://testflight.apple.com/join/MyaqdT1z) · Building from source? Jump to [Development](#dev)

<table>
  <tr>
    <td valign="top" width="33%">
      <b>1. Set up the desktop host</b><br><br>
      <sub>Install <a href="https://github.com/DSH-Mizar-Dev/AGI-Mizar">AGI Mizar</a> on your Mac or PC, install the <code>dsh-mizar</code> plugin, and restart DSH.</sub>
    </td>
    <td valign="top" width="33%">
      <b>2. Sign in to the same account</b><br><br>
      <sub>Sign in on both devices using email, GitHub, or Sign in with Apple.</sub>
    </td>
    <td valign="top" width="33%">
      <b>3. Tap your computer</b><br><br>
      <sub>Online machines appear automatically in your roster — tap once to connect.</sub>
    </td>
  </tr>
</table>

- **Zero manual setup**: no tokens, IP addresses, config files, or QR codes. First launch only asks for Notifications and Local Network access.
- **Self-hosted mode**: switch to Self-Hosted in **Settings → Server** and enter your server URL — no account required; pick your computer and enter its pairing code.
- **Built-in offline demo**: no computer or account handy? Walk through questions, approvals, and delivered file previews right inside the app.

<br>

<a id="features"></a>

## Capabilities

<table>
  <tr>
    <td valign="top" width="50%">
      <b>📊 Home Dashboard &amp; Insights</b><br>
      <sub>Scrubbable 3M / 6M / 1Y token heatmap (single-pass Metal Canvas), 24-hour activity rhythm, top 3 models share, active streak, live running tasks card, and floating <code>+ New Session</code> pill.</sub>
    </td>
    <td valign="top" width="50%">
      <b>💬 Editorial Stream &amp; Partial Selection</b><br>
      <sub>One crisp summary per turn to keep relay traffic lean, streamed typewriter-style as it arrives; native partial text selection, syntax-clean code cards, session branching, and timeline navigation.</sub>
    </td>
  </tr>
  <tr>
    <td valign="top" width="50%">
      <b>✨ Liquid Glass Composer &amp; Dictation</b><br>
      <sub>Rests as a 44 pt concentric capsule with press-and-hold voice input and resting long-text scroll; focusing reveals a right-aligned floating rail (model/effort, context compaction, permissions, prompt enhancement, commands &amp; skills).</sub>
    </td>
    <td valign="top" width="50%">
      <b>✋ Docked Decisions &amp; Mid-Turn Steering</b><br>
      <sub>Approvals and questions dock cleanly above the composer; messages sent mid-turn queue automatically until the turn finishes — or inject immediately as guidance, or interrupt the turn outright.</sub>
    </td>
  </tr>
  <tr>
    <td valign="top" width="50%">
      <b>📄 Deliverables &amp; Chunked Attachments</b><br>
      <sub>Preview Markdown, PDF, Word, PNG/JPG and 12 source languages (C/C++/Java/Python/Swift/Kotlin/HTML/CSS/JS/TS/JSON/XML, first 1 MB) read-only with selection; photos &amp; files upload in 128 KiB WebSocket chunks with on-device pre-checks.</sub>
    </td>
    <td valign="top" width="50%">
      <b>⚡ Offline Cache &amp; Dual Interface Styles</b><br>
      <sub>Sessions, titles, model info, and context meters persist locally for offline reading, and failed projection reads never wipe what is already on screen; tuned for 120Hz ProMotion, Reduce Motion, and Apple Design / Classic switching.</sub>
    </td>
  </tr>
</table>

<details>
<summary><b>More interface details &amp; engineering guarantees</b></summary>

<br>

- **Bandwidth-conscious summaries**: finished turns show "Finished, took mm:ss" and active turns show "DeepSeeking, mm:ss". Verbose step-by-step narration and tool logs stay on your computer by default so mobile data and relay bandwidth stay lean.
- **Multi-engine &amp; multi-workspace**: switch smoothly across DSH, Claude Code, Codex, OpenCode, and Grok with distinct brand marks; sessions group by workspace, and long-pressing a row copies its ID or requests safe host-side archiving (running turns are never silently killed).
- **Resilient projections**: titles, models, and context figures arrive from independent host projections — a transient failure never blanks out existing values, and full-page errors retain the last snapshot with one-tap retry.
- **In-place route &amp; balance panels**: tap the bottom connection pill for transport details, uptime, a live latency sparkline (measured only while open), and polling state; view official DeepSeek wallet balances right from the sidebar.
- **Restrained haptics &amp; accessibility**: one global toggle governs all tactile feedback; with Reduce Motion enabled, morphs and typewriter reveals gracefully cross-fade in place.

</details>

<br>

<a id="link"></a>

## Transport: Direct LAN · Official Relay · Self-Hosted

```mermaid
flowchart LR
  P["iPhone / iPad"] ---|"Same LAN (direct)"| M["Computer · AGI Mizar + DSH"]
  P ---|"Anywhere else"| R["Official or Self-Hosted Relay"] --- M
```

- **LAN first (optional)**: enable **Settings → Transport → LAN first** to probe the local network on manual refresh or foreground return, switching seamlessly to a direct socket only after verifying an exact **host ID match**.
- **Self-hostable relay**: [DSH-Mizar-Relay](https://github.com/DSH-Mizar-Dev/DSH-Mizar-Relay) is completely open source — point the app to your own server from onboarding or **Settings → Server**.

| Capability | Direct LAN | Official Relay (Free) | Official Relay (Paid) | Self-Hosted Relay |
|---|---|---|---|---|
| **Running-turn polling** | **3 s** | 10 s | 10 s | 10 s |
| **Daily relay quota** | Unlimited | 500 MiB / day | 5 GiB / day | Controlled by you |
| **Attachments &amp; full detail** | **Free** | Paid or LAN | Included | **Free** |
| **Account required** | No | Yes | Yes | No |

**Pinpoint hop diagnostics**: the dot-chain bar in the sidebar links your phone, optional relay, and computer. When connected, dots pulse left to right; when offline, a red cross marks the exact failing hop:

| Red cross position | Meaning |
|---|---|
| **Left of relay** | Phone cannot reach the relay (no network, DNS error, timeout, refused, or 5xx) |
| **Right of relay** | Relay answered, but your computer is offline (HTTP `404` status code) |
| **Center (direct)** | Direct LAN, tailnet, or P2P link dropped |
| **Left of computer** | Transport is up, but the computer rejected this device (auth failure or revoked) |

<br>

<a id="platform"></a>

## Lock Screen, Dynamic Island &amp; Local Agent

### Lock Screen &amp; Dynamic Island (Live Activities)

- Running sessions appear on the Lock Screen and Dynamic Island with a system-driven live timer (zero per-second wakeups). **Multiple sessions across multiple computers** can run simultaneously — tap any card to jump directly into that conversation, or approve actions straight from the Lock Screen.
- Finished turns dismiss automatically: immediately when the app is awake, or via server push using the activity's push token when the app is asleep in your pocket.
- **One honest platform boundary**: iOS only allows starting a Live Activity from the foreground (push-to-start is planned for a future release), so a brand-new session reaches the Lock Screen once you open the app.

### Local Agent (Experimental)

Away from your computer? Your phone can host the agent itself: the exact same TypeScript kernel (`LocalKernel/`) runs inside JavaScriptCore speaking byte-for-byte identical Mizar protocol v1.

- **Access &amp; models**: choose **Local agent (experimental)** at the top of the Agent switcher; configure any OpenAI-compatible endpoint and API key (stored solely in the on-device Keychain) under **Settings → Local agent** with built-in connectivity testing.
- **Folder-backed workspaces**: stored under Files → On My iPhone → `DSH-Mizar` → `LocalAgent/`, one folder per workspace — anything the agent writes is immediately accessible in the iOS Files app.
- **Foreground boundary**: iOS suspends background processes, so the local kernel only runs while the app is in the foreground (interrupted turns are saved cleanly as stopped with full history). Attachments, deliverable previews, forked sessions, subagents, Live Activities, and DeepSeek balance are automatically hidden in local mode.

<br>

<a id="account"></a>

## Account, Subscription &amp; Privacy

- **Open-source and free; paid plans only cover official relay costs**: accounts are completely optional — direct LAN and self-hosted servers work signed out with zero paywalls. Paid access (auto-renewing App Store subscription priced via `product.displayPrice`, or stackable invite codes) exists solely to fund official relay bandwidth, unlocking higher daily quotas plus relayed attachments and full turn detail.
- **Graceful offline behavior**: if the account server is unreachable, free features keep working and your cached profile stays intact instead of falsely signing you out. Email accounts support up to two devices, with full device management and account deletion inside the app.
- **Privacy by design**:
  - Conversations and attachments **never touch the account server** — they flow over the paired tunnel between your phone and computer, and the relay forwards WebSocket frames without storing payloads.
  - Zero analytics SDKs, zero ad SDKs, zero third-party tracking. Photo library permission is **deliberately never requested** (`PhotosPicker` reads only your selected item; `NSPhotoLibraryUsageDescription` is absent from `Info.plist`).
  - Account credentials are stored as scrypt hashes on `dshmizar-1.shirazu-nagisa.com`; relay traffic is counted by token/install hash for 90 days solely for quotas; App Store subscriptions are verified server-side without storing receipts or payment methods on the app.

Legal: [Privacy Policy](https://dsh-mizar.shirazu-nagisa.com/privacy/) · [Terms of Service](https://dsh-mizar.shirazu-nagisa.com/terms/)

<br>

<a id="repos"></a>

## Related Repositories

| Repository | Role |
|---|---|
| [**AGI Mizar**](https://github.com/DSH-Mizar-Dev/AGI-Mizar) | Desktop host: pairing, relay tunnel, push notifications, and protocol core (**install first**) |
| [**DSH-Mizar**](https://github.com/DSH-Mizar-Dev/DSH-Mizar) | DSH plugin bridging your local DSH process into AGI Mizar |
| [**DSH-Mizar-Relay**](https://github.com/DSH-Mizar-Dev/DSH-Mizar-Relay) | Open-source relay server, ready for self-hosting |
| [**Mizarllm**](https://github.com/DSH-Mizar-Dev/Mizarllm) | Optional desktop judge model for turn completion |
| **This repository (DSH-Mizar-iOS)** | Native iOS / iPadOS client |

<br>

<a id="dev"></a>

<details>
<summary><b>🛠 Development: Build, Test, Screenshots &amp; Release</b></summary>

<br>

Requires **Xcode 26+** and the **iOS / iPadOS 26+** SDK.

```sh
git clone git@github.com:DSH-Mizar-Dev/DSH-Mizar-iOS.git
cd DSH-Mizar-iOS
npm install                      # only `ws` for the mock host; the app itself has zero external deps
scripts/ios.sh run               # build and launch in the simulator
```

For physical devices, open `DSH-Mizar.xcodeproj` and choose your team under **Signing &amp; Capabilities**. Push notifications require the **Push Notifications** capability on your App ID (see [`docs/testflight.md`](docs/testflight.md)).

### Tests &amp; Gates

```sh
scripts/swift.sh test            # MizarKit protocol tests on macOS (seconds)
scripts/test-select.sh           # diff-aware test selector (--dry-run to preview)
scripts/pre-merge.sh             # local gate: kernel check + unit suite + snapshots
scripts/ios.sh test-fast "iPhone 18 Pro" -only-testing:DSH-MizarUITests/AppFlowLaunchTests
```

- The snapshot suite (`DSH-Mizar-Snapshots`) renders leaf views via `ImageRenderer` in sub-second time and only records with `MIZAR_SNAPSHOT_RECORD=1` (see [`docs/snapshots.md`](docs/snapshots.md)).
- UI tests run against isolated `scripts/mock-host.mjs` instances managed by `scripts/ios.sh`; avoid running two `xcodebuild test` invocations simultaneously.

### Reproducing the README Screenshots

All Light, Dark, and iPad showcase screenshots in `media/` are generated reproducibly via `ScreenshotTour` against the mock host's opt-in `showcase=1` fixture:

```sh
# iPhone (toggle simulator appearance light / dark with matching suffix)
TEST_RUNNER_MIZAR_SHOTS=/tmp/shots TEST_RUNNER_MIZAR_SHOT_SUFFIX=-light \
  scripts/ios.sh test-fast "iPhone 18 Pro" \
  -only-testing:DSH-MizarUITests/ScreenshotTour/testReadmeShowcasePhone

# iPad landscape multi-pane
TEST_RUNNER_MIZAR_SHOTS=/tmp/shots TEST_RUNNER_MIZAR_SHOT_SUFFIX=-light \
  scripts/ios.sh test-fast "iPad Pro 13-inch (M5)" \
  -only-testing:DSH-MizarUITests/ScreenshotTour/testReadmeShowcasePad
```

### Packaging

```sh
scripts/release.sh export        # builds .ipa
scripts/release.sh upload        # uploads to App Store Connect
```

Signing requires a paid Apple Developer account (`MIZAR_TEAM_ID` overrides the team ID); see [`docs/testflight.md`](docs/testflight.md).

### Project Layout

| Path | Purpose |
|---|---|
| `DSH-Mizar/` | App target: Apple Design &amp; Classic views, AppModel, permissions, push |
| `MizarKit/` | Protocol framework: transport, frames, session state, offline cache |
| `LocalKernel/` | TypeScript local-agent kernel running in JavaScriptCore |
| `DSH-Mizar-LiveActivity/` | Widget Extension: Lock Screen &amp; Dynamic Island |
| `DSH-MizarTests/` | Unit &amp; snapshot suites (no simulator app launch) |
| `DSH-MizarUITests/` | XCUITest suite &amp; `ScreenshotTour` |
| `protocol/fixtures/` | Golden frames recorded from a real host, shared with desktop |
| `media/` | Light, Dark, and iPad README showcase assets |
| `scripts/` | Build, test, mock host, release, and gate scripts |

**CI** ([`.github/workflows/ci.yml`](.github/workflows/ci.yml)) runs the kernel check, unit suite, and snapshots on every PR; adding the `ui` label triggers the UI suite. Protocol specification lives in [`docs/protocol-v1.md`](https://github.com/DSH-Mizar-Dev/AGI-Mizar/blob/main/docs/protocol-v1.md).

</details>

<br>

<a id="license"></a>

## Licence

Released under the **GNU General Public License v3.0** (GPLv3, SPDX: `GPL-3.0-only`); see [LICENSE](LICENSE).

An **App Store additional permission** under section 7 of the GPLv3 is also included, allowing distribution through the Apple App Store or TestFlight while preserving full GPLv3 source availability. See [LICENSE-EXCEPTION](LICENSE-EXCEPTION).
