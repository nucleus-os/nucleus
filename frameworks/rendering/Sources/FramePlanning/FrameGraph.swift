package import RenderModel

/// The passes that take one output's composition to its display and its
/// copies, in the order they run, with the pixels each reads and writes.
///
/// It is a value: it names what a pass works on and holds none of it, so it
/// can be checked without a GPU.
package struct FrameGraph: Sendable, Equatable {
    package enum Resource: Hashable, Sendable {
        /// The output's retained composition, which never holds the pointer.
        case composition
        /// The composition around the pointer, with the pointer blended in.
        /// It lasts for this frame alone.
        case pointerBlend
        /// The image the display is given.
        case target
        /// The destinations of the copies the frame serves.
        case copies
    }

    package struct Use: Sendable, Equatable {
        package let resource: Resource
        package let region: Region
    }

    package enum Work: Sendable, Equatable {
        /// Draw the scene itself.
        case drawScene
        /// Copy pixels as they are.
        case copy
        /// Blend the pointer over what the destination holds.
        case blendPointer
        /// Convert composed colors into the display's.
        case convert
    }

    package struct Pass: Sendable, Equatable {
        package let work: Work
        package let reads: [Use]
        package let write: Use
    }

    /// What the target is to show and what the frame has to do for it.
    package struct Request: Sendable {
        package var output: RegionRect
        /// The pixels of the target to write; nil for all of them, whatever
        /// it holds.
        package var repair: Region?
        /// Whether composed colors are converted for the display.
        package var converts: Bool
        /// Where the frame itself shows the pointer.
        package var pointer: RegionRect?
        package var servesCopies: Bool
        /// Whether the scene is drawn into the target itself, with no
        /// composition kept. Such a frame neither converts nor serves copies.
        package var isDirect: Bool

        package init(
            output: RegionRect, repair: Region?, converts: Bool, pointer: RegionRect?,
            servesCopies: Bool, isDirect: Bool = false
        ) {
            precondition(!isDirect || !converts && !servesCopies)
            self.output = output
            self.repair = repair
            self.converts = converts
            self.pointer = pointer
            self.servesCopies = servesCopies
            self.isDirect = isDirect
        }
    }

    package let output: RegionRect
    package let passes: [Pass]

    package init(output: RegionRect, passes: [Pass]) {
        self.output = output
        self.passes = passes
    }

    /// The passes `request` needs and no others. Copies come last: they read
    /// the composition, which nothing after it changes.
    package init(_ request: Request) {
        let whole = Region(request.output)
        let repair = request.repair.map { $0.intersection(whole) } ?? whole
        let pointer = request.pointer.map { Region($0).intersection(repair) } ?? Region()
        var passes: [Pass] = []
        func add(_ work: Work, _ reads: [(Resource, Region)], to write: (Resource, Region)) {
            guard !write.1.isEmpty else { return }
            passes.append(
                Pass(
                    work: work, reads: reads.map { Use(resource: $0.0, region: $0.1) },
                    write: Use(resource: write.0, region: write.1)))
        }
        if request.converts {
            // The pointer blends in the composition's colors, before they are
            // converted, and only where the target is written.
            add(.copy, [(.composition, pointer)], to: (.pointerBlend, pointer))
            add(.blendPointer, [(.pointerBlend, pointer)], to: (.pointerBlend, pointer))
            let bare = repair.subtracting(pointer)
            add(.convert, [(.composition, bare)], to: (.target, bare))
            add(.convert, [(.pointerBlend, pointer)], to: (.target, pointer))
        } else {
            if request.isDirect {
                add(.drawScene, [], to: (.target, repair))
            } else {
                add(.copy, [(.composition, repair)], to: (.target, repair))
            }
            add(.blendPointer, [(.target, pointer)], to: (.target, pointer))
        }
        if request.servesCopies {
            add(.copy, [(.composition, whole)], to: (.copies, whole))
        }
        self.init(output: request.output, passes: passes)
    }

    /// The pixels the passes keep aside for this frame alone.
    package var intermediatePixelCount: UInt64 {
        passes.filter { $0.work == .copy && $0.write.resource == .pointerBlend }
            .reduce(0) { $0 + $1.write.region.pixelCount }
    }

    package enum Violation: Error, Equatable {
        /// A pass reads pixels nothing wrote.
        case unwrittenRead(pass: Int, Resource)
        /// A pass writes the composition, which later frames build on.
        case compositionWritten(pass: Int)
        /// A pass writes pixels nothing reads or shows.
        case unusedWrite(pass: Int)
        /// The target ends with pixels of another frame.
        case incompleteTarget
    }

    /// The first rule the passes break, where the target already shows this
    /// frame everywhere but in `repair`; nil for a target that holds nothing.
    package func violation(repairing repair: Region?) -> Violation? {
        let whole = Region(output)
        var held: [Resource: Region] = [
            .composition: whole,
            .target: repair.map { whole.subtracting($0) } ?? Region(),
        ]
        for (index, pass) in passes.enumerated() {
            for read in pass.reads
            where !read.region.subtracting(held[read.resource] ?? Region()).isEmpty {
                return .unwrittenRead(pass: index, read.resource)
            }
            if pass.write.resource == .composition { return .compositionWritten(pass: index) }
            if pass.write.resource == .pointerBlend {
                let isRead = passes[(index + 1)...].contains { later in
                    later.reads.contains {
                        $0.resource == .pointerBlend
                            && !$0.region.intersection(pass.write.region).isEmpty
                    }
                }
                if !isRead { return .unusedWrite(pass: index) }
            }
            held[pass.write.resource, default: Region()].formUnion(pass.write.region)
        }
        return whole.subtracting(held[.target] ?? Region()).isEmpty ? nil : .incompleteTarget
    }
}
