import SwiftUI
@preconcurrency import PhotosUI

/// An out-of-process, single-row Photos picker. The system owns the numbered selection
/// badges and VoiceOver selection announcements, without requesting library authorization.
struct ComposerRecentPhotosView: UIViewControllerRepresentable {
    let limit: Int
    let onSelectionChange: ([String], [NSItemProvider]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(limit: limit, onSelectionChange: onSelectionChange) }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        let picker = PHPickerViewController(configuration: Self.configuration(limit: limit))
        picker.delegate = context.coordinator
        return picker
    }

    static func configuration(limit: Int) -> PHPickerConfiguration {
        // Specifying the library supplies identifiers without fetching assets ourselves.
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.mode = .compact
        configuration.selection = .continuousAndOrdered
        configuration.selectionLimit = max(1, limit) // zero means unlimited, not disabled
        configuration.filter = .any(of: [.images, .videos])
        configuration.preferredAssetRepresentationMode = .current
        configuration.edgesWithoutContentMargins = .all
        configuration.disabledCapabilities = [.search, .collectionNavigation, .stagingArea, .selectionActions]
        return configuration
    }

    func updateUIViewController(_ picker: PHPickerViewController, context: Context) {
        context.coordinator.onSelectionChange = onSelectionChange
    }

    @MainActor final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        var onSelectionChange: ([String], [NSItemProvider]) -> Void
        private var selection: PhotoSelection

        init(limit: Int, onSelectionChange: @escaping ([String], [NSItemProvider]) -> Void) {
            selection = PhotoSelection(remaining: limit)
            self.onSelectionChange = onSelectionChange
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            selection.reconcile(results.compactMap(\.assetIdentifier))
            let providers = selection.identifiers.compactMap { identifier in
                results.first { $0.assetIdentifier == identifier }?.itemProvider
            }
            onSelectionChange(selection.identifiers, providers)
        }
    }
}
