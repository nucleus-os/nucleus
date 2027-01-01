// KeyComposer — joins an accent key with the letter after it, and the keys of
// a Compose sequence, into the text they make. A client whose text field talks
// to the compositor leaves this to it.

import CompositorInputC
import Glibc
import BitmeadowDiagnostics

@MainActor
@safe package final class KeyComposer {
    /// What a key press did to the text being typed.
    package struct Outcome: Equatable {
        /// Text to insert.
        package var commit = ""
        /// Text to show at the insertion point until it is decided, in place
        /// of what was shown.
        package var preedit = ""
        /// Whether the press went into the text, so the client gets no key.
        package var taken: Bool

        package init(commit: String = "", preedit: String = "", taken: Bool) {
            self.commit = commit
            self.preedit = preedit
            self.taken = taken
        }
    }

    private let context: OpaquePointer
    private let table: OpaquePointer
    private let state: OpaquePointer
    /// What the sequence so far shows. Empty also for one that shows nothing.
    package private(set) var shown = ""
    private var taken: Set<UInt32> = []

    /// Compose as `locale` does. Nil where the system has no sequences for it.
    package init?(locale: String = KeyComposer.environmentLocale) {
        guard let context = unsafe xkb_context_new(XKB_CONTEXT_NO_FLAGS) else { return nil }
        guard
            let table = unsafe xkb_compose_table_new_from_locale(
                context, locale, XKB_COMPOSE_COMPILE_NO_FLAGS)
        else {
            unsafe xkb_context_unref(context)
            BitmeadowLogger(subsystem: "input").warning("no compose sequences for \(locale)")
            return nil
        }
        guard let state = unsafe xkb_compose_state_new(table, XKB_COMPOSE_STATE_NO_FLAGS) else {
            unsafe xkb_compose_table_unref(table)
            unsafe xkb_context_unref(context)
            return nil
        }
        unsafe self.context = context
        unsafe self.table = table
        unsafe self.state = state
    }

    isolated deinit {
        unsafe xkb_compose_state_unref(state)
        unsafe xkb_compose_table_unref(table)
        unsafe xkb_context_unref(context)
    }

    /// The locale the environment gives character handling.
    package static var environmentLocale: String {
        for name in ["LC_ALL", "LC_CTYPE", "LANG"] {
            if let value = unsafe getenv(name), unsafe value.pointee != 0 {
                return unsafe String(cString: value)
            }
        }
        return "C"
    }

    /// Whether a sequence has begun and not ended.
    package var isComposing: Bool {
        unsafe xkb_compose_state_get_status(state) == XKB_COMPOSE_COMPOSING
    }

    /// Forget the sequence begun, and nothing about the keys held.
    package func reset() {
        unsafe xkb_compose_state_reset(state)
        shown = ""
    }

    /// Take the press of the key that means `keysym`.
    package func press(keycode: UInt32, keysym: UInt32) -> Outcome {
        let outcome = advance(keysym)
        if outcome.taken { taken.insert(keycode) }
        return outcome
    }

    /// Whether the press of the key released was taken, so its release is too.
    package func release(keycode: UInt32) -> Bool { taken.remove(keycode) != nil }

    /// Forget the keys held.
    package func resetKeys() {
        reset()
        taken.removeAll()
    }

    private func advance(_ keysym: UInt32) -> Outcome {
        let wasComposing = isComposing
        guard unsafe xkb_compose_state_feed(state, keysym) == XKB_COMPOSE_FEED_ACCEPTED else {
            // A modifier, which belongs to no sequence and ends none.
            return Outcome(preedit: shown, taken: false)
        }
        switch unsafe xkb_compose_state_get_status(state) {
        case XKB_COMPOSE_COMPOSING:
            shown += spacing(keysym)
            return Outcome(preedit: shown, taken: true)
        case XKB_COMPOSE_COMPOSED:
            let text = unsafe Self.text { unsafe xkb_compose_state_get_utf8(state, $0, $1) }
            reset()
            return Outcome(commit: text, taken: true)
        case XKB_COMPOSE_CANCELLED where wasComposing:
            let typed = shown
            reset()
            if keysym == UInt32(XKB_KEY_BackSpace) || keysym == UInt32(XKB_KEY_Escape) {
                return Outcome(taken: true)
            }
            // The accent stands by itself, and the key is typed after it.
            var next = advance(keysym)
            next.commit = typed + next.commit
            return next
        default:
            return Outcome(taken: false)
        }
    }

    /// `keysym` as it looks by itself. An accent key means no character, and
    /// typed twice makes its accent alone.
    private func spacing(_ keysym: UInt32) -> String {
        let own = unsafe Self.text { unsafe xkb_keysym_to_utf8(keysym, $0, $1) }
        guard own.isEmpty,
            let alone = unsafe xkb_compose_state_new(table, XKB_COMPOSE_STATE_NO_FLAGS)
        else { return own }
        defer { unsafe xkb_compose_state_unref(alone) }
        for follower in [keysym, UInt32(XKB_KEY_space)] {
            unsafe xkb_compose_state_reset(alone)
            _ = unsafe xkb_compose_state_feed(alone, keysym)
            _ = unsafe xkb_compose_state_feed(alone, follower)
            if unsafe xkb_compose_state_get_status(alone) == XKB_COMPOSE_COMPOSED {
                return unsafe Self.text { unsafe xkb_compose_state_get_utf8(alone, $0, $1) }
            }
        }
        return ""
    }

    /// The string `write` puts in a buffer of the size it is given.
    private static func text(_ write: (UnsafeMutablePointer<CChar>?, Int) -> Int32) -> String {
        // XKB_COMPOSE_MAX_STRING_SIZE, which no compose string exceeds.
        var buffer = [CChar](repeating: 0, count: 256)
        let capacity = buffer.count
        let written = buffer.withUnsafeMutableBufferPointer {
            unsafe write($0.baseAddress, capacity)
        }
        guard written > 0 else { return "" }
        return String(
            decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }
}
