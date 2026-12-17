/* Bridging header: exposes the self-written LEC bridge C ABI
 * (crates/lec-bridge/include/lec_bridge.h) to Swift. Declarations only;
 * the static library is not linked yet, so calls stay behind the
 * LEC_BRIDGE_LINKED compilation condition. */
#import "lec_bridge.h"
