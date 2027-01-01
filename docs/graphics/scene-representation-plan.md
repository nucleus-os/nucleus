# Scene representation during resize

Status: active. Steps 1–5 landed. See [placement and Metal residency](../frameworks/ui/native-layout-qualification.md#placement-and-metal-residency),
[ordered commands](../frameworks/ui/native-layout-qualification.md#ordered-commands-during-resize)
and [Metal memory reuse](../frameworks/ui/native-layout-qualification.md#reusing-metal-memory-during-resize).
Step 6 met both [render targets](../frameworks/ui/native-layout-qualification.md#paint-indices-and-direct-glyph-batches).
The [display checks](../frameworks/ui/native-layout-qualification.md#display-checks-after-text-reflow)
cover both Macs, Linux and an attended Air drag. The Studio drag,
matched repeats on the Air and sustained memory and energy measurements remain open.

The [resize plan](native-resize-plan.md) owns the motion and delivery
decision. This work reduces CPU work per delivered size. Linux scheduling
has a separate investigation. Keep its changes fixed in comparisons.

## Controls

Use the [resize profile](../frameworks/ui/native-layout-qualification.md#resize-render-cost-profile)
and its warmed 1,920-label replay. Compare following and fixed targets
separately. Count CPU instructions in the same deployed build, excluding
driver polling. Keep zero new paragraphs, glyph misses and repaints.
Compare pixels with fresh rendering across clipping and fit boundaries.
An unchanged target with all layers moving also changes the plan and
damage paths. It cannot isolate the cost of attachment.

Aim for 35–40 million Linux render instructions per following step and
under 4 ms through submission on the Studio during physical transitions.
These are investigation targets. Instruction share alone predicts neither
elapsed time nor visible delivery.

## Sequence

1. Remove backend image metadata from warmed glyph lookup and draw
   construction. Check ordinary images, tiles, duplicate uses, eviction
   and failed admissions. Compare the deployed Linux replay and Studio
   display build. Keep ordinary Metal test builds separate.
2. Separate placement writes from stable layer state in published
   snapshots. Count copied leaf bytes. Preserve old snapshots, animated
   presentation, detach, reparent and ID reuse. Exercise mixed transactions.
3. Read placement and stable fields directly during compilation and the
   presentation walk. Reconstruct a full layer only for consumers that
   require one. Count copies and compare transformed and clipped scenes.
4. Share ordered primitive storage across planning, repair, composition
   and encoding where lifetimes agree. Keep output-local damage, stable
   ordering and submission ownership. Check sparse changes and repair
   against fresh frames before removing any derived index.
5. Attribute Metal submission on changing targets in the deployed build.
   Separate acquisition, allocation, encoding, submission and retirement.
   Hold the scene work fixed. Require evidence before changing resource
   lifetimes or pacing.
6. Repeat physical resize, small edits, scrolling, mixed images and dense
   updates on both Macs and Linux. Record latency distributions, delivered
   sizes, memory and energy alongside pixel and lifecycle checks. Return
   the results to the resize review, identifying unmeasured cases.

Reprofile after each change. Stop or revise a proposed optimization when
the measured cost disappears or the controls regress.

## Render decision

Keep the command pages shared by repair and encoding. Paint history
now follows each output's damage. The walk's unique layer positions
index the retained drawings directly. The deployed Linux replay fell
from 65.14 to 55.15 million render instructions per changing size.
Building the repair index accounts for 2.66 million. Replacing the pages
alone could not close the gap to 35–40 million.
[Reading published geometry](../frameworks/ui/native-layout-qualification.md#reading-the-published-geometry)
directly and dropping the duplicate geometry and clip tables reduced
median rendering through submission during Studio fullscreen entry
from 5.03 to 4.07 ms. Indexing only reached paintings, emitting glyphs
directly and reading registrations in place brought the Linux following
replay from 44.50 to 38.44 million instructions. The fixed control took
62.54 million. Studio entry and exit reached 3.43 and 3.46 ms at median,
then 3.48 and 3.42 ms on repeat.
Keep the shared command pages. There is no measured case here for
replacing them or changing the presentation clock.

On Metal, committing a fresh allocation dominated submission during
resize. Reusing a retired heap with an exact-size texture removed most
of the median cost without changing slot residency or pacing. Growth
still needs new allocations. Keep the large-window and fullscreen tails
in the comparison. Compare planning, damage and composition at matched
cadences after the [single-line change](../frameworks/ui/native-layout-qualification.md#a-single-line-at-every-width).
Report CPU instructions alongside time and count the actual sizes
submitted. A coalesced trace can cost less by skipping steps.
