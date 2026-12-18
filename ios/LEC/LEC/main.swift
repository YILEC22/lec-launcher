import UIKit

// Plan A entry (docs/TITLE_SCREEN_PLAN.md): Rust/winit must own main and
// the only event loop, because winit's iOS run_app calls
// UIApplicationMain itself, never returns, and panics if UIKit already
// started. So there is no @main AppDelegate: this entry does pre-launch
// preparation, hands the callback table to lec_app_main, and only starts
// UIKit itself when the bridge returns before the loop: engine not
// embedded (shell-only build) or engine failed before the loop (reason
// recorded in home/lec-last-error.txt, shown on the launcher home;
// restart the app to retry). In an engine build lec_app_main never
// returns on success and the fallback below is unreachable.
//
// Pre-launch preparation (docs/ENGINE_FULL_START.md):
// - Launch mode: LaunchPlan picks the resources root (complete picked
//   folder -> full start; complete on-device assembly -> full;
//   downloaded title subset / incomplete pick -> title-only). The
//   bridge re-checks the root and decides authoritatively, logging
//   the effective mode and anything missing for full start.
// - Offline card: name + slim go through the bridge config tail.
// - Settings: translated into game/options.txt + horizon-touch.json
//   before the engine reads them; mapping lines go to the boot log.
// Picking/importing/assembling mid-run takes effect next launch --
// one engine start per process is the contract.
//
// The call is behind LEC_BRIDGE_LINKED: ci/build-ios-shell.sh links
// liblec_bridge.a and defines it (the CI smoke build), while a plain
// Xcode build without the Rust library compiles exactly the fallback
// path.

#if LEC_BRIDGE_LINKED
let shellCallbacks = ShellCallbacks()
var callbackTable = shellCallbacks.makeTable()

// Sandbox locations injected into the engine; it must not guess
// desktop-style home directories.
let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
let gameDir = documents.appendingPathComponent("game", isDirectory: true)
let homeDir = documents.appendingPathComponent("home", isDirectory: true)
try? FileManager.default.createDirectory(at: gameDir, withIntermediateDirectories: true)
try? FileManager.default.createDirectory(at: homeDir, withIntermediateDirectories: true)

// Resolve the saved resources bookmark, if any. Access is started
// here and held for the process; the bridge retains it again on its
// side while the engine reads. A stale/unresolvable bookmark means
// the plan falls through to assembly/download/placeholder, honestly,
// not a crash.
var bookmarkURL: URL?
if let data = UserDefaults.standard.data(forKey: ShellCallbacks.bookmarkKey) {
    var isStale = false
    if let url = try? URL(
        resolvingBookmarkData: data, options: [],
        relativeTo: nil, bookmarkDataIsStale: &isStale)
    {
        // Don't gate on startAccessing: it returns false for a
        // folder inside our own container (no security scope
        // needed), which used to discard a recognized complete
        // root. Hold access when granted; LaunchPlan also scans
        // Documents directly, so this is only a fallback.
        _ = url.startAccessingSecurityScopedResource()
        bookmarkURL = url
    }
}
let plan = LaunchPlan.resolve(bookmark: bookmarkURL)
LaunchPlan.launchedPlan = plan
let resourcesPath = plan.root?.path

// Offline character card + launcher settings, applied before the
// engine starts so its first options/touch read sees them.
let profile = OfflineProfile.loadOrCreate()
let settingsLines = LECSettings.load().applyToEngine(gameDir: gameDir)
BootLog.append(homeDir: homeDir, lines: [
    "shell launch plan: \(plan.summary)",
    "shell offline card: name=\(profile.name) slim=\(profile.slim)",
] + settingsLines)

let bridgeStatus: Int32 = gameDir.path.withCString { gamePath in
    homeDir.path.withCString { homePath in
        profile.name.withCString { playerName in
            // withCString on an Optional path: nil stays nil (zero-asset).
            let call: (UnsafePointer<CChar>?) -> Int32 = { resources in
                var config = lec_launch_config(
                    struct_size: UInt32(MemoryLayout<lec_launch_config>.size),
                    resources_dir: resources,
                    game_dir: gamePath,
                    home_dir: homePath,
                    title_only: plan.titleOnly ? 1 : 0,
                    player_name: playerName,
                    player_slim: profile.slim ? 1 : 0)
                return lec_app_main(&callbackTable, &config)
            }
            if let resourcesPath {
                return resourcesPath.withCString { call($0) }
            }
            return call(nil)
        }
    }
}
_ = bookmarkURL
// Reaching here means failure before the event loop started (engine
// not embedded, or engine failed pre-loop). Fall through to the
// shell-only UIKit app: its home page shows the recorded error and
// the current launch plan instead of a black screen. Do not add a
// retry: one engine start per process is the contract.
if bridgeStatus != 2 { // 2 = engine not embedded (shell-only build)
    NSLog("LEC lec_app_main returned %d before the event loop", bridgeStatus)
}
#endif

UIApplicationMain(
    CommandLine.argc,
    CommandLine.unsafeArgv,
    nil,
    NSStringFromClass(AppDelegate.self))
