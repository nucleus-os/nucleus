internal import FramePlanning
internal import NucleusGraphics
package import RenderModel

/// What draws onto a page. A page never changes hands: a recording's pass
/// writes back the pixels around those it draws, and would undo what the
/// processor wrote there meanwhile.
package enum PageWriter {
    /// The recording being made, once the queue reaches it.
    case recording
    /// The processor, at once, in memory the device samples.
    case processor
}

/// Where on a page, an image that small paintings share, one of them goes.
package struct PaintPlace<Image> {
    package let writer: PageWriter
    /// Nil while the page is still to be made. It then holds nothing outside
    /// `area`, and has to be clear there.
    package let page: Image?
    /// The pixels of each side of the page.
    package let side: Int32
    /// The painting's pixels on it, which nothing else lies in.
    package let area: RegionRect
    /// Whether nothing was drawn there since the page was made.
    package let isClear: Bool
}

/// The pages of one device. An interface has many small texts, and a page
/// spares each an image, a pass to draw it and a batch to show it.
///
/// What leaves a page can still be read by the recording being made, so its
/// place is given away only after that. An earlier recording reads the place
/// before a later one draws there, as both run on one queue. The processor
/// waits for no queue: its places are given away once the device finished the
/// last recording that reads them.
struct PaintPages<Image> {
    final class Page {
        let number: UInt64
        let image: Image
        let lease: ImageStorage.Lease
        let range: ContentRange
        let writer: PageWriter
        fileprivate var shelves: PageShelves
        fileprivate var count = 1
        /// The places that paintings left, and the last recording to read each.
        fileprivate var vacated: [(area: RegionRect, read: UInt64)] = []
        fileprivate var isNew = true

        fileprivate init(
            number: UInt64, image: Image, lease: ImageStorage.Lease, range: ContentRange,
            writer: PageWriter, shelves: PageShelves
        ) {
            self.number = number
            self.image = image
            self.lease = lease
            self.range = range
            self.writer = writer
            self.shelves = shelves
        }

        /// Whether what `recording` read can be drawn over in a later one.
        /// The device finished every recording through `finished`.
        func canReplace(readBy recording: UInt64, finished: UInt64) -> Bool {
            writer == .recording || recording <= finished
        }

        /// Whether the few paintings left here should move to an older page.
        var isSparse: Bool {
            let side = UInt64(shelves.side)
            return !isNew && shelves.taken * 8 < side * side
        }

        func start(at area: RegionRect) -> PaintPlace<Image> {
            PaintPlace(
                writer: writer, page: image, side: shelves.side, area: area, isClear: isNew)
        }
    }

    /// The most pixels a painting on a page has, and the longest it is. A
    /// larger one costs little more by itself.
    private static var mostPixels: UInt64 { 1 << 17 }
    private static var longest: Int32 { 1024 }
    private static var smallestSide: Int32 { 256 }
    private static var largestSide: Int32 { 2048 }

    /// Oldest first. A painting goes to the first that has room, so later ones
    /// empty.
    private var pages: [Page] = []
    /// The encoder binds these by number after their last painting leaves.
    /// They can no longer take paintings. Storage accounts for their leases
    /// as retiring until the queue finishes with them.
    private var closing: [Page] = []
    private var made: UInt64 = 0

    func page(_ number: UInt64) -> Page? {
        pages.first { $0.number == number } ?? closing.first { $0.number == number }
    }

    static func takes(_ key: PaintKey) -> Bool {
        key.area == nil && fits(width: key.width, height: key.height)
    }

    static func fits(width: Int32, height: Int32) -> Bool {
        width > 0 && height > 0 && max(width, height) <= longest
            && UInt64(width) * UInt64(height) <= mostPixels
    }

    /// A place for `key` on one of the `writer`'s pages, before page `number`
    /// when that is given.
    mutating func place(
        _ key: PaintKey, by writer: PageWriter, before number: UInt64? = nil
    ) -> (Page, RegionRect)? {
        for index in pages.indices {
            if pages[index].number == number { return nil }
            guard pages[index].range == key.range, pages[index].writer == writer,
                let area = pages[index].shelves.place(
                    width: key.held.width, height: key.held.height)
            else { continue }
            pages[index].count += 1
            return (pages[index], area)
        }
        return nil
    }

    /// The page to be made for `key`, and its place there. Each is larger than
    /// the last, so that there are few, and small ones where there is little.
    func newPage(
        for key: PaintKey, by writer: PageWriter
    ) -> (shelves: PageShelves, area: RegionRect) {
        var side = max(Self.smallestSide, key.held.width, key.held.height)
        if let last = pages.last(where: { $0.range == key.range && $0.writer == writer }) {
            side = max(side, min(last.shelves.side * 2, Self.largestSide))
        }
        side = Int32(UInt32(side).nextPowerOfTwo)
        var shelves = PageShelves(side: side)
        guard let area = shelves.place(width: key.held.width, height: key.held.height)
        else { preconditionFailure("a page too small for its first painting") }
        return (shelves, area)
    }

    mutating func add(
        _ image: Image, _ shelves: PageShelves, range: ContentRange, writer: PageWriter,
        lease: ImageStorage.Lease
    ) -> Page {
        made += 1
        let page = Page(
            number: made, image: image, lease: lease, range: range, writer: writer,
            shelves: shelves)
        pages.append(page)
        return page
    }

    /// A painting leaves `area`, which `recording` was the last to read. The
    /// last one takes the page out of use.
    mutating func vacate(
        _ area: RegionRect, readBy recording: UInt64, of page: Page, in storage: ImageStorage
    ) {
        page.count -= 1
        guard page.count == 0 else {
            page.vacated.append((area, recording))
            return
        }
        pages.removeAll { $0 === page }
        if storage.isRecorded(page.lease) { closing.append(page) }
        storage.release(page.lease)
    }

    /// The page gave way with all it held.
    mutating func remove(_ lease: ImageStorage.Lease) {
        pages.removeAll { $0.lease == lease }
    }

    /// The recording being made was submitted, or came to nothing. The device
    /// finished every one through `finished`.
    mutating func settle(finished: UInt64) {
        closing.removeAll(keepingCapacity: true)
        for page in pages {
            page.isNew = false
            page.vacated.removeAll { place in
                guard page.canReplace(readBy: place.read, finished: finished) else { return false }
                page.shelves.vacate(place.area)
                return true
            }
        }
    }

    mutating func removeAll() {
        pages.removeAll()
        closing.removeAll()
    }
}

/// Lays rectangles out on a square, in shelves of about their height. Text
/// comes in few heights, so little is lost.
struct PageShelves {
    private struct Shelf {
        var top: Int32
        var height: Int32
        /// The free parts, left to right, none of which touch.
        var free: [Range<Int32>]
    }

    let side: Int32
    /// Top to bottom, without a gap. No two empty ones are neighbors.
    private var shelves: [Shelf] = []
    /// The pixels that are given out.
    private(set) var taken: UInt64 = 0

    init(side: Int32) { self.side = side }

    private var end: Int32 { shelves.last.map { $0.top + $0.height } ?? 0 }

    private func isEmpty(_ shelf: Shelf) -> Bool { shelf.free == [0..<side] }

    mutating func place(width: Int32, height: Int32) -> RegionRect? {
        guard width > 0, height > 0, width <= side, height <= side else { return nil }
        // Group nearby heights so they can use the same shelf. Keep the
        // padding below one eighth of a row, even for short lines of text.
        let step: Int32 =
            switch height {
            case ...16: 1
            case ...32: 2
            case ...64: 4
            default: 8
            }
        let tall = min((height + step - 1) & ~(step - 1), side)
        var spare: Int?
        for index in shelves.indices where shelves[index].height >= tall {
            if isEmpty(shelves[index]) {
                spare = spare ?? index
            } else if shelves[index].height == tall,
                let area = take(width: width, height: height, on: index)
            {
                return area
            }
        }
        if let spare {
            let shelf = shelves[spare]
            if shelf.height > tall {
                shelves[spare].height = tall
                shelves.insert(
                    Shelf(top: shelf.top + tall, height: shelf.height - tall, free: shelf.free),
                    at: spare + 1)
            }
            return take(width: width, height: height, on: spare)
        }
        guard end + tall <= side else { return nil }
        shelves.append(Shelf(top: end, height: tall, free: [0..<side]))
        return take(width: width, height: height, on: shelves.count - 1)
    }

    private mutating func take(width: Int32, height: Int32, on index: Int) -> RegionRect? {
        guard let part = shelves[index].free.firstIndex(where: { $0.count >= width })
        else { return nil }
        let range = shelves[index].free[part]
        if range.count == width {
            shelves[index].free.remove(at: part)
        } else {
            shelves[index].free[part] = (range.lowerBound + width)..<range.upperBound
        }
        let area = RegionRect(
            x: range.lowerBound, y: shelves[index].top, width: width, height: height)
        taken += area.pixelCount
        return area
    }

    /// Give back `area`, as `place` returned it.
    mutating func vacate(_ area: RegionRect) {
        guard let index = shelves.firstIndex(where: { $0.top == area.y }) else {
            preconditionFailure("nothing was placed at \(area)")
        }
        taken -= area.pixelCount
        var range = area.x..<(area.x + area.width)
        var free = shelves[index].free
        var part = free.firstIndex { $0.lowerBound >= range.upperBound } ?? free.count
        if part < free.count, free[part].lowerBound == range.upperBound {
            range = range.lowerBound..<free.remove(at: part).upperBound
        }
        if part > 0, free[part - 1].upperBound == range.lowerBound {
            part -= 1
            range = free.remove(at: part).lowerBound..<range.upperBound
        }
        free.insert(range, at: part)
        shelves[index].free = free
        guard isEmpty(shelves[index]) else { return }
        // Empty shelves join, and what is empty below the last is no shelf.
        var first = index
        if index + 1 < shelves.count, isEmpty(shelves[index + 1]) {
            shelves[index].height += shelves.remove(at: index + 1).height
        }
        if index > 0, isEmpty(shelves[index - 1]) {
            shelves[index - 1].height += shelves.remove(at: index).height
            first = index - 1
        }
        if first == shelves.count - 1 { shelves.removeLast() }
    }
}

extension UInt32 {
    /// The lowest power of two that is no less.
    fileprivate var nextPowerOfTwo: UInt32 {
        self <= 1 ? 1 : 1 << (32 - (self - 1).leadingZeroBitCount)
    }
}
