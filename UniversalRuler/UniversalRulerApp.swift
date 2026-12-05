import SwiftUI
import UIKit

/// 方向锁：默认只允许竖屏；手机尺页出现时放开横屏、消失时恢复竖屏。
/// Info.plist 里的 UISupportedInterfaceOrientations（iPhone）须同时包含
/// Portrait、LandscapeLeft、LandscapeRight，否则这里放开也没有用。
/// 构建 11 修：旧版只用 UIDevice.setValue("orientation") + 
/// attemptRotationToDeviceOrientation，在 iOS 16+ 上经常转不过去——
/// 手机尺页实际还停在竖屏，用户把手机横过来拿，竖尺跟着横过来，
/// 刻度就朝下了。iOS 16+ 的正途是 UIWindowScene.requestGeometryUpdate，
/// 拿不到 windowScene 时才回退到旧办法。另修一个旧 bug：setValue 要的
/// 是 UIDeviceOrientation 的值，而旧代码直接传了 UIInterfaceOrientation
/// 的 rawValue——两者横屏左右正好是反的（UI landscapeLeft=4，
/// 设备 landscapeLeft=3），回退路径里按设备方向重算。
final class OrientationLock {
    static var mask: UIInterfaceOrientationMask = .portrait

    static func lock(_ newMask: UIInterfaceOrientationMask) {
        mask = newMask
        if #available(iOS 16.0, *) {
            if let scene = foregroundWindowScene() {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: newMask)) { _ in
                    forceDeviceOrientation(newMask)
                }
                return
            }
        }
        forceDeviceOrientation(newMask)
    }

    @available(iOS 16.0, *)
    private static func foregroundWindowScene() -> UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    }

    private static func forceDeviceOrientation(_ newMask: UIInterfaceOrientationMask) {
        let deviceOrientation: UIDeviceOrientation
        if newMask == .portrait {
            deviceOrientation = .portrait
        } else if newMask.contains(.landscapeLeft) {
            deviceOrientation = .landscapeLeft
        } else {
            deviceOrientation = .landscapeRight
        }
        UIDevice.current.setValue(deviceOrientation.rawValue, forKey: "orientation")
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
