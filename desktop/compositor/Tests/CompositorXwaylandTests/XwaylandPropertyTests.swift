import Testing
@unsafe import CompositorXcbC

@testable import CompositorXwayland

@Suite struct XwaylandPropertyTests {
    @Test func atomLookup() {
        #expect(AtomId._NET_WM_STATE.wireName == "_NET_WM_STATE")
        #expect(AtomId.WL_SURFACE_SERIAL.wireName == "WL_SURFACE_SERIAL")
        var table = AtomTable()
        #expect(table[._NET_WM_PID] == 0)
        #expect(table.id(of: 0) == nil)
        #expect(table.id(of: 999) == nil)
        for (index, atom) in AtomId.allCases.enumerated() {
            table[atom] = UInt32(index + 1)
        }
        for (index, atom) in AtomId.allCases.enumerated() {
            #expect(table[atom] == UInt32(index + 1))
            #expect(table.id(of: UInt32(index + 1)) == atom)
        }
    }

    /// Synthesize a property reply: a zeroed xcb_get_property_reply_t header
    /// followed by `value` bytes (xcb_get_property_value returns the bytes right
    /// after the struct). `value_len` is set in element units (format/8).
    private func withReply(
        type: xcb_atom_t,
        format: UInt8,
        value: [UInt8],
        valueLength: UInt32? = nil,
        responseUnits: UInt32? = nil,
        _ body: (PropReply) -> Void
    ) {
        let stride = MemoryLayout<xcb_get_property_reply_t>.stride
        let units = responseUnits ?? UInt32((value.count + 3) / 4)
        let payloadCapacity = max(value.count, Int(units) * 4)
        let byteCount = stride + payloadCapacity
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: byteCount, alignment: MemoryLayout<xcb_get_property_reply_t>.alignment)
        defer { unsafe raw.deallocate() }
        let reply = unsafe raw.bindMemory(to: xcb_get_property_reply_t.self, capacity: 1)
        unsafe reply.initialize(to: xcb_get_property_reply_t())
        unsafe reply.pointee.response_type = 1
        unsafe reply.pointee.format = format
        unsafe reply.pointee.type = type
        unsafe reply.pointee.length = units
        let unit = max(1, Int(format) / 8)
        unsafe reply.pointee.value_len = valueLength ?? UInt32(value.count / unit)
        let payload = unsafe raw.advanced(by: stride)
        unsafe payload.initializeMemory(as: UInt8.self, repeating: 0, count: payloadCapacity)
        value.withUnsafeBytes { bytes in
            if let base = bytes.baseAddress {
                unsafe payload.copyMemory(from: base, byteCount: value.count)
            }
        }
        unsafe body(UnsafePointer(reply))
    }

    private func u32le(_ vals: [UInt32]) -> [UInt8] {
        var b: [UInt8] = []
        for v in vals {
            b.append(UInt8(v & 0xff))
            b.append(UInt8((v >> 8) & 0xff))
            b.append(UInt8((v >> 16) & 0xff))
            b.append(UInt8((v >> 24) & 0xff))
        }
        return b
    }

    @Test func properties() {
        // text / class
        unsafe withReply(type: XCB_ATOM_STRING.rawValue, format: 8, value: Array("hello".utf8)) {
            let result = unsafe parseTextProperty($0)
            #expect(result == "hello")
        }
        unsafe withReply(type: XCB_ATOM_STRING.rawValue, format: 8, value: []) {
            let result = unsafe parseTextProperty($0)
            #expect(result == nil)
        }
        unsafe withReply(
            type: XCB_ATOM_STRING.rawValue, format: 8, value: Array("xterm\u{0}XTerm\u{0}".utf8)
        ) {
            let (inst, cls) = unsafe parseWmClass($0)
            if inst != "xterm" || cls != "XTerm" {
                Issue.record("wm_class = (\(inst ?? "nil"), \(cls ?? "nil"))")
            }
        }

        // cardinal
        unsafe withReply(type: XCB_ATOM_CARDINAL.rawValue, format: 32, value: u32le([12345])) {
            let result = unsafe parseCardinal($0)
            #expect(result == 12345)
        }
        unsafe withReply(type: XCB_ATOM_CARDINAL.rawValue, format: 8, value: [1]) {
            let result = unsafe parseCardinal($0)
            #expect(result == nil)
        }
        unsafe withReply(
            type: XCB_ATOM_CARDINAL.rawValue, format: 32, value: [], valueLength: 1,
            responseUnits: 0
        ) {
            let result = unsafe parseCardinal($0)
            #expect(result == nil)
        }
        unsafe withReply(
            type: XCB_ATOM_CARDINAL.rawValue, format: 32, value: u32le([1]),
            valueLength: .max
        ) {
            let result = unsafe parseCardinal($0)
            #expect(result == nil)
        }

        // motif decorations
        // flags = MWM_HINTS_DECORATIONS(2), decorations field (vals[2]) = 0 → off.
        unsafe withReply(
            type: XCB_ATOM_CARDINAL.rawValue, format: 32, value: u32le([2, 0, 0, 0, 0])
        ) {
            let result = unsafe parseMotifDecorationsOff($0)
            #expect(result)
        }
        unsafe withReply(
            type: XCB_ATOM_CARDINAL.rawValue, format: 32, value: u32le([2, 0, 1, 0, 0])
        ) {
            let result = unsafe parseMotifDecorationsOff($0)
            #expect(!result)
        }
        unsafe withReply(
            type: XCB_ATOM_CARDINAL.rawValue, format: 32, value: u32le([2, 0, 0, 0]),
            valueLength: 5
        ) {
            let result = unsafe parseMotifDecorationsOff($0)
            #expect(!result)
        }

        // atom list (type gating)
        unsafe withReply(type: XCB_ATOM_ATOM.rawValue, format: 32, value: u32le([10, 20, 30])) {
            let result = unsafe parseAtomList($0)
            #expect(result == [10, 20, 30])
        }
        unsafe withReply(type: XCB_ATOM_NONE.rawValue, format: 0, value: []) {
            let result = unsafe parseAtomList($0)
            #expect(result == [])
        }
        unsafe withReply(type: XCB_ATOM_STRING.rawValue, format: 8, value: [1]) {
            let result = unsafe parseAtomList($0)
            #expect(result == nil)
        }
        unsafe withReply(
            type: XCB_ATOM_ATOM.rawValue, format: 32, value: u32le([10]), valueLength: .max
        ) {
            let result = unsafe parseAtomList($0)
            #expect(result == nil)
        }

        // WM_PROTOCOLS classification
        var atoms = AtomTable()
        atoms[.WM_DELETE_WINDOW] = 100
        atoms[.WM_TAKE_FOCUS] = 101
        atoms[._NET_WM_PING] = 102
        atoms[._NET_WM_SYNC_REQUEST] = 103
        unsafe withReply(type: XCB_ATOM_ATOM.rawValue, format: 32, value: u32le([100, 102])) {
            let p = unsafe parseProtocols($0, atoms)
            if p
                != WmProtocols(deleteWindow: true, takeFocus: false, ping: true, syncRequest: false)
            {
                Issue.record("protocols \(String(describing: p))")
            }
        }

        // readSurfaceProperty dispatch into a surface
        atoms[.WM_NAME] = 200
        atoms[._NET_WM_NAME] = 201
        atoms[.WM_CLASS] = 202
        atoms[._NET_WM_PID] = 203
        let surface = XwaylandSurface(windowID: 0x42, overrideRedirect: false)
        unsafe withReply(type: XCB_ATOM_STRING.rawValue, format: 8, value: Array("Editor".utf8)) {
            unsafe readSurfaceProperty(atoms, surface, 201, $0)  // _NET_WM_NAME
        }
        unsafe withReply(type: XCB_ATOM_CARDINAL.rawValue, format: 32, value: u32le([4242])) {
            unsafe readSurfaceProperty(atoms, surface, 203, $0)  // _NET_WM_PID
        }
        if surface.title != "Editor" || surface.pid != 4242 {
            Issue.record(
                "dispatch title=\(surface.title ?? "nil") pid=\(String(describing: surface.pid))")
        }

        // The UTF-8 name is the title while the window has one, whichever
        // was set first; a client that removes it keeps its ICCCM name.
        unsafe withReply(type: XCB_ATOM_STRING.rawValue, format: 8, value: Array("Plain".utf8)) {
            unsafe readSurfaceProperty(atoms, surface, 200, $0)  // WM_NAME
        }
        #expect(surface.title == "Editor")
        unsafe withReply(type: XCB_ATOM_NONE.rawValue, format: 0, value: []) {
            unsafe readSurfaceProperty(atoms, surface, 201, $0)  // _NET_WM_NAME removed
        }
        #expect(surface.title == "Plain")

        // icccm-helper parsers: default on empty + one positive size-hints
        unsafe withReply(type: XCB_ATOM_NONE.rawValue, format: 0, value: []) {
            let normal = unsafe parseNormalHints($0)
            #expect(normal == SizeHints())
            let wm = unsafe parseWmHints($0)
            #expect(wm == WmHints())
            let result = unsafe parseTransientFor($0)
            #expect(result == nil)
        }
        // WM_NORMAL_HINTS wire layout: 18 longs. flags at [0]; min_w/min_h at [5..6],
        // max_w/max_h at [7..8] (after the 4 obsolete x/y/w/h fields).
        let P_MIN: UInt32 = 1 << 4
        let P_MAX: UInt32 = 1 << 5
        var hints = [UInt32](repeating: 0, count: 18)
        hints[0] = P_MIN | P_MAX
        hints[5] = 100
        hints[6] = 200
        hints[7] = 300
        hints[8] = 400
        unsafe withReply(type: XCB_ATOM_WM_SIZE_HINTS.rawValue, format: 32, value: u32le(hints)) {
            let sh = unsafe parseNormalHints($0)
            if sh.minWidth != 100 || sh.minHeight != 200 || sh.maxWidth != 300
                || sh.maxHeight != 400
            {
                Issue.record("size hints \(sh)")
            }
        }

        hints[5] = UInt32.max
        hints[6] = UInt32(Int32.max)
        unsafe withReply(type: XCB_ATOM_WM_SIZE_HINTS.rawValue, format: 32, value: u32le(hints)) {
            let size = unsafe parseNormalHints($0)
            #expect(size.minWidth == 0)
            #expect(size.minHeight == UInt16.max)
        }

        // USSize is the second flag: the user chose the size.
        hints[0] = 1 << 1
        unsafe withReply(type: XCB_ATOM_WM_SIZE_HINTS.rawValue, format: 32, value: u32le(hints)) {
            let chosen = unsafe parseNormalHints($0)
            #expect(chosen.userSize)
            #expect(chosen.userPosition == nil)
        }

        // USPosition is the first flag. PWinGravity, the tenth, says that the
        // last field names the gravity.
        for (flags, gravity) in [(1, WindowGravity.northWest), (1 | 1 << 9, .static)] {
            hints[0] = UInt32(flags)
            hints[17] = WindowGravity.static.rawValue
            unsafe withReply(
                type: XCB_ATOM_WM_SIZE_HINTS.rawValue, format: 32, value: u32le(hints)
            ) {
                let chosen = unsafe parseNormalHints($0)
                #expect(chosen.userPosition == gravity)
            }
        }
    }

    /// A frame has its titlebar above the content, which grows it from the
    /// point the gravity names.
    @Test func gravityKeepsAPointOfTheWindowWhereItsClientPutIt() {
        func offset(_ gravity: WindowGravity) -> [Double] {
            let offset = gravity.frameOffset(top: 28, left: 2, bottom: 4, right: 6)
            return [offset.x, offset.y]
        }
        #expect(offset(.northWest) == [0, 0])
        #expect(offset(.north) == [-4, 0])
        #expect(offset(.center) == [-4, -16])
        #expect(offset(.southEast) == [-8, -32])
        #expect(offset(.static) == [-2, -28])
    }

    @Test func theLargestSizeWithinALimitKeepsTheWindowsStepsAndMinimum() {
        // No hints: the limit itself.
        #expect(SizeHints().largestSize(within: 1000, 700) == (1000, 700))

        // A terminal's cells: 9 by 18 past a 4 by 6 base, at least 2 cells.
        var terminal = SizeHints()
        terminal.baseWidth = 4
        terminal.baseHeight = 6
        terminal.incWidth = 9
        terminal.incHeight = 18
        terminal.minWidth = 22
        terminal.minHeight = 42
        // 110 columns and 38 rows are the most that fit.
        #expect(terminal.largestSize(within: 1000, 700) == (994, 690))
        // Under its minimum the window keeps its minimum.
        #expect(terminal.largestSize(within: 10, 20) == (22, 42))

        // Steps without a base count from the minimum.
        var stepped = SizeHints()
        stepped.minWidth = 100
        stepped.minHeight = 50
        stepped.incWidth = 30
        stepped.incHeight = 30
        #expect(stepped.largestSize(within: 175, 50) == (160, 50))
    }

    @Test func theNearestSizeKeepsTheWindowsStepsAndLimits() {
        #expect(SizeHints().nearestSize(301, 77) == (301, 77))

        var stepped = SizeHints()
        stepped.minWidth = 100
        stepped.minHeight = 50
        stepped.maxWidth = 190
        stepped.incWidth = 30
        #expect(stepped.nearestSize(174, 60) == (160, 60))
        #expect(stepped.nearestSize(175, 60) == (190, 60))
        #expect(stepped.nearestSize(400, 10) == (190, 50))
    }
}
