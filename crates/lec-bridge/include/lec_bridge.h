/* LEC bridge C ABI. Self-written; keep in lockstep with src/lib.rs.
 *
 * Plan A ownership: Rust/winit owns main and the only event loop (winit's
 * iOS run_app calls UIApplicationMain itself and never returns). The
 * Swift entry prepares the callback table below and calls lec_app_main
 * once, before any UIApplicationMain.
 *
 * Shell-only build: lec_app_main validates the contract, stays in
 * LEC_APP_STATE_SHELL, and returns LEC_STATUS_ENGINE_NOT_EMBEDDED before
 * UIApplicationMain has run, so the Swift entry can fall back to the
 * shell-only UIKit app. Engine build (ci/build-engine-app.sh): that
 * return is gone; lec_app_main enters the Horizon engine core and
 * never returns on success. The bridge decides the mode: a complete
 * prepared resources root (manifest schema 7 + computed tables +
 * font + data/) starts full, anything else falls back to title-only
 * with the missing pieces named in the boot log. A pre-loop failure
 * returns LEC_STATUS_ENGINE_FAILED after the present_error callback
 * and records the reason in <home>/lec-last-error.txt for the
 * fallback launcher home (no presenter exists before
 * UIApplicationMain, so the error page is that home, not black).
 */
#ifndef LEC_BRIDGE_H
#define LEC_BRIDGE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define LEC_BRIDGE_ABI_VERSION 2u

enum lec_status {
    LEC_STATUS_OK = 0,
    LEC_STATUS_INVALID_ARGUMENT = 1,
    LEC_STATUS_ENGINE_NOT_EMBEDDED = 2,
    LEC_STATUS_RESOURCES_MISSING = 3,
    LEC_STATUS_RESOURCES_NOT_VERIFIED = 4,
    LEC_STATUS_UNKNOWN_LIFECYCLE_EVENT = 5,
    LEC_STATUS_ALREADY_STARTED = 6,
    LEC_STATUS_WRONG_STATE = 7,
    /* Engine build only: run_client failed before the event loop. */
    LEC_STATUS_ENGINE_FAILED = 8
};

/* Thin in-loop state machine. ERROR is terminal for the process. */
enum lec_app_state {
    LEC_APP_STATE_SHELL = 0,
    LEC_APP_STATE_ENGINE = 1,
    LEC_APP_STATE_ERROR = 2
};

enum lec_lifecycle_event {
    LEC_LIFECYCLE_WILL_RESIGN_ACTIVE = 1,
    LEC_LIFECYCLE_DID_ENTER_BACKGROUND = 2,
    LEC_LIFECYCLE_WILL_ENTER_FOREGROUND = 3,
    LEC_LIFECYCLE_DID_BECOME_ACTIVE = 4,
    LEC_LIFECYCLE_MEMORY_WARNING = 5,
    LEC_LIFECYCLE_WILL_TERMINATE = 6
};

/* Shell services the Rust side may call, on the main thread. `context`
 * must outlive the process. Layout is append-only within an ABI version;
 * struct_size lets Rust reject a table from a different header. Any
 * callback may be NULL except present_resource_picker / present_error. */
struct lec_shell_callbacks {
    uint32_t struct_size;
    uint32_t abi_version;
    void *context;
    /* Present the system document picker; result arrives via
     * lec_shell_provide_resources (NULL path = cancelled). */
    int (*present_resource_picker)(void *context);
    /* Start security-scoped access for path, keep open until release. */
    int (*retain_resource_access)(void *context, const char *path);
    void (*release_resource_access)(void *context);
    /* Show the terminal error page. */
    void (*present_error)(void *context, const char *message);
    /* UIKit background task; returns identifier, 0 = none. */
    uint64_t (*begin_background_task)(void *context);
    void (*end_background_task)(void *context, uint64_t task_id);
    /* Copy clipboard UTF-8 (NUL-terminated) into buffer; returns bytes
     * needed including NUL. If > capacity, nothing is written. */
    size_t (*clipboard_read)(void *context, char *buffer, size_t capacity);
    int (*clipboard_write)(void *context, const char *text);
    /* Present the portrait launcher home inside the run loop. */
    int (*present_launcher)(void *context);
    /* Engine finished loading, handed off to the game. */
    void (*engine_ready)(void *context);
};

/* Launch configuration injected by the shell. Paths absolute UTF-8;
 * resources_dir may be NULL (picker asks first). Layout append-only
 * within ABI v2: a config ending after title_only is still accepted,
 * with the appended card fields defaulted. */
struct lec_launch_config {
    uint32_t struct_size;
    const char *resources_dir;
    const char *game_dir;
    const char *home_dir;
    /* Shell's requested mode (non-zero = title-only). The bridge
     * re-checks the root and decides the effective mode; both are
     * written to the boot log. */
    int title_only;
    /* Appended: offline card name or NULL. Validated 3-16 chars
     * [A-Za-z0-9_]; invalid is dropped and logged. The engine
     * derives the offline UUID from the name. */
    const char *player_name;
    /* Appended: -1 unknown, 0 classic/wide, 1 slim (default-skin
     * model choice; custom skin files are not wired). */
    int player_slim;
};

uint32_t lec_bridge_abi_version(void);
/* Static string; do not free. */
const char *lec_bridge_version_string(void);
/* 1 if a real engine is embedded in this build, 0 otherwise. */
int lec_engine_is_embedded(void);
/* Current enum lec_app_state. Starts at SHELL. */
int lec_app_state(void);
/* Process entry: call once, main thread, before UIApplicationMain.
 * With an embedded engine this never returns on success. */
int lec_app_main(const struct lec_shell_callbacks *callbacks,
                 const struct lec_launch_config *config);
/* Engine calls on first resumed: present launcher home once. */
int lec_shell_present_launcher(void);
/* Engine calls at Loading->game handoff: notify launcher home. */
int lec_shell_engine_ready(void);
/* Picker result; NULL path = cancelled. SHELL state only. */
int lec_shell_provide_resources(const char *path);
/* Terminal ERROR state + present_error callback. Also records the
 * message in <home>/lec-last-error.txt for the launcher home. */
int lec_app_fail(const char *message);
/* Assembly progress: fraction 0..1, or -1 with a log message.
 * Called on the assembling thread. */
typedef void (*lec_progress_fn)(void *context, double fraction,
                                const char *message);
/* On-device assembly (engine build only): user table pack + own
 * verified client jar / asset index / asset-object store -> prepared
 * resources root at out_dir (upstream horizon-prepare assemble; the
 * pack manifest pins the jar by SHA-256 and a mismatch is refused).
 * Synchronous and slow: call off the main thread. The shell owns
 * staging/swap and free-space checks. Reason for failure is copied
 * into error_buffer when provided. */
int lec_assemble_resources(const char *facts_zip, const char *client_jar,
                           const char *asset_index, const char *assets_dir,
                           const char *out_dir, lec_progress_fn progress,
                           void *context, char *error_buffer,
                           size_t error_capacity);
/* Placeholder check of a user-provided resources directory. */
int lec_resources_check(const char *path);
/* Deprecated v1 entry; use lec_app_main. */
int lec_engine_start(const char *config_json);
int lec_lifecycle_event(int event);
/* Static string; do not free. */
const char *lec_status_message(int code);

/* Touch layer (src/touch.rs, docs/TOUCH.md): semantic input from the
 * shell's on-screen controls. The overlay writes state; the engine's
 * registered input source reads it. No desktop key/mouse synthesis. */
enum lec_touch_button {
    LEC_TOUCH_JUMP = 0,
    LEC_TOUCH_SNEAK = 1,
    LEC_TOUCH_SPRINT = 2,
    LEC_TOUCH_ATTACK = 3, /* held, like left mouse */
    LEC_TOUCH_USE = 4,    /* held, like right mouse (place) */
    LEC_TOUCH_INVENTORY = 5,
    LEC_TOUCH_DROP = 6,
    LEC_TOUCH_SWAP_OFFHAND = 7,
    LEC_TOUCH_PAUSE = 8,
    LEC_TOUCH_HOTBAR_NEXT = 9
};
/* Register the engine input source; idempotent, no-op shell-only.
 * lec_app_main already calls it before entering the engine. */
int lec_touch_register(void);
/* Overlay shown/hidden; disabling clears every held input. */
void lec_touch_set_enabled(int enabled);
/* Joystick tilt, left/forward each -1..1, (0,0) at rest. */
void lec_touch_set_move(float left, float forward);
/* Look-drag delta in overlay points (y down), accumulated per frame. */
void lec_touch_look_delta(double dx_points, double dy_points);
void lec_touch_set_button(int button, int down);
/* User look sensitivity multiplier, clamped 0.1..4.0. */
void lec_touch_set_sensitivity(double sensitivity);
/* Clear joystick, look backlog and buttons (menu/background). */
void lec_touch_reset(void);
/* 1 while engine menu/title is up: overlay passes taps through. */
int lec_touch_menu_open(void);
/* Static string; do not free. */
const char *lec_status_message(int code);

#ifdef __cplusplus
}
#endif

#endif /* LEC_BRIDGE_H */

