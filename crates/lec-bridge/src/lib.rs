//! LEC bridge: the self-written C ABI between the iOS shell (Swift/UIKit)
//! and the engine that will later be embedded in the same process.
//!
//! Two build shapes. Without the `engine` feature (shell-only smoke,
//! host tests) `lec_app_main` validates the contract and returns
//! [`status::ENGINE_NOT_EMBEDDED`] *before* any `UIApplicationMain` has
//! run, so the Swift entry can fall back to the shell-only UIKit app.
//! With `engine` (ci/build-engine-app.sh) that return is gone:
//! `lec_app_main` hands the injected paths to the patched Horizon
//! engine core (`horizon_game::run_client`) and never returns on
//! success. The mode is decided here, authoritatively: a complete
//! prepared resources root (manifest schema 7 + computed tables +
//! font + `data/`, see [`prepared`]) starts full (`title_only =
//! false`, world entry open); anything else falls back to title-only
//! and the boot log names what is missing, so a half-prepared root
//! never dies pre-loop on the manifest gate. The shell's own判定
//! (Swift `LaunchPlan`) is the UI prediction of the same rule.
//! Linking is CI-verified; full start on a device is not yet.
//!
//! Ownership (plan A, docs/TITLE_SCREEN_PLAN.md): winit's iOS `run_app`
//! calls `UIApplicationMain` itself and never returns, and panics if UIKit
//! already started. So Rust/winit must own `main` and the only event loop;
//! the Swift entry does pre-launch preparation, hands over the callback
//! table below, and never starts UIKit first. Inside the loop a thin state
//! machine runs Shell -> Engine, or Shell/Engine -> Error; UIKit pages
//! (status screen, document picker) are windows/modals in that same run
//! loop, presented through the callbacks. Lifecycle notifications are
//! received by winit itself, so Swift does not forward them; the lifecycle
//! entry point remains only for the shell-only fallback and diagnostics.
//!
//! Contract rules:
//! - `lec_app_main` is called once, on the main thread, before
//!   `UIApplicationMain`. With an embedded engine it never returns on
//!   success; an error return means failure *before* the loop started.
//!   The engine's many `OnceLock`s mean one engine start per process:
//!   Error is terminal and tells the user to restart the app.
//! - All paths are injected by the shell (sandbox container locations for
//!   user-provided resources, writable game dir, home/logs). The engine
//!   must not guess desktop-style home directories.
//! - Resources are user-provided files only. This crate contains no
//!   download logic and no game files, and must never gain a path that
//!   fetches game files without proper account verification. The picker
//!   callback presents the system document picker; the shell keeps the
//!   security-scoped access open for as long as the engine reads.
//! - Input will arrive as semantic actions from LEC's own touch layer,
//!   not as raw desktop key/mouse events. That ABI is not designed yet.

use std::ffi::{CStr, c_char, c_int, c_void};
use std::path::Path;
use std::sync::Mutex;

/// ABI version of this header/implementation pair. Bump on any breaking
/// change to the C surface; the shell checks it at startup.
/// v2: callback table + `lec_app_main` ownership (plan A).
pub const ABI_VERSION: u32 = 2;

pub mod touch;

pub mod status {
    use std::ffi::c_int;
    pub const OK: c_int = 0;
    pub const INVALID_ARGUMENT: c_int = 1;
    pub const ENGINE_NOT_EMBEDDED: c_int = 2;
    pub const RESOURCES_MISSING: c_int = 3;
    pub const RESOURCES_NOT_VERIFIED: c_int = 4;
    pub const UNKNOWN_LIFECYCLE_EVENT: c_int = 5;
    pub const ALREADY_STARTED: c_int = 6;
    pub const WRONG_STATE: c_int = 7;
    /// Engine build only: `run_client` failed before the event loop.
    pub const ENGINE_FAILED: c_int = 8;
}

/// Thin in-loop state machine. Error is terminal for the process.
pub mod app_state {
    use std::ffi::c_int;
    /// Launcher shell is in front; engine not started yet.
    pub const SHELL: c_int = 0;
    /// Engine owns the window (title screen or beyond).
    pub const ENGINE: c_int = 1;
    /// Terminal error page; user must restart the app.
    pub const ERROR: c_int = 2;
}

pub mod lifecycle {
    use std::ffi::c_int;
    pub const WILL_RESIGN_ACTIVE: c_int = 1;
    pub const DID_ENTER_BACKGROUND: c_int = 2;
    pub const WILL_ENTER_FOREGROUND: c_int = 3;
    pub const DID_BECOME_ACTIVE: c_int = 4;
    pub const MEMORY_WARNING: c_int = 5;
    pub const WILL_TERMINATE: c_int = 6;
}

/// Shell services the Rust side may call. Every callback runs on the main
/// thread (the event-loop thread) unless noted; `context` is the opaque
/// pointer from the table and must outlive the process. Any callback may
/// be null except where `lec_app_main` validation says otherwise; a null
/// callback means "shell cannot do this" and callers must cope.
///
/// Layout is append-only within an ABI version; `struct_size` lets the
/// Rust side reject a table built against a different header.
#[repr(C)]
pub struct LecShellCallbacks {
    pub struct_size: u32,
    pub abi_version: u32,
    pub context: *mut c_void,
    /// Present the system document picker for a resources folder.
    /// Asynchronous: the result arrives via `lec_shell_provide_resources`
    /// (path) or `lec_shell_provide_resources(null)` on cancel.
    /// Returns OK if presentation was requested.
    pub present_resource_picker: Option<unsafe extern "C" fn(*mut c_void) -> c_int>,
    /// Start security-scoped access for `path` and keep it open until
    /// `release_resource_access`. The engine reads user files only while
    /// access is held. Returns OK on success.
    pub retain_resource_access: Option<unsafe extern "C" fn(*mut c_void, *const c_char) -> c_int>,
    pub release_resource_access: Option<unsafe extern "C" fn(*mut c_void)>,
    /// Show the terminal error page with a human-readable message.
    pub present_error: Option<unsafe extern "C" fn(*mut c_void, *const c_char)>,
    /// Begin a UIKit background task; returns its identifier, 0 = none.
    /// Used so a synchronous save on entering background can finish.
    pub begin_background_task: Option<unsafe extern "C" fn(*mut c_void) -> u64>,
    pub end_background_task: Option<unsafe extern "C" fn(*mut c_void, u64)>,
    /// Copy clipboard text (UTF-8, NUL-terminated) into `buffer`.
    /// Returns the byte length needed including NUL; if greater than
    /// `capacity`, nothing is written and the caller retries bigger.
    pub clipboard_read: Option<unsafe extern "C" fn(*mut c_void, *mut c_char, usize) -> usize>,
    pub clipboard_write: Option<unsafe extern "C" fn(*mut c_void, *const c_char) -> c_int>,
    /// Present the portrait launcher home page inside the engine's
    /// run loop (appended for the product shell; may be null in an
    /// older table, checked via struct_size by the caller side).
    pub present_launcher: Option<unsafe extern "C" fn(*mut c_void) -> c_int>,
    /// Engine finished loading and handed off to the game
    /// (appended 2026-12-18): the launcher home, which covers
    /// the engine window while resources load, must not sit
    /// silent about readiness. May be null.
    pub engine_ready: Option<unsafe extern "C" fn(*mut c_void)>,
}

// The table holds raw pointers; it is only ever touched on the main
// thread, and the shell guarantees `context` outlives the process.
unsafe impl Send for LecShellCallbacks {}

/// Launch configuration injected by the shell. All paths absolute UTF-8;
/// `resources_dir` may be null (shell state asks via the picker first).
///
/// Layout is append-only within ABI v2: `player_name` / `player_slim`
/// were appended for the offline character card, and a table built
/// against the older header (smaller `struct_size`, ending after
/// `title_only`) is still accepted with those fields defaulted.
#[repr(C)]
pub struct LecLaunchConfig {
    pub struct_size: u32,
    /// User-provided resources root (read-only; security-scoped).
    pub resources_dir: *const c_char,
    /// Writable game dir (saves/options/cache; engine sets it as cwd).
    pub game_dir: *const c_char,
    /// Writable home for logs/crash reports.
    pub home_dir: *const c_char,
    /// Shell's requested mode: non-zero asks for title-only. The
    /// bridge re-checks the root and decides the effective mode (a
    /// complete root starts full even if the shell asked title-only,
    /// an incomplete root never starts full); the boot log records
    /// both. Kept so the shell prediction stays visible in logs.
    pub title_only: c_int,
    /// Appended (offline card): player name, or null. Validated
    /// 3-16 chars `[A-Za-z0-9_]` here; invalid becomes `None` (the
    /// engine keeps its generated offline name) and is logged. The
    /// engine derives the offline UUID from this name; the card's
    /// stored UUID is display-only and never consumed.
    pub player_name: *const c_char,
    /// Appended (offline card): -1 unknown (UUID-default body),
    /// 0 classic/wide, 1 slim. Threaded to the default-skin model
    /// choice by patch 0013; a custom skin file is not wired.
    pub player_slim: c_int,
}

struct Bridge {
    state: c_int,
    started: bool,
    callbacks: Option<LecShellCallbacks>,
    resources_dir: Option<String>,
    home_dir: Option<String>,
    error_message: Option<String>,
}

static BRIDGE: Mutex<Bridge> = Mutex::new(Bridge {
    state: app_state::SHELL,
    started: false,
    callbacks: None,
    resources_dir: None,
    home_dir: None,
    error_message: None,
});

#[cfg(not(feature = "engine"))]
const VERSION: &CStr = c"lec-bridge 0.2.0 (engine not embedded)";
#[cfg(feature = "engine")]
const VERSION: &CStr = c"lec-bridge 0.3.0 (Horizon engine core embedded, full/title start)";

/// Returns the C ABI version. Never fails.
#[unsafe(no_mangle)]
pub extern "C" fn lec_bridge_abi_version() -> u32 {
    ABI_VERSION
}

/// Static, NUL-terminated version string. Caller must not free it.
#[unsafe(no_mangle)]
pub extern "C" fn lec_bridge_version_string() -> *const c_char {
    VERSION.as_ptr()
}

/// 1 if a real engine is embedded in this build, 0 otherwise.
#[unsafe(no_mangle)]
pub extern "C" fn lec_engine_is_embedded() -> c_int {
    cfg!(feature = "engine") as c_int
}

/// Current app state (see `app_state`). Starts at SHELL.
#[unsafe(no_mangle)]
pub extern "C" fn lec_app_state() -> c_int {
    BRIDGE.lock().map_or(app_state::ERROR, |b| b.state)
}

/// Process entry, plan A. Called once from the Swift `main` before any
/// `UIApplicationMain`, on the main thread.
///
/// Shell-only build: validates and stores the callback table and config,
/// stays in SHELL state, returns ENGINE_NOT_EMBEDDED so Swift can run the
/// shell-only UIKit fallback. Engine build: drives winit's `run_app` via
/// `run_client` and never returns on success; an error before the loop
/// moves to ERROR state, presents via callback, and returns ENGINE_FAILED
/// (Swift then falls back to the shell page; restart the app to retry,
/// one engine start per process).
///
/// # Safety
/// `callbacks` and `config` must be null or point to valid structs whose
/// string fields are null or NUL-terminated; `context` and the callback
/// functions must remain valid for the life of the process.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lec_app_main(
    callbacks: *const LecShellCallbacks,
    config: *const LecLaunchConfig,
) -> c_int {
    if callbacks.is_null() || config.is_null() {
        return status::INVALID_ARGUMENT;
    }
    // SAFETY: caller contract above.
    let (callbacks, config) = unsafe { (&*callbacks, &*config) };
    // Append-only config: the pre-card header ended after
    // `title_only`; anything at least that large is accepted and the
    // appended fields default when absent.
    let config_min = std::mem::offset_of!(LecLaunchConfig, player_name);
    if callbacks.abi_version != ABI_VERSION
        || (callbacks.struct_size as usize) < std::mem::size_of::<LecShellCallbacks>()
        || (config.struct_size as usize) < config_min
    {
        return status::INVALID_ARGUMENT;
    }
    let config_has_card = (config.struct_size as usize) >= std::mem::size_of::<LecLaunchConfig>();
    // The picker and error page are the minimum shell surface plan A
    // needs; without them the loop could neither ask for resources nor
    // report a terminal error.
    if callbacks.present_resource_picker.is_none() || callbacks.present_error.is_none() {
        return status::INVALID_ARGUMENT;
    }
    let resources_dir = match unsafe { opt_cstr(config.resources_dir) } {
        Ok(v) => v,
        Err(()) => return status::INVALID_ARGUMENT,
    };
    let game_dir = match unsafe { opt_cstr(config.game_dir) } {
        Ok(v) => v,
        Err(()) => return status::INVALID_ARGUMENT,
    };
    let home_dir = match unsafe { opt_cstr(config.home_dir) } {
        Ok(v) => v,
        Err(()) => return status::INVALID_ARGUMENT,
    };
    let title_only = config.title_only != 0;
    let player_name = if config_has_card {
        match unsafe { opt_cstr(config.player_name) } {
            Ok(v) => v,
            Err(()) => return status::INVALID_ARGUMENT,
        }
    } else {
        None
    };
    let player_slim = if config_has_card {
        match config.player_slim {
            0 => Some(false),
            1 => Some(true),
            _ => None,
        }
    } else {
        None
    };

    let Ok(mut bridge) = BRIDGE.lock() else {
        return status::WRONG_STATE;
    };
    if bridge.started {
        return status::ALREADY_STARTED;
    }
    bridge.started = true;
    bridge.state = app_state::SHELL;
    // SAFETY: table layout validated above; copying the plain-old-data
    // table (pointers + fn pointers) is the intended handover.
    bridge.callbacks = Some(unsafe { std::ptr::read(callbacks) });
    bridge.resources_dir = resources_dir.clone();
    bridge.home_dir = home_dir.clone();
    drop(bridge);

    #[cfg(not(feature = "engine"))]
    {
        let _ = (
            resources_dir,
            game_dir,
            home_dir,
            title_only,
            player_name,
            player_slim,
        );
        // Shell-only build: hand control back before UIApplicationMain
        // so the UIKit fallback can run.
        status::ENGINE_NOT_EMBEDDED
    }
    #[cfg(feature = "engine")]
    {
        run_embedded_engine(
            resources_dir,
            game_dir,
            home_dir,
            title_only,
            player_name,
            player_slim,
        )
    }
}

/// Engine build only: build the launch paths and enter the engine.
/// Never returns on success (winit owns `UIApplicationMain`); an `Err`
/// from `run_client` means failure before the loop, reported through
/// the terminal error callback.
#[cfg(feature = "engine")]
fn run_embedded_engine(
    resources_dir: Option<String>,
    game_dir: Option<String>,
    home_dir: Option<String>,
    requested_title_only: bool,
    player_name: Option<String>,
    player_slim: Option<bool>,
) -> c_int {
    use std::path::PathBuf;
    let (Some(game_dir), Some(home_dir)) = (game_dir, home_dir) else {
        return fail_before_loop("game/home directory was not injected by the shell");
    };
    let game_dir = PathBuf::from(game_dir);
    // User resources arrive via config: the shell resolves the saved
    // folder bookmark before lec_app_main, so the title loader reads
    // that root this run. No folder yet: title-only zero-asset smoke
    // runs against an empty LEC-owned directory (placeholder, no game
    // files). Picking a folder mid-run applies on the next launch.
    let resources = match resources_dir {
        Some(dir) => {
            // Keep security-scoped access open while the engine reads.
            let (retain, context) = callback_parts(|cb| (cb.retain_resource_access, cb.context));
            if let Some(retain) = retain {
                if let Ok(c_path) = std::ffi::CString::new(dir.as_str()) {
                    // SAFETY: callback contract; main thread. Failure
                    // is not fatal: the shell may already hold access
                    // on the bookmarked parent folder (nested root),
                    // and unreadable resources degrade to placeholder.
                    let _ = unsafe { retain(context, c_path.as_ptr()) };
                }
            }
            PathBuf::from(dir)
        }
        None => {
            let dir = game_dir.join("title-resources");
            if let Err(error) = std::fs::create_dir_all(&dir) {
                return fail_before_loop(&format!("could not create {}: {error}", dir.display()));
            }
            dir
        }
    };
    if let Ok(mut bridge) = BRIDGE.lock() {
        bridge.state = app_state::ENGINE;
    }
    let home = PathBuf::from(home_dir);
    touch::lec_touch_register();
    boot_log::install(&home);
    // Keep a previous run's terminal error: the launcher home
    // shows it as "last launch failed" and the shell clears it
    // when the user enters the game. Deleting it here hid the
    // reason before anyone saw it (audit 2026-12-18).
    // Effective mode, decided here (see crate docs): complete root
    // -> full start, anything else -> title-only with the missing
    // pieces named. Never hand `run_client` a full start it would
    // refuse pre-loop for a missing manifest.
    let check = prepared::check(&resources);
    let title_only = !check.is_complete();
    boot_log::line(&format!(
        "launch mode: {} (shell requested {}); resources={}",
        if title_only { "title-only" } else { "full" },
        if requested_title_only {
            "title-only"
        } else {
            "full"
        },
        resources.display()
    ));
    if title_only {
        boot_log::line(&format!(
            "full start not available, missing: {}",
            check.missing.join(", ")
        ));
    } else if let Some(version) = &check.minecraft_version {
        boot_log::line(&format!("prepared resources: Minecraft {version}"));
    }
    let player_name = match player_name {
        Some(name) if valid_player_name(&name) => {
            boot_log::line(&format!(
                "offline player: {name} (slim={})",
                match player_slim {
                    Some(true) => "yes",
                    Some(false) => "no",
                    None => "uuid-default",
                }
            ));
            Some(name)
        }
        Some(name) => {
            boot_log::line(&format!(
                "offline player name {name:?} invalid (3-16 [A-Za-z0-9_]);                  engine keeps its generated offline name"
            ));
            None
        }
        None => {
            boot_log::line("offline player: none injected; engine generated name");
            None
        }
    };
    boot_log::line("lec_app_main: entering engine on big stack");
    // Main-thread stack: device-measured 2026-12-17 — first launch died
    // with EXC_BAD_ACCESS (Stack Guard) on the main thread inside
    // loading_renderer, ~0.3s in, before any frame. The desktop entry
    // runs on a ~136 MiB guest stack; the iOS main thread gets ~1 MiB
    // and nothing enlarges it. So LEC switches this same main thread
    // (UIKit/winit still see the main thread) onto an mmap'd stack
    // before entering the engine, mirroring the shape of upstream's
    // x86_64-only stack switch with LEC's own aarch64 code.
    let launch = horizon_client::entry::ClientLaunch {
        resources,
        game_dir,
        home,
        player_name,
        // Patch 0013: offline card body type -> default-skin model.
        player_slim,
        title_only,
    };
    match big_stack::run(move || horizon_game::run_client(launch)) {
        Ok(Ok(())) => status::OK,
        Ok(Err(error)) => {
            boot_log::line(&format!("run_client failed before loop: {error}"));
            fail_before_loop(&format!("engine failed before the event loop: {error}"))
        }
        Err(error) => {
            boot_log::line(&format!("big stack unavailable: {error}"));
            fail_before_loop(&format!("could not allocate engine stack: {error}"))
        }
    }
}

/// Terminal-error file beside the boot log. `present_error` cannot
/// always show pre-loop (no presenter exists before
/// `UIApplicationMain`), so the shell's launcher home reads this
/// file in the fallback and after in-loop failures: the error page
/// is the launcher with the reason on it, never a black screen.
pub const LAST_ERROR_FILE: &str = "lec-last-error.txt";

/// Boot log + panic hook: appends stage lines to
/// `<home>/lec-boot.log` (Documents/home on device, exportable via the
/// Files app) so a first-launch death leaves evidence. Best-effort:
/// logging must never take the app down with it. Compiled in every
/// shape so `lec_app_fail` can record the last error; `install` is
/// engine-path only and `line` is a no-op before it.
#[cfg_attr(not(feature = "engine"), allow(dead_code))]
mod boot_log {
    use std::io::Write;
    use std::path::PathBuf;
    use std::sync::OnceLock;

    static LOG_PATH: OnceLock<PathBuf> = OnceLock::new();

    pub fn install(home: &std::path::Path) {
        let _ = std::fs::create_dir_all(home);
        let path = home.join("lec-boot.log");
        // The engine patch (0009) appends its stage lines
        // (resumed / renderer built / first frame) to the same file;
        // it finds it through this variable, set before the loop.
        // SAFETY: single-threaded here, before UIApplicationMain.
        unsafe { std::env::set_var("LEC_BOOT_LOG", &path) };
        let _ = LOG_PATH.set(path);
        line("boot log installed");
        let previous = std::panic::take_hook();
        std::panic::set_hook(Box::new(move |info| {
            line(&format!("panic: {info}"));
            write_last_error(&format!("engine panic: {info}"));
            previous(info);
        }));
    }

    pub fn write_last_error(message: &str) {
        let Some(path) = LOG_PATH.get() else { return };
        if let Some(home) = path.parent() {
            let _ = std::fs::write(home.join(super::LAST_ERROR_FILE), message);
        }
    }

    pub fn line(message: &str) {
        let Some(path) = LOG_PATH.get() else { return };
        if let Ok(mut file) = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(path)
        {
            let _ = writeln!(file, "{message}");
            let _ = file.flush();
        }
    }
}

/// Complete prepared-resources判定, mirrored in Swift
/// (`PreparedRoot.check` in PlayerAndTables.swift) for UI wording.
/// The bridge copy is authoritative for the launch mode. A root is
/// complete when it holds the manifest (schema 7), every computed
/// table a finished preparation has, the title font, and `data/`.
/// This is a presence/shape gate, not content verification: table
/// hashes were verified at import/assembly time, and the engine's
/// own loader remains the judge of contents (its failures land in
/// the boot log via patch 0013).
pub mod prepared {
    use std::path::Path;

    /// Manifest layout this engine reads (`horizon_prepare::SCHEMA`).
    pub const MANIFEST_SCHEMA: i64 = 7;

    /// Engine-pinned manifest data version (Minecraft 26.3); the
    /// engine hard-fails resource load on any other value.
    pub const DATA_VERSION: i64 = 5023;

    /// Worldgen bundles the generator hard-reads on world entry.
    pub const REQUIRED_WORLDGEN_BUNDLES: [&str; 10] = [
        "block_tags",
        "biomes",
        "biome_tags",
        "conditions",
        "carvers",
        "noises",
        "densities",
        "rules",
        "settings",
        "world_presets",
    ];

    /// Computed tables at the root / under `worldgen` (upstream
    /// `horizon-prepare` TABLES, 22 with `worldgen/block_flags.json`;
    /// the shell calls them "21 + block_flags").
    pub const REQUIRED_TABLES: [&str; 22] = [
        "attributes.json",
        "block-behaviours.json",
        "cached-collision.nbt",
        "command-registries.json",
        "commands.json",
        "creative-inventory.json",
        "damage-catalog.json",
        "datafix-tables.json",
        "entity-models.json",
        "entity-types.json",
        "facts.json",
        "gameplay-facts.json",
        "items.json",
        "landing-definitions.json",
        "mob-data.json",
        "model-states.json",
        "movement-properties.nbt",
        "occlusion.nbt",
        "player-float-ids.json",
        "registries.json",
        "render-definitions.json",
        "worldgen/block_flags.json",
    ];

    #[derive(Debug, Default)]
    pub struct Check {
        /// Human-readable missing pieces, empty when complete.
        pub missing: Vec<String>,
        pub minecraft_version: Option<String>,
    }

    impl Check {
        pub fn is_complete(&self) -> bool {
            self.missing.is_empty()
        }
    }

    pub fn check(root: &Path) -> Check {
        let mut missing = Vec::new();
        let mut minecraft_version = None;
        let manifest_path = root.join("horizon-resources.json");
        match std::fs::read_to_string(&manifest_path) {
            Ok(text) => {
                match json_int_field(&text, "schema") {
                    Some(MANIFEST_SCHEMA) => {}
                    Some(other) => missing.push(format!(
                        "horizon-resources.json schema={MANIFEST_SCHEMA} (found {other})"
                    )),
                    None => missing
                        .push("horizon-resources.json schema=7 (unreadable manifest)".to_string()),
                }
                match json_int_field(&text, "data_version") {
                    Some(DATA_VERSION) => {}
                    Some(other) => missing.push(format!(
                        "horizon-resources.json data_version={DATA_VERSION} (found {other})"
                    )),
                    None => missing.push(
                        "horizon-resources.json data_version=5023 (missing)".to_string(),
                    ),
                }
                minecraft_version = json_string_field(&text, "minecraft");
            }
            Err(_) => missing.push("horizon-resources.json".to_string()),
        }
        for table in REQUIRED_TABLES {
            let path = root.join(table);
            let present = std::fs::metadata(&path).is_ok_and(|m| m.is_file() && m.len() > 0);
            if !present {
                missing.push(table.to_string());
            }
        }
        // Worldgen preset layouts: either single file or folder
        // (upstream `missing_required` accepts either).
        let presets = root.join("worldgen/presets.json").is_file();
        let biome_params = std::fs::read_dir(root.join("worldgen/biome_parameters"))
            .is_ok_and(|mut entries| entries.next().is_some());
        if !presets && !biome_params {
            missing.push("worldgen/presets.json (or worldgen/biome_parameters/)".to_string());
        }
        // Engine hard requirements beyond the tables; each used
        // to pass this gate and die silently in the loader.
        let nonempty = |relative: &str| {
            std::fs::metadata(root.join(relative))
                .is_ok_and(|m| m.is_file() && m.len() > 0)
        };
        for bundle in REQUIRED_WORLDGEN_BUNDLES {
            let relative = format!("worldgen/{bundle}.json");
            if !nonempty(&relative) {
                missing.push(relative);
            }
        }
        for extra in [
            "block-tags.json",
            "assets/minecraft/font/default.json",
            "assets/minecraft/textures/colormap/grass.png",
            "assets/minecraft/textures/colormap/foliage.png",
            "assets/minecraft/textures/colormap/dry_foliage.png",
            "data/minecraft/dimension_type/overworld.json",
            "data/minecraft/dimension_type/the_nether.json",
            "data/minecraft/dimension_type/the_end.json",
        ] {
            if !nonempty(extra) {
                missing.push(extra.to_string());
            }
        }
        if !root.join("data/minecraft").is_dir() {
            missing.push("data/minecraft/".to_string());
        }
        let biome_data = std::fs::read_dir(root.join("data/minecraft/worldgen/biome"))
            .is_ok_and(|mut entries| entries.next().is_some());
        if !biome_data {
            missing.push("data/minecraft/worldgen/biome/".to_string());
        }
        // The engine's damaged-root gate rejects any empty
        // top-level .json; name it here instead.
        if let Ok(entries) = std::fs::read_dir(root) {
            for entry in entries.flatten() {
                let name = entry.file_name().to_string_lossy().into_owned();
                if name.ends_with(".json") && !nonempty(&name) {
                    missing.push(format!("{name} (empty file)"));
                }
            }
        }
        Check {
            missing,
            minecraft_version,
        }
    }

    /// First `"key": <int>` in a flat-ish JSON document. The
    /// manifest is machine-written with top-level `schema` /
    /// `minecraft`; this deliberately avoids a JSON dependency in
    /// the bridge for two fields. Not a general JSON parser.
    fn json_int_field(text: &str, key: &str) -> Option<i64> {
        let needle = format!("\"{key}\"");
        let rest = &text[text.find(&needle)? + needle.len()..];
        let rest = rest.trim_start().strip_prefix(':')?.trim_start();
        let digits: String = rest
            .chars()
            .take_while(|c| c.is_ascii_digit() || *c == '-')
            .collect();
        digits.parse().ok()
    }

    fn json_string_field(text: &str, key: &str) -> Option<String> {
        let needle = format!("\"{key}\"");
        let rest = &text[text.find(&needle)? + needle.len()..];
        let rest = rest.trim_start().strip_prefix(':')?.trim_start();
        let rest = rest.strip_prefix('"')?;
        let end = rest.find('"')?;
        Some(rest[..end].to_string())
    }
}

/// Offline player name shape (shell rule, re-checked here because
/// the name crosses the ABI): 3-16 chars, letters/digits/underscore.
pub fn valid_player_name(name: &str) -> bool {
    (3..=16).contains(&name.len()) && name.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_')
}

/// Run a closure on this same thread switched onto a large mmap'd
/// stack (aarch64 iOS). Falls back to running inline elsewhere.
#[cfg(feature = "engine")]
mod big_stack {
    /// Virtual reservation; pages commit on touch. Desktop uses
    /// ~136 MiB guest + headroom; 256 MiB covers renderer construction
    /// plus later title/game depth with margin.
    #[cfg(all(target_os = "ios", target_arch = "aarch64"))]
    const STACK_BYTES: usize = 256 * 1024 * 1024;

    pub fn run<R>(body: impl FnOnce() -> R) -> std::io::Result<R> {
        #[cfg(all(target_os = "ios", target_arch = "aarch64"))]
        {
            imp::run(body)
        }
        #[cfg(not(all(target_os = "ios", target_arch = "aarch64")))]
        {
            Ok(body())
        }
    }

    #[cfg(all(target_os = "ios", target_arch = "aarch64"))]
    mod imp {
        use super::STACK_BYTES;
        use std::ffi::c_void;

        const GUARD: usize = 64 * 1024;
        const PROT_NONE: i32 = 0;
        const PROT_READ: i32 = 1;
        const PROT_WRITE: i32 = 2;
        const MAP_PRIVATE: i32 = 0x0002;
        const MAP_ANONYMOUS: i32 = 0x1000; // Darwin value.

        unsafe extern "C" {
            fn mmap(
                addr: *mut c_void,
                len: usize,
                prot: i32,
                flags: i32,
                fd: i32,
                offset: i64,
            ) -> *mut c_void;
            fn mprotect(addr: *mut c_void, len: usize, prot: i32) -> i32;
            fn munmap(addr: *mut c_void, len: usize) -> i32;
            /// LEC assembly below: switch sp to `top`, call
            /// `enter(run)`, restore sp. `enter` must not unwind.
            fn lec_call_on_stack(top: usize, run: *mut c_void, enter: extern "C" fn(*mut c_void));
        }

        // aarch64 stack switch. x19 (callee-saved) holds the old sp
        // across the call; x29/x30 and x19/x20 are saved on the old
        // stack first. The new stack top is 16-byte aligned by the
        // caller, with headroom left below it.
        std::arch::global_asm!(
            ".globl _lec_call_on_stack",
            ".p2align 2",
            "_lec_call_on_stack:",
            "stp x29, x30, [sp, #-32]!",
            "stp x19, x20, [sp, #16]",
            "mov x19, sp",
            "mov sp, x0",
            "mov x29, xzr",
            "mov x0, x1",
            "blr x2",
            "mov sp, x19",
            "ldp x19, x20, [sp, #16]",
            "ldp x29, x30, [sp], #32",
            "ret",
        );

        pub fn run<R>(body: impl FnOnce() -> R) -> std::io::Result<R> {
            let length = GUARD + STACK_BYTES;
            // SAFETY: fresh private anonymous mapping, owned here.
            let base = unsafe {
                mmap(
                    std::ptr::null_mut(),
                    length,
                    PROT_READ | PROT_WRITE,
                    MAP_PRIVATE | MAP_ANONYMOUS,
                    -1,
                    0,
                )
            };
            if base.is_null() || base as isize == -1 {
                return Err(std::io::Error::last_os_error());
            }
            // Guard page at the bottom: overflow faults instead of
            // silently corrupting whatever sits below.
            // SAFETY: first GUARD bytes of the mapping just made.
            if unsafe { mprotect(base, GUARD, PROT_NONE) } != 0 {
                let error = std::io::Error::last_os_error();
                // SAFETY: mapping owned here, nothing runs on it.
                unsafe { munmap(base, length) };
                return Err(error);
            }
            // Top of stack, 16-byte aligned, 256 bytes of headroom.
            let top = (base as usize + length - 256) & !15;
            let mut body = Some(body);
            let mut outcome: Option<std::thread::Result<R>> = None;
            {
                let mut once = || {
                    let body = body.take().expect("big-stack body runs once");
                    outcome = Some(std::panic::catch_unwind(std::panic::AssertUnwindSafe(body)));
                };
                let mut run: &mut dyn FnMut() = &mut once;
                extern "C" fn enter(run: *mut c_void) {
                    // SAFETY: lec_call_on_stack passes its live `run`;
                    // `once` never unwinds (catch_unwind inside).
                    let run = unsafe { &mut *run.cast::<&mut dyn FnMut()>() };
                    run();
                }
                // SAFETY: top is the aligned end of writable memory
                // that outlives the call; enter does not unwind.
                unsafe {
                    lec_call_on_stack(top, std::ptr::from_mut(&mut run).cast::<c_void>(), enter);
                }
            }
            // SAFETY: body finished; nothing runs on the mapping.
            // (On success the engine never returns, so this only runs
            // for a pre-loop failure or panic.)
            unsafe { munmap(base, length) };
            match outcome.expect("big-stack body ran") {
                Ok(value) => Ok(value),
                Err(payload) => std::panic::resume_unwind(payload),
            }
        }
    }
}

fn callback_parts<T>(pick: impl FnOnce(&LecShellCallbacks) -> T) -> T
where
    T: Default,
{
    match BRIDGE.lock() {
        Ok(bridge) => match &bridge.callbacks {
            Some(cb) => pick(cb),
            None => T::default(),
        },
        Err(_) => T::default(),
    }
}

#[cfg(feature = "engine")]
fn fail_before_loop(message: &str) -> c_int {
    if let Ok(c_message) = std::ffi::CString::new(message) {
        // SAFETY: valid NUL-terminated string; terminal transition.
        unsafe { lec_app_fail(c_message.as_ptr()) };
    }
    status::ENGINE_FAILED
}

/// Called by the engine patch on first `resumed`: present the
/// portrait launcher home over the landscape engine window, once.
/// "Enter game" on that page dismisses it. No-op without the
/// callback. Main thread only.
#[unsafe(no_mangle)]
pub extern "C" fn lec_shell_present_launcher() -> c_int {
    use std::sync::atomic::{AtomicBool, Ordering};
    static PRESENTED: AtomicBool = AtomicBool::new(false);
    if PRESENTED.swap(true, Ordering::Relaxed) {
        boot_log::line("present_launcher: already presented");
        return status::OK;
    }
    boot_log::line("presenting launcher home");
    let (present, context) = callback_parts(|cb| (cb.present_launcher, cb.context));
    let result = match present {
        // SAFETY: callback contract; main thread (event loop).
        Some(present) => {
            let result = unsafe { present(context) };
            if result != status::OK {
                // Window not presentable yet; allow a retry later in
                // the same resumed.
                PRESENTED.store(false, Ordering::Relaxed);
            }
            result
        }
        None => {
            PRESENTED.store(false, Ordering::Relaxed);
            status::WRONG_STATE
        }
    };
    boot_log::line(&format!("present_launcher returned {result}"));
    result
}

/// Called by the engine patch when Loading hands off to the
/// game: tell the shell so the launcher home can say resources
/// are loaded instead of leaving the player guessing behind
/// the modal. Once only; main thread.
#[unsafe(no_mangle)]
pub extern "C" fn lec_shell_engine_ready() -> c_int {
    use std::sync::atomic::{AtomicBool, Ordering};
    static READY: AtomicBool = AtomicBool::new(false);
    if READY.swap(true, Ordering::Relaxed) {
        return status::OK;
    }
    boot_log::line("engine ready: loading handed off to game");
    let (ready, context) = callback_parts(|cb| (cb.engine_ready, cb.context));
    if let Some(ready) = ready {
        // SAFETY: callback contract; main thread (event loop).
        unsafe { ready(context) };
    }
    status::OK
}

/// Assembly progress callback: `fraction` 0..=1 for progress, -1
/// for a log line (`message` non-null). Called on the assembling
/// thread; the shell hops to the main queue for UI.
pub type LecProgressFn = Option<unsafe extern "C" fn(*mut c_void, f64, *const c_char)>;

/// On-device assembly (engine build only): combine the user's
/// computed-table pack with their own verified client jar, asset
/// index and asset-object store into a prepared resources root at
/// `out_dir`, via upstream `horizon_prepare::facts::assemble`
/// (pure Rust, no Java). The table pack's manifest pins the client
/// jar by SHA-256; a mismatch is refused by assemble itself and
/// reported through `error_buffer` — version pinning is not
/// bypassable from here. Nothing is downloaded and no game file is
/// bundled: every input was imported or ownership-verified by the
/// shell beforehand.
///
/// The shell owns staging discipline (assemble into a staging dir,
/// verify with the complete-root判定, then swap) and free-space
/// checks; this entry only validates that inputs exist and runs
/// the assembly. Synchronous and slow (hundreds of MB): call it off
/// the main thread. Safe to call while the launcher is presented
/// inside the engine run loop; it does not touch engine state.
///
/// Returns OK, ENGINE_NOT_EMBEDDED (shell-only build),
/// INVALID_ARGUMENT (null/empty path), RESOURCES_MISSING (an input
/// does not exist), or ENGINE_FAILED (assembly refused/failed;
/// reason in `error_buffer` when provided).
///
/// # Safety
/// Path arguments must be null or valid NUL-terminated C strings;
/// `error_buffer` must be null or writable for `error_capacity`
/// bytes; `progress`/`context` must stay valid for the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lec_assemble_resources(
    facts_zip: *const c_char,
    client_jar: *const c_char,
    asset_index: *const c_char,
    assets_dir: *const c_char,
    out_dir: *const c_char,
    progress: LecProgressFn,
    context: *mut c_void,
    error_buffer: *mut c_char,
    error_capacity: usize,
) -> c_int {
    let paths = [
        ("facts pack", facts_zip),
        ("client jar", client_jar),
        ("asset index", asset_index),
        ("asset store", assets_dir),
        ("output dir", out_dir),
    ];
    let mut owned: Vec<String> = Vec::with_capacity(paths.len());
    for (name, ptr) in paths {
        match unsafe { opt_cstr(ptr) } {
            Ok(Some(value)) => owned.push(value),
            _ => {
                write_error(
                    error_buffer,
                    error_capacity,
                    &format!("{name} path missing"),
                );
                return status::INVALID_ARGUMENT;
            }
        }
    }
    let [facts, jar, index, assets, out] = owned
        .try_into()
        .unwrap_or_else(|_| unreachable!("five paths checked above"));
    for (name, path) in [
        ("facts pack", &facts),
        ("client jar", &jar),
        ("asset index", &index),
    ] {
        if !Path::new(path).is_file() {
            write_error(
                error_buffer,
                error_capacity,
                &format!("{name} not found: {path}"),
            );
            return status::RESOURCES_MISSING;
        }
    }
    if !Path::new(&assets).is_dir() {
        // An empty store still assembles (optional panorama/font/
        // language imports log and skip); create it rather than
        // refusing a root the jar alone can mostly fill.
        if let Err(error) = std::fs::create_dir_all(&assets) {
            write_error(
                error_buffer,
                error_capacity,
                &format!("asset store {assets}: {error}"),
            );
            return status::RESOURCES_MISSING;
        }
    }
    #[cfg(not(feature = "engine"))]
    {
        let _ = (facts, jar, index, assets, out, progress, context);
        write_error(
            error_buffer,
            error_capacity,
            "assembly needs the engine build (horizon-prepare not embedded)",
        );
        status::ENGINE_NOT_EMBEDDED
    }
    #[cfg(feature = "engine")]
    {
        assemble_impl(
            &facts,
            &jar,
            &index,
            &assets,
            &out,
            progress,
            context,
            error_buffer,
            error_capacity,
        )
    }
}

#[cfg(feature = "engine")]
#[allow(clippy::too_many_arguments)]
fn assemble_impl(
    facts: &str,
    jar: &str,
    index: &str,
    assets: &str,
    out: &str,
    progress: LecProgressFn,
    context: *mut c_void,
    error_buffer: *mut c_char,
    error_capacity: usize,
) -> c_int {
    use std::path::PathBuf;
    // The callback context crosses into assemble's worker threads
    // (pool::map); the shell contract keeps it valid for the call
    // and its progress handler must be thread-safe (hop queues).
    struct SendContext(*mut c_void);
    // SAFETY: shell contract above.
    unsafe impl Send for SendContext {}
    unsafe impl Sync for SendContext {}
    let context = SendContext(context);
    let report = |fraction: f64, message: Option<&str>| {
        if let Some(progress) = progress {
            let c_message = message.and_then(|m| std::ffi::CString::new(m).ok());
            // SAFETY: callback contract; message valid for the call.
            unsafe {
                progress(
                    context.0,
                    fraction,
                    c_message.as_ref().map_or(std::ptr::null(), |m| m.as_ptr()),
                )
            };
        }
    };
    let log = |message: &str| {
        boot_log::line(&format!("assemble: {message}"));
        report(-1.0, Some(message));
    };
    let progress_fn = |fraction: f32| report(f64::from(fraction), None);
    let sources = horizon_prepare::facts::Sources {
        facts: &PathBuf::from(facts),
        client_jar: &PathBuf::from(jar),
        asset_index: &PathBuf::from(index),
        assets_dir: Some(&PathBuf::from(assets)),
    };
    boot_log::line(&format!(
        "assemble start: facts={facts} jar={jar} index={index} assets={assets} out={out}"
    ));
    // Assembly must never take the launcher down with a panic.
    let outcome = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        horizon_prepare::facts::assemble(&sources, &PathBuf::from(out), &log, &progress_fn)
    }));
    match outcome {
        Ok(Ok(_)) => {
            boot_log::line("assemble ok");
            status::OK
        }
        Ok(Err(error)) => {
            boot_log::line(&format!("assemble failed: {error}"));
            write_error(error_buffer, error_capacity, &error);
            status::ENGINE_FAILED
        }
        Err(payload) => {
            let message = payload
                .downcast_ref::<&str>()
                .map(|s| (*s).to_string())
                .or_else(|| payload.downcast_ref::<String>().cloned())
                .unwrap_or_else(|| "assembly panicked".to_string());
            boot_log::line(&format!("assemble panic: {message}"));
            write_error(error_buffer, error_capacity, &message);
            status::ENGINE_FAILED
        }
    }
}

/// Copy `message` into the caller's buffer, NUL-terminated and
/// truncated on a char boundary. No-op without a buffer.
fn write_error(buffer: *mut c_char, capacity: usize, message: &str) {
    if buffer.is_null() || capacity == 0 {
        return;
    }
    let bytes = message.as_bytes();
    let mut take = bytes.len().min(capacity - 1);
    while take > 0 && !message.is_char_boundary(take) {
        take -= 1;
    }
    // SAFETY: caller contract on lec_assemble_resources.
    unsafe {
        std::ptr::copy_nonoverlapping(bytes.as_ptr().cast::<c_char>(), buffer, take);
        *buffer.add(take) = 0;
    }
}

/// Picker result from the shell. `path` is the chosen resources folder, or
/// null on cancel. Valid only in SHELL state; records the directory and
/// asks the shell to retain security-scoped access. Does not claim the
/// resources are verified, and does not start the engine by itself.
///
/// # Safety
/// `path` must be null or a valid NUL-terminated C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lec_shell_provide_resources(path: *const c_char) -> c_int {
    let chosen = match unsafe { opt_cstr(path) } {
        Ok(v) => v,
        Err(()) => return status::INVALID_ARGUMENT,
    };
    let (retain, context) = {
        let Ok(mut bridge) = BRIDGE.lock() else {
            return status::WRONG_STATE;
        };
        if bridge.state != app_state::SHELL {
            return status::WRONG_STATE;
        }
        bridge.resources_dir = chosen.clone();
        match &bridge.callbacks {
            Some(cb) => (cb.retain_resource_access, cb.context),
            None => (None, std::ptr::null_mut()),
        }
    };
    if let (Some(path), Some(retain)) = (chosen, retain) {
        let Ok(c_path) = std::ffi::CString::new(path) else {
            return status::INVALID_ARGUMENT;
        };
        // SAFETY: callback contract; main thread, context outlives process.
        return unsafe { retain(context, c_path.as_ptr()) };
    }
    status::OK
}

/// Move to the terminal ERROR state and present `message` via callback.
/// One engine start per process, so there is no transition back.
///
/// # Safety
/// `message` must be null or a valid NUL-terminated C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lec_app_fail(message: *const c_char) -> c_int {
    let message = match unsafe { opt_cstr(message) } {
        Ok(v) => v.unwrap_or_else(|| "unknown error".to_string()),
        Err(()) => return status::INVALID_ARGUMENT,
    };
    let (present, context) = {
        let Ok(mut bridge) = BRIDGE.lock() else {
            return status::WRONG_STATE;
        };
        bridge.state = app_state::ERROR;
        bridge.error_message = Some(message.clone());
        // Record beside the boot log even when no presenter exists
        // yet (pre-loop failure): the fallback launcher home shows it.
        if let Some(home) = &bridge.home_dir {
            let _ = std::fs::write(std::path::Path::new(home).join(LAST_ERROR_FILE), &message);
        }
        match &bridge.callbacks {
            Some(cb) => (cb.present_error, cb.context),
            None => (None, std::ptr::null_mut()),
        }
    };
    boot_log::line(&format!("terminal error: {message}"));
    if let Some(present) = present {
        if let Ok(c_message) = std::ffi::CString::new(message) {
            // SAFETY: callback contract; main thread.
            unsafe { present(context, c_message.as_ptr()) };
        }
    }
    status::OK
}

/// Check a user-provided resources directory.
///
/// Placeholder semantics, honestly limited: this only checks that the path
/// exists and is a directory. There is no manifest contract yet, so a
/// present directory returns `RESOURCES_NOT_VERIFIED`, never `OK`.
///
/// # Safety
/// `path` must be null or a valid NUL-terminated C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lec_resources_check(path: *const c_char) -> c_int {
    if path.is_null() {
        return status::INVALID_ARGUMENT;
    }
    // SAFETY: caller contract above.
    let Ok(path) = (unsafe { CStr::from_ptr(path) }).to_str() else {
        return status::INVALID_ARGUMENT;
    };
    if path.is_empty() {
        return status::INVALID_ARGUMENT;
    }
    if Path::new(path).is_dir() {
        status::RESOURCES_NOT_VERIFIED
    } else {
        status::RESOURCES_MISSING
    }
}

/// Deprecated v1 entry, kept so old callers fail honestly instead of
/// linking against a missing symbol. Use `lec_app_main`.
///
/// # Safety
/// `config_json` must be null or a valid NUL-terminated C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lec_engine_start(config_json: *const c_char) -> c_int {
    if config_json.is_null() {
        return status::INVALID_ARGUMENT;
    }
    // Deprecated either way; do not claim the engine is absent in an
    // engine build.
    if cfg!(feature = "engine") {
        status::WRONG_STATE
    } else {
        status::ENGINE_NOT_EMBEDDED
    }
}

/// Lifecycle notification. With an embedded engine winit receives these
/// itself; this remains for the shell-only fallback and diagnostics.
/// Unknown values are rejected so ABI drift is caught early.
#[unsafe(no_mangle)]
pub extern "C" fn lec_lifecycle_event(event: c_int) -> c_int {
    match event {
        lifecycle::WILL_RESIGN_ACTIVE
        | lifecycle::DID_ENTER_BACKGROUND
        | lifecycle::WILL_ENTER_FOREGROUND
        | lifecycle::DID_BECOME_ACTIVE
        | lifecycle::MEMORY_WARNING
        | lifecycle::WILL_TERMINATE => status::OK,
        _ => status::UNKNOWN_LIFECYCLE_EVENT,
    }
}

/// Static, NUL-terminated human-readable message for a status code.
/// Caller must not free it. The shell may show its own localized copy
/// instead; this exists for logs and diagnostics.
#[unsafe(no_mangle)]
pub extern "C" fn lec_status_message(code: c_int) -> *const c_char {
    let message: &CStr = match code {
        status::OK => c"ok",
        status::INVALID_ARGUMENT => c"invalid argument",
        status::ENGINE_NOT_EMBEDDED => c"engine is not embedded in this build yet",
        status::RESOURCES_MISSING => c"resources directory is missing",
        status::RESOURCES_NOT_VERIFIED => c"resources directory exists but has not been verified",
        status::UNKNOWN_LIFECYCLE_EVENT => c"unknown lifecycle event",
        status::ALREADY_STARTED => c"lec_app_main was already called",
        status::WRONG_STATE => c"call is not valid in the current app state",
        status::ENGINE_FAILED => c"engine failed before the event loop started",
        _ => c"unknown status code",
    };
    message.as_ptr()
}

/// # Safety
/// `ptr` must be null or a valid NUL-terminated C string.
unsafe fn opt_cstr(ptr: *const c_char) -> Result<Option<String>, ()> {
    if ptr.is_null() {
        return Ok(None);
    }
    // SAFETY: caller contract above.
    let s = unsafe { CStr::from_ptr(ptr) }.to_str().map_err(|_| ())?;
    if s.is_empty() {
        return Err(());
    }
    Ok(Some(s.to_string()))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::CString;
    use std::sync::atomic::{AtomicUsize, Ordering};

    static PICKER_CALLS: AtomicUsize = AtomicUsize::new(0);
    static ERROR_CALLS: AtomicUsize = AtomicUsize::new(0);
    static RETAIN_CALLS: AtomicUsize = AtomicUsize::new(0);

    unsafe extern "C" fn fake_picker(_ctx: *mut c_void) -> c_int {
        PICKER_CALLS.fetch_add(1, Ordering::SeqCst);
        status::OK
    }
    unsafe extern "C" fn fake_error(_ctx: *mut c_void, _msg: *const c_char) {
        ERROR_CALLS.fetch_add(1, Ordering::SeqCst);
    }
    unsafe extern "C" fn fake_retain(_ctx: *mut c_void, _path: *const c_char) -> c_int {
        RETAIN_CALLS.fetch_add(1, Ordering::SeqCst);
        status::OK
    }

    fn table() -> LecShellCallbacks {
        LecShellCallbacks {
            struct_size: std::mem::size_of::<LecShellCallbacks>() as u32,
            abi_version: ABI_VERSION,
            context: std::ptr::null_mut(),
            present_resource_picker: Some(fake_picker),
            retain_resource_access: Some(fake_retain),
            release_resource_access: None,
            present_error: Some(fake_error),
            begin_background_task: None,
            end_background_task: None,
            clipboard_read: None,
            clipboard_write: None,
            present_launcher: None,
            engine_ready: None,
        }
    }

    fn config() -> LecLaunchConfig {
        LecLaunchConfig {
            struct_size: std::mem::size_of::<LecLaunchConfig>() as u32,
            resources_dir: std::ptr::null(),
            game_dir: std::ptr::null(),
            home_dir: std::ptr::null(),
            title_only: 1,
            player_name: std::ptr::null(),
            player_slim: -1,
        }
    }

    #[test]
    fn app_main_validates_and_stays_shell() {
        // One test owns the global state machine; keep transitions here.
        assert_eq!(lec_app_state(), app_state::SHELL);
        assert_eq!(
            unsafe { lec_app_main(std::ptr::null(), &config()) },
            status::INVALID_ARGUMENT
        );
        let mut bad = table();
        bad.abi_version = 1;
        assert_eq!(
            unsafe { lec_app_main(&bad, &config()) },
            status::INVALID_ARGUMENT
        );
        let mut no_picker = table();
        no_picker.present_resource_picker = None;
        assert_eq!(
            unsafe { lec_app_main(&no_picker, &config()) },
            status::INVALID_ARGUMENT
        );
        // Engine builds would enter run_client here; host tests only
        // exercise the shell-only shape.
        #[cfg(not(feature = "engine"))]
        assert_eq!(
            unsafe { lec_app_main(&table(), &config()) },
            status::ENGINE_NOT_EMBEDDED
        );
        #[cfg(feature = "engine")]
        return;
        assert_eq!(lec_app_state(), app_state::SHELL);
        assert_eq!(
            unsafe { lec_app_main(&table(), &config()) },
            status::ALREADY_STARTED
        );

        let dir = CString::new(env!("CARGO_MANIFEST_DIR")).unwrap();
        assert_eq!(
            unsafe { lec_shell_provide_resources(dir.as_ptr()) },
            status::OK
        );
        assert_eq!(RETAIN_CALLS.load(Ordering::SeqCst), 1);
        assert_eq!(
            unsafe { lec_shell_provide_resources(std::ptr::null()) },
            status::OK
        );

        let msg = CString::new("boom").unwrap();
        assert_eq!(unsafe { lec_app_fail(msg.as_ptr()) }, status::OK);
        assert_eq!(lec_app_state(), app_state::ERROR);
        assert_eq!(ERROR_CALLS.load(Ordering::SeqCst), 1);
        assert_eq!(
            unsafe { lec_shell_provide_resources(dir.as_ptr()) },
            status::WRONG_STATE
        );
    }

    #[test]
    fn engine_is_honestly_absent() {
        assert_eq!(lec_engine_is_embedded(), cfg!(feature = "engine") as c_int);
        let config = CString::new("{}").unwrap();
        assert_eq!(
            unsafe { lec_engine_start(config.as_ptr()) },
            if cfg!(feature = "engine") {
                status::WRONG_STATE
            } else {
                status::ENGINE_NOT_EMBEDDED
            }
        );
        assert_eq!(
            unsafe { lec_engine_start(std::ptr::null()) },
            status::INVALID_ARGUMENT
        );
    }

    #[test]
    fn resources_check_never_claims_ready() {
        assert_eq!(
            unsafe { lec_resources_check(std::ptr::null()) },
            status::INVALID_ARGUMENT
        );
        let missing = CString::new("/definitely/not/a/lec/resources/dir").unwrap();
        assert_eq!(
            unsafe { lec_resources_check(missing.as_ptr()) },
            status::RESOURCES_MISSING
        );
        let present = CString::new(env!("CARGO_MANIFEST_DIR")).unwrap();
        assert_eq!(
            unsafe { lec_resources_check(present.as_ptr()) },
            status::RESOURCES_NOT_VERIFIED
        );
    }

    #[test]
    fn player_name_shape() {
        assert!(valid_player_name("Player"));
        assert!(valid_player_name("a_1"));
        assert!(!valid_player_name("ab"));
        assert!(!valid_player_name("has space"));
        assert!(!valid_player_name("toolongplayername1"));
        assert!(!valid_player_name("名字名字"));
    }

    #[test]
    fn prepared_check_names_what_is_missing() {
        // Synthetic root only: fake manifest/tables, no game files.
        let root = std::env::temp_dir().join(format!("lec-prepared-check-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();
        let empty = prepared::check(&root);
        assert!(!empty.is_complete());
        assert!(empty.missing.iter().any(|m| m == "horizon-resources.json"));
        assert!(empty.missing.iter().any(|m| m == "facts.json"));

        std::fs::write(
            root.join("horizon-resources.json"),
            "{\"schema\": 7, \"data_version\": 5023, \"minecraft\": \"9.9\"}",
        )
        .unwrap();
        for table in prepared::REQUIRED_TABLES {
            let path = root.join(table);
            std::fs::create_dir_all(path.parent().unwrap()).unwrap();
            std::fs::write(path, b"{}").unwrap();
        }
        std::fs::create_dir_all(root.join("worldgen/biome_parameters")).unwrap();
        std::fs::write(root.join("worldgen/biome_parameters/overworld.json"), b"{}").unwrap();
        std::fs::create_dir_all(root.join("assets/minecraft/font")).unwrap();
        std::fs::write(root.join("assets/minecraft/font/default.json"), b"{}").unwrap();
        for bundle in prepared::REQUIRED_WORLDGEN_BUNDLES {
            std::fs::write(root.join(format!("worldgen/{bundle}.json")), b"{}").unwrap();
        }
        std::fs::write(root.join("block-tags.json"), b"{}").unwrap();
        std::fs::create_dir_all(root.join("assets/minecraft/textures/colormap")).unwrap();
        for map in ["grass", "foliage", "dry_foliage"] {
            std::fs::write(
                root.join(format!("assets/minecraft/textures/colormap/{map}.png")),
                b"x",
            )
            .unwrap();
        }
        std::fs::create_dir_all(root.join("data/minecraft/dimension_type")).unwrap();
        for dimension in ["overworld", "the_nether", "the_end"] {
            std::fs::write(
                root.join(format!(
                    "data/minecraft/dimension_type/{dimension}.json"
                )),
                b"{}",
            )
            .unwrap();
        }
        std::fs::create_dir_all(root.join("data/minecraft/worldgen/biome")).unwrap();
        std::fs::write(root.join("data/minecraft/worldgen/biome/plains.json"), b"{}").unwrap();
        let full = prepared::check(&root);
        assert!(full.is_complete(), "missing: {:?}", full.missing);
        assert_eq!(full.minecraft_version.as_deref(), Some("9.9"));

        std::fs::write(
            root.join("horizon-resources.json"),
            "{\"schema\": 6, \"minecraft\": \"9.9\"}",
        )
        .unwrap();
        let stale = prepared::check(&root);
        assert!(!stale.is_complete());
        assert!(stale.missing.iter().any(|m| m.contains("schema=7")));
        std::fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn assemble_validates_inputs_honestly() {
        let missing = CString::new("/definitely/not/a/lec/facts.zip").unwrap();
        let mut buffer = [0 as c_char; 128];
        let code = unsafe {
            lec_assemble_resources(
                missing.as_ptr(),
                missing.as_ptr(),
                missing.as_ptr(),
                missing.as_ptr(),
                missing.as_ptr(),
                None,
                std::ptr::null_mut(),
                buffer.as_mut_ptr(),
                buffer.len(),
            )
        };
        assert_eq!(code, status::RESOURCES_MISSING);
        let message = unsafe { CStr::from_ptr(buffer.as_ptr()) }.to_str().unwrap();
        assert!(message.contains("facts pack not found"), "{message}");
        // Null path is an argument error, never a crash.
        let code = unsafe {
            lec_assemble_resources(
                std::ptr::null(),
                missing.as_ptr(),
                missing.as_ptr(),
                missing.as_ptr(),
                missing.as_ptr(),
                None,
                std::ptr::null_mut(),
                std::ptr::null_mut(),
                0,
            )
        };
        assert_eq!(code, status::INVALID_ARGUMENT);
    }

    #[test]
    fn lifecycle_rejects_unknown_events() {
        assert_eq!(lec_lifecycle_event(lifecycle::MEMORY_WARNING), status::OK);
        assert_eq!(lec_lifecycle_event(999), status::UNKNOWN_LIFECYCLE_EVENT);
    }
}
