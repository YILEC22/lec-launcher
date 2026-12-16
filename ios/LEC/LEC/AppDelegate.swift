import UIKit

/// LEC app entry point.
///
/// Plain UIKit on purpose: the shell must own the window and lifecycle so a
/// future embedded engine can be handed a surface inside this same process,
/// and file import goes through the system document picker directly.
/// (Design note, from another developer's unverified experience: SwiftUI's
/// file importer was reported to ignore taps on "Open" in a sideloaded app;
/// the native UIDocumentPickerViewController avoids that path entirely, and
/// still needs on-device verification.)
@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = StatusViewController()
        window.makeKeyAndVisible()
        self.window = window
        return true
    }

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        .landscape
    }

    // Lifecycle hooks are wired now so the bridge contract
    // (crates/lec-bridge) has a real caller shape, but the Rust static
    // library is not linked into this target yet. Do not add fake engine
    // calls here; link the bridge first, then forward these events.
    func applicationWillResignActive(_ application: UIApplication) {}
    func applicationDidEnterBackground(_ application: UIApplication) {}
    func applicationWillEnterForeground(_ application: UIApplication) {}
    func applicationDidBecomeActive(_ application: UIApplication) {}
    func applicationDidReceiveMemoryWarning(_ application: UIApplication) {}
    func applicationWillTerminate(_ application: UIApplication) {}
}
