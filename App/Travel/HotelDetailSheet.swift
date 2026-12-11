// [travel] Hotel detail sheet + interactive MapKit view (Zoom in / Zoom out / Recenter + drag) + Copy address
// + full-screen HotelPhotoGalleryController with hotel name, photo counter, thumbnails, and zoom/paging.

import MapKit
import SwiftUI
import UIKit

enum HotelDetailSheet {
    @discardableResult
    static func present(_ hotel: TravelCards.Hotel,
                        trip: TravelCards.Hotels? = nil,
                        asks: Set<TravelCards.Ask>,
                        bookingLocked: Bool,
                        from vc: UIViewController,
                        onAsk: @escaping (TravelCards.Ask) -> Void) -> UIViewController {
        let box = WeakPresenterBox(vc: nil)
        let host = UIHostingController(rootView: HQScaledRoot(HotelDetailView(
            hotel: hotel,
            trip: trip,
            asks: asks,
            bookingLocked: bookingLocked,
            onOpenPhotos: { urls, index in
                guard let hostVC = box.vc else { return }
                HotelPhotoGalleryController.present(
                    hotelName: hotel.name, urls: urls, index: index, fallbackPages: [hotel.url], from: hostVC
                )
            },
            onAsk: { ask in
                vc.dismiss(animated: true) { onAsk(ask) }
            },
            onOpenSite: {
                LinkOpener.open(hotel.url, from: box.vc ?? vc)
            }
        )))
        box.vc = host
        let sheet = ChatSheet.wrap(host, title: hotel.name, detents: [.medium(), .large()])
        ChatSheet.wrapTitle(host)
        #if targetEnvironment(macCatalyst)
        SheetStyle.macPage(sheet, width: dp(660), from: vc)
        #else
        SheetStyle.widen(sheet, to: 660, from: vc)
        #endif
        vc.present(sheet, animated: true)
        return sheet
    }

    private final class WeakPresenterBox {
        weak var vc: UIViewController?
        init(vc: UIViewController?) { self.vc = vc }
    }
}

private struct HotelDetailView: View {
    let hotel: TravelCards.Hotel
    let trip: TravelCards.Hotels?
    let asks: Set<TravelCards.Ask>
    let bookingLocked: Bool
    let onOpenPhotos: ([URL], Int) -> Void
    let onAsk: (TravelCards.Ask) -> Void
    let onOpenSite: () -> Void
    @State private var mapCommand: HotelMapCommand?
    @State private var photoAnchor: Int? = 0
    @State private var resolvedPhotos: [URL] = []
    @State private var confirmingSwitch = false
    @State private var submitted = false

    private func submit(_ ask: TravelCards.Ask) {
        guard !submitted else { return }
        submitted = true
        onAsk(ask)
    }

    private var shownImages: [URL] {
        if !hotel.images.isEmpty { return hotel.images }
        if !resolvedPhotos.isEmpty { return resolvedPhotos }
        if let resolved = ProductPhotoResolver.cachedResolved(for: [hotel.url]) { return [resolved] }
        return []
    }

    private var tripContextText: String {
        guard let trip else { return "" }
        let dates = [trip.checkIn, trip.checkOut].filter { !$0.isEmpty }.joined(separator: " – ")
        return [dates, trip.guests].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: dp(14)) {
                if !shownImages.isEmpty { photosStrip }
                summaryCard
                if hotel.hasCoordinates { mapCard }
                if !hotel.address.isEmpty { addressCard }
                if !hotel.amenities.isEmpty { amenitiesCard }
                if !hotel.why.isEmpty || !hotel.caution.isEmpty { notesCard }
                actionsSection
            }
            .padding(.horizontal, dp(16))
            .padding(.vertical, dp(12))
        }
        .background(Color(uiColor: HQPalette.sheetPage))
        .accessibilityIdentifier("travel.hotel.sheet")
        .task(id: hotel.id) {
            guard hotel.images.isEmpty else { return }
            if let cached = ProductPhotoResolver.cachedResolved(for: [hotel.url]) {
                resolvedPhotos = [cached]
                return
            }
            let candidates = await ProductPhotoResolver.shared.candidates(for: [hotel.url])
            if !Task.isCancelled, !candidates.isEmpty {
                resolvedPhotos = candidates
            }
        }
        .alert("Request this hotel instead?", isPresented: $confirmingSwitch) {
            Button("Book This Hotel") { submit(.book) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You already requested booking for another option from this search. Ask Hermes to book \(hotel.name) instead?")
        }
    }

    private var photosStrip: some View {
        let images = shownImages
        let count = images.count
        let visibleSlots = count <= 1 ? 1 : 2
        let current = min(max(0, photoAnchor ?? 0), max(0, count - 1))
        let maxAnchor = max(0, count - visibleSlots)
        let cardRadius = HQShape.radius(14, .card)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: dp(10)) {
                ForEach(Array(images.enumerated()), id: \.offset) { idx, url in
                    Button {
                        Haptics.play(.selection)
                        onOpenPhotos(images, idx)
                    } label: {
                        // The photo is a UIKit view: without a shape of its own the button takes no tap on it
                        // (only the "1 / 3" badge did), so the whole picture is the button.
                        HotelRemotePhoto(url: url, fallbackPages: [hotel.url])
                            .allowsHitTesting(false)
                            // One photo spans the sheet's card width; on Mac, multiple photos fit whole pairs cleanly
                            // without slicing a 3rd photo mid-frame, while iOS keeps its 240 pt peeking strip.
                            .containerRelativeFrame(.horizontal) { width, _ in
                                if count == 1 { return width }
                                #if targetEnvironment(macCatalyst)
                                return max(220, floor((width - dp(10)) / 2))
                                #else
                                return 240
                                #endif
                            }
                            .frame(height: DeviceWord.isMac && count == 1 ? dp(200) : dp(168))
                            .clipShape(.rect(cornerRadius: cardRadius))
                            .contentShape(.rect)
                            .hqPointerFill(RoundedRectangle(cornerRadius: cardRadius, style: .continuous))
                            .overlay(alignment: .bottomTrailing) {
                                if count > 1 {
                                    Text("\(idx + 1) / \(count)")
                                        .font(Font.hq(.caption2, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, dp(8)).padding(.vertical, dp(4))
                                        .background(Color.black.opacity(0.56), in: .capsule)
                                        .padding(dp(8))
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .id(idx)
                    .accessibilityLabel("View photo \(idx + 1) of \(count)")
                    .accessibilityIdentifier("travel.hotel.photo.\(idx)")
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        .scrollPosition(id: $photoAnchor, anchor: .leading)
        .overlay {
            #if targetEnvironment(macCatalyst)
            if count > visibleSlots {
                HStack {
                    photoArrow(symbol: "chevron.left", label: "Previous Photos", enabled: current > 0) {
                        let target = max(0, current - visibleSlots)
                        HQMotion.withAnimation(.snappy) { photoAnchor = target }
                    }
                    Spacer()
                    photoArrow(symbol: "chevron.right", label: "Next Photos", enabled: current < maxAnchor) {
                        let target = min(maxAnchor, current + visibleSlots)
                        HQMotion.withAnimation(.snappy) { photoAnchor = target }
                    }
                }
                .padding(.horizontal, dp(8))
            }
            #endif
        }
    }

    #if targetEnvironment(macCatalyst)
    private func photoArrow(symbol: String, label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.play(.selection)
            action()
        } label: {
            Image(systemName: symbol)
                .font(Font.hq(.footnote, weight: .semibold))
                .foregroundStyle(Color.hqLabel)
                .frame(width: dp(30), height: dp(30))
                .background(.regularMaterial, in: Circle())
                .overlay { Circle().strokeBorder(Color(uiColor: HQPalette.separator)) }
                .shadow(color: .black.opacity(0.18), radius: 4, y: 1)
                .contentShape(Circle())
                .hqPointerFill(Circle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0)
        .disabled(!enabled)
        .allowsHitTesting(enabled)
        .accessibilityHidden(!enabled)
        .hqIconLabel(label)
        .accessibilityIdentifier("travel.hotel.photos.\(symbol == "chevron.left" ? "previous" : "next")")
    }
    #endif

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: dp(4)) {
                    Text(hotel.name)
                        .font(Font.hq(.title3, weight: .semibold))
                        .foregroundStyle(Color.hqLabel)
                    // [rich-cards] ★ is the hotel's class; the guest rating reads "4.3/5" (1,203), as on its tile.
                    let subParts: [String] = [
                        hotel.stars.map { String(repeating: "★", count: $0) },
                        hotel.rating.map { TravelCards.ratingWords($0) + (hotel.reviews.map { " (\($0.formatted()))" } ?? "") },
                        hotel.neighborhood.isEmpty ? nil : hotel.neighborhood,
                        hotel.distance.isEmpty ? nil : hotel.distance,
                    ].compactMap { $0 }
                    if !subParts.isEmpty {
                        Text(subParts.joined(separator: " · "))
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqLabel2)
                    }
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: dp(2)) {
                    if let nightly = hotel.pricePerNight {
                        // [rich-cards] `was` is the old nightly rate: struck beside the nightly price, as on the tile,
                        // never under the total.
                        HStack(alignment: .firstTextBaseline, spacing: dp(6)) {
                            Text("\(ShoppingCards.price(nightly, currency: hotel.currency, display: true))/nt")
                                .font(Font.hq(.headline, weight: .bold))
                                .foregroundStyle(Color.hqLabel)
                            if let was = hotel.was {
                                Text(ShoppingCards.price(was, currency: hotel.currency, display: true))
                                    .font(Font.hq(.caption))
                                    .strikethrough()
                                    .foregroundStyle(Color.hqLabel2)
                            }
                        }
                    }
                    if let total = hotel.totalPrice {
                        Text("\(ShoppingCards.price(total, currency: hotel.currency, display: true)) total")
                            .font(Font.hq(.caption))
                            .foregroundStyle(Color.hqLabel2)
                    }
                }
            }
            if !tripContextText.isEmpty {
                Label(tripContextText, systemImage: "calendar")
                    .font(Font.hq(.footnote, weight: .medium))
                    .foregroundStyle(Color.hqLabel2)
            }
            if !hotel.cancellation.isEmpty || !hotel.breakfast.isEmpty || !hotel.badge.isEmpty {
                PagesFlowLayout(spacing: dp(8), lineSpacing: 8) {
                    if !hotel.badge.isEmpty { pill(hotel.badge, tint: true) }
                    if !hotel.cancellation.isEmpty { pill(hotel.cancellation, tint: false) }
                    if !hotel.breakfast.isEmpty { pill(hotel.breakfast, tint: false) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(dp(14))
        .background(Color(uiColor: HQPalette.sheetCard), in: .rect(cornerRadius: HQShape.radius(16, .card)))
    }

    private func pill(_ text: String, tint: Bool) -> some View {
        Text(text)
            .font(Font.hq(.caption, weight: .medium))
            .foregroundStyle(tint ? Color.hqTint : Color.hqLabel2)
            .padding(.horizontal, dp(10)).padding(.vertical, dp(6))
            .background(tint ? Color.hqTint.opacity(0.12) : Color.hqFill3, in: RoundedRectangle(cornerRadius: dp(10), style: .continuous))
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var mapCard: some View {
        if let lat = hotel.latitude, let lng = hotel.longitude {
            VStack(alignment: .leading, spacing: dp(8)) {
                HStack {
                    Text("LOCATION")
                        .font(Font.hq(.caption, weight: .semibold))
                        .foregroundStyle(Color.hqLabel2)
                    Spacer()
                    Button {
                        Haptics.play(.selection)
                        var comps = URLComponents(string: "https://maps.apple.com/")
                        comps?.queryItems = [
                            URLQueryItem(name: "ll", value: "\(lat),\(lng)"),
                            URLQueryItem(name: "q", value: hotel.name),
                        ]
                        if let mapURL = comps?.url { UIApplication.shared.open(mapURL) }
                    } label: {
                        Label("Open in Maps", systemImage: "map")
                            .font(Font.hq(.caption, weight: .semibold))
                            .foregroundStyle(Color.hqTint)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("travel.hotel.openMaps")
                }
                ZStack(alignment: .topTrailing) {
                    HotelMapRepresentable(
                        coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lng),
                        title: hotel.name,
                        command: $mapCommand
                    )
                    .frame(height: dp(190))
                    .clipShape(.rect(cornerRadius: HQShape.radius(14, .card)))
                    .accessibilityIdentifier("travel.hotel.map")

                    VStack(spacing: dp(6)) {
                        mapControlButton(symbol: "plus", label: "Zoom In", id: "travel.hotel.map.zoomIn") {
                            mapCommand = .zoomIn(UUID())
                        }
                        mapControlButton(symbol: "minus", label: "Zoom Out", id: "travel.hotel.map.zoomOut") {
                            mapCommand = .zoomOut(UUID())
                        }
                        mapControlButton(symbol: "location.fill", label: "Recenter", id: "travel.hotel.map.recenter") {
                            mapCommand = .recenter(UUID())
                        }
                    }
                    .padding(dp(8))
                }
            }
            .padding(dp(14))
            .background(Color(uiColor: HQPalette.sheetCard), in: .rect(cornerRadius: HQShape.radius(16, .card)))
        }
    }

    private func mapControlButton(symbol: String, label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: {
            Haptics.play(.selection)
            action()
        }) {
            Image(systemName: symbol)
                .font(Font.hq(.footnote, weight: .semibold))
                .foregroundStyle(Color.hqLabel)
                .frame(width: dp(34), height: dp(34))
                .hqGlassEffect(in: .circle)
                .hqPointerFill(HQPill(desktop: Theme.isDesktop))
        }
        .buttonStyle(.plain)
        .hqIconLabel(label)
        .accessibilityIdentifier(id)
    }

    private var addressCard: some View {
        HStack(spacing: dp(12)) {
            Image(systemName: "mappin.and.ellipse")
                .font(Font.hq(.body))
                .foregroundStyle(Color.hqTint)
            Text(hotel.address)
                .font(Font.hq(.subheadline))
                .foregroundStyle(Color.hqLabel)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button {
                UIPasteboard.general.string = hotel.address
                Haptics.play(.success)
                HQToast.copied()   // [toast] the one "Copied"
            } label: {
                Label("Copy Address", systemImage: "doc.on.doc")
                    .font(Font.hq(.footnote, weight: .semibold))
            }
            .hqBorderedButtonStyle()
            .accessibilityIdentifier("travel.hotel.copyAddress")
        }
        .padding(dp(14))
        .background(Color(uiColor: HQPalette.sheetCard), in: .rect(cornerRadius: HQShape.radius(16, .card)))
    }

    private var amenitiesCard: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            Text("AMENITIES")
                .font(Font.hq(.caption, weight: .semibold))
                .foregroundStyle(Color.hqLabel2)
            Text(hotel.amenities.joined(separator: " · "))
                .font(Font.hq(.subheadline))
                .foregroundStyle(Color.hqLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(dp(14))
        .background(Color(uiColor: HQPalette.sheetCard), in: .rect(cornerRadius: HQShape.radius(16, .card)))
    }

    private var notesCard: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            if !hotel.why.isEmpty {
                Text("WHY IT FITS").font(Font.hq(.caption, weight: .semibold)).foregroundStyle(Color.hqLabel2)
                ForEach(Array(hotel.why.enumerated()), id: \.offset) { _, line in
                    Label(line, systemImage: "checkmark.circle.fill")
                        .font(Font.hq(.subheadline))
                        .foregroundStyle(Color.hqLabel)
                }
            }
            if !hotel.caution.isEmpty {
                Text("THINGS TO NOTE").font(Font.hq(.caption, weight: .semibold)).foregroundStyle(Color.hqOrange)
                ForEach(Array(hotel.caution.enumerated()), id: \.offset) { _, line in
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
        let canWatchRate = hotel.pricePerNight != nil || hotel.totalPrice != nil || asks.contains(.watchPrice)
        return VStack(spacing: dp(10)) {
            if asks.contains(.book) {
                Label("Booking Requested", systemImage: "checkmark.circle.fill")
                    .font(Font.hq(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.hqLabel2)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, dp(12))
                    .background(Color(uiColor: HQPalette.sheetCard), in: .capsule)
                    .accessibilityIdentifier("travel.hotel.booked")
            } else if bookingLocked {
                VStack(spacing: dp(6)) {
                    Text("Another hotel from this search was already requested")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                        .multilineTextAlignment(.center)
                    Button {
                        confirmingSwitch = true
                    } label: {
                        Text("Book This Hotel Instead")
                            .font(Font.hq(.subheadline, weight: .semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .hqBorderedButtonStyle()
                    .disabled(submitted)
                    .accessibilityIdentifier("travel.hotel.bookInstead")
                }
            } else {
                Button {
                    submit(.book)
                } label: {
                    let rate = hotel.pricePerNight.map { " · \(ShoppingCards.price($0, currency: hotel.currency, display: true))/nt" }
                        ?? hotel.totalPrice.map { " · \(ShoppingCards.price($0, currency: hotel.currency, display: true)) total" }
                        ?? ""
                    Text("Book Hotel\(rate)")
                        .font(Font.hq(.body, weight: .semibold))
                        .frame(maxWidth: .infinity)
                }
                .hqProminentButtonStyle()
                .disabled(submitted)
                .accessibilityIdentifier("travel.hotel.book")
            }
            HStack(spacing: dp(10)) {
                if canWatchRate {
                    if asks.contains(.watchPrice) {
                        Label("Watching Rate", systemImage: "bell.fill")
                            .font(Font.hq(.footnote, weight: .semibold))
                            .foregroundStyle(Color.hqLabel2)
                            .frame(maxWidth: .infinity, minHeight: dp(40))
                            .background(Color(uiColor: HQPalette.sheetCard), in: .capsule)
                    } else {
                        Button {
                            submit(.watchPrice)
                        } label: {
                            Label("Watch Rate", systemImage: "bell")
                                .font(Font.hq(.subheadline, weight: .medium))
                                .frame(maxWidth: .infinity)
                        }
                        .hqBorderedButtonStyle()
                        .disabled(submitted)
                        .accessibilityIdentifier("travel.hotel.watch")
                    }
                }
                Button {
                    onOpenSite()
                } label: {
                    Label("Open Site", systemImage: "safari")
                        .font(Font.hq(.subheadline, weight: .medium))
                        .frame(maxWidth: .infinity)
                }
                .hqBorderedButtonStyle()
                .accessibilityIdentifier("travel.hotel.site")
            }
        }
    }
}

// MARK: - MapKit Wrapper with Zoom In / Zoom Out / Recenter + Drag

private enum HotelMapCommand: Equatable {
    case zoomIn(UUID)
    case zoomOut(UUID)
    case recenter(UUID)
}

private struct HotelMapRepresentable: UIViewRepresentable {
    let coordinate: CLLocationCoordinate2D
    let title: String
    @Binding var command: HotelMapCommand?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.isScrollEnabled = true
        map.isZoomEnabled = true
        map.isRotateEnabled = false
        map.showsCompass = false
        let pin = MKPointAnnotation()
        pin.coordinate = coordinate
        pin.title = title
        map.addAnnotation(pin)
        context.coordinator.pin = pin
        context.coordinator.lastLatitude = coordinate.latitude
        context.coordinator.lastLongitude = coordinate.longitude
        let region = map.regionThatFits(MKCoordinateRegion(center: coordinate, span: MKCoordinateSpan(latitudeDelta: 0.012, longitudeDelta: 0.012)))
        map.setRegion(region, animated: false)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        if context.coordinator.lastLatitude != coordinate.latitude || context.coordinator.lastLongitude != coordinate.longitude {
            context.coordinator.lastLatitude = coordinate.latitude
            context.coordinator.lastLongitude = coordinate.longitude
            context.coordinator.pin?.coordinate = coordinate
            context.coordinator.pin?.title = title
            let region = map.regionThatFits(MKCoordinateRegion(center: coordinate, span: MKCoordinateSpan(latitudeDelta: 0.012, longitudeDelta: 0.012)))
            map.setRegion(region, animated: false)
        } else if context.coordinator.pin?.title != title {
            context.coordinator.pin?.title = title
        }
        guard let cmd = command, cmd != context.coordinator.lastCommand else { return }
        context.coordinator.lastCommand = cmd
        let animated = !HQMotion.reduced
        switch cmd {
        case .zoomIn:
            var region = map.region
            region.span.latitudeDelta = max(0.001, region.span.latitudeDelta * 0.5)
            region.span.longitudeDelta = max(0.001, region.span.longitudeDelta * 0.5)
            map.setRegion(map.regionThatFits(region), animated: animated)
        case .zoomOut:
            var region = map.region
            region.span.latitudeDelta = min(60, region.span.latitudeDelta * 2.0)
            region.span.longitudeDelta = min(60, region.span.longitudeDelta * 2.0)
            map.setRegion(map.regionThatFits(region), animated: animated)
        case .recenter:
            let region = map.regionThatFits(MKCoordinateRegion(center: coordinate, span: MKCoordinateSpan(latitudeDelta: 0.012, longitudeDelta: 0.012)))
            map.setRegion(region, animated: animated)
        }
    }

    final class Coordinator {
        var lastCommand: HotelMapCommand?
        var pin: MKPointAnnotation?
        var lastLatitude: Double?
        var lastLongitude: Double?
    }
}

private struct HotelRemotePhoto: UIViewRepresentable {
    let url: URL
    var fallbackPages: [URL] = []
    func makeUIView(context: Context) -> ShoppingPhotoView {
        let view = ShoppingPhotoView()
        view.set(images: [url], fallbackPages: fallbackPages, maxPoints: 340)
        return view
    }
    func updateUIView(_ uiView: ShoppingPhotoView, context: Context) {
        uiView.set(images: [url], fallbackPages: fallbackPages, maxPoints: 340)
    }
}

// MARK: - Full-Screen Hotel Photo Gallery Viewer (Name, Counter, Thumbnails, Zoom, Navigation)

final class HotelPhotoGalleryController: UIViewController, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    private let hotelName: String
    private let urls: [URL]
    private let fallbackPages: [URL]
    private(set) var index: Int
    private let scroll = UIScrollView()
    private let imageView = ShoppingPhotoView()
    private let thumbScroll = UIScrollView()
    private var thumbButtons: [UIButton] = []
    private var arrows: PhotoPagerArrows?
    private var lastScrollSize: CGSize = .zero
    private var didScrollInitialThumb = false

    init(hotelName: String, urls: [URL], index: Int, fallbackPages: [URL] = []) {
        self.hotelName = hotelName
        self.urls = urls
        self.fallbackPages = fallbackPages
        self.index = min(max(0, index), max(0, urls.count - 1))
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @discardableResult
    static func present(hotelName: String, urls: [URL], index: Int, fallbackPages: [URL] = [], from vc: UIViewController) -> HotelPhotoGalleryController? {
        guard !urls.isEmpty else { return nil }
        let gallery = HotelPhotoGalleryController(hotelName: hotelName, urls: urls, index: index, fallbackPages: fallbackPages)
        let nav = UINavigationController(rootViewController: gallery)
        nav.modalPresentationStyle = .fullScreen
        nav.overrideUserInterfaceStyle = .dark
        vc.present(nav, animated: true)
        return gallery
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        overrideUserInterfaceStyle = .dark
        view.accessibilityIdentifier = "travel.hotel.gallery"

        let close = PhotoViewerChrome.close(action: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        close.accessibilityLabel = "Close"
        close.accessibilityIdentifier = "travel.hotel.gallery.close"
        navigationItem.hqPlaceClose(close)

        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.delegate = self
        PhotoViewerChrome.prepare(scroll)
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 4
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        view.addSubview(scroll)

        imageView.fits = true   // the whole photo, on black; pinch or double-click zooms in
        imageView.backgroundColor = .black
        scroll.addSubview(imageView)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(doubleTap)

        thumbScroll.translatesAutoresizingMaskIntoConstraints = false
        thumbScroll.showsHorizontalScrollIndicator = false
        thumbScroll.accessibilityIdentifier = "travel.hotel.gallery.thumbnails"
        #if targetEnvironment(macCatalyst)
        thumbScroll.delaysContentTouches = false
        #endif
        view.addSubview(thumbScroll)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: thumbScroll.topAnchor, constant: -dp(10)),

            thumbScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: dp(12)),
            thumbScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -dp(12)),
            thumbScroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -dp(10)),
            thumbScroll.heightAnchor.constraint(equalToConstant: urls.count > 1 ? dp(64) : 0),
        ])

        buildThumbnails()
        if urls.count > 1 {
            arrows = PhotoPagerArrows(in: view, identifier: "travel.hotel.gallery") { [weak self] forward in
                self?.step(forward: forward)
            }
            let leftSwipe = UISwipeGestureRecognizer(target: self, action: #selector(swipedLeft))
            leftSwipe.direction = .left
            leftSwipe.delegate = self
            view.addGestureRecognizer(leftSwipe)
            let rightSwipe = UISwipeGestureRecognizer(target: self, action: #selector(swipedRight))
            rightSwipe.direction = .right
            rightSwipe.delegate = self
            view.addGestureRecognizer(rightSwipe)
        }
        showCurrent()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = scroll.bounds.size
        if size.width > 0, size.height > 0, size != lastScrollSize {
            lastScrollSize = size
            if scroll.zoomScale > 1.01 { scroll.setZoomScale(1, animated: false) }
            imageView.frame = CGRect(origin: .zero, size: size)
            scroll.contentSize = size
        }
        centerZoomedImage()
        if !didScrollInitialThumb, thumbScroll.bounds.width > 0, thumbButtons.indices.contains(index) {
            didScrollInitialThumb = true
            thumbScroll.scrollRectToVisible(thumbButtons[index].frame.insetBy(dx: -dp(12), dy: 0), animated: false)
        }
    }

    override var canBecomeFirstResponder: Bool { true }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }
    override var keyCommands: [UIKeyCommand]? {
        var cmds = urls.count > 1 ? UIKeyCommand.photoPaging(#selector(pageKey(_:))) : []
        cmds.append(UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(closeKey)))
        return cmds
    }

    @objc private func closeKey() { dismiss(animated: true) }
    @objc private func pageKey(_ command: UIKeyCommand) { step(forward: command.pagesForward) }
    @objc private func swipedLeft() { step(forward: true) }
    @objc private func swipedRight() { step(forward: false) }

    @objc private func doubleTapped(_ tap: UITapGestureRecognizer) {
        if scroll.zoomScale > 1.01 {
            scroll.setZoomScale(1, animated: !HQMotion.reduced)
        } else {
            let point = tap.location(in: imageView)
            let size = CGSize(width: scroll.bounds.width / 2.5, height: scroll.bounds.height / 2.5)
            scroll.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height),
                        animated: !HQMotion.reduced)
        }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer is UISwipeGestureRecognizer {
            return scroll.zoomScale <= 1.01
        }
        return true
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) { centerZoomedImage() }

    private func centerZoomedImage() {
        let bounds = scroll.bounds.size
        let content = imageView.frame.size
        scroll.contentInset = UIEdgeInsets(
            top: max(0, (bounds.height - content.height) / 2),
            left: max(0, (bounds.width - content.width) / 2),
            bottom: 0,
            right: 0
        )
    }

    private func buildThumbnails() {
        guard urls.count > 1 else { return }
        var x: CGFloat = 0
        for (i, url) in urls.enumerated() {
            let btn = UIButton(type: .custom).hqPad()
            btn.frame = CGRect(x: x, y: dp(4), width: dp(56), height: dp(56))
            btn.layer.cornerRadius = dp(8)
            btn.layer.cornerCurve = .continuous
            btn.clipsToBounds = true
            btn.accessibilityLabel = "Photo \(i + 1) of \(urls.count)"
            btn.accessibilityIdentifier = "travel.hotel.gallery.thumb.\(i)"
            let thumb = ShoppingPhotoView()
            thumb.frame = btn.bounds
            thumb.isUserInteractionEnabled = false
            thumb.set(images: [url], fallbackPages: fallbackPages, maxPoints: 64)
            btn.addSubview(thumb)
            btn.addAction(UIAction { [weak self] _ in
                self?.select(index: i)
            }, for: .primaryActionTriggered)
            #if targetEnvironment(macCatalyst)
            PointerEffects.surface(btn, radius: 8, above: thumb)
            #endif
            thumbScroll.addSubview(btn)
            thumbButtons.append(btn)
            x += dp(64)
        }
        thumbScroll.contentSize = CGSize(width: max(0, x - dp(8)), height: dp(64))
    }

    private func step(forward: Bool) {
        guard let next = PhotoPaging.step(from: index, count: urls.count, forward: forward) else { return }
        select(index: next)
    }

    func select(index newIndex: Int) {
        guard urls.indices.contains(newIndex) else { return }
        index = newIndex
        scroll.setZoomScale(1, animated: false)
        showCurrent()
    }

    private func showCurrent() {
        title = hotelName
        navigationItem.subtitle = "\(index + 1) of \(urls.count)"
        imageView.set(images: [urls[index]], fallbackPages: fallbackPages, maxPoints: 800)
        arrows?.update(index: index, count: urls.count, hidden: false)
        for (i, btn) in thumbButtons.enumerated() {
            btn.layer.borderWidth = i == index ? 2.5 : 0
            btn.layer.borderColor = UIColor.white.cgColor
            btn.alpha = i == index ? 1.0 : 0.6
        }
        if thumbButtons.indices.contains(index), thumbScroll.bounds.width > 0 {
            thumbScroll.scrollRectToVisible(thumbButtons[index].frame.insetBy(dx: -dp(12), dy: 0), animated: !HQMotion.reduced)
        }
    }
}
