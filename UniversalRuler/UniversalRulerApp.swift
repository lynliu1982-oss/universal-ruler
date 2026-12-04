import SwiftUI
import UIKit

/// 方向锁：默认只允许竖屏；手机尺页出现时放开横屏、消失时恢复竖屏。
/// Info.plist 里的 UISupportedInterfaceOrientations（iPhone）须同时包含
/// Portrait、LandscapeLeft、LandscapeRight，否则这里放开也没有用。
final class OrientationLock {
    static var mask: UIInterfaceOrientationMask = .portrait

    static func lock(_ newMask: UIInterfaceOrientationMask) {
        mask = newMask
        let orientation: UIInterfaceOrientation =
            newMask == .portrait ? .portrait : .landscapeLeft
        UIDevice.current.setValue(orientation.rawValue, forKey: "orientation")
        UIViewController.attemptRotationToDeviceOrientation()
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        OrientationLock.mask
    }
}

@main
struct UniversalRulerApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
