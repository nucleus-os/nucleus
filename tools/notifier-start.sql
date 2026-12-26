-- Load frame-inspector.sql and notifier-inspector.sql. Single active
-- CRTC at DRM index 0, one primary plane. Compare GPU-domain timers
-- without promoting a slot observation to presentation feedback.
-- NVKMS emits slots 0 and 1 before calling DRM on the same task.
CREATE PERFETTO TABLE nucleus_raster_ticks AS
WITH stream AS (
  SELECT id, utid, ts, raster_timer, active_raw_ns, gpu, head, slot, NULL AS seq, NULL AS stamp
  FROM nucleus_notifier_samples WHERE phase=11
  UNION ALL
  SELECT id, utid, ts, NULL,NULL,NULL,NULL,NULL,extract_arg(arg_set_id,'seq'),extract_arg(arg_set_id,'time')
  FROM ftrace_event WHERE name='drm_vblank_event' AND extract_arg(arg_set_id,'crtc')=0
), pairs AS (
  SELECT *, lag(slot) OVER w AS preceding, lag(raster_timer) OVER w AS prior_timer,
         lag(gpu) OVER w AS prior_gpu, lag(head) OVER w AS prior_head,
         lag(active_raw_ns) OVER w AS prior_active,
         lead(seq) OVER w AS tick_sequence, lead(stamp) OVER w AS tick_ns,
         lead(ts) OVER w - ts AS delay
  FROM stream WINDOW w AS (PARTITION BY utid ORDER BY ts,id)
)
SELECT *, count(*) OVER (PARTITION BY gpu, head, raster_timer) AS repetitions,
       lead(raster_timer) OVER (PARTITION BY gpu,head ORDER BY ts,id) AS next_timer,
       lead(tick_ns) OVER (PARTITION BY gpu,head ORDER BY ts,id) AS next_active_ns,
       lead(tick_sequence) OVER (PARTITION BY gpu,head ORDER BY ts,id) AS next_seq
FROM pairs WHERE slot=1 AND preceding=0 AND prior_timer=raster_timer
  AND prior_gpu=gpu AND prior_head=head AND prior_active=active_raw_ns
  AND tick_sequence IS NOT NULL;

-- Retain the original slot across one opposite arm. End at the next
-- attempt on that slot, disable or detach, even for rejected attempts.
CREATE PERFETTO TABLE nucleus_notifier_starts AS
WITH unique_ticks AS MATERIALIZED (
  SELECT * FROM nucleus_raster_ticks WHERE repetitions=1
), commits AS MATERIALIZED (
  SELECT e.upid,e.output,e.generation,e.submission,sp.utid,sp.ts,sp.dur,
         count(*) OVER (PARTITION BY e.upid,e.output,e.submission) AS commit_count
  FROM nucleus_events e JOIN nucleus_spans sp USING (id,upid)
  WHERE e.name='display.commit'
), boundaries AS (
  SELECT id, phase, slot, mono_ns, gpu, head, layer, utid, attempt,
         lead(id) OVER w AS following,
         lead(phase) OVER w AS next_phase, lead(slot) OVER w AS next_slot,
         lead(mono_ns) OVER w AS next_ns, lead(mono_ns, 2) OVER w AS reuse_ns
  FROM nucleus_display_raw
  WHERE layer=0 AND (phase IN (5,6) OR (phase=4 AND fb=0))
  WINDOW w AS (PARTITION BY gpu,head,layer ORDER BY ts,id)
), receipts AS (
  SELECT *, count(*) OVER (PARTITION BY upid,output,submission) AS matches
  FROM nucleus_refresh
), arms AS MATERIALIZED (
  SELECT b.*, e.upid, e.output, d.generation, e.submission, d.received_ns, d.raw_ns, d.raw_sequence,
         d.timing, s.raw_timer AS baseline, c.exit_ns, d.crtc,
         CASE WHEN next_phase=5 AND next_slot!=b.slot THEN reuse_ns ELSE next_ns END AS end_ns
  FROM boundaries b JOIN nucleus_notifier_samples s USING (id)
  JOIN nucleus_display_raw p ON p.gpu=b.gpu AND p.utid=b.utid AND p.attempt=b.attempt
    AND p.phase=4 AND p.head=b.head AND p.layer=b.layer AND p.fb!=0
  JOIN nucleus_display_calls c ON c.gpu=b.gpu AND c.utid=b.utid AND c.attempt=b.attempt
  JOIN commits e ON e.utid=b.utid AND s.ts BETWEEN e.ts AND e.ts+e.dur
  JOIN receipts d ON d.upid=e.upid AND d.output=e.output AND d.submission=e.submission
    AND (e.generation IS NULL OR d.generation=e.generation)
  WHERE b.phase=5 AND c.disposition='applied' AND c.arms=1 AND c.planes=1 AND c.disables=0 AND p.crtc=d.crtc
    AND s.quality='stable_finished' AND d.matches=1 AND e.commit_count=1
), observations AS (
  SELECT a.id, s.mono_ns, s.raw_timer, s.raster_timer,
         row_number() OVER (PARTITION BY a.id ORDER BY s.ts,s.id) AS ordinal,
         min(s.raw_timer) OVER (PARTITION BY a.id) AS earliest,
         max(s.raw_timer) OVER (PARTITION BY a.id) AS latest
  FROM arms a JOIN nucleus_notifier_samples s USING (gpu,head,layer,slot)
  JOIN unique_ticks t ON t.gpu=s.gpu AND t.head=s.head
    AND t.raster_timer=s.raster_timer
  WHERE s.phase=11 AND s.quality='stable_begun' AND s.raw_timer>a.baseline
    AND s.mono_ns>a.exit_ns AND s.mono_ns<a.end_ns
), finished AS (
  SELECT a.id, max(s.raw_timer) AS finish_timer
  FROM arms a JOIN arms n ON n.id=a.following AND n.slot!=a.slot
  JOIN nucleus_notifier_samples s ON s.gpu=a.gpu AND s.head=a.head
    AND s.layer=a.layer AND s.slot=a.slot
  WHERE s.phase=9 AND s.mono_ns BETWEEN n.exit_ns AND n.received_ns AND s.mono_ns<a.end_ns
  GROUP BY a.id HAVING count(*)=1 AND min(s.quality)='stable_finished'
), reported AS (
  SELECT a.id, max(t.raster_timer) AS reported_raster,
         max(CASE WHEN t.next_seq=t.tick_sequence+1 THEN t.next_timer END) AS successor,
         max(CASE WHEN t.next_seq=t.tick_sequence+1 THEN t.next_active_ns END) AS next_active_ns
  FROM arms a JOIN unique_ticks t USING (gpu,head)
  WHERE t.tick_sequence=a.raw_sequence AND t.tick_ns BETWEEN a.raw_ns AND a.raw_ns+999
    AND a.raw_sequence!=0
  GROUP BY a.id HAVING count(*)=1
)
SELECT a.*, o.mono_ns AS first_seen_ns, o.raw_timer AS begun_timer,
       o.earliest=o.latest AS consistent, f.finish_timer, r.reported_raster,
       o.raw_timer-o.raster_timer AS observation_offset_ns,
       o.raw_timer-r.reported_raster AS report_offset_ns,
       o.raw_timer-r.successor AS successor_offset_ns, r.next_active_ns
FROM arms a LEFT JOIN observations o ON o.id=a.id AND o.ordinal=1
LEFT JOIN finished f ON f.id=a.id LEFT JOIN reported r ON r.id=a.id;

SELECT timing, count(*) AS arms, count(begun_timer) AS seen,
       sum(consistent) AS consistent, sum(first_seen_ns>next_ns) AS after_next_arm,
       sum(first_seen_ns>received_ns) AS after_receipt,
       sum(begun_timer=finish_timer) AS matches, sum(begun_timer!=finish_timer) AS mismatches,
       count(report_offset_ns) AS compared, min(report_offset_ns) AS min_ns,
       max(report_offset_ns) AS max_ns, count(successor_offset_ns) AS successors,
       min(successor_offset_ns) AS min_next_ns, max(successor_offset_ns) AS max_next_ns,
       sum(next_active_ns>received_ns) AS active_after_receipt
FROM nucleus_notifier_starts GROUP BY timing;
