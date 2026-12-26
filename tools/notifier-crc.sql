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
       q.cal_after_ns-q.cal_before_ns AS decision_ns,p.layer_timer AS programmed,
       q.apply_id AS request_id,a.apply_id AS image_id,q.probe AS sweep_probe,
       q.value_a AS lead_setting,p.enter_ns,p.exit_ns,
       q.projected_raw_ns-q.cal_after_ns AS deadline_lead_ns,
       q.clock_error_ns AS deadline_error_ns,q.clock_state AS deadline_state,
       (p.value_a >> 8) & 1 AS enabled,a.upid,a.output,a.generation,a.submission,a.outcome,
       CASE WHEN p.layer_timer>0 THEN a.start_timer-p.layer_timer END AS start_minus_threshold_ns,
       a.start_raster,a.start_timer,a.head,p.mono_ns AS window_ns,
       q.sample_index AS step,q.result AS decision,q.raster_timer AS reference_raster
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

-- Probes 7 and 8. Keep controls, expired requests and failures.
-- Compare PTIMER only to PTIMER. Compare the monotonic render fence to
-- the independently observed active line, retaining its clock error.
-- Check the entire CRC log and live cadence before interpreting any row.
CREATE PERFETTO VIEW nucleus_sweep_evidence AS
WITH ordered AS (
  SELECT w.*,row_number() OVER seq - 1 AS ordinal,
         lag(start_raster) OVER seq AS control_raster,
         lag(image_id) OVER seq AS control_id,
         lag(lead_setting) OVER seq AS control_lead,
         count(*) OVER (PARTITION BY gpu,experiment) AS total,
         CASE (step / 2) % 8
           WHEN 0 THEN -500000 WHEN 1 THEN 500000
           WHEN 2 THEN -100000 WHEN 3 THEN 100000
           WHEN 4 THEN -20000 WHEN 5 THEN 20000
           WHEN 6 THEN -2000 WHEN 7 THEN 2000 END AS offset_ns
  FROM nucleus_timed_windows w
  WINDOW seq AS (PARTITION BY gpu,experiment ORDER BY window_ns)
), ticks AS (
  SELECT t.*,k.clock_error_ns FROM nucleus_raster_ticks t
  JOIN nucleus_raster_calibration k USING(id)
  WHERE t.repetitions=1 AND k.diagnosis='tracking'
), compared AS (
  SELECT o.*,c.readiness,c.first_entry,c.read_sequence,c.offer_ns,c.signal_ns,c.arm_ns,
         b.tick_ns-c.signal_ns AS fence_lead_ns,b.clock_error_ns,
         o.start_raster-b.raster_timer AS raster_slip_ns,
         a.tick_sequence-c.first_entry AS observed_origin,
         CASE WHEN o.step%2=0 AND c.errors=0 AND c.arm_margin_ns>0
           AND c.read_margin_ns>0 AND c.tick_distance=2
           AND c.first_period_ns BETWEEN 8333200 AND 8333500
           AND c.second_period_ns BETWEEN 8333200 AND 8333500
           THEN c.read_sequence-1-c.first_entry END AS control_origin
  FROM ordered o LEFT JOIN nucleus_crc_transitions c
    ON c.gpu=o.gpu AND c.experiment=o.experiment AND c.submission=o.submission
      AND c.upid=o.upid AND c.output=o.output AND c.generation=o.generation
  LEFT JOIN ticks a ON a.gpu=o.gpu AND a.head=o.head AND a.raster_timer=o.start_raster
  LEFT JOIN ticks p ON p.gpu=o.gpu AND p.head=o.head AND p.raster_timer=o.reference_raster
  LEFT JOIN ticks b ON b.gpu=p.gpu AND b.head=p.head AND b.tick_sequence=p.tick_sequence+1
    AND b.raster_timer-p.raster_timer BETWEEN 8333200 AND 8333500
)
  SELECT *,min(control_origin) OVER run AS first_origin,max(control_origin) OVER run AS last_origin,
         min(CASE WHEN control_origin IS NOT NULL THEN step END) OVER run AS first_anchor,
         max(CASE WHEN control_origin IS NOT NULL THEN step END) OVER run AS last_anchor
  FROM compared WINDOW run AS (PARTITION BY gpu,experiment);

CREATE PERFETTO VIEW nucleus_threshold_sweep AS
SELECT *,CASE
  WHEN total<>37 OR step IS NOT ordinal OR requests IS NOT 1 OR windows<>1
    OR disposition IS NOT 'applied' OR outcome IS NOT 'confirmed'
    OR coalesce(request_id,0)<=0 OR request_id IS NOT image_id
    OR cal_gpu_ns IS NOT 0 OR decision_ns IS NULL OR decision_ns<0 OR start_timer IS NULL
    THEN 'incomplete'
  WHEN step%2=0 AND (decision IS NOT 0 OR requested IS NOT 0 OR reference_raster IS NOT 0)
    THEN 'bad control'
  WHEN step%2=1 AND (reference_raster IS NOT control_raster OR raster_slip_ns IS NULL
    OR requested IS NOT reference_raster+8311973+offset_ns)
    THEN 'bad reference'
  WHEN step%2=1 AND (coalesce(deadline_state,0) NOT IN (6,7)
    OR coalesce(deadline_error_ns,0) NOT BETWEEN 1 AND 250000
    OR deadline_lead_ns IS NULL OR deadline_lead_ns>9000000
    OR decision IS NOT (CASE WHEN deadline_lead_ns>deadline_error_ns THEN 1
      WHEN deadline_lead_ns < -deadline_error_ns THEN 2 ELSE 3 END))
    THEN 'bad projection'
  WHEN enabled IS NOT (decision=1) OR programmed IS NOT (CASE WHEN decision=1 THEN requested ELSE 0 END)
    THEN 'programming mismatch'
  WHEN decision=1 AND start_timer<requested THEN 'early start'
  WHEN decision=2 AND start_timer<requested THEN 'expiry disagreement'
  WHEN offer_ns IS NULL OR arm_ns IS NULL OR signal_ns IS NULL OR signal_ns>arm_ns THEN 'check fence'
  WHEN first_origin IS NULL OR first_origin<>last_origin OR observed_origin IS NOT first_origin
    OR read_sequence IS NOT observed_origin+first_entry+1
    OR (step%2=1 AND step NOT BETWEEN first_anchor AND last_anchor) THEN 'check alignment'
  WHEN step%2=0 THEN 'control'
  WHEN decision=2 THEN 'expired'
  WHEN decision=3 THEN 'uncertain'
  ELSE 'programmed' END AS comparison
FROM nucleus_sweep_evidence WHERE sweep_probe IS NOT 8;

-- Probe 8. Window and optional interlocked core PUT stores are posted.
-- Date the last CPU write, never infer when the device read it. Keep
-- raw clock arithmetic separate from the monotonic render fence.
CREATE PERFETTO VIEW nucleus_submission_sweep AS
WITH puts AS (
  SELECT gpu,utid,attempt,sum(value_a=0) AS windows_put,sum(value_a=1) AS cores_put,
         count(*) AS writes,sum(value_b=value_c OR cal_after_ns<cal_before_ns) AS bad_put,
         max(cal_before_ns) AS put_before,max(cal_after_ns) AS put_after,
         min(cal_before_ns) AS first_put
  FROM nucleus_call_steps WHERE phase=37 GROUP BY gpu,utid,attempt
), ticks AS (
  SELECT t.*,k.clock_error_ns AS error_ns FROM nucleus_raster_ticks t
  JOIN nucleus_raster_calibration k USING(id)
  WHERE t.repetitions=1 AND k.diagnosis='tracking'
), measured AS (
  SELECT s.*,p.windows_put,p.cores_put,p.writes,p.bad_put,p.put_before,p.put_after,p.first_put,
         r.copies AS releases,r.result AS waited,r.apply_id AS origin_id,
         r.raster_timer AS origin_timer,r.value_a AS lead_ns,r.active_raw_ns AS origin_active,
         r.projected_raw_ns AS release_target,r.cal_before_ns AS arrived,r.cal_after_ns AS released,
         a.active_raw_ns AS control_active,b.tick_sequence AS target_seq,
         s.observed_origin+s.first_entry-b.tick_sequence AS slip,
         b.active_raw_ns-p.put_after-b.error_ns AS min_lead_ns,
         b.active_raw_ns-p.put_before+b.error_ns AS max_lead_ns,
         b.tick_ns-s.signal_ns AS ready_lead_ns,
         CASE (s.step/2)%9 WHEN 0 THEN 900000 WHEN 1 THEN 250000 WHEN 2 THEN 600000
           WHEN 3 THEN 300000 WHEN 4 THEN 500000 WHEN 5 THEN 350000
           WHEN 6 THEN 450000 WHEN 7 THEN 375000 ELSE 400000 END AS expected_lead
  FROM nucleus_sweep_evidence s
  LEFT JOIN puts p USING(gpu,utid,attempt)
  LEFT JOIN nucleus_call_steps r ON r.gpu=s.gpu AND r.utid=s.utid AND r.attempt=s.attempt AND r.phase=36
  LEFT JOIN ticks a ON a.gpu=s.gpu AND a.head=s.head AND a.raster_timer=s.reference_raster
  LEFT JOIN ticks m ON m.gpu=a.gpu AND m.head=a.head AND m.tick_sequence=a.tick_sequence+1
    AND m.raster_timer-a.raster_timer BETWEEN 8333200 AND 8333500
  LEFT JOIN ticks b ON b.gpu=m.gpu AND b.head=m.head AND b.tick_sequence=m.tick_sequence+1
    AND b.raster_timer-m.raster_timer BETWEEN 8333200 AND 8333500
  WHERE s.sweep_probe=8
)
SELECT *,CASE
  WHEN total<>37 OR step IS NOT ordinal OR requests IS NOT 1 OR windows IS NOT 1
    OR disposition IS NOT 'applied' OR outcome IS NOT 'confirmed'
    OR coalesce(request_id,0)<=0 OR request_id IS NOT image_id OR decision IS NOT step%2
    THEN 'incomplete'
  WHEN requested IS NOT 0 OR enabled IS NOT 0 OR programmed IS NOT 0 THEN 'gated'
  WHEN signal_ns IS NULL OR signal_ns>enter_ns THEN 'check fence'
  WHEN first_origin IS NULL OR first_origin<>last_origin OR observed_origin IS NOT first_origin
    OR read_sequence IS NOT observed_origin+first_entry+1
    OR (step%2=1 AND step NOT BETWEEN first_anchor AND last_anchor) THEN 'check alignment'
  WHEN windows_put IS NOT 1 OR cores_put NOT IN (0,1) OR writes<>1+cores_put
    OR bad_put IS NOT 0 OR put_after IS NULL THEN 'check PUT'
  WHEN step%2=0 THEN CASE WHEN releases IS NULL AND reference_raster=0
    AND lead_setting=CASE WHEN step=36 THEN 0 ELSE expected_lead END
    THEN 'control' ELSE 'bad control' END
  WHEN target_seq IS NULL OR reference_raster IS NOT control_raster
    OR origin_timer IS NOT control_raster OR origin_active IS NOT control_active
    OR origin_id IS NOT control_id OR releases IS NOT 1 OR lead_ns IS NOT control_lead
    OR lead_ns IS NOT expected_lead OR release_target IS NOT control_active+16666667-lead_ns
    OR released<arrived OR first_put<released THEN 'bad reference'
  WHEN waited IS NOT 1 THEN 'late arrival'
  WHEN slip=0 THEN 'hit'
  WHEN slip=1 THEN 'miss'
  ELSE 'check cadence' END AS comparison
FROM measured;

-- Offline sensitivity check only. A later successful rate fit must
-- span exactly the active anchor and the next calibration, with no
-- intervening resets. Apply the driver's conditional rate envelope
-- backward from that sample. Never replace the live bounds.
CREATE PERFETTO VIEW nucleus_submission_refit AS
WITH anchors AS (
  SELECT *, (min((cal_after_ns-cal_before_ns)/3,
                 2*(cal_cpu_raw_ns-cal_before_ns)+1,
                 2*(cal_after_ns-cal_cpu_raw_ns))+1)/2 AS radius
  FROM nucleus_display_raw WHERE phase IN (11,13)
), pairs AS (
  SELECT s.gpu,s.experiment,s.step,s.comparison,s.put_before,s.put_after,
         s.min_lead_ns,s.max_lead_ns,a.to_active_ns,
         b.cal_gpu_ns-a.raster_timer AS delta,b.cal_cpu_raw_ns AS cpu,
         b.gpu_span_ns AS dg,b.cpu_span_ns AS dc,
         a.radius AS old_radius,b.radius AS new_radius
  FROM nucleus_submission_sweep s
  JOIN nucleus_raster_ticks t ON t.gpu=s.gpu AND t.head=s.head AND t.tick_sequence=s.target_seq
  JOIN anchors a ON a.id=t.id
  JOIN anchors b ON b.gpu=a.gpu AND b.phase=13 AND b.cal_reason=12 AND b.id>a.id
    AND b.cal_gpu_ns-a.cal_gpu_ns=b.gpu_span_ns
    AND b.cal_cpu_raw_ns-a.cal_cpu_raw_ns=b.cpu_span_ns
  WHERE s.comparison IN ('hit','miss') AND t.repetitions=1
    AND NOT EXISTS (SELECT 1 FROM nucleus_display_raw x
      WHERE x.gpu=a.gpu AND x.phase=13 AND x.id>a.id AND x.id<b.id)
), projected AS (
  SELECT *,cpu-delta+delta*(dg-dc)/dg+to_active_ns AS active,
         new_radius+delta*(old_radius+new_radius)/dg+delta/200000+3 AS error_ns
  FROM pairs WHERE delta BETWEEN 0 AND dg AND dg BETWEEN 2000000000 AND 30000000000
    AND abs(dg-dc)<=dc/2000+old_radius+new_radius
    AND old_radius BETWEEN 0 AND 50000 AND new_radius BETWEEN 0 AND 50000
)
SELECT *,active-put_after-error_ns AS refit_min_ns,
       active-put_before+error_ns AS refit_max_ns
FROM projected;

-- Compare the compositor's selected target with the probe's first
-- candidate active line. The wait returns before event processing and
-- may precede the arm itself. Distinguish its return from the final
-- kernel sleep ending inside the wait. A wait may never block.
CREATE PERFETTO VIEW nucleus_threshold_schedule AS
WITH turns AS (
  SELECT upid,utid,name,to_monotonic(ts) AS start_ns,to_monotonic(ts+dur) AS end_ns,
         lag(name) OVER seq AS previous,
         lag(ts) OVER seq AS wait_ts,lag(ts+dur) OVER seq AS return_ts,
         lag(to_monotonic(ts)) OVER seq AS wait_start,
         lag(to_monotonic(ts+dur)) OVER seq AS wait_end
  FROM nucleus_spans WHERE name IN ('runtime.ioring_wait','runtime.render_turn')
  WINDOW seq AS (PARTITION BY utid ORDER BY ts,id)
), accepted AS (
  SELECT f.*,s.utid FROM nucleus_frames f JOIN nucleus_spans s USING (upid,id)
)
SELECT w.gpu,w.experiment,w.step,w.comparison,w.submission,f.frame_request,
       f.armed_ns,f.earliest_ns,f.previous_cutoff_ns,f.target,f.scheduled,f.latch,
       f.earliest_ns-f.previous_cutoff_ns AS past_cutoff_ns,
       f.target-(w.signal_ns+w.fence_lead_ns) AS target_delta_ns,
       f.scheduled-f.armed_ns AS planned_wait_ns,
       f.latch-f.scheduled AS latch_delay_ns,
       t.wait_start,t.wait_end,
       (SELECT to_monotonic(max(s.ts+s.dur)) FROM thread_state s
        WHERE s.utid=t.utid AND s.state IN ('S','D') AND s.dur>0
          AND s.ts>=t.wait_ts AND s.ts+s.dur<=t.return_ts) AS last_wake_ns,
       CASE WHEN t.wait_start<=f.scheduled AND t.wait_end>=f.scheduled
            THEN t.wait_end-f.scheduled END AS wait_overrun_ns,
       f.latch-t.wait_end AS return_to_latch_ns,
       w.offer_ns-f.latch AS latch_to_offer_ns,
       f.target-w.signal_ns AS ready_margin_ns
FROM nucleus_threshold_sweep w
LEFT JOIN accepted f USING (upid,output,generation,submission)
-- Scene publication is inside the same turn, farther from the opening
-- trace marker than the latch sample. Clock conversion can put the
-- latch a few nanoseconds before the converted turn start.
LEFT JOIN turns t ON t.utid=f.utid AND t.name='runtime.render_turn'
  AND t.previous='runtime.ioring_wait' AND f.scene BETWEEN t.start_ns AND t.end_ns
WHERE w.step%2=1;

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
