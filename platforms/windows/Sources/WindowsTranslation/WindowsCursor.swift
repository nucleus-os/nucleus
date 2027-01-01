// BitmeadowUI cursors as Windows' system cursors. BitmeadowUI decides which
// cursor the hovered view wants; the host shows the system cursor for it,
// named by its resource identifier, so the mapping is checked without
// loading cursors.

#if os(Windows)
package import BitmeadowUI

package enum WindowsCursor {
    /// The `IDC_` resource identifier of the system cursor that shows
    /// `cursor`. Windows has no grab cursors: an open hand points, and a
    /// grabbed item moves.
    package static func resource(_ cursor: Cursor) -> UInt16 {
        switch cursor {
        case .arrow: 32512  // IDC_ARROW
        case .text: 32513  // IDC_IBEAM
        case .wait: 32514  // IDC_WAIT
        case .crosshair: 32515  // IDC_CROSS
        case .resizeNorthWestSouthEast: 32642  // IDC_SIZENWSE
        case .resizeNorthEastSouthWest: 32643  // IDC_SIZENESW
        case .resizeLeftRight: 32644  // IDC_SIZEWE
        case .resizeUpDown: 32645  // IDC_SIZENS
        case .grabbing: 32646  // IDC_SIZEALL
        case .notAllowed: 32648  // IDC_NO
        case .pointingHand, .grab: 32649  // IDC_HAND
        case .help: 32651  // IDC_HELP
        }
    }
}
#endif
