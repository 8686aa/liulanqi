import UIKit

/// 屏幕方向控制辅助
enum OrientationHelper {
    /// 放开全部方向（页面 2 允许横屏）
    static func allowAllOrientations() {
        setOrientations(.allButUpsideDown)
    }

    /// 锁定竖屏（页面 1 保持竖屏）
    static func lockPortrait() {
        setOrientations(.portrait)
    }

    private static func setOrientations(_ mask: UIInterfaceOrientationMask) {
        AppDelegate.orientationLock = mask
        guard let scene = activeScene else { return }

        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask))

        if let root = scene.keyWindow?.rootViewController {
            root.setNeedsUpdateOfSupportedInterfaceOrientations()
        }
        UIViewController.attemptRotationToDeviceOrientation()
    }

    private static var activeScene: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
    }
}

extension UIWindowScene {
    var keyWindow: UIWindow? {
        windows.first(where: { $0.isKeyWindow }) ?? windows.first
    }
}
