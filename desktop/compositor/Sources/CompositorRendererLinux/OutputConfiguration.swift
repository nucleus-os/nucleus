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

/// The assignments to test a device with, in order: the existing one, then
/// one without optional plane pressure, then explicit layouts for the same
/// modes and formats. The current compositor has only primary and cursor
/// planes, neither optional. Each assignment covers every output, because a
/// device test always sees the whole device.
struct DeviceLayoutSearch: Sequence, IteratorProtocol {
    enum Layout: Equatable {
        case withOverlay
        case composed
        case explicit(UInt64)
    }

    private let composed: [UInt64: Layout]
    /// The assignments that choose no layout.
    private var unchosen: [[UInt64: Layout]]
    /// The outputs with other layouts to choose from. Emptied once every
    /// combination was tried.
    private var outputs: [(id: UInt64, modifiers: [UInt64])]
    /// The layouts the last assignment chose: which output, and which of its
    /// modifiers, in output order.
    private var chosen: [(output: Int, modifier: Int)] = []

    /// - Parameters:
    ///   - modifiers: For each output, the layouts beside the one it has.
    ///   - overlays: The outputs whose overlay plane could be given up.
    init(modifiers: [UInt64: [UInt64]], overlays: Set<UInt64>) {
        composed = modifiers.mapValues { _ in .composed }
        unchosen = [composed]
        if !overlays.isEmpty {
            var initial = composed
            for id in overlays { initial[id] = .withOverlay }
            unchosen.insert(initial, at: 0)
        }
        outputs = modifiers.filter { !$0.value.isEmpty }.map { ($0.key, $0.value) }
            .sorted { $0.0 < $1.0 }
    }

    mutating func next() -> [UInt64: Layout]? {
        if !unchosen.isEmpty { return unchosen.removeFirst() }
        guard chooseNext() else { return nil }
        var layouts = composed
        for choice in chosen {
            let output = outputs[choice.output]
            layouts[output.id] = .explicit(output.modifiers[choice.modifier])
        }
        return layouts
    }

    /// Choose for one output more; else another layout for the last one; else
    /// for the output after it. Nothing holds the product of all choices.
    private mutating func chooseNext() -> Bool {
        let following = chosen.last.map { $0.output + 1 } ?? 0
        if following < outputs.count {
            chosen.append((following, 0))
            return true
        }
        while let last = chosen.popLast() {
            if last.modifier + 1 < outputs[last.output].modifiers.count {
                chosen.append((last.output, last.modifier + 1))
                return true
            }
            if last.output + 1 < outputs.count {
                chosen.append((last.output + 1, 0))
                return true
            }
        }
        outputs.removeAll()
        return false
    }
}
