import UITestSupport
import Testing

@testable import BitmeadowUI

/// Flexible empty space.
@MainActor
@Suite(.uiContext) struct SpacerTests {
    @Test func aSpacerAbsorbsSurplusSpace() {
        let stack = View(flow: .row)
        stack.frame = Rect(x: 0, y: 0, width: 200, height: 20)

        let left = View()
        left.frame = Rect(x: 0, y: 0, width: 40, height: 20)
        let right = View()
        right.frame = Rect(x: 0, y: 0, width: 60, height: 20)
        stack.addArrangedSubview(left)
        stack.addArrangedSubview(View().grow(1))
        stack.addArrangedSubview(right)
        stack.layoutIfNeeded()

        #expect(left.frame.origin.x == 0)
        #expect(right.frame.origin.x == 140, "pushed to the far edge by the slack")
    }

    /// Two spacers split what is left, which is how a bar centres its middle
    /// section.
    @Test func spacersShareTheSurplusEqually() {
        let stack = View(flow: .row)
        stack.frame = Rect(x: 0, y: 0, width: 200, height: 20)

        let middle = View()
        middle.frame = Rect(x: 0, y: 0, width: 40, height: 20)
        stack.addArrangedSubview(View().grow(1))
        stack.addArrangedSubview(middle)
        stack.addArrangedSubview(View().grow(1))
        stack.layoutIfNeeded()

        #expect(middle.frame.origin.x == 80, "centred: 80 of slack on each side")
    }

    @Test func aMinimumLengthIsHeldEvenWithoutSurplus() {
        let row = View(flow: .row)
        let spacer = View().grow(1).layoutStyle { $0.minWidth = .points(12) }
        row.frame = Rect(x: 0, y: 0, width: 8, height: 12)
        row.addArrangedSubview(spacer)
        row.layoutIfNeeded()
        #expect(spacer.frame.size.width == 12)
    }

    @Test func aSpacerHasNoNaturalSize() {
        #expect(View().grow(1).intrinsicContentSize == .zero)
    }

    /// Slack is the first thing to give up when a stack is over-full: a spacer
    /// shrinking is invisible, a label shrinking is not.
    @Test func aSpacerGrowsAndShrinks() {
        let spacer = View().grow(1)
        #expect(spacer.layoutStyle.grow == 1)
        #expect(spacer.layoutStyle.shrink == 1)
    }

    @Test func aSpacerIsNotAnAccessibilityElement() {
        #expect(!View().grow(1).isAccessibilityElement)
    }
}

/// Dividing rules.
@MainActor
@Suite(.uiContext) struct SeparatorTests {
    /// Returns the stack too: it owns the separator, and letting it fall out of
    /// scope would leave `parentView` nil and the inference with nothing to read.
    private func separator(in axis: LayoutFlow) -> (View, Separator) {
        let stack = View(flow: .column)
        stack.layoutStyle.flow = axis
        stack.frame = Rect(x: 0, y: 0, width: 100, height: 100)
        let separator = Separator()
        stack.addArrangedSubview(separator)
        return (stack, separator)
    }

    /// The orientation a caller means every time: a rule divides the items a
    /// stack arranged, so it lies across that axis.
    @Test func orientationIsInferredFromTheEnclosingStack() {
        let (columnStack, inColumn) = separator(in: .column)
        let (rowStack, inRow) = separator(in: .row)
        #expect(inColumn.isHorizontalRule, "a rule in a column is horizontal")
        #expect(!inRow.isHorizontalRule, "a rule in a row is vertical")
        withExtendedLifetime((columnStack, rowStack)) {}
    }

    /// Outside a stack there is nothing to infer from. A horizontal rule is the
    /// commoner default.
    @Test func withoutAStackItIsAHorizontalRule() {
        #expect(Separator().isHorizontalRule)
    }

    @Test func anExplicitOrientationOverridesInference() {
        let (stack, separator) = separator(in: .column)
        separator.orientation = .vertical
        #expect(!separator.isHorizontalRule)
        withExtendedLifetime(stack) {}
    }

    /// Thick across, and nothing along — the stack stretches it the other way.
    @Test func theIntrinsicSizeIsThicknessAcrossOnly() {
        let horizontal = Separator(orientation: .horizontal)
        horizontal.thickness = 2
        #expect(horizontal.intrinsicContentSize == Size(width: 0, height: 2))

        let vertical = Separator(orientation: .vertical)
        vertical.thickness = 2
        #expect(vertical.intrinsicContentSize == Size(width: 2, height: 0))
    }

    /// Spacing is room on either side of the rule, so it counts twice.
    @Test func spacingAddsToBothSides() {
        let separator = Separator(orientation: .horizontal)
        separator.thickness = 1
        separator.spacing = 4
        #expect(separator.intrinsicContentSize.height == 9)
    }

    @Test func changingThicknessInvalidates() {
        let separator = Separator(orientation: .horizontal)
        separator.frame = Rect(x: 0, y: 0, width: 100, height: 10)
        separator.displayIfNeeded()
        separator.thickness = 3
        #expect(separator.needsDisplay)
    }

    @Test func aSeparatorIsNotAnAccessibilityElement() {
        #expect(!Separator().isAccessibilityElement)
    }
}

/// Progress bars.
@MainActor
@Suite(.uiContext) struct ProgressIndicatorTests {
    private func makeBar(width: Double = 100, height: Double = 8) -> ProgressIndicator {
        let bar = ProgressIndicator()
        bar.frame = Rect(x: 0, y: 0, width: width, height: height)
        return bar
    }

    private func paintedFill(_ bar: ProgressIndicator) -> Rect {
        bar.layoutIfNeeded()
        bar.displayIfNeeded()
        let commands = bar.layerContent.recording.commands
        guard commands.count == 2, let fill = commands.last else { return .zero }
        return Rect(
            x: Double(fill.x), y: Double(fill.y), width: Double(fill.w), height: Double(fill.h))
    }

    // MARK: - Value

    @Test func progressDrivesTheFilledWidth() {
        let bar = makeBar()
        bar.progress = 0.25
        #expect(paintedFill(bar).size.width == 25)

        bar.progress = 1
        #expect(paintedFill(bar).size.width == 100)
    }

    @Test func anEmptyBarShowsNoFill() {
        let bar = makeBar()
        #expect(paintedFill(bar).size.width == 0)
    }

    /// A caller dividing by a total that briefly reads zero should get an empty
    /// bar, not a broken one.
    @Test func outOfRangeValuesClamp() {
        let bar = makeBar()
        bar.progress = 5
        #expect(bar.progress == 1)
        bar.progress = -2
        #expect(bar.progress == 0)
    }

    /// One rule for everything that is not a number, rather than clamping
    /// infinity to full and NaN to empty — a caller producing either has a bug,
    /// and two behaviours would only make it harder to spot.
    @Test func aNonFiniteValueReadsAsEmpty() {
        let bar = makeBar()
        bar.progress = 0.5
        bar.progress = .nan
        #expect(bar.progress == 0)

        bar.progress = 0.5
        bar.progress = .infinity
        #expect(bar.progress == 0)
    }

    // MARK: - Geometry

    @Test func advancingAndRemovingTheFillDamagesOnlyTheChangedBand() {
        let bar = makeBar()
        bar.progress = 0.25
        #expect(paintedFill(bar).size.width == 25)
        #expect(bar.hitTest(Point(x: 10, y: 4)) === bar)
        bar.progress = 0.75
        #expect(!bar.needsLayout)
        #expect(paintedFill(bar).size.width == 75)
        #expect(bar.cachedPaintDamage == Rect(x: 25, y: 0, width: 50, height: 8))
        bar.progress = 0
        #expect(paintedFill(bar).isEmpty)
        #expect(bar.layerContent.recording.commands.count == 1)
        #expect(bar.cachedPaintDamage == Rect(x: 0, y: 0, width: 75, height: 8))
    }

    @Test func aCentredBarFillsOutwardFromTheMiddle() {
        let bar = makeBar()
        bar.orientation = .horizontalCentered
        bar.progress = 0.5
        let clip = paintedFill(bar)
        #expect(clip.size.width == 50)
        #expect(clip.origin.x == 25, "centred, so a quarter of the bar on each side")
    }

    /// A vertical meter reads upward, so it fills from the bottom.
    @Test func aVerticalBarFillsUpward() {
        let bar = makeBar(width: 8, height: 100)
        bar.orientation = .vertical
        bar.progress = 0.25
        let clip = paintedFill(bar)
        #expect(clip.size.height == 25)
        #expect(clip.origin.y == 75, "anchored to the bottom")
    }

    /// Fully rounded by default, which is what the reference uses everywhere.
    @Test func endsAreRoundedToHalfTheThickness() {
        let bar = makeBar(width: 100, height: 8)
        bar.progress = 0.5
        bar.layoutIfNeeded()
        #expect(bar.cornerRadius == 4)
    }

    @Test func anExplicitRadiusOverridesTheDefault() {
        let bar = makeBar()
        bar.barCornerRadius = 0
        bar.layoutIfNeeded()
        #expect(bar.cornerRadius == 0)
    }

    @Test func aBarHasThicknessButNoNaturalLength() {
        let bar = ProgressIndicator()
        #expect(bar.intrinsicContentSize.width == 0)
        #expect(bar.intrinsicContentSize.height > 0)

        bar.orientation = .vertical
        #expect(bar.intrinsicContentSize.height == 0)
        #expect(bar.intrinsicContentSize.width > 0)
    }

    // MARK: - Theming

    @Test func trackAndFillFollowThePalette() {
        let bar = makeBar()
        bar.palette = .dark
        bar.layoutIfNeeded()
        #expect(bar.backgroundColor == Palette.dark.surfaceVariant)

        bar.palette = .light
        #expect(bar.backgroundColor == Palette.light.surfaceVariant)
    }

    // MARK: - Indeterminate

    @Test func anIndeterminateBarHasNoValueUntilItHasProgressAgain() {
        let bar = makeBar()
        bar.progress = 0.25
        bar.isIndeterminate = true
        bar.progress = 0.5
        #expect(bar.accessibilityValue == nil)
        #expect(bar.accessibilityRole == .progressIndicator)
        #expect(paintedFill(bar).isEmpty)
        #expect(bar.hitTest(Point(x: 10, y: 4)) === bar)
        bar.isIndeterminate = false
        #expect(bar.accessibilityValue == "0.5")
        #expect(paintedFill(bar).size.width == 50)
        #expect(bar.subviews.isEmpty)
    }

    @Test func aBarDescribesItselfAsAProgressIndicator() {
        #expect(ProgressIndicator().accessibilityRole == .progressIndicator)
    }
}

@MainActor
@Suite(.uiContext) struct RetainedFillTests {
    @Test func movingOrRecoloringAnEllipseReusesItsLocalPath() throws {
        var fill = FillVisual()
        let rect = Rect(x: 2, y: 3, width: 16, height: 16)
        let first = GraphicsContext(textSystem: testTextSystem())
        first.fill(&fill, shape: .ellipse, in: rect, color: Color(0, 0, 0, 1))
        let geometry = try #require(fill.geometry)
        let moved = Rect(x: 14, y: 7, width: 16, height: 16)

        let actual = GraphicsContext(textSystem: testTextSystem())
        let expected = GraphicsContext(textSystem: testTextSystem())
        for context in [actual, expected] {
            context.scaleBy(x: 2, y: 3)
            context.clip(to: Rect(x: 0, y: 0, width: 20, height: 20))
            context.alpha = 0.5
            context.shouldAntialias = false
        }
        let transform = actual.currentTransform
        actual.fill(&fill, shape: .ellipse, in: moved, color: Color(1, 1, 1, 1))
        #expect(fill.geometry === geometry)
        #expect(actual.currentTransform == transform)

        var path = Path()
        path.addEllipse(in: Rect(origin: .zero, size: moved.size))
        expected.translateBy(x: moved.origin.x, y: moved.origin.y)
        expected.fill(path, with: .color(Color(1, 1, 1, 1)))
        #expect(actual.recording == expected.recording)

        actual.fill(&fill, shape: .roundedRect(radius: 2), in: moved, color: Color(1, 1, 1, 1))
        #expect(fill.geometry !== geometry)
    }

    @Test func unchangedFragmentsReuseTheirRecordingAndRebaseLocalOffsets() {
        var visual: GraphicsContext.Visual<Int>?
        var calls = 0
        let system = testTextSystem()
        let layout = TextLayout(text: "text", font: .systemFont(ofSize: 12), textSystem: system)
        let rect = Rect(x: 0, y: 0, width: 20, height: 20)
        func draw(_ context: GraphicsContext) {
            context.fill(rect)
            context.draw(layout, in: rect)
        }
        for prefix in [false, true, false] {
            let retained = GraphicsContext(textSystem: system)
            let complete = GraphicsContext(textSystem: system)
            if prefix {
                draw(retained)
                draw(complete)
            }
            retained.retain(&visual, 1) {
                calls += 1
                draw($0)
            }
            draw(complete)
            #expect(retained.recording == complete.recording)
        }
        #expect(calls == 1)
    }

    @Test func aSwitchMatchesIndependentPathsInBothPositions() {
        let control = Toggle()
        control.frame = Rect(x: 0, y: 0, width: 38, height: 22)
        for on in [false, true, false] {
            control.isOn = on
            control.displayIfNeeded()
            let expected = GraphicsContext(textSystem: testTextSystem())
            var track = Path()
            track.addRoundedRect(control.bounds, radius: 11)
            expected.fill(
                track, with: .color(control.resolve(on ? .role(.primary) : .role(.surfaceVariant))))
            var thumb = Path()
            thumb.addEllipse(in: Rect(x: 0, y: 0, width: 16, height: 16))
            expected.translateBy(x: on ? 19 : 3, y: 3)
            expected.fill(
                thumb,
                with: .color(control.resolve(on ? .role(.onPrimary) : .role(.onSurfaceVariant))))
            #expect(control.cachedRecording == expected.recording)
        }
    }

    @Test func aChangingBarKeepsTheTrack() throws {
        let bar = ProgressIndicator()
        bar.frame = Rect(x: 0, y: 0, width: 100, height: 8)
        bar.layoutIfNeeded()
        bar.displayIfNeeded()
        let track = try #require(bar.styleVisual)
        for value in [0.5, 1, 0] {
            bar.progress = value
            bar.displayIfNeeded()
            let expected = GraphicsContext(textSystem: testTextSystem())
            expected.fillRect(bar.bounds, color: bar.resolve(bar.trackColor), cornerRadius: 0)
            expected.fillRect(
                Rect(x: 0, y: 0, width: 100 * value, height: 8),
                color: bar.resolve(bar.fillColor), cornerRadius: 0)
            #expect(bar.styleVisual === track)
            #expect(bar.cachedRecording == expected.recording)
        }
    }

    @Test func aCustomOverrideRunsOncePerInvalidationAndKeepsItsWholeRecording() {
        final class Panel: View {
            var draws = 0
            override func draw(in context: GraphicsContext) {
                draws += 1
                for i in 0..<128 {
                    context.fill(Rect(x: Double(i), y: 0, width: 1, height: 1))
                }
            }
        }
        let view = Panel()
        view.frame = Rect(x: 0, y: 0, width: 128, height: 1)
        view.displayIfNeeded()
        view.displayIfNeeded()
        #expect(view.draws == 1)
        let first = view.cachedRecording
        view.setNeedsDisplay(Rect(x: 4, y: 0, width: 1, height: 1))
        view.displayIfNeeded()
        #expect(view.draws == 2)
        #expect(view.cachedRecording == first)
        #expect(first.commands.count == 128)
    }

    @Test func recoloringALabelKeepsTheShapedParagraph() throws {
        let label = Label("Ångström שלום مرحبا")
        label.frame = Rect(x: 0, y: 0, width: 260, height: 40)
        label.displayIfNeeded()
        let first = try #require(label.cachedRecording.textLayouts.first?.storage)
        label.textColor = Color(0.25, 1, 0, 0.5)
        label.displayIfNeeded()
        let next = try #require(label.cachedRecording.textLayouts.first?.storage)
        #expect(first.handle == next.handle)
        #expect(label.cachedRecording.commands.first?.color == label.textColor)
        #expect(label.cachedRecording.commands.first?.overridesForeground == true)
    }

    @Test func onlyTheReplacedIconChangesInADensePanel() {
        let panel = View()
        let icons = (1...128).map { i in
            let view = ImageView(
                image: ImageHandle(id: UInt64(i)), imageSize: Size(width: 16, height: 16))
            view.frame = Rect(x: Double(i * 16), y: 0, width: 16, height: 16)
            panel.addSubview(view)
            return view
        }
        panel.displayIfNeeded()
        let before = icons.map(\.imageVisual)
        icons[55].image = ImageHandle(id: 999)
        panel.displayIfNeeded()
        #expect(icons.indices.filter { before[$0] !== icons[$0].imageVisual } == [55])
        #expect(icons[55].cachedRecording.commands.first?.imageHandle == 999)
        icons[55].image = nil
        panel.displayIfNeeded()
        #expect(icons[55].cachedRecording.isEmpty)
        #expect(icons[55].imageVisual == nil)
    }

    @Test func aSliderMovesItsThumbWithoutChangingTheTrack() throws {
        let slider = Slider()
        slider.frame = Rect(x: 0, y: 0, width: 100, height: 24)
        slider.value = 0.25
        slider.displayIfNeeded()
        let before = slider.layerContent.recording.commands
        slider.value = 0.75
        slider.displayIfNeeded()
        let after = slider.layerContent.recording.commands
        try #require(before.count == 3 && after.count == 3)
        #expect(before[0] == after[0])
        #expect(after[2].transformTX - before[2].transformTX == 50)
    }
}
