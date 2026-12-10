import AVFoundation
import Testing
import UIKit
@testable import HermesHQNative

@MainActor struct CameraPreferencesTests {
    private func isolated(_ test: @MainActor (UserDefaults) throws -> Void) throws {
        let suite = "camera-preferences-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try test(defaults)
    }

    @Test func cameraSettingsAppearOnlyOnPhone() {
        #expect(ChatSettingsPage.showsCameraSection(idiom: .phone))
        for idiom: UIUserInterfaceIdiom in [.pad, .mac, .unspecified, .tv, .carPlay, .vision] {
            #expect(!ChatSettingsPage.showsCameraSection(idiom: idiom))
        }
    }

    @Test func defaultOff() throws {
        try isolated { defaults in
            #expect(!defaults.bool(forKey: CameraPreferences.rememberFlashKey))
            #expect(CameraPreferences.openingFlash(in: defaults) == .auto)
            CameraPreferences.remember(.on, in: defaults)
            #expect(defaults.object(forKey: CameraPreferences.flashKey) == nil)
        }
    }

    @Test func enabledRestoresEveryMode() throws {
        try isolated { defaults in
            defaults.set(true, forKey: CameraPreferences.rememberFlashKey)
            for mode in InlineCameraLogic.FlashMode.allCases {
                CameraPreferences.remember(mode, in: defaults)
                #expect(CameraPreferences.openingFlash(in: defaults) == mode)
            }
            defaults.set(99, forKey: CameraPreferences.flashKey)
            #expect(CameraPreferences.openingFlash(in: defaults) == .auto)
        }
    }

    @Test func disabledIgnoresButPreservesSavedChoice() throws {
        try isolated { defaults in
            defaults.set(true, forKey: CameraPreferences.rememberFlashKey)
            CameraPreferences.remember(.off, in: defaults)
            defaults.set(false, forKey: CameraPreferences.rememberFlashKey)
            #expect(CameraPreferences.openingFlash(in: defaults) == .auto)
            CameraPreferences.remember(.on, in: defaults)
            defaults.set(true, forKey: CameraPreferences.rememberFlashKey)
            #expect(CameraPreferences.openingFlash(in: defaults) == .off)
        }
    }

    @Test func fullCameraAndCaptureMappings() {
        #expect(InlineCameraLogic.FlashMode.auto.pickerFlashMode == .auto)
        #expect(InlineCameraLogic.FlashMode.on.pickerFlashMode == .on)
        #expect(InlineCameraLogic.FlashMode.off.pickerFlashMode == .off)
        for mode in InlineCameraLogic.FlashMode.allCases {
            let settings = AVCapturePhotoSettings()
            settings.flashMode = mode.avFlashMode
            #expect(settings.flashMode.rawValue == mode.avFlashMode.rawValue)
        }
    }

    @Test func recreatedSheetRestoresButtonAndSavesChanges() throws {
        try isolated { defaults in
            defaults.set(true, forKey: CameraPreferences.rememberFlashKey)
            CameraPreferences.remember(.on, in: defaults)
            @MainActor func flashButton() throws -> UIButton {
                let sheet = InlineCameraSheet(onCaptured: { _ in }, onOpenFullCamera: {}, onError: { _ in }, defaults: defaults)
                sheet.loadViewIfNeeded()
                func find(_ view: UIView) -> UIButton? {
                    if view.accessibilityIdentifier == "inline-camera.flash" { return view as? UIButton }
                    return view.subviews.lazy.compactMap(find).first
                }
                // Keep the controller alive while the button invokes its target.
                let button = try #require(find(sheet.view))
                #expect(button.accessibilityValue == CameraPreferences.openingFlash(in: defaults).title)
                #expect(button.configuration?.title == CameraPreferences.openingFlash(in: defaults).title)
                button.sendActions(for: .touchUpInside)
                return button
            }
            _ = try flashButton()
            #expect(CameraPreferences.openingFlash(in: defaults) == .off)
            _ = try flashButton()
            #expect(CameraPreferences.openingFlash(in: defaults) == .auto)
        }
    }

    @Test func cameraPreferencesStayOnDevice() {
        for key in [CameraPreferences.rememberFlashKey, CameraPreferences.flashKey] {
            #expect(SyncedSettingKeys.synced(key, accountId: "demo", library: false) == nil)
            #expect(SyncedSettingKeys.synced(key, accountId: "demo", library: true) == nil)
        }
    }
}
