package import NucleusGraphics

/// Where an attached output sits in the desktop and how it is driven.
package struct OutputAttachment: Sendable, Equatable {
    /// The timing the output is driven at; changing it takes a modeset.
    package var mode: OutputModeChoice
    package var logicalX: Double
    package var logicalY: Double
    package var logicalWidth: Double
    package var logicalHeight: Double
    package var fractionalScale: Double
    /// The requested variable-refresh state; nil leaves the backend's default.
    package var adaptiveSync: Bool?
    /// How the display shows color, which its final pass converts into.
    package var color: OutputColorState

    package init(
        mode: OutputModeChoice,
        logicalX: Double, logicalY: Double, logicalWidth: Double, logicalHeight: Double,
        fractionalScale: Double, adaptiveSync: Bool?, color: OutputColorState
    ) {
        self.color = color
        self.mode = mode
        self.logicalX = logicalX
        self.logicalY = logicalY
        self.logicalWidth = logicalWidth
        self.logicalHeight = logicalHeight
        self.fractionalScale = fractionalScale
        self.adaptiveSync = adaptiveSync
    }
}

/// One inventory's device changes. The backend must either install all
/// of them or leave every old binding intact.
package struct OutputDeviceChanges {
    package struct Update {
        package let output: ConnectedOutput
        package let attachment: OutputAttachment
        package init(_ output: ConnectedOutput, _ attachment: OutputAttachment) {
            self.output = output
            self.attachment = attachment
        }
    }
    package let generation: UInt64
    package var disable: Set<UInt64> = []
    package var replace: [Update] = []
    package var adjust: [Update] = []
    package var retiring: Set<UInt64> { disable.union(replace.map { $0.output.id }) }

    package init(generation: UInt64) { self.generation = generation }
}

/// Try the existing assignment, then remove optional plane pressure
/// before exploring explicit layouts for the same modes and formats.
/// The current compositor has only primary and cursor planes, neither
/// optional. A device test always sees the whole assignment.
enum DeviceLayoutSearch {
    enum Layout: Equatable {
        case withOverlay
        case composed
        case explicit(UInt64)
    }

    static func validate(
        modifiers: [UInt64: [UInt64]], overlays: Set<UInt64>,
        test: ([UInt64: Layout]) -> Bool
    ) -> Bool {
        let ids = modifiers.keys.sorted()
        var choices = Dictionary(uniqueKeysWithValues: ids.map { ($0, Layout.composed) })
        if !overlays.isEmpty {
            var initial = choices
            for id in overlays { initial[id] = .withOverlay }
            if test(initial) { return true }
        }
        if test(choices) { return true }
        // No Cartesian product allocation. A single compatible layout
        // already ran in the composed proposal.
        func search(_ index: Int) -> Bool {
            for position in index..<ids.count {
                let id = ids[position]
                for modifier in modifiers[id] ?? [] {
                    choices[id] = .explicit(modifier)
                    if test(choices) || search(position + 1) { return true }
                }
                choices[id] = .composed
            }
            return false
        }
        return search(0)
    }
}
