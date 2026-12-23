import Foundation
import Nucleus

/// A list of 10,000 rows for the list scrolling profile. The rows are dark
/// and of nearly equal brightness, so a fling never flashes on a display
/// someone watches.
@MainActor
final class ScrollingList: ListView {
    struct Options {
        /// Rows differ in height, by the lines of their detail text.
        var variable: Bool
        /// Rows carry an icon and an image beside their text.
        var rich: Bool
        /// The main actor works 20 ms of every 50.
        var busy: Bool
        /// The main thread stops 500 ms after a gesture begins, until this
        /// file exists.
        var stall: String?

        init(arguments: [String]) {
            variable = arguments.contains("--variable")
            rich = arguments.contains("--rich")
            busy = arguments.contains("--busy")
            stall = arguments.firstIndex(of: "--stall").map { arguments[$0 + 1] }
        }
    }

    static let rowTotal = 10_000
    /// Distinct images, cycled through by the rows, so a long scroll meets
    /// images it has not decoded and a scroll back meets those it has.
    private static let imageTotal = 512

    private let options: Options
    private let images: [String]
    private var made = 0
    private var configured = 0
    /// How often the main thread had slept, and the time, as a glide began.
    private var glide: (wakes: Int, time: UInt64)?
    private var imagesLoaded = 0
    private var load: Task<Void, Never>?
    private var hasStalled = false

    init(options: Options) {
        self.options = options
        images = options.rich ? RowImage.write(count: Self.imageTotal) : []
        super.init()
        backgroundColor = Color(0.09, 0.09, 0.10, 1)
        rowHeight = 64
        if options.variable {
            measureRow = { [weak self] item, _ in
                guard let self, let index = item.id.rowIndex else { return 64 }
                return self.height(ofRow: index)
            }
        }
        makeRow = { [weak self, context = uiContext] in
            self?.made += 1
            return context.construct { ScrollingRow() }
        }
        configureRow = { [weak self] view, _, index in
            guard let self, let row = view as? ScrollingRow else { return }
            configured += 1
            row.show(
                index: index, lines: lines(ofRow: index),
                image: images.isEmpty ? nil : images[index % images.count]
            ) { [weak self] in self?.imagesLoaded += 1 }
        }
        // Nothing follows the offset, so that a glide runs as it does in most
        // applications. The End key moves the list without an interaction.
        onSelectionChange = { [weak self] _ in
            Task { @MainActor in
                guard let self, self.interactionPhase == .idle else { return }
                self.report()
            }
        }
        onInteractionPhaseChange = { [weak self] _ in
            guard let self else { return }
            if interactionPhase == .decelerating {
                glide = (Self.wakes(), DispatchTime.now().uptimeNanoseconds)
            }
            if interactionPhase == .idle { report() }
            if interactionPhase == .dragging, let stall = options.stall, !hasStalled {
                hasStalled = true
                Task {
                    try? await Task.sleep(for: .milliseconds(500))
                    Self.stall(until: stall)
                }
            }
        }
        applySnapshot(try! CollectionSnapshot(ids: Array(0..<Self.rowTotal)))
        if options.busy {
            load = Task {
                while !Task.isCancelled {
                    Self.work(milliseconds: 20)
                    try? await Task.sleep(for: .milliseconds(30))
                }
            }
        }
    }

    isolated deinit { load?.cancel() }

    private static func stall(until file: String) {
        FileHandle.standardOutput.write(Data("stalled\n".utf8))
        let end = DispatchTime.now() + .seconds(30)
        while !FileManager.default.fileExists(atPath: file), DispatchTime.now() < end {
            Thread.sleep(forTimeInterval: 0.01)
        }
        FileHandle.standardOutput.write(Data("resumed\n".utf8))
    }

    /// Holds the main actor, as a long callback does.
    private static func work(milliseconds: UInt64) {
        let end = DispatchTime.now().uptimeNanoseconds + milliseconds * 1_000_000
        while DispatchTime.now().uptimeNanoseconds < end {}
    }

    private func lines(ofRow index: Int) -> Int { options.variable ? 1 + index * 7 % 3 : 1 }
    private func height(ofRow index: Int) -> Double { 44 + 20 * Double(lines(ofRow: index)) }

    /// How often this process's main thread has gone to sleep.
    private static func wakes() -> Int {
        let status = (try? String(contentsOfFile: "/proc/self/status", encoding: .utf8)) ?? ""
        return status.split(separator: "\n").first { $0.hasPrefix("voluntary_ctxt_switches") }
            .flatMap { $0.split(separator: "\t").last }.flatMap { Int($0) } ?? 0
    }

    /// The list at rest: where it stopped, what it cost since the last
    /// report, and the first row that is whole on screen, for a capture to
    /// check. Written only at rest, so reporting costs no scrolled frame.
    private func report() {
        let top = contentOffset.y
        let first =
            visibleRowRange().first { offset(forRow: $0) >= top } ?? visibleRowRange().lowerBound
        let y = offset(forRow: first) - top
        let wakes = glide.map { Self.wakes() - $0.wakes } ?? 0
        let glided = glide.map { (DispatchTime.now().uptimeNanoseconds - $0.time) / 1_000_000 } ?? 0
        glide = nil
        FileHandle.standardOutput.write(
            Data(
                "rest offset \(top) maximum \(maximumOffset.y) glided \(glided) wakes \(wakes) made \(made) configured \(configured) images \(imagesLoaded) first \(first) y \(y) height \(height(forRow: first)) viewport \(bounds.size.height) time \(DispatchTime.now().uptimeNanoseconds)\n"
                    .utf8))
        (made, configured, imagesLoaded) = (0, 0, 0)
    }
}

extension CollectionItemID {
    /// The row a list built from row numbers gave this identity.
    @MainActor fileprivate var rowIndex: Int? {
        rowNumbers[self]
    }
}

/// Row numbers by identity, which hides the value it was made from.
@MainActor
private let rowNumbers: [CollectionItemID: Int] = Dictionary(
    uniqueKeysWithValues: (0..<ScrollingList.rowTotal).map { (CollectionItemID($0), $0) })

/// A tag whose color names the row, an icon, an image and two texts.
@MainActor
private final class ScrollingRow: View {
    private let title = Label()
    private let detail = Label()
    private let image = ImageView()
    private var index = 0
    private var loaded: (() -> Void)?

    override init() {
        super.init()
        title.fontSize = 15
        title.textColor = Color(0.52, 0.53, 0.56, 1)
        detail.fontSize = 12
        detail.textColor = Color(0.38, 0.39, 0.42, 1)
        for view in [title, detail, image] { addSubview(view) }
        image.onLoadStateChange = { [weak self] state in
            if case .loaded = state { self?.loaded?() }
        }
    }

    func show(index: Int, lines: Int, image path: String?, loaded: @escaping () -> Void) {
        self.index = index
        self.loaded = loaded
        title.text = "\(Self.subjects[index % Self.subjects.count]) \(index)"
        detail.numberOfLines = lines
        detail.text = (0..<lines).map { "\(Self.details[(index + $0) % Self.details.count])" }
            .joined(separator: "\n")
        image.isHidden = path == nil
        image.source = path.map { .resource($0) }
        setNeedsLayout()
        setNeedsDisplay()
    }

    override func layout() {
        super.layout()
        let left = image.isHidden ? 28.0 : 124.0
        let width = max(1, bounds.size.width - left - 16)
        image.frame = Rect(x: 60, y: 8, width: 48, height: 48)
        title.frame = Rect(x: left, y: 10, width: width, height: 22)
        detail.frame = Rect(x: left, y: 34, width: width, height: max(1, bounds.size.height - 40))
    }

    override func draw(in context: GraphicsContext) {
        // The tag spells the row number in base 16, two levels apart.
        func level(_ shift: Int) -> Float { Float(40 + 2 * ((index >> shift) & 15)) / 255 }
        context.fill(
            Rect(x: 0, y: 0, width: 16, height: bounds.size.height),
            with: .color(Color(level(0), level(4), level(8), 1)))
        context.fill(
            Rect(x: 28, y: bounds.size.height - 1, width: bounds.size.width - 28, height: 1),
            with: .color(Color(0.13, 0.13, 0.14, 1)))
        guard !image.isHidden else { return }
        var icon = Path()
        switch index % 3 {
        case 0: icon.addEllipse(in: Rect(x: 28, y: 22, width: 20, height: 20))
        case 1: icon.addRoundedRect(Rect(x: 28, y: 22, width: 20, height: 20), radius: 5)
        default:
            icon.move(to: Point(x: 38, y: 21))
            icon.addLine(to: Point(x: 49, y: 42))
            icon.addLine(to: Point(x: 27, y: 42))
            icon.close()
        }
        context.fill(icon, with: .color(Color(0.27, 0.30, 0.33, 1)))
    }

    private static let subjects = [
        "Harbor survey", "Tide table", "Field notes", "Signal log", "Orchard plan",
        "Ferry manifest", "Garden index",
    ]
    private static let details = [
        "Measured at the north marker before noon", "Two entries need a second reading",
        "Filed with the spring collection", "Copied from the paper ledger",
        "No change since the last visit",
    ]
}

/// Small distinct PNG files, written before the window opens so that no
/// scrolled frame pays for making them, and kept for the next run.
private enum RowImage {
    static func write(count: Int) -> [String] {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nucleus-scrolling-list")
        try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (0..<count).map { index in
            let file = directory.appendingPathComponent("\(index).png")
            if !FileManager.default.fileExists(atPath: file.path) {
                try! png(index).write(to: file, options: .atomic)
            }
            return file.path
        }
    }

    /// A 96 by 96 gradient of muted colors that `index` names.
    private static func png(_ index: Int) -> Data {
        let side = 96
        var raw: [UInt8] = []
        raw.reserveCapacity(side * (side * 3 + 1))
        for y in 0..<side {
            raw.append(0)
            for x in 0..<side {
                raw.append(UInt8(48 + (index & 15) + x / 8))
                raw.append(UInt8(48 + (index >> 4 & 15) + y / 8))
                raw.append(UInt8(56 + (index >> 8 & 15)))
            }
        }
        func big(_ value: Int) -> [UInt8] {
            [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
        }
        var file: [UInt8] = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]
        func chunk(_ type: String, _ body: [UInt8]) {
            let content = Array(type.utf8) + body
            file += big(body.count) + content + big(Int(crc(content)))
        }
        chunk("IHDR", big(side) + big(side) + [8, 2, 0, 0, 0])
        // One stored block holds the whole image: under 64 KiB.
        let length = raw.count
        let low = UInt8(length & 255)
        let high = UInt8(length >> 8)
        var (a, b) = (1, 0)
        for byte in raw {
            a = (a + Int(byte)) % 65_521
            b = (b + a) % 65_521
        }
        chunk("IDAT", [0x78, 0x01, 1, low, high, ~low, ~high] + raw + big(b << 16 | a))
        chunk("IEND", [])
        return Data(file)
    }

    private static func crc(_ bytes: [UInt8]) -> UInt32 {
        ~bytes.reduce(~UInt32(0)) { sum, byte in
            (0..<8).reduce(sum ^ UInt32(byte)) { value, _ in
                value & 1 == 1 ? value >> 1 ^ 0xedb8_8320 : value >> 1
            }
        }
    }
}
