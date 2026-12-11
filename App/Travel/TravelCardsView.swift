// [travel] Native UIKit cards for Flights (`show_flights`) and Hotels (`show_hotels`) inside the chat transcript.
// Exact height calculation off-main-thread so 120 Hz scrolling stays rock-solid.

import UIKit

// MARK: - Type and sizes

/// The cards' fonts and line heights at a text size. The layout (off the main thread) and the views read the same
/// ones, so what is measured is what is drawn: a card grows with the text instead of squeezing a line (the price) out.
nonisolated struct TravelCardType {
    let category: UIContentSizeCategory
    /// Accessibility text sizes: a flight's price gets a line of its own and names may take two lines.
    var big: Bool { category.isAccessibilityCategory }
    var title: UIFont { PromptFonts.font(.subheadline, category, weight: .semibold, cap: 26) }
    var price: UIFont { PromptFonts.font(.subheadline, category, weight: .bold, cap: 26) }
    var body: UIFont { PromptFonts.font(.footnote, category, cap: 24) }
    var bodyStrong: UIFont { PromptFonts.font(.footnote, category, weight: .semibold, cap: 24) }
    var small: UIFont { PromptFonts.font(.caption1, category, cap: 22) }
    var smallStrong: UIFont { PromptFonts.font(.caption1, category, weight: .semibold, cap: 22) }
    var badge: UIFont { PromptFonts.font(.caption2, category, weight: .semibold, cap: 20) }
    var chip: UIFont { PromptFonts.font(.footnote, category, weight: .medium, cap: 24) }
    /// Lines a note above the cards may take.
    var noteLines: Int { big ? 4 : 3 }
    var chipHeight: CGFloat { max(dp(32), Self.line(chip) + dp(14)) }

    static func line(_ font: UIFont) -> CGFloat { ceil(font.lineHeight) }

    /// Whole lines `text` takes in `font` at `width`, capped at `maxLines`.
    /// Measured with TextKit (`NSLayoutManager` + `NSTextContainer`) so line wrapping matches `UILabel` on both iOS and Mac.
    static func lineCount(_ text: String, _ font: UIFont, width: CGFloat, maxLines: Int) -> Int {
        guard !text.isEmpty, maxLines > 0 else { return 0 }
        let measureW = max(40, width - dp(2))
        let attributed = PromptLayout.text(text, font, ChatPalette.label)
        let (layout, _) = PromptLayout.clamped(attributed, width: measureW, maxLines: maxLines)
        return max(1, min(maxLines, PromptLayout.lineCount(layout)))
    }

    /// The height of `text` in `font` at `width`: whole lines, at most `maxLines` of them.
    static func height(_ text: String, _ font: UIFont, width: CGFloat, maxLines: Int) -> CGFloat {
        guard !text.isEmpty, maxLines > 0 else { return 0 }
        let measureW = max(40, width - dp(2))
        let attributed = PromptLayout.text(text, font, ChatPalette.label)
        let (layout, _) = PromptLayout.clamped(attributed, width: measureW, maxLines: maxLines)
        let count = max(1, min(maxLines, PromptLayout.lineCount(layout)))
        return max(ceil(layout.size.height), CGFloat(count) * line(font))
    }

    /// Multi-line wrapped layout for follow-up chips so chips never clip off-edge on Mac or narrow panes.
    static func chipLayout(_ texts: [String], width: CGFloat, type: TravelCardType) -> (frames: [(text: String, frame: CGRect)], height: CGFloat) {
        guard !texts.isEmpty else { return ([], 0) }
        let chipH = type.chipHeight
        let font = type.chip
        let gap: CGFloat = dp(6)
        let maxW = max(80, width)
        var x: CGFloat = 0
        var y: CGFloat = 0
        var placed: [(String, CGRect)] = []
        for text in texts {
            let w = min(maxW, ceil((text as NSString).size(withAttributes: [.font: font]).width) + dp(28))
            if x > 0, x + w > maxW {
                x = 0
                y += chipH + gap
            }
            placed.append((text, CGRect(x: x, y: y, width: w, height: chipH)))
            x += w + gap
        }
        return (placed, y + chipH)
    }

    /// Wrapped rows of follow-up chips with Mac pointer feedback.
    @MainActor static func chips(_ texts: [String], width: CGFloat, type: TravelCardType, action: @escaping (String) -> Void) -> UIView {
        let laid = chipLayout(texts, width: width, type: type)
        let container = UIView(frame: CGRect(x: 0, y: 0, width: width, height: laid.height))
        let font = type.chip
        for (text, frame) in laid.frames {
            let btn = UIButton(type: .system).hqPad()
            var cfg = UIButton.Configuration.filled()
            cfg.baseBackgroundColor = ChatPalette.fill2
            cfg.baseForegroundColor = ChatPalette.label
            cfg.title = text
            cfg.cornerStyle = .capsule
            cfg.contentInsets = NSDirectionalEdgeInsets(top: dp(6), leading: dp(12), bottom: dp(6), trailing: dp(12))
            cfg.titleLineBreakMode = .byTruncatingTail
            cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { a in
                var out = a; out.font = font; return out
            }
            btn.configuration = cfg
            btn.frame = frame
            btn.addAction(UIAction { _ in
                Haptics.play(.selection)
                action(text)
            }, for: .primaryActionTriggered)
            #if targetEnvironment(macCatalyst)
            PointerEffects.button(btn)
            #endif
            container.addSubview(btn)
        }
        return container
    }

    /// `view` at exactly `height` in a card's stack.
    @MainActor static func pinned(_ view: UIView, _ height: CGFloat) -> UIView {
        view.heightAnchor.constraint(equalToConstant: height).isActive = true
        return view
    }
}

/// Interactive card tile control used for flight rows and hotel tiles: dims on iOS press, keeps crisp hover/press fill on Mac.
private class TravelCardControl: UIControl {
    /// [rich-cards] Right-click / long-press: Open <site> and Copy Link for the option's own link.
    lazy var linkMenu = CardLinkMenu(attachedTo: self)

    override init(frame: CGRect) {
        super.init(frame: frame)
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (control: TravelCardControl, _) in
            control.applyCardChrome()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isHighlighted: Bool {
        didSet { alpha = PointerEffects.dim(isHighlighted, to: 0.6) }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { applyCardChrome() }
    }

    func applyCardChrome(traits: UITraitCollection? = nil) {
        let resolved = traits ?? traitCollection
        backgroundColor = ChatPalette.promptCard
        layer.cornerRadius = ChatMetrics.insetCardRadius
        layer.cornerCurve = .continuous
        let edge = ChatPalette.promptEdge.resolvedColor(with: resolved)
        layer.borderColor = edge.cgColor
        layer.borderWidth = edge.cgColor.alpha > 0 ? max(HQShape.pixel(resolved.displayScale), 1) : 0
    }
}

// MARK: - Flights Card Layout & View

nonisolated struct FlightsCardGeometry: @unchecked Sendable {
    var width: CGFloat
    var height: CGFloat
    var gapAbove: CGFloat
    var category: UIContentSizeCategory
}

nonisolated enum FlightsCardLayout {
    static let side: CGFloat = MacIdiom.pt(16)
    static let cardGap: CGFloat = MacIdiom.pt(8)
    /// Flights shown before "N more".
    static let shown = 4

    /// The height of each piece of the card, top to bottom (0: not there). The view pins each piece to the same number.
    /// [rich-cards] No `step`: one complete call never moves past it, so "Checking the fare" read as still working.
    struct Pieces {
        var header: CGFloat = 0, note: CGFloat = 0, relaxed: CGFloat = 0
        var row: CGFloat = 0, rows = 0
        var more: CGFloat = 0, chips: CGFloat = 0
        var height: CGFloat {
            let all = ([header, note, relaxed] + Array(repeating: row, count: rows) + [more, chips]).filter { $0 > 0 }
            return all.reduce(0, +) + CGFloat(max(0, all.count - 1)) * FlightsCardLayout.cardGap
        }
    }

    /// The wishes the search let go of, said as that (not as a filter the list is under).
    static func relaxedWords(_ flights: TravelCards.Flights) -> String { "No exact match. Dropped: \(flights.relaxedFilters.joined(separator: ", "))" }

    /// One flight's row: three lines beside the price; at accessibility sizes the times, the route, two lines of
    /// details and the price each on their own line.
    static func rowHeight(_ type: TravelCardType) -> CGFloat {
        let line = TravelCardType.line
        if type.big { return line(type.title) * 2 + line(type.body) * 2 + line(type.price) + 4 * dp(3) + dp(22) }
        return max(dp(76), line(type.title) + line(type.body) + line(type.small) + 2 * dp(2) + dp(22))
    }

    static func pieces(_ card: FlightsCardRow, width: CGFloat, category: UIContentSizeCategory) -> Pieces {
        let type = TravelCardType(category: category)
        let f = card.flights
        var p = Pieces()
        let header = TravelCards.header(f)
        if !header.isEmpty {
            p.header = TravelCardType.height(header, type.smallStrong, width: width, maxLines: HotelsCardLayout.metaLines(type))
        }
        if !f.note.isEmpty { p.note = TravelCardType.height(f.note, type.body, width: width, maxLines: type.noteLines) }
        if !f.relaxedFilters.isEmpty {
            p.relaxed = TravelCardType.height(relaxedWords(f), type.smallStrong, width: width - dp(20), maxLines: type.noteLines) + dp(12)
        }
        p.rows = card.expanded ? f.flights.count : min(shown, f.flights.count)
        p.row = rowHeight(type)
        if f.flights.count > shown { p.more = max(dp(30), TravelCardType.line(type.bodyStrong) + dp(10)) }
        if !f.followUps.isEmpty, !card.followUpsDone { p.chips = TravelCardType.chipLayout(f.followUps, width: width, type: type).height }
        return p
    }

    static func make(_ card: FlightsCardRow, gap: CGFloat, width: CGFloat, category: UIContentSizeCategory) -> RowLayout {
        let cardW = PromptLayout.cardWidth(for: width)
        let f = card.flights
        let inner = ceil(pieces(card, width: cardW, category: category).height)
        let geo = FlightsCardGeometry(width: cardW, height: inner, gapAbove: gap + dp(6), category: category)
        let layout = PromptRowLayout(
            cardFrame: nil,
            texts: [],
            approval: nil,
            travel: .flights(geo),
            accessibility: "\(f.flights.count) flights"
        )
        return RowLayout(height: ceil(gap + dp(6) + inner + dp(8)), content: .prompt(layout))
    }
}

final class FlightsCardView: UIView {
    var onOpenFlight: ((Int) -> Void)?
    var onFollowUp: ((String) -> Void)?
    var onToggle: (() -> Void)?

    private let stack = UIStackView()
    private var row: FlightsCardRow?
    private var flightControls: [TravelCardControl] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        stack.axis = .vertical
        stack.spacing = FlightsCardLayout.cardGap
        addSubview(stack)
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (view: FlightsCardView, _) in
            view.restyleCards()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func reset() {
        row = nil
        flightControls.removeAll()
        for view in stack.arrangedSubviews { stack.removeArrangedSubview(view); view.removeFromSuperview() }
    }

    private func restyleCards() {
        for control in flightControls { control.applyCardChrome(traits: traitCollection) }
    }

    func configure(_ card: FlightsCardRow, _ g: FlightsCardGeometry) {
        row = card
        flightControls.removeAll()
        stack.frame = CGRect(x: FlightsCardLayout.side, y: g.gapAbove, width: g.width, height: g.height)
        for view in stack.arrangedSubviews { stack.removeArrangedSubview(view); view.removeFromSuperview() }

        let f = card.flights
        let type = TravelCardType(category: g.category)
        let p = FlightsCardLayout.pieces(card, width: g.width, category: g.category)
        // [rich-cards] The trip (or the one route every row shares) once, as the hotels' header: the rows keep their
        // width for the times.
        if p.header > 0 {
            let header = UILabel()
            header.text = TravelCards.header(f)
            header.font = type.smallStrong
            header.textColor = ChatPalette.label2
            header.numberOfLines = HotelsCardLayout.metaLines(type)
            header.lineBreakMode = .byTruncatingTail
            header.accessibilityIdentifier = "travel.flights.header"
            stack.addArrangedSubview(TravelCardType.pinned(header, p.header))
        }
        if !f.note.isEmpty {
            let note = UILabel()
            note.text = f.note
            note.font = type.body
            note.textColor = ChatPalette.label2
            note.numberOfLines = type.noteLines
            note.lineBreakMode = .byTruncatingTail
            stack.addArrangedSubview(TravelCardType.pinned(note, p.note))
        }
        if !f.relaxedFilters.isEmpty {
            let banner = UIView()
            banner.backgroundColor = ChatPalette.fill4
            banner.layer.cornerRadius = dp(10)
            banner.layer.cornerCurve = .continuous
            let lbl = UILabel()
            lbl.translatesAutoresizingMaskIntoConstraints = false
            lbl.text = FlightsCardLayout.relaxedWords(f)
            lbl.font = type.smallStrong
            lbl.textColor = ChatPalette.label2
            lbl.numberOfLines = type.noteLines
            lbl.accessibilityIdentifier = "travel.flights.relaxed"
            banner.addSubview(lbl)
            NSLayoutConstraint.activate([
                lbl.leadingAnchor.constraint(equalTo: banner.leadingAnchor, constant: dp(10)),
                lbl.trailingAnchor.constraint(equalTo: banner.trailingAnchor, constant: -dp(10)),
                lbl.centerYAnchor.constraint(equalTo: banner.centerYAnchor),
            ])
            stack.addArrangedSubview(TravelCardType.pinned(banner, p.relaxed))
        }

        for idx in 0..<p.rows {
            let control = makeFlightRow(f.flights[idx], index: idx, card: card, type: type)
            flightControls.append(control)
            stack.addArrangedSubview(TravelCardType.pinned(control, p.row))
        }

        if f.flights.count > FlightsCardLayout.shown {
            let more = UIButton(type: .system).hqPad()
            let hidden = f.flights.count - FlightsCardLayout.shown
            var cfg = UIButton.Configuration.plain()
            cfg.title = card.expanded ? "Show Less" : "\(hidden) more ›"
            cfg.baseForegroundColor = ChatPalette.tintText
            let font = type.bodyStrong
            cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { a in
                var out = a; out.font = font; return out
            }
            more.configuration = cfg
            more.contentHorizontalAlignment = .leading
            more.accessibilityIdentifier = "travel.flights.toggle"
            more.addAction(UIAction { [weak self] _ in
                Haptics.play(.selection)
                self?.onToggle?()
            }, for: .primaryActionTriggered)
            #if targetEnvironment(macCatalyst)
            PointerEffects.button(more)
            #endif
            stack.addArrangedSubview(TravelCardType.pinned(more, p.more))
        }

        if p.chips > 0 {
            let chips = TravelCardType.chips(f.followUps, width: g.width, type: type) { [weak self] text in self?.onFollowUp?(text) }
            stack.addArrangedSubview(TravelCardType.pinned(chips, p.chips))
        }
    }

    private func makeFlightRow(_ flight: TravelCards.Flight, index: Int, card: FlightsCardRow, type: TravelCardType) -> TravelCardControl {
        let control = TravelCardControl()
        control.applyCardChrome(traits: traitCollection)
        control.isAccessibilityElement = true
        control.accessibilityTraits = .button
        let times = TravelCards.timeRange(flight.departTime, flight.arriveTime)
        let fare = ShoppingCards.price(flight.price, currency: flight.currency, display: true)
        // [rich-cards] What tells two rows apart is spoken too (duration, fare tier, old price, badge), in words: "SFO to
        // JFK", "8:05 AM to 4:40 PM", never the arrow.
        let was: String = flight.was.map { "was " + ShoppingCards.price($0, currency: flight.currency, display: true) } ?? ""
        let state: String = card.asks(flight).contains(.book) ? "Booking requested" : (card.asks(flight).contains(.watchPrice) ? "Watching fare" : "")
        let spokenParts: [String] = [
            flight.airline, "\(flight.origin) to \(flight.destination)",
            [flight.departTime, flight.arriveTime].filter { !$0.isEmpty }.joined(separator: " to "),
            flight.duration, flight.stopsLabel, flight.fareTier.isEmpty ? flight.cabin : flight.fareTier, fare, was, flight.badge, state,
        ].filter { !$0.isEmpty }
        control.accessibilityLabel = spokenParts.joined(separator: ", ")
        control.accessibilityIdentifier = "travel.flight.\(index)"
        control.addAction(UIAction { [weak self] _ in
            Haptics.play(.selection)
            self?.onOpenFlight?(index)
        }, for: .touchUpInside)
        #if targetEnvironment(macCatalyst)
        PointerEffects.surface(control)
        #endif
        control.linkMenu.url = flight.url

        func label(_ text: String, _ font: UIFont, _ color: UIColor, lines: Int = 1) -> UILabel {
            let l = UILabel()
            l.text = text
            l.font = font
            l.textColor = color
            l.numberOfLines = lines
            l.lineBreakMode = .byTruncatingTail
            // The words give way, never the price beside them.
            l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            l.setContentHuggingPriority(.defaultLow, for: .horizontal)
            return l
        }
        let details = [flight.airline, flight.duration, flight.stopsLabel, flight.fareTier.isEmpty ? flight.cabin : flight.fareTier]
            .filter { !$0.isEmpty }.joined(separator: " · ")

        let priceLabel = UILabel()
        priceLabel.text = fare
        priceLabel.font = type.price
        priceLabel.textColor = ChatPalette.label

        let wasLabel: UILabel? = flight.was.map { old in
            let l = UILabel()
            l.font = type.small
            l.attributedText = NSAttributedString(string: ShoppingCards.price(old, currency: flight.currency, display: true), attributes: [
                .font: type.small,
                .foregroundColor: ChatPalette.label2,
                .strikethroughStyle: NSUnderlineStyle.single.rawValue,
            ])
            l.lineBreakMode = .byTruncatingTail
            l.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            l.setContentHuggingPriority(.required, for: .horizontal)
            return l
        }

        let statusLabel = UILabel()
        statusLabel.font = type.badge
        if card.asks(flight).contains(.book) {
            statusLabel.text = "Requested"
            statusLabel.textColor = ChatPalette.label2
        } else if card.asks(flight).contains(.watchPrice) {
            statusLabel.text = "Watching"
            statusLabel.textColor = ChatPalette.label2
        } else if !flight.badge.isEmpty {
            statusLabel.text = flight.badge
            statusLabel.textColor = ChatPalette.tintText
        } else {
            statusLabel.text = "Details ›"
            statusLabel.textColor = ChatPalette.tintText
        }
        statusLabel.lineBreakMode = .byTruncatingTail
        priceLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        priceLabel.setContentHuggingPriority(.required, for: .horizontal)

        let rowStack: UIStackView
        if type.big {
            // Accessibility sizes: every fact on a line of its own, the price last.
            var priceItems: [UIView] = [priceLabel]
            if let wasLabel { priceItems.append(wasLabel) }
            priceItems.append(statusLabel)
            let priceLine = UIStackView(arrangedSubviews: priceItems)
            priceLine.axis = .horizontal
            priceLine.alignment = .firstBaseline
            priceLine.spacing = dp(8)
            statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let headline = times.isEmpty ? flight.airline : times
            rowStack = UIStackView(arrangedSubviews: [
                label(headline, type.title, ChatPalette.label), label(flight.routeLabel, type.title, ChatPalette.label),
                label(details, type.body, ChatPalette.label2, lines: 2), priceLine,
            ])
            rowStack.axis = .vertical
            rowStack.alignment = .leading
            rowStack.spacing = dp(4)
        } else {
            let bagSummary = [flight.carryOn, flight.refundRule].filter { !$0.isEmpty }.joined(separator: " · ")
            // [rich-cards] With the route in the card's header, the top line is the times alone: the arrival and its
            // "+1" aren't cut on a phone.
            let topLine = times.isEmpty ? flight.routeLabel
                : (TravelCards.headerShowsRoute(card.flights) ? times : "\(times)  ·  \(flight.routeLabel)")
            let leftStack = UIStackView(arrangedSubviews: [
                label(topLine, type.title, ChatPalette.label),
                label(details, type.body, ChatPalette.label2),
                label(bagSummary.isEmpty ? "\(DeviceWord.Tap) for bags, changes & refund rules" : bagSummary, type.small, ChatPalette.label2),
            ])
            leftStack.axis = .vertical
            leftStack.spacing = dp(2)
            leftStack.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            priceLabel.textAlignment = .right
            statusLabel.textAlignment = .right
            statusLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            statusLabel.widthAnchor.constraint(lessThanOrEqualToConstant: dp(112)).isActive = true
            let topRight: UIView
            if let wasLabel {
                let priceRow = UIStackView(arrangedSubviews: [wasLabel, priceLabel])
                priceRow.axis = .horizontal
                priceRow.alignment = .firstBaseline
                priceRow.spacing = dp(6)
                topRight = priceRow
            } else {
                topRight = priceLabel
            }
            let rightStack = UIStackView(arrangedSubviews: [topRight, statusLabel])
            rightStack.axis = .vertical
            rightStack.spacing = dp(4)
            rightStack.alignment = .trailing
            rightStack.setContentCompressionResistancePriority(.required, for: .horizontal)
            rightStack.setContentHuggingPriority(.required, for: .horizontal)
            rowStack = UIStackView(arrangedSubviews: [leftStack, rightStack])
            rowStack.axis = .horizontal
            rowStack.alignment = .center
            rowStack.spacing = dp(10)
        }
        rowStack.translatesAutoresizingMaskIntoConstraints = false
        rowStack.isUserInteractionEnabled = false
        control.addSubview(rowStack)
        NSLayoutConstraint.activate([
            rowStack.leadingAnchor.constraint(equalTo: control.leadingAnchor, constant: dp(12)),
            rowStack.trailingAnchor.constraint(equalTo: control.trailingAnchor, constant: -dp(12)),
            rowStack.centerYAnchor.constraint(equalTo: control.centerYAnchor),
        ])
        return control
    }
}

// MARK: - Hotels Card Layout & View

nonisolated struct HotelsCardGeometry: @unchecked Sendable {
    var width: CGFloat
    var rowWidth: CGFloat
    var height: CGFloat
    var gapAbove: CGFloat
    var category: UIContentSizeCategory
}

nonisolated enum HotelsCardLayout {
    static let side: CGFloat = MacIdiom.pt(16)
    static let photoHeight: CGFloat = MacIdiom.pt(118)
    static let tileSpacing: CGFloat = MacIdiom.pt(10)

    /// The height of each piece of the card, top to bottom (0: not there). The view pins each piece to the same number.
    /// [rich-cards] No `step`, as a flight card's.
    struct Pieces {
        var meta: CGFloat = 0, note: CGFloat = 0, carousel: CGFloat = 0, chips: CGFloat = 0
        var nameLines: Int = 1
        var hasSubtitle: Bool = false
        var height: CGFloat {
            let all = [meta, note, carousel, chips].filter { $0 > 0 }
            return all.reduce(0, +) + CGFloat(max(0, all.count - 1)) * dp(8)
        }
    }

    /// "Manhattan, NY · Dec 12 – Dec 15 · 2 guests".
    static func metaWords(_ model: TravelCards.Hotels) -> String {
        [model.location, [model.checkIn, model.checkOut].filter { !$0.isEmpty }.joined(separator: " – "), model.guests]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Lines the metadata header above the cards may take.
    static func metaLines(_ type: TravelCardType) -> Int { type.big ? 4 : 3 }

    /// Lines a hotel's name may take on its tile.
    static func nameLines(_ type: TravelCardType) -> Int { type.big ? 3 : 2 }

    /// Secondary line on a hotel tile: rating + neighborhood, else address, distance, star class, cancellation, or breakfast.
    /// [rich-cards] The guest rating reads "4.3/5" (★ is the sheet's hotel class), and a free cancellation is said at
    /// the end, so tiles can be compared on it without opening each.
    static func subtitle(_ hotel: TravelCards.Hotel) -> String {
        let primary = [
            hotel.rating.map(TravelCards.ratingWords),
            hotel.neighborhood.isEmpty ? nil : hotel.neighborhood,
        ].compactMap { $0 }.joined(separator: " · ")
        let base: String
        if !primary.isEmpty { base = primary }
        else if !hotel.address.isEmpty { base = hotel.address }
        else if !hotel.distance.isEmpty { base = hotel.distance }
        else if let stars = hotel.stars { base = "\(stars)-star" }
        else if !hotel.cancellation.isEmpty { return hotel.cancellation }
        else { return hotel.breakfast }
        return TravelCards.freeCancellation(hotel) ? base + " · Free cancellation" : base
    }

    /// Actual lines needed for hotel names in this strip (1 when all names fit on 1 line, up to `nameLines(type)`).
    static func measuredNameLines(_ hotels: [TravelCards.Hotel], itemWidth: CGFloat, type: TravelCardType) -> Int {
        let limit = nameLines(type)
        let textW = max(40, itemWidth - dp(20))
        return hotels.map { TravelCardType.lineCount($0.name, type.title, width: textW, maxLines: limit) }.max() ?? 1
    }

    /// A tile: the photo, then the name, optional subtitle, and the price.
    static func tileHeight(_ type: TravelCardType, nameLines: Int? = nil, hasSubtitle: Bool = true) -> CGFloat {
        let line = TravelCardType.line
        let lines = nameLines ?? Self.nameLines(type)
        let subH = hasSubtitle ? line(type.small) + dp(3) : 0
        return photoHeight + dp(8) + line(type.title) * CGFloat(lines) + subH + line(type.bodyStrong) + dp(3) + dp(10)
    }

    static func tileWidth(count: Int, width: CGFloat, type: TravelCardType) -> CGFloat {
        count == 1 ? width : min(type.big ? 300 : 224, max(180, width * (type.big ? 0.8 : 0.68)))
    }

    /// Carousel viewport & whole-tile sizing: bleeds edge-to-edge on narrow phones; fits exact whole tiles on Mac wide panes.
    static func carouselMetrics(count: Int, rowWidth: CGFloat, cardWidth: CGFloat, type: TravelCardType,
                                wholeTiles: Bool = DeviceWord.isMac) -> ChatCarouselMetrics {
        let phoneTile = min(type.big ? 300 : 224, max(180, cardWidth * (type.big ? 0.8 : 0.68)))
        return ChatCarouselMetrics.compute(
            count: count,
            rowWidth: rowWidth,
            cardWidth: cardWidth,
            side: side,
            spacing: tileSpacing,
            phoneTileWidth: phoneTile,
            minWideTile: type.big ? 280 : 200,
            maxWideTile: type.big ? 340 : 260,
            singleWideCap: type.big ? 420 : 360,
            wholeTiles: wholeTiles
        )
    }

    /// True on phone/narrow columns where the card spans the full row width so the carousel can bleed edge-to-edge.
    static func bleedsCarousel(rowWidth: CGFloat, cardWidth: CGFloat) -> Bool {
        ChatCarouselMetrics.bleeds(rowWidth: rowWidth, cardWidth: cardWidth, side: side)
    }

    static func pieces(_ card: HotelsCardRow, width: CGFloat, rowWidth: CGFloat? = nil, category: UIContentSizeCategory,
                       wholeTiles: Bool = DeviceWord.isMac) -> Pieces {
        let type = TravelCardType(category: category)
        let model = card.hotels
        var p = Pieces()
        let meta = metaWords(model)
        if !meta.isEmpty { p.meta = TravelCardType.height(meta, type.smallStrong, width: width, maxLines: metaLines(type)) }
        if !model.note.isEmpty { p.note = TravelCardType.height(model.note, type.body, width: width, maxLines: type.noteLines) }
        let metrics = carouselMetrics(count: model.hotels.count, rowWidth: rowWidth ?? (width + 2 * side), cardWidth: width, type: type, wholeTiles: wholeTiles)
        let itemW = metrics.tileWidth > 0 ? metrics.tileWidth : tileWidth(count: model.hotels.count, width: width, type: type)
        p.nameLines = measuredNameLines(model.hotels, itemWidth: itemW, type: type)
        p.hasSubtitle = model.hotels.contains { !subtitle($0).isEmpty }
        p.carousel = tileHeight(type, nameLines: p.nameLines, hasSubtitle: p.hasSubtitle)
        if !model.followUps.isEmpty, !card.followUpsDone { p.chips = TravelCardType.chipLayout(model.followUps, width: width, type: type).height }
        return p
    }

    static func make(_ card: HotelsCardRow, gap: CGFloat, width: CGFloat, category: UIContentSizeCategory) -> RowLayout {
        let cardW = PromptLayout.cardWidth(for: width)
        let hModel = card.hotels
        let inner = ceil(pieces(card, width: cardW, rowWidth: width, category: category).height)
        let geo = HotelsCardGeometry(width: cardW, rowWidth: width, height: inner, gapAbove: gap + dp(6), category: category)
        let layout = PromptRowLayout(
            cardFrame: nil,
            texts: [],
            approval: nil,
            travel: .hotels(geo),
            accessibility: "\(hModel.hotels.count) hotels"
        )
        return RowLayout(height: ceil(gap + dp(6) + inner + dp(8)), content: .prompt(layout))
    }
}

/// Reusable hotel tile so cell rebuilds keep loaded `ShoppingPhotoView` images without flashing or refetching.
private final class HotelTileView: TravelCardControl {
    var onTap: (() -> Void)?

    private let photo = ShoppingPhotoView()
    private let badgePill = UIView()
    private let badgeLabel = UILabel()
    private let nameLabel = UILabel()
    private let subLabel = UILabel()
    private let priceLabel = UILabel()
    private let infoStack = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        isAccessibilityElement = true
        accessibilityTraits = .button
        addAction(UIAction { [weak self] _ in
            Haptics.play(.selection)
            self?.onTap?()
        }, for: .touchUpInside)

        photo.translatesAutoresizingMaskIntoConstraints = false
        photo.isUserInteractionEnabled = false
        addSubview(photo)
        #if targetEnvironment(macCatalyst)
        PointerEffects.surface(self, above: photo)
        #endif

        badgePill.translatesAutoresizingMaskIntoConstraints = false
        badgePill.isUserInteractionEnabled = false
        badgePill.clipsToBounds = true
        badgePill.layer.cornerCurve = .continuous
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeLabel.lineBreakMode = .byTruncatingTail
        badgeLabel.numberOfLines = 1
        badgePill.addSubview(badgeLabel)
        addSubview(badgePill)

        nameLabel.lineBreakMode = .byTruncatingTail
        subLabel.lineBreakMode = .byTruncatingTail
        subLabel.numberOfLines = 1
        priceLabel.lineBreakMode = .byTruncatingTail
        priceLabel.numberOfLines = 1

        infoStack.axis = .vertical
        infoStack.spacing = dp(4)
        infoStack.translatesAutoresizingMaskIntoConstraints = false
        infoStack.isUserInteractionEnabled = false
        infoStack.addArrangedSubview(nameLabel)
        infoStack.addArrangedSubview(subLabel)
        infoStack.addArrangedSubview(priceLabel)
        addSubview(infoStack)

        NSLayoutConstraint.activate([
            photo.topAnchor.constraint(equalTo: topAnchor),
            photo.leadingAnchor.constraint(equalTo: leadingAnchor),
            photo.trailingAnchor.constraint(equalTo: trailingAnchor),
            photo.heightAnchor.constraint(equalToConstant: HotelsCardLayout.photoHeight),

            badgePill.topAnchor.constraint(equalTo: photo.topAnchor, constant: dp(6)),
            badgePill.leadingAnchor.constraint(equalTo: photo.leadingAnchor, constant: dp(6)),
            badgePill.trailingAnchor.constraint(lessThanOrEqualTo: photo.trailingAnchor, constant: -dp(6)),
            badgeLabel.topAnchor.constraint(equalTo: badgePill.topAnchor, constant: dp(4)),
            badgeLabel.bottomAnchor.constraint(equalTo: badgePill.bottomAnchor, constant: -dp(4)),
            badgeLabel.leadingAnchor.constraint(equalTo: badgePill.leadingAnchor, constant: dp(8)),
            badgeLabel.trailingAnchor.constraint(equalTo: badgePill.trailingAnchor, constant: -dp(8)),

            infoStack.topAnchor.constraint(equalTo: photo.bottomAnchor, constant: dp(8)),
            infoStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: dp(10)),
            infoStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -dp(10)),
            infoStack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -dp(8)),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func reset() {
        photo.reset()
    }

    func configure(_ hotel: TravelCards.Hotel, index: Int, width: CGFloat, nameLines: Int,
                   asked: Set<TravelCards.Ask>, type: TravelCardType, traits: UITraitCollection) {
        applyCardChrome(traits: traits)
        let priceWords: String
        if let nightly = hotel.pricePerNight {
            priceWords = ShoppingCards.price(nightly, currency: hotel.currency, display: true) + " per night"
        } else if let total = hotel.totalPrice {
            priceWords = ShoppingCards.price(total, currency: hotel.currency, display: true) + " total"
        } else {
            priceWords = ""
        }
        let stateWords = asked.contains(.book) ? "Booking requested" : (asked.contains(.watchPrice) ? "Watching rate" : "")
        // [rich-cards] The rating and the cancellation are spoken too: a VoiceOver user compares tiles on them as well.
        let ratingWords = hotel.rating.map { String(format: "rated %.1f of 5", $0) } ?? ""
        accessibilityLabel = [hotel.name, hotel.badge, ratingWords, hotel.neighborhood, priceWords, hotel.cancellation, stateWords]
            .filter { !$0.isEmpty }.joined(separator: ", ")
        accessibilityIdentifier = "travel.hotel.\(index)"
        linkMenu.url = hotel.url

        photo.set(images: hotel.images, fallbackPages: [hotel.url], maxPoints: max(width, 220))

        badgePill.isHidden = hotel.badge.isEmpty
        if !hotel.badge.isEmpty {
            badgeLabel.font = type.badge
            badgeLabel.text = hotel.badge
            badgeLabel.textColor = ChatPalette.onTintFill
            badgePill.backgroundColor = ChatPalette.tintFill
            badgePill.layer.cornerRadius = (ceil(type.badge.lineHeight) + dp(6)) / 2
        } else {
            badgeLabel.text = nil
        }

        nameLabel.text = hotel.name
        nameLabel.font = type.title
        nameLabel.textColor = ChatPalette.label
        nameLabel.numberOfLines = nameLines

        let subText = HotelsCardLayout.subtitle(hotel)
        subLabel.text = subText
        subLabel.font = type.small
        subLabel.textColor = ChatPalette.label2
        subLabel.isHidden = subText.isEmpty

        priceLabel.font = type.bodyStrong
        let line = NSMutableAttributedString()
        let tintAttrs: [NSAttributedString.Key: Any] = [.font: type.bodyStrong, .foregroundColor: ChatPalette.tintText]
        let mutedAttrs: [NSAttributedString.Key: Any] = [.font: type.small, .foregroundColor: ChatPalette.label2]
        if let nightly = hotel.pricePerNight {
            line.append(NSAttributedString(string: "\(ShoppingCards.price(nightly, currency: hotel.currency, display: true))/nt", attributes: tintAttrs))
            if let was = hotel.was {
                line.append(NSAttributedString(string: " ", attributes: mutedAttrs))
                line.append(NSAttributedString(string: ShoppingCards.price(was, currency: hotel.currency, display: true), attributes: [
                    .font: type.small,
                    .foregroundColor: ChatPalette.label2,
                    .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                ]))
            }
        } else if let total = hotel.totalPrice {
            line.append(NSAttributedString(string: "\(ShoppingCards.price(total, currency: hotel.currency, display: true)) total", attributes: tintAttrs))
        } else {
            line.append(NSAttributedString(string: hotel.hasCoordinates ? "View map & details" : "View details", attributes: tintAttrs))
        }
        if asked.contains(.book) {
            line.append(NSAttributedString(string: " · Requested", attributes: mutedAttrs))
        } else if asked.contains(.watchPrice) {
            line.append(NSAttributedString(string: " · Watching", attributes: mutedAttrs))
        } else if (hotel.pricePerNight != nil || hotel.totalPrice != nil) && hotel.hasCoordinates {
            line.append(NSAttributedString(string: " · Map", attributes: tintAttrs))
        }
        priceLabel.attributedText = line
    }
}

final class HotelsCardView: UIView, UIScrollViewDelegate {
    var onOpenHotel: ((Int) -> Void)?
    var onFollowUp: ((String) -> Void)?

    private var managedSubviews: [UIView] = []
    private var tileControls: [HotelTileView] = []
    private let carousel = UIScrollView()
    private var arrows: ChatCarouselArrows?
    private var carouselMetrics: ChatCarouselMetrics?
    private var rowId = ""
    private var isConfiguring = false
    /// Where each hotel strip was scrolled to, by row: cell reuse keeps its place.
    private static var offsets: [String: CGFloat] = [:]

    override init(frame: CGRect) {
        super.init(frame: frame)
        carousel.showsHorizontalScrollIndicator = false
        carousel.clipsToBounds = true
        carousel.delegate = self
        #if targetEnvironment(macCatalyst)
        carousel.delaysContentTouches = false
        #endif
        addSubview(carousel)
        arrows = ChatCarouselArrows(in: self, identifier: "travel.hotels", itemNoun: "hotels") { [weak self] forward in
            self?.stepCarousel(forward: forward)
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (view: HotelsCardView, _) in
            view.restyleTiles()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func reset() {
        for view in managedSubviews { view.removeFromSuperview() }
        managedSubviews.removeAll()
        for tile in tileControls { tile.reset(); tile.removeFromSuperview() }
        tileControls.removeAll()
        carouselMetrics = nil
        arrows?.hide()
    }

    private func restyleTiles() {
        for tile in tileControls { tile.applyCardChrome(traits: traitCollection) }
        arrows?.restyle()
    }

    private func stepCarousel(forward: Bool) {
        guard let metrics = carouselMetrics else { return }
        let targetX = metrics.steppedOffset(from: carousel.contentOffset.x, forward: forward)
        carousel.setContentOffset(CGPoint(x: targetX, y: 0), animated: !HQMotion.reduced)
        if HQMotion.reduced { arrows?.update() }
    }

    func configure(_ card: HotelsCardRow, _ g: HotelsCardGeometry) {
        isConfiguring = true
        defer { isConfiguring = false }
        let sameRow = rowId == card.rowId
        rowId = card.rowId

        for view in managedSubviews { view.removeFromSuperview() }
        managedSubviews.removeAll()

        let model = card.hotels
        let type = TravelCardType(category: g.category)
        let p = HotelsCardLayout.pieces(card, width: g.width, rowWidth: g.rowWidth, category: g.category)
        let metrics = HotelsCardLayout.carouselMetrics(count: model.hotels.count, rowWidth: g.rowWidth, cardWidth: g.width, type: type)
        carouselMetrics = metrics
        let side = HotelsCardLayout.side
        var y = g.gapAbove

        func place(_ view: UIView, x: CGFloat, width: CGFloat, height: CGFloat) {
            view.frame = CGRect(x: x, y: y, width: width, height: height)
            addSubview(view)
            managedSubviews.append(view)
            y += height + dp(8)
        }

        let meta = HotelsCardLayout.metaWords(model)
        if p.meta > 0 {
            let lbl = UILabel()
            lbl.text = meta
            lbl.font = type.smallStrong
            lbl.textColor = ChatPalette.label2
            lbl.numberOfLines = HotelsCardLayout.metaLines(type)
            lbl.lineBreakMode = .byTruncatingTail
            place(lbl, x: side, width: g.width, height: p.meta)
        }
        if p.note > 0 {
            let lbl = UILabel()
            lbl.text = model.note
            lbl.font = type.body
            lbl.textColor = ChatPalette.label2
            lbl.numberOfLines = type.noteLines
            lbl.lineBreakMode = .byTruncatingTail
            place(lbl, x: side, width: g.width, height: p.note)
        }

        let stripFrame = CGRect(x: metrics.stripX, y: y, width: metrics.stripWidth, height: p.carousel)
        carousel.frame = stripFrame
        carousel.alwaysBounceHorizontal = metrics.isScrollable

        while tileControls.count < model.hotels.count {
            let tile = HotelTileView()
            carousel.addSubview(tile)
            tileControls.append(tile)
        }
        while tileControls.count > model.hotels.count {
            let extra = tileControls.removeLast()
            extra.reset()
            extra.removeFromSuperview()
        }
        for (idx, hotel) in model.hotels.enumerated() {
            let tile = tileControls[idx]
            tile.onTap = { [weak self] in self?.onOpenHotel?(idx) }
            tile.frame = CGRect(
                x: metrics.contentInset + CGFloat(idx) * metrics.stride,
                y: 0,
                width: metrics.tileWidth,
                height: p.carousel
            )
            tile.configure(hotel, index: idx, width: metrics.tileWidth, nameLines: p.nameLines,
                           asked: card.asks(hotel), type: type, traits: traitCollection)
        }
        carousel.contentSize = CGSize(width: metrics.contentWidth, height: p.carousel)
        let savedX = Self.offsets[card.rowId] ?? (sameRow ? carousel.contentOffset.x : 0)
        carousel.contentOffset = CGPoint(x: metrics.snappedOffset(for: savedX), y: 0)
        arrows?.configure(scrollView: carousel, stripFrame: stripFrame, yCenter: HotelsCardLayout.photoHeight / 2, metrics: metrics)
        y += p.carousel + dp(8)

        if p.chips > 0 {
            let chips = TravelCardType.chips(model.followUps, width: g.width, type: type) { [weak self] text in self?.onFollowUp?(text) }
            place(chips, x: side, width: g.width, height: p.chips)
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === carousel, !isConfiguring, !rowId.isEmpty else { return }
        Self.offsets[rowId] = scrollView.contentOffset.x
        if Self.offsets.count > 200 { Self.offsets = [rowId: scrollView.contentOffset.x] }
        arrows?.update()
    }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        guard scrollView === carousel, let metrics = carouselMetrics, metrics.wholeTiles, metrics.isScrollable else { return }
        targetContentOffset.pointee.x = metrics.snappedOffset(for: targetContentOffset.pointee.x)
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard scrollView === carousel, let metrics = carouselMetrics, metrics.wholeTiles, metrics.isScrollable else { return }
        let snapped = metrics.snappedOffset(for: scrollView.contentOffset.x)
        if abs(snapped - scrollView.contentOffset.x) > 0.5 {
            scrollView.setContentOffset(CGPoint(x: snapped, y: 0), animated: !HQMotion.reduced)
        }
    }
}
