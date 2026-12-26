-- After frame-inspector, notifier-inspector, notifier-start,
-- notifier-delivery and notifier-evidence. One fixed-mode primary.
-- Validate live reads against the stopped DMA dump before comparing time.
CREATE PERFETTO TABLE nucleus_crc_windows AS
SELECT r.gpu,r.head,r.experiment,b.mono_ns AS armed_ns,e.mono_ns AS stop_ns,
       r.samples
FROM nucleus_probe_results r
JOIN nucleus_probe_events b USING (gpu,head,experiment)
JOIN nucleus_probe_events e USING (gpu,head,experiment)
WHERE r.evidence='crc' AND b.phase=18 AND e.phase=19;

-- Single primary. Inspect every window, including the untimed successor.
-- A GPU-domain start comparison still needs independent CRC corroboration.
CREATE PERFETTO VIEW nucleus_timed_windows AS
SELECT w.gpu,w.experiment,p.utid,p.attempt,p.disposition,p.copies AS windows,
       q.copies AS requests,q.cal_gpu_ns,q.layer_timer AS requested,
       q.cal_after_ns-q.cal_before_ns AS query_ns,p.layer_timer AS programmed,
       (p.value_a >> 8) & 1 AS enabled,a.submission,a.outcome,
       CASE WHEN p.layer_timer>0 THEN a.start_timer-p.layer_timer END AS start_minus_threshold_ns,
       a.start_raster
FROM nucleus_crc_windows w JOIN nucleus_call_steps p
  ON p.gpu=w.gpu AND p.phase=35 AND p.mono_ns BETWEEN w.armed_ns AND w.stop_ns
LEFT JOIN nucleus_call_steps q ON q.gpu=p.gpu AND q.utid=p.utid AND q.attempt=p.attempt
  AND q.phase=34
LEFT JOIN nucleus_layer_audit a ON a.gpu=p.gpu AND a.utid=p.utid AND a.attempt=p.attempt;

CREATE PERFETTO TABLE nucleus_crc_live AS
WITH reads AS (
  SELECT l.*,w.experiment,
         coalesce(sum(l.result=1) OVER (PARTITION BY l.gpu,w.experiment
           ORDER BY l.ts,l.id ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING),0) AS expected
  FROM nucleus_display_raw l JOIN nucleus_crc_windows w USING (gpu,head)
  WHERE l.phase=29 AND l.probe=1 AND l.mono_ns BETWEEN w.armed_ns AND w.stop_ns
), checked AS (
  SELECT l.*,CASE WHEN l.sample_index=expected AND l.cal_before_ns>0
        AND l.cal_after_ns BETWEEN l.cal_before_ns AND l.sample_raw_ns
        AND ((l.result=1 AND l.value_a=l.value_b AND l.value_a!=0 AND l.value_a=d.value_a)
          OR (l.result=0 AND l.value_a=0 AND l.value_b=0)
          OR (l.result=-1 AND l.value_a!=l.value_b)) THEN 0 ELSE 1 END AS invalid
  FROM reads l LEFT JOIN nucleus_probe_events d
    ON d.gpu=l.gpu AND d.head=l.head AND d.experiment=l.experiment
    AND d.phase=16 AND d.sample_index=l.sample_index
)
SELECT *,sum(invalid) OVER (PARTITION BY gpu,experiment) AS errors FROM checked;

SELECT w.gpu,w.experiment,w.samples,count(l.id) AS reads,
       sum(l.result=1) AS live_entries,sum(l.result=-1) AS changing,max(l.errors) AS errors
FROM nucleus_crc_windows w LEFT JOIN nucleus_crc_live l USING (gpu,head,experiment)
GROUP BY w.gpu,w.experiment,w.samples;

-- Check for drift or batching across the entire live prefix. An invariant
-- read offset alone does not date the contents of an entry.
SELECT l.gpu,l.experiment,count(*) AS entries,count(t.id) AS paired,count(c.id) AS calibrated,
       count(DISTINCT t.tick_sequence) AS ticks,
       min(t.tick_sequence-l.sample_index) AS min_offset,
       max(t.tick_sequence-l.sample_index) AS max_offset,
       min(t.active_raw_ns-l.cal_after_ns-c.clock_error_ns) AS min_margin_ns
FROM nucleus_crc_live l
LEFT JOIN nucleus_raster_ticks t ON t.gpu=l.gpu AND t.head=l.value_c
  AND t.raster_timer=l.raster_timer AND t.active_raw_ns=l.active_raw_ns
  AND t.utid=l.utid AND t.id<l.id AND t.repetitions=1
LEFT JOIN nucleus_raster_calibration c ON c.id=t.id AND c.diagnosis='tracking'
WHERE l.result=1 AND l.errors=0
GROUP BY l.gpu,l.experiment;

-- Pair by marker order only after checking every run against held
-- references and the burst log rows. The next active line after a
-- changed checksum is an upper bound, never the time of the image itself.
CREATE PERFETTO TABLE nucleus_crc_transitions AS
WITH arms AS (
  SELECT a.*,w.experiment,row_number() OVER (
    PARTITION BY a.gpu,w.experiment ORDER BY a.mono_ns) AS ordinal
  FROM nucleus_layer_audit a JOIN nucleus_crc_windows w USING (gpu)
  WHERE a.mono_ns BETWEEN w.armed_ns AND w.stop_ns
), times AS (
  SELECT upid,output,submission,max(offered_ns) AS offer_ns,
         max(render_complete_ns) AS signal_ns
  FROM nucleus_events WHERE name IN ('display.commit','display.flip') AND submission IS NOT NULL
  GROUP BY upid,output,submission
  HAVING sum(name='display.commit')=1 AND sum(name='display.flip')=1
), ticks AS (
  SELECT t.*,c.clock_error_ns FROM nucleus_raster_ticks t
  JOIN nucleus_raster_calibration c USING (id)
  WHERE t.repetitions=1 AND c.diagnosis='tracking'
)
SELECT r.gpu,r.experiment,r.segment,r.first_entry,r.crc,a.submission,a.outcome,
       a.raw_sequence,a.timing,s.tick_ns-a.received_ns AS receipt_lead_ns,
       a.upid,a.output,a.generation,a.mono_ns AS arm_ns,d.offer_ns,d.signal_ns,
       d.signal_ns-d.offer_ns AS fence_after_offer_ns,
       CASE WHEN d.signal_ns IS NULL OR d.offer_ns IS NULL THEN 'unknown'
            WHEN d.signal_ns>a.mono_ns THEN 'after arm'
            WHEN d.signal_ns<=d.offer_ns THEN 'ready at offer'
            WHEN EXISTS (SELECT 1 FROM ticks x WHERE x.gpu=a.gpu AND x.head=a.head
              AND x.tick_ns-x.clock_error_ns>d.offer_ns
              AND x.tick_ns+x.clock_error_ns<d.signal_ns) THEN 'crossed active line'
            ELSE 'pending at offer' END AS readiness,
       a.mono_ns-p.tick_ns-p.clock_error_ns AS arm_margin_ns,
       l.errors,t.tick_sequence AS read_sequence,
       t.active_raw_ns-l.cal_after_ns-t.clock_error_ns AS read_margin_ns,
       t.tick_sequence-a.raw_sequence AS tick_distance,
       a.start_raster=s.raster_timer AS start_on_successor,
       s.raster_timer-p.raster_timer AS first_period_ns,
       t.raster_timer-s.raster_timer AS second_period_ns
FROM nucleus_crc_runs r
LEFT JOIN arms a ON a.gpu=r.gpu AND a.experiment=r.experiment AND a.ordinal=r.segment-1
LEFT JOIN times d ON d.upid=a.upid AND d.output=a.output AND d.submission=a.submission
LEFT JOIN nucleus_crc_live l ON l.gpu=r.gpu AND l.experiment=r.experiment
  AND l.head=r.head AND l.sample_index=r.first_entry AND l.result=1
LEFT JOIN ticks t ON t.gpu=l.gpu AND t.head=l.value_c AND t.head=a.head
  AND t.raster_timer=l.raster_timer AND t.active_raw_ns=l.active_raw_ns
  AND t.utid=l.utid AND t.id<l.id
LEFT JOIN ticks p ON p.gpu=a.gpu AND p.head=a.head AND p.raster_timer=a.reported_raster
LEFT JOIN ticks s ON s.gpu=p.gpu AND s.head=p.head AND s.raster_timer=p.next_timer
  AND s.tick_sequence=p.tick_sequence+1
WHERE r.segment>1;

SELECT * FROM nucleus_crc_transitions ORDER BY gpu,experiment,segment;

-- Only use after checking cadence, entry continuity and the image log.
-- Derive the index alignment from bounded transitions on both sides.
-- Compare the notifier and receipt only after selecting the interval.
WITH anchors AS (
  SELECT *,CASE WHEN errors=0 AND arm_margin_ns>0 AND read_margin_ns>0
      AND tick_distance=2 AND first_period_ns>0 AND second_period_ns>0
    THEN read_sequence-1-first_entry END AS origin
  FROM nucleus_crc_transitions
), bounds AS (
  SELECT *,min(origin) OVER w AS earliest,max(origin) OVER w AS latest,
         min(CASE WHEN origin IS NOT NULL THEN segment END) OVER w AS first_anchor,
         max(CASE WHEN origin IS NOT NULL THEN segment END) OVER w AS last_anchor
  FROM anchors WINDOW w AS (PARTITION BY gpu,experiment)
)
SELECT gpu,experiment,timing,readiness,count(*) AS transitions,count(origin) AS anchors,
       sum(CASE WHEN earliest=latest AND segment BETWEEN first_anchor AND last_anchor
             AND earliest+first_entry=raw_sequence+1 AND start_on_successor=1
             AND outcome='confirmed' THEN 1 ELSE 0 END) AS aligned_starts,
       max(fence_after_offer_ns) AS max_fence_after_offer_ns
FROM bounds GROUP BY gpu,experiment,timing,readiness;

-- Check the image event's own GPU timer on the CRC-aligned tick. Use
-- only after verifying the anchors, full run order and live prefix above.
SELECT c.gpu,c.experiment,i.status,count(*) AS transitions,
       sum(i.timers_match AND i.finish_matches AND i.outcome='confirmed') AS corroborated,
       sum(i.callback_matches) AS callbacks,
       sum(t.tick_sequence=c.read_sequence-1) AS on_crc_tick,
       min(i.projected_ns-t.tick_ns) AS min_delta_ns,
       max(i.projected_ns-t.tick_ns) AS max_delta_ns
FROM nucleus_crc_transitions c
LEFT JOIN nucleus_image_evidence i USING(upid,output,generation,submission,gpu)
LEFT JOIN nucleus_raster_ticks t ON t.gpu=i.gpu AND t.head=i.head
  AND t.raster_timer=i.raster AND t.repetitions=1
GROUP BY c.gpu,c.experiment,i.status;
