// [travel] Flight detail sheet: route & schedule, expandable fare/bag/change/refund policies, multi-leg segments,
// Why It Fits, Cautions, Book Flight (auto-hidden once booking is requested), Watch Price, and Open Site.

import SwiftUI
import UIKit

enum FlightDetailSheet {
    @discardableResult
    static func present(_ flight: TravelCards.Flight,
                        asks: Set<TravelCards.Ask>,
                        bookingLocked: Bool,
                        from vc: UIViewController,
                        onAsk: @escaping (TravelCards.Ask) -> Void) -> UIViewController {
        let box = WeakPresenterBox(vc: nil)
        let host = UIHostingController(rootView: HQScaledRoot(FlightDetailView(
            flight: flight,
            asks: asks,
            bookingLocked: bookingLocked,
            onAsk: { ask in
                vc.dismiss(animated: true) { onAsk(ask) }
            },
            onOpenSite: {
                LinkOpener.open(flight.url, from: box.vc ?? vc)
            }
        )))
        box.vc = host
        let sheet = ChatSheet.wrap(host, title: flight.routeLabel, detents: [.medium(), .large()])
        ChatSheet.wrapTitle(host)
        #if targetEnvironment(macCatalyst)
        SheetStyle.macPage(sheet, width: dp(620), from: vc)
        #else
        SheetStyle.widen(sheet, to: 620, from: vc)
        #endif
        vc.present(sheet, animated: true)
        return sheet
    }

    private final class WeakPresenterBox {
        weak var vc: UIViewController?
        init(vc: UIViewController?) { self.vc = vc }
    }
}

private struct FlightDetailView: View {
    let flight: TravelCards.Flight
    let asks: Set<TravelCards.Ask>
    let bookingLocked: Bool
    let onAsk: (TravelCards.Ask) -> Void
    let onOpenSite: () -> Void
    @State private var rulesExpanded = true
    @State private var confirmingSwitch = false
    @State private var submitted = false

    private func submit(_ ask: TravelCards.Ask) {
        guard !submitted else { return }
        submitted = true
        onAsk(ask)
    }

    private var hasRules: Bool {
        !flight.carryOn.isEmpty || !flight.checkedBag.isEmpty || !flight.changeRule.isEmpty || !flight.refundRule.isEmpty
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: dp(14)) {
                headerCard
                if !flight.segments.isEmpty { segmentsCard }
                if hasRules { rulesCard }
                if !flight.why.isEmpty || !flight.caution.isEmpty { notesCard }
                actionsSection
            }
            .padding(.horizontal, dp(16))
            .padding(.vertical, dp(12))
        }
        .background(Color(uiColor: HQPalette.sheetPage))
        .accessibilityIdentifier("travel.flight.sheet")
        .alert("Request this flight instead?", isPresented: $confirmingSwitch) {
            Button("Book This Flight") { submit(.book) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You already requested booking for another flight from this search. Ask Hermes to book \(flight.airline) \(flight.routeLabel) instead?")
        }
    }

    private var headerCard: some View {
        let times = TravelCards.timeRange(flight.departTime, flight.arriveTime)
        return VStack(alignment: .leading, spacing: dp(10)) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: dp(4)) {
                    Text(flight.airline + (flight.flightNumber.isEmpty ? "" : " · \(flight.flightNumber)"))
                        .font(Font.hq(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.hqLabel2)
                    if !times.isEmpty {
                        Text(times)
                            .font(Font.hq(.title3, weight: .semibold))
                            .foregroundStyle(Color.hqLabel)
                    }
                    Text([flight.duration, flight.stopsLabel, flight.cabin, flight.fareTier].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: dp(2)) {
                    Text(ShoppingCards.price(flight.price, currency: flight.currency))
                        .font(Font.hq(.title3, weight: .bold))
                        .foregroundStyle(Color.hqLabel)
                    if let was = flight.was {
                        Text(ShoppingCards.price(was, currency: flight.currency))
                            .font(Font.hq(.caption))
                            .strikethrough()
                            .foregroundStyle(Color.hqLabel2)
                    }
                    if !flight.badge.isEmpty {
                        Text(flight.badge)
                            .font(Font.hq(.caption2, weight: .semibold))
                            .foregroundStyle(Color.hqTint)
                            .padding(.horizontal, dp(8)).padding(.vertical, dp(4))
                            .background(Color.hqTint.opacity(0.12), in: .capsule)
                    }
                }
            }
        }
        .padding(dp(14))
        .background(Color(uiColor: HQPalette.sheetCard), in: .rect(cornerRadius: HQShape.radius(16, .card)))
    }

    private var segmentsCard: some View {
        VStack(alignment: .leading, spacing: dp(10)) {
            Text("ITINERARY")
                .font(Font.hq(.caption, weight: .semibold))
                .foregroundStyle(Color.hqLabel2)
            ForEach(Array(flight.segments.enumerated()), id: \.offset) { idx, seg in
                if idx > 0 { Divider() }
                VStack(alignment: .leading, spacing: dp(4)) {
                    HStack {
                        Text("\(seg.origin) → \(seg.destination)")
                            .font(Font.hq(.subheadline, weight: .semibold))
                            .foregroundStyle(Color.hqLabel)
                        Spacer()
                        Text(seg.duration)
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqLabel2)
                    }
                    let segTimes = TravelCards.timeRange(seg.departTime, seg.arriveTime)
                    let carrier = [seg.airline, seg.flightNumber].filter { !$0.isEmpty }.joined(separator: " ")
                    let segSub = [segTimes, carrier].filter { !$0.isEmpty }.joined(separator: " · ")
                    if !segSub.isEmpty {
                        Text(segSub)
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqLabel2)
                    }
                    if !seg.layover.isEmpty {
                        Text(seg.layover)
                            .font(Font.hq(.caption, weight: .medium))
                            .foregroundStyle(Color.hqOrange)
                    }
                }
            }
        }
        .padding(dp(14))
        .background(Color(uiColor: HQPalette.sheetCard), in: .rect(cornerRadius: HQShape.radius(16, .card)))
    }

    private var rulesCard: some View {
        VStack(alignment: .leading, spacing: dp(10)) {
            Button {
                if HQMotion.reduced { rulesExpanded.toggle() }
                else { withAnimation(HQMotion.swiftUI(.easeInOut(duration: HQMotion.quick))) { rulesExpanded.toggle() } }
            } label: {
                HStack {
                    Text("BAGS, CHANGES & REFUNDS")
                        .font(Font.hq(.caption, weight: .semibold))
                        .foregroundStyle(Color.hqLabel2)
                    Spacer()
                    Image(systemName: rulesExpanded ? "chevron.up" : "chevron.down")
                        .font(Font.hq(.caption, weight: .semibold))
                        .foregroundStyle(Color.hqLabel2)
                }
                .padding(.horizontal, dp(8))
                .padding(.vertical, dp(6))
                .contentShape(Rectangle())
                .hqPointerFill(HQShape.radius(8, .control))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, -dp(8))
            .padding(.vertical, -dp(6))
            .accessibilityIdentifier("travel.flight.rulesToggle")

            if rulesExpanded {
                VStack(alignment: .leading, spacing: dp(8)) {
                    if !flight.carryOn.isEmpty { ruleRow(icon: "bag", title: "Carry-on", value: flight.carryOn) }
                    if !flight.checkedBag.isEmpty { ruleRow(icon: "suitcase", title: "Checked Bag", value: flight.checkedBag) }
                    if !flight.changeRule.isEmpty { ruleRow(icon: "arrow.triangle.2.circlepath", title: "Changes", value: flight.changeRule) }
                    if !flight.refundRule.isEmpty { ruleRow(icon: "arrow.uturn.backward.circle", title: "Refunds", value: flight.refundRule) }
                }
            }
        }
        .padding(dp(14))
        .background(Color(uiColor: HQPalette.sheetCard), in: .rect(cornerRadius: HQShape.radius(16, .card)))
    }

    private func ruleRow(icon: String, title: String, value: String) -> some View {
        HStack(alignment: .top, spacing: dp(10)) {
            Image(systemName: icon)
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqTint)
                .frame(width: dp(18))
            VStack(alignment: .leading, spacing: dp(2)) {
                Text(title).font(Font.hq(.caption, weight: .semibold)).foregroundStyle(Color.hqLabel2)
                Text(value).font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var notesCard: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            if !flight.why.isEmpty {
                Text("WHY IT FITS").font(Font.hq(.caption, weight: .semibold)).foregroundStyle(Color.hqLabel2)
                ForEach(Array(flight.why.enumerated()), id: \.offset) { _, line in
                    Label(line, systemImage: "checkmark.circle.fill")
                        .font(Font.hq(.subheadline))
                        .foregroundStyle(Color.hqLabel)
                }
            }
            if !flight.caution.isEmpty {
                Text("THINGS TO NOTE").font(Font.hq(.caption, weight: .semibold)).foregroundStyle(Color.hqOrange)
                ForEach(Array(flight.caution.enumerated()), id: \.offset) { _, line in
                    Label(line, systemImage: "exclamationmark.triangle.fill")
                        .font(Font.hq(.subheadline))
                        .foregroundStyle(Color.hqLabel)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(dp(14))
        .background(Color(uiColor: HQPalette.sheetCard), in: .rect(cornerRadius: HQShape.radius(16, .card)))
    }

    private var actionsSection: some View {
        VStack(spacing: dp(10)) {
            if asks.contains(.book) {
                Label("Booking Requested", systemImage: "checkmark.circle.fill")
                    .font(Font.hq(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.hqLabel2)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, dp(12))
                    .background(Color(uiColor: HQPalette.sheetCard), in: .capsule)
                    .accessibilityIdentifier("travel.flight.booked")
            } else if bookingLocked {
                VStack(spacing: dp(6)) {
                    Text("Another flight from this search was already requested")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                        .multilineTextAlignment(.center)
                    Button {
                        confirmingSwitch = true
                    } label: {
                        Text("Book This Flight Instead")
                            .font(Font.hq(.subheadline, weight: .semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .hqBorderedButtonStyle()
                    .disabled(submitted)
                    .accessibilityIdentifier("travel.flight.bookInstead")
                }
            } else {
                Button {
                    submit(.book)
                } label: {
                    Text("Book Flight · \(ShoppingCards.price(flight.price, currency: flight.currency))")
                        .font(Font.hq(.body, weight: .semibold))
                        .frame(maxWidth: .infinity)
                }
                .hqProminentButtonStyle()
                .disabled(submitted)
                .accessibilityIdentifier("travel.flight.book")
            }
            HStack(spacing: dp(10)) {
                if asks.contains(.watchPrice) {
                    Label("Watching Fare", systemImage: "bell.fill")
                        .font(Font.hq(.footnote, weight: .semibold))
                        .foregroundStyle(Color.hqLabel2)
                        .frame(maxWidth: .infinity, minHeight: dp(40))
                        .background(Color(uiColor: HQPalette.sheetCard), in: .capsule)
                } else {
                    Button {
                        submit(.watchPrice)
                    } label: {
                        Label("Watch Fare", systemImage: "bell")
                            .font(Font.hq(.subheadline, weight: .medium))
                            .frame(maxWidth: .infinity)
                    }
                    .hqBorderedButtonStyle()
                    .disabled(submitted)
                    .accessibilityIdentifier("travel.flight.watch")
                }
                Button {
                    onOpenSite()
                } label: {
                    Label("Open Site", systemImage: "safari")
                        .font(Font.hq(.subheadline, weight: .medium))
                        .frame(maxWidth: .infinity)
                }
                .hqBorderedButtonStyle()
                .accessibilityIdentifier("travel.flight.site")
            }
        }
    }
}
