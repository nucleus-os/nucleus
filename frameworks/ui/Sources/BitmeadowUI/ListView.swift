internal import BitmeadowAnimation
import BitmeadowGeometry

/// A vertically scrolling, stable-identity virtualized collection.
///
/// Only rows in the prepared part of the document are materialized.
/// Snapshot identity, not index, owns a retained row while it remains visible
/// across insertions, removals, and moves.
@MainActor
open class ListView: ScrollView, AccessibilityCollection {
    public var makeRow: (() -> View)?
    public var configureRow: ((View, CollectionItem, Int) -> Void)?
    public var updateRowState: ((View, CollectionItemState) -> Void)?
    public var onSelectionChange: ((Set<CollectionItemID>) -> Void)?
    public var onActivateItem: ((CollectionItem, Int) -> Void)?
    public var accessibilityItemProperties: ((CollectionItem, Int) -> AccessibilityProperties)?
    {
        didSet { recordMutation(.accessibility) }
    }

    /// Text used only for keyboard type-ahead. Content configuration remains
    /// independent from navigation metadata.
    public var itemSearchText: ((CollectionItem) -> String?)?

    public private(set) var snapshot: CollectionSnapshot = .empty
    public private(set) var snapshotGeneration: UInt64 = 1
    public var rowCount: Int { snapshot.items.count }

    public var selectionMode: CollectionSelectionMode = .single {
        didSet {
            guard selectionMode != oldValue else { return }
            normalizeSelection()
        }
    }
    public private(set) var selectedItemIDs: Set<CollectionItemID> = []
    public private(set) var focusedItemID: CollectionItemID?

    public var reordering: CollectionReorderingConfiguration? {
        didSet { configureReorderingLifecycle() }
    }

    // MARK: Sections

    /// Makes the view of a section's header. Give it `.heading` as its
    /// accessibility role. Headers are reused like rows, and like them leave
    /// the pointer to the list, except over a `Control`.
    public var makeSectionHeader: (() -> View)?
    /// Fills in a header, with the section and its position.
    public var configureSectionHeader: ((View, CollectionSection, Int) -> Void)?

    /// The height of every section's header.
    public var sectionHeaderHeight: Double = 28 {
        didSet {
            if !sectionHeaderHeight.isFinite || sectionHeaderHeight < 0 {
                sectionHeaderHeight = 28
            }
            if sectionHeaderHeight != oldValue { invalidateMeasuredGeometry() }
        }
    }

    /// Whether the header of the section at the top stays there until the next
    /// one pushes it away, as in a plain `UITableView`. The renderer holds it
    /// in place, so it never lags behind the rows.
    public var floatsSectionHeaders = true {
        didSet {
            if floatsSectionHeaders != oldValue { reconcileVisibleRows() }
        }
    }

    private struct HeaderBinding {
        var section: CollectionSection
        var view: View
    }

    private var activeHeaders: [Int: HeaderBinding] = [:]
    private var headerPool: [View] = []
    /// Holds the headers above every row.
    private lazy var headerContainer: PassThroughView = {
        let container = uiContext.construct { PassThroughView() }
        document.addSubview(container)
        return container
    }()

    private var selectionAnchorID: CollectionItemID?

    private var storedRowHeight: Double = 28
    public var rowHeight: Double {
        get { storedRowHeight }
        set {
            let value = newValue.isFinite && newValue > 0 ? newValue : 28
            guard value != storedRowHeight else { return }
            storedRowHeight = value
            invalidateRowHeights()
        }
    }

    /// Measures an item under the row's current width constraint. `nil`
    /// selects the allocation-free uniform-height path.
    public var measureRow: ((CollectionItem, Double) -> Double)? {
        didSet { invalidateRowHeights() }
    }

    private struct RowBinding {
        var item: CollectionItem
        var index: Int
        var view: View
    }

    private struct ScrollAnchor {
        var itemID: CollectionItemID
        var previousIndex: Int
        var offsetInsideItem: Double
    }

    private struct MeasurementContext: Equatable {
        var width: Double
        var environmentGeneration: UInt64
        var backingScaleBits: UInt32
    }

    private let document = CollectionDocument()
    private var rowOffsets: [Double]?
    private var activeRows: [Int: RowBinding] = [:]
    /// Pooled rows remain hidden children of `document`; reuse never destroys
    /// and recreates their visual layers.
    private var reusePool: [View] = []
    private var materializedRange: Range<Int> = 0..<0
    private var forcesGeometry = false
    /// The most rows prepared at once, which bounds the reuse pool.
    private var mostRows = 0
    /// The visible rows the accessibility tree last described.
    private var describedRange: Range<Int> = 0..<0
    private var accessibilitySlots = AccessibilityItemSlots()
    private var measurementCache =
        CollectionMeasurementCache(capacity: 2_048)
    private var lastMeasurementContext: MeasurementContext?

    private var typeAhead = ""
    private var typeAheadTask: Task<Void, Never>?

    private var itemTokens: [CollectionItemID: UInt64] = [:]
    private var itemIDsByToken: [UInt64: CollectionItemID] = [:]
    private var nextItemToken: UInt64 = 1
    private var acceptedDropGeneration: UInt64?
    private var proposedInsertion: Insertion?
    private var insertionPreview: CollectionInsertionPreview?

    public override init() {
        super.init()
        scrollableAxes = .vertical
        documentView = document
        onInternalScroll = { [weak self] _ in
            self?.describeVisibleRows()
            self?.moveFloatingHeaders()
        }
        document.prepare = { [weak self] rect in
            guard let self else { return rect }
            return self.prepareRows(in: rect)
        }
        isAccessibilityElement = true
        accessibilityRole = .list
        addTouchTap { [weak self] location in
            guard let self, let index = rowIndex(at: location) else { return }
            _ = window?.makeFirstResponder(self)
            // As on iOS: a tap opens an item, or adds it where several are
            // selected.
            let isMultiple = selectionMode == .multiple
            select(index: index, extending: false, toggling: isMultiple)
            if !isMultiple { onActivateItem?(snapshot.items[index], index) }
        }
    }

    isolated deinit {
        typeAheadTask?.cancel()
    }

    open override var acceptsFirstResponder: Bool { true }

    open override var environmentDependencies: UIEnvironmentChanges {
        super.environmentDependencies.union([
            .reducedMotion,
            .reducedTransparency,
            .increasedContrast,
            .appearance,
            .textScale,
        ])
    }

    open override func environmentDidChange(
        _ changes: UIEnvironmentChanges
    ) {
        invalidateMeasuredGeometry()
        super.environmentDidChange(changes)
    }

    open override func viewDidChangeBackingScaleFactor() {
        invalidateMeasuredGeometry()
        super.viewDidChangeBackingScaleFactor()
    }

    /// Apply one validated state. Duplicate identity is rejected when the
    /// snapshot is constructed, before it can corrupt view or selection maps.
    public func applySnapshot(_ newSnapshot: CollectionSnapshot) {
        guard newSnapshot != snapshot else { return }
        typeAheadTask?.cancel()
        typeAheadTask = nil
        typeAhead = ""
        let oldSnapshot = snapshot
        let anchor = captureScrollAnchor()
        let firstChanged = firstLayoutChange(
            from: oldSnapshot,
            to: newSnapshot)
        let oldFocusedIndex = focusedItemID.flatMap { id in
            oldSnapshot.items.firstIndex { $0.id == id }
        }

        snapshot = newSnapshot
        advanceSnapshotGeneration()
        reconcileItemTokens()
        accessibilitySlots.reconcile(snapshot.items, in: uiContext)
        rebuildRowOffsets(from: firstChanged)
        resizeDocument()
        restoreScrollAnchor(anchor)
        reconcileSelectionAfterSnapshot(
            previousFocusedIndex: oldFocusedIndex)
        reconcileVisibleRows(keepingRest: false)
        refreshAccessibleDragSource()
        setNeedsLayout()
        recordMutation(.accessibility)
    }

    /// Explicitly reconfigure materialized rows and headers without changing
    /// revisions.
    public func reloadVisibleRows() {
        for index in activeRows.keys.sorted() {
            guard let binding = activeRows[index] else { continue }
            configureRow?(binding.view, binding.item, binding.index)
            updateState(for: binding)
        }
        for (index, binding) in activeHeaders {
            configureSectionHeader?(binding.view, binding.section, index)
        }
    }

    public func invalidateRowHeights() {
        measurementCache.removeAll()
        invalidateMeasuredGeometry()
    }

    private func invalidateMeasuredGeometry() {
        let anchor = captureScrollAnchor()
        rebuildRowOffsets(from: 0)
        resizeDocument()
        restoreScrollAnchor(anchor)
        reconcileVisibleRows()
        setNeedsLayout()
        recordMutation(.accessibility)
    }

    // MARK: - Geometry

    private var measurementContext: MeasurementContext {
        MeasurementContext(
            width: max(0, clipView.frame.size.width),
            environmentGeneration: uiContext.environmentGeneration,
            backingScaleBits: (window?.surfaceAssociation?.transform.backingScaleFactor.value
                ?? 1).bitPattern)
    }

    private func firstLayoutChange(
        from old: CollectionSnapshot,
        to new: CollectionSnapshot
    ) -> Int {
        let sharedCount = min(old.items.count, new.items.count)
        for index in 0..<sharedCount
        where old.items[index] != new.items[index] {
            return index
        }
        return sharedCount
    }

    private func rebuildRowOffsets(from proposedStart: Int) {
        let context = measurementContext
        defer { lastMeasurementContext = context }
        guard let measureRow, rowCount > 0 else {
            rowOffsets = nil
            return
        }

        let contextChanged = lastMeasurementContext != context
        let start = contextChanged ? 0 : min(max(0, proposedStart), rowCount)
        let oldOffsets = rowOffsets
        var offsets = [Double](repeating: 0, count: rowCount + 1)
        if start > 0,
            let oldOffsets,
            oldOffsets.count > start
        {
            for index in 0...start {
                offsets[index] = oldOffsets[index]
            }
        }

        var total = offsets[start]
        for index in start..<rowCount {
            let item = snapshot.items[index]
            let key = CollectionMeasurementCache.Key(
                itemID: item.id,
                revision: item.revision,
                width: context.width,
                environmentGeneration: context.environmentGeneration,
                backingScaleBits: context.backingScaleBits)
            total += measurementCache.value(for: key) {
                measureRow(item, context.width)
            }
            offsets[index + 1] = total
        }
        rowOffsets = offsets
    }

    /// Where a row begins in the document, below the headers of its section
    /// and those before.
    public func offset(forRow index: Int) -> Double {
        rowsHeight(before: index)
            + Double(headerCount(before: index)) * sectionHeaderHeight
    }

    private func rowsHeight(before index: Int) -> Double {
        guard let offsets = rowOffsets else {
            return Double(max(0, index)) * rowHeight
        }
        guard index >= 0 else { return 0 }
        guard index < offsets.count else { return offsets.last ?? 0 }
        return offsets[index]
    }

    /// The first index for which `isPast` holds, given that it then holds for
    /// all that follow.
    private func partition(_ count: Int, _ isPast: (Int) -> Bool) -> Int {
        var low = 0
        var high = count
        while low < high {
            let middle = (low + high) / 2
            if isPast(middle) { high = middle } else { low = middle + 1 }
        }
        return low
    }

    private func headerCount(before row: Int) -> Int {
        let starts = snapshot.sectionStarts
        return partition(starts.count) { starts[$0] > row }
    }

    /// Where a section's header begins in the document while it does not float.
    private func headerOffset(_ section: Int) -> Double {
        guard section < snapshot.sectionStarts.count else { return contentHeight }
        return rowsHeight(before: snapshot.sectionStarts[section])
            + Double(section) * sectionHeaderHeight
    }

    /// Where a section's header is with the content at rest at its offset.
    private func shownHeaderOffset(_ section: Int) -> Double {
        let own = headerOffset(section)
        guard floatsSectionHeaders else { return own }
        return max(
            own,
            min(
                contentOffset.y + contentInsets.top,
                headerOffset(section + 1) - sectionHeaderHeight))
    }

    /// The part of the document a section's header is in, or nil when it has
    /// no such section.
    public func rect(forHeaderOfSection section: Int) -> Rect? {
        guard snapshot.sections.indices.contains(section) else { return nil }
        return Rect(
            x: 0, y: shownHeaderOffset(section), width: document.frame.size.width,
            height: sectionHeaderHeight)
    }

    /// The header view of a section, while it exists.
    public func headerView(forSection section: Int) -> View? {
        activeHeaders[section]?.view
    }

    public func height(forRow index: Int) -> Double {
        guard let offsets = rowOffsets else {
            return index >= 0 && index < rowCount ? rowHeight : 0
        }
        guard index >= 0, index + 1 < offsets.count else { return 0 }
        return offsets[index + 1] - offsets[index]
    }

    public var contentHeight: Double {
        rowsHeight(before: rowCount)
            + Double(snapshot.sections.count) * sectionHeaderHeight
    }

    private func rowIndex(atDocumentY y: Double) -> Int? {
        guard rowCount > 0, y >= 0, y < contentHeight else { return nil }
        let index = firstRow(endingAfter: y)
        return index < rowCount && offset(forRow: index) <= y ? index : nil
    }

    /// The row at `y`, or the one below the header there. It skips rows without
    /// height.
    private func firstRow(endingAfter y: Double) -> Int {
        if rowOffsets == nil, snapshot.sections.isEmpty {
            return min(rowCount, max(0, Int((y / rowHeight).rounded(.down))))
        }
        return partition(rowCount) { offset(forRow: $0) + height(forRow: $0) > y }
    }

    private func resizeDocument() {
        document.frame = Rect(
            x: 0,
            y: 0,
            width: clipView.frame.size.width,
            height: contentHeight)
    }

    open override func layout() {
        let anchor = captureScrollAnchor()
        isReconcilingGeometry = true
        super.layout()
        isReconcilingGeometry = false
        if lastMeasurementContext != measurementContext {
            rebuildRowOffsets(from: 0)
        }
        if document.frame.size.width != clipView.frame.size.width
            || document.frame.size.height != contentHeight
        {
            resizeDocument()
            restoreScrollAnchor(anchor)
        } else {
            clampScrollPosition()
        }
        reconcileVisibleRows()
    }

    override var contentGeneration: UInt64 { snapshotGeneration }

    /// The rows at least partly on screen.
    public func visibleRowRange() -> Range<Int> {
        rows(from: contentOffset.y, to: contentOffset.y + clipView.frame.size.height)
    }

    private func rows(from top: Double, to bottom: Double) -> Range<Int> {
        let top = max(0, top)
        let bottom = min(contentHeight, bottom)
        guard rowCount > 0, bottom > top else { return 0..<0 }
        let first = firstRow(endingAfter: top)
        if rowOffsets == nil, snapshot.sections.isEmpty {
            return first..<max(first, min(rowCount, Int((bottom / rowHeight).rounded(.up))))
        }
        return first..<max(first, partition(rowCount) { offset(forRow: $0) >= bottom })
    }

    private func captureScrollAnchor() -> ScrollAnchor? {
        let top = contentOffset.y
        guard top >= 0, top < contentHeight else { return nil }
        // Under a header that is the row below it, at an offset less than 0.
        let index = firstRow(endingAfter: top)
        guard snapshot.items.indices.contains(index) else { return nil }
        return ScrollAnchor(
            itemID: snapshot.items[index].id,
            previousIndex: index,
            offsetInsideItem: contentOffset.y - offset(forRow: index))
    }

    private func restoreScrollAnchor(_ anchor: ScrollAnchor?) {
        guard let anchor, !snapshot.items.isEmpty else {
            clampScrollPosition()
            return
        }
        let index =
            snapshot.items.firstIndex {
                $0.id == anchor.itemID
            } ?? min(anchor.previousIndex, snapshot.items.count - 1)
        // It may no longer be the first of its section.
        let above = snapshot.sectionStarts.contains(index) ? sectionHeaderHeight : 0
        let inside = min(
            max(-above, anchor.offsetInsideItem),
            max(0, height(forRow: index).nextDown))
        followDocument(to: offset(forRow: index) + inside)
    }

    private func reconcileVisibleRows(keepingRest: Bool = true) {
        forcesGeometry = true
        prepareVisibleContent(refreshing: true, keepingRest: keepingRest)
        forcesGeometry = false
        describeVisibleRows()
    }

    private func describeVisibleRows() {
        let visible = visibleRowRange()
        guard visible != describedRange else { return }
        describedRange = visible
        recordMutation(.accessibility)
    }

    override func releasePreparedContent() {
        super.releasePreparedContent()
        for row in reusePool { row.removeFromSuperview() }
        reusePool.removeAll()
        for header in headerPool { header.removeFromSuperview() }
        headerPool.removeAll()
        mostRows = materializedRange.count
    }

    private func prepareRows(in rect: Rect) -> Rect {
        let wanted = rows(from: rect.origin.y, to: rect.origin.y + rect.size.height)
        materializeRows(wanted)
        materializeHeaders(from: rect.origin.y, to: rect.origin.y + rect.size.height)
        guard snapshot.sections.isEmpty else {
            // A header can cover either end.
            let low = min(max(0, rect.origin.y), contentHeight)
            let high = min(max(low, rect.origin.y + rect.size.height), contentHeight)
            let top = wanted.isEmpty ? low : min(low, offset(forRow: wanted.lowerBound))
            let bottom =
                wanted.isEmpty
                ? high
                : max(
                    high,
                    offset(forRow: wanted.upperBound - 1)
                        + height(forRow: wanted.upperBound - 1))
            return Rect(x: 0, y: top, width: document.frame.size.width, height: bottom - top)
        }
        let top = offset(forRow: wanted.lowerBound)
        return Rect(
            x: 0, y: top, width: document.frame.size.width,
            height: offset(forRow: wanted.upperBound) - top)
    }

    private func materializeRows(_ wanted: Range<Int>) {
        let identitiesMatch =
            wanted == materializedRange
            && wanted.allSatisfy { index in
                activeRows[index]?.item == snapshot.items[index]
            }
        guard forcesGeometry || !identitiesMatch else { return }
        materializedRange = wanted
        mostRows = max(mostRows, wanted.count)

        var availableByID: [CollectionItemID: RowBinding] = [:]
        for binding in activeRows.values {
            precondition(
                availableByID.updateValue(binding, forKey: binding.item.id)
                    == nil,
                "one materialized view is allowed per item identity")
        }
        let wantedIDs = Set(wanted.map { snapshot.items[$0].id })
        for id in Array(availableByID.keys) where !wantedIDs.contains(id) {
            guard let binding = availableByID.removeValue(forKey: id) else {
                continue
            }
            recycle(binding.view)
        }
        var nextActive: [Int: RowBinding] = [:]
        nextActive.reserveCapacity(wanted.count)

        for index in wanted {
            let item = snapshot.items[index]
            if var binding = availableByID.removeValue(forKey: item.id) {
                let revisionChanged = binding.item.revision != item.revision
                binding.item = item
                binding.index = index
                binding.view.isHidden = false
                place(binding.view, at: index)
                if revisionChanged {
                    configureRow?(binding.view, item, index)
                }
                updateState(for: binding)
                nextActive[index] = binding
            } else {
                let row = dequeueRow()
                row.isHidden = false
                place(row, at: index)
                configureRow?(row, item, index)
                let binding = RowBinding(
                    item: item,
                    index: index,
                    view: row)
                updateState(for: binding)
                nextActive[index] = binding
            }
        }

        for binding in availableByID.values {
            recycle(binding.view)
        }
        activeRows = nextActive
    }

    private func place(_ row: View, at index: Int) {
        row.frame = Rect(
            x: 0,
            y: offset(forRow: index),
            width: document.frame.size.width,
            height: height(forRow: index))
    }

    private func dequeueRow() -> View {
        if let recycled = reusePool.popLast() { return recycled }
        let row = makeRow?() ?? View()
        addBelowHeaders(row)
        return row
    }

    private func addBelowHeaders(_ view: View) {
        let count = document.childViews.count
        let hasHeaders = document.childViews.last is PassThroughView
        document.insertSubview(view, at: hasHeaders ? count - 1 : count)
    }

    // MARK: - Section headers

    /// Give every section that meets a part of the document its header. The
    /// header can float anywhere in its section.
    private func materializeHeaders(from top: Double, to bottom: Double) {
        let count = snapshot.sections.count
        guard count > 0 || !activeHeaders.isEmpty else { return }
        let first = partition(count) { headerOffset($0 + 1) > top }
        let end = max(first, partition(count) { headerOffset($0) >= bottom })
        headerContainer.frame = Rect(origin: .zero, size: document.frame.size)
        var available: [CollectionItemID: HeaderBinding] = [:]
        for binding in activeHeaders.values { available[binding.section.id] = binding }
        var next: [Int: HeaderBinding] = [:]
        var missing: [Int] = []
        for index in first..<end {
            let section = snapshot.sections[index]
            guard var binding = available.removeValue(forKey: section.id) else {
                missing.append(index)
                continue
            }
            let changed = binding.section.revision != section.revision
            binding.section = section
            if changed { configureSectionHeader?(binding.view, section, index) }
            next[index] = binding
        }
        for binding in available.values {
            binding.view.isHidden = true
            headerPool.append(binding.view)
        }
        for index in missing {
            let view: View
            if let recycled = headerPool.popLast() {
                view = recycled
            } else {
                view = makeSectionHeader?() ?? uiContext.construct { View() }
                headerContainer.addSubview(view)
            }
            view.isHidden = false
            configureSectionHeader?(view, snapshot.sections[index], index)
            next[index] = HeaderBinding(section: snapshot.sections[index], view: view)
        }
        activeHeaders = next
        for (index, binding) in next { place(header: binding.view, of: index) }
    }

    private func place(header: View, of section: Int) {
        header.frame = Rect(
            x: 0, y: shownHeaderOffset(section), width: document.frame.size.width,
            height: sectionHeaderHeight)
        guard floatsSectionHeaders else { return header.unlink(.positionY) }
        header.link(
            .positionY,
            to: .maximum(
                .constant(headerOffset(section)),
                .minimum(
                    .input() + .constant(contentInsets.top),
                    .constant(headerOffset(section + 1) - sectionHeaderHeight))),
            following: [.view(clipView, .scrollOffsetY)])
    }

    /// Give the headers the place the renderer gives them.
    private func moveFloatingHeaders() {
        guard floatsSectionHeaders else { return }
        for (section, binding) in activeHeaders {
            binding.view.frame.origin.y = shownHeaderOffset(section)
        }
    }

    private func isHeader(atDocumentY y: Double) -> Bool {
        activeHeaders.keys.contains {
            let top = shownHeaderOffset($0)
            return y >= top && y < top + sectionHeaderHeight
        }
    }

    private func recycle(_ row: View) {
        row.isHidden = true
        if reusePool.count < max(16, mostRows) {
            reusePool.append(row)
        } else {
            row.removeFromSuperview()
        }
    }

    // MARK: - Selection and focus

    public func setSelectedItemIDs(_ ids: Set<CollectionItemID>) {
        let valid = Set(snapshot.items.map(\.id))
        let requested = ids.intersection(valid)
        let normalized: Set<CollectionItemID>
        switch selectionMode {
        case .none:
            normalized = []
        case .single:
            if let focusedItemID, requested.contains(focusedItemID) {
                normalized = [focusedItemID]
            } else if let first = snapshot.items.first(where: {
                requested.contains($0.id)
            }) {
                normalized = [first.id]
            } else {
                normalized = []
            }
        case .multiple:
            normalized = requested
        }
        setSelection(normalized)
    }

    public func selectItem(
        id: CollectionItemID,
        extendingSelection: Bool = false
    ) {
        guard let index = snapshot.items.firstIndex(where: { $0.id == id })
        else { return }
        select(index: index, extending: extendingSelection, toggling: false)
    }

    public func scrollSelectionToVisible() {
        guard let focusedItemID,
            let index = snapshot.items.firstIndex(where: {
                $0.id == focusedItemID
            })
        else { return }
        scrollRowToVisible(index)
    }

    private func normalizeSelection() {
        setSelectedItemIDs(selectedItemIDs)
    }

    private func reconcileSelectionAfterSnapshot(
        previousFocusedIndex: Int?
    ) {
        let valid = Set(snapshot.items.map(\.id))
        setSelectedItemIDs(selectedItemIDs.intersection(valid))
        if let focusedItemID, valid.contains(focusedItemID) {
            if selectionAnchorID.map({ !valid.contains($0) }) == true {
                selectionAnchorID = focusedItemID
            }
            updateAllVisibleStates()
            return
        }
        if snapshot.items.isEmpty {
            focusedItemID = nil
            selectionAnchorID = nil
        } else {
            let index = min(
                previousFocusedIndex ?? 0,
                snapshot.items.count - 1)
            focusedItemID = snapshot.items[index].id
            if selectionAnchorID.map({ !valid.contains($0) }) != false {
                selectionAnchorID = focusedItemID
            }
        }
        updateAllVisibleStates()
    }

    private func select(
        index: Int,
        extending: Bool,
        toggling: Bool
    ) {
        guard snapshot.items.indices.contains(index) else { return }
        let id = snapshot.items[index].id
        focusedItemID = id

        switch selectionMode {
        case .none:
            selectionAnchorID = id
            setSelection([])
        case .single:
            selectionAnchorID = id
            setSelection([id])
        case .multiple:
            if extending,
                let anchor = selectionAnchorID,
                let anchorIndex = snapshot.items.firstIndex(where: {
                    $0.id == anchor
                })
            {
                let range = min(anchorIndex, index)...max(anchorIndex, index)
                setSelection(Set(range.map { snapshot.items[$0].id }))
            } else if toggling {
                selectionAnchorID = id
                var selection = selectedItemIDs
                if !selection.insert(id).inserted {
                    selection.remove(id)
                }
                setSelection(selection)
            } else {
                selectionAnchorID = id
                setSelection([id])
            }
        }
        updateAllVisibleStates()
        refreshAccessibleDragSource()
    }

    private func setSelection(_ selection: Set<CollectionItemID>) {
        guard selection != selectedItemIDs else { return }
        selectedItemIDs = selection
        updateAllVisibleStates()
        recordMutation(.accessibility)
        onSelectionChange?(selection)
    }

    private func updateState(for binding: RowBinding) {
        updateRowState?(
            binding.view,
            CollectionItemState(
                isSelected: selectedItemIDs.contains(binding.item.id),
                isFocused: focusedItemID == binding.item.id))
    }

    private func updateAllVisibleStates() {
        for binding in activeRows.values {
            updateState(for: binding)
        }
    }

    private func moveFocus(by delta: Int, extending: Bool) {
        guard !snapshot.items.isEmpty else { return }
        let current =
            focusedItemID.flatMap { id in
                snapshot.items.firstIndex { $0.id == id }
            } ?? (delta > 0 ? -1 : snapshot.items.count)
        let target = min(max(0, current + delta), snapshot.items.count - 1)
        select(index: target, extending: extending, toggling: false)
        scrollRowToVisible(target)
    }

    private func handleTypeAhead(_ event: Event) -> Bool {
        guard let itemSearchText,
            let characters = event.characters,
            !characters.isEmpty,
            !characters.allSatisfy(\.isWhitespace),
            !event.modifierFlags.contains(.command),
            !event.modifierFlags.contains(.control),
            !event.modifierFlags.contains(.option),
            !snapshot.items.isEmpty
        else { return false }

        typeAhead += characters.lowercased()
        if !selectTypeAheadMatch(
            prefix: typeAhead,
            text: itemSearchText)
        {
            typeAhead = characters.lowercased()
            guard
                selectTypeAheadMatch(
                    prefix: typeAhead,
                    text: itemSearchText)
            else { return false }
        }
        typeAheadTask?.cancel()
        let clock = uiContext.clock
        typeAheadTask = Task { @MainActor [weak self] in
            try? await clock.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            self?.typeAhead = ""
        }
        return true
    }

    private func selectTypeAheadMatch(
        prefix: String,
        text: (CollectionItem) -> String?
    ) -> Bool {
        let start =
            focusedItemID.flatMap { id in
                snapshot.items.firstIndex { $0.id == id }
            }.map { ($0 + 1) % snapshot.items.count } ?? 0
        for offset in snapshot.items.indices {
            let index = (start + offset) % snapshot.items.count
            guard
                text(snapshot.items[index])?
                    .lowercased().hasPrefix(prefix) == true
            else { continue }
            select(index: index, extending: false, toggling: false)
            scrollRowToVisible(index)
            return true
        }
        return false
    }

    // MARK: - Accessibility

    override var accessibilityCollection: (any AccessibilityCollection)? { self }

    var accessibilityItemCount: Int { snapshot.items.count }

    var describedAccessibilityItems: [Int] {
        accessibilitySlots.described(visibleRowRange(), focused: focusedItemID)
    }

    var selectedAccessibilityItems: [Int] {
        accessibilitySlots.indexes(of: selectedItemIDs)
    }

    func accessibilityItemID(at index: Int) -> AccessibilityID {
        accessibilitySlots.id(of: snapshot.items[index].id)
    }

    func accessibilityItemIndex(of id: AccessibilityID) -> Int? {
        accessibilitySlots.index(of: id)
    }

    func accessibilityElement(at index: Int) -> AccessibilityVirtualElement {
        let item = snapshot.items[index]
        var properties =
            accessibilityItemProperties?(item, index)
            ?? AccessibilityProperties(
                isElement: true,
                label: "Item \(index + 1)",
                role: .listItem)
        properties.isElement = true
        properties.role = properties.role ?? .listItem
        if selectedItemIDs.contains(item.id) {
            properties.traits.insert(.selected)
        } else {
            properties.traits.remove(.selected)
        }
        var actions: Set<AccessibilityAction> = [.focus]
        if selectionMode != .none { actions.insert(.select) }
        if onActivateItem != nil { actions.insert(.press) }
        if reordering != nil { actions.insert(.startDrag) }
        return AccessibilityVirtualElement(
            id: accessibilitySlots.id(of: item.id),
            properties: properties,
            frame: Rect(
                x: clipView.frame.origin.x,
                y: clipView.frame.origin.y
                    + offset(forRow: index) - contentOffset.y,
                width: clipView.frame.size.width,
                height: height(forRow: index)),
            actions: actions
        ) { [weak self] request in
            guard let self,
                let current = self.accessibilitySlots.index(of: item.id)
            else { return false }
            switch request.action {
            case .focus:
                self.focusedItemID = item.id
                self.updateAllVisibleStates()
                self.recordMutation(.accessibility)
                self.scrollRowToVisible(current)
                self.refreshAccessibleDragSource()
                _ = self.window?.makeFirstResponder(self)
                return true
            case .select:
                self.select(
                    index: current,
                    extending: false,
                    toggling: false)
                return true
            case .press:
                guard let onActivateItem = self.onActivateItem else {
                    return false
                }
                onActivateItem(self.snapshot.items[current], current)
                return true
            case .startDrag:
                self.select(
                    index: current,
                    extending: false,
                    toggling: false)
                guard let scene = self.window?.windowScene,
                    let source = self.reorderSource(for: current)
                else { return false }
                return scene.beginDrag(
                    from: self, source: source,
                    at: scene.dragCenter(of: self)) != nil
            default:
                return false
            }
        }
    }

    // MARK: - Input

    /// The row shown at a point of the list, or nil over a section's header.
    public func rowIndex(at point: Point) -> Int? {
        let y = point.y + contentOffset.y
        return isHeader(atDocumentY: y) ? nil : rowIndex(atDocumentY: y)
    }

    open override func hitTest(_ point: Point) -> View? {
        guard let hit = super.hitTest(point) else { return nil }
        guard hit !== self else { return self }
        // Indicators and controls embedded in a row remain interactive.
        if hit === verticalScrollIndicator
            || hit === horizontalScrollIndicator
        {
            return hit
        }
        if isFloating(hit) { return hit }
        var node: View? = hit
        while let current = node, current !== self {
            if current is Control { return hit }
            node = current.parentView
        }
        return self
    }

    open override func handleEvent(_ event: Event) -> EventHandling {
        switch event.type {
        case .pointerDown:
            if let index = rowIndex(at: event.location) {
                _ = window?.makeFirstResponder(self)
                select(
                    index: index,
                    extending: event.modifierFlags.contains(.shift),
                    toggling: event.modifierFlags.contains(.command)
                        || event.modifierFlags.contains(.control))
                if event.clickCount >= 2 {
                    onActivateItem?(snapshot.items[index], index)
                }
                _ = super.handleEvent(event)
                return .handled
            }
        case .keyDown:
            let extending = event.modifierFlags.contains(.shift)
            switch event.keyCode {
            case .upArrow:
                moveFocus(by: -1, extending: extending)
                return .handled
            case .downArrow:
                moveFocus(by: 1, extending: extending)
                return .handled
            case .home:
                guard !snapshot.items.isEmpty else { return .handled }
                select(index: 0, extending: extending, toggling: false)
                scrollRowToVisible(0)
                return .handled
            case .end:
                guard !snapshot.items.isEmpty else { return .handled }
                let last = snapshot.items.count - 1
                select(index: last, extending: extending, toggling: false)
                scrollRowToVisible(last)
                return .handled
            case .return, .space:
                guard let focusedItemID,
                    let index = snapshot.items.firstIndex(where: {
                        $0.id == focusedItemID
                    })
                else { return .handled }
                onActivateItem?(snapshot.items[index], index)
                return .handled
            default:
                if handleTypeAhead(event) { return .handled }
            }
        default:
            break
        }
        return super.handleEvent(event)
    }

    public func scrollRowToVisible(_ index: Int) {
        guard snapshot.items.indices.contains(index) else { return }
        // A floating header would cover the row at the top.
        let covered =
            floatsSectionHeaders && !snapshot.sections.isEmpty
            ? min(sectionHeaderHeight, clipView.frame.size.height / 2) : 0
        scrollToVisible(
            Rect(
                x: 0,
                y: offset(forRow: index) - covered,
                width: document.frame.size.width,
                height: height(forRow: index) + covered))
    }

    // MARK: - Reordering

    private func advanceSnapshotGeneration() {
        snapshotGeneration &+= 1
        precondition(
            snapshotGeneration != 0,
            "list snapshot generation exhausted")
    }

    private func reconcileItemTokens() {
        let valid = Set(snapshot.items.map(\.id))
        itemTokens = itemTokens.filter { valid.contains($0.key) }
        itemIDsByToken = itemIDsByToken.filter {
            valid.contains($0.value)
        }
        for item in snapshot.items where itemTokens[item.id] == nil {
            let token = nextItemToken
            nextItemToken &+= 1
            precondition(nextItemToken != 0, "list item token exhausted")
            itemTokens[item.id] = token
            itemIDsByToken[token] = item.id
        }
    }

    private func configureReorderingLifecycle() {
        hideInsertionPreview()
        guard reordering != nil else {
            setDragSource(nil)
            setDropDestination(nil)
            insertionPreview?.removeFromSuperview()
            insertionPreview = nil
            recordMutation(.accessibility)
            return
        }

        setDropDestination(
            DropDestinationConfiguration(
                acceptedContentTypes: [collectionReorderContentType],
                proposal: { [weak self] info in
                    self?.reorderProposal(for: info)
                },
                entered: { [weak self] info in
                    self?.updateReorderTarget(info)
                },
                updated: { [weak self] info in
                    self?.updateReorderTarget(info)
                },
                exited: { [weak self] _ in
                    self?.hideInsertionPreview()
                },
                perform: { [weak self] info, payload in
                    self?.performReorder(info: info, payload: payload) ?? false
                }))
        refreshAccessibleDragSource()
        recordMutation(.accessibility)
    }

    private func refreshAccessibleDragSource() {
        guard reordering != nil,
            let focusedItemID,
            let index = snapshot.items.firstIndex(where: {
                $0.id == focusedItemID
            })
        else {
            setDragSource(nil)
            return
        }
        setDragSource(reorderSource(for: index))
    }

    override var offersDrags: Bool { reordering != nil || super.offersDrags }

    override func dragSource(at point: Point) -> DragSourceConfiguration? {
        guard reordering != nil else { return super.dragSource(at: point) }
        return rowIndex(at: point).flatMap(reorderSource(for:))
    }

    private func reorderSource(for index: Int) -> DragSourceConfiguration? {
        guard let reordering,
            snapshot.items.indices.contains(index),
            let token = itemTokens[snapshot.items[index].id]
        else { return nil }
        let payload = CollectionReorderPayload(
            collectionID: id.rawValue,
            snapshotGeneration: snapshotGeneration,
            itemToken: token,
            sourceIndex: index
        ).data
        return DragSourceConfiguration(
            payloadProviders: [
                collectionReorderContentType: { payload }
            ],
            allowedOperations: reordering.allowedOperations,
            maximumPayloadBytes: 32,
            completion: { [weak self] _ in
                guard let self else { return }
                self.hideInsertionPreview()
                self.refreshAccessibleDragSource()
            })
    }

    private func reorderProposal(
        for info: DragDropInfo
    ) -> DragDropProposal? {
        guard let reordering,
            info.offer.contentTypes.contains(
                collectionReorderContentType),
            info.offer.allowedOperations.contains(
                reordering.preferredOperation)
        else { return nil }
        acceptedDropGeneration = snapshotGeneration
        return DragDropProposal(
            contentType: collectionReorderContentType,
            operation: reordering.preferredOperation)
    }

    private func updateReorderTarget(_ info: DragDropInfo) {
        guard info.proposal != nil else {
            hideInsertionPreview()
            return
        }
        autoscrollForReorder(at: info.location)
        let insertion = insertion(at: info.location)
        proposedInsertion = insertion
        showInsertionPreview(at: insertion)
    }

    /// A boundary between rows. Where a section ends, the section tells its end
    /// from the beginning of the next.
    private struct Insertion {
        var index: Int
        var section: Int?
    }

    private func insertion(at point: Point) -> Insertion {
        let y = min(max(0, point.y + contentOffset.y), contentHeight)
        let row = firstRow(endingAfter: y)
        let isPastMiddle =
            row < rowCount && y >= offset(forRow: row) + height(forRow: row) / 2
        var index = isPastMiddle ? row + 1 : row
        guard !snapshot.sections.isEmpty else { return Insertion(index: index) }
        let section = max(0, partition(snapshot.sections.count) { headerOffset($0) > y } - 1)
        let rows = rows(inSection: section)
        index = min(max(rows.lowerBound, index), rows.upperBound)
        return Insertion(index: index, section: section)
    }

    private func rows(inSection section: Int) -> Range<Int> {
        let start = snapshot.sectionStarts[section]
        return start..<start + snapshot.sections[section].items.count
    }

    private func autoscrollForReorder(at point: Point) {
        let edge = min(32, clipView.frame.size.height / 4)
        guard edge > 0 else { return }
        if point.y < edge {
            contentOffset.y -= 18
        } else if point.y > clipView.frame.size.height - edge {
            contentOffset.y += 18
        }
    }

    private func showInsertionPreview(at insertion: Insertion) {
        let preview: CollectionInsertionPreview
        if let insertionPreview {
            preview = insertionPreview
        } else {
            preview = CollectionInsertionPreview()
            insertionPreview = preview
            addBelowHeaders(preview)
        }
        let y =
            insertion.section.map {
                headerOffset($0) + sectionHeaderHeight + rowsHeight(before: insertion.index)
                    - rowsHeight(before: snapshot.sectionStarts[$0])
            } ?? offset(forRow: insertion.index)
        preview.frame = Rect(
            x: 0,
            y: max(0, y - 1),
            width: document.frame.size.width,
            height: 2)
        preview.isHidden = false
    }

    private func hideInsertionPreview() {
        acceptedDropGeneration = nil
        proposedInsertion = nil
        insertionPreview?.isHidden = true
    }

    private func performReorder(
        info: DragDropInfo,
        payload: DragPayload
    ) -> Bool {
        guard let reordering,
            payload.contentType == collectionReorderContentType,
            let record = CollectionReorderPayload(data: payload.data),
            record.collectionID == id.rawValue,
            record.snapshotGeneration == snapshotGeneration,
            acceptedDropGeneration == snapshotGeneration,
            record.sourceIndex <= UInt64(Int.max),
            let itemID = itemIDsByToken[record.itemToken],
            let sourceIndex = snapshot.items.firstIndex(where: {
                $0.id == itemID
            }),
            sourceIndex == Int(record.sourceIndex),
            let insertion = proposedInsertion,
            let operation = info.proposal?.operation,
            reordering.allowedOperations.contains(operation)
        else {
            hideInsertionPreview()
            return false
        }

        let inserted: CollectionItem
        switch operation {
        case .move:
            inserted = snapshot.items[sourceIndex]
        case .copy:
            guard let copy = reordering.copyItem?(snapshot.items[sourceIndex]) else {
                hideInsertionPreview()
                return false
            }
            inserted = copy
        case .link:
            hideInsertionPreview()
            return false
        }
        let insertionIndex = insertion.index
        // The rows of one run, which begins at `start`, after the drop.
        func edited(_ items: [CollectionItem], from start: Int, receives: Bool)
            -> [CollectionItem]
        {
            var items = items
            if receives { items.insert(inserted, at: insertionIndex - start) }
            if operation == .move {
                let source = sourceIndex + (receives && insertionIndex <= sourceIndex ? 1 : 0)
                if items.indices.contains(source - start),
                    items[source - start].id == inserted.id
                {
                    items.remove(at: source - start)
                }
            }
            return items
        }

        let next: CollectionSnapshot
        do {
            if let target = insertion.section {
                next = try CollectionSnapshot(
                    sections: snapshot.sections.enumerated().map { index, section in
                        CollectionSection(
                            knownID: section.id, revision: section.revision,
                            items: edited(
                                section.items, from: snapshot.sectionStarts[index],
                                receives: index == target))
                    })
            } else {
                next = try CollectionSnapshot(
                    items: edited(snapshot.items, from: 0, receives: true))
            }
        } catch {
            hideInsertionPreview()
            return false
        }
        let result = CollectionReorderResult(
            itemID: itemID,
            sourceIndex: sourceIndex,
            insertionIndex: insertionIndex,
            operation: operation)
        hideInsertionPreview()
        applySnapshot(next)
        reordering.didApply?(snapshot, result)
        return true
    }

    // MARK: - Diagnostics

    public var materializedRowCount: Int { activeRows.count }
    public var reusePoolCount: Int { reusePool.count }
    public var measurementCacheEntryCount: Int {
        measurementCache.count
    }

    package var hasVisibleInsertionPreview: Bool {
        insertionPreview?.isHidden == false
    }

    public func rowView(at index: Int) -> View? {
        activeRows[index]?.view
    }

    public func rowView(forItemID id: CollectionItemID) -> View? {
        activeRows.values.first(where: { $0.item.id == id })?.view
    }

    public func rowView(
        forItemID id: some Hashable & Sendable
    ) -> View? {
        rowView(forItemID: CollectionItemID(id))
    }
}
