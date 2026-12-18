import UIKit

/// LEC touch controls: the in-game overlay (landscape) over the
/// engine window. Self-written layout and interaction; no other
/// launcher's controls copied.
///
/// Semantic input only (docs/TOUCH.md): the joystick, look drag and
/// buttons write state through the bridge C ABI (`lec_touch_*`); the
/// engine's registered input source reads it as move vector / held
/// mappings / look. Nothing here synthesizes desktop key or mouse
/// events, and the title/menu screens keep their own touch handling
/// (patch 0007) — hide the overlay with its top-left toggle when a
/// menu needs the taps.
///
/// Layout: floating joystick where the left thumb lands, look drag
/// anywhere on the right side that is not a button, jump under the
/// right thumb with attack/place above it, sneak (latching) and
/// sprint beside the joystick, inventory/drop/swap-hand top-right.
/// Opacity, sensitivity and visibility come from the settings page
/// (`LECSettings`, i.e. `lec-settings.json` — the single source;
/// upstream's `horizon-touch.json` does not drive this overlay,
/// see docs/TOUCH.md). Read at install; `refreshSettings()`
/// re-reads opacity/sensitivity without overriding the player's
/// manual show/hide toggle.
final class TouchControlsOverlay: UIView {
    /// Mirrors `enum lec_touch_button` in lec_bridge.h; keep in
    /// lockstep. Raw values are the ABI.
    enum Button: Int32 {
        case jump = 0, sneak = 1, sprint = 2, attack = 3, use = 4
        case inventory = 5, drop = 6, swapOffhand = 7
        case pause = 8, hotbarNext = 9
    }

    private static var installed: TouchControlsOverlay?

    /// Install over the engine window (after the launcher dismisses).
    /// Re-installing replaces the old overlay and clears held input.
    static func install(in window: UIWindow) {
        installed?.removeFromSuperview()
        lecTouchReset()
        let settings = LECSettings.load()
        let overlay = TouchControlsOverlay(settings: settings)
        overlay.frame = window.bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        window.addSubview(overlay)
        installed = overlay
        overlay.applySensitivity(settings)
        overlay.setControlsVisible(settings.showTouchControls)
    }

    private var opacity: CGFloat
    private var controlsVisible = true
    private var sneakLatched = false
    private var sneakButton: UIButton?
    /// Sprint has two writers — the button and pushing the joystick
    /// to its forward rim — so the bridge sees their OR, updated
    /// only on change.
    private var manualSprint = false
    private var rimSprint = false
    private var sprintSent = false

    private let joystick = JoystickView()
    private let lookArea = LookAreaView()
    private let toggleButton = UIButton(type: .system)
    private var controlViews: [UIView] = []

    init(settings: LECSettings) {
        opacity = CGFloat(min(max(settings.touchOpacity, 0.15), 1.0))
        super.init(frame: .zero)
        backgroundColor = .clear
        isMultipleTouchEnabled = true
        buildControls()
        joystick.onMove = { [weak self] left, forward in
            guard let self else { return }
            lecTouchSetMove(left: left, forward: forward)
            // Rim sprint: full forward push sprints, easing back
            // inside the rim stops (the button still works alone).
            let rim = forward >= 0.92
            if rim != self.rimSprint {
                self.rimSprint = rim
                self.updateSprint()
            }
        }
        for name in [UIApplication.didEnterBackgroundNotification,
                     UIApplication.willResignActiveNotification] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(appBackgrounded),
                name: name, object: nil)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    // Taps outside the controls fall through to the engine window
    // (menu taps, patch 0007); the look area and joystick claim
    // their zones explicitly.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // Engine menu/title up: every tap belongs to the engine
        // (patch 0014 translates touch to mouse there); only the
        // show/hide toggle stays ours. Without this the joystick
        // and look zones ate menu taps and the title was unusable
        // after the loading->game handoff.
        if lecTouchMenuOpen() {
            let togglePoint = convert(point, to: toggleButton)
            return toggleButton.bounds.contains(togglePoint)
                ? toggleButton : nil
        }
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }

    private func buildControls() {
        lookArea.translatesAutoresizingMaskIntoConstraints = false
        addSubview(lookArea)
        joystick.translatesAutoresizingMaskIntoConstraints = false
        joystick.alpha = opacity
        addSubview(joystick)

        // Right-thumb cluster: jump big at the corner, attack and
        // place above it. Sneak/sprint sit right of the joystick.
        let jump = makeButton("跳跃", .jump, diameter: 84)
        let attack = makeButton("攻击", .attack, diameter: 68)
        let use = makeButton("放置", .use, diameter: 68)
        let sneak = makeButton("潜行", .sneak, diameter: 60, latching: true)
        sneakButton = sneak
        let sprint = makeButton("疾跑", .sprint, diameter: 60)
        let inventory = makeButton("背包", .inventory, diameter: 52)
        let drop = makeButton("丢弃", .drop, diameter: 52)
        let swap = makeButton("换手", .swapOffhand, diameter: 52)
        let pause = makeButton("暂停", .pause, diameter: 52)
        let hotbar = makeButton("快捷栏", .hotbarNext, diameter: 52)

        toggleButton.setTitle("触控", for: .normal)
        toggleButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        toggleButton.setTitleColor(LECTheme.gold, for: .normal)
        toggleButton.backgroundColor = LECTheme.wine.withAlphaComponent(0.55)
        toggleButton.layer.borderColor = LECTheme.gold.cgColor
        toggleButton.layer.borderWidth = 1
        toggleButton.layer.cornerRadius = 16
        toggleButton.alpha = max(opacity, 0.55)
        toggleButton.translatesAutoresizingMaskIntoConstraints = false
        toggleButton.addTarget(
            self, action: #selector(toggleControls), for: .touchUpInside)
        addSubview(toggleButton)

        controlViews = [joystick, lookArea, jump, attack, use, sneak,
                        sprint, inventory, drop, swap, pause, hotbar]
        let guide = safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            // Look drag: right 58% of the screen, full height.
            lookArea.topAnchor.constraint(equalTo: topAnchor),
            lookArea.bottomAnchor.constraint(equalTo: bottomAnchor),
            lookArea.trailingAnchor.constraint(equalTo: trailingAnchor),
            lookArea.widthAnchor.constraint(
                equalTo: widthAnchor, multiplier: 0.58),
            // Joystick zone: left-bottom, generous for a thumb.
            joystick.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            joystick.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
            joystick.widthAnchor.constraint(
                equalTo: widthAnchor, multiplier: 0.38),
            joystick.heightAnchor.constraint(
                equalTo: heightAnchor, multiplier: 0.72),

            jump.trailingAnchor.constraint(
                equalTo: guide.trailingAnchor, constant: -28),
            jump.bottomAnchor.constraint(
                equalTo: guide.bottomAnchor, constant: -28),
            attack.trailingAnchor.constraint(
                equalTo: jump.leadingAnchor, constant: -18),
            attack.bottomAnchor.constraint(
                equalTo: guide.bottomAnchor, constant: -96),
            use.trailingAnchor.constraint(
                equalTo: guide.trailingAnchor, constant: -36),
            use.bottomAnchor.constraint(
                equalTo: jump.topAnchor, constant: -18),

            sneak.leadingAnchor.constraint(
                equalTo: joystick.trailingAnchor, constant: -6),
            sneak.bottomAnchor.constraint(
                equalTo: guide.bottomAnchor, constant: -28),
            sprint.leadingAnchor.constraint(
                equalTo: sneak.trailingAnchor, constant: 14),
            sprint.bottomAnchor.constraint(
                equalTo: guide.bottomAnchor, constant: -28),

            inventory.trailingAnchor.constraint(
                equalTo: guide.trailingAnchor, constant: -24),
            inventory.topAnchor.constraint(
                equalTo: guide.topAnchor, constant: 16),
            drop.trailingAnchor.constraint(
                equalTo: inventory.leadingAnchor, constant: -12),
            drop.topAnchor.constraint(equalTo: inventory.topAnchor),
            swap.trailingAnchor.constraint(
                equalTo: drop.leadingAnchor, constant: -12),
            swap.topAnchor.constraint(equalTo: inventory.topAnchor),
            pause.trailingAnchor.constraint(
                equalTo: swap.leadingAnchor, constant: -12),
            pause.topAnchor.constraint(equalTo: inventory.topAnchor),
            hotbar.trailingAnchor.constraint(
                equalTo: guide.trailingAnchor, constant: -24),
            hotbar.topAnchor.constraint(
                equalTo: inventory.bottomAnchor, constant: 12),

            toggleButton.leadingAnchor.constraint(
                equalTo: guide.leadingAnchor, constant: 16),
            toggleButton.topAnchor.constraint(
                equalTo: guide.topAnchor, constant: 16),
            toggleButton.widthAnchor.constraint(equalToConstant: 56),
            toggleButton.heightAnchor.constraint(equalToConstant: 36),
        ])
        // Buttons must win touches over the look area beneath them.
        for view in controlViews where view !== lookArea {
            bringSubviewToFront(view)
        }
        bringSubviewToFront(toggleButton)
    }

    private func makeButton(
        _ title: String, _ button: Button, diameter: CGFloat,
        latching: Bool = false
    ) -> UIButton {
        let control = TouchButton()
        control.latching = latching
        control.accessibilityLabel = title
        control.setTitle(title, for: .normal)
        control.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        control.setTitleColor(.white, for: .normal)
        control.backgroundColor = LECTheme.wine.withAlphaComponent(0.72)
        control.layer.borderColor = LECTheme.gold.cgColor
        control.layer.borderWidth = 1.5
        control.layer.cornerRadius = diameter / 2
        control.alpha = opacity
        control.translatesAutoresizingMaskIntoConstraints = false
        control.widthAnchor.constraint(equalToConstant: diameter).isActive = true
        control.heightAnchor.constraint(equalToConstant: diameter).isActive = true
        control.onPressChanged = { [weak self] down in
            guard let self else { return }
            if latching {
                // Sneak latches: tap on, tap off (holding sneak with
                // a thumb while steering is miserable).
                if down {
                    self.sneakLatched.toggle()
                    lecTouchSetButton(button, self.sneakLatched)
                    control.backgroundColor = self.sneakLatched
                        ? LECTheme.gold.withAlphaComponent(0.85)
                        : LECTheme.wine.withAlphaComponent(0.72)
                }
            } else if button == .sprint {
                self.manualSprint = down
                self.updateSprint()
            } else {
                lecTouchSetButton(button, down)
            }
        }
        addSubview(control)
        return control
    }

    @objc private func toggleControls() {
        setControlsVisible(!controlsVisible)
    }

    private func setControlsVisible(_ visible: Bool) {
        controlsVisible = visible
        for view in controlViews { view.isHidden = !visible }
        toggleButton.setTitle(visible ? "触控" : "触控·关", for: .normal)
        if !visible {
            resetHeldVisuals()
        }
        lecTouchSetEnabled(visible)
    }

    @objc private func appBackgrounded() {
        resetHeldVisuals()
        lecTouchReset()
    }

    /// Held-state visuals must not outlive the state itself: a
    /// latched sneak cleared by hiding/backgrounding also unlights
    /// its button, and sprint writers reset so the next press is a
    /// fresh edge.
    private func resetHeldVisuals() {
        sneakLatched = false
        sneakButton?.backgroundColor =
            LECTheme.wine.withAlphaComponent(0.72)
        manualSprint = false
        rimSprint = false
        sprintSent = false
    }

    private func updateSprint() {
        let down = manualSprint || rimSprint
        guard down != sprintSent else { return }
        sprintSent = down
        lecTouchSetButton(.sprint, down)
    }

    private func applySensitivity(_ settings: LECSettings) {
        // Settings-page slider range; clamp again here so a hand-
        // edited lec-settings.json cannot spin the view wildly.
        lecTouchSetSensitivity(
            min(max(settings.touchSensitivity, 0.3), 2.5))
    }

    /// Re-read `lec-settings.json` (opacity + sensitivity) without
    /// touching visibility: the top-left toggle is the player's
    /// in-game choice and a settings refresh must not resurrect
    /// controls they hid for a menu. Integrator hook for when the
    /// launcher is presented again over a running game.
    static func refreshSettings() {
        guard let overlay = installed else { return }
        let settings = LECSettings.load()
        overlay.opacity = CGFloat(
            min(max(settings.touchOpacity, 0.15), 1.0))
        for view in overlay.controlViews {
            view.alpha = overlay.opacity
        }
        overlay.toggleButton.alpha = max(overlay.opacity, 0.55)
        overlay.applySensitivity(settings)
    }
}

/// A round button that reports press/release including slide-off
/// and cancellation, so a held action can never stick.
private final class TouchButton: UIButton {
    var onPressChanged: ((Bool) -> Void)?
    /// Latching buttons (sneak) report only the initial press;
    /// slide-off/re-enter must not toggle them twice.
    var latching = false
    private var reportedDown = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        addTarget(self, action: #selector(down), for: .touchDown)
        // Slide-off releases and slide-back re-presses a held
        // button (attack/place); without drag-exit a thumb rolling
        // off would keep firing until it lifts. Latching buttons
        // ignore drag in/out entirely (see `latching`).
        addTarget(
            self, action: #selector(dragEnter), for: .touchDragEnter)
        addTarget(
            self, action: #selector(dragExit), for: .touchDragExit)
        addTarget(
            self, action: #selector(up),
            for: [.touchUpInside, .touchUpOutside, .touchCancel])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func down() {
        guard !reportedDown else { return }
        reportedDown = true
        onPressChanged?(true)
    }

    @objc private func dragEnter() { if !latching { down() } }
    @objc private func dragExit() { if !latching { up() } }

    @objc private func up() {
        guard reportedDown else { return }
        reportedDown = false
        if !latching { onPressChanged?(false) }
    }
}

/// Floating joystick: the base lands where the thumb touches inside
/// the zone, the knob follows within a radius, release recenters.
/// Reports `[left, forward]` tilt (push right = strafe right =
/// left -1; push up = forward +1).
private final class JoystickView: UIView {
    private let base = UIView()
    private let knob = UIView()
    private let radius: CGFloat = 56
    var onMove: ((Float, Float) -> Void)?
    private var activeTouch: UITouch?
    private var origin: CGPoint = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isMultipleTouchEnabled = true
        base.backgroundColor = LECTheme.wine.withAlphaComponent(0.35)
        base.layer.borderColor = LECTheme.gold.withAlphaComponent(0.8).cgColor
        base.layer.borderWidth = 1.5
        base.layer.cornerRadius = radius
        base.frame = CGRect(
            x: 0, y: 0, width: radius * 2, height: radius * 2)
        base.isHidden = true
        knob.backgroundColor = LECTheme.gold.withAlphaComponent(0.75)
        knob.layer.cornerRadius = 26
        knob.frame = CGRect(x: 0, y: 0, width: 52, height: 52)
        knob.isHidden = true
        addSubview(base)
        addSubview(knob)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard activeTouch == nil, let touch = touches.first else { return }
        activeTouch = touch
        // Keep the base mostly on screen when the thumb lands at
        // the zone's edge (notch side / bottom corner).
        let point = touch.location(in: self)
        origin = CGPoint(
            x: min(max(point.x, radius * 0.5),
                   max(bounds.width - radius * 0.5, radius * 0.5)),
            y: min(max(point.y, radius * 0.5),
                   max(bounds.height - radius * 0.5, radius * 0.5)))
        base.center = origin
        knob.center = origin
        base.isHidden = false
        knob.isHidden = false
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        var delta = touch.location(in: self)
        delta.x -= origin.x
        delta.y -= origin.y
        let length = hypot(delta.x, delta.y)
        if length > radius {
            delta.x *= radius / length
            delta.y *= radius / length
        }
        knob.center = CGPoint(x: origin.x + delta.x, y: origin.y + delta.y)
        onMove?(Float(-delta.x / radius), Float(-delta.y / radius))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        release(touches)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        release(touches)
    }

    private func release(_ touches: Set<UITouch>) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        activeTouch = nil
        base.isHidden = true
        knob.isHidden = true
        onMove?(0, 0)
    }
}

/// Look drag: any finger movement on the right side that is not on
/// a button turns the view. Deltas go to the bridge in points; the
/// engine drains them once per frame.
private final class LookAreaView: UIView {
    private var activeTouch: UITouch?
    private var lastPoint: CGPoint = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isMultipleTouchEnabled = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard activeTouch == nil, let touch = touches.first else { return }
        activeTouch = touch
        lastPoint = touch.location(in: self)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        let point = touch.location(in: self)
        lecTouchLookDelta(
            dx: Double(point.x - lastPoint.x),
            dy: Double(point.y - lastPoint.y))
        lastPoint = point
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let touch = activeTouch, touches.contains(touch) {
            activeTouch = nil
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchesEnded(touches, with: event)
    }
}

// Bridge calls, guarded like the rest of the shell: the symbols
// only exist when liblec_bridge.a is linked (LEC_BRIDGE_LINKED).
private func lecTouchReset() {
    #if LEC_BRIDGE_LINKED
    lec_touch_reset()
    #endif
}

private func lecTouchSetEnabled(_ enabled: Bool) {
    #if LEC_BRIDGE_LINKED
    lec_touch_set_enabled(enabled ? 1 : 0)
    #endif
}

private func lecTouchSetSensitivity(_ sensitivity: Double) {
    #if LEC_BRIDGE_LINKED
    lec_touch_set_sensitivity(sensitivity)
    #endif
}

private func lecTouchSetMove(left: Float, forward: Float) {
    #if LEC_BRIDGE_LINKED
    lec_touch_set_move(left, forward)
    #endif
}

private func lecTouchLookDelta(dx: Double, dy: Double) {
    #if LEC_BRIDGE_LINKED
    lec_touch_look_delta(dx, dy)
    #endif
}

private func lecTouchMenuOpen() -> Bool {
    #if LEC_BRIDGE_LINKED
    return lec_touch_menu_open() != 0
    #else
    return true
    #endif
}

private func lecTouchSetButton(
    _ button: TouchControlsOverlay.Button, _ down: Bool
) {
    #if LEC_BRIDGE_LINKED
    lec_touch_set_button(button.rawValue, down ? 1 : 0)
    #endif
}
