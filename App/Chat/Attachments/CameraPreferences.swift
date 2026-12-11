import Foundation
import UIKit

/// Local camera hardware preference: deliberately not registered in SyncedSettingKeys.
nonisolated enum CameraPreferences {
    static let rememberFlashKey = "hqn.camera.rememberFlash"
    static let flashKey = "hqn.camera.flash"

    static func openingFlash(in defaults: UserDefaults = .standard) -> InlineCameraLogic.FlashMode {
        guard defaults.bool(forKey: rememberFlashKey) else { return .auto }
        return (defaults.object(forKey: flashKey) as? Int)
            .flatMap(InlineCameraLogic.FlashMode.init(rawValue:)) ?? .auto
    }

    static func remember(_ flash: InlineCameraLogic.FlashMode, in defaults: UserDefaults = .standard) {
        guard defaults.bool(forKey: rememberFlashKey) else { return }
        defaults.set(flash.rawValue, forKey: flashKey)
    }
}

extension InlineCameraLogic.FlashMode {
    nonisolated var pickerFlashMode: UIImagePickerController.CameraFlashMode {
        switch self {
        case .auto: .auto
        case .on: .on
        case .off: .off
        }
    }
}
