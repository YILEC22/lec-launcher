/* LEC bridge C ABI. Self-written; keep in lockstep with src/lib.rs.
 *
 * Current state: no engine is embedded yet. lec_engine_start always
 * returns LEC_STATUS_ENGINE_NOT_EMBEDDED and lec_resources_check never
 * returns LEC_STATUS_OK. The shell must surface that honestly.
 */
#ifndef LEC_BRIDGE_H
#define LEC_BRIDGE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define LEC_BRIDGE_ABI_VERSION 1u

enum lec_status {
    LEC_STATUS_OK = 0,
    LEC_STATUS_INVALID_ARGUMENT = 1,
    LEC_STATUS_ENGINE_NOT_EMBEDDED = 2,
    LEC_STATUS_RESOURCES_MISSING = 3,
    LEC_STATUS_RESOURCES_NOT_VERIFIED = 4,
    LEC_STATUS_UNKNOWN_LIFECYCLE_EVENT = 5
};

enum lec_lifecycle_event {
    LEC_LIFECYCLE_WILL_RESIGN_ACTIVE = 1,
    LEC_LIFECYCLE_DID_ENTER_BACKGROUND = 2,
    LEC_LIFECYCLE_WILL_ENTER_FOREGROUND = 3,
    LEC_LIFECYCLE_DID_BECOME_ACTIVE = 4,
    LEC_LIFECYCLE_MEMORY_WARNING = 5,
    LEC_LIFECYCLE_WILL_TERMINATE = 6
};

uint32_t lec_bridge_abi_version(void);
/* Static string; do not free. */
const char *lec_bridge_version_string(void);
/* 1 if a real engine is embedded in this build, 0 otherwise. */
int lec_engine_is_embedded(void);
/* Placeholder check of a user-provided resources directory. */
int lec_resources_check(const char *path);
/* Reserved structured launch contract; not embedded yet. */
int lec_engine_start(const char *config_json);
int lec_lifecycle_event(int event);
/* Static string; do not free. */
const char *lec_status_message(int code);

#ifdef __cplusplus
}
#endif

#endif /* LEC_BRIDGE_H */
