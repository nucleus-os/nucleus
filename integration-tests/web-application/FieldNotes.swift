import Nucleus

@main
struct FieldNotes: App {
    var body: some Scene {
        WindowGroup("Field Notes") { Notebook(services: NotebookProvider()) }
    }
}

@MainActor
private final class Notebook: View {
    private let section = Label("FIELD NOTES     /     COASTAL SURVEY")
    private let heading = Label("Tide pools")
    private let field = TextField()
    private let add = Button(title: "Add note")
    private let scroll = ScrollView()
    private let paper = View()
    // Append-only storage gives each observation a stable identity even
    // when a new entry changes its position or its row leaves the viewport.
    private var notes: [String] = []
    private var mounted: [Int: Label] = [:]
    private let find = Button(title: "Find")
    private let copy = Button(title: "Copy")
    private let paste = Button(title: "Paste")
    private let query = TextField()
    private var searching = false
    private var matches: [Int] = []
    private var match = 0
    private var transfer: Task<Void, Never>?
    private let count = Label()
    private let cover = ImageView()
    private let toggle = Button(title: "Hide cover")
    private var pulse: FrameRequest?

    private let services: any NotebookServices
    private let status = Label("Restoring…")
    private let receive = Button(title: "Import")
    private var storage: Task<Void, Never>?
    private var request: Task<Void, Never>?
    private var sampleCount = 0
    private var savedCount = 0
    private var restored = false
    private var retrySave = false

    init(services: any NotebookServices) {
        self.services = services
        super.init()
        section.fontSize = 13
        section.textColor = Color(0.41, 0.87, 0.79, 1)
        heading.fontSize = 36
        field.placeholderString = "Record an observation…"
        field.placeholderColor = Color(0.67, 0.71, 0.77, 1)
        field.font = .systemFont(ofSize: 17)
        cover.accessibilityLabel = "Sunset above the coastal shelf"
        cover.source = .resource(
            "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAGAAAAAwCAMAAADZyI/9AAAAJ1BMVEUUOFYmWWxbXmCsjW7VonT5tHdAh5gZWGQ7hI01dYe1uZJmxbdWrKhzzn+XAAABQElEQVRYw+2W27aDIAxECQQoyP9/77FWerwQGLy8dDnPsreTFFeVevLkp0PasGWj6R68ZpvD+ga+scsY+UF3rCDbdVgWOEf+NL9icO+8OmsYu480JTenR6FtKboucC7Ak+KigFsCuAbZcqgtwGpoQaARAVLDCAIDCpo1WBAwLGjUsFJK+5IEtesHN6DgnCwYJyXUwHbgwwSpCaRJAb+imd4WFBfeugeeFuebglKN6k2m9WFEsKshf4todxQTTBv3/xYTYxyGuFkxhcI5WJCT0rBI/E6LQ/l5UJDW3K2DjXhSHQYvkioEJYEBLiRRG243uOJ4hUDzt+gceOeYyP4TdQ0485PLYH+tII1/THwxJwVJJp8UpNQAHxW0X/mo4L2/LjIs6H1lWNA9DFgA769bcM0rFwTjMML15Cy4C/wI4PwB+BNT73LmGpQAAAAASUVORK5CYII="
        )
        field.accessibilityLabel = "Observation"
        query.accessibilityLabel = "Find observation"
        query.placeholderString = "Find in notes…"
        query.font = field.font
        query.isHidden = true
        count.fontSize = 14
        count.textColor = section.textColor
        status.fontSize = 14
        status.textColor = section.textColor
        receive.isEnabled = false
        receive.onPress { [weak self] _ in self?.receiveObservation() }
        scroll.documentView = paper
        for item: View in [
            section, heading, cover, field, query, add, count, toggle, find, copy, paste, status,
            receive, scroll,
        ] {
            addSubview(item)
        }
        let image = cover.source
        toggle.onPress { [weak self] _ in
            guard let self else { return }
            // Clearing the source cancels this view's in-flight image request.
            cover.source = cover.source == nil ? image : nil
            toggle.title = cover.source == nil ? "Show cover" : "Hide cover"
            cover.accessibilityLabel = cover.source == nil ? nil : "Sunset above the coastal shelf"
        }
        find.onPress { [weak self] _ in self?.toggleSearch() }
        copy.onPress { [weak self] _ in self?.clipboard(read: false) }
        paste.onPress { [weak self] _ in self?.clipboard(read: true) }
        add.onPress { [weak self] _ in self?.submit() }
        field.onSubmit = { [weak self] _ in self?.submit() }
        field.onChange = { [weak self] _ in self?.showCount() }
        query.onChange = { [weak self] editor in
            guard !editor.hasMarkedText else { return }
            self?.search()
        }
        query.onSubmit = { [weak self] _ in self?.submit() }
        scroll.onScroll = { [weak self] _ in self?.setNeedsLayout() }
        for text in [
            "Low tide    ·    06:12", "شاطئ البحر    ·    08:15", "Café de la mer",
            "A small octopus under the shelf", "Kelp forest    ·    12 m",
            "Pacific sand dollars", "Rock pools after the rain", "Sea stars on basalt",
            "Marea baja    ·    18:24", "Cormorants returning", "Last light on the reef",
            "Bioluminescence    ·    22:10    🌘",
        ].reversed() { prepend(text) }
        sampleCount = notes.count
        restore()
    }

    isolated deinit {}

    override func retainedHierarchyWillDetach() {
        storage?.cancel()
        request?.cancel()
        transfer?.cancel()
        pulse?.cancel()
        super.retainedHierarchyWillDetach()
    }

    private static func valid(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= 4096 && !text.contains(where: { $0.isNewline })
    }

    private func restore() {
        receive.isEnabled = false
        status.text = "Restoring…"
        storage = Task { [weak self, services] in
            do {
                let text = try await services.restore() ?? ""
                let rows =
                    text.isEmpty
                    ? []
                    : text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                guard rows.count <= 1024, rows.allSatisfy(Self.valid) else {
                    throw NotebookError.invalidData
                }
                guard let self, !Task.isCancelled else { return }
                for row in rows { prepend(row) }
                restored = true
                savedCount = notes.count
                storage = nil
                receive.title = "Import"
                receive.isEnabled = true
                status.text = rows.isEmpty ? "Ready" : "Restored"
                if searching { search() }
            } catch {
                guard let self, !Task.isCancelled else { return }
                storage = nil
                status.text = "Cannot restore"
                receive.title = "Retry"
                receive.isEnabled = true
            }
        }
    }

    // Only one write may run. Edits made during it form the next snapshot.
    // Keep unsaved rows visible on failure and never overwrite a failed read.
    private func save() {
        guard restored, storage == nil, savedCount < notes.count else { return }
        let revision = notes.count
        let snapshot = notes.dropFirst(sampleCount).joined(separator: "\n")
        retrySave = false
        receive.title = "Import"
        receive.isEnabled = false
        status.text = "Saving…"
        storage = Task { [weak self, services] in
            do {
                try await services.save(snapshot)
                guard let self, !Task.isCancelled else { return }
                savedCount = revision
                storage = nil
                receive.isEnabled = true
                status.text = "Saved"
                save()
            } catch {
                guard let self, !Task.isCancelled else { return }
                storage = nil
                retrySave = true
                receive.title = "Retry save"
                receive.isEnabled = true
                switch error as? NotebookError {
                case .quota: status.text = "Storage full"
                case .conflict: status.text = "Changed elsewhere"
                default: status.text = "Not saved"
                }
            }
        }
    }

    private func record(_ text: String) -> Bool {
        guard restored else { return false }
        guard Self.valid(text) else {
            status.text = "Invalid observation"
            return false
        }
        let rows = notes.dropFirst(sampleCount)
        guard rows.count < 1024, rows.reduce(text.utf8.count, { $0 + $1.utf8.count + 1 }) <= 65536
        else {
            status.text = "Notebook full"
            return false
        }
        prepend(text)
        scroll.contentOffset = .zero
        if searching { search() }
        save()
        return true
    }

    private func receiveObservation() {
        guard restored else {
            restore()
            return
        }
        if retrySave {
            save()
            return
        }
        if request != nil {
            cancelImport()
            return
        }
        receive.title = "Cancel"
        status.text = "Importing…"
        request = Task { [weak self, services] in
            var text = try? await services.fetchObservation()
            if text?.last?.isNewline == true { text?.removeLast() }
            guard let self, !Task.isCancelled else { return }
            request = nil
            receive.title = "Import"
            if let text { _ = record(text) } else { status.text = "Import failed" }
        }
    }

    private func cancelImport() {
        request?.cancel()
        request = nil
        receive.title = "Import"
        status.text = "Cancelled"
    }

    private func clipboard(read: Bool) {
        transfer?.cancel()
        let editor = searching ? query : field
        _ = window?.makeFirstResponder(editor)
        if !read && editor.selectedRange.isEmpty { editor.selectAllText() }
        // Enter the platform adapter while the initiating event is active.
        transfer = Task.immediate { [weak self] in
            let success = read ? await editor.paste() : await editor.copySelection()
            guard !Task.isCancelled else { return }
            self?.count.text = success ? (read ? "Pasted" : "Copied") : "Clipboard unavailable"
        }
    }

    private func toggleSearch() {
        transfer?.cancel()
        searching.toggle()
        field.isHidden = searching
        query.isHidden = !searching
        add.title = searching ? "Next" : "Add note"
        find.title = searching ? "Done" : "Find"
        _ = window?.makeFirstResponder(searching ? query : field)
        search()
    }

    private func search() {
        let term = query.stringValue.lowercased()
        matches =
            searching && !term.isEmpty
            ? notes.indices.reversed().filter { notes[$0].lowercased().contains(term) }
            : []
        match = 0
        reveal()
    }

    private func reveal() {
        if let id = selectedNote {
            count.text = "\(match + 1) of \(matches.count)"
            scroll.contentOffset = Point(x: 0, y: Double(notes.count - 1 - id) * 60)
        } else if searching && !query.stringValue.isEmpty {
            count.text = "No matches"
        } else {
            showCount()
        }
        setNeedsLayout()
    }

    private var selectedNote: Int? { matches.isEmpty ? nil : matches[match] }

    private func showCount() {
        count.text = "\(notes.count) observations"
    }

    private func submit() {
        if searching {
            if !matches.isEmpty { match = (match + 1) % matches.count }
            reveal()
            return
        }
        guard !field.stringValue.isEmpty else { return }
        if request != nil { cancelImport() }
        guard record(field.stringValue) else { return }
        field.stringValue = ""
        pulse?.cancel()
        var start: UInt64?
        pulse = requestFrames { [weak self] frame in
            guard let self else { return }
            let now = frame.targetPresentationNanoseconds
            let elapsed = Double(now - (start ?? now)) / 500_000_000
            if start == nil { start = now }
            let t = Float(min(1, elapsed))
            count.textColor = Color(1 - 0.59 * t, 0.87, 0.5 + 0.29 * t, 1)
            if t == 1 { pulse?.cancel() }
        }
    }

    private func prepend(_ text: String) {
        notes.append(text)
        showCount()
        setNeedsLayout()
    }

    override func layout() {
        let width = max(260, min(720, bounds.size.width - 48))
        let left = (bounds.size.width - width) / 2
        section.frame = Rect(x: left, y: 36, width: width, height: 20)
        heading.frame = Rect(x: left, y: 68, width: width, height: 52)
        cover.frame = Rect(x: left + width - 108, y: 65, width: 108, height: 54)
        field.frame = Rect(x: left, y: 144, width: width - 120, height: 44)
        query.frame = field.frame
        add.frame = Rect(x: left + width - 108, y: 144, width: 108, height: 44)
        count.frame = Rect(x: left, y: 210, width: width - 120, height: 22)
        toggle.frame = Rect(x: left + width - 108, y: 202, width: 108, height: 36)
        let actionWidth = (width - 24) / 3
        for (index, button) in [find, copy, paste].enumerated() {
            button.frame = Rect(
                x: left + Double(index) * (actionWidth + 12), y: 248, width: actionWidth, height: 36
            )
        }
        status.frame = Rect(x: left, y: 298, width: width - 120, height: 24)
        receive.frame = Rect(x: left + width - 108, y: 292, width: 108, height: 36)
        scroll.frame = Rect(x: left, y: 340, width: width, height: max(1, bounds.size.height - 364))
        paper.frame = Rect(x: 0, y: 0, width: width, height: Double(notes.count) * 60)
        let first = min(notes.count, max(0, Int(scroll.contentOffset.y / 60) - 1))
        let end = min(notes.count, first + Int(scroll.frame.size.height / 60) + 4)
        let visible = (first..<end).map { notes.count - 1 - $0 }
        let live = Set(visible)
        for id in mounted.keys where !live.contains(id) {
            mounted.removeValue(forKey: id)?.removeFromSuperview()
        }
        for (index, id) in visible.enumerated() {
            if mounted[id] == nil {
                let label = uiContext.construct { Label(self.notes[id]) }
                label.fontSize = 18
                paper.insertSubview(label, at: index)
                mounted[id] = label
            }
            let note = mounted[id]!
            note.backgroundColor =
                selectedNote == id ? Color(0.09, 0.34, 0.33, 1) : Color(0, 0, 0, 0)
            note.frame = Rect(x: 0, y: Double(first + index) * 60, width: width - 16, height: 56)
        }
    }
}
