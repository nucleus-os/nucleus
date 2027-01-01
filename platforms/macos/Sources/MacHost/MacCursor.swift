// BitmeadowUI cursors as AppKit cursors. BitmeadowUI decides which cursor the
// hovered view wants; the host shows the system cursor for it. The mapping is a
// value so it is checked without loading cursor images.

#if os(macOS)
import AppKit
package import BitmeadowUI

/// The system cursor that shows one BitmeadowUI `Cursor`.
package enum MacCursorShape: Sendable, Equatable {
    case arrow
    case pointingHand
    case iBeam
    case crosshair
    case operationNotAllowed
    case openHand
    case closedHand
    case columnResize
    case rowResize
    case frameResizeNorthWestSouthEast
    case frameResizeNorthEastSouthWest

    /// AppKit has no public busy or help cursor — the system shows its own busy
    /// cursor when an application stops responding — so both show the arrow.
    package init(_ cursor: Cursor) {
        switch cursor {
        case .arrow, .wait, .help: self = .arrow
        case .pointingHand: self = .pointingHand
        case .text: self = .iBeam
        case .crosshair: self = .crosshair
        case .notAllowed: self = .operationNotAllowed
        case .grab: self = .openHand
        case .grabbing: self = .closedHand
        case .resizeLeftRight: self = .columnResize
        case .resizeUpDown: self = .rowResize
        case .resizeNorthWestSouthEast: self = .frameResizeNorthWestSouthEast
        case .resizeNorthEastSouthWest: self = .frameResizeNorthEastSouthWest
        }
    }

    @MainActor
    var cursor: NSCursor {
        switch self {
        case .arrow: .arrow
        case .pointingHand: .pointingHand
        case .iBeam: .iBeam
        case .crosshair: .crosshair
        case .operationNotAllowed: .operationNotAllowed
        case .openHand: .openHand
        case .closedHand: .closedHand
        case .columnResize: .columnResize
        case .rowResize: .rowResize
        case .frameResizeNorthWestSouthEast:
            .frameResize(position: .topLeft, directions: .all)
        case .frameResizeNorthEastSouthWest:
            .frameResize(position: .topRight, directions: .all)
        }
    }
}
#endif
