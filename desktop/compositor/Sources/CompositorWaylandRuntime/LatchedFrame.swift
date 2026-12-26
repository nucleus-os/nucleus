import CompositorServerTypes
package import FramePlanning

/// What the desktop held for one output when it asked for a frame: the
/// commit and content each surface showed, the callbacks the frame answers,
/// and the session lock it was composed under.
///
/// The frame's reply settles the latch, once, with `noteSubmitted`,
/// `noteUnchanged` or `noteNotShown`. Whatever clients commit in between
/// belongs to a later frame.
@MainActor
package struct LatchedFrame {
    struct Surface {
        let id: WlSurfaceID
        let presentation: SurfacePresentationState
        let commitID: UInt64
        /// The generation of the buffer the commit shows.
        let content: UInt64
    }

    package let outputID: UInt64
    /// The active session lock's generation, nil while unlocked.
    let lockGeneration: UInt64?
    /// Every surface with content, by its renderer identity.
    let contents: [UInt32: Surface]
    /// The surfaces the output shows whose clients wait for a frame
    /// callback.
    let callbacks: [Surface]
    /// Where the frame shows each window, front to back.
    let windows: [ShownWindow]
    package var bounds = PresentationBounds()
}
