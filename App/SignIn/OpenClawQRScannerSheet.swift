// Native QR code scanner and Photos QR image importer for OpenClaw `/pair qr` and `openclaw qr` setup codes.

import AVFoundation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers
#if !targetEnvironment(macCatalyst)
import VisionKit
#endif

struct OpenClawQRScannerSheet: View {
    private enum QRImage: Equatable {
        case photo(PhotosPickerItem)
        case file(URL)
    }

    private enum Availability: Equatable {
        case checking
        case ready
        case cameraDenied
        case cameraRestricted
        case unavailable(String)
    }

    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    let onSetupLink: (OpenClawSetupLink) -> Void
    let onPasteCode: () -> Void
    let onDismiss: () -> Void

    @State private var availability: Availability = .checking
    @State private var torchEnabled = false
    @State private var toastMessage: String?
    @State private var toastDismissTask: Task<Void, Never>?
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var choosingFile = false
    @State private var qrImage: QRImage?
    @State private var finished = false
    private var isDecodingPhoto: Bool { qrImage != nil }

    var body: some View {
        NavigationStack {
            ZStack {
                switch availability {
                case .checking:
                    VStack(spacing: dp(12)) {
                        ProgressView()
                        Text(DeviceWord.isMac ? "Preparing importer…" : "Preparing camera…")
                            .font(Font.hq(.subheadline))
                            .foregroundStyle(Color.hqLabel2)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.hqPage.ignoresSafeArea())

                case .ready:
                    #if !targetEnvironment(macCatalyst)
                    liveScannerContent
                    #else
                    fallbackView(
                        symbol: "qrcode.viewfinder",
                        tint: Color.hqLabel2,
                        title: "Choose a QR Image",
                        message: "Select a screenshot of your /pair qr or openclaw qr code from Photos, or paste the setup code instead.",
                        showOpenSettings: false,
                        showRetry: false
                    )
                    #endif

                case .cameraDenied:
                    fallbackView(
                        symbol: "camera.fill",
                        tint: Color.hqOrange,
                        title: "Camera Access Needed",
                        message: "Allow camera access in Settings to scan your /pair qr code, or choose a QR screenshot from Photos or paste the setup code below.",
                        showOpenSettings: true,
                        showRetry: false
                    )

                case .cameraRestricted:
                    fallbackView(
                        symbol: "lock.shield.fill",
                        tint: Color.hqRed,
                        title: "Camera Restricted",
                        message: "Camera access is restricted on this device. Choose a QR screenshot from Photos or paste a setup code instead.",
                        showOpenSettings: false,
                        showRetry: false
                    )

                case .unavailable(let reason):
                    fallbackView(
                        symbol: "qrcode.viewfinder",
                        tint: Color.hqLabel2,
                        title: DeviceWord.isMac ? "Import QR Image" : "Camera Scanner Unavailable",
                        message: reason,
                        showOpenSettings: false,
                        showRetry: Self.cameraScannerSupported
                    )
                }
            }
            .navigationTitle(DeviceWord.isMac ? "OpenClaw Setup" : "Scan OpenClaw QR")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { finish(onDismiss) }
                        .accessibilityIdentifier("openclaw-qr-cancel")
                }
                if availability == .ready {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { choosingFile = true } label: {
                            Label("Choose QR Image from Files", systemImage: "folder")
                        }
                        .disabled(isDecodingPhoto)
                        .accessibilityIdentifier("openclaw-qr-file-toolbar")
                    }
                }
            }
        }
        .task { await evaluateAvailability(requestPermissionIfNeeded: true) }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task { await evaluateAvailability(requestPermissionIfNeeded: false) }
        }
        .onChange(of: selectedPhoto) { _, item in
            guard let item else { return }
            selectedPhoto = nil
            qrImage = .photo(item)
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.image]) { result in
            switch result {
            case .success(let url): qrImage = .file(url)
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled {
                    showToast(OpenClawSetupCodeError.unreadableImage.userMessage)
                }
            }
        }
        .task(id: qrImage) {
            guard let qrImage, !finished else { return }
            await decode(qrImage)
        }
        .onDisappear {
            toastDismissTask?.cancel()
            toastDismissTask = nil
            torchEnabled = false
        }
    }

    #if !targetEnvironment(macCatalyst)
    private var liveScannerContent: some View {
        ZStack {
            OpenClawDataScannerRepresentable(
                torchEnabled: $torchEnabled,
                onSetupLink: { link in
                    finish { onSetupLink(link) }
                },
                onInvalidPayload: { message in
                    showToast(message)
                },
                onUnavailable: { reason in
                    torchEnabled = false
                    availability = .unavailable(reason)
                }
            )
            .ignoresSafeArea()

            VStack(spacing: dp(16)) {
                RoundedRectangle(cornerRadius: dp(24), style: .continuous)
                    .strokeBorder(Color.white.opacity(0.92), lineWidth: 3)
                    .background(
                        RoundedRectangle(cornerRadius: dp(24), style: .continuous)
                            .fill(Color.white.opacity(0.04))
                    )
                    .frame(width: 240, height: 240)
                    .accessibilityHidden(true)

                Text("Point at /pair qr or openclaw qr")
                    .font(Font.hq(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, dp(14))
                    .padding(.vertical, dp(8))
                    .background(Color.black.opacity(0.68), in: Capsule())
            }
            .allowsHitTesting(false)

            VStack {
                if let toastMessage {
                    HStack(spacing: dp(10)) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Color.hqOrange)
                            .accessibilityHidden(true)
                        Text(toastMessage)
                            .font(Font.hq(.footnote, weight: .medium))
                            .foregroundStyle(Color.white)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, dp(14))
                    .padding(.vertical, dp(10))
                    .background(Color.black.opacity(0.80), in: RoundedRectangle(cornerRadius: dp(14), style: .continuous))
                    .padding(.top, dp(16))
                    .padding(.horizontal, dp(20))
                    .accessibilityElement(children: .combine)
                    .transition(.hqMotion(.move(edge: .top).combined(with: .opacity)))
                }

                Spacer()

                HStack(spacing: dp(12)) {
                    if Self.deviceHasTorch {
                        Button {
                            torchEnabled.toggle()
                            Haptics.play(.selection)
                        } label: {
                            Label(
                                torchEnabled ? "Flash On" : "Flash",
                                systemImage: torchEnabled ? "flashlight.on.fill" : "flashlight.off.fill"
                            )
                            .font(Font.hq(.subheadline, weight: .semibold))
                            .foregroundStyle(torchEnabled ? Color.black : Color.white)
                            .padding(.horizontal, dp(14))
                            .padding(.vertical, dp(10))
                            .frame(minWidth: 44, minHeight: 44)
                            .background(torchEnabled ? Color.hqOrange : Color.black.opacity(0.68), in: Capsule())
                        }
                        .accessibilityLabel(torchEnabled ? "Turn off flashlight" : "Turn on flashlight")
                    }

                    let readingPhoto = isDecodingPhoto
                    let photoSpacing = dp(6)
                    PhotosPicker(selection: $selectedPhoto, matching: .images) {
                        HStack(spacing: photoSpacing) {
                            if readingPhoto {
                                ProgressView().tint(Color.white).controlSize(.small)
                            } else {
                                Image(systemName: "photo.on.rectangle")
                            }
                            Text("Photos")
                        }
                    }
                    .font(Font.hq(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, dp(14))
                    .padding(.vertical, dp(10))
                    .frame(minWidth: 44, minHeight: 44)
                    .background(Color.black.opacity(0.68), in: Capsule())
                    .disabled(isDecodingPhoto)
                    .accessibilityLabel("Choose QR code from Photos")

                    Button {
                        finish(onPasteCode)
                    } label: {
                        Label("Paste Code", systemImage: "doc.on.clipboard")
                            .font(Font.hq(.subheadline, weight: .semibold))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, dp(14))
                            .padding(.vertical, dp(10))
                            .frame(minWidth: 44, minHeight: 44)
                            .background(Color.black.opacity(0.68), in: Capsule())
                    }
                }
                .padding(.bottom, dp(28))
                .padding(.horizontal, dp(20))
            }
        }
        .animation(HQMotion.swiftUI(.snappy), value: toastMessage)
    }
    #endif

    private func fallbackView(symbol: String, tint: Color, title: String, message: String,
                              showOpenSettings: Bool, showRetry: Bool) -> some View {
        ScrollView {
            VStack(spacing: dp(20)) {
                Image(systemName: symbol)
                    .font(Font.hqSystem(size: 52, weight: .semibold))
                    .foregroundStyle(tint)
                    .padding(.top, dp(28))
                    .accessibilityHidden(true)

                VStack(spacing: dp(8)) {
                    Text(title)
                        .font(Font.hq(.title2, weight: .bold))
                        .foregroundStyle(Color.hqLabel)
                        .multilineTextAlignment(.center)
                    Text(message)
                        .font(Font.hq(.subheadline))
                        .foregroundStyle(Color.hqLabel2)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, dp(24))

                if let toastMessage {
                    HStack(spacing: dp(8)) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Color.hqOrange)
                            .accessibilityHidden(true)
                        Text(toastMessage)
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqLabel2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(dp(12))
                    .background(
                        RoundedRectangle(cornerRadius: HQShape.radius(12, .card), style: .continuous)
                            .fill(Color(uiColor: HQPalette.card))
                    )
                    .padding(.horizontal, dp(24))
                }

                VStack(spacing: dp(12)) {
                    if showOpenSettings {
                        Button {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        } label: {
                            Label("Open Settings", systemImage: "gear")
                                .font(Font.hq(.headline))
                                .frame(maxWidth: .infinity)
                        }
                        .hqGlassProminentButtonStyle()
                        .tint(Color.hqTint)
                        .controlSize(.large)
                    }

                    if isDecodingPhoto { ProgressView("Reading QR code…") }
                    Button { choosingFile = true } label: {
                        Label(DeviceWord.isMac ? "Choose Image from Finder" : "Choose Image from Files", systemImage: "folder")
                            .font(Font.hq(.headline))
                            .frame(maxWidth: .infinity)
                    }
                    .hqGlassButtonStyle()
                    .controlSize(.large)
                    .disabled(isDecodingPhoto)
                    .accessibilityIdentifier("openclaw-qr-choose-file")

                    PhotosPicker(selection: $selectedPhoto, matching: .images) {
                        Label("Choose QR from Photos", systemImage: "photo.on.rectangle")
                            .frame(maxWidth: .infinity)
                    }
                    .font(Font.hq(.headline))
                    .hqGlassButtonStyle()
                    .controlSize(.large)
                    .disabled(isDecodingPhoto)
                    .accessibilityIdentifier("openclaw-qr-choose-photo")

                    Button {
                        finish(onPasteCode)
                    } label: {
                        Label("Paste Setup Code", systemImage: "doc.on.clipboard")
                            .font(Font.hq(.headline))
                            .frame(maxWidth: .infinity)
                    }
                    .hqGlassButtonStyle()
                    .controlSize(.large)
                    .accessibilityIdentifier("openclaw-qr-paste-fallback")

                    if showRetry {
                        Button("Try Camera Again") {
                            Task { await evaluateAvailability(requestPermissionIfNeeded: true) }
                        }
                        .font(Font.hq(.subheadline, weight: .medium))
                        .foregroundStyle(Color.hqTintText)
                        .padding(.top, dp(4))
                    }
                }
                .padding(.horizontal, dp(24))
            }
            .padding(.bottom, dp(32))
        }
        .background(Color.hqPage.ignoresSafeArea())
    }

    private func evaluateAvailability(requestPermissionIfNeeded: Bool) async {
        #if targetEnvironment(macCatalyst)
        availability = .unavailable("Choose a screenshot of your OpenClaw QR code from Finder or Photos, or paste the setup code.")
        #else
        guard DataScannerViewController.isSupported else {
            availability = .unavailable("Live camera QR scanning isn’t supported on this device. Choose a QR image from Photos or paste a setup code instead.")
            return
        }
        var status = AVCaptureDevice.authorizationStatus(for: .video)
        if status == .notDetermined, requestPermissionIfNeeded {
            _ = await AVCaptureDevice.requestAccess(for: .video)
            status = AVCaptureDevice.authorizationStatus(for: .video)
        }
        switch status {
        case .authorized:
            if DataScannerViewController.isAvailable {
                availability = .ready
            } else {
                availability = .unavailable("Camera scanning is temporarily unavailable. Choose a QR image from Photos or paste a setup code.")
            }
        case .denied, .notDetermined:
            availability = .cameraDenied
        case .restricted:
            availability = .cameraRestricted
        @unknown default:
            availability = .unavailable("Camera access is unavailable on this device.")
        }
        #endif
    }

    private func finish(_ action: () -> Void) {
        guard !finished else { return }
        finished = true
        torchEnabled = false
        qrImage = nil
        action()
    }

    private func decode(_ source: QRImage) async {
        let result: Result<OpenClawSetupLink, OpenClawSetupCodeError>
        switch source {
        case .photo(let item):
            let data = try? await item.loadTransferable(type: Data.self)
            guard !Task.isCancelled else { return }
            result = await Task.detached(priority: .userInitiated) {
                data.map(OpenClawSetupCode.decodeImage) ?? .failure(.unreadableImage)
            }.value
        case .file(let url):
            result = await Task.detached(priority: .userInitiated) {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
                    return Result<OpenClawSetupLink, OpenClawSetupCodeError>.failure(.unreadableImage)
                }
                return OpenClawSetupCode.decodeImage(data)
            }.value
        }
        guard !Task.isCancelled, !finished, qrImage == source else { return }
        qrImage = nil
        switch result {
        case .success(let link):
            Haptics.play(.success)
            finish { onSetupLink(link) }
        case .failure(let error):
            showToast(error.userMessage)
            Haptics.play(.error)
        }
    }

    private func showToast(_ message: String) {
        HQAnnounce.say(message, priority: .high, coalesce: true)
        toastMessage = message
        toastDismissTask?.cancel()
        toastDismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            toastMessage = nil
        }
    }

    private static var cameraScannerSupported: Bool {
        #if targetEnvironment(macCatalyst)
        false
        #else
        DataScannerViewController.isSupported
        #endif
    }

    private static var deviceHasTorch: Bool {
        AVCaptureDevice.default(for: .video)?.hasTorch == true
    }
}

#if !targetEnvironment(macCatalyst)
private struct OpenClawDataScannerRepresentable: UIViewControllerRepresentable {
    @Binding var torchEnabled: Bool
    let onSetupLink: (OpenClawSetupLink) -> Void
    let onInvalidPayload: (String) -> Void
    let onUnavailable: (String) -> Void

    func makeUIViewController(context: Context) -> OpenClawDataScannerContainer {
        OpenClawDataScannerContainer(
            delegate: context.coordinator,
            onStartError: { message in context.coordinator.reportUnavailable(message) }
        )
    }

    func updateUIViewController(_ uiViewController: OpenClawDataScannerContainer, context _: Context) {
        uiViewController.setTorchEnabled(torchEnabled)
    }

    static func dismantleUIViewController(_ uiViewController: OpenClawDataScannerContainer, coordinator _: Coordinator) {
        uiViewController.stopScanningAndDisableTorch()
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let parent: OpenClawDataScannerRepresentable
        private var handled = false
        private var reportedUnavailable = false
        private var lastInvalidAt: Date = .distantPast

        init(parent: OpenClawDataScannerRepresentable) { self.parent = parent }

        func reportUnavailable(_ message: String) {
            guard !reportedUnavailable else { return }
            reportedUnavailable = true
            parent.onUnavailable(message)
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems _: [RecognizedItem]) {
            guard !handled else { return }
            var rejected: OpenClawSetupCodeError?
            for item in items {
                guard case .barcode(let barcode) = item, let payload = barcode.payloadStringValue else { continue }
                switch OpenClawSetupCode.parse(payload) {
                case .success(let link):
                    handled = true
                    dataScanner.stopScanning()
                    Haptics.play(.success)
                    parent.onSetupLink(link)
                    return
                case .failure(let error):
                    if rejected == nil || error == .insecureWebSocketURL { rejected = error }
                }
            }
            if let rejected {
                let now = Date()
                guard now.timeIntervalSince(lastInvalidAt) >= 2.0 else { return }
                lastInvalidAt = now
                Haptics.play(.error)
                parent.onInvalidPayload(rejected.userMessage)
            }
        }

        func dataScanner(_: DataScannerViewController, didRemove _: [RecognizedItem], allItems _: [RecognizedItem]) {}

        func dataScanner(_: DataScannerViewController, becameUnavailableWithError _: DataScannerViewController.ScanningUnavailable) {
            reportUnavailable("Camera became unavailable on this device.")
        }
    }
}

@MainActor
private final class OpenClawDataScannerContainer: UIViewController {
    private let scanner: DataScannerViewController
    private let onStartError: (String) -> Void
    private var hasStarted = false

    init(delegate: DataScannerViewControllerDelegate, onStartError: @escaping (String) -> Void) {
        scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], isHighlightingEnabled: true)
        self.onStartError = onStartError
        super.init(nibName: nil, bundle: nil)
        scanner.delegate = delegate
    }

    @available(*, unavailable) required init?(coder _: NSCoder) { fatalError("not from a storyboard") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        addChild(scanner)
        scanner.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scanner.view)
        NSLayoutConstraint.activate([
            scanner.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scanner.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scanner.view.topAnchor.constraint(equalTo: view.topAnchor),
            scanner.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        scanner.didMove(toParent: self)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !hasStarted else { return }
        do {
            try scanner.startScanning()
            hasStarted = true
        } catch {
            onStartError("Couldn’t start the QR scanner. Choose a QR image from Photos or paste a setup code.")
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopScanningAndDisableTorch()
    }

    func stopScanningAndDisableTorch() {
        if hasStarted {
            scanner.stopScanning()
            hasStarted = false
        }
        setTorchEnabled(false)
    }

    func setTorchEnabled(_ enabled: Bool) {
        guard let device = AVCaptureDevice.default(for: .video), device.hasTorch, device.isTorchAvailable else { return }
        let mode: AVCaptureDevice.TorchMode = enabled ? .on : .off
        guard device.torchMode != mode else { return }
        do {
            try device.lockForConfiguration()
            device.torchMode = mode
            device.unlockForConfiguration()
        } catch {}
    }
}
#endif
