import UIKit

extension Notification.Name {
    static let deviceDidShake = Notification.Name("folio.deviceDidShake")
}

/// Lets any SwiftUI view react to a shake gesture (used for "undo").
extension UIWindow {
    open override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        super.motionEnded(motion, with: event)
        if motion == .motionShake {
            NotificationCenter.default.post(name: .deviceDidShake, object: nil)
        }
    }
}
