import Foundation
import Glibc
import NucleusSessionTestSupport
import Testing

/// kitty, the terminal the Linux role installs, drawn in two flat colors so
/// a capture shows where its content is: its body in `body`, and a tab bar
/// along its bottom edge in `tabBar`.
@MainActor
enum Kitty {
    static let executable = "/usr/bin/kitty"
    static let body = TestColor(red: 0xE0, green: 0x90, blue: 0x30)
    static let tabBar = TestColor(red: 0x30, green: 0xE0, blue: 0x90)

    /// How far `color` is from `body` toward `tabBar`, 0 to 1, when it is
    /// one of the two or a blend of them; nil for any other color.
    static func tabBarWeight(_ color: TestColor) -> Double? {
        // The motion check visits every pixel of every captured frame.
        // Project onto the body-to-bar segment without allocating arrays.
        if color == body { return 0 }
        if color == tabBar { return 1 }
        let r = Double(color.red) - Double(body.red)
        let g = Double(color.green) - Double(body.green)
        let b = Double(color.blue) - Double(body.blue)
        let dr = Double(tabBar.red) - Double(body.red)
        let dg = Double(tabBar.green) - Double(body.green)
        let db = Double(tabBar.blue) - Double(body.blue)
        let length = dr * dr + dg * dg + db * db
        let weight = (r * dr + g * dg + b * db) / length
        guard weight >= -0.03 && weight <= 1.03,
            abs(r - weight * dr) <= 6, abs(g - weight * dg) <= 6, abs(b - weight * db) <= 6
        else { return nil }
        return min(1, max(0, weight))
    }

    /// Start kitty in `session` with window title `title`, running `command`
    /// (a shell that waits, by default), with kitty's `options` added, in
    /// kitty's `startAs` state (`fullscreen`, `maximized`) when given.
    static func launch(
        in session: TestSession, title: String, command: [String] = ["sh", "-c", "sleep 600"],
        options: [String] = [], startAs: String? = nil, debugRendering: Bool = false
    ) throws -> TestClient {
        try #require(
            FileManager.default.isExecutableFile(atPath: executable), "the role installs kitty")
        return try session.launch(
            executable,
            arguments: arguments(
                title: title, command: command, options: options, startAs: startAs,
                debugRendering: debugRendering))
    }

    /// kitty's arguments for a window titled `title` running `command`, as
    /// ``launch(in:title:command:options:startAs:debugRendering:)`` describes.
    static func arguments(
        title: String, command: [String] = ["sh", "-c", "sleep 600"], options: [String] = [],
        startAs: String? = nil, debugRendering: Bool = false
    ) -> [String] {
        let color = body.description
        let bar = tabBar.description
        var arguments: [String] = [
            "--title", title, "--class", title,
            "-o", "linux_display_server=wayland",
            "-o", "background=\(color)", "-o", "foreground=\(color)",
            "-o", "cursor=\(color)", "-o", "cursor_text_color=\(color)",
            "-o", "cursor_blink_interval=0",
            "-o", "window_padding_width=0", "-o", "confirm_os_window_close=0",
            "-o", "update_check_interval=0", "-o", "allow_remote_control=no",
            "-o", "tab_bar_edge=bottom", "-o", "tab_bar_min_tabs=1",
            "-o", "tab_bar_margin_height=0 0", "-o", "tab_bar_background=\(bar)",
            "-o", "tab_bar_margin_color=\(bar)",
            "-o", "active_tab_background=\(bar)", "-o", "active_tab_foreground=\(bar)",
            "-o", "inactive_tab_background=\(bar)", "-o", "inactive_tab_foreground=\(bar)",
            "-o", "background_opacity=1",
        ]
        arguments += options.flatMap { ["-o", $0] }
        if let startAs { arguments += ["--start-as", startAs] }
        if debugRendering { arguments.append("--debug-rendering") }
        return arguments + ["--"] + command
    }
}
