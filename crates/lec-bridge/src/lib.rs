//! LEC bridge: the self-written C ABI between the iOS shell (Swift/UIKit)
//! and the engine that will later be embedded in the same process.
//!
//! Honest current state: **no engine is embedded yet.** Every entry point
//! that would need the engine returns [`status::ENGINE_NOT_EMBEDDED`]
//! instead of pretending to work. The shell is expected to show that state
//! to the user as-is.
//!
//! Design notes for the future embedded engine (single app, single process):
//! - The shell owns `UIApplication` and the window; the engine must accept
//!   an externally owned surface and lifecycle events rather than calling
//!   `UIApplicationMain` itself. Whether that means keeping winit or a
//!   self-written platform layer is decided by the platform probe, not here.
//! - All paths are injected by the shell (sandbox container locations for
//!   user-provided resources, worlds, settings, cache). The engine must not
//!   guess desktop-style home directories.
//! - Resources are user-provided files only. This crate contains no download
//!   logic and no game files, and must never gain a path that fetches game
//!   files without proper account verification.
//! - Input will arrive as semantic actions from the shell's own touch layer,
//!   not as raw desktop key/mouse events. That ABI is intentionally not
//!   designed yet; it needs the touch prototype first.
//!
//! TODO (in order):
//! 1. Engine iOS compile probe passes for the core crates
//!    (docs/ENGINE_PROBE.md), then decide fork/patch layout.
//! 2. Define the surface handover (Metal layer pointer, size, scale,
//!    safe-area insets) once the winit-vs-own-platform-layer probe answers.
//! 3. Real resource manifest check, once the resource format contract is
//!    written down. Until then `lec_resources_check` never reports "ready".
//! 4. Semantic input ABI and text-input/clipboard callbacks.
//! 5. Crash/return-to-shell state machine: starting the engine twice in one
//!    process must be designed, not assumed.

use std::ffi::{c_char, c_int, CStr};
use std::path::Path;

/// ABI version of this header/implementation pair. Bump on any breaking
/// change to the C surface; the shell checks it at startup.
pub const ABI_VERSION: u32 = 1;

pub mod status {
    use std::ffi::c_int;
    pub const OK: c_int = 0;
    pub const INVALID_ARGUMENT: c_int = 1;
    pub const ENGINE_NOT_EMBEDDED: c_int = 2;
    pub const RESOURCES_MISSING: c_int = 3;
    pub const RESOURCES_NOT_VERIFIED: c_int = 4;
    pub const UNKNOWN_LIFECYCLE_EVENT: c_int = 5;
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

const VERSION: &CStr = c"lec-bridge 0.1.0 (engine not embedded)";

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
/// Currently always 0, on purpose.
#[unsafe(no_mangle)]
pub extern "C" fn lec_engine_is_embedded() -> c_int {
    0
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

/// Request an engine start. `config_json` is reserved for the future
/// structured launch contract (injected paths, settings); today it is only
/// null-checked, and the answer is always `ENGINE_NOT_EMBEDDED`.
///
/// # Safety
/// `config_json` must be null or a valid NUL-terminated C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lec_engine_start(config_json: *const c_char) -> c_int {
    if config_json.is_null() {
        return status::INVALID_ARGUMENT;
    }
    status::ENGINE_NOT_EMBEDDED
}

/// Forward an app lifecycle event. Known events are accepted as no-ops while
/// no engine is embedded, so the shell can wire its observers now; unknown
/// values are rejected so ABI drift is caught early.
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
        status::RESOURCES_NOT_VERIFIED => {
            c"resources directory exists but has not been verified"
        }
        status::UNKNOWN_LIFECYCLE_EVENT => c"unknown lifecycle event",
        _ => c"unknown status code",
    };
    message.as_ptr()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::CString;

    #[test]
    fn engine_is_honestly_absent() {
        assert_eq!(lec_engine_is_embedded(), 0);
        let config = CString::new("{}").unwrap();
        assert_eq!(
            unsafe { lec_engine_start(config.as_ptr()) },
            status::ENGINE_NOT_EMBEDDED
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
