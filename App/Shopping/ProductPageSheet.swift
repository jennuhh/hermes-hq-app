import UIKit

// [shopping] A product's page (docs/spec/3x-shopping.md §1.2): a glass sheet sized to its content up to large (on the
// Mac and iPad a form sheet, ChatSheet.wrap): the photos, the name, the price, the rating, the options the bot chose,
// one main button (Buy, or Notify Me when out of stock) with a quieter Notify Me of a Price Drop under Buy, Why It
// Fits, Where to Buy and the details. Once you asked, a quiet "Asked to buy" / "Watching" line stands in its place.
// The buttons hand the ask back to the chat (ChatViewController+Shopping.swift), which sends it as your message.

final class ProductPageSheet: UIViewController, UIScrollViewDelegate {
    private let product: ShoppingCards.Product
    private let asks: Set<ShoppingCards.Ask>
    /// [rich-cards] A line of an order card: the page shows the product, with no Buy or Notify Me of its own.
    private let inOrder: Bool
    /// When the card was shown: a price from more than a day ago says how old it is.
    private let shownAt: Date?
    private let onAsk: (ShoppingCards.Ask) -> Void
    private let scroll = UIScrollView()
    private let stack = UIStackView()
    private let pager = UIScrollView()
    private let dots = UIPageControl()
    private var photos: [ShoppingPhotoView] = []
    private var resolvedImages: [URL] = []
    private var photoTask: Task<Void, Never>?
    private var lastPagerWidth: CGFloat = 0
    private var isLayingOutPager = false
    private var submitted = false
    /// The Where to Buy rows' menus (an interaction holds its delegate weakly).
    private var linkMenus: [CardLinkMenu] = []
    private static let photoHeight: CGFloat = MacIdiom.pt(260)

    init(product: ShoppingCards.Product, asks: Set<ShoppingCards.Ask>, inOrder: Bool = false, shownAt: Date? = nil,
         onAsk: @escaping (ShoppingCards.Ask) -> Void) {
        self.product = product
        self.asks = asks
        self.inOrder = inOrder
        self.shownAt = shownAt
        self.onAsk = onAsk
        super.init(nibName: nil, bundle: nil)
    }

    deinit { photoTask?.cancel() }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The page in its sheet, from `host` (the chat).
    static func present(_ product: ShoppingCards.Product, asks: Set<ShoppingCards.Ask>, inOrder: Bool = false, shownAt: Date? = nil,
                        from host: UIViewController, onAsk: @escaping (ShoppingCards.Ask) -> Void) {
        let page = ProductPageSheet(product: product, asks: asks, inOrder: inOrder, shownAt: shownAt, onAsk: onAsk)
        page.view.accessibilityIdentifier = "shopping.page"
        // Sized to what it holds (a short page stays short), up to large.
        let fit = UISheetPresentationController.Detent.custom(identifier: .init("shopping.page.fit")) { [weak page] context in
            guard let page else { return nil }
            // The bar above the content, and the room under it for the home indicator (as Error Details).
            let wanted = page.fittedHeight(width: page.view.bounds.width > 0 ? page.view.bounds.width : 390) + 64
            return min(context.maximumDetentValue, max(220, wanted))
        }
        let sheet = ChatSheet.wrap(page, title: product.store, detents: [fit, .large()])
        ChatSheet.wrapTitle(page)
        host.present(sheet, animated: true)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = HQPalette.sheetPage
        scroll.alwaysBounceVertical = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        stack.axis = .vertical
        stack.spacing = dp(6)
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: dp(8)),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -dp(16)),
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: dp(16)),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -dp(16)),
        ])
        build()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // [mac] Claim first responder so ← and → keyboard photo paging works when multiple photos exist.
        if photos.count > 1 { becomeFirstResponder() }
        #if DEBUG
        // Screenshots: `-HQDemoShoppingPageScroll <points>` opens the sheet at large and scrolls the page that far.
        guard let y = ChatDemo.argument("-HQDemoShoppingPageScroll").flatMap(Double.init) else { return }
        if let sheet = (navigationController ?? self).sheetPresentationController {
            sheet.animateChanges { sheet.selectedDetentIdentifier = .large }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self else { return }
            self.view.layoutIfNeeded()
            let most = max(0, self.scroll.contentSize.height + self.scroll.adjustedContentInset.bottom - self.scroll.bounds.height)
            self.scroll.contentOffset.y = min(CGFloat(y) - self.scroll.adjustedContentInset.top, most)
        }
        #endif
    }

    /// The height the page needs at `width` (its own detent reads it).
    func fittedHeight(width: CGFloat) -> CGFloat {
        loadViewIfNeeded()
        let size = stack.systemLayoutSizeFitting(CGSize(width: max(120, width - dp(32)), height: UIView.layoutFittingCompressedSize.height),
                                                 withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        return ceil(size.height) + dp(8) + dp(16)
    }

    // MARK: Content

    private func build() {
        let p = product
        addPhotos()
        if !p.brand.isEmpty { add(label(p.brand, HQFont.style(.footnote), ChatPalette.label2), after: 2) }
        let title = label(p.title, HQFont.style(.title3, weight: .semibold), ChatPalette.label, lines: 0)
        title.accessibilityTraits = .header
        add(title, after: 4)
        // The price line: the price, the struck list price, the badge.
        let price = UILabel()
        let words = NSMutableAttributedString()
        if let shown = ShoppingCards.priceText(p, display: true) {
            words.append(NSAttributedString(string: shown, attributes: [.font: HQFont.style(.title2, weight: .bold), .foregroundColor: ChatPalette.label]))
        }
        if let was = ShoppingCards.wasText(p, display: true) {
            if words.length > 0 { words.append(NSAttributedString(string: "  ", attributes: [.font: HQFont.style(.body)])) }
            words.append(NSAttributedString(string: was, attributes: [
                .font: HQFont.style(.body), .foregroundColor: ChatPalette.label3, .strikethroughStyle: NSUnderlineStyle.single.rawValue]))
        }
        if !p.badge.isEmpty {
            words.append(NSAttributedString(string: (words.length > 0 ? "   " : "") + p.badge,
                                            attributes: [.font: HQFont.style(.footnote, weight: .semibold), .foregroundColor: ChatPalette.tintText]))
        }
        if words.length > 0 {
            price.attributedText = words
            price.numberOfLines = 0
            add(price, after: 2)
        }
        // [rich-cards] A price from more than a day ago says so, once, under itself (the cards stay as they are).
        if p.price != nil, let shownAt, Date().timeIntervalSince(shownAt) > 24 * 60 * 60 {
            let day = DateFormatter.localizedString(from: shownAt, dateStyle: .medium, timeStyle: .none)
            add(label("Price as of \(day)", HQFont.style(.footnote), ChatPalette.label2), after: 4)
        }
        // Rating, stock and delivery on one quiet line.
        var facts: [String] = []
        if let rating = ShoppingCards.ratingText(p.rating, reviews: p.reviews) { facts.append("★ " + rating) }
        if let stock = ShoppingCards.stockText(p.stock) { facts.append(stock) }
        if !p.delivery.isEmpty { facts.append(p.delivery) }
        if !facts.isEmpty { add(label(facts.joined(separator: " · "), HQFont.style(.subheadline), ChatPalette.label2, lines: 0), after: 10) }
        if !p.options.isEmpty {
            add(card(p.options.map { row($0.name, $0.value) }), after: 12)
        }
        if !inOrder { addActions() } else if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(dp(20), after: last) }
        if !p.why.isEmpty || !p.caution.isEmpty {
            add(sectionLabel("Why It Fits"), after: 6)
            let lines = p.why.map { bullet($0, symbol: "checkmark.circle.fill", tint: ChatPalette.green) }
                + p.caution.map { bullet($0, symbol: "exclamationmark.triangle.fill", tint: ChatPalette.orange) }
            add(card(lines), after: 14)
        }
        add(sectionLabel("Where to Buy"), after: 6)
        let here = ShoppingCards.Offer(store: p.store, url: p.url, price: p.price, was: p.was, stock: p.stock, delivery: p.delivery)
        // This store's own row is its link: its stock and delivery are on the line under the price already.
        add(card(([here] + p.offers).enumerated().map { offerRow($1, currency: p.currency, quiet: $0 == 0) }), after: 14)
        if !p.specs.isEmpty {
            add(sectionLabel("Details"), after: 6)
            add(card(p.specs.map { row($0.label, $0.value) }), after: 14)
        }
    }

    private func add(_ view: UIView, after spacing: CGFloat) {
        stack.addArrangedSubview(view)
        stack.setCustomSpacing(spacing, after: view)
    }

    private func label(_ text: String, _ font: UIFont, _ color: UIColor, lines: Int = 1) -> UILabel {
        let l = UILabel()
        l.text = text
        l.font = font
        l.textColor = color
        l.numberOfLines = lines
        return l
    }

    /// A section's name over its card, as the step sheet and Error Details have theirs.
    private func sectionLabel(_ text: String) -> UILabel {
        let l = label(text, HQFont.preferred(.footnote), ChatPalette.label2)
        l.accessibilityTraits = .header
        return l
    }

    private var fallbackPages: [URL] { [product.url] + product.offers.map(\.url) }

    private var shownImages: [URL] {
        if !product.images.isEmpty { return product.images }
        if !resolvedImages.isEmpty { return resolvedImages }
        if let resolved = ProductPhotoResolver.cachedResolved(for: fallbackPages) { return [resolved] }
        return []
    }

    private func addPhotos(at index: Int? = nil) {
        let urls = shownImages
        if urls.isEmpty {
            // Kick off fallback page resolution if not yet cached, then insert the gallery once discovered.
            guard photoTask == nil, !fallbackPages.isEmpty else { return }
            let pages = fallbackPages
            photoTask = Task { [weak self] in
                let found = await ProductPhotoResolver.shared.candidates(for: pages)
                guard let self, !Task.isCancelled, !found.isEmpty, self.photos.isEmpty else { return }
                self.resolvedImages = found
                self.addPhotos(at: 0)
                self.view.setNeedsLayout()
            }
            return
        }
        let box = UIView()
        box.translatesAutoresizingMaskIntoConstraints = false
        box.heightAnchor.constraint(equalToConstant: Self.photoHeight).isActive = true
        box.layer.cornerRadius = HQShape.radius(14, .card)
        box.layer.cornerCurve = .continuous
        box.clipsToBounds = true
        pager.isPagingEnabled = true
        pager.showsHorizontalScrollIndicator = false
        pager.delegate = self
        #if targetEnvironment(macCatalyst)
        pager.delaysContentTouches = false
        #endif
        pager.frame = box.bounds
        pager.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        box.addSubview(pager)
        for _ in urls {
            let photo = ShoppingPhotoView()
            pager.addSubview(photo)
            photos.append(photo)
        }
        dots.numberOfPages = urls.count
        dots.hidesForSinglePage = true
        dots.isUserInteractionEnabled = urls.count > 1
        dots.addAction(UIAction { [weak self] _ in self?.stepPhoto(to: self?.dots.currentPage ?? 0) }, for: .valueChanged)
        dots.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(dots)
        NSLayoutConstraint.activate([dots.centerXAnchor.constraint(equalTo: box.centerXAnchor),
                                     dots.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -dp(2))])
        if urls.count > 1 {
            let arrows = PhotoPagerArrows(in: box, identifier: "shopping.photo") { [weak self] forward in
                guard let self else { return }
                if let next = PhotoPaging.step(from: self.dots.currentPage, count: self.photos.count, forward: forward) {
                    self.stepPhoto(to: next)
                }
            }
            arrows.update(index: 0, count: urls.count, hidden: false)
            photoArrows = arrows
        }
        box.isAccessibilityElement = urls.count == 1
        box.accessibilityLabel = urls.count == 1 ? "Photo of \(product.title)" : "\(urls.count) photos of \(product.title)"
        if let index {
            stack.insertArrangedSubview(box, at: index)
            stack.setCustomSpacing(12, after: box)
        } else {
            add(box, after: 12)
        }
    }

    private var photoArrows: PhotoPagerArrows?

    private func stepPhoto(to page: Int) {
        guard photos.indices.contains(page), pager.bounds.width > 0 else { return }
        dots.currentPage = page
        photoArrows?.update(index: page, count: photos.count, hidden: false)
        pager.setContentOffset(CGPoint(x: CGFloat(page) * pager.bounds.width, y: 0), animated: !HQMotion.reduced)
    }

    override var keyCommands: [UIKeyCommand]? {
        (super.keyCommands ?? []) + (photos.count > 1 ? UIKeyCommand.photoPaging(#selector(stepPhotoKey(_:))) : [])
    }
    override var canBecomeFirstResponder: Bool { true }
    @objc private func stepPhotoKey(_ command: UIKeyCommand) {
        if let next = PhotoPaging.step(from: dots.currentPage, count: photos.count, forward: command.pagesForward) {
            stepPhoto(to: next)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = pager.bounds.size
        guard size.width > 0 else { return }
        let widthChanged = abs(size.width - lastPagerWidth) > 0.5
        lastPagerWidth = size.width
        isLayingOutPager = true
        defer { isLayingOutPager = false }
        let urls = shownImages
        for (i, photo) in photos.enumerated() {
            photo.frame = CGRect(x: CGFloat(i) * size.width, y: 0, width: size.width, height: size.height)
            let url = i < urls.count ? urls[i] : nil
            photo.set(images: url.map { [$0] } ?? [], fallbackPages: fallbackPages, maxPoints: max(size.width, size.height))
        }
        pager.contentSize = CGSize(width: size.width * CGFloat(photos.count), height: size.height)
        if widthChanged, photos.indices.contains(dots.currentPage) {
            pager.contentOffset.x = CGFloat(dots.currentPage) * size.width
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === pager, !isLayingOutPager, pager.bounds.width > 0 else { return }
        let page = max(0, min(photos.count - 1, Int((pager.contentOffset.x / pager.bounds.width).rounded())))
        dots.currentPage = page
        photoArrows?.update(index: page, count: photos.count, hidden: false)
    }

    // MARK: Buy / Notify Me

    private func addActions() {
        func statusLine(_ text: String) -> UIView {
            let line = UIStackView()
            line.spacing = dp(6)
            line.alignment = .center
            let mark = UIImageView(image: UIImage(systemName: "checkmark.circle.fill"))
            mark.tintColor = ChatPalette.tint
            mark.preferredSymbolConfiguration = UIImage.SymbolConfiguration(font: HQFont.style(.subheadline))
            mark.setContentHuggingPriority(.required, for: .horizontal)
            line.addArrangedSubview(mark)
            line.addArrangedSubview(label(text, HQFont.style(.subheadline, weight: .semibold), ChatPalette.label2))
            line.accessibilityIdentifier = "shopping.asked"
            return line
        }
        if product.buyable {
            if asks.contains(.buy) {
                add(statusLine("Asked to buy"), after: 18)
                return
            }
            // Watching price never locks out buying: Buy stays available as the primary action.
            add(button("Buy", ask: .buy, filled: true), after: 8)
            if asks.contains(.watchPrice) {
                add(statusLine("Watching price"), after: 18)
            } else if product.price != nil {
                add(button("Notify Me of a Price Drop", ask: .watchPrice, filled: false), after: 18)
            } else if let last = stack.arrangedSubviews.last {
                stack.setCustomSpacing(dp(20), after: last)
            }
        } else {
            if asks.contains(.watchStock) {
                add(statusLine("Watching"), after: 18)
            } else {
                add(button("Notify Me", ask: .watchStock, filled: true), after: 18)
            }
        }
    }

    private func button(_ title: String, ask: ShoppingCards.Ask, filled: Bool) -> UIButton {
        // The sheets' own actions (GlassSheetKit rule 2): the one prominent verb in the accent, the quieter one a
        // card-coloured capsule with the tint's words; both 44 pt, the same on every glass sheet.
        var c: UIButton.Configuration = filled ? .hqSheetProminent() : .hqSheetAction()
        c.title = title
        let b = UIButton(configuration: c, primaryAction: UIAction { [weak self] _ in self?.ask(ask) }).hqPad()
        b.accessibilityIdentifier = "shopping.\(ask.rawValue.replacingOccurrences(of: " ", with: "-"))"
        #if targetEnvironment(macCatalyst)
        PointerEffects.button(b)
        #endif
        return b
    }

    private func ask(_ ask: ShoppingCards.Ask) {
        guard !submitted else { return }
        submitted = true
        let onAsk = onAsk   // the chat plays the tap when it sends
        // The sheet goes down first, so the message is seen landing in the chat.
        (navigationController ?? self).dismiss(animated: true) { onAsk(ask) }
    }

    // MARK: Cards and rows

    /// Rows on one solid card (`HQPalette.sheetCard`, frosted on a glass sheet), hairlines between them.
    private func card(_ rows: [UIView]) -> UIView {
        let box = UIView()
        box.backgroundColor = HQPalette.sheetCard
        box.layer.cornerRadius = HQShape.radius(14, .card)
        box.layer.cornerCurve = .continuous
        box.clipsToBounds = true
        box.hqGlassEdge()
        let inner = UIStackView()
        inner.axis = .vertical
        inner.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: box.topAnchor),
            inner.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            inner.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            inner.trailingAnchor.constraint(equalTo: box.trailingAnchor),
        ])
        for (i, row) in rows.enumerated() {
            if i > 0 {
                let rule = UIView()
                rule.backgroundColor = ChatPalette.separator
                rule.translatesAutoresizingMaskIntoConstraints = false
                rule.heightAnchor.constraint(equalToConstant: HQShape.pixel(traitCollection.displayScale)).isActive = true
                let holder = UIView()
                holder.addSubview(rule)
                NSLayoutConstraint.activate([rule.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: dp(14)),
                                             rule.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
                                             rule.topAnchor.constraint(equalTo: holder.topAnchor),
                                             rule.bottomAnchor.constraint(equalTo: holder.bottomAnchor)])
                inner.addArrangedSubview(holder)
            }
            inner.addArrangedSubview(row)
        }
        return box
    }

    private func padded(_ content: UIView) -> UIView {
        let holder = UIView()
        content.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: holder.topAnchor, constant: dp(10)),
            content.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -dp(10)),
            content.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: dp(14)),
            content.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -dp(14)),
        ])
        return holder
    }

    /// "Colour  Navy", "Weight  1.2 kg".
    private func row(_ name: String, _ value: String) -> UIView {
        let line = UIStackView()
        line.spacing = dp(12)
        let n = label(name, HQFont.style(.subheadline), ChatPalette.label2)
        n.setContentHuggingPriority(.required, for: .horizontal)
        n.setContentCompressionResistancePriority(.required, for: .horizontal)
        let v = label(value, HQFont.style(.subheadline), ChatPalette.label, lines: 0)
        v.textAlignment = .right
        line.addArrangedSubview(n)
        line.addArrangedSubview(v)
        line.isAccessibilityElement = true
        line.accessibilityLabel = "\(name): \(value)"
        return padded(line)
    }

    private func bullet(_ text: String, symbol: String, tint: UIColor) -> UIView {
        let line = UIStackView()
        line.spacing = dp(10)
        line.alignment = .firstBaseline
        let font = HQFont.style(.subheadline)
        let mark = UIImageView(image: UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(font: font)))
        mark.tintColor = tint
        mark.setContentHuggingPriority(.required, for: .horizontal)
        line.addArrangedSubview(mark)
        line.addArrangedSubview(label(text, font, ChatPalette.label, lines: 0))
        line.isAccessibilityElement = true
        line.accessibilityLabel = text
        return padded(line)
    }

    /// A store's price: its name and price, its stock or delivery under them; it opens that store's page.
    private func offerRow(_ offer: ShoppingCards.Offer, currency: String, quiet: Bool = false) -> UIView {
        let control = UIControl()
        let words = UIStackView()
        words.axis = .vertical
        words.spacing = 1
        words.isUserInteractionEnabled = false
        let top = UIStackView()
        top.spacing = dp(8)
        top.alignment = .firstBaseline
        // A long name wraps under itself rather than end in "…" (large text, a narrow window).
        let store = label(offer.store, HQFont.style(.subheadline, weight: .semibold), ChatPalette.label, lines: 0)
        top.addArrangedSubview(store)
        let price = UILabel()
        let text = NSMutableAttributedString()
        if let amount = offer.price {
            text.append(NSAttributedString(string: ShoppingCards.price(amount, currency: currency, display: true),
                                           attributes: [.font: HQFont.style(.subheadline, weight: .semibold), .foregroundColor: ChatPalette.label]))
        }
        if let was = offer.was {
            text.append(NSAttributedString(string: " ", attributes: [.font: HQFont.style(.footnote)]))
            text.append(NSAttributedString(string: ShoppingCards.price(was, currency: currency, display: true), attributes: [
                .font: HQFont.style(.footnote), .foregroundColor: ChatPalette.label3, .strikethroughStyle: NSUnderlineStyle.single.rawValue]))
        }
        price.attributedText = text
        price.setContentHuggingPriority(.required, for: .horizontal)
        price.setContentCompressionResistancePriority(.required, for: .horizontal)
        top.addArrangedSubview(price)
        let chevron = UIImageView(image: UIImage(systemName: "arrow.up.right", withConfiguration: UIImage.SymbolConfiguration(font: HQFont.style(.footnote, weight: .semibold))))
        chevron.tintColor = ChatPalette.label3
        chevron.setContentHuggingPriority(.required, for: .horizontal)
        top.addArrangedSubview(chevron)
        words.addArrangedSubview(top)
        let under = [ShoppingCards.stockText(offer.stock), offer.delivery.isEmpty ? nil : offer.delivery].compactMap { $0 }
        if !under.isEmpty, !quiet { words.addArrangedSubview(label(under.joined(separator: " · "), HQFont.style(.footnote), ChatPalette.label2)) }
        let holder = padded(words)
        holder.isUserInteractionEnabled = false
        holder.translatesAutoresizingMaskIntoConstraints = false
        control.addSubview(holder)
        NSLayoutConstraint.activate([holder.topAnchor.constraint(equalTo: control.topAnchor), holder.bottomAnchor.constraint(equalTo: control.bottomAnchor),
                                     holder.leadingAnchor.constraint(equalTo: control.leadingAnchor), holder.trailingAnchor.constraint(equalTo: control.trailingAnchor)])
        let url = offer.url
        control.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            Haptics.play(.selection)
            LinkOpener.open(url, from: self)
        }, for: .touchUpInside)   // a plain UIControl never sends .primaryActionTriggered
        control.isAccessibilityElement = true
        control.accessibilityTraits = .link
        control.accessibilityLabel = ([offer.store, offer.price.map { ShoppingCards.price($0, currency: currency, display: true) }].compactMap { $0 } + under).joined(separator: ", ")
        #if targetEnvironment(macCatalyst)
        PointerEffects.surface(control)
        #endif
        // [rich-cards] Right-click / long-press: Open <host> and Copy Link (the menu is kept as long as its row).
        let menu = CardLinkMenu(attachedTo: control)
        menu.url = url
        linkMenus.append(menu)
        return control
    }
}
