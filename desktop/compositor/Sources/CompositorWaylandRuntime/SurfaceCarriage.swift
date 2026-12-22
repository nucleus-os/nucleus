internal import CompositorServer

// Which GPUs show a surface through an image another GPU carried to them.
//
// Each GPU that renders when a client commits a buffer hears of it, and
// imports it where it samples the buffer's layout. One that does not, because
// the client drew in another GPU's layout, or that joined after the commit,
// would show nothing once the surface reaches its outputs: a GPU that heard
// of the buffer and samples it copies its image once into memory every GPU
// reads, and the GPU shows that until the client commits a buffer it samples.
// The client's feedback names the GPUs that show it, so it switches layouts,
// and a client that keeps drawing in a layout one of them does not sample
// leaves it on the carried image.

/// What a surface's GPUs show of its dmabuf content: the layout of its newest
/// buffer, the GPUs that heard of it, and the GPUs that show an image carried
/// from an earlier one. It lives as long as the surface's content keeps its
/// client surface ID, as the renderers' do.
struct SurfaceCarriage: Equatable {
    /// The layout of the surface's newest buffer.
    private(set) var layout: RenderDmabufFormat
    /// The surface's generation of its newest buffer.
    private(set) var content: UInt64
    /// The GPUs, by place, that rendered when the client committed the
    /// newest buffer, and so heard of it.
    private(set) var heard: Set<Int> = []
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

    /// The client committed a buffer in `layout`, which the GPUs at `heard`
    /// heard of. One that samples it imports it in place of any image carried
    /// to it; one that does not keeps the image it has. `showing` are the
    /// GPUs whose outputs show the surface.
    mutating func committed(
        _ layout: RenderDmabufFormat, content: UInt64, heard: Set<Int>, showing: Set<Int>,
        samples: (Int, RenderDmabufFormat) -> Bool
    ) {
        self.layout = layout
        self.content = content
        self.heard = heard
        carried = carried.filter { !holds($0, samples: samples) }
        staleCommits = carried.isDisjoint(with: showing) ? 0 : staleCommits + 1
    }

    /// The GPUs among `showing` that have nothing of the surface to show:
    /// they hold nothing of the newest buffer and have no image carried to
    /// them. They count as carried to from now on.
    mutating func carry(
        showing: Set<Int>, samples: (Int, RenderDmabufFormat) -> Bool
    ) -> Set<Int> {
        let blank = showing.filter { !holds($0, samples: samples) && !carried.contains($0) }
        carried.formUnion(blank)
        return blank
    }

    /// Whether every GPU that held the buffer before this one, as `earlier`
    /// says, takes this one in its place, so that each shows a change only
    /// where the client drew one. An image carried from an older buffer, or a
    /// GPU that heard of only one of the two, has more to change.
    func followsEverywhere(_ earlier: SurfaceCarriage?) -> Bool {
        guard let earlier else { return false }
        return earlier.layout == layout && earlier.heard == heard && earlier.carried.isEmpty
            && carried.isEmpty
    }

    /// Whether the GPU at `place` holds the newest buffer: it heard of it and
    /// samples it.
    private func holds(_ place: Int, samples: (Int, RenderDmabufFormat) -> Bool) -> Bool {
        heard.contains(place) && samples(place, layout)
    }
}
