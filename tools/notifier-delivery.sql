-- Load notifier-start.sql and its prerequisites first. Require a unique
-- reported tick and a unique consecutive successor. Keep the observation
-- on that successor separate from any later observation of the same slot.
CREATE PERFETTO TABLE nucleus_successor_samples AS
SELECT a.upid, a.output, a.submission, a.id AS arm_id, a.slot, a.timing,
       s.quality, s.raw_timer, a.baseline, a.finish_timer, a.begun_timer,
       t.raster_timer, t.tick_ns AS active_ns, s.mono_ns AS sample_ns,
       a.received_ns, a.first_seen_ns
FROM nucleus_notifier_starts a
JOIN nucleus_raster_ticks t ON t.gpu=a.gpu AND t.head=a.head
  AND t.tick_sequence=a.raw_sequence+1 AND t.tick_ns=a.next_active_ns
JOIN nucleus_notifier_samples s ON s.gpu=a.gpu AND s.head=a.head
  AND s.layer=a.layer AND s.slot=a.slot AND s.raster_timer=t.raster_timer
WHERE s.phase=11 AND t.repetitions=1 AND a.reported_raster IS NOT NULL
  AND s.mono_ns>a.exit_ns AND s.mono_ns<a.end_ns;

-- Reproduce NVKMS's integer line calculation for the observed fixed mode.
-- Reject unrelated modes or transformed timings before applying this bound.
CREATE PERFETTO FUNCTION nucleus_raster_lead(
  htotal LONG, vtotal LONG, visible LONG, pixel_hz LONG
)
RETURNS TABLE (
  samples LONG, offsets LONG, min_lead_ns LONG, max_lead_ns LONG,
  nominal_ns LONG, beyond_nominal LONG
) AS
WITH leads AS (
  SELECT t.tick_ns-s.mono_ns AS lead_ns, t.raster_timer-t.active_raw_ns AS delta,
         ($vtotal-$visible+1) * (($htotal * 1000000000) / $pixel_hz) AS blank_ns
  FROM nucleus_raster_ticks t JOIN nucleus_notifier_samples s USING (id)
  WHERE t.repetitions=1
)
SELECT count(*) AS samples, count(DISTINCT delta) AS offsets,
       min(lead_ns) AS min_lead_ns, max(lead_ns) AS max_lead_ns,
       max(blank_ns) AS nominal_ns, sum(lead_ns>blank_ns) AS beyond_nominal
FROM leads;

-- Insert one "Held marker" row's seven values in log
-- order. The test validates the CRC independently of this trace join.
CREATE PERFETTO FUNCTION nucleus_held_marker(
  marker LONG, output_id LONG, send_ns LONG, feedback LONG,
  start_ns LONG, end_ns LONG, checksum LONG
)
RETURNS TABLE (
  position LONG, crc LONG, submission LONG, fb LONG, slot LONG,
  seen_before_query LONG, consistent LONG, matches_finish LONG, successor_offset_ns LONG
) AS
SELECT $marker AS position, $checksum AS crc, a.submission, p.fb, a.slot,
       a.first_seen_ns<$start_ns AS seen_before_query, a.consistent,
       a.begun_timer=a.finish_timer AS matches_finish, a.successor_offset_ns
FROM nucleus_notifier_starts a JOIN nucleus_display_raw p
  ON p.gpu=a.gpu AND p.utid=a.utid AND p.attempt=a.attempt AND p.phase=4
  AND p.head=a.head AND p.layer=a.layer AND p.crtc=a.crtc
JOIN nucleus_frames f USING (upid,output,submission)
WHERE a.output=$output_id AND f.reported_flip_ns=$feedback
  AND a.mono_ns BETWEEN $send_ns AND $start_ns AND $end_ns<a.next_ns
  AND $feedback BETWEEN $send_ns AND $start_ns AND $start_ns<=$end_ns;

SELECT quality, count(*) AS samples, sum(raw_timer=baseline) AS unchanged,
       sum(raw_timer=finish_timer) AS matched, count(finish_timer) AS comparable,
       min(finish_timer-raster_timer) AS min_offset_ns,
       max(finish_timer-raster_timer) AS max_offset_ns,
       min(active_ns-sample_ns) AS min_lead_ns, max(active_ns-sample_ns) AS max_lead_ns
FROM nucleus_successor_samples GROUP BY quality;
