import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// 全局默认支持方向；页面内通过 OrientationHelper 动态调整
    static var orientationLock: UIInterfaceOrientationMask = .portrait

    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        return AppDelegate.orientationLock
    }
}
