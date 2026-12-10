package import NucleusCompositorServerTypes
import NucleusTypes

// `LogicalRect`/`RenderRect`/`PixelSize`/`UsableArea`/`DisplayMode` (Display.swift),
// `WindowEdgeInsets` (WindowChrome.swift), and `RequestedSpecialMode` (Spaces.swift)
// are the generated wire types themselves — `.wireValue`/`init(wireValue:)` are
// identity and the callers use the value directly. The converters below cover the
// domain types that are not identical to their wire form.

extension WindowRect {
    package init(wireValue c: WireWindowRect) {
        self.init(x: c.x, y: c.y, width: c.width, height: c.height)
    }

    package var wireValue: WireWindowRect {
        var c = WireWindowRect()
        c.x = x
        c.y = y
        c.width = width
        c.height = height
        return c
    }
}
