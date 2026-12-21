internal import NucleusUI

func coastColor(_ rgb: UInt32, _ alpha: Float = 1) -> Color {
    Color(Float(rgb >> 16 & 255) / 255, Float(rgb >> 8 & 255) / 255, Float(rgb & 255) / 255, alpha)
}

/// A pair of retained illustrations share the same coastline. The compositor
/// dissolves between them without asking the UI thread to redraw the paths.
final class CapeIllustration: View {
    private enum Part { case coast, water, boat, beam }
    private let night: Bool
    private let part: Part
    private var details: [CapeIllustration] = []
    private var started = false

    convenience init(night: Bool) {
        self.init(night: night, part: .coast)
        let parts: [Part] = night ? [.water, .boat, .beam] : [.water, .boat]
        for part in parts {
            let detail = CapeIllustration(night: night, part: part)
            details.append(detail)
            addSubview(detail)
        }
    }

    private init(night: Bool, part: Part) {
        self.night = night
        self.part = part
        super.init()
        isHitTestingEnabled = false
    }

    override func layout() {
        for detail in details {
            detail.frame = Rect(
                x: detail.frame.origin.x, y: 0, width: bounds.size.width, height: bounds.size.height
            )
            if !detail.started && window != nil {
                detail.started = true
                detail.move(outbound: true)
            }
        }
    }

    // Only the endpoints need UI work. Resizing redraws the path in the
    // new coordinate space without resetting its retained position.
    private func move(outbound: Bool) {
        let property: AnimatableProperty
        let low, high, duration: Double
        switch part {
        case .boat:
            (property, low, high, duration) = (.positionX, 0, 22, 13)
        case .water:
            (property, low, high, duration) = (.positionX, 0, 4, 1.7)
        case .beam:
            (property, low, high, duration) = (.opacity, 1, 0.18, 2.8)
        case .coast:
            return
        }
        animate(
            property, from: outbound ? low : high, to: outbound ? high : low,
            timing: AnimationTiming(duration: duration)
        ) { [weak self] outcome in
            guard let self, outcome == .completed, window != nil else { return }
            move(outbound: !outbound)
        }
    }

    override func draw(in g: GraphicsContext) {
        let width = bounds.size.width
        let height = bounds.size.height
        guard width > 0, height > 0 else { return }
        g.scaleBy(x: width / 360, y: height / 320)
        func point(_ x: Double, _ y: Double) -> Point { Point(x: x, y: y) }
        func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> Rect {
            Rect(x: x, y: y, width: w, height: h)
        }
        func tone(_ day: UInt32, _ dark: UInt32) -> Color { coastColor(night ? dark : day) }
        func disc(_ x: Double, _ y: Double, _ r: Double, _ color: Color) {
            var p = Path()
            let rx = r * height / 320 * 360 / width
            p.addEllipse(in: rect(x - rx, y - r, 2 * rx, 2 * r))
            g.fill(p, with: .color(color))
        }
        func shape(_ color: Color, _ points: (Double, Double)...) {
            var p = Path()
            p.move(to: point(points[0].0, points[0].1))
            for (x, y) in points.dropFirst() { p.addLine(to: point(x, y)) }
            p.close()
            g.fill(p, with: .color(color))
        }
        func band(_ top: Double, _ bottom: Double, _ colors: [Color]) {
            let stops = colors.enumerated().map {
                GradientStop(
                    location: Double($0.offset) / Double(colors.count - 1), color: $0.element)
            }
            g.fill(
                rect(0, top, 360, bottom - top),
                with: .linearGradient(from: point(0, top), to: point(0, bottom), stops: stops))
        }
        // Keep the glints in register when resizing or dissolving between skies.
        var seed: UInt32 = 871
        func sample() -> Double {
            seed = seed &* 1664525 &+ 1013904223
            return Double(seed) / Double(UInt32.max)
        }
        let ink = tone(0x22263e, 0x0b1c32)
        switch part {
        case .water:
            for _ in 0..<104 {
                let depth = sample()
                let y = 197 + depth * depth * 76
                let length = 2 + sample() * (24 - 17 * depth)
                let x = 218 + (sample() - 0.5) * (24 + depth * 21)
                g.fill(
                    rect(x - length / 2, y, length, 0.4 + sample() * 0.95),
                    with: .color(coastColor(night ? 0xc1ecff : 0xffdf94, 0.74)))
            }
            return
        case .boat:
            // The boat and its broken reflection share the same waterline.
            shape(ink, (126, 230), (154, 230), (149, 234), (130, 234))
            g.fill(rect(140, 205, 1, 25), with: .color(ink))
            shape(tone(0xffe8bf, 0x9abacf), (139, 207), (139, 228), (127, 228))
            shape(tone(0xffbc79, 0x698fac), (142, 211), (142, 228), (152, 228))
            for i in 0..<6 {
                g.fill(
                    rect(129 + sample() * 10, 235 + Double(i) * 1.7, 14 - Double(i), 0.8),
                    with: .color(coastColor(0x10172b, 0.42)))
            }
            return
        case .beam:
            if night {
                var beam = Path()
                beam.move(to: point(286, 130))
                beam.addLine(to: point(64, 105))
                beam.addLine(to: point(64, 174))
                beam.close()
                g.fill(
                    beam,
                    with: .linearGradient(
                        from: point(286, 130), to: point(64, 140),
                        stops: [
                            .init(location: 0, color: coastColor(0xffeda3, 0.68)),
                            .init(location: 1, color: coastColor(0xfff3c5, 0)),
                        ]))
            }
            return
        case .coast:
            break
        }
        band(
            0, 196,
            [
                tone(0x14263f, 0x060e24), tone(0x514765, 0x102549), tone(0xd97b66, 0x255177),
                tone(0xffc279, 0x72abbf),
            ])
        let light = tone(0xffedac, 0xe0faff)
        if night {
            for i in 0..<78 {
                let x = Double((i * 113 + 41) % 358)
                let y = Double((i * i * 17 + i * 11 + 13) % 154)
                if x > 204 || y > 128 || y < 44 {
                    disc(x, y, i % 6 == 0 ? 1.1 : 0.55, coastColor(0xffffff, 0.8))
                }
            }
        }
        let sunY: Double = night ? 100 : 162
        let radius: Double = night ? 21 : 31
        for i in 1...4 { disc(218, sunY, radius + Double(i * 10), coastColor(0xfff4c1, 0.052)) }
        disc(218, sunY, radius, light)
        if !night {
            for (x, y) in [(136.0, 147.0), (151, 139), (163, 151)] {
                var bird = Path()
                bird.move(to: point(x - 6, y - 2))
                bird.addQuadCurve(to: point(x, y + 1), control: point(x - 2, y - 3))
                bird.addQuadCurve(to: point(x + 6, y - 3), control: point(x + 1, y - 3))
                g.stroke(bird, with: .color(coastColor(0x432f44)))
            }
        }
        shape(
            tone(0xb86962, 0x396687), (0, 131), (43, 150), (62, 148), (85, 164), (103, 160),
            (139, 176), (154, 175), (192, 196), (0, 196))
        shape(
            tone(0x754963, 0x203b63), (0, 141), (26, 153), (41, 166), (75, 170), (99, 182),
            (123, 184), (141, 196), (0, 196))
        band(
            196, 320,
            [
                tone(0xf79c68, 0x5388a6), tone(0x90576a, 0x184161), tone(0x323451, 0x0f233d),
                coastColor(0x0c1b28),
            ])
        for _ in 0..<105 {
            g.fill(
                rect(sample() * 360, 198 + sample() * 83, 3 + sample() * 18, 0.7),
                with: .color(coastColor(0xffffff, 0.19)))
        }
        shape(ink, (0, 168), (46, 184), (56, 195), (90, 199), (106, 206), (89, 210), (0, 212))
        let wall = tone(0xffdfad, 0x83b1c9)
        let red = tone(0xd24c34, 0x384465)
        shape(wall, (282, 138), (294, 138), (300, 190), (276, 190))
        shape(red, (281, 147), (295, 147), (296, 157), (280, 157))
        shape(red, (278, 170), (298, 170), (299, 181), (277, 181))
        shape(coastColor(0x162237, 0.48), (289, 138), (294, 138), (300, 190), (291, 190))
        g.fill(rect(279, 135, 18, 4), with: .color(ink))
        g.fill(rect(282, 125, 12, 10), with: .color(ink))
        g.fill(rect(284, 126, 8, 8), with: .color(coastColor(0xffe78a)))
        shape(ink, (278, 125), (288, 116), (298, 125))
        g.fill(rect(287.5, 111, 1, 9), with: .color(ink))
        disc(288, 130, 14, coastColor(0xffec98, night ? 0.22 : 0.08))
        g.fill(rect(302, 177, 20, 11), with: .color(wall))
        shape(red, (299, 177), (308, 169), (318, 169), (324, 177))
        shape(
            ink, (360, 162), (322, 184), (282, 184), (264, 191), (260, 207), (240, 220), (360, 224))
        shape(tone(0x594056, 0x142e48), (282, 184), (264, 191), (260, 207), (271, 198))
        let foreground = coastColor(0x0c1b28)
        func pine(_ x: Double, _ y: Double, _ h: Double) {
            g.fill(rect(x - 0.7, y - h, 1.4, h), with: .color(foreground))
            for level in 0..<4 {
                let w = h * (0.09 + Double(level) * 0.03)
                let top = y - h + Double(level) * h * 0.16
                shape(foreground, (x, top), (x - w, top + h * 0.36), (x + w, top + h * 0.36))
            }
        }
        for i in 0..<13 {
            pine(Double(i * 7), 237 + Double(i * 3), Double(84 - i * 5 + i * 23 % 29))
        }
        for i in 0..<10 {
            pine(310 + Double(i * 6), 209 - Double(i * 2), Double(16 + i * 5 + i * 19 % 21))
        }
        shape(
            foreground, (0, 214), (42, 221), (94, 259), (143, 269), (191, 298), (243, 292),
            (270, 273), (288, 275), (329, 247), (360, 239), (360, 320), (0, 320))
    }
}
