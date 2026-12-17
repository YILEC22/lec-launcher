import UIKit

// Plan A entry (docs/TITLE_SCREEN_PLAN.md): Rust/winit must own main and
// the only event loop, because winit's iOS run_app calls
// UIApplicationMain itself, never returns, and panics if UIKit already
// started. So there is no @main AppDelegate: this entry does pre-launch
// preparation, hands the callback table to lec_app_main, and only starts
// UIKit itself when the bridge reports the engine is not embedded yet
// (shell-only fallback). Once the engine is embedded, lec_app_main never
// returns on success and the fallback below is unreachable.
//
// The bridge static library is not linked into this target yet, so the
// call is behind LEC_BRIDGE_LINKED. Linking liblec_bridge.a plus that
// compilation condition is the smoke-test step; until then CI compiles
// exactly the fallback path.

#if LEC_BRIDGE_LINKED
let shellCallbacks = ShellCallbacks()
var callbackTable = shellCallbacks.makeTable()

// Sandbox locations injected into the engine; it must not guess
// desktop-style home directories. Resources stay user-provided and are
// asked for through the picker callback, so resources_dir starts nil.
let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
let gameDir = documents.appendingPathComponent("game", isDirectory: true)
let homeDir = documents.appendingPathComponent("home", isDirectory: true)
try? FileManager.default.createDirectory(at: gameDir, withIntermediateDirectories: true)
try? FileManager.default.createDirectory(at: homeDir, withIntermediateDirectories: true)

let bridgeStatus: Int32 = gameDir.path.withCString { gamePath in
    homeDir.path.withCString { homePath in
        var config = lec_launch_config(
            struct_size: UInt32(MemoryLayout<lec_launch_config>.size),
            resources_dir: nil,
            game_dir: gamePath,
            home_dir: homePath,
            title_only: 1)
        return lec_app_main(&callbackTable, &config)
    }
}
// Reaching here means failure before the event loop started (today:
// engine not embedded). Fall through to the shell-only UIKit app, which
// shows that state honestly. Do not add a retry: one engine start per
// process is the contract.
_ = bridgeStatus
#endif

UIApplicationMain(
    CommandLine.argc,
    CommandLine.unsafeArgv,
    nil,
    NSStringFromClass(AppDelegate.self))
