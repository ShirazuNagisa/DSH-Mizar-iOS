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
struct BalanceView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private let controllerOverride: DeepSeekBalanceController?
    private let refreshOverride: (@MainActor () async -> Void)?
    private let width: CGFloat?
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
        refresh: (@MainActor () async -> Void)? = nil,
        width: CGFloat? = PopoverSize.compact.width,
    ) {
        controllerOverride = controller
        refreshOverride = refresh
        self.width = width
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
        VStack(alignment: .leading, spacing: 16) {
            header
            if dynamicTypeSize.isAccessibilitySize {
                // Enlarged type and a 20-digit figure need room to scroll
                // inside the card, not a second sheet.
                ScrollView { detail }
                    .scrollIndicators(.hidden)
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(maxHeight: 520)
            } else {
                detail
            }
        }
        .padding(16)
        .frame(width: width)
        .frame(maxWidth: width == nil ? .infinity : nil)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("balance.panel")
        .task(id: model.balanceConnectionTag) { await refresh() }
        .onChange(of: controller.state, initial: true) { _, state in
            // The rows outlive the amount: see `lastKnown`.
            if case .ready(let balance) = state { lastKnown = balance }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            Text("balance.title")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Spacer(minLength: 0)
            Button {
                guard !refreshDisabled else { return }
                Task { await refresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13, weight: .semibold))
                    .symbolEffect(.rotate, options: .repeating, isActive: controller.state == .loading)
                    .frame(width: 28, height: 28)
                    .background(.fill.tertiary, in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .disabled(refreshDisabled)
            .accessibilityLabel(Text("balance.refresh"))
            .accessibilityIdentifier("balance.refresh")
        }
    }

    private var detail: some View {
        let rows = walletRows
        return VStack(alignment: .leading, spacing: 14) {
            if let hero = rows.paid.first {
                heroAmount(hero)
            }

            let extras = Array(rows.paid.dropFirst())
            if !extras.isEmpty || !rows.bonus.isEmpty {
                Rectangle()
                    .fill(.primary.opacity(0.12))
                    .frame(height: 0.5)
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(extras.enumerated()), id: \.element.currency) { _, row in
                        compactRow(row, bonus: false)
                    }
                    ForEach(Array(rows.bonus.enumerated()), id: \.element.currency) { _, row in
                        compactRow(row, bonus: true)
                    }
                }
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
                    .transition(.opacity)
                    .accessibilityIdentifier("balance.status")
            }

            Button {
                openURL(DeepSeekBalance.topUpURL)
            } label: {
                Label("balance.top-up", systemImage: "arrow.up.right.square")
                    .foregroundStyle(Theme.onAccent)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .accessibilityIdentifier("balance.topUp")
        }
    }

    /// The first paid wallet, large enough to be the card.
    private func heroAmount(_ row: WalletSlot) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(row.currency)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            amount(row, hero: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A second currency, or a bonus wallet, in one quiet line.
    private func compactRow(_ row: WalletSlot, bonus: Bool) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(row.currency)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                if bonus {
                    Text("balance.bonus")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            amount(row, hero: false)
        }
        .padding(.vertical, 4)
    }

    /// What one wallet says about its amount.
    ///
    /// The three shapes share one height, so the card does not re-lay out when
    /// a figure arrives: a figure, a placeholder of the same height, or 未知.
    @ViewBuilder
    private func amount(_ row: WalletSlot, hero: Bool) -> some View {
        switch row.amount {
        case .value(let value):
            Text(Self.displayAmount(value))
                .font(hero
                    ? .system(size: 34, weight: .bold, design: .rounded).monospacedDigit()
                    : .body.weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(hero ? 0.5 : 0.6)
                .frame(maxWidth: hero ? .infinity : nil, alignment: hero ? .leading : .trailing)
                .frame(minHeight: hero ? 44 : nil)
                .textSelection(.enabled)
                .contentTransition(.numericText())
                .accessibilityIdentifier("balance.amount.\(row.currency)")
        case .loading:
            AmountSkeleton(width: hero ? 168 : 64, height: hero ? 34 : 14)
                .frame(maxWidth: hero ? .infinity : nil, alignment: .leading)
                .frame(minHeight: hero ? 44 : nil, alignment: .leading)
                .accessibilityLabel(Text("balance.loading"))
                .accessibilityIdentifier("balance.loading.\(row.currency)")
        case .unknown:
            Text("Unknown")
                .font(hero
                    ? .system(size: 34, weight: .bold, design: .rounded)
                    : .body.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(minHeight: hero ? 44 : nil, alignment: .leading)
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

    /// Display-only rounding. MizarKit retains the host's exact decimal string;
    /// Decimal avoids the precision loss and scientific-notation drift of Double.
    static func displayAmount(_ value: String) -> String {
        let locale = Locale(identifier: "en_US_POSIX")
        guard var amount = Decimal(string: value, locale: locale), !amount.isNaN else { return "—" }
        var rounded = Decimal()
        NSDecimalRound(&rounded, &amount, 2, .plain)
        guard !rounded.isNaN else { return "—" }
        let parts = NSDecimalString(&rounded, locale).split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        let whole = parts.first.map(String.init) ?? "0"
        let fraction = parts.count == 2 ? String(parts[1]) : ""
        return "\(whole).\(String((fraction + "00").prefix(2)))"
    }

}

/// The amount column while a balance is being read.
///
/// A bar the width and height of a figure, breathing slowly: it says "a number
/// is coming and it goes here", which is the one thing a spinner in a table cell
/// does not. Under Reduce Motion it holds still rather than pulsing -- the shape
/// is the message, and the breath is only the reassurance.
private struct AmountSkeleton: View {
    var width: CGFloat = 64
    var height: CGFloat = 14
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Capsule()
            .fill(.fill.secondary)
            .frame(width: width, height: height)
            .opacity(reduceMotion ? 0.7 : 1)
            .phaseAnimator([false, true], content: { bar, dim in
                bar.opacity(dim && !reduceMotion ? 0.45 : 0.9)
            }, animation: { _ in
                .easeInOut(duration: 0.9)
            })
    }
}
