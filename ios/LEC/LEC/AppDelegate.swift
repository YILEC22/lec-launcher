import UIKit

/// Shell-only fallback app delegate.
///
/// Plan A (docs/TITLE_SCREEN_PLAN.md): Rust/winit owns main and the event
/// loop, so there is deliberately no @main here. main.swift hands control
/// to lec_app_main first; this delegate only runs while the engine is not
/// embedded yet, showing the honest status screen. File import goes
/// through the system document picker directly. (Design note, from
/// another developer's unverified experience: SwiftUI's file importer was
/// reported to ignore taps on "Open" in a sideloaded app; the native
/// UIDocumentPickerViewController avoids that path entirely, and still
/// needs on-device verification.)
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = LauncherViewController(onEnter: nil)
        window.makeKeyAndVisible()
        self.window = window
        return true
    }

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        // Launcher shell is portrait-locked (user requirement
        // 2026-12-17); the engine window locks landscape itself
        // via winit ValidOrientations::Landscape (patch 0007).
        // Info.plist must list both, or iOS would forbid one side.
        .portrait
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
