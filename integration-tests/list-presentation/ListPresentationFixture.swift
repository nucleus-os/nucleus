import Bitmeadow

@main
struct ListPresentationFixture: App {
    var body: some Scene {
        WindowGroup("List presentation") { Content() }
    }
}

@MainActor
private final class Content: View {
    private let cover = ImageView()
    private let field = TextField()
    private let scroll = ListView()

    override init() {
        super.init()
        cover.accessibilityLabel = "Sunset above the coastal shelf"
        cover.source = .resource(
            "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAGAAAAAwCAMAAADZyI/9AAAAJ1BMVEUUOFYmWWxbXmCsjW7VonT5tHdAh5gZWGQ7hI01dYe1uZJmxbdWrKhzzn+XAAABQElEQVRYw+2W27aDIAxECQQoyP9/77FWerwQGLy8dDnPsreTFFeVevLkp0PasGWj6R68ZpvD+ga+scsY+UF3rCDbdVgWOEf+NL9icO+8OmsYu480JTenR6FtKboucC7Ak+KigFsCuAbZcqgtwGpoQaARAVLDCAIDCpo1WBAwLGjUsFJK+5IEtesHN6DgnCwYJyXUwHbgwwSpCaRJAb+imd4WFBfeugeeFuebglKN6k2m9WFEsKshf4todxQTTBv3/xYTYxyGuFkxhcI5WJCT0rBI/E6LQ/l5UJDW3K2DjXhSHQYvkioEJYEBLiRRG243uOJ4hUDzt+gceOeYyP4TdQ0485PLYH+tII1/THwxJwVJJp8UpNQAHxW0X/mo4L2/LjIs6H1lWNA9DFgA769bcM0rFwTjMML15Cy4C/wI4PwB+BNT73LmGpQAAAAASUVORK5CYII="
        )
        field.accessibilityLabel = "Observation"
        scroll.rowHeight = 60
        scroll.makeRow = { [context = uiContext] in context.construct { Label() } }
        scroll.configureRow = { row, _, index in
            (row as? Label)?.text = "Item \(index)"
        }
        scroll.updateRowState = { row, state in
            row.backgroundColor = state.isSelected ? Color(0.09, 0.34, 0.33, 1) : Color(0, 0, 0, 0)
        }
        addSubview(cover)
        addSubview(field)
        addSubview(scroll)
        scroll.applySnapshot(try! CollectionSnapshot(ids: Array(0..<12)))
    }

    override func layout() {
        let width = max(260, min(720, bounds.size.width - 48))
        let left = (bounds.size.width - width) / 2
        cover.frame = Rect(x: left + width - 108, y: 65, width: 108, height: 54)
        field.frame = Rect(x: left, y: 144, width: width, height: 44)
        scroll.frame = Rect(x: left, y: 340, width: width, height: max(1, bounds.size.height - 364))
    }
}
