package systrace

import (
	"bytes"
	"math"
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"google.golang.org/protobuf/encoding/protowire"
)

// printPacket is a trace packet holding ftrace print events with buffers.
func printPacket(buffers ...string) []byte {
	var bundle []byte
	bundle = protowire.AppendTag(bundle, 1, protowire.VarintType) // cpu
	bundle = protowire.AppendVarint(bundle, 0)
	for _, buffer := range buffers {
		var print []byte
		print = protowire.AppendTag(print, printBuffer, protowire.BytesType)
		print = protowire.AppendString(print, buffer)
		var event []byte
		event = protowire.AppendTag(event, 1, protowire.VarintType) // timestamp
		event = protowire.AppendVarint(event, 5)
		event = protowire.AppendTag(event, eventPrint, protowire.BytesType)
		event = protowire.AppendBytes(event, print)
		bundle = protowire.AppendTag(bundle, bundleEvent, protowire.BytesType)
		bundle = protowire.AppendBytes(bundle, event)
	}
	var packet []byte
	packet = protowire.AppendTag(packet, packetFtraceEvents, protowire.BytesType)
	packet = protowire.AppendBytes(packet, bundle)
	var trace []byte
	trace = protowire.AppendTag(trace, tracePacketField, protowire.BytesType)
	return protowire.AppendBytes(trace, packet)
}

// snapshotPacket is a trace packet holding a clock snapshot.
func snapshotPacket(readings map[uint64]uint64) []byte {
	var snapshot []byte
	for id, at := range readings {
		var clock []byte
		clock = protowire.AppendTag(clock, clockID, protowire.VarintType)
		clock = protowire.AppendVarint(clock, id)
		clock = protowire.AppendTag(clock, clockTimestamp, protowire.VarintType)
		clock = protowire.AppendVarint(clock, at)
		snapshot = protowire.AppendTag(snapshot, snapshotClock, protowire.BytesType)
		snapshot = protowire.AppendBytes(snapshot, clock)
	}
	var packet []byte
	packet = protowire.AppendTag(packet, packetClockSnapshot, protowire.BytesType)
	packet = protowire.AppendBytes(packet, snapshot)
	var trace []byte
	trace = protowire.AppendTag(trace, tracePacketField, protowire.BytesType)
	return protowire.AppendBytes(trace, packet)
}

// event is a decoded track event of a finished trace.
type event struct {
	at, clock, kind, track uint64
	name                   string
	value                  float64
	fields                 []annotation
	flow                   flow
}

// decode reads the track descriptors' names and the track events a
// finished trace appended.
func decode(t *testing.T, trace []byte) (names map[uint64]string, parents map[uint64]uint64, events []event) {
	t.Helper()
	names, parents = map[uint64]string{}, map[uint64]uint64{}
	scalars := func(message []byte, visit func(protowire.Number, uint64)) {
		for len(message) > 0 {
			number, kind, length := protowire.ConsumeTag(message)
			message = message[length:]
			switch kind {
			case protowire.VarintType:
				value, length := protowire.ConsumeVarint(message)
				visit(number, value)
				message = message[length:]
			case protowire.Fixed64Type:
				value, length := protowire.ConsumeFixed64(message)
				visit(number, value)
				message = message[length:]
			default:
				message = message[protowire.ConsumeFieldValue(number, kind, message):]
			}
		}
	}
	err := eachField(trace, func(_ protowire.Number, packet []byte) error {
		var current event
		scalars(packet, func(number protowire.Number, value uint64) {
			switch number {
			case packetTimestamp:
				current.at = value
			case packetTimestampClockID:
				current.clock = value
			}
		})
		return eachField(packet, func(number protowire.Number, body []byte) error {
			switch number {
			case packetTrackDescriptor:
				var uuid, parent uint64
				scalars(body, func(number protowire.Number, value uint64) {
					switch number {
					case trackUUID:
						uuid = value
					case trackParentUUID:
						parent = value
					}
				})
				parents[uuid] = parent
				if parent != 0 && (current.at == 0 || current.clock != clockBoottime) {
					t.Errorf("undated process track %d", uuid)
				}
				return eachField(body, func(number protowire.Number, value []byte) error {
					if number == trackProcess && (current.at == 0 || current.clock != clockBoottime) {
						t.Errorf("undated process %d", uuid)
					}
					if number == trackName {
						names[uuid] = string(value)
					}
					return nil
				})
			case packetTrackEvent:
				scalars(body, func(number protowire.Number, value uint64) {
					switch number {
					case eventType:
						current.kind = value
					case eventTrackUUID:
						current.track = value
					case eventDoubleCounter:
						current.value = math.Float64frombits(value)
					case eventFlow, eventEndFlow:
						current.flow = flow{id: value, end: number == eventEndFlow}
					}
				})
				err := eachField(body, func(number protowire.Number, value []byte) error {
					if number == eventName {
						current.name = string(value)
					}
					if number == eventAnnotation {
						var field annotation
						scalars(value, func(key protowire.Number, n uint64) {
							if key == annotationUint {
								field.value = n
							}
						})
						if err := eachField(value, func(key protowire.Number, b []byte) error {
							if key == annotationName {
								field.name = string(b)
							}
							return nil
						}); err != nil {
							return err
						}
						current.fields = append(current.fields, field)
					}
					return nil
				})
				events = append(events, current)
				return err
			}
			return nil
		})
	})
	if err != nil {
		t.Fatal(err)
	}
	return names, parents, events
}

func TestFlowsStayWithinAProcessAndContext(t *testing.T) {
	var markers []trackMarker
	for _, text := range []string{
		"7|100|Composition|start|+3:42|serial=42",
		"8|101|Composition|start|+3:42|serial=42",
		"7|102|Composition|start|+4:42|serial=42",
		"7|103|Completion|finish|-3:42|serial=42",
	} {
		m, ok := parseMarker(reportPrefix + text)
		if !ok {
			t.Fatal(text)
		}
		markers = append(markers, m)
	}
	var trace []byte
	for _, packet := range markerPackets(markers, func(t, _ uint64) (uint64, bool) { return t, true }) {
		trace = protowire.AppendTag(trace, tracePacketField, protowire.BytesType)
		trace = protowire.AppendBytes(trace, packet)
	}
	_, _, events := decode(t, trace)
	if len(events) != 4 {
		t.Fatal(events)
	}
	first := events[0].flow
	if first.id == 0 || first.end || !events[3].flow.end || first.id != events[3].flow.id ||
		first.id == events[1].flow.id || first.id == events[2].flow.id {
		t.Fatal(events)
	}
}

func TestReportsKeepTheirFieldsAtTheSameInstant(t *testing.T) {
	path := filepath.Join(t.TempDir(), "trace.pftrace")
	snapshot := snapshotPacket(map[uint64]uint64{clockBoottime: 1050, clockMonotonic: 50})
	original := append(slices.Clone(snapshot), printPacket(
		"bitmeadow-report|7|100|GPU|pass|serial=9007199254740993|pass=2|elapsed_ns=0\n",
		"bitmeadow-report|7|100|GPU|pass|serial=9007199254740993|pass=1|elapsed_ns=4",
	)...)
	if err := os.WriteFile(path, original, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := finish(path, nil, ""); err != nil {
		t.Fatal(err)
	}
	trace, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	names, parents, events := decode(t, trace)
	if bytes.Contains(trace, []byte(reportPrefix)) || len(events) != 2 {
		t.Fatalf("expected two consumed reports, got %v", events)
	}
	for i, e := range events {
		want := []annotation{{"serial", 9007199254740993}, {"pass", uint64(2 - i)}, {"elapsed_ns", uint64(i * 4)}}
		if names[e.track] != "GPU" || parents[e.track] == 0 || e.kind != instant || e.name != "pass" ||
			e.clock != clockBoottime || e.at != 1100 || !slices.Equal(e.fields, want) {
			t.Fatalf("unexpected report: %+v", e)
		}
	}
	for _, fields := range []string{"pass=1|pass=2", "pass=-1", "pass=1|width=", "=42"} {
		if _, ok := parseMarker(reportPrefix + "7|100|GPU|pass|" + fields); ok {
			t.Errorf("accepted invalid fields %q", fields)
		}
	}
}

// A finished trace places each interval marker as a slice at its own
// times, converted to the trace's boot clock, on a track of its process;
// an interval that overlaps another without nesting in it takes a second
// lane, since a track's slices nest. The slices lead the trace, ahead of
// everything its processor sorts them among.
func TestFinishingPlacesMarkedIntervalsAsNestedSlices(t *testing.T) {
	path := filepath.Join(t.TempDir(), "trace.pftrace")
	// The boot clock runs 1000 ns ahead of the monotonic clock.
	snapshot := snapshotPacket(map[uint64]uint64{clockBoottime: 1050, clockMonotonic: 50})
	original := append(slices.Clone(snapshot), printPacket(
		"B|7|frame",
		"bitmeadow-interval|7|GPU|100|200|composite output 1\n",
		"bitmeadow-interval|7|GPU|120|150|nested",
		"bitmeadow-interval|7|GPU|180|260|overlapping",
		"bitmeadow-interval|7|GPU|300|400|later",
		"bitmeadow-interval|9|GPU|100|200|another process",
	)...)
	if err := os.WriteFile(path, original, 0o644); err != nil {
		t.Fatal(err)
	}
	if err := finish(path, nil, ""); err != nil {
		t.Fatal(err)
	}
	trace, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	// The recorded packets follow the slices, without the markers they
	// replace.
	kept := append(snapshot, printPacket("B|7|frame")...)
	if !bytes.HasSuffix(trace, kept) {
		t.Fatal("finishing left the markers in the trace, or changed its other packets")
	}
	names, parents, events := decode(t, trace[:len(trace)-len(kept)])
	open := map[uint64][]string{}
	placed := map[string]string{}
	var last uint64
	for index, each := range events {
		if each.clock != clockBoottime {
			t.Fatalf("an interval's event is on clock %d, not the boot clock", each.clock)
		}
		if index == 0 && each.at != 1100 {
			t.Errorf("the first slice begins at %d on the boot clock, want 1100", each.at)
		}
		if each.at < last {
			t.Fatalf("events go back in time, to %d after %d", each.at, last)
		}
		last = each.at
		switch each.kind {
		case sliceBegin:
			open[each.track] = append(open[each.track], each.name)
			placed[each.name] = names[each.track]
		case sliceEnd:
			if len(open[each.track]) == 0 {
				t.Fatalf("a slice ends at %d on %q with none open", each.at, names[each.track])
			}
			open[each.track] = open[each.track][:len(open[each.track])-1]
		}
	}
	want := map[string]string{
		"composite output 1": "GPU", "nested": "GPU", "overlapping": "GPU 2",
		"later": "GPU", "another process": "GPU",
	}
	for name, track := range want {
		if placed[name] != track {
			t.Errorf("%q is on track %q, want %q", name, placed[name], track)
		}
	}
	for track, still := range open {
		if len(still) > 0 {
			t.Errorf("track %q leaves %v open", names[track], still)
		}
	}
	var processTracks int
	for uuid := range names {
		if parents[uuid] == 0 {
			t.Errorf("track %q has no process", names[uuid])
		}
	}
	for uuid, parent := range parents {
		if parent == 0 && names[uuid] == "" {
			processTracks++
		}
	}
	if processTracks != 2 {
		t.Errorf("the intervals describe %d process tracks, want 2", processTracks)
	}
}

// A GPU's samples become one counter track per quantity, at their
// wall-clock times, leaving out a quantity the GPU did not report.
func TestFinishingWritesTheGPUsSamplesAsCounters(t *testing.T) {
	sample, err := parseGPUSample("2026/12/11 11:38:12.636, 210, 405, P8, 8, 18, 13.01, 48.18, 0x0000000000000001, 1")
	if err != nil {
		t.Fatal(err)
	}
	unreported, err := parseGPUSample("2026/12/11 11:38:12.656, 2730, 10501, P2, 97, 40, [N/A], 51, 0x0000000000000000, 4")
	if err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(t.TempDir(), "trace.pftrace")
	// The boot clock reads 5 s when the wall clock reads the first sample's
	// time less 1 ms.
	first := time.Date(2026, 12, 11, 11, 38, 12, 636e6, time.Local).UnixNano()
	if err := os.WriteFile(path, snapshotPacket(map[uint64]uint64{clockBoottime: 5e9, clockRealtime: uint64(first) - 1e6}), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := finish(path, []gpuSample{sample, unreported}, "GPU 03:00.0"); err != nil {
		t.Fatal(err)
	}
	trace, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	names, _, events := decode(t, trace)
	values := map[string][]float64{}
	for _, each := range events {
		if each.kind != counter || each.clock != clockBoottime {
			t.Fatalf("a sample is event type %d on clock %d", each.kind, each.clock)
		}
		if len(values[names[each.track]]) == 0 && each.at != 5e9+1e6 {
			t.Errorf("the first sample is at %d on the boot clock, want %d", each.at, uint64(5e9+1e6))
		}
		values[names[each.track]] = append(values[names[each.track]], each.value)
	}
	checks := map[string][]float64{
		"GPU 03:00.0 graphics clock (MHz)":       {210, 2730},
		"GPU 03:00.0 performance state (P)":      {8, 2},
		"GPU 03:00.0 power (W)":                  {13.01},
		"GPU 03:00.0 clock event reasons (mask)": {1, 0},
		"GPU 03:00.0 PCIe link generation (gen)": {1, 4},
	}
	for track, want := range checks {
		got := values[track]
		if len(got) != len(want) {
			t.Errorf("%s has samples %v, want %v", track, got, want)
			continue
		}
		for index := range want {
			if got[index] != want[index] {
				t.Errorf("%s has samples %v, want %v", track, got, want)
			}
		}
	}
}
