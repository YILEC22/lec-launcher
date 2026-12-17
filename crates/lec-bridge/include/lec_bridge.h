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
 * return is gone; lec_app_main enters the Horizon engine core
 * (title-only first) and never returns on success. A pre-loop failure
 * returns LEC_STATUS_ENGINE_FAILED after the present_error callback.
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
};

/* Launch configuration injected by the shell. Paths absolute UTF-8;
 * resources_dir may be NULL (picker asks first). */
struct lec_launch_config {
    uint32_t struct_size;
    const char *resources_dir;
    const char *game_dir;
    const char *home_dir;
    int title_only;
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
/* Picker result; NULL path = cancelled. SHELL state only. */
int lec_shell_provide_resources(const char *path);
/* Terminal ERROR state + present_error callback. */
int lec_app_fail(const char *message);
/* Placeholder check of a user-provided resources directory. */
int lec_resources_check(const char *path);
/* Deprecated v1 entry; use lec_app_main. */
int lec_engine_start(const char *config_json);
int lec_lifecycle_event(int event);
/* Static string; do not free. */
const char *lec_status_message(int code);

#ifdef __cplusplus
}
#endif

#endif /* LEC_BRIDGE_H */
