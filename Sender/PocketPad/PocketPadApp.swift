import SwiftUI
import UIKit

@main
struct PocketPadApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
                .preferredColorScheme(.dark)
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// Updated by `OrientationController` whenever the 屏幕方向 setting changes.
    /// Default: auto rotate (portrait + both landscape orientations).
    static var orientationLock: UIInterfaceOrientationMask = .allButUpsideDown

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        AppDelegate.orientationLock
    }
}

/// Applies the 屏幕方向 setting (0 自动旋转 / 1 竖屏 / 2 横屏操作模式) to the running scene.
enum OrientationController {
    static func mask(for mode: Int) -> UIInterfaceOrientationMask {
        switch mode {
        case 1: return .portrait
        case 2: return .landscape
        default: return .allButUpsideDown
        }
    }

    static func apply(mode: Int) {
        let mask = mask(for: mode)
        AppDelegate.orientationLock = mask
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }
        for window in scene.windows {
            window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        }
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        if #available(iOS 16.0, *) {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { error in
                print("[orientation] geometry update failed: \(error.localizedDescription)")
            }
        }
    }
}
