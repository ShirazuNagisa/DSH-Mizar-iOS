//
//  ClassicSidebarCards.swift
//  DSH-Mizar
//
//  The classic popovers that grow out of the classic sidebar: the wallet with
//  its close button, the connection panel with its latency box, the workspace
//  and session forms, and the history sheet.
//
//  Apple Design draws different cards from the same jobs in `BalanceView`,
//  `ConnectionPanel`, `NewSessionView`, `NewWorkspaceView` and
//  `SyncProgressSheet`. Those files stay on the morph path. Classic calls the
//  types in this file, so a style change cannot leak one drawing into the other.
//

import MizarKit
import SwiftUI

/// The connected computer's official wallets, never the phone's relay credits.
///
/// One page, always the same page. The wallet cards are drawn from the moment
/// the window opens -- a refresh moves only what is *inside* the amount column,
/// never the column itself -- because a panel that is 200 points tall while it
/// loads and 260 when it lands is a panel that jumps under the finger that just
/// tapped refresh. What the amount column holds is the state:
///
///   - a figure, once a balance has arrived;
///   - a placeholder of the figure's own size while one is being read;
///   - 未知 when there is nothing to read it from (no computer, no account, an
///     older plugin) -- the honest answer, and the one the layout has room for.
struct ClassicBalanceCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private let controllerOverride: DeepSeekBalanceController?
    private let refreshOverride: (@MainActor () async -> Void)?
    /// The last balance that did arrive, for its currency layout only.
    ///
    /// The controller drops a balance the moment a new query starts -- an amount
    /// from the previous account must never be shown against the new one -- but
    /// the *rows* are not an amount: keeping them means a refresh redraws the
    /// same card instead of a differently-shaped one.
    @State private var lastKnown: DeepSeekBalance?

    /// Internal offline-hosting seam. Default construction uses the live model unchanged.
    init(
        controller: DeepSeekBalanceController? = nil,
        refresh: (@MainActor () async -> Void)? = nil
    ) {
        controllerOverride = controller
        refreshOverride = refresh
    }

    private var controller: DeepSeekBalanceController { controllerOverride ?? model.deepSeekBalance }
    private var refreshDisabled: Bool {
        (controllerOverride == nil && model.balanceConnectionTag == nil) || controller.state == .loading
    }

    private func refresh() async {
        if let refreshOverride { await refreshOverride() }
        else { await model.refreshDeepSeekBalance() }
    }

    var body: some View {
        VStack(spacing: 14) {
            header
            if dynamicTypeSize.isAccessibilitySize {
                // Keep the window compact without clipping enlarged text or the
                // top-up action. The header and its controls stay in place.
                ScrollView { detail }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: 260)
            } else {
                detail
            }
        }
        .padding(18)
        .frame(width: PopoverSize.compact.width)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("balance.panel")
        .task(id: model.balanceConnectionTag) { await refresh() }
        .onChange(of: controller.state, initial: true) { _, state in
            // The rows outlive the amount: see `lastKnown`.
            if case .ready(let balance) = state { lastKnown = balance }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("balance.title")
                .font(.headline)
                .lineLimit(2)
                .minimumScaleFactor(0.75)
            Spacer(minLength: 0)
            Button {
                Task { await refresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 34, height: 34)
                    .background(.fill.tertiary, in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(refreshDisabled)
            .accessibilityLabel(Text("balance.refresh"))
            .accessibilityIdentifier("balance.refresh")

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 34, height: 34)
                    .background(.fill.tertiary, in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Done"))
            .accessibilityIdentifier("balance.done")
        }
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("balance.explanation")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            // Both cards, whatever the state: the finished page's shape is the
            // page. Only the amount column changes.
            let rows = walletRows
            walletSection("balance.paid", rows: rows.paid)
            if !rows.bonus.isEmpty {
                walletSection("balance.bonus", rows: rows.bonus)
            }

            // Said only when there is something to act on -- an old plugin, a
            // signed-out account, a query that failed. Offline is not one of
            // them: the amounts say 未知 and the connection is the footer's own
            // sentence, not this window's.
            if let note = statusNote {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.rise)
                    .accessibilityIdentifier("balance.status")
            }

            // Always offered, and always in the same place: a top-up is a trip
            // to DeepSeek's own page, which needs no balance to be read first.
            Button {
                // Only this explicit user action opens the fixed official page.
                openURL(DeepSeekBalance.topUpURL)
            } label: {
                Label("balance.top-up", systemImage: "arrow.up.right.square")
                    .foregroundStyle(Theme.onAccent)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .accessibilityIdentifier("balance.topUp")
        }
    }

    /// One wallet card: its title, then one row per currency.
    ///
    /// - Parameters:
    ///   - title: the card's heading.
    ///   - rows: the currencies to draw, with what each amount may say.
    private func walletSection(_ title: LocalizedStringKey, rows: [WalletSlot]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.currency) { index, row in
                    if index > 0 {
                        Divider()
                            .padding(.leading, 14)
                    }
                    LabeledContent(row.currency) {
                        amount(row)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }
            }
            .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        }
    }

    /// What one row says about its amount.
    ///
    /// The three shapes share one column, so the card does not re-lay out when
    /// a figure arrives: a figure, a placeholder of the same height, or 未知.
    ///
    /// - Parameter row: the currency and its state.
    /// - Returns: the trailing half of the row.
    @ViewBuilder
    private func amount(_ row: WalletSlot) -> some View {
        switch row.amount {
        case .value(let value):
            Text(BalanceView.displayAmount(value))
                .font(.body.weight(.semibold))
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
                .contentTransition(.numericText())
                .accessibilityIdentifier("balance.amount.\(row.currency)")
        case .loading:
            AmountSkeleton()
                .accessibilityLabel(Text("balance.loading"))
                .accessibilityIdentifier("balance.loading.\(row.currency)")
        case .unknown:
            Text("Unknown")
                .font(.body.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("balance.unknown.\(row.currency)")
        }
    }

    /// The two cards' rows, and what each amount may say right now.
    private var walletRows: (paid: [WalletSlot], bonus: [WalletSlot]) {
        let state = controller.state
        let known: DeepSeekBalance? = if case .ready(let ready) = state { ready } else { lastKnown }
        // One row per card when nothing has ever been read: DeepSeek bills in
        // CNY, and a card with no rows is a card that looks broken.
        let paid = known?.wallets.map(\.currency) ?? ["CNY"]
        let bonus = known?.bonusWallets.map(\.currency) ?? ["CNY"]
        return (
            paid.map { slot(currency: $0, state: state, in: known?.wallets) },
            bonus.map { slot(currency: $0, state: state, in: known?.bonusWallets) },
        )
    }

    /// What one currency's amount may say, given the controller's state.
    ///
    /// - Parameters:
    ///   - currency: which wallet.
    ///   - state: what the controller is doing.
    ///   - rows: the wallets the last answer carried, when there were any.
    /// - Returns: the slot to draw.
    private func slot(
        currency: String,
        state: DeepSeekBalanceController.State,
        in rows: [DeepSeekWallet]?,
    ) -> WalletSlot {
        switch state {
        case .ready:
            let value = rows?.first { $0.currency == currency }?.balance
            return WalletSlot(currency: currency, amount: value.map { .value($0) } ?? .unknown)
        case .idle, .loading:
            // Idle is the moment between the window opening and the first query
            // leaving, which is a load from the operator's side.
            return WalletSlot(currency: currency, amount: .loading)
        default:
            return WalletSlot(currency: currency, amount: .unknown)
        }
    }

    /// What a card's amount column holds.
    private struct WalletSlot {
        let currency: String
        let amount: AmountSlot
    }

    /// The three things an amount column can say.
    private enum AmountSlot {
        case value(String)
        case loading
        case unknown
    }

    /// Why the amounts say nothing, when there is a reason worth acting on.
    private var statusNote: LocalizedStringKey? {
        switch controller.state {
        case .ready, .loading, .idle, .disconnected: nil
        case .unsupported: "balance.unsupported"
        case .signedOut: "balance.signed-out"
        case .unavailable: "balance.unavailable"
        case .failed: "balance.failed"
        }
    }

}

/// The amount column while a balance is being read.
///
/// A bar the width and height of a figure, breathing slowly: it says "a number
/// is coming and it goes here", which is the one thing a spinner in a table cell
/// does not. Under Reduce Motion it holds still rather than pulsing -- the shape
/// is the message, and the breath is only the reassurance.
private struct AmountSkeleton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Capsule()
            .fill(.fill.secondary)
            .frame(width: 64, height: 14)
            .opacity(reduceMotion ? 0.7 : 1)
            .phaseAnimator([false, true], content: { bar, dim in
                bar.opacity(dim && !reduceMotion ? 0.45 : 0.9)
            }, animation: { _ in
                .easeInOut(duration: 0.9)
            })
    }
}


struct ClassicConnectionPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(alignment: .leading, spacing: 14) {
                status(now: context.date)
                latency
                polling(now: context.date)
                if !model.isConnected {
                    Button {
                        Task {
                            // Manual refresh rather than a plain list read: a
                            // reconnect that lands on the relay while the computer
                            // is also audible on this network is a connection the
                            // operator did not need to pay for, and the scan is
                            // what picks the direct link up.
                            if await model.reconnectFromUser() { await model.manualRefresh() }
                        }
                    } label: {
                        HStack {
                            if model.reconnecting { ProgressView().controlSize(.small) }
                            Text(model.reconnecting ? "Trying…" : "Reconnect")
                        }
                        .foregroundStyle(Theme.onAccent)
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .disabled(model.reconnecting)
                    .accessibilityIdentifier("connection.reconnect")
                    .transition(.rise)
                }
            }
            .padding(18)
            .frame(width: 320)
        }
        .animation(.mizarSmooth, value: model.isConnected)
        .task(id: model.isConnected) {
            // Measured while somebody is looking, and only then.
            guard model.isConnected else { return }
            while !Task.isCancelled {
                await model.measureLatency()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("connection.panel")
    }

    // MARK: Status

    private func status(now: Date) -> some View {
        HStack(spacing: 14) {
            ConnectionDot(live: model.isConnected, size: 14)
                .frame(width: 34, height: 34)
                .background(.fill.tertiary, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(statusTitle)
                    .font(.headline)
                    .contentTransition(.opacity)
                Text(route)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
            if let since = model.connectedSince {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("Up for")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Text(TurnIndexFormat.spell(now.timeIntervalSince(since)))
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .contentTransition(.numericText())
                }
            }
        }
    }

    private var statusTitle: String {
        if model.isConnected { return String(localized: "Connected") }
        if model.reconnecting { return String(localized: "Connecting…") }
        return String(localized: "Offline")
    }

    /// How the phone is reaching the computer, in the operator's terms.
    ///
    /// A relay's own address is not something anybody can act on -- it is a
    /// string of a hostname -- so a relayed link says which tier of the relay is
    /// carrying it instead. The label follows the relay the socket is actually
    /// on, not the account's plan: a paid phone whose host has not moved yet is
    /// still on the free relay, and claiming otherwise is the one thing this
    /// line exists to avoid. A direct link on the operator's own network says
    /// what it is rather than which address answered: there it is the *kind* of
    /// link that matters, because that is what opened the paid features. A
    /// loopback direct link keeps the address, as it always has -- that is the
    /// simulator talking to the Mac, where "the local network" would be a claim
    /// the route does not support.
    private var route: String {
        guard model.isConnected else {
            return model.hasStoredIndex ? String(localized: "Showing saved history") : String(localized: "Not reachable")
        }
        // The same fact the sidebar's footer is drawn from; the model owns the
        // classification so the two lines cannot disagree.
        if model.isLocalAgentMode { return String(localized: "On this device") }
        if model.isLocalCommunication { return String(localized: "On the local network") }
        switch model.activeEndpoint {
        case .relay(let baseURL):
            // The operator's own server is neither a tier nor a plan: it says
            // which server it is, and no plan copy is shown for it.
            if RelayTier.isSelfHosted(baseURL) {
                return String(localized: "Self-hosted server")
            }
            return RelayTier.isPaidRelay(baseURL)
                ? String(localized: "High-bandwidth server")
                : String(localized: "Free-tier server")
        case .direct(let authority):
            return String(format: String(localized: "Direct · %@"), authority)
        case .p2p:
            // No address to show: the two ends met at a port neither of them
            // chose and neither keeps. What the operator can act on is the kind
            // of link it is, which is the same word the switch uses.
            return String(localized: "P2P direct connection")
        case nil:
            return model.host?.authority ?? ""
        }
    }

    // MARK: Latency

    private var latency: some View {
        let samples = model.latencySamples
        let last = samples.last
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Latency")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                Spacer(minLength: 0)
                // Always drawn, so the reading has one element to find it by:
                // the verdict once there is a sample, "Measuring…" until then.
                Text(last.map { quality($0).label } ?? String(localized: "Measuring…"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(last.map { quality($0).tint } ?? Color.secondary)
                    .contentTransition(.opacity)
                    .accessibilityIdentifier("connection.latency")
            }
            HStack(alignment: .lastTextBaseline, spacing: 3) {
                // One line, whatever the reading is. Three digits plus the
                // Chinese unit -- "毫秒" is twice the width of "ms" -- used to
                // be squeezed onto two lines the moment a relay's latency
                // crossed 100 ms: the number is a value, and a value split
                // between two lines is a different number. The reading keeps
                // its width (it is the answer); the unit gives way first.
                Text(last.map { "\(Int($0.rounded()))" } ?? "—")
                    .font(.system(size: 34, weight: .bold, design: .rounded).monospacedDigit())
                    .lineLimit(1)
                    .layoutPriority(1)
                    .contentTransition(.numericText())
                    .animation(.mizarSnappy, value: last.map { Int($0) })
                Text("ms")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                Spacer(minLength: 8)
                LatencyTrace(samples: samples, tint: last.map { quality($0).tint } ?? .secondary)
                    .frame(width: 140, height: 38)
            }
        }
        .padding(14)
        .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
    }

    private func quality(_ milliseconds: Double) -> (label: String, tint: Color) {
        switch milliseconds {
        case ..<80: (String(localized: "Excellent"), Theme.running)
        case ..<250: (String(localized: "Good"), Theme.accentText)
        case ..<700: (String(localized: "Slow"), Theme.waiting)
        default: (String(localized: "Poor"), Theme.failed)
        }
    }

    // MARK: Polling

    private func polling(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Keeping current")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)

            row {
                if model.runningPollIsActive {
                    PollDial(fraction: nextTickFraction(now: now))
                } else {
                    Image(systemName: "pause.circle")
                        .foregroundStyle(.tertiary)
                }
            } title: {
                Text(model.runningPollIsActive ? "Following the running turn" : "Running-turn poll is idle")
            } detail: {
                Text(pollDetail(now: now))
                    .contentTransition(.numericText())
                    .accessibilityIdentifier("connection.poll")
            }

            row {
                Image(systemName: model.listensForHostEvents ? "dot.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash")
                    .foregroundStyle(model.listensForHostEvents ? Theme.accentText : Color.secondary)
                    .symbolEffect(.variableColor.iterative, options: .repeat(.continuous), isActive: model.listensForHostEvents)
            } title: {
                Text(model.listensForHostEvents ? "Live updates from the computer" : "Not receiving live updates")
            } detail: {
                Text(String(format: String(localized: "Requests re-checked every %lld s as a fallback"), seconds(model.interactionFallbackInterval)))
            }

            if model.runningPollFailures > 0 {
                row {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.waiting)
                } title: {
                    Text(String(format: String(localized: "%lld reads in a row did not land"), model.runningPollFailures))
                } detail: {
                    Text("The socket is rebuilt after two.")
                }
                .transition(.rise)
            }
        }
        .animation(.mizarSmooth, value: model.runningPollIsActive)
        .animation(.mizarSmooth, value: model.runningPollFailures)
    }

    private func row<Icon: View, Title: View, Detail: View>(
        @ViewBuilder icon: () -> Icon,
        @ViewBuilder title: () -> Title,
        @ViewBuilder detail: () -> Detail,
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            icon()
                .font(.body)
                .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 2) {
                title()
                    .font(.subheadline.weight(.medium))
                detail()
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    private func seconds(_ duration: Duration) -> Int {
        Int(duration.components.seconds)
    }

    private func nextTickFraction(now: Date) -> Double {
        guard let last = model.lastPollTickAt else { return 0 }
        let interval = Double(seconds(model.runningPollInterval))
        return min(1, max(0, now.timeIntervalSince(last) / max(1, interval)))
    }

    private func pollDetail(now: Date) -> String {
        let interval = seconds(model.runningPollInterval)
        guard model.runningPollIsActive else {
            return String(format: String(localized: "Starts by itself when a turn runs, every %lld s"), interval)
        }
        guard let last = model.lastPollTickAt else {
            return String(format: String(localized: "Every %lld s · first read soon"), interval)
        }
        let next = max(0, interval - Int(now.timeIntervalSince(last)))
        return String(format: String(localized: "Every %lld s · next read in %lld s"), interval, next)
    }
}

/// A dial that fills towards the poll's next read.
private struct PollDial: View {
    let fraction: Double

    var body: some View {
        ZStack {
            Circle()
                .stroke(.secondary.opacity(0.2), lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 1), value: fraction)
            MizarRing(ink: 13, motion: .running)
        }
        .frame(width: 20, height: 20)
    }
}

/// The last couple of dozen round trips, as a line with a soft fill under it.
private struct LatencyTrace: View {
    let samples: [Double]
    let tint: Color

    var body: some View {
        Canvas { context, size in
            guard samples.count > 1 else {
                let y = size.height * 0.7
                var line = Path()
                line.move(to: CGPoint(x: 0, y: y))
                line.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(line, with: .color(.secondary.opacity(0.25)), style: StrokeStyle(lineWidth: 1.5, dash: [3, 4]))
                return
            }
            let ceiling = max(60, (samples.max() ?? 60) * 1.25)
            let step = size.width / CGFloat(AppModel.latencyHistory - 1)
            let start = size.width - step * CGFloat(samples.count - 1)
            let points = samples.enumerated().map { index, value in
                CGPoint(x: start + CGFloat(index) * step, y: size.height * (1 - CGFloat(value / ceiling)))
            }
            var line = Path()
            line.addLines(points)
            var fill = line
            fill.addLine(to: CGPoint(x: points.last!.x, y: size.height))
            fill.addLine(to: CGPoint(x: points.first!.x, y: size.height))
            fill.closeSubpath()
            context.fill(fill, with: .linearGradient(
                Gradient(colors: [tint.opacity(0.28), tint.opacity(0)]),
                startPoint: .zero,
                endPoint: CGPoint(x: 0, y: size.height),
            ))
            context.stroke(line, with: .color(tint), style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
            if let last = points.last {
                context.fill(Path(ellipseIn: CGRect(x: last.x - 3, y: last.y - 3, width: 6, height: 6)), with: .color(tint))
            }
        }
        .accessibilityHidden(true)
    }
}



struct ClassicNewSessionSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var path = ""
    @State private var creating = false

    var body: some View {
        NavigationStack {
            Form {
                if !model.workspaceChoices.isEmpty {
                    // "Workspaces", not "Recent": these are DSH's workspaces, not
                    // a recency-ordered history of anything, and a heading that
                    // says otherwise makes the operator wonder what happened to
                    // the ones they deleted.
                    Section("Workspaces") {
                        ForEach(model.workspaceChoices) { workspace in
                            Button {
                                Task { await create(workspace.path) }
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(workspace.title)
                                        .foregroundStyle(.primary)
                                    Text(workspace.path)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.head)
                                }
                            }
                            // On the row, not on a container: an identifier on a
                            // container does not reach the accessibility tree,
                            // so a test looking for it would report the screen
                            // as empty while it is full.
                            .accessibilityIdentifier("workspace.choice.\(workspace.path)")
                        }
                    }
                }

                // The on-device agent manages its own sandbox: `session.create`
                // answers REMOTE_ERROR for any `cwd` but its workspace root, so
                // the free-form field would be a field that cannot be used. The
                // kernel's own workspace is the row above.
                if !model.isLocalAgentMode {
                    Section("Anywhere else") {
                        TextField("/Users/you/projects/thing", text: $path)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.body.monospaced())
                    }

                    Section {
                        Button("Start session") {
                            Task { await create(path.trimmingCharacters(in: .whitespacesAndNewlines)) }
                        }
                        .tint(Theme.accentText)
                        .disabled(path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || creating)
                    } footer: {
                        Text("The host opens this directory and starts a session in it.")
                    }
                }
            }
            .navigationTitle("New session")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .disabled(creating)
        }
    }

    private func create(_ cwd: String) async {
        guard !cwd.isEmpty else { return }
        creating = true
        _ = await model.createSession(cwd: cwd)
        creating = false
        dismiss()
    }
}


struct ClassicNewWorkspaceSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var path = ""
    @State private var creating = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Folder on the computer, for example /Users/you/projects/thing", text: $path)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                        .accessibilityIdentifier("workspace.new.path")
                } header: {
                    Text("Workspace folder")
                } footer: {
                    // What actually happens, including the part the operator
                    // could otherwise only find out by trying: the directory is
                    // the computer's, and it is not created for them.
                    Text("Makes this folder a workspace on the computer and starts a session in it. The folder has to exist there already.")
                }

                Section {
                    Button {
                        Task { await create() }
                    } label: {
                        ZStack {
                            Text("Create workspace").opacity(creating ? 0 : 1)
                            if creating { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(trimmed.isEmpty || creating)
                    .accessibilityIdentifier("workspace.new.create")
                }
            }
            .navigationTitle("New workspace")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("workspace.new.cancel")
                }
            }
            .disabled(creating)
        }
        .frame(width: PopoverSize.compact.width, height: 320)
    }

    /// The path as typed, without the whitespace a paste leaves behind.
    private var trimmed: String {
        path.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Ask the computer for a session in that directory.
    ///
    /// One request, because that is the request that exists: it is what makes
    /// the workspace on the host (see the file's own note). The window closes on
    /// the way back either way -- a refusal is on the sidebar's problem line,
    /// which is where every other failed request in this app is said.
    private func create() async {
        guard !trimmed.isEmpty else { return }
        creating = true
        _ = await model.createSession(cwd: trimmed)
        creating = false
        dismiss()
    }
}

struct ClassicSyncProgressSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private var progress: AppModel.SyncProgress? { model.syncProgress }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if let progress, progress.total > 0 {
                    MizarRing(motion: .opening(progress.fraction), size: 56)
                    Text("Syncing \(progress.completed) of \(progress.total)")
                        .font(.headline)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(.mizarSnappy, value: progress.completed)
                        .accessibilityIdentifier("sync.counter")
                    Text(progress.current.isEmpty ? "…" : progress.current)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    // The estimate is the whole point of the sheet. A count of
                    // "3 of 24" says how far it has come and nothing about how
                    // long that took; on a relay the two are not proportional.
                    if progress.remaining != nil {
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            Text("About \(spellDuration(progress.remaining ?? 0)) left")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .accessibilityIdentifier("sync.eta")
                        }
                    }
                } else if progress != nil {
                    ProgressView()
                    Text("Looking for sessions…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if let problem = model.syncProblem {
                    // Not "up to date". Saying everything is stored when the
                    // request was never sent is a claim about the operator's
                    // data made out of nothing -- and it is what tapping refresh
                    // with the computer unreachable used to say.
                    Label("Could not refresh", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(problem)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("sync.problem")
                } else {
                    Label("Up to date", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .symbolEffect(.bounce, options: .nonRepeating)
                    Text("Every conversation on this computer is stored on this phone.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                // What the host says it has, which is the figure the operator can
                // check against the computer's own sidebar. A refresh is when somebody
                // would notice the two disagreeing, so it is where the answer
                // belongs -- and "the computer has not said" is a different line from
                // "0", because only one of them is a reason to act.
                Text(model.workspaceCountLine)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .accessibilityIdentifier("sync.workspaces")
            }
            .padding(28)
            .navigationTitle("History")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("sync.done")
                }
            }
        }
        // Tall enough for the figures first and the workspace count last: the
        // sheet grew a line when that count arrived, and a detent that clips the
        // last line is a line nobody reads.
        // The window's own size: a column of figures, no taller than they are.
        .frame(width: 320, height: progress == nil ? 230 : 290)
        .animation(.mizarSmooth, value: progress?.total ?? -1)
    }
}

