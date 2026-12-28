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
        /// The window it is part of, whose layers follow one another. Glass
        /// samples what lies behind that.
        var window: UInt64?

        var backdrop: BackdropID { BackdropID(layer: LayerAppearance(layer: id)) }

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

        /// The first of `layers` that the glass at `order` does not sample.
        static func source(of order: Int, in layers: [Layer]) -> Int {
            guard let window = layers[order].window else { return order }
            return layers.firstIndex { $0.window == window } ?? order
        }

        static func placed(_ layers: [Layer]) -> [PlacedBackdrop] {
            layers.enumerated().filter(\.element.isGlass).map { order, layer in
                let source = source(of: order, in: layers)
                return PlacedBackdrop(
                    id: layer.backdrop, order: order,
                    behind: source < order
                        ? layer.window.map { (LayerAppearance(layer: $0), source) } : nil,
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
            /// What glass has to filter, from the top down.
            var filters: [(glass: Layer, source: Int, lacking: RegionRect)] = []
            var pending = 0
            for (order, layer) in next.enumerated().reversed() {
                // What samples only layers below this one has not come up yet.
                for filter in filters[pending...] {
                    guard filter.source > order else { break }
                    needed.formUnion(
                        blur.pyramid(
                            filtering: filter.lacking, width: output.width, height: output.height
                        ).reads)
                    pending += 1
                }
                let visible = needed.intersection(Region(layer.area))
                drawn[layer.id] = visible
                guard layer.isGlass, !visible.isEmpty else { continue }
                if let replaced = layer.replaced { needed.subtract(replaced) }
                if let lacking = blur.lacking(
                    plan.usable[layer.backdrop] ?? Region(), for: visible, in: output)
                {
                    filters.append((layer, Self.source(of: order, in: next), lacking))
                }
            }
            // No scene has this color, so whatever takes in a pixel that was
            // left out shows it.
            each(plan.repair) { shown[$0, $1] = SIMD4(repeating: 1000) }
            var held: [BackdropID: FilteredSources.Held] = [:]
            for backdrop in backdrops {
                held[backdrop.id] = .init(
                    blur: blur, behind: backdrop.window,
                    valid: plan.usable[backdrop.id] ?? Region())
            }
            for (order, layer) in next.enumerated() {
                while let (glass, source, lacking) = filters.last, source <= order {
                    filters.removeLast()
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
                    for (other, lower) in next.enumerated()
                    where lower.isGlass && Self.source(of: other, in: next) != source {
                        held[lower.backdrop]?.valid.subtract(lacking)
                    }
                    held[glass.backdrop]?.valid.formUnion(lacking)
                }
                let visible = drawn[layer.id] ?? Region()
                guard layer.isGlass else {
                    each(visible) { x, y in
                        shown[x, y] = SIMD4(repeating: layer.color + Double(x * 7 + y * 3) / 999)
                    }
                    continue
                }
                if visible.isEmpty { continue }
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

    /// The glass of a window shows what lies behind that: none of the shadow
    /// the window casts, which moves along with it, and none of what it draws
    /// around the glass. So a drag filters what the glass reveals.
    @Test func aWindowThatMovesFiltersOnlyWhatItsGlassReveals() {
        func window(at x: Int32, shadow: Double = 0.9) -> [Layer] {
            [
                Layer(
                    id: 5, area: RegionRect(x: x - 6, y: 6, width: 42, height: 40), color: shadow,
                    window: 5),
                Layer(
                    id: 6, area: RegionRect(x: x, y: 24, width: 30, height: 16), color: 0.6,
                    window: 5),
                Layer(
                    id: 7, area: RegionRect(x: x, y: 12, width: 30, height: 12), color: 0,
                    isGlass: true, isSolid: true, window: 5),
            ]
        }
        var model = Model()
        let whole = model.show([Self.wallpaper] + window(at: 20)).filtered
        let step = model.show([Self.wallpaper] + window(at: 22)).filtered
        #expect(step > 0 && step * 2 < whole, "\(step) of \(whole)")
        let scene = [Self.wallpaper] + window(at: 22)
        #expect(model.shown.pixels == Model.redraw(scene).pixels)

        // Another shadow filters nothing, and the glass looks as it did.
        let before = model.shown
        let other = [Self.wallpaper] + window(at: 22, shadow: 0.4)
        #expect(model.show(other).filtered == 0)
        #expect(model.shown.pixels == Model.redraw(other).pixels)
        for y in 13..<23 { for x in 23..<51 { #expect(model.shown[x, y] == before[x, y]) } }

        // What lies behind the window is still what it samples.
        var wallpaper = Self.wallpaper
        wallpaper.color = 0.5
        #expect(model.show([wallpaper] + window(at: 22, shadow: 0.4)).filtered > 0)
        #expect(
            model.shown.pixels
                == Model.redraw([wallpaper] + window(at: 22, shadow: 0.4)).pixels)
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
        /// One to go right above `below`: in its window, in one that begins
        /// there, or in none. What splits a window is part of it.
        func layer(above below: Layer, beneath above: Layer? = nil) -> Layer {
            id += 1
            var window = [below.window, id, nil][next(3)]
            if let split = below.window, split == above?.window { window = split }
            return Layer(
                id: id, area: area(), color: Double(next(1000)) / 1000, isGlass: next(5) < 2,
                isSolid: next(2) == 0, window: window)
        }
        var model = Model()
        var scene = [Self.wallpaper]
        for _ in 0..<4 { scene.append(layer(above: scene[scene.count - 1])) }
        _ = model.show(scene)
        for frame in 0..<30 {
            for _ in 0...next(2) {
                let place = 1 + next(max(scene.count - 1, 1))
                switch next(5) {
                case 0 where scene.count < 8:
                    let place = min(place, scene.count)
                    let above = place < scene.count ? scene[place] : nil
                    scene.insert(layer(above: scene[place - 1], beneath: above), at: place)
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
