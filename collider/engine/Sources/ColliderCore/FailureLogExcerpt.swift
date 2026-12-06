import Foundation

/// The lines of a failed task's log that say why it failed.
///
/// A failing compile prints its diagnostic and then pages of build-system
/// epilogue, so the trailing lines of the output rarely contain the error. The
/// excerpt finds the first diagnostics in the log's final window instead: each
/// line a compiler, CMake, Ninja, or an interpreter uses to announce a failure,
/// with the lines that follow it, because those carry the source excerpt and
/// notes. Only the final window is read, so a multi-gigabyte log costs a
/// bounded read, and the failure that ended the task is always inside it.
public enum FailureLogExcerpt {
    static let markers = [
        "error:", "error[", "FAILED:", "CMake Error", "fatal:", "panic:",
        "Traceback (most recent call last)",
    ]

    public static func lines(
        inLogAt path: String,
        maximumLines: Int = 24,
        contextLines: Int = 4,
        windowBytes: Int = 4 << 20
    ) -> [String] {
        guard let handle = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return [] }
        let start = size > UInt64(windowBytes) ? size - UInt64(windowBytes) : 0
        guard (try? handle.seek(toOffset: start)) != nil,
            let data = try? handle.readToEnd()
        else { return [] }
        var text = String(decoding: data, as: UTF8.self)
        if start > 0, let newline = text.firstIndex(of: "\n") {
            text = String(text[text.index(after: newline)...])
        }
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map(clean)
        if lines.last?.isEmpty == true { lines.removeLast() }
        return excerpt(
            from: lines,
            maximumLines: maximumLines,
            contextLines: contextLines)
    }

    static func excerpt(
        from lines: [String],
        maximumLines: Int,
        contextLines: Int
    ) -> [String] {
        var selected: [String] = []
        var index = 0
        while index < lines.count, selected.count < maximumLines {
            guard isDiagnostic(lines[index]) else {
                index += 1
                continue
            }
            if !selected.isEmpty { selected.append("...") }
            let end = min(lines.count, index + 1 + contextLines)
            for line in lines[index..<end] where selected.count < maximumLines {
                selected.append(line)
            }
            index = end
        }
        return selected.last == "..." ? selected.dropLast() : selected
    }

    static func isDiagnostic(_ line: String) -> Bool {
        markers.contains { line.contains($0) }
    }

    /// Terminal colour sequences and over-long lines are presentation, not
    /// content; both are removed so the excerpt reads the same in a terminal,
    /// a CI log, and a JSON record.
    static func clean(_ line: Substring) -> String {
        var result = ""
        var iterator = line.makeIterator()
        while let character = iterator.next() {
            if character == "\u{1B}" {
                while let next = iterator.next(), !next.isLetter {}
                continue
            }
            if character != "\r" { result.append(character) }
        }
        return result.count > 400 ? String(result.prefix(400)) + "…" : result
    }
}
