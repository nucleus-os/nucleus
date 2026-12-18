package layoutbench

import "fmt"

// These use the live View constructors, including their default flex factors.
// Keep the cross-engine controls and their denominators fixed.
func viewWorkloads() []fixture {
	var fixtures []fixture
	for _, depth := range []int{4, 16, 64} {
		fixtures = append(fixtures, nested("stretch", column, depth))
		if depth <= 16 {
			fixtures = append(fixtures, nested("wrap", wrapped, depth), nested("grid", resolvedGrid, depth))
		}
	}
	shrink := fixture{name: "deferred-shrink", nodes: []box{{0, 768, 24, row}},
		initial: []edit{{label: "mount", viewport: 768}}}
	for range 64 {
		shrink.nodes = append(shrink.nodes, box{0, 16, 24, basis})
	}
	shrink.cycle = []edit{
		{label: "basis", viewport: 768, changes: []change{{1, 32, 24}}},
		{label: "basis", viewport: 768, changes: []change{{1, 16, 24}}},
		{label: "expand", viewport: 1088}, {label: "shrink", viewport: 768},
	}
	fixtures = append(fixtures, shrink)

	// Geometric weights and caps expose successive freeze rounds.
	for _, count := range []int{16, 64, 256} {
		f := fixture{name: fmt.Sprintf("freeze-%d", count), nodes: []box{{0, 1024, 24, row}},
			initial: []edit{{label: "mount", viewport: 1024}}}
		for range count {
			f.nodes = append(f.nodes, box{0, 1024, 24, limited})
		}
		f.cycle = []edit{
			{label: "relax", viewport: 1024, changes: []change{{1, 2048, 24}}},
			{label: "cascade", viewport: 1024, changes: []change{{1, 1024, 24}}},
		}
		fixtures = append(fixtures, f)
	}
	for _, span := range []int{32, 128, 1024} {
		f := fixture{name: fmt.Sprintf("occupancy-%d", span), nodes: []box{{0, 1024, 1024, spanGrid}, {0, span, span, area}},
			initial: []edit{{label: "mount", viewport: 1024}},
			cycle:   []edit{{label: "resize", viewport: 1025}, {label: "resize", viewport: 1024}}}
		// A fully explicit maximum-size span should never build an occupancy set.
		if span < 1024 {
			f.nodes = append(f.nodes, box{0, 1, 1, measured})
		}
		fixtures = append(fixtures, f)
	}

	grid := fixture{name: "content-rows", nodes: []box{{0, 640, 640, contentGrid}},
		initial: []edit{{label: "mount", viewport: 640}}}
	for range 32 {
		grid.nodes = append(grid.nodes, box{0, 80, 16, measured}, box{0, 480, 16, paragraph})
	}
	grid.cycle = []edit{
		{label: "text", viewport: 640, changes: []change{{2, 800, 16}}},
		{label: "text", viewport: 640, changes: []change{{2, 480, 16}}},
		{label: "resize", viewport: 480}, {label: "resize", viewport: 640},
	}
	wrap := fixture{name: "wrap", nodes: []box{{0, 960, 480, wrapped}}}
	for i := range 128 {
		wrap.nodes = append(wrap.nodes, box{0, 48 + i%7*8, 20, measured})
	}
	// The ninth line changes width without changing its break, then
	// changes height, then spills into every following line.
	local := fixture{name: "local-wrap", wrap: true, nodes: []box{{0, 256, 320, row}},
		initial: []edit{{label: "mount", viewport: 256}}}
	for range 256 {
		local.nodes = append(local.nodes, box{0, 16, 16, measured})
	}
	local.cycle = []edit{
		{label: "local", viewport: 256, changes: []change{{129, 12, 16}}},
		{label: "translate", viewport: 256, changes: []change{{129, 16, 20}}},
		{label: "spill", viewport: 256, changes: []change{{129, 32, 16}}},
		{label: "restore", viewport: 256, changes: []change{{129, 16, 16}}},
	}
	return append(fixtures, grid, inbox(), drag(wrap, 960), drag(bounded(), 416), drag(percentages(), 448), local)
}

// Replay only. Width edits are absorbed by stretch. A height edit after
// a query changes the contribution of a different branch before delivery.
func editBatch() fixture {
	f := fixture{name: "edit-batch", nodes: []box{{0, 320, 4096, column}}}
	for range 32 {
		branch := len(f.nodes)
		f.nodes = append(f.nodes, box{0, 0, 0, column})
		for range 8 {
			f.nodes = append(f.nodes, box{branch, 20, 12, measured})
		}
	}
	last := len(f.nodes) - 1
	f.initial = []edit{
		{label: "mount", viewport: 320},
		{label: "one", viewport: 320, changes: []change{{2, 24, 12}}},
		{label: "repeat", viewport: 320, changes: []change{{2, 25, 12}, {2, 26, 12}, {2, 27, 12}}},
		{label: "siblings", viewport: 320, changes: []change{{2, 30, 12}, {3, 30, 12}}},
		{label: "branches", viewport: 320, changes: []change{{2, 31, 12}, {last, 31, 12}}},
		{label: "size-only", viewport: 320, changes: []change{{2, 32, 14}}},
		{label: "after-query", viewport: 320, changes: []change{{last, 32, 15}}},
		{label: "clean", viewport: 320},
	}
	return f
}

// Replay only. Each label moves its trailing sibling inside a fixed row.
// The middle row grows in a batch that also edits the two outer rows.
func rowBatch() fixture {
	f := fixture{name: "row-batch", nodes: []box{{0, 320, 1200, column}}}
	for range 32 {
		line := len(f.nodes)
		f.nodes = append(f.nodes, box{0, 320, 28, fixedRow}, box{line, 60, 12, measured}, box{line, 40, 12, measured})
	}
	first, middle, last := 2, 2+16*3, 2+31*3
	f.initial = []edit{
		{label: "mount", viewport: 320},
		{label: "independent", viewport: 320, changes: []change{{last, 64, 12}, {first, 66, 12}, {middle, 68, 12}}},
		{label: "grow", viewport: 320, changes: []change{{first, 72, 12}, {middle - 1, 320, 40}, {middle, 74, 24}, {last, 76, 12}}},
		{label: "size-only", viewport: 320, changes: []change{{first, 80, 12}, {last, 82, 12}}},
		{label: "after-query", viewport: 320, changes: []change{{middle, 84, 12}}},
		{label: "resize", viewport: 96, changes: []change{{first, 90, 12}, {middle, 86, 12}, {last, 88, 12}}},
		{label: "clean", viewport: 96},
	}
	return f
}

func nested(name string, kind, depth int) fixture {
	f := fixture{name: fmt.Sprintf("nested-%s-%d", name, depth),
		initial: []edit{{label: "mount", viewport: 120}}}
	for i := range depth {
		f.nodes = append(f.nodes, box{max(0, i-1), 120, 20, kind})
	}
	f.nodes = append(f.nodes, box{depth - 1, 10, 20, measured})
	if kind == column {
		f.nodes[0].height = 48
		f.nodes = append(f.nodes, box{0, 10, 20, measured})
		f.cycle = []edit{
			{label: "sibling", viewport: 120, changes: []change{{depth + 1, 10, 21}}},
			{label: "sibling", viewport: 120, changes: []change{{depth + 1, 10, 20}}},
		}
	}
	f.cycle = append(f.cycle,
		edit{label: "clean", viewport: 120}, edit{label: "root-check", viewport: 120},
		edit{label: "intrinsic", viewport: 120, changes: []change{{depth, 14, 20}}},
		edit{label: "intrinsic", viewport: 120, changes: []change{{depth, 10, 20}}},
		edit{label: "resize", viewport: 90}, edit{label: "resize", viewport: 120})
	return f
}

// A toolbar, a two-column list of senders and excerpts, and a bottom bar.
// Batch an intrinsic edit with a style change and move a live bar twice.
func inbox() fixture {
	f := fixture{name: "inbox", nodes: []box{{0, 840, 912, column}, {0, 0, 0, row}, {1, 112, 32, basis}, {1, 96, 32, measured}},
		initial: []edit{{label: "mount", viewport: 840}}}
	for i := range 32 {
		line := len(f.nodes)
		f.nodes = append(f.nodes, box{0, 0, 0, row}, box{line, 140, 20, basis}, box{line, 480 + i%5*64, 20, paragraph})
	}
	f.nodes = append(f.nodes, box{0, 120, 32, measured})
	f.cycle = []edit{
		{label: "clean", viewport: 840}, {label: "root-check", viewport: 840},
		{label: "size-only", viewport: 728}, {label: "size-repeat", viewport: 728},
		{label: "mixed", viewport: 728, changes: []change{{2, 152, 32}, {6, 1024, 20}, {51, 720, 20}}},
		{label: "reorder", viewport: 728}, {label: "recycle-back", viewport: 728},
		{label: "restore", viewport: 840, changes: []change{{2, 112, 32}, {6, 480, 20}, {51, 480, 20}}},
	}
	return f
}

func drag(source fixture, width int) fixture {
	f := fixture{name: "drag-" + source.name, nodes: source.nodes,
		initial: []edit{{label: "mount", viewport: width}}}
	// Every proposal is new to the retained tree, even after the reversal.
	for i := range 96 {
		f.initial = append(f.initial, edit{label: "narrow", viewport: width - 2 - 2*i})
	}
	for i := range 96 {
		f.initial = append(f.initial, edit{label: "widen", viewport: width - 191 + 2*i})
	}
	return f
}
