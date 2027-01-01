package systrace

import (
	"bytes"
	"fmt"
	"hash/fnv"
	"math"
	"os"
	"slices"
	"strconv"
	"strings"

	"google.golang.org/protobuf/encoding/protowire"
)

var nan = math.NaN()

// intervalPrefix starts the marker swift-tracy writes for a finished
// interval: bitmeadow-interval|PID|TRACK|START|END|NAME, its times in
// CLOCK_MONOTONIC nanoseconds. Atrace has no timestamped event, so the
// trace processor ignores the marker, and finishing the trace turns it into
// a slice on the process's track.
const intervalPrefix = "bitmeadow-interval|"

// One atomic observation: bitmeadow-report|PID|TIME|TRACK|NAME|[+OWNER:ID|]KEY=VALUE|...
// A plus starts a flow, a minus terminates it.
// TIME uses CLOCK_MONOTONIC. Each field survives as a typed annotation.
const reportPrefix = "bitmeadow-report|"

type annotation struct {
	name  string
	value uint64
}

type flow struct {
	id  uint64
	end bool
}

type trackMarker struct {
	pid        uint64
	track      string
	name       string
	start, end uint64
	fields     []annotation // populated for instant reports only
	flow       flow
}

// Field numbers of the Perfetto trace protos finishing reads and writes,
// from perfetto/protos/perfetto/trace.
const (
	tracePacketField = 1 // Trace.packet

	packetTimestamp        = 8  // TracePacket.timestamp
	packetSequenceID       = 10 // TracePacket.trusted_packet_sequence_id
	packetTrackEvent       = 11 // TracePacket.track_event
	packetSequenceFlags    = 13 // TracePacket.sequence_flags
	packetTimestampClockID = 58 // TracePacket.timestamp_clock_id
	packetTrackDescriptor  = 60 // TracePacket.track_descriptor
	packetFtraceEvents     = 1  // TracePacket.ftrace_events
	packetClockSnapshot    = 6  // TracePacket.clock_snapshot

	snapshotClock  = 1 // ClockSnapshot.clocks
	clockID        = 1 // ClockSnapshot.Clock.clock_id
	clockTimestamp = 2 // ClockSnapshot.Clock.timestamp

	bundleEvent = 2 // FtraceEventBundle.event
	eventPrint  = 3 // FtraceEvent.print
	printBuffer = 2 // PrintFtraceEvent.buf

	trackUUID       = 1 // TrackDescriptor.uuid
	trackName       = 2 // TrackDescriptor.name
	trackProcess    = 3 // TrackDescriptor.process
	trackParentUUID = 5 // TrackDescriptor.parent_uuid
	trackCounter    = 8 // TrackDescriptor.counter
	processPID      = 1 // ProcessDescriptor.pid
	counterUnitName = 6 // CounterDescriptor.unit_name

	eventAnnotation    = 4  // TrackEvent.debug_annotations
	annotationName     = 10 // DebugAnnotation.name
	annotationUint     = 3  // DebugAnnotation.uint_value
	eventType          = 9  // TrackEvent.type
	eventTrackUUID     = 11 // TrackEvent.track_uuid
	eventName          = 23 // TrackEvent.name
	eventDoubleCounter = 44 // TrackEvent.double_counter_value
	eventFlow          = 47 // TrackEvent.flow_ids
	eventEndFlow       = 48 // TrackEvent.terminating_flow_ids

	sliceBegin = 1 // TrackEvent.TYPE_SLICE_BEGIN
	sliceEnd   = 2 // TrackEvent.TYPE_SLICE_END
	instant    = 3 // TrackEvent.TYPE_INSTANT
	counter    = 4 // TrackEvent.TYPE_COUNTER

	clockRealtime  = 1 // BuiltinClock.BUILTIN_CLOCK_REALTIME
	clockMonotonic = 3 // BuiltinClock.BUILTIN_CLOCK_MONOTONIC
	clockBoottime  = 6 // BuiltinClock.BUILTIN_CLOCK_BOOTTIME, the trace's own

	incrementalStateCleared = 1 // TracePacket.SEQ_INCREMENTAL_STATE_CLEARED
)

// finishSequence is the packet sequence finishing writes on, one no
// Perfetto producer uses.
const finishSequence = 0x4e55434c

// finish adds to the trace at path what the recording itself could not
// place: intervals at their own times, reports with typed annotations and
// GPU samples as counter tracks. A Perfetto trace is a sequence of packets, so
// added packets are part of it. They go first, on the trace's own boot
// clock: the trace processor sorts packets within a sliding window, so a
// packet that arrives after later ones have left the window is dropped,
// and one whose clock needs converting must follow a clock snapshot.
func finish(path string, samples []gpuSample, gpuLabel string) error {
	data, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	markers, snapshots, err := readTrace(data)
	if err != nil {
		return fmt.Errorf("read %s: %w", path, err)
	}
	// The markers are consumed: the trace processor would count each as a
	// line it failed to parse.
	if len(markers) > 0 {
		if data, err = withoutTrackMarkers(data); err != nil {
			return fmt.Errorf("read %s: %w", path, err)
		}
	}
	boot := func(at uint64, clock uint64) (uint64, bool) {
		return toBoottime(snapshots, at, clock)
	}
	packets := markerPackets(markers, boot)
	packets = append(packets, counterPackets(samples, gpuLabel, boot)...)
	if len(packets) == 0 {
		return nil
	}
	finished := path + ".finishing"
	file, err := os.OpenFile(finished, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, 0o600)
	if err != nil {
		return err
	}
	var trace []byte
	for index, packet := range packets {
		if index == 0 {
			packet = protowire.AppendTag(packet, packetSequenceFlags, protowire.VarintType)
			packet = protowire.AppendVarint(packet, incrementalStateCleared)
		}
		packet = protowire.AppendTag(packet, packetSequenceID, protowire.VarintType)
		packet = protowire.AppendVarint(packet, finishSequence)
		trace = protowire.AppendTag(trace, tracePacketField, protowire.BytesType)
		trace = protowire.AppendBytes(trace, packet)
	}
	if _, err := file.Write(append(trace, data...)); err != nil {
		file.Close()
		os.Remove(finished)
		return err
	}
	if err := file.Close(); err != nil {
		os.Remove(finished)
		return err
	}
	return os.Rename(finished, path)
}

// snapshot is one of the trace's clock snapshots: each clock's reading at
// one instant.
type snapshot map[uint64]uint64

// toBoottime converts a time on clock to the trace's boot clock, through
// the last snapshot taken at or before it, or the first.
func toBoottime(snapshots []snapshot, at, clock uint64) (uint64, bool) {
	var chosen snapshot
	for _, each := range snapshots {
		reading, ok := each[clock]
		if _, boot := each[clockBoottime]; !ok || !boot {
			continue
		}
		if chosen == nil || reading <= at {
			chosen = each
		}
	}
	if chosen == nil {
		return 0, false
	}
	converted := int64(chosen[clockBoottime]) + (int64(at) - int64(chosen[clock]))
	if converted < 0 {
		return 0, false
	}
	return uint64(converted), true
}

// readTrace finds every track marker among the trace's ftrace print
// events, and its clock snapshots.
func readTrace(trace []byte) ([]trackMarker, []snapshot, error) {
	var markers []trackMarker
	var snapshots []snapshot
	err := eachField(trace, func(number protowire.Number, packet []byte) error {
		if number != tracePacketField {
			return nil
		}
		return eachField(packet, func(number protowire.Number, bundle []byte) error {
			if number == packetClockSnapshot {
				taken := snapshot{}
				err := eachField(bundle, func(number protowire.Number, clock []byte) error {
					if number != snapshotClock {
						return nil
					}
					var id, timestamp uint64
					for len(clock) > 0 {
						field, kind, length := protowire.ConsumeTag(clock)
						if length < 0 {
							return protowire.ParseError(length)
						}
						clock = clock[length:]
						if kind == protowire.VarintType {
							value, length := protowire.ConsumeVarint(clock)
							if length < 0 {
								return protowire.ParseError(length)
							}
							switch field {
							case clockID:
								id = value
							case clockTimestamp:
								timestamp = value
							}
							clock = clock[length:]
							continue
						}
						length = protowire.ConsumeFieldValue(field, kind, clock)
						if length < 0 {
							return protowire.ParseError(length)
						}
						clock = clock[length:]
					}
					taken[id] = timestamp
					return nil
				})
				snapshots = append(snapshots, taken)
				return err
			}
			if number != packetFtraceEvents {
				return nil
			}
			return eachField(bundle, func(number protowire.Number, event []byte) error {
				if number != bundleEvent {
					return nil
				}
				return eachField(event, func(number protowire.Number, print []byte) error {
					if number != eventPrint {
						return nil
					}
					return eachField(print, func(number protowire.Number, buffer []byte) error {
						if number == printBuffer {
							if parsed, ok := parseMarker(string(buffer)); ok {
								markers = append(markers, parsed)
							}
						}
						return nil
					})
				})
			})
		})
	})
	return markers, snapshots, err
}

// withoutTrackMarkers is the trace with every track marker's ftrace
// event removed and every other byte as it was.
func withoutTrackMarkers(trace []byte) ([]byte, error) {
	containsMarker := func(data []byte) bool {
		return bytes.Contains(data, []byte(intervalPrefix)) || bytes.Contains(data, []byte(reportPrefix))
	}
	isMarker := func(event []byte) bool {
		found := false
		_ = eachField(event, func(number protowire.Number, print []byte) error {
			if number == eventPrint {
				_ = eachField(print, func(number protowire.Number, buffer []byte) error {
					if number == printBuffer {
						_, found = parseMarker(string(buffer))
					}
					return nil
				})
			}
			return nil
		})
		return found
	}
	return rewrite(trace, func(number protowire.Number, packet []byte) ([]byte, bool, error) {
		if number != tracePacketField || !containsMarker(packet) {
			return packet, true, nil
		}
		packet, err := rewrite(packet, func(number protowire.Number, bundle []byte) ([]byte, bool, error) {
			if number != packetFtraceEvents || !containsMarker(bundle) {
				return bundle, true, nil
			}
			bundle, err := rewrite(bundle, func(number protowire.Number, event []byte) ([]byte, bool, error) {
				return event, number != bundleEvent || !isMarker(event), nil
			})
			return bundle, true, err
		})
		return packet, true, err
	})
}

// rewrite copies message, passing each length-delimited field through
// change, which returns the field's new value and whether to keep it;
// every other field is copied as it was.
func rewrite(message []byte, change func(protowire.Number, []byte) ([]byte, bool, error)) ([]byte, error) {
	out := make([]byte, 0, len(message))
	for len(message) > 0 {
		number, kind, tagLength := protowire.ConsumeTag(message)
		if tagLength < 0 {
			return nil, protowire.ParseError(tagLength)
		}
		if kind != protowire.BytesType {
			length := protowire.ConsumeFieldValue(number, kind, message[tagLength:])
			if length < 0 {
				return nil, protowire.ParseError(length)
			}
			out = append(out, message[:tagLength+length]...)
			message = message[tagLength+length:]
			continue
		}
		value, length := protowire.ConsumeBytes(message[tagLength:])
		if length < 0 {
			return nil, protowire.ParseError(length)
		}
		message = message[tagLength+length:]
		value, keep, err := change(number, value)
		if err != nil {
			return nil, err
		}
		if keep {
			out = protowire.AppendTag(out, number, protowire.BytesType)
			out = protowire.AppendBytes(out, value)
		}
	}
	return out, nil
}

// eachField calls visit with each length-delimited field of message,
// skipping the rest.
func eachField(message []byte, visit func(protowire.Number, []byte) error) error {
	for len(message) > 0 {
		number, kind, length := protowire.ConsumeTag(message)
		if length < 0 {
			return protowire.ParseError(length)
		}
		message = message[length:]
		if kind == protowire.BytesType {
			value, length := protowire.ConsumeBytes(message)
			if length < 0 {
				return protowire.ParseError(length)
			}
			if err := visit(number, value); err != nil {
				return err
			}
			message = message[length:]
			continue
		}
		length = protowire.ConsumeFieldValue(number, kind, message)
		if length < 0 {
			return protowire.ParseError(length)
		}
		message = message[length:]
	}
	return nil
}

func parseMarker(buffer string) (trackMarker, bool) {
	buffer = strings.TrimRight(buffer, "\n")
	if text, found := strings.CutPrefix(buffer, reportPrefix); found {
		parts := strings.Split(text, "|")
		if len(parts) < 5 || parts[2] == "" || parts[3] == "" {
			return trackMarker{}, false
		}
		pid, pidErr := strconv.ParseUint(parts[0], 10, 32)
		at, timeErr := strconv.ParseUint(parts[1], 10, 64)
		if pidErr != nil || timeErr != nil || pid == 0 {
			return trackMarker{}, false
		}
		report := trackMarker{pid: pid, track: parts[2], name: parts[3], start: at, end: at}
		fields := parts[4:]
		if first := fields[0]; strings.HasPrefix(first, "+") || strings.HasPrefix(first, "-") {
			owner, id, ok := strings.Cut(first[1:], ":")
			o, a := strconv.ParseUint(owner, 10, 64)
			n, b := strconv.ParseUint(id, 10, 64)
			if !ok || a != nil || b != nil || o == 0 || n == 0 || len(fields) == 1 {
				return trackMarker{}, false
			}
			report.flow = flow{id: identity("flow", parts[0], owner, id), end: first[0] == '-'}
			fields = fields[1:]
		}
		seen := map[string]bool{}
		for _, part := range fields {
			key, raw, ok := strings.Cut(part, "=")
			value, err := strconv.ParseUint(raw, 10, 64)
			if !ok || key == "" || seen[key] || err != nil {
				return trackMarker{}, false
			}
			seen[key] = true
			report.fields = append(report.fields, annotation{key, value})
		}
		return report, true
	}
	text, found := strings.CutPrefix(buffer, intervalPrefix)
	if !found {
		return trackMarker{}, false
	}
	parts := strings.SplitN(text, "|", 5)
	if len(parts) != 5 {
		return trackMarker{}, false
	}
	pid, err1 := strconv.ParseUint(parts[0], 10, 32)
	start, err2 := strconv.ParseUint(parts[2], 10, 64)
	end, err3 := strconv.ParseUint(parts[3], 10, 64)
	if err1 != nil || err2 != nil || err3 != nil || end < start {
		return trackMarker{}, false
	}
	return trackMarker{pid: pid, track: parts[1], start: start, end: end, name: parts[4]}, true
}

// markerPackets describes each process's tracks and emits slices and
// instants. A track's slices must nest, so an interval that overlaps an
// earlier one without nesting in it moves to the track's next lane.
func markerPackets(markers []trackMarker, boot func(at, clock uint64) (uint64, bool)) [][]byte {
	// By start, the longer of two that start together first, so it holds
	// the other.
	slices.SortStableFunc(markers, func(a, b trackMarker) int {
		switch {
		case a.start != b.start:
			return cmpUint(a.start, b.start)
		default:
			return cmpUint(b.end, a.end)
		}
	})
	type lane struct {
		uuid uint64
		open []uint64 // the ends of the slices still open, innermost last
	}
	described := map[uint64]bool{}
	lanes := map[string][]*lane{}
	var packets [][]byte
	type edge struct {
		at     uint64
		end    bool
		order  int // the interval's place by start
		uuid   uint64
		name   string
		report *trackMarker
	}
	var edges []edge
	describe := func(uuid, first uint64, fields []byte) {
		if described[uuid] {
			return
		}
		// An undated process descriptor can create a process before
		// ftrace records its fork. Perfetto then puts the kernel events
		// on a second process with the same PID.
		at, ok := boot(first, clockMonotonic)
		if !ok {
			return
		}
		described[uuid] = true
		var descriptor []byte
		descriptor = protowire.AppendTag(descriptor, trackUUID, protowire.VarintType)
		descriptor = protowire.AppendVarint(descriptor, uuid)
		descriptor = append(descriptor, fields...)
		var packet []byte
		packet = protowire.AppendTag(packet, packetTimestamp, protowire.VarintType)
		packet = protowire.AppendVarint(packet, at)
		packet = protowire.AppendTag(packet, packetTimestampClockID, protowire.VarintType)
		packet = protowire.AppendVarint(packet, clockBoottime)
		packet = protowire.AppendTag(packet, packetTrackDescriptor, protowire.BytesType)
		packet = protowire.AppendBytes(packet, descriptor)
		packets = append(packets, packet)
	}
	for order, each := range markers {
		processUUID := identity("process", strconv.FormatUint(each.pid, 10))
		var process []byte
		process = protowire.AppendTag(process, processPID, protowire.VarintType)
		process = protowire.AppendVarint(process, each.pid)
		var fields []byte
		fields = protowire.AppendTag(fields, trackProcess, protowire.BytesType)
		fields = protowire.AppendBytes(fields, process)
		describe(processUUID, each.start, fields)

		key := strconv.FormatUint(each.pid, 10) + "|" + each.track
		var chosen *lane
		for _, candidate := range lanes[key] {
			for len(candidate.open) > 0 && candidate.open[len(candidate.open)-1] <= each.start {
				candidate.open = candidate.open[:len(candidate.open)-1]
			}
			if len(candidate.open) == 0 || candidate.open[len(candidate.open)-1] >= each.end {
				chosen = candidate
				break
			}
		}
		if chosen == nil {
			name := each.track
			if count := len(lanes[key]); count > 0 {
				name += " " + strconv.Itoa(count+1)
			}
			chosen = &lane{uuid: identity("track", key, name)}
			lanes[key] = append(lanes[key], chosen)
			var fields []byte
			fields = protowire.AppendTag(fields, trackParentUUID, protowire.VarintType)
			fields = protowire.AppendVarint(fields, processUUID)
			fields = protowire.AppendTag(fields, trackName, protowire.BytesType)
			fields = protowire.AppendString(fields, name)
			describe(chosen.uuid, each.start, fields)
		}
		if len(each.fields) > 0 {
			edges = append(edges, edge{at: each.start, order: order, uuid: chosen.uuid, name: each.name, report: &markers[order]})
			continue
		}
		chosen.open = append(chosen.open, each.end)
		edges = append(edges,
			edge{at: each.start, order: order, uuid: chosen.uuid, name: each.name},
			edge{at: each.end, end: true, order: order, uuid: chosen.uuid})
	}
	// The trace processor keeps packets of one time in their order, so at
	// one time ends come first, the latest begun first, and begins follow
	// in the order they nest.
	slices.SortStableFunc(edges, func(a, b edge) int {
		switch {
		case a.at != b.at:
			return cmpUint(a.at, b.at)
		case a.end != b.end:
			if a.end {
				return -1
			}
			return 1
		case a.end:
			return b.order - a.order
		default:
			return a.order - b.order
		}
	})
	for _, each := range edges {
		kind := uint64(sliceBegin)
		if each.end {
			kind = sliceEnd
		} else if each.report != nil {
			kind = instant
		}
		at, ok := boot(each.at, clockMonotonic)
		if !ok {
			continue
		}
		packets = append(packets, trackEvent(at, each.uuid, kind, each.name, nan, each.report))
	}
	return packets
}

// counterPackets writes the GPU's samples as one counter track per
// quantity, at the samples' wall-clock times.
func counterPackets(samples []gpuSample, label string, boot func(at, clock uint64) (uint64, bool)) [][]byte {
	if len(samples) == 0 {
		return nil
	}
	var packets [][]byte
	for index, each := range gpuCounters {
		uuid := identity("gpu", label, each.name)
		var unit []byte
		unit = protowire.AppendTag(unit, counterUnitName, protowire.BytesType)
		unit = protowire.AppendString(unit, each.unit)
		var descriptor []byte
		descriptor = protowire.AppendTag(descriptor, trackUUID, protowire.VarintType)
		descriptor = protowire.AppendVarint(descriptor, uuid)
		descriptor = protowire.AppendTag(descriptor, trackName, protowire.BytesType)
		descriptor = protowire.AppendString(descriptor, label+" "+each.name+" ("+each.unit+")")
		descriptor = protowire.AppendTag(descriptor, trackCounter, protowire.BytesType)
		descriptor = protowire.AppendBytes(descriptor, unit)
		var packet []byte
		packet = protowire.AppendTag(packet, packetTrackDescriptor, protowire.BytesType)
		packet = protowire.AppendBytes(packet, descriptor)
		packets = append(packets, packet)
		for _, sample := range samples {
			at, ok := boot(uint64(sample.at.UnixNano()), clockRealtime)
			if math.IsNaN(sample.values[index]) || !ok {
				continue
			}
			packets = append(packets, trackEvent(at, uuid, counter, "", sample.values[index], nil))
		}
	}
	return packets
}

// trackEvent is a packet holding one track event at a boot clock time.
func trackEvent(at uint64, uuid uint64, kind uint64, name string, value float64, report *trackMarker) []byte {
	var event []byte
	event = protowire.AppendTag(event, eventType, protowire.VarintType)
	event = protowire.AppendVarint(event, kind)
	event = protowire.AppendTag(event, eventTrackUUID, protowire.VarintType)
	event = protowire.AppendVarint(event, uuid)
	if report != nil {
		if report.flow.id != 0 {
			key := protowire.Number(eventFlow)
			if report.flow.end {
				key = eventEndFlow
			}
			event = protowire.AppendTag(event, key, protowire.Fixed64Type)
			event = protowire.AppendFixed64(event, report.flow.id)
		}
		for _, field := range report.fields {
			var arg []byte
			arg = protowire.AppendTag(arg, annotationName, protowire.BytesType)
			arg = protowire.AppendString(arg, field.name)
			arg = protowire.AppendTag(arg, annotationUint, protowire.VarintType)
			arg = protowire.AppendVarint(arg, field.value)
			event = protowire.AppendTag(event, eventAnnotation, protowire.BytesType)
			event = protowire.AppendBytes(event, arg)
		}
	}
	if name != "" {
		event = protowire.AppendTag(event, eventName, protowire.BytesType)
		event = protowire.AppendString(event, name)
	}
	if kind == counter {
		event = protowire.AppendTag(event, eventDoubleCounter, protowire.Fixed64Type)
		event = protowire.AppendFixed64(event, math.Float64bits(value))
	}
	var packet []byte
	packet = protowire.AppendTag(packet, packetTimestamp, protowire.VarintType)
	packet = protowire.AppendVarint(packet, at)
	packet = protowire.AppendTag(packet, packetTimestampClockID, protowire.VarintType)
	packet = protowire.AppendVarint(packet, clockBoottime)
	packet = protowire.AppendTag(packet, packetTrackEvent, protowire.BytesType)
	packet = protowire.AppendBytes(packet, event)
	return packet
}

func cmpUint(a, b uint64) int {
	switch {
	case a < b:
		return -1
	case a > b:
		return 1
	}
	return 0
}

// identity is a track's stable UUID, from what names it.
func identity(parts ...string) uint64 {
	hash := fnv.New64a()
	for _, part := range parts {
		hash.Write([]byte(part))
		hash.Write([]byte{0})
	}
	return hash.Sum64() & 0x7fffffffffffffff
}
