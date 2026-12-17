//! LEC bridge: the self-written C ABI between the iOS shell (Swift/UIKit)
//! and the engine that will later be embedded in the same process.
//!
//! Two build shapes. Without the `engine` feature (shell-only smoke,
//! host tests) `lec_app_main` validates the contract and returns
//! [`status::ENGINE_NOT_EMBEDDED`] *before* any `UIApplicationMain` has
//! run, so the Swift entry can fall back to the shell-only UIKit app.
//! With `engine` (ci/build-engine-app.sh) that return is gone:
//! `lec_app_main` hands the injected paths to the patched Horizon
//! engine core (`horizon_game::run_client`, title-only first) and
//! never returns on success. Linking is CI-verified; running on a
//! device is not yet.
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
}

// The table holds raw pointers; it is only ever touched on the main
// thread, and the shell guarantees `context` outlives the process.
unsafe impl Send for LecShellCallbacks {}

/// Launch configuration injected by the shell. All paths absolute UTF-8;
/// `resources_dir` may be null (shell state asks via the picker first).
#[repr(C)]
pub struct LecLaunchConfig {
    pub struct_size: u32,
    /// User-provided resources root (read-only; security-scoped).
    pub resources_dir: *const c_char,
    /// Writable game dir (saves/options/cache; engine sets it as cwd).
    pub game_dir: *const c_char,
    /// Writable home for logs/crash reports.
    pub home_dir: *const c_char,
    /// Non-zero: stop at the title screen, need no data tables.
    pub title_only: c_int,
}

struct Bridge {
    state: c_int,
    started: bool,
    callbacks: Option<LecShellCallbacks>,
    resources_dir: Option<String>,
    error_message: Option<String>,
}

static BRIDGE: Mutex<Bridge> = Mutex::new(Bridge {
    state: app_state::SHELL,
    started: false,
    callbacks: None,
    resources_dir: None,
    error_message: None,
});

#[cfg(not(feature = "engine"))]
const VERSION: &CStr = c"lec-bridge 0.2.0 (engine not embedded)";
#[cfg(feature = "engine")]
const VERSION: &CStr = c"lec-bridge 0.2.0 (Horizon engine core embedded, title-only)";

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
    if callbacks.abi_version != ABI_VERSION
        || (callbacks.struct_size as usize) < std::mem::size_of::<LecShellCallbacks>()
        || (config.struct_size as usize) < std::mem::size_of::<LecLaunchConfig>()
    {
        return status::INVALID_ARGUMENT;
    }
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
    drop(bridge);

    #[cfg(not(feature = "engine"))]
    {
        let _ = (resources_dir, game_dir, home_dir, title_only);
        // Shell-only build: hand control back before UIApplicationMain
        // so the UIKit fallback can run.
        status::ENGINE_NOT_EMBEDDED
    }
    #[cfg(feature = "engine")]
    {
        run_embedded_engine(resources_dir, game_dir, home_dir, title_only)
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
    title_only: bool,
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
    boot_log::install(&home);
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
        player_name: None,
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

/// Boot log + panic hook: appends stage lines to
/// `<home>/lec-boot.log` (Documents/home on device, exportable via the
/// Files app) so a first-launch death leaves evidence. Best-effort:
/// logging must never take the app down with it.
#[cfg(feature = "engine")]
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
            previous(info);
        }));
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

#[cfg(feature = "engine")]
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
        #[cfg(feature = "engine")]
        boot_log::line("present_launcher: already presented");
        return status::OK;
    }
    #[cfg(feature = "engine")]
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
    #[cfg(feature = "engine")]
    boot_log::line(&format!("present_launcher returned {result}"));
    result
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
        match &bridge.callbacks {
            Some(cb) => (cb.present_error, cb.context),
            None => (None, std::ptr::null_mut()),
        }
    };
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
        }
    }

    fn config() -> LecLaunchConfig {
        LecLaunchConfig {
            struct_size: std::mem::size_of::<LecLaunchConfig>() as u32,
            resources_dir: std::ptr::null(),
            game_dir: std::ptr::null(),
            home_dir: std::ptr::null(),
            title_only: 1,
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
    fn lifecycle_rejects_unknown_events() {
        assert_eq!(lec_lifecycle_event(lifecycle::MEMORY_WARNING), status::OK);
        assert_eq!(lec_lifecycle_event(999), status::UNKNOWN_LIFECYCLE_EVENT);
    }
}
