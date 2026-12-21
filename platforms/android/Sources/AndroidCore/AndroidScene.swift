internal import AndroidC
internal import AndroidPresentation
internal import NucleusApp
internal import NucleusUI
internal import NucleusPresentation
internal import RenderModel

private struct ReferenceApplication: App {
    var body: some Scene {
        WindowGroup("Android") { ReferenceView() }
    }
}

/// The signed fixture uses the same coastal image as ListPresentationFixture.
/// Its solid regions give the emulator stable samples outside glyph edges.
private final class ReferenceView: View {
    private let title = Label("Coastal trail")
    private let photo = ImageView()
    private let button = Button(title: "Select trail")
    private let marker = View()
    private let field = TextField()
    private let inputStatus = View()
    private let scroll = ScrollView()
    private let document = View()
    private let rows = [Label("01   Shore"), Label("02   Cliffs"), Label("03   Summit")]

    override init() {
        super.init()
        backgroundColor = Color(0, 1, 0, 1)
        title.textColor = Color(1, 1, 1, 1)
        title.backgroundColor = Color(0, 0, 0, 1)
        title.fontSize = 18
        photo.source = .resource(
            "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAGAAAAAwCAMAAADZyI/9AAAAJ1BMVEUUOFYmWWxbXmCsjW7VonT5tHdAh5gZWGQ7hI01dYe1uZJmxbdWrKhzzn+XAAABQElEQVRYw+2W27aDIAxECQQoyP9/77FWerwQGLy8dDnPsreTFFeVevLkp0PasGWj6R68ZpvD+ga+scsY+UF3rCDbdVgWOEf+NL9icO+8OmsYu480JTenR6FtKboucC7Ak+KigFsCuAbZcqgtwGpoQaARAVLDCAIDCpo1WBAwLGjUsFJK+5IEtesHN6DgnCwYJyXUwHbgwwSpCaRJAb+imd4WFBfeugeeFuebglKN6k2m9WFEsKshf4todxQTTBv3/xYTYxyGuFkxhcI5WJCT0rBI/E6LQ/l5UJDW3K2DjXhSHQYvkioEJYEBLiRRG243uOJ4hUDzt+gceOeYyP4TdQ0485PLYH+tII1/THwxJwVJJp8UpNQAHxW0X/mo4L2/LjIs6H1lWNA9DFgA769bcM0rFwTjMML15Cy4C/wI4PwB+BNT73LmGpQAAAAASUVORK5CYII="
        )
        marker.backgroundColor = Color(1, 1, 0, 1)
        button.onPress { [weak self] _ in
            guard let self else { return }
            marker.animate(.opacity, from: 1, to: 0, timing: AnimationTiming(duration: 0.25)) {
                [weak self] outcome in
                if outcome == .completed { self?.backgroundColor = Color(0, 0, 1, 1) }
            }
        }
        scroll.documentView = document
        for (index, row) in rows.enumerated() {
            row.backgroundColor = index == 0 ? Color(0, 1, 1, 1) : Color(1, 0, 1, 1)
            row.textColor = Color(0, 0, 0, 1)
            row.fontSize = 12
            document.addSubview(row)
        }
        field.backgroundColor = Color(1, 1, 1, 1)
        field.onChange = { [weak self] field in
            let color: Color
            switch field.stringValue {
            case "trail": color = Color(1, 0, 0, 1)
            case "trailx": color = Color(1, 1, 1, 1)
            default: color = Color(0, 0, 0, 1)
            }
            self?.inputStatus.backgroundColor = color
        }
        addSubview(field)
        addSubview(inputStatus)
        addSubview(title)
        addSubview(photo)
        addSubview(button)
        addSubview(marker)
        addSubview(scroll)
    }

    override func layout() {
        let width = bounds.size.width
        field.frame = Rect(x: 20, y: 252, width: 200, height: 48)
        inputStatus.frame = Rect(x: 250, y: 252, width: 75, height: 48)
        title.frame = Rect(x: 20, y: 60, width: 160, height: 55)
        photo.frame = Rect(x: 200, y: 55, width: 128, height: 64)
        button.frame = Rect(x: 20, y: 155, width: 200, height: 82.5)
        marker.frame = Rect(x: 250, y: 155, width: 75, height: 82.5)
        scroll.frame = Rect(x: 20, y: 375, width: max(0, width - 40), height: 180)
        document.frame = Rect(x: 0, y: 0, width: max(0, width - 40), height: 270)
        for (index, row) in rows.enumerated() {
            row.frame = Rect(x: 0, y: Double(index * 90), width: max(0, width - 40), height: 90)
        }
    }
}

/// The UI looper owns the application across surface changes. Dispatch
/// owns its main descriptor for the process, independent of any one view.
@MainActor
final class AndroidScene {
    private nonisolated static let mainQueue = nucleus_android_install_main_queue()
    private(set) var application: AndroidApplication?
    private var launched = false
    private var closed = false

    nonisolated init() {}

    func start(_ channel: AndroidRenderChannel) {
        guard !launched, !closed else { return }
        launched = true
        precondition(Self.mainQueue == 1)
        let uiThread = nucleus_android_current_thread_id()
        Task { @MainActor [weak self, channel] in
            precondition(nucleus_android_current_thread_id() == uiThread)
            guard let self, !closed else { return }
            do {
                application = try AndroidApplication(
                    ReferenceApplication.self, resources: channel.resources
                ) { [weak channel] in
                    channel?.requestFrame()
                }
                channel.requestFrame()
            } catch {
                preconditionFailure("Android application launch failed: \(error)")
            }
        }
    }

    func receiveTouch(_ event: TouchEvent) {
        application?.touch(
            action: event.action, x: event.x, y: event.y, time: event.event_time_nanos)
    }

    func frame(
        _ target: FrameTarget, generation: Int64, width: Int32, height: Int32,
        scale: Double, settled: UInt64?
    ) -> ScenePublication? {
        do {
            return try application?.frame(
                target, generation: generation, width: width, height: height,
                scale: scale, settled: settled)
        } catch {
            preconditionFailure("Android frame failed: \(error)")
        }
    }

    func close() {
        closed = true
        application?.close()
        application = nil
    }
}
