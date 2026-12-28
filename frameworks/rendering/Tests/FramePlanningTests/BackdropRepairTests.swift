import FramePlanningTestSupport
import RenderModel
import Testing

@testable import FramePlanning

@Suite struct BackdropRepairTests {
    private static let output = RegionRect(x: 0, y: 0, width: 72, height: 56)
    private static let blur = DualKawase(levels: 2, offset: 2)

    /// A layer of a scene: a plain color, or glass that shows half of what it
    /// blurs and half of what lies beneath. Glass that is solid does so along
    /// its rim alone, and replaces what lies beneath the rest.
    private struct Layer: Equatable {
        let id: UInt64
        var area: RegionRect
        var color: Double
        var isGlass = false
        var isSolid = false

        var replaced: RegionRect? {
            guard isGlass, isSolid, area.width > 2, area.height > 2 else { return nil }
            return RegionRect(
                x: area.x + 1, y: area.y + 1, width: area.width - 2, height: area.height - 2)
        }
    }

    /// An output that draws scenes as the plan says, with the reference blur.
    private struct Model {
        var shown = ReferenceImage(
            width: 72, height: 56, pixels: Array(repeating: SIMD4(), count: 72 * 56))
        var half = ReferenceImage(undrawn: 36, 28)
        var kept = FilteredSources()
        var layers: [Layer] = []

        static func placed(_ layers: [Layer]) -> [PlacedBackdrop] {
            layers.enumerated().filter(\.element.isGlass).map { order, layer in
                PlacedBackdrop(
                    id: BackdropID(layer: LayerAppearance(layer: layer.id)), order: order,
                    filter: .material(blur), writes: layer.area, replaces: layer.replaced)
            }
        }

        /// What tells `next` from the scene shown, each at its lowest place.
        func changes(to next: [Layer]) -> [PlacedChange] {
            var changes: [PlacedChange] = []
            for (order, layer) in next.enumerated() {
                guard let old = layers.first(where: { $0.id == layer.id }) else {
                    changes.append(PlacedChange(layer.area, order: order))
                    continue
                }
                if old == layer { continue }
                changes.append(PlacedChange(old.area, order: order))
                changes.append(PlacedChange(layer.area, order: order))
            }
            for (order, old) in layers.enumerated() where !next.contains(where: { $0.id == old.id })
            {
                // Where the first layer above it that is left now stands.
                let above = layers[order...].compactMap { old in
                    next.firstIndex { $0.id == old.id }
                }
                changes.append(PlacedChange(old.area, order: (above.min() ?? next.count) - 1))
            }
            return changes
        }

        /// Show `next`, drawing only what `BackdropRepair` says.
        mutating func show(_ next: [Layer]) -> (repair: BackdropRepair, filtered: Int) {
            let backdrops = Self.placed(next)
            let plan = BackdropRepair(
                changes: changes(to: next), backdrops: backdrops, kept: kept, output: output)
            var filtered = 0
            func each(_ region: Region, _ body: (Int, Int) -> Void) {
                for rect in region.rectangles {
                    for y in rect.y..<rect.y + rect.height {
                        for x in rect.x..<rect.x + rect.width { body(Int(x), Int(y)) }
                    }
                }
            }
            // From the top down, what each layer has to draw: nothing where glass
            // above replaces it, unless the glass filters that.
            var needed = plan.repair
            var drawn: [UInt64: Region] = [:]
            for layer in next.reversed() {
                let visible = needed.intersection(Region(layer.area))
                drawn[layer.id] = visible
                guard layer.isGlass, !visible.isEmpty else { continue }
                if let replaced = layer.replaced { needed.subtract(replaced) }
                let id = BackdropID(layer: LayerAppearance(layer: layer.id))
                if let lacking = blur.lacking(
                    plan.usable[id] ?? Region(), for: visible, in: output)
                {
                    needed.formUnion(
                        blur.pyramid(
                            filtering: lacking, width: output.width, height: output.height
                        ).reads)
                }
            }
            // No scene has this color, so whatever takes in a pixel that was
            // left out shows it.
            each(plan.repair) { shown[$0, $1] = SIMD4(repeating: 1000) }
            var held: [BackdropID: FilteredSources.Held] = [:]
            for layer in next {
                let visible = drawn[layer.id] ?? Region()
                guard layer.isGlass else {
                    each(visible) { x, y in
                        shown[x, y] = SIMD4(repeating: layer.color + Double(x * 7 + y * 3) / 999)
                    }
                    continue
                }
                let id = BackdropID(layer: LayerAppearance(layer: layer.id))
                let usable = plan.usable[id] ?? Region()
                var valid = usable
                guard !visible.isEmpty else {
                    held[id] = .init(blur: blur, valid: valid)
                    continue
                }
                if let lacking = blur.lacking(usable, for: visible, in: output) {
                    let pyramid = blur.pyramid(
                        filtering: lacking, width: output.width, height: output.height)
                    var images = pyramid.grids.map {
                        ReferenceImage(undrawn: Int($0.width), Int($0.height))
                    }
                    images[0] = shown
                    for step in pyramid.steps {
                        filtered += Int(step.writes.pixelCount)
                        if step.isDescent {
                            KawaseReference.descend(
                                images[step.from], into: &images[step.to], area: step.writes,
                                offset: Double(blur.offset))
                        } else {
                            KawaseReference.ascend(
                                images[step.from], into: &images[step.to], area: step.writes,
                                offset: Double(blur.offset))
                        }
                    }
                    each(Region(lacking)) { half[$0, $1] = images[1][$0, $1] }
                    valid.formUnion(lacking)
                    for other in held.keys { held[other]?.valid.subtract(lacking) }
                }
                held[id] = .init(blur: blur, valid: valid)
                var blurred = ReferenceImage(undrawn: 72, 56)
                for rect in visible.rectangles {
                    KawaseReference.ascend(
                        half, into: &blurred, area: rect, offset: Double(blur.offset))
                }
                let replaced = layer.replaced.map { Region($0) } ?? Region()
                each(visible.subtracting(replaced)) {
                    shown[$0, $1] = (shown[$0, $1] + blurred[$0, $1]) / 2
                }
                each(visible.intersection(replaced)) { shown[$0, $1] = blurred[$0, $1] }
            }
            kept = FilteredSources(held)
            layers = next
            return (plan, filtered)
        }

        /// What an output that kept nothing would show.
        static func redraw(_ layers: [Layer]) -> ReferenceImage {
            var model = Model()
            _ = model.show([Layer(id: 0, area: output, color: 0.1)])
            model.kept = FilteredSources()
            _ = model.show(layers)
            return model.shown
        }
    }

    private static let wallpaper = Layer(id: 1, area: output, color: 0.2)
    private static let panel = Layer(
        id: 2, area: RegionRect(x: 20, y: 16, width: 30, height: 24), color: 0, isGlass: true)

    /// A clock over glass costs what a clock does.
    @Test func aLabelOverStillGlassFiltersNothing() {
        var model = Model()
        let label = Layer(id: 3, area: RegionRect(x: 30, y: 22, width: 8, height: 5), color: 0.7)
        _ = model.show([Self.wallpaper, Self.panel, label])
        var next = label
        next.color = 0.4
        let (plan, filtered) = model.show([Self.wallpaper, Self.panel, next])
        #expect(filtered == 0)
        #expect(plan.repair == Region(label.area) && plan.presented == Region(label.area))
        // So does taking it away.
        let without = model.show([Self.wallpaper, Self.panel])
        #expect(without.filtered == 0 && without.repair.repair == Region(label.area))
        #expect(model.shown.pixels == Model.redraw([Self.wallpaper, Self.panel]).pixels)
    }

    /// Where two panes overlap, the half size holds what the upper one shows.
    /// What changes over the rest of the lower one filters nothing for either.
    @Test func aLabelBesideAnotherPaneFiltersNothing() {
        var model = Model()
        let lower = Layer(
            id: 2, area: RegionRect(x: 4, y: 4, width: 36, height: 28), color: 0, isGlass: true)
        let upper = Layer(
            id: 3, area: RegionRect(x: 32, y: 20, width: 36, height: 30), color: 0, isGlass: true)
        var label = Layer(id: 4, area: RegionRect(x: 6, y: 6, width: 8, height: 5), color: 0.7)
        _ = model.show([Self.wallpaper, lower, upper, label])
        label.color = 0.4
        let scene = [Self.wallpaper, lower, upper, label]
        let (plan, filtered) = model.show(scene)
        #expect(filtered == 0 && plan.repair == Region(label.area))
        #expect(model.shown.pixels == Model.redraw(scene).pixels)
    }

    /// So does what changes over the upper one, where the lower one lacks what
    /// it would show: a menu over a window that is glass as well.
    @Test func aLabelOnAPaneOverAnotherFiltersNothing() {
        var model = Model()
        let lower = Layer(
            id: 2, area: RegionRect(x: 4, y: 4, width: 60, height: 48), color: 0, isGlass: true,
            isSolid: true)
        let upper = Layer(
            id: 3, area: RegionRect(x: 16, y: 12, width: 40, height: 30), color: 0, isGlass: true,
            isSolid: true)
        var label = Layer(id: 4, area: RegionRect(x: 24, y: 20, width: 8, height: 5), color: 0.7)
        _ = model.show([Self.wallpaper, lower, upper, label])
        label.color = 0.4
        let scene = [Self.wallpaper, lower, upper, label]
        let (plan, filtered) = model.show(scene)
        #expect(filtered == 0 && plan.repair == Region(label.area))
        #expect(model.shown.pixels == Model.redraw(scene).pixels)
    }

    /// Glass over something that stands still keeps what it still shows.
    @Test func glassThatMovesFiltersOnlyWhatItReveals() {
        var model = Model()
        let whole = model.show([Self.wallpaper, Self.panel]).filtered
        var moved = Self.panel
        moved.area.x += 2
        let step = model.show([Self.wallpaper, moved]).filtered
        // The reach of the blur is most of what so small a panel filters.
        #expect(step > 0 && step * 2 < whole, "\(step) of \(whole)")
        #expect(model.shown.pixels == Model.redraw([Self.wallpaper, moved]).pixels)
    }

    /// A change beneath glass shows where the blur takes it and no farther,
    /// even where glass hides the change itself.
    @Test func aChangeBeneathRepairsOnlyWhatItReaches() {
        var model = Model()
        let wide = Layer(
            id: 2, area: RegionRect(x: 0, y: 8, width: 72, height: 40), color: 0, isGlass: true)
        let dot = Layer(id: 4, area: RegionRect(x: 6, y: 20, width: 2, height: 2), color: 0.9)
        let whole = model.show([Self.wallpaper, dot, wide]).filtered
        var next = dot
        next.color = 0.3
        let (plan, filtered) = model.show([Self.wallpaper, next, wide])
        #expect(filtered > 0 && filtered * 2 < whole, "\(filtered) of \(whole)")
        #expect(!plan.presented.contains(wide.area))
        #expect(model.shown.pixels == Model.redraw([Self.wallpaper, next, wide]).pixels)
    }

    /// Any frame repaired from the last shows what drawing it whole does, and
    /// nothing changes that it does not present.
    @Test(arguments: 0..<24)
    func everyRepairMatchesARedraw(seed: Int) {
        var state = UInt64(seed) &* 0x9E37_79B9_7F4A_7C15 | 1
        func next(_ bound: Int) -> Int {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Int(state >> 33) % bound
        }
        func area() -> RegionRect {
            let (width, height) = (Int32(4 + next(36)), Int32(4 + next(28)))
            return RegionRect(
                x: Int32(next(Int(72 - width) + 1)), y: Int32(next(Int(56 - height) + 1)),
                width: width, height: height)
        }
        var id: UInt64 = 10
        func layer() -> Layer {
            id += 1
            return Layer(
                id: id, area: area(), color: Double(next(1000)) / 1000, isGlass: next(5) < 2,
                isSolid: next(2) == 0)
        }
        var model = Model()
        var scene = [Self.wallpaper] + (0..<4).map { _ in layer() }
        _ = model.show(scene)
        for frame in 0..<30 {
            for _ in 0...next(2) {
                let place = 1 + next(max(scene.count - 1, 1))
                switch next(5) {
                case 0 where scene.count < 8: scene.insert(layer(), at: min(place, scene.count))
                case 1 where scene.count > 2: scene.remove(at: place)
                case 2 where scene.count > 1:
                    let old = scene[place].area
                    scene[place].area.x = min(max(old.x + Int32(next(7)) - 3, 0), 72 - old.width)
                case 3 where scene.count > 1: scene[place].area = area()
                case _ where scene.count > 1: scene[place].color = Double(next(1000)) / 1000
                default: break
                }
            }
            let before = model.shown
            let plan = model.show(scene).repair
            let whole = Model.redraw(scene)
            var (wrong, unpresented) = (0, 0)
            for y in 0..<56 {
                for x in 0..<72 {
                    if model.shown[x, y] != whole[x, y] { wrong += 1 }
                    if before[x, y] != whole[x, y],
                        !plan.presented.contains(x: Double(x), y: Double(y))
                    {
                        unpresented += 1
                    }
                }
            }
            #expect(wrong == 0, "frame \(frame) of \(seed)")
            #expect(unpresented == 0, "frame \(frame) of \(seed)")
            if wrong > 0 || unpresented > 0 { return }
        }
    }
}
