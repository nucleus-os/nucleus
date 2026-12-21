internal import CompositorServer

// Which GPUs show a surface through an image another GPU carried to them.
//
// Each GPU that shows a surface imports its client's buffer where it samples
// the buffer's layout. One that does not, because the surface just reached
// its outputs or the client drew in another GPU's layout, would show nothing:
// a GPU that samples the buffer copies its image once into memory every GPU
// reads, and the GPU shows that until the client commits a buffer it samples.
// The client's feedback names the GPUs that show it, so it switches layouts,
// and a client that keeps drawing in a layout one of them does not sample
// leaves it on the carried image.

/// What a surface's GPUs show of its dmabuf content: the layout of its newest
/// buffer, and the GPUs that show an image carried from an earlier one. It
/// lives as long as the surface's content keeps its client surface ID, as the
/// renderers' do.
struct SurfaceCarriage: Equatable {
    /// The layout of the surface's newest buffer.
    private(set) var layout: RenderDmabufFormat
    /// The surface's generation of its newest buffer.
    private(set) var content: UInt64
    /// The GPUs, by place, that show an image carried to them, of the newest
    /// buffer or an earlier one.
    private(set) var carried: Set<Int> = []
    /// Consecutive commits that left a GPU showing the surface on an image
    /// carried from an earlier buffer.
    private(set) var staleCommits = 0

    init(layout: RenderDmabufFormat, content: UInt64) {
        self.layout = layout
        self.content = content
    }

    /// The client committed a buffer in `layout`. A GPU that samples it
    /// imports it in place of any image carried to it; one that does not
    /// keeps the image it has. `showing` are the GPUs whose outputs show the
    /// surface.
    mutating func committed(
        _ layout: RenderDmabufFormat, content: UInt64, showing: Set<Int>,
        samples: (Int, RenderDmabufFormat) -> Bool
    ) {
        self.layout = layout
        self.content = content
        carried = carried.filter { !samples($0, layout) }
        staleCommits = carried.isDisjoint(with: showing) ? 0 : staleCommits + 1
    }

    /// The GPUs among `showing` that have nothing of the surface to show:
    /// they neither sample the newest buffer nor have an image carried to
    /// them. They count as carried to from now on.
    mutating func carry(
        showing: Set<Int>, samples: (Int, RenderDmabufFormat) -> Bool
    ) -> Set<Int> {
        let blank = showing.filter { !samples($0, layout) && !carried.contains($0) }
        carried.formUnion(blank)
        return blank
    }
}
