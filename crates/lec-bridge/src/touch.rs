//! LEC touch layer, engine side: semantic input from the shell's
//! on-screen controls (joystick, look drag, buttons) into the engine.
//!
//! Design (docs/TOUCH.md): the Swift overlay never synthesizes desktop
//! key/mouse events. It writes semantic state through the C ABI below
//! (`lec_touch_*`, any thread, main thread in practice); with the
//! `engine` feature this module registers an upstream
//! `horizon_client::input_source::InputSource` factory whose source
//! reads that state: joystick -> `move_vector`, buttons -> `holds`
//! (vanilla mapping names), look drag -> `look`. Upstream already
//! asks a registered source for holds/look/frame; patch 0012 makes
//! the gameplay tick ask it for the move vector too (it only asked
//! the internal pad adapter).
//!
//! Without `engine` the state and ABI still compile and are host
//! tested; registration is a no-op and nothing reads the state.
//!
//! Honest limits: one player, one joystick. Menu screens are not
//! driven by this layer (the overlay hides itself; menu taps keep
//! using the touch->mouse translation from patch 0007). Haptics
//! (`Feedback`) are ignored for now. Nothing here is device-verified.

use std::ffi::c_int;
use std::sync::Mutex;

/// Touch buttons the overlay can hold. Values are ABI; append only.
pub mod button {
    use std::ffi::c_int;
    pub const JUMP: c_int = 0;
    pub const SNEAK: c_int = 1;
    pub const SPRINT: c_int = 2;
    /// Attack / break block (held, like the left mouse button).
    pub const ATTACK: c_int = 3;
    /// Use / place block (held, like the right mouse button).
    pub const USE: c_int = 4;
    pub const INVENTORY: c_int = 5;
    pub const DROP: c_int = 6;
    pub const SWAP_OFFHAND: c_int = 7;
    /// Pause menu (Escape edge; consumed by patch 0014).
    pub const PAUSE: c_int = 8;
    /// Next hotbar slot (consumed by patch 0014).
    pub const HOTBAR_NEXT: c_int = 9;
    pub const COUNT: usize = 10;
}

/// Vanilla mapping name each button holds, by `button` value. These
/// are the names upstream `InputSource::holds` is asked about.
#[cfg_attr(not(feature = "engine"), allow(dead_code))]
const BUTTON_MAPPINGS: [&str; button::COUNT] = [
    "key.jump",
    "key.sneak",
    "key.sprint",
    "key.attack",
    "key.use",
    "key.inventory",
    "key.drop",
    "key.swapOffhand",
    "key.pause",
    "key.hotbarNext",
];

/// Joystick deadzone (fraction of full tilt) and the look scale:
/// overlay points -> upstream look units. Upstream `look` answers in
/// `Entity.turn` units, the mouse's: one unit is one mouse pixel and
/// the engine turns 0.15 degrees per unit. A finger drag in points
/// (1pt = 3px on current iPhones) at scale 2.0 turns about
/// 0.3 degrees per point, so a 300pt swipe is roughly a quarter
/// turn. The shell multiplies by the user's sensitivity setting.
#[cfg_attr(not(feature = "engine"), allow(dead_code))]
const MOVE_DEADZONE: f32 = 0.12;
#[cfg_attr(not(feature = "engine"), allow(dead_code))]
const LOOK_POINTS_TO_UNITS: f64 = 2.0;

#[derive(Clone, Copy)]
struct TouchState {
    /// Overlay installed and visible. Disabled state reads as idle.
    enabled: bool,
    /// Joystick tilt, `[left, forward]`, each -1..=1 (raw, before
    /// deadzone; the source shapes it).
    move_xy: [f32; 2],
    /// Accumulated look drag in overlay points, drained per frame.
    look_points: [f64; 2],
    sensitivity: f64,
    buttons: [bool; button::COUNT],
    /// Engine menu/title open, reported by the input source each
    /// frame. The Swift overlay reads it (lec_touch_menu_open) and
    /// passes menu taps through to the engine instead of eating
    /// them with the joystick/look areas.
    menu_open: bool,
}

impl TouchState {
    const IDLE: Self = Self {
        enabled: false,
        move_xy: [0.0, 0.0],
        look_points: [0.0, 0.0],
        sensitivity: 1.0,
        buttons: [false; button::COUNT],
        menu_open: true,
    };

    fn reset_inputs(&mut self) {
        self.move_xy = [0.0, 0.0];
        self.look_points = [0.0, 0.0];
        self.buttons = [false; button::COUNT];
    }
}

static STATE: Mutex<TouchState> = Mutex::new(TouchState::IDLE);

fn with_state<T>(edit: impl FnOnce(&mut TouchState) -> T) -> T {
    // A poisoned lock still holds plain data; never fail input over it.
    let mut state = STATE.lock().unwrap_or_else(|e| e.into_inner());
    edit(&mut state)
}

/// Shape a raw joystick tilt: clamp to the unit disc, apply the
/// deadzone, rescale so full tilt still reaches 1. `None` at rest.
#[cfg_attr(not(feature = "engine"), allow(dead_code))]
fn shaped_move(raw: [f32; 2]) -> Option<[f32; 2]> {
    if !raw[0].is_finite() || !raw[1].is_finite() {
        return None;
    }
    let len = (raw[0] * raw[0] + raw[1] * raw[1]).sqrt();
    if len <= MOVE_DEADZONE {
        return None;
    }
    let clamped = len.min(1.0);
    let scaled = (clamped - MOVE_DEADZONE) / (1.0 - MOVE_DEADZONE);
    Some([raw[0] / len * scaled, raw[1] / len * scaled])
}

/// Drain the accumulated look drag as upstream look units
/// (`[yaw, pitch]`). Screen points pass through like mouse pixels:
/// dragging right turns right, dragging down looks down (y grows
/// downward in both), dragging up looks up.
#[cfg_attr(not(feature = "engine"), allow(dead_code))]
fn drained_look(state: &mut TouchState) -> Option<[f64; 2]> {
    let points = std::mem::take(&mut state.look_points);
    if points == [0.0, 0.0] || !points[0].is_finite() || !points[1].is_finite() {
        return None;
    }
    let scale = LOOK_POINTS_TO_UNITS * state.sensitivity.clamp(0.1, 4.0);
    Some([points[0] * scale, points[1] * scale])
}

#[cfg_attr(not(feature = "engine"), allow(dead_code))]
fn holds_mapping(state: &TouchState, mapping: &str) -> bool {
    BUTTON_MAPPINGS
        .iter()
        .position(|name| *name == mapping)
        .is_some_and(|index| state.buttons[index])
}

// ---- C ABI (mirrored in include/lec_bridge.h) ----

/// Register the touch input source with the engine. Idempotent;
/// call before the engine builds its first game (lec_app_main does).
/// Shell-only build: no-op. Returns OK either way.
#[unsafe(no_mangle)]
pub extern "C" fn lec_touch_register() -> c_int {
    #[cfg(feature = "engine")]
    engine::register();
    crate::status::OK
}

/// Overlay shown/hidden. Disabling clears every held input so a
/// button can never stick across a menu or backgrounding.
#[unsafe(no_mangle)]
pub extern "C" fn lec_touch_set_enabled(enabled: c_int) {
    with_state(|state| {
        state.enabled = enabled != 0;
        if !state.enabled {
            state.reset_inputs();
        }
    });
}

/// Joystick tilt: `left` and `forward`, each -1..=1, (0, 0) at rest.
/// Out-of-range and non-finite values are clamped/rejected here so
/// the engine only ever sees a sane vector.
#[unsafe(no_mangle)]
pub extern "C" fn lec_touch_set_move(left: f32, forward: f32) {
    with_state(|state| {
        state.move_xy = [
            if left.is_finite() {
                left.clamp(-1.0, 1.0)
            } else {
                0.0
            },
            if forward.is_finite() {
                forward.clamp(-1.0, 1.0)
            } else {
                0.0
            },
        ];
    });
}

/// Add a look-drag delta in overlay points (screen coordinates,
/// y down). Accumulated until the engine's next frame drains it.
#[unsafe(no_mangle)]
pub extern "C" fn lec_touch_look_delta(dx_points: f64, dy_points: f64) {
    if !dx_points.is_finite() || !dy_points.is_finite() {
        return;
    }
    with_state(|state| {
        // Cap the backlog: a hitch must not spin the view on resume.
        state.look_points[0] = (state.look_points[0] + dx_points).clamp(-600.0, 600.0);
        state.look_points[1] = (state.look_points[1] + dy_points).clamp(-600.0, 600.0);
    });
}

/// Hold or release a `button` value. Unknown values are ignored.
#[unsafe(no_mangle)]
pub extern "C" fn lec_touch_set_button(button_value: c_int, down: c_int) {
    if !(0..button::COUNT as c_int).contains(&button_value) {
        return;
    }
    with_state(|state| {
        state.buttons[button_value as usize] = down != 0;
    });
}

/// User look sensitivity multiplier (settings page), 0.1..=4.0.
#[unsafe(no_mangle)]
pub extern "C" fn lec_touch_set_sensitivity(sensitivity: f64) {
    if sensitivity.is_finite() {
        with_state(|state| state.sensitivity = sensitivity.clamp(0.1, 4.0));
    }
}

/// Clear joystick, look backlog and every button (menu opened,
/// app backgrounded, overlay rebuilt).
#[unsafe(no_mangle)]
pub extern "C" fn lec_touch_reset() {
    with_state(|state| state.reset_inputs());
}

/// 1 while the engine shows a menu/title (overlay must pass taps
/// through), 0 in play. Defaults to 1 until the engine's first
/// frame reports, so the title screen is tappable immediately.
#[unsafe(no_mangle)]
pub extern "C" fn lec_touch_menu_open() -> c_int {
    with_state(|state| c_int::from(state.menu_open))
}

// ---- Engine side ----

#[cfg(feature = "engine")]
mod engine {
    use super::{TouchState, drained_look, holds_mapping, shaped_move, with_state};
    use horizon_client::input_source::{Factory, InputHost, InputSource};
    use std::sync::Once;

    struct TouchFactory;
    static FACTORY: TouchFactory = TouchFactory;
    static REGISTER: Once = Once::new();

    pub fn register() {
        REGISTER.call_once(|| {
            // First factory registered wins upstream; LEC registers
            // before run_client, and nothing else registers on iOS
            // (controllers feature is off). TooLate cannot happen
            // this early; if it ever does, touch simply stays idle
            // rather than taking the launch down.
            let _ = horizon_client::input_source::register(&FACTORY);
        });
    }

    impl Factory for TouchFactory {
        fn build(&self) -> Box<dyn InputSource> {
            Box::new(TouchSource)
        }
    }

    /// Stateless reader over the shared overlay state: the overlay
    /// owns the touches, this answers the engine's per-frame asks.
    struct TouchSource;

    impl TouchSource {
        fn playable(host: &dyn InputHost) -> bool {
            // Not host.focused(): winit iOS focus semantics are
            // unverified and a constant false would kill all touch
            // input; backgrounding disables the overlay shell-side.
            host.has_player() && !host.menu_open()
        }
    }

    impl InputSource for TouchSource {
        fn frame(&mut self, host: &dyn InputHost) {
            let menu_open = host.menu_open() || !host.has_player();
            with_state(|state: &mut TouchState| {
                state.menu_open = menu_open;
                // A menu or backgrounding mid-hold must not leave a
                // button stuck down when play resumes.
                if menu_open {
                    state.reset_inputs();
                }
            });
        }

        fn move_vector(&self, host: &dyn InputHost) -> Option<[f32; 2]> {
            if !Self::playable(host) {
                return None;
            }
            with_state(|state| {
                if state.enabled {
                    shaped_move(state.move_xy)
                } else {
                    None
                }
            })
        }

        fn holds(&self, mapping: &str) -> bool {
            // No host here: frame() already cleared inputs when a
            // menu opened, and a disabled overlay reads idle.
            with_state(|state| state.enabled && holds_mapping(state, mapping))
        }

        fn look(&mut self, host: &dyn InputHost, _seconds: f32) -> Option<[f64; 2]> {
            if !Self::playable(host) {
                with_state(|state| state.look_points = [0.0, 0.0]);
                return None;
            }
            with_state(|state| {
                if state.enabled {
                    drained_look(state)
                } else {
                    state.look_points = [0.0, 0.0];
                    None
                }
            })
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn state_with(raw: [f32; 2]) -> TouchState {
        TouchState {
            enabled: true,
            move_xy: raw,
            ..TouchState::IDLE
        }
    }

    #[test]
    fn joystick_deadzone_and_rescale() {
        assert_eq!(shaped_move([0.0, 0.0]), None);
        assert_eq!(shaped_move([0.05, -0.05]), None);
        assert_eq!(shaped_move([f32::NAN, 1.0]), None);
        let full = shaped_move([0.0, 1.0]).unwrap();
        assert!((full[1] - 1.0).abs() < 1e-6, "{full:?}");
        // Over-tilt clamps to the unit disc, direction preserved.
        let diag = shaped_move([2.0, 2.0]).unwrap();
        let len = (diag[0] * diag[0] + diag[1] * diag[1]).sqrt();
        assert!((len - 1.0).abs() < 1e-6, "{diag:?}");
        assert!((diag[0] - diag[1]).abs() < 1e-6);
        // Just past the deadzone is a gentle walk, not a jump.
        let gentle = shaped_move([0.0, MOVE_DEADZONE + 0.01]).unwrap();
        assert!(gentle[1] > 0.0 && gentle[1] < 0.05, "{gentle:?}");
    }

    #[test]
    fn look_drains_once_and_scales() {
        let mut state = state_with([0.0, 0.0]);
        assert_eq!(drained_look(&mut state), None);
        state.look_points = [100.0, -50.0];
        let look = drained_look(&mut state).unwrap();
        assert_eq!(look, [200.0, -100.0]);
        assert_eq!(drained_look(&mut state), None, "backlog drained");
        state.sensitivity = 0.5;
        state.look_points = [100.0, 0.0];
        assert_eq!(drained_look(&mut state).unwrap(), [100.0, 0.0]);
    }

    #[test]
    fn buttons_map_to_vanilla_names() {
        let mut state = state_with([0.0, 0.0]);
        state.buttons[button::JUMP as usize] = true;
        state.buttons[button::USE as usize] = true;
        assert!(holds_mapping(&state, "key.jump"));
        assert!(holds_mapping(&state, "key.use"));
        assert!(!holds_mapping(&state, "key.attack"));
        assert!(!holds_mapping(&state, "key.forward"));
        assert!(!holds_mapping(&state, "pad.whatever"));
    }

    #[test]
    fn abi_round_trip_and_reset() {
        // The ABI state is global; keep every transition in one test.
        lec_touch_set_enabled(1);
        lec_touch_set_move(0.0, 1.0);
        lec_touch_set_button(button::ATTACK, 1);
        lec_touch_set_button(999, 1); // ignored, must not panic
        lec_touch_look_delta(10.0, 5.0);
        lec_touch_look_delta(f64::NAN, 0.0);
        with_state(|state| {
            assert!(state.enabled);
            assert_eq!(shaped_move(state.move_xy).unwrap(), [0.0, 1.0]);
            assert!(holds_mapping(state, "key.attack"));
            assert_eq!(state.look_points, [10.0, 5.0]);
        });
        lec_touch_reset();
        with_state(|state| {
            assert_eq!(state.move_xy, [0.0, 0.0]);
            assert!(!holds_mapping(state, "key.attack"));
            assert_eq!(state.look_points, [0.0, 0.0]);
        });
        // Disabling also clears, so nothing sticks across a menu.
        lec_touch_set_button(button::JUMP, 1);
        lec_touch_set_enabled(0);
        with_state(|state| assert!(!holds_mapping(state, "key.jump")));
        assert_eq!(lec_touch_register(), crate::status::OK);
    }
}
