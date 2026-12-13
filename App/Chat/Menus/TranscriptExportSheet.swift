import UIKit

/// File exports use the same native activity sheet as Share Chat and file previews.
enum TranscriptExportSheet {
    @discardableResult
    static func present(_ file: URL, from screen: UIViewController, sourceItem: UIBarButtonItem? = nil) -> Bool {
        guard let host = MenusSheet.top(screen), host.viewIfLoaded?.window != nil,
              !host.isBeingDismissed, !(host is UIActivityViewController) else { return false }
        screen.view.endEditing(true)
        let share = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        if let sourceItem {
            share.popoverPresentationController?.sourceItem = sourceItem
        } else {
            share.popoverPresentationController?.sourceView = host.view
            share.popoverPresentationController?.sourceRect = CGRect(x: host.view.bounds.midX, y: host.view.bounds.maxY - 1, width: 1, height: 1)
        }
        share.completionWithItemsHandler = { _, _, _, _ in
            TranscriptExportRequest.removeStagedFile(file)
        }
        host.present(share, animated: true)
        return true
    }
}
