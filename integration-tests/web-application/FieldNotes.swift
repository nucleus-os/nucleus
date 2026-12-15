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
    private let scroll = ListView()
    // Append-only storage gives each observation a stable identity even
    // when a new entry changes its position or its row leaves the viewport.
    private var notes: [String] = []
    private var searchText: [CollectionItemID: String] = [:]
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
        status.accessibilityProperties.liveRegion = .polite
        scroll.accessibilityLabel = "Observations"
        scroll.rowHeight = 60
        scroll.makeRow = { [context = uiContext] in
            let label = context.construct { Label() }
            label.fontSize = 18
            label.numberOfLines = 2
            label.lineBreakMode = .byWordWrapping
            // ListView owns each semantic item independently of this recycled label.
            label.isAccessibilityElement = false
            return label
        }
        scroll.configureRow = { [weak self] row, _, index in
            guard let self else { return }
            (row as? Label)?.text = notes[notes.count - index - 1]
        }
        scroll.updateRowState = { row, state in
            row.backgroundColor = state.isSelected ? Color(0.09, 0.34, 0.33, 1) : Color(0, 0, 0, 0)
        }
        scroll.itemSearchText = { [weak self] item in self?.searchText[item.id] }
        scroll.accessibilityItemProperties = { [weak self] _, index in
            guard let self else { return AccessibilityProperties() }
            return AccessibilityProperties(
                isElement: true, label: notes[notes.count - index - 1], role: .listItem)
        }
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
        for text in [
            "Low tide    ·    06:12", "شاطئ البحر    ·    08:15", "Café de la mer",
            "A small octopus under the shelf", "Kelp forest    ·    12 m",
            "Pacific sand dollars", "Rock pools after the rain", "Sea stars on basalt",
            "Marea baja    ·    18:24", "Cormorants returning", "Last light on the reef",
            "Bioluminescence    ·    22:10    🌘",
        ].reversed() { notes.append(text) }
        updateRows()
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
                notes.append(contentsOf: rows)
                updateRows()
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
        notes.append(text)
        updateRows()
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
        scroll.setSelectedItemIDs([])
        if let id = selectedNote {
            count.text = "\(match + 1) of \(matches.count)"
            scroll.selectItem(id: CollectionItemID(id))
            scroll.scrollSelectionToVisible()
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
        guard !uiContext.environment.reducesMotion else {
            count.textColor = section.textColor
            return
        }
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

    private func updateRows() {
        // Insertion indices are unique by construction and survive prepends.
        for index in searchText.count..<notes.count {
            searchText[CollectionItemID(index)] = notes[index]
        }
        scroll.applySnapshot(try! CollectionSnapshot(ids: Array(notes.indices.reversed())))
        scroll.contentOffset = .zero
        showCount()
        setNeedsLayout()
    }

    override var environmentDependencies: UIEnvironmentChanges {
        super.environmentDependencies.union([.textScale, .reducedMotion])
    }

    override func environmentDidChange(_ changes: UIEnvironmentChanges) {
        super.environmentDidChange(changes)
        if changes.contains(.textScale) { setNeedsLayout() }
        if changes.contains(.reducedMotion), uiContext.environment.reducesMotion {
            pulse?.cancel()
            count.textColor = section.textColor
        }
    }

    override func layout() {
        let width = max(260, min(720, bounds.size.width - 48))
        let left = (bounds.size.width - width) / 2
        let scale = max(1, uiContext.environment.textScale)
        let extra = scale - 1
        let action = min(width - 100, 108 + 62 * extra)
        let stacked = width < 290 * scale
        let compact = bounds.size.height < 460
        section.isHidden = compact || width < 255 * scale
        heading.isHidden = compact
        cover.isHidden = compact || width < 175 * scale + 116
        let top: Double = section.isHidden ? 12 : 68 + 18 * extra
        section.frame = Rect(x: left, y: 36, width: width, height: 20 * scale)
        heading.frame = Rect(x: left, y: top, width: width, height: 52 * scale)
        cover.frame = Rect(x: left + width - 108, y: top - 3, width: 108, height: 54)
        let editorTop = compact ? 8 : top + 76 + 44 * extra
        let height = 36 + 18 * extra
        field.frame = Rect(x: left, y: editorTop, width: width - action - 12, height: height + 8)
        query.frame = field.frame
        add.frame = Rect(x: left + width - action, y: editorTop, width: action, height: height + 8)
        let second = editorTop + height + 22
        count.frame = Rect(
            x: left, y: second + 8, width: width - (stacked ? 0 : action + 12), height: 22 * scale)
        toggle.isHidden = cover.isHidden
        toggle.frame = Rect(x: left + width - action, y: second, width: action, height: height)
        let third = second + height + 10
        let actionWidth = (width - 24) / 3
        for (index, button) in [find, copy, paste].enumerated() {
            button.frame = Rect(
                x: left + Double(index) * (actionWidth + 12), y: third, width: actionWidth,
                height: height
            )
        }
        let fourth = third + height + 8
        let importTop = fourth + (stacked ? height : 0)
        status.frame = Rect(
            x: left, y: fourth + 6, width: width - (stacked ? 0 : action + 12), height: 24 * scale)
        receive.frame = Rect(x: left + width - action, y: importTop, width: action, height: height)
        let listTop = importTop + height + 12
        scroll.rowHeight = 60 * scale
        scroll.frame = Rect(
            x: left, y: listTop, width: width, height: max(1, bounds.size.height - listTop - 24))
    }
}
