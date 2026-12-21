import Foundation
import Nucleus

#if canImport(AndroidCore) || canImport(AndroidJNI) || canImport(Renderer) || canImport(SwiftJava)
#error("implementation modules must stay private")
#endif

@main
struct Probe: App {
    var body: some Scene {
        WindowGroup("SDK Consumer") {
            SwitchRoot()
        }
    }
}

private final class SwitchRoot: Control {
    private let detail = View()
    private let field = TextField()

    override init() {
        super.init()
        guard let files = uiContext.services.filesDirectory else {
            fatalError("Missing probe files directory")
        }
        let resource = try! String(contentsOfFile: files + "/trail.txt", encoding: .utf8)
        let path = files + "/note.txt"
        field.placeholderString = resource.trimmingCharacters(in: .newlines)
        field.backgroundColor =
            field.placeholderString == "Harbor Trail"
            ? Color(0.95, 0.85, 0.6, 1) : Color(0, 0, 0, 1)
        if FileManager.default.fileExists(atPath: path) {
            field.stringValue = try! String(contentsOfFile: path, encoding: .utf8)
        }
        let saved = Color(0.1, 0.7, 0.3, 1)
        backgroundColor = field.stringValue == "Pier" ? saved : Color(0.1, 0.3, 0.7, 1)
        field.onChange = { [weak self] field in
            try! field.stringValue.write(toFile: path, atomically: true, encoding: .utf8)
            if field.stringValue == "Pier" { self?.backgroundColor = saved }
        }
        addSubview(field)
        detail.backgroundColor = Color(0.7, 0.3, 0.1, 1)
        onPrimaryAction { [weak self] _ in
            guard let self else { return }
            addSubview(detail)
            detail.frame = bounds
        }
    }

    override func layout() {
        detail.frame = bounds
        field.frame = Rect(
            x: 8, y: bounds.size.height * 0.25 - 20, width: bounds.size.width - 16, height: 40)
    }
}
