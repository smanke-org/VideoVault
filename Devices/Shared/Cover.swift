import UIKit

/// Hides the app before the system takes the picture it shows in the app switcher and keeps on disk.
@MainActor enum Cover {
    private static var window: UIWindow?
    static func install() {
        let c = NotificationCenter.default
        c.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { _ in MainActor.assumeIsolated {
            guard window == nil, let s = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
            let w = UIWindow(windowScene: s), v = UIViewController(); v.view.backgroundColor = .black
            let i = UIImageView(image: UIImage(systemName: "lock.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 60))); i.tintColor = .gray; i.center = CGPoint(x: s.effectiveGeometry.coordinateSpace.bounds.midX, y: s.effectiveGeometry.coordinateSpace.bounds.midY); v.view.addSubview(i)
            w.rootViewController = v; w.windowLevel = .alert + 1; w.isHidden = false; w.layoutIfNeeded(); CATransaction.flush(); window = w
        } }
        c.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { _ in MainActor.assumeIsolated { window?.isHidden = true; window = nil } }
    }
}
