# Bitmeadow UI API Contract

## Invariant

Bitmeadow uses Apple-shaped names only where they communicate supported
behavior. BitmeadowUI is a retained, main-actor UI model over a retained layer
tree; it is not an AppKit, UIKit, Core Animation, or Core Graphics
implementation. The platform host owns surfaces, event-loop integration,
activation, environment sources, and teardown.

Apply the [Apple API review](../application-framework-architecture.md#apple-api-alignment)
to changes in public vocabulary, defaults and lifecycle.

## Ownership and lifecycle

`View`, `Window`, `WindowScene`, controllers, and mutable UI services are
main-actor objects. Every view and window belongs to one `UIContext`. A
renderable `WindowScene` is created from an explicit `UIContext` and visual
`Layers.Context` pair inside the package. Applications use the
scene and view interfaces. The host owns layer creation and registration.
It never creates an in-memory renderer as a fallback.

Construction closures install their context task-locally for the complete
synchronous or asynchronous operation. Async child tasks inherit the scope;
unrelated tasks do not share a process-wide context stack. The closures are
syntax for assigning ownership, not global application state. Different
`WindowGroup` leaves receive different semantic contexts, even when the host
chooses to render them through the same backend.

There is no implicit detached semantic context. Creating a `View`, `Window`,
or another identity-owning UI object outside an installed construction scope
is a programmer error. Tests, previews, and measurement tools explicitly use
`UIContext.construct { ... }`. Production composition roots install the
semantic and visual pair while materializing a scene. A retained object never
consults the construction scope again for ordinary mutation; APIs such as
`Transaction.run(in:)` take an owning view and derive the context from it.

BitmeadowApp materializes the app's scene description once. A platform host
provides a visual context for each typed presentation request, retains the
resulting scene, assigns protocol surfaces and outputs, drives activation
transitions, and disconnects the scene during teardown. BitmeadowApp does not
re-evaluate `body` to reconcile state and does not own a frame loop.
An embedded host retains the application after startup returns. Its
owner explicitly detaches it when the embedding ends. The application
remains alive during scene disconnect callbacks.

Each `UIContext` is constructed with one immutable `UIHostServices` bundle:
one `TextSystem`, one `Pasteboard`, one image source resolver, and one
diagnostic sink. The context owns the resulting image-request pipeline and
environment generation. Services are complete before retained materialization;
there is no mutable process-global installation path and two live contexts may
use different backends.

## Apple-to-Bitmeadow mapping

| Familiar concept | Bitmeadow API | Contract and deliberate difference |
| --- | --- | --- |
| `NSView` / `UIView` | `View` | Retained hierarchy, layout, hit testing, focus, accessibility, and drawing invalidation. Coordinates are top-left-origin with positive Y downward. |
| `NSWindow` | `Window` | Retained content and responder ownership. `WindowRole` is a portable host intent, while `WindowLevel` controls only scene ordering. Protocol configuration stays in the host adapter. |
| `NSWindowScene` / scene session | `WindowScene` | Explicit semantic and visual ownership, multiple windows, activation transitions, input routing, publication, and teardown. |
| `NSGraphicsContext` / `CGContext` | `GraphicsContext` | Records a whole-view immutable command list in logical `Double` coordinates. It is not an immediate framebuffer context; safe local invalidations can be replayed under a damage clip while preserving untouched backing pixels. |
| `CGPath` | `Path` | Value geometry for move, line, quadratic/cubic curve, arc, close, and winding/even-odd fill. It is not toll-free bridged and carries no paint state. |
| `CALayer` | `Layers.Layer` | Retained geometry, transform, clip, shadow, backdrop, content, and ordered children. Bitmeadow exposes only properties required by its renderer. |
| `CATransaction` | `LayerTransaction` and BitmeadowUI `Transaction` | Eager model writes with batched publication. Completion means accepted/terminal presentation according to the documented animation path, not arbitrary run-loop drainage. |
| `CABasicAnimation` / spring animation | Bitmeadow layer and view animation APIs | Presentation-time interpolation for frame, opacity, corner radius, backdrop opacity, and transform. Layout and arbitrary custom properties use main-actor value animation. |
| `NSVisualEffectView` / `UIVisualEffectView` | `VisualEffectView` | Semantic material, blend scope, active state, emphasis, mask, radius, and opacity. The host renderer resolves these into Bitmeadow backdrop parameters rather than Apple material internals. |
| `NSTextField`, `NSTextView`, text input client | `TextField`, `TextView`, `TextInputClient` | Retained shaped layout, UTF-safe editing, selection, composition, and platform input-method adapters. Secure values are redacted from accessibility and surrounding-text export. |
| `NSAccessibility` / UIKit accessibility | `Accessible`, `AccessibilityTree` | Neutral stable semantic snapshots and actions. Platform adapters translate them to AT-SPI or another native accessibility system. |

## Coordinates, scale, and drawing

Scene, window, view, and surface coordinates use logical points as `Double`.
Origins are top-left and Y increases downward. A host-provided
`BackingScaleFactor` converts at surface/backing-pixel boundaries. Public
geometry remains in `Double` until transaction lowering narrows it once for
the render model.

Built-in controls retain named drawings within a view. A slider or toggle
updates a thumb's placement and material independently of its track. A
progress bar keeps the track under the layer's rounded clip. Plain labels,
buttons and fields supply foreground RGBA at paint time. Foreground alpha
colors the glyphs directly. A separate paragraph fade applies once to the
composited ink, including overlapping runs and backgrounds. Selection, composition
underlines, the caret and the focus ring can change while the paragraph
and its glyphs remain live. Rich text keeps its run paints. Each control
still has one hit target and one backing.

`draw(in:)` recreates the view's complete retained recording after display
invalidation. Save/restore, transforms, clips, paths, gradients, text and
images are recording operations. Localized damage is an
optimization and does not change this semantic contract. Publication retains
equal recordings by content. When the backing size, color range and image
dependencies are stable and every command is localizable, the renderer
copies the prior backing, clears only the outward-rounded pixel damage,
and replays contributing commands in order under that clip. Large bounded
recordings use a [coverage index](../../architecture/bitmeadow-runtime-architecture.md#rendering-and-presentation).
Short or uncertain recordings replay in full. A replaced image can
change pixels outside the view's local damage, so its new generation
requires a full backing repaint. First paint, size changes, invalid
damage and composite-property changes conservatively
repaint and damage the complete affected footprint.

The view keeps pending damage separate from damage for the last changed
recording. A draw consumes the pending region at entry. An invalidation
raised during that draw belongs to the next display. Full invalidation
supersedes any pending region and needs no rectangle storage.
Each partial recording identifies the content generation it replaces.
A publisher can use its damage only if it accepted that generation.
After it misses a recording, repaint the next changed backing in full.
Resume local updates from that accepted base.

The view fills its rectangular backing. The layer applies the presented
corner radii once when compositing that backing. Changing only the corner
mask reuses a plain background recording. Borders retain their own inset
geometry and may need new paint when their radii change.

## Environment and materials

Appearance, increased contrast, reduced motion, reduced transparency, and text
scale are scene-local `UIEnvironment` values owned by `UIContext`. Platform
hosts update them. Views inherit explicit appearance and palette overrides
through ancestors before resolving against that environment. When insertion
or direct reparenting changes the effective palette or appearance, refresh
the adopting subtree so controls that resolved colors during construction
paint with their new environment.

Backdrop materials are semantic requests. `VisualEffectView` never promises
Apple's private blur, vibrancy, saturation, or noise recipes. Reduced
transparency resolves the same request to an opaque semantic fallback.

## Window roles and host boundaries

`WindowRole` communicates one of ordinary application, layer surface, popup,
notification, overlay, lock, or hosted-content intent. It does not contain
Wayland anchors, exclusive zones, margins, keyboard-interactivity flags,
configure serials, or ack state. Those values belong to the Wayland adapter.
`WindowLevel` independently orders portable scene content and must not be used
as a protocol-role substitute.

## Supported animation properties

Compositor-side retained animation supports presentation-safe layer
properties: frame, opacity, corner radius, backdrop opacity, and transform.
Animation replacement is keyed by retained layer/property identity and reports
one terminal outcome. Main-actor value animation covers properties that must
mutate semantic state or trigger layout. Reduced motion atomically applies the
terminal semantic value for motion-scaled animation.

## Transactions and presentation completion

BitmeadowUI mutations update the live semantic model immediately. A
`Transaction` scopes immutable action policy around those writes; it does not
hold a second copy of view state. Publication authors one sparse visual
transaction from dirty generations. A paced context holds ordinary explicit
commits until the frame. Publication drains those earlier commits in order
and waits for the sink to accept its own transaction before updating the
visual cache. A rejected batch fails its own completions and those of
the dropped suffix. Earlier accepted work still awaits presentation.
The UI context coalesces requests through the end of each frame,
including a frame that rejects the publication.
When removing an old subtree, stop at each branch that moved to a
surviving parent. It keeps its layers and registered content.

Transaction and animation completion is exactly-once terminal state:
completed, cancelled, superseded, skipped for reduced motion, or failed.
Compositor-backed completion resolves from presentation acknowledgement.
In-memory hosts resolve at accepted commit because they have no presentation
clock. Replacing an animation for the same retained layer/property identity
supersedes the previous request.

## Automatic observation

Conform a view to [`ViewPropertyUpdating`](../../../frameworks/ui/Sources/BitmeadowUI/ViewObservation.swift)
to project observable inputs into retained controls. Keep UI models on
the main actor. `updateProperties()` owns the view's model dependencies.
Layout assigns geometry and drawing records paint from that state.
Resizing and repainting leave the current property registration intact.
Ordinary views and controls have no observation registration.

When migrating a subclass that overrides `View.updateProperties()`,
add `ViewPropertyUpdating` and remove `override` from that method.
Move model reads from `layout()` or `draw(in:)` into `updateProperties()`.
Prefer an existing setter.
For example, the [SDK control test](../../../sdk/Tests/ApplicationUmbrellaTests/ApplicationUmbrellaTests.swift)
assigns `isSelected` and uses it when drawing. The control already
invalidates its paint. For custom state compare the new value with
the stored one. If it changed,
use `invalidateIntrinsicContentSize()` for measurement, `setNeedsLayout()`
for placement or `setNeedsDisplay()` for paint. A value can affect
more than one output.

`LayoutScheduler.run(roots:)` visits pending property updates from
parents to children before layout and display. Every conforming view starts
with an update pending. Call `setNeedsUpdateProperties()` for inputs outside
Observation or `updatePropertiesIfNeeded()` to apply pending content
immediately on one view. Avoid writing a dependency from its own hook.

Each registration observes completed writes and queues at most one
main-actor invalidation without inheriting the writer's construction
scope. Repeated writes coalesce until the update reads the latest
values. Replacing the registration or removing the view revokes queued
delivery. Reattachment updates properties and reuses retained geometry
and paint when their inputs still match. Observation keeps neither
the model nor the view alive.

## Layout, scrolling, and collection identity

Layout runs on the main actor. Use `import Bitmeadow` for the layout values
defined by BitmeadowUI. The [solver](../../../frameworks/ui/Sources/BitmeadowUI/Layout/LayoutSolver.swift)
is internal. `measure(_:)` returns a size without changing geometry.
`arrange(in:)` assigns final frames. `LayoutConstraints` canonicalizes
minimums, maximums and invalid proposals. Each view stores its own
[`LayoutStyle`](../../../frameworks/ui/Sources/BitmeadowUI/ViewLayout.swift).
The connected layout root stores measurement caches and logical
results. Reordering preserves identity. A solver slot can move during
compaction or be reused after removal. Work that survives a pass checks
the view and its attachment generation. Detaching changes that generation
even if reattachment gives the view the same slot. A detached subtree can
measure independently and carries its last published geometry to a new root.
When a root dies, outstanding deliveries expire. The retiring store drops
all borrowed view references and solver caches together. Surviving members
can read their last published results. Those slots are never reused and
the last member releases the storage when it moves or dies.
`View(flow:)` configures flex and `View(grid:)` configures grid. A view's
style also controls its size and placement in the parent's layout. The
default view shrink factor is one. A label measures, reports baselines
and draws with the shaped text for the final width.

Each UI context keeps up to 4,096 short single-line label histories.
On a shared lookup hit, move the slot to the newest end of the
[ring](../../../frameworks/ui/Sources/BitmeadowUI/LabelLayouts.swift)
by changing its links. One slot holds a natural line and up to eight
cuts. Limit the entire ring to 16,384 layouts including natural lines.
Reclaim a least recently used slot when either limit needs space.
On a reversal, use only widths previously proved for the same line.
A live line can point directly to its slot while it still owns it.
Both the text and font family must fit 64
UTF-8 bytes each. The key checks the original text bytes, scaled font
and line break mode. The label applies alignment. Never store failed layouts
or editor contents in this history. Natural and constrained measurements
remain distinct. Each layout can keep one plain glyph recording for
the current foreground. An unstyled label with no focus ring can use
that recording whole. Manual draws use the caller's graphics state
and cannot populate the plain recording.
Custom drawing still receives a fresh context on every requested display
pass. Live labels retain their own layouts across eviction.
A single line depends on a width only where that width truncates or
wraps it. A width that holds the whole line, and any width for a
clipped line, keeps the natural layout. The label places that line by
its alignment and the paragraph's direction within the whole points of
its width, and its bounds cut what lies past them. Labels of every
alignment share the one layout. A clipped line narrower than its text
shows cut ink, never a shorter line. Measurement still reports the
proposed width.
A truncated, wrapped or multi-line label asks the backend for the
layout that spans its width. The backend lays the text out for a
container width that the lines alone decide, so every width that
breaks and cuts the text alike gets an equal layout, whatever width
asked first. That width is the whole points the longest line and its
ellipsis take, wherever it gives the same lines and is no wider than
the asked width. Making the layout then costs one more break of the
shaped text, and the layout knows only the asked whole width. Each
other whole width asks the layout as a label reaches it: the backend
breaks the retained shaped text again for that width, shapes nothing,
and compares the lines with the ones it keeps. A layout holds no width
narrower than the one it was made for. The answer for a width never
follows from its neighbors, since an ellipsis or a space that does not
break can fit one width and not the next one up. Text that fits its
natural lines holds for every wider container without asking. Where
the longest line's width breaks the text differently, as in a
container narrower than a glyph, and for head and middle truncation,
the backend lays out for the narrowest neighboring width that gives
the lines and reports the range it tried, which ends at a multiple of
64 points at the latest. The label keeps its layout at every width the
layout holds, and labels that share the layout share its answers. It
lays a single line out from the
leading edge and places it as it places a natural line. Several lines
keep the alignment the backend gave them within the width made for,
and the label moves them as one block by the alignment's share of the
whole points its width adds. Head and middle truncation keep as many
graphemes as fit the whole points of the width. The shared history
holds the four latest layouts of a short bounded line.
A font collection change or backend installation
invalidates the history on next use. Both per-label lookup and recording
comparison check the originating backend and generations.

The [publisher](../../../frameworks/ui/Sources/BitmeadowUI/ViewPaintCache.swift)
interns registered paint by full recording and drawing size. An
unstyled label records its ink from the
recording's own origin and states an anchor: the share of the view's
width before the text, which alignment and direction give, and an
offset. For a single line the offset is that share of the line's
advance. For several lines it is that share of the whole points their
layout was made for. The anchor never follows
from where one width happened to put the text. Use the far bounds of
the recorded ink plus the antialias fringe for registration. The
recording carries the view widths it holds for. A natural line holds
from a lowest width up: none for a clipped
line of at most 64 UTF-8 bytes, the line's advance where a narrower
view truncates or wraps, and the ink's width for longer text, so
that a registration never covers much ink that no view shows.
Truncated and wrapped text holds at the widths its layout holds, which
the label asks at each resize, and a single line gives way where its
natural line takes over. Such
text of more than 64 UTF-8 bytes is anchored only in a view at least as
tall as its lines. A
resize within those widths changes placement and clipping without
requesting display, under every alignment. The renderer places the
ink whole pixels from the cell's origin. A label that draws its text
itself, outside those widths or with a style, places it by the same
anchor and marks the command to start on a whole pixel, so both show
the same pixels. A
resize cannot clear pending display work. A partial
edit must resolve the new drawing's extent even if geometry is clean.
Other views and styled drawings register at the view size. Equal hashes still
require equal recordings. An immutable built-in drawing can supply its
digest when it is the complete recording. Different retained digests
prove a change. Hash floating-point values with the same equality as
the commands, including both signs of zero. Any change to commands,
payload, layouts or shader sources invalidates that digest.
Accepted appearances share a reference. Stage acquisitions and releases
in order. Only after acceptance, settle all counts before recycling any
registration. A swap can release and reacquire the same painting. Check
each entry once for eviction, including every departing user's reason
for releasing it. When a same-size
`Label` edit releases the last user of a short, single-foreground label,
the publisher can keep its registration among 4,096 recent entries.
Removal alone adds nothing. Eviction preserves live users. Replacing the
font collection or backend expires that history on the next publication
that reconciles paint. Invalidating the publisher releases its claims.
Each renderer budgets [glyph images](../../graphics/rendering-architecture.md#glyph-composition)
independently.

A view owns one ordered set of native children. Layout membership is a
slot on that attachment. `addSubview` and `setBody` leave placement to
`layout()`. Use `addArrangedSubview` or `setArrangedBody` for automatic
placement. Flex and grid read arranged and foreign slots in native order.
Replacing one slot preserves unrelated siblings
and the identity and focus of retained members. A replacement with a
duplicate, an ancestor or a child from another context leaves the tree
unchanged. A scroll document belongs to its clip view. Moving a child
clears its previous membership, including document and window roots.

Each child records its position in native order. An edit updates the
positions it moves and invalidates pending lists that used the old
positions. Recheck ownership after callbacks before installing a layout
attachment. A parent link reads as empty from the last release, even if
destruction on the main actor is pending. A child can join another parent
in that interval. Only the current parent may clear its membership.

Invalidate measurement when any intrinsic input changes. A manual parent
depends on its child's intrinsic size by default. When placement never
reads that child's measurements or baselines, the parent can call
`setIntrinsicSizeDependency(on: child, enabled: false)` after attachment.
This excludes only the parent layout request from that child's intrinsic
invalidation. A leaf label has no local placement work, so changing its
text can update paint and accessibility without a layout pass. The next
measurement reads the new text. Custom layout hooks, existing requests
and automatic layout still run.

Re-enabling schedules parent layout. The dependency belongs to the
attachment. Reordering keeps it, detaching clears it, and arranged,
foreign and document slots always use their usual layout rules. Defer a
dependency change during layout in the same order as hierarchy edits.

The scheduler commits the connected root's logical results before
arranging its members.
Each changed member receives one arrangement in placement order, even
when only insets, visibility, overflow or baselines change. An exiting
member keeps its animated frame. Inside an arrangement callback,
`layoutResult` exposes committed geometry. A later sibling's `frame`
still holds its previous value until that sibling is arranged. An override
can decline the write or assign multiple frames. The view owns the last
accepted frame across detachment and root retirement. Layer publication
captures that frame. A translation with stable identity, attachment,
order and other property generations can carry just the new frame,
clip rule and action policy alongside its dirty generations.

When the accepted painting is anchored text and only geometry changes,
the same rule covers a resize. With no action, capture an absolute
placement (layer, frame and bounds-clip rule) in the transaction.
Only one path authors a layer's geometry. Keep mixed and animated
changes in the ordered property journal. Validate placement targets
against the final hierarchy alongside property targets before applying
either. Apply placements in order after general properties and before
paint replacements. Acknowledge the captured frame and generation in
the layer descriptor and publisher cache only after acceptance.

Replacing a nonempty recording at the same size on an existing painted
layer needs only the layer ID, new registered painting and optional local
damage. The accessibility label can change with the recording. Keep the
accepted paint claim and descriptor until the sink accepts the entire
transaction. Use local damage only against the recording it describes.
An intervening rejected edit can require repainting the whole layer.

Keep full snapshots for first bindings, clears, other resizes, external images,
backdrops, property links, pending animation requests and mixed visual
edits. Preserve native order and use the same geometry update for
translations and full snapshots. A rejected
transaction preserves the last accepted layer state and leaves the
pending damage available for retry. Release provisional layers and
retire captured animation additions with completion handles before
invoking failure callbacks. Fail those handles once, even when paint
preparation stops before animation binding. Preserve later requests on
the same property. Acceptance acknowledges only the captured generations.
An isolated paint edit carries content and accessibility generations,
a translation carries geometry, and a snapshot carries every domain.
Edits made inside the commit sink stay pending.
Reserve the ordered batch from dirty frames. Carry absolute coordinates
for each identity through validation and acceptance. A shared damage
interval permits different translations, resizes and action policies.
After ordered topology changes, validate shared ancestor paths once
per transaction. Keep all writes in order, including repeated writes.
Measurement and arrangement callbacks defer
hierarchy and style edits until delivery finishes.

Each registered painting, client surface or snapshot wrapper owns a
single host claim. A descriptor and pending layer mutations share that
wrapper. Their last release returns the claim. The renderer independently
pins resources reachable by a published scene.

Each frame write records its own animation policy and generation. Consecutive
siblings share propagation of the latest geometry generation up their
ancestor path. A read of subtree generations during arrangement sees all
preceding writes. Publication compares the latest generation across
subtree domains to skip clean branches. The per-domain values remain
available for accessibility and for deciding which view properties changed.
The host can observe a frame request during delivery.
Active text input follows its view synchronously. Hit testing uses fractional bounds.

The delivery cursor scopes the window, parent and current recipient to
one pass. Animated removal can authorize another writer without changing
the recipient. Commit exact absolute origins immediately. Adjacent plain
views moving by different amounts can share a damage interval. Finish
the interval before calling an override or exposing damage to an observer.
Flush pending propagation before switching parents and release the cursor
before draining deferred edits. No frame read depends on the cursor.

Layout and display track their pending child positions independently.
Each pass follows a single branch directly, orders sparse work by child
index and visits every child after an edit invalidates those positions.
Both passes keep the original child array alive while callbacks run.
Display checks pending work as each sibling comes up. Layout also checks
that the child still belongs to the scheduling parent.
The publisher orders removals only when a cached subtree may have left.

Layout requests follow the current hierarchy. `layoutIfNeeded()` checks
the connected root even when the calling member is clean. A manual
subtree or detached view checks its own pending work. A flush leaves
display requests pending. During delivery, defer writes to other views
in order, even if the requested frame matches the current frame. An
earlier queued write may change it before the assignment runs.

A dirty child can request
a hook without changing geometry. Run pending hooks in parent-before-child
order, skip detached recipients and revisit branches scheduled during a
hook before displaying the result.

[Pixel alignment](bitmeadow-ui-graphics-contract.md#backing-pixels) belongs to
the renderer. Setting `isHidden` collapses an
arranged view. Style visibility `.hidden` reserves space and `.excluded`
zeros the subtree. Overflow `.clip` and `.scroll` clip to bounds. Scroll
owners control offsets. Animated removals serialize exit and reflow,
cancel on detach and complete each request once, including reduced motion.

`frame` positions a view in its parent; `bounds.origin` scrolls the view's
contents without rewriting child frames. Scroll views clip to bounds and keep
logical offsets independent of backing scale. List and virtual-grid snapshots
require unique stable `CollectionItemID` values. Moves preserve retained cell
identity; a content `revision` controls reconfiguration independently of
selection and focus. View and paint counts remain bounded to the prepared
content and reuse pool.

One [scroll engine](../../../frameworks/animation/Sources/BitmeadowAnimation/ScrollEngine.swift)
per axis decides where scrolled content is. Fingers on the content follow
`UIScrollView`'s motion and trackpads `NSScrollView`'s. `contentOffset` lies
outside its limits only while fingers hold content past an edge or it returns,
and `overscroll` says by how much. Elasticity is chosen per axis. A wheel with
detents never leaves the edges. Setting `contentOffset` ends a motion. Rows
inserted or measured above the visible ones carry it along. A trackpad gesture
that begins at a limit belongs to the nearest ancestor that can scroll, for as
long as it lasts.

Each UI frame of a motion publishes its path. The offset follows it from the
engine's own begin time, up to the last prepared row, and the indicator's
thumb follows the offset. The display shows the offset rounded to whole
pixels, and what is linked to it follows the rounded one. `contentOffset`
keeps the exact value.
The renderer runs it by itself, so a busy UI stops neither the content nor its
indicator before that limit, and content held there goes on from where it
stopped. The UI sleeps meanwhile. It wakes to prepare more rows, at the end,
and for each frame only with an `onScroll` observer. Every event first brings
the offset to what was shown at the event's time, and reading `contentOffset`
to what is shown now. Between frames `scrollVelocity` and `overscroll` are as
the last of these left them.

On Linux a gesture that began to scroll moves the content without the UI too,
in its release and bounce as well. The UI hears of a gesture's end but not of
its movement, and learns the offset as above. Writing `contentOffset`,
disabling scrolling or removing the view takes the gesture back. A subclass
that handles scroll events itself overrides `isCompatibleWithResponsiveScrolling`
to return `false`, and then receives each one. Elsewhere the thread that runs
the UI receives input, so a drag stops with it. The
[scrolling architecture](scrolling-architecture.md) has the details.

A document that creates its content as needed declares it through
`View.preparedContentRect` and creates it in `prepareContent(in:)`. The
scroll view prepares the visible area at once. Each later UI frame adds half
a viewport, until two viewports or 1,500 points are ready on each side, and
twice that ahead of a motion. Content further behind is released. Lists
and grids prepare their rows this way. `UIContext.handleMemoryPressure()`
returns them to the visible rows until the next scroll and drops decoded
images. Every application host calls it when the system runs short of memory.

Scrollable content consumes continuous distance. Controls that step through
discrete values use `ScrollDetentAccumulator` to accumulate fractional steps,
discard the remainder on reversal, and cap wheel events at one step apiece.

### Layout model

Every container follows one protocol. A parent offers space, a child
answers with its size and baselines, and the parent places it. Layout
information crosses only parent and child, so an edit has a bounded
reach. Stacks and grid are the built-in containers.

Layout aims at the behavior of a native Apple application: when a row
runs short its content compresses and truncates, and a child has no
content-sized floor unless its style sets a minimum. Where a Bitmeadow
container and an AppKit stack view express the same arrangement, AppKit
is the reference for the result. Bitmeadow promises neither source
compatibility with AppKit nor CSS conformance.

Create a Swift stack with `View(axis: .horizontal, spacing: 8)` or
`View(axis: .vertical)`. It uses the existing arranged children and
layout style. Both this initializer and `View(flow:)` stretch automatic
cross sizes by default. Setting only `layoutStyle.flow` on a plain view
keeps the style's start alignment. Set `alignSelf` to `.start` to keep
a button at its natural width in a stretching column.

| Stack distribution | Allocation along the axis |
|---|---|
| `.fill` (default) | Use unit growth and shrink factors in priority order. Equal priorities share surplus equally and compression in proportion to basis. |
| `.fillEqually` | Assign equal shares subject to size limits. |
| `.fillProportionally` | Share by preferred size subject to size limits. |
| `.equalSpacing` | Maintain at least the specified spacing. Children below default hugging grow first. Distribute remaining surplus evenly between children. |

If preferred sizes and gaps exceed the offer and compression resistance
differs, lower resistance yields first, including in equal and proportional
stacks. The rule for ties is deterministic in Bitmeadow. Use `View(flow:)`
for explicit growth and shrink weights or wrapping. The flex sizing
option `.equalSpacing` can contract gaps before compressing children.

`isHidden` collapses an arranged child,
whereas `layoutStyle.visibility = .hidden` reserves its space.
`removeArrangedSubview` currently detaches a matching
child from the hierarchy. UIKit's
[`removeArrangedSubview(_:)`](https://developer.apple.com/documentation/uikit/uistackview/removearrangedsubview%28_%3A%29)
keeps it as an ordinary subview. AppKit also has a distinct
[hidden-view detachment policy](https://developer.apple.com/documentation/appkit/nsstackview/detacheshiddenviews).
Call `removeFromSuperview()` for an intentional hierarchy removal.

Use `layoutStyle.horizontalPriorities` in rows and `verticalPriorities`
in columns. Within each flexible line the lowest hugging priority
(default 250) grows first. The lowest compression resistance (default
750) shrinks first. A tie uses the ordinary growth or basis-scaled
shrink weights. Zero weights stay fixed. Reserve the other items'
preferred sizes and pass unused space or remaining compression on to
the next priority.

For other arrangements, assign a [LayoutContainer](../../../frameworks/ui/Sources/BitmeadowUI/Layout/LayoutContainer.swift)
to `view.layoutContainer`. Setting it to `nil` restores the view's stack
or grid. Reassign the container when its configuration changes. Use
`invalidateIntrinsicContentSize()` when a child's intrinsic metrics change.

```swift
struct Overlay: LayoutContainer {
    func layout(in constraints: LayoutConstraints, children: borrowing LayoutChildren) -> Size {
        var size = Size.zero
        for i in children.indices {
            let child = children.place(i, at: .zero, in: constraints.looseningMinima)
            size.width = max(size.width, child.size.width)
            size.height = max(size.height, child.size.height)
        }
        return size
    }
}
```

The callback sees the content box inside the border and padding. Its
borrowed children follow native order, omitting collapsed and absolute
boxes. The parent chooses physical origins, spacing, margins and how
to use `children.direction`. Child sizes still honor style limits.
`measure(_:in:)` returns size and optional baselines measured from the
top. Call `place(_:at:in:)` once per child with the final offer. Its
answer can position the next child. The enclosing box takes the first
and last available baselines in native order.

Build the same arrangement during measurement and placement. The solver
may skip or repeat a callback. Keep it free of other effects. A size
query never delivers frames. Placement uses the existing ordered delivery,
including for children the callback positioned out of order. An algorithm
can visit every child when it runs. The shared cache skips measurement
and placement callbacks for unchanged subtrees with the same offer.

For an anchor relative to a parent, measure the child and use the
remaining space along each axis to choose its origin. For alignment
across independent rows, resolve a shared value at their common parent.
See the [shell trials](native-layout-qualification.md#application-layout-comparison).

## Responder, focus, pointer, and keyboard behavior

Keyboard events carry the physical key in `keyCode` and composed text in
`characters`. Unmapped platform key codes resolve to `.unknown`. Text entry
uses the composed text.

### Gestures

A `GestureRecognizer` belongs to a view and follows the input that lands on
the view or inside it, before those views do. Each `WindowScene` arbitrates:

- A recognizer goes from `possible` to `began`, `changed` and `ended`, or
  straight to `ended` when it is discrete. `cancelled` interrupts one that
  began and `failed` rejects the input. It resets once its input has ended.
- The first to recognize wins. Others following the same input fail when
  their views are one another's ancestors, unless a delegate lets both
  recognize. Fingers on two views apart make two gestures.
- One that requires another to fail waits for it, and a tap leaves a
  recognizer that needs more taps its chance.
- Winning cancels the press for the view that captured it, which hears
  nothing after. `cancelsInputInView` opts out.
- `View.gestureRecognizerShouldBegin(_:)` is asked from the view the input
  landed on outward. A control keeps single taps from the views around it.
- Focus loss, removing the view, disabling the recognizer and scene teardown
  cancel. A menu or a drag that opens takes the rest of the input.

Time that passes with no input, as in a long press, is counted in frames, so
the callback runs where every other view callback does.

A finger that stops moving content presses nothing. A finger starts a drag
after a long press, and a pointer once it moves.
A finger acts as it lifts from a tap, so dragging from there scrolls. A tap
places a caret, and selects and activates a row, or toggles it where several
can be selected. A pointer selects as it presses and activates
on a double click.

Hosts report each finger as a touch with a sequence of its own, and a mouse
or a pen as a pointer. Android's host passes on every sample the system
batched between two frames.

### Routing

Every event sequence has stable device and sequence identity. Pointer/touch
capture belongs to the routed sequence and is cancelled on focus loss, window
removal, or scene deactivation. Hit testing applies bounds origins, affine
view transforms, clips, visibility, and window ordering before responder-chain
routing.

`Responder.nextResponder` rejects cycles. Keyboard events route from the key
window's first responder; pointer events route from the hit view. Focus scopes
and roving focus preserve one focused semantic item, while disabled or hidden
controls leave traversal. Context menus and popovers use retained scene
objects and explicit dismissal policy rather than a process-global menu loop.

## Text, editing, input methods, and pasteboard

Hosts install a `TextLayoutBackend` into `TextSystem`; BitmeadowUI itself does
not import the native C++ text module. One retained shaped layout services
measurement, baselines, glyph positions, selection rectangles, and caret
geometry. Layout handles and their backend resources are released together on
the main actor.

BitmeadowUI re-exports BitmeadowTextEditing. The editor, selection, movement
and secure byte values can be used without installing a UI context.
`TextEditorModel` uses UTF-16 as its internal selection space and converts
UTF-8 byte offsets at the input-method boundary. Caret movement respects
grapheme clusters, composition replaces one provisional marked range, and
typing/deletion/commit operations maintain undo and redo state. Each hosted
window owns a `TextInputContext`; a platform adapter supplies surrounding-text
and candidate-rectangle protocol traffic. Secure entry masks by grapheme,
exports no surrounding or selected text, clears recoverable history when
security changes, and redacts accessibility.

On Wayland, the compositor mediates input-method-v2 against each seat's
text-input-v3 focus and serial. It owns popup roles, keyboard grabs, and
ordered preedit, deletion, commit, and done batches. The editor owns selection
and marked text. Focus changes and teardown invalidate stale edits.
Losing key status abandons provisional text while preserving the window's
chosen responder for a later return. Removing the responder's subtree
ends its text session even if another owner retains the view.

Every context owns its `Pasteboard`. Reads, writes, and clears are asynchronous
because native selections may transfer through another process. Replacing an
adapter first shuts down the old adapter and advances its generation; context
teardown invokes one idempotent shutdown. Editing commands capture the owning
view and generation and reject late results after detachment, replacement, or
cancellation. The in-memory adapter is an explicit host choice, not a global
fallback. Secure controls never write their contents.

The out-of-process shell projects the context pasteboard through the Wayland
data-control protocol. Offers and transfers have one owner, bounded buffers,
nonblocking file descriptors, generation checks, and idempotent cancellation.
DragSourceConfiguration.PayloadProvider returns `[UInt8]` asynchronously.
DragPayload.data preserves those bytes, including zeros and invalid UTF-8.
The compositor adapter validates Wayland serials and negotiates actions at
the wire boundary.

The [UIKit adapter](../../../platforms/ios/Sources/UIKitHost/DataTransfer.swift)
uses the system pasteboard for plain text. For a copy offer with a
recognized MIME type, UIKit owns the drag gesture and the scene owns
destination negotiation. A cancelled touch during native lift cannot
end the transfer. Start the selected item provider inside the drop
callback, then validate the retained destination after loading. Native
transfer currently accepts one item and up to 8 MiB of incoming data.

## Accessibility publication

Accessible objects have stable context-scoped identities independent of render
layer identity. `AccessibilityTree` updates affected semantic records,
publishes ordered roots and a delta, and drains explicit notifications.
An unchanged publication preserves its revision. An announcement alone
advances it once. A snapshot stays stable across subsequent publications.
Frames are exported in scene coordinates. Virtualized
collections can expose offscreen virtual elements without materializing their
views.

Published actions belong to one attachment of the owning view, including
actions on its virtual children. Removal invalidates them immediately.
Reattachment requires a fresh publication. Disconnect releases handlers,
collection routes and local membership while retaining the last snapshot
for the final removal diff.

Platform bridges translate the neutral snapshot and action vocabulary.
The Linux application host and shell each install the
[AT-SPI bridge](accessibility-architecture.md#current-linux-implementation)
at their composition root. The Mac host exposes the semantic tree to host
code and has no AppKit projection yet. BitmeadowUI has no D-Bus or toolkit dependency. Secure text is redacted from
value, description, selection, and action-related exports.

Each host's AT-SPI service owns one bus connection and fallback slot. It
validates each interface/member signature before decoding, emits typed DBus
errors once at the request boundary, bounds disconnected event backlog, and
re-registers the same export model after reconnect. Its live bus tests are the
transport contract; export-model tests alone are not.

## Images, menus, collections, and retained observation

`ImageView` retains an `ImageRequestSource`, not a filesystem-path callback.
Each context pipeline coalesces identical work, bounds positive and negative
caches, limits in-flight requests, and keys pixel resources by target size,
backing scale, and resource generation. Appearance and icon-theme generations
participate only for icon resolution. Detachment, source replacement, memory
pressure, and context shutdown cancel work; late generations cannot replace a
newer image. Decoding remains renderer-owned.

Menus use one retained `Menu` model and one presentation controller per open
menu hierarchy. Lists and grids use stable item identity, revision-based
configuration, bounded measurement caches and reuse pools, virtual
accessibility children, and generation-safe reorder payloads. Stale reorders
are rejected. Copy reorder requires a closure that creates a distinct item
identity.

Retained observation consists of one lifecycle-bound token owned by a view,
controller, or scene. Updates coalesce on the owning context and invalidate
the existing retained model. Removing a retained owner or disconnecting its
scene cancels the token and releases captured state; observation does not
introduce a second tree or publication path.

## Structural performance contract

From a view mutation to its first visible effect, work scales with the
change and its consequences. Count the paths needed to find it, geometry
that moves, pixels that change or get sampled, and outputs that depend on
them. Growing an unrelated subtree must not force a full walk, table copy
or redraw. Preserve the same rule for Swift and embedded roots.

Use production counters for [structural checks](native-layout-qualification.md#mutation-to-presentation).
They bound semantic nodes visited, snapshots authored, topology mutations,
paint registrations and bytes, materialized collection cells, paragraph
layouts, image requests, accessibility events, transition snapshots, native
transport resources, and teardown baselines. Idle retained scenes author no
transaction, and an unchanged output is not acquired or presented. Local
changes remain proportional to dirty paths, prepared content, or the
specific resource generation.

`View` remains the sole stored-state and virtual-dispatch owner; focused
extensions hold environment inheritance, layout/display traversal, and
coordinate/input mechanisms. `ViewLayerPublisher` remains the sole accepted
publication-cache authority; traversal, diffing, paint caching, root
attachment, and completion binding are focused mechanisms around that commit
boundary. Render, Wayland, and AT-SPI support files similarly separate pure
ledgers, wire contracts, resource owners, and codecs without adding another
queue, state tree, or connection owner.

## Teardown and host obligations

The platform host owns protocol surfaces, outputs, frame scheduling, and
shutdown order. It stops input and presentation, disconnects the scene,
invalidates embedded publishers, releases registered content and visual
layers, and then releases the visual context. Close, remove, and invalidate
operations are idempotent. Detach a publisher before releasing its host
surface. Propagate teardown failures or report them as programmer diagnostics.

`WindowScene.disconnect()` is idempotent and terminal. It removes the accepted
visual tree before releasing windows, popovers, hover/tracking state, captures,
focus restorations, and host callbacks. A disconnected scene rejects later
publication or visual attachment and ignores later input. Disconnect
releases the scene's frame request and discards held input. A detached
or nested frame fails before delivering callbacks. Report synchronous
mount failures to the caller and later publication failures to the
embedded root's owner. Reject callbacks from a previous
attachment after a [remount](../nitro-ui/nitro-ui-native-integration-plan.md#phase-3--mount-and-retire-native-roots).

The Linux compositor-embedded overlay and out-of-process shell each apply
portal/host environment values only to their own `UIContext`. The text-input
host owns protocol focus and candidate-geometry projection; AT-SPI owns DBus
registration; the renderer owns GPU snapshots and presentation-correlated
retirement. No one adapter extends another subsystem's native-handle lifetime.

## Deliberate omissions

Bitmeadow does not claim complete AppKit, UIKit, SwiftUI, Core Animation, Core
Graphics, ATK, or toolkit compatibility. Unsupported APIs do not receive
behaviorally misleading Apple-shaped wrappers. Hardware output hotplug,
VT/suspend-resume, mixed-refresh, direct-scanout, and external-toolkit
interoperability remain physical product-validation responsibilities after the
automated semantic, wire, pixel, resource, and optimized structural gates pass.
