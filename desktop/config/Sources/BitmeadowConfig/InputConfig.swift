/// Input device configuration.
///
/// Structured per device class rather than as one flat block, because libinput
/// configuration *is* per device: a touchpad and a trackball do not share an
/// acceleration profile, and a user who sets natural scrolling on one rarely
/// wants it on the other. The shape mirrors what the runtime has to do with it
/// — one settings struct per class, applied to every device reporting that class.

// MARK: - Enumerated settings

/// The pointer acceleration curve, as libinput names it.
public enum AccelProfile: String, Codable, Sendable, CaseIterable {
    /// Acceleration grows with the speed of the device's motion.
    case adaptive
    /// A constant factor set by the acceleration speed, independent of motion
    /// speed.
    case flat
}

/// How a device produces scroll events, as libinput names the methods.
public enum ScrollMethod: String, Codable, Sendable, CaseIterable {
    /// The device does not scroll.
    case noScroll = "no-scroll"
    /// Dragging two fingers on a touchpad scrolls.
    case twoFinger = "two-finger"
    /// Dragging along a touchpad's edge scrolls.
    case edge
    /// Moving the device while holding the scroll button scrolls.
    case onButtonDown = "on-button-down"
}

/// Which buttons one-, two-, and three-finger taps press.
public enum TapButtonMap: String, Codable, Sendable, CaseIterable {
    /// One finger presses left, two press right, and three press middle.
    case leftRightMiddle = "left-right-middle"
    /// One finger presses left, two press middle, and three press right.
    case leftMiddleRight = "left-middle-right"
}

/// How a clickpad decides which button a physical click presses.
public enum ClickMethod: String, Codable, Sendable, CaseIterable {
    /// The area of the pad under the finger picks the button.
    case buttonAreas = "button-areas"
    /// The number of fingers on the pad picks the button.
    case clickfinger
}

// MARK: - Touchpad

/// Settings applied to every touchpad.
public struct TouchpadConfig: Codable, Equatable, Sendable {
    /// Tapping the pad clicks.
    public var tap: Bool
    /// Which button each finger count taps.
    public var tapButtonMap: TapButtonMap
    /// Content moves with the fingers, as on a touchscreen.
    public var naturalScroll: Bool
    /// Pointer acceleration speed in [-1, 1], where 0 is the device's default.
    /// Out-of-range values are clamped with a warning.
    public var accelSpeed: Double
    /// The acceleration curve.
    public var accelProfile: AccelProfile
    /// How the pad scrolls.
    public var scrollMethod: ScrollMethod
    /// How a physical click picks a button.
    public var clickMethod: ClickMethod
    /// Disables the pad while the keyboard is in use.
    public var disableWhileTyping: Bool
    /// Disables the pad while a trackpoint is in use.
    public var disableWhileTrackpointing: Bool
    /// Pressing left and right together produces a middle click.
    public var middleEmulation: Bool
    /// Swaps the primary and secondary buttons.
    public var leftHanded: Bool

    /// Tap-to-click and natural scrolling default *on*. libinput's own defaults
    /// leave both off, which reads as broken hardware on a laptop; every
    /// shipping desktop overrides them.
    public static let defaults = TouchpadConfig(
        tap: true,
        tapButtonMap: .leftRightMiddle,
        naturalScroll: true,
        accelSpeed: 0,
        accelProfile: .adaptive,
        scrollMethod: .twoFinger,
        clickMethod: .clickfinger,
        disableWhileTyping: true,
        disableWhileTrackpointing: true,
        middleEmulation: false,
        leftHanded: false)

    /// Returns these settings with every field `part` sets replaced.
    public func applying(_ part: TouchpadConfigPart) -> TouchpadConfig {
        TouchpadConfig(
            tap: part.tap ?? tap,
            tapButtonMap: part.tapButtonMap ?? tapButtonMap,
            naturalScroll: part.naturalScroll ?? naturalScroll,
            accelSpeed: part.accelSpeed ?? accelSpeed,
            accelProfile: part.accelProfile ?? accelProfile,
            scrollMethod: part.scrollMethod ?? scrollMethod,
            clickMethod: part.clickMethod ?? clickMethod,
            disableWhileTyping: part.disableWhileTyping ?? disableWhileTyping,
            disableWhileTrackpointing: part.disableWhileTrackpointing
                ?? disableWhileTrackpointing,
            middleEmulation: part.middleEmulation ?? middleEmulation,
            leftHanded: part.leftHanded ?? leftHanded)
    }
}

/// Touchpad settings as a file states them. An absent field keeps the base
/// value.
public struct TouchpadConfigPart: Decodable, Equatable, Sendable {
    /// Overrides `TouchpadConfig.tap` when present.
    public var tap: Bool?
    /// Overrides `TouchpadConfig.tapButtonMap` when present.
    public var tapButtonMap: TapButtonMap?
    /// Overrides `TouchpadConfig.naturalScroll` when present.
    public var naturalScroll: Bool?
    /// Overrides `TouchpadConfig.accelSpeed` when present.
    public var accelSpeed: Double?
    /// Overrides `TouchpadConfig.accelProfile` when present.
    public var accelProfile: AccelProfile?
    /// Overrides `TouchpadConfig.scrollMethod` when present.
    public var scrollMethod: ScrollMethod?
    /// Overrides `TouchpadConfig.clickMethod` when present.
    public var clickMethod: ClickMethod?
    /// Overrides `TouchpadConfig.disableWhileTyping` when present.
    public var disableWhileTyping: Bool?
    /// Overrides `TouchpadConfig.disableWhileTrackpointing` when present.
    public var disableWhileTrackpointing: Bool?
    /// Overrides `TouchpadConfig.middleEmulation` when present.
    public var middleEmulation: Bool?
    /// Overrides `TouchpadConfig.leftHanded` when present.
    public var leftHanded: Bool?

    /// Creates a part that sets nothing.
    public init() {}
}

// MARK: - Pointing devices

/// Mice, trackpoints, and trackballs share one settings shape. They stay
/// separate keys in the file so each class can be tuned independently.
public struct PointerConfig: Codable, Equatable, Sendable {
    /// Reverses the scroll direction, so content follows the wheel or the
    /// device's motion.
    public var naturalScroll: Bool
    /// Pointer acceleration speed in [-1, 1], where 0 is the device's default.
    /// Out-of-range values are clamped with a warning.
    public var accelSpeed: Double
    /// The acceleration curve.
    public var accelProfile: AccelProfile
    /// How the device scrolls.
    public var scrollMethod: ScrollMethod
    /// The evdev button code held for `onButtonDown` scrolling, such as 274 for
    /// `BTN_MIDDLE`. 0 keeps the device's default button, and other scroll
    /// methods ignore it.
    public var scrollButton: UInt32
    /// Pressing left and right together produces a middle click.
    public var middleEmulation: Bool
    /// Swaps the primary and secondary buttons.
    public var leftHanded: Bool

    /// Mouse defaults: adaptive acceleration at speed 0, with natural
    /// scrolling, middle-button emulation, and left-handed mode off.
    public static let mouseDefaults = PointerConfig(
        naturalScroll: false,
        accelSpeed: 0,
        accelProfile: .adaptive,
        scrollMethod: .twoFinger,
        scrollButton: 0,
        middleEmulation: false,
        leftHanded: false)

    /// A trackpoint scrolls by holding its middle button, not by wheel.
    public static let trackpointDefaults = PointerConfig(
        naturalScroll: false,
        accelSpeed: 0,
        accelProfile: .adaptive,
        scrollMethod: .onButtonDown,
        scrollButton: 0,
        middleEmulation: true,
        leftHanded: false)

    /// Trackball defaults: scrolling by holding the scroll button, adaptive
    /// acceleration at speed 0, and middle-button emulation off.
    public static let trackballDefaults = PointerConfig(
        naturalScroll: false,
        accelSpeed: 0,
        accelProfile: .adaptive,
        scrollMethod: .onButtonDown,
        scrollButton: 0,
        middleEmulation: false,
        leftHanded: false)

    /// Returns these settings with every field `part` sets replaced.
    public func applying(_ part: PointerConfigPart) -> PointerConfig {
        PointerConfig(
            naturalScroll: part.naturalScroll ?? naturalScroll,
            accelSpeed: part.accelSpeed ?? accelSpeed,
            accelProfile: part.accelProfile ?? accelProfile,
            scrollMethod: part.scrollMethod ?? scrollMethod,
            scrollButton: part.scrollButton ?? scrollButton,
            middleEmulation: part.middleEmulation ?? middleEmulation,
            leftHanded: part.leftHanded ?? leftHanded)
    }
}

/// Pointer settings as a file states them. An absent field keeps the base
/// value.
public struct PointerConfigPart: Decodable, Equatable, Sendable {
    /// Overrides `PointerConfig.naturalScroll` when present.
    public var naturalScroll: Bool?
    /// Overrides `PointerConfig.accelSpeed` when present.
    public var accelSpeed: Double?
    /// Overrides `PointerConfig.accelProfile` when present.
    public var accelProfile: AccelProfile?
    /// Overrides `PointerConfig.scrollMethod` when present.
    public var scrollMethod: ScrollMethod?
    /// Overrides `PointerConfig.scrollButton` when present.
    public var scrollButton: UInt32?
    /// Overrides `PointerConfig.middleEmulation` when present.
    public var middleEmulation: Bool?
    /// Overrides `PointerConfig.leftHanded` when present.
    public var leftHanded: Bool?

    /// Creates a part that sets nothing.
    public init() {}
}

// MARK: - Keyboard

/// The XKB rules, model, layout, variant, and options the keyboard keymap is
/// compiled from. An empty field lets xkbcommon choose its default.
public struct XkbConfig: Codable, Equatable, Sendable {
    /// The XKB rules set, such as `evdev`.
    public var rules: String
    /// The keyboard model, such as `pc105`.
    public var model: String
    /// Comma-separated keyboard layouts, such as `us,de`.
    public var layout: String
    /// Layout variants, matched by position to `layout`.
    public var variant: String
    /// Comma-separated XKB options, such as `ctrl:nocaps`.
    public var options: String

    /// Empty strings mean "let xkbcommon resolve it", which is what
    /// `xkb_keymap_new_from_names` does with a null rule set — the same
    /// behavior the compositor had before configuration existed.
    public static let defaults = XkbConfig(
        rules: "", model: "", layout: "", variant: "", options: "")

    /// Returns this keymap description with every field `part` sets replaced.
    public func applying(_ part: XkbConfigPart) -> XkbConfig {
        XkbConfig(
            rules: part.rules ?? rules,
            model: part.model ?? model,
            layout: part.layout ?? layout,
            variant: part.variant ?? variant,
            options: part.options ?? options)
    }
}

/// XKB names as a file states them. An absent field keeps the base value.
public struct XkbConfigPart: Decodable, Equatable, Sendable {
    /// Overrides `XkbConfig.rules` when present.
    public var rules: String?
    /// Overrides `XkbConfig.model` when present.
    public var model: String?
    /// Overrides `XkbConfig.layout` when present.
    public var layout: String?
    /// Overrides `XkbConfig.variant` when present.
    public var variant: String?
    /// Overrides `XkbConfig.options` when present.
    public var options: String?

    /// Creates a part that sets nothing.
    public init() {}
}

/// Keyboard keymap and key repeat settings.
public struct KeyboardConfig: Codable, Equatable, Sendable {
    /// The XKB names the keymap is compiled from.
    public var xkb: XkbConfig
    /// Repeats per second.
    public var repeatRate: UInt32
    /// Milliseconds held before repeating begins.
    public var repeatDelay: UInt32

    /// The built-in keyboard settings: xkbcommon's default keymap, 25 repeats
    /// per second, and a 600 ms repeat delay.
    public static let defaults = KeyboardConfig(
        xkb: .defaults, repeatRate: 25, repeatDelay: 600)

    /// Returns these settings with every field `part` sets replaced, merging
    /// `xkb` field by field.
    public func applying(_ part: KeyboardConfigPart) -> KeyboardConfig {
        KeyboardConfig(
            xkb: xkb.applying(part.xkb ?? XkbConfigPart()),
            repeatRate: part.repeatRate ?? repeatRate,
            repeatDelay: part.repeatDelay ?? repeatDelay)
    }
}

/// Keyboard settings as a file states them. An absent field keeps the base
/// value.
public struct KeyboardConfigPart: Decodable, Equatable, Sendable {
    /// XKB names the file sets, merged field by field into
    /// `KeyboardConfig.xkb`.
    public var xkb: XkbConfigPart?
    /// Overrides `KeyboardConfig.repeatRate` when present.
    public var repeatRate: UInt32?
    /// Overrides `KeyboardConfig.repeatDelay` when present.
    public var repeatDelay: UInt32?

    /// Creates a part that sets nothing.
    public init() {}
}

// MARK: - Touch

/// Settings applied to touchscreens.
public struct TouchConfig: Codable, Equatable, Sendable {
    /// Name of the output touch events map onto. Empty means the device's own
    /// libinput-reported association, falling back to the first output.
    public var mapToOutput: String

    /// The built-in touch settings, with no explicit output mapping.
    public static let defaults = TouchConfig(mapToOutput: "")

    /// Returns these settings with every field `part` sets replaced.
    public func applying(_ part: TouchConfigPart) -> TouchConfig {
        TouchConfig(mapToOutput: part.mapToOutput ?? mapToOutput)
    }
}

/// Touch settings as a file states them. An absent field keeps the base value.
public struct TouchConfigPart: Decodable, Equatable, Sendable {
    /// Overrides `TouchConfig.mapToOutput` when present.
    public var mapToOutput: String?

    /// Creates a part that sets nothing.
    public init() {}
}

// MARK: - Root input block

/// Input settings for every device class, each applied to every device
/// reporting that class.
public struct InputConfig: Codable, Equatable, Sendable {
    /// Settings for touchpads.
    public var touchpad: TouchpadConfig
    /// Settings for mice.
    public var mouse: PointerConfig
    /// Settings for trackpoints.
    public var trackpoint: PointerConfig
    /// Settings for trackballs.
    public var trackball: PointerConfig
    /// Keyboard keymap and key repeat settings.
    public var keyboard: KeyboardConfig
    /// Settings for touchscreens.
    public var touch: TouchConfig

    /// The built-in settings for every device class.
    public static let defaults = InputConfig(
        touchpad: .defaults,
        mouse: .mouseDefaults,
        trackpoint: .trackpointDefaults,
        trackball: .trackballDefaults,
        keyboard: .defaults,
        touch: .defaults)

    /// Returns these settings with each section merged field by field with the
    /// matching section of `part`.
    public func applying(_ part: InputConfigPart) -> InputConfig {
        InputConfig(
            touchpad: touchpad.applying(part.touchpad ?? TouchpadConfigPart()),
            mouse: mouse.applying(part.mouse ?? PointerConfigPart()),
            trackpoint: trackpoint.applying(
                part.trackpoint ?? PointerConfigPart()),
            trackball: trackball.applying(
                part.trackball ?? PointerConfigPart()),
            keyboard: keyboard.applying(part.keyboard ?? KeyboardConfigPart()),
            touch: touch.applying(part.touch ?? TouchConfigPart()))
    }
}

/// Input settings as a file states them. An absent section keeps the base
/// settings.
public struct InputConfigPart: Decodable, Equatable, Sendable {
    /// Touchpad settings the file sets.
    public var touchpad: TouchpadConfigPart?
    /// Mouse settings the file sets.
    public var mouse: PointerConfigPart?
    /// Trackpoint settings the file sets.
    public var trackpoint: PointerConfigPart?
    /// Trackball settings the file sets.
    public var trackball: PointerConfigPart?
    /// Keyboard settings the file sets.
    public var keyboard: KeyboardConfigPart?
    /// Touchscreen settings the file sets.
    public var touch: TouchConfigPart?

    /// Creates a part that sets nothing.
    public init() {}
}
