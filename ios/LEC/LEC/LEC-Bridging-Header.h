/* Bridging header: exposes the self-written LEC bridge C ABI
 * (crates/lec-bridge/include/lec_bridge.h) to Swift. Declarations only;
 * calls stay behind the
 * LEC_BRIDGE_LINKED compilation condition (defined by
 * ci/build-ios-shell.sh, which links liblec_bridge.a). */
#import "lec_bridge.h"
