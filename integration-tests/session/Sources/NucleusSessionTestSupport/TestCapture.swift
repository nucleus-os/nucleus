import Foundation
package import NucleusControlProtocol

/// An output's capture: its pixels as 8-bit BGRA rows.
package struct TestCapture: Sendable {
    package let width: Int
    package let height: Int
    package let stride: Int
    package let pixels: [UInt8]

    package init(_ capture: ControlCapture, pixels: [UInt8]) {
        self.init(
            width: Int(capture.width), height: Int(capture.height), stride: Int(capture.stride),
            pixels: pixels)
    }

    package init(width: Int, height: Int, stride: Int, pixels: [UInt8]) {
        self.width = width
        self.height = height
        self.stride = stride
        self.pixels = pixels
    }

    /// The pixel at `x`, `y` as red, green, and blue.
    package func color(x: Int, y: Int) -> TestColor {
        let offset = y * stride + x * 4
        return TestColor(red: pixels[offset + 2], green: pixels[offset + 1], blue: pixels[offset])
    }

    /// The smallest rectangle holding every pixel within `tolerance` of
    /// `color`, and how many there are; nil when none is.
    package func bounds(
        of color: TestColor, tolerance: Int = 6
    ) -> (minX: Int, minY: Int, maxX: Int, maxY: Int, count: Int)? {
        var minX = Int.max
        var minY = Int.max
        var maxX = -1
        var maxY = -1
        var count = 0
        for y in 0..<height {
            for x in 0..<width where self.color(x: x, y: y).isNear(color, tolerance: tolerance) {
                minX = min(minX, x)
                minY = min(minY, y)
                maxX = max(maxX, x)
                maxY = max(maxY, y)
                count += 1
            }
        }
        return count == 0 ? nil : (minX, minY, maxX, maxY, count)
    }

    /// Write the capture as a PPM under the temporary directory's
    /// `nucleus-session-captures`, for a failing test to leave behind; its
    /// path.
    package func keep(named name: String) -> String {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nucleus-session-captures")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(
            name.map { $0.isLetter || $0.isNumber ? $0 : "-" } + ".ppm")
        try? portablePixmap().write(to: file)
        return file.path
    }

    /// The capture as a binary PPM, for a failing test to leave behind.
    package func portablePixmap() -> Data {
        var data = Data("P6\n\(width) \(height)\n255\n".utf8)
        data.reserveCapacity(data.count + width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let pixel = color(x: x, y: y)
                data.append(contentsOf: [pixel.red, pixel.green, pixel.blue])
            }
        }
        return data
    }
}

/// An 8-bit sRGB color.
package struct TestColor: Equatable, Sendable, CustomStringConvertible {
    package let red: UInt8
    package let green: UInt8
    package let blue: UInt8

    package init(red: UInt8, green: UInt8, blue: UInt8) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// `#RRGGBB`, as kitty's options spell it.
    package var description: String {
        "#" + [red, green, blue].map { String($0, radix: 16).leftPadded(to: 2) }.joined()
    }

    package func isNear(_ other: TestColor, tolerance: Int) -> Bool {
        abs(Int(red) - Int(other.red)) <= tolerance
            && abs(Int(green) - Int(other.green)) <= tolerance
            && abs(Int(blue) - Int(other.blue)) <= tolerance
    }
}

extension String {
    fileprivate func leftPadded(to length: Int) -> String {
        String(repeating: "0", count: max(0, length - count)) + self
    }
}
