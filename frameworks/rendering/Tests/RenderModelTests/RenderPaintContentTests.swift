import BitmeadowGraphics
import Testing

@testable import RenderModel

@MainActor
@Suite struct RenderPaintContentTests {
    @Test func missingRegistrationStaysIncompleteUntilItsLastUse() {
        let handle = PaintContentHandle(raw: 1)
        var lookups = 0
        var paints: FramePaints = [:]
        for _ in 0..<2 {
            paints.addUse(handle) {
                lookups += 1
                return nil
            }
        }
        let held = paints
        #expect(lookups == 1 && !paints.complete && paints.count == 0)
        paints.removeUse(handle)
        #expect(!paints.complete)
        paints.removeUse(handle)
        #expect(paints.complete && !held.complete)
    }

    @Test func overridingAnImageKeepsSharedPlacementsInTheFrame() throws {
        let store = SwiftResourceHost().paintContents
        let handle = store.register(
            [.init(kind: .image, imageHandle: 7)], width: 4, height: 4)
        var scene: FramePaints = [:]
        for _ in 0..<2 { scene.addUse(handle) { store.registration(handle) } }
        var omitted = FramePaints.Membership(excluded: true)
        omitted.add(handle.raw)
        var selected = scene.restricted(to: omitted)
        let original = try #require(selected[handle])
        selected[handle] = original.keepingTexture(for: [7])
        #expect(selected.count == 1 && selected[handle] != nil)
        omitted.add(handle.raw)
        let hidden = scene.restricted(to: omitted)
        #expect(hidden.count == 0 && hidden[handle] == nil && hidden.dynamic.isEmpty)
        #expect(selected.dynamic[handle] != nil && scene.dynamic[handle] != nil)
    }

    @Test func shaderSurvivesUntilLastPaintRetires() {
        let host = SwiftResourceHost()
        let effects = host.runtimeEffects
        let source = RuntimeEffectSource(sksl: "half4 main(float2 p) { return half4(1); }")
        let id = effects.register(source)
        let command = PaintCommand(kind: .path, shading: .effect, effectHandle: id)
        let a = host.paintContents.register([command, command], width: 4, height: 4)
        let b = host.paintContents.register([command], width: 4, height: 4)
        effects.release(id)
        host.paintContents.release(a)
        #expect(effects.source(id) == source)
        host.paintContents.release(b)
        #expect(effects.source(id) == nil)
        #expect(effects.takeEvictedHandles() == [id])
    }

    @Test func renderPaintContent() {
        let store = PaintContentStore()
        #expect(store.count == 0, "initial-empty")

        // --- register a command list: fresh non-zero handle, refcount 1 ---
        let cmds: [PaintCommand] = [
            PaintCommand(
                kind: .rect, x: 0, y: 0, w: 100, h: 100, color: Color(r: 0, g: 0, b: 0, a: 0.08)),
            PaintCommand(
                kind: .roundedRect, x: 8, y: 8, w: 40, h: 16, radius: 4,
                color: Color(r: 1, g: 1, b: 1, a: 1)),
            PaintCommand(kind: .image, x: 0, y: 0, w: 100, h: 100, imageHandle: 7),
        ]
        let h = store.register(cmds, width: 120, height: 80)
        #expect(h.raw != 0, "register-nonzero")
        #expect(store.count == 1, "register-count")
        #expect(store.commands(h) == cmds, "register-roundtrip")
        #expect(store.content(h)?.width == 120, "authored-width-roundtrip")
        #expect(store.content(h)?.height == 80, "authored-height-roundtrip")

        // --- a second registration gets a distinct handle ---
        let h2 = store.register(
            [PaintCommand(kind: .path, x: 0, y: 0, w: 10, h: 0, strokeWidth: 2, stroke: true)],
            width: 10, height: 10)
        #expect(h2.raw != h.raw, "distinct-handle")
        #expect(store.count == 2, "second-count")

        // --- retain then release keeps the entry until the last ref drops ---
        store.retain(h)  // refs: 2
        store.release(h)  // refs: 1
        #expect(store.commands(h) != nil, "retain-keeps")
        store.release(h)  // refs: 0 -> evict
        #expect(store.commands(h) == nil, "release-evicts")
        #expect(store.count == 1, "evict-count")

        // --- release of an unknown handle is a no-op ---
        store.release(PaintContentHandle(raw: 9999))
        #expect(store.count == 1, "unknown-release-noop")

    }

    /// `==` is the re-registration gate: `publishPaint` diffs command arrays and
    /// skips re-registering when they compare equal. A stored property missing
    /// from the hand-written `==` makes two visually different commands compare
    /// equal, and the repaint is silently dropped. Vary each field in turn.
    @Test func everyPaintCommandFieldParticipatesInEquality() {
        let base = PaintCommand(kind: .rect, x: 1, y: 2, w: 3, h: 4)

        var mutations: [(String, PaintCommand)] = []
        func vary(_ name: String, _ mutate: (inout PaintCommand) -> Void) {
            var copy = base
            mutate(&copy)
            mutations.append((name, copy))
        }

        vary("kind") { $0.kind = .roundedRect }
        vary("x") { $0.x = 99 }
        vary("y") { $0.y = 99 }
        vary("w") { $0.w = 99 }
        vary("h") { $0.h = 99 }
        vary("radius") { $0.radius = 99 }
        vary("strokeWidth") { $0.strokeWidth = 99 }
        vary("fontSize") { $0.fontSize = 99 }
        vary("color") { $0.color = Color(r: 0, g: 0, b: 0, a: 1) }
        vary("imageHandle") { $0.imageHandle = 99 }
        vary("textLayoutHandle") { $0.textLayoutHandle = 99 }
        vary("effectHandle") { $0.effectHandle = 99 }
        vary("payloadOffset") { $0.payloadOffset = 99 }
        vary("payloadLength") { $0.payloadLength = 99 }
        vary("stroke") { $0.stroke = true }
        vary("antialias") { $0.antialias = false }
        vary("evenOddFill") { $0.evenOddFill = true }
        vary("shading") { $0.shading = .linearGradient }
        vary("blend") { $0.blend = .multiply }
        vary("alpha") { $0.alpha = 0.5 }
        vary("blurSigma") { $0.blurSigma = 99 }
        vary("saturation") { $0.saturation = 99 }

        for (name, mutated) in mutations {
            #expect(mutated != base, "\(name) must participate in equality")
        }
    }

    @Test func onlyAColorOverEverythingMakesAPaintingOpaque() {
        func isOpaque(_ commands: [PaintCommand]) -> Bool {
            PaintContentStore.Content(commands: commands, width: 40, height: 20).isOpaque
        }
        let cover = PaintCommand(
            kind: .rect, x: 0, y: 0, w: 40, h: 20, color: Color(r: 1, g: 0, b: 0, a: 1))
        let spot = PaintCommand(
            kind: .roundedRect, x: 4, y: 4, w: 9, h: 9, radius: 3,
            color: Color(r: 1, g: 1, b: 1, a: 0.5))
        #expect(isOpaque([cover]))
        #expect(isOpaque([spot, cover, spot]))
        #expect(!isOpaque([spot]))
        #expect(!isOpaque([]))
        func isOpaque(_ change: (inout PaintCommand) -> Void) -> Bool {
            var changed = cover
            change(&changed)
            return isOpaque([changed])
        }
        #expect(
            isOpaque {
                $0.x = -1; $0.w = 41
            })
        #expect(!isOpaque { $0.w = 39.5 })
        #expect(!isOpaque { $0.y = 0.5 })
        #expect(!isOpaque { $0.color = Color(r: 1, g: 0, b: 0, a: 0.9) })
        #expect(!isOpaque { $0.alpha = 0.9 })
        #expect(!isOpaque { $0.stroke = true })
        #expect(!isOpaque { $0.kind = .image })
        #expect(!isOpaque { $0.shading = .linearGradient })
        #expect(!isOpaque { $0.blurSigma = 1 })
        // Every command of a graphics context carries a transform.
        #expect(isOpaque { $0.transform = PaintTransform(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0) })
        #expect(!isOpaque { $0.transform = PaintTransform(a: 1, b: 0, c: 0, d: 1, tx: 1, ty: 0) })
        #expect(!isOpaque { $0.transform = PaintTransform(a: 0.5, b: 0, c: 0, d: 1, tx: 0, ty: 0) })
        #expect(!isOpaque { $0.transform = PaintTransform(a: 1, b: 1, c: 0, d: 1, tx: 0, ty: 0) })
        #expect(
            isOpaque {
                $0.w = 20
                $0.transform = PaintTransform(a: 2, b: 0, c: 0, d: 1, tx: 0, ty: 0)
            })
        // Something can erase it, or keep it from covering everything.
        var eraser = spot
        eraser.blend = .dstOut
        #expect(!isOpaque([cover, eraser]))
        #expect(!isOpaque([PaintCommand(kind: .clipPath), cover]))
        #expect(isOpaque([cover, PaintCommand(kind: .clipPath), spot]))
    }

    /// Two commands differing only in which slice of the payload blob they
    /// reference must not compare equal — the case that would otherwise drop a
    /// repaint when a view redraws a different path at the same size.
    @Test func distinctPayloadSlicesAreNotEqual() {
        let a = PaintCommand(
            kind: .rect, x: 0, y: 0, w: 10, h: 10, payloadOffset: 0, payloadLength: 16)
        let b = PaintCommand(
            kind: .rect, x: 0, y: 0, w: 10, h: 10, payloadOffset: 16, payloadLength: 16)
        #expect(a != b, "distinct payload slices")
    }
}
