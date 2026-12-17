extension View {
    public var needsIntrinsicContentSizeUpdate: Bool {
        intrinsicContentSizeNeedsUpdate
    }

    public var needsLayout: Bool { layoutNeedsUpdate }
    public var needsDisplay: Bool { displayNeedsUpdate }

    package func markSubtreeNeedsLayout() {
        var node: View? = self
        while let current = node, !current.subtreeLayoutNeedsUpdate {
            current.subtreeLayoutNeedsUpdate = true
            node = current.parentView
        }
    }

    package func markSubtreeNeedsDisplay() {
        var node: View? = self
        while let current = node, !current.subtreeDisplayNeedsUpdate {
            current.subtreeDisplayNeedsUpdate = true
            node = current.parentView
        }
    }

    package func invalidateDisplay(_ rect: Rect) {
        guard let damage = normalizedDisplayDamage(rect) else { return }
        if !displayNeedsUpdate {
            pendingDisplayDamage = damage
        } else if damage == .zero {
            pendingDisplayDamage = .zero
        } else if let pendingDisplayDamage,
            pendingDisplayDamage != .zero
        {
            self.pendingDisplayDamage = pendingDisplayDamage.union(damage)
        }
        displayNeedsUpdate = true
        uiContext.requestFrame()
        parentView?.markSubtreeNeedsDisplay()
    }

    private func normalizedDisplayDamage(_ rect: Rect) -> Rect? {
        guard rect.isFinite, !rect.isEmpty,
            bounds.isFinite, !bounds.isEmpty
        else { return nil }
        let left = max(rect.origin.x, bounds.origin.x)
        let top = max(rect.origin.y, bounds.origin.y)
        let right = min(
            rect.origin.x + rect.size.width,
            bounds.origin.x + bounds.size.width)
        let bottom = min(
            rect.origin.y + rect.size.height,
            bounds.origin.y + bounds.size.height)
        guard right > left, bottom > top else { return nil }
        let clipped = Rect(
            x: left - bounds.origin.x,
            y: top - bounds.origin.y,
            width: right - left,
            height: bottom - top)
        return clipped.origin == .zero && clipped.size == bounds.size
            ? .zero
            : clipped
    }

    /// Resolves the connected layout once before invoking manual layout hooks.
    public func layoutIfNeeded() {
        guard !uiContext.deferringLayoutChanges else { return }
        let root = layoutRoot
        guard root.layoutNeedsUpdate || root.subtreeLayoutNeedsUpdate else { return }
        var work: [View] = [root]
        while let view = work.popLast() {
            #if LAYOUT_DIAGNOSTICS
            ViewLayoutDiagnostics.current.schedulerVisits += 1
            #endif
            guard view.layoutNeedsUpdate || view.subtreeLayoutNeedsUpdate else {
                continue
            }
            if view.layoutNeedsUpdate {
                view.layoutNeedsUpdate = false
                view.intrinsicContentSizeNeedsUpdate = false
                if view.layoutMemberCount > 0 && !view.childSlot.participates {
                    view.solveLayout()
                    // A callback can queue edits that schedule another solve.
                    if view.layoutNeedsUpdate {
                        work.append(view)
                        continue
                    }
                }
                #if LAYOUT_PHASES
                let start = ContinuousClock.now
                #endif
                view.layout()
                #if LAYOUT_PHASES
                ViewLayoutDiagnostics.current.hooks += start.duration(to: .now)
                #elseif LAYOUT_DIAGNOSTICS
                ViewLayoutDiagnostics.current.layout(view)
                #endif
            }
            if view.subtreeLayoutNeedsUpdate {
                view.subtreeLayoutNeedsUpdate = false
                work.append(contentsOf: view.childViews.reversed())
            }
        }
    }

    public func displayIfNeeded() {
        guard !uiContext.deferringLayoutChanges else { return }
        var work: [View] = [self]
        while let view = work.popLast() {
            guard view.displayNeedsUpdate || view.subtreeDisplayNeedsUpdate else {
                continue
            }
            if view.displayNeedsUpdate {
                let requestedDamage = view.pendingDisplayDamage
                view.displayNeedsUpdate = false
                view.pendingDisplayDamage = nil
                let context = GraphicsContext(
                    textSystem: view.uiContext.services.textSystem)
                var style = view.storedStyle
                if style.border.isEmpty { style.cornerRadius = .zero }
                if style.backgroundColor != nil || !style.border.isEmpty {
                    let bounds = view.bounds
                    context.retain(&view.styleVisual, StyleInputs(style: style, size: bounds.size))
                    {
                        style.draw(in: $0, bounds: bounds)
                    }
                } else {
                    view.styleVisual = nil
                }
                view.draw(in: context)
                view.drawFocusRing(in: context)
                let recording = context.recording
                if recording != view.cachedRecording {
                    view.cachedRecording = recording
                    view.cachedPaintDamage =
                        requestedDamage == .zero ? nil : requestedDamage
                    view.recordMutation(.content)
                }
            }
            view.subtreeDisplayNeedsUpdate = false
            work.append(contentsOf: view.childViews.reversed())
        }
    }
}
