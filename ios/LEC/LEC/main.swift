import UIKit

// Plan A entry (docs/TITLE_SCREEN_PLAN.md): Rust/winit must own main and
// the only event loop, because winit's iOS run_app calls
// UIApplicationMain itself, never returns, and panics if UIKit already
// started. So there is no @main AppDelegate: this entry does pre-launch
// preparation, hands the callback table to lec_app_main, and only starts
// UIKit itself when the bridge returns before the loop: engine not
// embedded (shell-only build) or engine failed before the loop (error
// already reported via callback; the shell page is terminal, restart
// the app). In an engine build lec_app_main never returns on success
// and the fallback below is unreachable.
//
// The call is behind LEC_BRIDGE_LINKED: ci/build-ios-shell.sh links
// liblec_bridge.a and defines it (the CI smoke build), while a plain
// Xcode build without the Rust library compiles exactly the fallback
// path.

#if LEC_BRIDGE_LINKED
let shellCallbacks = ShellCallbacks()
var callbackTable = shellCallbacks.makeTable()

// Sandbox locations injected into the engine; it must not guess
// desktop-style home directories. Resources are user-provided: if the
// launcher saved a folder bookmark on a previous run, resolve it now
// (before the engine starts, so its loader reads that root) and pass
// it in. Picking a folder mid-run therefore takes effect on the next
// launch -- one engine start per process is the contract.
let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
let gameDir = documents.appendingPathComponent("game", isDirectory: true)
let homeDir = documents.appendingPathComponent("home", isDirectory: true)
try? FileManager.default.createDirectory(at: gameDir, withIntermediateDirectories: true)
try? FileManager.default.createDirectory(at: homeDir, withIntermediateDirectories: true)

// Resolve the saved resources bookmark, if any. Access is started
// here and held for the process; the bridge retains it again on its
// side while the engine reads. A stale/unresolvable bookmark means
// zero-asset placeholder, honestly, not a crash.
var retainedResourcesURL: URL?
if let data = UserDefaults.standard.data(forKey: ShellCallbacks.bookmarkKey) {
    var isStale = false
    if let url = try? URL(
        resolvingBookmarkData: data, options: [],
        relativeTo: nil, bookmarkDataIsStale: &isStale),
        url.startAccessingSecurityScopedResource()
    {
        retainedResourcesURL = ResourceRoot.detect(under: url)
    }
}
// Downloaded resources (ownership-verified, domestic mirror) are
// the fallback root when no folder was picked.
if retainedResourcesURL == nil {
    let downloaded = ResourceDownloader.downloadedRoot()
    if ResourceRoot.check(downloaded).missing.isEmpty {
        retainedResourcesURL = downloaded
    }
}
let resourcesPath = retainedResourcesURL?.path

let bridgeStatus: Int32 = gameDir.path.withCString { gamePath in
    homeDir.path.withCString { homePath in
        // withCString on an Optional path: nil stays nil (zero-asset).
        let call: (UnsafePointer<CChar>?) -> Int32 = { resources in
            var config = lec_launch_config(
                struct_size: UInt32(MemoryLayout<lec_launch_config>.size),
                resources_dir: resources,
                game_dir: gamePath,
                home_dir: homePath,
                title_only: 1)
            return lec_app_main(&callbackTable, &config)
        }
        if let resourcesPath {
            return resourcesPath.withCString { call($0) }
        }
        return call(nil)
    }
}
_ = retainedResourcesURL
// Reaching here means failure before the event loop started (engine
// not embedded, or engine failed pre-loop). Fall through to the
// shell-only UIKit app, which shows that state honestly. Do not add a
// retry: one engine start per process is the contract.
_ = bridgeStatus
#endif

UIApplicationMain(
    CommandLine.argc,
    CommandLine.unsafeArgv,
    nil,
    NSStringFromClass(AppDelegate.self))
